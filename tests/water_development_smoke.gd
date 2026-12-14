extends SceneTree
const Water=preload("res://scripts/simulation/water_exclusions.gd")
const Terrain=preload("res://scripts/simulation/terrain_data.gd")
const Geography=preload("res://scripts/simulation/state_geography.gd")
const Streets=preload("res://scripts/simulation/water_streets.gd")
const Layout=preload("res://scripts/simulation/street_layout.gd")
class Channel:
	extends RefCounted
	func water_at(point:Vector2) -> bool: return absf(point.x)<.04
var errors:Array[String]=[]
func _initialize() -> void:
	var terrain=Terrain.new()
	terrain.land_polygon=Water.rectangle(Rect2(-10,-10,20,20))
	terrain.lakes.append({"polygon":Water.rectangle(Rect2(-.05,-.05,.1,.1))})
	terrain.rivers.append({"points":PackedVector2Array([Vector2(-1,.5),Vector2(0,.5),Vector2(.3,1)]),"widths_km":PackedFloat32Array([.06,.08,.09])})
	var water=Water.new(terrain)
	var subject:=Water.rectangle(Rect2(-.2,-.2,.4,.4))
	var pieces:=water.clip(subject)
	var area:=0.0
	for polygon in pieces:
		area+=Geography.polygon_area(polygon)
		_check(not Geometry2D.is_point_in_polygon(Vector2.ZERO,polygon),"Lake hole filled as developable land")
		_check(Geometry2D.triangulate_polygon(polygon).size()>0,"Invalid clipped land face")
	_check(pieces.size()>=2 and area>.14 and area<.146,"Lake bank setback or dry area incorrect")
	for polygon in water.clip(Water.rectangle(Rect2(-.2,.35,.6,.6))):
		for mask in water.nearby(Geography._bounds(polygon)):
			for overlap in Geometry2D.intersect_polygons(polygon,mask): _check(Geography.polygon_area(overlap)<.0000001,"Curved river bank covered by development")
	var layout=Layout.new()
	layout.nodes=PackedVector2Array([Vector2(-.2,-.1),Vector2(.2,-.1),Vector2(-.2,.1),Vector2(.2,.1)])
	layout.edges=PackedVector2Array([Vector2(0,1),Vector2(2,3),Vector2(0,2),Vector2(1,3)])
	layout.classes=PackedStringArray(["Collector","Collector","Local","Local"])
	layout.phases=PackedInt32Array([1,1,2,2]); layout.lengths=PackedFloat32Array([.4,.4,.2,.2])
	layout.arterial_nodes=PackedInt32Array([0])
	layout.blocks.append({"polygon":Water.rectangle(Rect2(.05,.3,.04,.04)),"park":false,"water_cut":true})
	Streets.apply(layout,Channel.new())
	_check(layout.blocks[0].park and layout.blocks[0].get("water_isolated",false),"Isolated far-bank fragment remained developed")
	_check(layout.grade_separated_edges.size()==1 and layout.closed_edges.size()==1,"Parallel grid crossings were all bridged or disconnected")
	for path in layout.core_paths:
		for edge in path.edges: _check(not layout.closed_edges.has(edge),"Closed river crossing survived in the routing backbone")
	# A grid laid across the channel with only local streets crossing it: the
	# far bank keeps its streets through one crossing made a collector bridge.
	var across=Layout.new()
	var xs:=[.3,.2,.1,-.1,-.2,-.3]
	for y in [0.0,.1]:
		for x in xs: across.nodes.append(Vector2(x,y))
	var edges:=[]
	for row in range(2):
		for i in range(xs.size()-1): edges.append(Vector2(row*6+i,row*6+i+1))
	for i in range(xs.size()): edges.append(Vector2(i,6+i))
	for edge in edges:
		across.edges.append(edge); across.classes.append("Local"); across.phases.append(1)
		across.lengths.append(across.nodes[int(edge.x)].distance_to(across.nodes[int(edge.y)]))
	across.arterial_nodes=PackedInt32Array([0])
	Streets.apply(across,Channel.new())
	var bridges:=0
	for id in across.grade_separated_edges:
		bridges+=1
		_check(across.classes[id]=="Collector","A bridge to the far bank was left a local street")
	_check(bridges==1,"The far bank needs exactly one bridge, got %d" % bridges)
	var west_open:=0
	for id in range(across.edges.size()):
		if not across.closed_edges.has(id) and across.nodes[int(across.edges[id].x)].x<0.0 and across.nodes[int(across.edges[id].y)].x<0.0: west_open+=1
	_check(west_open==7,"Far-bank streets closed although a bridge reaches them (%d open)" % west_open)
	# Blocks the water cuts keep a green strip along the bank; buildings keep
	# the street side.
	var banked=Layout.new()
	banked.blocks.append({"polygon":Water.rectangle(Rect2(-.2,-.2,.4,.4)),"park":false,"seed":1})
	water.clip_layout(banked)
	var green:=0
	for block in banked.blocks:
		if block.park:
			_check(block.get("park_kind","")=="Riverside","A bank strip is not riverside green")
			green+=1
			continue
		for point in block.polygon:
			# Distance from the lake (the square of half-side .05 at the origin);
			# round offsets are drawn in chords, a few metres inside the arc.
			var outside:=Vector2(maxf(absf(point.x)-.05,0.0),maxf(absf(point.y)-.05,0.0)).length()
			_check(outside>Water.SETBACK_KM+Water.BANK_GREEN_KM-.004,"Built land reaches into the bank green %s %f" % [point, outside])
	_check(green>=1,"No riverside green along a cut block")
	print("Water exclusion holes, bank setbacks and curved channels: PASS")
	quit(0 if errors.is_empty() else 1)
func _check(ok:bool,message:String) -> void:
	if not ok: errors.append(message); push_error(message)
