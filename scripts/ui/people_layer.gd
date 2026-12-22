extends Node3D
## People walking in the City view, as many as the simulation has out at this
## hour (FootTraffic). They walk in the traffic core (Walkers.cs), on its clock,
## crossing by its signs and lights; this holds their mesh and passes on what
## the City view sets.

const SHOW_WITHIN_M := 900.0 # camera distance; people are specks beyond
const CLOTHES := [Color("3b4a5e"), Color("7c8b99"), Color("b4463c"), Color("e0d8c8"), Color("4f7358"), Color("d39a3c"), Color("26292e"), Color("8f5f7f"), Color("5d8fb8"), Color("f1efe9")]

var layer # TrafficLayer
var mesh := MultiMeshInstance3D.new()
var ways # Footways, as last set
## People out by district: the core keeps each district's number.
var targets := PackedFloat32Array():
	set(value):
		targets = PackedFloat32Array(value)
		if layer != null:
			layer.core.SetPeopleTargets(targets)
## Whether the sidewalks are laid out for the current lanes.
var ready_to_walk: bool:
	get:
		return layer != null and layer.core.PeopleReady()
var count: int:
	get:
		return layer.core.PeopleCount() if layer != null else 0


func _init() -> void:
	name = "People"
	mesh.multimesh = MultiMesh.new()
	mesh.multimesh.transform_format = MultiMesh.TRANSFORM_3D
	mesh.multimesh.use_custom_data = true
	mesh.multimesh.mesh = person_mesh()
	mesh.custom_aabb = AABB(Vector3(-50000, -10, -50000), Vector3(100000, 100, 100000))
	add_child(mesh)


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
