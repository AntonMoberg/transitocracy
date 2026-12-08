extends SceneTree
## Cold LOD refinement under building load, using the actual worker/upload queue.
const Geometry=preload("res://scripts/ui/map_geometry.gd")
const Renderer=preload("res://scripts/ui/map_chunk_renderer.gd")
var errors:Array[String]=[]
func _initialize() -> void: call_deferred("_run")
func _run() -> void:
	Engine.max_fps=120
	root.mode=Window.MODE_WINDOWED; root.always_on_top=true
	root.size=Vector2i(1600,1000); root.content_scale_size=root.size
	root.content_scale_mode=Window.CONTENT_SCALE_MODE_VIEWPORT
	root.grab_focus(); DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var features:Array=[]
	for y in range(128):
		for x in range(128):
			var corner:=Vector2(6+x*.03125,6+y*.03125)
			var polygon:=PackedVector2Array([corner,corner+Vector2(.012,0),corner+Vector2(.012,.018),corner+Vector2(0,.018)])
			features.append({"identity":"building:%d:%d"%[x,y],"kind":"building_inventory","layer":"buildings","points":polygon,"footprints":[polygon],"constructing":false,"color":Color("e7e8ed"),"min_ppk":100.0})
	features.append({"identity":"highway","kind":"line","layer":"roads","points":PackedVector2Array([Vector2(0,8),Vector2(16,8)]),"highway":true,"lanes":2,"slot":0,"style":4,"junctions":[{"node_id":42,"station_km":8.0}]})
	features.append({"identity":"arterial","kind":"line","layer":"roads","points":PackedVector2Array([Vector2(8,0),Vector2(8,16)]),"lanes":1,"slot":1,"style":3,"junctions":[{"node_id":42,"station_km":8.0}]})
	features.append({"identity":"river","kind":"line","layer":"water","points":PackedVector2Array([Vector2(7.85,6),Vector2(7.7,7.5),Vector2(7.75,8.5),Vector2(8.1,10)]),"widths":PackedFloat32Array([.02,.025,.03,.035]),"meters":30.0,"slot":-2,"fade":Vector2(10,12),"min_ppk":10.0})
	var source:=Geometry.index_source({"features":features,"bounds":Rect2(0,0,16,16),"terrain":null,"epoch":1,"slots":{0:0,1:1},"interchanges":{42:Vector2(8,8)}})
	var renderer:=Renderer.new(); root.add_child(renderer)
	renderer.source=source; renderer.epoch=1
	renderer.map={"terrain_base_pending":false,"terrain_detail_workers":[],"map_mode":"Roads","show_traffic_overlay":false,"selected_road_link_id":-1,"selected_local_street":Vector2i(-1,-1)}
	renderer.traffic_slots=source.slots; renderer._setup_traffic()
	# Begin several obsolete building jobs, as a fast wheel zoom would do.
	renderer.visible_world=Rect2(6,6,4,4); renderer.target_level=4
	for i in range(3): await _tick(renderer,400)
	renderer.visible_world=Rect2(7.3,7.5,1.6,1.0); renderer.target_level=5
	var start:=Time.get_ticks_msec()
	var water_ms:=-1; var ramps_ms:=-1; var buildings_ms:=-1
	while Time.get_ticks_msec()-start<10000:
		await _tick(renderer,1000)
		var elapsed:=Time.get_ticks_msec()-start
		if water_ms<0 and _ready_layer(renderer,"water"): water_ms=elapsed
		if ramps_ms<0 and _ready_layer(renderer,"structures"): ramps_ms=elapsed
		if buildings_ms<0 and _ready_layer(renderer,"buildings"): buildings_ms=elapsed
		if min(water_ms,ramps_ms,buildings_ms)>=0: break
	print("Cold detail refinement: water=%d ms, ramps=%d ms, buildings=%d ms"%[water_ms,ramps_ms,buildings_ms])
	if OS.get_cmdline_user_args().has("--enforce-latency"):
		_check(water_ms>=0 and water_ms<500,"Visible water waited behind urban detail")
		_check(ramps_ms>=0 and ramps_ms<500,"Visible highway structures waited behind urban detail")
	_check(min(water_ms,ramps_ms,buildings_ms)>=0,"Detail refinement did not finish")
	await _upload_backlog(renderer)
	await _staged_replacement(renderer)
	renderer.queue_free(); await process_frame
	quit(0 if errors.is_empty() else 1)
func _upload_backlog(renderer) -> void:
	while not renderer.workers.is_empty():
		renderer._poll_workers(); await process_frame
	renderer._publish(Time.get_ticks_usec()+1000000)
	var before:int=renderer.publish_count
	# Empty offscreen tiles are common during navigation too. The old full
	# queue sort exhausted every frame's budget before publishing even one.
	for i in range(2048):
		renderer.uploads.append({"key":Vector3i(6,i%64,i/64),"layer":"buildings","epoch":renderer.epoch,"parts":[],"part":0,"nodes":[],"bytes":0,"buildings":0,"streets":0,"districts":0})
	var start:=Time.get_ticks_msec()
	var peak_us:=0
	while renderer.publish_count-before<2048 and Time.get_ticks_msec()-start<1000:
		renderer._publish(Time.get_ticks_usec()+Renderer.BUDGET_US)
		peak_us=maxi(peak_us,renderer.last_publish_us)
		await process_frame
	_check(renderer.publish_count-before>=2048,"Ready mesh backlog permanently starved GPU publication")
	print("Upload backlog: ",renderer.publish_count-before," packets drained in ",Time.get_ticks_msec()-start," ms; largest publication tick ",peak_us," us")
func _staged_replacement(renderer) -> void:
	# An early-source road job can finish after the full city index. It must
	# not replace a refined chunk, and unchanged rivers should keep their mesh.
	while not renderer.workers.is_empty():
		renderer._poll_workers(); await process_frame
	renderer._publish(Time.get_ticks_usec()+1000000)
	var water_id:String=""
	for id in renderer.chunks:
		if id.begins_with("water:") and not renderer.chunks[id].nodes.is_empty(): water_id=id; break
	_check(not water_id.is_empty(),"Latency fixture never published a river mesh")
	var water_node:int=renderer.chunks[water_id].nodes[0].get_instance_id()
	var previous_epoch:int=renderer.epoch
	renderer.source["base_only"]=true
	var final_source:Dictionary=renderer.source.duplicate()
	final_source.erase("base_only"); final_source["changed"]={}
	var stale_packet:Dictionary=Geometry.build(renderer.source,Vector3i.ZERO,"roads")
	var stale_thread:=Thread.new()
	stale_thread.start(func():return stale_packet)
	var index_thread:=Thread.new()
	index_thread.start(func():return final_source)
	while stale_thread.is_alive() or index_thread.is_alive(): await process_frame
	renderer.workers.append({"thread":stale_thread,"kind":"chunks","epoch":previous_epoch})
	renderer.workers.append({"thread":index_thread,"kind":"index","epoch":previous_epoch})
	var published:int=renderer.publish_count
	renderer._poll_workers(); renderer._publish(Time.get_ticks_usec()+1000000)
	_check(renderer.publish_count==published,"Early-source job overwrote final-source geometry")
	_check(renderer.chunks[water_id].nodes[0].get_instance_id()==water_node and renderer.chunks[water_id].epoch==renderer.epoch,"Final source discarded unchanged early river mesh")
func _tick(renderer,ppk:float) -> void:
	renderer.tick_id+=1
	renderer._poll_workers(); renderer._publish(Time.get_ticks_usec()+Renderer.BUDGET_US)
	renderer._select_chunks(ppk); renderer._start_jobs()
	renderer.transform=Transform2D(Vector2(ppk,0),Vector2(0,ppk),-renderer.visible_world.position*ppk)
	renderer._update_materials(ppk)
	await process_frame
func _ready_layer(renderer,layer:String) -> bool:
	var width:float=renderer.source.bounds.size.x/pow(2.0,renderer.target_level)
	var first:=Vector2i(renderer.visible_world.position/width)
	var last:=Vector2i(renderer.visible_world.end/width)
	for y in range(first.y,last.y+1):
		for x in range(first.x,last.x+1):
			var key:=Vector3i(renderer.target_level,x,y)
			if not Geometry.tile_rect(renderer.source.bounds,key).intersects(renderer.visible_world): continue
			var id:String=renderer._chunk_id(key,layer)
			if not renderer.chunks.has(id) or not renderer.chunks[id].wanted: return false
	return true
func _check(ok:bool,message:String) -> void:
	if not ok: errors.append(message); push_error(message)
