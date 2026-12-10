extends SceneTree
## City fiscal policy: destination costs divert shopping and social trips, and
## queued policies take effect on time (fees at the next quarter-hour, taxes
## at midnight).

const TestWorld = preload("res://tests/test_world.gd")
const FiscalCalculator = preload("res://scripts/simulation/fiscal_calculator.gd")
const TripFlowCalculator = preload("res://scripts/simulation/trip_flow_calculator.gd")
const CalendarClock = preload("res://scripts/simulation/calendar_clock.gd")

var failures := 0


func _initialize() -> void:
	var region = TestWorld.build(1729).region
	var start: int = region.start_city_id
	var home = region.neighborhoods[region.cities[start]["neighborhood_ids"][0]]
	var city = region.jurisdiction_for_neighborhood(home.id, "City")
	var district = region.jurisdiction_for_neighborhood(home.id, "Neighborhood")
	_check(city.id == region.city_jurisdiction_ids[start] and district.id == home.jurisdiction_id, "jurisdiction lookup must find the home city and district")
	# Destination costs (sales tax and parking fees, one term in the trip
	# model) divert shoppers and visitors: a district parking fee differs
	# between districts of one town.
	var before_profile = TripFlowCalculator.build(region)
	var other: int = region.cities[start]["neighborhood_ids"][1]
	district.parking_fee = 25.0
	var after_profile = TripFlowCalculator.build(region)
	_check(after_profile.weekday_shopping_od[other][home.id] < before_profile.weekday_shopping_od[other][home.id], "a higher destination cost must divert some shopping visits")
	_check(after_profile.weekday_social_od[other][home.id] < before_profile.weekday_social_od[other][home.id], "destination parking must reduce social attraction")
	var clock = CalendarClock.new()
	var initial_rate: float = city.income_tax_rate
	var tax_time: int = FiscalCalculator.queue_policy(region, city.id, "income_tax_rate", initial_rate + 0.01, clock.unix_seconds)
	var fee_time: int = FiscalCalculator.queue_policy(region, city.id, "congestion_fee", 12.0, clock.unix_seconds)
	_check(tax_time % 86400 == 0 and fee_time % 900 == 0 and fee_time < tax_time, "taxes must start at midnight and fees at the next quarter-hour")
	FiscalCalculator.apply_due_policies(region, fee_time)
	_check(is_equal_approx(city.income_tax_rate, initial_rate) and is_equal_approx(city.congestion_fee, 12.0), "quarter-hour policy application must leave tomorrow's tax unchanged")
	FiscalCalculator.apply_due_policies(region, tax_time)
	_check(is_equal_approx(city.income_tax_rate, initial_rate + 0.01), "a tax change must apply at midnight")
	if failures == 0:
		print("City fiscal smoke checks passed.")
	quit(1 if failures > 0 else 0)


func _check(condition: bool, description: String) -> void:
	if not condition:
		failures += 1
		push_error(description)
