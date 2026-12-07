extends RefCounted
## Discrete navigation levels: State › Region › City › Neighborhood.
## Counties stay jurisdictions (policy, budgets) but are not a navigation level.

const LEVELS = ["State", "Region", "City", "Neighborhood"]
const CHILD_KIND = {"State": "Region", "Region": "City", "City": "Neighborhood", "Neighborhood": ""}

## Object exposing the live `region` (main swaps region objects when edits publish).
var host
var region:
	get:
		return host.region if host != null else null
var area_id: int = 0


func reset() -> void:
	area_id = 0


func area():
	return region.jurisdictions[area_id]


func level() -> String:
	return area().kind


func level_index() -> int:
	return LEVELS.find(level())


func child_kind() -> String:
	return CHILD_KIND.get(level(), "")


## Areas from the state down to the current one, skipping counties.
func path() -> Array[int]:
	var result: Array[int] = []
	var id := area_id
	while id >= 0:
		if region.jurisdictions[id].kind in LEVELS:
			result.push_front(id)
		id = region.jurisdictions[id].parent_id
	return result


## The nearest ancestor (or self) of `id` that is a navigation level.
func level_area(id: int) -> int:
	while id >= 0 and region.jurisdictions[id].kind not in LEVELS:
		id = region.jurisdictions[id].parent_id
	return id


func ancestor_of_kind(id: int, kind: String) -> int:
	while id >= 0 and region.jurisdictions[id].kind != kind:
		id = region.jurisdictions[id].parent_id
	return id


func parent_area() -> int:
	var crumbs := path()
	return crumbs[crumbs.size() - 2] if crumbs.size() > 1 else -1


func is_developed(id: int) -> bool:
	var target = region.jurisdictions[id]
	if target.kind in ["State", "Region", "County"]:
		return true
	for neighborhood_id in target.neighborhood_ids:
		if region.neighborhoods[neighborhood_id].street_layout != null:
			return true
	return false


## Whether the player can open this area as a level.
func can_enter(id: int) -> bool:
	if id < 0 or id >= region.jurisdictions.size():
		return false
	return region.jurisdictions[id].kind in LEVELS and is_developed(id)


## Navigation-level areas sharing the current area's parent level, sorted by name.
func siblings(id: int) -> Array[int]:
	var target = region.jurisdictions[id]
	if target.kind == "State":
		return [id]
	var parent_level: int = level_area(target.parent_id)
	return children(parent_level)


## Enterable navigation children of an area (cities of a region, skipping counties).
func children(id: int) -> Array[int]:
	var kind: String = CHILD_KIND.get(region.jurisdictions[id].kind, "")
	var result: Array[int] = []
	if kind.is_empty():
		return result
	var pool: Array = region.city_jurisdiction_ids if kind == "City" else (region.region_ids if kind == "Region" else region.jurisdictions[id].child_ids)
	for child_id in pool:
		var child = region.jurisdictions[child_id]
		if child.kind == kind and ancestor_of_kind(child.parent_id, region.jurisdictions[id].kind) == id and is_developed(child_id):
			result.append(child_id)
	result.sort_custom(func(a, b): return region.jurisdictions[a].name.naturalnocasecmp_to(region.jurisdictions[b].name) < 0)
	return result


## Area of `kind` containing a world point, or -1.
func area_of_kind_at(point: Vector2, kind: String) -> int:
	match kind:
		"State":
			return 0 if region.jurisdictions[0].contains_point(point) else -1
		"Region":
			for id in region.region_ids:
				if region.jurisdictions[id].contains_point(point):
					return id
		"City":
			for id in region.city_jurisdiction_ids:
				if region.jurisdictions[id].contains_point(point):
					return id
		"Neighborhood":
			var found: int = region.jurisdiction_at_point(point)
			return found if found >= 0 and region.jurisdictions[found].kind == "Neighborhood" else -1
	return -1


## What a click at `point` refers to from the current level:
## a child inside the current area, a sibling outside it, or the current area itself.
func area_at(point: Vector2) -> int:
	if area().contains_point(point) or level() == "State":
		var kind := child_kind()
		var child: int = area_of_kind_at(point, kind) if not kind.is_empty() else -1
		if child >= 0 and ancestor_of_kind(child, level()) == area_id:
			return child
		return area_id if area().contains_point(point) else -1
	return area_of_kind_at(point, level())


## Fraction of the fitted zoom the player may zoom in before the next level takes over.
func zoom_range() -> float:
	return {"State": 3.0, "Region": 4.0, "City": 6.0, "Neighborhood": 1000.0}.get(level(), 4.0)
