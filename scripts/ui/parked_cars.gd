extends Node3D
## Parked cars in the City view's painted kerbside bays, in the simulation's
## numbers: each neighborhood starts the day with its residents' cars, and every
## simulated car trip takes one from where it starts to where it ends, so
## districts with jobs fill in the morning while homes empty. Most residents
## park off the street, workers and shoppers at the kerb while it has room; cars
## in garages and yards are not drawn.
##
## One MultiMesh per neighborhood holds all its bays in a fixed random order;
## showing the first so many of them parks that many cars.

const TrafficLayer = preload("res://scripts/ui/traffic_layer.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")

## About the US average, all vehicles per resident: a town where people need a
## car. Could follow the transit on offer later.
const CARS_PER_PERSON := 0.85
## Residents' cars left on the street; the rest have a driveway or garage.
const KERB_SHARE := 0.35
## Bays further than this from any building stay empty (parks, open country).
const BUILDING_CELL_KM := 0.04
const BUS_CLEAR_KM := 0.0095 # a bus bay takes the stalls it covers
const TRAM_CLEAR_KM := 0.0165
const SHADOWS_WITHIN_M := 700.0
const CHECK_MSEC := 500

var streets_key := 0
var check_at := 0
var thread: Thread
var lots: Dictionary = {} # neighborhood id -> MultiMeshInstance3D
## neighborhood id -> cars present on each hour (0..24) beyond its own at midnight
var moved: Dictionary = {}
var moved_key := 0
var moved_hour := -1 # the next hour to add up; -1 done
var parked: Dictionary = {} # neighborhood id -> cars there now, garages included
var kerb: Dictionary = {} # neighborhood id -> those looking for a kerbside bay


func _init() -> void:
	name = "ParkedCars"


func _exit_tree() -> void:
	if thread != null:
		thread.wait_to_finish()
		thread = null


## Lay out the bays again (on a worker) when streets, buildings or stops change.
func sync(region, city_id: int, source: Dictionary, origin_km: Vector2) -> void:
	if thread != null:
		if thread.is_alive():
			return
		_show(thread.wait_to_finish())
		thread = null
	if Time.get_ticks_msec() < check_at:
		return
	check_at = Time.get_ticks_msec() + CHECK_MSEC
	var parts: Array = [city_id, source.epoch, source.parking_bays.size(), region.transit_revision, region.transit_stops.size(), region.transit_lines.size()]
	for id in region.cities[city_id]["neighborhood_ids"]:
		parts.append(region.neighborhoods[id].building_geometry_revision)
		parts.append(region.neighborhoods[id].buildings.size())
	var key: int = hash(parts)
	if key == streets_key:
		return
	streets_key = key
	thread = Thread.new()
	thread.start(_lay_out.bind(source.parking_bays, _districts(region, city_id), _buildings(region, city_id), _stops(region, city_id), origin_km), Thread.PRIORITY_LOW)


static func _districts(region, city_id: int) -> Array:
	var result: Array = []
	for id in region.cities[city_id]["neighborhood_ids"]:
		var neighborhood = region.neighborhoods[id]
		if neighborhood.street_layout != null:
			result.append([id, neighborhood.street_layout.polygon, neighborhood.street_layout.bounds.grow(0.02), neighborhood.position_km])
	return result


## The cells within reach of a finished building.
static func _buildings(region, city_id: int) -> Dictionary:
	var cells: Dictionary = {}
	for id in region.cities[city_id]["neighborhood_ids"]:
		for record in region.neighborhoods[id].buildings:
			if record.state != "Complete":
				continue
			for footprint in record.footprints:
				for point in footprint:
					cells[Vector2i((point / BUILDING_CELL_KM).floor())] = true
	return cells


## Kerb places kept clear for stops: [point, reach km].
static func _stops(region, city_id: int) -> Array:
	var both_ways: Dictionary = {}
	for line in region.transit_lines:
		if not bool(line.get("loop", false)):
			for stop_id in line.get("stop_ids", []):
				both_ways[int(stop_id)] = true
	var result: Array = []
	for stop in region.transit_stops:
		if int(stop.city_id) != city_id or stop.mode == TransitNetwork.METRO:
			continue
		var along := Vector2.from_angle(float(stop.heading))
		var reach: float = TRAM_CLEAR_KM if stop.mode == TransitNetwork.TRAM else BUS_CLEAR_KM
		var kerb: float = (Section.carriageway(String(stop.get("road_class", "Local"))) * 0.5 - Section.PARKING_M * 0.5) * 0.001
		for side in ([1, -1] if both_ways.has(int(stop.id)) else [int(stop.get("side", 1))]):
			result.append([stop.point + Vector2(-along.y, along.x) * kerb * side, reach])
	return result


## Worker: every usable bay by neighborhood, as MultiMesh buffers.
static func _lay_out(bays: Array, districts: Array, buildings: Dictionary, stops: Array, origin_km: Vector2) -> Dictionary:
	var by_district: Dictionary = {}
	var reach := Rect2()
	for district in districts:
		by_district[district[0]] = []
		reach = district[2] if not reach.has_area() else reach.merge(district[2])
	for bay in bays:
		var at := Vector2(bay.x, bay.y)
		if not reach.has_point(at):
			continue
		var cell := Vector2i((at / BUILDING_CELL_KM).floor())
		var built := false
		for dx in range(-1, 2):
			for dy in range(-1, 2):
				built = built or buildings.has(cell + Vector2i(dx, dy))
		if not built or stops.any(func(stop: Array) -> bool: return at.distance_to(stop[0]) < stop[1]):
			continue
		var home := -1
		var nearest := INF
		for district in districts:
			if not district[2].has_point(at):
				continue
			if Geometry2D.is_point_in_polygon(at, district[1]):
				home = district[0]
				break
			var distance: float = at.distance_to(district[3])
			if distance < nearest:
				nearest = distance
				home = district[0]
		if home >= 0:
			by_district[home].append(bay)
	var result: Dictionary = {}
	for id in by_district:
		var rng := RandomNumberGenerator.new()
		var own: Array = by_district[id]
		# Put them in an order of their own: new streets leave it alone.
		own = own.map(func(bay: Vector4) -> Array: return [_scramble(roundi(bay.x * 1000.0), roundi(bay.y * 1000.0)), bay])
		own.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
		var buffer := PackedFloat32Array()
		buffer.resize(own.size() * 16)
		var bounds := AABB()
		for index in range(own.size()):
			var bay: Vector4 = own[index][1]
			rng.seed = own[index][0]
			var along := Vector2(bay.z, bay.w).rotated(rng.randf_range(-0.04, 0.04))
			var at: Vector2 = (Vector2(bay.x, bay.y) - origin_km) * 1000.0 + along * rng.randf_range(-0.5, 0.5)
			var color: Color = TrafficLayer.COLORS[rng.randi() % TrafficLayer.COLORS.size()]
			var place := Vector3(at.x, 0.0, at.y)
			bounds = AABB(place, Vector3.ZERO) if index == 0 else bounds.expand(place)
			var values: Array = [along.x, 0.0, -along.y, at.x, 0.0, 1.0, 0.0, TrafficLayer.ROAD_HEIGHT, along.y, 0.0, along.x, at.y, color.r, color.g, color.b, 1.0]
			for value in range(16):
				buffer[index * 16 + value] = values[value]
		if not own.is_empty():
			result[id] = {"count": own.size(), "buffer": buffer, "bounds": bounds.grow(4.0)}
	return result


## A number for a place, unlike those of the places next to it.
static func _scramble(x: int, y: int) -> int:
	var value: int = (x * 73856093) ^ (y * 19349663)
	for _round in range(3):
		value = ((value ^ (value >> 16)) * 0x45d9f3b) & 0xffffffff
	return value ^ (value >> 16)


func _show(laid_out: Dictionary) -> void:
	for lot in lots.values():
		lot.queue_free()
	lots.clear()
	var mesh: ArrayMesh = TrafficLayer.car_mesh()
	for id in laid_out:
		var lot := MultiMeshInstance3D.new()
		lot.multimesh = MultiMesh.new()
		lot.multimesh.transform_format = MultiMesh.TRANSFORM_3D
		lot.multimesh.use_colors = true
		lot.multimesh.mesh = mesh
		lot.multimesh.instance_count = laid_out[id].count
		lot.multimesh.buffer = laid_out[id].buffer
		lot.multimesh.visible_instance_count = 0
		lot.custom_aabb = laid_out[id].bounds
		add_child(lot)
		lots[id] = lot


## Park as many cars as each neighborhood has at this time of day.
func update(region, state, camera_distance: float) -> void:
	if state == null or lots.is_empty() or state.hourly_demand.size() < 24:
		return
	var key: int = hash([state.get_instance_id(), state.day_key, state.hourly_demand[0].size(), lots.keys()])
	if key != moved_key:
		moved_key = key
		moved = {}
		moved_hour = 0
	while moved_hour >= 0:
		_add_hour(state.hourly_demand[moved_hour], moved_hour)
		moved_hour = moved_hour + 1 if moved_hour < 23 else -1
		if not parked.is_empty():
			break # one hour a frame; the last day's count stands meanwhile
	if moved_hour >= 0:
		return
	var hour: float = float(state.unix_seconds - state.day_key * 86400) / 3600.0
	var whole: int = clampi(floori(hour), 0, 23)
	for id in lots:
		var changes: PackedFloat32Array = moved[id]
		var own: float = region.neighborhoods[id].population * CARS_PER_PERSON
		parked[id] = maxf(0.0, own + lerpf(changes[whole], changes[whole + 1], clampf(hour - whole, 0.0, 1.0)))
		kerb[id] = minf(parked[id], own) * KERB_SHARE + maxf(0.0, parked[id] - own)
		var lot: MultiMeshInstance3D = lots[id]
		var shown: int = mini(lot.multimesh.instance_count, roundi(kerb[id]))
		if lot.multimesh.visible_instance_count != shown:
			lot.multimesh.visible_instance_count = shown
		var shadows: int = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if camera_distance < SHADOWS_WITHIN_M else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if lot.cast_shadow != shadows:
			lot.cast_shadow = shadows


## Cars arriving less cars leaving, added up from midnight.
func _add_hour(demand: Array, hour: int) -> void:
	for id in lots:
		if not moved.has(id):
			moved[id] = PackedFloat32Array([0.0])
		var net := 0.0
		if id < demand.size():
			for cars in demand[id]:
				net -= cars
			for row in demand:
				net += row[id]
		var changes: PackedFloat32Array = moved[id]
		changes.append(changes[hour] + net)
		moved[id] = changes


func shown_total() -> int:
	var result := 0
	for lot in lots.values():
		result += lot.multimesh.visible_instance_count
	return result
