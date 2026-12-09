extends RefCounted
## Growth director (docs/organic_growth_plan.md G4). Land enclosed by roads
## is split into growth sites. A town with demand (few empty homes or
## workplaces) starts growing on its best-valued site by itself, as long as
## it has money for the streets and not too many districts still growing.
## There is nothing to approve, pause or reject: the player steers growth
## with roads, transit and (G5) policies.

const LandValue = preload("res://scripts/simulation/land_value.gd")
const Policies = preload("res://scripts/simulation/growth_policies.gd")

## Whether towns start districts on land enclosed by roads by themselves.
const AUTO_DISTRICTS = false
const MAX_ACTIVE_PER_CITY = 2
## A city has demand while fewer than this share of homes or jobs are empty.
const VACANCY_TRIGGER = 0.12
## How much more empty housing a desirable town tolerates before it stops
## growing (times its relative desirability above neutral).
const DESIRABILITY_SLACK = 0.6
const NEUTRAL_DESIRABILITY = 58.0
## A town with demand builds about this share of its households in new
## capacity per day (scaled by desirability), and at least MIN_DAILY_GROWTH.
const DAILY_GROWTH_SHARE = 0.006
const MIN_DAILY_GROWTH = 4.0



## What a growth site is waiting for, for the UI.
static func describe(region, candidate: Dictionary) -> String:
	var city_id: int = int(candidate["city_id"])
	if int(candidate["neighborhood_id"]) >= 0:
		var neighborhood = region.neighborhoods[int(candidate["neighborhood_id"])]
		return neighborhood.development_plan.status if neighborhood.development_plan != null else "Growing"
	if int(candidate["frontage_link_id"]) < 0:
		return "Needs a road to grow"
	if Policies.has_flag(Policies.at(region, candidate["center_km"]), "no_growth"):
		return "Protected by a green belt"
	if _active_projects(region, city_id) >= MAX_ACTIVE_PER_CITY:
		return "Grows after the districts now growing"
	if not _has_demand(region, city_id):
		return "Waiting for demand"
	if not region.dev_mode and region.jurisdictions[region.city_jurisdiction_ids[city_id]].treasury < candidate["layout"].total_cost():
		return "Waiting for funds"
	return "Grows next"


## Start growing on the best site of each town with demand. Returns true
## when a district was started; its city is added to changed_city_ids.
## With placed districts (DistrictTemplates) the player decides where new
## districts go, so towns no longer start any by themselves.
static func advance_day(region, _day_key: int, changed_city_ids: Array[int]) -> bool:
	if not AUTO_DISTRICTS:
		return false
	var by_city: Dictionary = {}
	for candidate in region.development_candidates:
		if int(candidate["neighborhood_id"]) >= 0 or not candidate.has("area_piece") or int(candidate["frontage_link_id"]) < 0:
			continue
		if not region.growth_policies.is_empty() and Policies.has_flag(Policies.at(region, candidate["center_km"]), "no_growth"):
			continue
		var city_id: int = int(candidate["city_id"])
		if not by_city.has(city_id):
			by_city[city_id] = []
		by_city[city_id].append(candidate)
	var started := false
	for city_id in by_city:
		if _active_projects(region, city_id) >= MAX_ACTIVE_PER_CITY or not _has_demand(region, city_id):
			continue
		var due: Array = by_city[city_id]
		# The best land goes first (G2): priority plus land value.
		var worth: Dictionary = {}
		for candidate in due:
			worth[candidate["key"]] = float(candidate.get("priority", 0.0)) + LandValue.value_at(region, city_id, candidate["center_km"]) / 100.0
		due.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			if not is_equal_approx(float(worth[a["key"]]), float(worth[b["key"]])):
				return float(worth[a["key"]]) > float(worth[b["key"]])
			return String(a["key"]) < String(b["key"]))
		for candidate in due:
			var id: int = int(region.development_candidate_keys.get(candidate["key"], -1))
			if id < 0:
				continue
			var outcome: Dictionary = load("res://scripts/simulation/development_planner.gd").start_growth(region, id)
			if outcome.get("ok", false):
				started = true
				if not changed_city_ids.has(city_id):
					changed_city_ids.append(city_id)
				break
	return started


## How much a town builds today, in capacity units (a home, or two jobs):
## a share of its households, more for a desirable town, none without demand.
## Districts with planned buildings in open steps share it.
static func growth_budgets(region) -> Dictionary:
	var households: Dictionary = {}
	var weighted: Dictionary = {}
	for neighborhood in region.neighborhoods:
		if neighborhood.development_state == "Dormant":
			continue
		households[neighborhood.city_id] = int(households.get(neighborhood.city_id, 0)) + neighborhood.households
		weighted[neighborhood.city_id] = float(weighted.get(neighborhood.city_id, 0.0)) + neighborhood.desirability * float(neighborhood.households)
	var budgets: Dictionary = {}
	for city_id in households:
		if not _has_demand(region, city_id):
			continue
		var count: int = int(households[city_id])
		var pull: float = maxf(0.0, (float(weighted[city_id]) / maxf(1.0, float(count)) - NEUTRAL_DESIRABILITY) / NEUTRAL_DESIRABILITY)
		budgets[city_id] = maxf(MIN_DAILY_GROWTH, float(count) * DAILY_GROWTH_SHARE * (0.5 + 4.0 * pull))
	return budgets


## How much a town wants new homes and new workplaces, 0..1 each, for the
## demand meter: full when none of its homes (or workplaces) stand empty,
## none once twice the vacancy that stops growth stands empty. A desirable
## town tolerates more empty homes, as in _has_demand. Also the empty
## shares and the town's homes, households, workplaces and jobs.
static func demand(region, city_id: int) -> Dictionary:
	var homes := 0
	var households := 0
	var workplaces := 0
	var jobs := 0
	var desirability := 0.0
	for neighborhood in region.neighborhoods:
		if neighborhood.city_id != city_id or neighborhood.development_state == "Dormant":
			continue
		homes += neighborhood.housing_capacity
		households += neighborhood.households
		workplaces += neighborhood.job_capacity
		jobs += neighborhood.jobs
		desirability += neighborhood.desirability * float(neighborhood.households)
	var pull: float = maxf(0.0, (desirability / maxf(1.0, float(households)) - NEUTRAL_DESIRABILITY) / NEUTRAL_DESIRABILITY)
	var home_trigger: float = VACANCY_TRIGGER + DESIRABILITY_SLACK * pull
	var empty_homes: float = maxf(0.0, float(homes - households) / maxf(1.0, float(homes)))
	var empty_jobs: float = maxf(0.0, float(workplaces - jobs) / maxf(1.0, float(workplaces)))
	return {
		"homes": clampf(1.0 - empty_homes / (2.0 * home_trigger), 0.0, 1.0) if homes > 0 else 1.0,
		"jobs": clampf(1.0 - empty_jobs / (2.0 * VACANCY_TRIGGER), 0.0, 1.0) if workplaces > 0 else 1.0,
		"empty_homes": empty_homes, "empty_jobs": empty_jobs,
		"home_count": homes, "households": households, "workplaces": workplaces, "jobs_filled": jobs,
		"growing": _has_demand(region, city_id),
	}


static func _active_projects(region, city_id: int) -> int:
	var count := 0
	for neighborhood in region.neighborhoods:
		if neighborhood.city_id != city_id or neighborhood.development_plan == null or neighborhood.initially_developed:
			continue
		var plan = neighborhood.development_plan
		if plan.active and plan.completed_phase < neighborhood.street_layout.phase_count():
			count += 1
	return count


## A town grows while few of its homes or workplaces are empty. A desirable
## town (people want to move in) grows before it is full: the empty share it
## tolerates rises with its desirability above neutral.
static func _has_demand(region, city_id: int) -> bool:
	var homes := 0
	var households := 0
	var workplaces := 0
	var jobs := 0
	var desirability := 0.0
	for neighborhood in region.neighborhoods:
		if neighborhood.city_id != city_id or neighborhood.development_state == "Dormant":
			continue
		homes += neighborhood.housing_capacity
		households += neighborhood.households
		workplaces += neighborhood.job_capacity
		jobs += neighborhood.jobs
		desirability += neighborhood.desirability * float(neighborhood.households)
	if homes == 0 and workplaces == 0:
		return true
	var pull: float = maxf(0.0, (desirability / maxf(1.0, float(households)) - NEUTRAL_DESIRABILITY) / NEUTRAL_DESIRABILITY)
	var trigger: float = VACANCY_TRIGGER + DESIRABILITY_SLACK * pull
	var empty_homes: float = float(homes - households) / maxf(1.0, float(homes))
	var empty_jobs: float = float(workplaces - jobs) / maxf(1.0, float(workplaces))
	return empty_homes < trigger or empty_jobs < VACANCY_TRIGGER
