extends SceneTree
## Gateway layers keep road use close to routing every neighborhood pair when
## the viewed town is routed in detail.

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
		# The game routes the town being viewed per neighborhood (main._sync_traffic_focus).
		var busiest_city: int = region.start_city_id
		# Roads in the viewed town: what the player sees and is graded on.
		var in_town := PackedByteArray()
		in_town.resize(region.road_links.size())
		for index in range(region.road_links.size()):
			var points: PackedVector2Array = region.road_links[index].points
			in_town[index] = 1 if region.city_id_at_point(points[points.size() / 2]) == busiest_city else 0
		var results: Dictionary = {}
		for focus in [SimLayers.ALL_CITIES, SimLayers.NO_FOCUS, busiest_city]:
			MultiScaleTraffic.set_focus(state, focus)
			var vehicle_km := 0.0
			var town_km := 0.0
			var started: int = Time.get_ticks_usec()
			for hour in HOURS:
				MultiScaleTraffic._build_hour(region, flow, state, MultiScaleTraffic.MINUTE, hour)
				for index in range(region.road_links.size()):
					var km: float = (state.cached_links[index].x + state.cached_links[index].y) * region.road_links[index].length_km
					vehicle_km += km
					if in_town[index] == 1:
						town_km += km
			results[focus] = {"vehicle_km": vehicle_km, "town_km": town_km, "ms": float(Time.get_ticks_usec() - started) / 1000.0 / HOURS.size()}
		var reference: float = results[SimLayers.ALL_CITIES].vehicle_km
		_check(reference > 0.0, "seed %d has road traffic" % seed_value)
		for focus in [SimLayers.NO_FOCUS, busiest_city]:
			var ratio: float = results[focus].vehicle_km / maxf(1.0, reference)
			print("seed %d focus %d: vehicle-km %.0f vs %.0f per-neighborhood (%+.1f%%), %.1f ms vs %.1f ms per hour" % [seed_value, focus, results[focus].vehicle_km, reference, (ratio - 1.0) * 100.0, results[focus].ms, results[SimLayers.ALL_CITIES].ms])
			# Towns outside the focus are one gateway each, and trips inside them
			# are only approximated: with a few towns, where most trips stay inside
			# one, the state-wide total runs 30-50% low. It is reported; the viewed
			# town's own roads must match.
			if focus != SimLayers.NO_FOCUS:
				var town_ratio: float = results[focus].town_km / maxf(1.0, results[SimLayers.ALL_CITIES].town_km)
				print("seed %d focus %d: vehicle-km on the town's roads %+.1f%%" % [seed_value, focus, (town_ratio - 1.0) * 100.0])
				_check(absf(town_ratio - 1.0) <= 0.10, "seed %d focus %d keeps the viewed town's vehicle-km within 10%% of per-neighborhood routing" % [seed_value, focus])
			_check(results[focus].ms <= results[SimLayers.ALL_CITIES].ms * 1.25 + 5.0, "seed %d focus %d is not slower than per-neighborhood routing" % [seed_value, focus])
	if failures == 0:
		print("Simulation layer smoke checks passed.")
	quit(1 if failures > 0 else 0)


func _check(condition: bool, description: String) -> void:
	if not condition:
		failures += 1
		push_error(description)
