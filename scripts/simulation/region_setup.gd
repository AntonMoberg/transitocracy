extends RefCounted

const RegionGenerator = preload("res://scripts/simulation/region_generator.gd")
const RoadNetworkGenerator = preload("res://scripts/simulation/road_network_generator.gd")
const AccessibilityCalculator = preload("res://scripts/simulation/accessibility_calculator.gd")
const TripFlowCalculator = preload("res://scripts/simulation/trip_flow_calculator.gd")
const NeighborhoodDynamics = preload("res://scripts/simulation/neighborhood_dynamics.gd")
const RoadPlanner = preload("res://scripts/simulation/road_planner.gd")
const DevelopmentPlanner = preload("res://scripts/simulation/development_planner.gd")
const RoadLand = preload("res://scripts/simulation/road_land.gd")
const MultiScaleTraffic = preload("res://scripts/simulation/multiscale_traffic.gd")
const CalendarClock = preload("res://scripts/simulation/calendar_clock.gd")


static func build(seed_value: int, city_count: int, state_tax_rate: float, progress=null) -> Dictionary:
	if progress!=null: progress.report("Shaping terrain and placing cities")
	var region = RegionGenerator.generate_region(seed_value,progress) if city_count == 32 else RegionGenerator.generate_large_region(seed_value, city_count,progress)
	if not region.generation_errors.is_empty():
		return {"region":region,"flow":null,"traffic_state":null,"clock":CalendarClock.new(),"errors":PackedStringArray(region.generation_errors)}
	RoadNetworkGenerator.generate(region,progress)
	if not region.generation_errors.is_empty():
		return {"region":region,"flow":null,"traffic_state":null,"clock":CalendarClock.new(),"errors":PackedStringArray(region.generation_errors)}
	if progress!=null: progress.report("Preparing land and buildings",region)
	RoadLand.initialize(region)
	preload("res://scripts/simulation/building_inventory.gd").initialize(region)
	region.building_model_version=1
	preload("res://scripts/simulation/street_names.gd").assign(region)
	if progress!=null: progress.report("Finding development opportunities",region)
	DevelopmentPlanner.refresh_candidates(region)
	if progress!=null: progress.report("Preparing simulation",region)
	AccessibilityCalculator.recalculate(region)
	region.jurisdictions[0].income_tax_rate = state_tax_rate
	NeighborhoodDynamics.initialize(region)
	RoadPlanner.refresh_upkeep(region)
	var clock = CalendarClock.new()
	region.current_day_key = floori(float(clock.unix_seconds) / 86400.0)
	var flow = TripFlowCalculator.build(region)
	TripFlowCalculator.populate_day(flow, seed_value, clock.unix_seconds, clock.is_weekend())
	var traffic_state = MultiScaleTraffic.new_day(region, flow, clock.unix_seconds)
	NeighborhoodDynamics.refresh_desirability(region)
	return {"region": region, "flow": flow, "traffic_state": traffic_state, "clock": clock, "errors": region.validation_errors()}
