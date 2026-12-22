extends MultiMeshInstance3D
## Animated cars in the City view, as many as the simulation has: each street
## carries its simulated cars per hour at its free speed, plus its queue. For a
## livelier picture the streets run at PACE times real speed. Only a picture: the
## simulation never reads the cars back.
##
## The cars, buses, trams, people and cyclists live in the traffic core
## (scripts/cs/traffic, C#): it drives them, keeps the counts and fills the
## meshes. This node feeds it: the lanes (TrafficLanes, built on a worker),
## the signs and stop lines, the simulation's flows and queues, the camera,
## and the parked cars it takes trips from and ends them in (the p_* methods,
## which it calls back).
##
## Cars have no trips. At each junction a car picks its way out by the simulated
## flows; where more cars leave a junction than reach it, trips start, and the
## other way round they end. Cars drive only where the camera may see, and
## follow the signs and lights there.

const Lanes = preload("res://scripts/simulation/traffic_lanes.gd")
const LocalTraffic = preload("res://scripts/simulation/local_street_traffic.gd")
const Junctions = preload("res://scripts/simulation/junction_types.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const TransitFleet = preload("res://scripts/ui/transit_fleet.gd")
const PeopleLayer = preload("res://scripts/ui/people_layer.gd")
const BikeLayer = preload("res://scripts/ui/bike_layer.gd")
const Core = preload("res://scripts/cs/traffic/TrafficCore.cs")

const PACE := 2.0 # seconds on the streets (cars, lights, stops) in one of the player's seconds at 1×; the City view multiplies `pace` by the game speed's
const SHOW_WITHIN_M := 3000.0 # camera distance; cars are specks beyond
const ROAD_HEIGHT := 0.16
## The window cars drive in: the ground the camera may see, out to WINDOW_M
## along its rays, and WINDOW_MARGIN_M round that. It moves once the camera
## has moved WINDOW_STEP_M (or turned, or zoomed).
const WINDOW_M := 1500.0
const WINDOW_MARGIN_M := 150.0
const WINDOW_STEP_M := 40.0
## Reading the simulation's flows takes this long a frame at most, once the
## first reading is done; a reading is due every REFRESH_SECONDS of the streets.
const REFRESH_SECONDS := 1.0
const REFRESH_BUDGET_USEC := 800
## Mostly white, greys and black, as on real streets.
const COLORS := [Color("f4f4f1"), Color("f4f4f1"), Color("d5d9dc"), Color("d5d9dc"), Color("8d969c"), Color("8d969c"), Color("3f474d"), Color("3f474d"), Color("3f474d"), Color("b5483f"), Color("3f6f9e"), Color("5d7f63"), Color("d8b25a")]
## Motion blur: the streaks the core draws for cars that moved far in a frame.
const TRAIL_SHADER := """
shader_type spatial;
render_mode cull_disabled, depth_draw_never;
varying float along;
void vertex() {
	along = clamp(VERTEX.x / 2.2, -1.0, 1.0); // the car mesh's length
}
void fragment() {
	ALBEDO = pow(COLOR.rgb, vec3(2.2));
	ROUGHNESS = 0.6;
	// Faint at the tail, where it was; stronger at the car.
	ALPHA = COLOR.a * (0.1 + 0.9 * smoothstep(-1.0, 1.0, along));
}
"""

var core # TrafficCore (C#)
var region
var pace := PACE:
	set(value):
		pace = value
		if core != null:
			core.SetPace(value)
var road_sample: Callable
var local_districts: Dictionary = {}
var lanes # TrafficLanes
var rng := RandomNumberGenerator.new()
var parking = null # ParkedCars: places trips start and end in; null, none
var view_camera: Camera3D # cars drive and park only where it sees; null, everywhere
var fleet: TransitFleet # plans the lines; the core drives them
var people: PeopleLayer
var bikes: BikeLayer
var trails: MultiMeshInstance3D
var last_step_usec := 0

var build_thread: Thread
var wanted_key := 0
var choices_key := 0
var controls_revision := -1
var controls_stop := PackedFloat32Array()
var samples := PackedFloat32Array() # by street (way / 2): flow forward, back, queue forward, back
var sample_cursor := -1 # -1 idle
var sample_wait := 0.0
var read_once := false
var window_key := Transform3D()
var window_size := 0.0
var window := Rect2()
var has_window := false

## The streets' clock (s), whether the counts are right since the cars were
## cleared, and how trips started and ended, for the City view and tests.
var now: float:
	get:
		return core.GetNow()
var fresh: bool:
	get:
		return core.IsFresh()
var count: int:
	get:
		return core.CarCount()
var trip_ends: Dictionary:
	get:
		return core.TripEnds()


func _init() -> void:
	name = "Cars"
	core = Core.new()
	core.SetHost(self)
	core.SetPace(PACE)
	multimesh = MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.use_colors = true
	multimesh.mesh = car_mesh()
	custom_aabb = AABB(Vector3(-50000, -10, -50000), Vector3(100000, 100, 100000))
	trails = MultiMeshInstance3D.new()
	trails.name = "Trails"
	trails.multimesh = MultiMesh.new()
	trails.multimesh.transform_format = MultiMesh.TRANSFORM_3D
	trails.multimesh.use_colors = true
	trails.multimesh.mesh = car_mesh()
	var trail_material := ShaderMaterial.new()
	trail_material.shader = Shader.new()
	trail_material.shader.code = TRAIL_SHADER
	trails.material_override = trail_material
	trails.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	trails.custom_aabb = custom_aabb
	add_child(trails)
	fleet = TransitFleet.new()
	fleet.layer = self
	add_child(fleet)
	people = PeopleLayer.new()
	people.layer = self
	add_child(people)
	bikes = BikeLayer.new()
	bikes.layer = self
	add_child(bikes)
	people.visible = false
	bikes.visible = false
	core.SetMeshes(multimesh, trails.multimesh, fleet.buses.multimesh, fleet.trams.multimesh, people.mesh.multimesh, bikes.mesh.multimesh)


func _exit_tree() -> void:
	_finish_build(true)


## Follow a city's streets: rebuilds the lanes on a worker when `key` changes.
func sync_streets(new_region, city_id: int, reach: Rect2, origin_km: Vector2, key: int) -> void:
	region = new_region
	if build_thread != null and not build_thread.is_alive():
		_finish_build(false)
	if lanes != null:
		var choices: int = hash([lanes.get_instance_id(), region.junction_control_revision, region.junction_controls.size()])
		if choices != choices_key:
			choices_key = choices
			lanes.apply_choices(region.junction_controls, origin_km)
	if key == wanted_key or build_thread != null:
		return
	wanted_key = key
	build_thread = Thread.new()
	build_thread.start(_build_lanes.bind(Lanes.collect(region, city_id, reach), origin_km, Junctions.busy_cells(region, region.cities[city_id]["neighborhood_ids"])), Thread.PRIORITY_LOW)


## On the worker: the lanes, and the same as the core reads them.
static func _build_lanes(streets: Array, origin_km: Vector2, busy: Dictionary) -> Array:
	var built = Lanes.build(streets, origin_km, busy)
	return [built, export_lanes(built)]


func _finish_build(discard: bool) -> void:
	if build_thread == null:
		return
	var built = build_thread.wait_to_finish()
	build_thread = null
	if not discard:
		set_lanes(built)


## Drive on new lanes (TrafficLanes, or [lanes, their export]); cars on streets
## that did not change stay where they are.
func set_lanes(new_lanes) -> void:
	var data: Dictionary
	if new_lanes is Array:
		lanes = new_lanes[0]
		data = new_lanes[1]
	else:
		lanes = new_lanes
		data = export_lanes(lanes)
	core.SetLanes(data)
	controls_revision = lanes.revision
	controls_stop = lanes.way_stop.duplicate()
	samples = PackedFloat32Array()
	samples.resize(lanes.way_from.size() / 2 * 4 + 4)
	sample_cursor = 0
	read_once = false
	has_window = false


func clear_cars() -> void:
	core.ClearCars()
	sample_cursor = -1
	sample_wait = 0.0
	read_once = false


## One frame. `delta` 0 (paused) still fills in and corrects the picture.
func advance(delta: float) -> void:
	if lanes == null or region == null:
		return
	var started: int = Time.get_ticks_usec()
	_sync_controls()
	core.SetParking(parking != null and is_instance_valid(parking))
	_follow_camera()
	# Faster streets read the simulation in fewer frames, so a reading still
	# spans about as much of the streets' time.
	_read_samples(delta, started + int(REFRESH_BUDGET_USEC * clampf(pace / PACE, 1.0, 2.0)))
	core.Advance(delta)
	core.Draw(delta)
	last_step_usec = Time.get_ticks_usec() - started


## Signs, lights (the player's choices) and stop lines (placed with the
## painted lines) change on the same lanes.
func _sync_controls() -> void:
	if lanes.revision == controls_revision and lanes.way_stop == controls_stop:
		return
	controls_revision = lanes.revision
	controls_stop = lanes.way_stop.duplicate()
	core.SetControls(_controls(lanes))


# --- Counts from the simulation -------------------------------------------------

func _read_samples(delta: float, deadline: int) -> void:
	if sample_cursor < 0:
		sample_wait -= minf(delta, 0.1) * pace
		if sample_wait > 0.0 or (delta <= 0.0 and read_once):
			return
		sample_cursor = 0
	var ways: int = lanes.way_from.size()
	while sample_cursor < ways:
		_read_street(sample_cursor)
		sample_cursor += 2
		if read_once and Time.get_ticks_usec() > deadline:
			return
	sample_cursor = -1
	sample_wait = REFRESH_SECONDS
	read_once = true
	core.SetSamples(samples)


## A street's cars an hour and cars standing, both ways, into `samples`.
func _read_street(way: int) -> void:
	var source: Array = lanes.sources[lanes.way_source[way]]
	var sample := Vector4.ZERO
	if source[0] == 0:
		var index: int = source[1]
		if index < region.road_links.size() and region.road_links[index].id == source[2]:
			sample = road_sample.call(index, region.road_links[index])
			if not (is_finite(sample.x) and is_finite(sample.y) and is_finite(sample.z) and is_finite(sample.w)):
				sample = Vector4.ZERO
	else:
		var record: Dictionary = local_districts.get(source[1], {})
		if not record.is_empty() and int(source[2]) < record.queues.size():
			var rate: Vector2 = LocalTraffic.edge_rate(record, source[2])
			var standing: Vector2 = record.queues[source[2]]
			sample = Vector4(minf(rate.x, record.capacity), minf(rate.y, record.capacity), standing.x, standing.y)
	var at: int = way / 2 * 4
	samples[at] = sample.x
	samples[at + 1] = sample.y
	samples[at + 2] = sample.z
	samples[at + 3] = sample.w


## Seconds the cars through a junction wait there on average, in the traffic of
## the moment; -1 without any.
func node_wait(node: int) -> float:
	return core.NodeWait(node)


func expected(way: int) -> float:
	return core.Expected(way)


func expected_total() -> float:
	return core.ExpectedTotal()


# --- The camera -----------------------------------------------------------------

## Tells the core what the camera sees, and moves the window with it: the
## ground it may see within WINDOW_M, and WINDOW_MARGIN_M round that.
func _follow_camera() -> void:
	if view_camera == null or not is_instance_valid(view_camera) or not view_camera.is_inside_tree():
		core.SetCamera(false, Vector3.ZERO, [] as Array[Plane], false, 0.0, Rect2())
		has_window = false
		return
	var eye: Transform3D = view_camera.global_transform
	if not has_window or eye.origin.distance_to(window_key.origin) >= WINDOW_STEP_M or eye.basis.z.dot(window_key.basis.z) <= 0.995 or not is_equal_approx(view_camera.size, window_size):
		window_key = eye
		window_size = view_camera.size
		window = _ground()
		has_window = true
	core.SetCamera(true, eye.origin, view_camera.get_frustum(), view_camera.projection == Camera3D.PROJECTION_ORTHOGONAL, view_camera.size, window)


## Where the camera's corner rays meet the road, or WINDOW_M along them where
## they don't (above the horizon or far), with the margin.
func _ground() -> Rect2:
	var eye: Vector3 = view_camera.global_position
	var screen: Rect2 = view_camera.get_viewport().get_visible_rect()
	var ground := Rect2(Vector2(eye.x, eye.z), Vector2.ZERO)
	for corner in [screen.position, Vector2(screen.end.x, screen.position.y), screen.end, Vector2(screen.position.x, screen.end.y), screen.get_center()]:
		var from: Vector3 = view_camera.project_ray_origin(corner)
		var along: Vector3 = view_camera.project_ray_normal(corner)
		var at: Vector3
		if along.y < -0.0001 and (ROAD_HEIGHT - from.y) / along.y < WINDOW_M:
			at = from + along * ((ROAD_HEIGHT - from.y) / along.y)
		else:
			var flat := Vector2(along.x, along.z)
			flat = flat.normalized() if flat.length() > 0.0001 else Vector2.ZERO
			at = from + Vector3(flat.x, 0.0, flat.y) * WINDOW_M
		ground = ground.expand(Vector2(at.x, at.z))
	return ground.grow(WINDOW_MARGIN_M)


# --- People and cyclists ----------------------------------------------------------

## Where people walk and cycle, once the crosswalks are painted.
func set_footways(footways, districts: int) -> void:
	people.ways = footways
	core.SetFootways(export_footways(footways) if footways != null else {}, districts)


## People and bikes come and go with the camera's height.
func show_people(on: bool) -> void:
	people.visible = on
	bikes.visible = on
	core.ShowPeople(on)


# --- Parked cars, for the core ------------------------------------------------------

func _track(way: int, lane: int):
	var list: Array = lanes.way_transit[way] if lane >= Lanes.TRANSIT_LANE else lanes.way_tracks[way]
	for track in list:
		if track.lane == lane:
			return track
	return null


func _parking_on() -> bool:
	return parking != null and is_instance_valid(parking)


func p_find_near(way: int, lane: int, from_s: float, to_s: float, free: bool) -> Dictionary:
	var track = _track(way, lane)
	return parking.find_near(track, from_s, to_s, free, rng) if _parking_on() and track != null else {}


func p_take(spot: Dictionary) -> Color:
	return parking.take(spot) if _parking_on() else COLORS[0]


func p_put(spot: Dictionary, color: Color) -> bool:
	return _parking_on() and parking.put(spot, color)


func p_release(spot: Dictionary) -> void:
	if _parking_on():
		parking.release(spot)


func p_release_all() -> void:
	if _parking_on():
		parking.release_all()


func p_need() -> Dictionary:
	return parking.need(rng) if _parking_on() else {}


func p_unreachable(spot: Dictionary) -> void:
	if _parking_on():
		parking.unreachable(spot)


func p_mouth_on(way: int, lane: int, route: Array) -> Vector3:
	var track = _track(way, lane)
	return parking.mouth_on(track, route) if _parking_on() and track != null else Vector3(0, 0, -1)


func p_path_in(route: Array, mouth: int, centre: Vector2) -> PackedVector2Array:
	return parking.path_in(route, mouth, centre)


func p_is_drive(route: Array) -> bool:
	return parking.is_drive(route)


func p_mouth_reach() -> float:
	return parking.MOUTH_REACH_M if _parking_on() else 16.0


# --- What the core reads ------------------------------------------------------------

## The lanes as the core reads them (Net.From): flat arrays, lanes by way.
static func export_lanes(source) -> Dictionary:
	var node_in: Array = []
	var node_out: Array = []
	for list in source.node_in:
		node_in.append(PackedInt32Array(list))
	for list in source.node_out:
		node_out.append(PackedInt32Array(list))
	var ways: int = source.way_from.size()
	var edge := PackedFloat32Array()
	var highway := PackedByteArray()
	edge.resize(ways)
	highway.resize(ways)
	var points := PackedVector2Array()
	var starts := PackedInt32Array([0])
	var track_way := PackedInt32Array()
	var track_lane := PackedInt32Array()
	var track_offset := PackedFloat32Array()
	var track_kind := PackedByteArray()
	var track_key := PackedStringArray()
	for way in range(ways):
		edge[way] = BikeLayer.edge(source, way)
		highway[way] = 1 if source.way_class[way] == Roads.HIGHWAY else 0
		var tracks: Array = source.way_tracks[way]
		if way < source.way_transit.size():
			tracks = tracks + source.way_transit[way]
		for track in tracks:
			points.append_array(track.points)
			starts.append(points.size())
			track_way.append(way)
			track_lane.append(track.lane)
			track_offset.append(track.offset)
			track_kind.append(2 if track.kind == Section.TRAM else (1 if track.kind == Section.BUS else 0))
			track_key.append(track.key)
	var result := {
		"node_points": source.node_points, "node_in": node_in, "node_out": node_out,
		"way_from": source.way_from, "way_to": source.way_to, "way_source": source.way_source,
		"way_speed": source.way_speed, "way_length": source.way_length, "way_edge": edge,
		"way_pocket": source.way_pocket, "way_no_cars": source.way_no_cars, "way_highway": highway,
		"track_points": points, "track_start": starts, "track_way": track_way, "track_lane": track_lane,
		"track_offset": track_offset, "track_kind": track_kind, "track_key": track_key,
	}
	result.merge(_controls(source))
	return result


static func _controls(source) -> Dictionary:
	return {"way_control": source.way_control, "way_phase": source.way_phase, "node_offset": source.node_offset, "way_stop": source.way_stop}


## The sidewalks and crosswalks as the core reads them (Footpaths.From).
static func export_footways(footways) -> Dictionary:
	var index: Dictionary = {}
	var points := PackedVector2Array()
	var starts := PackedInt32Array([0])
	var corners := PackedInt32Array()
	var ways := PackedInt32Array()
	var districts := PackedInt32Array()
	var nodes := PackedInt32Array()
	var weights := PackedFloat32Array()
	var keys := PackedStringArray()
	var ways_in: Array = []
	var ways_out: Array = []
	var exits: Array = []
	for walk in footways.walks:
		index[walk] = ways.size()
		points.append_array(walk.points)
		starts.append(points.size())
		corners.append(walk.corners.x)
		corners.append(walk.corners.y)
		ways.append(walk.way)
		districts.append(walk.district)
		nodes.append(walk.node)
		weights.append(walk.weight)
		keys.append(walk.key)
		ways_in.append(PackedInt32Array(walk.ways_in))
		ways_out.append(PackedInt32Array(walk.ways_out))
		exits.append(walk.exits)
	var corner_walks: Array = []
	for list in footways.corner_walks:
		var found := PackedInt32Array()
		for walk in list:
			found.append(index[walk])
		corner_walks.append(found)
	var crossings: Dictionary = {}
	for key in footways.crossings:
		crossings[int(key)] = index[footways.crossings[key]]
	return {
		"walk_points": points, "walk_start": starts, "walk_corners": corners, "walk_way": ways,
		"walk_district": districts, "walk_node": nodes, "walk_weight": weights, "walk_key": keys,
		"walk_ways_in": ways_in, "walk_ways_out": ways_out, "walk_exits": exits,
		"corner_walks": corner_walks, "crossings": crossings,
	}


# --- Meshes -----------------------------------------------------------------------

## A low-poly car along +x: body in the car's colour, dark glass, lighter roof.
static func car_mesh() -> ArrayMesh:
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	_box(tool, Vector3(-2.2, 0.25, -0.9), Vector3(2.2, 0.85, 0.9), 0.0, Color.WHITE)
	_box(tool, Vector3(-1.6, 0.85, -0.8), Vector3(0.9, 1.35, 0.8), 0.35, Color(0.2, 0.24, 0.28))
	_box(tool, Vector3(-1.2, 1.35, -0.62), Vector3(0.5, 1.43, 0.62), 0.0, Color.WHITE)
	for x in [-1.35, 1.35]:
		_box(tool, Vector3(x - 0.33, 0.0, -0.93), Vector3(x + 0.33, 0.6, 0.93), 0.0, Color(0.12, 0.12, 0.13))
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.vertex_color_is_srgb = true
	material.roughness = 0.6
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	tool.set_material(material)
	return tool.commit()


## A box whose top is drawn in by `taper` along x.
static func _box(tool: SurfaceTool, low: Vector3, high: Vector3, taper: float, color: Color) -> void:
	var corner := func(x: int, y: int, z: int) -> Vector3:
		var inset: float = taper * y * (1.0 if x == 0 else -1.0)
		return Vector3((high.x if x else low.x) + inset, high.y if y else low.y, high.z if z else low.z)
	var faces: Array = [
		[[0, 1, 0], [1, 1, 0], [1, 1, 1], [0, 1, 1]],
		[[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0]],
		[[0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1]],
		[[0, 0, 0], [0, 0, 1], [0, 1, 1], [0, 1, 0]],
		[[1, 0, 0], [1, 0, 1], [1, 1, 1], [1, 1, 0]],
	]
	var middle: Vector3 = (low + high) * 0.5
	for face in faces:
		var p: Array = face.map(func(c: Array) -> Vector3: return corner.call(c[0], c[1], c[2]))
		var normal: Vector3 = (p[1] - p[0]).cross(p[2] - p[0]).normalized()
		if normal.dot((p[0] + p[2]) * 0.5 - middle) < 0.0:
			normal = -normal
		for index in [0, 1, 2, 0, 2, 3]:
			tool.set_color(color)
			tool.set_normal(normal)
			tool.add_vertex(p[index])
