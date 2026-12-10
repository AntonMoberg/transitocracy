extends RefCounted
## Predefined districts the player places (docs/organic_growth_plan.md,
## "Placed districts"). A template is an outline on a grid of CELL_KM cells
## and an interior: a street grid whose blocks are so many cells wide and deep
## (Sunset-style 5×2, square 2×2 or 3×3, …). Its edges stay straight, so districts fit together and snap to each other and
## to the main roads.
##
## A placement is {template, origin, axis}: the template's cell (0, 0) at
## `origin`, its x cells along `axis`. snap() finds one near the cursor;
## check() says whether it can be built; apply() lays out its streets and
## starts it growing.

const AreaGrowth = preload("res://scripts/simulation/area_growth_planner.gd")
const DevelopmentPlanner = preload("res://scripts/simulation/development_planner.gd")
const StreetPatterns = preload("res://scripts/simulation/street_patterns.gd")
const Geography = preload("res://scripts/simulation/state_geography.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")
const UrbanFabric = preload("res://scripts/simulation/urban_fabric.gd")

## The standard unit: districts and blocks are whole cells.
const CELL_KM := 0.04
## A template edge this close to a district edge or main road snaps onto it.
const SNAP_KM := 0.09
## Overlap with another district tolerated (rounding along shared edges).
const OVERLAP_KM2 := 0.0004
## A main road may run along a district's edge, not through it.
const ROAD_INSIDE_KM := 0.015
## A district may take in a river or lake (its blocks are clipped to the
## banks, which turn green, and a collector bridges to the far bank), but
## not be mostly water.
const MAX_WATER_SHARE := 0.6
## Blocks left to build on once the water is cut away.
const MIN_BUILDABLE_BLOCKS := 2

## The shapes. A template is a shape, a block size in cells and a district
## size in blocks, named by its id "<shape>:<bw>x<bh>:<w>x<h>[x<arm>]":
## "rect:4x2:4x4" is a rectangle four blocks by four, each block 4 × 2 cells
## (160 × 80 m). L- and T-shapes have a third size, the arm: an L's legs and
## a T's stem and bar are that many blocks thick.
const SHAPES := [
	{"id": "rect", "name": "Rectangle", "min": [1, 1], "arm": false},
	{"id": "l", "name": "L-shape", "min": [2, 2], "arm": true},
	{"id": "t", "name": "T-shape", "min": [3, 2], "arm": true},
]
## Block sizes offered, in cells [along, across]: as in real grid cities, a
## block is at most about 80 m deep (two rows of lots back to back) and
## 200 m long.
const BLOCK_SIZES := [[2, 2], [3, 2], [4, 2], [5, 2]]
const MAX_BLOCK_CELLS := Vector2i(5, 2)
## District sizes offered, in blocks.
const MAX_BLOCKS := 10
## Templates the tests and tools try: one of each kind of district.
const PRESETS := ["rect:5x2:2x5", "rect:5x2:4x5", "rect:3x2:4x4", "rect:2x2:4x4", "l:4x2:4x8x2", "t:3x2:6x8x2", "rect:4x2:3x3"]


## A template id; `blocks` is [width, depth] or [width, depth, arm].
static func make_id(shape: String, block: Array, blocks: Array) -> String:
	var id := "%s:%dx%d:%dx%d" % [shape, block[0], block[1], blocks[0], blocks[1]]
	if blocks.size() > 2 and shape != "rect":
		id += "x%d" % blocks[2]
	return id


## The template an id names: {id, shape, short, name, cells (outline in
## cells), block, blocks, pattern}; {} for a bad id.
static func by_id(template_id: String) -> Dictionary:
	var parts: PackedStringArray = template_id.split(":")
	if parts.size() != 3:
		return {}
	var shape: Dictionary = {}
	for option in SHAPES:
		if option.id == parts[0]:
			shape = option
	var block: PackedStringArray = parts[1].split("x")
	var size: PackedStringArray = parts[2].split("x")
	if shape.is_empty() or block.size() != 2 or size.size() < 2:
		return {}
	var bw: int = clampi(int(block[0]), 1, MAX_BLOCK_CELLS.x)
	var bh: int = clampi(int(block[1]), 1, MAX_BLOCK_CELLS.y)
	var w: int = clampi(int(size[0]), shape.min[0], MAX_BLOCKS)
	var h: int = clampi(int(size[1]), shape.min[1], MAX_BLOCKS)
	var outline: Array = []
	var arm := 0
	match shape.id:
		"rect":
			outline = [[0, 0], [w, 0], [w, h], [0, h]]
		"l":
			# Legs `arm` thick: along the bottom and up the left side.
			arm = clampi(int(size[2]) if size.size() > 2 else maxi(1, mini(w, h) / 2), 1, mini(w, h) - 1)
			outline = [[0, 0], [w, 0], [w, arm], [arm, arm], [arm, h], [0, h]]
		"t":
			# A bar `arm` deep along the bottom; a stem `arm` wide from its middle.
			arm = clampi(int(size[2]) if size.size() > 2 else maxi(1, roundi(float(w) / 3.0)), 1, mini(w - 2, h - 1))
			var left: int = (w - arm) / 2
			outline = [[0, 0], [w, 0], [w, arm], [left + arm, arm], [left + arm, h], [left, h], [left, arm], [0, arm]]
	var cells: Array = []
	for corner in outline:
		cells.append([corner[0] * bw, corner[1] * bh])
	# Small square blocks are a fine downtown grid.
	var pattern: String = StreetPatterns.GRID
	if bw <= 2 and bh <= 2:
		pattern = StreetPatterns.FINE_GRID
	var blocks: Array = [w, h, arm] if shape.arm else [w, h]
	var arm_text: String = " (arm %d)" % arm if shape.arm else ""
	return {"id": make_id(shape.id, [bw, bh], blocks), "shape": shape.id, "short": shape.name, "cells": cells, "block": [bw, bh], "blocks": blocks, "pattern": pattern,
		"name": "%s · %d × %d blocks%s of %d × %d m" % [shape.name, w, h, arm_text, bw * roundi(CELL_KM * 1000.0), bh * roundi(CELL_KM * 1000.0)]}


## The outline in km, unplaced: cell (0, 0) at the origin, x along +x.
static func local_outline(template: Dictionary) -> PackedVector2Array:
	var result := PackedVector2Array()
	for cell in template.cells:
		result.append(Vector2(float(cell[0]), float(cell[1])) * CELL_KM)
	return result


static func size_km(template: Dictionary) -> Vector2:
	var high := Vector2.ZERO
	for cell in template.cells:
		high = high.max(Vector2(float(cell[0]), float(cell[1])))
	return high * CELL_KM


## The outline in the world for a placement.
static func outline(placement: Dictionary) -> PackedVector2Array:
	var template: Dictionary = by_id(placement.template)
	var axis: Vector2 = placement.axis
	var normal: Vector2 = axis.orthogonal()
	var result := PackedVector2Array()
	for point in local_outline(template):
		result.append(placement.origin + axis * point.x + normal * point.y)
	return result


## Lines a district snaps to near `box`: edges of other districts and main
## roads (arterials, collectors), as [first, last, kind].
static func snap_lines(region, box: Rect2) -> Array:
	var lines: Array = []
	for neighborhood in region.neighborhoods:
		var layout = neighborhood.street_layout
		if layout == null or not layout.bounds.intersects(box):
			continue
		var grid: Vector2 = layout.grid_axis.normalized() if layout.grid_axis.length_squared() > 0.01 else Vector2.ZERO
		for index in range(layout.polygon.size()):
			var a: Vector2 = layout.polygon[index]
			var b: Vector2 = layout.polygon[(index + 1) % layout.polygon.size()]
			if a.distance_to(b) <= 0.02 or not Rect2(a, Vector2.ZERO).expand(b).intersects(box):
				continue
			# Only edges along the district's own grid: a hexagon's slanted
			# sides would turn the newcomer off the town grid.
			if grid != Vector2.ZERO:
				var along: float = absf((b - a).normalized().dot(grid))
				if along > 0.02 and along < 0.9998:
					continue
			lines.append([a, b, "district"])
	for link in region.road_links:
		if link.road_class not in [Roads.ARTERIAL, Roads.COLLECTOR] or link.points.size() < 2:
			continue
		if not Geography._bounds(link.points).intersects(box):
			continue
		for index in range(1, link.points.size()):
			var a: Vector2 = link.points[index - 1]
			var b: Vector2 = link.points[index]
			if a.distance_to(b) > 0.02 and Rect2(a, Vector2.ZERO).expand(b).intersects(box):
				lines.append([a, b, "road"])
	return lines


## A placement of the template centred near `cursor`, turned `quarter`
## quarter turns from the town grid, snapped onto nearby district edges and
## main roads: it turns to the nearest one's direction and slides so its
## edges lie on them (on two at a corner). Without any, it sits on the town's
## cell grid. Returns the placement with "snapped" (what it snapped to).
static func snap(region, city_id: int, template_id: String, cursor: Vector2, quarter: int = 0) -> Dictionary:
	var template: Dictionary = by_id(template_id)
	if template.is_empty():
		return {}
	var city: Dictionary = region.cities[city_id]
	var grid_axis: Vector2 = city.get("street_axis", Vector2.RIGHT)
	if grid_axis.length_squared() < 0.01:
		grid_axis = Vector2.RIGHT
	grid_axis = grid_axis.normalized()
	var wanted: float = grid_axis.angle() + float(posmod(quarter, 4)) * PI * 0.5
	var size: Vector2 = size_km(template)
	var reach: float = size.length() * 1.5 + SNAP_KM
	var lines: Array = snap_lines(region, Rect2(cursor, Vector2.ZERO).grow(reach))
	# Direction: the nearest line's, turned to the wanted quarter.
	var axis: Vector2 = Vector2.from_angle(wanted)
	var first := _placed(template_id, cursor, axis)
	var nearest: Array = []
	var nearest_distance: float = SNAP_KM
	for line in lines:
		var distance: float = _distance_to_outline(outline(first), line[0], line[1])
		if distance < nearest_distance:
			nearest_distance = distance
			nearest = line
	var snapped: Array = []
	if not nearest.is_empty():
		var direction: Vector2 = (nearest[1] - nearest[0]).normalized()
		var best_turn := 0
		for turn in range(4):
			if absf(angle_difference(direction.angle() + float(turn) * PI * 0.5, wanted)) < absf(angle_difference(direction.angle() + float(best_turn) * PI * 0.5, wanted)):
				best_turn = turn
		axis = direction.rotated(float(best_turn) * PI * 0.5)
	var placement := _placed(template_id, cursor, axis)
	# Slide along each of the two directions onto the nearest parallel line
	# that leaves it beside the districts there, not on top of them.
	for direction in [axis, axis.orthogonal()]:
		var shift: Variant = null
		# Over a district, it may be pushed out to the district's edge
		# however far that is; otherwise it snaps within SNAP_KM.
		var limit: float = size.length() if _overlaps_district(region, outline(placement)) else SNAP_KM
		for option in _shifts(outline(placement), lines, direction, limit):
			var moved: Dictionary = placement.duplicate()
			moved.origin = placement.origin + direction * float(option[0])
			if not _overlaps_district(region, outline(moved)):
				shift = option
				break
		if shift != null:
			placement.origin += direction * float(shift[0])
			snapped.append(shift[1])
		elif absf(angle_difference(axis.angle(), grid_axis.angle())) < 0.01 or absf(absf(angle_difference(axis.angle(), grid_axis.angle())) - PI * 0.5) < 0.01 or absf(absf(angle_difference(axis.angle(), grid_axis.angle())) - PI) < 0.01:
			# On the town grid: whole cells from the town centre.
			var along: float = (placement.origin - city.center_km).dot(direction)
			placement.origin += direction * (snappedf(along, CELL_KM) - along)
	placement["snapped"] = snapped
	return placement


static func _placed(template_id: String, cursor: Vector2, axis: Vector2) -> Dictionary:
	var size: Vector2 = size_km(by_id(template_id))
	return {"template": template_id, "origin": cursor - axis * size.x * 0.5 - axis.orthogonal() * size.y * 0.5, "axis": axis}


static func _distance_to_outline(polygon: PackedVector2Array, a: Vector2, b: Vector2) -> float:
	var best := INF
	for index in range(polygon.size()):
		var c: Vector2 = polygon[index]
		var d: Vector2 = polygon[(index + 1) % polygon.size()]
		if Geometry2D.segment_intersects_segment(a, b, c, d) != null:
			return 0.0
		for point in [c, d]:
			best = minf(best, point.distance_to(Geometry2D.get_closest_point_to_segment(point, a, b)))
		for point in [a, b]:
			best = minf(best, point.distance_to(Geometry2D.get_closest_point_to_segment(point, c, d)))
	return best


## Moves along `direction` that put an outline edge across it onto a
## parallel snap line beside it, shortest first: [shift km, kind].
static func _shifts(polygon: PackedVector2Array, lines: Array, direction: Vector2, limit: float = SNAP_KM) -> Array:
	var options: Array = []
	for index in range(polygon.size()):
		var c: Vector2 = polygon[index]
		var d: Vector2 = polygon[(index + 1) % polygon.size()]
		var edge: Vector2 = (d - c).normalized()
		if absf(edge.dot(direction)) > 0.02:
			continue
		for line in lines:
			var a: Vector2 = line[0]
			var b: Vector2 = line[1]
			if absf((b - a).normalized().cross(edge)) > 0.02:
				continue
			# They must lie side by side, not end to end.
			var t0: float = (a - c).dot(edge)
			var t1: float = (b - c).dot(edge)
			if maxf(t0, t1) < 0.02 or minf(t0, t1) > c.distance_to(d) - 0.02:
				continue
			var shift: float = (a - c).dot(direction)
			if absf(shift) < limit:
				options.append([shift, line[2]])
	options.sort_custom(func(x: Array, y: Array) -> bool: return absf(float(x[0])) < absf(float(y[0])))
	return options


static func _overlaps_district(region, polygon: PackedVector2Array) -> bool:
	var box: Rect2 = Geography._bounds(polygon)
	var anchor: Vector2 = polygon[0]
	var local: PackedVector2Array = _local(polygon, anchor)
	for neighborhood in region.neighborhoods:
		var layout = neighborhood.street_layout
		if layout == null or not layout.bounds.intersects(box):
			continue
		var overlap := 0.0
		for part in Geometry2D.intersect_polygons(local, _local(layout.polygon, anchor)):
			overlap += Geography.polygon_area(part)
		if overlap > OVERLAP_KM2:
			return true
	return false


## The first placement of the template that can be built, searched in rings
## around `center` out to `radius_km`, or {}.
static func first_fit(region, city_id: int, template_id: String, center: Vector2, radius_km: float = 3.0) -> Dictionary:
	var ring := 0.3
	while ring <= radius_km:
		var spots: int = maxi(8, roundi(TAU * ring / 0.25))
		for spot in range(spots):
			var cursor: Vector2 = center + Vector2.from_angle(TAU * float(spot) / float(spots)) * ring
			var placement: Dictionary = snap(region, city_id, template_id, cursor, spot)
			if not placement.is_empty() and check(region, city_id, placement).is_empty() and not buildable(region, city_id, placement).is_empty():
				return placement
		ring += 0.25
	return {}


## Whether the placement can be built: "" or the reason it cannot.
static func check(region, city_id: int, placement: Dictionary) -> String:
	var polygon: PackedVector2Array = outline(placement)
	var box: Rect2 = Geography._bounds(polygon)
	var middle: Vector2 = box.get_center()
	if region.city_id_at_point(middle) != city_id:
		return "Place districts inside the town."
	var anchor: Vector2 = polygon[0]
	var local: PackedVector2Array = _local(polygon, anchor)
	for neighborhood in region.neighborhoods:
		var layout = neighborhood.street_layout
		if layout == null or not layout.bounds.intersects(box):
			continue
		var overlap := 0.0
		for part in Geometry2D.intersect_polygons(local, _local(layout.polygon, anchor)):
			overlap += Geography.polygon_area(part)
		if overlap > OVERLAP_KM2:
			return "It overlaps %s." % neighborhood.name
	var inner: Array[PackedVector2Array] = Geometry2D.offset_polygon(local, -ROAD_INSIDE_KM)
	for link in region.road_links:
		if link.points.size() < 2 or not Geography._bounds(link.points).intersects(box):
			continue
		if link.road_class == Roads.HIGHWAY and not Geometry2D.intersect_polyline_with_polygon(_local(link.points, anchor), local).is_empty():
			return "A highway runs through it."
		if link.road_class in [Roads.ARTERIAL, Roads.COLLECTOR]:
			for part in inner:
				if not Geometry2D.intersect_polyline_with_polygon(_local(link.points, anchor), part).is_empty():
					return "A main road runs through it: place it beside the road."
	if region.terrain != null:
		var wet := 0
		var total := 0
		for y in range(7):
			for x in range(7):
				var point: Vector2 = box.position + box.size * Vector2(x + 0.5, y + 0.5) / 7.0
				if not Geometry2D.is_point_in_polygon(point, polygon):
					continue
				total += 1
				if region.terrain.water_at(point):
					wet += 1
		if total > 0 and float(wet) / float(total) > MAX_WATER_SHARE:
			return "Most of it is water."
	return ""


## A rough sketch of the interior streets for the placement ghost: lines
## at the template's block spacing (gently waved for organic templates),
## cut to the outline. The real streets are laid out on placement.
static func preview_streets(placement: Dictionary) -> Array:
	var template: Dictionary = by_id(placement.template)
	var local: PackedVector2Array = local_outline(template)
	var size: Vector2 = size_km(template)
	var spacing := Vector2(float(template.block[0]), float(template.block[1])) * CELL_KM
	var wave: float = float(template.get("warp_km", 0.0))
	var frequency: float = float(template.get("warp_frequency", 3.0))
	var lines: Array = []
	for along_x in [true, false]:
		var step: float = spacing.x if along_x else spacing.y
		var extent: float = size.x if along_x else size.y
		var other: float = size.y if along_x else size.x
		var offset: float = step
		while offset < extent - 0.001:
			var line := PackedVector2Array()
			for i in range(17):
				var t: float = other * float(i) / 16.0
				var bend: float = wave * sin(TAU * frequency * t / maxf(other, 0.01) * 0.5 + offset * 7.0) * sin(PI * float(i) / 16.0)
				line.append(Vector2(offset + bend, t) if along_x else Vector2(t, offset + bend))
			for part in Geometry2D.intersect_polyline_with_polygon(line, local):
				lines.append(part)
			offset += step
	var axis: Vector2 = placement.axis
	var normal: Vector2 = axis.orthogonal()
	var result: Array = []
	for line in lines:
		var placed := PackedVector2Array()
		for point in line:
			placed.append(placement.origin + axis * point.x + normal * point.y)
		result.append(placed)
	return result


## The streets and blocks of a placed district: {layout, frontage_id}.
static func layout_for(region, city_id: int, placement: Dictionary, pattern: String = "") -> Dictionary:
	var template: Dictionary = by_id(placement.template)
	var axis: Vector2 = placement.axis
	var key := "placed:%d:%s:%d:%d:%d" % [city_id, template.id, roundi(placement.origin.x * 1000.0), roundi(placement.origin.y * 1000.0), roundi(rad_to_deg(axis.angle()) * 10.0)]
	var chart := {
		"axis": axis,
		"origin": placement.origin,
		"column_spacing": float(template.block[0]) * CELL_KM,
		"row_spacing": float(template.block[1]) * CELL_KM,
		"key": key,
	}
	var piece := {"polygon": outline(placement), "chart": chart, "key": key, "pattern": template.pattern if pattern.is_empty() else pattern}
	if template.has("warp_km"):
		piece["warp_km"] = template.warp_km
		piece["warp_frequency"] = template.get("warp_frequency", StreetPatterns.WARP_FREQUENCY)
	return AreaGrowth.make_layout(region, city_id, piece)


## The placement's layout when it can be built: it has blocks, and its
## frontage (an arterial or collector along a side) reaches the town's
## centre by road. Otherwise {}.
static func buildable(region, city_id: int, placement: Dictionary) -> Dictionary:
	var generated: Dictionary = layout_for(region, city_id, placement)
	if int(generated.frontage_id) < 0 or generated.layout.blocks.is_empty() or generated.layout.core_paths.is_empty():
		return {}
	var developable := 0
	for block in generated.layout.blocks:
		if not block.get("park", false):
			developable += 1
	if developable < MIN_BUILDABLE_BLOCKS:
		return {}
	var index: int = RoadGraph.link_index(region, int(generated.frontage_id))
	if index < 0 or region.road_links[index].road_class not in [Roads.ARTERIAL, Roads.COLLECTOR]:
		return {}
	var hub: Array[int] = [region.city_hub_node_ids[city_id]]
	var reached: PackedByteArray = RoadGraph._nodes_connected_to(region, hub)
	if reached[region.road_links[index].from_node_id] == 0 or reached[region.road_links[index].to_node_id] == 0:
		return {}
	return generated


## Builds a placed district: its streets are laid out and it starts growing
## (its first blocks open as demand allows).
static func apply(region, city_id: int, placement: Dictionary) -> Dictionary:
	var reason: String = check(region, city_id, placement)
	if not reason.is_empty():
		return {"ok": false, "reason": reason}
	var generated: Dictionary = buildable(region, city_id, placement)
	if generated.is_empty():
		return {"ok": false, "reason": "It needs an arterial or collector along one side, joined to the town."}
	# Block types (docs/city_fabric_plan.md): the player's choices, and the
	# Auto ones the tool showed, so the district is built as previewed.
	UrbanFabric.assign(region, city_id, generated.layout, placement.get("fabrics", {}), placement.get("auto_fabrics", {}))
	DevelopmentPlanner._register_candidate(region, generated.layout, -1, int(generated.frontage_id))
	var candidate_id: int = region.development_candidates.size() - 1
	region.development_candidates[candidate_id]["placed"] = placement.duplicate()
	var outcome: Dictionary = DevelopmentPlanner.start_growth(region, candidate_id)
	if outcome.get("ok", false):
		outcome["city_id"] = city_id
	return outcome


static func _local(points: PackedVector2Array, anchor: Vector2) -> PackedVector2Array:
	var result := PackedVector2Array()
	for point in points:
		result.append(point - anchor)
	return result
