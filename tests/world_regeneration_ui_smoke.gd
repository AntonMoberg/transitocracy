extends SceneTree
const Fixture=preload("res://tests/ui_fixture.gd")
const Traffic=preload("res://scripts/simulation/multiscale_traffic.gd")
var errors:Array[String]=[]

func _initialize() -> void: call_deferred("_run")

func _run() -> void:
	if DisplayServer.get_name()=="headless": push_error("World regeneration test requires a GPU renderer"); quit(1); return
	root.mode=Window.MODE_WINDOWED
	root.always_on_top=true
	root.size=Vector2i(1920,1080)
	root.content_scale_size=Vector2i(1920,1080)
	root.content_scale_mode=Window.CONTENT_SCALE_MODE_VIEWPORT
	root.grab_focus()
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var main=await Fixture.attach(self,1,8353461)
	main.playing=false
	if main.region==null: errors.append("Initial world generation failed"); _finish(); return
	await Fixture.settle_map(self,main.map_view,30000)
	var old_terrain=main.region.terrain
	var old_nodes:Array=[]
	for chunk in main.map_view.chunk_renderer.chunks.values(): old_nodes.append_array(chunk.nodes)
	main.map_size_selector.select(2)
	main._generate_region(4254893)
	var deadline:=Time.get_ticks_msec()+300000
	while main.generation_start_pending or main.generation_thread!=null or main.generation_render_pending:
		if Time.get_ticks_msec()>=deadline: errors.append("Regeneration timed out"); _finish(); return
		if main.generation_progress.status().failed: errors.append("Regeneration failed: "+main.generation_progress.status().stage); _finish(); return
		await process_frame
		await create_timer(.005).timeout
	main.playing=false
	await Fixture.settle_map(self,main.map_view,30000)
	_check(main.region.generation_seed==4254893 and main.region.cities.size()==768,"UI must publish the requested 768-city world")
	_check(main.region.terrain!=old_terrain and main.map_view.region==main.region,"map must receive the new simulation world")
	_check(main.map_view.chunk_renderer.source.terrain==main.region.terrain and main.map_view.terrain_layer.source==main.region.terrain,"terrain and geometry must belong to the same world")
	for node in old_nodes:
		_check(not is_instance_valid(node) or not node.is_visible_in_tree(),"old map chunks must not survive regeneration")
	var totals:Dictionary=main.region.get_region_totals()
	_check(totals.population>0 and totals.jobs>0,"regenerated world must contain people and jobs")
	_check(main.flow_profile.get_daily_totals().All>0,"regenerated world must have trip demand")
	_check(main.traffic_state.link_ids.size()==main.region.road_links.size(),"traffic must use the regenerated road network")
	_check(main.selected_jurisdiction_id==0,"regeneration must reset the HUD to the state")
	var opening:int=main.traffic_state.unix_seconds
	var departed:float=main.traffic_state.departed_trips
	main.set_process(false)
	main._on_mode_selected(Traffic.MINUTE)
	main.playing=true
	for _frame in range(48):
		main._process(.25)
		await process_frame
	main.playing=false
	_check(main.traffic_state.unix_seconds>opening and main.calendar_clock.unix_seconds==main.traffic_state.unix_seconds,"clock and simulation must advance together")
	_check(main.traffic_state.departed_trips>departed and main.traffic_state.served_cars>0,"traffic must depart and move after regeneration")
	print("Regenerated simulation: ",totals," advanced=",main.traffic_state.unix_seconds-opening," trips=",main.traffic_state.departed_trips-departed)
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://world_regenerated_4254893.png")
	main.queue_free()
	await process_frame
	_finish()

func _check(ok:bool,message:String) -> void:
	if not ok and not errors.has(message): errors.append(message)

func _finish() -> void:
	print("World regeneration UI: ","PASS" if errors.is_empty() else errors)
	quit(0 if errors.is_empty() else 1)
