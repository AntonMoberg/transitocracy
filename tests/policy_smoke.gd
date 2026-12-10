extends SceneTree
## Growth policies (docs/organic_growth_plan.md G5): each of the first five
## policies shows its effect within a game month, and every policy has a
## card with its trade-off.
## - financial district: office land value rises inside it;
## - height limit: no lot inside rises above small apartments;
## - high-rise allowed: the cap rises to towers;
## - transit-oriented development: land near the stop gains value and lots
##   there start upgrading;
## - green belt: enclosed land inside it does not grow.

const Setup = preload("res://scripts/simulation/region_setup.gd")
const Policies = preload("res://scripts/simulation/growth_policies.gd")
const LandValue = preload("res://scripts/simulation/land_value.gd")
const Growth = preload("res://scripts/simulation/growth_director.gd")
const Planner = preload("res://scripts/simulation/development_planner.gd")
const InfillTest = preload("res://tests/infill_growth_smoke.gd")
const DayCalculator = preload("res://scripts/simulation/multiscale_day_calculator.gd")

const DAYS := 30

var errors := PackedStringArray()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var built: Dictionary = Setup.build(8752568, 0.1)
	var region = built.region
	region.dev_mode = true
	var city: int = region.start_city_id
	var core: Array = []
	for neighborhood in region.neighborhoods:
		if neighborhood.city_id == city and neighborhood.initially_developed and neighborhood.buildings.size() > 80:
			core.append(neighborhood)
	core.sort_custom(func(a, b): return a.position_km.distance_to(region.cities[city].center_km) < b.position_km.distance_to(region.cities[city].center_km))
	if core.size() < 3:
		return _finish(["Too few built districts in the start town"])
	for kind in Policies.ORDER:
		var spec: Dictionary = Policies.KINDS[kind]
		if String(spec.get("tradeoff", "")).is_empty() or String(spec.get("effect", "")).is_empty():
			errors.append("%s has no effect or trade-off text" % kind)
	# Financial district: office land value rises.
	var financial_area: Dictionary = Policies.area_at(region, "District", core[0].position_km)
	var office_before: float = LandValue.value_at(region, city, core[0].position_km, "Office")
	if not Policies.add(region, "financial", financial_area).ok:
		return _finish(["Could not add a financial district"])
	var office_after: float = LandValue.value_at(region, city, core[0].position_km, "Office")
	var explained: Dictionary = LandValue.explain(LandValue.sample(region, city, core[0].position_km), "Office")
	print("Financial district: office value %.1f -> %.1f (policy %+.1f)" % [office_before, office_after, explained.policy])
	if office_after < office_before * 1.3 or explained.policy <= 0.0:
		errors.append("A financial district did not raise office value (%.1f -> %.1f)" % [office_before, office_after])
	# Height limit: nothing above level 2 is started inside.
	var limited = core[1]
	Policies.add(region, "height_limit", Policies.area_at(region, "District", limited.position_km))
	var limited_ids: Dictionary = {}
	for b in limited.buildings:
		limited_ids[b.id] = int(b.get("level", 1))
	# High-rise allowed: the cap rises to towers.
	var tall = core[2]
	Policies.add(region, "high_rise", Policies.area_at(region, "District", tall.position_km))
	var tall_cap: int = Policies.level_cap(Policies.at(region, tall.position_km), Policies.default_cap(region, city))
	print("High-rise allowed: cap %d (town default %d)" % [tall_cap, Policies.default_cap(region, city)])
	if tall_cap < 4:
		errors.append("High-rise allowed did not raise the cap to towers")
	# Transit-oriented development around a new tram stop in the core.
	var spot: Vector2 = core[min(3, core.size() - 1)].position_km
	region.transit_stops.append({"id": region.next_transit_stop_id, "mode": "Tram", "point": spot, "city_id": city, "heading": 0.0, "side": 1, "road_class": "Local", "construction": "", "name": "Policy stop"})
	region.next_transit_stop_id += 1
	region.transit_revision += 1
	var homes_before: float = LandValue.value_at(region, city, spot + Vector2(0.1, 0.0))
	var tod: Dictionary = Policies.add(region, "tod", Policies.area_at(region, "Stop radius", spot))
	if not tod.ok:
		return _finish(["Could not add transit-oriented development: %s" % tod.reason])
	var homes_after: float = LandValue.value_at(region, city, spot + Vector2(0.1, 0.0))
	print("Transit-oriented development: homes value %.1f -> %.1f" % [homes_before, homes_after])
	if homes_after <= homes_before:
		errors.append("TOD did not raise homes value near its stop")
	# Green belt over open land, then a road loop around it: nothing grows.
	var frame: Rect2 = InfillTest.frame_open_land(region, city, 0, 1.4)
	var belt: Dictionary = Policies.area_at(region, "Circle", frame.get_center())
	belt.polygon = PackedVector2Array([frame.position - Vector2.ONE * 0.1, Vector2(frame.end.x + 0.1, frame.position.y - 0.1), frame.end + Vector2.ONE * 0.1, Vector2(frame.position.x - 0.1, frame.end.y + 0.1)])
	Policies.add(region, "green_belt", belt)
	Planner.refresh_candidates(region)
	for candidate in region.development_candidates:
		if candidate.has("area_piece") and frame.has_point(candidate.center_km) and int(candidate.neighborhood_id) < 0:
			if Growth.describe(region, candidate) != "Protected by a green belt":
				errors.append("A site in the green belt reads '%s'" % Growth.describe(region, candidate))
				break
	# A game month.
	var flow = built.flow
	var state = built.traffic_state
	for day in range(DAYS):
		var result: Dictionary = DayCalculator.advance_day(region, region.current_day_key + 1, flow, state)
		region = result.region
		flow = result.flow
		state = result.traffic_state
	for neighborhood in region.neighborhoods:
		if neighborhood.city_id == city and not neighborhood.initially_developed and neighborhood.street_layout != null and frame.has_point(neighborhood.position_km):
			errors.append("A district grew inside the green belt")
			break
	limited = region.neighborhoods[limited.id]
	for b in limited.buildings:
		var level: int = int(b.get("upgrade", {}).get("level", b.get("level", 1)))
		if level > maxi(2, int(limited_ids.get(b.id, 0))):
			errors.append("A lot under the height limit is rising to level %d" % level)
			break
	var tod_upgrades := 0
	var tod_polygon: PackedVector2Array = tod.policy.polygon
	for neighborhood in region.neighborhoods:
		if neighborhood.city_id != city:
			continue
		for b in neighborhood.buildings:
			if (b.has("upgrade_day") or int(b.get("built_day", -1)) > 0 and b.state == "Complete" and b.has("level") and int(b.level) >= 2) and Geometry2D.is_point_in_polygon(Rect2(b.parcel[0], Vector2.ZERO).get_center(), tod_polygon):
				tod_upgrades += 1
	print("Within %d days: %d lots near the TOD stop are being or have been rebuilt" % [DAYS, tod_upgrades])
	if tod_upgrades == 0:
		errors.append("No lot near the TOD stop started rebuilding within a month")
	for line in Policies.card(region, tod.policy):
		print("  " + line)
	_finish(errors)


func _finish(found) -> void:
	if found.is_empty():
		print("Policies: PASS")
		quit(0)
		return
	for message in found:
		push_error(message)
	quit(1)
