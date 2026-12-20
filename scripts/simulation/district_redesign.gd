extends RefCounted
## Redesigning a built district's streets: grid lines painted Local,
## Collector or Arterial (StreetLines) on the district as it stands. Streets
## stay where they are; a wider class needs more right of way, so lots on
## the blocks beside it that no longer fit are demolished and rebuilt, their
## residents and jobs moving out. The district pays for the street works,
## the demolition and rebuilding, and compensation. A raised line in an open
## phase becomes region roads the district manages; a built through road is
## not lowered to a local street.

const Roads = preload("res://scripts/simulation/road_link_data.gd")
const StreetLines = preload("res://scripts/simulation/street_lines.gd")
const StreetLayoutOps = preload("res://scripts/simulation/street_layout_ops.gd")
const StreetNetwork = preload("res://scripts/simulation/street_network.gd")
const RoadLand = preload("res://scripts/simulation/road_land.gd")

const LOWERED_BUILT := "a built through road stays a through road"
const NOTHING := "no street changes class"
## Lot works per hectare: demolition, then building again.
const LOT_WORKS_PER_HA := RoadLand.SITE_COST_PER_HA * 2.0
## How near a managed road lies to a through street to be that street (km).
const ON_PATH_KM := 0.004


## Whether a district can be redesigned: one with a street layout, opened.
static func can_redesign(neighborhood) -> bool:
	return neighborhood != null and neighborhood.street_layout != null and neighborhood.development_plan != null and not neighborhood.street_layout.edges.is_empty()


## What painting `street_classes` ({line key: class}) on the district would
## do: {layout (the redesigned copy), edges (changed edge ids), blocks
## (demolished block ids), homes, jobs, cost, street_cost, lot_cost,
## compensation} or {reason}. The classes paint over the district as built.
static func plan(region, neighborhood, street_classes: Dictionary) -> Dictionary:
	if not can_redesign(neighborhood):
		return {"reason": "this district has no streets of its own"}
	var before = neighborhood.street_layout
	var layout = before.copy() # deep: the layout may be shared with other copies of the region
	var opened: int = neighborhood.development_plan.completed_phase
	var changed := PackedInt32Array()
	var street_cost := 0
	for edge_id in range(layout.edges.size()):
		if layout.closed_edges.has(edge_id):
			continue
		var ends: Vector2 = layout.edges[edge_id]
		var old_class: String = layout.classes[edge_id]
		var new_class: String = StreetLines.class_for(street_classes, layout.nodes[int(ends.x)], layout.nodes[int(ends.y)], old_class)
		if new_class == old_class or old_class not in StreetLines.CLASSES:
			continue
		layout.classes[edge_id] = new_class
		changed.append(edge_id)
		var length: float = layout.lengths[edge_id]
		var phase: int = layout.phases[edge_id]
		if phase <= opened:
			street_cost += StreetLayoutOps.edge_cost(new_class, length) # the street is rebuilt
		else:
			layout.phase_costs[phase - 1] += StreetLayoutOps.edge_cost(new_class, length) - StreetLayoutOps.edge_cost(old_class, length)
			layout.phase_upkeep[phase - 1] += StreetLayoutOps.edge_upkeep(new_class, length) - StreetLayoutOps.edge_upkeep(old_class, length)
	if changed.is_empty():
		return {"reason": NOTHING}
	var reason: String = _reclass_paths(layout, neighborhood.development_plan, opened)
	if not reason.is_empty():
		return {"reason": reason}
	# Lots now too close to a street that got wider.
	StreetNetwork.mark_fronts(region, layout)
	var blocks := PackedInt32Array()
	var lot_ha := 0.0
	for block_id in range(mini(before.blocks.size(), layout.blocks.size())):
		var old_block: Dictionary = before.blocks[block_id]
		if old_block.get("demolished", false) or old_block.get("park", false):
			continue
		var old_fronts: PackedByteArray = old_block.get("fronts", PackedByteArray())
		var new_fronts: PackedByteArray = layout.blocks[block_id].get("fronts", PackedByteArray())
		for index in range(mini(old_fronts.size(), new_fronts.size())):
			if new_fronts[index] > old_fronts[index]:
				blocks.append(block_id)
				lot_ha += float(old_block.get("area_ha", 0.0)) if int(old_block.get("phase", 1)) <= opened else 0.0
				break
	var hit: Dictionary = RoadLand._building_displacement(region, neighborhood, [] as Array[PackedVector2Array], blocks)
	var homes: int = int(hit.get("homes_hit", 0))
	var jobs: int = int(hit.get("jobs_hit", 0))
	var compensation: int = roundi(float(homes) * maxf(120000.0, neighborhood.assessed_home_value) + float(jobs) * RoadLand.JOB_COMPENSATION)
	var lot_cost: int = roundi(lot_ha * LOT_WORKS_PER_HA)
	return {"layout": layout, "edges": changed, "blocks": blocks, "homes": homes, "jobs": jobs, "street_cost": street_cost, "lot_cost": lot_cost, "compensation": compensation, "cost": street_cost + lot_cost + compensation}


## Carries the changed classes onto the district's through streets: a path
## raised or lowered takes its streets' class, a line raised from local
## streets becomes a new path. Returns a reason when it cannot be done.
static func _reclass_paths(layout, development_plan, opened: int) -> String:
	var on_path: Dictionary = {}
	for path_index in range(layout.core_paths.size()):
		var path: Dictionary = layout.core_paths[path_index]
		var edges: Array = Array(path.get("edges", []))
		if edges.is_empty():
			continue
		for edge_id in edges:
			on_path[int(edge_id)] = true
		var now: String = layout.classes[int(edges[0])]
		var was: String = path.get("road_class", Roads.COLLECTOR)
		if now == was:
			continue
		if now == Roads.LOCAL and development_plan.core_link_ids.has(path_index):
			return LOWERED_BUILT
		path["road_class"] = now
		path["reclassed"] = true
		layout.core_paths[path_index] = path
	# New through streets from raised local streets.
	var scratch = layout.copy()
	scratch.core_paths = []
	StreetLayoutOps._build_core_paths(scratch)
	for path in scratch.core_paths:
		var fresh := false
		for edge_id in path.get("edges", []):
			if not on_path.has(int(edge_id)):
				fresh = true
				break
		if fresh:
			path["road_class"] = path.get("road_class", Roads.COLLECTOR)
			layout.core_paths.append(path)
	return ""


## Redesigns the district as `plan` found (call plan on this region first).
## `day` dates the rebuilt blocks. Returns {ok, cost, blocks, homes, jobs}.
static func apply(region, neighborhood_id: int, street_classes: Dictionary, day: int) -> Dictionary:
	if neighborhood_id < 0 or neighborhood_id >= region.neighborhoods.size():
		return {"ok": false, "reason": "No such district."}
	var neighborhood = region.neighborhoods[neighborhood_id]
	var found: Dictionary = plan(region, neighborhood, street_classes)
	if found.has("reason"):
		return {"ok": false, "reason": "Not redesigned: %s." % found.reason}
	var city = region.jurisdictions[region.city_jurisdiction_ids[neighborhood.city_id]]
	if not region.dev_mode and int(found.cost) > city.treasury:
		return {"ok": false, "reason": "The town cannot afford it ($%d)." % int(found.cost)}
	var layout = found.layout
	var development_plan = neighborhood.development_plan
	# Managed roads along a reclassed through street take its class.
	for path_index in range(layout.core_paths.size()):
		var path: Dictionary = layout.core_paths[path_index]
		if not path.get("reclassed", false):
			continue
		path.erase("reclassed")
		var road_class: String = path.get("road_class", Roads.COLLECTOR)
		if road_class == Roads.COLLECTOR:
			path.erase("road_class")
		layout.core_paths[path_index] = path
		if road_class == Roads.LOCAL:
			continue
		for link in region.road_links:
			if link.managed_neighborhood_id != neighborhood.id or link.points.size() < 2 or link.road_class == road_class:
				continue
			var middle: Vector2 = link.points[0].lerp(link.points[-1], 0.5)
			if _near(path.points, middle) and _near(path.points, link.points[0]) and _near(path.points, link.points[-1]):
				link.road_class = road_class
				link.lanes_per_direction = Roads.default_lanes(road_class)
	neighborhood.street_layout = layout
	region.road_geometry_revision += 1 # road classes changed: the spatial index keys on them
	RoadLand._displace(neighborhood, int(found.homes), int(found.jobs))
	RoadLand._demolish_blocks(neighborhood, found.blocks, [] as Array[PackedVector2Array])
	RoadLand._rebuild_blocks(neighborhood, found.blocks, [] as Array[PackedVector2Array], day)
	if development_plan.completed_phase > 0:
		StreetNetwork.open_core_paths(region, neighborhood, development_plan.completed_phase, development_plan.installed_multiplier)
		StreetNetwork.stitch(region, layout.bounds.grow(0.01))
	StreetNetwork.mark_fronts(region, neighborhood.street_layout)
	region.road_geometry_revision += 1
	RoadLand._recalculate_neighborhood(region, neighborhood)
	if not region.dev_mode:
		city.treasury -= int(found.cost)
	return {"ok": true, "cost": found.cost, "blocks": found.blocks.size(), "homes": found.homes, "jobs": found.jobs, "neighborhood_id": neighborhood_id}


static func _near(points: PackedVector2Array, point: Vector2) -> bool:
	for index in range(1, points.size()):
		if point.distance_to(Geometry2D.get_closest_point_to_segment(point, points[index - 1], points[index])) < ON_PATH_KM:
			return true
	return false
