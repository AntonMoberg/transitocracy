extends SceneTree
## The Street section tool (SectionEdits, SectionTool): a street's strips
## are checked, priced and built; within its right of way nothing is
## demolished, past it a road takes land; a district street stays within its
## district's right of way; the tool applies on the worker and Undo takes it
## back.

const UiFixture = preload("res://tests/ui_fixture.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const SectionEdits = preload("res://scripts/simulation/section_edits.gd")
const Snapshot = preload("res://scripts/simulation/region_snapshot.gd")
const Lanes = preload("res://scripts/simulation/traffic_lanes.gd")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1280, 800)
	var main = await UiFixture.attach_small(self)
	main.playing = false
	var region = main.region
	var city_id: int = region.start_city_id
	# A town collector, one lane each way with parking.
	var collector = null
	for link in region.road_links:
		if link.road_class == "Collector" and link.lanes_per_direction == 1 and link.length_km > 0.2 and link.points[0].distance_to(region.cities[city_id].center_km) < 2.0:
			collector = link
			break
	_check(collector != null, "the town has a collector")
	if collector == null:
		_finish()
		return
	var target := {"link_id": collector.id}
	var before: String = Section.link_section(collector)
	_check(before == "collector-1", "a collector starts as its preset (%s)" % before)
	# The parking lane becomes a bus lane: repainted kerbside, same width.
	var strips: Array = Section.strips(before).duplicate(true)
	for index in range(strips.size()):
		if strips[index][0] == Section.PARKING:
			strips[index] = [Section.BUS, Section.PARKING_M]
	var bus: String = Section.encode(Section.row_m(before), strips)
	var preview: Dictionary = SectionEdits.preview(region, target, bus)
	_check(preview.ok, "a kerbside bus lane fits: %s" % preview.reason)
	_check(preview.land.is_empty(), "within the right of way no land is taken")
	_check(int(preview.cost) > 0 and int(preview.cost) < 1000000, "a bus lane costs a little ($%d)" % int(preview.cost))
	_check(preview.capacity_after.cars == preview.capacity_before.cars and preview.capacity_after.riders > 0.0, "cars keep their lane, buses get their own")
	# A bus lane between two car lanes is refused.
	var stray: Array = Section.strips(before).duplicate(true)
	stray.insert(1, [Section.BUS, Section.LANE_M])
	stray.insert(1, [Section.CAR, Section.LANE_M])
	_check(not SectionEdits.preview(region, target, Section.encode(30.0, stray)).ok, "a bus lane between car lanes is refused")
	# Two lanes each way and a tram pair need more land: the road takes it.
	var wide: Array = [[Section.MEDIAN, 0.35], [Section.TRAM, Section.TRAM_M], [Section.CAR, Section.LANE_M], [Section.CAR, Section.LANE_M], [Section.KERB, Section.KERB_M], [Section.VERGE, 0.8], [Section.SIDEWALK, 2.0]]
	var tram: String = Section.encode(28.0, wide)
	var widening: Dictionary = SectionEdits.preview(region, target, tram)
	_check(widening.ok, "a wider street with a tram pair: %s" % widening.reason)
	_check(not widening.land.is_empty() and float(widening.land.land_ha) >= 0.0, "past the right of way a road takes land")
	_check(int(widening.cost) > int(SectionEdits.TRAM_PER_KM * collector.length_km), "tram tracks are priced ($%d)" % int(widening.cost))
	var copy = Snapshot.copy_region(region)
	var applied: Dictionary = SectionEdits.apply(copy, target, tram)
	_check(applied.ok, "the wide section is built")
	var built = copy.road_links[RoadGraph.link_index(copy, collector.id)]
	_check(built.section == tram and built.lanes_per_direction == 2, "the road keeps its section and counts its car lanes")
	_check(copy.road_reservations.any(func(reservation: Dictionary) -> bool: return int(reservation.link_id) == collector.id and reservation.get("section", "") == tram), "its land is reserved")
	_check(RoadGraph.link_capacity(built) == RoadGraph.capacity_per_lane("Collector") * 2.0, "capacity comes from its car lanes")
	_check(not region.road_links[RoadGraph.link_index(region, collector.id)].section == tram, "the live region is untouched")
	var streets: Array = Lanes.collect(copy, city_id, Rect2(built.points[0], Vector2.ZERO).grow(0.05))
	var way: Array = streets.filter(func(street: Dictionary) -> bool: return street.key == "r%d" % collector.id)
	_check(way.size() == 1 and int(way[0].lanes) == 2 and way[0].section == tram, "the traffic layer counts its car lanes")
	# A district street keeps to its district's right of way.
	var street := Vector2i(-1, -1)
	for neighborhood in region.neighborhoods:
		var layout = neighborhood.street_layout
		if neighborhood.city_id != city_id or layout == null:
			continue
		for edge_id in range(layout.edges.size()):
			if layout.classes[edge_id] == "Local" and not layout.closed_edges.has(edge_id):
				street = Vector2i(neighborhood.id, edge_id)
				break
		if street.x >= 0:
			break
	var local_target := {"neighborhood_id": street.x, "edge_id": street.y}
	var local: String = SectionEdits.target_info(region, local_target).section
	var bike: Array = Section.strips(local).duplicate(true)
	for index in range(bike.size()):
		if bike[index][0] == Section.PARKING:
			bike[index] = [Section.BIKE, Section.PARKING_M]
	_check(SectionEdits.preview(region, local_target, Section.encode(Section.row_m(local), bike)).ok, "a district street trades parking for a bike lane")
	_check(not SectionEdits.preview(region, local_target, Section.encode(30.0, wide)).ok, "a district street stays within its district's right of way")

	# The tool: select, edit, apply on the worker, undo.
	main._navigate_to(region.city_jurisdiction_ids[city_id])
	main._on_hud_section("Roads")
	main._choose_hud_tool(9)
	var tool = main.section_tool
	_check(tool.visible and not main.road_build_button.visible, "the tool shows its editor instead of Build")
	main._on_road_link_clicked(collector.id, collector.points[0])
	_check(tool.target.get("link_id", -1) == collector.id and tool.draft() == before, "clicking a road selects it")
	var parking: int = tool.strips.map(func(strip: Array) -> String: return strip[0]).find(Section.PARKING)
	tool.set_kind(parking, Section.BUS)
	tool.set_width(parking, Section.PARKING_M)
	await process_frame
	_check(tool.draft() == bus, "the draft is the edited section (%s)" % tool.draft())
	_check(not tool.apply_button.disabled and tool.summary.text.contains("Cost"), "the editor prices it: %s" % tool.summary.text)
	tool.apply()
	await _rebuilt(main)
	var live = main.region.road_links[RoadGraph.link_index(main.region, collector.id)]
	_check(live.section == bus, "Apply builds it")
	_check(tool.draft() == bus and tool.apply_button.disabled, "the editor shows the street as built")
	main._undo()
	await _rebuilt(main)
	live = main.region.road_links[RoadGraph.link_index(main.region, collector.id)]
	_check(live.section == "", "Undo takes it back")
	_finish()


func _rebuilt(main) -> void:
	await process_frame
	var deadline: int = Time.get_ticks_msec() + 60000
	while (main.road_rebuild_thread != null or main._region_snapshot_busy()) and Time.get_ticks_msec() < deadline:
		await process_frame
	for frame in range(3):
		await process_frame


func _finish() -> void:
	print("section editor: %d failures" % failures)
	quit(1 if failures > 0 else 0)


func _check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		push_error(message)
