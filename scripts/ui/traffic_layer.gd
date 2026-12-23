extends MultiMeshInstance3D
## Animated cars in the City view, as many as the simulation has: each street
## carries its simulated cars per hour at its free speed, plus its queue. For a
## livelier picture the streets run at PACE times real speed. Only a picture: the
## simulation never reads the cars back.
##
## Cars have no trips. At each junction a car picks its way out by the simulated
## flows (TrafficLanes.turns); where more cars leave a junction than reach it,
## trips start, and the other way round they end. Cars drive at street speed
## whatever the game speed (a minute of game time is not a minute of driving);
## the counts follow the clock.
##
## At junctions cars follow the signs and lights (TrafficLanes.way_control):
## they stop at a red light or stop sign, give way to the bigger road and to
## oncoming traffic when turning left, and take turns at all-way stops. A car
## that may go is committed (car_go) and the others keep out of its path.
##
## Trips start from parked cars and end in free places (ParkedCars): a car
## pulls out of a kerbside bay, a lot or a garage onto its lane, and at the
## end of its trip pulls into one, where it is parked. Without one near,
## a car fades in or out on the street.
##
## Where the simulation has a queue, the street's end lets cars through only at
## the simulated rate, so cars stand in line; a queue longer than its street
## carries on into the streets that feed it.

const Lanes = preload("res://scripts/simulation/traffic_lanes.gd")
const LocalTraffic = preload("res://scripts/simulation/local_street_traffic.gd")
const Junctions = preload("res://scripts/simulation/junction_types.gd")
const TransitFleet = preload("res://scripts/ui/transit_fleet.gd")
const PeopleLayer = preload("res://scripts/ui/people_layer.gd")
const BikeLayer = preload("res://scripts/ui/bike_layer.gd")
const ParkedCarsSpots = preload("res://scripts/ui/parked_car_spots.gd")

const PACE := 2.0 # seconds on the streets (cars, lights, stops) in one of the player's seconds at 1×; the City view multiplies `pace` by the game speed's
const STEP_SECONDS := 0.1 # at most, of the streets' time (twice that at the fastest streets)
## The streets' seconds one frame runs at most: 4/3, or two frames' worth at
## 30 fps where the streets run faster still. A slow frame at speed runs the
## streets slower for a moment rather than making the next frame longer.
const MAX_FRAME_STREET_SECONDS := 4.0 / 3.0
## Steps one frame takes at most: where the streets run so fast that their
## time in a frame needs more, the steps grow instead (at 100× about 0.8 s;
## the motion blur draws the way each car went in between).
const MAX_STEPS_A_FRAME := 4
## Notes each moving car's place after a step, for its streak.
func _trace_cars() -> void:
	for track in active:
		var points: PackedVector2Array = track.points
		var stations: PackedFloat32Array = track.stations
		for id in track.cars:
			if car_ride[id] >= 0 or car_move[id] != 0 or car_speed[id] < 0.5:
				continue
			var s: float = clampf(car_s[id], 0.0, track.length)
			var index: int = clampi(stations.bsearch(s), 1, points.size() - 1)
			var a: Vector2 = points[index - 1]
			var at: Vector2 = a + (points[index] - a) * ((s - stations[index - 1]) / maxf(0.001, stations[index] - stations[index - 1]))
			var way: PackedVector2Array = car_way.get(id, PackedVector2Array())
			way.append(at)
			car_way[id] = way


## Motion blur: a car that moved further than this since the last frame (m)
## leaves a see-through streak along the way it went (its place after each
## step), fading towards where it was, fully drawn at TRAIL_FULL_M and beyond
## (TRAIL_ALPHA). At 20× a car moves about 9 m a frame, at 100× about 45 m.
const TRAIL_FROM_M := 2.0
const TRAIL_FULL_M := 9.0
const TRAIL_ALPHA := 0.5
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
const MAX_CARS := 2000
const SHOW_WITHIN_M := 3000.0 # camera distance; cars are specks beyond
## Cars drive only on streets the camera may see within this (m), and this
## much beyond its edges (m): how many there are follows the view, not the
## size of the town. Cars come into it from streets outside, where they
## start out of sight at its edge, and leave it the same way.
const WINDOW_M := 1500.0
const WINDOW_MARGIN_M := 150.0
## The camera moves this far (m) before the window follows it.
const WINDOW_STEP_M := 40.0
const SPACING_M := 7.0 # centre to centre in a standing queue
const CAR_FRONT := 2.8 # from a car's middle to the line it waits at (TrafficLanes.CAR_FRONT_M)
const START_M := 10.0 # trips start this far into a street, past its crosswalk
const ZONE_M := 2.6 # a car's middle stays this far out of a stretch a tram holds
const CLOSE_M := 4.8 # ... from the rear of the one ahead to the next one's centre
const GAP_SECONDS := 5.0 # room a car wants in the traffic it gives way to...
const SHORT_GAP_SECONDS := 2.5 # ... and what it makes do with after half a minute
const COMFORT_BRAKING := 2.45
const ACCELERATION := 2.5
const HEAVY_ACCELERATION := 1.4 # buses and trams
const BRAKING := 3.5
const FADE_SECONDS := 0.5
const OVERHANG_M := 4.0 # of a bus or tram may be left on a junction in a queue
const LET_IN_SECONDS := 15.0 # others let a bus or tram in that has waited this long
## Seconds of the streets' time between reading the simulation and putting
## the count of cars right: the same at every game speed (in real seconds it
## would let cars pile up between corrections when the streets run fast).
const REFRESH_SECONDS := 1.0
const REFRESH_BUDGET_USEC := 800
const ROAD_HEIGHT := 0.16
## Parked cars in sight follow the simulation by traffic: this often (s of
## the streets' time) a car is sent to park in a pool short of one, from
## out of sight, or one pulls out of a pool with too many.
const SERVE_SECONDS := 0.2
## A sent car's route is looked for among this many ways at most.
const ROUTE_SEARCH := 4000
const LANE_CELL_M := 40.0

## Driving in a parking lot (m/s), forwards and backing out.
const YARD_SPEED := 3.5
const BACK_SPEED := 1.5
## A car leaving a lot gives up waiting for a gap after this (s).
const YARD_PATIENCE := 30.0
## Cars leave the lane this far (m) before a lot's mouth and join it as far
## past it, turning as they go.
const TURN_M := 5.0
## Corners of a car's way in a lot are rounded over this far (m) each side.
const YARD_TURN_M := 3.0
## A car backing off a house's drive swings this far (m) up the lane.
const DRIVE_SWING_M := 4.5
## Nobody backs out of a drive this near (m) a junction's stop line: the
## queue there would wait on it.
const DRIVE_JUNCTION_M := 12.0
## The lane is held this far (m) behind where its rear swings to.
const HOLD_REAR_M := 3.5
## In a lot, cars keep this far (m) right of the driveway's and aisles' middle.
const LOT_LANE_M := 1.6
## Pulling out of or into a place: at most this fast (m/s), over this much
## of the lane per metre the place is off it, within these bounds (m).
const PULL_SPEED := 4.5
const PULL_STRETCH := 2.2
const PULL_MIN_M := 9.0
const PULL_MAX_M := 45.0
## Places this close to a lane's ends (m, past its stop line) are left to
## cars that are not turning or crossing there.
const PULL_CLEAR_M := 12.0
## Mostly white, greys and black, as on real streets.
const COLORS := [Color("f4f4f1"), Color("f4f4f1"), Color("d5d9dc"), Color("d5d9dc"), Color("8d969c"), Color("8d969c"), Color("3f474d"), Color("3f474d"), Color("3f474d"), Color("b5483f"), Color("3f6f9e"), Color("5d7f63"), Color("d8b25a")]

var region
var pace := PACE
## (link index, link) -> Vector4(served x, served y, queue x, queue y); x is INF
## without data. The map's _road_sample in the game.
var road_sample: Callable
var local_districts: Dictionary = {}
var lanes # TrafficLanes
var rng := RandomNumberGenerator.new()

var build_thread: Thread
var build_key := 0
var wanted_key := 0
var choices_key := 0

# Per way, from the simulation.
var flow := PackedFloat32Array()
var queue := PackedFloat32Array() # cars standing, after spilling back
var raw_queue := PackedFloat32Array()
var next_release := PackedFloat32Array()
var way_count := PackedInt32Array()
# Per node: turn rows, the flows they were made for, and trips starting per second.
var node_turns: Array = []
var node_flows: Array = []
var node_starts := PackedFloat32Array()
var starts_total := 0.0
var refresh_cursor := -1 # -1 idle; sources, then nodes
var refresh_wait := 0.0 # of the streets' time
var since_correction := 0.0 # streets' seconds since the count was last put right
var fresh := false # a refresh completed since the cars were cleared
var now := 0.0

# Per car; freed ids are reused.
var car_track: Array = []
var car_next: Array = [] # the Track after this one, null: ends its trip there
var car_decided := PackedByteArray()
var car_s := PackedFloat32Array()
var car_speed := PackedFloat32Array()
var car_pace := PackedFloat32Array()
var car_size := PackedFloat32Array() # grows in, shrinks out
var car_leaving := PackedByteArray()
var car_wait := PackedFloat32Array()
var car_go := PackedByteArray() # cleared to enter the junction ahead
var car_halted := PackedFloat32Array() # when it came to a stop at the line; -1 not yet
var car_color := PackedInt32Array()
var car_tail := PackedFloat32Array() # from its place back to its rear
var car_plan := PackedInt32Array() # the way it will take at the end of its lane; -1 not settled, -2 none
var car_ride := PackedInt32Array() # a bus or tram: its number in the fleet; -1 a car
var parking = null # ParkedCars: places trips start and end in; null, none
var view_camera: Camera3D # trips pull out and park only where it sees; null, everywhere
## Streets inside the window (1) or not (0); empty: every street (no camera).
var way_live := PackedByteArray()
var way_box: Array[Rect2] = [] # each street's lanes' bounds (m)
var window_key := Transform3D()
var window_size := 0.0
var car_route: Array = [] # cars sent to park: the ways still to take, the last beside their place
var lane_cells: Dictionary = {} # cell -> ways whose kerbside lane passes (for finding a place's lane)
var lane_cells_for = null # the lanes they were found for
var serve_wait := 0.0
## Cars driving in parking lots, off the lanes: {path (m), stations, s,
## speed, color, spot, out (leaving: joins `track` at `anchor`), back (m of
## the path driven in reverse, backing out of the stall), wait, size}.
var yards: Array = []
## Lanes cars back across off houses' drives: track -> [Vector2(from s,
## to s)]; cars on them stop before.
var lane_holds: Dictionary = {}
var car_move := PackedByteArray() # 0 on its lane; 1 pulling out of a place; 2 pulling into one; 3 turning into a parking lot
var car_anchor := PackedFloat32Array() # where on the lane the pull starts (1) or ends (2)
var car_span := PackedFloat32Array() # the length of lane the pull takes
var car_offset := PackedVector2Array() # from the lane at the anchor to the place
var car_facing := PackedVector2Array() # the car's heading in the place
var car_spot: Array = [] # pulling in: the place (ParkedCars.find_near)
## Trips started and ended in places (by kind: bay, stall, door) and out of
## or into nothing, since the cars were cleared.
var trip_ends: Dictionary = {"out": [0, 0, 0], "in": [0, 0, 0], "appeared": 0, "faded": 0, "sent": 0, "no_way": 0}
var let_in: Dictionary = {} # junction -> the bus or tram the others let in
var let_in_full: Dictionary = {} # ... whether it waits for room in the street beyond
var fleet: TransitFleet # not in `count` and way_count: those are cars
var people: PeopleLayer
var bikes: BikeLayer # they have ids of their own among the cars'
var free_ids: Array[int] = []
var count := 0
var active: Array = [] # Tracks with cars
var buffer := PackedFloat32Array()
var last_step_usec := 0
## Motion blur (TRAIL_*): the streaks, and each car's place when last drawn.
var trails: MultiMeshInstance3D
var trail_buffer := PackedFloat32Array()
var car_was := PackedVector2Array()
var car_drawn := PackedInt32Array() # the drawing it was last in; -1 none
var drawing := 0
## Each car's places after the steps of this frame, for its streak: id ->
## PackedVector2Array (only while the streets run fast enough to streak).
var car_way: Dictionary = {}


func _init() -> void:
	name = "Cars"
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
	build_key = key
	build_thread = Thread.new()
	build_thread.start(Lanes.build.bind(Lanes.collect(region, city_id, reach), origin_km, Junctions.busy_cells(region, region.cities[city_id]["neighborhood_ids"])), Thread.PRIORITY_LOW)


func _finish_build(discard: bool) -> void:
	if build_thread == null:
		return
	var built = build_thread.wait_to_finish()
	build_thread = null
	if not discard:
		set_lanes(built)


## Drive on new lanes; cars on streets that did not change stay where they are.
func set_lanes(new_lanes) -> void:
	fleet.recall()
	bikes.clear()
	bikes.set_ways(null)
	people.ready_to_walk = false # until the sidewalks are laid out again
	var staying: Dictionary = {}
	for track in active:
		if track.target == null:
			staying[track.key] = track
	lanes = new_lanes
	way_live = PackedByteArray()
	way_box.clear()
	for tracks in lanes.way_tracks:
		var box := Rect2()
		var first := true
		for track in tracks:
			for point in track.points:
				box = Rect2(point, Vector2.ZERO) if first else box.expand(point)
				first = false
		way_box.append(box)
	_sweeps.clear()
	let_in.clear()
	active = []
	var ways: int = lanes.way_from.size()
	way_count = PackedInt32Array()
	for field in [flow, queue, raw_queue, next_release]:
		field.clear()
	way_count.resize(ways)
	flow.resize(ways)
	queue.resize(ways)
	raw_queue.resize(ways)
	next_release.resize(ways)
	var kept: Dictionary = {}
	for tracks in lanes.way_tracks:
		for track in tracks:
			var old = staying.get(track.key)
			if old == null or absf(old.length - track.length) > 1.0:
				continue
			for id in old.cars:
				car_track[id] = track
				car_decided[id] = 0
				car_next[id] = null
				car_go[id] = 0
				car_halted[id] = -1.0
				kept[id] = true
				track.cars.append(id)
				way_count[track.way] += 1
			_activate(track)
	for id in range(car_track.size()):
		if car_track[id] != null and not kept.has(id):
			car_track[id] = null
			car_next[id] = null
			free_ids.append(id)
			count -= 1
	var nodes: int = lanes.node_points.size()
	node_turns = []
	node_turns.resize(nodes)
	node_flows = []
	node_flows.resize(nodes)
	node_starts = PackedFloat32Array()
	node_starts.resize(nodes)
	starts_total = 0.0
	refresh_cursor = 0
	fresh = false


func clear_cars() -> void:
	fleet.recall()
	bikes.clear()
	people.clear()
	for track in active:
		track.cars.clear()
		track.active = false
	active.clear()
	way_count.fill(0)
	car_track.clear()
	car_next.clear()
	free_ids.clear()
	for field in [car_decided, car_s, car_speed, car_pace, car_size, car_leaving, car_wait, car_go, car_halted, car_color, car_tail, car_ride, car_plan, car_move, car_anchor, car_span, car_offset, car_facing, car_was, car_drawn]:
		field.clear()
	car_spot.clear()
	car_route.clear()
	yards.clear()
	lane_holds.clear()
	if parking != null and is_instance_valid(parking):
		parking.release_all()
	count = 0
	let_in.clear()
	fresh = false
	refresh_wait = 0.0


## One frame. `delta` 0 (paused) still fills in and corrects the picture.
func advance(delta: float) -> void:
	if lanes == null or region == null:
		return
	var started: int = Time.get_ticks_usec()
	_follow_camera()
	# Faster streets read the simulation in fewer frames, so a reading still
	# spans about as much of the streets' time.
	_refresh(delta, started + int(REFRESH_BUDGET_USEC * clampf(pace / PACE, 1.0, 2.0)))
	if fresh:
		var remaining: float = minf(minf(delta, 0.1) * pace, maxf(MAX_FRAME_STREET_SECONDS, pace / 30.0))
		var step_seconds: float = maxf(STEP_SECONDS * clampf(pace / (PACE * 10.0), 1.0, 2.0), remaining / MAX_STEPS_A_FRAME)
		var steps: int = maxi(1, ceili(remaining / step_seconds - 0.001))
		var tracing: bool = remaining > 0.25 # fast enough to streak (about 10× and up)
		since_correction += remaining
		for _step in range(steps):
			now += remaining / steps
			_start_trips(remaining / steps)
			_serve_parking(remaining / steps)
			fleet.set_off(remaining / steps)
			_drive(remaining / steps)
			_drive_yards(remaining / steps)
			if tracing and _step < steps - 1:
				_trace_cars()
			if people.visible:
				people.step(remaining / steps)
				bikes.step(remaining / steps)
	_draw_cars()
	fleet.draw()
	if people.visible:
		people.draw(delta * pace)
		bikes.draw(delta * pace)
	last_step_usec = Time.get_ticks_usec() - started


# --- Counts from the simulation -------------------------------------------------

func _refresh(delta: float, deadline: int) -> void:
	refresh_wait -= minf(delta, 0.1) * pace
	if refresh_cursor < 0:
		if refresh_wait > 0.0 or (delta <= 0.0 and fresh):
			return
		refresh_cursor = 0
	var ways: int = lanes.way_from.size()
	var nodes: int = lanes.node_points.size()
	while refresh_cursor < ways:
		_read_street(refresh_cursor)
		refresh_cursor += 2
		if fresh and Time.get_ticks_usec() > deadline:
			return
	while refresh_cursor < ways + nodes:
		_read_node(refresh_cursor - ways)
		refresh_cursor += 1
		if fresh and Time.get_ticks_usec() > deadline:
			return
	if fresh and Time.get_ticks_usec() > deadline - REFRESH_BUDGET_USEC / 2:
		return # the recount takes a frame of its own
	refresh_cursor = -1
	refresh_wait = REFRESH_SECONDS
	_spill_queues()
	if not fresh:
		fleet.set_off(0.0, true)
	_drop_outside()
	_correct_counts(not fresh and count == 0) # new lanes keep their cars
	fresh = true


func _read_street(way: int) -> void:
	var source: Array = lanes.sources[lanes.way_source[way]]
	var sample := Vector4.ZERO
	if source[0] == 0:
		var index: int = source[1]
		if index < region.road_links.size() and region.road_links[index].id == source[2]:
			sample = road_sample.call(index, region.road_links[index])
			if not is_finite(sample.x):
				sample = Vector4.ZERO
	else:
		var record: Dictionary = local_districts.get(source[1], {})
		if not record.is_empty() and int(source[2]) < record.queues.size():
			var rate: Vector2 = LocalTraffic.edge_rate(record, source[2])
			var standing: Vector2 = record.queues[source[2]]
			sample = Vector4(minf(rate.x, record.capacity), minf(rate.y, record.capacity), standing.x, standing.y)
	for direction in range(2):
		flow[way + direction] = maxf(0.0, sample[direction])
		# A road split at junctions has one queue, at its far end.
		var node: int = lanes.way_to[way + direction]
		var last := true
		for other in lanes.node_out[node]:
			if other != way + direction and other % 2 == direction and lanes.way_source[other] == lanes.way_source[way]:
				last = false
		raw_queue[way + direction] = maxf(0.0, sample[2 + direction]) if last else 0.0


func _read_node(node: int) -> void:
	var flows := PackedFloat32Array()
	for way in lanes.node_in[node]:
		flows.append(flow[way])
	for way in lanes.node_out[node]:
		flows.append(flow[way])
	if node_flows[node] == flows:
		return
	node_flows[node] = flows
	var rows: Array = lanes.turns(node, flow)
	node_turns[node] = rows
	if not way_live.is_empty():
		# At the window's edge the cars coming from streets outside it start
		# here; nothing starts onto streets outside it.
		var leaving: Array = lanes.node_out[node]
		var start_row: PackedFloat32Array = rows[-1].duplicate()
		for row in range(lanes.node_in[node].size()):
			if not _live(lanes.node_in[node][row]):
				for column in range(leaving.size()):
					start_row[column] += rows[row][column]
		for column in range(leaving.size()):
			if not _live(leaving[column]):
				start_row[column] = 0.0
		start_row[leaving.size()] = 0.0
		rows[-1] = start_row
	var starts := 0.0
	for value in rows[-1]:
		starts += value / 3600.0
	starts_total += starts - node_starts[node]
	node_starts[node] = starts


func _live(way: int) -> bool:
	return way_live.is_empty() or way_live[way] == 1


## Moves the window with the camera: the streets it may see within WINDOW_M,
## and WINDOW_MARGIN_M round them. Streets coming into it or leaving it have
## their junctions read again.
func _follow_camera() -> void:
	if lanes == null or view_camera == null or not is_instance_valid(view_camera) or not view_camera.is_inside_tree():
		if not way_live.is_empty():
			way_live = PackedByteArray()
			_reread_nodes()
		return
	var eye: Transform3D = view_camera.global_transform
	if not way_live.is_empty() and eye.origin.distance_to(window_key.origin) < WINDOW_STEP_M and eye.basis.z.dot(window_key.basis.z) > 0.995 and is_equal_approx(view_camera.size, window_size):
		return
	window_key = eye
	window_size = view_camera.size
	# The ground the camera may see: where its corner rays meet the road,
	# or WINDOW_M along them where they don't (above the horizon or far).
	var screen: Rect2 = view_camera.get_viewport().get_visible_rect()
	var ground := Rect2(Vector2(eye.origin.x, eye.origin.z), Vector2.ZERO)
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
	ground = ground.grow(WINDOW_MARGIN_M)
	var was: PackedByteArray = way_live
	way_live = PackedByteArray()
	way_live.resize(way_box.size())
	for way in range(way_box.size()):
		way_live[way] = 1 if ground.intersects(way_box[way], true) else 0
	if was.size() != way_live.size():
		_reread_nodes()
		return
	for way in range(way_live.size()):
		if was[way] != way_live[way]:
			for node in [lanes.way_from[way], lanes.way_to[way]]:
				if node < node_flows.size():
					node_flows[node] = PackedFloat32Array()


## Every junction is read again at the next reading.
func _reread_nodes() -> void:
	for node in range(node_flows.size()):
		node_flows[node] = PackedFloat32Array()


## Cars on streets outside the window go where nobody sees them.
func _drop_outside() -> void:
	if way_live.is_empty():
		return
	for track in active:
		if _live(track.way) or _seen(track):
			continue
		for at in range(track.cars.size() - 1, -1, -1):
			var id: int = track.cars[at]
			if car_ride[id] < 0 and car_move[id] == 0 and car_spot[id] == null:
				_remove_car(track, id)


func _storage(way: int) -> float:
	var result := 0.0
	for track in lanes.way_tracks[way]:
		result += floorf(track.length / SPACING_M) + 1.0
	return result


## A queue longer than its street stands in the streets feeding it.
func _spill_queues() -> void:
	queue = raw_queue.duplicate()
	var open: Array = []
	for way in range(queue.size()):
		if queue[way] > 0.5:
			open.append(way)
	var steps := 0
	while not open.is_empty() and steps < 400:
		steps += 1
		var way: int = open.pop_front()
		var room: float = _storage(way)
		var excess: float = queue[way] - room
		if excess < 0.5:
			continue
		queue[way] = room
		var node: int = lanes.way_from[way]
		var rows: Array = node_turns[node]
		var column: int = lanes.node_out[node].find(way)
		var feeding := 0.0
		for row in range(rows.size() - 1):
			feeding += rows[row][column]
		if feeding <= 0.0:
			continue
		for row in range(rows.size() - 1):
			var share: float = excess * rows[row][column] / feeding
			if share > 0.5:
				var upstream: int = lanes.node_in[node][row]
				queue[upstream] += share
				open.append(upstream)


## Cars on a way: those driving along it or waiting their turn at its end,
## and its queue.
func expected(way: int) -> float:
	if flow[way] <= 0.0 and queue[way] <= 0.0 or not _live(way):
		return 0.0
	var seconds: float = lanes.way_length[way] / lanes.way_speed[way] + _wait(way)
	return minf(_storage(way), flow[way] / 3600.0 * seconds + queue[way])


## Seconds the cars through a junction wait there on average, in the traffic of
## the moment; -1 without any.
func node_wait(node: int) -> float:
	var cars := 0.0
	var seconds := 0.0
	for way in lanes.node_in[node]:
		cars += flow[way]
		seconds += flow[way] * _wait(way)
	return seconds / cars if cars > 0.0 else -1.0


## Seconds a car waits at the end of a way.
func _wait(way: int) -> float:
	var traffic := 0.0
	for rival in lanes.rivals(way):
		traffic += flow[rival]
	return Lanes.wait_seconds(lanes.way_control[way], lanes.way_phase[way], traffic)


func expected_total() -> float:
	var result := 0.0
	for way in range(flow.size()):
		result += expected(way)
	return result


## Flows keep the counts right by themselves; this catches up when the clock
## outruns the cars (fast game speeds, a jump in time) and fills queues.
func _correct_counts(everything: bool) -> void:
	var targets := PackedFloat32Array()
	targets.resize(flow.size())
	var total := 0.0
	for way in range(targets.size()):
		targets[way] = expected(way)
		total += targets[way]
	var scale: float = minf(1.0, MAX_CARS / maxf(1.0, total))
	var missing: Array = []
	var missing_sum := 0.0
	var surplus: Array = []
	var free_total := 0.0
	var free_count := 0
	for way in range(targets.size()):
		var target: float = targets[way] * scale
		if everything:
			for _car in range(_poisson(target) if queue[way] < 0.5 else roundi(target)):
				_place(way, queue[way] >= 0.5)
			continue
		if queue[way] >= 0.5:
			for _car in range(mini(6, roundi(target) - way_count[way])):
				_place(way, true)
			continue
		free_total += target
		free_count += way_count[way]
		if target > way_count[way]:
			missing_sum += target - way_count[way]
			missing.append([way, missing_sum])
		elif way_count[way] > target + 1.0:
			surplus.append(way)
	if everything:
		return
	var slack: float = 2.0 * sqrt(free_total) + 1.0
	var error: float = free_total - free_count
	# Half the error each REFRESH_SECONDS of the streets' time; all of it
	# where longer went by (a busy frame, fast streets).
	var gain: float = clampf(0.5 * since_correction / REFRESH_SECONDS, 0.5, 1.0)
	since_correction = 0.0
	if error > slack and missing_sum > 0.0:
		for _car in range(ceili((error - slack) * gain)):
			var pick: float = rng.randf() * missing_sum
			var found: int = missing.bsearch_custom(pick, func(entry, value) -> bool: return entry is Array and entry[1] < value)
			_place(missing[mini(found, missing.size() - 1)][0], false)
	elif error < -slack:
		surplus.shuffle()
		# Streets out of sight first: a car taken off there just goes.
		var unseen: Array = []
		var seen: Array = []
		for way in surplus:
			if lanes.way_tracks[way].is_empty() or not _seen(lanes.way_tracks[way][0]):
				unseen.append(way)
			else:
				seen.append(way)
		surplus = unseen + seen
		# One car off each street with too many, round them again while
		# more are to go.
		var to_go: int = ceili((-error - slack) * gain)
		# Far too many (the places filling up in the evening): cars with no
		# place in reach fade even in sight, rather than circle and jam.
		var far_too_many: bool = -error > 3.0 * slack
		var taken: Dictionary = {} # car id -> true, sent off this time
		var off: Dictionary = {} # way -> cars sent off it this time
		while to_go > 0 and not surplus.is_empty():
			var kept: Array = []
			for way in surplus:
				if to_go <= 0:
					break
				if way_count[way] - int(off.get(way, 0)) <= targets[way] * scale + 1.0:
					continue
				var sent := false
				for track in lanes.way_tracks[way]:
					# The car furthest back that is just driving along.
					for at in range(track.cars.size() - 1, -1, -1):
						var last_car: int = track.cars[at]
						if taken.has(last_car) or car_ride[last_car] >= 0 or car_move[last_car] != 0 or car_spot[last_car] != null or car_leaving[last_car] != 0 or car_decided[last_car] == 1:
							continue
						# One car too many: it parks, or with no place in
						# reach fades out of sight, or drives on to find one;
						# far too many, it fades in sight too.
						if not _pull_in(last_car, track):
							if far_too_many:
								car_leaving[last_car] = 1
							else:
								_give_up(last_car, track)
						else:
							car_next[last_car] = null
							car_decided[last_car] = 1
						taken[last_car] = true
						sent = true
						break
					if sent:
						break
				if sent:
					to_go -= 1
					off[way] = int(off.get(way, 0)) + 1
					kept.append(way)
			surplus = kept


func _poisson(mean: float) -> int:
	if mean > 30.0:
		return maxi(0, roundi(rng.randfn(mean, sqrt(mean))))
	var limit: float = exp(-mean)
	var product: float = rng.randf()
	var result := 0
	while product > limit:
		result += 1
		product *= rng.randf()
	return result


# --- Cars -------------------------------------------------------------------------

func _activate(track) -> void:
	if not track.active:
		track.active = true
		active.append(track)


## Where people walk and cycle, once the crosswalks are painted.
func set_footways(footways, districts: int) -> void:
	people.set_ways(footways, districts)
	bikes.set_ways(footways)


## People and bikes come and go with the camera's height.
func show_people(on: bool) -> void:
	if people.visible == on:
		return
	people.visible = on
	bikes.visible = on
	if not on:
		people.clear()
		bikes.clear()


## An id for someone who keeps the cars' rules but is none of them.
func take_id() -> int:
	var id: int
	if free_ids.is_empty():
		id = car_track.size()
		car_track.append(null)
		car_next.append(null)
		for field in [car_decided, car_s, car_speed, car_pace, car_size, car_leaving, car_wait, car_go, car_halted, car_color, car_tail, car_ride, car_plan, car_move, car_anchor, car_span]:
			field.append(0)
		car_offset.append(Vector2.ZERO)
		car_facing.append(Vector2.ZERO)
		car_was.append(Vector2.ZERO)
		car_drawn.append(-1)
		car_spot.append(null)
		car_route.append(PackedInt32Array())
	else:
		id = free_ids.pop_back()
	car_drawn[id] = -1 # no streak from where the last car of this number was
	car_next[id] = null
	car_decided[id] = 0
	car_s[id] = 0.0
	car_speed[id] = 0.0
	car_wait[id] = 0.0
	car_go[id] = 0
	car_halted[id] = -1.0
	car_ride[id] = -1
	car_move[id] = 0
	car_spot[id] = null
	car_route[id] = PackedInt32Array()
	return id


func free_id(id: int) -> void:
	car_next[id] = null
	free_ids.append(id)


func _new_car(track, s: float, speed: float, at: int) -> int:
	var id: int = take_id()
	car_track[id] = track
	car_s[id] = s
	car_speed[id] = speed
	car_pace[id] = rng.randf_range(0.92, 1.08)
	car_size[id] = 0.0 if fresh else 1.0
	car_leaving[id] = 0
	car_color[id] = rng.randi() % COLORS.size()
	car_tail[id] = SPACING_M - CLOSE_M
	car_plan[id] = -1
	track.cars.insert(at, id)
	way_count[track.way] += 1
	count += 1
	_activate(track)
	return id


## A bus or tram: a long car that the counts leave out.
func add_ride(track, s: float, at: int, number: int, tail: float) -> int:
	var id: int = _new_car(track, s, 0.0, at)
	car_ride[id] = number
	car_tail[id] = tail
	car_pace[id] = 0.92
	way_count[track.way] -= 1
	count -= 1
	return id


func remove_ride(track, id: int) -> void:
	_remove_car(track, id)
	way_count[track.way] += 1
	count += 1


## How far behind a car's place the next one stands.
func room(id: int) -> float:
	return car_tail[id] + CLOSE_M


func _remove_car(track, id: int) -> void:
	if car_spot[id] != null and parking != null and is_instance_valid(parking):
		parking.release(car_spot[id]) # it never got there
	car_spot[id] = null
	car_route[id] = PackedInt32Array()
	track.cars.erase(id)
	way_count[track.way] -= 1
	car_track[id] = null
	car_next[id] = null
	free_ids.append(id)
	count -= 1


## Put a car on a street: at the back of its queue, or anywhere there is room.
func _place(way: int, standing: bool) -> void:
	if count >= MAX_CARS:
		return
	var tracks: Array = lanes.way_tracks[way]
	var track = tracks[rng.randi() % tracks.size()]
	if parking != null and not fresh and _seen(track):
		return # no car out of nothing in sight: they come from parked ones
	if standing:
		for other in tracks:
			if other.cars.size() < track.cars.size():
				track = other
		var s: float = track.length - lanes.way_stop[way]
		var at := 0
		# Behind the cars standing in line, ahead of any still arriving.
		s -= fleet.tail_on(track)
		while at < track.cars.size() and car_s[track.cars[at]] > s - SPACING_M:
			s = car_s[track.cars[at]] - room(track.cars[at])
			at += 1
		if s >= 0.0 and not zoned(track, s):
			_plan_end(_new_car(track, s, 0.0, at), track)
		return
	for _try in range(4):
		var s: float = rng.randf() * maxf(0.0, track.length - lanes.way_stop[way])
		var at := 0
		while at < track.cars.size() and car_s[track.cars[at]] > s:
			at += 1
		if zoned(track, s):
			continue
		if (at == 0 or car_s[track.cars[at - 1]] - s > room(track.cars[at - 1])) and (at == track.cars.size() or s - car_s[track.cars[at]] > SPACING_M):
			_plan_end(_new_car(track, s, lanes.way_speed[way] * 0.9, at), track)
			return


## New trips where junctions send out more cars than reach them.
func _start_trips(delta: float) -> void:
	if starts_total <= 0.0 or delta <= 0.0:
		return
	for _car in range(_poisson(starts_total * delta)):
		if count >= MAX_CARS:
			return
		var pick: float = rng.randf() * starts_total
		for node in range(node_starts.size()):
			pick -= node_starts[node]
			if pick > 0.0 or node_starts[node] <= 0.0:
				continue
			var way: int = _pick_way(node, node_turns[node].size() - 1)
			if way >= 0 and parking != null and _pull_out(way):
				break
			if way >= 0:
				var tracks: Array = lanes.way_tracks[way]
				var track = tracks[rng.randi() % tracks.size()]
				var s: float = minf(START_M, track.length * 0.3)
				# In sight, trips start only from parked cars.
				if parking != null and _seen(track):
					break
				if (track.cars.is_empty() or car_s[track.cars[-1]] > s + room(track.cars[-1])) and not zoned(track, s):
					_plan_end(_new_car(track, s, 1.0, track.cars.size()), track)
			break


## A trip that starts from a parked car by the kerb-side lane of `way`:
## false if there is none, or no room on the lane by it.
func _pull_out(way: int) -> bool:
	var track = lanes.way_tracks[way][-1]
	if not _seen(track):
		return false
	var spot: Dictionary = parking.find_near(track, PULL_CLEAR_M, track.length - lanes.way_stop[way] - PULL_CLEAR_M, false, rng)
	if spot.is_empty():
		return false
	return _pull_out_at(track, spot)


## A car pulls out of `spot` (at `spot.s` beside `track`); false if there is
## no room on the lane there.
func _pull_out_at(track, spot: Dictionary) -> bool:
	if spot.has("route"):
		# Backing out of a stall, out by the lot's mouth; it joins the lane
		# there when there is a gap.
		var drive: bool = parking.is_drive(spot.route)
		if drive and (spot.s < DRIVE_SWING_M + HOLD_REAR_M or spot.s + TURN_M + DRIVE_JUNCTION_M > track.length - lanes.way_stop[track.way] or not _gap_at(track, spot.s - DRIVE_SWING_M)):
			return false # a car is coming, or the junction is near: it waits
		var colour: Color = parking.take(spot)
		var path: PackedVector2Array = parking.path_in(spot.route, int(spot.mouth), spot.at)
		path.reverse()
		var join: float = minf(spot.s + TURN_M, track.length - lanes.way_stop[track.way] - 1.0)
		var back: float = path[0].distance_to(path[1])
		if drive:
			# Off a house's drive: backed down it and round into the lane,
			# then forward.
			path = _backed_out(spot.at, path[1], ParkedCarsSpots.point(track, spot.s), ParkedCarsSpots.point(track, spot.s - DRIVE_SWING_M))
			back = 0.0
			for index in range(1, path.size()):
				back += path[index - 1].distance_to(path[index])
			join = minf(spot.s + TURN_M, track.length - lanes.way_stop[track.way] - 1.0)
		path.append(ParkedCarsSpots.point(track, join))
		if not drive:
			path = _keep_right(path)
		var yard: Dictionary = _add_yard(path, 0.0, maxi(0, COLORS.find(colour)), null, true, back)
		yard["track"] = track
		yard["anchor"] = join
		if drive:
			# The lane it swings across is its own till it is on its way.
			yard["hold"] = Vector2(spot.s - DRIVE_SWING_M - HOLD_REAR_M, join + 3.0)
			lane_holds.get_or_add(track, []).append(yard.hold)
		yard["head_out"] = (ParkedCarsSpots.point(track, join + 1.0) - ParkedCarsSpots.point(track, join - 1.0)).normalized()
		trip_ends.out[spot.kind] += 1
		return true
	var s: float = spot.s
	var at := 0
	while at < track.cars.size() and car_s[track.cars[at]] > s:
		at += 1
	if at > 0 and car_s[track.cars[at - 1]] - s < room(track.cars[at - 1]) + 2.0:
		return false
	if at < track.cars.size():
		var behind: int = track.cars[at]
		if s - car_s[behind] < SPACING_M + 4.0 + car_speed[behind] * 1.5:
			return false
	if zoned(track, s):
		return false
	var colour: Color = parking.take(spot)
	trip_ends.out[spot.kind] += 1
	var id: int = _new_car(track, s, 0.0, at)
	car_size[id] = 1.0
	if COLORS.find(colour) >= 0:
		car_color[id] = COLORS.find(colour)
	_set_pull(id, track, 1, spot)
	return true


## Whether a car's trip ends along this lane, settled as it starts down it:
## if so it looks for a place from there, not once it is first in line, and
## with none in reach drives on to the next street.
func _plan_end(id: int, track) -> void:
	if parking == null or track.target != null:
		return
	if car_spot[id] != null and car_move[id] == 0:
		# Sent to park: beside its place now, or still on its way.
		if car_route[id].is_empty():
			_arrive(id, track)
		return
	var end_node: int = lanes.way_to[track.way]
	if car_plan[id] == -1:
		var way_out: int = _pick_way(end_node, lanes.node_in[end_node].find(track.way))
		car_plan[id] = way_out if way_out >= 0 else -2
	if car_plan[id] != -2:
		return
	if _pull_in(id, track):
		car_decided[id] = 1
		return
	# Nowhere to park along here: drive on and look on the next street; in
	# sight, it must (back the way it came, if nothing else): it may only
	# end its trip out of sight.
	var row: int = lanes.node_in[end_node].find(track.way)
	var seen: bool = _seen(track)
	for attempt in range(12 if seen else 4):
		var way_out: int = _pick_way(end_node, row)
		if way_out >= 0 and (way_out / 2 != track.way / 2 or attempt >= 8):
			car_plan[id] = way_out
			return


## A car whose trip ends without a place: out of sight it fades away; in
## sight it drives on, to park further on or leave the view.
func _give_up(id: int, track) -> void:
	if parking == null or car_ride[id] >= 0 or not _seen(track):
		car_leaving[id] = 1
		return
	car_decided[id] = 0
	car_plan[id] = -1
	car_go[id] = 0


## Send a car to park where parked cars in sight are short of one, or take
## one away where there are too many.
func _serve_parking(delta: float) -> void:
	if parking == null:
		return
	serve_wait -= delta
	if serve_wait > 0.0:
		return
	serve_wait = SERVE_SECONDS
	var wanted: Dictionary = parking.need(rng)
	if wanted.has("arrive"):
		_deliver(wanted.arrive)
	elif wanted.has("leave"):
		var spot: Dictionary = wanted.leave
		var lane: Vector2 = _lane_for(spot)
		if lane.x >= 0.0:
			spot["s"] = lane.y
			_pull_out_at(lanes.way_tracks[int(lane.x)][-1], spot)
		else:
			parking.unreachable(spot)


## A lot path with its inner points moved to the right of the way they are
## driven (its ends, on the lane and in the stall, stay).
static func _keep_right(path: PackedVector2Array) -> PackedVector2Array:
	var result := PackedVector2Array(path)
	for index in range(1, path.size() - 1):
		var before: Vector2 = (path[index] - path[index - 1]).normalized()
		var after: Vector2 = (path[index + 1] - path[index]).normalized()
		if before == Vector2.ZERO:
			before = after
		if after == Vector2.ZERO or index == path.size() - 2:
			after = before # the last leg turns into the stall: keep the aisle's side
		var right_before := Vector2(-before.y, before.x)
		var right_after := Vector2(-after.y, after.x)
		var corner: Vector2 = right_before + right_after
		var scale: float = 1.0 / maxf(0.5, corner.length() * 0.5)
		result[index] = path[index] + corner.normalized() * LOT_LANE_M * scale if corner.length() > 0.01 else path[index] + right_before * LOT_LANE_M
	return result


## Backing off a drive: from `at` down to its mouth, then round (gently:
## no corner for _rounded to cut) to `to` on the lane, whose line `kerb`
## is where the drive meets it.
static func _backed_out(at: Vector2, mouth: Vector2, kerb: Vector2, to: Vector2) -> PackedVector2Array:
	var path := PackedVector2Array([at])
	var steps := 40
	for step in range(steps + 1):
		var t: float = float(step) / steps
		path.append(mouth.lerp(kerb, t).lerp(kerb.lerp(to, t), t))
	return path


## Whether a car may come onto the lane at `s`: none just ahead, nor
## coming up behind.
func _gap_at(track, s: float) -> bool:
	var at := 0
	while at < track.cars.size() and car_s[track.cars[at]] > s:
		at += 1
	if at > 0 and car_s[track.cars[at - 1]] - s < room(track.cars[at - 1]) + 2.0:
		return false
	if at < track.cars.size() and s - car_s[track.cars[at]] < SPACING_M + 12.0 + car_speed[track.cars[at]] * 2.5:
		return false
	return not zoned(track, s)


func _add_yard(path: PackedVector2Array, speed: float, colour: int, spot, out: bool, back: float) -> Dictionary:
	path = _rounded(path, back)
	var stations := PackedFloat32Array([0.0])
	for index in range(1, path.size()):
		stations.append(stations[-1] + path[index - 1].distance_to(path[index]))
	var yard: Dictionary = {"path": path, "stations": stations, "s": 0.0, "speed": speed, "color": colour, "spot": spot, "out": out, "back": back, "wait": 0.0, "size": 1.0}
	yards.append(yard)
	return yard


## A lot path with its corners rounded (up to YARD_TURN_M before and after
## each), but not while backing (the first `back` m) nor where that stops.
static func _rounded(path: PackedVector2Array, back: float) -> PackedVector2Array:
	var result := PackedVector2Array([path[0]])
	var along := 0.0
	for index in range(1, path.size() - 1):
		along += path[index - 1].distance_to(path[index])
		var before: Vector2 = path[index] - path[index - 1]
		var after: Vector2 = path[index + 1] - path[index]
		var bend: float = absf(before.angle_to(after))
		if (back > 0.0 and along < back + 0.01) or bend < 0.05 or bend > 2.9:
			result.append(path[index])
			continue
		var reach: float = minf(YARD_TURN_M, minf(before.length(), after.length()) * 0.5)
		var from: Vector2 = path[index] - before.normalized() * reach
		var to: Vector2 = path[index] + after.normalized() * reach
		var steps: int = maxi(2, ceili(bend / 0.15))
		for step in range(steps + 1):
			var t: float = float(step) / steps
			result.append(from.lerp(path[index], t).lerp(path[index].lerp(to, t), t))
	result.append(path[-1])
	return result


## Cars in parking lots: along their paths, into their stalls or out to
## the lane, where they wait for a gap.
func _drive_yards(delta: float) -> void:
	lane_holds.clear()
	for yard in yards:
		if yard.has("hold") and yard.size >= 1.0:
			lane_holds.get_or_add(yard.track, []).append(yard.hold)
	var kept: Array = []
	for yard in yards:
		var length: float = yard.stations[-1]
		if yard.size < 1.0:
			yard.size -= delta / FADE_SECONDS
			if yard.size > 0.0:
				kept.append(yard)
			continue
		var wanted: float = BACK_SPEED if yard.s < yard.back else YARD_SPEED
		wanted = minf(wanted, sqrt(2.0 * COMFORT_BRAKING * maxf(0.0, length - yard.s)) + 0.3)
		yard.speed = minf(wanted, yard.speed + ACCELERATION * delta) if wanted > yard.speed else maxf(wanted, yard.speed - BRAKING * delta)
		yard.s = minf(length, yard.s + yard.speed * delta)
		if yard.s < length - 0.05:
			kept.append(yard)
			continue
		if not yard.out:
			# In its stall: parked.
			if parking != null and is_instance_valid(parking) and parking.put(yard.spot, COLORS[yard.color]):
				trip_ends["in"][yard.spot.kind] += 1
				continue
			if parking != null and is_instance_valid(parking):
				parking.release(yard.spot)
			yard.size = 0.99 # taken meanwhile: it fades
			kept.append(yard)
			continue
		# At the mouth: onto the lane when there is a gap.
		var track = yard.track
		var s: float = yard.anchor
		var at := 0
		while at < track.cars.size() and car_s[track.cars[at]] > s:
			at += 1
		var clear: bool = not zoned(track, s) and (at == 0 or car_s[track.cars[at - 1]] - s > room(track.cars[at - 1]) + 2.0) and (at == track.cars.size() or s - car_s[track.cars[at]] > SPACING_M + 4.0 + car_speed[track.cars[at]] * 1.5)
		if clear and count < MAX_CARS:
			var id: int = _new_car(track, s, 1.5, at)
			car_size[id] = 1.0
			car_color[id] = yard.color
			_plan_end(id, track)
			continue
		yard.wait += delta
		if yard.wait > YARD_PATIENCE:
			yard.size = 0.99
		kept.append(yard)
	yards = kept


## Where a car in a lot is (m) and which way it faces.
static func _yard_pose(yard: Dictionary) -> Array:
	var path: PackedVector2Array = yard.path
	var stations: PackedFloat32Array = yard.stations
	var s: float = yard.s
	var index := 1
	while index < path.size() - 1 and stations[index] < s:
		index += 1
	var span: float = maxf(0.001, stations[index] - stations[index - 1])
	var direction: Vector2 = (path[index] - path[index - 1]) / span
	var at: Vector2 = path[index - 1] + direction * (s - stations[index - 1])
	var heading: Vector2 = -direction if s < yard.back else direction
	# (Its corners are rounded: _rounded.)
	# Off the lane and onto it: turning from and to its heading.
	if yard.has("head_in") and s < TURN_M:
		heading = Vector2(yard.head_in).slerp(heading.normalized(), s / TURN_M)
	var length: float = stations[-1]
	if yard.has("head_out") and s > length - TURN_M:
		heading = heading.normalized().slerp(yard.head_out, (s - length + TURN_M) / TURN_M)
	if s < yard.back + 3.0 and s >= yard.back and index > 1:
		# Just backed out: still turning.
		var before: Vector2 = -(path[index - 1] - path[index - 2]).normalized()
		heading = before.slerp(heading, (s - yard.back) / 3.0) if before.dot(heading) > -0.99 else heading
	return [at, heading.normalized()]


## A car from out of sight, sent to park in `spot` (reserved for it).
func _deliver(spot: Dictionary) -> void:
	var lane: Vector2 = _lane_for(spot)
	var route := PackedInt32Array()
	if lane.x >= 0.0:
		route = _route_to(int(lane.x))
	if route.is_empty():
		parking.unreachable(spot) # nobody can bring it unseen: it waits till out of sight
		trip_ends.no_way += 1
		return
	if count >= MAX_CARS:
		parking.release(spot)
		return
	var track = lanes.way_tracks[route[0]][-1]
	var s: float = rng.randf() * maxf(0.0, track.length - lanes.way_stop[route[0]] - 10.0)
	var at := 0
	while at < track.cars.size() and car_s[track.cars[at]] > s:
		at += 1
	if zoned(track, s) or at > 0 and car_s[track.cars[at - 1]] - s < room(track.cars[at - 1]) or at < track.cars.size() and s - car_s[track.cars[at]] < SPACING_M:
		parking.release(spot) # no room there now; asked again soon
		return
	var id: int = _new_car(track, s, lanes.way_speed[route[0]] * 0.8, at)
	car_size[id] = 1.0
	route.remove_at(0)
	car_route[id] = route
	car_spot[id] = spot
	trip_ends.sent += 1
	if route.is_empty():
		_arrive(id, track)


## A sent car on the lane beside its place: pull in there.
func _arrive(id: int, track) -> void:
	var spot: Dictionary = car_spot[id]
	var hit: Vector3 = ParkedCarsSpots.project(track, spot.at)
	if spot.has("route"):
		var mouth: Vector3 = parking.mouth_on(track, spot.route)
		if mouth.z < 0.0:
			# No way in from this lane after all.
			car_spot[id] = null
			parking.unreachable(spot)
			_give_up(id, track)
			return
		hit = Vector3(mouth.x, 0.0, 0.0)
		spot["mouth"] = int(mouth.z)
	spot["s"] = clampf(hit.x, car_s[id] + 3.0, track.length - lanes.way_stop[track.way] - 1.0)
	_set_pull(id, track, 2, spot)
	car_next[id] = null
	car_decided[id] = 1


## The way whose kerbside lane a place is beside (to its right, within
## reach) and how far along: Vector2(way, s), or (-1, 0).
func _lane_for(spot: Dictionary) -> Vector2:
	if lane_cells_for != lanes:
		lane_cells_for = lanes
		lane_cells = {}
		for way in range(lanes.way_tracks.size()):
			if lanes.way_tracks[way].is_empty():
				continue
			var track = lanes.way_tracks[way][-1]
			var steps: int = maxi(1, ceili(track.length / (LANE_CELL_M * 0.5)))
			for step in range(steps + 1):
				var cell := Vector2i((ParkedCarsSpots.point(track, track.length * step / steps) / LANE_CELL_M).floor())
				var ways: Array = lane_cells.get_or_add(cell, [])
				if not ways.has(way):
					ways.append(way)
	var reach: float = [4.6, 40.0, 30.0][int(spot.kind)]
	var best := Vector2(-1.0, 0.0)
	var nearest := INF
	var cell := Vector2i((Vector2(spot.at) / LANE_CELL_M).floor())
	for dx in range(-1, 2):
		for dy in range(-1, 2):
			for way in lane_cells.get(cell + Vector2i(dx, dy), []):
				var track = lanes.way_tracks[way][-1]
				var hit: Vector3 = ParkedCarsSpots.project(track, spot.at)
				if spot.has("route"):
					var mouth: Vector3 = parking.mouth_on(track, spot.route)
					if mouth.z < 0.0 or mouth.y > parking.MOUTH_REACH_M:
						continue
					hit = Vector3(mouth.x, 1.0, mouth.y)
					reach = INF
				if hit.y < 0.5 or hit.y > reach or hit.z >= nearest or hit.x < 3.0 or hit.x > track.length - lanes.way_stop[way] - 3.0:
					continue
				nearest = hit.z
				best = Vector2(way, hit.x)
				if spot.has("route"):
					spot["mouth"] = int(parking.mouth_on(track, spot.route).z)
	return best


## Ways from a lane out of sight to `target`, nearest first; empty if none.
func _route_to(target: int) -> PackedInt32Array:
	var came: Dictionary = {target: -1}
	var queue: Array[int] = [target]
	var head := 0
	while head < queue.size() and head < ROUTE_SEARCH:
		var way: int = queue[head]
		head += 1
		if way != target and not _seen(lanes.way_tracks[way][-1]):
			var route := PackedInt32Array()
			var step: int = way
			while step >= 0:
				route.append(step)
				step = came[step]
			return route
		for before in lanes.node_in[lanes.way_from[way]]:
			if came.has(before) or before / 2 == way / 2 or lanes.way_tracks[before].is_empty() or lanes.way_no_cars[before] == 1:
				continue
			came[before] = way
			queue.append(before)
	return PackedInt32Array()


## Whether any of a lane is in view: out of it trips start and end where
## they are, and nobody sees them come or go.
func _seen(track) -> bool:
	if view_camera == null or not is_instance_valid(view_camera):
		return true
	var points: PackedVector2Array = track.points
	for point in [points[0], points[points.size() / 2], points[-1]]:
		if ParkedCarsSpots.sees(view_camera, Vector3(point.x, ROAD_HEIGHT, point.y)):
			return true
	return false


## End a car's trip in a free place ahead on its lane; false if none.
func _pull_in(id: int, track) -> bool:
	if parking == null or car_ride[id] >= 0 or car_move[id] != 0 or not _seen(track):
		return false
	var last: float = track.length - lanes.way_stop[track.way] - PULL_CLEAR_M
	var spot: Dictionary = parking.find_near(track, maxf(PULL_CLEAR_M, car_s[id] + 6.0 + car_speed[id] * 2.0), last, true, rng)
	if spot.is_empty():
		return false
	_set_pull(id, track, 2, spot)
	return true


func _set_pull(id: int, track, move: int, spot: Dictionary) -> void:
	if move == 2 and spot.has("route"):
		# Into a lot: to its mouth along the lane, then off it (yards).
		car_move[id] = 3
		car_anchor[id] = maxf(car_s[id], spot.s - TURN_M)
		car_span[id] = PULL_MIN_M
		car_spot[id] = spot
		return
	var lane_at: Vector2 = ParkedCarsSpots.point(track, spot.s)
	var offset: Vector2 = spot.at - lane_at
	var facing: Vector2 = spot.dir
	var lane_dir: Vector2 = (ParkedCarsSpots.point(track, minf(track.length, spot.s + 1.0)) - ParkedCarsSpots.point(track, maxf(0.0, spot.s - 1.0))).normalized()
	if facing == Vector2.ZERO:
		facing = (-offset if move == 1 else offset).normalized()
	elif spot.kind == 0:
		facing = facing if facing.dot(lane_dir) >= 0.0 else -facing # along the kerb
	elif facing.dot(-offset if move == 1 else offset) < 0.0:
		facing = -facing # nose out to leave, in to park
	var span: float = clampf(offset.length() * PULL_STRETCH, PULL_MIN_M, PULL_MAX_M)
	if move == 2:
		span = clampf(spot.s - car_s[id], 3.0, span)
	car_move[id] = move
	car_anchor[id] = spot.s
	car_span[id] = span
	car_offset[id] = offset
	car_facing[id] = facing
	car_spot[id] = spot if move == 2 else null


## A way out of a junction by its turn shares; -1 ends the trip.
func _pick_way(node: int, row: int) -> int:
	var values: PackedFloat32Array = node_turns[node][row]
	var total := 0.0
	for value in values:
		total += value
	var leaving: Array = lanes.node_out[node]
	if total <= 0.0:
		# No cars are simulated here any more: carry on along any street with
		# traffic, or end the trip.
		for way in leaving:
			if flow[way] > 0.0 and way / 2 != lanes.node_in[node][row] / 2:
				return way
		return -1
	var pick: float = rng.randf() * total
	for column in range(leaving.size()):
		pick -= values[column]
		if pick < 0.0:
			return leaving[column]
	return -1


func _decide(id: int, track) -> void:
	car_decided[id] = 1
	if car_ride[id] >= 0:
		car_next[id] = fleet.way_on(fleet.rides[car_ride[id]])
		return
	var node: int = lanes.way_to[track.way]
	var way: int = car_plan[id]
	var routed: bool = not car_route[id].is_empty()
	if routed:
		way = car_route[id][0]
	elif way == -1:
		way = _pick_way(node, lanes.node_in[node].find(track.way))
	car_plan[id] = -1
	if way < 0 and parking != null and _seen(track) and not _pull_in(id, track):
		# Its trip would end here, in sight, with no place: it drives on.
		var row: int = lanes.node_in[node].find(track.way)
		for attempt in range(12):
			var way_out: int = _pick_way(node, row)
			if way_out >= 0 and (way_out / 2 != track.way / 2 or attempt >= 8):
				way = way_out
				break
		if way < 0:
			car_next[id] = null
			return
	if way < 0:
		car_next[id] = null
		_pull_in(id, track)
		return
	# The lane for its turn after this one: left turns from the inner lane,
	# right turns from the outer; otherwise it keeps its lane, unless that is a
	# good deal fuller.
	var tracks: Array = lanes.way_tracks[way]
	var best = tracks[mini(track.lane, tracks.size() - 1)]
	var turning_left := false
	var turning_right := false
	if routed and car_route[id].size() == 1:
		best = tracks[-1] # into the kerbside lane, beside its place
	elif routed and tracks.size() > 1:
		var bend_to: float = tracks[0].heading_at_end().angle_to(lanes.way_tracks[car_route[id][1]][0].heading_at_start())
		turning_left = bend_to < -0.6
		turning_right = bend_to > 0.6
		if absf(bend_to) > 0.6:
			best = tracks[0] if bend_to < 0.0 else tracks[-1]
	elif tracks.size() > 1:
		var beyond: int = lanes.way_to[way]
		var after: int = _pick_way(beyond, lanes.node_in[beyond].find(way))
		car_plan[id] = after if after >= 0 else -2
		var bend: float = tracks[0].heading_at_end().angle_to(lanes.way_tracks[after][0].heading_at_start()) if after >= 0 else 0.0
		turning_left = bend < -0.6
		turning_right = bend > 0.6
		if absf(bend) > 0.6:
			best = tracks[0] if bend < 0.0 else tracks[-1]
		else:
			for other in tracks:
				if other.cars.size() + 2 < best.cars.size():
					best = other
	# One lane fewer straight on, past an island (TrafficLanes.way_pocket):
	# the inner lane for left turns alone, or with no left turn there the
	# outer lane for right turns alone.
	var use: int = lanes.way_pocket[way] if tracks.size() > 1 and lanes.way_pocket.size() > way else 0
	if use == Lanes.LEFT_ONLY:
		if turning_left:
			best = tracks[0]
		elif best == tracks[0]:
			best = tracks[1]
	elif use == Lanes.RIGHT_ONLY and not (routed and car_route[id].size() == 1):
		if turning_right:
			best = tracks[-1]
		elif best == tracks[-1]:
			best = tracks[-2]
	car_next[id] = lanes.curve(track, best)


func _drive(delta: float) -> void:
	var tracks: Array = active
	active = []
	for track in tracks:
		# Cars moving on add themselves to another track, so go through a copy.
		var speed_limit: float = lanes.way_speed[track.way]
		var on_curve: bool = track.target != null
		if on_curve:
			speed_limit = minf(speed_limit, track.turn_speed)
		var ahead := INF # the place this car may not pass
		var first := true
		for id in track.cars.duplicate():
			var s: float = car_s[id]
			var speed: float = car_speed[id]
			var wanted: float = speed_limit * car_pace[id]
			var next = null
			var blocked := false
			var gated := false
			var full := false
			var ride = fleet.rides[car_ride[id]] if car_ride[id] >= 0 else null
			var hold := INF # a bus or tram: its next stop
			if ride != null and not on_curve and car_leaving[id] == 0:
				hold = fleet.hold(ride, s, speed)
				if hold == -INF:
					first = false
					ahead = s # turned back; those behind move up next time
					continue
			if first:
				var tail: float = fleet.tail_on(track)
				if tail > 0.0:
					ahead = track.length - tail - CLOSE_M
				if on_curve:
					next = track.target
					if not next.cars.is_empty():
						ahead = minf(ahead, track.length + car_s[next.cars[-1]] - room(next.cars[-1]))
				elif hold == INF and (ride == null or car_leaving[id] == 0):
					if car_decided[id] == 0:
						_decide(id, track)
					next = car_next[id]
					var stop: float = maxf(0.0, track.length - lanes.way_stop[track.way])
					if car_go[id] == 1 and s < stop + 0.3 and lanes.way_control[track.way] == Lanes.LIGHT and stop + 0.3 - s >= speed * speed / (2.0 * BRAKING) and lanes.light(track.way, now) == 0:
						car_go[id] = 0 # held up, and now it is red
					if car_go[id] == 0:
						gated = queue[track.way] >= 0.5 and now < next_release[track.way]
						blocked = gated
						var braking: float = speed * speed / (2.0 * COMFORT_BRAKING)
						if next != null and not gated and stop - s < braking + speed * 0.5 + 3.0:
							var answer: int = _may_enter(id, track, next, stop - s)
							blocked = answer != GO
							gated = answer == RED
							full = answer == FULL
							if answer == GO and stop - s <= braking + 0.5:
								car_go[id] = 1
						if lanes.way_control[track.way] == Lanes.GIVE_WAY and stop - s < 25.0:
							wanted = minf(wanted, 5.0 + maxf(0.0, stop - s) * 0.3)
					if next != null:
						if not next.cars.is_empty():
							ahead = minf(ahead, track.length + car_s[next.cars[-1]] - room(next.cars[-1]))
						for curve in lanes.node_curves[lanes.way_to[track.way]]:
							# The one before it, turning off another way.
							if curve.source == track and curve != next and not curve.cars.is_empty():
								var last: int = curve.cars[-1]
								ahead = minf(ahead, track.length + car_s[last] - room(last) - maxf(0.0, speed - car_speed[last]) * 0.8)
						if next.turn_speed < wanted:
							wanted = minf(wanted, sqrt(next.turn_speed * next.turn_speed + 2.0 * BRAKING * 0.6 * maxf(0.0, track.length - s)))
					if blocked:
						ahead = minf(ahead, maxf(s, stop))
						if speed < 0.5 and stop - s < 1.5 and car_halted[id] < 0.0:
							car_halted[id] = now
			else:
				car_go[id] = 0 # a car that pulled out in front goes first; look again
				if not on_curve and lanes.way_control[track.way] == Lanes.LIGHT:
					# The one ahead may make the light and this one not.
					var line: float = maxf(0.0, track.length - lanes.way_stop[track.way])
					if s < line + 0.3 and line + 0.3 - s >= speed * speed / (2.0 * BRAKING) and lanes.light(track.way, now) < 2:
						ahead = minf(ahead, maxf(s, line))
				if not on_curve and people.before(track.way):
					var line: float = maxf(0.0, track.length - lanes.way_stop[track.way])
					if s < line + 0.3 and line - s < 40.0 and line + 0.3 - s >= speed * speed / (2.0 * BRAKING):
						ahead = minf(ahead, maxf(s, line))
			if car_ride[id] != track.zone_owner and track.zone_owner >= 0 and s < track.zone.x and fleet.zone_of(track) != null and not fleet.ahead_of_owner(track, s):
				ahead = minf(ahead, track.zone.x - ZONE_M)
			elif on_curve and track.target.zone_owner >= 0 and car_ride[id] != track.target.zone_owner and fleet.zone_of(track.target) != null:
				ahead = minf(ahead, track.length + track.target.zone.x - ZONE_M)
			for held in lane_holds.get(track, []):
				if s < held.x:
					ahead = minf(ahead, held.x - HOLD_REAR_M) # a car backing out
			if car_move[id] == 1:
				wanted = minf(wanted, PULL_SPEED)
			elif car_move[id] == 3:
				ahead = minf(ahead, car_anchor[id])
				wanted = minf(wanted, sqrt(YARD_SPEED * YARD_SPEED + 2.0 * COMFORT_BRAKING * maxf(0.0, car_anchor[id] - s)))
			elif car_move[id] == 2:
				# Rolls into its place without stopping on the lane.
				wanted = minf(wanted, sqrt(PULL_SPEED * PULL_SPEED + 2.0 * COMFORT_BRAKING * maxf(0.0, car_anchor[id] - car_span[id] - s)))
				if car_leaving[id] == 1:
					ahead = minf(ahead, car_anchor[id])
			ahead = minf(ahead, hold)
			if ride != null and car_leaving[id] == 1:
				ahead = minf(ahead, s)
			if ahead < INF:
				wanted = minf(wanted, sqrt(2.0 * BRAKING * 0.7 * maxf(0.0, ahead - s)))
			speed = minf(wanted, speed + (ACCELERATION if ride == null else HEAVY_ACCELERATION) * delta) if wanted > speed else maxf(wanted, speed - BRAKING * 2.0 * delta)
			s += speed * delta
			if s > ahead:
				s = maxf(car_s[id], ahead)
				speed = 0.0
			if blocked and not gated and speed < 0.2:
				car_wait[id] += delta
				if ride != null and car_wait[id] > LET_IN_SECONDS:
					var node: int = lanes.way_to[track.way]
					if not _let_in(node, id):
						let_in[node] = id
						let_in_full[node] = full
				if car_wait[id] > 60.0 and ride == null:
					car_leaving[id] = 1 # gridlock: give up rather than block for good
				elif fmod(car_wait[id], 15.0) < delta:
					car_decided[id] = 0 # try another way out
					car_plan[id] = -1
					car_go[id] = 0
			car_size[id] = clampf(car_size[id] + (-delta if car_leaving[id] == 1 else delta) / FADE_SECONDS, 0.0, 1.0)
			if ride != null:
				ride.odo += s - car_s[id]
			car_s[id] = s
			car_speed[id] = speed
			if car_leaving[id] == 1 and car_size[id] <= 0.0:
				if parking != null and ride == null and _seen(track):
					trip_ends.faded += 1 # faded away in sight (gridlock)
					trip_ends["stuck"] = trip_ends.get("stuck", 0) + 1
				if ride != null:
					remove_ride(track, id)
					fleet.gone(ride)
				else:
					_remove_car(track, id)
				continue
			if car_move[id] == 1 and s >= car_anchor[id] + car_span[id]:
				car_move[id] = 0 # out on its lane
			elif car_move[id] == 3 and s >= car_anchor[id] - 0.5:
				# At the lot's mouth: off the lane, into the lot.
				var spot: Dictionary = car_spot[id]
				var path := PackedVector2Array([ParkedCarsSpots.point(track, s)])
				path.append_array(parking.path_in(spot.route, int(spot.mouth), spot.at))
				if not parking.is_drive(spot.route):
					path = _keep_right(path)
				car_spot[id] = null # it keeps its place, in the lot
				var yard: Dictionary = _add_yard(path, minf(speed, YARD_SPEED), car_color[id], spot, false, 0.0)
				yard["head_in"] = (ParkedCarsSpots.point(track, s + 1.0) - ParkedCarsSpots.point(track, s - 1.0)).normalized()
				_remove_car(track, id)
				continue
			elif car_move[id] == 2 and car_leaving[id] == 0 and s >= car_anchor[id] - 0.5:
				# In its place: parked, unless another car took it first.
				if parking != null and parking.put(car_spot[id], COLORS[car_color[id]]):
					trip_ends["in"][car_spot[id].kind] += 1
					_remove_car(track, id)
					continue
				car_spot[id] = null
				car_move[id] = 0
				_give_up(id, track)
			# A trip that ends here ends before the line and the crosswalk.
			var last_m: float = track.length if on_curve or next != null or not first or ride != null or car_decided[id] == 0 else maxf(track.length * 0.5, track.length - lanes.way_stop[track.way])
			if s >= last_m and not blocked and (ride == null or next != null):
				if not on_curve:
					_release(track.way)
				if next == null:
					# The trip ends here.
					if parking != null and ride == null and _seen(track):
						trip_ends.faded += 1 # (it should have driven on)
					_remove_car(track, id)
					continue
				track.cars.erase(id)
				if ride == null:
					way_count[track.way] -= 1
					way_count[next.way] += 1
				else:
					fleet.moved(ride, track, s - track.length)
				if not on_curve and not car_route[id].is_empty() and next.target.way == car_route[id][0]:
					car_route[id].remove_at(0)
				car_s[id] = s - track.length
				car_track[id] = next
				car_wait[id] = 0.0
				car_go[id] = 0
				car_halted[id] = -1.0
				if on_curve:
					car_decided[id] = 0
					car_next[id] = null
					if ride == null:
						_plan_end(id, next)
				next.cars.append(id)
				if not on_curve:
					next.target.curve_id = next.curve_id
				_activate(next)
				continue
			# A trip that ends at the lane's end shrinks away there (only out
			# of sight: in sight it drives on or parks).
			if next == null and first and not on_curve and ride == null and car_move[id] < 2 and last_m - s < speed * FADE_SECONDS and (parking == null or (car_decided[id] == 1 and not _seen(track))):
				car_size[id] = minf(car_size[id], (last_m - s) / maxf(0.1, speed * FADE_SECONDS))
			ahead = s - room(id)
			first = false
		if track.cars.is_empty():
			track.active = false
		else:
			active.append(track)


enum {GO, WAIT, RED, FULL} # FULL: no room beyond the junction


## Whether the first car of a lane, `left` metres before the line, may drive
## into the junction now.
func _may_enter(id: int, track, next, left: float) -> int:
	# No room beyond: keep the junction clear.
	if not next.cars.is_empty() and car_s[next.cars[-1]] < room(next.cars[-1]):
		return FULL
	var target = next.target
	if target.curve_id >= 0 and target.curve_id != next.curve_id and not lanes.curves[target.curve_id].cars.is_empty():
		# Another car is turning into that lane: wait, unless the last of
		# them will be in it well ahead, to follow there.
		var merging = lanes.curves[target.curve_id]
		var last: int = merging.cars[-1]
		if merging.length - car_s[last] + room(id) + MERGE_GAP_M > next.length + left:
			return WAIT
	if not target.cars.is_empty():
		var last: int = target.cars[-1]
		# A long one also wants room for its own length, if the street has it.
		var wanted: float = room(last) + (minf(car_tail[id] - OVERHANG_M, target.length - lanes.way_stop[target.way] - room(last)) if car_ride[id] >= 0 else 0.0)
		if car_s[last] < wanted and (car_speed[last] < 1.0 or car_ride[last] >= 0 or car_ride[id] >= 0):
			return FULL
	var node: int = lanes.way_to[track.way]
	var control: int = lanes.way_control[track.way]
	if next.ramp or (control == Lanes.FREE and lanes.node_in[node].size() < 3):
		return GO
	var halted: float = car_halted[id]
	var rank: int = _rank(track.way)
	match control:
		Lanes.LIGHT:
			if rank < 0 and left < -0.3 and car_speed[id] > 1.0:
				rank = 1 # over the line before it turned red: clear the junction
			if rank < 0:
				return RED
			# On yellow only who cannot stop any more, braking hard (a car that
			# brakes gently for it stays well clear of this), and who waited at
			# the line to turn left, once oncoming cars stop.
			if rank == 1 and left > car_speed[id] * car_speed[id] / (2.0 * BRAKING) - 0.5:
				if halted < 0.0 or next.bend > -0.6 or lanes.light(track.way, now + 1.8) == 0:
					return RED
				rank = 0
		Lanes.HALT, Lanes.HALT_ALL:
			if halted < 0.0 or now - halted < 0.7:
				return WAIT
	if _let_in(node, id):
		var waiting: int = let_in[node]
		if car_track[waiting] != track:
			# Waiting for room beyond: nobody else takes it, the rest may cross.
			if let_in_full.get(node, false):
				if car_next[waiting].target == next.target:
					return WAIT
			elif _rank(car_track[waiting].way) >= 0 and lanes.conflict(car_next[waiting], next):
				return WAIT
	if target.zone_owner >= 0 and car_ride[id] != target.zone_owner and fleet.zone_of(target) != null and target.zone.x < ZONE_M + room(id):
		return WAIT # a tram is drawn across the start of that lane
	if next.zone_owner >= 0 and car_ride[id] != next.zone_owner and fleet.zone_of(next) != null:
		return WAIT # ... or across the junction
	if people.visible and (people.blocks(next, left < car_speed[id] * car_speed[id] / (2.0 * BRAKING) - 0.5) or bikes.blocks(id, track, next, rank)):
		return WAIT
	for curve in lanes.node_curves[node]:
		if curve.source == track and curve.tail < 0:
			continue # it follows that one at a distance
		if curve != next and (not curve.cars.is_empty() or (curve.tail >= 0 and fleet.tail_on(curve) > 0.0)) and lanes.conflict(curve, next):
			return WAIT
		# A tram's long body swings wide of its lane in a turn: cars keep
		# out of where it sweeps (beside it, or into its path's corner).
		if curve != next and curve.source != track and _tram_on(curve) and _swept(curve, next):
			return WAIT
	if car_ride[id] < 0 and _tram_drawn_over(next):
		return WAIT # a tram's body (as drawn on its rails) lies across the way
	var gap: float = lerpf(GAP_SECONDS, SHORT_GAP_SECONDS, clampf(car_wait[id] / 30.0, 0.0, 1.0))
	for way in lanes.node_in[node]:
		var other_rank: int = _rank(way)
		for other in lanes.way_tracks[way]:
			if other == track:
				continue
			for car in other.cars:
				var path = car_next[car] if car_decided[car] == 1 else null
				var swept: bool = path != null and _is_tram(car) and _swept(path, next)
				if car_decided[car] == 1 and (path == null or (not lanes.conflict(path, next) and not swept)):
					continue # its trip ends here, or it goes clear of this one
				if car_go[car] == 1:
					return WAIT
				if way == track.way:
					break
				if control == Lanes.HALT_ALL:
					if car_halted[car] >= 0.0 and (car_halted[car] < halted or (car_halted[car] == halted and car < id)):
						return WAIT
					break
				# Who gives way: the lower rank; between equals, who turns left.
				if other_rank < rank or (other_rank == rank and (next.bend > -0.6 or (path != null and path.bend < -0.6))):
					break
				var speed: float = car_speed[car]
				if speed < 0.5:
					# Oncoming cars starting off at a green light go first.
					if other_rank == 2 and lanes.way_control[way] == Lanes.LIGHT and car_halted[car] >= 0.0 and car_wait[car] < 1.0:
						return WAIT
					break
				var away: float = other.length - car_s[car]
				if other_rank == 1 and away - lanes.way_stop[way] > speed * speed / (2.0 * COMFORT_BRAKING):
					break # stopping for the yellow light
				if away / maxf(speed, 4.0) < gap:
					return WAIT
				break
	if car_ride[id] >= 0:
		var ride = fleet.rides[car_ride[id]]
		if not fleet.claim(ride, (ride.step + 1) % ride.plan.steps.size(), car_wait[id] > LET_IN_SECONDS):
			return WAIT
	return GO


## Into a lane another car is turning into, a car goes only when that one
## will be in it at least its own room and this much (m) ahead.
const MERGE_GAP_M := 6.0


## A tram's body (drawn as straight sections between points of its path)
## and a car's path come no nearer (m) than half the tram's width, half a
## car's and a little room.
const TRAM_CLEAR_M := TransitFleet.HALF_WIDTH + 0.8 + 0.3


func _is_tram(id: int) -> bool:
	return car_ride[id] >= 0 and fleet != null and fleet.rides.has(car_ride[id]) and fleet.rides[car_ride[id]].plan.tram


## Whether a tram is on a curve, or its tail still is.
func _tram_on(curve) -> bool:
	if curve.tail >= 0 and fleet.tail_on(curve) > 0.0 and fleet.rides.has(curve.tail) and fleet.rides[curve.tail].plan.tram:
		return true
	for car in curve.cars:
		if _is_tram(car):
			return true
	return false


var _sweeps: Dictionary = {} # [tram's curve, other curve] -> whether it sweeps it


## Whether a tram taking curve `a` reaches, with its body's sections cutting
## inside the turn, a car taking `b` (or standing at its lane's end).
func _swept(a, b) -> bool:
	var key := [a, b]
	if _sweeps.has(key):
		return _sweeps[key]
	var reach: float = TransitFleet.TRAM_LENGTH
	var path: PackedVector2Array = _stretch(a.source.points, a.source.length - reach, a.source.length)
	path.append_array(a.points)
	path.append_array(_stretch(a.target.points, 0.0, minf(reach, a.target.length)))
	var lengths := PackedFloat32Array([0.0])
	for index in range(1, path.size()):
		lengths.append(lengths[-1] + path[index - 1].distance_to(path[index]))
	var other: PackedVector2Array = _stretch(b.source.points, b.source.length - 6.0, b.source.length)
	other.append_array(b.points)
	var each: float = reach / float(TransitFleet.TRAM_SECTIONS)
	var start: float = minf(reach, a.source.length)
	var result := false
	var front: float = start
	while front <= lengths[-1] and not result:
		for section in range(TransitFleet.TRAM_SECTIONS):
			var p: Vector2 = _along(path, lengths, front - TransitFleet.CAR_FRONT - each * section)
			var q: Vector2 = _along(path, lengths, front - TransitFleet.CAR_FRONT - each * (section + 1))
			for index in range(1, other.size()):
				var closest: PackedVector2Array = Geometry2D.get_closest_points_between_segments(p, q, other[index - 1], other[index])
				if closest[0].distance_to(closest[1]) < TRAM_CLEAR_M:
					result = true
					break
			if result:
				break
		front += 1.5
	_sweeps[key] = result
	return result


## Whether any tram's body, where it is drawn now, lies across `curve`.
func _tram_drawn_over(curve) -> bool:
	if fleet == null:
		return false
	var start: Vector2 = curve.points[0]
	for ride in fleet.rides.values():
		if ride.id < 0 or not ride.plan.tram:
			continue
		var front: Vector2 = fleet.place(ride, 0.0)
		if front.distance_to(start) > ride.plan.length + curve.length + 10.0:
			continue
		var each: float = ride.plan.length / float(TransitFleet.TRAM_SECTIONS)
		var p: Vector2 = front
		for section in range(TransitFleet.TRAM_SECTIONS):
			var q: Vector2 = fleet.place(ride, each * (section + 1))
			for index in range(1, curve.points.size()):
				var closest: PackedVector2Array = Geometry2D.get_closest_points_between_segments(p, q, curve.points[index - 1], curve.points[index])
				if closest[0].distance_to(closest[1]) < TRAM_CLEAR_M:
					return true
			p = q
	return false


## The points of a polyline from `from` to `to` (m along it), every 2 m.
static func _stretch(points: PackedVector2Array, from: float, to: float) -> PackedVector2Array:
	var result := PackedVector2Array()
	var at: float = maxf(0.0, from)
	while at < to:
		result.append(TransitFleet.Routes.sample(points, at).point)
		at += 2.0
	return result


## The point `at` metres along a polyline with cumulative `lengths`.
static func _along(points: PackedVector2Array, lengths: PackedFloat32Array, at: float) -> Vector2:
	at = clampf(at, 0.0, lengths[-1])
	for index in range(1, points.size()):
		if lengths[index] >= at:
			var span: float = lengths[index] - lengths[index - 1]
			return points[index - 1].lerp(points[index], (at - lengths[index - 1]) / span if span > 0.0 else 0.0)
	return points[-1]


## Whether no car, bus or cyclist but `except` is on a stretch of a lane or
## curve, or comes onto it before it can stop. `insist`: cars standing on it
## leave (they fade out).
func clear_for(track, zone: Vector2, except: int, insist: bool) -> bool:
	var feeding: Array = [[track, 0.0]]
	if track.target != null:
		# A curve: nobody on it, nor told to take it.
		for id in track.source.cars.slice(0, 1):
			if car_go[id] == 1 and car_next[id] == track and id != except:
				return false
	else:
		for curve in lanes.node_curves[lanes.way_from[track.way]]:
			if curve.target == track:
				feeding.append([curve, curve.length])
				# Near the start: none may be left standing in the junction.
				if zone.x < ZONE_M + 12.0:
					if not curve.cars.is_empty():
						return false
					for id in curve.source.cars.slice(0, 1):
						if car_go[id] == 1 and car_next[id] == curve:
							return false
	var clear := true
	for entry in feeding:
		for id in Array(entry[0].cars) + Array(entry[0].bikes):
			if id == except:
				continue
			var s: float = car_s[id] - entry[1]
			var front: float = s + (2.2 if car_track[id] != null else 1.0)
			var rear: float = s - (car_tail[id] if car_ride[id] >= 0 else (2.2 if car_track[id] != null else 1.0))
			if front > zone.x - 0.5 and rear < zone.y + 0.5:
				if insist and car_ride[id] < 0 and car_track[id] != null and car_speed[id] < 0.5:
					car_leaving[id] = 1
				clear = false
				continue
			var speed: float = car_speed[id]
			if s < zone.x and zone.x - ZONE_M - s < speed * speed / (2.0 * COMFORT_BRAKING) + speed * 0.3:
				clear = false
	return clear


## Whether a new car at `s` would stand in a stretch a tram holds.
func zoned(track, s: float) -> bool:
	return track.zone_owner >= 0 and s > track.zone.x - ZONE_M - 5.0 and s < track.zone.y + ZONE_M + 5.0 and fleet.zone_of(track) != null


## Whether the others at a junction are letting a bus or tram in that is not `id`.
func _let_in(node: int, id: int) -> bool:
	var waiting: int = let_in.get(node, -1)
	if waiting < 0 or waiting == id:
		return false
	var track = car_track[waiting]
	if car_ride[waiting] >= 0 and track != null and track.target == null and lanes.way_to[track.way] == node and car_wait[waiting] > LET_IN_SECONDS and car_next[waiting] != null:
		return true
	let_in.erase(node)
	return false


## A way's standing at its junction: 2 goes first, 1 yellow light, 0 gives way,
## -1 red light.
func _rank(way: int) -> int:
	match lanes.way_control[way]:
		Lanes.FREE: return 2
		Lanes.LIGHT: return [-1, 1, 2][lanes.light(way, now)]
	return 0


## Count a car over the line; a queued street's next one waits its turn.
func _release(way: int) -> void:
	if queue[way] < 0.5:
		return
	var interval: float = 3600.0 / maxf(30.0, flow[way])
	if way_count[way] > expected(way) * 1.15 + 1.0:
		interval *= 0.5 # the simulated queue is shorter already
	if lanes.way_control[way] == Lanes.LIGHT:
		# A green light makes up for the red before it.
		next_release[way] = maxf(next_release[way] + interval, now - Lanes.CYCLE)
		return
	next_release[way] = maxf(now, next_release[way] + interval) if now - next_release[way] < interval else now + interval


# --- Drawing ------------------------------------------------------------------------

func _draw_cars() -> void:
	if multimesh.instance_count < count + yards.size():
		multimesh.instance_count = maxi(256, nearest_po2(count + yards.size()))
		buffer.resize(multimesh.instance_count * 16)
	if trails.multimesh.instance_count < count * MAX_STEPS_A_FRAME:
		trails.multimesh.instance_count = maxi(256, nearest_po2(count * MAX_STEPS_A_FRAME))
		trail_buffer.resize(trails.multimesh.instance_count * 16)
	drawing += 1
	var t := 0
	var o := 0
	for yard in yards:
		var pose: Array = _yard_pose(yard)
		var size: float = clampf(yard.size, 0.0, 1.0)
		var along: Vector2 = pose[1] * size
		var color: Color = COLORS[yard.color]
		var values: Array = [along.x, 0.0, -along.y, pose[0].x, 0.0, size, 0.0, ROAD_HEIGHT, along.y, 0.0, along.x, pose[0].y, color.r, color.g, color.b, 1.0]
		for value in range(16):
			buffer[o + value] = values[value]
		o += 16
	for track in active:
		var points: PackedVector2Array = track.points
		var stations: PackedFloat32Array = track.stations
		var index: int = points.size() - 1
		for id in track.cars:
			if car_ride[id] >= 0:
				continue # TransitFleet draws it
			var s: float = clampf(car_s[id], 0.0, track.length)
			# Cars come furthest along first, so the search only goes back.
			while index > 1 and stations[index - 1] > s:
				index -= 1
			var a: Vector2 = points[index - 1]
			var along: Vector2 = (points[index] - a) / maxf(0.001, stations[index] - stations[index - 1])
			var at: Vector2 = a + along * (s - stations[index - 1])
			along = along.normalized()
			if car_move[id] == 1 or car_move[id] == 2:
				# Between its place and the lane: an S off the lane's line.
				# (On its way to a lot's mouth it is still on the lane.)
				var span: float = car_span[id]
				var x: float
				var share: float
				var slope: float
				var turned: float
				if car_move[id] == 1:
					x = clampf((s - car_anchor[id]) / span, 0.0, 1.0)
					share = 1.0 - x * x * (3.0 - 2.0 * x)
					slope = -6.0 * x * (1.0 - x) / span
					turned = 1.0 - smoothstep(0.0, 0.35, x)
				else:
					x = clampf((s - car_anchor[id] + span) / span, 0.0, 1.0)
					share = x * x * (3.0 - 2.0 * x)
					slope = 6.0 * x * (1.0 - x) / span
					turned = smoothstep(0.65, 1.0, x)
				at += car_offset[id] * share
				var heading: Vector2 = (along + car_offset[id] * slope).normalized()
				along = heading.slerp(car_facing[id], turned) if heading.dot(car_facing[id]) > -0.99 else car_facing[id]
			var size: float = car_size[id]
			if track.ramp:
				size *= absf(1.0 - 2.0 * s / track.length)
			along *= size
			var color: Color = COLORS[car_color[id]]
			buffer[o] = along.x
			buffer[o + 1] = 0.0
			buffer[o + 2] = -along.y
			buffer[o + 3] = at.x
			buffer[o + 4] = 0.0
			buffer[o + 5] = size
			buffer[o + 6] = 0.0
			buffer[o + 7] = ROAD_HEIGHT
			buffer[o + 8] = along.y
			buffer[o + 9] = 0.0
			buffer[o + 10] = along.x
			buffer[o + 11] = at.y
			buffer[o + 12] = color.r
			buffer[o + 13] = color.g
			buffer[o + 14] = color.b
			buffer[o + 15] = 1.0
			o += 16
			# Motion blur: a streak along the way it went since the last
			# drawing, fading towards where it was.
			if car_drawn[id] == drawing - 1:
				var way: PackedVector2Array = PackedVector2Array([car_was[id]])
				way.append_array(car_way.get(id, PackedVector2Array()))
				way.append(at)
				var total := 0.0
				for k in range(1, way.size()):
					total += way[k].distance_to(way[k - 1])
				if total > TRAIL_FROM_M and total < TRAIL_FULL_M * 30.0:
					var strength: float = TRAIL_ALPHA * clampf((total - TRAIL_FROM_M) / (TRAIL_FULL_M - TRAIL_FROM_M), 0.0, 1.0)
					var walked := 0.0
					for k in range(1, way.size()):
						var moved: Vector2 = way[k] - way[k - 1]
						var length: float = moved.length()
						walked += length
						if length < 0.2 or t >= trail_buffer.size():
							continue
						var forward: Vector2 = moved / length
						var middle: Vector2 = way[k] - moved * 0.5
						# The newest stretch takes in the car's own length.
						var stretch: float = (length + (4.4 if k == way.size() - 1 else 0.6)) / 4.4 * size
						var alpha: float = strength * (0.25 + 0.75 * walked / total)
						var values: Array = [forward.x * stretch, 0.0, -forward.y * size, middle.x, 0.0, size, 0.0, ROAD_HEIGHT, forward.y * stretch, 0.0, forward.x * size, middle.y, color.r, color.g, color.b, alpha]
						for value in range(16):
							trail_buffer[t + value] = values[value]
						t += 16
			car_was[id] = at
			car_drawn[id] = drawing
	if multimesh.instance_count > 0 and o > 0:
		multimesh.buffer = buffer
	multimesh.visible_instance_count = o / 16
	if t > 0:
		trails.multimesh.buffer = trail_buffer
	trails.multimesh.visible_instance_count = t / 16
	car_way.clear()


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
