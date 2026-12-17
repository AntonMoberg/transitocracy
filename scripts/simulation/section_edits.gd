extends RefCounted
## The street editor's work (Roads › Street section, SectionTool): change a
## street's strips within its right of way, or past it on a road, which then
## takes land as a new road does (RoadLand). Runs on the region copy of a
## RoadRebuild.edit, so the change is undone with the region.
##
## A target is {"link_id": id} for a road, or {"neighborhood_id": n,
## "edge_id": e} for a district street.

const Section = preload("res://scripts/simulation/street_cross_section.gd")
const Geography = preload("res://scripts/simulation/state_geography.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")
const RoadLand = preload("res://scripts/simulation/road_land.gd")
const StreetNames = preload("res://scripts/simulation/street_names.gd")

## Rebuilding a metre of a strip's width along a kilometre of street, each
## side (kerbs moved, new paving).
const REBUILD_PER_M_KM := 45000.0
## Repainting a kilometre of a lane for another use (car lane to bus lane).
const REPAINT_PER_KM := 12000.0
## Laying a kilometre of tram track pair, with its wires.
const TRAM_PER_KM := 2600000.0
## Riders an hour each way: a bus lane (a bus a minute) and a tram track
## (a tram every two minutes).
const BUS_LANE_RIDERS_HR := 4000.0
const TRAM_RIDERS_HR := 6000.0
## A street widened past its right of way takes land by the rules for an
## arterial (RoadLand): one block depth beside it is rebuilt and the
## streets crossing it are kept.
const LAND_CLASS := "Arterial"


## What the editor shows of a target: {ok, name, road_class, section (id),
## stored, points, length_km, owner_id, managed}; {ok: false, reason}.
static func target_info(region, target: Dictionary) -> Dictionary:
	if target.has("link_id"):
		var index: int = RoadGraph.link_index(region, int(target.link_id))
		if index < 0:
			return {"ok": false, "reason": "Select an open road."}
		var link = region.road_links[index]
		return {"ok": true, "name": link.street_name if link.street_name != "" else "%s %d" % [link.road_class, link.id], "road_class": link.road_class,
			"section": Section.link_section(link), "stored": link.section, "points": link.points, "length_km": link.length_km,
			"owner_id": link.owner_jurisdiction_id, "highway": link.road_class == Roads.HIGHWAY}
	var neighborhood_id: int = int(target.get("neighborhood_id", -1))
	if neighborhood_id < 0 or neighborhood_id >= region.neighborhoods.size() or region.neighborhoods[neighborhood_id].street_layout == null:
		return {"ok": false, "reason": "Select a street."}
	var neighborhood = region.neighborhoods[neighborhood_id]
	var layout = neighborhood.street_layout
	var edge_id: int = int(target.get("edge_id", -1))
	if edge_id < 0 or edge_id >= layout.edges.size() or layout.closed_edges.has(edge_id):
		return {"ok": false, "reason": "Select an open street."}
	var ends: Vector2 = layout.edges[edge_id]
	var points: PackedVector2Array = layout.edge_paths.get(edge_id, PackedVector2Array([layout.nodes[int(ends.x)], layout.nodes[int(ends.y)]]))
	var street_name: String = String(layout.street_names.get(StreetNames.local_key(layout.city_id, points), ""))
	return {"ok": true, "name": street_name if street_name != "" else "Street in %s" % neighborhood.name, "road_class": layout.classes[edge_id],
		"section": Section.edge_section(layout, edge_id), "stored": String(layout.sections.get(edge_id, "")), "points": points,
		"length_km": layout.lengths[edge_id], "owner_id": region.city_jurisdiction_ids[neighborhood.city_id], "highway": false}


## Cars an hour each way and transit riders an hour each way a section carries.
static func capacity(road_class: String, id: String) -> Dictionary:
	return {
		"cars": RoadGraph.capacity_per_lane(road_class) * Section.car_lanes(id),
		"riders": BUS_LANE_RIDERS_HR * Section.count(id, Section.BUS) + TRAM_RIDERS_HR * Section.count(id, Section.TRAM),
	}


## The same, for each direction: [forward (right side), back (left side)].
static func capacity_each_way(road_class: String, id: String) -> Array:
	var result: Array = []
	for side in [Section.SIDE_RIGHT, Section.SIDE_LEFT]:
		result.append({
			"cars": RoadGraph.capacity_per_lane(road_class) * Section.count(id, Section.CAR, 1, side),
			"riders": BUS_LANE_RIDERS_HR * Section.count(id, Section.BUS, 1, side) + TRAM_RIDERS_HR * Section.count(id, Section.TRAM, 1, side),
		})
	return result


## Building `length_km` of a new road of this section: a lane each way per
## moving strip at the class's price, and the tram tracks.
static func build_cost(road_class: String, id: String, length_km: float) -> int:
	var lanes: float = (Section.moving_lanes(id, 1, Section.SIDE_RIGHT) + Section.moving_lanes(id, 1, Section.SIDE_LEFT)) * 0.5
	var tram: float = 0.5 * (mini(1, Section.count(id, Section.TRAM, 1, Section.SIDE_RIGHT)) + mini(1, Section.count(id, Section.TRAM, 1, Section.SIDE_LEFT)))
	return roundi(length_km * (Roads.construction_cost(road_class) * maxf(1.0, lanes) + TRAM_PER_KM * tram))


## The cost of rebuilding `before` as `after` along `length_km` of street:
## strips that change are rebuilt (a lane that only changes use is
## repainted), and new tram tracks are laid.
static func rebuild_cost(before: String, after: String, length_km: float) -> int:
	var rebuilt := 0.0
	var repainted := 0
	var tracks := 0.0
	for side in [Section.SIDE_RIGHT, Section.SIDE_LEFT]:
		var old_strips: Array = Section.layout(before, 1, side)
		for placed in Section.layout(after, 1, side):
			if placed[0] == Section.RESERVE:
				continue
			var same := false
			var lane := false
			for old in old_strips:
				if absf(float(old[1]) - float(placed[1])) < 0.01 and absf(float(old[2]) - float(placed[2])) < 0.01:
					same = old[0] == placed[0]
					lane = old[0] in Section.MOVING and placed[0] in Section.MOVING and placed[0] != Section.TRAM and old[0] != Section.TRAM
					break
			if same:
				continue
			if lane:
				repainted += 1
			else:
				rebuilt += float(placed[2]) - float(placed[1])
		# A track pair (TRAM_PER_KM) is a track each side.
		tracks += 0.5 * maxi(0, Section.count(after, Section.TRAM, 1, side) - Section.count(before, Section.TRAM, 1, side))
	return roundi(length_km * (rebuilt * REBUILD_PER_M_KM + float(repainted) * REPAINT_PER_KM + tracks * TRAM_PER_KM))


## The change of a target's section to `after`: {ok, reason, problems,
## cost, rebuild_cost, land (RoadLand.preview, or {} within the right of
## way), capacity_before, capacity_after, row_before, row_after}.
static func preview(region, target: Dictionary, after: String) -> Dictionary:
	var info: Dictionary = target_info(region, target)
	if not info.ok:
		return info
	var before: String = info.section
	var result: Dictionary = {"ok": false, "reason": "", "problems": PackedStringArray(), "cost": 0, "rebuild_cost": 0, "land": {},
		"capacity_before": capacity(info.road_class, before), "capacity_after": capacity(info.road_class, after),
		"row_before": Section.row_m(before), "row_after": Section.row_m(after), "before": before, "after": after}
	if info.highway:
		result.reason = "Highways keep their section."
		return result
	if after == before:
		result.reason = "No change."
		return result
	# The strips may use the width of the street as built, even where its
	# right of way is narrower (local streets fill theirs to the lots).
	var problems: PackedStringArray = Section.problems(after, Section.used_m(before))
	result.problems = problems
	if not problems.is_empty():
		result.reason = problems[0]
		return result
	if target.has("link_id") and Section.car_lanes(after) == 0 and Section.car_lanes(before) > 0:
		var index: int = RoadGraph.link_index(region, int(target.link_id))
		if region.road_links[index].map_major:
			result.reason = "A main road through the region keeps a car lane each way."
			return result
	result.rebuild_cost = rebuild_cost(before, after, info.length_km)
	result.cost = result.rebuild_cost
	if Section.row_m(after) > Section.row_m(before) + 0.01:
		if not target.has("link_id"):
			result.reason = "The district's right of way is %.1f m; zone the district wider to widen its streets past it." % Section.row_m(before)
			return result
		# Land is taken as for an arterial: streets crossing it are kept.
		var land: Dictionary = RoadLand.preview(region, info.points, LAND_CLASS, [], after)
		var held: Dictionary = RoadLand.preview(region, info.points, LAND_CLASS, [], before)
		land["cost"] = maxi(0, int(land.cost) - int(held.cost))
		result.land = land
		result.cost += int(land.cost)
	if not region.dev_mode and region.jurisdictions[int(info.owner_id)].treasury < float(result.cost):
		result.reason = "Insufficient treasury funds."
		return result
	result.ok = true
	return result


## Applies a preview's change (on the worker's region copy).
static func apply(region, target: Dictionary, after: String) -> Dictionary:
	var checked: Dictionary = preview(region, target, after)
	if not checked.ok:
		return {"ok": false, "reason": checked.reason}
	var info: Dictionary = target_info(region, target)
	if not region.dev_mode:
		region.jurisdictions[int(info.owner_id)].treasury -= float(checked.cost)
	if target.has("link_id"):
		var link = region.road_links[RoadGraph.link_index(region, int(target.link_id))]
		link.section = _stored(after, link.road_class, Section.car_lanes(after))
		link.lanes_per_direction = Section.car_lanes(after)
		if not checked.land.is_empty():
			RoadLand.release_link(region, link.id)
			RoadLand.apply(region, link.points, LAND_CLASS, -1, checked.land, after, link.id)
		_refront(region, Geography._bounds(link.points))
		region.road_geometry_revision += 1
	else:
		var neighborhood = region.neighborhoods[int(target.neighborhood_id)]
		# Layouts are shared with undo's copy of the region: edit a copy.
		neighborhood.street_layout = neighborhood.street_layout.copy()
		var layout = neighborhood.street_layout
		var road_class: String = layout.classes[int(target.edge_id)]
		var default: String = Section.resolve("@" + Section._number(float(layout.row_widths[road_class])) if layout.row_widths.has(road_class) else "", road_class, 1)
		if after == default:
			layout.sections.erase(int(target.edge_id))
		else:
			layout.sections[int(target.edge_id)] = after
		var edge: Vector2 = layout.edges[int(target.edge_id)]
		_refront(region, Geography._bounds(layout.edge_paths.get(int(target.edge_id), PackedVector2Array([layout.nodes[int(edge.x)], layout.nodes[int(edge.y)]]))))
		region.road_geometry_revision += 1
	return {"ok": true, "reason": "", "cost": checked.cost, "before": checked.before, "after": after}


## The blocks beside a street whose width changed move their kerbs to it:
## every district near `box` marks its blocks' fronts again (on a copy of its
## layout, as undo keeps the old one).
static func _refront(region, box: Rect2) -> void:
	var StreetNetwork = load("res://scripts/simulation/street_network.gd")
	for neighborhood in region.neighborhoods:
		var layout = neighborhood.street_layout
		if layout == null or layout.blocks.is_empty() or not layout.bounds.grow(0.03).intersects(box.grow(0.03)):
			continue
		neighborhood.street_layout = layout.copy()
		StreetNetwork.mark_fronts(region, neighborhood.street_layout)


## What a road stores for a section: "" for its class's preset, "@m" for
## the preset on a wider right of way, else the id.
static func _stored(id: String, road_class: String, lanes: int) -> String:
	var preset: String = Section.preset_id(road_class, lanes)
	if id == preset:
		return ""
	if id.begins_with(preset + "@"):
		return id.substr(preset.length())
	return id
