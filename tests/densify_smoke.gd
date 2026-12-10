extends SceneTree
## Lots that densify (docs/organic_growth_plan.md G3): without player input,
## the start town's built-up districts rebuild lots one level up where land
## is worth it, so the core goes from houses and rows towards apartments
## over months; two months already show it. Capacity follows the buildings, and residents follow
## capacity.

const TestWorld = preload("res://tests/test_world.gd")
const DayCalculator = preload("res://scripts/simulation/multiscale_day_calculator.gd")

const DAYS := 60

var errors := PackedStringArray()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var built: Dictionary = TestWorld.build(8752568)
	var region = built.region
	var city: int = region.start_city_id
	var before: Dictionary = _levels(region, city)
	var before_homes: int = _homes(region, city)
	print("Day 0: levels %s, %d homes, blocks %s" % [before, before_homes, _fabrics(region, city)])
	var flow = built.flow
	var state = built.traffic_state
	var started: int = Time.get_ticks_msec()
	for day in range(1, DAYS + 1):
		var result: Dictionary = DayCalculator.advance_day(region, region.current_day_key + 1, flow, state)
		region = result.region
		flow = result.flow
		state = result.traffic_state
		if day % 60 == 0:
			print("Day %d: levels %s, %d homes, %d households, blocks %s" % [day, _levels(region, city), _homes(region, city), _households(region, city), _fabrics(region, city)])
	print("%d days in %d ms" % [DAYS, Time.get_ticks_msec() - started])
	var after: Dictionary = _levels(region, city)
	var upgraded := 0
	for level in after:
		if int(level) >= 2:
			upgraded += int(after[level]) - int(before.get(level, 0))
	if upgraded < 20:
		errors.append("Only %d more lots stand at level 2 or above after %d days" % [upgraded, DAYS])
	if _homes(region, city) <= before_homes:
		errors.append("Densifying added no homes (%d -> %d)" % [before_homes, _homes(region, city)])
	for neighborhood in region.neighborhoods:
		if neighborhood.city_id != city or neighborhood.street_layout == null:
			continue
		var homes := 0
		for b in neighborhood.buildings:
			if b.state == "Complete":
				homes += b.housing
		if homes != neighborhood.housing_capacity:
			errors.append("%s: capacity %d differs from its buildings' %d" % [neighborhood.name, neighborhood.housing_capacity, homes])
			break
	_finish(errors)


static func _levels(region, city: int) -> Dictionary:
	var counts: Dictionary = {}
	for neighborhood in region.neighborhoods:
		if neighborhood.city_id != city or not neighborhood.initially_developed:
			continue
		for b in neighborhood.buildings:
			if b.state == "Complete":
				var level: int = int(b.get("level", 1))
				counts[level] = int(counts.get(level, 0)) + 1
	return counts


## Blocks by fabric (docs/city_fabric_plan.md).
static func _fabrics(region, city: int) -> Dictionary:
	var counts: Dictionary = {}
	for neighborhood in region.neighborhoods:
		if neighborhood.city_id != city or neighborhood.street_layout == null:
			continue
		for block in neighborhood.street_layout.blocks:
			if not block.park and block.has("fabric"):
				counts[block.fabric] = int(counts.get(block.fabric, 0)) + 1
	return counts


static func _homes(region, city: int) -> int:
	var total := 0
	for neighborhood in region.neighborhoods:
		if neighborhood.city_id == city:
			total += neighborhood.housing_capacity
	return total


static func _households(region, city: int) -> int:
	var total := 0
	for neighborhood in region.neighborhoods:
		if neighborhood.city_id == city:
			total += neighborhood.households
	return total


func _finish(found) -> void:
	if found.is_empty():
		print("Densify: PASS")
		quit(0)
		return
	for message in found:
		push_error(message)
	quit(1)
