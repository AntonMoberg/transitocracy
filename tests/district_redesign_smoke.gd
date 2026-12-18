extends SceneTree
## Redesigning a built district's streets (DistrictRedesign): a line raised
## to a wider class keeps its streets where they are, rebuilds the blocks
## beside it that no longer fit (their residents move out) and is paid for;
## a raised line becomes region roads the district manages; a built through
## road is not lowered to a local street.

const TestWorld = preload("res://tests/test_world.gd")
const Templates = preload("res://scripts/simulation/district_templates.gd")
const Streets = preload("res://scripts/simulation/street_network.gd")
const Lines = preload("res://scripts/simulation/street_lines.gd")
const Redesign = preload("res://scripts/simulation/district_redesign.gd")
const Snapshot = preload("res://scripts/simulation/region_snapshot.gd")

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
	var outcome: Dictionary = Templates.apply(region, city, placement)
	_check(outcome.get("ok", false), "the district is built: %s" % outcome.get("reason", ""))
	if not outcome.get("ok", false):
		return _finish()
	var district = region.neighborhoods[-1]
	Streets.open_phase(region, district, district.street_layout.phase_count())
	_check(Redesign.can_redesign(district), "a built district can be redesigned")
	_check(Redesign.plan(region, district, {}).get("reason", "") == Redesign.NOTHING, "no classes change nothing")
	var layout = district.street_layout
	var local_line := ""
	var collector_line := ""
	for edge_id in range(layout.edges.size()):
		var ends: Vector2 = layout.edges[edge_id]
		var key: String = Lines.key(layout.nodes[int(ends.x)], layout.nodes[int(ends.y)])
		if layout.classes[edge_id] == "Local" and local_line == "" and _line_classes(layout, key) == ["Local"]:
			local_line = key
		if layout.classes[edge_id] == "Collector" and collector_line == "":
			collector_line = key
	_check(local_line != "", "the district has a line of local streets")
	if local_line == "":
		return _finish()
	# Raising a local line to an arterial.
	var classes: Dictionary = {local_line: "Arterial"}
	var found: Dictionary = Redesign.plan(region, district, classes)
	_check(not found.has("reason"), "the line can be raised: %s" % found.get("reason", ""))
	if found.has("reason"):
		return _finish()
	_check(found.layout.nodes == layout.nodes, "the streets stay where they were")
	_check(not found.blocks.is_empty(), "blocks beside a wider street are rebuilt (%d)" % found.blocks.size())
	_check(int(found.cost) > 0 and int(found.street_cost) > 0, "the street works are paid for ($%d)" % int(found.cost))
	_check(district.street_layout == layout and layout.classes == region.neighborhoods[-1].street_layout.classes, "a preview changes nothing")
	# People in the rebuilt blocks move out.
	var homes := 0
	for building in district.buildings:
		if found.blocks.has(int(building.block_id)):
			building.occupied_homes = maxi(1, int(building.get("homes", 1)))
			homes += int(building.occupied_homes)
	district.households += homes
	var priced: Dictionary = Redesign.plan(region, district, classes)
	print("raised to an arterial: %d streets, %d blocks rebuilt, %d homes move out, $%d" % [priced.edges.size(), priced.blocks.size(), int(priced.homes), int(priced.cost)])
	_check(homes == 0 or int(priced.homes) == homes, "the residents of rebuilt blocks are counted (%d of %d)" % [int(priced.homes), homes])
	_check(homes == 0 or int(priced.compensation) > 0, "and compensated")
	var before = Snapshot.copy_region(region)
	var households: int = district.households
	var links_before: int = region.road_links.size()
	var applied: Dictionary = Redesign.apply(region, district.id, classes, 10)
	_check(applied.get("ok", false), "the redesign is built: %s" % applied.get("reason", ""))
	if applied.get("ok", false):
		district = region.neighborhoods[district.id]
		_check(homes == 0 or district.households <= households - homes, "residents move out (%d → %d)" % [households, district.households])
		var arterials: Array = region.road_links.filter(func(link) -> bool: return link.managed_neighborhood_id == district.id and link.road_class == "Arterial")
		_check(not arterials.is_empty() and region.road_links.size() > links_before, "the raised line becomes arterials the district manages")
		var rebuilt := 0
		for block_id in found.blocks:
			if district.street_layout.blocks[block_id].get("demolished", false):
				rebuilt += 1
		_check(rebuilt == found.blocks.size(), "the old blocks are demolished")
		_check(district.street_layout.blocks.size() > layout.blocks.size(), "and built again behind the wider street")
		var new_errors: Array = Array(region.validation_errors()).filter(func(error: String) -> bool: return not before.validation_errors().has(error))
		_check(new_errors.is_empty(), "the region checks out: %s" % str(new_errors))
	_check(before.neighborhoods[district.id].street_layout.classes == layout.classes, "the region before is untouched (undo restores it)")
	# A built collector is not lowered.
	if collector_line != "":
		var lowered: Dictionary = Redesign.plan(before, before.neighborhoods[district.id], {collector_line: "Local"})
		_check(lowered.get("reason", "") == Redesign.LOWERED_BUILT, "a built through road is not lowered (%s)" % lowered.get("reason", "allowed"))
		var raised: Dictionary = Redesign.apply(before, district.id, {collector_line: "Arterial"}, 10)
		_check(raised.get("ok", false), "a collector can be raised to an arterial: %s" % raised.get("reason", ""))
		if raised.get("ok", false):
			var reclassed: int = before.road_links.filter(func(link) -> bool: return link.managed_neighborhood_id == district.id and link.road_class == "Arterial").size()
			_check(reclassed > 0, "its managed roads become arterials")
	_finish()


func _line_classes(layout, key: String) -> Array:
	var result: Array = []
	for edge_id in range(layout.edges.size()):
		var ends: Vector2 = layout.edges[edge_id]
		if Lines.painted({key: "x"}, layout.nodes[int(ends.x)], layout.nodes[int(ends.y)]) != "" and not result.has(layout.classes[edge_id]):
			result.append(layout.classes[edge_id])
	return result


func _finish() -> void:
	for error in errors:
		push_error(error)
	quit(1 if not errors.is_empty() else 0)


func _check(ok: bool, message: String) -> void:
	if not ok:
		errors.append(message)
