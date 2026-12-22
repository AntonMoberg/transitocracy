extends Node3D
## Cyclists in the City view, as many as the simulation has riding at this hour
## (FootTraffic). They ride in the traffic core (Riders.cs) by the cars' rules;
## this holds their mesh and passes on the number the City view sets.

const PeopleLayer = preload("res://scripts/ui/people_layer.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")

const EDGE_M := 1.55 # right of the lane's middle, clear of cars in it and at the kerb
const EDGE_AT_KERB_M := 1.2 # where the lane runs along the kerb

var layer # TrafficLayer
var mesh := MultiMeshInstance3D.new()
var target := 0.0:
	set(value):
		target = value
		if layer != null:
			layer.core.SetBikeTarget(value)
var count: int:
	get:
		return layer.core.BikeCount() if layer != null else 0


func _init() -> void:
	name = "Bikes"
	mesh.multimesh = MultiMesh.new()
	mesh.multimesh.transform_format = MultiMesh.TRANSFORM_3D
	mesh.multimesh.use_custom_data = true
	mesh.multimesh.mesh = bike_mesh()
	mesh.custom_aabb = AABB(Vector3(-50000, -10, -50000), Vector3(100000, 100, 100000))
	add_child(mesh)


## Right of the outer car lane's middle: in the street's bike lane where it
## has one (StreetCrossSection), else at the lane's edge. For the core, by way.
static func edge(lanes, way: int) -> float:
	var section: String = lanes.way_section[way]
	var side: int = way & 1 # the way's own side of the street (TrafficLanes)
	var bike: float = Section.strip_middle(section, Section.BIKE, 1, side)
	if bike >= 0.0 and not lanes.way_tracks[way].is_empty():
		return bike - lanes.way_tracks[way][-1].offset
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
