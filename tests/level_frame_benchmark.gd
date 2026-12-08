extends SceneTree
## Frame time at each level while the camera moves: a scripted zoom in and out
## and a pan, after the view has settled. Reports p50, p95 and the worst frame,
## plus where the 2D map spends its time. Phase 4 target: p95 < 8 ms.
## Run with a graphical renderer (vsync is turned off):
##   Godot --path . --script res://tests/level_frame_benchmark.gd [-- --size=1]

const UiFixture = preload("res://tests/ui_fixture.gd")
const FRAMES = 240
var results: Array = []
var probe_first: Probe
var probe_last: Probe


## Marks when the process step starts and ends, to split game code from rendering.
class Probe:
	extends Node
	var stamp := 0
	func _process(_delta: float) -> void:
		stamp = Time.get_ticks_usec()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var size_index := 0
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("--size="):
			size_index = int(argument.trim_prefix("--size="))
	if DisplayServer.get_name() == "headless":
		print("Frame benchmark needs a graphical renderer.")
		quit(0)
		return
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	root.mode = Window.MODE_WINDOWED
	root.size = Vector2i(1920, 1080)
	var main = await UiFixture.attach(self, size_index)
	# --playing keeps the clock running (at the default pace), as in play.
	main.playing = "--playing" in OS.get_cmdline_user_args()
	RenderingServer.viewport_set_measure_render_time(root.get_viewport_rid(), true)
	probe_first = Probe.new()
	probe_first.process_priority = -1000000
	root.add_child(probe_first)
	probe_last = Probe.new()
	probe_last.process_priority = 1000000
	root.add_child(probe_last)
	var levels = main.levels
	var region = main.region
	var city_area: int = region.city_jurisdiction_ids[0]
	var region_area: int = levels.ancestor_of_kind(city_area, "Region")
	await _measure(main, "State", false)
	main._navigate_to(region_area)
	await _measure(main, "Region", false)
	main._navigate_to(city_area)
	await _measure(main, "City 2D", false)
	if "--bisect" in OS.get_cmdline_user_args():
		var map = main.map_view
		for layer_name in ["terrain_layer", "chunk_renderer", "static_layer", "dynamic_overlay", "urban_layer"]:
			var layer = map.get(layer_name)
			if layer == null or not (layer is CanvasItem or layer is Node):
				continue
			if layer is CanvasItem:
				layer.visible = false
				await _measure(main, "-" + layer_name.left(9), false)
				layer.visible = true
		map.visible = false
		await _measure(main, "-whole map", false)
		map.set_process(false)
		await _measure(main, "-map+proc", false)
		map.set_process(true)
		map.visible = true
		await _measure(main, "idle 2D", false, false)
	main.set_3d_view(true)
	await _measure(main, "City 3D", true)
	main.set_3d_view(false)
	print("")
	print("%-10s %8s %8s %8s   %s" % ["Level", "p50 ms", "p95 ms", "max ms", "per frame (avg); map = 2D map process / static draw / overlay draw"])
	for row in results:
		print("%-10s %8.1f %8.1f %8.1f   %s" % [row.name, row.p50, row.p95, row.max, row.detail])
	quit(0)


func _measure(main, name: String, three_d: bool, move: bool = true) -> void:
	var map = main.map_view
	for frame in range(30):
		await process_frame
	if not three_d:
		await UiFixture.settle_map(self, map, 20000)
	else:
		var deadline: int = Time.get_ticks_msec() + 30000
		while not main.city_view.is_ready() and Time.get_ticks_msec() < deadline:
			await process_frame
	for frame in range(30):
		await process_frame
	var center: Vector2 = map.size * 0.5
	var times: Array[float] = []
	var process_us := 0
	var draw_us := 0
	var overlay_us := 0
	var process_ms := 0.0
	var step_ms := 0.0
	var main_parts := {"process": 0.0, "advance": 0.0, "handoff": 0.0, "sync": 0.0}
	var move_ms := [0.0, 0.0, 0.0]
	var phase_ms := [0.0, 0.0, 0.0]
	var gpu_ms := 0.0
	var render_cpu_ms := 0.0
	var draw_calls := 0.0
	var primitives := 0.0
	var last: int = Time.get_ticks_usec()
	for frame in range(FRAMES):
		# Zoom in for the first third, out for the second, then pan in a circle.
		var phase: int = frame * 3 / FRAMES
		var at: Vector2 = center + Vector2(cos(frame * 0.05), sin(frame * 0.05)) * 200.0
		var move_started: int = Time.get_ticks_usec()
		if not move:
			pass
		elif three_d:
			if phase == 0:
				main.city_view.zoom_at(at, 1.02)
			elif phase == 1:
				main.city_view.zoom_at(at, 1.0 / 1.02)
			else:
				main.city_view.target += Vector2(cos(frame * 0.05), sin(frame * 0.05)) * main.city_view.distance * 0.01
				main.city_view._update_camera()
		else:
			if phase == 0:
				map._zoom_at(at, 1.02)
			elif phase == 1:
				map._zoom_at(at, 1.0 / 1.02)
			else:
				map.pan += Vector2(cos(frame * 0.05), sin(frame * 0.05)) * 8.0
				map._sync_view()
				map.refresh_dynamic()
		move_ms[phase] += (Time.get_ticks_usec() - move_started) / 1000.0
		await process_frame
		var now: int = Time.get_ticks_usec()
		phase_ms[phase] += (now - last) / 1000.0
		times.append((now - last) / 1000.0)
		last = now
		process_us += map.last_frame_process_us
		draw_us += map.last_draw_us
		overlay_us += map.last_overlay_us
		process_ms += Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0
		step_ms += (probe_last.stamp - probe_first.stamp) / 1000.0
		for part in main_parts:
			main_parts[part] += main.get("last_%s_us" % part) / 1000.0
		gpu_ms += RenderingServer.viewport_get_measured_render_time_gpu(root.get_viewport_rid()) + (RenderingServer.viewport_get_measured_render_time_gpu(main.city_view.viewport.get_viewport_rid()) if three_d else 0.0)
		render_cpu_ms += RenderingServer.get_frame_setup_time_cpu() + RenderingServer.viewport_get_measured_render_time_cpu(root.get_viewport_rid())
		draw_calls += Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)
		primitives += Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)
	times.sort()
	if main.playing:
		print("%s main._process avg: total %.1f, advance %.1f, day handoff %.1f, clock sync %.1f ms" % [name, main_parts.process / FRAMES, main_parts.advance / FRAMES, main_parts.handoff / FRAMES, main_parts.sync / FRAMES])
	if move:
		print("%s: per phase (zoom in, zoom out, pan) frame %.1f / %.1f / %.1f ms, of which the camera call %.2f / %.2f / %.2f ms" % [name, phase_ms[0] / 80.0, phase_ms[1] / 80.0, phase_ms[2] / 80.0, move_ms[0] / 80.0, move_ms[1] / 80.0, move_ms[2] / 80.0])
	results.append({
		"name": name,
		"p50": times[times.size() / 2],
		"p95": times[int(times.size() * 0.95)],
		"max": times[times.size() - 1],
		"detail": ("game code %.1f, render CPU %.1f, GPU %.1f ms, %d draw calls, %dk primitives" % [step_ms / FRAMES, render_cpu_ms / FRAMES, gpu_ms / FRAMES, roundi(draw_calls / FRAMES), roundi(primitives / FRAMES / 1000.0)]) + ("" if three_d else "; map %.1f / %.1f / %.1f ms" % [process_us / 1000.0 / FRAMES, draw_us / 1000.0 / FRAMES, overlay_us / 1000.0 / FRAMES]),
	})
