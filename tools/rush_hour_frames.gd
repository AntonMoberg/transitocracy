extends SceneTree
## Frame times at rush hour down among the streets at one game speed, at a
## steady 60 fps: played to 16:30 at the fastest speed first, then 8 s at
## the speed given (its index, 0-4). The window lets the pointer through so
## it changes nothing; --mouse moves a simulated pointer over it each frame
## (hovering costs too), --close looks from nearer, --shot saves
## user://blur_<speed>.png at the end.
##
##   Godot_console.exe --path <project> --script res://tools/rush_hour_frames.gd -- 3 [--mouse] [--close] [--shot]

const UiFixture = preload("res://tests/ui_fixture.gd")
func _initialize() -> void:
	call_deferred("_run")
func _run() -> void:
	var speed := int(OS.get_cmdline_user_args()[0])
	root.size = Vector2i(1400, 1000)
	Engine.max_fps = 60
	root.mouse_passthrough = true # the pointer passing over the window changes nothing
	var wiggle: bool = OS.get_cmdline_user_args().has("--mouse")
	var main = await UiFixture.attach_small(self)
	main.playing = false
	main._navigate_to(main.region.city_jurisdiction_ids[main.region.start_city_id])
	for i in range(30):
		await process_frame
	main.view_toggle.button_pressed = true
	var view = main.city_view
	while not view.is_ready():
		await process_frame
	view.look_at_km(main.region.cities[main.region.start_city_id].center_km, 0.12 if OS.get_cmdline_user_args().has("--close") else 0.35)
	for i in range(120):
		await process_frame
	main._set_speed(3)
	while fposmod(main.calendar_clock.unix_seconds / 3600.0, 24.0) < 16.5:
		await process_frame
	main._set_speed(speed)
	var game_started: int = main.calendar_clock.unix_seconds
	var frames: Array = []
	var steps: Array = []
	var last := Time.get_ticks_usec()
	var started := Time.get_ticks_msec()
	while Time.get_ticks_msec() - started < 8000:
		if wiggle:
			var motion := InputEventMouseMotion.new()
			var t: float = (Time.get_ticks_msec() - started) / 1000.0
			motion.position = Vector2(700, 500) + Vector2(cos(t * 2.0), sin(t * 3.0)) * 300.0
			motion.global_position = motion.position
			motion.relative = Vector2(4, 3)
			Input.parse_input_event(motion)
		await process_frame
		var now := Time.get_ticks_usec()
		frames.append((now - last) / 1000.0)
		if OS.get_cmdline_user_args().has("--spikes") and (now - last) > 20000:
			print("  long frame %.1f ms at %05.2f h (advance %.1f ms, car step %.1f ms, demand pending %s)" % [(now - last) / 1000.0, fposmod(main.calendar_clock.unix_seconds / 3600.0, 24.0), main.last_advance_us / 1000.0, view.cars_node.last_step_usec / 1000.0, not main.demand_refresh.is_empty()])
		steps.append(view.cars_node.last_step_usec / 1000.0)
		last = now
	if OS.get_cmdline_user_args().has("--shot"):
		root.get_texture().get_image().save_png("user://blur_%d.png" % speed)
	var game_rate: float = (main.calendar_clock.unix_seconds - game_started) / 8.0
	frames.sort(); steps.sort()
	var long := frames.filter(func(f): return f > 20.0).size()
	print("%s speed %d at %05.2f h: frames %d, p50 %.1f p95 %.1f max %.1f ms, over 20 ms %d; car step p50 %.1f p95 %.1f max %.1f ms; game %.0f s a second" % ["mouse" if wiggle else "still", speed, fposmod(main.calendar_clock.unix_seconds / 3600.0, 24.0), frames.size(), frames[frames.size()/2], frames[int(frames.size()*0.95)], frames[-1], long, steps[steps.size()/2], steps[int(steps.size()*0.95)], steps[-1], game_rate])
	quit(0)
