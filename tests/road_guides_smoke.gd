extends SceneTree
## Road tool guidelines, as in city builders: the cursor locks onto the
## extension of a road past its end, onto the town's street grid, onto 15°
## steps from the previous segment, and onto the crossing of two guides.

const RoadDrawTool = preload("res://scripts/simulation/road_draw_tool.gd")
const RegionData = preload("res://scripts/simulation/region_data.gd")
const RoadLink = preload("res://scripts/simulation/road_link_data.gd")
const RoadNode = preload("res://scripts/simulation/road_node_data.gd")

const TOLERANCE := 0.03


func _initialize() -> void:
	var region = RegionData.new()
	var plan := {"axis": Vector2.RIGHT, "origin": Vector2.ZERO, "column_spacing": 0.2, "row_spacing": 0.1}
	region.cities.append({"id": 0, "center_km": Vector2.ZERO, "street_axis": Vector2.RIGHT, "street_plan": plan})
	var jurisdiction = load("res://scripts/simulation/jurisdiction_data.gd").new()
	jurisdiction.polygon_km = PackedVector2Array([Vector2(-5, -5), Vector2(5, -5), Vector2(5, 5), Vector2(-5, 5)])
	jurisdiction.bounds_km = Rect2(-5, -5, 10, 10)
	region.jurisdictions.append(jurisdiction)
	region.city_jurisdiction_ids.append(0)
	# An arterial ending at (1, 0.33), heading east; off the grid lines.
	for position in [Vector2(0.03, 0.33), Vector2(1.03, 0.33)]:
		var node = RoadNode.new()
		node.id = region.road_nodes.size()
		node.position_km = position
		region.road_nodes.append(node)
	var link = RoadLink.new()
	link.id = 0
	link.road_class = RoadLink.ARTERIAL
	link.from_node_id = 0
	link.to_node_id = 1
	link.points = PackedVector2Array([Vector2(0.03, 0.33), Vector2(1.03, 0.33)])
	region.road_links.append(link)
	var tool = RoadDrawTool.new()
	tool.active = true
	tool.start = Vector2(2.0, -1.0)
	tool.start_direction = Vector2.UP
	var errors := PackedStringArray()
	# Near the arterial's extension, east of its end.
	var target: Dictionary = tool.snap(region, Vector2(1.6, 0.345), TOLERANCE)
	if target.kind != "guide" or absf(target.position.y - 0.33) > 0.0001:
		errors.append("No lock onto the road's extension: %s" % target)
	# Near a grid line only: x = 2.6 is a column street (spacing 0.2).
	target = tool.snap(region, Vector2(2.612, -1.7), TOLERANCE)
	if target.kind != "guide" or absf(target.position.x - 2.6) > 0.0001:
		errors.append("No lock onto the town grid: %s" % target)
	# Near the extension of the road and a grid column: the crossing.
	target = tool.snap(region, Vector2(1.61, 0.343), TOLERANCE)
	if target.kind != "guide" or target.position.distance_to(Vector2(1.6, 0.33)) > 0.0001 or target.guides.size() != 2:
		errors.append("No lock onto the crossing of two guides: %s" % target)
	# Straight on from the previous segment (heading north = Vector2.UP).
	tool.snap(region, Vector2(2.0, -1.0), TOLERANCE)
	target = tool.snap(region, Vector2(2.006, -1.53), TOLERANCE)
	if target.kind != "guide" or target.get("angle_deg", 99) != 0 and target.position.x != 2.0:
		errors.append("No lock onto straight ahead: %s" % target)
	# Free land well away from every guide stays free.
	target = tool.snap(region, Vector2(2.47, -1.33), TOLERANCE)
	if target.kind != "free":
		errors.append("Locked with no guide near: %s" % target)
	tool.snapping = false
	if tool.snap(region, Vector2(1.6, 0.345), TOLERANCE).kind != "free":
		errors.append("Snapping off must turn guides off")
	if errors.is_empty():
		print("Road guides lock onto extensions, the town grid, angles and crossings.")
	else:
		push_error("; ".join(errors))
	quit(0 if errors.is_empty() else 1)
