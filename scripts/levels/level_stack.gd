extends RefCounted
## Discrete navigation levels: State › Region › City. The City level zooms from
## the whole city down to single streets; its neighborhoods are picked for
## details but are not a level of their own.
## Counties stay jurisdictions (policy, budgets) but are not a navigation level.

const LEVELS = ["State", "Region", "City"]
## The areas each level is divided into (only the first two are enterable levels).
const CHILD_KIND = {"State": "Region", "Region": "City", "City": "Neighborhood", "Neighborhood": ""}

const Unlocks = preload("res://scripts/world/city_unlocks.gd")

## Object exposing the live `region` (main swaps region objects when edits publish).
var host
var region:
	get:
		return host.region if host != null else null
var area_id: int = 0


func reset() -> void:
	area_id = home_area()


## Where a game opens: the player's first town, or the state in worlds made
## before towns were joined one at a time.
func home_area() -> int:
	if region == null or region.start_city_id < 0:
		return 0
	return region.city_jurisdiction_ids[region.start_city_id]


func area():
	return region.jurisdictions[area_id]


func level() -> String:
	return area().kind


func level_index() -> int:
	return LEVELS.find(level())


## The kind of area a double-click opens from here, or "" at the deepest level.
func child_kind() -> String:
	var kind: String = part_kind()
	return kind if kind in LEVELS else ""


## The kind of area the current level is divided into (neighborhoods in a City).
func part_kind() -> String:
	return CHILD_KIND.get(level(), "")


## Areas from the state down to the current one, skipping counties and the
## levels the player has not opened up yet.
func path() -> Array[int]:
	var result: Array[int] = []
	var id := area_id
	while id >= 0:
		if region.jurisdictions[id].kind in LEVELS and (id == area_id or can_enter(id)):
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
	if target.kind == "County":
		return true
	if target.kind in ["State", "Region"]:
		return _joined_span(id) >= 2
	if target.kind == "City" and not Unlocks.is_joined(region, region.city_jurisdiction_ids.find(id)):
		return false
	for neighborhood_id in target.neighborhood_ids:
		if region.neighborhoods[neighborhood_id].street_layout != null:
			return true
	return false


## How many joined towns (inside a Region) or regions with a joined town
## (inside the State) an upper level holds; it opens at two. Worlds made
## before towns were joined one at a time open everything.
func _joined_span(id: int) -> int:
	if region.city_status.is_empty():
		return 2
	var target = region.jurisdictions[id]
	var found: Dictionary = {}
	for city_id in Unlocks.joined_ids(region):
		var city_area: int = region.city_jurisdiction_ids[city_id]
		if target.kind == "State":
			found[ancestor_of_kind(city_area, "Region")] = true
		elif ancestor_of_kind(city_area, "Region") == id:
			found[city_area] = true
	return found.size()


## Whether the player can open this area as a level.
func can_enter(id: int) -> bool:
	if id < 0 or id >= region.jurisdictions.size():
		return false
	return region.jurisdictions[id].kind in LEVELS and is_developed(id)


## Whether `id` is one level down from the current area and inside it.
func is_child(id: int) -> bool:
	return can_enter(id) and region.jurisdictions[id].kind == child_kind() and ancestor_of_kind(region.jurisdictions[id].parent_id, level()) == area_id


## Levels are walked one step at a time: into a child, across to a sibling, or
## back up to an area on the current path. Never straight past a level.
func can_move_to(id: int) -> bool:
	if not can_enter(id) or id == area_id:
		return false
	if is_child(id) or id in path():
		return true
	return region.jurisdictions[id].kind == level() and id in siblings(area_id)


## Divisions drawn strongly at the current level: its children, plus the counties
## of a Region (they set policy there even though they are not a level).
func border_areas() -> Array:
	var result: Array = []
	for child_id in children(area_id):
		result.append(child_id)
	if level() == "Region":
		for county_id in region.county_ids:
			if ancestor_of_kind(region.jurisdictions[county_id].parent_id, "Region") == area_id:
				result.append(county_id)
	return result


## Map labels worth showing (and clicking) at the current level.
func label_kinds() -> Array:
	match level():
		"State":
			return ["Region"]
		"Region":
			return ["County", "City"]
	return ["City"]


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
		var kind := part_kind()
		var child: int = area_of_kind_at(point, kind) if not kind.is_empty() else -1
		if child >= 0 and ancestor_of_kind(child, level()) == area_id:
			return child
		return area_id if area().contains_point(point) else -1
	return area_of_kind_at(point, level())


## How far past the fitted view the wheel may zoom within a level. Going a level
## deeper always takes a click (double-click, Enter or Open).
func zoom_range() -> float:
	return {"State": 2.5, "Region": 3.0, "City": 40.0}.get(level(), 3.0)
