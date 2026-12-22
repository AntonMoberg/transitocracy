extends SceneTree
## The animated cars over a long run at one game speed, down among the streets:
## every few seconds the cars shown against what the simulation expects
## (TrafficLayer.expected), how many stand still, and the game hour. Shows
## whether the picture drifts from the simulation (cars piling up) at speed.
## --from-hour plays to that game hour at the fastest speed first.
##
##   Godot_console.exe --path <project> --script res://tools/traffic_drift_probe.gd -- --speed=2 --seconds=120 [--from-hour=17]

const UiFixture = preload("res://tests/ui_fixture.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var speed := 2
	var seconds := 120.0
	var from_hour := -1.0 # first played to this game hour at the fastest speed
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--speed="):
			speed = int(arg.trim_prefix("--speed="))
		elif arg.begins_with("--seconds="):
			seconds = float(arg.trim_prefix("--seconds="))
		elif arg.begins_with("--from-hour="):
			from_hour = float(arg.trim_prefix("--from-hour="))
	root.size = Vector2i(1400, 1000)
	var main = await UiFixture.attach_small(self)
	main.playing = false
	var city_area: int = main.region.city_jurisdiction_ids[main.region.start_city_id]
	main._navigate_to(city_area)
	for i in range(30):
		await process_frame
	main.view_toggle.button_pressed = true
	var view = main.city_view
	var deadline: int = Time.get_ticks_msec() + 120000
	while not view.is_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	view.look_at_km(main.region.cities[main.region.start_city_id].center_km, 0.35)
	for i in range(120):
		await process_frame
	if from_hour >= 0.0:
		main._set_speed(3)
		while fposmod(main.calendar_clock.unix_seconds / 3600.0, 24.0) < from_hour:
			await process_frame
	main._set_speed(speed)
	var started: int = Time.get_ticks_msec()
	var next_print := 0.0
	var last_out := 0
	var last_in := 0
	while Time.get_ticks_msec() - started < seconds * 1000.0:
		await process_frame
		var elapsed: float = (Time.get_ticks_msec() - started) / 1000.0
		if elapsed < next_print:
			continue
		next_print += 5.0
		var cars = view.cars_node
		if cars == null or cars.lanes == null:
			continue
		var expected: float = cars.expected_total()
		var halted: int = cars.core.StandingInQueues()
		var hour: float = fposmod(main.calendar_clock.unix_seconds / 3600.0, 24.0)
		var ends: Dictionary = cars.trip_ends
		var pulled: int = ends["out"][0] + ends["out"][1] + ends["out"][2]
		var parked: int = ends["in"][0] + ends["in"][1] + ends["in"][2]
		print("t %5.0f s  game %05.2f h  cars %4d  expected %6.1f  standing in queues %4d  pace %.0f  out/s %5.1f  in/s %5.1f" % [elapsed, hour, cars.count, expected, halted, cars.pace, (pulled - last_out) / 5.0, (parked - last_in) / 5.0])
		last_out = pulled
		last_in = parked
	quit(0)
