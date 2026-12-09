extends SceneTree
## Placed districts: templates snap to district edges and main roads, refuse
## bad spots, and grow streets and blocks when placed.

const Setup = preload("res://scripts/simulation/region_setup.gd")
const Templates = preload("res://scripts/simulation/district_templates.gd")
const Geography = preload("res://scripts/simulation/state_geography.gd")

var errors := PackedStringArray()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var region = Setup.build(7, 0.1).region
	region.dev_mode = true
	var city: int = region.start_city_id
	var center: Vector2 = region.cities[city].center_km
	var placed := 0
	var snapped_to_district := 0
	var reasons: Dictionary = {}
	for template_id in Templates.PRESETS:
		var template: Dictionary = Templates.by_id(template_id)
		var placement: Dictionary = Templates.first_fit(region, city, template_id, center, 4.0)
		if placement.is_empty():
			reasons["no spot"] = int(reasons.get("no spot", 0)) + 1
			continue
		if placement.snapped.has("district"):
			snapped_to_district += 1
		var polygon: PackedVector2Array = Templates.outline(placement)
		var outcome: Dictionary = Templates.apply(region, city, placement)
		if not outcome.get("ok", false):
			reasons[outcome.get("reason", "?")] = int(reasons.get(outcome.get("reason", "?"), 0)) + 1
			continue
		placed += 1
		var district = region.neighborhoods[-1]
		if district.street_layout.blocks.size() < 2:
			errors.append("%s placed with only %d blocks" % [template.id, district.street_layout.blocks.size()])
		if absf(Geography.polygon_area(district.street_layout.polygon) - Geography.polygon_area(polygon)) > 0.002:
			errors.append("%s: the district's outline is not the template's" % template.id)
		print("placed %s: %d blocks, %d streets, snapped to %s" % [template.id, district.street_layout.blocks.size(), district.street_layout.edges.size(), placement.snapped])
	print("placed %d of %d templates, %d snapped to a district; refused: %s" % [placed, Templates.PRESETS.size(), snapped_to_district, reasons])
	if placed < Templates.PRESETS.size() - 3:
		errors.append("Only %d of %d templates could be placed" % [placed, Templates.PRESETS.size()])
	if snapped_to_district == 0:
		errors.append("No placement snapped to a district's edge")
	# Every placed district joins the town's roads once its first step opens.
	var Streets = load("res://scripts/simulation/street_network.gd")
	for n in region.neighborhoods:
		if n.city_id == city and n.street_layout != null and not n.initially_developed and n.development_plan.completed_phase == 0:
			Streets.open_phase(region, n, 1)
			n.development_plan.completed_phase = 1
	var rooted: PackedByteArray = load("res://scripts/simulation/road_graph.gd").neighborhoods_connected_to_start(region)
	for n in region.neighborhoods:
		if n.city_id == city and n.street_layout != null and rooted[n.id] == 0:
			errors.append("%s is not joined to the town's roads" % n.name)
	# Placed districts never overlap.
	var outlines: Array = []
	for n in region.neighborhoods:
		if n.city_id == city and n.street_layout != null:
			outlines.append(n.street_layout.polygon)
	for i in range(outlines.size()):
		for j in range(i + 1, outlines.size()):
			var anchor: Vector2 = outlines[i][0]
			var a := PackedVector2Array()
			var b := PackedVector2Array()
			for p in outlines[i]: a.append(p - anchor)
			for p in outlines[j]: b.append(p - anchor)
			var shared := 0.0
			for part in Geometry2D.intersect_polygons(a, b):
				shared += Geography.polygon_area(part)
			if shared > Templates.OVERLAP_KM2 * 2.0:
				errors.append("Districts overlap by %.4f km²" % shared)
	if errors.is_empty():
		print("District placement: PASS")
	else:
		push_error("; ".join(errors))
	quit(0 if errors.is_empty() else 1)
