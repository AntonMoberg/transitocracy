extends SceneTree
## Street classes painted on a district's grid lines in zoning (placement
## "street_classes", StreetLines): Auto lays out as before; a painted line's
## streets take its class and that class's right of way, the streets staying
## where they were and the lots beside them giving way; an arterial line
## becomes region roads the district manages.

const TestWorld = preload("res://tests/test_world.gd")
const Templates = preload("res://scripts/simulation/district_templates.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const Streets = preload("res://scripts/simulation/street_network.gd")
const Lines = preload("res://scripts/simulation/street_lines.gd")

var errors := PackedStringArray()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var region = TestWorld.build(8752568).region
	region.dev_mode = true
	var city: int = region.start_city_id
	var center: Vector2 = region.cities[city].center_km
	var placement: Dictionary = {}
	for template_id in Templates.PRESETS:
		placement = Templates.first_fit(region, city, template_id, center, 4.0)
		if not placement.is_empty() and not Templates.buildable(region, city, placement).is_empty():
			break
	_check(not placement.is_empty(), "a district fits")
	if placement.is_empty():
		return _finish()
	var auto: Dictionary = Templates.layout_for(region, city, placement)
	var empty_classes: Dictionary = placement.duplicate()
	empty_classes["street_classes"] = {}
	var same: Dictionary = Templates.layout_for(region, city, empty_classes)
	_check(same.layout.classes == auto.layout.classes and same.layout.nodes == auto.layout.nodes, "Auto lays the district out as before")
	# Pick an interior local street's line.
	var layout = auto.layout
	var line_key := ""
	for edge_id in range(layout.edges.size()):
		if layout.classes[edge_id] == "Local":
			var ends: Vector2 = layout.edges[edge_id]
			line_key = Lines.key(layout.nodes[int(ends.x)], layout.nodes[int(ends.y)])
			break
	_check(line_key != "", "the district has local streets")
	if line_key == "":
		return _finish()
	var on_line: Array = _edges_on(layout, line_key)
	_check(on_line.size() >= 1, "the line holds its streets (%d)" % on_line.size())
	# Painted a collector: every street on the line is one, the rest as before.
	var collector: Dictionary = placement.duplicate()
	collector["street_classes"] = {line_key: "Collector"}
	_check(Templates.placement_key(city, collector) != Templates.placement_key(city, placement), "the classes are part of the placement")
	var painted = Templates.layout_for(region, city, collector).layout
	_check(painted.nodes == layout.nodes, "a painted line keeps the streets where they were")
	var changed := 0
	for edge_id in range(painted.edges.size()):
		var ends: Vector2 = painted.edges[edge_id]
		var first: Vector2 = painted.nodes[int(ends.x)]
		var last: Vector2 = painted.nodes[int(ends.y)]
		if Lines.painted({line_key: "x"}, first, last) != "":
			_check(painted.classes[edge_id] == "Collector", "a street on the painted line is a collector")
			changed += 1
	_check(changed == on_line.size(), "every street on the line changes (%d of %d)" % [changed, on_line.size()])
	_check(Section.row_m(Section.base_edge_section(painted, on_line[0])) == 22.0, "a collector holds 22 m")
	# Painted an arterial and built: region roads the district manages, and
	# lots along it stand further back.
	var arterial: Dictionary = placement.duplicate()
	arterial["street_classes"] = {line_key: "Arterial"}
	var plan: Dictionary = Templates.plan_for(region, city, arterial)
	_check(not plan.has("reason"), "a district with an arterial line can be built: %s" % plan.get("reason", ""))
	var arterial_layout = Templates.layout_for(region, city, arterial).layout
	_check(arterial_layout.core_paths.any(func(path: Dictionary) -> bool: return path.get("road_class", "") == "Arterial"), "the arterial line is one of the district's through roads")
	_check(arterial_layout.total_cost() > layout.total_cost(), "an arterial costs more to build")
	var outcome: Dictionary = Templates.apply(region, city, arterial)
	_check(outcome.get("ok", false), "the district is built: %s" % outcome.get("reason", ""))
	if outcome.get("ok", false):
		var district = region.neighborhoods[-1]
		# Sidewalks run to the lots: no lawn in front of them, and each block
		# side keeps its own street's walk.
		var walk_widths: Dictionary = {}
		var lawn := 0.0
		for block in district.street_layout.blocks:
			for reserve in block.get("reserves", PackedFloat32Array()):
				lawn += float(reserve)
			for walk in block.get("walks", PackedFloat32Array()):
				if walk > 0.0:
					walk_widths[snappedf(walk, 0.1)] = true
		_check(lawn == 0.0, "no lawn between the sidewalks and the lots (%.1f m)" % lawn)
		_check(walk_widths.has(snappedf(Section.sidewalk("Local"), 0.1)), "blocks keep their streets' sidewalk widths: %s" % str(walk_widths.keys()))
		Streets.open_phase(region, district, 1)
		district.development_plan.completed_phase = 1
		var managed: Array = region.road_links.filter(func(link) -> bool: return link.managed_neighborhood_id == district.id and link.road_class == "Arterial")
		_check(not managed.is_empty(), "the arterial line becomes region arterials the district manages")
		for link in managed:
			_check(link.lanes_per_direction >= 2 and link.section == "", "a district arterial has two lanes each way on its class's right of way")
			_check(Section.row_m(Section.link_section(link)) == 30.0, "it holds 30 m")
	_finish()


func _edges_on(layout, line_key: String) -> Array:
	var result: Array = []
	for edge_id in range(layout.edges.size()):
		var ends: Vector2 = layout.edges[edge_id]
		if Lines.painted({line_key: "x"}, layout.nodes[int(ends.x)], layout.nodes[int(ends.y)]) != "":
			result.append(edge_id)
	return result


func _finish() -> void:
	for error in errors:
		push_error(error)
	quit(1 if not errors.is_empty() else 0)


func _check(ok: bool, message: String) -> void:
	if not ok:
		errors.append(message)
