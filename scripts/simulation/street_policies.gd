extends RefCounted
## Street policies: treatments (StreetCrossSection: bus and tram lanes,
## painted and protected bike lanes, no parking) the player applies to a
## transit line, a corridor or an area. The game fits each into the right of
## way each road already has and never widens one; where there is no room the
## treatment stops and the gap is recorded with why.
##
## region.street_policies holds them: {id, kind, scope, options: {road_diet},
## jurisdiction_id, enacted_day, paid: {road key: true}}. A scope is one of
##  - {line: <line id>}: every road the line runs on; it follows the line
##    when it is rerouted, and covers nothing once the line is gone;
##  - {corridor: [road refs]}: roads picked by the player; with "in": <area
##    id> where they were picked in a district's inspector (PICK_CHOICES);
##  - {area: <jurisdiction id>, classes: [...]}: every road of those classes
##    in that neighbourhood or city.
## A road ref is {link_id} for a region road or {neighborhood_id, edge_id}
## for a district street, with "side" (StreetCrossSection.BOTH by default).
##
## resolve rebuilds every road's treatments from the policies, earliest
## first: a later policy fits around the earlier ones and never takes their
## room. Coverage lands in region.street_policy_coverage.

const Section = preload("res://scripts/simulation/street_cross_section.gd")
const Costs = preload("res://scripts/simulation/street_policy_costs.gd")
const Streets = preload("res://scripts/simulation/transit_streets.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")

const LINE := "line"
const CORRIDOR := "corridor"
const AREA := "area"
## A line's priority (set_line_priority).
const PRIORITY_NONE := "none"
const PRIORITY_OWN := "own"
const PRIORITY_DIET := "diet"
## A policy's treatment fits around an earlier one's and finds no room.
const TAKEN := "no room left by an earlier policy"
const KIND_NAMES := {
	Section.BUS_LANE: "Bus lanes", Section.TRAM_LANE: "Tram lanes", Section.BIKE_LANE: "Painted bike lanes",
	Section.BIKE_PROTECTED: "Protected bike lanes", Section.NO_PARKING: "No parking",
}


## Enacts a policy and charges for the roads it covers: {ok, reason,
## policy_id, cost}.
static func enact(region, kind: String, scope: Dictionary, options: Dictionary = {}, jurisdiction_id: int = -1, day: int = 0) -> Dictionary:
	if not kind in Section.TREATMENTS:
		return {"ok": false, "reason": "Unknown street policy."}
	if scope.has(LINE) and find_line(region, int(scope[LINE])).is_empty():
		return {"ok": false, "reason": "That line no longer runs."}
	if jurisdiction_id < 0:
		jurisdiction_id = _owner_of(region, scope)
	var policy: Dictionary = {"id": region.next_street_policy_id, "kind": kind, "scope": scope.duplicate(true), "options": {"road_diet": bool(options.get("road_diet", false))},
		"jurisdiction_id": jurisdiction_id, "enacted_day": day, "paid": {}}
	region.next_street_policy_id += 1
	region.street_policies.append(policy)
	var resolved: Dictionary = resolve(region)
	return {"ok": true, "reason": "", "policy_id": policy.id, "cost": int(resolved.charged.get(policy.id, 0))}


## Repeals a policy: no cost, and the roads get their strips back.
static func repeal(region, policy_id: int) -> bool:
	for index in range(region.street_policies.size()):
		if int(region.street_policies[index].id) == policy_id:
			region.street_policies.remove_at(index)
			resolve(region)
			return true
	return false


static func find(region, policy_id: int) -> Dictionary:
	for policy in region.street_policies:
		if int(policy.id) == policy_id:
			return policy
	return {}


static func find_line(region, line_id: int) -> Dictionary:
	for line in region.transit_lines:
		if int(line.id) == line_id:
			return line
	return {}


## The policy giving a line its own lanes, or {}.
static func line_policy(region, line_id: int) -> Dictionary:
	for policy in region.street_policies:
		if policy.scope.has(LINE) and int(policy.scope[LINE]) == line_id:
			return policy
	return {}


## A line's priority: PRIORITY_NONE, PRIORITY_OWN or PRIORITY_DIET.
static func line_priority(region, line_id: int) -> String:
	var policy: Dictionary = line_policy(region, line_id)
	if policy.is_empty():
		return PRIORITY_NONE
	return PRIORITY_DIET if policy.options.get("road_diet", false) else PRIORITY_OWN


## The treatment a line's own lanes are: a bus lane or a tram lane; "" for
## a metro.
static func line_kind(line: Dictionary) -> String:
	match String(line.get("mode", "")):
		"Bus": return Section.BUS_LANE
		"Tram": return Section.TRAM_LANE
	return ""


## Sets a line's priority: {ok, reason, cost}. Changing whether it may take
## car lanes keeps its place among the policies.
static func set_line_priority(region, line_id: int, priority: String, day: int = 0) -> Dictionary:
	var line: Dictionary = find_line(region, line_id)
	if line.is_empty():
		return {"ok": false, "reason": "That line no longer runs.", "cost": 0}
	var kind: String = line_kind(line)
	if kind == "":
		return {"ok": false, "reason": "A metro runs on its own track.", "cost": 0}
	var policy: Dictionary = line_policy(region, line_id)
	if priority == PRIORITY_NONE:
		if not policy.is_empty():
			repeal(region, int(policy.id))
		return {"ok": true, "reason": "", "cost": 0}
	if policy.is_empty():
		return enact(region, kind, {LINE: line_id}, {"road_diet": priority == PRIORITY_DIET}, region.city_jurisdiction_ids[int(line.city_id)] if int(line.city_id) >= 0 else 0, day)
	policy.options.road_diet = priority == PRIORITY_DIET
	var resolved: Dictionary = resolve(region)
	return {"ok": true, "reason": "", "cost": int(resolved.charged.get(int(policy.id), 0))}


## The roads a policy covers: [{ref, key, side}].
static func roads_of(region, policy: Dictionary) -> Array:
	var result: Array = []
	var scope: Dictionary = policy.scope
	if scope.has(LINE):
		var line: Dictionary = find_line(region, int(scope[LINE]))
		if line.is_empty():
			return result
		var sides: Dictionary = line_sides(region, line)
		for ref in line_roads(region, line):
			if ref.has("edge_id") and road(region, ref).get("road_class", "") != Roads.LOCAL:
				continue # a district's collector is also a region road
			result.append({"ref": ref, "key": key_of(ref), "side": String(sides.get(key_of(ref), Section.BOTH))})
	elif scope.has(CORRIDOR):
		for ref in scope[CORRIDOR]:
			if road(region, ref).is_empty():
				continue
			result.append({"ref": ref, "key": key_of(ref), "side": String(ref.get("side", Section.BOTH))})
	elif scope.has(AREA):
		var area_id: int = int(scope[AREA])
		var classes: Array = scope.get("classes", [Roads.LOCAL, Roads.COLLECTOR, Roads.ARTERIAL])
		# "where": "tram": only the roads tram lines run along.
		var along: Dictionary = {}
		if String(scope.get("where", "")) == "tram":
			for line in region.transit_lines:
				if line.mode == "Tram":
					for ref in line_roads(region, line):
						along[key_of(ref)] = true
		for link in region.road_links:
			if link.road_class == Roads.HIGHWAY or not link.road_class in classes or link.points.size() < 2:
				continue
			var middle: Vector2 = link.points[link.points.size() / 2]
			var at: int = region.jurisdiction_at_point(middle)
			if at >= 0 and _within(region, at, area_id) and (not scope.has("where") or along.has("r%d" % link.id)):
				var ref: Dictionary = {"link_id": link.id}
				result.append({"ref": ref, "key": key_of(ref), "side": Section.BOTH})
		if Roads.LOCAL in classes:
			for neighborhood in region.neighborhoods:
				var layout = neighborhood.street_layout
				if layout == null or neighborhood.development_plan == null or not _within(region, neighborhood.jurisdiction_id, area_id):
					continue
				for edge_id in range(layout.edges.size()):
					if layout.classes[edge_id] == Roads.LOCAL and _edge_open(neighborhood, edge_id) and (not scope.has("where") or along.has("l%d:%d" % [neighborhood.id, edge_id])):
						var ref: Dictionary = {"neighborhood_id": neighborhood.id, "edge_id": edge_id}
						result.append({"ref": ref, "key": key_of(ref), "side": Section.BOTH})
	return result


## The roads a line runs along (Streets.roads_along), kept on the line until
## its path or the streets change.
static func line_roads(region, line: Dictionary) -> Array:
	if line_kind(line) == "" or int(line.get("city_id", -1)) < 0:
		return []
	var stamp: int = hash([line.path_points, Streets._revision(region)])
	if int(line.get("road_refs_key", 0)) != stamp or not line.has("road_refs"):
		line["road_refs"] = Streets.roads_along(region, int(line.city_id), line.path_points, Streets.TRAM if line.mode == "Tram" else Streets.BUS)
		line["road_refs_key"] = stamp
	return line.road_refs


## The side of each road the line runs on (Section.FORWARD, REVERSE or
## BOTH), by road key: a loop one way round runs on one side, a line run
## back and forth on both, bar where its terminus is a single track on the
## platform's side. A side the line uses for under a third of what it uses
## the other is left out. Kept on the line with its roads.
const SIDE_SHARE := 0.35
static func line_sides(region, line: Dictionary) -> Dictionary:
	var refs: Array = line_roads(region, line)
	var stamp: int = int(line.get("road_refs_key", 0))
	if int(line.get("road_sides_key", 0)) == stamp and line.has("road_sides"):
		return line.road_sides
	var Network = load("res://scripts/simulation/transit_network.gd")
	var loop: bool = bool(line.get("loop", false))
	var path: PackedVector2Array = Network.rounded_path(line.path_points, String(line.mode), loop)
	if loop and path.size() > 1:
		path = path.duplicate()
		path.append(path[0])
	var result: Dictionary = {}
	var used: Dictionary = {}
	if path.size() >= 2:
		var roads: Array = []
		for ref in refs:
			var points: PackedVector2Array = road(region, ref).get("points", PackedVector2Array())
			if points.size() >= 2:
				roads.append([key_of(ref), points])
		# An open line runs its path one way and back (CityView3D._add_line).
		for direction in ([1] if loop else [1, -1]):
			var run: PackedVector2Array = path.duplicate()
			if direction < 0:
				run.reverse()
			_count_sides(Network.lane_layout(line, run), roads, used)
	if not used.is_empty():
		for key in used:
			var forward: float = used[key][Section.FORWARD]
			var reverse: float = used[key][Section.REVERSE]
			if reverse < forward * SIDE_SHARE:
				result[key] = Section.FORWARD
			elif forward < reverse * SIDE_SHARE:
				result[key] = Section.REVERSE
			else:
				result[key] = Section.BOTH
	line["road_sides"] = result
	line["road_sides_key"] = stamp
	return result


## Adds up, by road key, how far a run laid out as `layout`
## (TransitNetwork.lane_layout) drives on each side of `roads` ([key, points]).
static func _count_sides(layout: Dictionary, roads: Array, used: Dictionary) -> void:
	var dense: PackedVector2Array = layout.points
	var places: PackedFloat32Array = layout.place
	for index in range(1, dense.size()):
		var a: Vector2 = dense[index - 1]
		var b: Vector2 = dense[index]
		var length: float = a.distance_to(b)
		if length <= 0.0:
			continue
		var middle: Vector2 = (a + b) * 0.5
		var travel: Vector2 = (b - a) / length
		var lane: float = 1.0 if places[index - 1] + places[index] >= 0.0 else -1.0
		for entry in roads:
			var points: PackedVector2Array = entry[1]
			var found := false
			for segment in range(1, points.size()):
				var near: Vector2 = Geometry2D.get_closest_point_to_segment(middle, points[segment - 1], points[segment])
				if near.distance_to(middle) > 0.012:
					continue
				var along: float = travel.dot((points[segment] - points[segment - 1]).normalized())
				if absf(along) < 0.7:
					continue
				# In the right-hand lane of travel along the road's points: its
				# forward side; in the left-hand lane, the other.
				var side: String = Section.FORWARD if (along > 0.0) == (lane > 0.0) else Section.REVERSE
				if not used.has(entry[0]):
					used[entry[0]] = {Section.FORWARD: 0.0, Section.REVERSE: 0.0}
				used[entry[0]][side] += length
				found = true
				break
			if found:
				break


static func key_of(ref: Dictionary) -> String:
	if ref.has("link_id"):
		return "r%d" % int(ref.link_id)
	return "l%d:%d" % [int(ref.neighborhood_id), int(ref.edge_id)]


## A road's facts: {road_class, lanes, row_m, points, km, treatments}; {}
## where it is gone or not open.
static func road(region, ref: Dictionary) -> Dictionary:
	if ref.has("link_id"):
		var index: int = load("res://scripts/simulation/road_graph.gd").link_index(region, int(ref.link_id))
		if index < 0:
			return {}
		var link = region.road_links[index]
		return {"road_class": link.road_class, "lanes": link.lanes_per_direction, "row_m": Section.row_m(Section.base_link_section(link)), "points": link.points,
			"km": link.length_km, "treatments": link.treatments}
	var neighborhood_id: int = int(ref.get("neighborhood_id", -1))
	if neighborhood_id < 0 or neighborhood_id >= region.neighborhoods.size():
		return {}
	var neighborhood = region.neighborhoods[neighborhood_id]
	var layout = neighborhood.street_layout
	var edge_id: int = int(ref.get("edge_id", -1))
	if layout == null or edge_id < 0 or edge_id >= layout.edges.size() or not _edge_open(neighborhood, edge_id):
		return {}
	var ends: Vector2 = layout.edges[edge_id]
	return {"road_class": layout.classes[edge_id], "lanes": 1, "row_m": Section.row_m(Section.base_edge_section(layout, edge_id)),
		"points": layout.edge_paths.get(edge_id, PackedVector2Array([layout.nodes[int(ends.x)], layout.nodes[int(ends.y)]])),
		"km": layout.lengths[edge_id], "treatments": layout.treatments.get(edge_id, {})}


static func _edge_open(neighborhood, edge_id: int) -> bool:
	var layout = neighborhood.street_layout
	var built: int = neighborhood.development_plan.completed_phase if neighborhood.development_plan != null else 0
	return layout.phases[edge_id] <= built and not layout.closed_edges.has(edge_id)


static func _within(region, jurisdiction_id: int, area_id: int) -> bool:
	var current: int = jurisdiction_id
	while current >= 0:
		if current == area_id:
			return true
		current = region.jurisdictions[current].parent_id
	return false


static func _owner_of(region, scope: Dictionary) -> int:
	if scope.has(AREA):
		var current: int = int(scope[AREA])
		while current >= 0 and region.jurisdictions[current].kind != "City":
			current = region.jurisdictions[current].parent_id
		return current if current >= 0 else int(scope[AREA])
	if scope.has(LINE):
		var line: Dictionary = find_line(region, int(scope[LINE]))
		if not line.is_empty() and int(line.city_id) >= 0:
			return region.city_jurisdiction_ids[int(line.city_id)]
	for ref in scope.get(CORRIDOR, []):
		var facts: Dictionary = road(region, ref)
		if not facts.is_empty():
			var city_id: int = region.city_id_at_point(facts.points[facts.points.size() / 2])
			if city_id >= 0:
				return region.city_jurisdiction_ids[city_id]
	return 0


## Rebuilds every road's treatments from the policies (earliest first) and
## re-derives their sections; charges each policy for the roads it newly
## covers. Returns {changed, charged: {policy id: cost}}.
static func resolve(region) -> Dictionary:
	var plan: Dictionary = _plan(region, region.street_policies)
	var charged: Dictionary = {}
	for policy in region.street_policies:
		for key in plan.newly_paid.get(int(policy.id), []):
			policy.paid[key] = true
		var cost: int = int(plan.costs.get(int(policy.id), 0))
		if cost > 0:
			charged[int(policy.id)] = cost
			if not region.dev_mode and int(policy.jurisdiction_id) >= 0 and int(policy.jurisdiction_id) < region.jurisdictions.size():
				region.jurisdictions[int(policy.jurisdiction_id)].treasury -= float(cost)
	region.street_policy_coverage = plan.coverage
	return {"changed": _apply(region, plan.by_road, plan.refs), "charged": charged}


## What enacting `kind` on `scope` would do now, changing nothing: {cost,
## km_applied, km_missing, gaps}. It fits around the policies already
## enacted, as a new one would, bar `replacing` (a policy id) which it would
## take the place of.
static func preview(region, kind: String, scope: Dictionary, options: Dictionary = {}, replacing: int = -1) -> Dictionary:
	var trial: Dictionary = {"id": region.next_street_policy_id, "kind": kind, "scope": scope, "options": {"road_diet": bool(options.get("road_diet", false))}, "jurisdiction_id": -1, "enacted_day": 0, "paid": {}}
	var policies: Array = region.street_policies.filter(func(policy: Dictionary) -> bool: return int(policy.id) != replacing)
	policies.append(trial)
	return _preview_of(region, policies, int(trial.id))


## What set_streets would do now, changing nothing (as preview).
static func preview_streets(region, policy_id: int, refs: Array) -> Dictionary:
	var policies: Array = []
	for policy in region.street_policies:
		if int(policy.id) != policy_id:
			policies.append(policy)
			continue
		var changed: Dictionary = policy.duplicate(true)
		changed.scope[CORRIDOR] = refs.duplicate(true)
		var keys: Array = refs.map(func(ref: Dictionary) -> String: return key_of(ref))
		for key in changed.paid.keys():
			if not keys.has(key):
				changed.paid.erase(key)
		policies.append(changed)
	return _preview_of(region, policies, policy_id)


static func _preview_of(region, policies: Array, policy_id: int) -> Dictionary:
	var plan: Dictionary = _plan(region, policies)
	var covered: Dictionary = plan.coverage.get(policy_id, {})
	return {"cost": int(plan.costs.get(policy_id, 0)), "km_applied": float(covered.get("km_applied", 0.0)), "km_missing": float(covered.get("km_missing", 0.0)), "gaps": covered.get("gaps", [])}


## A short account of a preview: "$1.2M · fits on 0.8 of 1.1 km".
static func preview_text(previewed: Dictionary) -> String:
	var total: float = previewed.km_applied + previewed.km_missing
	if total <= 0.0:
		return "No streets to cover."
	if previewed.km_applied <= 0.0:
		var why: String = String(previewed.gaps[0].reason) if not previewed.gaps.is_empty() else Section.NO_ROOM
		return "Does not fit: %s." % why
	var fits: String = "fits all %.1f km" % total if previewed.km_missing <= 0.001 else "fits %.1f of %.1f km" % [previewed.km_applied, total]
	return "%s · %s" % [money_text(int(previewed.cost)), fits]


static func money_text(amount: int) -> String:
	if amount >= 1000000:
		return "$%.1fM" % (amount / 1000000.0)
	if amount >= 1000:
		return "$%dk" % roundi(amount / 1000.0)
	return "$%d" % amount


## The policies fitted in order, earliest first, changing nothing: {by_road,
## refs, coverage, costs: {id: cost}, newly_paid: {id: [road keys]}}.
static func _plan(region, from: Array) -> Dictionary:
	var by_road: Dictionary = {} # road key -> treatments
	var refs: Dictionary = {} # road key -> ref
	var coverage: Dictionary = {}
	var costs: Dictionary = {}
	var newly_paid: Dictionary = {}
	var policies: Array = from.duplicate()
	policies.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a.id) < int(b.id))
	for policy in policies:
		var kind: String = policy.kind
		var diet: bool = policy.options.get("road_diet", false)
		var covered: Dictionary = {"km_applied": 0.0, "km_missing": 0.0, "upkeep": 0.0, "gaps": [], "roads": 0,
			"lapsed": policy.scope.has(LINE) and find_line(region, int(policy.scope[LINE])).is_empty()}
		var cost := 0
		for entry in roads_of(region, policy):
			var facts: Dictionary = road(region, entry.ref)
			if facts.is_empty():
				continue
			var key: String = entry.key
			refs[key] = entry.ref
			var current: Dictionary = by_road.get(key, {})
			var wanted: Dictionary = current.duplicate(true)
			var side: String = entry.side
			if wanted.has(kind) and wanted[kind] != side:
				side = Section.BOTH
			wanted[kind] = side
			if diet:
				var allowed: Array = wanted.get(Section.DIET_KEY, []).duplicate()
				if not allowed.has(kind):
					allowed.append(kind)
				wanted[Section.DIET_KEY] = allowed
			var before: Dictionary = Section.derive(facts.road_class, facts.lanes, facts.row_m, current, current.get(Section.DIET_KEY, []))
			var after: Dictionary = Section.derive(facts.road_class, facts.lanes, facts.row_m, wanted, wanted.get(Section.DIET_KEY, []))
			var sides: Array = [Section.FORWARD, Section.REVERSE].filter(func(one: String) -> bool: return Section.on_side(entry.side, one))
			var applied_sides: Array = []
			var reason: String = ""
			if not _keeps(before, after):
				reason = TAKEN
			else:
				by_road[key] = wanted
				for one in sides:
					if after.applied[one].has(kind):
						applied_sides.append(one)
				for missing in after.missing:
					if missing.kind == kind and reason == "":
						reason = missing.reason
			var km: float = float(entry.ref.get("km", facts.km)) if entry.ref.has("km") else float(facts.km)
			var share: float = float(applied_sides.size()) / float(maxi(1, sides.size()))
			covered.km_applied += km * share
			covered.km_missing += km * (1.0 - share)
			covered.roads += 1
			if share < 1.0:
				covered.gaps.append({"ref": entry.ref, "key": key, "km": km * (1.0 - share), "reason": reason if reason != "" else Section.NO_ROOM})
			if share > 0.0:
				covered.upkeep += Costs.upkeep(kind, km * share)
				if not policy.paid.has(key) and not newly_paid.get(int(policy.id), []).has(key):
					# Lanes already there from another policy cost nothing more.
					var built: Dictionary = {}
					for one in applied_sides:
						if not before.applied[one].has(kind):
							built[one] = after.applied[one][kind]
					cost += Costs.one_off(kind, built, km)
					if not newly_paid.has(int(policy.id)):
						newly_paid[int(policy.id)] = []
					newly_paid[int(policy.id)].append(key)
		if cost > 0:
			costs[int(policy.id)] = cost
		coverage[int(policy.id)] = covered
	return {"by_road": by_road, "refs": refs, "coverage": coverage, "costs": costs, "newly_paid": newly_paid}


## Whether everything applied before is still applied after.
static func _keeps(before: Dictionary, after: Dictionary) -> bool:
	for side in [Section.FORWARD, Section.REVERSE]:
		for kind in before.applied[side]:
			if not after.applied[side].has(kind):
				return false
	return true


## Puts the treatments on the roads. District layouts are shared with undo's
## copy of the region, so a changed one is copied first.
static func _apply(region, by_road: Dictionary, refs: Dictionary) -> bool:
	var changed := false
	var for_links: Dictionary = {}
	var for_edges: Dictionary = {}
	for key in by_road:
		var ref: Dictionary = refs[key]
		var treatments: Dictionary = by_road[key]
		if ref.has("link_id"):
			for_links[int(ref.link_id)] = treatments
		else:
			if not for_edges.has(int(ref.neighborhood_id)):
				for_edges[int(ref.neighborhood_id)] = {}
			for_edges[int(ref.neighborhood_id)][int(ref.edge_id)] = treatments
	var edited_links: Array = []
	var edited_edges: Dictionary = {}
	for link in region.road_links:
		var treatments: Dictionary = for_links.get(link.id, {})
		if treatments != link.treatments:
			link.treatments = treatments
			edited_links.append(link.id)
			changed = true
	for neighborhood in region.neighborhoods:
		var layout = neighborhood.street_layout
		if layout == null:
			continue
		var treatments: Dictionary = for_edges.get(neighborhood.id, {})
		if treatments != layout.treatments:
			var edges: Array = []
			for edge_id in layout.treatments.keys() + treatments.keys():
				if not edges.has(edge_id) and layout.treatments.get(edge_id) != treatments.get(edge_id):
					edges.append(edge_id)
			edited_edges[neighborhood.id] = edges
			neighborhood.street_layout = layout.copy()
			neighborhood.street_layout.treatments = treatments
			changed = true
	if changed:
		region.road_geometry_revision += 1
		# Only cross sections changed: the map patches these streets in.
		region.street_section_edits[region.road_geometry_revision] = {"links": edited_links, "edges": edited_edges}
		for revision in region.street_section_edits.keys():
			if revision < region.road_geometry_revision - 64:
				region.street_section_edits.erase(revision)
	return changed


## A day's upkeep of every policy paid by a jurisdiction or those within it.
static func daily_upkeep(region, jurisdiction_id: int) -> float:
	var total := 0.0
	for policy in region.street_policies:
		if int(policy.jurisdiction_id) >= 0 and _within(region, int(policy.jurisdiction_id), jurisdiction_id):
			total += float(region.street_policy_coverage.get(int(policy.id), {}).get("upkeep", 0.0))
	return total


## A short account of a policy's coverage: "Own lane on 78%; 3 gaps".
static func coverage_text(region, policy_id: int) -> String:
	var covered: Dictionary = region.street_policy_coverage.get(policy_id, {})
	if covered.is_empty() or covered.get("lapsed", false):
		return "Lapsed: the line no longer runs." if covered.get("lapsed", false) else "Not yet in place."
	var total: float = float(covered.km_applied) + float(covered.km_missing)
	if total <= 0.0:
		return "No roads to cover."
	var gaps: int = covered.gaps.size()
	return "On %d%% of %.1f km%s" % [roundi(100.0 * float(covered.km_applied) / total), total, "; %d gap%s" % [gaps, "s" if gaps != 1 else ""] if gaps > 0 else ""]


## The area policies the inspector offers, a row each: its label, the road
## classes it covers ("where": "tram" for only those trams run along) and its
## options, [name, kind] ("" kind for none). One option of a row at a time.
const AREA_GROUPS := [
	{"label": "Bike lanes, main roads", "classes": [Roads.COLLECTOR, Roads.ARTERIAL], "where": "",
		"options": [["None", ""], ["Painted", Section.BIKE_LANE], ["Protected", Section.BIKE_PROTECTED]],
		"tip": "Collectors and arterials. Painted: a 1.8 m lane outside the parking. Protected: a 2 m lane at the kerb behind a raised separator."},
	{"label": "Bike lanes, local streets", "classes": [Roads.LOCAL], "where": "",
		"options": [["None", ""], ["Painted", Section.BIKE_LANE]], "tip": "A 1.8 m painted lane outside the parking."},
	{"label": "Parking on arterials", "classes": [Roads.ARTERIAL], "where": "",
		"options": [["Allowed", ""], ["Banned", Section.NO_PARKING]], "tip": "Banning it frees the kerb lane for other treatments."},
	{"label": "Parking where trams run", "classes": [Roads.LOCAL, Roads.COLLECTOR, Roads.ARTERIAL], "where": "tram",
		"options": [["Allowed", ""], ["Banned", Section.NO_PARKING]], "tip": "Every street a tram line runs along."},
]


## The scope of an area row (AREA_GROUPS) for one area.
static func area_scope(area_id: int, group: Dictionary) -> Dictionary:
	var scope: Dictionary = {AREA: area_id, "classes": group.classes.duplicate()}
	if String(group.where) != "":
		scope["where"] = group.where
	return scope


## The policy enacted for an area row, or {}.
static func area_policy(region, area_id: int, group: Dictionary) -> Dictionary:
	var scope: Dictionary = area_scope(area_id, group)
	var kinds: Array = group.options.map(func(option: Array) -> String: return option[1])
	for policy in region.street_policies:
		if policy.kind in kinds and policy.scope == scope:
			return policy
	return {}


## The lane policies the inspector offers for streets picked by hand:
## [label, kind].
const PICK_CHOICES := [
	["Painted bike lanes", Section.BIKE_LANE],
	["Protected bike lanes", Section.BIKE_PROTECTED],
	["Bus lanes", Section.BUS_LANE],
	["No parking", Section.NO_PARKING],
]


## The scope of a policy on streets picked in an area's inspector.
static func pick_scope(area_id: int, refs: Array) -> Dictionary:
	return {CORRIDOR: refs.duplicate(true), "in": area_id}


## The policies enacted on streets picked in an area's inspector, earliest
## first.
static func picked_policies(region, area_id: int) -> Array:
	return region.street_policies.filter(func(policy: Dictionary) -> bool: return policy.scope.has(CORRIDOR) and int(policy.scope.get("in", -1)) == area_id)


## The streets of an area that can be picked: its arterials, collectors and
## local streets, as an area policy would cover them. [{ref, key, points, km,
## bounds}], bounds a Rect2 round the points.
static func pick_candidates(region, area_id: int) -> Array:
	var result: Array = []
	for entry in roads_of(region, {"scope": {AREA: area_id, "classes": [Roads.LOCAL, Roads.COLLECTOR, Roads.ARTERIAL]}}):
		var picked: Dictionary = pick_entry(region, entry.ref)
		if not picked.is_empty():
			result.append(picked)
	return result


## A road as a pick: {ref, key, points, km, bounds, half_km}, or {} where
## it is gone. half_km: half its right of way, kerbs and sidewalks taken in.
static func pick_entry(region, ref: Dictionary) -> Dictionary:
	var facts: Dictionary = road(region, ref)
	var points: PackedVector2Array = facts.get("points", PackedVector2Array())
	if points.size() < 2:
		return {}
	var bounds := Rect2(points[0], Vector2.ZERO)
	for point in points:
		bounds = bounds.expand(point)
	return {"ref": ref, "key": key_of(ref), "points": points, "km": float(facts.km), "bounds": bounds, "half_km": _drawn_half_km(region, ref, int(facts.get("lanes", 1)))}


## Half a road's width as the map draws it, kerbs and sidewalks taken in
## (its policies' lanes too), in km.
static func _drawn_half_km(region, ref: Dictionary, lanes: int) -> float:
	var section: String = ""
	if ref.has("link_id"):
		section = Section.link_section(region.road_links[load("res://scripts/simulation/road_graph.gd").link_index(region, int(ref.link_id))])
	else:
		section = Section.edge_section(region.neighborhoods[int(ref.neighborhood_id)].street_layout, int(ref.edge_id))
	return (Section.carriageway(section, lanes) * 0.5 + Section.roadside(section, lanes)) * 0.001


## Gives a policy on picked streets other streets: those dropped lose its
## lanes (and are charged again if picked once more), those added are
## charged. {ok, cost}.
static func set_streets(region, policy_id: int, refs: Array) -> Dictionary:
	var policy: Dictionary = find(region, policy_id)
	if policy.is_empty() or not policy.scope.has(CORRIDOR):
		return {"ok": false, "cost": 0}
	policy.scope[CORRIDOR] = refs.duplicate(true)
	var keys: Dictionary = {}
	for ref in refs:
		keys[key_of(ref)] = true
	for key in policy.paid.keys():
		if not keys.has(key):
			policy.paid.erase(key)
	var resolved: Dictionary = resolve(region)
	return {"ok": true, "cost": int(resolved.charged.get(policy_id, 0))}


## The candidate (pick_candidates) nearest `point`, within `reach_km`, or {}
## where none is that near.
## Anywhere on a street counts, its sidewalks too (half_km); where two
## overlap (at a junction) the one whose middle is nearer.
static func road_at(candidates: Array, point: Vector2, reach_km: float) -> Dictionary:
	var best: Dictionary = {}
	var best_score := INF
	for candidate in candidates:
		var within: float = maxf(reach_km, float(candidate.get("half_km", 0.0)))
		if not (candidate.bounds as Rect2).grow(within).has_point(point):
			continue
		var points: PackedVector2Array = candidate.points
		for index in range(1, points.size()):
			var distance: float = point.distance_to(Geometry2D.get_closest_point_to_segment(point, points[index - 1], points[index]))
			if distance > within:
				continue
			# On a street beats only near one; then the nearer middle.
			var score: float = distance + (0.0 if distance <= float(candidate.get("half_km", 0.0)) else 1.0)
			if score < best_score:
				best_score = score
				best = candidate
	return best
