extends Node3D
## Cyclists in the City view, as many as the simulation has riding at this hour
## (FootTraffic): a child of the TrafficLayer. They keep to the right edge of
## the outer lane, where cars pass them, and take junctions by the cars' rules
## (TrafficLayer._may_enter), which look out for them in turn (`blocks`).

const PeopleLayer = preload("res://scripts/ui/people_layer.gd")
const Lanes = preload("res://scripts/simulation/traffic_lanes.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")

const MAX_BIKES := 600
const SPEED := Vector2(3.6, 5.2) # m/s
const STAY := Vector2(150.0, 600.0)
const SPACING_M := 2.6
const ACCELERATION := 1.2
const BRAKING := 2.2
const EDGE_M := 1.55 # right of the lane's middle, clear of cars in it and at the kerb
const EDGE_AT_KERB_M := 1.2 # where the lane runs along the kerb
const FRONT_M := 0.9
const HEIGHT := 0.165
const PEDALS := 2.2 # radians a metre

var layer # TrafficLayer: cyclists take car ids for its rules
var target := 0.0
var starts: Array = [] # [way, weight summed up]
var riders: Array = [] # {id, track, speed, stay, size, tint, phase, heading, at}
var recount := 0.0
var rng := RandomNumberGenerator.new()
var mesh := MultiMeshInstance3D.new()


func _init() -> void:
	name = "Bikes"
	mesh.multimesh = MultiMesh.new()
	mesh.multimesh.transform_format = MultiMesh.TRANSFORM_3D
	mesh.multimesh.use_custom_data = true
	mesh.multimesh.mesh = bike_mesh()
	mesh.custom_aabb = AABB(Vector3(-50000, -10, -50000), Vector3(100000, 100, 100000))
	add_child(mesh)


func set_ways(footways) -> void:
	starts = []
	if footways == null:
		return
	var total := 0.0
	for walk in footways.walks:
		if walk.weight > 0.0 and walk.length > 25.0 and (walk.way < 0 or layer.lanes == null or layer.lanes.way_no_cars[walk.way] == 0):
			total += walk.weight
			starts.append([walk.way, total])


func clear() -> void:
	for rider in riders:
		rider.track.bikes.erase(rider.id)
		layer.free_id(rider.id)
	riders.clear()


func step(delta: float) -> void:
	recount -= delta
	if recount <= 0.0:
		recount = 1.0
		var wanted: int = roundi(minf(target, MAX_BIKES))
		for _rider in range(wanted - riders.size() if riders.size() < wanted * 0.5 else mini(1, wanted - riders.size())):
			_add()
		if riders.size() > wanted * 1.15 + 1.0:
			riders[rng.randi() % riders.size()].stay = 0.0
	var kept: Array = []
	for rider in riders:
		if _ride(rider, delta):
			kept.append(rider)
	riders = kept


func _ride(rider: Dictionary, delta: float) -> bool:
	var lanes = layer.lanes
	var id: int = rider.id
	var track = rider.track
	var on_curve: bool = track.target != null
	rider.stay -= delta
	var leaving: bool = rider.stay <= 0.0 and not on_curve
	rider.size = clampf(rider.size + (-delta if leaving else delta) / 0.6, 0.0, 1.0)
	if leaving and rider.size <= 0.0:
		track.bikes.erase(id)
		layer.free_id(id)
		return false
	var s: float = layer.car_s[id]
	var speed: float = layer.car_speed[id]
	var ahead := INF
	var place: int = track.bikes.find(id)
	if place > 0:
		ahead = layer.car_s[track.bikes[place - 1]] - SPACING_M
	if not on_curve and place <= 0:
		if layer.car_decided[id] == 0:
			layer.car_next[id] = _choose(track)
			layer.car_decided[id] = 1
		var curve = layer.car_next[id]
		if curve == null: # only a highway from here
			rider.stay = minf(rider.stay, 0.0)
			ahead = minf(ahead, track.length)
		elif layer.car_go[id] == 0:
			var stop: float = track.length - lanes.way_stop[track.way] + layer.CAR_FRONT - FRONT_M
			if stop - s < speed * speed / (2.0 * BRAKING) + speed * 0.5 + 1.0:
				if not _hemmed_in(track, curve) and layer._may_enter(id, track, curve, stop - s) == layer.GO:
					layer.car_go[id] = 1
				else:
					ahead = minf(ahead, maxf(s, stop))
					if speed < 0.5:
						layer.car_wait[id] += delta
						if layer.car_halted[id] < 0.0 and stop - s < 1.0:
							layer.car_halted[id] = layer.now
						if fmod(layer.car_wait[id], 20.0) < delta:
							layer.car_decided[id] = 0 # another way out
	elif on_curve and not track.target.bikes.is_empty():
		ahead = minf(ahead, track.length + layer.car_s[track.target.bikes[-1]] - SPACING_M)
	var held = track if not on_curve else track.target
	if held.zone_owner >= 0 and layer.fleet.zone_of(held) != null and not layer.fleet.ahead_of_owner(held, s - (track.length if on_curve else 0.0)):
		var from: float = held.zone.x - 1.6 + (track.length if on_curve else 0.0)
		if s < from + 1.0:
			ahead = minf(ahead, from)
	var wanted: float = rider.speed
	if ahead < INF:
		wanted = minf(wanted, sqrt(2.0 * BRAKING * 0.7 * maxf(0.0, ahead - s)))
	speed = minf(wanted, speed + ACCELERATION * delta) if wanted > speed else maxf(wanted, speed - BRAKING * 2.0 * delta)
	var before: float = s
	s += speed * delta
	if s > ahead:
		s = maxf(before, ahead)
		speed = 0.0
	rider.phase += (s - before) * PEDALS
	layer.car_s[id] = s
	layer.car_speed[id] = speed
	if s >= track.length and (on_curve or layer.car_go[id] == 1):
		var on = track.target if on_curve else layer.car_next[id]
		track.bikes.erase(id)
		on.bikes.append(id)
		rider.track = on
		layer.car_s[id] = s - track.length
		layer.car_go[id] = 0
		layer.car_wait[id] = 0.0
		layer.car_halted[id] = -1.0
		if on_curve:
			layer.car_decided[id] = 0
			layer.car_next[id] = null
	return true


## A way on, as the cars go, but no highways; null if there is none.
func _choose(track):
	var lanes = layer.lanes
	var node: int = lanes.way_to[track.way]
	var way: int = layer._pick_way(node, lanes.node_in[node].find(track.way)) if layer.node_turns[node] != null else -1
	if way < 0 or lanes.way_class[way] == Roads.HIGHWAY or way == track.way ^ 1:
		var options: Array = lanes.node_out[node].filter(func(other: int) -> bool: return lanes.way_class[other] != Roads.HIGHWAY and other != track.way ^ 1)
		if options.is_empty():
			options = lanes.node_out[node].filter(func(other: int) -> bool: return lanes.way_class[other] != Roads.HIGHWAY)
		if options.is_empty():
			return null
		way = options[rng.randi() % options.size()]
	return lanes.curve(track, lanes.way_tracks[way][-1])


## A car from their own street about to cross their path, or on it.
func _hemmed_in(track, next) -> bool:
	for other in layer.lanes.way_tracks[track.way]:
		for id in other.cars.slice(0, 1):
			if layer.car_go[id] == 1 and layer.car_next[id] != null and _swerves(layer.car_next[id], next):
				return true
	for curve in layer.lanes.node_curves[layer.lanes.way_to[track.way]]:
		if curve.source.way == track.way and (not curve.cars.is_empty() or layer.fleet.tail_on(curve) > 0.0) and _swerves(curve, next):
			return true
	return false


## Whether a car beside a cyclist cuts across: one turns further right than the
## other is going.
static func _swerves(car, bike) -> bool:
	return car.bend > bike.bend + 0.3


## Whether cyclists are in the way of a car (or cyclist) `id` that wants to
## take `next`, or have the right of way and are nearly there.
func blocks(id: int, track, next, rank: int) -> bool:
	var lanes = layer.lanes
	var node: int = lanes.way_to[track.way]
	for curve in lanes.node_curves[node]:
		if curve.bikes.is_empty() or curve == next or (curve.bikes.size() == 1 and curve.bikes[0] == id):
			continue
		if curve.source.way == track.way:
			if _swerves(next, curve) or _swerves(curve, next) and curve.source != track:
				return true
		elif lanes.conflict(curve, next):
			return true
	for way in lanes.node_in[node]:
		var other_rank := -2
		for other in lanes.way_tracks[way]:
			for bike in other.bikes:
				if bike == id:
					continue
				var path = layer.car_next[bike]
				if layer.car_go[bike] == 1 and path != null:
					if _swerves(next, path) if way == track.way else lanes.conflict(path, next):
						return true
				var away: float = other.length - lanes.way_stop[way] - layer.car_s[bike]
				if away > 18.0 or layer.car_speed[bike] < 0.5:
					continue
				if way == track.way:
					# Turning right across one riding up alongside.
					if next.bend > 0.6 and away < 12.0 and layer.car_s[bike] < layer.car_s[id] + 3.0 and (path == null or _swerves(next, path)):
						return true
					continue
				if other_rank == -2:
					other_rank = layer._rank(way)
				if other_rank > rank and (path == null or lanes.conflict(path, next)):
					return true
				if other_rank == rank and rank > 0 and next.bend < -0.6 and (path == null or (path.bend > -0.6 and lanes.conflict(path, next))):
					return true
	return false


func _add() -> void:
	if starts.is_empty() or layer.lanes == null:
		return
	var pick: float = rng.randf() * starts[-1][1]
	var at: int = starts.bsearch_custom(pick, func(entry, value) -> bool: return entry is Array and entry[1] < value)
	var way: int = starts[mini(at, starts.size() - 1)][0]
	var track = layer.lanes.way_tracks[way][-1]
	var s: float = rng.randf() * maxf(1.0, track.length - 15.0)
	if layer.zoned(track, s):
		return
	var place := 0
	while place < track.bikes.size() and layer.car_s[track.bikes[place]] > s:
		place += 1
	if place > 0 and layer.car_s[track.bikes[place - 1]] - s < SPACING_M or place < track.bikes.size() and s - layer.car_s[track.bikes[place]] < SPACING_M:
		return
	var id: int = layer.take_id()
	layer.car_s[id] = s
	layer.car_tail[id] = 1.0
	track.bikes.insert(place, id)
	riders.append({"id": id, "track": track, "speed": rng.randf_range(SPEED.x, SPEED.y), "stay": rng.randf_range(STAY.x, STAY.y), "size": 0.0, "tint": PeopleLayer.CLOTHES[rng.randi() % PeopleLayer.CLOTHES.size()], "phase": rng.randf() * TAU, "at": Vector2.INF, "heading": Vector2.RIGHT, "side": rng.randf_range(-0.1, 0.1)})


func draw(delta: float) -> void:
	var sheet: MultiMesh = mesh.multimesh
	if sheet.instance_count < riders.size():
		sheet.instance_count = maxi(64, nearest_po2(riders.size()))
	var ease: float = 1.0 - exp(-delta * 9.0)
	for index in range(riders.size()):
		var rider: Dictionary = riders[index]
		var track = rider.track
		var station: float = clampf(layer.car_s[rider.id], 0.0, track.length)
		var at: Vector2 = preload("res://scripts/ui/footways.gd")._at(track.points, station)
		var along: Vector2 = preload("res://scripts/ui/footways.gd")._at(track.points, minf(station + 0.5, track.length)) - preload("res://scripts/ui/footways.gd")._at(track.points, maxf(0.0, station - 0.5))
		along = along.normalized()
		var edge: float = lerpf(_edge(track.source), _edge(track.target), station / track.length) if track.target != null else _edge(track)
		at += Vector2(-along.y, along.x) * (edge + rider.side)
		if rider.at != Vector2.INF and rider.at.distance_squared_to(at) < 64.0:
			at = rider.at.lerp(at, maxf(ease, 0.2) if delta > 0.0 else 0.0)
			along = rider.heading.lerp(along, ease).normalized()
		rider.at = at
		rider.heading = along
		along *= maxf(0.01, rider.size)
		sheet.set_instance_transform(index, Transform3D(Basis(Vector3(along.x, 0.0, along.y), Vector3(0.0, maxf(0.01, rider.size), 0.0), Vector3(-along.y, 0.0, along.x)), Vector3(at.x, HEIGHT, at.y)))
		sheet.set_instance_custom_data(index, Color(rider.tint.r, rider.tint.g, rider.tint.b, rider.phase))
	sheet.visible_instance_count = riders.size()


## Right of the outer car lane's middle: in the street's bike lane where it
## has one (StreetCrossSection), else at the lane's edge.
func _edge(track) -> float:
	var lanes = layer.lanes
	var section: String = lanes.way_section[track.way]
	var side: int = track.way & 1 # the way's own side of the street (TrafficLanes)
	var bike: float = Section.strip_middle(section, Section.BIKE, 1, side)
	if bike >= 0.0:
		return bike - lanes.way_tracks[track.way][-1].offset
	return EDGE_M if Section.parking(section, 1, side) > 0.0 else EDGE_AT_KERB_M


## A bicycle along +x and its rider, whose legs go round.
static func bike_mesh() -> ArrayMesh:
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	var rubber := Color(0.13, 0.13, 0.14)
	var frame := Color(0.75, 0.77, 0.8)
	for x in [-0.52, 0.52]:
		for part in range(10): # a tyre in ten short pieces
			var a: float = TAU * part / 10.0
			var b: float = TAU * (part + 1) / 10.0
			for index in [[a, 0.34], [b, 0.34], [b, 0.27], [a, 0.34], [b, 0.27], [a, 0.27]]:
				tool.set_normal(Vector3.BACK)
				tool.set_color(rubber)
				tool.set_uv(Vector2.ZERO)
				tool.add_vertex(Vector3(x + cos(index[0]) * index[1], 0.34 + sin(index[0]) * index[1], 0.0))
			for index in [[a, -0.03], [b, -0.03], [b, 0.03], [a, -0.03], [b, 0.03], [a, 0.03]]:
				tool.set_normal(Vector3(cos(a), sin(a), 0.0))
				tool.set_color(rubber)
				tool.set_uv(Vector2.ZERO)
				tool.add_vertex(Vector3(x + cos(index[0]) * 0.34, 0.34 + sin(index[0]) * 0.34, index[1]))
	PeopleLayer.box(tool, Vector3(-0.5, 0.34, -0.025), Vector3(0.0, 0.4, 0.025), frame, 0.0, 0.0)
	PeopleLayer.box(tool, Vector3(-0.2, 0.74, -0.025), Vector3(0.42, 0.8, 0.025), frame, 0.0, 0.0)
	PeopleLayer.box(tool, Vector3(-0.22, 0.36, -0.025), Vector3(-0.15, 0.9, 0.025), frame, 0.0, 0.0)
	PeopleLayer.box(tool, Vector3(0.42, 0.34, -0.025), Vector3(0.5, 1.0, 0.025), frame, 0.0, 0.0)
	PeopleLayer.box(tool, Vector3(0.36, 0.98, -0.27), Vector3(0.42, 1.03, 0.27), rubber, 0.0, 0.0)
	for side in [-1.0, 1.0]:
		PeopleLayer.box(tool, Vector3(-0.1, 0.22, side * 0.11 - 0.06), Vector3(0.08, 0.95, side * 0.11 + 0.06), Color(0.2, 0.22, 0.27), 0.0, side)
		PeopleLayer.box(tool, Vector3(0.0, 1.1, side * 0.23 - 0.045), Vector3(0.42, 1.2, side * 0.23 + 0.045), Color.WHITE, 1.0, 0.0)
	PeopleLayer.box(tool, Vector3(-0.22, 0.9, -0.18), Vector3(0.1, 1.48, 0.18), Color.WHITE, 1.0, 0.0)
	PeopleLayer.box(tool, Vector3(0.0, 1.5, -0.1), Vector3(0.22, 1.74, 0.1), Color(0.82, 0.64, 0.52), 0.0, 0.0)
	PeopleLayer.box(tool, Vector3(-0.04, 1.68, -0.13), Vector3(0.24, 1.82, 0.13), Color(0.9, 0.9, 0.88), 0.0, 0.0)
	tool.set_material(PeopleLayer.material(0.95, 0.0))
	return tool.commit()
