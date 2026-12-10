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
const PAINT_M:=.12
const PAINT_COLOR:=Color(.96,.96,.94)
const NO_PARKING_COLOR:=Color(.82,.32,.29)
const MapStyle:=preload("res://scripts/ui/map_style.gd")
## The kerb edge drawn along a street outside its kerb, in metres.
const KERB_EDGE_M:=0.8

## A street stretch's markings: a centre line on collectors and arterials
## (none on local streets), lane lines between lanes going the same way, and
## parking stalls marked with a T where two meet. `backs` [start, end]: what
## each end meets, as `_kerb_backs` gives it (one number for both sides or a
## pair per side).
static func _markings(additions:Array,f:Dictionary,path:PackedVector2Array,identity:String,backs:Array=[-1.0,-1.0],parking:bool=true) -> void:
	var local:bool=f.get("local",false) or f.get("road_class","")=="Local"
	var lanes:int=f.get("lanes",1)
	if not local:
		additions.append({"identity":identity+":center","kind":"line","layer":"street_details","points":path,"meters":PAINT_M,"slot":-6,"min_ppk":2000.0})
	var length_m:float=Topology.length(path)*1000.0
	var edge_m:float=Section.travelway("Local",lanes)*.5
	var parking_m:float=Section.parking(_road_class(f),lanes) if parking else 0.0
	for side in [-1.0,1.0]:
		for lane in range(1,lanes):
			var lane_path:=offset_path(path,side*(lane*Section.LANE_M+.35)*.001)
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
			var stop_m:float=NO_PARKING_M if end==0 else length_m-NO_PARKING_M
			limits[end]=stop_m
			var red:=PackedVector2Array()
			for corner in [[walk_m,kerb_m],[stop_m,kerb_m],[stop_m,kerb_m+KERB_EDGE_M],[walk_m,kerb_m+KERB_EDGE_M]]:
				red.append(_station_point(path,corner[0]*.001,side*corner[1]*.001))
			additions.append({"identity":identity+":kerb:red:%s:%d" % [side,end],"kind":"block","layer":"junctions","points":red,"color":NO_PARKING_COLOR,"lift":0.13,"min_ppk":1000.0})
		if limits[1]-limits[0]<STALL_M: continue
		for end in range(2):
			if _side_back(backs[end],side)>=0.0:
				additions.append({"identity":identity+":stall_end:%s:%d" % [side,end],"kind":"block","layer":"street_details","points":_l_mark(path,limits[end]*.001,side,edge_m,1.0 if end==0 else -1.0),"color":PAINT_COLOR,"min_ppk":2000.0})
		# Stalls between: a T where two meet (bar along the lane edge, stem
		# toward the kerb).
		var stalls:int=floori((limits[1]-limits[0])/STALL_M)
		if stalls<2: continue
		var spacing:float=(limits[1]-limits[0])/float(stalls)
		for stall in range(1,stalls):
			var at:float=limits[0]+spacing*float(stall)
			additions.append({"identity":identity+":stall:%s:%d" % [side,stall],"kind":"block","layer":"street_details","points":_t_mark(path,at*.001,side,edge_m),"color":PAINT_COLOR,"min_ppk":2000.0})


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


## How far out from its centre line a street's kerb stands, in km.
static func _kerb_line(arm:Dictionary) -> float:
	return arm.half


## Where the stretch along `direction` (either way) from `node` starts, in km
## from the node: just past its crosswalk.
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
	var label_grid:Dictionary={}
	for f in source.features:
		if f.layer!="roads" or f.kind!="line" or f.get("highway",false) or f.get("separated",false): continue
		roads.append(f)
		var half:float=Section.carriageway(_road_class(f),f.get("lanes",1))*.0005
		# The travel lanes alone, between the parking lanes (a stop line spans one side's).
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
		# Each arm's crosswalk stands just off the kerb of the streets
		# crossing it (further on a skew), its stretch starting just past it.
		for a in node.arms:
			var kerb:=0.0
			for b in node.arms:
				if absf(a.direction.dot(b.direction))>.95: continue
				kerb=maxf(kerb,_kerb_line(b)/maxf(.2,absf(a.direction.cross(b.direction))))
			a["crosswalk"]=minf(.05,kerb+(CROSSWALK_GAP_M+CROSSWALK_M*.5)*.001)
			a["clearance"]=a.crosswalk+(CROSSWALK_M*.5+AFTER_CROSSWALK_M)*.001
	# Markings run between junctions: each stretch from one junction's
	# crosswalk to the next. Town streets are marked end to end; a main road
	# only where it runs through town.
	# Main roads first; a street lying on one already marked (two districts'
	# streets on the same line) is not marked again.
	roads.sort_custom(func(a,b):return not (a.get("local",false) or a.get("urban",false)) and (b.get("local",false) or b.get("urban",false)))
	var marked:Dictionary={}
	for f in roads:
		var town_street:bool=f.get("urban",false) or f.get("local",false)
		var points:PackedVector2Array=f.points
		# Only the stretches no street marked before lies along: two
		# streets on one line (a district's street on a main road, or along
		# the seam of two districts) are marked once, even where they only
		# overlap in part.
		var free:Array=_free_runs(points,marked)
		_remember(points,marked)
		if free.is_empty(): continue
		var length:=Topology.length(points)
		var start:Dictionary=nodes.get(node_key(points[0]),{})
		var end:Dictionary=nodes.get(node_key(points[-1]),{})
		var along:=func(at:float)->Vector2: return Vector2(Topology.sample(points,clampf(at,0.0,length)).direction)
		var low:float=_clearance(start,along.call(0.0)) if start.get("arms",[]).size()>=3 else 0.0
		var high:float=length-(_clearance(end,along.call(length)) if end.get("arms",[]).size()>=3 else 0.0)
		var low_back:Variant=_kerb_backs(start,along.call(0.0))
		var high_back:Variant=_kerb_backs(end,along.call(length))
		if high<=low: continue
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
						_markings(additions,f,Topology.slice(points,piece_low,piece_stop),f.identity+":%s" % piece_low,[piece_back,piece_kerb])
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
						_markings(additions,f,path,identity,[piece_back if run.x<=piece_low+.0005 else -1.0,piece_kerb if run.y>=piece_stop-.0005 else -1.0],entry[1])
						additions.append({"identity":identity+":walk","kind":"line","layer":"sidewalks","points":path,"meters":Section.carriageway(_road_class(f),f.get("lanes",1))+4.0,"slot":-8,"min_ppk":500.0})
			low=maxf(low,gap.y)
			low_back=gap_nodes.get(gap,-1.0)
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
				var near_kerb:Vector2=node.point+across*a.half
				var far_kerb:Vector2=node.point+across*(a.half+KERB_EDGE_M*.001)
				additions.append({"identity":"kerb:straight:%s:%d" % [key,i],"kind":"block","layer":"junctions","points":PackedVector2Array([near_kerb+a.direction*outer,far_kerb+a.direction*outer,far_kerb-a.direction*outer,near_kerb-a.direction*outer]),"color":a.get("kerb",MapStyle.kerb_color(MapStyle.RoadStyle.LOCAL)),"lift":0.13,"min_ppk":1000.0})
				if inner>0.0 and float(a.half)>float(a.get("inner",a.half)):
					additions.append({"identity":"kerb:red:%s:%d" % [key,i],"kind":"block","layer":"junctions","points":PackedVector2Array([near_kerb+a.direction*inner,far_kerb+a.direction*inner,far_kerb-a.direction*inner,near_kerb-a.direction*inner]),"color":NO_PARKING_COLOR,"lift":0.14,"min_ppk":1000.0})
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
			var center:Vector2=node.point+direction*arm.get("crosswalk",node.clearance-.003)
			var stop:Vector2=center+direction*.0035
			var walk_half:float=arm.get("inner",arm.half)
			additions.append({"identity":"stop:%s:%d"%[key,arm_id],"kind":"line","layer":"street_details","points":PackedVector2Array([stop,stop+normal*walk_half*.90]),"meters":.35,"slot":-7,"min_ppk":2000.0})
			# Kerb to kerb (parking stops short of it).
			var stripes:int=floori(arm.half*2.0/.0009)
			for stripe in range(stripes):
				var p:Vector2=center+normal*((stripe+.5)*.0009-arm.half+(arm.half*2.0-stripes*.0009)*.5)
				var polygon:=PackedVector2Array([p-direction*.0015-normal*.000225,p+direction*.0015-normal*.000225,p+direction*.0015+normal*.000225,p-direction*.0015+normal*.000225])
				additions.append({"identity":"crosswalk:%s:%d:%d" % [key,arm_id,stripe],"kind":"block","layer":"street_details","points":polygon,"color":Color("f5f5f2"),"min_ppk":2000.0})
	# Kerb paint over the junction patches.
	var kerbs:Array=additions.filter(func(feature):return ":kerb:" in String(feature.identity))
	additions=additions.filter(func(feature):return not ":kerb:" in String(feature.identity))
	additions.append_array(kerbs)
	source.features.append_array(additions)
	source["label_grid"]=label_grid
