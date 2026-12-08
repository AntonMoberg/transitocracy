extends SceneTree
const Fixture=preload("res://tests/ui_fixture.gd")
const Geography=preload("res://scripts/simulation/state_geography.gd")
var errors:Array[String]=[]
func _initialize() -> void: call_deferred("_run")
func _run() -> void:
	root.mode=Window.MODE_WINDOWED
	root.size=Vector2i(1600,1000)
	root.content_scale_size=Vector2i(1600,1000)
	root.always_on_top=true
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var main=await Fixture.attach(self,0,1730)
	main.playing=false
	main._discard_pending_day()
	main.dev_mode_enabled=true; main.region.dev_mode=true
	var map=main.map_view
	var n=main.region.neighborhoods[main.region.cities[main.region.start_city_id].neighborhood_ids[0]]
	var address:=Vector2i(-1,-1)
	for id in range(n.street_layout.blocks.size()):
		if not n.street_layout.blocks[id].park and not n.street_layout.blocks[id].get("demolished",false): address=Vector2i(n.id,id); break
	if address.x<0: push_error("No park selection fixture"); quit(1); return
	var polygon:PackedVector2Array=n.street_layout.blocks[address.y].polygon
	var center:=Geography._bounds(polygon).get_center()
	map.zoom=1600.0/map._map_scale()
	map.pan=-(center-map._world_center())*1600
	main.hud.select_section("Zoning")
	main.park_tool_selector.select(1)
	main.park_tool_selector.item_selected.emit(1)
	for i in range(3): await process_frame
	map._sync_view()
	var before:Vector2=map._world_to_screen(center)
	var before_pan:Vector2=map.pan
	var before_zoom:float=map.zoom
	for pressed in [true,false]:
		var event:=InputEventMouseButton.new()
		event.button_index=MOUSE_BUTTON_LEFT; event.pressed=pressed; event.position=before
		map._gui_input(event)
	_check(map.park_blocks.has(address),"Park click did not select a whole block")
	var deadline:=Time.get_ticks_msec()+30000
	while main.park_preview.is_empty() and Time.get_ticks_msec()<deadline: await process_frame
	_check(not main.park_apply.disabled,"Park preview did not enable Apply")
	await Fixture.settle_map(self,map,30000)
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://park_tool_preview.png")
	main.park_apply.pressed.emit()
	deadline=Time.get_ticks_msec()+30000
	while not main.region.neighborhoods[address.x].street_layout.blocks[address.y].park and Time.get_ticks_msec()<deadline: await process_frame
	_check(main.region.neighborhoods[address.x].street_layout.blocks[address.y].get("park_kind","")=="Municipal","Park approval did not publish")
	map._sync_view()
	print("Park camera delta ",map._world_to_screen(center).distance_to(before)," pan ",before_pan," -> ",map.pan," zoom ",before_zoom," -> ",map.zoom)
	_check(map.pan==before_pan and map.zoom==before_zoom and map._world_to_screen(center).distance_to(before)<.5,"Park approval moved the camera")
	main.park_tool_selector.select(2); main.park_tool_selector.item_selected.emit(2)
	map.park_blocks.append(address); map.park_selection_changed.emit()
	deadline=Time.get_ticks_msec()+30000
	while main.park_preview.is_empty() and Time.get_ticks_msec()<deadline: await process_frame
	_check(not main.park_apply.disabled,"Park removal preview is unavailable")
	main.park_apply.pressed.emit()
	deadline=Time.get_ticks_msec()+30000
	while main.region.neighborhoods[address.x].street_layout.blocks[address.y].park and Time.get_ticks_msec()<deadline: await process_frame
	_check(not main.region.neighborhoods[address.x].street_layout.blocks[address.y].park,"Park removal did not publish")
	main._dismiss_hud()
	_check(map.park_mode.is_empty(),"Escape did not leave park mode")
	print("Park tool worker preview, create/remove, camera and Escape: ","PASS" if errors.is_empty() else errors)
	print("Park preview image: ",ProjectSettings.globalize_path("user://park_tool_preview.png"))
	quit(0 if errors.is_empty() else 1)
func _check(ok:bool,message:String) -> void:
	if not ok: errors.append(message); push_error(message)
