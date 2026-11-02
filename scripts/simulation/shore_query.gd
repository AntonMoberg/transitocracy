extends RefCounted
## Immutable segment BVH; shorelines may fold back or run in any direction.
var nodes:Array[Dictionary]=[]

func _init(chains:Array=[]) -> void:
	var segments:Array=[]
	for chain in chains:
		for i in range(1,chain.size()):
			if chain[i-1].distance_squared_to(chain[i])>.00000001:
				segments.append({"a":chain[i-1],"b":chain[i],"bounds":Rect2(chain[i-1],Vector2.ZERO).expand(chain[i])})
	if not segments.is_empty(): _build(segments)

func _build(segments:Array) -> int:
	var bounds:Rect2=segments[0].bounds
	for segment in segments: bounds=bounds.merge(segment.bounds)
	var id:=nodes.size()
	nodes.append({"bounds":bounds,"segments":[],"left":-1,"right":-1})
	if segments.size()<=8: nodes[id].segments=segments; return id
	var axis:=0 if bounds.size.x>=bounds.size.y else 1
	segments.sort_custom(func(a,b):return a.bounds.get_center()[axis]<b.bounds.get_center()[axis])
	var middle:int=segments.size()/2
	nodes[id].left=_build(segments.slice(0,middle))
	nodes[id].right=_build(segments.slice(middle))
	return id

func closest(point:Vector2) -> Vector2:
	if nodes.is_empty(): return point
	var result:=point
	var best:=INF
	var pending:Array[int]=[0]
	while not pending.is_empty():
		var node:Dictionary=nodes[pending.pop_back()]
		if _distance_squared(node.bounds,point)>best: continue
		if node.left<0:
			for segment in node.segments:
				var near:=Geometry2D.get_closest_point_to_segment(point,segment.a,segment.b)
				var distance:=point.distance_squared_to(near)
				if distance<best: best=distance; result=near
		else:
			var first:int=node.left
			var last:int=node.right
			if _distance_squared(nodes[first].bounds,point)<_distance_squared(nodes[last].bounds,point):
				pending.append(last); pending.append(first)
			else: pending.append(first); pending.append(last)
	return result

static func _distance_squared(bounds:Rect2,point:Vector2) -> float:
	return point.distance_squared_to(Vector2(clampf(point.x,bounds.position.x,bounds.end.x),clampf(point.y,bounds.position.y,bounds.end.y)))
