extends SceneTree
const Geometry=preload("res://scripts/ui/map_geometry.gd")
const Water=preload("res://scripts/simulation/water_exclusions.gd")
func _initialize() -> void:
	var rng:=RandomNumberGenerator.new(); rng.seed=901
	var features:Array=[]
	for i in range(3000):
		var point:=Vector2(rng.randf_range(120,125),rng.randf_range(80,85))
		features.append({"identity":"test:%d"%i,"kind":"block","layer":"blocks" if i%2==0 else "buildings","points":Water.rectangle(Rect2(point,Vector2(.02,.03))),"color":Color.WHITE})
	features.append({"identity":"long-road","kind":"line","layer":"roads","highway":true,"points":PackedVector2Array([Vector2(0,0),Vector2(400,300)]),"slot":0})
	var source:=Geometry.index_source({"features":features,"bounds":Rect2(0,0,512,512),"terrain":null})
	for i in range(100):
		var point:=Vector2(rng.randf_range(119,125),rng.randf_range(79,85))
		var rect:=Rect2(point,Vector2(rng.randf_range(.01,3),rng.randf_range(.01,3)))
		if i==0: rect=Rect2(0,0,512,512)
		for layer in ["","blocks","buildings","roads","water"]:
			var expected:Array=[]
			for id in range(source.features.size()):
				var f:Dictionary=source.features[id]
				if (layer.is_empty() or f.layer==layer) and f.bounds.intersects(rect): expected.append(id)
			if Geometry.query(source,rect,layer)!=expected: push_error("Sparse layer query omitted or duplicated geometry"); quit(1); return
	print("Sparse urban layer indexing matches exhaustive geometry queries: PASS")
	quit()
