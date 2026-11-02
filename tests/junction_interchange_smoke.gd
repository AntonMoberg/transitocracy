extends SceneTree
const Geometry=preload("res://scripts/ui/map_geometry.gd")
const Renderer=preload("res://scripts/ui/map_chunk_renderer.gd")
const Water=preload("res://scripts/simulation/water_exclusions.gd")
var errors:Array[String]=[]
func _initialize() -> void: call_deferred("_run")
func _road(identity:String,path:PackedVector2Array,highway:bool=false) -> Dictionary:
	return {"identity":identity,"kind":"line","layer":"roads","points":path,"highway":highway,"lanes":2 if highway else 1,"slot":0,"style":4 if highway else 3,"urban":false}
func _interchange(feeder:bool=true,access:bool=true) -> Dictionary:
	var highway:=_road("highway",PackedVector2Array([Vector2(.1,.5),Vector2(.9,.5)]),true)
	highway["junctions"]=[{"node_id":42,"station_km":.4}]
	var arterial:=_road("arterial",PackedVector2Array([Vector2(.5,.15),Vector2(.5,.85)]))
	if feeder: arterial.points=PackedVector2Array([Vector2(.5,.5),Vector2(.5,.85)]); arterial["from_node"]=42
	else: arterial["junctions"]=[{"node_id":42,"station_km":.35}]
	return {"features":[highway,arterial],"bounds":Rect2(0,0,1,1),"terrain":null,"epoch":1,"interchanges":{42:Vector2(.5,.5)} if access else {}}
func _run() -> void:
	var first:=_road("incoming",PackedVector2Array([Vector2(-2,0),Vector2(0,0),Vector2(2,0)]))
	var second:=_road("skew",PackedVector2Array([Vector2(0,0),Vector2(.15,.2)]))
	var block:Dictionary={"identity":"city","kind":"block","layer":"blocks","points":Water.rectangle(Rect2(-.08,-.08,.3,.3)),"color":Color("f3f2f1")}
	var urban:=Geometry.index_source({"features":[first,second,block],"bounds":Rect2(-2,-2,4,4),"terrain":null})
	_check(urban.features.any(func(f):return f.identity.begins_with("crosswalk:")),"Incoming arterial did not get urban junction details")
	_check(urban.features.any(func(f):return f.identity.begins_with("curb:")),"Skew junction did not get a curb fillet")
	_check(not urban.features.any(func(f):return f.layer=="sidewalks" and Geometry.bounds(f.points).size.length()>.5),"Urban endpoint extended sidewalks through the countryside")
	var diamond:=Geometry.index_source(_interchange(false))
	var ramps:Array=diamond.features.filter(func(f):return f.identity.begins_with("ramp:"))
	_check(ramps.size()==4,"Crossroad interchange needs four visual slip roads")
	_check(not diamond.features.any(func(f):return f.identity.begins_with("crosswalk:")),"Highway interchange got pedestrian crosswalks")
	var t:=Geometry.index_source(_interchange())
	_check(t.features.filter(func(f):return f.identity.begins_with("ramp:")).size()==2,"T access needs a paired slip road")
	var crossing:=Geometry.index_source(_interchange(false,false))
	_check(not crossing.features.any(func(f):return f.identity.begins_with("ramp:")),"Grade-separated crossing invented highway access")
	if DisplayServer.get_name()!="headless": await _capture(diamond)
	print("Urban arterial context, skew curbs, real T/diamond access and crossing exclusion: ","PASS" if errors.is_empty() else errors)
	quit(0 if errors.is_empty() else 1)
func _capture(source:Dictionary) -> void:
	root.mode=Window.MODE_WINDOWED
	root.size=Vector2i(1100,1000); root.content_scale_size=root.size; root.always_on_top=true
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var background:=ColorRect.new(); background.color=Color("d3f4df"); background.size=Vector2(1100,1000); root.add_child(background)
	var renderer:=Renderer.new(); root.add_child(renderer)
	renderer.source=source; renderer.epoch=1
	renderer.map={"map_mode":"Roads","show_traffic_overlay":false,"selected_road_link_id":-1,"selected_local_street":Vector2i(-1,-1)}
	renderer.traffic_slots={0:0}; renderer._setup_traffic()
	renderer.transform=Transform2D(Vector2(950,0),Vector2(0,950),Vector2(75,25)); renderer._update_materials(950)
	for layer in Renderer.LAYERS:
		var packet:=Geometry.build(source,Vector3i.ZERO,layer)
		packet.merge({"part":0,"nodes":[],"bytes":0}); renderer.uploads.append(packet)
	renderer._publish(Time.get_ticks_usec()+1000000)
	for entry in renderer.chunks.values():
		for node in entry.nodes: node.show()
	await process_frame; await RenderingServer.frame_post_draw
	var path:="user://junctions_and_ramps.png"
	root.get_texture().get_image().save_png(path)
	print(ProjectSettings.globalize_path(path))
	renderer.queue_free(); await process_frame
func _check(ok:bool,message:String) -> void:
	if not ok: errors.append(message); push_error(message)
