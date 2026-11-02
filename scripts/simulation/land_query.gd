extends RefCounted
## Immutable containment index. A point and its cell anchor can only be
## separated by boundaries that actually pass through that cell.
const CELL_KM=8.0
const TOLERANCE=.0003
var bounds:Rect2
var width:int
var height:int
var anchors:PackedByteArray=PackedByteArray()
var edges:Dictionary={}
var polygon:PackedVector2Array
func _init(outline:PackedVector2Array) -> void:
	polygon=outline
	bounds=Rect2(outline[0],Vector2.ZERO)
	for point in outline: bounds=bounds.expand(point)
	bounds=bounds.grow(TOLERANCE)
	width=ceili(bounds.size.x/CELL_KM)+1
	height=ceili(bounds.size.y/CELL_KM)+1
	anchors.resize(width*height)
	# Classify each row with double-precision scanline intersections. The engine
	# ray test can misclassify long, densely sampled coastlines near collinearity.
	for y in range(height):
		var sample_y:float=_anchor(Vector2i(0,y)).y
		var crossings:Array[float]=[]
		for i in range(outline.size()):
			var a:Vector2=outline[i]
			var b:Vector2=outline[(i+1)%outline.size()]
			var ay:float=float(a.y)-sample_y
			var by:float=float(b.y)-sample_y
			if (ay>0)!=(by>0): crossings.append(float(a.x)-ay*(float(b.x)-float(a.x))/(by-ay))
		crossings.sort()
		var cursor:=0
		for x in range(width):
			while cursor<crossings.size() and crossings[cursor]<_anchor(Vector2i(x,y)).x: cursor+=1
			anchors[y*width+x]=posmod(cursor,2)
	for i in range(outline.size()):
		var a:Vector2=outline[i]
		var b:Vector2=outline[(i+1)%outline.size()]
		var rect:=Rect2(a,Vector2.ZERO).expand(b).grow(TOLERANCE)
		var first:=Vector2i(((rect.position-bounds.position)/CELL_KM).floor()).clamp(Vector2i.ZERO,Vector2i(width-1,height-1))
		var last:=Vector2i(((rect.end-bounds.position)/CELL_KM).floor()).clamp(Vector2i.ZERO,Vector2i(width-1,height-1))
		for y in range(first.y,last.y+1):
			for x in range(first.x,last.x+1):
				var key:=Vector2i(x,y)
				if not edges.has(key): edges[key]=PackedInt32Array()
				edges[key].append(i)
func _anchor(cell:Vector2i) -> Vector2:
	return bounds.position+(Vector2(cell)+Vector2(.451,.529))*CELL_KM
func contains(point:Vector2) -> bool:
	if not bounds.has_point(point): return false
	var cell:=Vector2i(((point-bounds.position)/CELL_KM).floor())
	var inside:bool=anchors[cell.y*width+cell.x]!=0
	var anchor:=_anchor(cell)
	var direction:=anchor-point
	var length_squared:=direction.length_squared()
	for id in edges.get(cell,PackedInt32Array()):
		var a:Vector2=polygon[id]
		var b:Vector2=polygon[(id+1)%polygon.size()]
		if point.distance_squared_to(Geometry2D.get_closest_point_to_segment(point,a,b))<=TOLERANCE*TOLERANCE: return true
		if length_squared<.000000001: continue
		var ay:float=direction.cross(a-point)
		var by:float=direction.cross(b-point)
		if (ay>0)==(by>0): continue
		var t:float=ay/(ay-by)
		var crossing:Vector2=a.lerp(b,t)
		var along:float=direction.dot(crossing-point)/length_squared
		if along>0 and along<1: inside=not inside
	return inside
