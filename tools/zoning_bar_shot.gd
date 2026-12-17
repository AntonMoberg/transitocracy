extends SceneTree
## The zoning bar with its right-of-way choices (needs a graphical
## renderer). Saves user://zoning_bar.png.

const UiFixture = preload("res://tests/ui_fixture.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1600, 1000)
	var main = await UiFixture.attach_small(self)
	main.playing = false
	main.hud.section_buttons["Zoning"].pressed.emit()
	main.district_buttons["rect"].emit_signal("pressed")
	main.district_width_buttons["Arterial"][40.0].pressed.emit()
	main.district_width_buttons["Arterial"][40.0].button_pressed = true
	for frame in range(60):
		await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().get_region(Rect2i(0, 760, 1600, 240)).save_png("user://zoning_bar.png")
	print("saved zoning_bar widths %s" % str(main.district_widths))
	quit()
