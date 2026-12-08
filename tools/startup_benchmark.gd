extends SceneTree
func _initialize() -> void:
	call_deferred("_run")
func _run() -> void:
	var seed_value:=4337453
	var cities:=256
	var limit:=0.0
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("seed="): seed_value=int(arg.trim_prefix("seed="))
		if arg.begins_with("cities="): cities=int(arg.trim_prefix("cities="))
		if arg.begins_with("limit="): limit=float(arg.trim_prefix("limit="))
	root.size=Vector2i(1920,1080)
	root.content_scale_size=Vector2i(1920,1080)
	root.content_scale_mode=Window.CONTENT_SCALE_MODE_VIEWPORT
	if DisplayServer.get_name()!="headless":
		root.mode=Window.MODE_WINDOWED
		root.always_on_top=true
		root.grab_focus()
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps=60
	var main=preload("res://tests/ui_fixture.gd").FixtureMain.new()
	main.fixture_size=[32,256,768].find(cities)
	main.fixture_seed=seed_value
	var started:=Time.get_ticks_msec()
	root.add_child(main)
	await process_frame
	while main.generation_start_pending or main.generation_thread!=null or main.generation_render_pending:
		await process_frame
		if main.generation_progress.status().failed:
			push_error(main.generation_progress.status().stage); quit(1); return
		if Time.get_ticks_msec()-started>360000:
			push_error("Startup benchmark timed out"); quit(1); return
	main.playing=false
	var elapsed:float=(Time.get_ticks_msec()-started)/1000.0
	print("STARTUP seed=%d cities=%d fully ready in %.3fs (60 FPS, 1920x1080)"%[seed_value,cities,elapsed])
	if limit>0 and elapsed>=limit:
		push_error("Startup exceeds %.1fs target"%limit); quit(1); return
	quit()
