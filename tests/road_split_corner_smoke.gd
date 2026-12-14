extends SceneTree
## Splitting a road at a junction partway along it. A district's collector
## turning a corner along its edge (down one side, along the next), split on
## the second side where a neighbour's street meets it, keeps the corner:
## the piece from the corner's far end still turns there rather than cutting
## straight across the block. A road sampled along a curve still drops the
## samples nearest the split, so its chords stay full length.
const TestWorld = preload("res://tests/test_world.gd")
const Planner = preload("res://scripts/simulation/road_planner.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")

func _initialize() -> void:
	call_deferred("_run")

func _link(region, points: PackedVector2Array):
	var link = Roads.new()
	link.id = region.next_road_link_id
	region.next_road_link_id += 1
	link.from_node_id = 0
	link.to_node_id = 1
	link.road_class = "Collector"
	link.points = points
	link.recalculate_length()
	region.road_links.append(link)
	return link

func _run() -> void:
	var region = TestWorld.build(1729).region
	var errors := PackedStringArray()
	var origin := Vector2(region.terrain.size_km * 0.5, region.terrain.size_km * 0.5) if region.terrain != null and "size_km" in region.terrain else Vector2(1000, 1000)
	# Down the right side, then west along the bottom.
	var corner: Vector2 = origin + Vector2(0.32, 0.32)
	var l_link = _link(region, PackedVector2Array([origin + Vector2(0.32, 0.0), origin + Vector2(0.32, 0.16), corner, origin + Vector2(0.16, 0.32), origin + Vector2(0.0, 0.32)]))
	var split_at: Vector2 = origin + Vector2(0.246, 0.32)
	Planner._split_link(region, l_link.id, 2, split_at)
	var first = region.road_links[RoadGraph.link_index(region, l_link.id)]
	if not Array(first.points).any(func(point: Vector2) -> bool: return point.distance_to(corner) < 0.0001):
		errors.append("The split dropped the corner: %s" % first.points)
	if first.points[-1].distance_to(split_at) > 0.0001:
		errors.append("The first piece does not end at the split: %s" % first.points)
	# Samples along a gentle curve.
	var arc := PackedVector2Array()
	for step in range(9):
		arc.append(origin + Vector2(0.0, 0.6) + Vector2.from_angle(step * 0.06) * 0.5)
	var arc_link = _link(region, arc)
	var on_arc: Vector2 = arc[4].lerp(arc[5], 0.5)
	Planner._split_link(region, arc_link.id, 2, on_arc)
	var arc_first = region.road_links[RoadGraph.link_index(region, arc_link.id)]
	if Array(arc_first.points).any(func(point: Vector2) -> bool: return point.distance_to(arc[4]) < 0.0001):
		errors.append("The split kept the arc sample next to it: %s" % arc_first.points)
	print("L piece: %s" % first.points)
	if errors.is_empty():
		print("Road split corner smoke checks passed.")
		quit(0)
	else:
		for error in errors:
			push_error(error)
		quit(1)
