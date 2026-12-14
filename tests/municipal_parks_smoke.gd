extends SceneTree
const Parks=preload("res://scripts/simulation/municipal_parks.gd")
const Region=preload("res://scripts/simulation/region_data.gd")
const Neighborhood=preload("res://scripts/simulation/neighborhood_data.gd")
const Jurisdiction=preload("res://scripts/simulation/jurisdiction_data.gd")
const Layout=preload("res://scripts/simulation/street_layout.gd")
const Plan=preload("res://scripts/simulation/development_plan.gd")
const Buildings=preload("res://scripts/simulation/building_inventory.gd")
const Water=preload("res://scripts/simulation/water_exclusions.gd")
const Snapshot=preload("res://scripts/simulation/region_snapshot.gd")
var errors:Array[String]=[]
func _initialize() -> void:
	var region=Region.new()
	var city=Jurisdiction.new()
	city.id=0; city.kind="City"; city.name="Test city"; city.treasury=100000000
	region.jurisdictions.append(city); region.city_jurisdiction_ids.append(0)
	region.cities.append({"id": 0, "name": "Test city", "center_km": Vector2(.25, .05), "neighborhood_ids": [0]})
	var n=Neighborhood.new()
	n.zone_shares={"Residential":100,"Commercial":0,"Office":0,"Mixed":0,"Industry":0}
	n.zone_density={"Residential":0,"Commercial":0,"Office":0,"Mixed":0,"Industry":0}
	n.character_profile="Fine grain"
	n.id=0; n.city_id=0; n.initially_developed=true; n.development_approved=true
	n.street_layout=Layout.new(); n.street_layout.bounds=Rect2(0,0,.5,.1)
	n.development_plan=Plan.new(); n.development_plan.completed_phase=3
	for i in range(2): n.street_layout.blocks.append({"polygon":Water.rectangle(Rect2(i*.3,0,.2,.1)),"phase":2,"seed":i*17,"park":false,"fringe":false,"area_ha":2.0})
	region.neighborhoods.append(n)
	Buildings.rebuild(region,n,true)
	n.households=n.housing_capacity; n.population=n.households*2; n.jobs=n.job_capacity
	Buildings.allocate_occupancy(n)
	var before=Snapshot.copy_region(region)
	var selection:Array=[Vector2i(0,0),Vector2i(0,0)]
	var packet:=Parks.preview(region,selection)
	_check(packet.ok and packet.selection.size()==1 and packet.occupied_homes>0,"Park preview did not deduplicate or count displacement")
	var old_homes:int=n.households
	var old_treasury:float=city.treasury
	city.treasury=0
	_check(not Parks.commit(region,packet).ok,"Park transaction ignored city funding")
	_check(not n.street_layout.blocks[0].park,"Failed transaction changed the layout")
	city.treasury=old_treasury
	_check(Parks.commit(region,packet).ok,"Park creation failed")
	_check(n.street_layout!=before.neighborhoods[0].street_layout and not before.neighborhoods[0].street_layout.blocks[0].park,"Park edit mutated a worker snapshot")
	_check(n.households==old_homes-packet.occupied_homes,"Park creation retained displaced occupants")
	_check(not n.buildings.any(func(b):return b.block_id==0),"Park retained completed buildings")
	_check(city.treasury==old_treasury-packet.cost and city.daily_park_upkeep==100 and city.daily_net()==-100,"Park charge or daily upkeep is incorrect")
	var bonus:Dictionary=Parks.bonuses(region)
	_check(bonus[0]>0 and bonus[0]<=8,"Park amenity missing or unbounded")
	var copied=Snapshot.copy_region(region)
	_check(copied.jurisdictions[0].daily_park_upkeep==100,"Snapshot lost park upkeep")
	var remove:=Parks.preview(region,[Vector2i(0,0)],true)
	var balance:float=city.treasury
	var occupants:int=n.households
	_check(Parks.commit(region,remove).ok,"Park removal failed")
	_check(city.treasury==balance and city.daily_park_upkeep==0,"Park removal refunded cost or retained upkeep")
	_check(n.households==occupants and n.buildings.any(func(b):return b.block_id==0 and b.state=="Planned"),"Returned zoning instantly filled with residents or skipped redevelopment")
	print("Municipal park preview, funding, displacement, snapshots, amenity and removal: ","PASS" if errors.is_empty() else errors)
	quit(0 if errors.is_empty() else 1)
func _check(ok:bool,message:String) -> void:
	if not ok: errors.append(message); push_error(message)
