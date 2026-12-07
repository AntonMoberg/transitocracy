extends RefCounted
const Buildings=preload("res://scripts/simulation/building_inventory.gd")
const Geography=preload("res://scripts/simulation/state_geography.gd")
const Land=preload("res://scripts/simulation/road_land.gd")
const Streets=preload("res://scripts/simulation/park_streets.gd")
const Roads=preload("res://scripts/simulation/road_link_data.gd")
const CREATE_PER_HA=100000.0
const UPKEEP_PER_HA=50.0
const AMENITY_RADIUS_KM=.5
const MAX_BONUS=8.0

static func preview(region,selection:Array,remove:bool=false) -> Dictionary:
	var result:Dictionary={"ok":true,"remove":remove,"selection":[],"area_ha":0.0,"cost":0,"upkeep":0.0,"homes":0,"jobs":0,"occupied_homes":0,"occupied_jobs":0,"charges":{},"stamps":{},"reason":""}
	var seen:Dictionary={}
	for address in selection:
		var key:=Vector2i(address)
		if seen.has(key) or key.x<0 or key.x>=region.neighborhoods.size(): continue
		seen[key]=true
		var n=region.neighborhoods[key.x]
		if n.street_layout==null or n.development_plan==null or key.y<0 or key.y>=n.street_layout.blocks.size(): continue
		var block:Dictionary=n.street_layout.blocks[key.y]
		if block.get("demolished",false) or int(block.phase)>n.development_plan.completed_phase: continue
		if remove and block.get("park_kind","")!="Municipal": continue
		if not remove and block.park: continue
		result.selection.append(key)
		result.stamps[key.x]=n.building_geometry_revision
		result.area_ha+=float(block.area_ha)
		var cost:float=0 if remove else float(block.area_ha)*CREATE_PER_HA
		if not remove:
			var occupied:=false
			for b in n.buildings:
				if b.block_id!=key.y: continue
				result.homes+=int(b.housing)
				result.jobs+=int(b.jobs)
				result.occupied_homes+=int(b.occupied_homes)
				result.occupied_jobs+=int(b.occupied_jobs)
				if b.state=="Complete":
					occupied=true
					cost+=int(b.occupied_homes)*maxf(120000,n.assessed_home_value)+int(b.occupied_jobs)*Land.JOB_COMPENSATION
			if occupied: cost+=block.area_ha*(Land.LAND_COST_PER_HA+Land.SITE_COST_PER_HA)
		var owner:int=region.city_jurisdiction_ids[n.city_id]
		result.charges[owner]=int(result.charges.get(owner,0))+roundi(cost)
		result.cost+=roundi(cost)
	if result.selection.is_empty(): result.ok=false; result.reason="Select completed city blocks."; return result
	var overrides:Dictionary={}
	var affected:Array=[]
	for address in result.selection:
		overrides[address]=not remove
		if not affected.has(address.x): affected.append(address.x)
	result["streets_closed"]=0
	result["streets_reopened"]=0
	result["road_upkeep_delta"]=0.0
	for change in Streets.plan_region(region,affected,overrides):
		var n=region.neighborhoods[change.neighborhood_id]
		result.stamps[n.id]=n.building_geometry_revision
		result.streets_closed+=change.close.size()
		result.streets_reopened+=change.reopen.size()
		for id in change.close: result.road_upkeep_delta-=n.street_layout.lengths[id]*Roads.upkeep(Roads.LOCAL)*n.development_plan.installed_multiplier
		for id in change.reopen: result.road_upkeep_delta+=n.street_layout.lengths[id]*Roads.upkeep(Roads.LOCAL)*n.development_plan.installed_multiplier
	result.upkeep=result.area_ha*UPKEEP_PER_HA*(-1 if remove else 1)+result.road_upkeep_delta
	if not region.dev_mode:
		for owner in result.charges:
			if region.jurisdictions[owner].treasury<result.charges[owner]:
				result.ok=false; result.reason="%s needs $%s available."%[region.jurisdictions[owner].name,result.charges[owner]]
	return result

static func commit(region,packet:Dictionary) -> Dictionary:
	for id in packet.get("stamps",{}):
		if id>=region.neighborhoods.size() or region.neighborhoods[id].building_geometry_revision!=packet.stamps[id]: return {"ok":false,"reason":"The selected blocks changed. Review the updated park preview."}
	var checked:=preview(region,packet.selection,packet.remove)
	if not checked.ok: return checked
	if checked.cost>packet.cost: return {"ok":false,"reason":"Park costs changed. Review the updated preview."}
	var changed:Dictionary={}
	var displaced:Dictionary={}
	for address in checked.selection:
		var n=region.neighborhoods[address.x]
		if not changed.has(n.id):
			# Snapshots share immutable layouts; park edits always own a new one.
			n.street_layout=n.street_layout.copy()
			changed[n.id]=true
		var block:Dictionary=n.street_layout.blocks[address.y]
		if not checked.remove:
			if not displaced.has(n.id): displaced[n.id]=Vector2i.ZERO
			for building in n.buildings:
				if building.block_id==address.y: displaced[n.id]+=Vector2i(building.occupied_homes,building.occupied_jobs)
		block.park=not checked.remove
		block["park_kind"]="" if checked.remove else "Municipal"
		block["redevelopment_day"]=region.current_day_key
	for id in Streets.apply_region(region,changed.keys()): changed[id]=true
	for id in changed:
		var n=region.neighborhoods[id]
		var loss:Vector2i=displaced.get(id,Vector2i.ZERO)
		var before:int=n.households
		n.households=maxi(0,n.households-loss.x)
		n.population=roundi(float(n.population)*n.households/maxi(1,before))
		Buildings.set_jobs(n,maxi(0,n.jobs-loss.y))
		Buildings.rebuild(region,n,false,true)
	if not region.dev_mode:
		for owner in checked.charges: region.jurisdictions[owner].treasury-=checked.charges[owner]
	preload("res://scripts/simulation/road_planner.gd").refresh_upkeep(region)
	return {"ok":true,"reason":"Park removed; zoning can redevelop." if checked.remove else "Municipal park created.","blocks":checked.selection.size()}

static func refresh_upkeep(region) -> void:
	for area in region.jurisdictions: area.daily_park_upkeep=0.0
	for n in region.neighborhoods:
		if n.street_layout==null or n.development_plan==null: continue
		var owner=region.jurisdictions[region.city_jurisdiction_ids[n.city_id]]
		for block in n.street_layout.blocks:
			if block.get("park_kind","")=="Municipal" and not block.get("demolished",false) and int(block.phase)<=n.development_plan.completed_phase: owner.daily_park_upkeep+=block.area_ha*UPKEEP_PER_HA

## Park bonuses only change when parks, demolitions or built phases change, so the
## result is cached on the region under a cheap signature of those inputs.
static func bonuses(region) -> Dictionary:
	var signature:=_signature(region)
	var cached:Dictionary=region.get_meta("park_bonus_cache",{})
	if cached.get("signature",-1)==signature: return cached.result
	var result:=_compute_bonuses(region)
	region.set_meta("park_bonus_cache",{"signature":signature,"result":result})
	return result


static func _signature(region) -> int:
	var parts:=PackedInt64Array()
	for n in region.neighborhoods:
		if n.street_layout==null or n.development_plan==null: continue
		var parks:=0
		for block in n.street_layout.blocks:
			if block.park: parks+=1
			if block.get("park_kind","")=="Municipal" and not block.get("demolished",false): parks+=1000+int(block.phase)
		parts.append(n.id); parts.append(n.street_layout.blocks.size()); parts.append(n.development_plan.completed_phase); parts.append(parks)
	return hash(parts)


static func _compute_bonuses(region) -> Dictionary:
	var index:Dictionary={}
	for n in region.neighborhoods:
		if n.street_layout==null or n.development_plan==null: continue
		for block in n.street_layout.blocks:
			if block.get("park_kind","")!="Municipal" or block.get("demolished",false) or int(block.phase)>n.development_plan.completed_phase: continue
			var rect:=Geography._bounds(block.polygon)
			var center:=rect.get_center()
			var first:=Vector2i(((rect.position-Vector2.ONE*AMENITY_RADIUS_KM)/AMENITY_RADIUS_KM).floor())
			var last:=Vector2i(((rect.end+Vector2.ONE*AMENITY_RADIUS_KM)/AMENITY_RADIUS_KM).floor())
			for y in range(first.y,last.y+1):
				for x in range(first.x,last.x+1):
					var key:=Vector2i(x,y)
					if not index.has(key): index[key]=[]
					index[key].append({"point":center,"area":block.area_ha,"polygon":block.polygon})
	var result:Dictionary={}
	for n in region.neighborhoods:
		var weight:=0.0
		var benefit:=0.0
		if n.street_layout==null or n.development_plan==null: continue
		for block in n.street_layout.blocks:
			if block.park: continue
			var point:=Geography._bounds(block.polygon).get_center()
			var exposure:=0.0
			for park in index.get(Vector2i((point/AMENITY_RADIUS_KM).floor()),[]):
				var distance:=INF
				for i in range(park.polygon.size()): distance=minf(distance,point.distance_to(Geometry2D.get_closest_point_to_segment(point,park.polygon[i],park.polygon[(i+1)%park.polygon.size()])))
				exposure+=park.area*.5*clampf(1-distance/AMENITY_RADIUS_KM,0,1)
			benefit+=minf(1,exposure)*block.area_ha
			weight+=block.area_ha
		result[n.id]=MAX_BONUS*benefit/maxf(.001,weight)
	return result
