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
## On the side approaching a junction parking stops NO_PARKING_M short of the
## stretch's end (each stretch starts AFTER_CROSSWALK_M past its crosswalk),
## the kerb painted red from the crosswalk to it; on the other side, and on
## the straight side of a T, it runs to the stretch's end. Either way the last
## stall ends in a white L. Across the mouth of a T the kerb is red from
## crosswalk to crosswalk.
const STALL_M:=6.5
const NO_PARKING_M:=5.0
const AFTER_CROSSWALK_M:=1.5
## A crosswalk is this wide, and stands this far off the crossing street's
## kerb, in metres.
const CROSSWALK_M:=3.0
const CROSSWALK_GAP_M:=0.3
## A corner's kerb curves round on this radius (less on narrow streets).
const CORNER_RADIUS_M:=4.0
const PAINT_M:=.12
const PAINT_COLOR:=Color(.96,.96,.94)
const NO_PARKING_COLOR:=Color(.82,.32,.29)
const MapStyle:=preload("res://scripts/ui/map_style.gd")

## A street stretch's markings: a centre line on collectors and arterials
## (none on local streets), lane lines between lanes going the same way, and
## parking stalls marked with a T where two meet. `backs` [start, end]: what
## each end meets, as `_kerb_backs` gives it (one number for both sides or a
## pair per side). Each stall is also added to `bays`: its middle and the way a
## car in it faces, as (x, y, direction x, direction y).
static func _markings(additions:Array,f:Dictionary,path:PackedVector2Array,identity:String,backs:Array=[-1.0,-1.0],parking:bool=true,bays:Array=[]) -> void:
	var local:bool=f.get("local",false) or f.get("road_class","")=="Local"
	var lanes:int=f.get("lanes",1)
	var tram_middle:bool=f.has("section") and not Section.moving(f.section).is_empty() and Section.moving(f.section)[0][0]==Section.TRAM
	if not local and not tram_middle:
		additions.append({"identity":identity+":center","kind":"line","layer":"street_details","points":path,"meters":PAINT_M,"slot":-6,"min_ppk":2000.0})
	var length_m:float=Topology.length(path)*1000.0
	var edited:bool=f.has("section")
	var edge_m:float=Section.travelway(_street(f),lanes)*.5
	var parking_m:float=Section.parking(_street(f),lanes) if parking else 0.0
	if edited:
		_strips(additions,f.section,path,identity)
	for side in [-1.0,1.0]:
		# The red no-parking paint goes on the kerb: the street's, or a
		# separator's where one runs outside the parking (its whole top);
		# where a painted bike lane does, on the road at the parking's outer
		# edge.
		var red_inside:bool=false
		var separator_m:float=0.0
		if edited:
			# This side of the section (offset_path's -1 is its right side).
			var own:int=Section.SIDE_RIGHT if side<0.0 else Section.SIDE_LEFT
			var strips:Array=Section.layout(f.section,1,own)
			for index in range(strips.size()-1):
				if strips[index][0]==Section.PARKING:
					red_inside=strips[index+1][0]!=Section.KERB
					if strips[index+1][0]==Section.SEPARATOR:
						separator_m=float(strips[index+1][2])-float(strips[index+1][1])
			var travel:Array=Section.layout(f.section,1,own).filter(func(strip:Array)->bool:return strip[0] in Section.MOVING or strip[0]==Section.MEDIAN)
			edge_m=float(travel[-1][2]) if not travel.is_empty() else edge_m
			# Stalls lie in the parking strip itself.
			for strip in Section.layout(f.section,1,own):
				if strip[0]==Section.PARKING:
					edge_m=float(strip[1])
					break
			parking_m=Section.parking(f.section,1,own) if parking else 0.0
			# Lines between the lanes, wherever the section puts them.
			var placed:Array=Section.layout(f.section,1,own).filter(func(strip:Array)->bool:return strip[0] in Section.MOVING)
			for lane in range(1,placed.size()):
				var lane_path:=offset_path(path,side*float(placed[lane][1])*.001)
				additions.append({"identity":identity+":lane:%s:%d" % [side,lane],"kind":"line","layer":"street_details","points":lane_path,"meters":PAINT_M*(2.0 if placed[lane][0]!=placed[lane-1][0] else 1.0),"slot":-7,"min_ppk":2000.0})
		for lane in range(1,lanes if not edited else 0):
			var lane_path:=offset_path(path,side*(lane*Section.lane_m(_road_class(f))+Section.median_half_m(_road_class(f)))*.001)
			additions.append({"identity":identity+":lane:%s:%d" % [side,lane],"kind":"line","layer":"street_details","points":lane_path,"meters":PAINT_M,"slot":-7,"min_ppk":2000.0})
		if parking_m<=0.0: continue
		var kerb_m:float=edge_m+parking_m
		# Where parking starts and ends along the stretch.
		var limits:Array=[0.0,length_m]
		for end in range(2):
			# Only the side approaching a junction (its stop line's side) where
			# a street crosses keeps clear of it; elsewhere parking runs up to
			# the crosswalk.
			var approach:bool=(side>0.0)==(end==0)
			if _side_back(backs[end],side)<=0.0 or not approach: continue
			# Red from the crosswalk's far edge to where parking starts.
			var walk_m:float=-AFTER_CROSSWALK_M if end==0 else length_m+AFTER_CROSSWALK_M
			# (No further than the stretch's end: past it is the next mouth.)
			var stop_m:float=minf(NO_PARKING_M,length_m) if end==0 else maxf(length_m-NO_PARKING_M,0.0)
			limits[end]=stop_m
			var red:=PackedVector2Array()
			var red_in:float=kerb_m-(Section.KERB_M if red_inside and separator_m<=0.0 else 0.0)
			var red_m:float=separator_m if separator_m>0.0 else Section.KERB_M
			# Inside, it starts where the parking does: at the crosswalk.
			var red_from:float=(0.0 if end==0 else length_m) if red_inside else walk_m
			for corner in [[red_from,red_in],[stop_m,red_in],[stop_m,red_in+red_m],[red_from,red_in+red_m]]:
				red.append(_station_point(path,corner[0]*.001,side*corner[1]*.001))
			if separator_m>0.0:
				# Painted on the separator: drawn after it, just above its top.
				additions.append({"identity":identity+":kerb:red:%s:%d" % [side,end],"kind":"block","layer":"street_details","points":red,"color":NO_PARKING_COLOR,"lift":SEPARATOR_TOP+.02,"min_ppk":700.0})
			else:
				additions.append({"identity":identity+":kerb:red:%s:%d" % [side,end],"kind":"block","layer":"junctions","points":red,"color":NO_PARKING_COLOR,"lift":0.13,"min_ppk":1000.0})
		if limits[1]-limits[0]<STALL_M: continue
		for end in range(2):
			if _side_back(backs[end],side)>=0.0:
				additions.append({"identity":identity+":stall_end:%s:%d" % [side,end],"kind":"block","layer":"street_details","points":_l_mark(path,limits[end]*.001,side,edge_m,1.0 if end==0 else -1.0),"color":PAINT_COLOR,"min_ppk":2000.0})
		# Stalls between: a T where two meet (bar along the lane edge, stem
		# toward the kerb).
		var stalls:int=floori((limits[1]-limits[0])/STALL_M)
		var spacing:float=(limits[1]-limits[0])/float(stalls)
		for stall in range(stalls):
			var at:float=(limits[0]+spacing*(stall+.5))*.001
			var middle:=_station_point(path,at,side*(edge_m+parking_m*.5)*.001)
			var facing:Vector2=-side*Vector2(Topology.sample(path,at).direction)
			bays.append(Vector4(middle.x,middle.y,facing.x,facing.y))
		if stalls<2: continue
		for stall in range(1,stalls):
			var at:float=limits[0]+spacing*float(stall)
			additions.append({"identity":identity+":stall:%s:%d" % [side,stall],"kind":"block","layer":"street_details","points":_t_mark(path,at*.001,side,edge_m),"color":PAINT_COLOR,"min_ppk":2000.0})


## Colours of an edited section's own strips, painted on the street.
## A tram's own lane is red as a bus lane is (its rails on top).
const STRIP_COLORS:={"bus":Color(.74,.30,.25),"tram":Color(.74,.30,.25),"bike":Color(.36,.62,.40),"median":Color(.62,.72,.56)}
## A protected bike lane's separator: a raised concrete kerb island, its
## top this light, its edges the kerb's grey; it runs as far as its lane.
const SEPARATOR_COLOR:=Color(.88,.87,.84)
const SEPARATOR_EDGE_COLOR:=Color(.62,.63,.64)
const SEPARATOR_EDGE_M:=.12
## How high its top stands over the 3D view's street surface (at .11): a kerb's
## 13 cm. Its sides go down to the road in this grey.
const SEPARATOR_TOP:=.24
const SEPARATOR_BASE:=.11
const SEPARATOR_SIDE_COLOR:=Color(.55,.56,.57)
const RAIL_COLOR:=Color(.36,.37,.39)
## Rails stand just above their lane's paint (drawn at the default 0.15),
## below painted lines and symbols.
const RAIL_LIFT:=0.155
## The narrower side's walk, painted over the paving its wider side needs.
const FILL_COLOR:=Color(.80,.79,.75)
const RAIL_GAUGE_M:=1.435
## The thin lines along each side of a painted bike lane.
const BIKE_LINE_M:=.15


## An edited section's bus lanes, tram tracks, bike lanes, separators and
## planted medians as coloured strips along `path`, each side its own (one
## quad a stretch, so each stays convex), with a tram track's rails. The
## street is paved as wide as its wider side: the narrower side's kerb, verge
## and walk are painted over the paving beyond it.
static func _strips(additions:Array,section:String,path:PackedVector2Array,identity:String) -> void:
	var envelope:float=Section.carriageway(section)*.5
	for side in [-1.0,1.0]:
		var own:int=Section.SIDE_RIGHT if side<0.0 else Section.SIDE_LEFT
		var half:float=Section.half_carriageway(section,1,own)
		if envelope-half>.05:
			var near:=offset_path(path,side*half*.001)
			var far:=offset_path(path,side*envelope*.001)
			for i in range(1,path.size()):
				additions.append({"identity":"%s:strip:fill:%s:%d"%[identity,side,i],"kind":"block","layer":"street_details","points":PackedVector2Array([near[i-1],near[i],far[i],far[i-1]]),"color":FILL_COLOR,"min_ppk":300.0})
		_side_strips(additions,section,path,identity,side,own)


static func _side_strips(additions:Array,section:String,path:PackedVector2Array,identity:String,side:float,own:int) -> void:
	var mirrored:bool=Section.mirrored(section)
	for placed in Section.layout(section,1,own):
		var kind:String=placed[0]
		if kind==Section.SEPARATOR:
			_separator(additions,path,"%s:separator:%s"%[identity,side],side,float(placed[1]),float(placed[2]))
			continue
		if not STRIP_COLORS.has(kind): continue
		if kind==Section.MEDIAN and float(placed[2])<1.0: continue # a painted line, not a planted median
		# A mirrored median at the centre line is drawn whole, across it,
		# once; one further out (between lanes) on each side.
		var centred:bool=kind==Section.MEDIAN and mirrored and float(placed[1])<=0.0
		if centred and side<0.0: continue
		var inner:float=(-float(placed[2]) if centred else side*float(placed[1]))*.001
		var outer:float=side*float(placed[2])*.001
		var near:=offset_path(path,inner)
		var far:=offset_path(path,outer)
		for i in range(1,path.size()):
			additions.append({"identity":"%s:strip:%s:%s:%d"%[identity,kind,side,i],"kind":"block","layer":"street_details","points":PackedVector2Array([near[i-1],near[i],far[i],far[i-1]]),"color":STRIP_COLORS[kind],"min_ppk":700.0})
		# A painted bike lane (one not behind a separator) has a line each side.
		var layout:Array=Section.layout(section,1,own)
		var at_index:int=layout.find(placed)
		if kind==Section.BIKE and (at_index<=0 or layout[at_index-1][0]!=Section.SEPARATOR):
			# Painted over the strip (blocks, one a stretch, drawn after it).
			for edge in [float(placed[1]),float(placed[2])-BIKE_LINE_M]:
				var line_in:=offset_path(path,side*edge*.001)
				var line_out:=offset_path(path,side*(edge+BIKE_LINE_M)*.001)
				for i in range(1,path.size()):
					additions.append({"identity":"%s:bikeline:%s:%s:%d"%[identity,side,edge,i],"kind":"block","layer":"street_details","points":PackedVector2Array([line_in[i-1],line_in[i],line_out[i],line_out[i-1]]),"color":PAINT_COLOR,"lift":0.16,"min_ppk":2000.0})
		if kind==Section.TRAM:
			var middle:float=(float(placed[1])+float(placed[2]))*.5
			for rail in [-1.0,1.0]:
				var at:float=side*(middle+rail*RAIL_GAUGE_M*.5)
				var a:=offset_path(path,(at-.09)*.001)
				var b:=offset_path(path,(at+.09)*.001)
				for i in range(1,path.size()):
					additions.append({"identity":"%s:rail:%s:%s:%d"%[identity,side,rail,i],"kind":"block","layer":"street_details","points":PackedVector2Array([a[i-1],a[i],b[i],b[i-1]]),"color":RAIL_COLOR,"lift":RAIL_LIFT,"min_ppk":1500.0})
	_lane_symbols(additions,section,path,identity,side,own)


## A separator from `inner` to `outer` m off `path` on `side`: a light top
## inside grey kerb edges, raised above the paint, the stretch's whole length
## as its bike lane is.
static func _separator(additions:Array,path:PackedVector2Array,identity:String,side:float,inner:float,outer:float) -> void:
	var run:=path
	var near:=offset_path(run,side*inner*.001)
	var far:=offset_path(run,side*outer*.001)
	var near_top:=offset_path(run,side*(inner+SEPARATOR_EDGE_M)*.001)
	var far_top:=offset_path(run,side*(outer-SEPARATOR_EDGE_M)*.001)
	for i in range(1,run.size()):
		additions.append({"identity":"%s:%d"%[identity,i],"kind":"block","layer":"street_details","points":PackedVector2Array([near[i-1],near[i],far[i],far[i-1]]),"color":SEPARATOR_EDGE_COLOR,"lift":SEPARATOR_TOP,"walls":SEPARATOR_BASE,"wall_color":SEPARATOR_SIDE_COLOR,"min_ppk":700.0})
		additions.append({"identity":"%s:top:%d"%[identity,i],"kind":"block","layer":"street_details","points":PackedVector2Array([near_top[i-1],near_top[i],far_top[i],far_top[i-1]]),"color":SEPARATOR_COLOR,"lift":SEPARATOR_TOP+.01,"min_ppk":1500.0})


## Painted symbols along a stretch's bus and bike lanes on one side, read by
## those coming along them: "BUS", "TAXI" and an arrow in a bus lane (and a
## tram lane beside car lanes: buses share it), a bicycle and an arrow in a
## bike lane, every SYMBOL_EVERY_M.
static func _lane_symbols(additions:Array,section:String,path:PackedVector2Array,identity:String,side:float,own:int) -> void:
	var length_m:float=Topology.length(path)*1000.0
	# Traffic keeps right: the right side (-1) runs along the path.
	var ahead:float=1.0 if side<0.0 else -1.0
	var shared:bool=not Section.transit_only(section)
	for placed in Section.layout(section,1,own):
		var kind:String=placed[0]
		if kind==Section.TRAM and shared: kind=Section.BUS
		if kind!=Section.BUS and kind!=Section.BIKE: continue
		var pieces:Array=_bus_symbol() if kind==Section.BUS else _bike_symbol()
		var reach:float=BUS_SYMBOL_M if kind==Section.BUS else BIKE_SYMBOL_M
		var middle:float=(float(placed[1])+float(placed[2]))*.5
		var count:int=0
		var along:float=SYMBOL_MARGIN_M
		while along+reach<=length_m-SYMBOL_MARGIN_M:
			var station:float=along if ahead>0.0 else length_m-along
			var sample:=Topology.sample(path,clampf(station*.001,0.0,Topology.length(path)))
			var forward:Vector2=Vector2(sample.direction)*ahead
			var origin:Vector2=_station_point(path,station*.001,side*middle*.001)
			_paint(additions,"%s:symbol:%s:%s:%d"%[identity,kind,side,count],pieces,origin,forward)
			count+=1
			along+=SYMBOL_EVERY_M


## The point `station` km along `path` (carried on straight past its ends),
## moved `offset` km to its side.
static func _station_point(path:PackedVector2Array,station:float,offset:float) -> Vector2:
	var length:=Topology.length(path)
	var sample:=Topology.sample(path,clampf(station,0.0,length))
	var direction:=Vector2(sample.direction)
	var beyond:float=station if station<0.0 else maxf(0.0,station-length)
	return sample.point+direction*beyond+direction.orthogonal()*offset


## What a stretch's end at `node` meets on each side ([side -1, side +1]):
## 1 a street crossing there, 0 none (the straight side of a T: parking
## stops at the crosswalk, the mouth's kerb painted red), or -1 for both at a
## dead end or a bend.
static func _kerb_backs(node:Dictionary,direction:Vector2) -> Variant:
	if node.get("arms",[]).size()<3: return -1.0
	var result:Array=[]
	for side in [-1.0,1.0]:
		var toward:Vector2=direction.orthogonal()*side
		result.append(1.0 if node.arms.any(func(arm):return Vector2(arm.direction).dot(toward)>.7) else 0.0)
	return result


## How far along arm `a` from the junction arm `b`'s mouth reaches: the
## furthest point where b's kerbs cross a's (b's half width over the sine
## of their angle, and a's own half width times its cotangent), in km.
## The paving where a junction's streets cross: each arm's kerb to kerb, out
## to where its kerbs meet the other streets' kerbs (no further: a wide road
## ending at a narrow street does not spill across it).
static func _junction_patch(node:Dictionary) -> PackedVector2Array:
	var points:=PackedVector2Array([node.point])
	for a in node.arms:
		var reach:=0.0
		for b in node.arms:
			if absf(Vector2(a.direction).dot(b.direction))>.95: continue
			reach=maxf(reach,_mouth(a,b))
		if reach<=0.0: reach=float(a.half)
		reach=minf(reach,.055)+.0005
		var side:Vector2=Vector2(a.direction).orthogonal()
		for u in [-1.0,1.0]:
			points.append(node.point+Vector2(a.direction)*reach+side*float(a.half)*u)
	return Geometry2D.convex_hull(points)


static func _mouth(a:Dictionary,b:Dictionary) -> float:
	var a_side:Vector2=Vector2(a.direction).orthogonal()
	var b_side:Vector2=Vector2(b.direction).orthogonal()
	var slant:float=Vector2(a.direction).dot(b_side)
	if absf(slant)<.2: return 0.0
	var reach:=0.0
	for u in [-float(a.half),float(a.half)]:
		for e in [-float(b.half),float(b.half)]:
			var t:float=(e-u*a_side.dot(b_side))/slant
			# Only where b's kerb is (b's own side of the junction).
			if (Vector2(a.direction)*t+a_side*u).dot(b.direction)>=-.0005: reach=maxf(reach,t)
	return reach


## A corner's kerb between arms `a` and `b` of a junction at `point`, curved
## round on `radius` (km): {road: the road between the straight kerbs and the
## curve (a little over the carriageways too, so no seam shows), kerb: the
## middle of the kerb along the curve, a line (map points are too coarse
## for a polygon as thin as a kerb), center and radius: the curve's}, or {}
## where they do not meet near the junction.
static func corner_curve(point:Vector2,a:Dictionary,b:Dictionary,radius:float) -> Dictionary:
	var side_a:Vector2=a.direction.orthogonal()*(1.0 if a.direction.orthogonal().dot(b.direction)>0.0 else -1.0)
	var side_b:Vector2=b.direction.orthogonal()*(1.0 if b.direction.orthogonal().dot(a.direction)>0.0 else -1.0)
	var corner=Geometry2D.line_intersects_line(point+side_a*a.half,a.direction,point+side_b*b.half,b.direction)
	var center=Geometry2D.line_intersects_line(point+side_a*(a.half+radius),a.direction,point+side_b*(b.half+radius),b.direction)
	if corner==null or center==null or Vector2(corner).distance_to(point)>.055: return {}
	var from:float=(-side_a).angle()
	var turn:float=wrapf((-side_b).angle()-from,-PI,PI)
	var kerb_km:float=Section.KERB_M*.001
	var steps:int=maxi(4,ceili(absf(turn)/deg_to_rad(10.0)))
	var curve:=PackedVector2Array()
	var kerb:=PackedVector2Array()
	for step in range(steps+1):
		var at:=Vector2.from_angle(from+turn*step/steps)
		# The road reaches under the kerb's middle, so no seam opens
		# between them.
		curve.append(center+at*(radius-kerb_km*.5))
		kerb.append(center+at*(radius-kerb_km*.5))
	var over:=.0005
	var road:=PackedVector2Array([curve[0]-side_a*over])
	road.append_array(curve)
	road.append(curve[-1]-side_b*over)
	road.append(Vector2(corner)-(side_a+side_b)*over)
	return {"road":road,"kerb":kerb,"center":center,"radius":radius}


## Whether all of `polygon` lies on the road: between the kerbs of the arm
## through `point` across `normal` (`half` each side), or in one of the
## corner curves (corner_curve) clear of its kerb. Tested along its edges.
static func _on_road(polygon:PackedVector2Array,point:Vector2,normal:Vector2,half:float,curves:Array) -> bool:
	for i in range(polygon.size()):
		for step in range(4):
			var at:Vector2=polygon[i].lerp(polygon[(i+1)%polygon.size()],step/4.0)
			if absf((at-point).dot(normal))<=half: continue
			if not curves.any(func(curve:Dictionary)->bool:return Geometry2D.is_point_in_polygon(at,curve.road) and at.distance_to(curve.center)>=float(curve.radius)): return false
	return true


## How far out from its centre line a street's kerb stands, in km.
static func _kerb_line(arm:Dictionary) -> float:
	return arm.half


## Where the stretch along `direction` (either way) from `node` starts, in km
## from the node: just past its crosswalk.
## Whether the crosswalk across `arm` at junction `key` is left out: another
## junction just along it (a district's street meeting its neighbour's next
## to one of that street's junctions) is too close for crosswalks between
## them, each landing in the other's mouth. The two are crossed as one, at
## their outer crosswalks.
static func _crowded(nodes:Dictionary,junction_grid:Dictionary,key:Vector2i,arm:Dictionary) -> bool:
	var node:Dictionary=nodes[key]
	var neighbour:Variant=_neighbour_along(nodes,junction_grid,key,arm.direction)
	if neighbour==null: return false
	var other:Dictionary=neighbour[0]
	return float(neighbour[2])<=float(arm.get("crosswalk",node.clearance))+float(neighbour[1].get("crosswalk",other.clearance))+(CROSSWALK_M+5.0)*.001


## The nearest junction with crosswalks along `direction` from junction
## `key`, within about 50 m, with an arm back toward it: [node, that arm,
## distance], or null.
static func _neighbour_along(nodes:Dictionary,junction_grid:Dictionary,key:Vector2i,direction:Vector2) -> Variant:
	var node:Dictionary=nodes[key]
	var center:=Vector2i((node.point/.05).floor())
	var best:Variant=null
	for y in range(center.y-1,center.y+2):
		for x in range(center.x-1,center.x+2):
			for other_key in junction_grid.get(Vector2i(x,y),[]):
				if other_key==key: continue
				var other:Dictionary=nodes[other_key]
				var offset:Vector2=other.point-node.point
				var distance:=offset.length()
				if distance<.0005 or offset.dot(direction)<distance*.999: continue
				if best!=null and distance>=float(best[2]): continue
				for candidate in other.arms:
					if Vector2(candidate.direction).dot(direction)<-.995: best=[other,candidate,distance]
	return best


static func _band_crosswalk(additions:Array,key:Vector2i,arm_id:int,arm:Dictionary,center:Vector2,node:Dictionary) -> void:
	# A crosswalk along the through road's kerb, across a mouth meeting it at
	# a slant: its bars run with the arm's traffic, their ends and the
	# crossing's edges parallel to the road. Two mouths side by side (two
	# streets meeting the road at one point) share it, split where they
	# meet: each keeps the bars nearer its own direction.
	var direction:Vector2=arm.direction
	var normal:=direction.orthogonal()
	var across:Vector2=arm.band.across
	var along:Vector2=arm.band.along
	var slant:float=across.dot(direction)
	var reach:float=CROSSWALK_M*.0005/slant
	var bar:float=.000225/maxf(.2,absf(along.dot(normal)))
	var stripes:int=floori(arm.half*2.0/.0009)
	for stripe in range(stripes):
		var offset:float=(stripe+.5)*.0009-arm.half+(arm.half*2.0-stripes*.0009)*.5
		# On the crossing's centre line, `offset` across the arm.
		var p:Vector2=center+normal*offset-direction*(normal.dot(across)*offset/slant)
		var ends:Array=[(p-direction*reach-node.point).normalized(),(p+direction*reach-node.point).normalized()]
		if node.arms.any(func(other):return other!=arm and other.has("band") and ends.any(func(out):return Vector2(out).dot(other.direction)>Vector2(out).dot(direction))): continue
		var polygon:=PackedVector2Array([p-direction*reach-along*bar,p+direction*reach-along*bar,p+direction*reach+along*bar,p-direction*reach+along*bar])
		additions.append({"identity":"crosswalk:%s:%d:%d" % [key,arm_id,stripe],"kind":"block","layer":"street_details","points":polygon,"color":Color("f5f5f2"),"min_ppk":2000.0})


static func _clearance(node:Dictionary,direction:Vector2) -> float:
	var best:=-1.0
	for arm in node.get("arms",[]):
		if absf(Vector2(arm.direction).dot(direction))>.995: best=maxf(best,arm.get("clearance",-1.0))
	return best if best>0.0 else node.get("clearance",0.0)


## One side's value from a `_markings` backs entry: one number for both
## sides or `_kerb_backs`' pair.
static func _side_back(entry:Variant,side:float) -> float:
	if entry is Array: return float(entry[0 if side<0.0 else 1])
	return float(entry)


## A road feature's class: local streets are "Local", region roads carry
## theirs.
static func _road_class(f:Dictionary) -> String:
	return "Local" if f.get("local",false) else String(f.get("road_class","Arterial"))


## What the section helpers measure a feature by: its edited section
## (StreetCrossSection) where it has one, else its class (with its lanes).
static func _street(f:Dictionary) -> String:
	return String(f.get("section",_road_class(f)))


## Segments of the streets already marked, by 50 m cell.
static func _remember(points:PackedVector2Array,marked:Dictionary) -> void:
	for index in range(1,points.size()):
		var box:=Rect2(points[index-1],Vector2.ZERO).expand(points[index])
		for y in range(floori(box.position.y/.05),floori(box.end.y/.05)+1):
			for x in range(floori(box.position.x/.05),floori(box.end.x/.05)+1):
				var cell:=Vector2i(x,y)
				if not marked.has(cell): marked[cell]=[]
				marked[cell].append([points[index-1],points[index]])


## The stretches of a street (km along it, as Vector2(from, to)) not lying
## along streets already marked (within 3 m and parallel); none if it is
## covered over its whole length.
const COVER_STEP_KM:=.004
static func _free_runs(points:PackedVector2Array,marked:Dictionary) -> Array:
	var length:=Topology.length(points)
	if length<.005: return [Vector2(0.0,length)]
	var samples:int=maxi(3,ceili(length/COVER_STEP_KM))
	var runs:Array=[]
	var run_start:=-1.0
	for index in range(samples+1):
		var free:=false
		if index<samples:
			var sample:=Topology.sample(points,length*(index+.5)/samples)
			var point:Vector2=sample.point
			free=true
			for segment in marked.get(Vector2i((point/.05).floor()),[]):
				var a:Vector2=segment[0]
				var b:Vector2=segment[1]
				if a.distance_to(b)<.0005 or absf(Vector2(sample.direction).dot((b-a).normalized()))<.98: continue
				if point.distance_to(Geometry2D.get_closest_point_to_segment(point,a,b))<.003: free=false; break
		var at:float=length*float(index)/samples
		if free and run_start<0.0: run_start=at
		elif not free and run_start>=0.0:
			runs.append(Vector2(run_start,at))
			run_start=-1.0
	var result:Array=[]
	for run in runs:
		if run.y-run.x>=.006: result.append(run)
	return result


## The parts of `runs` between low and high.
static func _clip_runs(runs:Array,low:float,high:float) -> Array:
	var result:Array=[]
	for run in runs:
		var a:float=maxf(low,run.x)
		var b:float=minf(high,run.y)
		if b-a>.001: result.append(Vector2(a,b))
	return result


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


## The L ending the last stall before a junction: a stem from the lane edge
## toward the kerb at `station` km, its bar along the lane edge into the stall
## (`inward`: +1 along the path, -1 against it).
static func _l_mark(path:PackedVector2Array,station:float,side:float,edge_m:float,inward:float) -> PackedVector2Array:
	var bar:=1.2
	var stem:=.6
	var paint:=PAINT_M
	var corners:=[[-paint*.5,0.0],[bar,0.0],[bar,paint],[paint*.5,paint],[paint*.5,paint+stem],[-paint*.5,paint+stem]]
	var result:=PackedVector2Array()
	for corner in corners:
		result.append(_station_point(path,station+inward*float(corner[0])*.001,side*(edge_m+float(corner[1]))*.001))
	return result


static func prepare(source:Dictionary) -> void:
	var roads:Array=[]
	var nodes:Dictionary={}
	var additions:Array=[]
	var bays:Array=[]
	# Where traffic reaching each junction would stop; JunctionSigns paints the
	# lines of those that have to.
	var stop_lines:Array=[]
	var label_grid:Dictionary={}
	for f in source.features:
		if f.layer!="roads" or f.kind!="line" or f.get("highway",false) or f.get("separated",false): continue
		roads.append(f)
		var half:float=Section.carriageway(_street(f),f.get("lanes",1))*.0005
		# The travel lanes alone, between the parking lanes (a stop line spans one side's).
		var inner:float=Section.travelway(_street(f),f.get("lanes",1))*.0005 if Section.parking(_street(f),f.get("lanes",1))>0.0 else half
		var style:int=f.get("style",MapStyle.RoadStyle.LOCAL if f.get("local",false) else MapStyle.RoadStyle.ARTERIAL)
		var kerb:Color=MapStyle.kerb_color(style)
		# From the kerb to the middle of its sidewalk: where crosswalks over
		# the streets it meets continue its sidewalk.
		var walk:float=Section.crossing_line(_street(f),f.get("lanes",1))
		# The lanes of an arm coming in to a node: on the path's left where
		# the arm runs along it (traffic in comes against the path).
		var road_class:String=_road_class(f)
		var street:String=_street(f)
		var lanes:int=f.get("lanes",1)
		var lanes_in:=func(along:bool)->Dictionary:return {"road_class":road_class,"section":street,"lanes":lanes,"own":Section.SIDE_LEFT if along else Section.SIDE_RIGHT}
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
				if not node.arms.any(func(arm):return arm.direction.dot(direction)>.995): node.arms.append({"direction":direction,"half":half,"inner":inner,"kerb":kerb,"style":style,"walk":walk}.merged(lanes_in.call(direction.dot(f.points[index+1]-point)>0.0)))
		for junction in f.get("junctions",[]):
			var station:float=junction.station_km
			var sample:=Topology.sample(f.points,station)
			if separated_at(f,sample.point): continue
			var key:=node_key(sample.point)
			if not nodes.has(key): nodes[key]={"point":sample.point,"arms":[],"urban":false,"half":half}
			nodes[key].urban=nodes[key].urban or f.get("urban",false) or f.get("local",false)
			nodes[key].half=maxf(nodes[key].half,half)
			for direction in [sample.direction,-Topology.sample(f.points,maxf(0,station-.00001)).direction]:
				if not nodes[key].arms.any(func(arm):return arm.direction.dot(direction)>.995): nodes[key].arms.append({"direction":direction,"half":half,"inner":inner,"kerb":kerb,"style":style,"walk":walk}.merged(lanes_in.call(direction.dot(sample.direction)>0.0)))
		for index in [0,f.points.size()-1]:
			var point:Vector2=f.points[index]
			if separated_at(f,point): continue
			var direction:Vector2=(f.points[1]-point).normalized() if index==0 else (f.points[index-1]-point).normalized()
			var key:=node_key(point)
			if not nodes.has(key): nodes[key]={"point":point,"arms":[],"urban":false,"half":half}
			var node:Dictionary=nodes[key]
			if not node.arms.any(func(arm):return arm.direction.dot(direction)>.995): node.arms.append({"direction":direction,"half":half,"inner":inner,"kerb":kerb,"style":style,"walk":walk}.merged(lanes_in.call(index==0)))
			node.urban=node.urban or f.get("local",false) or f.get("urban",false)
			node.half=maxf(node.half,half)
		if f.get("urban",false) or f.get("local",false):
			additions.append({"identity":f.identity+":walk","kind":"line","layer":"sidewalks","points":f.points,"meters":half*2000.0+Section.KERB_M*2.0,"slot":-8,"min_ppk":500.0,"end_normals":f.get("end_normals",[]),"breaks":f.get("breaks",{})})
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
		# Each arm's crosswalk stands just off the kerbs of the streets
		# crossing it: past the whole mouth where one meets it at a slant.
		# An arm meeting a through road at a slant has its crosswalk along
		# that road's kerb ("band": parallel to the road, not square across
		# the arm), its stretch starting just past it.
		for a in node.arms:
			var kerb:=0.0
			for b in node.arms:
				if absf(a.direction.dot(b.direction))>.95: continue
				# In line with the sidewalk of the street crossing it.
				kerb=maxf(kerb,_mouth(a,b)+float(b.walk)*.001/maxf(.2,absf(a.direction.cross(b.direction))))
			a["crosswalk"]=minf(.05,kerb)
			a["clearance"]=a.crosswalk+(CROSSWALK_M*.5+AFTER_CROSSWALK_M)*.001
			a.erase("band")
			var through:Variant=null
			for b in node.arms:
				if absf(a.direction.dot(b.direction))>.95 or not node.arms.any(func(c):return Vector2(c.direction).dot(b.direction)<-.95): continue
				if through==null or b.half>through.half: through=b
			if through==null or absf(a.direction.cross(through.direction))>.95: continue
			var across:Vector2=Vector2(through.direction).orthogonal()
			if across.dot(a.direction)<0.0: across=-across
			var slant:float=across.dot(a.direction)
			var depth:float=through.half+float(through.walk)*.001
			if depth/slant>.05: continue
			# A street square off the road on the same side (one junction
			# of a crossing and a slanted street): along the kerb the
			# crosswalk would run across that street's mouth.
			if node.arms.any(func(c):return c!=a and Vector2(c.direction).dot(across)>.3 and absf(Vector2(c.direction).cross(through.direction))>.95): continue
			a["square"]=[a.crosswalk,a.clearance]
			a["band"]={"across":across,"along":through.direction,"depth":depth}
			a["crosswalk"]=depth/slant
			a["clearance"]=(depth+CROSSWALK_M*.0005)/slant+a.half*absf(a.direction.orthogonal().dot(across))/slant+AFTER_CROSSWALK_M*.001
	# Junctions with crosswalks, by 50 m cell, to find a neighbour close by.
	var junction_grid:Dictionary={}
	for key in nodes:
		var node:Dictionary=nodes[key]
		if not node.urban or node.arms.size()<3: continue
		var cell:=Vector2i((node.point/.05).floor())
		if not junction_grid.has(cell): junction_grid[cell]=[]
		junction_grid[cell].append(key)
	# A slanted street meeting the road right next to another junction on it
	# has no crosswalk where, along the kerb, its crosswalk would run into
	# that junction's mouth (one square across it would stand at an odd
	# angle to the road): people cross it at the next junction.
	for key in nodes:
		var node:Dictionary=nodes[key]
		if not node.urban or node.arms.size()<3: continue
		for arm in node.arms:
			if not arm.has("band"): continue
			var along:Vector2=arm.band.along
			var slant:float=Vector2(arm.band.across).dot(arm.direction)
			for toward in [along,-along]:
				var neighbour:Variant=_neighbour_along(nodes,junction_grid,key,toward)
				if neighbour==null: continue
				# How far along the road the crosswalk reaches, and where
				# the neighbour's mouth begins.
				var reach:float=Vector2(arm.direction).dot(toward)*float(arm.crosswalk)+float(arm.half)/slant+CROSSWALK_M*.0005
				var mouth:float=float(neighbour[1].get("crosswalk",0.0))-(CROSSWALK_GAP_M+CROSSWALK_M*.5)*.001
				if reach>float(neighbour[2])-mouth:
					arm.erase("band")
					arm["crosswalk"]=arm.square[0]
					arm["clearance"]=arm.square[1]
					arm["no_crosswalk"]=true
					break
	# Markings run between junctions: each stretch from one junction's
	# crosswalk to the next. Town streets are marked end to end; a main road
	# only where it runs through town.
	# Main roads first; a street lying on one already marked (two districts'
	# streets on the same line) is not marked again.
	# In the order captured otherwise, so a patch marking some of them
	# (MapGeometry.patch_source) finds the same stretches free.
	roads=roads.filter(func(f):return not (f.get("local",false) or f.get("urban",false)))+roads.filter(func(f):return f.get("local",false) or f.get("urban",false))
	# Only the stretches no street marked before lies along: two streets on
	# one line (a district's street on a main road, or along the seam of two
	# districts) are marked once, even where they only overlap in part. That
	# goes road by road; the markings themselves are each road's own, made
	# in parallel and joined in order.
	var marked:Dictionary={}
	var free_runs:Array=[]
	for f in roads:
		free_runs.append(_free_runs(f.points,marked))
		_remember(f.points,marked)
	# A road's or junction's markings are kept (source.street_marks) by what
	# they are made of: after a street edit only the streets it changed and
	# those meeting them are marked again.
	var previous_marks:Dictionary=source.get("street_marks",{})
	# A patch marks only what it makes again (MapGeometry.patch_source).
	var only:Dictionary=source.get("only_owners",{})
	var road_parts:Array=_fan_out(roads.size(),func(index:int,part:Dictionary)->void:
		if not only.is_empty() and not only.roads.has(roads[index].identity): return
		var key:int=_road_key(roads[index],free_runs[index],nodes,urban_grid)
		var made:Variant=previous_marks.get(key)
		if made==null:
			made={"additions":[],"bays":[],"stop_lines":[]}
			_mark_road(made.additions,made.bays,roads[index],free_runs[index],nodes,urban_grid)
		_take_marks(part,key,made,roads[index].identity))
	var junction_keys:Array=[]
	for key in nodes:
		if nodes[key].urban and nodes[key].arms.size()>=3: junction_keys.append(key)
	var junction_parts:Array=_fan_out(junction_keys.size(),func(index:int,part:Dictionary)->void:
		if not only.is_empty() and not only.junctions.has("%s" % junction_keys[index]): return
		var key:int=_junction_key(junction_keys[index],nodes,junction_grid)
		var made:Variant=previous_marks.get(key)
		if made==null:
			made={"additions":[],"bays":[],"stop_lines":[]}
			_mark_junction(made.additions,made.stop_lines,junction_keys[index],nodes,junction_grid)
		_take_marks(part,key,made,"%s" % junction_keys[index]))
	# Kerb paint over the junction patches: after everything else, each kept
	# in the order made (_fan_out sets each part's kerbs apart).
	var first:Dictionary={"additions":additions,"bays":[],"stop_lines":[]}
	_kerbs_apart(first)
	var parts:Array=[first]
	parts.append_array(road_parts)
	parts.append_array(junction_parts)
	additions=[]
	for part in parts:
		additions.append_array(part.additions)
		bays.append_array(part.bays)
		stop_lines.append_array(part.stop_lines)
	for part in parts:
		additions.append_array(part.kerbs)
	var marks:Dictionary={}
	var by_owner:Dictionary={}
	for part in parts:
		marks.merge(part.get("marks",{}),true)
		for entry in part.get("owners",[]):
			by_owner[entry[0]]=entry[1]
	source["street_marks"]=marks
	source["marks_by_owner"]=by_owner
	source.features.append_array(additions)
	source["label_grid"]=label_grid
	source["parking_bays"]=bays
	source["stop_lines"]=stop_lines


## Calls work(index, part) for each index below `count` on helper threads
## (LowJobs.run),
## a run of indices to a part ({additions, bays, stop_lines}, all empty to
## begin); the parts in order, each with its kerb paint set apart
## (_kerbs_apart).
static func _fan_out(count:int,work:Callable) -> Array:
	var size:=64
	var parts:Array=[]
	for start in range(0,count,size):
		parts.append({"additions":[],"bays":[],"stop_lines":[],"marks":{},"owners":[],"from":start,"to":mini(count,start+size)})
	var run:=func(part_index:int)->void:
		var part:Dictionary=parts[part_index]
		for index in range(part.from,part.to):
			work.call(index,part)
		_kerbs_apart(part)
	preload("res://scripts/ui/low_jobs.gd").run(parts.size(),run)
	return parts


## Adds a road's or junction's markings (`made`: {additions, bays,
## stop_lines}) to a part, and keeps them by `key` for the next source and
## by `owner` (the road's identity, the junction's key) for patches. Its
## features are copies: index_source sets their bounds, and the source they
## came from may still be drawn.
static func _take_marks(part:Dictionary,key:int,made:Dictionary,owner:String) -> void:
	for feature in made.additions:
		part.additions.append(feature.duplicate())
	part.bays.append_array(made.bays)
	part.stop_lines.append_array(made.stop_lines)
	part.marks[key]=made
	part.owners.append([owner,made])


## What a road's markings are made of (_mark_road): the road, the stretches
## it marks, the junctions along it and, for a main road, the town round it.
static func _road_key(f:Dictionary,free:Array,nodes:Dictionary,urban_grid:Dictionary) -> int:
	var points:PackedVector2Array=f.points
	var parts:Array=[0,f,free]
	for point in points:
		parts.append(nodes.get(node_key(point)))
	for junction in f.get("junctions",[]):
		parts.append(nodes.get(node_key(Topology.sample(points,junction.station_km).point)))
	if not (f.get("urban",false) or f.get("local",false)):
		# Every cell under each segment's box: the town runs look in those.
		var cells:Dictionary={}
		for index in range(1,points.size()):
			var first:=Vector2i((points[index-1].min(points[index])/.5).floor())
			var last:=Vector2i((points[index-1].max(points[index])/.5).floor())
			for y in range(first.y,last.y+1):
				for x in range(first.x,last.x+1):
					cells[Vector2i(x,y)]=true
		for cell in cells:
			parts.append(urban_grid.get(cell))
	return hash(parts)


## What a junction's markings are made of (_mark_junction): its node and
## the junctions near enough to be its neighbours (_neighbour_along).
static func _junction_key(key:Vector2i,nodes:Dictionary,junction_grid:Dictionary) -> int:
	var node:Dictionary=nodes[key]
	var parts:Array=[1,key,node]
	var center:=Vector2i((node.point/.05).floor())
	for y in range(center.y-1,center.y+2):
		for x in range(center.x-1,center.x+2):
			for other_key in junction_grid.get(Vector2i(x,y),[]):
				parts.append(nodes[other_key])
	return hash(parts)


## Moves a part's kerb paint (":kerb:" features) from its additions to its
## kerbs, both kept in order.
static func _kerbs_apart(part:Dictionary) -> void:
	var others:Array=[]
	var kerbs:Array=[]
	for feature in part.additions:
		if ":kerb:" in String(feature.identity): kerbs.append(feature)
		else: others.append(feature)
	part.additions=others
	part["kerbs"]=kerbs


## A road's markings and parking bays: each stretch between its junctions
## that no street marked before it lies along (`free`, as _free_runs).
static func _mark_road(additions:Array,bays:Array,f:Dictionary,free:Array,nodes:Dictionary,urban_grid:Dictionary) -> void:
	var town_street:bool=f.get("urban",false) or f.get("local",false)
	var points:PackedVector2Array=f.points
	if free.is_empty(): return
	var length:=Topology.length(points)
	var start:Dictionary=nodes.get(node_key(points[0]),{})
	var end:Dictionary=nodes.get(node_key(points[-1]),{})
	var along:=func(at:float)->Vector2: return Vector2(Topology.sample(points,clampf(at,0.0,length)).direction)
	var low:float=_clearance(start,along.call(0.0)) if start.get("arms",[]).size()>=3 else 0.0
	var high:float=length-(_clearance(end,along.call(length)) if end.get("arms",[]).size()>=3 else 0.0)
	var low_back:Variant=_kerb_backs(start,along.call(0.0))
	var high_back:Variant=_kerb_backs(end,along.call(length))
	if high<=low: return
	var gaps:Array=[]
	var gap_nodes:Dictionary={}
	var station:=0.0
	for index in range(1,points.size()-1):
		station+=points[index-1].distance_to(points[index])
		var node:Dictionary=nodes.get(node_key(points[index]),{})
		if node.get("arms",[]).size()>=3:
			var clear:float=_clearance(node,along.call(station))
			gaps.append(Vector2(station-clear,station+clear))
			gap_nodes[gaps[-1]]=_kerb_backs(node,along.call(station))
	for junction in f.get("junctions",[]):
		var node:Dictionary=nodes.get(node_key(Topology.sample(points,junction.station_km).point),{})
		if node.get("arms",[]).size()>=3:
			var clear:float=_clearance(node,along.call(junction.station_km))
			gaps.append(Vector2(junction.station_km-clear,junction.station_km+clear))
			gap_nodes[gaps[-1]]=_kerb_backs(node,along.call(junction.station_km))
	gaps.sort_custom(func(a,b):return a.x<b.x)
	gaps.append(Vector2(high,high))
	for index in range(gaps.size()):
		var gap:Vector2=gaps[index]
		var stop:float=minf(high,gap.x)
		var high_kerb:Variant=high_back if index==gaps.size()-1 else gap_nodes.get(gap,-1.0) # (gaps are single-precision)
		if stop>low:
			for piece in _clip_runs(free,low,stop):
				var piece_low:float=piece.x
				var piece_stop:float=piece.y
				var piece_back:Variant=low_back if piece_low<=low+.0005 else -1.0
				var piece_kerb:Variant=high_kerb if piece_stop>=stop-.0005 else -1.0
				if town_street:
					_markings(additions,f,Topology.slice(points,piece_low,piece_stop),f.identity+":%s" % piece_low,[piece_back,piece_kerb],true,bays)
					continue
				# A main road is marked and has sidewalks all the way, as
				# in town, so it does not turn bare where it leaves town;
				# it has parking stalls only in town.
				var town:Array=_town_runs(points,piece_low,piece_stop,urban_grid)
				var cursor:=piece_low
				var runs:Array=[]
				for run in town:
					if run.x>cursor+.0005: runs.append([Vector2(cursor,run.x),false])
					runs.append([run,true])
					cursor=run.y
				if piece_stop>cursor+.0005: runs.append([Vector2(cursor,piece_stop),false])
				for entry in runs:
					var run:Vector2=entry[0]
					var path:=Topology.slice(points,run.x,run.y)
					var identity:String=f.identity+":%s" % run.x
					_markings(additions,f,path,identity,[piece_back if run.x<=piece_low+.0005 else -1.0,piece_kerb if run.y>=piece_stop-.0005 else -1.0],entry[1],bays)
					additions.append({"identity":identity+":walk","kind":"line","layer":"sidewalks","points":path,"meters":Section.carriageway(_street(f),f.get("lanes",1))+Section.KERB_M*2.0,"slot":-8,"min_ppk":500.0})
		low=maxf(low,gap.y)
		low_back=gap_nodes.get(gap,-1.0)


## A junction's patch, arrows, kerbs round its corners, crosswalks and stop
## lines.
static func _mark_junction(additions:Array,stop_lines:Array,key:Vector2i,nodes:Dictionary,junction_grid:Dictionary) -> void:
	var node:Dictionary=nodes[key]
	additions.append({"identity":"junction:%s" % key,"kind":"block","layer":"junctions","points":_junction_patch(node),"color":Color("aebdcd"),"min_ppk":500.0})
	var arms:Array=node.arms.duplicate()
	arms.sort_custom(func(a,b):return a.direction.angle()<b.direction.angle())
	_junction_arrows(additions,key,node,nodes,junction_grid)
	# The road round each corner's curve: crosswalks reach its kerb.
	var fillets:Array=[]
	for i in range(arms.size()):
		var a:Dictionary=arms[i]
		var b:Dictionary=arms[(i+1)%arms.size()]
		if a.direction.dot(b.direction)<-.98 and arms.size()>2:
			# The straight side of a T: the through street's kerb edge runs on
			# across the side street's mouth (over the side street's own,
			# which ends at the junction's centre), red between the
			# crosswalks.
			var across:Vector2=a.direction.orthogonal()
			if arms.any(func(arm):return Vector2(arm.direction).dot(across)>.5): across=-across
			if arms.any(func(arm):return Vector2(arm.direction).dot(across)>.5): continue
			var outer:float=maxf(float(a.get("crosswalk",node.clearance)),float(b.get("crosswalk",node.clearance)))+CROSSWALK_M*.0005
			var inner:float=minf(float(a.get("crosswalk",node.clearance)),float(b.get("crosswalk",node.clearance)))-CROSSWALK_M*.0005
			# Each way, no further than where the next junction's mouth
			# opens (a street meeting this one a few metres on).
			var reach:Array=[]
			for toward in [a.direction,-a.direction]:
				var limit:=INF
				var neighbour:Variant=_neighbour_along(nodes,junction_grid,key,toward)
				if neighbour!=null:
					limit=float(neighbour[2])-(float(neighbour[1].get("crosswalk",0.0))-(CROSSWALK_GAP_M+CROSSWALK_M*.5)*.001)
				reach.append(limit)
			var near_kerb:Vector2=node.point+across*a.half
			var far_kerb:Vector2=node.point+across*(a.half+Section.KERB_M*.001)
			var ahead:float=minf(outer,reach[0])
			var back:float=minf(outer,reach[1])
			additions.append({"identity":"kerb:straight:%s:%d" % [key,i],"kind":"block","layer":"junctions","points":PackedVector2Array([near_kerb+a.direction*ahead,far_kerb+a.direction*ahead,far_kerb-a.direction*back,near_kerb-a.direction*back]),"color":a.get("kerb",MapStyle.kerb_color(MapStyle.RoadStyle.LOCAL)),"lift":0.13,"min_ppk":1000.0})
			ahead=minf(inner,reach[0])
			back=minf(inner,reach[1])
			if ahead>0.0 and back>0.0 and float(a.half)>float(a.get("inner",a.half)):
				additions.append({"identity":"kerb:red:%s:%d" % [key,i],"kind":"block","layer":"junctions","points":PackedVector2Array([near_kerb+a.direction*ahead,far_kerb+a.direction*ahead,far_kerb-a.direction*back,near_kerb-a.direction*back]),"color":NO_PARKING_COLOR,"lift":0.14,"min_ppk":1000.0})
			continue
		if a.direction.dot(b.direction)<-.98 or a.direction.dot(b.direction)>.94 or a.direction.cross(b.direction)<=0: continue
		# Each kerb on the side facing the other arm: the corner between
		# them (not its mirror across the junction, out past the far side
		# of the road where the arms meet at a slant).
		var curve:Dictionary=corner_curve(node.point,a,b,minf(CORNER_RADIUS_M*.001,minf(a.half,b.half)*.75))
		if curve.is_empty(): continue
		fillets.append(curve)
		additions.append({"identity":"curb:%s:%d" % [key,i],"kind":"block","layer":"junctions","points":curve.road,"color":Color("aebdcd"),"min_ppk":500.0})
		var wider:Dictionary=a if a.half>=b.half else b
		additions.append({"identity":"corner:kerb:%s:%d" % [key,i],"kind":"line","layer":"junctions","points":curve.kerb,"meters":Section.KERB_M,"kerb":true,"style":wider.style,"color":wider.kerb,"lift":0.13,"min_ppk":500.0})
	for arm_id in range(node.arms.size()):
		var arm:Dictionary=node.arms[arm_id]
		var direction:Vector2=arm.direction
		var normal:=direction.orthogonal()
		if _crowded(nodes,junction_grid,key,arm): continue
		var center:Vector2=node.point+direction*arm.get("crosswalk",node.clearance-.003)
		var stop:Vector2=center+direction*.0035
		var walk_half:float=arm.get("inner",arm.half)
		if arm.has("band"):
			_band_crosswalk(additions,key,arm_id,arm,center,node)
			var across:Vector2=arm.band.across
			var slant:float=across.dot(direction)
			stop=center+direction*((CROSSWALK_M*.5+2.0)*.001/slant+walk_half*.9*absf(normal.dot(across))/slant)
			var crossing:Array=[]
			for end in [-arm.half,arm.half]:
				crossing.append(center+normal*end-direction*(normal.dot(across)*end/slant))
			stop_lines.append({"node":node.point,"point":stop,"direction":direction,"lanes":walk_half,"kerb":arm.half,"crossing":crossing})
			continue
		stop_lines.append({"node":node.point,"point":stop,"direction":direction,"lanes":walk_half,"kerb":arm.half})
		if arm.get("no_crosswalk",false): continue
		stop_lines[-1]["crossing"]=[center-normal*arm.half,center+normal*arm.half]
		# Kerb to kerb (parking stops short of it), and where it stands
		# by a corner's curve, on round to the curved kerb.
		var stripes:int=floori(arm.half*2.0/.0009)
		var first:float=.00045-arm.half+(arm.half*2.0-stripes*.0009)*.5
		var beyond:int=ceili(CORNER_RADIUS_M*.001/.0009) if not fillets.is_empty() else 0
		for stripe in range(-beyond,stripes+beyond):
			var p:Vector2=center+normal*(first+stripe*.0009)
			var polygon:=PackedVector2Array([p-direction*.0015-normal*.000225,p+direction*.0015-normal*.000225,p+direction*.0015+normal*.000225,p-direction*.0015+normal*.000225])
			if stripe>=0 and stripe<stripes:
				additions.append({"identity":"crosswalk:%s:%d:%d" % [key,arm_id,stripe],"kind":"block","layer":"street_details","points":polygon,"color":Color("f5f5f2"),"min_ppk":2000.0})
				continue
			# Only whole stripes: one past the kerb line is painted where
			# all of it lies on the road round a corner's curve.
			if _on_road(polygon,node.point,normal,arm.half,fillets):
				additions.append({"identity":"crosswalk:%s:%d:%d" % [key,arm_id,stripe],"kind":"block","layer":"street_details","points":polygon,"color":Color("f5f5f2"),"min_ppk":2000.0})


# Painted symbols, drawn in their own frame in metres: x to the right of the
# way they are read, y ahead; each piece a convex quad or triangle.

const SYMBOL_EVERY_M:=60.0
const SYMBOL_MARGIN_M:=6.0
const BUS_SYMBOL_M:=13.5
const BIKE_SYMBOL_M:=6.5
const LETTER_W:=.6
const LETTER_H:=2.5
const LETTER_GAP:=.15
const STROKE:=.12
## Lane arrows: their tip this far behind the stop line.
const ARROW_BACK_M:=2.0
const ARROW_M:=4.2


## `pieces` (symbol frame, metres) painted with their origin at `origin` (km),
## y along `forward`: one feature, its convex pieces in "pieces" (km) and
## "local_pieces" (metres from its "anchor", the symbol's middle). What
## moves the anchor (round an island: CityView3D.arrow_shift) moves all of
## it alike. Its points are all its pieces' corners, for its bounds.
## (A feature a symbol, not a piece: a bike lane's symbols were most of a
## town's map features.)
static func _paint(additions:Array,identity:String,pieces:Array,origin:Vector2,forward:Vector2,length_m:float=0.0) -> void:
	var anchor:Vector2=origin+forward*length_m*.5*.001
	# The right of `forward`, as offset_path's right side (-1).
	var right:Vector2=-forward.orthogonal()
	var corners:=PackedVector2Array()
	var placed:Array=[]
	var local:Array=[]
	for piece in pieces:
		var points:=PackedVector2Array()
		# Also in metres from the anchor: map points (km, single precision
		# far from the origin) hold only about 0.1 m, too coarse for a
		# symbol's strokes; the 3D view draws these (CityView3D).
		var metres:=PackedVector2Array()
		for at in piece:
			var offset:Vector2=right*at.x+forward*(at.y-length_m*.5)
			points.append(anchor+offset*.001)
			metres.append(offset)
		placed.append(points)
		local.append(metres)
		corners.append_array(points)
	# Over the lane's coloured strip (0.15), not level with it.
	additions.append({"identity":identity,"kind":"block","layer":"street_details","points":corners,"pieces":placed,"local_pieces":local,"color":PAINT_COLOR,"lift":0.16,"anchor":anchor,"min_ppk":2000.0})


static func _rect(x0:float,y0:float,x1:float,y1:float) -> PackedVector2Array:
	return PackedVector2Array([Vector2(x0,y0),Vector2(x1,y0),Vector2(x1,y1),Vector2(x0,y1)])


## A stroke from `a` to `b`, `width` wide.
static func _bar(a:Vector2,b:Vector2,width:float) -> PackedVector2Array:
	var across:Vector2=(b-a).normalized().orthogonal()*width*.5
	return PackedVector2Array([a-across,b-across,b+across,a+across])


## An arrowhead at `tip`, pointing along `toward`.
static func _head(tip:Vector2,toward:Vector2,length:float=1.1,width:float=.7) -> PackedVector2Array:
	var base:Vector2=tip-toward*length
	var across:Vector2=toward.orthogonal()*width*.5
	return PackedVector2Array([base-across,tip,base+across])


## A letter's strokes in a cell `x0` across, `y0` ahead, LETTER_W by
## LETTER_H. (Block capitals of the few words painted: B U S T A X I.)
static func _letter(ch:String,x0:float,y0:float) -> Array:
	var tx:float=STROKE/LETTER_W
	var ty:float=STROKE/LETTER_H
	var cell:Array=[]
	match ch:
		"B": cell=[[0,0,tx,1],[0,1-ty,.8,1],[0,.5-ty*.5,.8,.5+ty*.5],[0,0,.8,ty],[1-tx,.5+ty*.5,1,1-ty],[1-tx,ty,1,.5-ty*.5]]
		"U": cell=[[0,ty,tx,1],[1-tx,ty,1,1],[tx,0,1-tx,ty]]
		"S": cell=[[tx,1-ty,1,1],[0,.5+ty*.5,tx,1-ty],[tx,.5-ty*.5,1-tx,.5+ty*.5],[1-tx,ty,1,.5-ty*.5],[0,0,1-tx,ty]]
		"T": cell=[[0,1-ty,1,1],[.5-tx*.5,0,.5+tx*.5,1-ty]]
		"A": cell=[[0,0,tx,1-ty],[1-tx,0,1,1-ty],[tx,1-ty,1-tx,1],[tx,.45,1-tx,.45+ty]]
		"I": cell=[[.5-tx*.5,0,.5+tx*.5,1]]
	var result:Array=[]
	for r in cell:
		result.append(_rect(x0+float(r[0])*LETTER_W,y0+float(r[1])*LETTER_H,x0+float(r[2])*LETTER_W,y0+float(r[3])*LETTER_H))
	if ch=="X":
		var a:=Vector2(x0,y0)
		var w:=Vector2(LETTER_W,0.0)
		var h:=Vector2(0.0,LETTER_H)
		var t:=Vector2(STROKE,0.0)
		result.append(PackedVector2Array([a,a+t,a+w+h,a+w+h-t]))
		result.append(PackedVector2Array([a+w-t,a+w,a+h+t,a+h]))
	return result


## A word centred across the lane, its foot `y0` ahead.
static func _word(text:String,y0:float) -> Array:
	var width:float=text.length()*LETTER_W+(text.length()-1)*LETTER_GAP
	var result:Array=[]
	for index in range(text.length()):
		result.append_array(_letter(text[index],-width*.5+index*(LETTER_W+LETTER_GAP),y0))
	return result


## A lane arrow from y 0 to ARROW_M: straight on, and branches to the left
## and right turns allowed from the lane.
## An arrow feature (_paint's) painted again with other moves, in place.
static func repaint_arrow(feature:Dictionary,left:bool,straight:bool,right:bool) -> Dictionary:
	var forward:Vector2=feature.forward
	var side:Vector2=-forward.orthogonal()
	var anchor:Vector2=feature.anchor
	var corners:=PackedVector2Array()
	var placed:Array=[]
	var local:Array=[]
	for piece in _arrow(left,straight,right):
		var points:=PackedVector2Array()
		var metres:=PackedVector2Array()
		for at in piece:
			var offset:Vector2=side*at.x+forward*(at.y-ARROW_M*.5)
			points.append(anchor+offset*.001)
			metres.append(offset)
		placed.append(points)
		local.append(metres)
		corners.append_array(points)
	var result:Dictionary=feature.duplicate()
	result.points=corners
	result.pieces=placed
	result.local_pieces=local
	return result

static func _arrow(left:bool,straight:bool,right:bool) -> Array:
	var result:Array=[]
	var stem:float=ARROW_M-1.1 if straight else 2.0
	result.append(_rect(-.08,0.0,.08,stem))
	if straight:
		result.append(_head(Vector2(0.0,ARROW_M),Vector2(0.0,1.0)))
	for turn in [[left,-1.0],[right,1.0]]:
		if not turn[0]: continue
		var from:=Vector2(0.0,1.4 if straight else stem-.1)
		var toward:Vector2=Vector2(float(turn[1]),1.0).normalized()
		var end:Vector2=from+toward*.75
		result.append(_bar(from,end,.16))
		result.append(_head(end+toward*.9,toward,.9,.6))
	return result


## "BUS" over "TAXI" and an arrow, read from the lane's way: the word
## further ahead is read first.
static func _bus_symbol() -> Array:
	var result:Array=_word("TAXI",0.0)
	result.append_array(_word("BUS",LETTER_H+1.2))
	var arrow:Array=_arrow(false,true,false)
	for piece in arrow:
		var moved:=PackedVector2Array()
		for point in piece:
			moved.append(point+Vector2(0.0,LETTER_H*2.0+3.0))
		result.append(moved)
	return result


## A bicycle seen from the side, upright to the rider coming along (its
## wheels across the lane, its top ahead), and an arrow ahead of it.
static func _bike_symbol() -> Array:
	var result:Array=[]
	var rear:=Vector2(-.52,.38)
	var front:=Vector2(.52,.38)
	# Round wheels: rings of 32 quads.
	for wheel in [rear,front]:
		for step in range(32):
			var a:float=TAU*step/32.0
			var b:float=TAU*(step+1)/32.0
			result.append(PackedVector2Array([wheel+Vector2.from_angle(a)*.3,wheel+Vector2.from_angle(b)*.3,wheel+Vector2.from_angle(b)*.38,wheel+Vector2.from_angle(a)*.38]))
	var crank:=Vector2(-.04,.38)
	var seat:=Vector2(-.2,.86)
	var head_top:=Vector2(.34,.9)
	var head_low:=Vector2(.38,.78)
	var bars:Array=[
		[rear,crank],[rear,seat],[seat,crank], # chain stay, seat stay, seat tube
		[seat,head_top],[head_low,crank],[head_top,head_low],[head_low,front], # top and down tubes, head, fork
		[seat,Vector2(-.22,.97)],[Vector2(-.34,.99),Vector2(-.08,.99)], # seat post, saddle
		[head_top,Vector2(.3,1.04)],[Vector2(.3,1.04),Vector2(.45,1.04)], # stem, handlebar
	]
	for bar in bars:
		result.append(_bar(bar[0],bar[1],.08))
	# Joints rounded off: a small square where tubes meet.
	for joint in [rear,front,crank,seat,head_top,head_low]:
		result.append(_rect(joint.x-.05,joint.y-.05,joint.x+.05,joint.y+.05))
	# True proportions, about 1.5 m across: inside the lane's edge lines.
	for index in range(result.size()):
		var scaled:=PackedVector2Array()
		for point in result[index]:
			scaled.append(point*.85)
		result[index]=scaled
	for piece in _arrow(false,true,false):
		var moved:=PackedVector2Array()
		for point in piece:
			moved.append(point*Vector2(1.0,.7)+Vector2(0.0,1.5))
		result.append(moved)
	return result


## Lane arrows before a junction on its collector and arterial arms: in each
## car lane coming in, a few metres behind the stop line, the moves it
## allows (left turns from the inner lane, right from the outer, as cars
## take them; TrafficLayer).
static func _junction_arrows(additions:Array,key:Vector2i,node:Dictionary,nodes:Dictionary,junction_grid:Dictionary) -> void:
	for arm_id in range(node.arms.size()):
		var arm:Dictionary=node.arms[arm_id]
		if not String(arm.get("road_class","")) in ["Collector","Arterial"] or arm.has("band"): continue
		var travel:Vector2=-Vector2(arm.direction)
		var moves:Array=[false,false,false] # left, straight, right
		for other in node.arms:
			if other==arm: continue
			var bend:float=travel.angle_to(other.direction)
			if absf(bend)<.6: moves[1]=true
			elif bend<0.0 and bend>-2.6: moves[0]=true
			elif bend>0.0 and bend<2.6: moves[2]=true
		# Coming in, against the arm's way out: the drawn path's left side
		# where the arm runs along it.
		var cars:Array=Section.moving(String(arm.section),int(arm.lanes),int(arm.own)).filter(func(lane:Array)->bool:return lane[0]==Section.CAR)
		if cars.is_empty(): continue
		var tip_m:float=float(arm.get("crosswalk",node.clearance))*1000.0+3.5+ARROW_BACK_M
		var neighbour:Variant=_neighbour_along(nodes,junction_grid,key,arm.direction)
		# Room before the junction behind: clear of its crosswalk (a short
		# block's lanes still get theirs).
		if neighbour!=null:
			var behind_m:float=float(neighbour[1].get("crosswalk",neighbour[0].clearance))*1000.0+3.5
			if float(neighbour[2])*1000.0<tip_m+ARROW_M+behind_m+1.0: continue
		for index in range(cars.size()):
			var left:bool=moves[0] and index==0
			var right:bool=moves[2] and index==cars.size()-1
			var straight:bool=moves[1]
			if not (left or straight or right):
				left=moves[0]
				right=moves[2] and not left
			# The right of coming in (against the arm) is the arm's orthogonal().
			var origin:Vector2=node.point+Vector2(arm.direction)*(tip_m+ARROW_M)*.001+Vector2(arm.direction).orthogonal()*float(cars[index][1])*.001
			_paint(additions,"arrow:%s:%d:%d"%[key,arm_id,index],_arrow(left,straight,right),origin,travel,ARROW_M)
			# What the junction allows, for the 3D view to repaint a turning
			# lane's arrows past an island (CityView3D._street_shape).
			additions[-1]["moves"]=moves
			additions[-1]["forward"]=travel
			additions[-1]["lane"]=index
			additions[-1]["lanes"]=cars.size()

