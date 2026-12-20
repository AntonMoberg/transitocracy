extends Node3D
## Who goes first, as the City view shows it: stop and yield signs, traffic
## lights on mast arms, and the stop lines and yield teeth painted in front of
## those who have to wait. Placed from the lanes' controls (TrafficLanes), the
## same ones the cars drive by.

const Lanes = preload("res://scripts/simulation/traffic_lanes.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const Batching = preload("res://scripts/ui/traffic_layer.gd")

const SIGNS_WITHIN_M := 900.0 # camera distance; signs are specks beyond
const PAINT_HEIGHT := 0.155
const LINE_M := 0.45
const PAINT := Color(0.96, 0.96, 0.94)
const POLE := Color(0.42, 0.46, 0.5)
const RED := Color("d8382f")
const LAMPS := [Color("ff3b30"), Color("ffc02e"), Color("35d15b")] # red, yellow, green
const LAMP_HEIGHTS := [6.35, 5.65, 4.95]
const ARM_HEIGHT := 6.9

var lanes
var key := 0
var signs: Dictionary = {} # Lanes.GIVE_WAY / HALT / LIGHT -> MultiMeshInstance3D
var arms: MeshInstance3D
var paint: MeshInstance3D
var lamps: MultiMeshInstance3D
var lit_ways := PackedInt32Array()
var lamp_places: Array = [] # Transform3D at the ground under each light
var shown := PackedByteArray()


func _init() -> void:
	name = "JunctionSigns"


## Whether sync would place nothing again.
func is_current(new_lanes, source: Dictionary) -> bool:
	return _key(new_lanes, source) == key


static func _key(new_lanes, source: Dictionary) -> int:
	return hash([new_lanes.get_instance_id(), source.epoch, source.stop_lines.size(), new_lanes.revision])


## Place everything again when the streets or their stop lines changed.
func sync(new_lanes, source: Dictionary, origin_km: Vector2) -> void:
	var wanted: int = _key(new_lanes, source)
	if wanted == key:
		return
	key = wanted
	lanes = new_lanes
	lanes.place_lines(source.stop_lines, origin_km)
	_build(origin_km)


func _build(origin_km: Vector2) -> void:
	for child in get_children():
		child.queue_free()
	signs.clear()
	lit_ways.clear()
	lamp_places.clear()
	shown.clear()
	var places: Dictionary = {Lanes.GIVE_WAY: [], Lanes.HALT: []}
	var lines := SurfaceTool.new()
	lines.begin(Mesh.PRIMITIVE_TRIANGLES)
	var poles := SurfaceTool.new()
	poles.begin(Mesh.PRIMITIVE_TRIANGLES)
	var painted: Dictionary = {}
	for way in range(lanes.way_from.size()):
		var control: int = lanes.way_control[way]
		if control == Lanes.FREE:
			continue
		var track = lanes.way_tracks[way][0]
		var heading: Vector2 = track.heading_at_end()
		var right := Vector2(-heading.y, heading.x)
		var line: Dictionary = lanes.way_line[way]
		var lanes_m: float = Section.travelway(lanes.way_section[way]) * 0.5
		var kerb_m: float = Section.carriageway(lanes.way_section[way]) * 0.5
		# On the middle of the road, level with where cars wait.
		var at: Vector2 = track.points[-1] - right * (track.offset if lanes.way_class[way] != "Highway" else 0.35 + Section.LANE_M * 0.5) - heading * (lanes.way_stop[way] - Lanes.CAR_FRONT_M)
		if not line.is_empty():
			at = (line.point - origin_km) * 1000.0
			lanes_m = line.lanes * 1000.0
			kerb_m = line.kerb * 1000.0
		# Two districts' streets on one line share their signs.
		var place := Vector2i((at / 4.0).round())
		if painted.has(place) and painted[place].dot(heading) > 0.9:
			continue
		painted[place] = heading
		if not line.is_empty():
			if control == Lanes.GIVE_WAY:
				_teeth(lines, at, heading, right, lanes_m)
			else:
				_quad(lines, at - heading * LINE_M, at - heading * LINE_M + right * lanes_m * 0.95, at + right * lanes_m * 0.95, at)
		var corner: Vector2 = at + right * (kerb_m + 0.9)
		var ground := Transform3D(Basis(Vector3(heading.x, 0.0, heading.y), Vector3.UP, Vector3(right.x, 0.0, right.y)), Vector3(corner.x, 0.0, corner.y))
		if control == Lanes.LIGHT:
			# The arm reaches over the middle of the lanes.
			var reach: float = kerb_m + 0.9 - lanes_m * 0.5
			_mast(poles, ground, reach)
			lit_ways.append(way)
			lamp_places.append(ground * Transform3D(Basis.IDENTITY, Vector3(0.0, 0.0, -reach)))
		else:
			places[Lanes.GIVE_WAY if control == Lanes.GIVE_WAY else Lanes.HALT].append(ground)
	paint = _add_mesh(lines, false)
	arms = _add_mesh(poles, true)
	for kind in places:
		var node := MultiMeshInstance3D.new()
		node.multimesh = MultiMesh.new()
		node.multimesh.transform_format = MultiMesh.TRANSFORM_3D
		node.multimesh.mesh = _sign_mesh(kind)
		node.multimesh.instance_count = places[kind].size()
		for index in range(places[kind].size()):
			node.multimesh.set_instance_transform(index, places[kind][index])
		add_child(node)
		signs[kind] = node
	lamps = MultiMeshInstance3D.new()
	lamps.multimesh = MultiMesh.new()
	lamps.multimesh.transform_format = MultiMesh.TRANSFORM_3D
	lamps.multimesh.use_colors = true
	var ball := SphereMesh.new()
	ball.radius = 0.5 # shows on both sides of the housing
	ball.height = 1.0
	ball.radial_segments = 10
	ball.rings = 5
	var glow := StandardMaterial3D.new()
	glow.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	glow.vertex_color_use_as_albedo = true
	glow.vertex_color_is_srgb = true
	ball.material = glow
	lamps.multimesh.mesh = ball
	lamps.multimesh.instance_count = lit_ways.size()
	lamps.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(lamps)
	shown.resize(lit_ways.size())
	shown.fill(255)


## Light the lamp each approach sees at `time` (the cars' clock).
func show_lights(time: float, camera_distance: float) -> void:
	if lanes == null:
		return
	var near: bool = camera_distance < SIGNS_WITHIN_M
	for node in signs.values():
		node.visible = near
	arms.visible = near
	lamps.visible = near
	if not near:
		return
	for index in range(lit_ways.size()):
		var light: int = lanes.light(lit_ways[index], time)
		if shown[index] == light:
			continue
		shown[index] = light
		lamps.multimesh.set_instance_transform(index, lamp_places[index] * Transform3D(Basis.IDENTITY, Vector3(0.0, LAMP_HEIGHTS[light], 0.0)))
		lamps.multimesh.set_instance_color(index, LAMPS[light])


func _add_mesh(tool: SurfaceTool, shadows: bool) -> MeshInstance3D:
	tool.set_material(_material())
	var node := MeshInstance3D.new()
	node.mesh = tool.commit()
	if not shadows:
		node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(node)
	return node


static func _material() -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.vertex_color_is_srgb = true
	material.roughness = 0.8
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	return material


static func _quad(tool: SurfaceTool, a: Vector2, b: Vector2, c: Vector2, d: Vector2) -> void:
	for point in [a, c, b, a, d, c]:
		tool.set_color(PAINT)
		tool.set_normal(Vector3.UP)
		tool.add_vertex(Vector3(point.x, PAINT_HEIGHT, point.y))


## A row of triangles across the lanes, pointing at those who give way.
static func _teeth(tool: SurfaceTool, at: Vector2, heading: Vector2, right: Vector2, width: float) -> void:
	var count: int = maxi(2, floori(width / 0.8))
	for index in range(count):
		var middle: Vector2 = at + right * width * (index + 0.5) / count
		for point in [middle - right * 0.28, middle + right * 0.28, middle - heading * 0.85]:
			tool.set_color(PAINT)
			tool.set_normal(Vector3.UP)
			tool.add_vertex(Vector3(point.x, PAINT_HEIGHT, point.y))


## A pole at the kerb, an arm `reach` metres out over the lanes and the dark
## housing of the lights hanging from it.
static func _mast(tool: SurfaceTool, ground: Transform3D, reach: float) -> void:
	var part := SurfaceTool.new()
	part.begin(Mesh.PRIMITIVE_TRIANGLES)
	Batching._box(part, Vector3(-0.14, 0.0, -0.14), Vector3(0.14, ARM_HEIGHT + 0.2, 0.14), 0.0, POLE)
	Batching._box(part, Vector3(-0.1, ARM_HEIGHT - 0.1, -reach - 0.2), Vector3(0.1, ARM_HEIGHT + 0.1, 0.0), 0.0, POLE)
	Batching._box(part, Vector3(-0.15, 4.4, -reach - 0.36), Vector3(0.15, 6.85, -reach + 0.36), 0.0, Color(0.14, 0.16, 0.18))
	tool.append_from(part.commit(), 0, ground)


## A sign on its post, facing the cars that come along +x.
static func _sign_mesh(kind: int) -> ArrayMesh:
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	Batching._box(tool, Vector3(-0.06, 0.0, -0.06), Vector3(0.06, 2.9, 0.06), 0.0, POLE)
	# A little larger than life, to be seen from above the roofs.
	if kind == Lanes.HALT:
		_plate(tool, 8, 0.9, PI / 8.0, -0.1, Color.WHITE)
		_plate(tool, 8, 0.78, PI / 8.0, -0.14, RED)
		Batching._box(tool, Vector3(-0.22, 2.8, -0.5), Vector3(-0.2, 3.0, 0.5), 0.0, Color.WHITE)
	else:
		_plate(tool, 3, 1.1, -PI / 2.0, -0.1, RED)
		_plate(tool, 3, 0.6, -PI / 2.0, -0.14, Color.WHITE)
	_plate(tool, 8 if kind == Lanes.HALT else 3, 0.9 if kind == Lanes.HALT else 1.1, PI / 8.0 if kind == Lanes.HALT else -PI / 2.0, 0.07, Color(0.7, 0.72, 0.74))
	tool.set_material(_material())
	return tool.commit()


static func _plate(tool: SurfaceTool, sides: int, radius: float, turn: float, x: float, color: Color) -> void:
	var middle := Vector3(x, 2.9, 0.0)
	for index in range(sides):
		for point in [middle, _rim(middle, radius, turn + TAU * index / sides), _rim(middle, radius, turn + TAU * (index + 1) / sides)]:
			tool.set_color(color)
			tool.set_normal(Vector3(signf(x), 0.0, 0.0))
			tool.add_vertex(point)


static func _rim(middle: Vector3, radius: float, angle: float) -> Vector3:
	# Leaning back, to be read from above.
	return middle + Vector3(sin(angle) * 0.55, sin(angle), cos(angle)) * radius
