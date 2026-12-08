extends SceneTree
## Save and load through the game: Ctrl+S saves the running state, the menu's
## Load replaces the world with the saved one (towns, roads, day) and the game
## plays on; a missing save reports why it cannot load.

const UiFixture = preload("res://tests/ui_fixture.gd")

const PATH := "user://test_saves/save_load_ui_smoke.save"

var errors := PackedStringArray()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = await UiFixture.attach_small(self)
	main.save_path = PATH
	main.playing = false
	var before = main.region
	var key := InputEventKey.new()
	key.keycode = KEY_S
	key.ctrl_pressed = true
	key.pressed = true
	main._input(key)
	if not FileAccess.file_exists(PATH):
		return _finish(["Ctrl+S did not save"])
	if not main.main_menu.save_note.text.begins_with("Saved at"):
		errors.append("Saving must say so, got '%s'" % main.main_menu.save_note.text)
	var links: Array = before.road_links.map(func(link): return link.id)
	var day: int = before.current_day_key
	main._open_main_menu()
	await process_frame
	if not main.main_menu.load_button.visible or not main.main_menu.save_button.visible:
		errors.append("The menu must offer Save and Load once a save exists")
	main.main_menu.load_button.pressed.emit()
	var deadline: int = Time.get_ticks_msec() + 120000
	while (main.generation_start_pending or main.generation_thread != null or main.generation_render_pending) and Time.get_ticks_msec() < deadline:
		await process_frame
	if main.region == before:
		return _finish(errors + PackedStringArray(["Loading did not replace the world"]))
	if main.region.road_links.map(func(link): return link.id) != links or main.region.current_day_key != day:
		errors.append("The loaded world differs from the saved one")
	if main.main_menu.visible or not main.playing:
		errors.append("After loading the game must be running with the menu closed")
	# A save that cannot be read fails with a reason and keeps the world.
	var loaded = main.region
	main.save_path = "user://test_saves/missing.save"
	main._generate_region(0, main.save_path)
	deadline = Time.get_ticks_msec() + 30000
	while (main.generation_start_pending or main.generation_thread != null) and Time.get_ticks_msec() < deadline:
		await process_frame
	var status: Dictionary = main.generation_progress.status()
	if not status.failed or not String(status.get("stage", status.get("message", ""))).contains("Could not read"):
		errors.append("A missing save must fail with a reason, got %s" % [status])
	if main.region != loaded:
		errors.append("A failed load must keep the current world")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(PATH))
	_finish(errors)


func _finish(found) -> void:
	if not found.is_empty():
		push_error("; ".join(found))
	quit(1 if not found.is_empty() else 0)
