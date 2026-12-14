extends Node3D
## People walking in the City view, as many as the simulation has out at this
## hour (FootTraffic): a child of the TrafficLayer, on its clock, as they cross
## by its signs and lights.
##
## Like the cars they have no trips: they step out of a door, wander along the
## sidewalks (Footways), mostly straight on, and go in again; each district
## keeps the number it should have. They cross with the light, or once no car is
## coming; where cars do not have to stop for them they wait for a gap, and
## after a while cars let them over. Cars never drive at anyone on a crosswalk
## (`blocks`).

const Footways = preload("res://scripts/ui/footways.gd")
const Lanes = preload("res://scripts/simulation/traffic_lanes.gd")

const SHOW_WITHIN_M := 900.0 # camera distance; people are specks beyond
const MAX_PEOPLE := 3000
const SPEED := Vector2(1.15, 1.6) # m/s
const STAY := Vector2(90.0, 420.0) # seconds out in the street
const CROSSING_PACE := 1.75 # m/s, at least, over the road
const LONG_WAIT_SECONDS := 45.0 # then they go another way
const FADE_SECONDS := 0.6
const PATIENCE_SECONDS := 5.0 # then they step up and cars give way
const CROSS_PAUSE_SECONDS := 6.0 # ... but let cars through in between
const HEIGHT := 0.18
const SIZE := 1.12 # a little larger than life, to be seen
const STRIDE := 4.2 # radians a metre
const CLOTHES := [Color("3b4a5e"), Color("7c8b99"), Color("b4463c"), Color("e0d8c8"), Color("4f7358"), Color("d39a3c"), Color("26292e"), Color("8f5f7f"), Color("5d8fb8"), Color("f1efe9")]

var layer # TrafficLayer
var ways # Footways
var ready_to_walk := false
var targets := PackedFloat32Array() # by district
var counts := PackedInt32Array()
var by_district: Array = [] # district -> its walks with a weight, and their sums
var place: Array = [] # by person: Walk, or null when free
var s := PackedFloat32Array()
var forward := PackedByteArray()
var speed := PackedFloat32Array()
var stay := PackedFloat32Array()
var waited := PackedFloat32Array()
var phase := PackedFloat32Array()
var size := PackedFloat32Array()
var next: Array = [] # the walk after this one, once chosen
var offset := PackedVector2Array() # each keeps to their own line
var shown_at := PackedVector2Array()
var heading := PackedVector2Array()
var clothes := PackedInt32Array()
var free_ids: Array[int] = []
var count := 0
var recount := 0.0
var rng := RandomNumberGenerator.new()
var mesh := MultiMeshInstance3D.new()
var buffer := PackedFloat32Array()
var last_step_usec := 0


func _init() -> void:
	name = "People"
	mesh.multimesh = MultiMesh.new()
	mesh.multimesh.transform_format = MultiMesh.TRANSFORM_3D
	mesh.multimesh.use_custom_data = true
	mesh.multimesh.mesh = person_mesh()
	mesh.custom_aabb = AABB(Vector3(-50000, -10, -50000), Vector3(100000, 100, 100000))
	add_child(mesh)


## Other streets. People whose sidewalk is still there walk on.
func set_ways(new_ways, districts: int) -> void:
	var known: Dictionary = {}
	if new_ways != null:
		for walk in new_ways.walks:
			if walk.way >= 0:
				known[walk.key] = walk
	for id in range(place.size()):
		if place[id] == null:
			continue
		var walk = known.get(place[id].key) if place[id].way >= 0 else null
		if walk == null or absf(walk.length - place[id].length) > 2.0:
			_drop(id)
			continue
		place[id] = walk
		next[id] = null
		walk.people.append(id)
	ways = new_ways
	ready_to_walk = ways != null
	by_district = []
	counts.resize(districts)
	counts.fill(0)
	for district in range(districts):
		by_district.append([[], PackedFloat32Array()])
	if ways == null:
		return
	for walk in ways.walks:
		if walk.weight > 0.0:
			var entry: Array = by_district[walk.district]
			entry[0].append(walk)
			entry[1].append(walk.weight + (entry[1][-1] if not entry[1].is_empty() else 0.0))
		if walk.district >= 0:
			counts[walk.district] += walk.people.size()


func clear() -> void:
	for id in range(place.size()):
		if place[id] != null:
			place[id].people.clear()
			place[id] = null
			next[id] = null
			free_ids.append(id)
	if ways != null:
		for walk in ways.walks:
			walk.claimed = -100.0
	counts.fill(0)
	count = 0


## `delta` seconds on the streets.
func step(delta: float) -> void:
	if not ready_to_walk:
		return
	var started: int = Time.get_ticks_usec()
	recount -= delta
	if recount <= 0.0:
		recount = 1.0
		_correct()
	for id in range(place.size()):
		var walk = place[id]
		if walk == null:
			continue
		stay[id] -= delta
		var leaving: bool = stay[id] <= 0.0 and walk.way >= 0
		size[id] = clampf(size[id] + (-delta if leaving else delta) / FADE_SECONDS, 0.0, 1.0)
		if leaving:
			if size[id] <= 0.0:
				walk.people.erase(id)
				_drop(id)
			continue
		var left: float = walk.length - s[id] if forward[id] == 1 else s[id]
		var going: float = (speed[id] if walk.node < 0 else maxf(speed[id], CROSSING_PACE)) * delta
		if going >= left:
			if next[id] == null:
				next[id] = _choose(walk, id)
			var on = next[id]
			if on.way < 0 and not _may_cross(on, id, delta):
				s[id] = walk.length if forward[id] == 1 else 0.0
				phase[id] = 0.0 # feet together
				if waited[id] > LONG_WAIT_SECONDS:
					waited[id] = 0.0
					next[id] = null
				continue
			var corner: int = walk.corners.y if forward[id] == 1 else walk.corners.x
			walk.people.erase(id)
			if walk.node >= 0 and walk.people.is_empty():
				walk.emptied = layer.now
			on.people.append(id)
			if walk.district != on.district:
				if walk.district >= 0:
					counts[walk.district] -= 1
				if on.district >= 0:
					counts[on.district] += 1
			place[id] = on
			next[id] = null
			waited[id] = 0.0
			forward[id] = 1 if on.corners.x == corner and (walk != on or forward[id] == 0) else 0
			s[id] = going - left if forward[id] == 1 else on.length - (going - left)
		else:
			s[id] += going if forward[id] == 1 else -going
		phase[id] += going * STRIDE
	last_step_usec = Time.get_ticks_usec() - started


## Where someone goes at a corner: mostly straight on, along streets with
## buildings, back only where there is nothing else.
func _choose(walk, id: int):
	var corner: int = walk.corners.y if forward[id] == 1 else walk.corners.x
	var points: PackedVector2Array = walk.points
	var way_in: Vector2 = (points[-1] - points[-2]).normalized() if forward[id] == 1 else (points[0] - points[1]).normalized()
	var total := 0.0
	var options: Array = []
	for other in ways.corner_walks[corner]:
		if other == walk:
			continue
		var out: Vector2
		var value := 0.15
		if other.corners.x == corner:
			out = (other.points[-1] - other.points[0]).normalized()
		else:
			out = (other.points[0] - other.points[-1]).normalized()
		if other.way >= 0 and other.weight > 0.0:
			value = 1.0
		elif other.way < 0:
			value = 0.8 if walk.way >= 0 else 0.1 # not all the way round
		else:
			value = 0.02
		value *= 0.35 + 1.65 * maxf(0.0, way_in.dot(out))
		total += value
		options.append([other, value])
	var pick: float = rng.randf() * total
	for option in options:
		pick -= option[1]
		if pick <= 0.0:
			return option[0]
	return walk


# --- Crossing -------------------------------------------------------------------------

## Whether someone waiting at a crosswalk can walk now.
func _may_cross(walk, id: int, delta: float) -> bool:
	waited[id] += delta
	var lanes = layer.lanes
	var now: float = layer.now
	var time: float = (walk.length - 1.5) / maxf(speed[id], CROSSING_PACE)
	var free := false # cars there need not stop by themselves
	var may_claim: bool = walk.people.is_empty() and now - walk.emptied > CROSS_PAUSE_SECONDS
	for way in walk.ways_in:
		match lanes.way_control[way]:
			Lanes.LIGHT:
				if lanes.light(way, now) != 0 or lanes.light(way, now + time) != 0:
					return false
				# Cars turning into the street let those go who are there as
				# the light changes; after that people wait for a gap.
				may_claim = lanes.light(way, now - 6.0) != 0
			Lanes.FREE, Lanes.GIVE_WAY:
				free = true
	if free:
		may_claim = may_claim and waited[id] > PATIENCE_SECONDS
	if may_claim or now - walk.claimed < 1.0 and not free:
		walk.claimed = now
	var claimed: bool = now - walk.claimed < 1.0
	return _clear(walk, time, claimed)


## No car on the crosswalk or about to be. `claimed`: cars that can stop will.
func _clear(walk, time: float, claimed: bool) -> bool:
	var lanes = layer.lanes
	for way in walk.ways_in:
		for track in lanes.way_tracks[way]:
			if layer.fleet.tail_on(track) > 0.0:
				return false
			var stop: float = track.length - lanes.way_stop[way]
			for car in track.cars:
				var left: float = stop - layer.car_s[car]
				if layer.car_go[car] == 1 or left < -0.5:
					return false
				var pace: float = layer.car_speed[car]
				if lanes.way_control[way] in [Lanes.FREE, Lanes.GIVE_WAY] and pace > 1.0 and left < pace * time:
					if not claimed or left < pace * pace / (2.0 * layer.COMFORT_BRAKING) + pace * 0.5 + 1.0:
						return false
			for bike in track.bikes:
				if layer.car_go[bike] == 1:
					return false
	for curve in lanes.node_curves[walk.node]:
		if curve.source.way in walk.ways_in or curve.target.way in walk.ways_out:
			if not curve.cars.is_empty() or not curve.bikes.is_empty() or layer.fleet.tail_on(curve) > 0.0:
				return false
	for index in range(walk.ways_out.size()):
		for track in lanes.way_tracks[walk.ways_out[index]]:
			if not track.cars.is_empty() and layer.car_s[track.cars[-1]] - layer.car_tail[track.cars[-1]] < walk.exits[index] + 2.0:
				return false
	# Whoever was told to go but is still on the far side of the junction.
	for way in lanes.node_in[walk.node]:
		if way in walk.ways_in:
			continue
		for track in lanes.way_tracks[way]:
			for car in Array(track.cars.slice(0, 1)) + Array(track.bikes):
				if layer.car_go[car] == 1 and layer.car_next[car] != null and layer.car_next[car].target.way in walk.ways_out:
					return false
	return true


## Whether people on a crosswalk, or just stepping onto it, are in the way of a
## car taking `curve`.
## `too_late`: it cannot stop any more for those who only want to cross.
func blocks(curve, too_late: bool = false) -> bool:
	if not ready_to_walk or not visible:
		return false
	# A car from standing takes a while to reach the far one.
	for end in [[curve.source.way, curve.source.points[-1], 3.0], [-1 - curve.target.way, curve.target.points[0], 3.0 + (curve.length + 6.0) / 5.0]]:
		var walk = ways.crossings.get(end[0])
		if walk == null:
			continue
		if layer.now - walk.claimed < 0.5 and not (end[2] == 3.0 and too_late):
			return true
		for id in walk.people:
			# From a step behind them to where they are when it gets there.
			var ahead: float = maxf(speed[id], CROSSING_PACE) * end[2] + 1.2
			var from: float = s[id] - (1.2 if forward[id] == 1 else ahead)
			var to: float = s[id] + (ahead if forward[id] == 1 else 1.2)
			var along: Vector2 = (walk.points[2] - walk.points[1]).normalized()
			var lane: float = walk.points[0].distance_to(walk.points[1]) + (end[1] - walk.points[1]).dot(along)
			if lane + 1.4 > from and lane - 1.4 < to:
				return true
	return false


## Whether people are on the crosswalk a way ends at, or about to be.
func before(way: int) -> bool:
	if not ready_to_walk or not visible:
		return false
	var walk = ways.crossings.get(way)
	return walk != null and (not walk.people.is_empty() or layer.now - walk.claimed < 0.5)


# --- Numbers --------------------------------------------------------------------------

func _correct() -> void:
	var total := 0.0
	for value in targets:
		total += value
	var share: float = minf(1.0, MAX_PEOPLE / maxf(1.0, total))
	for district in range(mini(targets.size(), by_district.size())):
		var missing: float = targets[district] * share - counts[district]
		var entry: Array = by_district[district]
		if missing >= 0.5 and not entry[0].is_empty():
			# All at once in an empty town, else a few at a time.
			var many: int = roundi(missing)
			if count > total * share * 0.5:
				many = mini(many, 1 + roundi(missing * 0.1))
			for _person in range(many):
				_add(district)
		elif missing < -1.0 - targets[district] * share * 0.1:
			var surplus: int = ceili(-missing * 0.1)
			for id in range(place.size()):
				if place[id] != null and place[id].district == district and stay[id] > 1.0 and rng.randf() < 0.15:
					stay[id] = 0.0
					surplus -= 1
					if surplus <= 0:
						break


func _add(district: int) -> void:
	var entry: Array = by_district[district]
	var walk = entry[0][mini(entry[0].size() - 1, entry[1].bsearch(rng.randf() * entry[1][-1]))]
	var id: int
	if free_ids.is_empty():
		id = place.size()
		place.append(null)
		next.append(null)
		for field in [s, forward, speed, stay, waited, phase, size, clothes]:
			field.append(0)
		for field in [offset, shown_at, heading]:
			field.append(Vector2.ZERO)
	else:
		id = free_ids.pop_back()
	place[id] = walk
	next[id] = null
	s[id] = rng.randf() * walk.length
	forward[id] = rng.randi() % 2
	speed[id] = rng.randf_range(SPEED.x, SPEED.y)
	stay[id] = rng.randf_range(STAY.x, STAY.y)
	waited[id] = 0.0
	phase[id] = rng.randf() * TAU
	size[id] = 0.0
	clothes[id] = rng.randi() % CLOTHES.size()
	offset[id] = Vector2.from_angle(rng.randf() * TAU) * rng.randf_range(0.1, 0.65)
	shown_at[id] = Vector2.INF
	walk.people.append(id)
	counts[district] += 1
	count += 1


func _drop(id: int) -> void:
	if place[id].district >= 0 and place[id].district < counts.size():
		counts[place[id].district] -= 1
	place[id] = null
	next[id] = null
	free_ids.append(id)
	count -= 1


# --- Drawing --------------------------------------------------------------------------

func draw(delta: float) -> void:
	var sheet: MultiMesh = mesh.multimesh
	if sheet.instance_count < count:
		sheet.instance_count = maxi(256, nearest_po2(count))
		buffer.resize(sheet.instance_count * 16)
	var ease: float = 1.0 - exp(-delta * 5.0)
	var o := 0
	for id in range(place.size()):
		var walk = place[id]
		if walk == null:
			continue
		var at: Vector2 = Footways._at(walk.points, s[id]) + offset[id]
		var before: Vector2 = shown_at[id]
		if before == Vector2.INF or before.distance_squared_to(at) > 64.0:
			var points: PackedVector2Array = walk.points
			heading[id] = (points[-1] - points[0]).normalized() * (1.0 if forward[id] == 1 else -1.0)
		else:
			# Round the corners smoothly.
			at = before.lerp(at, ease)
			var moved: Vector2 = at - before
			if moved.length_squared() > 0.000004:
				heading[id] = heading[id].lerp(moved.normalized(), minf(1.0, ease * 1.5)).normalized()
		shown_at[id] = at
		var along: Vector2 = heading[id] * size[id] * SIZE
		var tint: Color = CLOTHES[clothes[id]]
		buffer[o] = along.x
		buffer[o + 1] = 0.0
		buffer[o + 2] = -along.y
		buffer[o + 3] = at.x
		buffer[o + 4] = 0.0
		buffer[o + 5] = size[id] * SIZE
		buffer[o + 6] = 0.0
		buffer[o + 7] = HEIGHT
		buffer[o + 8] = along.y
		buffer[o + 9] = 0.0
		buffer[o + 10] = along.x
		buffer[o + 11] = at.y
		buffer[o + 12] = tint.r
		buffer[o + 13] = tint.g
		buffer[o + 14] = tint.b
		buffer[o + 15] = phase[id]
		o += 16
	if o > 0:
		sheet.buffer = buffer
	sheet.visible_instance_count = o / 16


## Someone facing +x: legs that swing, a coat in their own colour, a head.
static func person_mesh() -> ArrayMesh:
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	var trousers := Color(0.2, 0.22, 0.27)
	var skin := Color(0.82, 0.64, 0.52)
	for side in [-1.0, 1.0]:
		box(tool, Vector3(-0.09, 0.0, side * 0.1 - 0.08), Vector3(0.09, 0.82, side * 0.1 + 0.08), trousers, 0.0, side)
		box(tool, Vector3(-0.06, 0.8, side * 0.27 - 0.06), Vector3(0.06, 1.38, side * 0.27 + 0.06), Color.WHITE, 1.0, -side)
	box(tool, Vector3(-0.13, 0.8, -0.21), Vector3(0.13, 1.42, 0.21), Color.WHITE, 1.0, 0.0)
	box(tool, Vector3(-0.11, 1.46, -0.1), Vector3(0.12, 1.72, 0.1), skin, 0.0, 0.0)
	box(tool, Vector3(-0.13, 1.64, -0.115), Vector3(0.1, 1.77, 0.115), Color(0.25, 0.18, 0.13), 0.0, 0.0)
	tool.set_material(material(0.82, 1.4))
	return tool.commit()


## A box; `tint` 1 takes the colour of each one drawn, `swing` -1, 1: a limb.
static func box(tool: SurfaceTool, low: Vector3, high: Vector3, color: Color, tint: float, swing: float) -> void:
	var corner := func(x: int, y: int, z: int) -> Vector3:
		return Vector3(high.x if x else low.x, high.y if y else low.y, high.z if z else low.z)
	for face in [[Vector3.UP, [[0, 1, 0], [1, 1, 0], [1, 1, 1], [0, 1, 1]]], [Vector3.RIGHT, [[1, 0, 0], [1, 0, 1], [1, 1, 1], [1, 1, 0]]], [Vector3.LEFT, [[0, 0, 0], [0, 1, 0], [0, 1, 1], [0, 0, 1]]], [Vector3.BACK, [[0, 0, 1], [0, 1, 1], [1, 1, 1], [1, 0, 1]]], [Vector3.FORWARD, [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0]]]]:
		for index in [0, 1, 2, 0, 2, 3]:
			var at: Array = face[1][index]
			tool.set_normal(face[0])
			tool.set_color(color)
			tool.set_uv(Vector2(tint, swing))
			tool.add_vertex(corner.call(at[0], at[1], at[2]))


## Colours by instance (custom data: the colour, then the stride); limbs swing
## below `hip` metres (legs) and from the shoulder (arms).
static func material(hip: float, shoulder: float) -> ShaderMaterial:
	var shader := Shader.new()
	shader.code = """shader_type spatial;
render_mode cull_disabled;
uniform float hip;
uniform float shoulder;
varying vec3 paint;
vec3 linear(vec3 c) { return mix(pow((c + 0.055) / 1.055, vec3(2.4)), c / 12.92, lessThan(c, vec3(0.04045))); }
void vertex() {
	float top = VERTEX.y > hip - 0.03 && UV.x > 0.5 ? shoulder : hip;
	VERTEX.x += sin(INSTANCE_CUSTOM.a) * UV.y * max(0.0, top - VERTEX.y) * 0.5;
	paint = linear(mix(COLOR.rgb, INSTANCE_CUSTOM.rgb, UV.x));
}
void fragment() {
	ALBEDO = paint;
	ROUGHNESS = 0.9;
}
"""
	var result := ShaderMaterial.new()
	result.shader = shader
	result.set_shader_parameter("hip", hip)
	result.set_shader_parameter("shoulder", shoulder)
	return result
