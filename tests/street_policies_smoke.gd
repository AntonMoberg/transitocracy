extends SceneTree
## Street policies (StreetPolicies): a bus line's own lanes on the roads it
## runs along, fitted into each road's right of way; they follow a reroute and
## lapse with the line; corridor and area policies; the earlier policy keeps
## its room; enacting charges for newly covered roads only; repealing is free.

const TestWorld = preload("res://tests/test_world.gd")
const LineSmoke = preload("res://tests/transit_line_smoke.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const Policies = preload("res://scripts/simulation/street_policies.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const RegionSnapshot = preload("res://scripts/simulation/region_snapshot.gd")
var errors: Array[String] = []


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var built: Dictionary = TestWorld.build(1729)
	var region = built.region
	var city_id: int = LineSmoke.busiest_city(region)
	var city_area: int = region.city_jurisdiction_ids[city_id]
	var points: Array = LineSmoke.stop_points_across(region, city_id, 7)
	var plan: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.BUS, points)
	if not plan.ok:
		return _finish("no bus line: %s" % plan.reason)
	var line: Dictionary = TransitNetwork.add_line(region, plan.line, 0)
	var line_id: int = int(line.id)
	_check(_treated(region).is_empty(), "no road has treatments before a policy")
	# Own lanes where they fit.
	var treasury: float = region.jurisdictions[city_area].treasury
	var own: Dictionary = Policies.set_line_priority(region, line_id, Policies.PRIORITY_OWN, 1)
	_check(own.ok and own.cost > 0, "a line's own lanes are paid for (%s)" % str(own))
	_check(is_equal_approx(region.jurisdictions[city_area].treasury, treasury - own.cost), "the city pays")
	var policy: Dictionary = Policies.line_policy(region, line_id)
	var covered: Dictionary = region.street_policy_coverage[int(policy.id)]
	print("Own lanes: %.2f km applied, %.2f km missing, %d gaps: %s" % [covered.km_applied, covered.km_missing, covered.gaps.size(), Policies.coverage_text(region, int(policy.id))])
	_check(covered.km_applied > 0.2, "the line gets its own lanes somewhere")
	var refs: Array = Policies.line_roads(region, Policies.find_line(region, line_id))
	_check(not refs.is_empty(), "the line's roads are matched")
	var bus_roads: Array = _treated(region, Section.BUS_LANE)
	_check(not bus_roads.is_empty(), "roads along the line carry bus lanes")
	for link in bus_roads:
		var section: String = Section.link_section(link)
		_check(Section.used_m(section) <= Section.row_m(Section.base_link_section(link)) + 0.02, "road %d is no wider than its right of way" % link.id)
		_check(Section.car_lanes(section) == link.lanes_per_direction or Section.count(section, Section.BUS) == 0, "without a road diet road %d keeps its car lanes" % link.id)
	for gap in covered.gaps:
		_check(gap.reason in [Section.NO_ROOM, Section.LAST_CAR_LANE, Section.NEEDS_DIET, Section.BESIDE_TRANSIT, Section.NOT_HERE, Policies.TAKEN], "a gap says why (%s)" % gap.reason)
	# A line run back and forth has lanes both ways; a tram turning back at a
	# platform on one side runs on that side alone near the tip, so a short
	# street there gets its lane on that side only.
	for ref in refs:
		_check(String(Policies.line_sides(region, Policies.find_line(region, line_id)).get(Policies.key_of(ref), Section.BOTH)) == Section.BOTH, "the open line's lanes run both ways")
	var stub = null
	for link in region.road_links:
		if link.road_class == "Arterial" and link.points.size() == 2 and link.length_km > 0.06 and link.length_km < 0.12:
			stub = link
			break
	if stub != null:
		for single in [[1, Section.FORWARD], [-1, Section.REVERSE], [0, Section.BOTH]]:
			var turning := {"id": -5, "mode": "Tram", "city_id": city_id, "loop": true, "path_points": PackedVector2Array([stub.points[0], stub.points[1], stub.points[0]]), "turnbacks": [{"tip": stub.points[1], "single": single[0]}]}
			var side: String = String(Policies.line_sides(region, turning).get("r%d" % stub.id, ""))
			_check(side == single[1], "a terminus with its platform on side %d takes the %s side (%s)" % [single[0], single[1], side])
	# A worker's copy keeps them.
	var copy = RegionSnapshot.copy_region(region)
	_check(_treated(copy, Section.BUS_LANE).size() == bus_roads.size(), "a region copy keeps the treatments")
	# Allowing a road diet covers at least as much and charges only new roads.
	var diet: Dictionary = Policies.set_line_priority(region, line_id, Policies.PRIORITY_DIET, 2)
	var diet_cover: Dictionary = region.street_policy_coverage[int(policy.id)]
	_check(diet_cover.km_applied >= covered.km_applied - 0.001, "a road diet covers at least as much (%.2f vs %.2f km)" % [diet_cover.km_applied, covered.km_applied])
	_check(int(Policies.line_policy(region, line_id).id) == int(policy.id), "changing the option keeps the policy")
	_check(diet.cost == 0 or diet_cover.km_applied > covered.km_applied, "nothing is charged twice")
	var again: Dictionary = Policies.resolve(region)
	_check(again.charged.is_empty() and not again.changed, "resolving again changes and charges nothing")
	# Reroute: the line's first stops only. Its lanes follow; only new roads are charged.
	var before_keys: Dictionary = {}
	for link in _treated(region, Section.BUS_LANE):
		before_keys[link.id] = true
	var shorter: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.BUS, points.slice(0, 3))
	if shorter.ok:
		TransitNetwork.replace_line(region, line_id, shorter.line, false)
		var rerouted: Dictionary = Policies.resolve(region)
		var after: Array = _treated(region, Section.BUS_LANE)
		_check(after.size() < before_keys.size(), "a shorter line keeps fewer bus lanes (%d of %d)" % [after.size(), before_keys.size()])
		var newly := 0
		for link in after:
			if not before_keys.has(link.id):
				newly += 1
		_check(newly > 0 or rerouted.charged.is_empty(), "only new stretches are charged")
	# A corridor: a painted bike lane on one collector.
	var collector = null
	for link in region.road_links:
		if link.road_class == "Collector" and link.treatments.is_empty() and region.city_id_at_point(link.points[0]) == city_id and link.length_km > 0.1:
			collector = link
			break
	if collector != null:
		var bike: Dictionary = Policies.enact(region, Section.BIKE_LANE, {Policies.CORRIDOR: [{"link_id": collector.id}]})
		_check(bike.ok and collector.treatments.has(Section.BIKE_LANE), "a corridor policy treats its road")
		_check(Section.count(Section.link_section(collector), Section.BIKE) > 0, "the collector gets bike lanes")
	# An area: protected bike lanes on the city's arterials and collectors.
	var bus_before: Dictionary = {}
	for link in _treated(region, Section.BUS_LANE):
		bus_before[link.id] = Section.count(Section.link_section(link), Section.BUS)
	var treasury_area: float = region.jurisdictions[city_area].treasury
	var area: Dictionary = Policies.enact(region, Section.BIKE_PROTECTED, {Policies.AREA: city_area, "classes": ["Collector", "Arterial"]})
	_check(area.ok and _treated(region, Section.BIKE_PROTECTED).size() > 3, "an area policy treats the city's main roads (%d)" % _treated(region, Section.BIKE_PROTECTED).size())
	for link_id in bus_before:
		var link = region.road_links[region.road_links.find(region.road_links.filter(func(one) -> bool: return one.id == link_id)[0])]
		_check(Section.count(Section.link_section(link), Section.BUS) == bus_before[link_id], "the earlier bus lanes keep their room on road %d" % link_id)
	# Repeal: free, and the strips come back.
	var treasury_repeal: float = region.jurisdictions[city_area].treasury
	_check(treasury_repeal <= treasury_area, "enacting charges")
	Policies.repeal(region, int(area.policy_id))
	_check(region.jurisdictions[city_area].treasury == treasury_repeal and _treated(region, Section.BIKE_PROTECTED).is_empty(), "repealing is free and takes the lanes away")
	# The line goes: its policy lapses.
	TransitNetwork.remove_line(region, line_id)
	Policies.resolve(region)
	_check(_treated(region, Section.BUS_LANE).is_empty(), "a removed line's lanes go")
	_check(region.street_policy_coverage[int(policy.id)].lapsed, "its policy lapses")
	_finish()


func _treated(region, kind: String = "") -> Array:
	return region.road_links.filter(func(link) -> bool: return not link.treatments.is_empty() and (kind == "" or link.treatments.has(kind)))


func _finish(fatal: String = "") -> void:
	if fatal != "":
		errors.append(fatal)
	for error in errors:
		push_error(error)
	quit(1 if not errors.is_empty() else 0)


func _check(ok: bool, message: String) -> void:
	if not ok:
		errors.append(message)
