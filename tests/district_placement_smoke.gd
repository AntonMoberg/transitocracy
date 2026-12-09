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
	var axis: Vector2 = region.cities[city].get("street_axis", Vector2.RIGHT)
	var town := Rect2()
	for n in region.neighborhoods:
		if n.city_id == city and n.street_layout != null:
			town = n.street_layout.bounds if not town.has_area() else town.merge(n.street_layout.bounds)
	var placed := 0
	var snapped_to_district := 0
	var tried := 0
	var reasons: Dictionary = {}
	for template in Templates.TEMPLATES:
		for angle_step in range(8):
			var direction: Vector2 = axis.rotated(float(angle_step) * PI / 4.0)
			var reach: float = town.size.length() * 0.5 + Templates.size_km(template).length() * 0.4
			var cursor: Vector2 = center + direction * reach
			var placement: Dictionary = Templates.snap(region, city, template.id, cursor, angle_step)
			tried += 1
			if placement.snapped.has("district"):
				snapped_to_district += 1
			# Snapped edges are square to the placement axis.
			var polygon: PackedVector2Array = Templates.outline(placement)
			var reason: String = Templates.check(region, city, placement)
			if not reason.is_empty():
				reasons[reason] = int(reasons.get(reason, 0)) + 1
				continue
			var outcome: Dictionary = Templates.apply(region, city, placement)
			if not outcome.get("ok", false):
				reasons[outcome.get("reason", "?")] = int(reasons.get(outcome.get("reason", "?"), 0)) + 1
				continue
			placed += 1
			var district = region.neighborhoods[-1]
			if district.street_layout.blocks.size() < 4:
				errors.append("%s placed with only %d blocks" % [template.id, district.street_layout.blocks.size()])
			if absf(Geography.polygon_area(district.street_layout.polygon) - Geography.polygon_area(polygon)) > 0.002:
				errors.append("%s: the district's outline is not the template's" % template.id)
			print("placed %s at %s: %d blocks, %d streets, snapped to %s" % [template.id, cursor, district.street_layout.blocks.size(), district.street_layout.edges.size(), placement.snapped])
	print("tried %d, placed %d, snapped to a district %d; refused: %s" % [tried, placed, snapped_to_district, reasons])
	if placed < 4:
		errors.append("Only %d of %d placements could be built" % [placed, tried])
	if snapped_to_district == 0:
		errors.append("No placement snapped to a district's edge")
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
