extends SceneTree
## Very fast speed keeps the clock moving: it follows the day worker's pace
## instead of racing to midnight and waiting there.
const UiFixture = preload("res://tests/ui_fixture.gd")

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	var size_index: int = int(OS.get_environment("PROBE_SIZE")) if OS.get_environment("PROBE_SIZE") != "" else 1
	var main = await UiFixture.attach(self, size_index)
	main.hud.hide_inspector()
	main._set_speed(2)
	main.playing = true
	var started: int = Time.get_ticks_msec()
	var last_display: float = -1.0
	var frozen_ms := 0.0
	var longest_freeze := 0.0
	var freeze := 0.0
	var last_day: int = main.traffic_state.day_key
	var day_started: int = Time.get_ticks_msec()
	var days := 0
	var worst_freeze := 0.0
	while Time.get_ticks_msec() - started < 30000:
		var frame_start: int = Time.get_ticks_usec()
		await process_frame
		var frame_ms: float = float(Time.get_ticks_usec() - frame_start) / 1000.0
		var display: float = float(main.calendar_clock.unix_seconds) + main.calendar_clock.visual_offset_seconds
		if last_display >= 0.0 and display <= last_display + 1.0:
			frozen_ms += frame_ms
			freeze += frame_ms
			longest_freeze = maxf(longest_freeze, freeze)
		else:
			freeze = 0.0
		last_display = display
		if main.traffic_state.day_key != last_day:
			var status: Dictionary = main.week_buffer.status() if main.week_buffer != null else {}
			print("day %d: %d ms wall, clock frozen %d ms (longest %d ms), ready %s, worker %.2f days/s, pace %.2f days/s" % [last_day, Time.get_ticks_msec() - day_started, frozen_ms, longest_freeze, status.get("ready", "-"), float(status.get("rate", 0.0)), main.smoothed_day_rate])
			days += 1
			if days > 1: # the first day includes the worker's start-up
				worst_freeze = maxf(worst_freeze, longest_freeze)
			last_day = main.traffic_state.day_key
			day_started = Time.get_ticks_msec()
			frozen_ms = 0.0
			longest_freeze = 0.0
	var failed: bool = days < 4 or worst_freeze > 300.0
	if failed:
		push_error("Very fast speed froze the clock for %d ms (%d days played)" % [worst_freeze, days])
	else:
		print("Very fast pacing smoke checks passed: %d days, longest freeze %d ms." % [days, worst_freeze])
	quit(1 if failed else 0)
