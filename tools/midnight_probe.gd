extends SceneTree
## How long the clock stands at midnight waiting for the next day, at the
## fastest speed: real milliseconds from reaching midnight to the new day.
##
##   Godot_console.exe --path <project> --script res://tools/midnight_probe.gd -- [--level=town3] [--days=2]

const UiFixture = preload("res://tests/ui_fixture.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var days := 2
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--days="):
			days = int(arg.trim_prefix("--days="))
	var main = await UiFixture.attach_small(self)
	main._set_speed(4)
	var seen := 0
	var stood_at := -1
	var day: int = main.traffic_state.day_key
	var deadline: int = Time.get_ticks_msec() + 120000
	while seen < days and Time.get_ticks_msec() < deadline:
		await process_frame
		var state = main.traffic_state
		if stood_at < 0 and state.unix_seconds >= (state.day_key + 1) * 86400:
			stood_at = Time.get_ticks_msec()
			print("midnight reached; day worker pending: %s" % [main.pending_day_thread != null])
		if state.day_key != day:
			day = state.day_key
			if stood_at >= 0:
				print("MIDNIGHT stood %d ms" % (Time.get_ticks_msec() - stood_at))
				seen += 1
			stood_at = -1
	quit(0)
