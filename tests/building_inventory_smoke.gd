extends SceneTree
const Inventory=preload("res://scripts/simulation/building_inventory.gd")
const Region=preload("res://scripts/simulation/region_data.gd")
const Neighborhood=preload("res://scripts/simulation/neighborhood_data.gd")
const Layout=preload("res://scripts/simulation/street_layout.gd")
const Plan=preload("res://scripts/simulation/development_plan.gd")
const Snapshot=preload("res://scripts/simulation/region_snapshot.gd")
var errors:Array[String]=[]
func _initialize() -> void:
	var region=Region.new()
	region.cities.append({"center_km":Vector2.ZERO})
	var n=Neighborhood.new()
	n.id=0; n.city_id=0; n.development_approved=true; n.desirability=58
	n.character_profile="Fine Grain"
	n.zone_shares={"Residential":100,"Commercial":0,"Mixed":0,"Office":0,"Industry":0}
	n.zone_density={"Residential":1,"Commercial":1,"Mixed":1,"Office":1,"Industry":1}
	n.development_plan=Plan.new(); n.development_plan.completed_phase=3
	n.street_layout=Layout.new()
	# A row-house block: shallow enough (70 m) for lots no deeper than a house
	# and its yard.
	n.street_layout.bounds=Rect2(0,0,.16,.07)
	n.street_layout.blocks=[{"polygon":PackedVector2Array([Vector2.ZERO,Vector2(.16,0),Vector2(.16,.07),Vector2(0,.07)]),"seed":42,"park":false,"phase":1}]
	region.neighborhoods.append(n)
	Inventory.rebuild(region,n)
	_check(not n.buildings.is_empty() and n.housing_capacity==0,"planned buildings are not completed capacity")
	for b in n.buildings:
		if b.type=="Apartment":
			# A small apartment building closing an end of the block.
			_check(b.housing>1 and b.floors>2,"a row-house block's end apartments have several homes and floors")
			for polygon in b.footprints:
				var box:=Inventory.Geography._bounds(polygon)
				_check(minf(box.size.x,box.size.y)>=.0149 and maxf(box.size.x,box.size.y)<=.04,"end apartments are small buildings")
			continue
		_check(b.housing==1 and b.floors==2,"row house has one home and two floors")
		for polygon in b.footprints:
			var box:=Inventory.Geography._bounds(polygon)
			# Depth runs away from the lot's street: across the block for the
			# long rows, along it for end lots facing the cross street.
			var depth:float=maxf(box.size.x,box.size.y)
			_check(depth<=.0201 and depth>=.0149,"row-house depth is 15–20 m")
	# No lone house at a block end: every end is built as rows, apartments
	# or left to the long rows, across many blocks.
	var Parcels=load("res://scripts/simulation/parcel_geometry.gd")
	var styles:={}
	for block_seed in range(40):
		var block:Dictionary={"polygon":PackedVector2Array([Vector2.ZERO,Vector2(.16,0),Vector2(.16,.07),Vector2(0,.07)]),"seed":block_seed,"park":false,"phase":1}
		for parcel in Parcels.parcels(block,"Residential",1):
			var built:=0.0
			for polygon in parcel.buildings: built+=Inventory.Geography.polygon_area(polygon)
			# A row house or end apartment fills its lot's width; a lone
			# house in the middle of a wide end lot covers a fifth of it.
			if not parcel.buildings.is_empty():
				_check(built>=Inventory.Geography.polygon_area(parcel.polygon)*.35,"no freestanding house at a row-house block's end")
			if parcel.get("level_up",0)>0: styles["flats"]=true
		styles[Parcels.parcels(block,"Residential",1).size()]=true
	_check(styles.has("flats") and styles.size()>=3,"row-house block ends vary: rows, apartments or open")
	Inventory.advance_day(region,n,true)
	_check(not n.buildings.any(func(b):return b.state!="Planned"),"nothing starts without the town's growth allowance")
	Inventory.advance_day(region,n,true,1000.0)
	_check(n.buildings.any(func(b):return b.state=="Constructing"),"empty serviced districts can start construction")
	_check(n.housing_capacity==0,"construction does not add capacity early")
	region.current_day_key=7
	Inventory.advance_day(region,n,true,1000.0)
	_check(n.housing_capacity>0,"completed buildings supply capacity")
	n.households=mini(2,n.housing_capacity)
	Inventory.allocate_occupancy(n)
	var occupied:=0
	for b in n.buildings: occupied+=b.occupied_homes
	_check(occupied==n.households,"building occupancy sums to neighborhood occupancy")
	var revision:int=n.building_geometry_revision
	n.households=0; Inventory.allocate_occupancy(n)
	_check(revision==n.building_geometry_revision,"vacancy changes do not rebuild map geometry")
	var capacity:int=n.housing_capacity
	var completed:Array=n.buildings.filter(func(b):return b.state=="Complete")
	n.zone_density.Residential=2
	Inventory.rebuild(region,n)
	_check(n.housing_capacity==capacity,"rezoning does not create capacity or demolish completed houses")
	for b in completed:
		_check(n.buildings.any(func(other):return other.id==b.id and other.footprints==b.footprints and other.state=="Complete"),"rezoning preserves existing footprints")
	var copy=Snapshot.copy_region(region)
	copy.neighborhoods[0].buildings[0].state="Planned"
	_check(n.buildings[0].state!="Planned","snapshots detach mutable building state")
	var mask:=PackedVector2Array([Vector2(0,0),Vector2(.16,0),Vector2(.16,.012),Vector2(0,.012)])
	for b in Inventory.generate(n,null,[mask]):
		for polygon in b.footprints: _check(not Inventory.overlaps(polygon,[mask]),"buildings exclude road clearance")
	var mixed:Dictionary={"Residential":0,"Commercial":0,"Mixed":100,"Office":0,"Industry":0}
	for b in Inventory.generate(n,null,[],mixed):
		var area:=0.0
		for polygon in b.footprints: area+=Inventory.Geography.polygon_area(polygon)*1000000.0
		_check(b.housing==floori(area*(b.floors-1)*.8/80.0) and b.jobs==floori(area*.8/20.0),"mixed-use ground-floor jobs and upstairs housing use floor area")
	n.street_layout.nodes=PackedVector2Array([Vector2.ZERO,Vector2(.16,0),Vector2(0,.07),Vector2(.16,.07)])
	n.street_layout.edges=PackedVector2Array([Vector2(0,1),Vector2(2,3)])
	n.street_layout.phases=PackedInt32Array([1,2])
	n.street_layout.classes=PackedStringArray(["Local","Local"])
	n.street_layout.blocks[0].phase=1
	var frontage:=Inventory.generate(n)
	_check(frontage.any(func(b):return b.phase==1) and frontage.any(func(b):return b.phase==2),"construction follows each building's frontage street")
	# A block 110 m deep is too deep for row houses: its homes are detached
	# houses, each with side yards on its own lot.
	var deep:={"polygon":PackedVector2Array([Vector2.ZERO,Vector2(.16,0),Vector2(.16,.11),Vector2(0,.11)]),"seed":42,"park":false,"phase":1}
	var detached_houses:=0
	var deep_parcels:=preload("res://scripts/simulation/parcel_geometry.gd").parcels(deep,"Residential",1,"Fine Grain")
	for parcel in deep_parcels:
		for polygon in parcel.buildings:
			var lot_box:=Inventory.Geography._bounds(parcel.polygon)
			var house_box:=Inventory.Geography._bounds(polygon)
			if minf(house_box.size.x,house_box.size.y)<minf(lot_box.size.x,lot_box.size.y)-.002: detached_houses+=1
	_check(not deep_parcels.is_empty() and detached_houses*2>=deep_parcels.size(),"deep blocks hold detached houses, not rows")
	n.street_layout.blocks[0].phase=2
	_check(Inventory.generate(n).all(func(b):return b.phase==2),"no building opens before its block's growth step")
	# Independent inventories must retain identical seeded geometry/capacity.
	var many=Snapshot.copy_region(region)
	for i in range(4):
		var road=preload("res://scripts/simulation/road_link_data.gd").new()
		road.id=i
		road.road_class="Arterial"
		road.points=PackedVector2Array([Vector2(-2,i*.07),Vector2(2,i*.07)]) if i<3 else PackedVector2Array([Vector2(10,10),Vector2(20,20)])
		many.road_links.append(road)
	var index=preload("res://scripts/simulation/street_spatial_index.gd").cache(many)
	_check(Inventory.masks_for(many,n.street_layout)==Inventory.masks_for(many,n.street_layout,index),"indexed road masks match exhaustive clearance, including nearby and distant roads")
	for i in range(1,8):
		var detached=Snapshot.copy_region(many).neighborhoods[0]
		detached.id=i
		many.neighborhoods.append(detached)
	var serial=Snapshot.copy_region(many)
	Inventory.initialize(serial,false)
	Inventory.initialize(many,true)
	for i in range(many.neighborhoods.size()):
		_check(many.neighborhoods[i].buildings==serial.neighborhoods[i].buildings,"parallel building geometry and occupancy match serial generation")
		_check(many.neighborhoods[i].housing_capacity==serial.neighborhoods[i].housing_capacity,"parallel building capacity matches serial generation")
	print("Building inventory: ","PASS" if errors.is_empty() else errors)
	quit(0 if errors.is_empty() else 1)
func _check(value:bool,message:String) -> void:
	if not value: errors.append(message)
