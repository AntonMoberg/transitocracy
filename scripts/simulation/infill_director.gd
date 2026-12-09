extends RefCounted
## Opt-out infill. Every suggestion gets a countdown when it first appears;
## when it runs out, the city starts building it by itself unless the player
## paused or rejected it, or paused growth altogether. A city starts a new
## district only while it has demand (few empty homes or workplaces), money
## for the streets, and not too many districts still under construction.


const LandValue = preload("res://scripts/simulation/land_value.gd")

const COUNTDOWN_DAYS = 0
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

const WAITING = "waiting"
const PAUSED = "paused"
const REJECTED = "rejected"


## Give new suggestions a countdown and forget waiting ones that are gone.
## Paused and rejected decisions are kept, so a suggestion that disappears
## and comes back (after a road edit) keeps the player's choice.
static func register_candidates(region) -> void:
	var present: Dictionary = {}
	for candidate in region.development_candidates:
		if int(candidate["neighborhood_id"]) >= 0 or not candidate.has("area_piece"):
			continue
		present[candidate["key"]] = true
		if not region.infill_state.has(candidate["key"]):
			region.infill_state[candidate["key"]] = {"due_day": region.current_day_key + COUNTDOWN_DAYS, "status": WAITING}
	for key in region.infill_state.keys():
		if not present.has(key) and region.infill_state[key]["status"] == WAITING:
			region.infill_state.erase(key)


static func status(region, key: String) -> Dictionary:
	return region.infill_state.get(key, {})


static func set_status(region, key: String, value: String) -> bool:
	if not region.infill_state.has(key) or value not in [WAITING, PAUSED, REJECTED]:
		return false
	var entry: Dictionary = region.infill_state[key]
	entry["status"] = value
	if value == WAITING:
		entry["due_day"] = maxi(int(entry["due_day"]), region.current_day_key + 1)
	return true


## Start a suggestion at the next day instead of waiting out its countdown.
static func start_soon(region, key: String) -> bool:
	if not region.infill_state.has(key):
		return false
	region.infill_state[key] = {"due_day": region.current_day_key, "status": WAITING}
	return true


## Why a suggestion has not started yet, for the UI.
static func describe(region, candidate: Dictionary) -> String:
	var entry: Dictionary = status(region, candidate["key"])
	if entry.is_empty():
		return ""
	if entry["status"] == PAUSED:
		return "Paused"
	if entry["status"] == REJECTED:
		return "Rejected"
	if region.growth_paused:
		return "Growth paused"
	var days: int = int(entry["due_day"]) - region.current_day_key
	if days > 0:
		return "Starts in %d day%s" % [days, "" if days == 1 else "s"]
	var city_id: int = int(candidate["city_id"])
	if _active_projects(region, city_id) >= MAX_ACTIVE_PER_CITY:
		return "Queued behind districts under construction"
	if not _has_demand(region, city_id):
		return "Waiting for demand"
	if not region.dev_mode and region.jurisdictions[region.city_jurisdiction_ids[city_id]].treasury < candidate["layout"].total_cost():
		return "Waiting for funds"
	return "Starting"


## Start due suggestions. Returns true when a district was started; its city
## is added to changed_city_ids.
static func advance_day(region, day_key: int, changed_city_ids: Array[int]) -> bool:
	if region.growth_paused:
		return false
	var by_city: Dictionary = {}
	for candidate in region.development_candidates:
		if int(candidate["neighborhood_id"]) >= 0 or not candidate.has("area_piece"):
			continue
		var entry: Dictionary = status(region, candidate["key"])
		if entry.is_empty() or entry["status"] != WAITING or int(entry["due_day"]) > day_key:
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
			var outcome: Dictionary = load("res://scripts/simulation/development_planner.gd").set_approval(region, id, true)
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
		if region.growth_paused or not _has_demand(region, city_id):
			continue
		var count: int = int(households[city_id])
		var pull: float = maxf(0.0, (float(weighted[city_id]) / maxf(1.0, float(count)) - NEUTRAL_DESIRABILITY) / NEUTRAL_DESIRABILITY)
		budgets[city_id] = maxf(MIN_DAILY_GROWTH, float(count) * DAILY_GROWTH_SHARE * (0.5 + 4.0 * pull))
	return budgets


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
