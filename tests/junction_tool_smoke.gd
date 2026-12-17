extends SceneTree
## The Signs & lights tool: click a junction, choose its control, swap which road
## goes first, undo, hand it back; the cars' lanes and the simulation follow, and
## a save keeps it.

const UiFixture = preload("res://tests/ui_fixture.gd")
const Junctions = preload("res://scripts/simulation/junction_types.gd")
const Lanes = preload("res://scripts/simulation/traffic_lanes.gd")
const SaveGame = preload("res://scripts/game/save_game.gd")
const Snapshot = preload("res://scripts/simulation/region_snapshot.gd")
const SAVE_PATH := "user://tests/junction_tool.save"
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1280, 800)
	var main = await UiFixture.attach_small(self)
	main.playing = false
	var region = main.region
	main._navigate_to(region.city_jurisdiction_ids[region.start_city_id])
	main._on_hud_section("Roads")
	main._choose_hud_tool(5)
	var tool = main.junction_tool
	var view = main.city_view
	_check(tool.visible and not main.road_build_button.visible, "the tool shows its choices instead of Build")
	var deadline: int = Time.get_ticks_msec() + 90000
	while (view.cars_node == null or view.cars_node.lanes == null or view.signs_node == null) and Time.get_ticks_msec() < deadline:
		await process_frame
	var lanes = view.cars_node.lanes
	_check(lanes != null, "the city has lanes")

	# A four-way crossing with a two-way stop.
	var node := -1
	for index in range(lanes.node_points.size()):
		if lanes.node_control[index] == Junctions.STOP and lanes.node_arms[index].size() == 4:
			node = index
			break
	var at: Vector2 = view.origin_km + lanes.node_points[node] * 0.001
	tool.click(at + Vector2(0.003, 0.002))
	_check(tool.selected_km.distance_to(at) < 0.001, "a click near a junction selects it")
	_check(tool.buttons[Junctions.STOP].button_pressed and tool.automatic.disabled and not tool.swap.disabled, "the panel shows what controls it now")
	main.playing = true # traffic to wait for
	while view.cars_node.node_wait(node) < 0.0 and Time.get_ticks_msec() < deadline:
		await process_frame
	main.playing = false
	await _frames(2)
	_check(tool.status.text.contains("average wait"), "the panel tells how long cars wait")
	print("Selected: %s" % tool.status.text)

	tool.swap.pressed.emit()
	await _frames(3)
	var main_road: Vector2 = lanes.node_main[node]
	_check(lanes.node_chosen[node] == 1 and lanes.node_control[node] == Junctions.STOP, "swapping makes it the player's")
	for way in lanes.node_in[node]:
		var along: bool = absf(lanes.way_tracks[way][0].heading_at_end().dot(main_road)) > 0.7
		_check(lanes.way_control[way] == (Lanes.FREE if along else Lanes.HALT), "only the road without priority stops")
	main._undo()
	await _frames(3)
	_check(lanes.node_chosen[node] == 0 and absf(lanes.node_main[node].dot(main_road)) < 0.3, "undo gives the first road its priority back")

	for control in Junctions.CHOICES:
		tool.buttons[control].pressed.emit()
		await _frames(3)
		_check(lanes.node_control[node] == control and tool.buttons[control].button_pressed, "chose %s" % control)
		var expected: int = {Junctions.SIGNALS: Lanes.LIGHT, Junctions.ALL_STOP: Lanes.HALT_ALL}.get(control, -1)
		if expected >= 0:
			_check(lanes.node_in[node].all(func(way: int) -> bool: return lanes.way_control[way] == expected), "every approach follows: %s" % control)
	tool.buttons[Junctions.SIGNALS].pressed.emit()
	await _frames(3)
	_check(view.signs_node.lit_ways.has(lanes.node_in[node][0]), "new lights are put up")
	_check(region.junction_controls.size() == 1, "one junction, one choice")
	_check(Snapshot.copy_region(region).junction_controls.size() == 1, "background work sees the choice")

	# Streets built again keep it.
	var rebuilt = Lanes.build(Lanes.collect(region, region.start_city_id, view.city_bounds.grow(0.5)), view.origin_km, Junctions.busy_cells(region, region.cities[region.start_city_id].neighborhood_ids))
	rebuilt.apply_choices(region.junction_controls, view.origin_km)
	_check(rebuilt.node_control[rebuilt.pick(lanes.node_points[node], 3.0)] == Junctions.SIGNALS, "rebuilt streets keep the player's lights")

	var saved: Dictionary = SaveGame.save(region, main.calendar_clock.unix_seconds, SAVE_PATH)
	var loaded: Dictionary = SaveGame.load_game(SAVE_PATH)
	_check(saved.ok and loaded.region.junction_controls == region.junction_controls, "a save keeps the choice")
	SaveGame.delete(SAVE_PATH)

	tool.automatic.pressed.emit()
	await _frames(3)
	_check(region.junction_controls.is_empty() and lanes.node_control[node] == Junctions.STOP, "Automatic hands it back")
	main._undo()
	await _frames(3)
	_check(lanes.node_control[node] == Junctions.SIGNALS, "undo brings the lights back")

	_check_capacity(region)
	main._dismiss_hud()
	_check(not tool.selected_km.is_finite() and tool.visible, "Esc first lets go of the junction")
	main.set_3d_view(true)
	_check(tool.visible and main.hud.section == "Roads", "the tool carries over to the 3D view")
	main._on_road_tool_selected(1)
	_check(not tool.visible, "another tool puts it away")
	print("Signs & lights tool: %s" % ("PASS" if failures == 0 else "%d FAILED" % failures))
	quit(failures)


## Lights beat stop signs where arterials cross, and lose where a small road
## meets a big one.
func _check_capacity(region) -> void:
	var controls: PackedStringArray = Junctions.all(region)
	var arms: Array = Junctions.approaches(region)
	for index in range(region.road_nodes.size()):
		if controls[index] == Junctions.SIGNALS and arms[index].count("Arterial") == 4:
			var at: Vector2 = region.road_nodes[index].position_km
			var through: Dictionary = {}
			for control in Junctions.CHOICES:
				Junctions.choose(region, at, control)
				through[control] = roundi(Junctions.capacities(region)[index])
			Junctions.choose(region, at, "")
			print("Cars per hour through an arterial crossing: %s" % through)
			if through[Junctions.SIGNALS] == 0:
				continue
			_check(through[Junctions.SIGNALS] > through[Junctions.YIELD] and through[Junctions.SIGNALS] > through[Junctions.STOP] and through[Junctions.STOP] > through[Junctions.ALL_STOP], "lights carry the most where two main roads cross")
			return


func _frames(count: int) -> void:
	for _frame in range(count):
		await process_frame


func _check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		push_error(message)
		print("FAIL: ", message)
