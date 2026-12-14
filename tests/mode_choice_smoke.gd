extends SceneTree
## Mode choice behaves sensibly and splits trips like a mid-sized, car-owning city.

const ModeChoice = preload("res://scripts/simulation/mode_choice.gd")
const RegionGenerator = preload("res://scripts/simulation/region_generator.gd")
const AccessibilityCalculator = preload("res://scripts/simulation/accessibility_calculator.gd")
const TripFlowCalculator = preload("res://scripts/simulation/trip_flow_calculator.gd")
const AreaSummaries = preload("res://scripts/game/area_summaries.gd")
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var previous_car := -1.0
	for step in range(0, 61):
		var distance: float = step * 0.5
		var split: Vector3 = ModeChoice.shares(distance)
		_check(is_equal_approx(split.x + split.y + split.z, 1.0), "shares sum to one at %.1f km" % distance)
		_check(split.x >= previous_car - 0.001, "car share does not fall with distance (%.1f km)" % distance)
		previous_car = split.x
	for distance in [0.5, 1.0, 2.0]:
		var split: Vector3 = ModeChoice.shares(distance)
		print("%.1f km: car %.2f, transit %.2f, walk/bike %.2f" % [distance, split.x, split.y, split.z])
		_check(split.x > 0.65 and split.x < 0.85, "without transit most trips within town are driven (%.2f at %.1f km)" % [split.x, distance])
		_check(split.y == 0.0, "nobody rides transit before a line is built (%.1f km)" % distance)
		_check(split.z > 0.15, "some short trips are walked or cycled (%.2f at %.1f km)" % [split.z, distance])
	_check(ModeChoice.car_share(15.0) > 0.9, "long trips are nearly all driven")
	_check(ModeChoice.car_share(8.0, 6.0) < ModeChoice.car_share(8.0) - 0.05, "parking fees reduce driving")
	var bus: Vector3 = ModeChoice.shares(2.0, 0.0, 18.0)
	print("2 km with an 18-minute line: car %.2f, transit %.2f, walk/bike %.2f" % [bus.x, bus.y, bus.z])
	_check(bus.y > 0.12 and bus.x < ModeChoice.car_share(2.0) - 0.08, "a line takes cars off the road")
	_check(ModeChoice.shares(2.0, 0.0, 12.0).y > bus.y * 1.1, "quicker service attracts riders")

	# Over real daily flows every area's figures add up.
	for seed_value in [1729, 3819, 7601356]:
		var region = RegionGenerator.generate_region(seed_value)
		AccessibilityCalculator.recalculate(region)
		var flow = TripFlowCalculator.build(region)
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
