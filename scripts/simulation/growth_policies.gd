extends RefCounted
## Growth policies (docs/organic_growth_plan.md §4, G5). A policy is an area
## (a district, a radius around a stop, a corridor along a road or a circle)
## with a kind. Inside it, policies:
## - multiply the land value of each use (LandValue reads them per cell);
## - cap building levels (the strictest cap wins) or raise the town's
##   default cap;
## - make upgrades easier or harder (threshold points);
## - allow or forbid changes of use, and growth at all (green belt).
## They act on future growth and upgrades, not on what stands. Policies stack
## where they overlap: caps take the minimum, weights multiply.
##
## Stored on the region as dictionaries: {id, kind, area, polygon, bounds,
## city_id, label, day}.

const Geography = preload("res://scripts/simulation/state_geography.gd")

const USES := ["Residential", "Commercial", "Mixed", "Office", "Industry"]

## name, area kinds, effects and the trade-off the inspector shows.
## weights: land value multipliers per use; cap: highest level allowed;
## raise: the cap the area may reach above the town default; threshold:
## points added to every upgrade threshold (negative: upgrades come sooner);
## mixed: homes turn into shops-below-flats more easily; keep_use: no change
## of use; freeze: no upgrades at all; no_growth: no new streets or lots.
const KINDS := {
	"height_limit": {"name": "Height limit (4 floors)", "areas": ["District", "Circle"], "cost": 20000, "cap": 2,
		"effect": "Buildings stop at small apartments (4 floors).", "tradeoff": "Less housing where demand is high; rents rise."},
	"high_rise": {"name": "High-rise allowed", "areas": ["District", "Circle", "Stop radius"], "cost": 60000, "raise": 4, "threshold": -6, "weights": {"Residential": 1.05, "Office": 1.1},
		"effect": "Towers allowed where land value is high enough.", "tradeoff": "More traffic and shade; needs good transit to work."},
	"tod": {"name": "Transit-oriented development", "areas": ["Stop radius"], "cost": 150000, "raise": 3, "threshold": -10, "mixed": true, "weights": {"Residential": 1.15, "Mixed": 1.25, "Office": 1.2, "Commercial": 1.1},
		"effect": "Homes and offices upgrade faster near the stop; shops at street level.", "tradeoff": "Only pays off with frequent service; residents drive less."},
	"financial": {"name": "Financial district", "areas": ["District", "Circle"], "cost": 250000, "raise": 4, "threshold": -4, "weights": {"Office": 1.6, "Commercial": 1.1, "Residential": 0.85},
		"effect": "Offices weighted strongly; office towers allowed.", "tradeoff": "Empty at night; heavy peak-hour transit; high tax base."},
	"office_park": {"name": "Office park", "areas": ["District", "Circle", "Corridor"], "cost": 60000, "cap": 2, "weights": {"Office": 1.35, "Residential": 0.8},
		"effect": "Low offices on large lots, quick to fill.", "tradeoff": "Car-dependent and low density; long commutes."},
	"industrial": {"name": "Industrial zone", "areas": ["District", "Circle", "Corridor"], "cost": 40000, "keep_use": true, "weights": {"Industry": 1.5, "Residential": 0.6, "Mixed": 0.7},
		"effect": "Industry protected from other uses.", "tradeoff": "Noise lowers nearby housing value; freight traffic."},
	"main_street": {"name": "Main street", "areas": ["Corridor"], "cost": 50000, "mixed": true, "weights": {"Commercial": 1.3, "Mixed": 1.3},
		"effect": "Shops at street level along the road.", "tradeoff": "Narrower lanes and slower traffic."},
	"historic": {"name": "Historic preservation", "areas": ["District", "Circle"], "cost": 30000, "freeze": true, "keep_use": true,
		"effect": "No rebuilding: the old town keeps its character.", "tradeoff": "Housing shortage; rents rise."},
	"low_density": {"name": "Low-density residential", "areas": ["District", "Circle"], "cost": 10000, "cap": 1, "keep_use": true, "weights": {"Commercial": 0.5, "Office": 0.4, "Mixed": 0.6},
		"effect": "Houses only, at most rows.", "tradeoff": "Sprawl: more road per resident and poor transit economics."},
	"green_belt": {"name": "Green belt", "areas": ["Circle", "District"], "cost": 20000, "no_growth": true, "freeze": true,
		"effect": "No growth at all: fields and parks stay.", "tradeoff": "Pushes growth elsewhere; land inside the town gains value."},
	"parking_cap": {"name": "Parking cap", "areas": ["District", "Circle", "Stop radius"], "cost": 15000, "threshold": -4, "weights": {"Residential": 1.05, "Mixed": 1.1, "Commercial": 1.05},
		"effect": "No parking minimums: denser blocks, more transit trips.", "tradeoff": "Unpopular with drivers until transit is good."},
	"affordable": {"name": "Affordable housing", "areas": ["District", "Circle"], "cost": 0, "threshold": 6,
		"effect": "Some homes stay at lower rents.", "tradeoff": "Slower upgrades and less property tax."},
}
const ORDER := ["height_limit", "high_rise", "tod", "financial", "green_belt", "office_park", "industrial", "main_street", "historic", "low_density", "parking_cap", "affordable"]
const AREA_KINDS := ["District", "Stop radius", "Corridor", "Circle"]
const STOP_RADIUS_KM := 0.6
const CORRIDOR_HALF_WIDTH_KM := 0.12
const CIRCLE_RADIUS_KM := 0.5


## The area a click makes for an area kind: {polygon, label, city_id} or
## {reason} when nothing fits there.
static func area_at(region, area_kind: String, point: Vector2) -> Dictionary:
	var city_id: int = _city_at(region, point)
	match area_kind:
		"District":
			for neighborhood in region.neighborhoods:
				if neighborhood.street_layout == null:
					continue
				var area = region.jurisdictions[neighborhood.jurisdiction_id]
				if area.contains_point(point):
					return {"polygon": area.polygon_km.duplicate(), "label": neighborhood.name, "city_id": neighborhood.city_id}
			return {"reason": "Click inside a district."}
		"Stop radius":
			var best: Dictionary = {}
			for stop in region.transit_stops:
				if Vector2(stop.point).distance_to(point) <= 0.35 and (best.is_empty() or Vector2(stop.point).distance_to(point) < Vector2(best.point).distance_to(point)):
					best = stop
			if best.is_empty():
				return {"reason": "Click near a transit stop."}
			return {"polygon": _circle(best.point, STOP_RADIUS_KM), "label": "around %s" % best.get("name", "the stop"), "city_id": int(best.get("city_id", city_id))}
		"Corridor":
			var nearest = null
			var distance := 0.2
			for link in region.road_links:
				if link.road_class not in ["Arterial", "Collector"]:
					continue
				for index in range(1, link.points.size()):
					var d: float = point.distance_to(Geometry2D.get_closest_point_to_segment(point, link.points[index - 1], link.points[index]))
					if d < distance:
						distance = d
						nearest = link
			if nearest == null:
				return {"reason": "Click on an arterial or collector."}
			var strips: Array = Geometry2D.offset_polyline(nearest.points, CORRIDOR_HALF_WIDTH_KM, Geometry2D.JOIN_ROUND, Geometry2D.END_ROUND)
			if strips.is_empty():
				return {"reason": "That road is too short."}
			return {"polygon": strips[0], "label": "along %s" % (nearest.name if "name" in nearest and not String(nearest.name).is_empty() else "the road"), "city_id": city_id}
		"Circle":
			return {"polygon": _circle(point, CIRCLE_RADIUS_KM), "label": "%.1f km circle" % (CIRCLE_RADIUS_KM * 2.0), "city_id": city_id}
	return {"reason": "Unknown area."}


## Adds a policy; charges its cost to the town (not in dev mode).
static func add(region, kind: String, area: Dictionary) -> Dictionary:
	if not KINDS.has(kind) or not area.has("polygon"):
		return {"ok": false, "reason": area.get("reason", "Pick a policy and an area.")}
	var spec: Dictionary = KINDS[kind]
	var city_id: int = int(area.get("city_id", -1))
	if city_id < 0:
		return {"ok": false, "reason": "Policies apply inside a town."}
	var treasury_owner = region.jurisdictions[region.city_jurisdiction_ids[city_id]]
	if not region.dev_mode and treasury_owner.treasury < float(spec.cost):
		return {"ok": false, "reason": "The town cannot afford this policy ($%d)." % spec.cost}
	if not region.dev_mode:
		treasury_owner.treasury -= float(spec.cost)
	var polygon: PackedVector2Array = area.polygon
	var policy := {"id": region.next_growth_policy_id, "kind": kind, "polygon": polygon, "bounds": Geography._bounds(polygon), "city_id": city_id, "label": String(area.get("label", "")), "day": region.current_day_key}
	region.next_growth_policy_id += 1
	region.growth_policies.append(policy)
	region.growth_policy_revision += 1
	return {"ok": true, "policy": policy}


static func remove(region, policy_id: int) -> bool:
	for index in range(region.growth_policies.size()):
		if int(region.growth_policies[index].id) == policy_id:
			region.growth_policies.remove_at(index)
			region.growth_policy_revision += 1
			return true
	return false


## Policies whose area holds a point.
static func at(region, point: Vector2) -> Array:
	var found: Array = []
	for policy in region.growth_policies:
		if Rect2(policy.bounds).has_point(point) and Geometry2D.is_point_in_polygon(point, policy.polygon):
			found.append(policy)
	return found


## Land value multiplier for a use at a point (1 without policies).
static func weight(policies: Array, use: String) -> float:
	var result := 1.0
	for policy in policies:
		var spec: Dictionary = KINDS[policy.kind]
		if spec.get("no_growth", false):
			return 0.0
		result *= float(spec.get("weights", {}).get(use, 1.0))
	return result


## Highest building level at a point, from the town default and policies.
static func level_cap(policies: Array, default_cap: int) -> int:
	var cap: int = default_cap
	for policy in policies:
		cap = maxi(cap, int(KINDS[policy.kind].get("raise", 0)))
	for policy in policies:
		if KINDS[policy.kind].has("cap"):
			cap = mini(cap, int(KINDS[policy.kind].cap))
	return cap


## Points added to upgrade thresholds at a point.
static func threshold(policies: Array) -> float:
	var total := 0.0
	for policy in policies:
		total += float(KINDS[policy.kind].get("threshold", 0.0))
	return total


static func has_flag(policies: Array, flag: String) -> bool:
	for policy in policies:
		if KINDS[policy.kind].get(flag, false):
			return true
	return false


## The town's default cap by size: a village stays low, a city may build
## towers (docs/organic_growth_plan.md §4, Defaults).
static func default_cap(region, city_id: int) -> int:
	var households := 0
	for neighborhood in region.neighborhoods:
		if neighborhood.city_id == city_id:
			households += neighborhood.households
	if households < 2500:
		return 2
	if households < 15000:
		return 3
	return 4


## Inspector card lines for a policy.
static func card(region, policy: Dictionary) -> PackedStringArray:
	var spec: Dictionary = KINDS[policy.kind]
	var lines := PackedStringArray()
	lines.append("[b]%s[/b]  %s" % [spec.name, policy.label])
	lines.append(spec.effect)
	lines.append("[color=#a0603a]Trade-off: %s[/color]" % spec.tradeoff)
	lines.append("[color=#667d83]%.0f ha  •  in force %d days  •  cost $%s[/color]" % [Geography.polygon_area(policy.polygon) * 100.0, maxi(0, region.current_day_key - int(policy.day)), _thousands(int(spec.cost))])
	return lines


static func _thousands(value: int) -> String:
	return "%dk" % (value / 1000) if value >= 1000 else str(value)


static func _circle(center: Vector2, radius: float) -> PackedVector2Array:
	var points := PackedVector2Array()
	for step in range(32):
		points.append(center + Vector2.from_angle(TAU * float(step) / 32.0) * radius)
	return points


static func _city_at(region, point: Vector2) -> int:
	for city in region.cities:
		var id: int = int(city["id"])
		if id < region.city_jurisdiction_ids.size() and region.jurisdictions[region.city_jurisdiction_ids[id]].contains_point(point):
			return id
	return -1
