extends RefCounted

const Roads = preload("res://scripts/simulation/road_link_data.gd")

var key: String = ""
var street_names:Dictionary = {}
var city_id: int = -1
var interior_style: String = "Grid"
var grid_axis: Vector2 = Vector2.ZERO
var grid_origin: Vector2 = Vector2.ZERO
var grid_column_spacing_km: float = 0.0
var grid_row_spacing_km: float = 0.0
var grid_families: Array[Dictionary] = []
var polygon: PackedVector2Array = PackedVector2Array()
var bounds: Rect2 = Rect2()
var nodes: PackedVector2Array = PackedVector2Array()
var edges: PackedVector2Array = PackedVector2Array()
var edge_paths: Dictionary = {}
var classes: PackedStringArray = PackedStringArray()
## Section ids (StreetCrossSection) of edges that do not take their class's
## preset, by edge id (StreetCrossSection.edge_section).
var sections: Dictionary = {}
## The district's right of way for its streets by role (road class), in
## metres, where it is wider than the class's preset: the rest is reserve
## lawn, so the streets widen without demolition (StreetCrossSection).
var row_widths: Dictionary = {}
var phases: PackedInt32Array = PackedInt32Array()
var lengths: PackedFloat32Array = PackedFloat32Array()
var core_paths: Array = []
var arterial_nodes: PackedInt32Array = PackedInt32Array()
var blocks: Array = []
var phase_costs: PackedInt64Array = PackedInt64Array([0, 0, 0])
var phase_upkeep: PackedFloat64Array = PackedFloat64Array([0, 0, 0])
var closed_edges: Dictionary = {}
var canonical_nodes: Dictionary = {}
var canonical_edges: Dictionary = {}
var grade_separated_edges: Dictionary = {}
var border_seams: Array[Dictionary] = []
var border_cells: Array[Vector2i] = []


func copy():
	var result = get_script().new()
	for property in get_property_list():
		if not (int(property["usage"]) & PROPERTY_USAGE_SCRIPT_VARIABLE):
			continue
		var value = get(property["name"])
		if value is Array or value is Dictionary:
			value = value.duplicate(true)
		elif value is PackedVector2Array or value is PackedStringArray or value is PackedInt32Array or value is PackedInt64Array or value is PackedFloat32Array or value is PackedFloat64Array:
			value = value.duplicate()
		result.set(property["name"], value)
	return result


## Construction phases: growth steps (scripts/simulation/growth_steps.gd).
func phase_count() -> int:
	return phase_costs.size()


func total_cost() -> int:
	var total := 0
	for cost in phase_costs:
		total += cost
	return total


func total_upkeep() -> float:
	var total := 0.0
	for upkeep in phase_upkeep:
		total += upkeep
	return total


func local_upkeep(completed_phase: int, capacity_multiplier: float = 1.0) -> float:
	var upkeep := 0.0
	for edge_id in range(edges.size()):
		if classes[edge_id] == Roads.LOCAL and phases[edge_id] <= completed_phase and not closed_edges.has(edge_id):
			upkeep += lengths[edge_id] * Roads.upkeep(Roads.LOCAL)
	return upkeep * capacity_multiplier
