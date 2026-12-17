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
const Section = preload("res://scripts/simulation/street_cross_section.gd")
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
## A district this close to another's outline touches it.
const TOUCH_KM := 0.02
## An added shape is cut at a main road only when that trims at most this
## share of it (a corner reaching past the shape it is added to).
const MAX_TRIM_SHARE := 0.15

## The shapes. A template is a shape, a block size in cells and a district
## size in blocks, named by its id "<shape>:<bw>x<bh>:<w>x<h>[x<arm>]":
## "rect:4x2:4x4" is a rectangle four blocks by four, each block 4 × 2 cells
## (160 × 80 m). L- and T-shapes have a third size, the arm: an L's legs and
## a T's stem and bar are that many blocks thick. A triangle's legs follow
## the grid; dropped across a main road it becomes its w × h box cut at the
## road, so it fills the corner between the grid and a road at any angle.
const SHAPES := [
	{"id": "rect", "name": "Rectangle", "min": [1, 1], "arm": false},
	{"id": "l", "name": "L-shape", "min": [2, 2], "arm": true},
	{"id": "t", "name": "T-shape", "min": [3, 2], "arm": true},
	{"id": "tri", "name": "Triangle", "min": [2, 2], "arm": false},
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
		"tri":
			# Legs along the grid; across a main road, the box is cut at the
			# road instead (snap), so its long side follows the road.
			outline = [[0, 0], [w, 0], [0, h]]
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


## A long-side triangle's legs: whole diagonal blocks, so its streets meet
## on its legs. Half its long side and the distance from its tip to it are
## the same `n` blocks along the long side (as near the template's width as
## fits), with the tip on a street along the long side too. The roads along
## its legs then run through its grid's junctions, and a shape added against
## its long side ends on them.
static func diagonal_legs(template: Dictionary) -> Vector2:
	var along: int = int(template.block[0])
	var across: int = int(template.block[1])
	var step: float = float(along) * CELL_KM
	var wanted: float = size_km(template).x / (step * sqrt(2.0))
	var n := 0
	for count in range(1, ceili(wanted) + across + 1):
		if (count * along) % across == 0 and (n == 0 or absf(float(count) - wanted) < absf(float(n) - wanted)):
			n = count
	return Vector2.ONE * float(n) * step * sqrt(2.0)


## The size a placement spans: its template's, or its own `legs`.
static func placed_size(placement: Dictionary) -> Vector2:
	if placement.has("legs"):
		return placement.legs
	return size_km(by_id(placement.template))


## The outline in the world for a placement: the template's, or where a
## main road crossed it, the part on the cursor's side of the road (`cut`).
static func outline(placement: Dictionary) -> PackedVector2Array:
	if placement.has("parts"):
		return _union(placement.parts.map(func(part: Dictionary) -> PackedVector2Array: return outline(part)))
	if placement.has("cut"):
		return placement.cut
	var template: Dictionary = by_id(placement.template)
	var axis: Vector2 = placement.axis
	var normal: Vector2 = _normal(placement)
	var scale: Vector2 = placed_size(placement) / size_km(template)
	var result := PackedVector2Array()
	for point in local_outline(template):
		result.append(placement.origin + axis * point.x * scale.x + normal * point.y * scale.y)
	# A mirror image turns the other way round: keep the usual winding.
	if placement.get("mirror", false):
		result.reverse()
	return result


## A fused district: several placements (`parts`, each snapped against the
## ones before it) built as one district, each with its own street grid.
static func fuse(parts: Array) -> Dictionary:
	var first: Dictionary = parts[0]
	return {"template": first.template, "origin": first.origin, "axis": first.axis, "parts": parts.duplicate(), "snapped": []}


## The placements a placement is made of: its parts, or itself.
static func parts_of(placement: Dictionary) -> Array:
	if placement.has("parts"):
		return placement.parts.duplicate()
	var single: Dictionary = placement.duplicate()
	single.erase("fabrics")
	single.erase("auto_fabrics")
	single.erase("joins")
	return [single]


## A part of a district being drawn, as the snapping sees a district: its
## outline and its street grid.
static func part_district(placement: Dictionary) -> Dictionary:
	var chart: Dictionary = _chart(placement)
	var polygon: PackedVector2Array = outline(placement)
	return {"name": "the district you are drawing", "polygon": polygon, "bounds": Geography._bounds(polygon), "grid_axis": chart.axis, "grid_origin": chart.origin, "grid_column_spacing_km": chart.column_spacing, "grid_row_spacing_km": chart.row_spacing}


## The districts near `box` the snapping and checks look at: the region's,
## and `others` (parts of the district being drawn), as [name, layout].
static func _districts(region, box: Rect2, others: Array = []) -> Array:
	var result: Array = []
	for neighborhood in region.neighborhoods:
		var layout = neighborhood.street_layout
		if layout != null and layout.bounds.intersects(box):
			result.append([neighborhood.name, layout])
	for other in others:
		if other.bounds.intersects(box):
			result.append([other.name, other])
	return result


## Whether `polygon` shares a stretch of border with one of `polygons`.
static func touches(polygon: PackedVector2Array, polygons: Array) -> bool:
	for other in polygons:
		for index in range(polygon.size()):
			var a: Vector2 = polygon[index]
			var b: Vector2 = polygon[(index + 1) % polygon.size()]
			if a.distance_to(b) > 0.03 and _distance_to_outline(other, a.lerp(b, 0.4), a.lerp(b, 0.6)) < TOUCH_KM:
				return true
	return false


## The built districts `polygon` shares a border with, longest border first,
## as neighbourhood ids.
static func neighbours(region, polygon: PackedVector2Array) -> Array:
	var shared: Dictionary = {}
	for neighborhood in region.neighborhoods:
		var layout = neighborhood.street_layout
		if layout == null or not layout.bounds.intersects(Geography._bounds(polygon).grow(TOUCH_KM)):
			continue
		var length := 0.0
		for index in range(polygon.size()):
			var a: Vector2 = polygon[index]
			var b: Vector2 = polygon[(index + 1) % polygon.size()]
			var steps: int = maxi(1, ceili(a.distance_to(b) / 0.02))
			for step in range(steps):
				var point: Vector2 = a.lerp(b, (float(step) + 0.5) / float(steps))
				if _distance_to_outline(layout.polygon, point, point) < TOUCH_KM:
					length += a.distance_to(b) / float(steps)
		if length > 0.03:
			shared[neighborhood.id] = length
	var ids: Array = shared.keys()
	ids.sort_custom(func(x: int, y: int) -> bool: return shared[x] > shared[y])
	return ids


## One outline round `polygons` that meet edge to edge.
static func _union(polygons: Array) -> PackedVector2Array:
	const SEAM := 0.0005
	var merged: Array = []
	for polygon in polygons:
		var grown: Array = Geometry2D.offset_polygon(polygon, SEAM, Geometry2D.JOIN_MITER)
		if grown.is_empty():
			continue
		if merged.is_empty():
			merged = [grown[0]]
			continue
		var next: Array = []
		var pending: PackedVector2Array = grown[0]
		for shape in merged:
			var joined: Array = Geometry2D.merge_polygons(shape, pending)
			var outer: Array = joined.filter(func(part) -> bool: return not Geometry2D.is_polygon_clockwise(part))
			if outer.size() == 1:
				pending = outer[0]
			else:
				next.append(shape)
		next.append(pending)
		merged = next
	var best := PackedVector2Array()
	for shape in merged:
		if best.is_empty() or absf(Geography.polygon_area(shape)) > absf(Geography.polygon_area(best)):
			best = shape
	var shrunk: Array = Geometry2D.offset_polygon(best, -SEAM, Geometry2D.JOIN_MITER)
	var result := PackedVector2Array()
	for point in (shrunk[0] if not shrunk.is_empty() else best):
		if result.is_empty() or result[-1].distance_to(point) > 0.0005:
			result.append(point)
	if result.size() > 1 and result[0].distance_to(result[-1]) <= 0.0005:
		result.remove_at(result.size() - 1)
	return result


## The placement's second direction: the axis turned a quarter, or the other
## way for a mirrored triangle.
static func _normal(placement: Dictionary) -> Vector2:
	return placement.axis.orthogonal() * (-1.0 if placement.get("mirror", false) else 1.0)


## How many orientations R turns a template through: four quarter turns;
## for a triangle the same four with its streets along its long side, then
## two with its long side on the nearest main road (the second mirrored).
static func turns(template_id: String) -> int:
	return 10 if by_id(template_id).get("shape", "") == "tri" else 4


## Lines a district snaps to near `box`: edges of other districts and main
## roads (arterials, collectors), as [first, last, kind].
static func snap_lines(region, box: Rect2, others: Array = []) -> Array:
	var lines: Array = []
	for entry in _districts(region, box, others):
		var layout = entry[1]
		# Every side of the district being drawn: a triangle's long side too.
		var grid: Vector2 = layout.grid_axis.normalized() if layout is Object and layout.grid_axis.length_squared() > 0.01 else Vector2.ZERO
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
static func snap(region, city_id: int, template_id: String, cursor: Vector2, quarter: int = 0, others: Array = []) -> Dictionary:
	var template: Dictionary = by_id(template_id)
	if template.is_empty():
		return {}
	var orientation: int = posmod(quarter, turns(template_id))
	if template.shape == "tri" and orientation >= 8:
		var on_road: Dictionary = _triangle_on_road(region, template_id, cursor, orientation == 9, others)
		if not on_road.is_empty():
			return on_road
		# No main road near: the grid orientations again.
		quarter = orientation - 8
	# A triangle's turns 4..7 are 0..3 with its streets along its long side.
	var diagonal: bool = template.shape == "tri" and orientation >= 4 and orientation < 8
	var city: Dictionary = region.cities[city_id]
	var grid_axis: Vector2 = city.get("street_axis", Vector2.RIGHT)
	if grid_axis.length_squared() < 0.01:
		grid_axis = Vector2.RIGHT
	grid_axis = grid_axis.normalized()
	var wanted: float = grid_axis.angle() + float(posmod(quarter, 4)) * PI * 0.5
	var size: Vector2 = diagonal_legs(template) if diagonal else size_km(template)
	var reach: float = size.length() * 1.5 + SNAP_KM
	var lines: Array = snap_lines(region, Rect2(cursor, Vector2.ZERO).grow(reach), others)
	# Direction: the nearest line's, turned to the wanted quarter.
	var axis: Vector2 = Vector2.from_angle(wanted)
	var first := _placed(template_id, cursor, axis, size)
	var nearest: Array = []
	var nearest_distance: float = SNAP_KM
	# A triangle's legs keep the town's or its neighbours' grid whatever the
	# road beside it does: its long side follows the road instead.
	var triangle: bool = template.shape == "tri"
	for line in lines:
		if triangle and line[2] == "road":
			continue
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
	var placement := _placed(template_id, cursor, axis, size)
	# Slide along each of the two directions onto the nearest parallel line
	# that leaves it beside the districts there, not on top of them.
	var free: Array = []
	for direction in [axis, axis.orthogonal()]:
		var shift: Variant = null
		# Over a district, it may be pushed out to the district's edge
		# however far that is; otherwise it snaps within SNAP_KM.
		var limit: float = size.length() if _overlaps_district(region, outline(placement), others) else SNAP_KM
		for option in _shifts(outline(placement), lines, direction, limit):
			var moved: Dictionary = placement.duplicate()
			moved.origin = placement.origin + direction * float(option[0])
			if not _overlaps_district(region, outline(moved), others):
				shift = option
				break
		if shift != null:
			placement.origin += direction * float(shift[0])
			snapped.append(shift[1])
		else:
			free.append(direction)
	# A direction with no line to slide onto: along a district it now touches,
	# onto that district's street lines so its streets carry on into the new
	# one; otherwise, on the town grid, whole cells from the town centre.
	var on_town_grid: bool = absf(angle_difference(axis.angle(), grid_axis.angle())) < 0.01 or absf(absf(angle_difference(axis.angle(), grid_axis.angle())) - PI * 0.5) < 0.01 or absf(absf(angle_difference(axis.angle(), grid_axis.angle())) - PI) < 0.01
	for direction in free:
		var grid_shift: Variant = _neighbour_grid_shift(region, outline(placement), direction, others)
		if grid_shift != null:
			var moved: Dictionary = placement.duplicate()
			moved.origin = placement.origin + direction * float(grid_shift)
			if not _overlaps_district(region, outline(moved), others):
				placement = moved
				if not snapped.has("district"):
					snapped.append("district")
				continue
		if on_town_grid:
			var along: float = (placement.origin - city.center_km).dot(direction)
			placement.origin += direction * (snappedf(along, CELL_KM) - along)
	# A triangle across a main road is its box cut at the road, like the
	# blocks along Market Street: the grid keeps its direction and the
	# district stops at the road, its blocks along it cut at the road's angle.
	# Away from roads it is the box's own triangle.
	# A shape added to a district being drawn, snapped onto its street lines,
	# may reach a little past it over a road: it stops at the road too, when
	# that trims only a corner (one across the road is still refused).
	if triangle or not others.is_empty():
		var whole: PackedVector2Array = outline(placement) if not triangle else _box(placement)
		# An added shape's corner past the road may be shallower than the
		# depth a road must reach to run through a district.
		var cut: PackedVector2Array = _cut_at_roads(region, whole, cursor, placement.axis, ROAD_INSIDE_KM if triangle else 0.001)
		if not triangle and not cut.is_empty() and absf(Geography.polygon_area(cut)) < absf(Geography.polygon_area(whole)) * (1.0 - MAX_TRIM_SHARE):
			cut = PackedVector2Array()
		if not cut.is_empty():
			placement["cut"] = cut
			if not snapped.has("road"):
				snapped.append("road")
	if diagonal:
		placement["diagonal"] = true
	placement["snapped"] = snapped
	return placement


## What R has turned a template to, for the status line ("" for most).
static func turn_name(template_id: String, quarter: int) -> String:
	if by_id(template_id).get("shape", "") != "tri":
		return ""
	var turn: int = posmod(quarter, turns(template_id))
	if turn >= 8:
		return "long side on the road" + (", mirrored" if turn == 9 else "")
	return "streets along the long side" if turn >= 4 else "streets on the grid"


## The street chart a placement is laid out on: the template's own axes, or
## for a triangle with "diagonal", its long side and the square to it. The
## long side is one of its streets, and so is the line from the right-angle
## tip square to it: a street runs into the tip (where two roads meet, like
## Broadway's crossings) with as many blocks either side as there is room.
static func _chart(placement: Dictionary) -> Dictionary:
	var template: Dictionary = by_id(placement.template)
	var axis: Vector2 = placement.axis
	var origin: Vector2 = placement.origin
	if placement.get("diagonal", false):
		var size: Vector2 = placed_size(placement)
		var first: Vector2 = placement.origin + axis * size.x
		axis = (placement.origin + _normal(placement) * size.y - first).normalized()
		# The foot of the line from the tip (cell 0, 0) square to the long side.
		origin = first + axis * (placement.origin - first).dot(axis)
	return {"axis": axis, "origin": origin, "column_spacing": float(template.block[0]) * CELL_KM, "row_spacing": float(template.block[1]) * CELL_KM}


## The rectangle a placement's template spans, placed.
static func _box(placement: Dictionary) -> PackedVector2Array:
	var size: Vector2 = placed_size(placement)
	var axis: Vector2 = placement.axis
	var normal: Vector2 = _normal(placement)
	return PackedVector2Array([placement.origin, placement.origin + axis * size.x, placement.origin + axis * size.x + normal * size.y, placement.origin + normal * size.y])


## The part of `polygon` on `cursor`'s side of each arterial or collector
## crossing it at an angle to `axis` (one along the grid would leave the
## box nearly whole: such a road is the district's edge, or it is refused),
## or [] when none does; a road counts when it runs `inside_km` within it.
## Each road is carried straight on past its ends, so
## a road ending inside still cuts it through.
static func _cut_at_roads(region, polygon: PackedVector2Array, cursor: Vector2, axis: Vector2, inside_km: float = ROAD_INSIDE_KM) -> PackedVector2Array:
	var box: Rect2 = Geography._bounds(polygon)
	var reach: float = box.size.length()
	var anchor: Vector2 = polygon[0]
	var piece: PackedVector2Array = _local(polygon, anchor)
	var at: Vector2 = cursor - anchor
	var cut := false
	for link in region.road_links:
		if link.road_class not in [Roads.ARTERIAL, Roads.COLLECTOR] or link.points.size() < 2 or not Geography._bounds(link.points).intersects(box):
			continue
		var inner: Array[PackedVector2Array] = Geometry2D.offset_polygon(piece, -inside_km)
		var line: PackedVector2Array = _local(link.points, anchor)
		var crossing := false
		for part in inner:
			if not Geometry2D.intersect_polyline_with_polygon(line, part).is_empty():
				crossing = true
		if not crossing:
			continue
		# The road's direction where it passes nearest the middle.
		var middle: Vector2 = Geography._bounds(piece).get_center()
		var direction := Vector2.ZERO
		var nearest := INF
		for index in range(1, line.size()):
			var distance: float = middle.distance_to(Geometry2D.get_closest_point_to_segment(middle, line[index - 1], line[index]))
			if distance < nearest and line[index - 1].distance_to(line[index]) > 0.001:
				nearest = distance
				direction = (line[index] - line[index - 1]).normalized()
		if absf(direction.dot(axis)) > cos(deg_to_rad(10.0)) or absf(direction.dot(axis)) < sin(deg_to_rad(10.0)):
			continue
		line[0] += (line[0] - line[1]).normalized() * reach
		line[-1] += (line[-1] - line[-2]).normalized() * reach
		var best := PackedVector2Array()
		for strip in Geometry2D.offset_polyline(line, 0.0005, Geometry2D.JOIN_MITER, Geometry2D.END_BUTT):
			# The strip runs right across, so the pieces have no holes.
			for part in Geometry2D.clip_polygons(piece, strip):
				if Geometry2D.is_point_in_polygon(at, part):
					best = part
					break
				if best.is_empty() or absf(Geography.polygon_area(part)) > absf(Geography.polygon_area(best)):
					best = part
			break
		if best.size() >= 3:
			piece = best
			cut = true
	return _local(piece, -anchor) if cut else PackedVector2Array()


## A triangle with its long side on the main road nearest `cursor`, on the
## cursor's side of it: its legs leave the road at the triangle's own
## angles, and it slides along the road with the cursor in whole cells.
## `mirror` swaps which end its right angle leans towards. {} without a road
## in reach.
static func _triangle_on_road(region, template_id: String, cursor: Vector2, mirror: bool, others: Array = []) -> Dictionary:
	var size: Vector2 = size_km(by_id(template_id))
	var reach: float = size.length() * 0.5 + SNAP_KM
	var best: Array = []
	var best_distance: float = reach
	for line in snap_lines(region, Rect2(cursor, Vector2.ZERO).grow(reach)):
		if line[2] != "road":
			continue
		var distance: float = cursor.distance_to(Geometry2D.get_closest_point_to_segment(cursor, line[0], line[1]))
		if distance < best_distance:
			best_distance = distance
			best = line
	if best.is_empty():
		return {}
	var a: Vector2 = best[0]
	var road: Vector2 = (best[1] - a).normalized()
	var cursor_side: float = signf(road.cross(cursor - a))
	var along: float = snappedf((cursor - a).dot(road), CELL_KM)
	var placement: Dictionary = {}
	# Turn its long side, (w, 0) to (0, h), onto the road; turned the other
	# way round if that leaves the right angle across the road from the cursor.
	for reverse in [1.0, -1.0]:
		placement = {"template": template_id, "origin": Vector2.ZERO, "axis": Vector2.RIGHT, "mirror": mirror}
		var long_side: Vector2 = Vector2.RIGHT * -size.x + _normal(placement) * size.y
		placement.axis = Vector2.RIGHT.rotated((road * reverse).angle() - long_side.angle())
		var normal: Vector2 = _normal(placement)
		placement.origin = a + road * along - (placement.axis * size.x + normal * size.y) * 0.5
		if signf(road.cross(placement.origin - a)) == cursor_side or cursor_side == 0.0:
			break
	placement["snapped"] = ["road"]
	# Along the road onto the edge of a district beside it (or of the one
	# being drawn), a leg flush on it, like the other turns slide.
	var lines: Array = snap_lines(region, Geography._bounds(outline(placement)).grow(SNAP_KM), others).filter(func(line: Array) -> bool: return line[2] == "district")
	for shift in _slides_along(outline(placement), lines, road):
		var moved: Dictionary = placement.duplicate()
		moved.origin = placement.origin + road * float(shift)
		if not _overlaps_district(region, outline(moved), others):
			placement = moved
			placement.snapped.append("district")
			break
	return placement


## Moves along `direction` (within SNAP_KM, shortest first) that put an edge
## of `polygon` onto a parallel line beside it, when the edges cross
## `direction` at a slant (a triangle's legs, moved along the road under its
## long side).
static func _slides_along(polygon: PackedVector2Array, lines: Array, direction: Vector2) -> Array:
	var shifts: Array = []
	for index in range(polygon.size()):
		var c: Vector2 = polygon[index]
		var d: Vector2 = polygon[(index + 1) % polygon.size()]
		var edge: Vector2 = (d - c).normalized()
		var normal: Vector2 = edge.orthogonal()
		if absf(direction.dot(normal)) < 0.2:
			continue
		for line in lines:
			var a: Vector2 = line[0]
			var b: Vector2 = line[1]
			if absf((b - a).normalized().cross(edge)) > 0.02:
				continue
			var t0: float = (a - c).dot(edge)
			var t1: float = (b - c).dot(edge)
			if maxf(t0, t1) < 0.02 or minf(t0, t1) > c.distance_to(d) - 0.02:
				continue
			var shift: float = (a - c).dot(normal) / direction.dot(normal)
			if absf(shift) < SNAP_KM:
				shifts.append(shift)
	shifts.sort_custom(func(x: float, y: float) -> bool: return absf(x) < absf(y))
	return shifts


## The shortest move along `direction` that puts the outline's edges across
## it onto the street lines of a district it touches whose grid runs the same
## way, or null.
static func _neighbour_grid_shift(region, polygon: PackedVector2Array, direction: Vector2, others: Array = []) -> Variant:
	var box: Rect2 = Geography._bounds(polygon).grow(TOUCH_KM)
	var best: Variant = null
	for entry in _districts(region, box, others):
		var layout = entry[1]
		if layout.grid_axis.length_squared() < 0.01:
			continue
		var grid: Vector2 = layout.grid_axis.normalized()
		var spacing: float
		if absf(absf(grid.dot(direction)) - 1.0) < 0.0002:
			spacing = layout.grid_column_spacing_km
		elif absf(grid.dot(direction)) < 0.02:
			spacing = layout.grid_row_spacing_km
		else:
			continue
		if spacing < 0.01:
			continue
		var touching := false
		for index in range(polygon.size()):
			if _distance_to_outline(layout.polygon, polygon[index], polygon[(index + 1) % polygon.size()]) < TOUCH_KM:
				touching = true
				break
		if not touching:
			continue
		for index in range(polygon.size()):
			var c: Vector2 = polygon[index]
			var d: Vector2 = polygon[(index + 1) % polygon.size()]
			if c.distance_to(d) < 0.001 or absf((d - c).normalized().dot(direction)) > 0.02:
				continue
			var offset: float = (c - layout.grid_origin).dot(direction)
			var shift: float = snappedf(offset, spacing) - offset
			if best == null or absf(shift) < absf(float(best)):
				best = shift
	return best


static func _placed(template_id: String, cursor: Vector2, axis: Vector2, size: Vector2 = Vector2.ZERO) -> Dictionary:
	var own: Vector2 = size_km(by_id(template_id))
	if size == Vector2.ZERO:
		size = own
	var placed := {"template": template_id, "origin": cursor - axis * size.x * 0.5 - axis.orthogonal() * size.y * 0.5, "axis": axis}
	if not size.is_equal_approx(own):
		placed["legs"] = size
	return placed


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


static func _overlaps_district(region, polygon: PackedVector2Array, others: Array = []) -> bool:
	var box: Rect2 = Geography._bounds(polygon)
	var anchor: Vector2 = polygon[0]
	var local: PackedVector2Array = _local(polygon, anchor)
	for entry in _districts(region, box, others):
		var layout = entry[1]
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
static func check(region, city_id: int, placement: Dictionary, others: Array = []) -> String:
	if placement.has("parts"):
		var before: Array = []
		for part in placement.parts:
			var reason: String = check(region, city_id, part, before)
			if not reason.is_empty():
				return reason
			before.append(part_district(part))
		return ""
	var polygon: PackedVector2Array = outline(placement)
	var box: Rect2 = Geography._bounds(polygon)
	var middle: Vector2 = box.get_center()
	if region.city_id_at_point(middle) != city_id:
		return "Place districts inside the town."
	var anchor: Vector2 = polygon[0]
	var local: PackedVector2Array = _local(polygon, anchor)
	for entry in _districts(region, box, others):
		var overlap := 0.0
		for part in Geometry2D.intersect_polygons(local, _local(entry[1].polygon, anchor)):
			overlap += Geography.polygon_area(part)
		if overlap > OVERLAP_KM2:
			return "It overlaps %s." % entry[0]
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
	if placement.has("parts"):
		var all: Array = []
		for part in placement.parts:
			all.append_array(preview_streets(part))
		all.append_array(_seams(placement))
		return all
	if placement.get("diagonal", false):
		return _chart_lines(outline(placement), _chart(placement))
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
	var normal: Vector2 = _normal(placement)
	var result: Array = []
	var cut: PackedVector2Array = _local(placement.cut, placement.origin) if placement.has("cut") else PackedVector2Array()
	for line in lines:
		var placed := PackedVector2Array()
		for point in line:
			placed.append(axis * point.x + normal * point.y)
		for part in (Geometry2D.intersect_polyline_with_polygon(placed, cut) if not cut.is_empty() else [placed]):
			result.append(_local(part, -placement.origin))
	return result


## The streets along the seams between a fused district's shapes: their
## edges inside the district's outline (the outline itself is drawn).
static func _seams(placement: Dictionary) -> Array:
	const STEP_KM := 0.01
	var whole: PackedVector2Array = outline(placement)
	var seams: Array = []
	for part in placement.parts:
		var polygon: PackedVector2Array = outline(part)
		for index in range(polygon.size()):
			var a: Vector2 = polygon[index]
			var b: Vector2 = polygon[(index + 1) % polygon.size()]
			var steps: int = maxi(1, ceili(a.distance_to(b) / STEP_KM))
			var run := PackedVector2Array()
			for step in range(steps + 1):
				var point: Vector2 = a.lerp(b, float(step) / float(steps))
				var inside: bool = _distance_to_outline(whole, point, point) > 0.002
				if inside:
					if run.is_empty() and step > 0:
						run.append(a.lerp(b, float(step - 1) / float(steps)))
					run.append(point)
				elif not run.is_empty():
					run.append(point)
					seams.append(PackedVector2Array([run[0], run[-1]]))
					run = PackedVector2Array()
			if run.size() > 1:
				seams.append(PackedVector2Array([run[0], run[-1]]))
	return seams


## The chart's street lines across `polygon`, cut to it.
static func _chart_lines(polygon: PackedVector2Array, chart: Dictionary) -> Array:
	var axis: Vector2 = chart.axis
	var normal: Vector2 = axis.orthogonal()
	var anchor: Vector2 = chart.origin
	var local: PackedVector2Array = _local(polygon, anchor)
	var low := Vector2(INF, INF)
	var high := Vector2(-INF, -INF)
	for point in local:
		var uv := Vector2(point.dot(axis), point.dot(normal))
		low = low.min(uv)
		high = high.max(uv)
	var lines: Array = []
	for along_axis in [true, false]:
		var step: float = chart.column_spacing if along_axis else chart.row_spacing
		var first: float = low.x if along_axis else low.y
		var last: float = high.x if along_axis else high.y
		for k in range(ceili(first / step + 0.01), floori(last / step - 0.01) + 1):
			var at: float = float(k) * step
			var line := PackedVector2Array([axis * at + normal * (low.y - 1.0), axis * at + normal * (high.y + 1.0)]) if along_axis else PackedVector2Array([normal * at + axis * (low.x - 1.0), normal * at + axis * (high.x + 1.0)])
			for part in Geometry2D.intersect_polyline_with_polygon(line, local):
				lines.append(_local(part, -anchor))
	return lines


## The streets and blocks of a placed district: {layout, frontage_id}.
## What tells placements apart: equal keys lay out the same streets.
static func placement_key(city_id: int, placement: Dictionary) -> String:
	if placement.has("parts"):
		return "placed:%d:fused%d" % [city_id, hash(placement.parts.map(func(part: Dictionary) -> String: return placement_key(city_id, part)))] + _widths_key(placement)
	var axis: Vector2 = placement.axis
	var result := "placed:%d:%s:%d:%d:%d" % [city_id, placement.template, roundi(placement.origin.x * 1000.0), roundi(placement.origin.y * 1000.0), roundi(rad_to_deg(axis.angle()) * 10.0)]
	if placement.has("cut"):
		result += ":cut%d" % hash(Array(placement.cut).map(func(point: Vector2) -> Vector2i: return Vector2i(roundi(point.x * 1000.0), roundi(point.y * 1000.0))))
	if placement.get("mirror", false):
		result += ":mirror"
	if placement.get("diagonal", false):
		result += ":diagonal"
	return result + _widths_key(placement)


static func _widths_key(placement: Dictionary) -> String:
	var result := ""
	var widths: Dictionary = row_widths(placement)
	for role in ROW_ROLES:
		if widths.has(role):
			result += ":%s%d" % [role.left(1), roundi(float(widths[role]) * 10.0)]
	return result


static func layout_for(region, city_id: int, placement: Dictionary, pattern: String = "") -> Dictionary:
	var template: Dictionary = by_id(placement.template)
	# Streets on a wider right of way lie where they would on the narrow one.
	var key: String = placement_key(city_id, placement).trim_suffix(_widths_key(placement))
	var chart: Dictionary = _chart(placement.parts[0] if placement.has("parts") else placement)
	chart["key"] = key
	# The wedges where a grid meets a slanted side stay green rather than
	# being joined to the next block, so every street runs to the edge.
	var piece := {"polygon": outline(placement), "chart": chart, "key": key, "pattern": template.pattern if pattern.is_empty() else pattern, "green_slivers": true}
	if placement.has("parts"):
		var pieces: Array = []
		for index in range(placement.parts.size()):
			var part_chart: Dictionary = _chart(placement.parts[index])
			part_chart["key"] = "%s:%d" % [key, index]
			pieces.append({"polygon": outline(placement.parts[index]), "chart": part_chart})
		piece["pieces"] = pieces
	if template.has("warp_km"):
		piece["warp_km"] = template.warp_km
		piece["warp_frequency"] = template.get("warp_frequency", StreetPatterns.WARP_FREQUENCY)
	var generated: Dictionary = AreaGrowth.make_layout(region, city_id, piece)
	generated.layout.row_widths = row_widths(placement)
	return generated


## The street classes a district's right of way is chosen for: its own
## streets and collectors, and the arterials it lines (its blocks keep back
## from them as far as that right of way).
const ROW_ROLES := [Roads.LOCAL, Roads.COLLECTOR, Roads.ARTERIAL]


## The placement's right of way for its streets by role, in metres, where it
## is wider than the class's preset (placement["widths"]; StreetLayout.row_widths).
static func row_widths(placement: Dictionary) -> Dictionary:
	var result: Dictionary = {}
	var widths: Dictionary = placement.get("widths", {})
	for role in widths:
		if float(widths[role]) > Section.row_m(role) + 0.01:
			result[role] = float(widths[role])
	return result


## The placement's layout when it can be built: it has blocks, and its
## frontage (an arterial or collector along a side) reaches the town's
## centre by road. Otherwise {}.
static func buildable(region, city_id: int, placement: Dictionary) -> Dictionary:
	var generated: Dictionary = plan_for(region, city_id, placement)
	return {} if generated.has("reason") else generated


## The placement's layout ({layout, frontage_id}) when it can be built, or
## {reason} saying why not.
static func plan_for(region, city_id: int, placement: Dictionary) -> Dictionary:
	var generated: Dictionary = layout_for(region, city_id, placement)
	var developable := 0
	for block in generated.layout.blocks:
		if not block.get("park", false):
			developable += 1
	if developable < MIN_BUILDABLE_BLOCKS:
		return {"reason": "Too little buildable land here."}
	var index: int = RoadGraph.link_index(region, int(generated.frontage_id)) if int(generated.frontage_id) >= 0 else -1
	if index < 0 or generated.layout.core_paths.is_empty() or region.road_links[index].road_class not in [Roads.ARTERIAL, Roads.COLLECTOR]:
		var waiting: String = _unbuilt_neighbour(region, outline(placement))
		if not waiting.is_empty():
			return {"reason": "It needs an arterial or collector along one side: %s has not built its streets yet." % waiting}
		return {"reason": "It needs an arterial or collector along one side, joined to the town."}
	var hub: Array[int] = [region.city_hub_node_ids[city_id]]
	var reached: PackedByteArray = RoadGraph._nodes_connected_to(region, hub)
	if reached[region.road_links[index].from_node_id] == 0 or reached[region.road_links[index].to_node_id] == 0:
		return {"reason": "Its main road is not joined to the town."}
	return generated


## The name of a district beside `polygon` whose first streets are not open
## yet (its collectors are not roads until then), or "".
static func _unbuilt_neighbour(region, polygon: PackedVector2Array) -> String:
	var box: Rect2 = Geography._bounds(polygon).grow(SNAP_KM)
	for neighborhood in region.neighborhoods:
		var layout = neighborhood.street_layout
		if layout == null or neighborhood.development_plan == null or neighborhood.development_plan.completed_phase > 0 or not layout.bounds.intersects(box):
			continue
		for index in range(polygon.size()):
			if _distance_to_outline(layout.polygon, polygon[index], polygon[(index + 1) % polygon.size()]) < 0.02:
				return neighborhood.name
	return ""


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
		var joins: int = int(placement.get("joins", -1))
		if joins >= 0 and joins < region.neighborhoods.size() - 1:
			join(region, region.neighborhoods[-1], region.neighborhoods[joins])
	return outcome


## Makes `neighborhood` part of `other`'s district: one name, and the map
## draws one border round them (`fused_with` names the group's first).
static func join(region, neighborhood, other) -> void:
	var root = other if other.fused_with < 0 else region.neighborhoods[other.fused_with]
	neighborhood.fused_with = root.id
	neighborhood.name = root.name
	region.jurisdictions[neighborhood.jurisdiction_id].name = root.name


static func _local(points: PackedVector2Array, anchor: Vector2) -> PackedVector2Array:
	var result := PackedVector2Array()
	for point in points:
		result.append(point - anchor)
	return result
