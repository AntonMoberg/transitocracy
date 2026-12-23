extends Node3D
## Parked cars in the City view's painted kerbside bays, in the simulation's
## numbers: each neighborhood starts the day with its residents' cars, and every
## simulated car trip takes one from where it starts to where it ends, so
## districts with jobs fill in the morning while homes empty. Most residents
## park off the street, workers and shoppers at the kerb while it has room; cars
## in garages and yards are not drawn.
##
## Parking lots (ParkingLots) take cars off the street: workers and
## shoppers park in a district's shop and office lots before the kerb, and
## the lots behind flats hold their residents' cars, emptying in the day.
##
## Where a bus or tram cuts a corner nobody parks, and the kerb is red.
##
## One MultiMesh per neighborhood holds all its bays in a fixed random order;
## showing the first so many of them parks that many cars.
##
## The moving cars (TrafficLayer) start their trips from parked cars and end
## them in free places: `find_near` looks for one by a lane, `take` empties
## it and `put` fills it. Houses' and garages' doors take and give any
## number: houses and garages, and the car parks below ground and loading
## bays of the rest.
##
## Where the camera sees a pool, nobody pops in or out: its count follows the
## simulation only through traffic. `need` names a pool short of cars, with a
## free place reserved, for a car to drive in from out of sight and park
## (or one with too many, whose car pulls out and drives off). Out of sight
## a pool shows the simulation's count at once.

const TrafficLayer = preload("res://scripts/ui/traffic_layer.gd")
const TransitFleet = preload("res://scripts/ui/transit_fleet.gd")
const ParkingLots = preload("res://scripts/ui/parking_lots.gd")
const Driveways = preload("res://scripts/ui/driveways.gd")
const Spots = preload("res://scripts/ui/parked_car_spots.gd")
const StopSites = preload("res://scripts/simulation/stop_sites.gd")

## About the US average, all vehicles per resident: a town where people need a
## car. Could follow the transit on offer later.
const CARS_PER_PERSON := 0.85
## Residents' cars left on the street; the rest have a driveway or garage.
const KERB_SHARE := 0.35
## Share of a flats' lot's stalls taken while all its residents are home.
const HOME_LOT_FILL := 0.9
## Share of houses' driveway places taken while all residents are home
## (the rest of their cars are in the garages).
const DRIVE_FILL := 0.7
## Share of visiting cars that look for a stall in a lot before the kerb.
const LOT_SHARE := 0.8
## Height of a parking lot's surface (m).
const LOT_HEIGHT := 0.08
## Bays further than this from any building stay empty (parks, open country).
const BUILDING_CELL_KM := 0.04
## A parked car: half its length and width, askew as they stand.
const CAR_HALF := Vector2(2.75, 1.05)
const CORNER_MARGIN_M := 0.3
const SWEEP_CELL_M := 16.0
const SHADOWS_WITHIN_M := 700.0
const CHECK_MSEC := 500
## Places are found by cells this wide (m).
const SPOT_CELL_M := 25.0
## Kinds of places, and how far from a lane's middle (m, to its right) a car
## may come out of or go into each.
enum {BAY, STALL, DOOR}
const REACH_M := [4.6, 60.0, 30.0]
## Drives this near (m) the end of a lane take no cars in or out there.
const DRIVE_JUNCTION_M := 20.0
## A lot's way in is at most this far from the lane (m).
const MOUTH_REACH_M := 16.0
## Kerb bays left out before a lot's entrance: this far to either side of
## it, and looked for this far out from the block's edge (m).
const ENTRANCE_CLEAR_M := Vector2(6.0, 12.0)
## Bays and entrances are matched by cells this wide (km): wider than an
## entrance's reach.
const ZONE_CELL_KM := 0.04
## Pool keys a layout may hand out.
const KEYS_PER_LAYOUT := 1 << 20

var streets_key := 0
var no_parking: Array = [] # bays kept clear for turning vehicles (km, as the bays)
var entrance_zones: Array = [] # where lots' entrances cross the kerb (_lay_out)
var check_at := 0
var thread: Thread
var lots: Dictionary = {} # neighborhood id -> MultiMeshInstance3D
## neighborhood id -> {"home": MultiMeshInstance3D, "work": ...}: cars in lots
var off_street: Dictionary = {}
## neighborhood id -> {"in": visitors' cars there, "away": its residents' cars
## elsewhere, each on the hour (0..24)}. Counted between each pair of
## districts, so workers driving in are not cancelled by residents driving
## out.
var moved: Dictionary = {}
## neighborhood id -> per other district, cars from there here less cars from
## here there, so far today.
var pair_net: Dictionary = {}
var moved_key := 0
var moved_hour := -1 # the next hour to add up; -1 done
var parked: Dictionary = {} # neighborhood id -> cars there now, garages included
## Pools by key (a layout's KEYS_PER_LAYOUT keys each, never used again):
## {node, key, kind, at (m), dir, transforms,
## colors, slot (bay -> its place in the MultiMesh), bay (place -> bay),
## want (the simulation's count), pending (cars on their way to it),
## reserved (bay -> true: kept for them), seen (in the camera's sight)}.
var pool_data: Dictionary = {}
var spots: Dictionary = {} # cell -> [[pool key, bay]]; key -1: a door
var doors: PackedVector2Array = PackedVector2Array() # m
## Each district's part of a layout's input, kept while its streets and
## buildings stay: id -> {key, stalls, doors, cells}.
var district_inputs: Dictionary = {}
var layouts := 0 # layouts started; a layout's pool keys follow from its number
var view_camera: Camera3D # out of its sight, counts keep to the simulation's
var planes: Array = [] # its frustum, this frame
var traffic_on := false # moving cars bring and take the cars in sight
var kerb: Dictionary = {} # neighborhood id -> those looking for a kerbside bay


func _init() -> void:
	name = "ParkedCars"


func _exit_tree() -> void:
	if thread != null:
		thread.wait_to_finish()
		thread = null
	ParkingLots.finish_all()


## Lay out the bays again (on a worker) when streets, buildings, stops or
## lines change. `ways`: those of buses and trams (TransitFleet.paths).
func sync(region, city_id: int, source: Dictionary, origin_km: Vector2, ways: Array = []) -> void:
	if thread != null:
		if thread.is_alive():
			return
		_show(thread.wait_to_finish())
		thread = null
	if Time.get_ticks_msec() < check_at:
		return
	check_at = Time.get_ticks_msec() + CHECK_MSEC
	var parts: Array = [city_id, source.epoch, source.parking_bays.size(), region.transit_revision, region.transit_stops.size(), region.transit_lines.size(), ways]
	for id in region.cities[city_id]["neighborhood_ids"]:
		parts.append(region.neighborhoods[id].building_geometry_revision)
		parts.append(region.neighborhoods[id].buildings.size())
	var key: int = hash(parts)
	if key == streets_key:
		return
	streets_key = key
	# What the worker needs of the districts, each made again only when its
	# streets or buildings changed: a building going up rebuilt every
	# district's on the main thread, 30-50 ms.
	var stalls: Dictionary = {}
	var door_points := PackedVector2Array()
	var cells: Dictionary = {}
	var kept: Dictionary = {}
	var waiting := false
	for id in region.cities[city_id]["neighborhood_ids"]:
		var neighborhood = region.neighborhoods[id]
		var input_key: int = hash([neighborhood.get_instance_id(), neighborhood.street_layout.get_instance_id() if neighborhood.street_layout != null else 0, neighborhood.building_geometry_revision, neighborhood.buildings.size(), origin_km])
		var input = district_inputs.get(id)
		if input == null or input.key != input_key:
			var district_stalls = _district_stalls(neighborhood)
			if district_stalls == null:
				waiting = true
				continue
			input = {"key": input_key, "stalls": district_stalls, "doors": _district_doors(neighborhood, origin_km), "cells": _district_cells(neighborhood)}
		kept[id] = input
		if not input.stalls.is_empty():
			stalls[id] = input.stalls
		door_points.append_array(input.doors)
		cells.merge(input.cells)
	if waiting:
		# A district's lots are still being laid out: once they are.
		district_inputs.merge(kept, true)
		streets_key = 0
		check_at = Time.get_ticks_msec() + 50
		return
	district_inputs = kept
	layouts += 1
	thread = Thread.new()
	thread.start(_lay_out.bind(source.parking_bays, _districts(region, city_id), cells, _stops(region, city_id), origin_km, ways, stalls, door_points, layouts * KEYS_PER_LAYOUT), Thread.PRIORITY_LOW)


## The stalls of a district's parking lots, and the places on its houses'
## driveways: {"home": [[centre km, direction]], "work": [...], "drive":
## [...], "entrances": [...]}, or {} if it has none; null while a worker
## lays its lots out.
static func _district_stalls(neighborhood):
	if neighborhood.street_layout == null:
		return {}
	var parking_lots = ParkingLots.ready_for(neighborhood)
	if parking_lots == null:
		return null
	var stalls: Dictionary = {"home": [], "work": [], "drive": [], "entrances": []}
	for parking in parking_lots:
		# Each stall with its lot's entrances, the ways in.
		for stall in parking.stalls:
			stalls["home" if parking.home else "work"].append(stall + [parking.entrances])
		stalls.entrances.append_array(parking.entrances)
	for drive in Driveways.for_neighborhood(neighborhood):
		# As a lot's stall: in by the drive's mouth, straight up it
		# (and backed straight out: the last `true`).
		var ways: Array = [drive.entrance]
		for spot in drive.spots:
			stalls.drive.append([spot[0], spot[1], drive.entrance.at, {0: [drive.entrance.at]}, ways, true])
		stalls.entrances.append(drive.entrance)
	if stalls.home.is_empty() and stalls.work.is_empty() and stalls.drive.is_empty():
		return {}
	return stalls


## The middle of each of a district's finished buildings (m from the
## origin): cars come out of them and go in (a house's garage, a block's
## car park below ground, a works' loading bay).
static func _district_doors(neighborhood, origin_km: Vector2) -> PackedVector2Array:
	var result := PackedVector2Array()
	for record in neighborhood.buildings:
		if record.state != "Complete":
			continue
		for footprint in record.footprints:
			var middle := Vector2.ZERO
			for point in footprint:
				middle += point / float(footprint.size())
			result.append((middle - origin_km) * 1000.0)
	return result


static func _districts(region, city_id: int) -> Array:
	var result: Array = []
	for id in region.cities[city_id]["neighborhood_ids"]:
		var neighborhood = region.neighborhoods[id]
		if neighborhood.street_layout != null:
			result.append([id, neighborhood.street_layout.polygon, neighborhood.street_layout.bounds.grow(0.02), neighborhood.position_km])
	return result


## The cells within reach of a finished building of a city's.
static func _buildings(region, city_id: int) -> Dictionary:
	var cells: Dictionary = {}
	for id in region.cities[city_id]["neighborhood_ids"]:
		cells.merge(_district_cells(region.neighborhoods[id]))
	return cells


## The cells within reach of a district's finished buildings.
static func _district_cells(neighborhood) -> Dictionary:
	var cells: Dictionary = {}
	for record in neighborhood.buildings:
		if record.state != "Complete":
			continue
		for footprint in record.footprints:
			for point in footprint:
				cells[Vector2i((point / BUILDING_CELL_KM).floor())] = true
	return cells


## The kerb bus and tram stops take over (StopSites.kerb_zone): zones as
## lots' entrances make, so no car parks there and no stall is painted.
static func _stops(region, city_id: int) -> Array:
	var result: Array = []
	for site in StopSites.for_city(region, city_id):
		var zone: Array = StopSites.kerb_zone(site)
		if not zone.is_empty():
			result.append(zone)
	return result


## Worker: every usable bay by neighborhood, as MultiMesh buffers, and each
## pool's places ready for pool_data and spots, its keys from `first_key`.
static func _lay_out(bays: Array, districts: Array, buildings: Dictionary, stops: Array, origin_km: Vector2, ways: Array, lot_stalls: Dictionary, door_points: PackedVector2Array, first_key: int) -> Dictionary:
	var cleared: Array = []
	var sweeps: Dictionary = {} # cell -> pieces
	for piece in TransitFleet.corners(ways, CORNER_MARGIN_M):
		var box := Rect2(piece[0], Vector2.ZERO)
		for point in piece:
			box = box.expand(point)
		box = box.grow(CAR_HALF.x)
		for x in range(floori(box.position.x / SWEEP_CELL_M), floori(box.end.x / SWEEP_CELL_M) + 1):
			for y in range(floori(box.position.y / SWEEP_CELL_M), floori(box.end.y / SWEEP_CELL_M) + 1):
				sweeps.get_or_add(Vector2i(x, y), []).append(piece)
	var by_district: Dictionary = {}
	var reach := Rect2()
	for district in districts:
		by_district[district[0]] = []
		reach = district[2] if not reach.has_area() else reach.merge(district[2])
	for bay in bays:
		var at := Vector2(bay.x, bay.y)
		if not reach.has_point(at):
			continue
		var here: Vector2 = (at - origin_km) * 1000.0
		var car: PackedVector2Array = _rectangle(here, Vector2(bay.z, bay.w), CAR_HALF)
		if sweeps.get(Vector2i((here / SWEEP_CELL_M).floor()), []).any(func(piece: PackedVector2Array) -> bool: return not Geometry2D.intersect_polygons(piece, car).is_empty()):
			cleared.append(bay)
			continue
		var cell := Vector2i((at / BUILDING_CELL_KM).floor())
		var built := false
		for dx in range(-1, 2):
			for dy in range(-1, 2):
				built = built or buildings.has(cell + Vector2i(dx, dy))
		if not built:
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
	# Nobody parks across a lot's entrance: no bays on its side of the
	# street, where it crosses the kerb. Zones: [at, out, half width, reach]
	# (km, unit, m, m), the bays' markings left out there too.
	var zones: Array = []
	var bay_cells: Dictionary = {} # cell (ZONE_CELL_KM) -> bays
	for id_bays in by_district:
		for bay in by_district[id_bays]:
			bay_cells.get_or_add(Vector2i((Vector2(bay.x, bay.y) / ZONE_CELL_KM).floor()), []).append(bay)
	for id in lot_stalls:
		for entrance in lot_stalls[id].entrances:
			var kerb := INF # the nearest bays out from it: its side's
			var cell := Vector2i((Vector2(entrance.at) / ZONE_CELL_KM).floor())
			for dx in range(-1, 2):
				for dy in range(-1, 2):
					for bay in bay_cells.get(cell + Vector2i(dx, dy), []):
						var away: Vector2 = (Vector2(bay.x, bay.y) - entrance.at) * 1000.0
						var out: float = away.dot(entrance.out)
						if out > -1.0 and out < float(entrance.get("reach", 0.0)) + ENTRANCE_CLEAR_M.y and absf(away.cross(entrance.out)) < ENTRANCE_CLEAR_M.x:
							kerb = minf(kerb, out)
			if kerb < INF:
				zones.append([entrance.at, entrance.out, float(entrance.get("clear", ENTRANCE_CLEAR_M.x)), kerb + 2.0])
	zones.append_array(stops)
	var zone_cells: Dictionary = {}
	for zone in zones:
		var cell := Vector2i((Vector2(zone[0]) / ZONE_CELL_KM).floor())
		for dx in range(-1, 2):
			for dy in range(-1, 2):
				zone_cells.get_or_add(cell + Vector2i(dx, dy), []).append(zone)
	for id in by_district:
		by_district[id] = by_district[id].filter(func(bay: Vector4) -> bool: return not in_zones(zone_cells.get(Vector2i((Vector2(bay.x, bay.y) / ZONE_CELL_KM).floor()), []), Vector2(bay.x, bay.y)))
	var result: Dictionary = {"cleared": cleared, "off_street": {}, "entrance_zones": zones}
	for id in by_district:
		var own: Array = by_district[id].map(func(bay: Vector4) -> Array: return [Vector2(bay.x, bay.y), Vector2(bay.z, bay.w)])
		if not own.is_empty():
			result[id] = _cars(own, origin_km, TrafficLayer.ROAD_HEIGHT, 0.5)
	for id in lot_stalls:
		var pools: Dictionary = {}
		for kind in ["home", "work", "drive"]:
			if not lot_stalls[id][kind].is_empty():
				pools[kind] = _cars(lot_stalls[id][kind], origin_km, LOT_HEIGHT, 0.25)
		result.off_street[id] = pools
	_index_places(result, door_points, first_key)
	return result


## Worker: each pool of a layout its key and places, and every place and door
## by cell (spots), so that showing a layout takes no more than making its
## nodes: on the main thread, 30-60 ms a layout.
static func _index_places(result: Dictionary, door_points: PackedVector2Array, first_key: int) -> void:
	var cells: Dictionary = {}
	for index in range(door_points.size()):
		cells.get_or_add(_cell(door_points[index]), []).append([-1, index])
	var key: int = first_key
	var pools: Array = []
	for id in result:
		if not id is int:
			continue
		pools.append([result[id], BAY])
	for id in result.off_street:
		for kind in result.off_street[id]:
			pools.append([result.off_street[id][kind], STALL])
	for pool in pools:
		var cars: Dictionary = pool[0]
		var data: Dictionary = {"key": key, "kind": pool[1], "at": PackedVector2Array(), "dir": PackedVector2Array(), "transforms": [], "colors": PackedColorArray(), "slot": PackedInt32Array(), "bay": PackedInt32Array(), "want": 0, "pending": 0, "reserved": {}, "seen": false, "fresh": true, "routes": cars.get("routes", []), "dead": {}}
		var values: PackedFloat32Array = cars.buffer
		var count: int = int(cars.count)
		data.at.resize(count)
		data.dir.resize(count)
		data.transforms.resize(count)
		data.colors.resize(count)
		data.slot.resize(count)
		data.bay.resize(count)
		for index in range(count):
			var o: int = index * 16
			var at := Vector2(values[o + 3], values[o + 11])
			data.at[index] = at
			data.dir[index] = Vector2(values[o], values[o + 8]).normalized()
			data.transforms[index] = Transform3D(Basis(Vector3(values[o], values[o + 4], values[o + 8]), Vector3(values[o + 1], values[o + 5], values[o + 9]), Vector3(values[o + 2], values[o + 6], values[o + 10])), Vector3(values[o + 3], values[o + 7], values[o + 11]))
			data.colors[index] = Color(values[o + 12], values[o + 13], values[o + 14], values[o + 15])
			data.slot[index] = index
			data.bay[index] = index
			cells.get_or_add(_cell(at), []).append([key, index])
		cars["places"] = data
		key += 1
	result["spots"] = cells
	result["doors"] = door_points


## A car for each place ([centre km, direction]) as MultiMesh buffers, in an
## order of their own (new streets and lots leave it alone): showing the
## first so many parks that many.
static func _cars(places: Array, origin_km: Vector2, height: float, slack_m: float) -> Dictionary:
	var rng := RandomNumberGenerator.new()
	var own: Array = places.map(func(place: Array) -> Array: return [_scramble(roundi(place[0].x * 1000.0), roundi(place[0].y * 1000.0)), place])
	own.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	var buffer := PackedFloat32Array()
	buffer.resize(own.size() * 16)
	var bounds := AABB()
	var routes: Array = [] # stalls: their ways in (ParkingLots._stalls), m
	var to_m := func(point: Vector2) -> Vector2: return (point - origin_km) * 1000.0
	var lots_in: Dictionary = {} # a lot's entrances, once in m
	for index in range(own.size()):
		var place: Array = own[index][1]
		rng.seed = own[index][0]
		# In a lot's stall nose in, away from the aisle.
		var along: Vector2 = (Vector2(place[1]) * (-1.0 if place.size() > 2 else 1.0)).rotated(rng.randf_range(-0.04, 0.04))
		var at: Vector2 = (Vector2(place[0]) - origin_km) * 1000.0 + along * rng.randf_range(-slack_m, slack_m)
		var color: Color = TrafficLayer.COLORS[rng.randi() % TrafficLayer.COLORS.size()]
		var spot := Vector3(at.x, 0.0, at.y)
		bounds = AABB(spot, Vector3.ZERO) if index == 0 else bounds.expand(spot)
		var values: Array = [along.x, 0.0, -along.y, at.x, 0.0, 1.0, 0.0, height, along.y, 0.0, along.x, at.y, color.r, color.g, color.b, 1.0]
		for value in range(16):
			buffer[index * 16 + value] = values[value]
		if place.size() > 2:
			# [aisle point, {entrance: way in, m}, entrances [{at, out}], m]
			var ways: Array = place[4]
			if not lots_in.has(ways):
				lots_in[ways] = ways.map(func(entrance: Dictionary) -> Dictionary: return {"at": to_m.call(entrance.at), "out": entrance.out})
			var paths: Dictionary = {}
			for entrance in place[3]:
				paths[entrance] = PackedVector2Array(place[3][entrance].map(to_m))
			routes.append([to_m.call(place[2]), paths, lots_in[ways]] + ([true] if place.size() > 5 else []))
	return {"count": own.size(), "buffer": buffer, "bounds": bounds.grow(4.0), "routes": routes}


static func _rectangle(at: Vector2, along: Vector2, half: Vector2) -> PackedVector2Array:
	var a: Vector2 = along * half.x
	var b: Vector2 = Vector2(-along.y, along.x) * half.y
	return PackedVector2Array([at - a - b, at + a - b, at + a + b, at - a + b])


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
	for pools in off_street.values():
		for pool in pools.values():
			pool.queue_free()
	off_street.clear()
	pool_data.clear()
	spots = laid_out.spots
	laid_out.erase("spots")
	doors = laid_out.doors
	laid_out.erase("doors")
	var mesh: ArrayMesh = TrafficLayer.car_mesh()
	no_parking = laid_out.cleared
	laid_out.erase("cleared")
	entrance_zones = laid_out.get("entrance_zones", [])
	laid_out.erase("entrance_zones")
	var lot_pools: Dictionary = laid_out.get("off_street", {})
	laid_out.erase("off_street")
	for id in laid_out:
		lots[id] = _instance(laid_out[id], mesh)
	for id in lot_pools:
		off_street[id] = {}
		for kind in lot_pools[id]:
			off_street[id][kind] = _instance(lot_pools[id][kind], mesh)


func _instance(cars: Dictionary, mesh: ArrayMesh) -> MultiMeshInstance3D:
	var lot := MultiMeshInstance3D.new()
	lot.multimesh = MultiMesh.new()
	lot.multimesh.transform_format = MultiMesh.TRANSFORM_3D
	lot.multimesh.use_colors = true
	lot.multimesh.mesh = mesh
	lot.multimesh.instance_count = cars.count
	lot.multimesh.buffer = cars.buffer
	lot.multimesh.visible_instance_count = 0
	lot.custom_aabb = cars.bounds
	add_child(lot)
	var data: Dictionary = cars.places
	data["node"] = lot
	lot.set_meta("pool_key", data.key)
	pool_data[data.key] = data
	return lot


static func _cell(at: Vector2) -> Vector2i:
	return Vector2i((at / SPOT_CELL_M).floor())


## A place by `track` between `from_s` and `to_s` (m along it), to its right:
## a parked car (or a door) to start a trip from, or with `free` a free
## place (or a door) to end one in. {kind, at (m), dir (along the car,
## either way; zero for a door), s, lateral (m), key, bay}, or {} if none.
func find_near(track, from_s: float, to_s: float, free: bool, rng: RandomNumberGenerator) -> Dictionary:
	if to_s <= from_s or spots.is_empty():
		return {}
	var cells: Dictionary = {}
	var s: float = from_s
	while true:
		var cell: Vector2i = _cell(Spots.point(track, minf(s, to_s)))
		for dx in range(-2, 3):
			for dy in range(-2, 3):
				cells[cell + Vector2i(dx, dy)] = true
		if s >= to_s:
			break
		s += SPOT_CELL_M
	var found: Array = []
	for cell in cells:
		for entry in spots.get(cell, []):
			var kind: int = DOOR
			var at: Vector2
			var dir := Vector2.ZERO
			if entry[0] < 0:
				at = doors[entry[1]]
			else:
				var data = pool_data.get(entry[0])
				if data == null or not is_instance_valid(data.node):
					continue
				var shown: bool = data.slot[entry[1]] < data.node.multimesh.visible_instance_count
				if shown == free or data.reserved.has(entry[1]):
					continue
				kind = data.kind
				at = data.at[entry[1]]
				dir = data.dir[entry[1]]
			var hit: Vector3 = Spots.project(track, at)
			if hit.x < from_s or hit.x > to_s or hit.y < 0.5 or hit.y > REACH_M[kind]:
				continue
			var spot: Dictionary = {"kind": kind, "at": at, "dir": dir, "s": hit.x, "lateral": hit.y, "key": entry[0], "bay": entry[1]}
			if kind == STALL:
				# Into a lot by its way in nearest the lane.
				var data = pool_data[entry[0]]
				if data.routes.size() <= entry[1]:
					continue
				spot["route"] = data.routes[entry[1]]
				var mouth: Vector3 = mouth_on(track, spot.route)
				if mouth.x < from_s or mouth.x > to_s or mouth.y > MOUTH_REACH_M:
					continue
				if is_drive(spot.route) and mouth.x > track.length - DRIVE_JUNCTION_M:
					continue # cars slowing for it, or backing out, would hold up the junction's queue
				spot["mouth"] = int(mouth.z)
				spot.s = mouth.x
			found.append(spot)
	if found.is_empty():
		return {}
	# Cars in bays and lots first: those are seen to go.
	var seen: Array = found.filter(func(spot: Dictionary) -> bool: return spot.kind != DOOR)
	if not seen.is_empty() and rng.randf() < 0.7:
		found = seen
	return found[rng.randi() % found.size()]


## The way into a lot (a stall's route) for a car on `track`: Vector3(s
## along the track by the entrance, how far the entrance is off it, which
## entrance), the nearest to its right; z -1 if none.
static func mouth_on(track, route: Array) -> Vector3:
	var best := Vector3(-1.0, INF, -1.0)
	var entrances: Array = route[2]
	for index in route[1]:
		var hit: Vector3 = Spots.project(track, entrances[index].at)
		if hit.y > 0.0 and hit.z < best.y:
			best = Vector3(hit.x, hit.z, index)
	return best


## The path (m) from a lot's entrance `mouth` (mouth_on) to a stall's centre:
## along the lot's roads, down its aisle, into the stall.
static func path_in(route: Array, mouth: int, centre: Vector2) -> PackedVector2Array:
	var path := PackedVector2Array(route[1][mouth])
	path.append(centre)
	return path


## Empty a place a car drives off from; the car's colour.
func take(spot: Dictionary) -> Color:
	var data = pool_data.get(spot.get("key", -1))
	if data == null or not is_instance_valid(data.node):
		return Color.TRANSPARENT
	var shown: int = data.node.multimesh.visible_instance_count
	if data.slot[spot.bay] >= shown:
		return Color.TRANSPARENT
	_swap(data, spot.bay, data.bay[shown - 1])
	data.node.multimesh.visible_instance_count = shown - 1
	return data.colors[spot.bay]


## Park a car (of `color`) in a place; false if it was taken meanwhile.
func put(spot: Dictionary, color: Color = Color.TRANSPARENT) -> bool:
	if int(spot.get("key", -1)) < 0:
		return true
	release(spot)
	var data = pool_data.get(spot.key)
	if data == null or not is_instance_valid(data.node):
		return false
	var shown: int = data.node.multimesh.visible_instance_count
	if data.slot[spot.bay] < shown or shown >= data.node.multimesh.instance_count:
		return false
	if color.a > 0.0:
		data.colors[spot.bay] = color
	_swap(data, spot.bay, data.bay[shown])
	if color.a > 0.0:
		data.node.multimesh.set_instance_color(shown, color)
	data.node.multimesh.visible_instance_count = shown + 1
	return true


## A pool in sight that wants a car more or less, the furthest off most often:
## {"arrive": a free place, now reserved, for a car to park in} or {"leave":
## a parked car to drive off}; {} if every pool in sight has its count.
func need(rng: RandomNumberGenerator) -> Dictionary:
	# Pools in sight by how far off they are (by its square root: the
	# small ones get their turn too).
	var best = null
	var total := 0.0
	for data in pool_data.values():
		if not data.seen or not is_instance_valid(data.node):
			continue
		var gap: int = data.want - data.node.multimesh.visible_instance_count - data.pending
		if gap == 0:
			continue
		var weight: float = sqrt(absf(gap))
		total += weight
		if rng.randf() * total < weight:
			best = data
	if best == null:
		return {}
	var multimesh: MultiMesh = best.node.multimesh
	var shown: int = multimesh.visible_instance_count
	var key: int = best.key
	if best.want > shown + best.pending:
		# A free bay, not yet kept for anyone, that a car can reach.
		for _try in range(8):
			var slot: int = rng.randi_range(shown, multimesh.instance_count - 1)
			var bay: int = best.bay[slot]
			if not best.reserved.has(bay) and _reachable(best, bay):
				best.reserved[bay] = true
				best.pending += 1
				return {"arrive": _spot(best, key, bay)}
		return {}
	if shown > best.want:
		for _try in range(8):
			var bay: int = best.bay[rng.randi_range(0, shown - 1)]
			if _reachable(best, bay):
				return {"leave": _spot(best, key, bay)}
	return {}


## Whether a car can drive to a bay: a stall a lot's entrance leads to, not
## one found out of reach (`unreachable`).
static func _reachable(data: Dictionary, bay: int) -> bool:
	if data.dead.has(bay):
		return false
	if data.routes.size() > bay:
		return not data.routes[bay][1].is_empty()
	return true


## A place no car could get to from the streets: left alone while seen (it
## takes the simulation's count out of sight).
func unreachable(spot: Dictionary) -> void:
	release(spot)
	var data = pool_data.get(spot.get("key", -1))
	if data != null:
		data.dead[spot.bay] = true


func _spot(data: Dictionary, key: int, bay: int) -> Dictionary:
	var spot: Dictionary = {"kind": data.kind, "at": data.at[bay], "dir": data.dir[bay], "key": key, "bay": bay, "reserved": true}
	if data.routes.size() > bay:
		spot["route"] = data.routes[bay]
	return spot


## Give up a place kept for a car that will not come.
func release(spot) -> void:
	if spot == null or not spot.get("reserved", false):
		return
	spot.reserved = false
	var data = pool_data.get(spot.key)
	if data != null and data.reserved.has(spot.bay):
		data.reserved.erase(spot.bay)
		data.pending -= 1


## Every place kept for a car given up (the moving cars were cleared).
func release_all() -> void:
	for data in pool_data.values():
		data.reserved.clear()
		data.pending = 0


## Two bays change places in the MultiMesh's order.
static func _swap(data: Dictionary, a: int, b: int) -> void:
	if a == b:
		return
	var slot_a: int = data.slot[a]
	var slot_b: int = data.slot[b]
	data.slot[a] = slot_b
	data.slot[b] = slot_a
	data.bay[slot_a] = b
	data.bay[slot_b] = a
	var multimesh: MultiMesh = data.node.multimesh
	multimesh.set_instance_transform(slot_b, data.transforms[a])
	multimesh.set_instance_color(slot_b, data.colors[a])
	multimesh.set_instance_transform(slot_a, data.transforms[b])
	multimesh.set_instance_color(slot_a, data.colors[b])




## Park as many cars as each neighborhood has at this time of day.
func update(region, state, camera_distance: float) -> void:
	if state == null or lots.is_empty() and off_street.is_empty() or state.hourly_demand.size() < 24:
		return
	var key: int = hash([state.get_instance_id(), state.day_key, state.hourly_demand[0].size(), lots.keys(), off_street.keys()])
	if key != moved_key:
		moved_key = key
		moved = {}
		pair_net = {}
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
	var shadows: int = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if camera_distance < SHADOWS_WITHIN_M else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	planes = view_camera.get_frustum() if view_camera != null and is_instance_valid(view_camera) else []
	for id in moved:
		var series: Dictionary = moved[id]
		var own: float = region.neighborhoods[id].population * CARS_PER_PERSON
		var share: float = clampf(hour - whole, 0.0, 1.0)
		var residents: float = maxf(0.0, own - lerpf(series.away[whole], series.away[whole + 1], share))
		var visitors: float = maxf(0.0, lerpf(series["in"][whole], series["in"][whole + 1], share))
		parked[id] = residents + visitors
		# Lots first: workers and shoppers in shops' and offices' lots,
		# residents behind their flats (their cars, not the kerb's share).
		var pools: Dictionary = off_street.get(id, {})
		var in_lots := 0
		if pools.has("work"):
			in_lots = _park(pools.work, roundi(visitors * LOT_SHARE), shadows)
		if pools.has("home"):
			_park(pools.home, roundi(pools.home.multimesh.instance_count * HOME_LOT_FILL * residents / maxf(own, 1.0)), shadows)
		if pools.has("drive"):
			_park(pools.drive, roundi(pools.drive.multimesh.instance_count * DRIVE_FILL * residents / maxf(own, 1.0)), shadows)
		kerb[id] = residents * KERB_SHARE + visitors - in_lots
		if lots.has(id):
			_park(lots[id], roundi(kerb[id]), shadows)


## The simulation's count for a pool, `cars`: shown at once out of the
## camera's sight (and with no traffic to bring them), in sight by traffic
## (`need`). Returns how many find room.
func _park(pool: MultiMeshInstance3D, cars: int, shadows: int) -> int:
	var data = pool_data.get(pool.get_meta("pool_key", -1))
	var shown: int = clampi(cars, 0, pool.multimesh.instance_count)
	var seen: bool = data != null and traffic_on and not planes.is_empty() and Spots.sees_box(view_camera, pool.custom_aabb, planes)
	if data != null:
		data.want = shown
		data.seen = seen and not data.fresh
		data.fresh = false
	if not (data != null and data.seen) and pool.multimesh.visible_instance_count != shown:
		pool.multimesh.visible_instance_count = shown
	if pool.cast_shadow != shadows:
		pool.cast_shadow = shadows
	return shown


## Cars arriving less cars leaving, added up from midnight.
func _add_hour(demand: Array, hour: int) -> void:
	for id in _districts_shown():
		if not moved.has(id):
			moved[id] = {"in": PackedFloat32Array([0.0]), "away": PackedFloat32Array([0.0])}
			pair_net[id] = PackedFloat32Array()
			pair_net[id].resize(demand.size())
		var nets: PackedFloat32Array = pair_net[id]
		if nets.size() < demand.size():
			nets.resize(demand.size())
		var arrived := 0.0
		var away := 0.0
		for other in range(demand.size()):
			if other == id or id >= demand.size():
				continue
			nets[other] += float(demand[other][id]) - float(demand[id][other])
			arrived += maxf(0.0, nets[other])
			away += maxf(0.0, -nets[other])
		pair_net[id] = nets
		# Packed arrays are copied out of a dictionary: put them back.
		var arrivals: PackedFloat32Array = moved[id]["in"]
		var aways: PackedFloat32Array = moved[id]["away"]
		arrivals.append(arrived)
		aways.append(away)
		moved[id] = {"in": arrivals, "away": aways}


## Districts with kerbside bays or parking lots.
func _districts_shown() -> Array:
	var ids: Array = lots.keys()
	for id in off_street:
		if not lots.has(id):
			ids.append(id)
	return ids


## Cars shown at the kerb.
func shown_total() -> int:
	var result := 0
	for lot in lots.values():
		result += lot.multimesh.visible_instance_count
	return result


## Whether a route (a stall's) is a house's drive: backed straight out
## onto the street.
static func is_drive(route: Array) -> bool:
	return route.size() > 3


## Whether a point (km) is where a lot's entrance crosses the kerb.
static func in_zones(zones: Array, point: Vector2) -> bool:
	for zone in zones:
		var away: Vector2 = (point - zone[0]) * 1000.0
		var out: float = away.dot(zone[1])
		if out > -1.0 and out < zone[3] and absf(away.cross(zone[1])) < zone[2]:
			return true
	return false
