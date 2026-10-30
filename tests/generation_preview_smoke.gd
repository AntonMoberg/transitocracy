extends SceneTree

const Progress=preload("res://scripts/simulation/generation_progress.gd")
const Region=preload("res://scripts/simulation/region_data.gd")
const Area=preload("res://scripts/simulation/jurisdiction_data.gd")
const Road=preload("res://scripts/simulation/road_link_data.gd")
var errors: Array[String]=[]

func _initialize() -> void: call_deferred("_run")

func _run() -> void:
	var reporter=Progress.new()
	var region=Region.new()
	var area=Area.new()
	area.bounds_km=Rect2(0,0,100,100)
	area.polygon_km=PackedVector2Array([Vector2.ZERO,Vector2(100,0),Vector2(100,100),Vector2(0,100)])
	region.jurisdictions.append(area)
	region.historical_routes.append({"points":PackedVector2Array([Vector2(5,50),Vector2(95,50)])})
	# Dormant municipality sites hug a route; the two real towns are elsewhere.
	for count in [32,256,768]:
		region.cities.clear()
		for i in range(count): region.cities.append({"id":i,"center_km":Vector2(10+float(i%80),50)})
		region.cities[0].center_km=Vector2(20,20)
		region.cities[1].center_km=Vector2(80,80)
		region.starting_city_ids.assign([0,1])
		reporter=Progress.new()
		reporter.report("Placing city streets",region)
		var packet: Dictionary=reporter.status().preview
		_check(packet.cities==[Vector2(20,20),Vector2(80,80)],"Dormant municipal sites appeared as real towns")
		_check(packet.road_guides and packet.roads.size()==1,"Early route sketches were not identified")
		region.cities[0].center_km=Vector2(21,21)
		_check(packet.cities[0]==Vector2(20,20),"Preview retained mutable city data")
	var overlay=preload("res://scripts/ui/generation_overlay.gd").new()
	overlay.reporter=reporter
	root.size=Vector2i(1024,700)
	root.add_child(overlay)
	overlay._process(0)
	_check(overlay.label.text.contains("2 settlements placed") and overlay.label.text.contains("Early route sketches"),"Loading caption did not distinguish towns and route sketches")
	if DisplayServer.get_name()!="headless":
		await process_frame
		await RenderingServer.frame_post_draw
		var pixels: Image=overlay.preview_view.get_texture().get_image()
		var scale: float=minf(pixels.get_width()/100.0,pixels.get_height()/100.0)*.9
		var offset: Vector2=(Vector2(pixels.get_size())-Vector2(100,100)*scale)*.5
		for point in [Vector2(20,20),Vector2(80,80)]:
			var pixel: Vector2i=Vector2i(point*scale+offset)
			_check(_gold(pixels.get_pixelv(pixel)),"An outlying town marker disappeared in the preview")
		_check(not _gold(pixels.get_pixelv(Vector2i(Vector2(50,50)*scale+offset))),"Dormant municipality rendered as a town")
		root.get_texture().get_image().save_png("user://generation_settlements.png")
	var road=Road.new()
	road.points=PackedVector2Array([Vector2(10,10),Vector2(90,90)])
	region.road_links.append(road)
	reporter.report("Routing highways",region)
	overlay._process(0)
	_check(not reporter.status().preview.road_guides and reporter.status().preview.roads==[road.points],"Built roads did not replace the route sketches")
	_check(not overlay.label.text.contains("Early route sketches"),"Completed roads still described as sketches")
	overlay.queue_free()
	await process_frame
	if not errors.is_empty(): push_error(str(errors))
	else: print("Loading preview: real settlements, visible outliers and early-route captions passed.")
	quit(0 if errors.is_empty() else 1)

func _gold(color: Color) -> bool:
	return color.r>color.g and color.r>color.b+.07

func _check(ok: bool, message: String) -> void:
	if not ok: errors.append(message)
