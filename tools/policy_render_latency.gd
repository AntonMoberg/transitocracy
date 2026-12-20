extends SceneTree
## How long a street policy takes to show: enact area policies in the City
## level (2D map, then the 3D view) and time the call itself, the frames until
## the edit is applied, until the map's features carry it, and until the
## streets are drawn again, with the frame times meanwhile; also the frame
## times idle and playing. Run with a graphical renderer:
##
##   Godot_console.exe --path <project> --script res://tools/policy_render_latency.gd [-- --play]
##
## --play keeps the clock running through the edits (background day workers
## then hold the region now and then).
##
## Reads of the map's source go through functions: a suspended coroutine
## keeps its expression temporaries, so a source read here directly would
## stay referenced across `await` and be freed on the main thread later.

const UiFixture = preload("res://tests/ui_fixture.gd")
const StreetPolicies = preload("res://scripts/simulation/street_policies.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")

var main
var process_us := 0


## Stamps the start and end of every frame's _process callbacks.
class Probe:
	extends Node
	var stamp := 0
	var first: Probe
	var tool
	func _process(_delta: float) -> void:
		stamp = Time.get_ticks_usec()
		if first != null:
			tool.process_us = stamp - first.stamp


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1600, 1000)
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	main = await UiFixture.attach_small(self)
	var first := Probe.new()
	first.process_priority = -100000
	var last := Probe.new()
	last.process_priority = 100000
	last.first = first
	last.tool = self
	root.add_child(first)
	root.add_child(last)
	var play: bool = OS.get_cmdline_user_args().has("--play")
	main.playing = false
	var city_area: int = main.region.city_jurisdiction_ids[main.region.start_city_id]
	main._navigate_to(city_area)
	for i in range(30):
		await process_frame
	await UiFixture.settle_map(self, main.map_view, 30000)
	print("--- idle 2D city frames: %s" % _summary(await _frames(120)))
	main.playing = true
	print("--- playing 2D city frames: %s" % _summary(await _frames(240)))
	main.playing = play
	await UiFixture.settle_map(self, main.map_view, 30000)
	await _measure("2D painted bike lanes, main roads", city_area, StreetPolicies.AREA_GROUPS[0], Section.BIKE_LANE)
	await _measure("2D repeal main-road bike lanes", city_area, StreetPolicies.AREA_GROUPS[0], "")
	main.view_toggle.button_pressed = true
	var deadline: int = Time.get_ticks_msec() + 120000
	while not main.city_view.is_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	for i in range(60):
		await process_frame
	print("--- idle 3D city frames: %s" % _summary(await _frames(120)))
	main.playing = true
	print("--- playing 3D city frames: %s" % _summary(await _frames(240)))
	main.playing = play
	await _measure("3D painted bike lanes, main roads", city_area, StreetPolicies.AREA_GROUPS[0], Section.BIKE_LANE)
	await _measure("3D painted bike lanes, local streets", city_area, StreetPolicies.AREA_GROUPS[1], Section.BIKE_LANE)
	await _measure("3D repeal local bike lanes", city_area, StreetPolicies.AREA_GROUPS[1], "")
	await _measure("3D repeal main-road bike lanes", city_area, StreetPolicies.AREA_GROUPS[0], "")
	main.playing = false
	quit(0)


func _measure(label: String, area_id: int, group: Dictionary, kind: String) -> void:
	var view = main.city_view
	var three_d: bool = view.visible
	var epoch_before: int = _source_epoch()
	var street_before: int = view.street_node.get_instance_id() if view.street_node != null else 0
	var publish_before: int = main.map_view.chunk_renderer.publish_count
	var started: int = Time.get_ticks_usec()
	main.set_area_policy(area_id, group, kind)
	var call_us: int = Time.get_ticks_usec() - started
	var applied_us := -1
	var source_us := -1
	var drawn_us := -1
	var frames: Array[int] = []
	var last: int = Time.get_ticks_usec()
	while Time.get_ticks_usec() - started < 30000000:
		await process_frame
		var now: int = Time.get_ticks_usec()
		frames.append(now - last)
		if now - last > 40000:
			print("   hitch %.0f ms at %.0f ms (_process callbacks %.1f ms, map tick %.1f ms, 3D %s)" % [(now - last) / 1000.0, (now - started) / 1000.0, process_us / 1000.0, main.map_view.chunk_renderer.last_tick_us / 1000.0, str(view.timings)])
		last = now
		if applied_us < 0 and main.deferred_region_edits.is_empty():
			applied_us = now - started
		if source_us < 0 and _source_ready(epoch_before):
			source_us = now - started
		if source_us >= 0 and drawn_us < 0 and _drawn(three_d, street_before, publish_before):
			drawn_us = now - started
		if drawn_us >= 0 and frames.size() > 10:
			break
	print("=== %s: call %.1f ms | applied %.0f ms | features %.0f ms | drawn %.0f ms | %s" % [label, call_us / 1000.0, applied_us / 1000.0, source_us / 1000.0, drawn_us / 1000.0, _summary(frames)])
	print("    %s" % _source_stats())
	for i in range(30):
		await process_frame


func _source_epoch() -> int:
	return int(main.map_view.chunk_renderer.source.get("epoch", -1))


func _source_ready(epoch_before: int) -> bool:
	var source: Dictionary = main.map_view.chunk_renderer.source
	return int(source.get("epoch", -1)) != epoch_before and not source.get("base_only", false)


func _drawn(three_d: bool, street_before: int, publish_before: int) -> bool:
	var view = main.city_view
	var renderer = main.map_view.chunk_renderer
	if three_d:
		return view.street_node != null and view.street_node.get_instance_id() != street_before and view.street_thread == null
	return renderer.publish_count != publish_before and renderer.is_settled()


func _source_stats() -> String:
	var source: Dictionary = main.map_view.chunk_renderer.source
	return "map preparation %s, %d features" % [str(source.get("preparation_us", {})), source.get("features", []).size()]


func _frames(count: int) -> Array[int]:
	var frames: Array[int] = []
	var last: int = Time.get_ticks_usec()
	for i in range(count):
		await process_frame
		var now: int = Time.get_ticks_usec()
		frames.append(now - last)
		last = now
	return frames


func _summary(frames: Array[int]) -> String:
	if frames.is_empty():
		return "no frames"
	var sorted: Array[int] = frames.duplicate()
	sorted.sort()
	var total := 0
	for f in frames:
		total += f
	var over := frames.filter(func(f: int) -> bool: return f > 33000).size()
	return "%d frames, mean %.1f ms, p50 %.1f, p95 %.1f, max %.1f, >33ms: %d" % [frames.size(), total / 1000.0 / frames.size(), sorted[sorted.size() / 2] / 1000.0, sorted[int(sorted.size() * 0.95)] / 1000.0, sorted[-1] / 1000.0, over]
