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


static func build(seed_value: int, state_tax_rate: float, progress=null) -> Dictionary:
	if progress!=null: progress.report("Shaping terrain and placing cities")
	var region = RegionGenerator.generate_region(seed_value,progress)
	if not region.generation_errors.is_empty():
		return {"region":region,"flow":null,"traffic_state":null,"clock":CalendarClock.new(),"errors":PackedStringArray(region.generation_errors)}
	var measured_start:=Time.get_ticks_usec()
	RoadNetworkGenerator.generate(region,progress)
	if progress!=null: progress.measure("Town streets",measured_start)
	if not region.generation_errors.is_empty():
		return {"region":region,"flow":null,"traffic_state":null,"clock":CalendarClock.new(),"errors":PackedStringArray(region.generation_errors)}
	if progress!=null: progress.report("Preparing land and buildings",region)
	# Every district's lots front its streets as they finally stand: roads
	# and neighbouring districts laid after it was attached included.
	for neighborhood in region.neighborhoods:
		if neighborhood.street_layout != null:
			preload("res://scripts/simulation/street_network.gd").mark_fronts(region, neighborhood.street_layout)
	measured_start=Time.get_ticks_usec()
	RoadLand.initialize(region)
	if progress!=null: progress.measure("Land reservations",measured_start)
	measured_start=Time.get_ticks_usec()
	preload("res://scripts/simulation/building_inventory.gd").initialize(region)
	if progress!=null: progress.measure("Building inventory",measured_start)
	region.building_model_version=1
	measured_start=Time.get_ticks_usec()
	preload("res://scripts/simulation/street_names.gd").assign(region)
	if progress!=null: progress.measure("Street names",measured_start)
	if progress!=null: progress.report("Finding development opportunities",region)
	# Suggestion countdowns are dated: the calendar starts before them.
	var clock = CalendarClock.new()
	region.current_day_key = floori(float(clock.unix_seconds) / 86400.0)
	measured_start=Time.get_ticks_usec()
	DevelopmentPlanner.refresh_candidates(region)
	if progress!=null: progress.measure("Development suggestions",measured_start)
	if progress!=null: progress.report("Preparing simulation",region)
	measured_start=Time.get_ticks_usec()
	AccessibilityCalculator.recalculate(region)
	if progress!=null: progress.measure("Accessibility",measured_start)
	region.jurisdictions[0].income_tax_rate = state_tax_rate
	measured_start=Time.get_ticks_usec()
	NeighborhoodDynamics.initialize(region)
	if progress!=null: progress.measure("Neighborhood dynamics",measured_start)
	RoadPlanner.refresh_upkeep(region)
	var flow = TripFlowCalculator.build(region)
	TripFlowCalculator.populate_day(flow, seed_value, clock.unix_seconds, clock.is_weekend())
	measured_start=Time.get_ticks_usec()
	var traffic_state = MultiScaleTraffic.new_day(region, flow, clock.unix_seconds)
	if progress!=null: progress.measure("Traffic setup",measured_start)
	NeighborhoodDynamics.refresh_desirability(region)
	return {"region": region, "flow": flow, "traffic_state": traffic_state, "clock": clock, "errors": region.validation_errors()}
