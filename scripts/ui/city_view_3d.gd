extends SubViewportContainer
## The City level in 3D: a perspective camera at a fixed tilt that pans, rotates
## and zooms from the whole city down to single streets. Draws ground and water,
## city blocks and parks, every street as a ribbon, buildings extruded from their
## footprints (height from floors), and transit lines with their stops.
##
## Geometry is built per neighborhood a few at a time per frame and rebuilt only
## when that neighborhood's streets or buildings change. World kilometres map to
## metres around the city's centre: (x, y) km -> (x, 0, y) m, so north stays up
## when the camera faces its default heading, as on the 2D map.
##
## Streets reuse the 2D map's prepared features (MapChunkRenderer.source), so 3D
## shows the same casings, sidewalks, junction pads, centre and lane lines, stop
## lines and crosswalks, plus street names lying on the road when close in.
##
## The camera is the City level's only one: straight down through an
## orthographic lens (the top view), or tilted. The 2D map (RegionMap) lies on
## top as the tool layer in both: it takes the input, steers this camera
## (pan_screen, zoom_at, rotate_by, look_at_km) and draws its tools through
## it (world_at, screen_of). WASD/arrows pan here, Q/E turn, Home faces north.

const Roads = preload("res://scripts/simulation/road_link_data.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const ParcelGeometry = preload("res://scripts/simulation/parcel_geometry.gd")
const MapStyle = preload("res://scripts/ui/map_style.gd")
const MapGeometry = preload("res://scripts/ui/map_geometry.gd")
const LowJobs = preload("res://scripts/ui/low_jobs.gd")
const StreetDetail = preload("res://scripts/ui/street_detail_geometry.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const StreetPolicyOverlay = preload("res://scripts/ui/street_policy_overlay.gd")
const LocalTraffic = preload("res://scripts/simulation/local_street_traffic.gd")
const TransitStreets = preload("res://scripts/simulation/transit_streets.gd")
const StopSites = preload("res://scripts/simulation/stop_sites.gd")
const TrafficLanes = preload("res://scripts/simulation/traffic_lanes.gd")
const TrafficLayer = preload("res://scripts/ui/traffic_layer.gd")
const ParkedCars = preload("res://scripts/ui/parked_cars.gd")
const PeopleLayer = preload("res://scripts/ui/people_layer.gd")
const Footways = preload("res://scripts/ui/footways.gd")
const FootTraffic = preload("res://scripts/simulation/foot_traffic.gd")
const PEOPLE_CELL_M := 40.0
const Massing = preload("res://scripts/ui/building_massing.gd")
const ParkingLots = preload("res://scripts/ui/parking_lots.gd")
const Driveways = preload("res://scripts/ui/driveways.gd")
const JunctionSigns = preload("res://scripts/ui/junction_signs.gd")
const Junctions = preload("res://scripts/simulation/junction_types.gd")
const TRAFFIC_SHADER = """
shader_type spatial;
render_mode unshaded, cull_disabled;
uniform sampler2D traffic : source_color, filter_nearest;
void fragment() {
	vec3 lane = texelFetch(traffic, ivec2(UV), 0).rgb;
	ALBEDO = mix(lane, COLOR.rgb, COLOR.a);
}
"""
const TRAFFIC_LIFT = 0.32
const TRAFFIC_NO_DATA = Color("647687")

const PITCH = deg_to_rad(55.0) # camera angle below the horizon, fixed
const FOV = 40.0
const MIN_DISTANCE = 120.0 # metres from the camera to the point it looks at
const FLOOR_HEIGHT = 3.3
const BUILD_BUDGET_MSEC = 8
## Time a frame may spend turning finished street batches into meshes.
const STREET_MESH_BUDGET_USEC = 3000
## The streets' tiles (km): a feature is in the one its middle is in.
## A tram line's rails: above its lane's red paint (0.15), below painted
## lines and symbols (0.16).
const TRACK_RAIL_LIFT = 0.155
const STREET_TILE_KM = 0.5
const ROAD_COLORS = {
	Roads.LOCAL: Color("d0d7de"), Roads.COLLECTOR: Color("bfc9d3"),
	Roads.ARTERIAL: Color("aab7c5"), Roads.HIGHWAY: Color("93a5b8"),
}
const ROAD_LIFT = {Roads.LOCAL: 0.10, Roads.COLLECTOR: 0.14, Roads.ARTERIAL: 0.18, Roads.HIGHWAY: 0.22}

## main.gd supplies the region; the 2D map supplies transit drawing state.
var host
var map
var city_id := -1
var origin_km := Vector2.ZERO
var city_bounds := Rect2()

var viewport: SubViewport
var world: Node3D
var camera: Camera3D
var sun: DirectionalLight3D
var environment: Environment
var target := Vector2.ZERO # metres, the ground point the camera looks at
var yaw := 0.0
var distance := 3000.0
var max_distance := 30000.0

var materials: Dictionary = {}
var chunks: Dictionary = {} # neighborhood id -> {key, node}
var building_counts: Dictionary = {} # neighborhood id -> Vector2i(complete, constructing)
var building_count_stamps: Dictionary = {} # neighborhood id -> what they were counted for
var pending: Array = [] # neighborhood ids waiting to be (re)built
var pending_details: Array = [] # built neighborhoods still without yards and trees
var detail_jobs: Dictionary = {} # neighborhood id -> {cursor, index}: yards and trees part built
var static_key := 0
var static_node: Node3D
var roads_key := 0
var roads_node: Node3D
var transit_key := 0
var transit_node: Node3D
var draft_key := 0
var draft_node: Node3D
var road_draft_key := 0
var road_draft_node: Node3D
var junction_marks_key := 0
var junction_marks_node: Node3D # the Signs & lights tool's discs
var info_key := -1
var info_node: Node3D
var flow_key := -1
var flow_node: Node3D
## Live traffic (the map's Traffic overlay): one lane ribbon per direction for
## each road and local street, coloured from a texture with a pixel per slot and
## direction, so an update rewrites pixels and the geometry is built once.
var traffic_node: Node3D
var traffic_key := 0
var traffic_slots: Array = [] # [0, link index] or [1, neighborhood id, edge id]
var traffic_paths: Array = [] # per slot: [path km, carriageway m]
var traffic_band := -999 # line_scale_step the road-link lanes were built for
var traffic_image: Image
var traffic_texture: ImageTexture
var traffic_material: ShaderMaterial
var traffic_cursor := 0
var traffic_next_msec := 0
var cars_node # TrafficLayer: animated cars
var footways_key := 0
var heavy_frame := -1 # the process frame a heavy rebuild took (_take_heavy_turn)
var foot_traffic := FootTraffic.new()
var parked_node # ParkedCars: cars in the kerbside bays
var red_kerbs_node: Node3D # in parked_node: no parking where buses and trams turn
var red_kerbs_key := 0
var lane_jogs_source := 0
var lane_jogs_hash := 0
var lane_jogs: Array = [] # StopSites.lane_jogs, for the lane lines round islands
var street_zones: Array = [] # lots' entrances: no parking marks there (ParkedCars.in_zones)
var street_zones_key := 0
var signs_node # JunctionSigns: signs, traffic lights and stop lines
var street_key := ""
var street_node: Node3D
var street_thread: Thread
var street_thread_key := ""
## A finished street build being turned into meshes a few batches a frame
## (STREET_MESH_BUDGET_USEC), its tiles shown once all are made.
var street_batches: Array = [] # [tile, Batch] still to be made meshes
## The streets in tiles (STREET_TILE_KM), each a child of street_node:
## a change to the map's features rebuilds only the tiles it reaches.
var street_tiles: Dictionary = {} # tile -> Node3D
var street_built: Dictionary = {} # tile -> Node3D, made for the build being published
var street_full := false # the build being published replaces every tile
var street_base := "" # city and lane jogs the tiles were built for
var street_epoch := -1 # the source they were built from
var street_publishes := 0 # builds shown
var labels_node: Node3D
var labels_key := ""
var check_timer := 0.0
var built_buildings := 0
var timings: Dictionary = {}
## Transit ribbons widen as the camera pulls back so lines stay readable; they
## are rebuilt when the zoom moves to another doubling of distance.
var line_scale_step := 0
const VIADUCT_M = 9.0
const INFO_LIFT = 0.35
const STOP_GREY = Color("8a979c")
const LANE_OFFSET_M = 1.75 # centre of the right-hand lane
const BUS_BAY = Color("e7d27a")
const PLATFORM_COLOR = Color("c9ccc6")
const DIMMED_LINE = Color("d5dadc")
const TACTILE_COLOR = Color("e8d36a")
const TRACK_BED = Color("8f979e")
const RAIL_COLOR = Color("4a5055")
const INFO_ALPHA = 0.4
const PILLAR_SPACING_M = 60.0

## Top-down: the camera looks straight down with an orthographic lens as
## tall as the tilted view's ground at the same distance, so switching keeps
## the place and scale.
var top_down := false
var ortho_size_m := 1000.0


func _ready() -> void:
	stretch = true
	mouse_filter = Control.MOUSE_FILTER_IGNORE # the 2D map on top takes the input
	focus_mode = Control.FOCUS_CLICK
	viewport = SubViewport.new()
	viewport.msaa_3d = Viewport.MSAA_4X
	viewport.positional_shadow_atlas_size = 0
	viewport.handle_input_locally = false
	add_child(viewport)
	world = Node3D.new()
	viewport.add_child(world)
	camera = Camera3D.new()
	camera.fov = FOV
	world.add_child(camera)
	sun = DirectionalLight3D.new()
	sun.rotation = Vector3(deg_to_rad(-52.0), deg_to_rad(-35.0), 0.0)
	sun.light_energy = 0.85
	sun.shadow_enabled = true
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
	sun.shadow_blur = 1.5
	world.add_child(sun)
	environment = Environment.new()
	environment.background_mode = Environment.BG_COLOR
	environment.background_color = Color("dce8ea")
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color("f4f6f7")
	environment.ambient_light_energy = 0.42
	environment.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	environment.fog_enabled = true
	environment.fog_light_color = Color("dce8ea")
	environment.fog_sky_affect = 0.0
	var world_environment := WorldEnvironment.new()
	world_environment.environment = environment
	world.add_child(world_environment)
	for key in ["static", "roads", "buildings", "transit", "info", "pointer"]:
		var material := StandardMaterial3D.new()
		material.vertex_color_use_as_albedo = true
		material.vertex_color_is_srgb = true
		material.cull_mode = BaseMaterial3D.CULL_DISABLED
		material.roughness = 0.95
		if key in ["transit", "info", "pointer"]:
			material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		if key == "pointer":
			# What the pointer points at shows through buildings in front.
			material.no_depth_test = true
			material.render_priority = 2
		if key == "info":
			material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			material.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
		if key in ["static", "roads"]:
			material.disable_receive_shadows = false
		materials[key] = material
	visible = false
	set_process(false)


## Show a city, looking at `center_km` from far enough to see `view_width_km`.
func show_city(new_city_id: int, center_km: Vector2, view_width_km: float) -> void:
	var region = host.region
	if new_city_id != city_id:
		clear()
		city_id = new_city_id
		origin_km = region.cities[city_id]["center_km"]
		city_bounds = Rect2()
		for neighborhood_id in region.cities[city_id]["neighborhood_ids"]:
			var neighborhood = region.neighborhoods[neighborhood_id]
			if neighborhood.street_layout != null:
				city_bounds = neighborhood.street_layout.bounds if not city_bounds.has_area() else city_bounds.merge(neighborhood.street_layout.bounds)
		if not city_bounds.has_area():
			city_bounds = region.jurisdictions[region.city_jurisdiction_ids[city_id]].bounds_km
	max_distance = maxf(4000.0, maxf(city_bounds.size.x, city_bounds.size.y) * 1000.0 * 2.2)
	target = _to_metres(center_km)
	# A tilted view loses detail towards the horizon, so open a little closer than
	# the map's width would suggest.
	distance = clampf(view_width_km * 1000.0 / (2.0 * tan(deg_to_rad(FOV) * 0.5) * _aspect()), MIN_DISTANCE, max_distance)
	visible = true
	set_process(true)
	_refresh_content(true)
	_update_camera()


func set_top_down(on: bool) -> void:
	top_down = on
	if not on:
		camera.projection = Camera3D.PROJECTION_PERSPECTIVE
	_update_camera()


## Look at `center_km` from far enough to show `width_km` across.
func look_at_km(center_km: Vector2, width_km: float) -> void:
	target = _to_metres(center_km)
	distance = clampf(width_km * 1000.0 / (2.0 * tan(deg_to_rad(FOV) * 0.5) * _aspect()), MIN_DISTANCE, max_distance)
	_clamp_target()
	_update_camera()


## Drag the ground under `from` to `to` (screen positions).
func pan_screen(from: Vector2, to: Vector2) -> void:
	target += _ground_at(from) - _ground_at(to)
	_clamp_target()
	_update_camera()


## Screen pixels per km of ground at the centre of the view (exact from above).
func pixels_per_km() -> float:
	return size.y / maxf(0.000001, 2.0 * distance * tan(deg_to_rad(FOV) * 0.5) / 1000.0)


## Whether a closer or further view is allowed (zoom_at's limits).
func at_zoom_limit(factor: float) -> bool:
	return (factor > 1.0 and distance <= MIN_DISTANCE * 1.001) or (factor < 1.0 and distance >= max_distance * 0.999)


func hide_view() -> void:
	visible = false
	set_process(false)


## The ground point at the centre of the view and the width of ground shown
## there.
func view_center_km() -> Vector2:
	return _to_km(target)


func view_width_km() -> float:
	return 2.0 * distance * tan(deg_to_rad(FOV) * 0.5) * _aspect() / 1000.0


func clear() -> void:
	for chunk in chunks.values():
		chunk.node.queue_free()
	chunks.clear()
	pending.clear()
	pending_details.clear()
	detail_jobs.clear()
	for node in [static_node, roads_node, transit_node, draft_node, road_draft_node, junction_marks_node, street_node, labels_node, info_node, flow_node, traffic_node, cars_node, parked_node, signs_node]:
		if node != null:
			node.queue_free()
	cars_node = null
	parked_node = null
	red_kerbs_node = null
	red_kerbs_key = 0
	signs_node = null
	street_node = null
	labels_node = null
	street_key = ""
	labels_key = ""
	_finish_street_thread(true)
	_drop_street_build()
	street_tiles.clear()
	street_base = ""
	street_epoch = -1
	static_node = null
	roads_node = null
	transit_node = null
	draft_node = null
	road_draft_node = null
	junction_marks_node = null
	info_node = null
	info_key = -1
	flow_node = null
	flow_key = -1
	traffic_node = null
	traffic_key = 0
	static_key = 0
	roads_key = 0
	transit_key = 0
	draft_key = 0
	road_draft_key = 0
	built_buildings = 0


func is_ready() -> bool:
	return pending.is_empty() and pending_details.is_empty() and static_node != null and (roads_node != null or (street_node != null and street_thread == null and street_built.is_empty() and not street_full))


func _aspect() -> float:
	return maxf(0.5, size.x / maxf(1.0, size.y))


func _to_metres(point_km: Vector2) -> Vector2:
	return (point_km - origin_km) * 1000.0


func _to_km(point_m: Vector2) -> Vector2:
	return origin_km + point_m / 1000.0


func _v3(point_km: Vector2, height: float) -> Vector3:
	var metres: Vector2 = _to_metres(point_km)
	return Vector3(metres.x, height, metres.y)


# --- Camera -------------------------------------------------------------------

func _update_camera() -> void:
	if top_down:
		var look_down := Vector3(target.x, 0.0, target.y)
		var north: Vector2 = Vector2(0.0, -1.0).rotated(-yaw)
		ortho_size_m = 2.0 * distance * tan(deg_to_rad(FOV) * 0.5)
		camera.projection = Camera3D.PROJECTION_ORTHOGONAL
		camera.size = ortho_size_m
		camera.position = look_down + Vector3.UP * 4000.0
		camera.look_at(look_down, Vector3(north.x, 0.0, north.y))
		camera.near = 10.0
		camera.far = 6000.0
		environment.fog_density = 0.0
		sun.directional_shadow_max_distance = clampf(ortho_size_m * 1.5 + 4000.0, 4600.0, 16000.0)
		sun.shadow_enabled = ortho_size_m < 6000.0
		return
	var offset := Vector3(0.0, sin(PITCH), cos(PITCH)) * distance
	offset = offset.rotated(Vector3.UP, yaw)
	var look := Vector3(target.x, 0.0, target.y)
	camera.position = look + offset
	camera.look_at(look, Vector3.UP)
	camera.near = clampf(distance * 0.02, 1.0, 50.0)
	camera.far = distance * 6.0 + 5000.0
	environment.fog_density = 0.35 / (distance * 5.0)
	sun.directional_shadow_max_distance = clampf(distance * 2.5, 600.0, 12000.0)
	sun.shadow_enabled = distance < 9000.0


func _ground_at(screen_position: Vector2) -> Vector2:
	var local: Vector2 = screen_position * Vector2(viewport.size) / size.max(Vector2.ONE)
	var from: Vector3 = camera.project_ray_origin(local)
	var direction: Vector3 = camera.project_ray_normal(local)
	if direction.y > -0.0001:
		direction.y = -0.0001
	var t: float = -from.y / direction.y
	var hit: Vector3 = from + direction * t
	return Vector2(hit.x, hit.z)


## Ground position in km under a point of this control.
func world_at(screen_position: Vector2) -> Vector2:
	return _to_km(_ground_at(screen_position))


## Where a ground point appears on this control (for tests and hover cards).
func screen_of(point_km: Vector2) -> Vector2:
	var at: Vector2 = camera.unproject_position(_v3(point_km, 0.0))
	return at * size / Vector2(viewport.size).max(Vector2.ONE)


func zoom_at(screen_position: Vector2, factor: float) -> void:
	var before: Vector2 = _ground_at(screen_position)
	distance = clampf(distance / factor, MIN_DISTANCE, max_distance)
	_update_camera()
	var after: Vector2 = _ground_at(screen_position)
	target += before - after
	_clamp_target()
	_update_camera()


func rotate_by(radians: float) -> void:
	yaw = wrapf(yaw + radians, -PI, PI)
	_update_camera()


func _clamp_target() -> void:
	var limits: Rect2 = Rect2(_to_metres(city_bounds.position), city_bounds.size * 1000.0).grow(3000.0)
	target = target.clamp(limits.position, limits.end)


func _keyboard_motion(delta: float) -> void:
	var focus: Control = get_viewport().gui_get_focus_owner()
	if focus is LineEdit or focus is TextEdit or focus is SpinBox:
		return
	var step := Vector2.ZERO
	if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
		step.y -= 1.0
	if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
		step.y += 1.0
	if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
		step.x -= 1.0
	if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
		step.x += 1.0
	var turn := 0.0
	if Input.is_key_pressed(KEY_Q):
		turn += 1.0
	if Input.is_key_pressed(KEY_E):
		turn -= 1.0
	if Input.is_key_pressed(KEY_HOME):
		yaw = 0.0
		_update_camera()
	if step != Vector2.ZERO:
		target += step.normalized().rotated(-yaw) * distance * 0.9 * delta
		_clamp_target()
		_update_camera()
	if turn != 0.0:
		rotate_by(turn * 1.6 * delta)


# --- Content ------------------------------------------------------------------

func _process(delta: float) -> void:
	if not visible or host == null or host.region == null or city_id < 0:
		return
	var started: int = Time.get_ticks_msec()
	if get_global_rect().has_point(get_viewport().get_mouse_position()):
		_keyboard_motion(delta)
	check_timer -= delta
	if check_timer <= 0.0:
		check_timer = 0.5
		_refresh_content(false)
	var step: int = roundi(log(distance / 2000.0) / log(2.0))
	var key: int = hash([host.region.transit_revision, host.region.transit_lines.size(), host.region.road_geometry_revision, city_id, step, map != null and map.transit_drawing and map.transit_task == "line", map.transit_editing_line if map != null else -1])
	if key != transit_key:
		line_scale_step = step
		transit_key = key
		draft_key = 0
		road_draft_key = 0
		_replace("transit_node", _build_transit(host.region))
	_sync_draft()
	_sync_road_draft()
	_sync_junction_marks()
	if map != null and map.info_revision != info_key:
		info_key = map.info_revision
		_replace("info_node", _build_info(map.info_overlay))
	if map != null and hash([map.flow_trace_revision, line_scale_step]) != flow_key:
		flow_key = hash([map.flow_trace_revision, line_scale_step])
		_replace("flow_node", _build_flows(map.flow_trace))
	_sync_traffic()
	_sync_cars(delta)
	if heavy_frame != Engine.get_process_frames():
		_sync_parked_cars()
	while not pending.is_empty() and Time.get_ticks_msec() - started < BUILD_BUDGET_MSEC:
		_build_neighborhood(pending.pop_front())
	if pending.is_empty() and not pending_details.is_empty() and Time.get_ticks_msec() - started < BUILD_BUDGET_MSEC:
		if _build_details(pending_details[0], started + BUILD_BUDGET_MSEC):
			pending_details.pop_front()
	_build_streets()
	_place_street_names()


## Queue whatever changed: ground and water, main roads, transit lines, and each
## neighborhood whose streets or buildings changed.
func _refresh_content(force: bool) -> void:
	var region = host.region
	var key: int = hash([city_id, region.terrain.get_instance_id() if region.terrain != null else 0, region.generation_seed])
	if force or key != static_key or static_node == null:
		static_key = key
		var started: int = Time.get_ticks_msec()
		_replace("static_node", _build_static(region))
		timings["ground"] = Time.get_ticks_msec() - started
	var detailed: bool = _detail_source_ready()
	key = hash([city_id, region.road_geometry_revision, region.road_links.size(), detailed])
	if key != roads_key or (roads_node == null and not detailed):
		roads_key = key
		var started: int = Time.get_ticks_msec()
		_replace("roads_node", null if detailed else _build_main_roads(region))
		timings["main_roads"] = Time.get_ticks_msec() - started
	for neighborhood_id in region.cities[city_id]["neighborhood_ids"]:
		var chunk_key: int = _neighborhood_key(region.neighborhoods[neighborhood_id], detailed)
		var chunk: Dictionary = chunks.get(neighborhood_id, {})
		if chunk.get("key", -1) != chunk_key and not pending.has(neighborhood_id):
			pending.append(neighborhood_id)
	# Nearest neighborhoods first, so what the camera looks at fills in first.
	var look_km: Vector2 = view_center_km()
	pending.sort_custom(func(a, b): return region.neighborhoods[a].position_km.distance_squared_to(look_km) < region.neighborhoods[b].position_km.distance_squared_to(look_km))


func _replace(field: String, node: Node3D) -> void:
	var old: Node3D = get(field)
	if old != null:
		old.queue_free()
	set(field, node)
	if node != null:
		world.add_child(node)


func _neighborhood_key(neighborhood, detailed: bool) -> int:
	if neighborhood.street_layout == null or neighborhood.development_plan == null:
		return 0
	# Buildings change state only with building_geometry_revision
	# (BuildingInventory), so they are counted again only then: this runs for
	# every neighbourhood twice a second.
	var stamp: int = hash([neighborhood.get_instance_id(), neighborhood.building_geometry_revision, neighborhood.buildings.size()])
	var counted: Vector2i = building_counts.get(neighborhood.id, Vector2i.ZERO)
	if not building_counts.has(neighborhood.id) or building_count_stamps.get(neighborhood.id, 0) != stamp:
		var complete := 0
		var building := 0
		for record in neighborhood.buildings:
			if record.state == "Complete":
				complete += 1
			elif record.state == "Constructing":
				building += 1
		counted = Vector2i(complete, building)
		building_counts[neighborhood.id] = counted
		building_count_stamps[neighborhood.id] = stamp
	return hash([detailed, neighborhood.building_geometry_revision, neighborhood.development_plan.completed_phase,
		neighborhood.street_layout.closed_edges.size(), neighborhood.buildings.size(), counted.x, counted.y, neighborhood.street_layout.blocks.size()])


func _build_neighborhood(neighborhood_id: int) -> void:
	var region = host.region
	var neighborhood = region.neighborhoods[neighborhood_id]
	var old: Dictionary = chunks.get(neighborhood_id, {})
	if not old.is_empty():
		old.node.queue_free()
		built_buildings -= int(old.buildings)
	var node := Node3D.new()
	node.name = "Neighborhood%d" % neighborhood_id
	var count := 0
	if neighborhood.street_layout != null and neighborhood.development_plan != null:
		var ground := Batch.new()
		var open_step: int = neighborhood.development_plan.completed_phase
		for block in neighborhood.street_layout.blocks:
			# Planned blocks stay open country until their growth step opens.
			if int(block.get("phase", 1)) > open_step or block.get("demolished", false):
				continue
			var polygon: PackedVector2Array = block["polygon"]
			_flat_polygon(ground, polygon, 0.05, MapStyle.block_color(block))
			# The sidewalks behind the verges, along the lots.
			if not block.get("park", false):
				for walk in ParcelGeometry.walk_polygons(block):
					_flat_polygon(ground, walk, 0.06, SIDEWALK_COLOR)
		_add_mesh(node, ground, "static")
		var streets := Batch.new()
		var layout = neighborhood.street_layout
		# Fallback only: with the map's prepared features, streets come from them.
		for edge_id in (range(layout.edges.size()) if not _detail_source_ready() else []):
			if layout.classes[edge_id] != Roads.LOCAL or layout.phases[edge_id] > neighborhood.development_plan.completed_phase or layout.closed_edges.has(edge_id):
				continue
			var path: PackedVector2Array
			if layout.edge_paths.has(edge_id):
				path = layout.edge_paths[edge_id]
			else:
				var edge: Vector2 = layout.edges[edge_id]
				path = PackedVector2Array([layout.nodes[int(edge.x)], layout.nodes[int(edge.y)]])
			_ribbon(streets, path, Section.carriageway(Section.edge_section(layout, edge_id)) + 2.0 * Section.KERB_M, ROAD_LIFT[Roads.LOCAL], ROAD_COLORS[Roads.LOCAL])
		_add_mesh(node, streets, "roads")
		var buildings := Batch.new()
		for record in neighborhood.buildings:
			var full: bool = record.state == "Complete"
			if not full and record.state != "Constructing":
				continue
			# Facades in ordinary building colours: what a building is used
			# for is the Land use view's to show.
			var color: Color = _facade(record)
			if not full:
				# Going up: a pale stump.
				color = color.lerp(Color("f6f4ee"), 0.6)
				var stump: float = maxf(4.0, float(record.floors) * FLOOR_HEIGHT) * 0.35
				for footprint in record.footprints:
					_prism(buildings, footprint, stump, color)
				count += 1
				continue
			# A shade per building keeps blocks from looking stamped.
			var variant: int = posmod(hash(record.id), 10000)
			var shade: float = 0.93 + 0.07 * float(variant % 100) / 100.0
			color = Color(color.r * shade, color.g * shade, color.b * shade)
			for mass in Massing.masses(record, FLOOR_HEIGHT):
				var tint: Color = color
				match String(mass.part):
					"top": tint = color.lightened(0.05)
					"deck": tint = GARAGE_COLOR
					"gap": tint = GARAGE_OPEN_COLOR
					"gable":
						_gable(buildings, mass.polygon, float(mass.bottom), float(mass.top), ROOF_COLORS[(variant / 7) % ROOF_COLORS.size()], color)
						continue
				_prism(buildings, mass.polygon, float(mass.top), tint, float(mass.bottom))
			count += 1
		_add_mesh(node, buildings, "buildings", true)
		# Yards and trees follow in a later frame, so one district's rebuild
		# stays short.
		detail_jobs.erase(neighborhood_id)
		if not pending_details.has(neighborhood_id):
			pending_details.append(neighborhood_id)
	world.add_child(node)
	built_buildings += count
	chunks[neighborhood_id] = {"key": _neighborhood_key(neighborhood, _detail_source_ready()), "node": node, "buildings": count}


## The 2D map's prepared street features for this world, if ready.
func _detail_source() -> Dictionary:
	if map == null or map.chunk_renderer == null:
		return {}
	var source: Dictionary = map.chunk_renderer.source
	if source.is_empty() or source.get("base_only", false) or source.get("terrain") != host.region.terrain or not source.has("grid"):
		return {}
	return source


func _detail_source_ready() -> bool:
	return not _detail_source().is_empty()


## Streets from the map's features, built on a worker thread: sidewalks, road
## casing and surface, junction pads, then markings (centre and lane lines, stop
## lines, crosswalks). Restarts whenever the map publishes new features.
func _build_streets() -> void:
	if street_thread != null and not street_thread.is_alive():
		_finish_street_thread(false)
	_publish_street_meshes()
	var source: Dictionary = _detail_source()
	if source.is_empty():
		return
	var jogs_key: int = _lane_jogs_key(host.region) if host != null and host.region != null else 0
	var key: String = "%d:%d:%d:%d" % [source.epoch, city_id, source.features.size(), jogs_key]
	if key == street_key or street_thread != null or not street_batches.is_empty():
		return
	street_key = key
	labels_key = ""
	# Only the tiles the new features changed, when they were compared with
	# those the tiles were built from (MapChunkRenderer: baseline_epoch).
	var base: String = "%d:%d:%d" % [city_id, jogs_key, street_zones_key]
	var tiles: Dictionary = {}
	var full: bool = base != street_base or street_node == null or int(source.get("baseline_epoch", -2)) != street_epoch
	if not full:
		for layer in ["sidewalks", "roads", "junctions", "street_details"]:
			for rect in source.get("changed", {}).get(layer, []):
				_mark_street_tiles(tiles, rect)
	street_base = base
	street_epoch = int(source.epoch)
	if not full and tiles.is_empty():
		street_publishes += 1
		return
	street_thread = Thread.new()
	street_thread_key = key
	street_thread.start(_street_batches.bind(source, city_bounds.grow(2.0), tiles, street_zones, lane_jogs.duplicate(true)), Thread.PRIORITY_LOW)


static func _mark_street_tiles(tiles: Dictionary, rect: Rect2) -> void:
	for y in range(floori(rect.position.y / STREET_TILE_KM), floori(rect.end.y / STREET_TILE_KM) + 1):
		for x in range(floori(rect.position.x / STREET_TILE_KM), floori(rect.end.x / STREET_TILE_KM) + 1):
			tiles[Vector2i(x, y)] = true


static func _street_tile(feature: Dictionary) -> Vector2i:
	return Vector2i((Rect2(feature.bounds).get_center() / STREET_TILE_KM).floor())


## The street worker calls back into this view: let it finish before the
## view is freed (e.g. when the game quits mid-build).
func _exit_tree() -> void:
	_finish_street_thread(true)
	_drop_street_build()
	ParkingLots.finish_all()


## Frees the tiles made for a build not shown: never in the tree, they would
## leak.
func _drop_street_build() -> void:
	for node in street_built.values():
		node.free()
	street_built.clear()
	street_batches.clear()
	street_full = false


func _finish_street_thread(discard: bool) -> void:
	if street_thread == null:
		return
	var built: Dictionary = street_thread.wait_to_finish()
	street_thread = null
	if discard or street_thread_key != street_key:
		# Tiles of this build stay as they were: build them all next time.
		street_base = ""
		return
	timings["street_worker"] = built.msec
	timings["street_features"] = built.features
	timings["street_tiles"] = built.tiles.size()
	timings["street_meshes"] = 0
	_drop_street_build()
	street_full = built.full
	for tile in built.tiles:
		var node := Node3D.new()
		node.name = "Tile %d %d" % [tile.x, tile.y]
		street_built[tile] = node
		street_batches.append([tile, built.tiles[tile]])


## Turns the finished build's batches into meshes, a few a frame, and shows
## its tiles in place of the old ones once all are made.
func _publish_street_meshes() -> void:
	if street_built.is_empty() and not street_full:
		return
	var started: int = Time.get_ticks_usec()
	while not street_batches.is_empty() and Time.get_ticks_usec() - started < STREET_MESH_BUDGET_USEC:
		var next: Array = street_batches.pop_front()
		_add_mesh(street_built[next[0]], next[1], "roads")
	timings["street_meshes"] = int(timings.get("street_meshes", 0)) + (Time.get_ticks_usec() - started) / 1000
	if not street_batches.is_empty():
		return
	if street_full or street_node == null:
		var parent := Node3D.new()
		parent.name = "Streets"
		street_tiles.clear()
		for tile in street_built:
			parent.add_child(street_built[tile])
			street_tiles[tile] = street_built[tile]
		_replace("street_node", parent)
	else:
		for tile in street_built:
			if street_tiles.has(tile):
				street_tiles[tile].hide()
				street_tiles[tile].queue_free()
			street_node.add_child(street_built[tile])
			street_tiles[tile] = street_built[tile]
	street_built.clear()
	street_full = false
	street_publishes += 1


## Worker: the street geometry of each tile in `tiles` (all within `reach`
## if empty), a Batch a tile, made on helper threads (LowJobs). Returns
## {tiles: {tile: Batch}, full, features, msec}; a tile in `tiles` with no
## features left gets an empty Batch, so it is cleared.
func _street_batches(source: Dictionary, reach: Rect2, tiles: Dictionary = {}, zones: Array = [], jogs: Array = []) -> Dictionary:
	var started: int = Time.get_ticks_msec()
	var full: bool = tiles.is_empty()
	var area: Rect2 = reach
	if not full:
		var first := true
		for tile in tiles:
			var rect := Rect2(Vector2(tile) * STREET_TILE_KM, Vector2.ONE * STREET_TILE_KM)
			area = rect if first else area.merge(rect)
			first = false
		area = area.intersection(reach)
	# Each tile's features in the order drawn: by layer, then as in the map.
	var by_tile: Dictionary = {}
	for tile in tiles:
		by_tile[tile] = PackedInt32Array()
	var count := 0
	if area.has_area():
		for layer in ["sidewalks", "roads", "junctions", "street_details"]:
			for id in MapGeometry.query(source, area, layer):
				var tile: Vector2i = _street_tile(source.features[id])
				if full:
					if not by_tile.has(tile):
						by_tile[tile] = PackedInt32Array()
				elif not by_tile.has(tile):
					continue
				by_tile[tile].append(id)
				count += 1
	var zone_cells: Dictionary = {} # cell -> the zones near it
	for zone in zones:
		var cell := Vector2i((Vector2(zone[0]) / ParkedCars.ZONE_CELL_KM).floor())
		for dx in range(-1, 2):
			for dy in range(-1, 2):
				zone_cells.get_or_add(cell + Vector2i(dx, dy), []).append(zone)
	# Each feature is drawn on its own; on one thread a town's took 0.5-1 s.
	var order: Array = by_tile.keys()
	var batches: Array = []
	batches.resize(order.size())
	LowJobs.run(order.size(), func(position: int) -> void:
		var batch := Batch.new()
		for id in by_tile[order[position]]:
			var feature = _street_shape(source.features[id], zone_cells, jogs)
			if feature != null:
				_street_feature(batch, feature)
		batches[position] = batch)
	var result: Dictionary = {}
	for position in range(order.size()):
		result[order[position]] = batches[position]
	return {"tiles": result, "full": full, "features": count, "msec": Time.get_ticks_msec() - started}


## A street feature as the 3D view draws it: stall marks left out or cut by
## lots' entrances (`zone_cells`), lane lines and arrows moved where lanes
## swing out (`jogs`); null if not drawn. Any thread.
static func _street_shape(feature: Dictionary, zone_cells: Dictionary, jogs: Array):
	if feature.layer == "street_details" and ":rail:" in String(feature.get("identity", "")):
		return null # the lines' own rails are drawn, on their tracks (TRACK_RAIL_LIFT)
	var points: PackedVector2Array = feature.get("points", PackedVector2Array())
	var near: Array = zone_cells.get(Vector2i((points[0] / ParkedCars.ZONE_CELL_KM).floor()), []) if not points.is_empty() else []
	if not near.is_empty() and feature.layer == "street_details" and ":stall" in String(feature.get("identity", "")):
		var middle := Vector2.ZERO
		for point in points:
			middle += point
		if ":stall:" in String(feature.identity) and points.size() == 9:
			# A T between two bays: gone where both are, an L where one
			# is, by a lot's entrance or a house's drive.
			var mark: Variant = _entrance_mark(near, points)
			if mark == null:
				return null
			feature = feature.duplicate()
			feature.points = mark
		elif ParkedCars.in_zones(near, middle / maxf(1.0, points.size())):
			return null # a lot's entrance crosses the kerb here
	if not jogs.is_empty() and feature.layer == "street_details" and ":lane:" in String(feature.get("identity", "")):
		var opened: Array = opened_line(jogged_line(points, jogs), jogs)
		var swung: PackedVector2Array = opened[0]
		if swung.size() < 2:
			return null
		if swung != points:
			feature = feature.duplicate()
			feature.points = swung
			if opened[1]:
				feature.dashed = true
	elif not jogs.is_empty() and feature.has("moves") and not (_lane_moves(feature, jogs) is Array and _lane_moves(feature, jogs).is_empty()):
		# A lane closed by an island up to the junction, or one lane fewer
		# straight on past it.
		var moves = _lane_moves(feature, jogs)
		if moves == null:
			return null
		feature = StreetDetail.repaint_arrow(feature, moves[0], moves[1], moves[2])
	elif not jogs.is_empty() and String(feature.get("identity", "")).begins_with("arrow:"):
		# A lane arrow moves with its lane, whole, where the lane swings
		# out round an island.
		# The whole arrow by its middle, not each piece by its own.
		var centre := Vector2.ZERO
		for point in points:
			centre += point
		var moved: Vector2 = arrow_shift(feature.get("anchor", centre / maxf(1.0, points.size())), jogs)
		if moved != Vector2.ZERO:
			var shifted := PackedVector2Array()
			for point in points:
				shifted.append(point + moved)
			feature = feature.duplicate()
			feature.points = shifted
			if feature.has("anchor"):
				feature.anchor = Vector2(feature.anchor) + moved
	return feature


## A lane line swung out round the tram islands beside it, as the lanes are
## (TrafficLanes._jogged): the lines outside an island's inner lane, on its
## side of the street, move out by its width, eased over the taper at each
## end; unchanged (the same array) where no island is near.
static func jogged_line(points: PackedVector2Array, jogs: Array) -> PackedVector2Array:
	var near: Array = []
	for jog in jogs:
		var reach: float = (float(jog[2]) + float(jog[4]) + 5.0) * 0.001
		var at: Vector2 = jog[0]
		for index in range(1, points.size()):
			if at.distance_to(Geometry2D.get_closest_point_to_segment(at, points[index - 1], points[index])) < reach + 0.02:
				near.append(jog)
				break
	if near.is_empty():
		return points
	# Points every 2.5 m, so the swing is smooth.
	var dense := PackedVector2Array([points[0]])
	for index in range(1, points.size()):
		var a: Vector2 = points[index - 1]
		var b: Vector2 = points[index]
		var steps: int = maxi(1, ceili(a.distance_to(b) / 0.0025))
		for step in range(1, steps + 1):
			dense.append(a.lerp(b, float(step) / float(steps)))
	var result := PackedVector2Array()
	var moved := false
	for point in dense:
		var shift: Vector2 = jog_shift(point, near)
		if shift != Vector2.ZERO:
			moved = true
		result.append(point + shift)
	return result if moved else points


## The moves a lane arrow (StreetDetail._junction_arrows, with its moves
## and lane) allows near islands (StopSites.lane_jog), as cars take them
## (TrafficLanes): null where its lane is closed by an island behind it up
## to the junction (the block too short for it to open again), the lanes
## left taking every move; where an island just past the junction takes a
## lane of the street straight on, so one lane fewer goes straight on, the
## inner lane for left turns alone, or with no left turn there the outer
## lane for right turns alone. [] where nothing changes.
static func _lane_moves(feature: Dictionary, jogs: Array) -> Variant:
	var moves: Array = feature.moves
	var lane: int = int(feature.get("lane", 0))
	var count: int = int(feature.get("lanes", 1))
	var forward: Vector2 = feature.forward
	var closed := false
	var ahead := false
	for jog in jogs:
		if jog.size() < 10 or int(jog[5]) != 1:
			continue
		var along: Vector2 = jog[1]
		if forward.dot(along) < 0.9:
			continue
		var offset: Vector2 = Vector2(feature.anchor) - Vector2(jog[0])
		var station_m: float = offset.dot(along) * 1000.0
		var lateral_m: float = offset.dot(Vector2(-along.y, along.x)) * 1000.0
		if lateral_m <= 0.0 or lateral_m >= 15.0:
			continue
		if int(jog[9]) == 0 and station_m > 0.0 and station_m < float(jog[8]) + 10.0 and not closed and count >= 2:
			# Its lane (the inner one beside a tram or bus lane, else the
			# next out) stays closed to the junction.
			var shut: int = 0 if int(jog[7]) == 1 else 1
			if lane == shut:
				return null
			closed = true
			if lane > shut:
				lane -= 1
			count -= 1
		# An island past the junction this arrow leads to.
		if jog.size() > 10 and jog[10] != null:
			var to_junction: Vector2 = Vector2(jog[10]) - Vector2(feature.anchor)
			ahead = ahead or (station_m < 0.0 and to_junction.dot(forward) * 1000.0 > 0.0 and to_junction.dot(forward) * 1000.0 < 40.0 and absf(to_junction.cross(forward)) * 1000.0 < 20.0)
	if not closed and not ahead:
		return []
	if ahead and count >= 2 and bool(moves[1]):
		if bool(moves[0]):
			return [true, false, false] if lane == 0 else [false, true, bool(moves[2]) and lane == count - 1]
		if lane == count - 1 and bool(moves[2]):
			return [false, false, true]
		return [false, true, false]
	var left: bool = bool(moves[0]) and lane == 0
	var right: bool = bool(moves[2]) and lane == count - 1
	var straight: bool = bool(moves[1])
	if not (left or straight or right):
		left = bool(moves[0])
		right = bool(moves[2]) and not left
	return [left, straight, right]


## A lane line without the stretch where an island closes the lane inside
## it (a jog that drops its lane, StopSites.lane_jog): the line on the
## closed lane's outer side starts just past the island's nose, dashed
## (`[points, dashed]`) where the lane opens as a turning lane, else past
## where it has opened again. Mid-block, the longer part is kept.
## Unchanged (the same array) where no such island is near.
static func opened_line(points: PackedVector2Array, jogs: Array) -> Array:
	var near: Array = []
	for jog in jogs:
		if jog.size() < 6 or int(jog[5]) != 1:
			continue
		var reach_km: float = (float(jog[2]) + float(jog[4])) * 0.001
		for index in range(1, points.size()):
			if Vector2(jog[0]).distance_to(Geometry2D.get_closest_point_to_segment(jog[0], points[index - 1], points[index])) < reach_km + 0.01:
				near.append(jog)
				break
	if near.is_empty():
		return [points, false]
	var dense := PackedVector2Array([points[0]])
	for index in range(1, points.size()):
		var steps: int = maxi(1, ceili(points[index - 1].distance_to(points[index]) / 0.001))
		for step in range(1, steps + 1):
			dense.append(points[index - 1].lerp(points[index], float(step) / float(steps)))
	var runs: Array = [PackedVector2Array()]
	var cut := false
	var dashed := false
	for point in dense:
		var hidden := false
		for jog in near:
			var along: Vector2 = jog[1]
			var offset: Vector2 = point - Vector2(jog[0])
			var lateral_m: float = offset.dot(Vector2(-along.y, along.x)) * 1000.0
			var station_m: float = offset.dot(along) * 1000.0
			var edge: float = float(jog[6]) if jog.size() > 6 else StopSites.INNER_EDGE_M
			var pocket: bool = jog.size() > 8 and int(jog[7]) == 1
			# Where the lane never opens again (a short block): to the junction.
			var shut: bool = jog.size() > 9 and int(jog[9]) == 0
			if shut:
				pocket = false
			var past: float = float(jog[8]) + 10.0 - float(jog[2]) if shut else (1.0 if pocket else TrafficLanes.OPEN_PAST_M + TrafficLanes.LANE_CHANGE_M)
			if lateral_m > edge + 1.0 and lateral_m < edge + Section.LANE_M + 1.0 and station_m > -float(jog[2]) and station_m < float(jog[2]) + past:
				hidden = true
				dashed = dashed or pocket
		if hidden:
			cut = true
			if not runs[-1].is_empty():
				runs.append(PackedVector2Array())
		else:
			runs[-1].append(point)
	if not cut:
		return [points, false]
	var longest := PackedVector2Array()
	for run in runs:
		if run.size() > longest.size():
			longest = run
	return [longest, dashed]


## Where a lane arrow centred at `centre` goes round the islands of `jogs`
## (km): one where its lane is still swinging slides back along it to lie
## beside the island, where the lane runs straight, and moves out with it.
static func arrow_shift(centre: Vector2, jogs: Array) -> Vector2:
	var slide := Vector2.ZERO
	for jog in jogs:
		if float(jog[3]) <= 0.0:
			continue # the island closes its lane: nothing swings
		var along: Vector2 = jog[1]
		var right := Vector2(-along.y, along.x)
		var offset: Vector2 = centre - Vector2(jog[0])
		var lateral_m: float = offset.dot(right) * 1000.0
		if lateral_m < StopSites.INNER_EDGE_M - 0.5 or lateral_m > 20.0:
			continue
		var station_m: float = offset.dot(along) * 1000.0
		var away_m: float = absf(station_m) - float(jog[2]) + StreetDetail.ARROW_M * 0.5
		if away_m > 0.0 and away_m < float(jog[4]) + StreetDetail.ARROW_M:
			slide = -along * signf(station_m) * (away_m + 0.5) * 0.001
			break
	return slide + jog_shift(centre + slide, jogs)


## How far round the islands of `jogs` what lies at `point` swings out (km):
## only on an island's side, outside its inner lane, eased over the taper.
static func jog_shift(point: Vector2, jogs: Array) -> Vector2:
	var shift := Vector2.ZERO
	for jog in jogs:
		var along: Vector2 = jog[1]
		var right := Vector2(-along.y, along.x)
		var lateral_m: float = (point - Vector2(jog[0])).dot(right) * 1000.0
		if lateral_m < StopSites.INNER_EDGE_M - 0.5 or lateral_m > 20.0:
			continue
		var away_m: float = absf((point - Vector2(jog[0])).dot(along)) * 1000.0 - float(jog[2])
		var ease: float = 1.0 if away_m <= 0.0 else smoothstep(float(jog[4]), 0.0, away_m)
		if ease > 0.0:
			shift += right * float(jog[3]) * ease * 0.001
	return shift


## A stall's T mark (StreetDetail._t_mark's points) near lots' entrances
## and houses' drives (ParkedCars zones): null where the bays on both its
## sides are left out, an L toward the bay kept where one is, else the T.
static func _entrance_mark(zones: Array, points: PackedVector2Array) -> Variant:
	var centre: Vector2 = points[0]
	var along: Vector2 = (points[1] - points[8]).normalized()
	var half_bay: float = StreetDetail.STALL_M * 0.0005
	var ahead_gone: bool = ParkedCars.in_zones(zones, centre + along * half_bay)
	var behind_gone: bool = ParkedCars.in_zones(zones, centre - along * half_bay)
	if ahead_gone and behind_gone:
		return null
	var paint: float = StreetDetail.PAINT_M * 0.0005
	if ahead_gone:
		return PackedVector2Array([centre + along * paint, points[4], points[5], points[6], points[7], points[8]])
	if behind_gone:
		return PackedVector2Array([centre - along * paint, points[1], points[2], points[3], points[4], points[5]])
	return points


const SIDEWALK_COLOR = MapStyle.SIDEWALK
const CENTER_LINE_COLOR = Color(0.98, 0.92, 0.69)
const LANE_LINE_COLOR = Color(0.96, 0.96, 0.94)
const ROAD_TINT = Color(0.68, 0.74, 0.80)
const CASING_TINT = Color(0.48, 0.57, 0.65)


func _street_feature(street_batch: Batch, feature: Dictionary) -> void:
	var points: PackedVector2Array = feature.points
	if points.size() < 2:
		return
	match feature.layer:
		"sidewalks":
			if feature.kind != "line":
				return # the walks along the lots: drawn with the blocks
			_ribbon(street_batch, points, float(feature.get("meters", 4.0)), 0.06, SIDEWALK_COLOR, PackedFloat32Array(), true, feature.get("end_normals", []), feature.get("breaks", {}))
		"roads":
			if feature.kind != "line":
				return
			var highway: bool = feature.get("highway", false)
			var lanes: int = feature.get("lanes", 1)
			var style: int = int(feature.get("style", MapStyle.RoadStyle.HIGHWAY if highway else MapStyle.RoadStyle.ARTERIAL))
			var base: Color = MapStyle.ROAD_COLORS[clampi(style, 0, MapStyle.ROAD_COLORS.size() - 1)]
			var half: float = Section.carriageway(String(feature.section) if feature.has("section") else "Highway" if highway else String(feature.get("road_class", "Local")), lanes) * 0.5
			# As on the map up close: a curb-coloured edge around the carriageway.
			var cuts: Array = feature.get("end_normals", [])
			var breaks: Dictionary = feature.get("breaks", {})
			_ribbon(street_batch, points, (half + (2.0 if highway else Section.KERB_M)) * 2.0, 0.09, base.lerp(CASING_TINT, 0.28), PackedFloat32Array(), true, cuts, breaks)
			_ribbon(street_batch, points, half * 2.0, 0.11, ROAD_TINT if style <= MapStyle.RoadStyle.COLLECTOR else base, PackedFloat32Array(), true, cuts, breaks)
		"junctions":
			if feature.kind == "line":
				# A kerb round a corner.
				_ribbon(street_batch, points, float(feature.get("meters", Section.KERB_M)), float(feature.get("lift", 0.13)), feature.get("color", ROAD_TINT), PackedFloat32Array(), false)
			elif feature.kind == "block":
				# Kerb paint stands a little above the junction patches so
				# overlapping pieces do not fight.
				var lift := float(feature.get("lift", 0.12))
				if _convex(points):
					_fan(street_batch, points, lift, feature.get("color", ROAD_TINT))
				else:
					_flat_polygon(street_batch, points, lift, feature.get("color", ROAD_TINT))
		"street_details":
			if feature.kind == "block" and feature.has("local_pieces"):
				# A painted symbol's strokes: its anchor placed once, their
				# corners in metres from it (exact, unlike map points).
				var base: Vector2 = _to_metres(feature.anchor)
				var height := float(feature.get("lift", 0.15))
				var color: Color = feature.get("color", LANE_LINE_COLOR)
				for corners in feature.local_pieces:
					var first := Vector3(base.x + corners[0].x, height, base.y + corners[0].y)
					for index in range(1, corners.size() - 1):
						street_batch.triangle(first, Vector3(base.x + corners[index].x, height, base.y + corners[index].y), Vector3(base.x + corners[index + 1].x, height, base.y + corners[index + 1].y), Vector3.UP, color)
			elif feature.kind == "block":
				_fan(street_batch, points, float(feature.get("lift", 0.15)), feature.get("color", LANE_LINE_COLOR))
				if feature.has("walls"):
					# A raised piece (a separator): its sides down to the road.
					_walls(street_batch, points, float(feature.walls), float(feature.get("lift", 0.15)), feature.get("wall_color", feature.get("color", LANE_LINE_COLOR)))
			else:
				var slot: int = feature.get("slot", -7)
				if slot == -9:
					return # parcel outlines stay a map-only detail
				var width: float = maxf(0.2, float(feature.get("meters", 0.12)))
				var color: Color = CENTER_LINE_COLOR if slot == -6 else LANE_LINE_COLOR
				if feature.get("dashed", false):
					# A turning lane's line: 3 m dashes, 3 m apart.
					for dash in _dash_pieces(points, 3.0, 3.0):
						_ribbon(street_batch, dash, width, 0.14, color, PackedFloat32Array(), false)
				else:
					_ribbon(street_batch, points, width, 0.14, color, PackedFloat32Array(), false)


## A line (km) cut into dashes `dash_m` long, `gap_m` apart.
static func _dash_pieces(points: PackedVector2Array, dash_m: float, gap_m: float) -> Array:
	var result: Array = []
	var piece := PackedVector2Array()
	var phase := 0.0 # metres into the current dash and gap
	for index in range(1, points.size()):
		var a: Vector2 = points[index - 1]
		var b: Vector2 = points[index]
		var length_m: float = a.distance_to(b) * 1000.0
		var at := 0.0
		while at < length_m:
			var on: bool = phase < dash_m
			var step: float = minf(length_m - at, (dash_m - phase) if on else (dash_m + gap_m - phase))
			if on:
				if piece.is_empty():
					piece.append(a.lerp(b, at / length_m))
				piece.append(a.lerp(b, (at + step) / length_m))
			at += step
			phase += step
			if phase >= dash_m and not piece.is_empty():
				result.append(piece)
				piece = PackedVector2Array()
			if phase >= dash_m + gap_m:
				phase = 0.0
	if piece.size() >= 2:
		result.append(piece)
	return result


## Street names lying on the road, upright for the current heading, when the
## camera is close enough to read them.
func _place_street_names() -> void:
	var source: Dictionary = _detail_source()
	var close: bool = distance < 1800.0 and not source.is_empty()
	var key: String = "" if not close else "%d:%d:%d:%d:%d" % [source.epoch, roundi(target.x / (distance * 0.2)), roundi(target.y / (distance * 0.2)), roundi(log(distance) / log(1.25)), roundi(yaw / 0.3)]
	if key == labels_key:
		return
	labels_key = key
	var node := Node3D.new()
	node.name = "StreetNames"
	_replace("labels_node", node)
	if not close:
		return
	var center: Vector2 = view_center_km()
	var radius_km: float = distance * 0.0011
	var grid: Dictionary = source.get("label_grid", {})
	var first := Vector2i(((center - Vector2.ONE * radius_km) / 0.25).floor())
	var last := Vector2i(((center + Vector2.ONE * radius_km) / 0.25).floor())
	var candidates: Array = []
	for y in range(first.y, last.y + 1):
		for x in range(first.x, last.x + 1):
			candidates.append_array(grid.get(Vector2i(x, y), []))
	candidates.sort_custom(func(a, b): return int(a.local) < int(b.local) if a.local != b.local else a.point.distance_squared_to(center) < b.point.distance_squared_to(center))
	var text_height: float = clampf(distance * 0.012, 4.0, 14.0)
	var placed: Array = []
	var names: Dictionary = {}
	for candidate in candidates:
		if placed.size() >= 70:
			break
		var text_length: float = float(String(candidate.name).length()) * text_height * 0.55
		if candidate.length * 1000.0 < text_length + text_height * 2.0:
			continue
		if names.has(candidate.name) and candidate.point.distance_to(names[candidate.name]) < maxf(0.3, distance * 0.0005):
			continue
		if placed.any(func(other): return other.distance_to(candidate.point) * 1000.0 < text_length * 0.6 + text_height):
			continue
		placed.append(candidate.point)
		names[candidate.name] = candidate.point
		var direction: Vector2 = candidate.direction
		var on_screen: float = wrapf(direction.angle() + yaw, -PI, PI)
		if absf(on_screen) > PI * 0.5:
			direction = -direction
		var label := Label3D.new()
		label.text = candidate.name
		label.font_size = 48
		label.outline_size = 12
		label.pixel_size = text_height / 48.0
		label.modulate = Color("56636d")
		label.outline_modulate = Color("f9f9f7")
		label.billboard = BaseMaterial3D.BILLBOARD_DISABLED
		label.double_sided = false
		label.no_depth_test = true # names stay readable behind tall buildings, as on a map
		label.position = _v3(candidate.point, 0.4)
		label.basis = Basis(Vector3.UP, atan2(-direction.y, direction.x)) * Basis(Vector3.RIGHT, -PI * 0.5)
		node.add_child(label)


func _build_static(region) -> Node3D:
	var node := Node3D.new()
	node.name = "Ground"
	var span: Rect2 = city_bounds.grow(maxf(40.0, maxf(city_bounds.size.x, city_bounds.size.y) * 4.0))
	var ground := Batch.new()
	var land: PackedVector2Array = region.terrain.land_polygon if region.terrain != null else PackedVector2Array()
	if land.size() >= 3:
		# Sea everywhere, land on top (only the part near the city matters).
		_flat_polygon(ground, _rect_polygon(span), -0.6, MapStyle.WATER)
		var clipped: Array = Geometry2D.intersect_polygons(land, _rect_polygon(span))
		for piece in clipped:
			_flat_polygon(ground, piece, -0.4, MapStyle.LAND)
	else:
		_flat_polygon(ground, _rect_polygon(span), -0.4, MapStyle.LAND)
	var water := Batch.new()
	if region.terrain != null:
		for lake in region.terrain.lakes:
			var polygon: PackedVector2Array = lake["polygon"]
			if polygon.size() >= 3 and span.intersects(_bounds(polygon)):
				_flat_polygon(water, polygon, -0.2, MapStyle.WATER)
		for river in region.terrain.rivers:
			var points: PackedVector2Array = river["points"]
			if points.size() >= 2 and span.intersects(_bounds(points)):
				var widths: PackedFloat32Array = river["widths_km"]
				_ribbon(water, points, float(river["width_km"]) * 1000.0, -0.15, MapStyle.WATER, widths)
	_add_mesh(node, ground, "static")
	_add_mesh(node, water, "static")
	return node


func _build_main_roads(region) -> Node3D:
	var node := Node3D.new()
	node.name = "MainRoads"
	var reach: Rect2 = city_bounds.grow(6.0)
	var batch := Batch.new()
	for link in region.road_links:
		if link.points.size() < 2 or not reach.intersects(_bounds(link.points)):
			continue
		var width: float = Section.carriageway(Section.link_section(link)) + 2.0 * (0.0 if link.road_class == "Highway" else Section.KERB_M)
		_ribbon(batch, link.points, width, ROAD_LIFT.get(link.road_class, 0.12), ROAD_COLORS.get(link.road_class, ROAD_COLORS[Roads.COLLECTOR]))
	_add_mesh(node, batch, "roads")
	return node


func _build_transit(region) -> Node3D:
	var node := Node3D.new()
	node.name = "Transit"
	var drafting: bool = map != null and map.transit_drawing and map.transit_task == "line"
	var colors: Dictionary = {}
	var headings: Dictionary = {}
	for line in region.transit_lines:
		for index in range(line.get("stop_ids", []).size()):
			var stop_id: int = int(line.stop_ids[index])
			if not colors.has(stop_id):
				colors[stop_id] = Color(String(line.color))
				# Elevated stations line up with their viaduct.
				var stop_points: PackedVector2Array = line.stop_points
				var other: Vector2 = stop_points[index + 1] if index + 1 < stop_points.size() else stop_points[maxi(0, index - 1)]
				if other.distance_to(stop_points[index]) > 0.001:
					headings[stop_id] = (other - stop_points[index]).angle()
		if not TransitNetwork.line_cities(line).has(city_id):
			continue
		# Drawing a new line, the others step back.
		var color := Color(String(line.color))
		if drafting:
			color = color.lerp(DIMMED_LINE, 0.45)
		# A line being reshaped is drawn as the draft.
		if not drafting or int(line.id) != map.transit_editing_line:
			_add_line(node, line, color, 1.2, drafting)
		if line.mode == TransitNetwork.TRAM:
			_add_rails(node, line)
	var stops := Batch.new()
	for stop in region.transit_stops:
		if int(stop.city_id) == city_id and stop.mode == TransitNetwork.METRO:
			_add_stop(stops, stop, colors.get(int(stop.id), STOP_GREY), headings.get(int(stop.id), float(stop.heading)), int(stop.get("side", 1)))
	# Bus and tram stops as part of the street (StopSites): a line running
	# both ways stops on the far side too; a bus stop sharing a tram's
	# platform has nothing of its own.
	for site in StopSites.for_city(region, city_id):
		if not site.has("shared"):
			_add_site(stops, site, colors.get(int(site.stop_id), STOP_GREY))
	_add_mesh(node, stops, "buildings", true)
	return node


## `ticks_close`: up close too, bar its stops (they are street furniture
## there otherwise), as while a line is being drawn.
func _add_line(node: Node3D, line: Dictionary, color: Color, lift: float, ticks_close: bool = false) -> void:
	var ribbon := Batch.new()
	var path: PackedVector2Array = line.path_points
	var mode: String = String(line.get("mode", TransitNetwork.BUS))
	var loop: bool = bool(line.get("loop", false))
	if mode != TransitNetwork.METRO:
		# Corners taken on the vehicle's turning radius.
		path = TransitNetwork.rounded_path(path, mode, loop)
	if loop and path.size() > 1 and mode != TransitNetwork.METRO:
		path = path.duplicate()
		path.append(path[0])
	var scale: float = _line_scale()
	if mode == TransitNetwork.METRO:
		_add_metro(ribbon, line, path, color, lift, scale)
		_add_mesh(node, ribbon, "transit", true)
		return
	# One stroke per direction in the lane it drives in (traffic keeps right):
	# up close a painted stripe on the lane, further out a raised ribbon.
	var close: bool = line_scale_step < 0
	var width_m: float = 1.2 if close else 4.5 * scale
	var offset_m: float = LANE_OFFSET_M if close else 2.6 * scale
	var height: float = 0.17 if close else lift * scale
	for direction in ([1] if loop else [1, -1]):
		var points: PackedVector2Array = path.duplicate()
		if direction < 0:
			points.reverse()
		# A loop laid out at its termini: one track past the platform.
		var lane: PackedVector2Array
		if loop:
			lane = TransitNetwork.lane_path(line, points, offset_m / 1000.0, host.region if close and host != null else null)
		elif close and mode == TransitNetwork.TRAM and host != null:
			# Up close a tram's stripe follows its track into the kerb lane.
			var tram_points: PackedVector2Array = TransitNetwork.tram_lane_points(host.region, points)
			lane = _spread_path(tram_points, offset_m, TransitNetwork.tram_spread(host.region, tram_points), 0.0)
		else:
			lane = _offset_path(points, offset_m)
		_ribbon(ribbon, lane, width_m, height, color)
		_lane_arrows(ribbon, lane, (40.0 if close else 70.0 * scale), width_m * (1.0 if close else 0.8), height + 0.03 * (1.0 if close else scale), Color.WHITE)
	if not close:
		_stop_ticks(ribbon, line, color, loop, offset_m, width_m, height)
	elif ticks_close:
		_stop_ticks(ribbon, line, color, loop, offset_m, maxf(width_m, 4.0 * _metres_per_pixel()), height + 0.3)
	if not close and line.get("stop_ids", []).is_empty():
		for stop in line.stop_points:
			_disc(ribbon, stop, 9.0 * scale, (lift + 0.3) * scale, Color.WHITE)
			_disc(ribbon, stop, 6.0 * scale, (lift + 0.4) * scale, color)
	_add_mesh(node, ribbon, "transit")


## Where a line stops, a bar across its strokes, white in a casing of the
## line's colour, as on a transit map: across both directions for a line
## that runs back and forth, out to its own side for a loop.
func _stop_ticks(batch: Batch, line: Dictionary, color: Color, loop: bool, offset_m: float, width_m: float, height: float) -> void:
	if host == null or host.region == null:
		return
	for stop_id in line.get("stop_ids", []):
		var stop: Dictionary = TransitNetwork.find_stop(host.region, int(stop_id))
		if stop.is_empty() or not stop.has("side"):
			continue
		var travel: Vector2 = TransitNetwork.travel_vector(stop)
		var right := Vector2(-travel.y, travel.x)
		var reach: float = offset_m + width_m * 0.9
		var from: Vector2 = stop.point - right * (width_m * 0.6 if loop else reach) / 1000.0
		var to: Vector2 = stop.point + right * reach / 1000.0
		_ribbon(batch, PackedVector2Array([from, to]), width_m * 1.9, height + 0.04, color.darkened(0.15), PackedFloat32Array(), true)
		var inset: Vector2 = (to - from).normalized() * width_m * 0.3 / 1000.0
		_ribbon(batch, PackedVector2Array([from + inset, to - inset]), width_m * 1.1, height + 0.06, Color.WHITE, PackedFloat32Array(), false)


## Flat chevrons every spacing_m metres along a path, pointing along it.
func _lane_arrows(batch: Batch, lane: PackedVector2Array, spacing_m: float, size_m: float, height: float, color: Color) -> void:
	var next: float = spacing_m * 0.5
	var along := 0.0
	for index in range(1, lane.size()):
		var a: Vector2 = lane[index - 1]
		var b: Vector2 = lane[index]
		var step: float = a.distance_to(b) * 1000.0
		if step <= 0.01:
			continue
		var direction: Vector2 = (b - a).normalized()
		while next <= along + step:
			var at: Vector2 = a + direction * (next - along) / 1000.0
			var right := Vector2(-direction.y, direction.x)
			var tip: Vector2 = at + direction * size_m * 0.5 / 1000.0
			var wing: Vector2 = at - direction * size_m * 0.5 / 1000.0
			_ribbon(batch, PackedVector2Array([wing + right * size_m * 0.45 / 1000.0, tip]), size_m * 0.22, height, color, PackedFloat32Array(), false)
			_ribbon(batch, PackedVector2Array([wing - right * size_m * 0.45 / 1000.0, tip]), size_m * 0.22, height, color, PackedFloat32Array(), false)
			next += spacing_m
		along += step


## Double tram track laid in the street: a paved bed and four rails, round
## corners on the tram's turning radius. Where the line turns back (a
## terminus, TransitNetwork.lane_layout), the double track ends in a crossover
## before the platform and one track runs on past it to the tip, where the
## tram reverses.
func _add_rails(node: Node3D, line: Dictionary) -> void:
	var loop: bool = bool(line.get("loop", false))
	var path: PackedVector2Array = TransitNetwork.rounded_path(line.path_points, TransitNetwork.TRAM, loop)
	if loop and path.size() > 1:
		path = path.duplicate()
		path.append(path[0])
	var batch := Batch.new()
	var region = host.region if host != null else null
	path = TransitNetwork.tram_lane_points(region, path)
	var layout: Dictionary = TransitNetwork.lane_layout(line, path)
	var points: PackedVector2Array = layout.points
	# Out in the kerb lane where the street has no parking lane.
	var spread: PackedFloat32Array = TransitNetwork.tram_spread(region, points)
	var near: PackedByteArray = layout.near
	var tips: PackedInt32Array = TransitNetwork.reversals(points)
	# Each point's track centre: `place` is by travel_normal (at a reversal,
	# the way in), so the tip lies on the same track from either side.
	var centres := PackedVector2Array()
	for index in range(points.size()):
		centres.append(points[index] + TransitNetwork.travel_normal(points, index) * 1.75 * float(layout.place[index]) * spread[index] / 1000.0)
	# Runs between reversals; each split into the double track and, by a
	# terminus, the tram's own track only.
	var start := 0
	for end in Array(tips) + [points.size() - 1]:
		var index: int = start
		while index < end:
			var terminus: bool = near[index] == 1 or near[index + 1] == 1
			var first: int = index
			while index < end and (near[index] == 1 or near[index + 1] == 1) == terminus:
				index += 1
			if index == first:
				break
			var piece: PackedVector2Array = points.slice(first, index + 1)
			if not terminus:
				var piece_spread: PackedFloat32Array = spread.slice(first, index + 1)
				for track in [-1.75, 1.75]:
					_ribbon(batch, _spread_path(piece, track, piece_spread, 0.0), 3.5, 0.125, TRACK_BED, PackedFloat32Array(), false)
					for rail in [-0.72, 0.72]:
						_ribbon(batch, _spread_path(piece, track, piece_spread, rail), 0.16, TRACK_RAIL_LIFT, RAIL_COLOR, PackedFloat32Array(), false)
				continue
			# The bed follows the track, through the crossover too: from either
			# way the two make the parallel tracks and the S between them.
			_ribbon(batch, centres.slice(first, index + 1), 3.2, 0.126, TRACK_BED, PackedFloat32Array(), false)
			for rail in [-0.72, 0.72]:
				var rails := PackedVector2Array()
				for k in range(first, index + 1):
					# Sideways to the track itself, so the rails stay a gauge
					# apart through the crossover.
					var along: Vector2 = (centres[mini(index, k + 1)] - centres[maxi(first, k - 1)]).normalized()
					rails.append(centres[k] + Vector2(-along.y, along.x) * rail / 1000.0)
				_ribbon(batch, rails, 0.16, TRACK_RAIL_LIFT, RAIL_COLOR, PackedFloat32Array(), false)
		start = end
	# Through a junction between two stretches of its own lane, the lane's
	# red carries on over the track bed (on the stretches the lane's strip
	# covers the bed).
	# Every 2 m, so a junction crossed straight has points in it.
	var fine := PackedVector2Array()
	var fine_spread := PackedFloat32Array()
	var fine_centres := PackedVector2Array()
	var fine_near := PackedByteArray()
	for k in range(points.size()):
		if k > 0:
			var steps: int = ceili(points[k - 1].distance_to(points[k]) / 0.002)
			for step in range(1, steps):
				var t: float = float(step) / float(steps)
				fine.append(points[k - 1].lerp(points[k], t))
				fine_spread.append(lerpf(spread[k - 1], spread[k], t))
				fine_centres.append(centres[k - 1].lerp(centres[k], t))
				fine_near.append(maxi(near[k - 1], near[k]))
		fine.append(points[k])
		fine_spread.append(spread[k])
		fine_centres.append(centres[k])
		fine_near.append(near[k])
	points = fine
	spread = fine_spread
	centres = fine_centres
	near = fine_near
	var owned: PackedByteArray = _own_lane_points(region, line, points)
	var index := 0
	while index < points.size() - 1:
		if owned[index] != 2 or owned[index + 1] != 2:
			index += 1
			continue
		var first: int = index
		while index < points.size() - 1 and owned[index + 1] == 2:
			index += 1
		var run_spread: PackedFloat32Array = spread.slice(maxi(0, first - 1), mini(points.size(), index + 2))
		var run: PackedVector2Array = points.slice(maxi(0, first - 1), mini(points.size(), index + 2))
		if near.slice(first, index + 1).has(1):
			_ribbon(batch, centres.slice(maxi(0, first - 1), mini(points.size(), index + 2)), 3.2, 0.128, StreetDetail.STRIP_COLORS[Section.TRAM], PackedFloat32Array(), false)
		else:
			for track in [-1.75, 1.75]:
				_ribbon(batch, _spread_path(run, track, run_spread, 0.0), 3.5, 0.128, StreetDetail.STRIP_COLORS[Section.TRAM], PackedFloat32Array(), false)
	_add_mesh(node, batch, "roads")


## Per point of a tram line's track: 1 on a street where it has its own
## lane, 0 on one where it has not, 2 in a junction (on no street) between
## two of its own lanes.
static func _own_lane_points(region, line: Dictionary, points: PackedVector2Array) -> PackedByteArray:
	var result := PackedByteArray()
	result.resize(points.size())
	result.fill(0)
	if region == null or points.size() < 2:
		return result
	var Policies = load("res://scripts/simulation/street_policies.gd")
	var roads: Array = []
	for ref in Policies.line_roads(region, line):
		var facts: Dictionary = Policies.road(region, ref)
		var road_points: PackedVector2Array = facts.get("points", PackedVector2Array())
		if road_points.size() < 2:
			continue
		var section: String = ""
		if ref.has("link_id"):
			var at: int = load("res://scripts/simulation/road_graph.gd").link_index(region, int(ref.link_id))
			section = Section.link_section(region.road_links[at]) if at >= 0 else ""
		else:
			section = Section.edge_section(region.neighborhoods[int(ref.neighborhood_id)].street_layout, int(ref.edge_id))
		roads.append([road_points, section != "" and Section.count(section, Section.TRAM) > 0])
	# -1: on no street (in a junction).
	var states: Array = []
	for point in points:
		var state := -1
		for entry in roads:
			var road_points: PackedVector2Array = entry[0]
			# Not within the junction at either end of the street.
			if point.distance_to(road_points[0]) < 0.012 or point.distance_to(road_points[road_points.size() - 1]) < 0.012:
				continue
			for segment in range(1, road_points.size()):
				if Geometry2D.get_closest_point_to_segment(point, road_points[segment - 1], road_points[segment]).distance_to(point) < 0.008:
					state = 1 if entry[1] else 0
					break
			if state >= 0:
				break
		states.append(state)
	for index in range(points.size()):
		if states[index] >= 0:
			result[index] = states[index]
			continue
		var before := -1
		for k in range(index - 1, -1, -1):
			if states[k] >= 0:
				before = states[k]
				break
		var after := -1
		for k in range(index + 1, points.size()):
			if states[k] >= 0:
				after = states[k]
				break
		result[index] = 2 if before == 1 and after == 1 else 0
	return result


## A polyline moved sideways by offset_m (positive = right of travel).
## `path` moved `track_m` times each point's spread (TransitNetwork.tram_spread)
## right of travel, then `extra_m` more: a tram track or one of its rails.
func _spread_path(path: PackedVector2Array, track_m: float, spread: PackedFloat32Array, extra_m: float) -> PackedVector2Array:
	var result := PackedVector2Array()
	for index in range(path.size()):
		result.append(path[index] + TransitNetwork.travel_normal(path, index) * (track_m * spread[index] + extra_m) / 1000.0)
	return result


func _offset_path(path: PackedVector2Array, offset_m: float) -> PackedVector2Array:
	var result := PackedVector2Array()
	var count: int = path.size()
	for index in range(count):
		var before: Vector2 = path[maxi(0, index - 1)]
		var after: Vector2 = path[mini(count - 1, index + 1)]
		var along: Vector2 = (after - before).normalized()
		var incoming: Vector2 = (path[index] - before).normalized()
		if along == Vector2.ZERO or (incoming != Vector2.ZERO and (after - path[index]).normalized().dot(incoming) < -0.85):
			# Turning back: the lane runs to the end on its own side and
			# crosses over on the way back.
			along = incoming
		if along == Vector2.ZERO:
			result.append(path[index])
			continue
		result.append(path[index] + Vector2(-along.y, along.x) * offset_m / 1000.0)
	return result


## A bus or tram stop where it meets the street (StopSites): a sidewalk
## bulb across the parking lane, a refuge island beside the tram's lane with
## a crossing to the kerb, a street stop (where a drive is in the way: the
## parking lane cleared and painted, a pole at the kerb), or a painted box at
## the kerb; each with a shelter (or pole) in the line colour.
func _add_site(batch: Batch, site: Dictionary, color: Color) -> void:
	var along: Vector2 = site.along
	var right: Vector2 = site.right
	var half: float = site.half_m
	var tram: bool = String(site.mode) == TransitNetwork.TRAM
	match String(site.kind):
		StopSites.BULB:
			var top: float = 0.3 if tram else 0.2
			_prism(batch, StopSites.platform(site), top, SIDEWALK_COLOR.darkened(0.04) if not tram else PLATFORM_COLOR, 0.08)
			# The edge the doors open onto.
			_ribbon(batch, PackedVector2Array([StopSites.at(site, -half, site.edge_m + 0.35), StopSites.at(site, half, site.edge_m + 0.35)]), 0.5, top + 0.01, TACTILE_COLOR, PackedFloat32Array(), false)
			_shelter(batch, StopSites.at(site, 0.0, site.kerb_m - 0.3), along, right, color, top)
		StopSites.ISLAND:
			var inner: float = site.edge_m
			var outer: float = inner + StopSites.ISLAND_M
			_prism(batch, StopSites.platform(site), 0.3, PLATFORM_COLOR, 0.08)
			_ribbon(batch, PackedVector2Array([StopSites.at(site, -half, inner + 0.35), StopSites.at(site, half, inner + 0.35)]), 0.5, 0.31, TACTILE_COLOR, PackedFloat32Array(), false)
			# A railing along the cars' side, open at the end riders come from:
			# the junction's, or the tail with the zebra.
			var open_end: float = float(site.get("square_end", -1))
			_box(batch, StopSites.at(site, -open_end * 2.0, outer - 0.15), along, half * 2.0 - 4.0, 0.08, 0.3, 1.2, Color("6d7478"))
			_shelter(batch, StopSites.at(site, 0.0, (inner + outer) * 0.5 - 0.2), along, right, color, 0.3)
			# Riders reach an island at a junction over its crosswalk; one with
			# no junction near has a zebra from its tail to the kerb.
			var kerb: float = site.kerb_m
			var stripe: float = outer + 0.4 if not site.has("junction") else kerb
			while stripe < kerb - 0.3:
				_ribbon(batch, PackedVector2Array([StopSites.at(site, -half + 0.5, stripe), StopSites.at(site, -half + 3.5, stripe)]), 0.5, 0.145, StreetDetail.PAINT_COLOR, PackedFloat32Array(), false)
				stripe += 1.0
		StopSites.STREET:
			# A drive is in the way of a bulb: the parking lane is cleared
			# along the stop, its kerb red and a box painted where riders
			# step off, with a pole at the kerb in place of a shelter.
			var kerb: float = site.kerb_m
			var lane_in: float = kerb - float(site.parking_m) + 0.3
			var box := PackedVector2Array([StopSites.at(site, -half, lane_in), StopSites.at(site, half, lane_in), StopSites.at(site, half, kerb - 0.2), StopSites.at(site, -half, kerb - 0.2), StopSites.at(site, -half, lane_in)])
			_ribbon(batch, box, 0.2, 0.145, BUS_BAY, PackedFloat32Array(), false)
			_ribbon(batch, PackedVector2Array([StopSites.at(site, -half - 1.0, kerb - 0.1), StopSites.at(site, half + 1.0, kerb - 0.1)]), 0.25, 0.15, StreetDetail.NO_PARKING_COLOR, PackedFloat32Array(), false)
			var pole: Vector2 = StopSites.at(site, half - 0.5, kerb + 0.5)
			_box(batch, pole, along, 0.12, 0.12, 0.0, 2.9, Color("6d7478"))
			_box(batch, pole, along, 0.06, 0.7, 2.2, 2.9, color)
		_:
			# The bus halts in the kerb lane: a box painted there.
			var lane_in: float = site.edge_m - Section.lane_m(String(site.road_class)) + 0.3
			var lane_out: float = site.edge_m - 0.3
			var box := PackedVector2Array([StopSites.at(site, -half, lane_in), StopSites.at(site, half, lane_in), StopSites.at(site, half, lane_out), StopSites.at(site, -half, lane_out), StopSites.at(site, -half, lane_in)])
			_ribbon(batch, box, 0.2, 0.145, BUS_BAY, PackedFloat32Array(), false)
			_shelter(batch, StopSites.at(site, 0.0, site.kerb_m + Section.walk_middle(site.get("section", site.road_class))), along, right, color)


## A metro station: its entrance at the kerb, or an elevated station.
func _add_stop(batch: Batch, stop: Dictionary, color: Color, heading: float, side_sign: int = 1) -> void:
	var at: Vector2 = stop.point
	var road_class: String = String(stop.get("road_class", Roads.LOCAL))
	var along := Vector2.from_angle(float(stop.heading))
	# Towards the curb the stop stands on.
	var side := Vector2(-along.y, along.x) * float(side_sign)
	var curb_m: float = Section.carriageway(road_class) * 0.5
	var walk_m: float = curb_m + Section.walk_middle(road_class)
	match String(stop.mode):
		TransitNetwork.METRO:
			if String(stop.get("construction", "")) == TransitNetwork.ELEVATED:
				var deck := Vector2.from_angle(heading)
				_box(batch, at, deck, 64.0, 13.0, VIADUCT_M - 1.4, VIADUCT_M + 0.3, Color("b9bdbf"))
				_box(batch, at, deck, 56.0, 12.0, VIADUCT_M + 3.4, VIADUCT_M + 3.8, color.lerp(Color.WHITE, 0.35))
				for end in [-24.0, 24.0]:
					for edge in [-4.5, 4.5]:
						var post: Vector2 = at + deck * end / 1000.0 + Vector2(-deck.y, deck.x) * edge / 1000.0
						_box(batch, post, deck, 1.4, 1.4, 0.0, VIADUCT_M - 1.4, Color("8d9396"))
						_box(batch, post, deck, 0.3, 0.3, VIADUCT_M + 0.3, VIADUCT_M + 3.4, Color("6d7478"))
				_box(batch, at + side * walk_m / 1000.0, along, 6.0, 2.6, 0.0, VIADUCT_M - 1.4, Color("9aa0a3"))
			else:
				var entrance: Vector2 = at + side * walk_m / 1000.0
				_box(batch, entrance, along, 4.0, 2.6, 0.0, 2.7, Color("4c565c"))
				_box(batch, entrance, along, 4.3, 2.9, 2.7, 3.0, color)
			_sign(batch, at + side * (walk_m + 2.2) / 1000.0 + along * 3.0 / 1000.0, color, true)


## A bus or tram shelter: glass back wall, dark roof, and a sign post in the line colour.
func _shelter(batch: Batch, at: Vector2, along: Vector2, side: Vector2, color: Color, base: float = 0.0) -> void:
	_box(batch, at + side * 0.7 / 1000.0, along, 4.2, 0.12, base, base + 2.4, Color("9fc3cf"))
	_box(batch, at, along, 4.6, 1.8, base + 2.4, base + 2.6, Color("3a464c"))
	for end in [-2.1, 2.1]:
		_box(batch, at + along * end / 1000.0 + side * 0.7 / 1000.0, along, 0.12, 0.12, base, base + 2.4, Color("3a464c"))
	_sign(batch, at + along * 3.4 / 1000.0 - side * 0.4 / 1000.0, color, false, base)


func _sign(batch: Batch, at: Vector2, color: Color, square: bool, base: float = 0.0) -> void:
	_box(batch, at, Vector2.RIGHT, 0.12, 0.12, base, base + 3.0, Color("3a464c"))
	var panel: float = 0.9 if square else 0.6
	_box(batch, at, Vector2.RIGHT, panel, panel, base + 3.0, base + 3.0 + panel, color)


## An oriented box: length along `along`, width across it, from bottom to top (metres).
func _box(batch: Batch, center_km: Vector2, along: Vector2, length_m: float, width_m: float, bottom: float, top: float, color: Color) -> void:
	var a: Vector2 = along.normalized() * length_m * 0.5 / 1000.0
	var b := Vector2(-along.y, along.x).normalized() * width_m * 0.5 / 1000.0
	var corners := [center_km - a - b, center_km + a - b, center_km + a + b, center_km - a + b]
	var wall: Color = color.darkened(0.08)
	for index in range(4):
		var p: Vector2 = corners[index]
		var q: Vector2 = corners[(index + 1) % 4]
		var middle: Vector2 = (p + q) * 0.5 - center_km
		var normal := Vector3(middle.x, 0.0, middle.y).normalized()
		batch.quad(_v3(p, bottom), _v3(q, bottom), _v3(q, top), _v3(p, top), normal, wall)
	batch.quad(_v3(corners[0], top), _v3(corners[1], top), _v3(corners[2], top), _v3(corners[3], top), Vector3.UP, color)


## Metro legs run straight: viaducts on pillars well above the street, tunnels as
## a dim band at street level. Stations sit at the height of their legs.
func _add_metro(batch: Batch, line: Dictionary, path: PackedVector2Array, color: Color, lift: float, scale: float) -> void:
	var kinds: Array = line.get("segments", [])
	var deck: float = maxf(VIADUCT_M, lift * scale)
	var station_heights: Dictionary = {}
	for leg in range(path.size() - 1):
		var elevated: bool = leg < kinds.size() and kinds[leg] == TransitNetwork.ELEVATED
		var piece := PackedVector2Array([path[leg], path[leg + 1]])
		if elevated:
			_ribbon(batch, piece, 10.0 * scale, deck - 0.6, Color("6d7478"))
			_ribbon(batch, piece, 8.0 * scale, deck, color)
			var length_m: float = path[leg].distance_to(path[leg + 1]) * 1000.0
			var pillars: int = maxi(1, floori(length_m / PILLAR_SPACING_M))
			for pillar in range(1, pillars):
				var at: Vector2 = path[leg].lerp(path[leg + 1], float(pillar) / float(pillars))
				_prism(batch, _rect_polygon(Rect2(at - Vector2(0.0015, 0.0015), Vector2(0.003, 0.003))), deck - 0.6, Color("8d9396"))
		else:
			_ribbon(batch, piece, 9.0 * scale, lift * scale * 0.5, color.darkened(0.35))
			_ribbon(batch, piece, 4.0 * scale, lift * scale * 0.5 + 0.05, color.lightened(0.15))
		for end in [leg, leg + 1]:
			station_heights[end % line.stop_points.size()] = maxf(float(station_heights.get(end % line.stop_points.size(), 0.0)), deck if elevated else lift * scale * 0.5)
	for stop_index in range(line.stop_points.size()):
		var at: Vector2 = line.stop_points[stop_index]
		var height: float = float(station_heights.get(stop_index, lift * scale))
		var half: float = 0.009 * scale
		_flat_polygon(batch, _rect_polygon(Rect2(at - Vector2(half, half), Vector2(half, half) * 2.0)), height + 0.3, Color.WHITE)
		var inner: float = half * 0.65
		_flat_polygon(batch, _rect_polygon(Rect2(at - Vector2(inner, inner), Vector2(inner, inner) * 2.0)), height + 0.4, color)
		if height >= VIADUCT_M - 0.01:
			_prism(batch, _rect_polygon(Rect2(at - Vector2(0.004, 0.004), Vector2(0.008, 0.008))), height, Color("8d9396"))


## The info view's colouring: a translucent fill per neighborhood above the
## streets and under the buildings, and each stop's walking reach as a ring.
func _build_info(overlay: Dictionary) -> Node3D:
	if overlay.is_empty():
		return null
	var node := Node3D.new()
	node.name = "InfoView"
	var batch := Batch.new()
	for fill in overlay.fills:
		var color: Color = fill.color
		color.a = INFO_ALPHA
		_flat_polygon(batch, fill.polygon, INFO_LIFT, color)
	for ring in overlay.rings:
		var circle := PackedVector2Array()
		for step in range(49):
			circle.append(Vector2(ring[0]) + Vector2.from_angle(TAU * float(step) / 48.0) * float(ring[1]))
		var color: Color = ring[2]
		color.a = 0.7
		_ribbon(batch, circle, 6.0, INFO_LIFT + 0.05, color)
	_add_mesh(node, batch, "info")
	# Growth view: the land value heatmap as one textured quad.
	if overlay.has("raster"):
		var rect: Rect2 = overlay.raster.rect
		var corners := [rect.position, Vector2(rect.end.x, rect.position.y), rect.end, Vector2(rect.position.x, rect.end.y)]
		var uvs := [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]
		var vertices := PackedVector3Array()
		var coords := PackedVector2Array()
		for index in [0, 1, 2, 0, 2, 3]:
			vertices.append(_v3(corners[index], INFO_LIFT))
			coords.append(uvs[index])
		var arrays: Array = []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = vertices
		arrays[Mesh.ARRAY_TEX_UV] = coords
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var material := StandardMaterial3D.new()
		material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		material.cull_mode = BaseMaterial3D.CULL_DISABLED
		material.albedo_texture = overlay.raster.texture
		material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
		var quad := MeshInstance3D.new()
		quad.mesh = mesh
		quad.material_override = material
		quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		node.add_child(quad)
	return node


# --- Animated cars --------------------------------------------------------------

func _sync_cars(delta: float) -> void:
	var region = host.region
	# The Signs & lights tool picks junctions from the cars' lanes at any zoom.
	if map == null or (distance > TrafficLayer.SHOW_WITHIN_M and not host.junction_tool.visible):
		if cars_node != null and cars_node.visible:
			cars_node.visible = false
			cars_node.clear_cars()
			if signs_node != null:
				signs_node.visible = false
		return
	if cars_node == null:
		cars_node = TrafficLayer.new()
		world.add_child(cars_node)
	cars_node.visible = true
	cars_node.road_sample = map._road_sample
	cars_node.local_districts = map.live_traffic_state.local_districts if map.live_traffic_state != null else {}
	cars_node.sync_streets(region, city_id, city_bounds.grow(0.5), origin_km, hash([city_id, region.generation_seed, TransitStreets._revision(region), _lane_jogs_key(region)]))
	var source: Dictionary = _detail_source()
	if cars_node.lanes != null and not source.is_empty():
		if signs_node == null:
			signs_node = JunctionSigns.new()
			world.add_child(signs_node)
		signs_node.visible = true
		if signs_node.is_current(cars_node.lanes, source) or _take_heavy_turn():
			signs_node.sync(cars_node.lanes, source, origin_km)
		signs_node.show_lights(cars_node.now, distance)
	_sync_people(source)
	cars_node.fleet.sync(region, city_id, origin_km, fposmod(host.calendar_clock.unix_seconds / 3600.0, 24.0))
	# Trips start and end in parked cars' places while those are shown.
	cars_node.parking = parked_node if parked_node != null and parked_node.visible and not parked_node.pool_data.is_empty() else null
	cars_node.view_camera = camera
	if parked_node != null:
		parked_node.view_camera = camera
		parked_node.traffic_on = cars_node.parking != null and cars_node.fresh
	# The streets run faster at the faster game speeds.
	cars_node.pace = cars_node.PACE * (host.street_pace() if host.has_method("street_pace") else 1.0)
	cars_node.advance(delta if host.playing else 0.0)


## Changes when the lanes beside tram islands swing differently
## (StopSites.lane_jogs), worked out again only when stops, lines or roads
## change.
func _lane_jogs_key(region) -> int:
	var source: int = hash([region.transit_revision, region.transit_lines.size(), region.road_geometry_revision, city_id])
	if source != lane_jogs_source:
		lane_jogs_source = source
		lane_jogs = StopSites.lane_jogs(region, city_id)
		lane_jogs_hash = hash(lane_jogs)
	return lane_jogs_hash


## People and cyclists: the sidewalks once the crosswalks are known, and the
## numbers for the hour.
func _sync_people(source: Dictionary) -> void:
	var region = host.region
	cars_node.show_people(distance < PeopleLayer.SHOW_WITHIN_M)
	if cars_node.lanes == null or source.is_empty() or distance >= PeopleLayer.SHOW_WITHIN_M:
		return
	var ids: Array = region.cities[city_id].neighborhood_ids
	var parts: Array = [cars_node.lanes.get_instance_id(), source.epoch, source.stop_lines.size(), city_id]
	for id in ids:
		parts.append(region.neighborhoods[id].building_geometry_revision)
	var key: int = hash(parts)
	# Footways after the stop lines are placed (signs), never in one frame
	# with another rebuild.
	if (key != footways_key or not cars_node.people.ready_to_walk) and signs_node != null and signs_node.is_current(cars_node.lanes, source) and _take_heavy_turn():
		footways_key = key
		var lanes = cars_node.lanes
		var built: Dictionary = {}
		for cell in ParkedCars._buildings(region, city_id):
			var middle: Vector2 = ((Vector2(cell) + Vector2(0.5, 0.5)) * ParkedCars.BUILDING_CELL_KM - origin_km) * 1000.0
			built[Vector2i((middle / PEOPLE_CELL_M).floor())] = true
		var districts := PackedInt32Array()
		for way in range(lanes.way_from.size()):
			var from: Array = lanes.sources[lanes.way_source[way]]
			var place: int = ids.find(from[1]) if from[0] == 1 else -1
			if from[0] == 0:
				# A main road: the nearest district's.
				var middle: Vector2 = origin_km + lanes.way_tracks[way][0].points[lanes.way_tracks[way][0].points.size() / 2] * 0.001
				var best := 1.2
				for index in range(ids.size()):
					var away: float = middle.distance_to(region.neighborhoods[ids[index]].position_km)
					if away < best:
						best = away
						place = index
			districts.append(place)
		cars_node.set_footways(Footways.build(lanes, built, PEOPLE_CELL_M, districts), ids.size())
	if foot_traffic.update(region, host.flow_profile, city_id, int(fposmod(host.calendar_clock.unix_seconds / 3600.0, 24.0)), 500) or not foot_traffic.walking.is_empty():
		cars_node.people.targets = foot_traffic.walking
		cars_node.bikes.target = Array(foot_traffic.cycling).reduce(func(sum: float, value: float) -> float: return sum + value, 0.0)


## Whether this frame may take one of the rebuilds that cost tens of ms
## (junction signs, footways, parked cars' bays): each waits a frame for
## the one before, so they never stack into one long frame. Claims it.
func _take_heavy_turn() -> bool:
	var frame: int = Engine.get_process_frames()
	if heavy_frame == frame:
		return false
	heavy_frame = frame
	return true


func _sync_parked_cars() -> void:
	var source: Dictionary = _detail_source()
	if source.is_empty() or distance > TrafficLayer.SHOW_WITHIN_M:
		if parked_node != null:
			parked_node.visible = false
		return
	if parked_node == null:
		parked_node = ParkedCars.new()
		world.add_child(parked_node)
	parked_node.visible = true
	parked_node.sync(host.region, city_id, source, origin_km, cars_node.fleet.paths() if cars_node != null and cars_node.lanes != null else [])
	var zones_hash: int = hash(parked_node.entrance_zones)
	if zones_hash != street_zones_key:
		# The street markings leave out the bays at lots' entrances.
		street_zones_key = zones_hash
		street_zones = parked_node.entrance_zones.duplicate()
		street_key = ""
	var key: int = hash(parked_node.no_parking)
	if key != red_kerbs_key:
		red_kerbs_key = key
		if red_kerbs_node != null:
			red_kerbs_node.queue_free()
		red_kerbs_node = Node3D.new()
		parked_node.add_child(red_kerbs_node)
		var batch := Batch.new()
		for bay in parked_node.no_parking:
			var along := Vector2(bay.z, bay.w)
			_box(batch, Vector2(bay.x, bay.y) + Vector2(-along.y, along.x) * (Section.KERB_M + Section.PARKING_M) * 0.0005, along, StreetDetail.STALL_M + 0.6, Section.KERB_M, 0.1, 0.155, StreetDetail.NO_PARKING_COLOR)
		_add_mesh(red_kerbs_node, batch, "roads")
	parked_node.update(host.region, host.traffic_view() if host.has_method("traffic_view") else host.traffic_state, distance)


# --- Live traffic ---------------------------------------------------------------

func _sync_traffic() -> void:
	var region = host.region
	if map == null or not map.show_traffic_overlay:
		if traffic_node != null:
			_replace("traffic_node", null)
		traffic_key = 0
		return
	var key: int = hash([city_id, region.road_geometry_revision, region.road_links.size(), street_key])
	if key != traffic_key:
		traffic_key = key
		var started: int = Time.get_ticks_msec()
		_replace("traffic_node", _build_traffic(region))
		timings["traffic"] = Time.get_ticks_msec() - started
		traffic_band = -999
		traffic_cursor = 0
		traffic_next_msec = 0
	if traffic_node != null and traffic_band != line_scale_step:
		# Roads widen as the camera pulls back; local streets keep their width.
		traffic_band = line_scale_step
		var old: Node = traffic_node.get_node_or_null("Roads")
		if old != null:
			old.free()
		var roads: MeshInstance3D = _traffic_mesh(func(slot: int) -> bool: return traffic_slots[slot][0] == 0, maxf(1.0, _line_scale()))
		if roads != null:
			roads.name = "Roads"
			traffic_node.add_child(roads)
	_update_traffic_colors(region, Time.get_ticks_usec() + 1500)


## Slots for the city's roads (first) and local streets, and the local streets'
## lanes; the roads' lanes follow from _sync_traffic at the current width.
func _build_traffic(region) -> Node3D:
	traffic_slots.clear()
	traffic_paths.clear()
	var reach: Rect2 = city_bounds.grow(2.0)
	for index in range(region.road_links.size()):
		var link = region.road_links[index]
		if link.points.size() < 2 or not reach.intersects(_bounds(link.points)):
			continue
		traffic_slots.append([0, index])
		traffic_paths.append([link.points, Section.carriageway(Section.link_section(link))])
	for neighborhood_id in region.cities[city_id]["neighborhood_ids"]:
		var layout = region.neighborhoods[neighborhood_id].street_layout
		if layout == null:
			continue
		for edge_id in range(layout.edges.size()):
			if layout.classes[edge_id] != Roads.LOCAL or layout.closed_edges.has(edge_id):
				continue
			var ends: Vector2 = layout.edges[edge_id]
			traffic_slots.append([1, neighborhood_id, edge_id])
			traffic_paths.append([layout.edge_paths.get(edge_id, PackedVector2Array([layout.nodes[int(ends.x)], layout.nodes[int(ends.y)]])), Section.carriageway(Section.edge_section(layout, edge_id))])
	if traffic_slots.is_empty():
		return null
	var rows: int = maxi(2, ceili(float(traffic_slots.size()) / 256.0) * 2)
	if traffic_image == null or traffic_image.get_height() != rows:
		traffic_image = Image.create(256, rows, false, Image.FORMAT_RGBA8)
		traffic_image.fill(TRAFFIC_NO_DATA)
		traffic_texture = ImageTexture.create_from_image(traffic_image)
	if traffic_material == null:
		var shader := Shader.new()
		shader.code = TRAFFIC_SHADER
		traffic_material = ShaderMaterial.new()
		traffic_material.shader = shader
	traffic_material.set_shader_parameter("traffic", traffic_texture)
	var node := Node3D.new()
	node.name = "Traffic"
	var local: MeshInstance3D = _traffic_mesh(func(slot: int) -> bool: return traffic_slots[slot][0] == 1, 1.0)
	if local != null:
		local.name = "LocalStreets"
		node.add_child(local)
	return node


func _traffic_mesh(include: Callable, scale: float) -> MeshInstance3D:
	var vertices := PackedVector3Array()
	var uvs := PackedVector2Array()
	var colors := PackedColorArray()
	for slot in range(traffic_slots.size()):
		if include.call(slot):
			_traffic_slot(vertices, uvs, colors, slot, traffic_paths[slot][0], traffic_paths[slot][1], scale)
	if vertices.is_empty():
		return null
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_COLOR] = colors
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, traffic_material)
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return instance


## Two lanes for one slot, each on the right of its direction of travel, with
## white chevrons every so often pointing the way.
func _traffic_slot(vertices: PackedVector3Array, uvs: PackedVector2Array, colors: PackedColorArray, slot: int, path_km: PackedVector2Array, carriageway_m: float, scale: float) -> void:
	var lane_width: float = maxf(1.4, carriageway_m * 0.35) * scale
	var offset: float = maxf(carriageway_m * 0.25, lane_width * 0.55)
	var spacing: float = 45.0 * scale
	var clear := Color(0, 0, 0, 0)
	var arrow := Color(1, 1, 1, 0.85)
	for direction in range(2):
		var texel := Vector2(slot % 256, (slot / 256) * 2 + direction) + Vector2(0.5, 0.5)
		var forward: PackedVector2Array = path_km
		if direction == 1:
			forward = path_km.duplicate()
			forward.reverse()
		var lane: PackedVector2Array = _offset_path(forward, offset)
		var travelled := 0.0
		var next_arrow: float = spacing * 0.5
		for index in range(1, lane.size()):
			var a: Vector2 = _to_metres(lane[index - 1])
			var b: Vector2 = _to_metres(lane[index])
			var length: float = a.distance_to(b)
			if length < 0.01:
				continue
			var along: Vector2 = (b - a) / length
			var side: Vector2 = Vector2(-along.y, along.x) * lane_width * 0.5
			var corners: Array = [a + side, b + side, b - side, a + side, b - side, a - side]
			for corner in corners:
				vertices.append(Vector3(corner.x, TRAFFIC_LIFT, corner.y))
				uvs.append(texel)
				colors.append(clear)
			while next_arrow <= travelled + length:
				var at: Vector2 = a + along * (next_arrow - travelled)
				var tip: Vector2 = at + along * lane_width * 0.6
				var back: Vector2 = at - along * lane_width * 0.4
				var wing: Vector2 = side * 0.7
				for corner in [tip, back + wing, back - wing]:
					vertices.append(Vector3(corner.x, TRAFFIC_LIFT + 0.02, corner.y))
					uvs.append(texel)
					colors.append(arrow)
				next_arrow += spacing
			travelled += length


## Recolour slots a few at a time; publish the texture once a full pass is done.
func _update_traffic_colors(region, deadline: int) -> void:
	if traffic_image == null or traffic_slots.is_empty():
		return
	if traffic_cursor == 0 and Time.get_ticks_msec() < traffic_next_msec:
		return
	var state = map.live_traffic_state
	while traffic_cursor < traffic_slots.size() and Time.get_ticks_usec() < deadline:
		var entry: Array = traffic_slots[traffic_cursor]
		var slot: int = traffic_cursor
		var pair: Array = [TRAFFIC_NO_DATA, TRAFFIC_NO_DATA]
		if entry[0] == 0:
			var load: Vector3 = map._road_load_ratio(entry[1], region.road_links[entry[1]])
			if load.z > 0.0:
				pair = [map._congestion_color(load.x), map._congestion_color(load.y)]
		elif state != null:
			var record: Dictionary = state.local_districts.get(entry[1], {})
			if not record.is_empty() and int(entry[2]) < record.queues.size():
				var rate: Vector2 = LocalTraffic.edge_rate(record, entry[2])
				var queue: Vector2 = record.queues[entry[2]]
				var capacity: float = maxf(0.001, float(record.capacity))
				pair = [map._congestion_color(rate.x / capacity + queue.x / 50.0), map._congestion_color(rate.y / capacity + queue.y / 50.0)]
		for direction in range(2):
			traffic_image.set_pixel(slot % 256, (slot / 256) * 2 + direction, pair[direction])
		traffic_cursor += 1
	if traffic_cursor >= traffic_slots.size():
		traffic_texture.update(traffic_image)
		traffic_cursor = 0
		traffic_next_msec = Time.get_ticks_msec() + 250


## "Who uses this" desire lines as arcs over the city, as wide as their share.
func _build_flows(trace: Dictionary) -> Node3D:
	if trace.is_empty() or trace.pairs.is_empty():
		return null
	var node := Node3D.new()
	node.name = "Flows"
	var batch := Batch.new()
	var color: Color = trace.get("color", Color("e0782f"))
	var peak: float = maxf(0.001, float(trace.pairs[0].value))
	var scale: float = _line_scale()
	for pair in trace.pairs:
		var start: Vector2 = pair.from
		var end: Vector2 = pair.to
		var span_m: float = start.distance_to(end) * 1000.0
		if span_m < 20.0:
			continue
		var strength: float = sqrt(float(pair.value) / peak)
		var width_m: float = (3.0 + 14.0 * strength) * scale
		var rise_m: float = 15.0 + span_m * 0.12
		var right: Vector2 = Vector2(-(end - start).y, (end - start).x).normalized() * start.distance_to(end) * 0.12
		var previous := Vector3.ZERO
		for step in range(25):
			var t: float = float(step) / 24.0
			var shape: float = 4.0 * t * (1.0 - t)
			var at: Vector3 = _v3(start.lerp(end, t) + right * shape, 6.0 + rise_m * shape)
			if step > 0:
				var along: Vector3 = at - previous
				var side: Vector3 = Vector3(-along.z, 0.0, along.x).normalized() * width_m * 0.5
				batch.quad(previous - side, at - side, at + side, previous + side, Vector3.UP, Color(color, 1.0).lerp(Color.WHITE, 0.25 * (1.0 - strength)))
			previous = at
	_add_mesh(node, batch, "transit")
	return node


## The line being drawn, its clicked stops and where the next stop would go.
func _sync_draft() -> void:
	if map == null:
		return
	var hover: Vector2 = map.transit_hover_point
	var key: int = hash([map.transit_drawing, map.transit_draft_points, map.transit_draft_line.get("length_km", 0.0), map.transit_draft_line.get("segments", []), map.transit_draft_line.get("mode", ""), map.transit_draft_line.get("path_points", PackedVector2Array()).size(), hover, map.transit_selected_stop, map.transit_mode, map.transit_hover_stop, map.transit_hover_travel, map.transit_ghost_path, line_scale_step, top_down, host.region.transit_revision if host != null and host.region != null else 0, map.policy_overlay, map.policy_items_key if map.policy_overlay else 0, map.street_picks, map.street_pick_hover if map.street_picking else PackedVector2Array(), map.street_focus])
	if map.policy_overlay:
		key = hash([key, map.street_policy_items().size(), map.policy_items_key])
	if key == draft_key:
		return
	draft_key = key
	var node := Node3D.new()
	node.name = "Draft"
	var pick_hover: PackedVector2Array = map.street_pick_hover if map.street_picking else PackedVector2Array()
	if map.policy_overlay or not map.street_picks.is_empty() or pick_hover.size() >= 2 or not map.street_focus.is_empty():
		# Street policies: treated roads tinted, gaps dashed; streets picked
		# for a district's lane policies highlighted over them.
		var policies := Batch.new()
		# Six pixels across, but no wider than a lane up close, so the
		# street's own lanes show either side.
		var width_m: float = maxf(1.5, 6.0 * _metres_per_pixel())
		for item in (map.street_policy_items() if map.policy_overlay else []):
			if item.gap:
				_dashes(policies, item.points, width_m, 1.2, item.color, width_m * 3.0)
			else:
				_ribbon(policies, item.points, width_m, 1.1, Color(item.color, 0.85))
		# Each street highlighted whole: tinted see-through kerb to kerb and
		# over its sidewalks, outlined along their outer edges, a line down
		# its middle too.
		var tints := Batch.new()
		var pale: Color = Color(map.street_pick_color).lerp(Color.WHITE, 0.6)
		for index in range(map.street_focus.size()):
			_street_outline(policies, tints, map.street_focus[index], float(map.street_focus_halves[index]) if index < map.street_focus_halves.size() else 0.0, width_m, pale, 0.22)
		if pick_hover.size() >= 2:
			# Paler than a picked street.
			_street_outline(policies, tints, pick_hover, map.street_pick_hover_half_km, width_m, pale, 0.22)
		for index in range(map.street_picks.size()):
			_street_outline(policies, tints, map.street_picks[index], float(map.street_pick_halves[index]) if index < map.street_pick_halves.size() else 0.0, width_m, map.street_pick_color, 0.3)
		_add_mesh(node, tints, "info")
		_add_mesh(node, policies, "transit")
	if map.transit_drawing:
		if not map.transit_draft_line.is_empty():
			_add_line(node, map.transit_draft_line, Color("26363c"), 1.6, true)
		if map.transit_ghost_path.size() >= 2:
			# The way on to the pointer, dashed.
			var ghost := Batch.new()
			var ghost_m: float = maxf(3.0, 5.0 * _metres_per_pixel())
			var lift: float = 1.7 * maxf(1.0, _line_scale())
			_dashes(ghost, map.transit_ghost_path, ghost_m + 2.0 * _metres_per_pixel(), lift, Color.WHITE, ghost_m * 3.5)
			_dashes(ghost, map.transit_ghost_path, ghost_m, lift + 0.05, Color("26363c"), ghost_m * 3.5)
			_add_mesh(node, ghost, "transit")
		# The markers, from above or tilted alike (the map draws none here).
		var marks := Batch.new()
		var scale: float = _line_scale()
		var px_km: float = view_width_km() / maxf(1.0, size.x)
		# The chosen mode's stops as circles to click, at their kerbs.
		for stop in host.region.transit_stops:
			if String(stop.mode) == map.transit_mode and int(stop.city_id) == city_id:
				var marker: Vector2 = TransitNetwork.stop_marker(stop, px_km)
				_disc(marks, marker, 8.0 * scale, 1.9 * scale, Color("7a8a90"))
				_disc(marks, marker, 5.5 * scale, 2.0 * scale, Color.WHITE)
		for index in range(map.transit_draft_points.size()):
			var drafted: Dictionary = TransitNetwork.find_stop(host.region, int(map.transit_draft_stop_ids[index])) if index < map.transit_draft_stop_ids.size() else {}
			var point: Vector2 = TransitNetwork.stop_marker(drafted, px_km) if not drafted.is_empty() else map.transit_draft_points[index]
			_disc(marks, point, 10.0 * scale, 2.05 * scale, Color("26363c"))
			_disc(marks, point, 6.5 * scale, 2.15 * scale, Color.WHITE)
		var selected: Dictionary = TransitNetwork.find_stop(host.region, map.transit_selected_stop) if map.transit_selected_stop >= 0 else {}
		if not selected.is_empty():
			_disc(marks, selected.point, 14.0 * scale, 2.0 * scale, Color("ffd65c"))
			_disc(marks, selected.point, 10.0 * scale, 2.1 * scale, Color.WHITE)
		if not is_nan(hover.x):
			if map.transit_hover_stop >= 0:
				# Snapped to a stop: a ring round it.
				_disc(marks, hover, 14.0 * scale, 2.2 * scale, Color("287b88"))
				_disc(marks, hover, 10.5 * scale, 2.25 * scale, Color.WHITE)
				_disc(marks, hover, 10.0 * scale, 2.3 * scale, Color("287b88"))
				_disc(marks, hover, 6.0 * scale, 2.4 * scale, Color.WHITE)
			else:
				var pointer := Batch.new()
				_side_marker(pointer, hover, map.transit_hover_travel, px_km, scale)
				_add_mesh(node, pointer, "pointer")
		_add_mesh(node, marks, "transit")
	_replace("draft_node", node)


## Where a click places a new stop: a small ring at the kerb of the side
## under the pointer (where the stop will be drawn, TransitNetwork.stop_marker)
## and an arrow for the way its vehicles will travel. Metro (no side): on the
## point itself.
func _side_marker(batch: Batch, point: Vector2, travel: Vector2, px_km: float, scale: float) -> void:
	var color := Color("287b88")
	var at: Vector2 = point
	if travel != Vector2.ZERO:
		travel = travel.normalized()
		at += Vector2(-travel.y, travel.x) * maxf(TransitNetwork.STOP_KERB_KM, TransitNetwork.STOP_SIDE_PX * px_km)
	var radius: float = 4.5 * scale
	_disc(batch, at, radius, 1.9 * scale, color)
	_disc(batch, at, radius * 0.5, 2.0 * scale, Color.WHITE)
	if travel != Vector2.ZERO:
		var base: Vector2 = at + travel * (radius + 1.0 * scale) * 0.001
		var tip: Vector2 = base + travel * 4.5 * scale * 0.001
		var across: Vector2 = Vector2(-travel.y, travel.x) * 3.2 * scale * 0.001
		_flat_polygon(batch, PackedVector2Array([base - across, tip, base + across]), 1.9 * scale, color)


## Roads under construction, and the road being drawn: its queued segments
## and the ghost under the cursor (green, or red where it cannot be built).
func _sync_road_draft() -> void:
	if map == null or host == null or host.region == null:
		return
	var region = host.region
	var tool = map.road_draw if map._drawing_roads() else null
	var ghost: Dictionary = tool.ghost if tool != null else {}
	var key: int = hash([region.road_projects.size(), region.road_geometry_revision, line_scale_step,
		tool.pending.size() if tool != null else -1, tool.sent.size() if tool != null else -1,
		ghost.get("points", PackedVector2Array()), ghost.get("ok", false), tool.start if tool != null else Vector2.INF,
		tool.guide if tool != null else Vector2.INF])
	if key == road_draft_key:
		return
	road_draft_key = key
	var node := Node3D.new()
	node.name = "RoadDraft"
	var batch := Batch.new()
	var scale: float = _line_scale()
	for project in region.road_projects:
		if project.kind != "New road" or project.points.size() < 2:
			continue
		var width: float = 18.0 if project.road_class == Roads.HIGHWAY else 12.0
		_ribbon(batch, project.points, width, 0.6, Color("c9a46a"))
		_dashes(batch, project.points, maxf(2.0, width * 0.2), 0.8, Color("f0d38d"), 14.0 * scale)
	if tool != null:
		var width: float = 18.0 if tool.road_class == Roads.HIGHWAY else 12.0
		for segment in tool.sent + tool.pending:
			_ribbon(batch, segment.points, width, 0.9, Color("f0b85a", 0.9))
		var points: PackedVector2Array = ghost.get("points", PackedVector2Array())
		if points.size() >= 2:
			var color: Color = Color("7fd0a8") if ghost.get("ok", false) else Color("e86a5f")
			_ribbon(batch, points, 4.0 * scale if ghost.get("guide_only", false) else width, 1.2, color)
		if tool.active:
			_disc(batch, tool.start, 9.0 * scale, 1.4, Color("26363c"))
			_disc(batch, tool.start, 6.0 * scale, 1.5, Color.WHITE)
		if tool.guide != Vector2.INF:
			_disc(batch, tool.guide, 6.0 * scale, 1.5, Color("85d4ff"))
		if ghost.has("cursor"):
			_disc(batch, ghost.cursor, 7.0 * scale, 1.6, Color("7fd0a8") if ghost.get("ok", false) else Color("e86a5f"))
	_add_mesh(node, batch, "transit")
	_replace("road_draft_node", node)


## With the Signs & lights tool: a disc on each junction in the colour of its
## control, ringed where the player chose it, and the selected one highlighted.
func _sync_junction_marks() -> void:
	var tool = host.junction_tool if host != null else null
	var lanes = cars_node.lanes if cars_node != null else null
	var on: bool = tool != null and tool.visible and lanes != null and cars_node.visible
	var key: int = hash([lanes.get_instance_id(), lanes.revision, tool.selected_km, tool.hovered_km, snappedf(distance, distance * 0.1)]) if on else 0
	if key == junction_marks_key:
		return
	junction_marks_key = key
	var node := Node3D.new()
	node.name = "JunctionMarks"
	if on:
		var batch := Batch.new()
		var scale: float = clampf(distance / 260.0, 0.6, 4.0)
		for index in range(lanes.node_points.size()):
			if lanes.node_automatic[index] == Junctions.NONE:
				continue
			var at: Vector2 = origin_km + lanes.node_points[index] * 0.001
			if at.distance_to(tool.selected_km) < Junctions.MATCH_KM:
				_disc(batch, at, 7.5 * scale, 1.0, Color("26363c"))
				_disc(batch, at, 6.3 * scale, 1.1, Color("ffd65c"))
			elif at.distance_to(tool.hovered_km) < Junctions.MATCH_KM:
				_disc(batch, at, 6.0 * scale, 1.0, Color.WHITE)
			if lanes.node_chosen[index] == 1:
				_disc(batch, at, 5.0 * scale, 1.2, Color("26363c"))
			_disc(batch, at, 3.9 * scale, 1.3, tool.COLORS[lanes.node_control[index]])
		_add_mesh(node, batch, "transit")
	_replace("junction_marks_node", node)


## A street highlighted (km path): a line down its middle and, where its
## right of way is known (`half_km`), one along each outer edge and a
## see-through tint between them (`tints`, `tint` its alpha).
func _street_outline(batch: Batch, tints: Batch, path: PackedVector2Array, half_km: float, width_m: float, color: Color, tint: float) -> void:
	_ribbon(batch, path, width_m * 1.3, 1.3, color)
	if half_km <= 0.0:
		return
	_ribbon(tints, path, half_km * 2000.0, 1.28, Color(color, tint), PackedFloat32Array(), false)
	var edge_m: float = maxf(0.6, width_m * 0.6)
	for side in [-1.0, 1.0]:
		_ribbon(batch, StreetDetail.offset_path(path, side * (half_km - edge_m * 0.0005)), edge_m, 1.3, color)


## Short centre-line dashes along a path, every `spacing_m` metres.
func _dashes(batch: Batch, path: PackedVector2Array, width_m: float, height: float, color: Color, spacing_m: float) -> void:
	var travelled := 0.0
	for index in range(1, path.size()):
		var a: Vector2 = path[index - 1]
		var b: Vector2 = path[index]
		var length_m: float = a.distance_to(b) * 1000.0
		var offset: float = fmod(spacing_m - fmod(travelled, spacing_m), spacing_m)
		while offset < length_m:
			var dash_end: float = minf(length_m, offset + spacing_m * 0.5)
			_ribbon(batch, PackedVector2Array([a.lerp(b, offset / length_m), a.lerp(b, dash_end / length_m)]), width_m, height, color, PackedFloat32Array(), false)
			offset += spacing_m
		travelled += length_m


## Ground metres a screen pixel spans at the view's centre.
func _metres_per_pixel() -> float:
	return view_width_km() * 1000.0 / maxf(1.0, size.x)


## 1 up close; doubles with each doubling of camera distance past 2 km.
func _line_scale() -> float:
	return pow(2.0, maxf(0.0, float(line_scale_step)))


# --- Geometry -----------------------------------------------------------------

## Triangles with per-vertex colors and normals, turned into one mesh surface.
class Batch:
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()

	## Winds the triangle so its front face points along `normal` (Godot treats
	## clockwise triangles as front-facing), so lighting never sees an underside.
	func triangle(a: Vector3, b: Vector3, c: Vector3, normal: Vector3, color: Color) -> void:
		if (b - a).cross(c - a).dot(normal) > 0.0:
			var swap: Vector3 = b
			b = c
			c = swap
		vertices.append_array([a, b, c])
		normals.append_array([normal, normal, normal])
		colors.append_array([color, color, color])

	func quad(a: Vector3, b: Vector3, c: Vector3, d: Vector3, normal: Vector3, color: Color) -> void:
		triangle(a, b, c, normal, color)
		triangle(a, c, d, normal, color)


func _add_mesh(node: Node3D, batch: Batch, material_key: String, casts_shadow: bool = false) -> void:
	if batch.vertices.is_empty():
		return
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = batch.vertices
	arrays[Mesh.ARRAY_NORMAL] = batch.normals
	arrays[Mesh.ARRAY_COLOR] = batch.colors
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, materials[material_key])
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if casts_shadow else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.add_child(instance)


func _flat_polygon(batch: Batch, polygon: PackedVector2Array, height: float, color: Color) -> void:
	polygon = _clean(polygon)
	if polygon.size() < 3:
		return
	var indices: PackedInt32Array = Geometry2D.triangulate_polygon(polygon)
	if indices.is_empty():
		# Footprints with touching or nearly collinear corners defeat ear
		# clipping: keep the Delaunay triangles that lie inside the outline.
		var all: PackedInt32Array = Geometry2D.triangulate_delaunay(polygon)
		for index in range(0, all.size(), 3):
			var middle: Vector2 = (polygon[all[index]] + polygon[all[index + 1]] + polygon[all[index + 2]]) / 3.0
			if _contains(polygon, middle):
				indices.append_array([all[index], all[index + 1], all[index + 2]])
	for index in range(0, indices.size(), 3):
		batch.triangle(_v3(polygon[indices[index]], height), _v3(polygon[indices[index + 1]], height), _v3(polygon[indices[index + 2]], height), Vector3.UP, color)


## A convex outline (junction pads, curb patches, crosswalk stripes) as a fan.
## Upright sides round a convex polygon, from `base` to `top`, each facing
## out from its middle.
func _walls(batch: Batch, polygon: PackedVector2Array, base: float, top: float, color: Color) -> void:
	if polygon.size() < 3 or top <= base:
		return
	var corners: Array = []
	var centre := Vector2.ZERO
	for point in polygon:
		corners.append(_to_metres(point))
		centre += corners[-1]
	centre /= float(corners.size())
	for index in range(corners.size()):
		var a: Vector2 = corners[index]
		var b: Vector2 = corners[(index + 1) % corners.size()]
		if a.distance_to(b) < 0.01:
			continue
		var out: Vector2 = (b - a).orthogonal().normalized()
		if out.dot((a + b) * 0.5 - centre) < 0.0:
			out = -out
		batch.quad(Vector3(a.x, base, a.y), Vector3(b.x, base, b.y), Vector3(b.x, top, b.y), Vector3(a.x, top, a.y), Vector3(out.x, 0.0, out.y), color)


func _fan(batch: Batch, polygon: PackedVector2Array, height: float, color: Color) -> void:
	if polygon.size() < 3:
		return
	var first: Vector3 = _v3(polygon[0], height)
	for index in range(1, polygon.size() - 1):
		batch.triangle(first, _v3(polygon[index], height), _v3(polygon[index + 1], height), Vector3.UP, color)


## Facade colours: houses and low buildings in render, brick and stone;
## towers in concrete and glass; works and big stores in cladding.
const LOW_FACADES = [Color("ece4d6"), Color("e3d5c0"), Color("d8c4a8"), Color("cfae96"), Color("c49a86"), Color("dcd3c4"), Color("e8dccb"), Color("d2c7b8"), Color("bfa38e"), Color("e6e0d6")]
const TALL_FACADES = [Color("d4d8dc"), Color("c3cbd2"), Color("b7c1ca"), Color("dedbd4"), Color("cdd3cf"), Color("aab6c1"), Color("e2ddd3")]
const CLAD_FACADES = [Color("d9dcdc"), Color("c9cdcf"), Color("dcd8cf"), Color("bcc3c6")]


## A building's facade colour, drawn from its height's and kind's palette.
static func _facade(record) -> Color:
	var pick: int = posmod(hash([record.id, "facade"]), 1000)
	if record.zone == "Industry" or record.get("type", "") in ["Big-box store", Massing.GARAGE]:
		return CLAD_FACADES[pick % CLAD_FACADES.size()]
	if int(record.floors) >= 7 or record.zone == "Office":
		return TALL_FACADES[pick % TALL_FACADES.size()]
	return LOW_FACADES[pick % LOW_FACADES.size()]


## The concrete and gravel round works.
const WORKS_GROUND_COLOR = Color("c9c8c0")
## House roofs.
const ROOF_COLORS = [Color("9a7b6a"), Color("7d7f86"), Color("a5654f"), Color("6f6a64"), Color("8c8f78")]


## A pitched roof over a rectangle from `bottom` to its ridge at `top`,
## the ridge along its longer side; the gable ends in the walls' colour.
func _gable(batch: Batch, rectangle: PackedVector2Array, bottom: float, top: float, roof: Color, wall: Color) -> void:
	var p: PackedVector2Array = rectangle
	if p[0].distance_to(p[1]) < p[1].distance_to(p[2]):
		p = PackedVector2Array([p[1], p[2], p[3], p[0]])
	var r0: Vector2 = (p[0] + p[3]) * 0.5
	var r1: Vector2 = (p[1] + p[2]) * 0.5
	var corners: Array = [_v3(p[0], bottom), _v3(p[1], bottom), _v3(p[2], bottom), _v3(p[3], bottom)]
	var ridge: Array = [_v3(r0, top), _v3(r1, top)]
	var center: Vector3 = (corners[0] + corners[2]) * 0.5
	_roof_face(batch, [corners[0], corners[1], ridge[1], ridge[0]], roof, center)
	_roof_face(batch, [corners[2], corners[3], ridge[0], ridge[1]], roof.darkened(0.08), center)
	_roof_face(batch, [corners[3], corners[0], ridge[0]], wall.darkened(0.06), center)
	_roof_face(batch, [corners[1], corners[2], ridge[1]], wall.darkened(0.06), center)


## A face of a roof, lit from outside (away from `center`).
func _roof_face(batch: Batch, points: Array, color: Color, center: Vector3) -> void:
	var normal: Vector3 = (points[1] - points[0]).cross(points[2] - points[0]).normalized()
	var middle := Vector3.ZERO
	for point in points:
		middle += point / float(points.size())
	if normal.dot(middle - center) < 0.0:
		normal = -normal
	if points.size() == 4:
		batch.quad(points[0], points[1], points[2], points[3], normal, color)
	else:
		batch.triangle(points[0], points[1], points[2], normal, color)


## A building (or one part of it, from `bottom` up): walls around the
## footprint and a flat roof.
func _prism(batch: Batch, footprint: PackedVector2Array, height: float, color: Color, bottom: float = 0.0) -> void:
	footprint = _clean(footprint)
	var count: int = footprint.size()
	if count < 3:
		return
	var clockwise: bool = Geometry2D.is_polygon_clockwise(footprint)
	var wall: Color = color.darkened(0.06)
	for index in range(count):
		var a: Vector2 = footprint[index]
		var b: Vector2 = footprint[(index + 1) % count]
		var along: Vector2 = (b - a).normalized()
		var outward := Vector2(along.y, -along.x) if not clockwise else Vector2(-along.y, along.x)
		var normal := Vector3(outward.x, 0.0, outward.y)
		batch.quad(_v3(a, bottom), _v3(b, bottom), _v3(b, height), _v3(a, height), normal, wall)
	_flat_polygon(batch, footprint, height, color.lightened(0.08))


## Yards and trees of a district, added to its node.
## Builds a district's yards and trees, a slice per call until `deadline`
## (msec ticks), so a large district spreads over frames. True when done.
func _build_details(neighborhood_id: int, deadline: int) -> bool:
	var chunk: Dictionary = chunks.get(neighborhood_id, {})
	# The district may be gone: undoing its placement removes it.
	if chunk.is_empty() or not is_instance_valid(chunk.node) or neighborhood_id >= host.region.neighborhoods.size():
		detail_jobs.erase(neighborhood_id)
		return true
	var neighborhood = host.region.neighborhoods[neighborhood_id]
	if neighborhood.street_layout == null or neighborhood.development_plan == null:
		detail_jobs.erase(neighborhood_id)
		return true
	var yards := Batch.new()
	var trees := Batch.new()
	if not detail_jobs.has(neighborhood_id):
		detail_jobs[neighborhood_id] = {"stage": 0, "cursor": 0, "index": TreeIndex.new(), "streets": null, "fenced": {}, "front_yards": null, "drives": {}}
	var job: Dictionary = detail_jobs[neighborhood_id]
	# Ground before the lots, in stages a frame may stop between: at once,
	# a district's took 50-100 ms of one frame.
	var open_step: int = neighborhood.development_plan.completed_phase
	if job.stage == 0:
		job.streets = _street_index(neighborhood)
		for block in neighborhood.street_layout.blocks:
			if block.get("park", false) and String(block.get("fill", "")) not in ["Plaza", "Parking"] and int(block.get("phase", 1)) <= open_step and not block.get("demolished", false):
				_park_trees(trees, job.index, job.streets, block["polygon"], int(block.get("seed", 0)))
		job.stage = 1
	if job.stage == 1 and Time.get_ticks_msec() < deadline:
		var drives: Dictionary = job.drives # cell (FRONT_YARD_CELL_KM) -> drives and garages there
		var records_by_id: Dictionary = {}
		for record in neighborhood.buildings:
			records_by_id[record.id] = record
		for drive in Driveways.for_neighborhood(neighborhood):
			_driveway(yards, trees, drive, records_by_id[drive.record])
			for covered in [drive.polygon] + ([drive.garage] if not drive.garage.is_empty() else []):
				var cell := Vector2i((Vector2(covered[0]) / FRONT_YARD_CELL_KM).floor())
				drives.get_or_add(cell, []).append(covered)
		job.stage = 2
	if job.stage == 2 and Time.get_ticks_msec() < deadline:
		job.front_yards = _front_yards(neighborhood)
		job.stage = 3
	# Parking lots, a block at a time (ParkedCars parks cars in them), once
	# a worker has laid them out.
	var parking_lots = ParkingLots.ready_for(neighborhood) if job.stage == 3 else null
	if parking_lots != null and Time.get_ticks_msec() < deadline:
		var new_index: TreeIndex = job.index
		var new_streets: StreetIndex = job.streets
		for parking in parking_lots:
			if parking.entrances.is_empty():
				# No car can get in (a courtyard closed by buildings): a
				# garden instead.
				if _convex(parking.polygon):
					_fan(yards, parking.polygon, 0.08, YARD_COLOR)
				else:
					_flat_polygon(yards, parking.polygon, 0.08, YARD_COLOR)
				_yard_trees(trees, new_index, new_streets, parking.polygon, [], hash(parking.polygon))
				continue
			_parking_lot(yards, parking)
			# Its planted spare ground.
			var rng := RandomNumberGenerator.new()
			rng.seed = hash(parking.polygon)
			for tree_at in parking.get("trees", []):
				_try_tree(trees, new_index, new_streets, tree_at, _tree_size(rng, 0.6, 1.1), rng)
		job.stage = 4
	if job.stage < 4:
		_add_mesh(chunk.node, yards, "static")
		_add_mesh(chunk.node, trees, "buildings", true)
		return false
	var index: TreeIndex = job["index"]
	var streets: StreetIndex = job["streets"]
	var fences := Batch.new()
	var records: Array = neighborhood.buildings
	var cursor: int = job["cursor"]
	while cursor < records.size():
		if cursor % 16 == 0 and Time.get_ticks_msec() >= deadline:
			break
		var record = records[cursor]
		cursor += 1
		var full: bool = record.state == "Complete"
		if not full and record.state != "Constructing":
			continue
		var lot: PackedVector2Array = record.get("parcel", PackedVector2Array())
		if lot.size() < 3:
			continue
		# Lawn round homes; offices and shops stand on paving.
		var ground: Color = WORKS_GROUND_COLOR if record.zone == "Industry" else (PAVED_LOT_COLOR if record.zone in ["Office", "Commercial"] or record.get("type", "") == Massing.GARAGE else YARD_COLOR)
		# The lot's parking cut out: drawn over it, the asphalt would fight
		# the ground for depth from far off.
		for piece in _without(lot, record.get("parking", []) if full else []):
			if _convex(piece):
				_fan(yards, piece, 0.07, ground)
			else:
				_flat_polygon(yards, piece, 0.07, ground)
		# A row house's front is paved, like the sidewalk before it.
		var row_front: Array = _row_front(record) if full else []
		for piece in row_front:
			_flat_polygon(yards, piece, 0.074, SIDEWALK_COLOR)
		# Fences round houses' lots only: flats, shops and offices share
		# their ground with the street.
		var house: bool = record.get("type", "") in Massing.HOUSES
		if full and house:
			_lot_fence(fences, streets, job["fenced"], lot, record.get("apron", []), record.footprints, record.get("lot_back", Vector2.ZERO), job["front_yards"])
		if full and record.zone in ["Residential", "Mixed"] and record.get("parking", []).is_empty():
			# No tree on a drive, the lot's or a neighbour's.
			var keep_off: Array = []
			var cell := Vector2i((lot[0] / FRONT_YARD_CELL_KM).floor())
			for dx in range(-1, 2):
				for dy in range(-1, 2):
					keep_off.append_array(job["drives"].get(cell + Vector2i(dx, dy), []))
			_yard_trees(trees, index, streets, lot, record.footprints, hash(record.id), keep_off)
			# Now and then a small tree in the paved front.
			if not row_front.is_empty() and float(posmod(hash([record.id, "front tree"]), 1000)) / 1000.0 < ROW_FRONT_TREES:
				var back: Vector2 = record.get("lot_back", Vector2.ZERO)
				var along := Vector2(-back.y, back.x)
				var rng := RandomNumberGenerator.new()
				rng.seed = hash([record.id, "front tree"])
				var line: Vector2 = _row_front_line(record)
				for share in ([0.25, 0.75] if rng.randf() < 0.5 else [0.75, 0.25]):
					var at: Vector2 = line + along * (share - 0.5) * _row_front_width(record, along) - back * 0.0042
					if _contains(lot, at) and _try_tree(trees, index, streets, at, _tree_size(rng, 0.45, 0.7), rng, record.footprints + keep_off):
						break
	job["cursor"] = cursor
	_add_mesh(chunk.node, yards, "static")
	_add_mesh(chunk.node, fences, "buildings")
	_add_mesh(chunk.node, trees, "buildings", true)
	if cursor < records.size():
		return false
	detail_jobs.erase(neighborhood_id)
	return true


## Lawn of the lots around houses.
const YARD_COLOR = Color("dbe7cc")
## Ground of offices' and shops' lots, and parking lots with their stalls.
const PAVED_LOT_COLOR = Color("e2e0d9")
const PARKING_COLOR = Color("aab3ba")
const STALL_LINE_COLOR = Color("eef0ee")
## A lot's entrance: half its width, and how far its paving reaches past
## the block's edge, across the sidewalk to the kerb (km).
const ENTRANCE_HALF_KM := 0.0034
const ENTRANCE_REACH_KM := 0.004


## A painted arrow on a lot's lane at `at` (km), pointing `along`.
func _arrow(batch: Batch, at: Vector2, along: Vector2) -> void:
	var side := Vector2(-along.y, along.x)
	_ribbon(batch, PackedVector2Array([at - along * 0.0012, at + along * 0.0006]), 0.25, 0.09, STALL_LINE_COLOR, PackedFloat32Array(), false)
	var tip: Vector2 = _to_metres(at + along * 0.0014)
	var left: Vector2 = _to_metres(at + along * 0.0004 + side * 0.0006)
	var right: Vector2 = _to_metres(at + along * 0.0004 - side * 0.0006)
	batch.triangle(Vector3(tip.x, 0.09, tip.y), Vector3(left.x, 0.09, left.y), Vector3(right.x, 0.09, right.y), Vector3.UP, STALL_LINE_COLOR)
const GARAGE_COLOR = Color("c8c9c4")
const GARAGE_OPEN_COLOR = Color("5d646a")
const TREE_COLORS = [Color("7fa06a"), Color("6d9460"), Color("8aab6f"), Color("6f8f5a"), Color("5f8452"), Color("93b277")]
const CONIFER_COLORS = [Color("4f7552"), Color("5a7f5a"), Color("466a4b")]
const TRUNK_COLOR = Color("8a7560")
## Canopy radius of a tree of size 1, in km.
const TREE_RADIUS_KM = 0.0028
## Park trees stand on a grid about this far apart (km), jittered.
const PARK_TREE_SPACING_KM = 0.0085
## Park trees keep this far (km) from the park's edge: its outline runs down
## the middle of the streets around it.
const PARK_EDGE_KM = 0.013
const TREE_CELL_KM = 0.012
## Lot fences: about 1.2 m tall and drawn 0.3 m thick, so the lot lines
## read from above.
const FENCE_HEIGHT_M = 1.2
const FENCE_HALF_KM = 0.00015
const FENCE_STEP_KM = 0.002
const FENCE_MIN_STEPS = 2
const FENCE_COLOR = Color("b9ad98")


## Trees placed in a district so far, by grid cell: [point, radius].
class TreeIndex:
	var cells := {}

	func free_at(point: Vector2, radius: float) -> bool:
		var cell := Vector2i(floori(point.x / TREE_CELL_KM), floori(point.y / TREE_CELL_KM))
		for y in range(-2, 3):
			for x in range(-2, 3):
				for other in cells.get(cell + Vector2i(x, y), []):
					if point.distance_to(other[0]) < radius + float(other[1]):
						return false
		return true

	func add(point: Vector2, radius: float) -> void:
		var cell := Vector2i(floori(point.x / TREE_CELL_KM), floori(point.y / TREE_CELL_KM))
		if not cells.has(cell):
			cells[cell] = []
		cells[cell].append([point, radius])


## A district's streets (its own and the roads around it) as segments with
## their half-widths (km, kerb to centre), by grid cell: trees and fences
## keep off them.
class StreetIndex:
	const CELL := 0.04
	var cells := {}

	func add(a: Vector2, b: Vector2, half: float) -> void:
		var box := Rect2(a, Vector2.ZERO).expand(b).grow(half + 0.01)
		for y in range(floori(box.position.y / CELL), floori(box.end.y / CELL) + 1):
			for x in range(floori(box.position.x / CELL), floori(box.end.x / CELL) + 1):
				var cell := Vector2i(x, y)
				if not cells.has(cell):
					cells[cell] = []
				cells[cell].append([a, b, half])

	## How far `point` is from the nearest street's kerb (negative on it).
	func clearance(point: Vector2) -> float:
		var best := INF
		for segment in cells.get(Vector2i(floori(point.x / CELL), floori(point.y / CELL)), []):
			best = minf(best, point.distance_to(Geometry2D.get_closest_point_to_segment(point, segment[0], segment[1])) - float(segment[2]))
		return best


func _street_index(neighborhood) -> StreetIndex:
	var index := StreetIndex.new()
	var layout = neighborhood.street_layout
	for edge_id in range(layout.edges.size()):
		if layout.closed_edges.has(edge_id):
			continue
		var edge: Vector2 = layout.edges[edge_id]
		var path: PackedVector2Array = layout.edge_paths.get(edge_id, PackedVector2Array([layout.nodes[int(edge.x)], layout.nodes[int(edge.y)]]))
		var section: String = Section.edge_section(layout, edge_id)
		var half: float = (Section.carriageway(section) * 0.5 + Section.roadside(section)) * 0.001
		for point in range(1, path.size()):
			index.add(path[point - 1], path[point], half)
	var box: Rect2 = layout.bounds.grow(0.05)
	for link in host.region.road_links:
		if not MapGeometry.bounds(link.points).intersects(box):
			continue
		var section: String = Section.link_section(link)
		var half: float = (Section.carriageway(section) * 0.5 + Section.roadside(section)) * 0.001
		for point in range(1, link.points.size()):
			if Rect2(link.points[point - 1], Vector2.ZERO).expand(link.points[point]).grow(0.01).intersects(box):
				index.add(link.points[point - 1], link.points[point], half)
	return index


## Places a tree if its canopy is clear of other trees and of `footprints`.
func _try_tree(batch: Batch, index: TreeIndex, streets: StreetIndex, at: Vector2, size: float, rng: RandomNumberGenerator, footprints: Array = []) -> bool:
	var radius: float = TREE_RADIUS_KM * size
	# The trunk stands off the sidewalk; a big crown may reach over it, not
	# over the carriageway.
	if streets.clearance(at) < maxf(0.0015, radius * 0.6):
		return false
	if not index.free_at(at, radius * 0.9):
		return false
	for footprint in footprints:
		for offset in [Vector2.ZERO, Vector2(radius, 0.0), Vector2(-radius, 0.0), Vector2(0.0, radius), Vector2(0.0, -radius)]:
			if _contains(footprint, at + offset):
				return false
	index.add(at, radius)
	if rng.randf() < 0.22:
		_conifer(batch, at, size * rng.randf_range(0.9, 1.2), CONIFER_COLORS[rng.randi() % CONIFER_COLORS.size()])
	else:
		_tree(batch, at, size, TREE_COLORS[rng.randi() % TREE_COLORS.size()], rng.randi_range(5, 7))
	return true


## Lot lines as low fences: thin lines seen from above, fences in 3D. Each
## line is drawn once for the two lots it divides. Lines between lots are
## fenced behind the houses' fronts; along a street (a corner lot's side
## street, a row's end) only the back yard, from the house's back wall, at
## the back of the paved front. Front yards stay open, and no stub shorter
## than FENCE_MIN_STEPS is left.
func _lot_fence(batch: Batch, streets: StreetIndex, fenced: Dictionary, lot: PackedVector2Array, apron: Array = [], footprints: Array = [], lot_back: Vector2 = Vector2.ZERO, front_yards: Dictionary = {}) -> void:
	var lot_center := Vector2.ZERO
	for point in lot:
		lot_center += point / float(lot.size())
	var house := Vector2.ZERO
	var corners := 0
	for footprint in footprints:
		for point in footprint:
			house += point
			corners += 1
	house = house / float(corners) if corners > 0 else lot_center
	# Away from the street the house fronts: as the lot was laid out, or
	# (older saves) from the house to the lot's middle.
	var back: Vector2 = lot_back.normalized() if lot_back != Vector2.ZERO else ((lot_center - house).normalized() if lot_center.distance_to(house) > 0.0015 else Vector2.ZERO)
	# The house's front wall, along `back` from its middle: no fences
	# before it (front yards stay open).
	var front_line := INF
	var back_line := -INF
	for footprint in footprints:
		for point in footprint:
			front_line = minf(front_line, (point - house).dot(back))
			back_line = maxf(back_line, (point - house).dot(back))
	var paved := func(point: Vector2) -> bool: return apron.any(func(band: PackedVector2Array) -> bool: return _contains(band, point))
	for corner in range(lot.size()):
		var a: Vector2 = lot[corner]
		var b: Vector2 = lot[(corner + 1) % lot.size()]
		var length: float = a.distance_to(b)
		if length < 0.002:
			continue
		var key_a := Vector2i(roundi(a.x * 2000.0), roundi(a.y * 2000.0))
		var key_b := Vector2i(roundi(b.x * 2000.0), roundi(b.y * 2000.0))
		var key: Array = [key_a, key_b] if key_a < key_b else [key_b, key_a]
		if fenced.has(key):
			continue
		fenced[key] = true
		var along: Vector2 = (b - a) / length
		var inward: Vector2 = along.orthogonal()
		if inward.dot(lot_center - a) < 0.0:
			inward = -inward
		var steps: int = ceili(length / FENCE_STEP_KM)
		# Each step: 0 no fence, 1 a lot line, 2 along the street.
		var kinds := PackedInt32Array()
		for step in range(steps):
			var middle: Vector2 = a.lerp(b, (float(step) + 0.5) / float(steps))
			var probe: Vector2 = middle + inward * 0.0005
			var street: bool = paved.call(probe) or streets.clearance(middle) <= 0.0005
			var ahead: bool = back != Vector2.ZERO and (middle - house).dot(back) < front_line - 0.0003
			if ahead:
				kinds.append(0)
			elif not street:
				# Not beside anyone's front yard (a corner house's lot line
				# runs along its neighbour's).
				var beside: bool = _in_front_yard(front_yards, middle + inward * 0.0005) or _in_front_yard(front_yards, middle - inward * 0.0005)
				kinds.append(0 if beside else 1)
			elif back != Vector2.ZERO and (middle - house).dot(back) > back_line + 0.0003:
				kinds.append(2)
			else:
				kinds.append(0)
		# Stubs left between front yards and streets go.
		var run := 0
		while run < steps:
			var end: int = run
			while end < steps and kinds[end] == kinds[run]:
				end += 1
			if kinds[run] > 0 and end - run < FENCE_MIN_STEPS:
				for step in range(run, end):
					kinds[step] = 0
			run = end
		var start := 0
		while start < steps:
			var stop: int = start
			while stop < steps and kinds[stop] == kinds[start]:
				stop += 1
			if kinds[start] > 0:
				var from: Vector2 = a.lerp(b, float(start) / float(steps))
				var to: Vector2 = a.lerp(b, float(stop) / float(steps))
				var shift := Vector2.ZERO
				if kinds[start] == 2:
					# Behind the paved front, half a metre into the yard.
					var middle: Vector2 = (from + to) * 0.5
					var depth := 0.0005
					while depth < 0.008 and paved.call(middle + inward * depth):
						depth += 0.0005
					shift = inward * depth
				_fence(batch, from + shift, to + shift)
			start = stop


## Houses' front yards (their lots before the front wall), by grid cell.
const FRONT_YARD_CELL_KM = 0.04


func _front_yards(neighborhood) -> Dictionary:
	var cells: Dictionary = {}
	for record in neighborhood.buildings:
		if record.get("type", "") not in Massing.HOUSES or record.footprints.is_empty():
			continue
		var back: Vector2 = record.get("lot_back", Vector2.ZERO)
		var lot: PackedVector2Array = record.get("parcel", PackedVector2Array())
		if back == Vector2.ZERO or lot.size() < 3:
			continue
		back = back.normalized()
		var front := INF
		var middle := Vector2.ZERO
		var count := 0
		for footprint in record.footprints:
			for point in footprint:
				front = minf(front, point.dot(back))
				middle += point
				count += 1
		middle /= float(count)
		# The lot's part before the front wall: cut by a wide box.
		var side: Vector2 = back.orthogonal() * 0.2
		var line: Vector2 = middle + back * (front - middle.dot(back))
		var box := PackedVector2Array([line - side, line + side, line + side - back * 0.2, line - side - back * 0.2])
		for yard in Geometry2D.intersect_polygons(lot, box):
			var bounds: Rect2 = MapGeometry.bounds(yard)
			for y in range(floori(bounds.position.y / FRONT_YARD_CELL_KM), floori(bounds.end.y / FRONT_YARD_CELL_KM) + 1):
				for x in range(floori(bounds.position.x / FRONT_YARD_CELL_KM), floori(bounds.end.x / FRONT_YARD_CELL_KM) + 1):
					cells.get_or_add(Vector2i(x, y), []).append(yard)
	return cells


static func _in_front_yard(front_yards: Dictionary, point: Vector2) -> bool:
	for yard in front_yards.get(Vector2i(floori(point.x / FRONT_YARD_CELL_KM), floori(point.y / FRONT_YARD_CELL_KM)), []):
		if _contains(yard, point):
			return true
	return false


## Whether `point` (km) is inside `polygon`: tested near its first corner,
## in metres (the world's coordinates are too large for Geometry2D's test).
static func _contains(polygon: PackedVector2Array, point: Vector2) -> bool:
	if polygon.size() < 3:
		return false
	var origin: Vector2 = polygon[0]
	var local := PackedVector2Array()
	local.resize(polygon.size())
	for index in range(polygon.size()):
		local[index] = (polygon[index] - origin) * 1000.0
	return Geometry2D.is_point_in_polygon((point - origin) * 1000.0, local)


## Whether `point` is within `reach` (km) of the polygon or inside it.
static func _near_polygon(point: Vector2, polygon: PackedVector2Array, reach: float) -> bool:
	if _contains(polygon, point):
		return true
	for index in range(polygon.size()):
		if point.distance_to(Geometry2D.get_closest_point_to_segment(point, polygon[index], polygon[(index + 1) % polygon.size()])) < reach:
			return true
	return false


## `polygon` with `holes` cut out, worked near its first corner for
## precision; its pieces (whole, without holes).
static func _without(polygon: PackedVector2Array, holes: Array) -> Array:
	if holes.is_empty():
		return [polygon]
	var anchor: Vector2 = polygon[0]
	var to_local := func(points: PackedVector2Array) -> PackedVector2Array:
		var local := PackedVector2Array()
		for point in points:
			local.append((point - anchor) * 1000.0)
		return local
	var pieces: Array = [to_local.call(polygon)]
	for hole in holes:
		var local_hole: PackedVector2Array = to_local.call(hole)
		var next: Array = []
		for piece in pieces:
			for part in Geometry2D.clip_polygons(piece, local_hole):
				if not Geometry2D.is_polygon_clockwise(part):
					next.append(part)
		pieces = next
	var result: Array = []
	for piece in pieces:
		var world := PackedVector2Array()
		for point in piece:
			world.append(anchor + point / 1000.0)
		result.append(world)
	return result


## A parking lot (ParkingLots): asphalt and its stalls' lines.
func _parking_lot(ground: Batch, parking: Dictionary) -> void:
	var polygon: PackedVector2Array = parking.polygon
	if _convex(polygon):
		_fan(ground, polygon, 0.08, PARKING_COLOR)
	else:
		_flat_polygon(ground, polygon, 0.08, PARKING_COLOR)
	for line in parking.lines:
		_ribbon(ground, PackedVector2Array(line), 0.14, 0.09, STALL_LINE_COLOR, PackedFloat32Array(), false)
	for green in parking.get("greens", []):
		_fan(ground, green, 0.088, YARD_COLOR)
	# Each entrance: paved across the verge and sidewalk to the street, an
	# arrow either side for in and out.
	for entrance in parking.get("entrances", []):
		var out: Vector2 = entrance.out
		var side := Vector2(-out.y, out.x)
		var at: Vector2 = entrance.at
		var reach: float = float(entrance.get("reach", 0.0)) * 0.001 + ENTRANCE_REACH_KM
		var apron := PackedVector2Array([at - side * ENTRANCE_HALF_KM, at - side * ENTRANCE_HALF_KM + out * reach, at + side * ENTRANCE_HALF_KM + out * reach, at + side * ENTRANCE_HALF_KM])
		_fan(ground, apron, 0.085, PARKING_COLOR)
		# A zebra across the sidewalk where the drive crosses it: out to the
		# street, whose road covers the rest.
		var stripe := -ENTRANCE_HALF_KM + 0.0012
		while stripe <= ENTRANCE_HALF_KM - 0.0012 + 0.00001:
			_ribbon(ground, PackedVector2Array([at + side * stripe + out * 0.0003, at + side * stripe + out * minf(reach, Section.sidewalk(Roads.LOCAL) * 0.001 - 0.0003)]), 0.3, 0.095, STALL_LINE_COLOR, PackedFloat32Array(), false)
			stripe += 0.0007
		for lane in [-1.0, 1.0]:
			# In on the right of the way in, out on the right of the way out.
			var middle: Vector2 = at + side * lane * 0.0016 - out * 0.004
			var point: Vector2 = out * lane
			_arrow(ground, middle, point)


## Share of row houses with a small tree in their paved front.
const ROW_FRONT_TREES := 0.35


## A row house's paved front: its lot before the house (in pieces), or none.
func _row_front(record) -> Array:
	if record.get("type", "") != "Row house" or record.footprints.is_empty():
		return []
	var back: Vector2 = record.get("lot_back", Vector2.ZERO)
	if back == Vector2.ZERO:
		return []
	var lot: PackedVector2Array = record.parcel
	var anchor: Vector2 = lot[0]
	var along := Vector2(-back.y, back.x)
	var base: Vector2 = _row_front_line(record) - anchor
	var reach := 0.2
	var local_lot := PackedVector2Array()
	for point in lot:
		local_lot.append(point - anchor)
	var half_plane := PackedVector2Array([base + along * reach, base - along * reach, base - along * reach - back * reach, base + along * reach - back * reach])
	var result: Array = []
	for piece in Geometry2D.intersect_polygons(local_lot, half_plane):
		if piece.size() < 3:
			continue
		var world := PackedVector2Array()
		for point in piece:
			world.append(point + anchor)
		result.append(world)
	return result


## The middle of a row house's front wall (km).
func _row_front_line(record) -> Vector2:
	var back: Vector2 = record.get("lot_back", Vector2.ZERO)
	var anchor: Vector2 = record.parcel[0]
	var front := INF
	var middle := Vector2.ZERO
	var count := 0
	for footprint in record.footprints:
		for point in footprint:
			front = minf(front, (point - anchor).dot(back))
			middle += point - anchor
			count += 1
	middle /= float(maxi(count, 1))
	return anchor + middle + back * (front - middle.dot(back))


## How wide a row house is along its street (km).
func _row_front_width(record, along: Vector2) -> float:
	var anchor: Vector2 = record.parcel[0]
	var low := INF
	var high := -INF
	for footprint in record.footprints:
		for point in footprint:
			low = minf(low, (point - anchor).dot(along))
			high = maxf(high, (point - anchor).dot(along))
	return high - low


## A house's drive: paved from its garage door across the sidewalk to the
## street; the garage beside the house in its walls and roof, its door.
func _driveway(ground: Batch, buildings: Batch, drive: Dictionary, record) -> void:
	_fan(ground, drive.polygon, 0.078, DRIVE_COLOR)
	var entrance: Dictionary = drive.entrance
	var out: Vector2 = entrance.out
	var half: Vector2 = Vector2(-out.y, out.x) * float(drive.width) * 0.0005
	var reach: float = float(entrance.reach) * 0.001 + ENTRANCE_REACH_KM
	var at: Vector2 = entrance.at
	_fan(ground, PackedVector2Array([at - half, at - half + out * reach, at + half + out * reach, at + half]), 0.083, DRIVE_COLOR)
	var variant: int = posmod(hash(record.id), 10000)
	if not drive.garage.is_empty():
		var shade: float = 0.93 + 0.07 * float(variant % 100) / 100.0
		var wall: Color = _facade(record)
		wall = Color(wall.r * shade, wall.g * shade, wall.b * shade)
		_prism(buildings, drive.garage, GARAGE_WALL_M, wall)
		_gable(buildings, drive.garage, GARAGE_WALL_M, GARAGE_WALL_M + 1.1, ROOF_COLORS[(variant / 7) % ROOF_COLORS.size()], wall)
	# The door, just proud of the wall.
	var a: Vector2 = drive.door[0] + out * 0.00004
	var b: Vector2 = drive.door[1] + out * 0.00004
	buildings.quad(_v3(a, 0.05), _v3(b, 0.05), _v3(b, GARAGE_DOOR_M), _v3(a, GARAGE_DOOR_M), Vector3(out.x, 0.0, out.y), GARAGE_DOOR_COLOR)


const DRIVE_COLOR = Color("cdcbc4")
const GARAGE_DOOR_COLOR = Color("eceae4")
const GARAGE_WALL_M := 2.8
const GARAGE_DOOR_M := 2.2


func _fence(batch: Batch, from_km: Vector2, to_km: Vector2) -> void:
	var direction: Vector2 = (to_km - from_km).normalized()
	var side: Vector2 = direction.orthogonal() * FENCE_HALF_KM
	var a: Vector2 = from_km + side
	var b: Vector2 = to_km + side
	var c: Vector2 = to_km - side
	var d: Vector2 = from_km - side
	var top: float = FENCE_HEIGHT_M
	var out := Vector3(side.x, 0.0, side.y).normalized()
	batch.quad(_v3(a, 0.0), _v3(b, 0.0), _v3(b, top), _v3(a, top), out, FENCE_COLOR.darkened(0.1))
	batch.quad(_v3(d, 0.0), _v3(c, 0.0), _v3(c, top), _v3(d, top), -out, FENCE_COLOR.darkened(0.1))
	batch.quad(_v3(a, top), _v3(b, top), _v3(c, top), _v3(d, top), Vector3.UP, FENCE_COLOR)


## A tree's size (1 is about 8 m tall with a 5.6 m crown): mostly young or
## middling trees, some big ones, and now and then an old giant.
static func _tree_size(rng: RandomNumberGenerator, low: float, high: float) -> float:
	var roll: float = rng.randf()
	if roll < 0.06:
		return rng.randf_range(2.4, 3.4)
	if roll < 0.25:
		return rng.randf_range(high, 2.4)
	return rng.randf_range(low, high)


## Trees in a lot's yards, more on wider lots: mostly behind the house, now
## and then one in front.
func _yard_trees(batch: Batch, index: TreeIndex, streets: StreetIndex, lot: PackedVector2Array, footprints: Array, seed_value: int, keep_off: Array = []) -> void:
	var box: Rect2 = MapGeometry.bounds(lot)
	var lot_center: Vector2 = box.get_center()
	var house := Vector2.ZERO
	var corners := 0
	for footprint in footprints:
		for point in footprint:
			house += point
			corners += 1
	if corners == 0:
		return
	house /= float(corners)
	var back: Vector2 = (lot_center - house).normalized()
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var twice := 0.0
	for i in range(lot.size()):
		twice += (lot[i] - lot[0]).cross(lot[(i + 1) % lot.size()] - lot[0])
	var area_m2: float = absf(twice) * 0.5 * 1000000.0
	var wanted: int = clampi(roundi(area_m2 / 220.0 * rng.randf_range(0.5, 1.2)), 0, 6)
	var placed := 0
	for attempt in range(wanted * 4):
		if placed >= wanted:
			break
		var at := Vector2(rng.randf_range(box.position.x, box.end.x), rng.randf_range(box.position.y, box.end.y))
		if not _contains(lot, at):
			continue
		# Front yards get a tree now and then; back yards most of them.
		if (at - house).dot(back) < 0.0 and rng.randf() < 0.75:
			continue
		if _try_tree(batch, index, streets, at, _tree_size(rng, 0.6, 1.3), rng, footprints + keep_off):
			placed += 1


## Trees over a park on a jittered grid, with clearings, kept off its edge.
func _park_trees(batch: Batch, index: TreeIndex, streets: StreetIndex, polygon: PackedVector2Array, seed_value: int) -> void:
	var anchor: Vector2 = polygon[0]
	var local := PackedVector2Array()
	for point in polygon:
		local.append(point - anchor)
	var inner: Array[PackedVector2Array] = Geometry2D.offset_polygon(local, -PARK_EDGE_KM, Geometry2D.JOIN_MITER)
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	for part in inner:
		if Geometry2D.is_polygon_clockwise(part):
			continue
		var box: Rect2 = MapGeometry.bounds(part)
		var columns: int = mini(80, ceili(box.size.x / PARK_TREE_SPACING_KM))
		var rows: int = mini(80, ceili(box.size.y / PARK_TREE_SPACING_KM))
		# Clearings: lawns where a smooth field is low.
		var phase := Vector2(rng.randf() * TAU, rng.randf() * TAU)
		for row in range(rows):
			for column in range(columns):
				var at: Vector2 = box.position + Vector2(float(column) + rng.randf_range(0.0, 1.0), float(row) + rng.randf_range(0.0, 1.0)) * PARK_TREE_SPACING_KM
				var lawn: float = sin(at.x * 70.0 + phase.x) * cos(at.y * 70.0 + phase.y)
				if lawn > 0.45 or not Geometry2D.is_point_in_polygon(at, part):
					continue
				_try_tree(batch, index, streets, at + anchor, _tree_size(rng, 0.9, 1.9), rng)


## A low-poly broadleaf tree: a square trunk under a crown of `sides` faces,
## widest at its middle. `size` scales a tree about 8 m tall.
func _tree(batch: Batch, at_km: Vector2, size: float, color: Color, sides: int = 6) -> void:
	var base: Vector3 = _v3(at_km, 0.0)
	_trunk(batch, base, 0.25 * size, 2.6 * size)
	var radius: float = 2.8 * size
	var bottom := base + Vector3(0.0, 2.0 * size, 0.0)
	var top := base + Vector3(0.0, 8.0 * size, 0.0)
	var twist: float = fposmod(at_km.x * 9173.0 + at_km.y * 7919.0, TAU)
	for side in range(sides):
		var a := Vector2.from_angle(twist + float(side) * TAU / float(sides)) * radius
		var b := Vector2.from_angle(twist + float(side + 1) * TAU / float(sides)) * radius
		var lower_a := base + Vector3(a.x, 4.0 * size, a.y)
		var lower_b := base + Vector3(b.x, 4.0 * size, b.y)
		var upper_a := base + Vector3(a.x * 0.8, 5.8 * size, a.y * 0.8)
		var upper_b := base + Vector3(b.x * 0.8, 5.8 * size, b.y * 0.8)
		var out: Vector2 = ((a + b) * 0.5).normalized()
		batch.quad(lower_a, lower_b, upper_b, upper_a, Vector3(out.x, 0.1, out.y).normalized(), color)
		batch.triangle(upper_a, upper_b, top, Vector3(out.x, 0.8, out.y).normalized(), color.lightened(0.08))
		batch.triangle(lower_a, lower_b, bottom, Vector3(out.x, -0.6, out.y).normalized(), color.darkened(0.1))


## A low-poly conifer: a narrow trunk under a tall cone.
func _conifer(batch: Batch, at_km: Vector2, size: float, color: Color) -> void:
	var base: Vector3 = _v3(at_km, 0.0)
	_trunk(batch, base, 0.22 * size, 1.6 * size)
	var radius: float = 2.0 * size
	var ring: float = 1.4 * size
	var top := base + Vector3(0.0, 10.0 * size, 0.0)
	for side in range(6):
		var a := Vector2.from_angle(float(side) * TAU / 6.0) * radius
		var b := Vector2.from_angle(float(side + 1) * TAU / 6.0) * radius
		var out: Vector2 = ((a + b) * 0.5).normalized()
		batch.triangle(base + Vector3(a.x, ring, a.y), base + Vector3(b.x, ring, b.y), top, Vector3(out.x, 0.4, out.y).normalized(), color)


## Whether a polygon has no inward corners (then a fan draws it).
static func _convex(polygon: PackedVector2Array) -> bool:
	var sign := 0.0
	for index in range(polygon.size()):
		var a: Vector2 = polygon[index]
		var b: Vector2 = polygon[(index + 1) % polygon.size()]
		var c: Vector2 = polygon[(index + 2) % polygon.size()]
		var turn: float = (b - a).cross(c - b)
		if absf(turn) < 1e-12:
			continue
		if sign == 0.0:
			sign = signf(turn)
		elif signf(turn) != sign:
			return false
	return true


func _trunk(batch: Batch, base: Vector3, half: float, height: float) -> void:
	for side in range(4):
		var a := Vector2.from_angle(float(side) * PI * 0.5 + PI * 0.25) * half
		var b := Vector2.from_angle(float(side + 1) * PI * 0.5 + PI * 0.25) * half
		var out := Vector2.from_angle(float(side) * PI * 0.5 + PI * 0.75)
		batch.quad(base + Vector3(a.x, 0.0, a.y), base + Vector3(b.x, 0.0, b.y), base + Vector3(b.x, height, b.y), base + Vector3(a.x, height, a.y), Vector3(out.x, 0.0, out.y), TRUNK_COLOR)


## A flat strip of the given width (metres) along a polyline, with square ends
## pushed out by half a width so consecutive strips overlap at bends.
## `cuts` and `breaks` are a road's end cuts as the map prepares them
## ("end_normals" and "breaks"): an end cut along the road it meets is not
## extended past its point, so it stops at that road's centre line instead of
## poking out past its far side.
func _ribbon(batch: Batch, path: PackedVector2Array, width_m: float, height: float, color: Color, widths_km: PackedFloat32Array = PackedFloat32Array(), extend_ends: bool = true, cuts: Array = [], breaks: Dictionary = {}) -> void:
	for index in range(1, path.size()):
		var a: Vector2 = _to_metres(path[index - 1])
		var b: Vector2 = _to_metres(path[index])
		var length: float = a.distance_to(b)
		if length < 0.01:
			continue
		var w: float = width_m
		if widths_km.size() == path.size():
			w = maxf(4.0, (widths_km[index - 1] + widths_km[index]) * 500.0)
		var along: Vector2 = (b - a) / length
		var side := Vector2(-along.y, along.x) * w * 0.5
		var start: Vector2 = a - along * w * 0.5 if extend_ends else a
		var end: Vector2 = b + along * w * 0.5 if extend_ends else b
		var start_side: Vector2 = side
		var end_side: Vector2 = side
		var start_cut: Variant = null
		var end_cut: Variant = null
		if not cuts.is_empty():
			if index == 1 and cuts[0] != Vector2.ZERO:
				start_cut = cuts[0]
			if index == path.size() - 1 and cuts[1] != Vector2.ZERO:
				end_cut = cuts[1]
		if not breaks.is_empty():
			if index > 1 and breaks.has(StreetDetail.node_key(path[index - 1])):
				start_cut = breaks[StreetDetail.node_key(path[index - 1])][1]
			if index < path.size() - 1 and breaks.has(StreetDetail.node_key(path[index])):
				end_cut = breaks[StreetDetail.node_key(path[index])][0]
		if start_cut != null:
			start = a
			start_side = _cut_side(start_cut, side, w)
		if end_cut != null:
			end = b
			end_side = _cut_side(end_cut, side, w)
		batch.quad(Vector3(start.x + start_side.x, height, start.y + start_side.y), Vector3(end.x + end_side.x, height, end.y + end_side.y),
			Vector3(end.x - end_side.x, height, end.y - end_side.y), Vector3(start.x - start_side.x, height, start.y - start_side.y), Vector3.UP, color)


## The half-width offset along an end cut (ZERO: the square end), on the
## same side as `side`.
static func _cut_side(cut: Vector2, side: Vector2, width_m: float) -> Vector2:
	if cut == Vector2.ZERO:
		return side
	var offset: Vector2 = cut * width_m * 0.5
	return offset if offset.dot(side) > 0.0 else -offset


func _disc(batch: Batch, point_km: Vector2, radius_m: float, height: float, color: Color) -> void:
	var center: Vector3 = _v3(point_km, height)
	var segments := 16
	for index in range(segments):
		var a: float = TAU * float(index) / float(segments)
		var b: float = TAU * float(index + 1) / float(segments)
		batch.triangle(center, center + Vector3(cos(a), 0.0, sin(a)) * radius_m, center + Vector3(cos(b), 0.0, sin(b)) * radius_m, Vector3.UP, color)


## Drop repeated points (including a closing copy of the first point).
static func _clean(polygon: PackedVector2Array) -> PackedVector2Array:
	var result := PackedVector2Array()
	for point in polygon:
		if result.is_empty() or result[result.size() - 1].distance_squared_to(point) > 1e-12:
			result.append(point)
	while result.size() > 1 and result[0].distance_squared_to(result[result.size() - 1]) <= 1e-12:
		result.remove_at(result.size() - 1)
	return result


static func _rect_polygon(rect: Rect2) -> PackedVector2Array:
	return PackedVector2Array([rect.position, Vector2(rect.end.x, rect.position.y), rect.end, Vector2(rect.position.x, rect.end.y)])


static func _bounds(points: PackedVector2Array) -> Rect2:
	var rect := Rect2(points[0], Vector2.ZERO)
	for point in points:
		rect = rect.expand(point)
	return rect


func _get_tooltip(at_position: Vector2) -> String:
	if map == null or not map.policy_overlay:
		return ""
	return StreetPolicyOverlay.text_at(map.street_policy_items(), world_at(at_position), 10.0 * _metres_per_pixel() * 0.001)
