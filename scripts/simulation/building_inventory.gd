extends RefCounted
## Buildings are simulation data. The camera only consumes their geometry.
const Parcels=preload("res://scripts/simulation/parcel_geometry.gd")
const Geography=preload("res://scripts/simulation/state_geography.gd")
const Section=preload("res://scripts/simulation/street_cross_section.gd")
const Fabric=preload("res://scripts/simulation/urban_fabric.gd")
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
			if not separated: masks.append_array(Section.exclusion(PackedVector2Array([road.points[i-1],road.points[i]]),Section.base_link_section(road)))
	for edge_id in range(layout.edges.size()):
		if layout.closed_edges.has(edge_id) or layout.grade_separated_edges.has(edge_id): continue
		var edge:Vector2=layout.edges[edge_id]
		var path:PackedVector2Array=layout.edge_paths.get(edge_id,PackedVector2Array([layout.nodes[int(edge.x)],layout.nodes[int(edge.y)]]))
		masks.append_array(Section.exclusion(path,Section.base_edge_section(layout,edge_id)))
	for reservation in region.road_reservations:
		if reservation.bounds.intersects(extent):
			# The road's land (wide enough for its most lanes), not the
			# building-site clearance used when a new road is cut through.
			for mask in reservation.masks:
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

## Building levels (docs/organic_growth_plan.md §3.4, G3): a lot keeps its
## footprint and grows taller as its land gets more valuable.
const MAX_LEVEL:={"Residential":4,"Commercial":2,"Mixed":4,"Office":3,"Industry":1}
## Land value (0–100, for the lot's use) a lot needs to reach each level.
const LEVEL_VALUE:=[0.0,22.0,38.0,52.0,66.0]
## Days a building stands before it can be rebuilt one level up.
const MIN_AGE_DAYS:=60
## Districts look at their lots for upgrades once every this many days.
const DENSIFY_EVERY_DAYS:=7

## What stands on a lot of a use at a level, in a district's character.
static func template(zone:String,level:int,character:String) -> Dictionary:
	level=clampi(level,0,MAX_LEVEL.get(zone,1))
	match zone:
		"Commercial":
			return {"type":["Kiosk","Shop row","Shopping street"][level],"floors":[1,2,3][level],"days":14,"level":level}
		"Mixed":
			level=maxi(1,level)
			return {"type":"Mixed use","floors":[2,2,3,5,8][level],"days":[14,14,14,21,30][level],"level":level}
		"Office":
			level=maxi(1,level)
			return {"type":["Office","Office","Office block","Office tower"][level],"floors":[2,2,4,10][level],"days":[30,30,30,45][level],"level":level}
		"Industry":
			return {"type":"Industry","floors":[1,2][level],"days":30,"level":level}
	var kinds:=["Detached house","Row house","Apartment","Mid-rise","Tower"]
	var floors:=[1,2,4,7,14]
	if character=="Garden" and level==1: kinds[1]="Detached house"
	if character=="Courtyard": kinds[2]="Courtyard apartment"; floors[2]=5; kinds[3]="Courtyard apartment"; floors[3]=8
	return {"type":kinds[level],"floors":floors[level],"days":[7,7,14,21,45][level],"level":level}

## The level new lots start at: the district's starting density (set by the
## town from land value, not by the player) in its character.
static func start_level(zone:String,density:int,character:String) -> int:
	match zone:
		"Residential":
			if character=="Garden": return 2 if density==2 else density
			if character=="Courtyard": return [2,2,3][density]
			return [1,1,2][density]
		"Commercial": return density
		"Mixed","Office": return density+1
		"Industry": return 1 if density==2 else 0
	return density

## A multi-storey car park on a lot of a block built to `spec`: three to
## six decks, a few attendants' jobs.
static func garage_spec(spec:Dictionary,seed_value:int) -> Dictionary:
	return {"type":"Parking garage","floors":3+posmod(seed_value,4),"days":21,"level":spec.level}

## Homes and jobs of a building of a template on a footprint area (m²).
static func capacity_for(zone:String,spec:Dictionary,area:float) -> Vector2i:
	if spec.type=="Parking garage": return Vector2i(0,maxi(2,floori(area/2500.0)))
	var residential_floors:int=spec.floors-(1 if zone=="Mixed" else 0)
	var homes:=0
	if zone in ["Residential","Mixed"]: homes=1 if spec.type in ["Row house","Detached house"] else maxi(2,floori(area*residential_floors*.8/80.0))
	var jobs:=0
	if zone!="Residential": jobs=floori(area*(1 if zone=="Mixed" else spec.floors)*.8/({"Office":15.0,"Industry":50.0}.get(zone,20.0)))
	return Vector2i(homes,jobs)

static func generate(n,terrain=null,masks:Array=[],shares:Dictionary={},densities:Dictionary={},timings:Dictionary={}) -> Array[Dictionary]:
	var parcels_us:=0
	var clearance_us:=0
	var frontage_us:=0
	var clip_calls:=0
	var max_fragments:=0
	var result:Array[Dictionary]=[]
	if n.street_layout==null: return result
	# Shares given by the caller override the blocks' fabrics.
	var use_fabric:=shares.is_empty()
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
		var character:String=n.character_profile
		var level:int=start_level(zone,density,character)
		if use_fabric and block.has("fabric"):
			# The block's fabric (docs/city_fabric_plan.md) decides, not the
			# district's shares.
			var plan:=Fabric.block_plan(block)
			zone=plan.zone; density=plan.density; character=plan.character; level=plan.level
		var spec:=template(zone,level,character)
		var part_started:=Time.get_ticks_usec()
		var parcels:=Parcels.parcels(block,zone,density,character,terrain)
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
			# A parcel may build a level up from its block (a row-house
			# block's apartment building at its end).
			var parcel_spec:=spec if int(parcel.get("level_up",0))==0 else template(zone,level+int(parcel.level_up),character)
			if parcel.get("garage",false): parcel_spec=garage_spec(spec,hash(parcel.polygon))
			elif parcel.get("big_box",false): parcel_spec={"type":"Big-box store","floors":2,"days":30,"level":spec.level}
			var capacity:=capacity_for(zone,parcel_spec,area)
			var homes:int=capacity.x
			var jobs:int=capacity.y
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
			result.append({"id":identity,"block_id":block_id,"parcel":parcel.polygon,"apron":parcel.get("apron",[]),"footprints":pieces,"parking":parcel.get("parking",[]),"lot_back":parcel.get("back",Vector2.ZERO),"drive_side":parcel.get("drive_side",Vector2.ZERO),"parking_axis":parcel.get("parking_axis",Vector2.RIGHT),"type":parcel_spec.type,"zone":zone,"level":parcel_spec.level,"built_day":-1,"floors":parcel_spec.floors,"housing":homes,"jobs":jobs,"occupied_homes":0,"occupied_jobs":0,"phase":phase,"days":parcel_spec.days,"state":"Planned","completion_day":-1})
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
	_retail_share(n)
	n.households=roundi(n.housing_capacity*clampf(home_ratio,.68,.88)) if n.initially_developed else 0
	set_jobs(n,roundi(n.job_capacity*clampf(job_ratio,.64,.86)) if n.initially_developed else 0)
	n.population=roundi(n.households*maxf(2.0,people))
	allocate_occupancy(n)
	if n.development_plan!=null:
		n.development_plan.design_demand=maxf(1,n.base_housing_capacity*2+n.base_job_capacity)

## The share of a founding district's jobs that are in shops, from what was
## built there.
static func _retail_share(n) -> void:
	var jobs:=0.0
	var retail:=0.0
	for b in n.buildings:
		jobs+=b.jobs
		retail+=b.jobs*(1.0 if b.zone=="Commercial" else .5 if b.zone=="Mixed" else 0.0)
	if jobs>0.0: n.development_retail_share=retail/jobs

static func rebuild(region,n,initial:bool=false,preserve_completed:bool=false,timings:Dictionary={},road_index:Dictionary={}) -> void:
	var started:=Time.get_ticks_usec()
	if n.street_layout==null: return
	if Fabric.assign(region,n.city_id,n.street_layout):
		var shares:=Fabric.zone_shares(n.street_layout)
		if not shares.is_empty(): n.zone_shares=shares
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
			b.state="Complete"; b.built_day=region.current_day_key; changed=true
		elif b.has("upgrade_day") and int(b.upgrade_day)<=region.current_day_key:
			_finish_upgrade(n,b); changed=true
	if changed:
		n.building_geometry_revision+=1
		refresh_capacity(n)
	if not connected or not n.development_approved or allowance<=0.0: return
	var funded:float=minf(1.0,n.development_plan.installed_multiplier/maxf(1.0,n.development_plan.capacity_multiplier))
	if funded<1.0: allowance*=funded
	# Earlier steps first: the front fills in behind itself.
	var ready:Array=[]
	var Policies=preload("res://scripts/simulation/growth_policies.gd")
	var any_policy:bool=not region.growth_policies.is_empty()
	for b in n.buildings:
		if b.state=="Planned" and b.phase<=n.development_plan.completed_phase:
			# A green belt (G5) keeps planned lots empty.
			if any_policy and Policies.has_flag(Policies.at(region,Geography._bounds(b.parcel).get_center()),"no_growth"): continue
			ready.append(b)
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
		if b.state!="Planned" or int(b.block_id)<0 or int(b.block_id)>=layout.blocks.size() or b.footprints.is_empty(): continue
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


## Lots that densify (G3, docs/city_fabric_plan.md §6): every
## DENSIFY_EVERY_DAYS days a built district looks for land now worth more
## and rebuilds, as far as `allowance` (capacity units) allows:
## - an Auto block whose land passes the next fabric's value moves up a
##   fabric as a whole (suburbs to rows to apartments to a mixed core, homes
##   on a valuable shopping street to a main street, quiet industry to
##   flats), and all its lots are rebuilt to match;
## - lots in the densest fabrics, in chosen fabrics (up to their cap) and in
##   blocks without a fabric (older saves) rise one level at a time.
## Returns the capacity units started.
static func densify(region,n,allowance:float) -> float:
	if allowance<=0.0 or n.street_layout==null or n.building_model_version<=0: return 0.0
	if (region.current_day_key+n.id)%DENSIFY_EVERY_DAYS!=0: return 0.0
	var LandValue=preload("res://scripts/simulation/land_value.gd")
	if LandValue.field(region,n.city_id).is_empty(): return 0.0
	var Policies=preload("res://scripts/simulation/growth_policies.gd")
	var default_cap:int=Policies.default_cap(region,n.city_id)
	var any_policy:bool=not region.growth_policies.is_empty()
	var top:String=Fabric.top_fabric(region,n.city_id)
	var layout=n.street_layout
	var lots:Dictionary={}
	for b in n.buildings:
		if b.block_id<layout.blocks.size():
			if not lots.has(b.block_id): lots[b.block_id]=[]
			lots[b.block_id].append(b)
	var options:Array=[]
	for block_id in lots:
		var block:Dictionary=layout.blocks[block_id]
		var center:=Fabric.block_center(block)
		var here:Array=Policies.at(region,center) if any_policy else []
		if Policies.has_flag(here,"freeze"): continue
		var cap:int=mini(Policies.level_cap(here,default_cap),Fabric.level_cap(block))
		var shift:float=Policies.threshold(here)
		var fabric:String=block.get("fabric","")
		if block.get("fabric_auto",false) and fabric in [Fabric.SUBURBAN,Fabric.ROWS,Fabric.APARTMENTS,Fabric.MAIN_STREET,Fabric.CORE,Fabric.INDUSTRY]:
			# Whole blocks: wait until every lot stands and has aged.
			var ready:=true
			for b in lots[block_id]:
				if b.state!="Complete" or b.has("upgrade_day") or (int(b.get("built_day",-1))>=0 and region.current_day_key-int(b.built_day)<MIN_AGE_DAYS):
					ready=false; break
			if not ready: continue
			var factors:Dictionary=LandValue.sample(region,n.city_id,center)
			if factors.is_empty(): continue
			var values:={}
			for use in ["Residential","Commercial","Office","Industry","Mixed"]: values[use]=LandValue.value(factors,use)
			var best_value:float=values.values().max()
			values["frontage"]=float(factors.get("arterial",0.0))
			var next:String=Fabric.next_fabric(fabric,values,top,cap,shift,Policies.has_flag(here,"keep_use"),Policies.has_flag(here,"mixed"))
			if not next.is_empty():
				options.append([best_value-Fabric.STEP_VALUE.get(next,0.0),block_id,next])
			# Lots in the densest fabrics still rise one at a time.
			if fabric!=Fabric.CORE: continue
		for b in lots[block_id]:
			if b.state!="Complete" or b.has("upgrade_day"): continue
			if int(b.get("built_day",-1))>=0 and region.current_day_key-int(b.built_day)<MIN_AGE_DAYS: continue
			var lot_center:=Geography._bounds(b.parcel).get_center()
			var factors:Dictionary=LandValue.sample(region,n.city_id,lot_center)
			if factors.is_empty(): continue
			var zone:String=b.zone
			var level:int=int(b.get("level",1))
			# Change of use in blocks without a fabric (older saves).
			var homes_value:float=LandValue.value(factors,"Residential")
			var shops_value:float=LandValue.value(factors,"Commercial")
			if fabric.is_empty() and not Policies.has_flag(here,"keep_use"):
				var main_street:bool=Policies.has_flag(here,"mixed")
				if zone=="Residential" and cap>=2 and shops_value>=(42.0 if main_street else 55.0) and shops_value>homes_value+(2.0 if main_street else 12.0):
					options.append([shops_value-homes_value+(20.0 if main_street else 0.0),b,"Mixed",clampi(level,2,cap)])
					continue
				if zone=="Industry" and LandValue.value(factors,"Industry")<30.0 and homes_value>=45.0:
					options.append([homes_value-30.0,b,"Residential",mini(2,cap)])
					continue
			var next_level:int=level+1
			if next_level>mini(cap,MAX_LEVEL.get(zone,1)) or next_level>=LEVEL_VALUE.size(): continue
			var worth:float=LandValue.value(factors,zone)
			if worth<LEVEL_VALUE[next_level]+shift: continue
			options.append([worth-LEVEL_VALUE[next_level]-shift,b,zone,next_level])
	options.sort_custom(func(x,y): return x[0]>y[0])
	var spent:=0.0
	for option in options:
		if spent>=allowance: break
		if option[1] is int:
			spent+=_refabric(region,n,int(option[1]),String(option[2]),lots[option[1]])
			continue
		var b:Dictionary=option[1]
		if b.has("upgrade_day"): continue
		var character:String=n.character_profile
		if layout.blocks[b.block_id].has("fabric"):
			character=Fabric.spec(layout.blocks[b.block_id].fabric).character
		spent+=_start_upgrade(region,b,String(option[2]),int(option[3]),character)
	return spent

## Moves a block up to `fabric` and starts rebuilding its lots to match.
## Returns the capacity units started.
static func _refabric(region,n,block_id:int,fabric:String,block_lots:Array) -> float:
	var block:Dictionary=n.street_layout.blocks[block_id]
	block["fabric"]=fabric
	n.street_layout.blocks[block_id]=block
	var character:String=Fabric.spec(fabric).character
	var spent:=0.0
	for b in block_lots:
		if b.has("upgrade_day"): continue
		var zone:=Fabric.zone(block,fabric)
		var level:=Fabric.start_level(fabric,zone)
		if zone==b.zone and level<=int(b.get("level",0)): continue
		spent+=_start_upgrade(region,b,zone,level,character)
	return spent

static func _start_upgrade(region,b:Dictionary,zone:String,level:int,character:String) -> float:
	var spec:=template(zone,level,character)
	var footprints:Array=_upgraded_footprints(b,spec)
	var area:=0.0
	for polygon in footprints: area+=Geography.polygon_area(polygon)*1000000.0
	var capacity:=capacity_for(zone,spec,area)
	b["upgrade_day"]=region.current_day_key+int(spec.days)
	b["upgrade"]={"zone":zone,"level":spec.level,"type":spec.type,"floors":spec.floors,"footprints":footprints,"housing":capacity.x,"jobs":capacity.y}
	return maxf(1.0,float(capacity.x-b.housing)+float(capacity.y-b.jobs)*0.5)

## From houses to flats the building fills more of its lot.
static func _upgraded_footprints(b:Dictionary,spec:Dictionary) -> Array:
	if int(spec.level)<2 or int(b.get("level",1))>=2: return b.footprints
	var built:=0.0
	for polygon in b.footprints: built+=Geography.polygon_area(polygon)
	for inset in Geometry2D.offset_polygon(b.parcel,-0.003,Geometry2D.JOIN_MITER):
		if Geometry2D.is_polygon_clockwise(inset): continue
		var area:float=Geography.polygon_area(inset)
		# Only where the old building already used much of the lot: a lot cut
		# by road clearance keeps its footprint.
		if area>built and built>=area*0.4: return [inset]
	return b.footprints

static func _finish_upgrade(n,b:Dictionary) -> void:
	var upgrade:Dictionary=b.upgrade
	b.zone=upgrade.zone; b.level=upgrade.level; b.type=upgrade.type; b.floors=upgrade.floors
	# A building grown over its lot paves no parking any more.
	if upgrade.footprints!=b.footprints: b.erase("parking")
	b.footprints=upgrade.footprints; b.housing=upgrade.housing; b.jobs=upgrade.jobs
	b.built_day=int(b.upgrade_day)
	b.erase("upgrade"); b.erase("upgrade_day")
	n.building_geometry_revision+=1
