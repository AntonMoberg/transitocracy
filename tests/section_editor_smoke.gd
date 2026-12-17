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
	main._choose_hud_tool(6)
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
	await _road_tool(main, collector, bus)
	main._undo()
	await _rebuilt(main)
	live = main.region.road_links[RoadGraph.link_index(main.region, collector.id)]
	_check(live.section == "", "Undo takes it back")
	_finish()


## Roads › Road: the same editor designs the roads drawn. Presets, Copy
## from road and dragging in the diagram all change what the draw tool draws.
func _road_tool(main, collector, bus: String) -> void:
	main._choose_hud_tool(1)
	var tool = main.section_tool
	await process_frame
	_check(tool.visible and tool.mode == tool.DESIGN and main.road_draw_selector.visible, "the Road tool shows the design editor and drawing modes")
	_check(main.road_draw.road_class == "Collector" and main.road_draw.section == "", "it starts as an ordinary collector")
	tool.use_preset(Section.transitway(Section.TRAM), "Collector")
	_check(main.road_draw.section == Section.transitway(Section.TRAM), "the Tramway preset draws a tramway")
	tool.copy_button.button_pressed = true
	_check(tool.copying and main.map_view.road_tool == tool.TITLE, "Copy from road lets clicks pick a street")
	main._on_road_link_clicked(collector.id, collector.points[0])
	_check(not tool.copying and Section.strips(main.road_draw.section) == Section.strips(bus) and Section.row_m(main.road_draw.section) >= Section.row_m(bus) and main.map_view.road_tool == tool.ROAD, "copying takes the road's section (%s)" % main.road_draw.section)
	tool.role = "Arterial"
	tool.use_preset(Section.transitway(Section.BUS), "Collector")
	tool.role_selector.item_selected.emit(1)
	_check(tool.design_problem() != "", "an arterial without a car lane is refused")
	tool.use_preset(Section.preset_id("Collector", 1), "Collector")
	# Drag the car lane's outer edge a metre out, and the right of way's handle.
	var frame: Dictionary = tool._frame()
	var car: int = tool.strips.map(func(strip: Array) -> String: return strip[0]).find(Section.CAR)
	var edge_x: float = frame.middle + float(tool._spans()[car][1]) * frame.scale
	var y: float = frame.top + frame.height * 0.5
	var lane_m: float = float(tool.strips[car][1])
	tool._diagram_input(_press(Vector2(edge_x, y), true))
	tool._diagram_input(_motion(Vector2(edge_x + frame.scale * 1.0, y)))
	tool._diagram_input(_press(Vector2(edge_x + frame.scale * 1.0, y), false))
	_check(absf(float(tool.strips[car][1]) - (lane_m + 1.0)) < 0.06 and tool.selected == car, "dragging a strip's edge resizes it (%.2f m)" % float(tool.strips[car][1]))
	_check(main.road_draw.section != "" and Section.car_lanes(main.road_draw.section) == 1, "the wider lane is what gets drawn")
	frame = tool._frame()
	var row_x: float = frame.middle + tool.row_m * 0.5 * frame.scale
	var wider: float = tool.row_m + 4.0
	tool._diagram_input(_press(Vector2(row_x, 6.0), true))
	tool._diagram_input(_motion(Vector2(frame.middle + wider * 0.5 * frame.scale, 6.0)))
	tool._diagram_input(_press(Vector2(frame.middle + wider * 0.5 * frame.scale, 6.0), false))
	_check(absf(tool.row_m - wider) <= 0.5, "dragging the handle widens the right of way (%.1f m)" % tool.row_m)
	# Clicking a strip selects it; dragging it moves it.
	frame = tool._frame()
	var spans: Array = tool._spans()
	# The inner car lane dragged out past the sidewalk: it moves out past
	# the other car lane and stops at the parking (lanes keep inside it).
	tool.add_strip(Section.CAR)
	frame = tool._frame()
	spans = tool._spans()
	var lane: int = tool.strips.map(func(strip: Array) -> String: return strip[0]).find(Section.CAR)
	var first_x: float = frame.middle + (float(spans[lane][0]) + float(spans[lane][1])) * 0.5 * frame.scale
	var last_x: float = frame.middle + (float(spans[-1][0]) + float(spans[-1][1])) * 0.5 * frame.scale
	var moved: Array = tool.strips[lane]
	tool._diagram_input(_press(Vector2(first_x, y), true))
	tool._diagram_input(_motion(Vector2(last_x, y)))
	tool._diagram_input(_press(Vector2(last_x, y), false))
	var kinds_now: Array = tool.strips.map(func(strip: Array) -> String: return strip[0])
	var now := -1
	for at in range(tool.strips.size()):
		if is_same(tool.strips[at], moved):
			now = at
	_check(now == lane + 1 and kinds_now[now + 1] == Section.PARKING, "dragging a strip moves it, a lane no further than the parking (%s, at %d)" % [str(kinds_now), now])
	# A palette tile dropped on the street adds a strip there; a strip dragged
	# off the street goes.
	tool.use_preset(Section.preset_id("Collector", 1), "Collector")
	frame = tool._frame()
	spans = tool._spans()
	var count: int = tool.strips.size()
	var drop_at := Vector2(frame.middle + float(spans[1][1]) * frame.scale - 1.0, y)
	_check(tool._can_drop(drop_at, {"section_strip": Section.BIKE}), "the street takes a dropped tile")
	tool._drop_tile(drop_at, {"section_strip": Section.BIKE})
	_check(tool.strips.size() == count + 1 and tool.strips[2][0] == Section.BIKE and tool.sides[1][2][0] == Section.BIKE, "a dropped bike lane lands where it was dropped, both sides (%s)" % str(tool.strips))
	frame = tool._frame()
	spans = tool._spans()
	var bike_x: float = frame.middle + (float(spans[2][0]) + float(spans[2][1])) * 0.5 * frame.scale
	tool._diagram_input(_press(Vector2(bike_x, y), true))
	tool._diagram_input(_motion(Vector2(bike_x, y + 20.0)))
	tool._diagram_input(_motion(Vector2(bike_x, tool.diagram.size.y + 80.0)))
	tool._diagram_input(_press(Vector2(bike_x, tool.diagram.size.y + 80.0), false))
	_check(tool.strips.size() == count and not tool.strips.any(func(strip: Array) -> bool: return strip[0] == Section.BIKE), "a strip dragged off the street is taken away")
	# Right of way buttons.
	tool.row_buttons[20.0].pressed.emit()
	_check(is_equal_approx(tool.row_m, 20.0) and tool.row_buttons[20.0].button_pressed, "a right of way button sets the land (%.1f m)" % tool.row_m)
	# Unmirrored: a bus lane on one side only.
	tool.mirror_box.button_pressed = false
	_check(not tool.mirror, "Mirror can be turned off")
	frame = tool._frame()
	spans = tool._spans(0)
	tool._drop_tile(Vector2(frame.middle + float(spans[1][1]) * frame.scale - 1.0, y), {"section_strip": Section.BUS})
	var one_side: String = main.road_draw.section
	_check(Section.count(one_side, Section.BUS, 1, 0) == 1 and Section.count(one_side, Section.BUS, 1, 1) == 0 and not Section.mirrored(one_side), "a strip dropped unmirrored is on one side only (%s)" % one_side)
	_check(Section.problems(one_side).is_empty() and tool.design_problem() == "", "the one-sided section is valid")
	tool.mirror_box.button_pressed = true
	_check(Section.mirrored(main.road_draw.section) or main.road_draw.section == "", "Mirror on makes the sides alike again")
	# A bus lane dropped past the sidewalk of an arterial goes inside its
	# kerb, in the room its reserve lawn kept.
	tool.use_preset(Section.preset_id("Arterial", 2), "Arterial")
	frame = tool._frame()
	spans = tool._spans()
	tool._drop_tile(Vector2(frame.middle + float(spans[-1][1]) * frame.scale + 2.0, y), {"section_strip": Section.BUS})
	var kinds: Array = tool.strips.map(func(strip: Array) -> String: return strip[0])
	_check(kinds.find(Section.BUS) >= 0 and kinds.find(Section.BUS) < kinds.find(Section.KERB), "a lane dropped outside the kerb lands inside it (%s)" % str(kinds))
	_check(not kinds.has(Section.RESERVE) or tool.strips[kinds.find(Section.RESERVE)][1] < 1.0, "the reserve lawn gives up its room")
	_check(tool.design_problem() == "" and tool.row_m <= 30.0, "the widened arterial fits its 30 m (%s, %.1f m)" % [tool.design_problem(), tool.row_m])
	main._choose_hud_tool(6)
	await process_frame


static func _press(at: Vector2, pressed: bool) -> InputEventMouseButton:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.pressed = pressed
	event.position = at
	return event


static func _motion(at: Vector2) -> InputEventMouseMotion:
	var event := InputEventMouseMotion.new()
	event.position = at
	return event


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
