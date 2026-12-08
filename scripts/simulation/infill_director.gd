extends RefCounted
## Opt-out infill. Every suggestion gets a countdown when it first appears;
## when it runs out, the city starts building it by itself unless the player
## paused or rejected it, or paused growth altogether. A city starts a new
## district only while it has demand (few empty homes or workplaces), money
## for the streets, and not too many districts still under construction.


const COUNTDOWN_DAYS = 3
const MAX_ACTIVE_PER_CITY = 2
## A city has demand while fewer than this share of homes or jobs are empty.
const VACANCY_TRIGGER = 0.12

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
		due.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			if not is_equal_approx(float(a.get("priority", 0.0)), float(b.get("priority", 0.0))):
				return float(a.get("priority", 0.0)) > float(b.get("priority", 0.0))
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


static func _active_projects(region, city_id: int) -> int:
	var count := 0
	for neighborhood in region.neighborhoods:
		if neighborhood.city_id != city_id or neighborhood.development_plan == null or neighborhood.initially_developed:
			continue
		var plan = neighborhood.development_plan
		if plan.active and plan.completed_phase < 3:
			count += 1
	return count


static func _has_demand(region, city_id: int) -> bool:
	var homes := 0
	var households := 0
	var workplaces := 0
	var jobs := 0
	for neighborhood in region.neighborhoods:
		if neighborhood.city_id != city_id or neighborhood.development_state == "Dormant":
			continue
		homes += neighborhood.housing_capacity
		households += neighborhood.households
		workplaces += neighborhood.job_capacity
		jobs += neighborhood.jobs
	if homes == 0 and workplaces == 0:
		return true
	var empty_homes: float = float(homes - households) / maxf(1.0, float(homes))
	var empty_jobs: float = float(workplaces - jobs) / maxf(1.0, float(workplaces))
	return empty_homes < VACANCY_TRIGGER or empty_jobs < VACANCY_TRIGGER
