extends SceneTree
## The street picker up close: one street picked and another under the
## pointer, each highlighted whole. Saves user://street_pick_2d.png and
## user://street_pick_3d.png.
##
##   Godot_console.exe --path <project> --script res://tools/street_pick_shot.gd

const UiFixture = preload("res://tests/ui_fixture.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1400, 1000)
	var main = await UiFixture.attach_small(self)
	main.playing = false
	var region = main.region
	var city_area: int = region.city_jurisdiction_ids[region.start_city_id]
	main._navigate_to(city_area)
	await _settle(30)
	main.start_street_picking(city_area)
	var candidates: Array = main._street_pick_candidates()
	# The widest street, and one next to it.
	var widest: Dictionary = {}
	for candidate in candidates:
		if widest.is_empty() or float(candidate.half_km) > float(widest.half_km):
			widest = candidate
	var middle: Vector2 = Vector2(widest.points[0]).lerp(widest.points[1], 0.5)
	main.map_view.street_pick_clicked.emit(middle)
	var other: Dictionary = {}
	for candidate in candidates:
		if candidate.key != widest.key and Vector2(candidate.points[0]).distance_to(middle) < 0.2:
			other = candidate
			break
	if not other.is_empty():
		main._on_street_pick_hover(Vector2(other.points[0]).lerp(other.points[1], 0.5))
	print("picked %s (%.1f m), hovering %s" % [widest.key, float(widest.half_km) * 2000.0, other.get("key", "none")])
	main.map_view.focus_bounds(Rect2(middle - Vector2(0.1, 0.07), Vector2(0.2, 0.14)), false)
	await _settle(30)
	root.get_texture().get_image().save_png("user://street_pick_2d.png")
	main.set_3d_view(true)
	await _settle(120)
	main.city_view.look_at_km(middle, 0.1)
	await _settle(60)
	root.get_texture().get_image().save_png("user://street_pick_3d.png")
	quit(0)


func _settle(frames: int) -> void:
	for frame in range(frames):
		await process_frame
