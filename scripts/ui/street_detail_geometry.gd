extends RefCounted
const Section=preload("res://scripts/simulation/street_cross_section.gd")
const Topology=preload("res://scripts/simulation/road_topology.gd")

static func node_key(point:Vector2) -> Vector2i:
	return Vector2i((point*1000.0).round())

static func offset_path(path:PackedVector2Array,offset:float) -> PackedVector2Array:
	var result:=PackedVector2Array()
	for i in range(path.size()):
		var direction:Vector2=(path[mini(i+1,path.size()-1)]-path[maxi(0,i-1)]).normalized()
		result.append(path[i]+direction.orthogonal()*offset)
	return result

static func separated_at(feature:Dictionary,point:Vector2) -> bool:
	for crossing in feature.get("crossings",[]):
		if point.distance_to(crossing.point)<.001: return true
	for span in feature.get("terrain_spans",[]):
		if span.kind not in ["Bridge","Tunnel"]: continue
		var path:PackedVector2Array=span.get("points",PackedVector2Array([span.from,span.to]))
		for i in range(1,path.size()):
			if point.distance_to(Geometry2D.get_closest_point_to_segment(point,path[i-1],path[i]))<.001: return true
	return false

## Kerbside parking: stalls this long, marked by a white T where two meet.
## At a junction the kerb bulges out over the parking lane alongside the
## crosswalk (a stretch starts at the crosswalk's far edge, BULB_BACK_M after
## the corner side of it) and a little past it, then tapers back.
const STALL_M:=6.5
const BULB_BACK_M:=4.5
const BULB_M:=1.5
const BULB_TAPER_M:=1.5
const PAINT_M:=.12
const PAINT_COLOR:=Color(.96,.96,.94)
const MapStyle:=preload("res://scripts/ui/map_style.gd")
const SIDEWALK_COLOR:=MapStyle.SIDEWALK
## A bulb-out's corner by the junction is rounded this much, in metres
## (with the crossing street's bulb: one curve round the street corner).
const CORNER_M:=4.5
## The kerb round a corner fades between the two streets' colours in this
## many steps.
const CORNER_STEPS:=12
## A bulb-out covers this share of the parking lane's width.
const BULB_SHARE:=0.5
## The kerb edge drawn along a street outside its kerb, in metres.
const KERB_EDGE_M:=0.8

## A street stretch's markings: a centre line on collectors and arterials
## (none on local streets), lane lines between lanes going the same way, and
## parking stalls marked with a T at each end, the kerb bulging out over the
## parking lane at the ends that meet a junction. `bulbs` [start, end]: how
## far back from that end of `path` the bulb-out reaches, in metres (to the
## crossing street's lanes, so the two streets' bulbs meet at the corner), or
## -1 for none.
static func _markings(additions:Array,f:Dictionary,path:PackedVector2Array,identity:String,bulbs:Array=[BULB_BACK_M,BULB_BACK_M],corners:Array=[]) -> void:
	var local:bool=f.get("local",false) or f.get("road_class","")=="Local"
	var lanes:int=f.get("lanes",1)
	if not local:
		additions.append({"identity":identity+":center","kind":"line","layer":"street_details","points":path,"meters":PAINT_M,"slot":-6,"min_ppk":2000.0})
	var length_m:float=Topology.length(path)*1000.0
	var edge_m:float=Section.travelway("Local",lanes)*.5
	var parking_m:float=Section.parking(_road_class(f),lanes)
	for side in [-1.0,1.0]:
		var first_m:float=BULB_M+BULB_TAPER_M if _side_bulb(bulbs[0],side)[0]>=0.0 else 0.0
		var last_m:float=length_m-(BULB_M+BULB_TAPER_M if _side_bulb(bulbs[1],side)[0]>=0.0 else 0.0)
		for lane in range(1,lanes):
			var lane_path:=offset_path(path,side*(lane*Section.LANE_M+.35)*.001)
			additions.append({"identity":identity+":lane:%s:%d" % [side,lane],"kind":"line","layer":"street_details","points":lane_path,"meters":PAINT_M,"slot":-7,"min_ppk":2000.0})
		if parking_m<=0.0: continue
		# Bulb-outs: the sidewalk raised over the parking lane by the
		# crosswalk, joined to the sidewalk over the kerb edge and tapering
		# back to the kerb, with the kerb edge run around its road sides.
		var kerb_m:float=edge_m+parking_m
		var outer_m:float=kerb_m+KERB_EDGE_M+.2
		for end in range(2):
			var back:float=_side_bulb(bulbs[end],side)[0]
			var radius:float=_side_bulb(bulbs[end],side)[1]
			if back<0.0: continue
			var inward:float=1.0 if end==0 else -1.0 # along the path, away from the junction
			var corner_m:float=-back if end==0 else length_m+back
			var ends:Array=[corner_m,corner_m+inward*(BULB_M+back),corner_m+inward*(BULB_M+BULB_TAPER_M+back)]
			# Clamp so a short stretch's two bulbs do not cross.
			if end==0: ends=[ends[0],minf(ends[1],length_m*.5),minf(ends[2],length_m*.5+BULB_TAPER_M)]
			else: ends=[ends[0],maxf(ends[1],length_m*.5),maxf(ends[2],length_m*.5-BULB_TAPER_M)]
			var e:float=KERB_EDGE_M
			# The bulb covers BULB_SHARE of the parking lane; its taper's slope
			# sets how far along the kerb edge around it reaches past it.
			var face_m:float=kerb_m-parking_m*BULB_SHARE
			var depth_m:float=kerb_m-face_m
			var past:float=e*(sqrt(BULB_TAPER_M*BULB_TAPER_M+depth_m*depth_m)-BULB_TAPER_M)/depth_m
			var tail:float=past+e*BULB_TAPER_M/depth_m
			var world:=func(points:Array)->PackedVector2Array:
				var polygon:=PackedVector2Array()
				for corner in points: polygon.append(_station_point(path,corner[0]*.001,side*corner[1]*.001))
				return polygon
			# Square-cornered, then cut round at the corner by a circle that
			# the crossing street's bulb is cut by too, so the two meet in one
			# curve. The kerb edge: the same grown by its width, less the bulb.
			# Behind the bulb the sidewalk is paved over its grass verge, round
			# the corner too (cut by the same circle, so no road is covered).
			# Square ends where no street crosses (radius 0): nothing to cut.
			var cut:=func(grow:float)->PackedVector2Array: return world.call(_corner_cut(ends[0],face_m,inward,radius,grow)) if radius>0.0 else PackedVector2Array()
			var paved_m:float=kerb_m+Section.sidewalk(_road_class(f))+Section.verge(_road_class(f))+.1
			var paved:Array=_round_corner(world.call([[ends[0],paved_m],[ends[0],kerb_m],[ends[2],kerb_m],[ends[2],paved_m]]),cut.call(0.0))
			if not paved.is_empty():
				additions.append({"identity":identity+":walk:%s:%d" % [side,end],"kind":"block","layer":"junctions","points":paved[0],"color":SIDEWALK_COLOR,"lift":0.08,"min_ppk":1000.0})
			var bulb:Array=_round_corner(world.call([[ends[0],outer_m],[ends[0],face_m],[ends[1],face_m],[ends[2],kerb_m],[ends[2],outer_m]]),cut.call(0.0))
			var grown:Array=_round_corner(world.call([[ends[0]-inward*e,outer_m],[ends[0]-inward*e,face_m-e],[ends[1]+inward*past,face_m-e],[ends[2]+inward*tail,kerb_m],[ends[2]+inward*tail,kerb_m+e],[ends[2],kerb_m+e],[ends[2],outer_m]]),cut.call(e))
			if bulb.is_empty() or grown.is_empty(): continue
			# Past the bulb's taper the ring is only as wide as the street's own
			# kerb edge, so it does not stand out into the sidewalk.
			# The whole kerb ring, under every bulb (prepare draws the bulbs
			# last), so it runs on round the corner the crossing street's bulb
			# shares.
			var kerb_color:Color=MapStyle.kerb_color(f.get("style",MapStyle.RoadStyle.LOCAL if local else MapStyle.RoadStyle.ARTERIAL))
			additions.append({"identity":identity+":kerb:%s:%d" % [side,end],"kind":"block","layer":"junctions","points":grown[0],"color":kerb_color,"lift":0.13,"min_ppk":1000.0})
			# Round the corner the kerb fades from this street's colour to the
			# crossing street's: the corner's quarter ring, sampled from the
			# crossing street's face (0) to this street's (CORNER_STEPS).
			if radius<=0.0: continue
			var ring:Array=[]
			for step in range(CORNER_STEPS+1):
				var angle:float=PI*.5*step/CORNER_STEPS
				var pair:=PackedVector2Array()
				for grow in [0.0,e]:
					var ring_radius:float=CORNER_M+grow
					pair.append(_station_point(path,(ends[0]-inward*grow+inward*(ring_radius-ring_radius*cos(angle)))*.001,side*(face_m-grow+ring_radius-ring_radius*sin(angle))*.001))
				ring.append(pair)
			var centre:Vector2=_station_point(path,(ends[0]+inward*CORNER_M)*.001,side*(face_m+CORNER_M)*.001)
			var partner:=-1
			for index in range(corners.size()):
				if corners[index].centre.distance_to(centre)<.0008: partner=index; break
			if partner<0:
				corners.append({"centre":centre,"ring":ring,"color":kerb_color})
			else:
				# The first bulb's ring runs from its partner's face (this
				# street) to its own.
				var first:Dictionary=corners[partner]
				corners.remove_at(partner)
				for step in range(CORNER_STEPS):
					var a:PackedVector2Array=first.ring[step]
					var b:PackedVector2Array=first.ring[step+1]
					additions.append({"identity":identity+":kerb:fade:%s:%d:%d" % [side,end,step],"kind":"block","layer":"junctions","points":PackedVector2Array([a[0],b[0],b[1],a[1]]),"color":kerb_color.lerp(first.color,(step+.5)/CORNER_STEPS),"lift":0.14,"min_ppk":1000.0})
			additions.append({"identity":identity+":bulb:%s:%d" % [side,end],"kind":"block","layer":"junctions","points":bulb[0],"color":SIDEWALK_COLOR,"raised":true,"min_ppk":1000.0})
		if length_m<2.0*(BULB_M+BULB_TAPER_M)+STALL_M: continue
		# Stalls between the bulbs: a T where two meet (bar along the lane
		# edge, stem toward the kerb); the first and last stall end at the
		# bulb or the stretch's end and need none.
		var stalls:int=floori((last_m-first_m)/STALL_M)
		if stalls<2: continue
		var spacing:float=(last_m-first_m)/float(stalls)
		for stall in range(1,stalls):
			var at:float=first_m+spacing*float(stall)
			additions.append({"identity":identity+":stall:%s:%d" % [side,stall],"kind":"block","layer":"street_details","points":_t_mark(path,at*.001,side,edge_m),"color":PAINT_COLOR,"min_ppk":2000.0})


## The point `station` km along `path` (carried on straight past its ends),
## moved `offset` km to its side.
static func _station_point(path:PackedVector2Array,station:float,offset:float) -> Vector2:
	var length:=Topology.length(path)
	var sample:=Topology.sample(path,clampf(station,0.0,length))
	var direction:=Vector2(sample.direction)
	var beyond:float=station if station<0.0 else maxf(0.0,station-length)
	return sample.point+direction*beyond+direction.orthogonal()*offset


## What a bulb-out loses at its corner (along, across in metres): the
## corner at (along, across) between its side facing the junction and its
## face toward the lanes (`inward`: along the street, away from the
## junction), outside a circle of `radius` touching both; `grow` widens it
## for the kerb edge around the bulb (the corner moved out, the circle kept).
static func _corner_cut(along:float,across:float,inward:float,radius:float,grow:float=0.0) -> Array:
	var a:float=along-inward*grow
	var c:float=across-grow
	var r:float=radius+grow
	var far:=20.0
	var points:Array=[[a-inward*far,c-far],[a+inward*r,c-far]]
	for step in range(13):
		var angle:float=PI*.5*(12-step)/12.0
		points.append([a+inward*(r-r*cos(angle)),c+r-r*sin(angle)])
	points.append([a-inward*far,c+r])
	return points


## A polygon less a corner cut (_corner_cut), as clip results (the largest
## first).
static func _round_corner(polygon:PackedVector2Array,cut:PackedVector2Array) -> Array:
	if cut.is_empty(): return [polygon]
	var pieces:Array=Geometry2D.clip_polygons(polygon,cut)
	pieces.sort_custom(func(x,y):return absf(_area(x))>absf(_area(y)))
	return pieces


static func _area(polygon:PackedVector2Array) -> float:
	var twice:=0.0
	for index in range(polygon.size()):
		var p:Vector2=polygon[index]-polygon[0]
		var q:Vector2=polygon[(index+1)%polygon.size()]-polygon[0]
		twice+=p.x*q.y-q.x*p.y
	return twice*.5


## How far back from a stretch's end at `node` its bulb-out reaches, in
## metres: to the face of the crossing street's bulbs (BULB_SHARE of its
## parking lane off its lanes), so both streets' bulbs meet at the corner. -1
## at a dead end or a bend. Per side ([side -1, side +1]) as [back m, corner
## radius m]; a side with no street crossing there (the straight side of a T)
## has none: its parking runs on past the junction.
static func _bulb_back(node:Dictionary,direction:Vector2) -> Variant:
	if node.get("arms",[]).size()<3: return -1.0
	var result:Array=[]
	for side in [-1.0,1.0]:
		var toward:Vector2=direction.orthogonal()*side
		var crossing:=INF
		for arm in node.arms:
			if Vector2(arm.direction).dot(toward)>.7:
				var inner:float=arm.get("inner",arm.half)
				crossing=minf(crossing,arm.half-(arm.half-inner)*BULB_SHARE)
		if crossing==INF: result.append([-1.0,0.0])
		else: result.append([maxf(0.0,(node.clearance-crossing)*1000.0),CORNER_M])
	return result


## One side's [back m, corner radius m] from a `_markings` bulbs entry: a
## number for both sides (negative: none) or _bulb_back's pair.
static func _side_bulb(entry:Variant,side:float) -> Array:
	if entry is Array: return entry[0 if side<0.0 else 1]
	return [float(entry),CORNER_M]


## A road feature's class: local streets are "Local", region roads carry
## theirs.
static func _road_class(f:Dictionary) -> String:
	return "Local" if f.get("local",false) else String(f.get("road_class","Arterial"))


## Segments of the streets already marked, by 50 m cell.
static func _remember(points:PackedVector2Array,marked:Dictionary) -> void:
	for index in range(1,points.size()):
		var box:=Rect2(points[index-1],Vector2.ZERO).expand(points[index])
		for y in range(floori(box.position.y/.05),floori(box.end.y/.05)+1):
			for x in range(floori(box.position.x/.05),floori(box.end.x/.05)+1):
				var cell:=Vector2i(x,y)
				if not marked.has(cell): marked[cell]=[]
				marked[cell].append([points[index-1],points[index]])


## Whether a street lies along streets already marked (within 3 m, parallel,
## over its whole length).
static func _covered(points:PackedVector2Array,marked:Dictionary) -> bool:
	var length:=Topology.length(points)
	if length<.005: return false
	var samples:int=maxi(3,ceili(length/.02))
	for index in range(samples):
		var sample:=Topology.sample(points,length*(index+.5)/samples)
		var point:Vector2=sample.point
		var found:=false
		for segment in marked.get(Vector2i((point/.05).floor()),[]):
			var a:Vector2=segment[0]
			var b:Vector2=segment[1]
			if a.distance_to(b)<.0005 or absf(Vector2(sample.direction).dot((b-a).normalized()))<.98: continue
			if point.distance_to(Geometry2D.get_closest_point_to_segment(point,a,b))<.003: found=true; break
		if not found: return false
	return true


## The stretches of [low, high] km along a main road that run through town
## (by the town's blocks, URBAN_RUN_KM at a time), as Vector2(from, to).
const URBAN_RUN_KM:=.05
static func _town_runs(points:PackedVector2Array,low:float,high:float,urban_grid:Dictionary) -> Array:
	var runs:Array=[]
	var pieces:int=maxi(1,ceili((high-low)/URBAN_RUN_KM))
	var run_start:=-1.0
	for piece in range(pieces+1):
		var urban:=false
		if piece<pieces:
			var middle:Vector2=Topology.sample(points,low+(high-low)*(piece+.5)/pieces).point
			for rect in urban_grid.get(Vector2i((middle/.5).floor()),[]):
				if rect.has_point(middle): urban=true; break
		var at:float=low+(high-low)*piece/pieces
		if urban and run_start<0.0: run_start=at
		elif not urban and run_start>=0.0:
			runs.append(Vector2(run_start,at))
			run_start=-1.0
	return runs


## A parallel-parking T at `station` km, where two stalls meet: a 2.4 m line
## along the travel lane's edge (the stalls run along the road) and a short
## 0.6 m tick toward the kerb between them. Its first point is the line's
## middle, from which the whole shape can be fanned.
static func _t_mark(path:PackedVector2Array,station:float,side:float,edge_m:float) -> PackedVector2Array:
	var bar:=1.2
	var stem:=.6
	var paint:=PAINT_M
	var corners:=[[0.0,0.0],[bar,0.0],[bar,paint],[paint*.5,paint],[paint*.5,paint+stem],[-paint*.5,paint+stem],[-paint*.5,paint],[-bar,paint],[-bar,0.0]]
	var result:=PackedVector2Array()
	for corner in corners:
		result.append(_station_point(path,station+float(corner[0])*.001,side*(edge_m+float(corner[1]))*.001))
	return result


static func prepare(source:Dictionary) -> void:
	var roads:Array=[]
	var nodes:Dictionary={}
	var additions:Array=[]
	var label_grid:Dictionary={}
	for f in source.features:
		if f.layer!="roads" or f.kind!="line" or f.get("highway",false) or f.get("separated",false): continue
		roads.append(f)
		var half:float=Section.carriageway(_road_class(f),f.get("lanes",1))*.0005
		# Between the bulb-outs: a crosswalk spans the travel lanes only.
		var inner:float=Section.travelway(_road_class(f),f.get("lanes",1))*.0005 if Section.parking(_road_class(f),f.get("lanes",1))>0.0 else half
		var kerb:Color=MapStyle.kerb_color(f.get("style",MapStyle.RoadStyle.LOCAL if f.get("local",false) else MapStyle.RoadStyle.ARTERIAL))
		# Managed collector paths can contain through-junction vertices rather
		# than separate links. Register their arms alongside endpoint arms.
		for index in range(1,f.points.size()-1):
			var point:Vector2=f.points[index]
			if separated_at(f,point): continue
			var key:=node_key(point)
			if not nodes.has(key): nodes[key]={"point":point,"arms":[],"urban":false,"half":half}
			var node:Dictionary=nodes[key]
			node.urban=node.urban or f.get("urban",false) or f.get("local",false)
			node.half=maxf(node.half,half)
			for direction in [(f.points[index-1]-point).normalized(),(f.points[index+1]-point).normalized()]:
				if not node.arms.any(func(arm):return arm.direction.dot(direction)>.995): node.arms.append({"direction":direction,"half":half,"inner":inner,"kerb":kerb})
		for junction in f.get("junctions",[]):
			var station:float=junction.station_km
			var sample:=Topology.sample(f.points,station)
			if separated_at(f,sample.point): continue
			var key:=node_key(sample.point)
			if not nodes.has(key): nodes[key]={"point":sample.point,"arms":[],"urban":false,"half":half}
			nodes[key].urban=nodes[key].urban or f.get("urban",false) or f.get("local",false)
			nodes[key].half=maxf(nodes[key].half,half)
			for direction in [sample.direction,-Topology.sample(f.points,maxf(0,station-.00001)).direction]:
				if not nodes[key].arms.any(func(arm):return arm.direction.dot(direction)>.995): nodes[key].arms.append({"direction":direction,"half":half,"inner":inner,"kerb":kerb})
		for index in [0,f.points.size()-1]:
			var point:Vector2=f.points[index]
			if separated_at(f,point): continue
			var direction:Vector2=(f.points[1]-point).normalized() if index==0 else (f.points[index-1]-point).normalized()
			var key:=node_key(point)
			if not nodes.has(key): nodes[key]={"point":point,"arms":[],"urban":false,"half":half}
			var node:Dictionary=nodes[key]
			if not node.arms.any(func(arm):return arm.direction.dot(direction)>.995): node.arms.append({"direction":direction,"half":half,"inner":inner,"kerb":kerb})
			node.urban=node.urban or f.get("local",false) or f.get("urban",false)
			node.half=maxf(node.half,half)
		if f.get("urban",false) or f.get("local",false):
			additions.append({"identity":f.identity+":walk","kind":"line","layer":"sidewalks","points":f.points,"meters":half*2000.0+4.0,"slot":-8,"min_ppk":500.0})
		var name:String=f.get("street_name","")
		if name.is_empty(): continue
		for segment in range(1,f.points.size()):
			var a:Vector2=f.points[segment-1]
			var b:Vector2=f.points[segment]
			var distance:float=a.distance_to(b)
			if distance<.025: continue
			var steps:int=maxi(1,ceili(distance/.25))
			for step in range(steps):
				var point:Vector2=a.lerp(b,(step+.5)/steps)
				var cell:=Vector2i((point/.25).floor())
				if not label_grid.has(cell): label_grid[cell]=[]
				label_grid[cell].append({"point":point,"direction":(b-a).normalized(),"length":distance/steps,"name":name,"local":f.get("local",false),"identity":f.identity})
	# Urban context belongs to the junction's surroundings, including an arterial
	# arriving from open countryside. It is independent of distant link endpoints.
	var urban_grid:Dictionary={}
	for feature in source.features:
		if feature.layer!="blocks" or feature.kind!="block": continue
		var rect:=Rect2(feature.points[0],Vector2.ZERO)
		for point in feature.points: rect=rect.expand(point)
		# Filed under every cell the grown rect reaches, so a road just
		# across a cell line from its blocks still finds them.
		rect=rect.grow(.035)
		var first:=Vector2i((rect.position/.5).floor())
		var last:=Vector2i((rect.end/.5).floor())
		for y in range(first.y,last.y+1):
			for x in range(first.x,last.x+1):
				var cell:=Vector2i(x,y)
				if not urban_grid.has(cell): urban_grid[cell]=[]
				urban_grid[cell].append(rect)
	var interchange_points:Dictionary={}
	for point in source.get("interchanges",{}).values(): interchange_points[node_key(point)]=true
	for node in nodes.values():
		for rect in urban_grid.get(Vector2i((node.point/.5).floor()),[]):
			if rect.has_point(node.point): node.urban=true; break
		node["clearance"]=node.half+.006
		if interchange_points.has(node_key(node.point)): node.urban=false
		if node.arms.size()<3: continue
		for a in node.arms:
			for b in node.arms:
				var dot:float=a.direction.dot(b.direction)
				if dot<-.95 or dot>.95: continue
				node.clearance=maxf(node.clearance,minf(.055,maxf(a.half,b.half)/maxf(.2,absf(a.direction.cross(b.direction)))+.004))
	# Markings run between junctions: each stretch from one junction's
	# crosswalk to the next. Town streets are marked end to end; a main road
	# only where it runs through town.
	# Main roads first; a street lying on one already marked (two districts'
	# streets on the same line) is not marked again.
	roads.sort_custom(func(a,b):return not (a.get("local",false) or a.get("urban",false)) and (b.get("local",false) or b.get("urban",false)))
	var marked:Dictionary={}
	var corners:Array=[]
	for f in roads:
		var town_street:bool=f.get("urban",false) or f.get("local",false)
		var points:PackedVector2Array=f.points
		if _covered(points,marked): continue
		_remember(points,marked)
		var length:=Topology.length(points)
		var start:Dictionary=nodes.get(node_key(points[0]),{})
		var end:Dictionary=nodes.get(node_key(points[-1]),{})
		var low:float=start.clearance if start.get("arms",[]).size()>=3 else 0.0
		var high:float=length-(end.clearance if end.get("arms",[]).size()>=3 else 0.0)
		var along:=func(at:float)->Vector2: return Vector2(Topology.sample(points,clampf(at,0.0,length)).direction)
		var low_back:Variant=_bulb_back(start,along.call(0.0))
		var high_back:Variant=_bulb_back(end,along.call(length))
		if high<=low: continue
		var gaps:Array=[]
		var gap_nodes:Dictionary={}
		var station:=0.0
		for index in range(1,points.size()-1):
			station+=points[index-1].distance_to(points[index])
			var node:Dictionary=nodes.get(node_key(points[index]),{})
			if node.get("arms",[]).size()>=3:
				gaps.append(Vector2(station-node.clearance,station+node.clearance))
				gap_nodes[gaps[-1]]=_bulb_back(node,along.call(station))
		for junction in f.get("junctions",[]):
			var node:Dictionary=nodes.get(node_key(Topology.sample(points,junction.station_km).point),{})
			if node.get("arms",[]).size()>=3:
				gaps.append(Vector2(junction.station_km-node.clearance,junction.station_km+node.clearance))
				gap_nodes[gaps[-1]]=_bulb_back(node,along.call(junction.station_km))
		gaps.sort_custom(func(a,b):return a.x<b.x)
		gaps.append(Vector2(high,high))
		for index in range(gaps.size()):
			var gap:Vector2=gaps[index]
			var stop:float=minf(high,gap.x)
			var high_bulb:Variant=high_back if gap.x>=high else gap_nodes.get(gap,BULB_BACK_M)
			if stop>low:
				if town_street:
					_markings(additions,f,Topology.slice(points,low,stop),f.identity+":%s" % low,[low_back,high_bulb],corners)
				else:
					for run in _town_runs(points,low,stop,urban_grid):
						var path:=Topology.slice(points,run.x,run.y)
						var identity:String=f.identity+":%s" % run.x
						_markings(additions,f,path,identity,[low_back if run.x<=low+1e-6 else -1.0,high_bulb if run.y>=stop-1e-6 else -1.0],corners)
						additions.append({"identity":identity+":walk","kind":"line","layer":"sidewalks","points":path,"meters":Section.carriageway(_road_class(f),f.get("lanes",1))+4.0,"slot":-8,"min_ppk":500.0})
			low=maxf(low,gap.y)
			low_back=gap_nodes.get(gap,BULB_BACK_M)
	for key in nodes:
		var node:Dictionary=nodes[key]
		if not node.urban or node.arms.size()<3: continue
		var circle:=PackedVector2Array()
		for i in range(24): circle.append(node.point+Vector2.from_angle(i*TAU/24.0)*(node.half+.0005))
		additions.append({"identity":"junction:%s" % key,"kind":"block","layer":"junctions","points":circle,"color":Color("aebdcd"),"min_ppk":500.0})
		var arms:Array=node.arms.duplicate()
		arms.sort_custom(func(a,b):return a.direction.angle()<b.direction.angle())
		for i in range(arms.size()):
			var a:Dictionary=arms[i]
			var b:Dictionary=arms[(i+1)%arms.size()]
			if a.direction.dot(b.direction)<-.98 and a.direction.cross(b.direction)>=0.0 and arms.size()>2:
				# The straight side of a T: the through street's kerb edge
				# runs on across the side street's mouth, over the side
				# street's own kerb edge, which ends at the junction's centre.
				var mouth:float=0.0
				for arm in arms:
					if arm!=a and arm!=b: mouth=maxf(mouth,arm.half+KERB_EDGE_M*.001)
				var across:Vector2=-a.direction.orthogonal()
				var near_kerb:Vector2=node.point+across*a.half
				var far_kerb:Vector2=node.point+across*(a.half+KERB_EDGE_M*.001)
				additions.append({"identity":"kerb:straight:%s:%d" % [key,i],"kind":"block","layer":"junctions","points":PackedVector2Array([near_kerb+a.direction*mouth,far_kerb+a.direction*mouth,far_kerb-a.direction*mouth,near_kerb-a.direction*mouth]),"color":a.get("kerb",MapStyle.kerb_color(MapStyle.RoadStyle.LOCAL)),"lift":0.13,"min_ppk":1000.0})
				continue
			if a.direction.dot(b.direction)<-.98 or a.direction.dot(b.direction)>.94 or a.direction.cross(b.direction)<=0: continue
			var intersection=Geometry2D.line_intersects_line(node.point+a.direction.orthogonal()*a.half,a.direction,node.point-b.direction.orthogonal()*b.half,b.direction)
			if intersection==null: continue
			var corner:Vector2=intersection
			if corner.distance_to(node.point)>.055: continue
			var radius:float=minf(.004,minf(a.half,b.half)*.75)
			var patch:=PackedVector2Array([corner])
			for step in range(9):
				var t:float=step/8.0
				patch.append(corner+a.direction*radius*(1-t)*(1-t)+b.direction*radius*t*t)
			additions.append({"identity":"curb:%s:%d" % [key,i],"kind":"block","layer":"junctions","points":patch,"color":Color("aebdcd"),"min_ppk":500.0})
		for arm_id in range(node.arms.size()):
			var arm:Dictionary=node.arms[arm_id]
			var direction:Vector2=arm.direction
			var normal:=direction.orthogonal()
			var center:Vector2=node.point+direction*(node.clearance-.003)
			var stop:Vector2=center+direction*.0035
			var walk_half:float=arm.get("inner",arm.half)
			additions.append({"identity":"stop:%s:%d"%[key,arm_id],"kind":"line","layer":"street_details","points":PackedVector2Array([stop,stop+normal*walk_half*.90]),"meters":.35,"slot":-7,"min_ppk":2000.0})
			# Kerb to bulb: on a side no street crosses (no bulb) the
			# crosswalk runs over the parking lane to the kerb.
			var reach:Array=[]
			for side in [-1.0,1.0]:
				var crossed:bool=node.arms.any(func(other):return Vector2(other.direction).dot(normal*side)>.7)
				reach.append(walk_half if crossed else float(arm.half))
			var stripes:int=floori((reach[0]+reach[1])/.0009)
			var first:float=-reach[0]+((reach[0]+reach[1])-stripes*.0009)*.5
			for stripe in range(stripes):
				var p:Vector2=center+normal*(first+(stripe+.5)*.0009)
				var polygon:=PackedVector2Array([p-direction*.0015-normal*.000225,p+direction*.0015-normal*.000225,p+direction*.0015+normal*.000225,p-direction*.0015+normal*.000225])
				additions.append({"identity":"crosswalk:%s:%d:%d" % [key,arm_id,stripe],"kind":"block","layer":"street_details","points":polygon,"color":Color("f5f5f2"),"min_ppk":2000.0})
	# Over the junction patches: the bulbs' kerb rings, then the bulbs.
	var kerbs:Array=additions.filter(func(feature):return ":kerb:" in String(feature.identity))
	var bulbs:Array=additions.filter(func(feature):return ":bulb:" in String(feature.identity))
	additions=additions.filter(func(feature):return not (":kerb:" in String(feature.identity) or ":bulb:" in String(feature.identity)))
	additions.append_array(kerbs)
	additions.append_array(bulbs)
	source.features.append_array(additions)
	source["label_grid"]=label_grid
