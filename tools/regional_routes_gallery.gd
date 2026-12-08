extends SceneTree
const Setup=preload("res://scripts/simulation/region_setup.gd")
const Map=preload("res://scripts/ui/region_map.gd")
var errors:Array[String]=[]

func _initialize() -> void: call_deferred("_run")

func _run() -> void:
	var seed_value:=1729
	var cities:=32
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("seed="): seed_value=int(argument.trim_prefix("seed="))
		if argument.begins_with("cities="): cities=int(argument.trim_prefix("cities="))
	if DisplayServer.get_name()=="headless": push_error("Road gallery requires a graphical renderer"); quit(1); return
	# Fullscreen background windows are occlusion-throttled by Windows/D3D12.
	root.mode=Window.MODE_WINDOWED
	root.always_on_top=true
	root.size=Vector2i(1920,1080)
	root.content_scale_size=Vector2i(1920,1080)
	root.content_scale_mode=Window.CONTENT_SCALE_MODE_VIEWPORT
	root.grab_focus()
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	await process_frame
	var payload:Dictionary=Setup.build(seed_value,cities,.1)
	errors.append_array(payload.errors)
	if not errors.is_empty(): push_error(str(errors)); quit(1); return
	var region=payload.region
	var map=Map.new()
	root.add_child(map)
	map.size=Vector2(1920,1080)
	map.set_region(region)
	map.set_traffic_profile(payload.traffic_state.profile)
	map.set_road_traffic_mode(map.ROAD_LIVE,payload.traffic_state)
	await _capture(map,"overview",seed_value)
	var city_id:int=region.primary_center_ids[0]
	var center:Vector2=region.cities[city_id].center_km
	map.zoom=50.0/map._map_scale()
	map.pan=-(center-map._world_center())*50.0
	await _capture(map,"city_2km",seed_value)
	var access:Vector2=region.road_nodes[region.city_highway_access_node_ids[city_id]].position_km
	var approach:=center
	var distance:=INF
	for node in region.road_nodes:
		if not node.is_urban_street or node.city_id!=city_id: continue
		if node.position_km.distance_squared_to(access)<distance:
			distance=node.position_km.distance_squared_to(access)
			approach=node.position_km
	map.zoom=200.0/map._map_scale()
	map.pan=-(approach-map._world_center())*200.0
	await _capture(map,"approach_500m",seed_value)
	var neighborhood=region.neighborhoods[region.cities[city_id].neighborhood_ids[0]]
	var street:Vector2=neighborhood.street_layout.bounds.get_center()
	map.zoom=8000.0/map._map_scale()
	map.pan=-(street-map._world_center())*8000.0
	await _capture(map,"streets",seed_value)
	map.queue_free()
	await process_frame
	if not errors.is_empty(): push_error(str(errors))
	quit(0 if errors.is_empty() else 1)

func _capture(map,label:String,seed_value:int) -> void:
	for i in range(3): await process_frame
	var deadline:=Time.get_ticks_msec()+30000
	while not map.chunk_renderer.is_settled() and Time.get_ticks_msec()<deadline:
		await process_frame
		await create_timer(.005).timeout
	if not map.chunk_renderer.is_settled():
		var renderer=map.chunk_renderer
		print("Gallery diagnostics: ticks=",renderer.tick_id," stage=",renderer.snapshot_stage," cursor=",renderer.snapshot_cursor," part=",renderer.neighborhood_part," features=",renderer.snapshot.get("features",[]).size()," workers=",renderer.workers.size()," source=",renderer.source.size()," epoch=",renderer.epoch," fps=",Engine.get_frames_per_second())
		errors.append("Road gallery did not settle: "+label)
	await process_frame
	await RenderingServer.frame_post_draw
	var path: String="user://regional_roads_%d_%s.png"%[seed_value,label]
	if root.get_texture().get_image().save_png(path)!=OK: errors.append("Could not save "+path)
	print("Road gallery: ",ProjectSettings.globalize_path(path))
