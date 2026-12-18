extends SceneTree
## The district tool in the running game: hovering shows a snapped ghost
## quickly, R turns it, a click builds the district on the background worker,
## the step can be undone, Add shape stages a second shape with the first as
## one district (pulled against it from further off), and Esc stops placing.

const Fixture = preload("res://tests/ui_fixture.gd")
const Templates = preload("res://scripts/simulation/district_templates.gd")

var errors := PackedStringArray()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = await Fixture.attach(self)
	main.playing = false
	main.dev_mode_enabled = true
	main.region.dev_mode = true
	main._on_map_mode_selected(2)
	main.district_buttons["rect"].emit_signal("pressed")
	if not main.map_view.district_placing.begins_with("rect:") or not main.district_buttons["rect"].button_pressed:
		return _finish(["Pressing a shape did not start placing it"])
	if not main.hud.shape_bar.visible or main.hud.shape_row.get_child_count() < Templates.SHAPES.size() + 4:
		errors.append("The shape bar must show every district shape while Zoning is open")
	# The settings change the district being placed.
	main.district_settings.block.select(Templates.BLOCK_SIZES.find([3, 2]))
	main.district_settings.block.item_selected.emit(Templates.BLOCK_SIZES.find([3, 2]))
	main.district_settings.width.value = 3
	main.district_settings.depth.value = 5
	if main.map_view.district_placing != "rect:3x2:3x5":
		errors.append("The block and size settings did not change the district (%s)" % main.map_view.district_placing)
	# A T-shape takes the arm: its stem and bar thickness.
	main.district_buttons["t"].emit_signal("pressed")
	main.district_settings.width.value = 7
	main.district_settings.arm.value = 3
	var t_shape: Dictionary = Templates.by_id(main.map_view.district_placing)
	if main.map_view.district_placing != "t:3x2:7x5x3" or t_shape.cells.size() != 8:
		errors.append("The T-shape's arm did not change it (%s)" % main.map_view.district_placing)
	main.district_settings.width.value = 3
	main.district_buttons["rect"].emit_signal("pressed")
	if main.district_settings.arm.editable:
		errors.append("A rectangle has no arm to set")
	if main.info_view != "Growth":
		errors.append("Placing must show where the town wants to grow (the Growth view)")
	if main.hud.demand_meter.values.is_empty():
		errors.append("The demand meter shows nothing")
	else:
		print("Demand: homes %.2f, jobs %.2f" % [main.hud.demand_meter.values.homes, main.hud.demand_meter.values.jobs])
	var city: int = main.region.start_city_id
	var center: Vector2 = main.region.cities[city].center_km
	# Find a spot where the selected template can be built.
	var spot := Vector2.INF
	var slowest := 0.0
	for ring in range(1, 10):
		for step in range(12):
			var cursor: Vector2 = center + Vector2.from_angle(TAU * float(step) / 12.0) * 0.3 * float(ring)
			var started: int = Time.get_ticks_usec()
			main.map_view.district_hovered.emit(cursor)
			slowest = maxf(slowest, (Time.get_ticks_usec() - started) / 1000.0)
			if main.map_view.district_ghost.get("ok", false):
				spot = cursor
				break
		if spot != Vector2.INF:
			break
	print("Slowest ghost update: %.2f ms" % slowest)
	if slowest > 50.0: # (three frames at 60 fps; slower under a loaded test run)
		errors.append("Updating the ghost blocked the frame for %.1f ms" % slowest)
	if spot == Vector2.INF:
		return _finish(["No valid spot for a district near the town"])
	if main.map_view.district_ghost.streets.is_empty():
		errors.append("The ghost shows no streets")
	var axis: Vector2 = main.map_view.district_ghost.placement.axis
	main._turn_district()
	if absf(main.map_view.district_ghost.placement.axis.dot(axis)) > 0.01 and main.map_view.district_ghost.placement.snapped.is_empty():
		errors.append("R did not turn the district")
	main._turn_district(); main._turn_district(); main._turn_district()
	main.map_view.district_hovered.emit(spot)
	var count: int = main.region.neighborhoods.size()
	var stage_started: int = Time.get_ticks_msec()
	main.map_view.district_clicked.emit(spot)
	print("Staging the district took %d ms" % (Time.get_ticks_msec() - stage_started))
	# The click stages it: blocks show their types, and stay put while the
	# cursor moves.
	var staged: Dictionary = main.district_staged
	var chosen_fabrics: Dictionary = {}
	if staged.is_empty() or main.map_view.district_ghost.get("tiles", []).is_empty():
		errors.append("Clicking did not stage the district's blocks (%s)" % main.district_status.text)
	else:
		main.map_view.district_hovered.emit(spot + Vector2(0.3, 0.3))
		if not main.map_view.district_ghost.get("staged", false):
			errors.append("Moving the cursor moved a staged district")
		# Click one block, shift-click a second, and make both row houses.
		var picks: Array = staged.auto.keys().slice(0, 2)
		main.map_view.district_block_clicked.emit(main.UrbanFabric.block_center(staged.layout.blocks[picks[0]]), false)
		main.map_view.district_block_clicked.emit(main.UrbanFabric.block_center(staged.layout.blocks[picks[1]]), true)
		if main.district_staged.selected.size() != 2:
			errors.append("Shift-click did not add a block to the selection (%d selected)" % main.district_staged.selected.size())
		main._set_staged_fabric(main.UrbanFabric.ROWS)
		for index in picks:
			chosen_fabrics[index] = main.UrbanFabric.ROWS
		if main.district_staged.chosen != chosen_fabrics:
			errors.append("The palette did not set the selected blocks: %s" % main.district_staged.chosen)
		# Streets mode: pick a local street's line and make it a collector.
		main.streets_mode_button.button_pressed = true
		if not main.street_class_buttons[2].visible or main.fabric_type_buttons[0].visible:
			errors.append("Streets mode must show the street classes in place of the block types")
		var layout = main.district_staged.layout
		var local := -1
		for edge_id in range(layout.edges.size()):
			if layout.classes[edge_id] == "Local":
				local = edge_id
				break
		if local >= 0:
			var ends: Vector2 = layout.edges[local]
			main.map_view.district_block_clicked.emit((layout.nodes[int(ends.x)] + layout.nodes[int(ends.y)]) * 0.5, false)
			if main.district_staged.lines.size() != 1:
				errors.append("Clicking a street must pick its line")
			main._set_staged_street_class("Collector")
			if main.district_staged.placement.get("street_classes", {}).size() != 1 or main.district_staged.layout.classes[local] != "Collector":
				errors.append("Picking Collector must make the line a collector: %s" % str(main.district_staged.placement.get("street_classes", {})))
			if not main.map_view.district_ghost.get("lines", []).any(func(line: Dictionary) -> bool: return line.selected and line["class"] == "Collector"):
				errors.append("The ghost must show the picked line by its class")
			if main.district_staged.chosen != chosen_fabrics:
				errors.append("Chosen block types must stay with their blocks: %s" % main.district_staged.chosen)
			main._set_staged_street_class("Auto")
			if main.district_staged.placement.has("street_classes"):
				errors.append("Auto must take the class back off")
		main.streets_mode_button.button_pressed = false
		main._build_staged_district()
	var deadline: int = Time.get_ticks_msec() + 120000
	while main.road_rebuild_thread != null and Time.get_ticks_msec() < deadline:
		await process_frame
	await process_frame
	if main.region.neighborhoods.size() != count + 1:
		errors.append("Placing did not add a district (%s)" % main.district_status.text)
	else:
		var district = main.region.neighborhoods[-1]
		print("Placed %s: %d blocks; status: %s" % [district.name, district.street_layout.blocks.size(), main.district_status.text.split("\n")[0]])
		if district.development_plan == null or not district.development_plan.active:
			errors.append("The placed district is not growing")
		for index in chosen_fabrics:
			var block: Dictionary = district.street_layout.blocks[index]
			if block.get("fabric", "") != chosen_fabrics[index] or block.get("fabric_auto", true):
				errors.append("Block %d was built as %s, not the chosen %s" % [index, block.get("fabric", "-"), chosen_fabrics[index]])
		for index in staged.get("auto", {}):
			if not chosen_fabrics.has(index) and district.street_layout.blocks[index].get("fabric", "") != staged.auto[index]:
				errors.append("Block %d was built as %s, not the previewed %s" % [index, district.street_layout.blocks[index].get("fabric", "-"), staged.auto[index]])
				break
		await _redesign(main, district.id)
		main._undo()
		deadline = Time.get_ticks_msec() + 60000
		while main.region.neighborhoods.size() != count and Time.get_ticks_msec() < deadline:
			await process_frame
		if main.region.neighborhoods.size() != count:
			errors.append("Undo did not remove the placed district")
	# Add shape: a second shape snapped against the staged one, staged with
	# it as one district; Esc while adding goes back to the district.
	main._choose_district(Templates.make_id("rect", [3, 2], [3, 3]))
	main.map_view.district_hovered.emit(spot)
	main.map_view.district_clicked.emit(spot)
	if main.district_staged.is_empty():
		errors.append("Could not stage a district to add a shape to (%s)" % main.district_status.text)
	else:
		var first_outline: PackedVector2Array = Templates.outline(main.district_staged.placement)
		main._add_staged_shape()
		if main.district_fusing.is_empty() or not main.district_staged.is_empty():
			errors.append("Add shape did not go back to placing a shape to add")
		main._dismiss_hud()
		if main.district_staged.is_empty() or Templates.outline(main.district_staged.placement) != first_outline:
			errors.append("Esc while adding a shape did not stage the district again")
		main._add_staged_shape()
		var box: Rect2 = Rect2(first_outline[0], Vector2.ZERO)
		for point in first_outline: box = box.expand(point)
		# Hovered well off the district, the shape is pulled against it; far
		# off, it shows on its own, refused, with the district as it is.
		var pulled := false
		for offset in [Vector2(box.size.x * 0.5 + 0.35, 0), Vector2(-box.size.x * 0.5 - 0.35, 0), Vector2(0, box.size.y * 0.5 + 0.35), Vector2(0, -box.size.y * 0.5 - 0.35)]:
			var hover_started: int = Time.get_ticks_usec()
			main.map_view.district_hovered.emit(box.get_center() + offset)
			print("Pulled ghost update: %.2f ms" % ((Time.get_ticks_usec() - hover_started) / 1000.0))
			if main.map_view.district_ghost.placement.get("parts", []).size() == 2 and not main.map_view.district_ghost.has("detached"):
				pulled = true
				break
		if not pulled:
			errors.append("A shape hovered 350 m off the district was not pulled against it")
		main.map_view.district_hovered.emit(box.get_center() + Vector2(3.0, 3.0))
		if not main.map_view.district_ghost.has("detached") or main.map_view.district_ghost.ok:
			errors.append("A shape far from the district does not show on its own, refused")
		var added := Vector2.INF
		for offset in [Vector2(box.size.x * 0.5 + 0.15, 0), Vector2(-box.size.x * 0.5 - 0.15, 0), Vector2(0, box.size.y * 0.5 + 0.12), Vector2(0, -box.size.y * 0.5 - 0.12)]:
			main.map_view.district_hovered.emit(box.get_center() + offset)
			if main.map_view.district_ghost.get("ok", false):
				added = box.get_center() + offset
				break
		if added == Vector2.INF:
			errors.append("No spot beside the staged district to add a shape (%s)" % main.district_status.text)
		else:
			main.map_view.district_clicked.emit(added)
			if main.district_staged.is_empty() or main.district_staged.placement.get("parts", []).size() != 2:
				errors.append("Clicking did not stage both shapes as one district")
			else:
				print("Fused district staged: %d blocks" % main.district_staged.layout.blocks.size())
	main._dismiss_hud()
	# Fill a gap between districts with a park.
	main._choose_district("fill:Park")
	var gap_point := Vector2.INF
	for y in range(-15, 16):
		for x in range(-15, 16):
			var point: Vector2 = center + Vector2(x, y) * 0.07
			if gap_point == Vector2.INF and load("res://scripts/simulation/gap_fill.gd").find(main.region, city, point).has("polygon"):
				gap_point = point
	if gap_point == Vector2.INF:
		errors.append("No gap to fill in the town")
	else:
		main.map_view.district_hovered.emit(gap_point)
		if not main.map_view.district_ghost.get("ok", false) or not main.map_view.district_ghost.has("fill"):
			errors.append("Hovering a gap shows no fill (%s)" % main.district_status.text)
		var before: int = main.region.neighborhoods.size()
		main.map_view.district_clicked.emit(gap_point)
		var wait: int = Time.get_ticks_msec() + 120000
		while main.road_rebuild_thread != null and Time.get_ticks_msec() < wait:
			await process_frame
		await process_frame
		if main.region.neighborhoods.size() != before + 1 or not main.region.neighborhoods[-1].street_layout.blocks[0].park:
			errors.append("Filling the gap did not add a park (%s)" % main.district_status.text)
		else:
			print("Filled: %s" % main.district_status.text)
	main._dismiss_hud()
	if main.info_view == "Growth":
		errors.append("Stopping placement must restore the previous map view")
	if not main.map_view.district_placing.is_empty() or main.district_buttons["rect"].button_pressed:
		errors.append("Esc must stop placing")
	_finish(errors)


## Redesign streets on the built district: a line raised to an arterial is
## previewed, built, and taken back by Undo.
func _redesign(main, district_id: int) -> void:
	main.redesign_district_streets(district_id)
	if not main.district_staged.has("redesign") or not main.streets_mode_button.button_pressed:
		errors.append("Redesign streets did not open Streets mode on the district")
		return
	var layout = main.region.neighborhoods[district_id].street_layout
	var classes_before: PackedStringArray = layout.classes.duplicate()
	var local := -1
	for edge_id in range(layout.edges.size()):
		if layout.classes[edge_id] == "Local" and not layout.closed_edges.has(edge_id):
			local = edge_id
			break
	if local < 0:
		errors.append("The district has no local street to redesign")
		return
	var ends: Vector2 = layout.edges[local]
	main.map_view.district_block_clicked.emit((layout.nodes[int(ends.x)] + layout.nodes[int(ends.y)]) * 0.5, false)
	main._set_staged_street_class("Arterial")
	var preview: Dictionary = main.district_staged.get("preview", {})
	print("Redesign preview: %s" % main.district_status.text)
	if preview.is_empty() or preview.has("reason") or preview.edges.is_empty():
		errors.append("The redesign preview shows nothing: %s" % main.district_status.text)
		main._unstage_district(false)
		return
	if not main.district_status.text.contains("$"):
		errors.append("The redesign preview must show its cost: %s" % main.district_status.text)
	main._build_staged_district()
	var deadline: int = Time.get_ticks_msec() + 120000
	while main.road_rebuild_thread != null and Time.get_ticks_msec() < deadline:
		await process_frame
	await process_frame
	if main.region.neighborhoods[district_id].street_layout.classes[local] != "Arterial":
		errors.append("Building the redesign did not raise the street (%s)" % main.district_status.text)
		return
	if main.undo_stack.entries.back().get("label", "") != "Redesign streets":
		errors.append("The redesign is not on the undo stack")
	main._undo()
	deadline = Time.get_ticks_msec() + 60000
	while main.region.neighborhoods[district_id].street_layout.classes != classes_before and Time.get_ticks_msec() < deadline:
		await process_frame
	if main.region.neighborhoods[district_id].street_layout.classes != classes_before:
		errors.append("Undo did not take the redesign back")


func _finish(found) -> void:
	if found.is_empty():
		print("District placement UI: PASS")
	else:
		push_error("; ".join(found))
	quit(0 if found.is_empty() else 1)
