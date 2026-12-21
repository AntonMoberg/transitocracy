extends SceneTree
## Street policies in the running game: a line's Priority choice gives it
## its own lanes and shows their coverage, Undo takes them back and refunds
## them; the map marks treated roads and gaps while the Transit drawer is
## open; a city's inspector sets area policies from a list of options, each
## with its cost and fit, and picks streets by hand to give just those
## protected bike lanes (previewed first), edited and repealed again from
## the inspector.

const UiFixture = preload("res://tests/ui_fixture.gd")
const LineSmoke = preload("res://tests/transit_line_smoke.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const Policies = preload("res://scripts/simulation/street_policies.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
var errors: Array[String] = []


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = await UiFixture.attach_small(self)
	main.playing = false
	var region = main.region
	var city_id: int = region.start_city_id
	var city_area: int = region.city_jurisdiction_ids[city_id]
	main._navigate_to(city_area)
	await _frames(20)
	main.hud.select_section("Transit")
	await _frames(5)
	_check(main.map_view.policy_overlay, "the Transit drawer shows street policies on the map")
	var points: Array = LineSmoke.stop_points_across(region, city_id, 6)
	var plan: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.BUS, points)
	if not plan.ok:
		return _finish("no bus line: %s" % plan.reason)
	var line: Dictionary = TransitNetwork.add_line(region, plan.line, main._current_day_key())
	main._on_transit_changed()
	var choice: OptionButton = _priority_choice(main.transit_tool.lines_box)
	_check(choice != null and choice.selected == 0, "each bus line offers a Priority choice, None to start")
	if choice == null:
		return _finish()
	var treasury: float = region.jurisdictions[city_area].treasury
	choice.select(1)
	choice.item_selected.emit(1)
	await _frames(2)
	var policy: Dictionary = Policies.line_policy(region, int(line.id))
	_check(not policy.is_empty() and not policy.options.road_diet, "Own lanes where they fit enacts the line's policy")
	_check(region.dev_mode or region.jurisdictions[city_area].treasury < treasury, "own lanes are paid for")
	_check(_text_in(main.transit_tool.lines_box).contains("On "), "the line shows how much of its way has them")
	_check(not main.map_view.street_policy_items().is_empty(), "the map marks the line's lanes")
	var bus_links: int = region.road_links.filter(func(link) -> bool: return link.treatments.has(Section.BUS_LANE)).size()
	_check(bus_links > 0, "roads along the line get bus lanes")
	var gap_text: String = ""
	for item in main.map_view.street_policy_items():
		if item.gap:
			gap_text = Policies.KIND_NAMES[Section.BUS_LANE]
			_check(String(item.text).contains("missing here"), "a gap says why in its tooltip (%s)" % item.text)
			break
	main._undo()
	await _frames(2)
	_check(Policies.line_policy(region, int(line.id)).is_empty(), "Undo takes the priority back")
	_check(is_equal_approx(region.jurisdictions[city_area].treasury, treasury), "and refunds it")
	_check(region.road_links.filter(func(link) -> bool: return not link.treatments.is_empty()).is_empty(), "the roads lose their lanes")
	# The city's inspector: a row each area policy, its options in a list.
	main._on_jurisdiction_selected(city_area)
	await _frames(2)
	var group: Dictionary = Policies.AREA_GROUPS[0]
	var row_choice: OptionButton = _area_choice(main.street_policy_box, group.label)
	_check(main.street_policy_box.visible and row_choice != null and row_choice.selected == 0, "a city's inspector offers area policies, none to start")
	if row_choice != null:
		row_choice.get_popup().about_to_popup.emit()
		_check(row_choice.get_popup().get_item_tooltip(2).contains("$") or row_choice.get_popup().get_item_tooltip(2).contains("fit"), "each option says what it would cost and how much fits (%s)" % row_choice.get_popup().get_item_tooltip(2))
		row_choice.select(2)
		row_choice.item_selected.emit(2)
		await _frames(2)
		var enacted: Dictionary = Policies.area_policy(region, city_area, group)
		_check(not enacted.is_empty() and enacted.kind == Section.BIKE_PROTECTED, "choosing Protected enacts it")
		row_choice = _area_choice(main.street_policy_box, group.label)
		row_choice.select(1)
		row_choice.item_selected.emit(1)
		await _frames(2)
		enacted = Policies.area_policy(region, city_area, group)
		_check(not enacted.is_empty() and enacted.kind == Section.BIKE_LANE and region.street_policies.filter(func(one: Dictionary) -> bool: return one.scope.has(Policies.AREA)).size() == 1, "choosing Painted swaps it in its place")
		main._undo()
		await _frames(2)
		_check(Policies.area_policy(region, city_area, group).get("kind", "") == Section.BIKE_PROTECTED, "Undo takes the swap back in one step")
		row_choice = _area_choice(main.street_policy_box, group.label)
		row_choice.select(0)
		row_choice.item_selected.emit(0)
		await _frames(2)
		_check(Policies.area_policy(region, city_area, group).is_empty(), "None repeals it")
	# Picking streets by hand: two streets along the line's way get
	# protected bike lanes, and the inspector edits and repeals them.
	var pick: Button = _button(main.street_policy_box, "Pick streets…")
	_check(pick != null, "the inspector offers picking streets")
	if pick != null:
		pick.button_pressed = true
		await _frames(2)
		_check(main.street_pick_area == city_area and main.map_view.street_picking, "picking streets takes map clicks")
		for point in [points[0], points[2]]:
			main.map_view.street_pick_clicked.emit(point)
		_check(main.street_pick_refs.size() == 2 and main.map_view.street_picks.size() == 2, "each click picks a street (%d)" % main.street_pick_refs.size())
		main.map_view.street_pick_clicked.emit(points[2])
		_check(main.street_pick_refs.size() == 1, "clicking a picked street drops it")
		main.map_view.street_pick_clicked.emit(points[2])
		main._on_street_pick_hover(points[0])
		_check(main.map_view.street_pick_hover.size() >= 2, "the street under the pointer is highlighted")
		# Anywhere on a street picks it, not just near its middle line.
		var tried_side := false
		for candidate in main._street_pick_candidates():
			var path: PackedVector2Array = candidate.points
			if float(candidate.half_km) < 0.008 or path[0].distance_to(path[1]) < 0.06:
				continue
			var middle: Vector2 = path[0].lerp(path[1], 0.5)
			var across: Vector2 = (path[1] - path[0]).normalized().orthogonal()
			var on_sidewalk: Dictionary = Policies.road_at(main._street_pick_candidates(), middle + across * float(candidate.half_km) * 0.9, 0.001)
			_check(on_sidewalk.get("key", "") == candidate.key, "a click on a street's side picks it, zoomed in")
			tried_side = true
			break
		_check(tried_side, "some street is wide enough to click beside its middle")
		_check(_text_in(main.street_policy_box).contains("fits"), "each lane policy says what it would cost and how much fits")
		var protect: Button = _button(main.street_policy_box, "Protected bike lanes")
		_check(protect != null and not protect.disabled, "the picked streets can be given protected bike lanes")
		if protect != null:
			protect.pressed.emit()
			await _frames(2)
		var picked: Array = Policies.picked_policies(region, city_area)
		_check(picked.size() == 1 and picked[0].kind == Section.BIKE_PROTECTED and picked[0].scope[Policies.CORRIDOR].size() == 2, "they get a protected bike lane policy")
		_check(main.street_pick_refs.size() == 2 and main.street_pick_area == city_area, "the streets stay picked for another policy")
		var bus: Button = _button(main.street_policy_box, "Bus lanes")
		if bus != null:
			bus.pressed.emit()
			await _frames(2)
			_check(Policies.picked_policies(region, city_area).size() == 2, "a second policy goes on the same streets")
			main._undo()
			await _frames(2)
		var clear: Button = _button(main.street_policy_box, "Clear picks")
		_check(clear != null, "the picks can be cleared")
		if clear != null:
			clear.pressed.emit()
			await _frames(2)
		_check(main.street_pick_refs.is_empty() and main.street_pick_area == city_area, "cleared, the pick starts afresh, still picking")
		var treated: bool = region.road_links.any(func(link) -> bool: return Section.count(Section.link_section(link), Section.SEPARATOR) > 0) or region.neighborhoods.any(func(n) -> bool: return n.street_layout != null and n.street_layout.treatments.keys().any(func(edge_id) -> bool: return Section.count(Section.edge_section(n.street_layout, edge_id), Section.SEPARATOR) > 0))
		_check(treated, "the streets get a bike lane behind a separator")
		if not picked.is_empty():
			var policy_id: int = int(picked[0].id)
			# Hovering its row highlights its streets.
			var listed: Button = _button(main.street_policy_box, "Edit")
			_check(listed != null, "the inspector lists the policy to edit")
			if listed != null:
				listed.get_parent().mouse_entered.emit()
				_check(main.map_view.street_focus.size() == 2, "the pointer on its row highlights its streets")
				listed.pressed.emit()
				await _frames(2)
				_check(main.street_pick_editing == policy_id and main.street_pick_refs.size() == 2, "Edit picks its streets again")
				main.map_view.street_pick_clicked.emit(points[2])
				var save: Button = _button(main.street_policy_box, "Save streets")
				_check(save != null and not save.disabled, "dropping one leaves it to save")
				if save != null:
					save.pressed.emit()
					await _frames(2)
				_check(Policies.find(region, policy_id).scope[Policies.CORRIDOR].size() == 1 and main.street_pick_area < 0, "Save gives the policy its new streets and stops picking")
		var repeal: Button = _button(main.street_policy_box, "Repeal")
		_check(repeal != null, "the inspector lists the policy to repeal")
		if repeal != null:
			repeal.pressed.emit()
			await _frames(2)
		_check(Policies.picked_policies(region, city_area).is_empty(), "Repeal takes it away")
		main.start_street_picking(city_area)
		var escape := InputEventKey.new()
		escape.keycode = KEY_ESCAPE
		escape.pressed = true
		main._input(escape)
		await _frames(1)
		_check(main.street_pick_area < 0 and not main.map_view.street_picking and main.map_view.street_picks.is_empty(), "Escape stops picking")
	main.hud.select_section("")
	await _frames(2)
	_check(not main.map_view.policy_overlay, "the marks go when the drawer closes")
	_finish()


func _priority_choice(node: Node) -> OptionButton:
	for child in node.get_children():
		if child is OptionButton and child.item_count == 3 and child.get_item_text(1) == "Own lanes where they fit":
			return child
		var found: OptionButton = _priority_choice(child)
		if found != null:
			return found
	return null


func _area_choice(node: Node, label: String) -> OptionButton:
	for child in node.get_children():
		if child is HBoxContainer and child.get_child_count() == 2 and child.get_child(0) is Label and child.get_child(0).text == label and child.get_child(1) is OptionButton:
			return child.get_child(1)
	return null


func _button(node: Node, text: String) -> Button:
	for child in node.get_children():
		if child is Button and not child is CheckBox and child.text == text:
			return child
		var found: Button = _button(child, text)
		if found != null:
			return found
	return null


func _text_in(node: Node) -> String:
	var text := ""
	for child in node.get_children():
		if child is Label:
			text += child.text + "\n"
		text += _text_in(child)
	return text


func _frames(count: int) -> void:
	for step in range(count):
		await process_frame


func _finish(fatal: String = "") -> void:
	if fatal != "":
		errors.append(fatal)
	for error in errors:
		push_error(error)
	quit(1 if not errors.is_empty() else 0)


func _check(ok: bool, message: String) -> void:
	if not ok:
		errors.append(message)
