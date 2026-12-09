extends RefCounted
## Buildings are simulation data. The camera only consumes their geometry.
const Parcels=preload("res://scripts/simulation/parcel_geometry.gd")
const Geography=preload("res://scripts/simulation/state_geography.gd")
const Section=preload("res://scripts/simulation/street_cross_section.gd")
const ZONES=["Residential","Commercial","Office","Mixed","Industry"]

# Per-inventory broad phase: only nearby road masks/frontages reach exact
# polygon clipping. Sorted indices preserve the original clipping/tie order.
class BoundsIndex:
	var boxes:Array[Rect2]=[]
	var cells:Dictionary={}
	var broad:Array[int]=[]
	func _init(rects:Array[Rect2]) -> void:
		boxes=rects
		for i in range(boxes.size()):
			var first:=Vector2i((boxes[i].position/.25).floor())
			var last:=Vector2i((boxes[i].end/.25).floor())
			if (last.x-first.x+1)*(last.y-first.y+1)>64:
				broad.append(i)
				continue
			for y in range(first.y,last.y+1):
				for x in range(first.x,last.x+1):
					var cell:=Vector2i(x,y)
					if not cells.has(cell): cells[cell]=[]
					cells[cell].append(i)
	func query(rect:Rect2) -> Array:
		var seen:Dictionary={}
		for i in broad:
			if rect.intersects(boxes[i]): seen[i]=true
		var first:=Vector2i((rect.position/.25).floor())
		var last:=Vector2i((rect.end/.25).floor())
		for y in range(first.y,last.y+1):
			for x in range(first.x,last.x+1):
				for i in cells.get(Vector2i(x,y),[]):
					if not seen.has(i) and rect.intersects(boxes[i]): seen[i]=true
		var ids:=seen.keys()
		ids.sort()
		return ids

static func overlaps(polygon:PackedVector2Array,masks:Array,mask_bounds:Array=[]) -> bool:
	var bounds:=Geography._bounds(polygon)
	for i in range(masks.size()):
		var mask:PackedVector2Array=masks[i]
		if not bounds.intersects(mask_bounds[i] if not mask_bounds.is_empty() else Geography._bounds(mask)): continue
		for piece in Geometry2D.intersect_polygons(polygon,mask):
			if Geography.polygon_area(piece)>.00000001: return true
	return false

static func masks_for(region,layout,road_index:Dictionary={}) -> Array:
	var masks:Array=[]
	var extent:Rect2=layout.bounds.grow(.08)
	var roads:Array=region.road_links
	if not road_index.is_empty():
		var seen:Dictionary={}
		for y in range(floori(extent.position.y),floori(extent.end.y)+1):
			for x in range(floori(extent.position.x),floori(extent.end.x)+1):
				var entries:PackedInt32Array=road_index.segments.get(Vector2i(x,y),PackedInt32Array())
				for i in range(0,entries.size(),2): seen[entries[i]]=true
		var indices:Array=seen.keys()
		indices.sort()
		roads=[]
		for index in indices: roads.append(region.road_links[index])
	for road in roads:
		if not Geography._bounds(road.points).intersects(extent): continue
		for i in range(1,road.points.size()):
			if not Rect2(road.points[i-1],Vector2.ZERO).expand(road.points[i]).intersects(extent): continue
			var middle:Vector2=(road.points[i-1]+road.points[i])*.5
			var separated:=false
			for span in road.terrain_spans:
				if span.kind not in ["Bridge","Tunnel"]: continue
				var path:PackedVector2Array=span.get("points",PackedVector2Array([span.from,span.to]))
				for j in range(1,path.size()):
					if middle.distance_to(Geometry2D.get_closest_point_to_segment(middle,path[j-1],path[j]))<.001: separated=true; break
			if not separated: masks.append_array(Section.exclusion(PackedVector2Array([road.points[i-1],road.points[i]]),road.road_class,road.lanes_per_direction))
	for edge_id in range(layout.edges.size()):
		if layout.closed_edges.has(edge_id) or layout.grade_separated_edges.has(edge_id): continue
		var edge:Vector2=layout.edges[edge_id]
		var path:PackedVector2Array=layout.edge_paths.get(edge_id,PackedVector2Array([layout.nodes[int(edge.x)],layout.nodes[int(edge.y)]]))
		masks.append_array(Section.exclusion(path,layout.classes[edge_id]))
	for reservation in region.road_reservations:
		if reservation.bounds.intersects(extent):
			for mask in reservation.get("clearance_masks",reservation.masks):
				var bounds:=Geography._bounds(mask)
				if not bounds.intersects(extent): continue
				# A reservation may describe hundreds of kilometres of road.
				# Clip it once to this district before testing individual houses.
				if extent.encloses(bounds): masks.append(mask)
				else: masks.append_array(Geometry2D.intersect_polygons(mask,_bounds_polygon(extent)))
	return masks

static func _bounds_polygon(bounds:Rect2) -> PackedVector2Array:
	return PackedVector2Array([bounds.position,Vector2(bounds.end.x,bounds.position.y),bounds.end,Vector2(bounds.position.x,bounds.end.y)])

static func zone_for(block:Dictionary,shares:Dictionary) -> String:
	var choice:int=posmod(int(block.seed),100)
	for zone in ZONES:
		choice-=int(shares.get(zone,0))
		if choice<0: return zone
	return "Residential"

static func template(zone:String,density:int,character:String) -> Dictionary:
	var kind:="Row house"
	var floors:int=2 if density<2 else 4
	var days:=7
	if character=="Garden": kind="Detached house"; floors=1 if density==0 else 2
	if density==2: kind="Apartment"; floors=4; days=14
	if character=="Courtyard": kind="Courtyard apartment"; floors=[3,5,8][density]; days=21
	if zone=="Commercial": kind="Shop"; floors=[1,2,3][density]; days=14
	if zone=="Mixed": kind="Mixed use"; floors=[2,3,5][density]; days=14
	if zone=="Office": kind="Office"; floors=[2,4,8][density]; days=30
	if zone=="Industry": kind="Industry"; floors=1 if density<2 else 2; days=30
	return {"type":kind,"floors":floors,"days":days}

static func generate(n,terrain=null,masks:Array=[],shares:Dictionary={},densities:Dictionary={},timings:Dictionary={}) -> Array[Dictionary]:
	var parcels_us:=0
	var clearance_us:=0
	var frontage_us:=0
	var clip_calls:=0
	var max_fragments:=0
	var result:Array[Dictionary]=[]
	if n.street_layout==null: return result
	if shares.is_empty(): shares=n.zone_shares
	if densities.is_empty(): densities=n.zone_density
	var mask_bounds:Array[Rect2]=[]
	for mask in masks: mask_bounds.append(Geography._bounds(mask))
	var frontage_edges:Array=[]
	var layout=n.street_layout
	for edge_id in range(layout.edges.size()):
		if layout.closed_edges.has(edge_id) or layout.grade_separated_edges.has(edge_id): continue
		var edge:Vector2=layout.edges[edge_id]
		var path:PackedVector2Array=layout.edge_paths.get(edge_id,PackedVector2Array([layout.nodes[int(edge.x)],layout.nodes[int(edge.y)]]))
		frontage_edges.append({"points":path,"bounds":Geography._bounds(path).grow(.05),"phase":layout.phases[edge_id]})
	var mask_index:=BoundsIndex.new(mask_bounds)
	var edge_bounds:Array[Rect2]=[]
	for edge in frontage_edges: edge_bounds.append(edge.bounds)
	var edge_index:=BoundsIndex.new(edge_bounds)
	for block_id in range(n.street_layout.blocks.size()):
		var block:Dictionary=n.street_layout.blocks[block_id]
		if block.park or block.get("demolished",false): continue
		var block_bounds:=Geography._bounds(block.polygon)
		var nearby_masks:Array=[]
		var nearby_bounds:Array[Rect2]=[]
		var nearby_edges:Array=[]
		for edge_id in edge_index.query(block_bounds): nearby_edges.append(frontage_edges[edge_id])
		for mask_id in mask_index.query(block_bounds):
			nearby_masks.append(masks[mask_id])
			nearby_bounds.append(mask_bounds[mask_id])
		var zone:=zone_for(block,shares)
		var density:int=densities[zone]
		var spec:=template(zone,density,n.character_profile)
		var part_started:=Time.get_ticks_usec()
		var parcels:=Parcels.parcels(block,zone,density,n.character_profile,terrain)
		parcels_us+=Time.get_ticks_usec()-part_started
		for parcel in parcels:
			part_started=Time.get_ticks_usec()
			var pieces:Array=[]
			for polygon in parcel.buildings:
				var polygon_bounds:=Geography._bounds(polygon)
				var local_masks:Array=[]
				var local_bounds:Array[Rect2]=[]
				for mask_id in range(nearby_masks.size()):
					if polygon_bounds.intersects(nearby_bounds[mask_id]):
						local_masks.append(nearby_masks[mask_id])
						local_bounds.append(nearby_bounds[mask_id])
				var fragments:Array=[polygon]
				for mask in local_masks:
					var remaining:Array=[]
					for fragment in fragments:
						clip_calls+=1
						for cut in Geometry2D.clip_polygons(fragment,mask):
							# Clockwise contours are holes: they are road space,
							# not independent building fragments to clip again.
							if not Geometry2D.is_polygon_clockwise(cut): remaining.append(cut)
					fragments=remaining
					max_fragments=maxi(max_fragments,fragments.size())
					if fragments.is_empty(): break
				for fragment in fragments:
					if Geography.polygon_area(fragment)>=maxf(.00004,Geography.polygon_area(polygon)*.65) and not overlaps(fragment,local_masks,local_bounds): pieces.append(fragment)
			clearance_us+=Time.get_ticks_usec()-part_started
			if pieces.is_empty(): continue
			part_started=Time.get_ticks_usec()
			var area:=0.0
			for piece in pieces: area+=Geography.polygon_area(piece)*1000000.0
			var residential_floors:int=spec.floors-(1 if zone=="Mixed" else 0)
			var homes:=0
			if zone in ["Residential","Mixed"]: homes=1 if spec.type in ["Row house","Detached house"] else floori(area*residential_floors*.8/80.0)
			var jobs:=0
			if zone!="Residential": jobs=floori(area*(1 if zone=="Mixed" else spec.floors)*.8/({"Office":15.0,"Industry":50.0}.get(zone,20.0)))
			if homes+jobs==0: continue
			var identity:="%d:%d:%d" % [n.id,int(block.seed),hash(parcel.polygon)]
			var phase:int=block.phase
			var nearest:=INF
			var center:=Geography._bounds(pieces[0]).get_center()
			for edge in nearby_edges:
				for i in range(1,edge.points.size()):
					var distance:float=center.distance_squared_to(Geometry2D.get_closest_point_to_segment(center,edge.points[i-1],edge.points[i]))
					if distance<nearest:
						nearest=distance
						# Built when both its block and the street it faces are open.
						phase=maxi(int(block.phase),edge.phase)
			result.append({"id":identity,"block_id":block_id,"parcel":parcel.polygon,"footprints":pieces,"type":spec.type,"zone":zone,"floors":spec.floors,"housing":homes,"jobs":jobs,"occupied_homes":0,"occupied_jobs":0,"phase":phase,"days":spec.days,"state":"Planned","completion_day":-1})
			frontage_us+=Time.get_ticks_usec()-part_started
	timings["parcels"]=parcels_us
	timings["clearance"]=clearance_us
	timings["frontage"]=frontage_us
	timings["clip_calls"]=clip_calls
	timings["max_fragments"]=max_fragments
	return result

static func serviced_capacity(n) -> Vector2i:
	var capacity:=Vector2i.ZERO
	for b in n.buildings:
		if b.phase<=n.development_plan.completed_phase: capacity+=Vector2i(b.housing,b.jobs)
	return capacity

static func initialize(region,parallel:bool=true) -> void:
	var developed:Array=[]
	for n in region.neighborhoods:
		if n.street_layout==null:
			n.housing_capacity=0
			n.job_capacity=0
			n.base_housing_capacity=0
			n.base_job_capacity=0
		else: developed.append(n)
	# Each job owns one neighborhood and its inventory. Road/terrain inputs
	# remain immutable, and no global IDs or scene objects are allocated here.
	var road_index:=preload("res://scripts/simulation/street_spatial_index.gd").cache(region)
	var work:=func(index:int): _initialize_neighborhood(region,developed[index],road_index)
	if parallel and developed.size()>1:
		var task:=WorkerThreadPool.add_group_task(work,developed.size(),maxi(1,mini(8,OS.get_processor_count()-1)),false,"Building inventories")
		WorkerThreadPool.wait_for_group_task_completion(task)
	else:
		for i in range(developed.size()): work.call(i)

static func _initialize_neighborhood(region,n,road_index:Dictionary) -> void:
	var home_ratio:float=float(n.households)/maxf(1,n.housing_capacity)
	var job_ratio:float=float(n.jobs)/maxf(1,n.job_capacity)
	var people:float=float(n.population)/maxf(1,n.households)
	rebuild(region,n,true,false,{},road_index)
	n.households=roundi(n.housing_capacity*clampf(home_ratio,.68,.88)) if n.initially_developed else 0
	set_jobs(n,roundi(n.job_capacity*clampf(job_ratio,.64,.86)) if n.initially_developed else 0)
	n.population=roundi(n.households*maxf(2.0,people))
	allocate_occupancy(n)
	if n.development_plan!=null:
		n.development_plan.design_demand=maxf(1,n.base_housing_capacity*2+n.base_job_capacity)

static func rebuild(region,n,initial:bool=false,preserve_completed:bool=false,timings:Dictionary={},road_index:Dictionary={}) -> void:
	var started:=Time.get_ticks_usec()
	if n.street_layout==null: return
	var signature:int=hash([n.street_layout.get_instance_id(),n.street_layout.blocks,n.zone_shares,n.zone_density,region.road_geometry_revision,region.road_reservations.size()])
	if not initial and n.building_model_version>0 and signature==n.building_plan_signature: return
	var masks:=masks_for(region,n.street_layout,road_index)
	var nearby:Dictionary={}
	var mask_bounds:Array[Rect2]=[]
	for mask in masks: mask_bounds.append(Geography._bounds(mask))
	if not n.buildings.is_empty():
		var index:=BoundsIndex.new(mask_bounds)
		for block_id in range(n.street_layout.blocks.size()):
			var bounds:=Geography._bounds(n.street_layout.blocks[block_id].polygon)
			var local_masks:Array=[]
			for id in index.query(bounds): local_masks.append(masks[id])
			nearby[block_id]=local_masks
	var old:Dictionary={}
	for b in n.buildings: old[b.id]=b
	timings["building_masks"]=Time.get_ticks_usec()-started
	started=Time.get_ticks_usec()
	var next:=generate(n,region.terrain,masks,{},{},timings)
	timings["building_generate"]=Time.get_ticks_usec()-started
	for b in next:
		if old.has(b.id):
			var previous:Dictionary=old[b.id]
			var intact:bool=preserve_completed or not previous.footprints.any(func(polygon):return overlaps(polygon,nearby[b.block_id]))
			if previous.state=="Complete" and intact:
				var block_id:int=b.block_id
				b.merge(previous,true)
				b.block_id=block_id
			elif previous.footprints==b.footprints:
				b.state=previous.state; b.completion_day=previous.completion_day
		elif initial and n.initially_developed: b.state="Complete"
	var next_ids:Dictionary={}
	for b in next: next_ids[b.id]=true
	for b in n.buildings:
		if next_ids.has(b.id) or b.state!="Complete" or b.block_id>=n.street_layout.blocks.size(): continue
		if n.street_layout.blocks[b.block_id].get("demolished",false) or n.street_layout.blocks[b.block_id].park: continue
		var safe:=true
		for polygon in b.footprints:
			if not preserve_completed and overlaps(polygon,nearby[b.block_id]): safe=false; break
		if safe:
			next=next.filter(func(candidate):return candidate.parcel!=b.parcel and not overlaps(candidate.parcel,b.footprints))
			next.append(b.duplicate(true))
	n.buildings=next
	n.building_model_version=1
	n.building_geometry_revision+=1
	n.building_plan_signature=signature
	refresh_capacity(n)
	allocate_occupancy(n)

static func refresh_capacity(n) -> void:
	var homes:=0
	var jobs:=0
	var planned_homes:=0
	var planned_jobs:=0
	for b in n.buildings:
		planned_homes+=b.housing; planned_jobs+=b.jobs
		if b.state=="Complete": homes+=b.housing; jobs+=b.jobs
	n.housing_capacity=homes
	n.job_capacity=jobs
	n.base_housing_capacity=planned_homes
	n.base_job_capacity=planned_jobs
	if n.development_plan!=null:
		n.development_plan.target_housing=planned_homes
		n.development_plan.target_jobs=planned_jobs
	var previous_households:int=n.households
	n.households=mini(n.households,homes)
	set_jobs(n,mini(n.jobs,jobs))
	if n.households!=previous_households:
		n.population=roundi(float(n.population)*n.households/maxi(1,previous_households))

static func set_jobs(n,count:int) -> void:
	var old:int=maxi(1,n.jobs)
	var mix:Dictionary=n.jobs_by_skill if n.jobs>0 else n.development_jobs_by_skill
	if n.jobs==0: old=maxi(1,int(mix.get("Entry",0))+int(mix.get("Skilled",0))+int(mix.get("Professional",0)))
	var entry:int=mini(count,roundi(float(mix.get("Entry",0))*count/old))
	var professional:int=mini(count-entry,roundi(float(mix.get("Professional",0))*count/old))
	n.jobs=count
	n.jobs_by_skill={"Entry":entry,"Skilled":count-entry-professional,"Professional":professional}
	n.shopping_attraction=count*n.development_retail_share

static func allocate_occupancy(n) -> void:
	var homes:int=n.households
	var jobs:int=n.jobs
	var changed:=false
	for b in n.buildings:
		var h:int=mini(homes,b.housing) if b.state=="Complete" else 0
		var j:int=mini(jobs,b.jobs) if b.state=="Complete" else 0
		changed=changed or h!=b.occupied_homes or j!=b.occupied_jobs
		b.occupied_homes=h; b.occupied_jobs=j
		homes-=h; jobs-=j
	if changed: n.building_occupancy_revision+=1

## Whether the district has planned buildings on streets that are open.
static func has_open_plans(n) -> bool:
	if n.development_plan==null: return false
	for b in n.buildings:
		if b.state=="Planned" and b.phase<=n.development_plan.completed_phase: return true
	return false

## Finishes buildings due today and starts planned ones on open streets, up
## to the district's share of its town's growth budget (capacity units: a
## home or two jobs; at least one building a day while there is budget).
static func advance_day(region,n,connected:bool,allowance:float=0.0) -> void:
	var changed:=false
	for b in n.buildings:
		if b.state=="Constructing" and b.completion_day<=region.current_day_key:
			b.state="Complete"; changed=true
	if changed:
		n.building_geometry_revision+=1
		refresh_capacity(n)
	if not connected or not n.development_approved or allowance<=0.0: return
	var funded:float=minf(1.0,n.development_plan.installed_multiplier/maxf(1.0,n.development_plan.capacity_multiplier))
	if funded<1.0: allowance*=funded
	# Earlier steps first: the front fills in behind itself.
	var ready:Array=[]
	for b in n.buildings:
		if b.state=="Planned" and b.phase<=n.development_plan.completed_phase: ready.append(b)
	ready.sort_custom(func(x,y): return int(x.phase)<int(y.phase))
	var spent:=0.0
	for b in ready:
		if spent>=allowance: break
		b.state="Constructing"
		b.completion_day=region.current_day_key+b.days
		spent+=float(b.housing)+float(b.jobs)*0.5
		n.building_geometry_revision+=1

## Share of the buildings on open streets that are started or done: the next
## growth step opens when most of the current ones are taken.
static func committed_share(n) -> float:
	var total:=0
	var committed:=0
	for b in n.buildings:
		if b.phase>n.development_plan.completed_phase: continue
		total+=1
		if b.state!="Planned": committed+=1
	return 1.0 if total==0 else float(committed)/float(total)

## After a district's unopened steps are re-ranked (GrowthSteps.rerank):
## planned buildings take the step of their block and the street they face.
static func refresh_planned_phases(n) -> void:
	var layout=n.street_layout
	if layout==null: return
	var frontage_edges:Array=[]
	var edge_bounds:Array[Rect2]=[]
	for edge_id in range(layout.edges.size()):
		if layout.closed_edges.has(edge_id) or layout.grade_separated_edges.has(edge_id): continue
		var edge:Vector2=layout.edges[edge_id]
		var path:PackedVector2Array=layout.edge_paths.get(edge_id,PackedVector2Array([layout.nodes[int(edge.x)],layout.nodes[int(edge.y)]]))
		frontage_edges.append({"points":path,"phase":layout.phases[edge_id]})
		edge_bounds.append(Geography._bounds(path).grow(.05))
	var edge_index:=BoundsIndex.new(edge_bounds)
	for b in n.buildings:
		if b.state!="Planned" or int(b.block_id)>=layout.blocks.size() or b.footprints.is_empty(): continue
		var block:Dictionary=layout.blocks[b.block_id]
		var phase:int=int(block.phase)
		var nearest:=INF
		var center:=Geography._bounds(b.footprints[0]).get_center()
		for edge_id in edge_index.query(Rect2(center,Vector2.ZERO).grow(.001)):
			var edge:Dictionary=frontage_edges[edge_id]
			for i in range(1,edge.points.size()):
				var distance:float=center.distance_squared_to(Geometry2D.get_closest_point_to_segment(center,edge.points[i-1],edge.points[i]))
				if distance<nearest:
					nearest=distance
					phase=maxi(int(block.phase),edge.phase)
		b.phase=phase
