extends SceneTree
const Map=preload("res://scripts/ui/region_map.gd")
const Region=preload("res://scripts/simulation/region_data.gd")
const Jurisdiction=preload("res://scripts/simulation/jurisdiction_data.gd")
const Terrain=preload("res://scripts/simulation/terrain_data.gd")
const NodeData=preload("res://scripts/simulation/road_node_data.gd")
const Roads=preload("res://scripts/simulation/road_link_data.gd")
const Snapshot=preload("res://scripts/simulation/region_snapshot.gd")
const Style=preload("res://scripts/ui/map_style.gd")
var errors:Array[String]=[]

func _initialize() -> void: call_deferred("_run")

func _run() -> void:
	if DisplayServer.get_name()=="headless": push_error("World swap test requires a GPU renderer"); quit(1); return
	root.mode=Window.MODE_WINDOWED
	root.always_on_top=true
	root.size=Vector2i(1000,800)
	root.content_scale_size=Vector2i(1000,800)
	root.content_scale_mode=Window.CONTENT_SCALE_MODE_VIEWPORT
	root.grab_focus()
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var map=Map.new()
	root.add_child(map)
	map.size=Vector2(1000,800)
	var old=_region(64,48)
	map.set_region(old)
	_focus(map,Vector2(32,48))
	await _settle(map)
	await RenderingServer.frame_post_draw
	var screen:Vector2i=Vector2i(map._world_to_screen(Vector2(32,48)))
	var pixel:Color=root.get_texture().get_image().get_pixelv(screen)
	_check(pixel.b<.8,"fixture must display the original road before regeneration")
	var old_nodes:Array=[]
	for chunk in map.chunk_renderer.chunks.values(): old_nodes.append_array(chunk.nodes)
	var next=_region(32,8)
	map.set_region(next)
	_focus(map,Vector2(32,48))
	await _settle(map)
	await RenderingServer.frame_post_draw
	var pixels:Image=root.get_texture().get_image()
	pixels.save_png("user://map_world_swap.png")
	screen=Vector2i(map._world_to_screen(Vector2(32,48)))
	pixel=pixels.get_pixelv(screen)
	_check(Vector3(pixel.r,pixel.g,pixel.b).distance_to(Vector3(Style.WATER.r,Style.WATER.g,Style.WATER.b))<.05,"old-world road must disappear from the new world's ocean")
	for node in old_nodes:
		_check(not is_instance_valid(node) or not node.is_visible_in_tree(),"old world mesh must not be retained after the terrain changes")
	# Normal daily snapshots share terrain and should retain unchanged tiles.
	_focus(map,Vector2(32,8))
	await _settle(map)
	var visible_nodes:Array=[]
	for chunk in map.chunk_renderer.chunks.values():
		for node in chunk.nodes:
			if node.is_visible_in_tree(): visible_nodes.append(node)
	var copy=Snapshot.copy_region(next)
	map.region=copy
	map.refresh_static()
	await process_frame
	_check(visible_nodes.any(func(node):return is_instance_valid(node) and node.is_visible_in_tree()),"daily snapshots must retain displayed geography during refinement")
	await _settle(map)
	map.queue_free()
	await process_frame
	print("Map world replacement: ","PASS" if errors.is_empty() else errors)
	quit(0 if errors.is_empty() else 1)

func _focus(map,center:Vector2) -> void:
	map.zoom=32.0/map._map_scale()
	map.pan=-(center-map._world_center())*32.0
	map.refresh_static()

func _settle(map) -> void:
	await process_frame
	var deadline:=Time.get_ticks_msec()+20000
	while (not map.chunk_renderer.is_settled() or map.terrain_base_textures.is_empty() or not map.terrain_detail_workers.is_empty()) and Time.get_ticks_msec()<deadline:
		await process_frame
		await create_timer(.005).timeout
	_check(map.chunk_renderer.is_settled() and not map.terrain_base_textures.is_empty(),"replacement map must finish rendering")
	await process_frame

func _region(height:float,road_y:float):
	var region=Region.new()
	var state=Jurisdiction.new()
	state.id=0
	state.bounds_km=Rect2(0,0,64,height)
	state.polygon_km=PackedVector2Array([Vector2.ZERO,Vector2(64,0),Vector2(64,height),Vector2(0,height)])
	region.jurisdictions.append(state)
	region.terrain=Terrain.new()
	region.terrain.bounds=Rect2(0,0,64,64)
	region.terrain.width=33
	region.terrain.height=33
	region.terrain.elevations.resize(33*33)
	region.terrain.elevations.fill(100.0)
	for point in [Vector2(4,road_y),Vector2(60,road_y)]:
		var node=NodeData.new()
		node.id=region.road_nodes.size()
		node.position_km=point
		region.road_nodes.append(node)
	var road=Roads.new()
	road.id=0
	road.from_node_id=0
	road.to_node_id=1
	road.road_class=Roads.HIGHWAY
	road.points=PackedVector2Array([region.road_nodes[0].position_km,region.road_nodes[1].position_km])
	road.recalculate_length()
	region.road_links.append(road)
	return region

func _check(ok:bool,message:String) -> void:
	if not ok and not errors.has(message): errors.append(message)
