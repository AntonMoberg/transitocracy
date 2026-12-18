extends RefCounted
## What the map shows of street policies (StreetPolicies) while the Transit
## drawer is open: treated roads tinted by their treatment, and the stretches
## a policy could not reach marked, with why in a tooltip. Drawn by the 2D map
## (RegionMap) and the City's 3D view alike.

const Section = preload("res://scripts/simulation/street_cross_section.gd")
const Policies = preload("res://scripts/simulation/street_policies.gd")

const COLORS := {
	Section.TRAM_LANE: Color("a0712c"), Section.BUS_LANE: Color("c0392b"), Section.BIKE_PROTECTED: Color("1f7a46"),
	Section.BIKE_LANE: Color("4caf6a"), Section.NO_PARKING: Color("7f8a94"), Section.NARROW_LANES: Color("8e7cc3"),
}
const GAP_COLOR := Color("e67e22")


## [{points, color, gap, text}]: treated roads, then gaps.
static func items(region) -> Array:
	var result: Array = []
	if region == null or region.street_policies.is_empty():
		return result
	for link in region.road_links:
		if not link.treatments.is_empty():
			var kind: String = _shown(Section.link_section(link), link.treatments)
			if kind != "":
				result.append({"points": link.points, "color": COLORS[kind], "gap": false, "text": Policies.KIND_NAMES[kind]})
	for neighborhood in region.neighborhoods:
		var layout = neighborhood.street_layout
		if layout == null or layout.treatments.is_empty():
			continue
		for edge_id in layout.treatments:
			if edge_id >= layout.edges.size():
				continue
			var kind: String = _shown(Section.edge_section(layout, edge_id), layout.treatments[edge_id])
			if kind != "":
				var ends: Vector2 = layout.edges[edge_id]
				result.append({"points": layout.edge_paths.get(edge_id, PackedVector2Array([layout.nodes[int(ends.x)], layout.nodes[int(ends.y)]])),
					"color": COLORS[kind], "gap": false, "text": Policies.KIND_NAMES[kind]})
	for policy in region.street_policies:
		var covered: Dictionary = region.street_policy_coverage.get(int(policy.id), {})
		for gap in covered.get("gaps", []):
			var facts: Dictionary = Policies.road(region, gap.ref)
			if facts.is_empty():
				continue
			result.append({"points": facts.points, "color": GAP_COLOR, "gap": true,
				"text": "%s missing here: %s" % [Policies.KIND_NAMES.get(policy.kind, "Policy"), gap.reason]})
	return result


## The treatment a road is tinted by: the first applied, in fitting order.
static func _shown(section: String, treatments: Dictionary) -> String:
	for kind in Section.TREATMENTS:
		if not treatments.has(kind):
			continue
		match kind:
			Section.BUS_LANE:
				if Section.count(section, Section.BUS, 1, Section.SIDE_RIGHT) + Section.count(section, Section.BUS, 1, Section.SIDE_LEFT) > 0:
					return kind
			Section.TRAM_LANE:
				if Section.count(section, Section.TRAM, 1, Section.SIDE_RIGHT) > 0:
					return kind
			Section.BIKE_LANE, Section.BIKE_PROTECTED:
				if Section.count(section, Section.BIKE, 1, Section.SIDE_RIGHT) + Section.count(section, Section.BIKE, 1, Section.SIDE_LEFT) > 0:
					return kind
			Section.NO_PARKING:
				if Section.parking(section) <= 0.0:
					return kind
	# Narrow lanes alone show only where nothing else does.
	return Section.NARROW_LANES if treatments.has(Section.NARROW_LANES) else ""


## The text for a point on the map: the nearest marked road within `reach_km`,
## gaps first ("" for none).
static func text_at(overlay: Array, point: Vector2, reach_km: float) -> String:
	var best: float = reach_km
	var found: String = ""
	for gap_first in [true, false]:
		for item in overlay:
			if bool(item.gap) != gap_first:
				continue
			var path: PackedVector2Array = item.points
			for index in range(1, path.size()):
				var distance: float = point.distance_to(Geometry2D.get_closest_point_to_segment(point, path[index - 1], path[index]))
				if distance < best:
					best = distance
					found = item.text
		if found != "":
			return found
	return found
