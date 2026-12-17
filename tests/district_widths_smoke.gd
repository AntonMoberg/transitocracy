extends SceneTree
## Districts zoned with a wider right of way (placement["widths"]): their
## streets take the class preset on that land, the rest is reserve lawn in
## front of the houses, and their collectors carry it onto the road network.

const TestWorld = preload("res://tests/test_world.gd")
const Templates = preload("res://scripts/simulation/district_templates.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const Streets = preload("res://scripts/simulation/street_network.gd")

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
		_finish()
		return
	var narrow: Dictionary = Templates.layout_for(region, city, placement)
	var wide_placement: Dictionary = placement.duplicate()
	wide_placement["widths"] = {"Local": 20.0, "Collector": 22.0, "Arterial": 30.0}
	_check(Templates.placement_key(city, wide_placement) != Templates.placement_key(city, placement), "the widths are part of the placement")
	var wide: Dictionary = Templates.layout_for(region, city, wide_placement)
	_check(wide.layout.edges.size() == narrow.layout.edges.size() and wide.layout.nodes == narrow.layout.nodes, "a wider right of way keeps the streets where they were")
	_check(narrow.layout.row_widths.is_empty(), "the narrowest widths are the presets")
	var local_edge := -1
	for edge_id in range(wide.layout.edges.size()):
		if wide.layout.classes[edge_id] == "Local":
			local_edge = edge_id
			break
	_check(local_edge >= 0, "the district has local streets")
	if local_edge >= 0:
		var id: String = Section.edge_section(wide.layout, local_edge)
		_check(id == "local-1@20", "a local street on 20 m (%s)" % id)
		_check(Section.edge_section(narrow.layout, local_edge) == "local-1", "a local street on its preset")
		_check(is_equal_approx(Section.front(id), 10.0 - 8.2), "the unused land is lawn")
	var outcome: Dictionary = Templates.apply(region, city, wide_placement)
	_check(outcome.get("ok", false), "the wide district is built: %s" % outcome.get("reason", ""))
	if outcome.get("ok", false):
		var district = region.neighborhoods[-1]
		_check(district.street_layout.row_widths.get("Local", 0.0) == 20.0, "the district keeps its widths")
		var lawn := 0.0
		for block in district.street_layout.blocks:
			for reserve in block.get("reserves", PackedFloat32Array()):
				lawn = maxf(lawn, reserve)
		_check(lawn >= 1.5, "houses stand back behind the lawn (%.2f m)" % lawn)
		Streets.open_phase(region, district, 1)
		district.development_plan.completed_phase = 1
		var widened := 0
		var collectors := 0
		for link in region.road_links:
			if link.managed_neighborhood_id == district.id and link.road_class == "Collector":
				collectors += 1
			if link.managed_neighborhood_id == district.id and link.road_class == "Collector" and link.section == "@22":
				widened += 1
				_check(is_equal_approx(Section.row_m(Section.link_section(link)), 22.0), "a collector link on its district's right of way")
		print("collector links on 22 m: %d of %d" % [widened, collectors])
		_check(widened == collectors, "every collector the district builds is on its right of way")
	_arterial_setback(region, city)
	_finish()


## A district lining an arterial, zoned to hold 40 m for it: its blocks along
## the arterial keep back further than on the arterial's own 30 m.
func _arterial_setback(region, city: int) -> void:
	var center: Vector2 = region.cities[city].center_km
	var placement: Dictionary = {}
	for link in region.road_links:
		if not placement.is_empty():
			break
		if link.road_class != "Arterial" or link.section != "" or link.length_km < 0.4 or link.points[0].distance_to(center) > 4.0:
			continue
		var along: Vector2 = (link.points[-1] - link.points[0]).normalized()
		var middle: Vector2 = (link.points[0] + link.points[-1]) * 0.5
		for side in [1.0, -1.0]:
			var candidate: Dictionary = Templates.snap(region, city, Templates.PRESETS[0], middle + along.orthogonal() * side * 0.2, 0)
			if not candidate.is_empty() and candidate.get("snapped", []).has("road") and Templates.check(region, city, candidate).is_empty() and not Templates.buildable(region, city, candidate).is_empty():
				placement = candidate
				break
	_check(not placement.is_empty(), "a district fits along an arterial")
	if placement.is_empty():
		return
	placement["widths"] = {"Arterial": 40.0}
	var outcome: Dictionary = Templates.apply(region, city, placement)
	_check(outcome.get("ok", false), "the district along the arterial is built: %s" % outcome.get("reason", ""))
	if not outcome.get("ok", false):
		return
	var layout = region.neighborhoods[-1].street_layout
	_check(layout.row_widths.get("Arterial", 0.0) == 40.0, "the district keeps the arterial's width")
	var held: float = _lawn(layout)
	layout.row_widths.erase("Arterial")
	Streets.mark_fronts(region, layout)
	var own: float = _lawn(layout)
	print("lawn along the arterial: %.1f m held at 40 m, %.1f m on its own 30 m" % [held, own])
	_check(held > own + 1.0, "blocks along an arterial keep back for the width the district holds")


func _lawn(layout) -> float:
	var total := 0.0
	for block in layout.blocks:
		for reserve in block.get("reserves", PackedFloat32Array()):
			total += float(reserve)
	return total


func _finish() -> void:
	for error in errors:
		push_error(error)
	quit(1 if not errors.is_empty() else 0)


func _check(ok: bool, message: String) -> void:
	if not ok:
		errors.append(message)
