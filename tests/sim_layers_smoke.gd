extends SceneTree
## Gateway layers keep road use close to routing every neighborhood pair.

const RegionGenerator = preload("res://scripts/simulation/region_generator.gd")
const RoadNetworkGenerator = preload("res://scripts/simulation/road_network_generator.gd")
const AccessibilityCalculator = preload("res://scripts/simulation/accessibility_calculator.gd")
const NeighborhoodDynamics = preload("res://scripts/simulation/neighborhood_dynamics.gd")
const TripFlowCalculator = preload("res://scripts/simulation/trip_flow_calculator.gd")
const MultiScaleTraffic = preload("res://scripts/simulation/multiscale_traffic.gd")
const CalendarClock = preload("res://scripts/simulation/calendar_clock.gd")
const SimLayers = preload("res://scripts/simulation/sim_layers.gd")
const HOURS = [8, 12, 17]
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	for seed_value in [1729, 3819, 7601356]:
		var region = RegionGenerator.generate_region(seed_value)
		RoadNetworkGenerator.generate(region)
		AccessibilityCalculator.recalculate(region)
		NeighborhoodDynamics.initialize(region)
		var clock = CalendarClock.new()
		var flow = TripFlowCalculator.build(region)
		TripFlowCalculator.populate_day(flow, region.generation_seed, clock.unix_seconds, clock.is_weekend())
		var state = MultiScaleTraffic.new_day(region, flow, clock.unix_seconds)
		var busiest_city := 0
		for city in region.cities:
			if city["neighborhood_ids"].size() > region.cities[busiest_city]["neighborhood_ids"].size():
				busiest_city = city["id"]
		var results: Dictionary = {}
		for focus in [SimLayers.ALL_CITIES, SimLayers.NO_FOCUS, busiest_city]:
			MultiScaleTraffic.set_focus(state, focus)
			var vehicle_km := 0.0
			var started: int = Time.get_ticks_usec()
			for hour in HOURS:
				MultiScaleTraffic._build_hour(region, flow, state, MultiScaleTraffic.MINUTE, hour)
				for index in range(region.road_links.size()):
					vehicle_km += (state.cached_links[index].x + state.cached_links[index].y) * region.road_links[index].length_km
			results[focus] = {"vehicle_km": vehicle_km, "ms": float(Time.get_ticks_usec() - started) / 1000.0 / HOURS.size()}
		var reference: float = results[SimLayers.ALL_CITIES].vehicle_km
		_check(reference > 0.0, "seed %d has road traffic" % seed_value)
		for focus in [SimLayers.NO_FOCUS, busiest_city]:
			var ratio: float = results[focus].vehicle_km / maxf(1.0, reference)
			print("seed %d focus %d: vehicle-km %.0f vs %.0f per-neighborhood (%+.1f%%), %.1f ms vs %.1f ms per hour" % [seed_value, focus, results[focus].vehicle_km, reference, (ratio - 1.0) * 100.0, results[focus].ms, results[SimLayers.ALL_CITIES].ms])
			_check(absf(ratio - 1.0) <= 0.10, "seed %d focus %d keeps vehicle-km within 10%% of per-neighborhood routing" % [seed_value, focus])
			_check(results[focus].ms <= results[SimLayers.ALL_CITIES].ms * 1.25 + 5.0, "seed %d focus %d is not slower than per-neighborhood routing" % [seed_value, focus])
	if failures == 0:
		print("Simulation layer smoke checks passed.")
	quit(1 if failures > 0 else 0)


func _check(condition: bool, description: String) -> void:
	if not condition:
		failures += 1
		push_error(description)
