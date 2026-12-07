extends SceneTree
## Mode choice behaves sensibly and keeps car demand close to the previous fixed curve.

const ModeChoice = preload("res://scripts/simulation/mode_choice.gd")
const RegionGenerator = preload("res://scripts/simulation/region_generator.gd")
const AccessibilityCalculator = preload("res://scripts/simulation/accessibility_calculator.gd")
const TripFlowCalculator = preload("res://scripts/simulation/trip_flow_calculator.gd")
const AreaSummaries = preload("res://scripts/game/area_summaries.gd")
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _old_share(distance: float) -> float:
	return clampf(0.20 + 0.035 * distance, 0.20, 0.90)


func _run() -> void:
	var previous_car := -1.0
	for step in range(0, 61):
		var distance: float = step * 0.5
		var split: Vector3 = ModeChoice.shares(distance)
		_check(is_equal_approx(split.x + split.y + split.z, 1.0), "shares sum to one at %.1f km" % distance)
		_check(split.x >= previous_car - 0.001, "car share does not fall with distance (%.1f km)" % distance)
		previous_car = split.x
		var tolerance: float = 0.05
		_check(absf(split.x - _old_share(distance)) <= tolerance, "car share at %.1f km stays near the previous curve (%.2f vs %.2f)" % [distance, split.x, _old_share(distance)])
	_check(ModeChoice.shares(1.0).z > 0.6, "short trips are mostly walked or cycled")
	_check(ModeChoice.shares(30.0).y > 0.05, "long trips keep some transit riders")
	_check(ModeChoice.car_share(8.0, 6.0) < ModeChoice.car_share(8.0) - 0.05, "parking fees reduce driving")
	_check(ModeChoice.shares(8.0, 0.0, 0.0).y == 0.0, "no service means no transit trips")
	_check(ModeChoice.shares(8.0, 0.0, 4.0).y > ModeChoice.shares(8.0).y * 1.2, "more frequent service attracts riders")

	# Total car demand over real daily flows stays within 10% of the previous model.
	for seed_value in [1729, 3819, 7601356]:
		var region = RegionGenerator.generate_region(seed_value)
		AccessibilityCalculator.recalculate(region)
		var flow = TripFlowCalculator.build(region)
		var old_cars := 0.0
		var new_cars := 0.0
		var fees: PackedFloat32Array = ModeChoice.parking_fees_by_neighborhood(region)
		for origin in range(flow.daily_work_od.size()):
			for destination in range(flow.daily_work_od[origin].size()):
				if origin == destination:
					continue
				var vehicles: float = flow.daily_work_od[origin][destination] / 1.2 + flow.weekday_shopping_od[origin][destination] / 1.5 + flow.weekday_social_od[origin][destination] / 1.8
				if vehicles <= 0.0:
					continue
				var distance: float = region.neighborhoods[origin].position_km.distance_to(region.neighborhoods[destination].position_km)
				old_cars += vehicles * _old_share(distance)
				new_cars += vehicles * ModeChoice.car_share(distance, fees[destination])
		_check(old_cars > 0.0, "seed %d has trips" % seed_value)
		var ratio: float = new_cars / maxf(1.0, old_cars)
		print("seed %d: car demand %.0f -> %.0f (%.1f%%)" % [seed_value, old_cars, new_cars, (ratio - 1.0) * 100.0])
		_check(absf(ratio - 1.0) <= 0.10, "seed %d car demand within 10%% of the previous model" % seed_value)
		var summaries = AreaSummaries.new()
		summaries.record(region, flow, null, 0)
		var state: Dictionary = summaries.figures_for(0)
		_check(is_equal_approx(state.car_share + state.transit_share + state.active_share, 1.0), "state mode shares sum to one")
		_check(state.commute_minutes > 0.0 and state.population > 0, "state summary has a commute and population")
		var city_population := 0
		for city_id in region.city_jurisdiction_ids:
			city_population += int(summaries.figures_for(city_id).population)
		_check(city_population == int(state.population), "city figures roll up to the state")
	if failures == 0:
		print("Mode choice smoke checks passed.")
	quit(1 if failures > 0 else 0)


func _check(condition: bool, description: String) -> void:
	if not condition:
		failures += 1
		push_error(description)
