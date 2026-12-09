extends RefCounted
## Development areas: land that the city's road network (with water, steep
## ground and built-up districts) has enclosed. The player draws the frame with
## arterials and collectors; land inside a mostly closed frame becomes an area
## the city can fill in by itself.
##
## The analysis runs on a raster around the city's built-up land:
## 1. Mark each cell as open land, access road, highway, built-up district,
##    water or steep ground, or outside the city.
## 2. Close gaps narrower than 2 × CLOSING_KM: only open cells farther than
##    CLOSING_KM from any barrier seed an area, then each area grows back over
##    the open land within that distance.
## 3. An area qualifies when most of its edge is a barrier rather than open
##    land or the edge of the city, and some of it is an access road.
## 4. Its outline is traced, grown to the road centrelines and cut by the
##    roads and districts around it, so its edges follow them exactly.

const Roads = preload("res://scripts/simulation/road_link_data.gd")
const Geography = preload("res://scripts/simulation/state_geography.gd")
const TerrainData = preload("res://scripts/simulation/terrain_data.gd")

const CELL_KM = 0.06
const MARGIN_KM = 4.0
const CLOSING_KM = 0.21
const MIN_ENCLOSURE = 0.70
const MIN_ACCESS_SHARE = 0.10
const MIN_AREA_KM2 = 0.06
## Larger frames (regional roads around open country) do not urbanize at once.
const MAX_AREA_KM2 = 6.0
## Straightens the traced cell outline: just over one cell, so
## stair steps along a diagonal edge become one straight line.
## Tolerance when straightening a traced outline (the raster's stairs). It
## can cut a corner by this much; the outline grows past it again.
const SIMPLIFY_KM = 0.065
## Around roads the outline grows this much further into corners (km).
const CORNER_REACH_KM = 0.03

const POCKET_LEFT_OPEN = -2

const OPEN = 0
const ACCESS_ROAD = 1
const HIGHWAY = 2
const BUILT = 3
const NATURAL = 4
const OUTSIDE = 5


## Areas of one city, largest first. Each is a dictionary with:
## key (stable while the area itself is unchanged), city_id, polygon,
## area_km2, enclosure (0–1 share of the edge that is a barrier),
## access_share, edge (counts per edge kind), qualifies, and frontage
## (the longest access-road run along the edge: {first, last}).
## Results are cached per city and reused while nothing the analysis reads
## (roads and districts in its window) has changed. Do not modify them.
##
## extra_roads (polylines of access roads not built yet, for a preview) are
## counted as built; such results are not cached.
static func compute(region, city_id: int, extra_roads: Array = []) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var window: Rect2 = _window(region, city_id)
	if window.size.x <= 0.0:
		return result
	if extra_roads.is_empty():
		var cache_key := "areas:%d" % city_id
		var current: int = _stamp(region, window)
		var cached = region.development_area_cache.get(cache_key)
		if cached is Dictionary and int(cached["stamp"]) == current:
			return cached["areas"]
		region.development_area_cache[cache_key] = {"stamp": current, "areas": result}
	var grid: Dictionary = _rasterize(region, city_id, window, extra_roads)
	var labels: PackedInt32Array = _label_areas(grid)
	var count: int = int(grid["label_count"])
	if count == 0:
		return result
	var w: int = grid["w"]
	var h: int = grid["h"]
	var kinds: PackedByteArray = grid["kinds"]
	var stats: Array[Dictionary] = []
	for i in range(count):
		stats.append({"cells": 0, "edge": [0, 0, 0, 0, 0, 0], "min": Vector2i(w, h), "max": Vector2i(-1, -1), "window_edge": 0})
	for y in range(h):
		for x in range(w):
			var label: int = labels[y * w + x]
			if label < 0:
				continue
			var s: Dictionary = stats[label]
			s["cells"] += 1
			s["min"] = Vector2i(mini(s["min"].x, x), mini(s["min"].y, y))
			s["max"] = Vector2i(maxi(s["max"].x, x), maxi(s["max"].y, y))
			for step in [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]:
				var nx: int = x + step.x
				var ny: int = y + step.y
				if nx < 0 or ny < 0 or nx >= w or ny >= h:
					s["window_edge"] += 1
					s["edge"][OUTSIDE] += 1
					continue
				var other: int = labels[ny * w + nx]
				if other == label:
					continue
				s["edge"][kinds[ny * w + nx]] += 1
	var origin_cell: Vector2i = grid["origin_cell"]
	for label in range(count):
		var s: Dictionary = stats[label]
		var area_km2: float = float(s["cells"]) * CELL_KM * CELL_KM
		if area_km2 < MIN_AREA_KM2:
			continue
		var edge: Array = s["edge"]
		var total: int = 0
		for value in edge:
			total += int(value)
		var barrier: int = int(edge[ACCESS_ROAD]) + int(edge[HIGHWAY]) + int(edge[BUILT]) + int(edge[NATURAL])
		var enclosure: float = float(barrier) / maxf(1.0, float(total))
		var access_share: float = float(edge[ACCESS_ROAD]) / maxf(1.0, float(total))
		var low: Vector2i = s["min"] + origin_cell
		var high: Vector2i = s["max"] + origin_cell
		var area := {
			"key": "area:%d:%d:%d:%d:%d:%d" % [city_id, low.x, low.y, high.x, high.y, s["cells"]],
			"city_id": city_id,
			"label": label,
			"area_km2": area_km2,
			"enclosure": enclosure,
			"access_share": access_share,
			"edge": {"access": edge[ACCESS_ROAD], "highway": edge[HIGHWAY], "built": edge[BUILT], "natural": edge[NATURAL], "open": edge[OPEN], "outside": edge[OUTSIDE]},
			"qualifies": enclosure >= MIN_ENCLOSURE and access_share >= MIN_ACCESS_SHARE and int(s["window_edge"]) == 0 and area_km2 <= MAX_AREA_KM2,
		}
		if area["qualifies"]:
			area["polygon"] = _outline(region, city_id, grid, labels, label, extra_roads)
			if area["polygon"].size() < 3:
				continue
			area["area_km2"] = Geography.polygon_area(area["polygon"])
			area["frontage"] = _frontage(region, area["polygon"])
		result.append(area)
	result.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if not is_equal_approx(float(a["area_km2"]), float(b["area_km2"])):
			return float(a["area_km2"]) > float(b["area_km2"])
		return String(a["key"]) < String(b["key"]))
	return result


## A hash of everything the analysis of a city reads.
static func stamp(region, city_id: int) -> int:
	var window: Rect2 = _window(region, city_id)
	return 0 if window.size.x <= 0.0 else _stamp(region, window)


static func _stamp(region, window: Rect2) -> int:
	var parts: Array = [window, region.generation_seed, region.terrain.get_instance_id() if region.terrain != null else 0]
	var boxes: Array = _link_boxes(region)
	for index in range(boxes.size()):
		var box: Rect2 = boxes[index]
		if not box.has_area() and box.position == Vector2.ZERO or not box.intersects(window):
			continue
		var link = region.road_links[index]
		parts.append_array([link.id, link.road_class, link.points.size(), link.points[0], link.points[-1]])
	for neighborhood in region.neighborhoods:
		if neighborhood.street_layout != null and neighborhood.street_layout.bounds.intersects(window):
			parts.append(neighborhood.id)
	return hash(parts)


## Bounding boxes of the non-local roads (empty Rect2 for local streets),
## kept until the road geometry changes.
static func _link_boxes(region) -> Array:
	var cached = region.development_area_cache.get("link_boxes")
	if cached is Dictionary and int(cached["revision"]) == region.road_geometry_revision and int(cached["count"]) == region.road_links.size():
		return cached["boxes"]
	var boxes: Array = []
	boxes.resize(region.road_links.size())
	for index in range(region.road_links.size()):
		var link = region.road_links[index]
		var box := Rect2()
		if link.road_class != Roads.LOCAL and link.points.size() >= 2:
			box = Rect2(link.points[0], Vector2.ZERO)
			for point in link.points:
				box = box.expand(point)
			box = box.grow(0.001)
		boxes[index] = box
	region.development_area_cache["link_boxes"] = {"revision": region.road_geometry_revision, "count": region.road_links.size(), "boxes": boxes}
	return boxes


## The window around the city's built-up land, snapped to the absolute cell
## grid so cell coordinates (and area keys) do not depend on the window.
static func _window(region, city_id: int) -> Rect2:
	var bounds := Rect2()
	var found := false
	for neighborhood_id in region.cities[city_id]["neighborhood_ids"]:
		var neighborhood = region.neighborhoods[neighborhood_id]
		if neighborhood.street_layout == null:
			continue
		var box: Rect2 = region.jurisdictions[neighborhood.jurisdiction_id].bounds_km
		bounds = box if not found else bounds.merge(box)
		found = true
	for neighborhood in region.neighborhoods:
		if neighborhood.city_id == city_id and neighborhood.street_layout != null and not region.cities[city_id]["neighborhood_ids"].has(neighborhood.id):
			var box: Rect2 = region.jurisdictions[neighborhood.jurisdiction_id].bounds_km
			bounds = box if not found else bounds.merge(box)
			found = true
	# A town being founded has only its frame of arterials yet.
	var frame: Rect2 = region.cities[city_id].get("frame_km", Rect2())
	if frame.has_area():
		bounds = frame if not found else bounds.merge(frame)
		found = true
	if not found:
		return Rect2()
	bounds = bounds.grow(MARGIN_KM)
	var city = region.jurisdictions[region.city_jurisdiction_ids[city_id]]
	bounds = bounds.intersection(city.bounds_km.grow(CELL_KM))
	var low := Vector2i(floori(bounds.position.x / CELL_KM), floori(bounds.position.y / CELL_KM))
	var high := Vector2i(ceili(bounds.end.x / CELL_KM), ceili(bounds.end.y / CELL_KM))
	return Rect2(Vector2(low) * CELL_KM, Vector2(high - low) * CELL_KM)


## Land the given roads (polylines, not built yet) would newly enclose in a
## city: qualifying areas of compute() with the roads that are not among the
## areas without them. Each is a compute() area.
static func preview_enclosed(region, city_id: int, roads: Array) -> Array[Dictionary]:
	var found: Array[Dictionary] = []
	if roads.is_empty():
		return found
	var before: Dictionary = {}
	for area in compute(region, city_id):
		if area["qualifies"]:
			before[area["key"]] = true
	for area in compute(region, city_id, roads):
		if area["qualifies"] and not before.has(area["key"]):
			found.append(area)
	return found


## Land that arterials and collectors under construction will enclose once
## they open: [{city_id, polygon, area_km2, open_day_key}]. Cached until the
## projects or the network change. The analysis takes a tenth of a second, so
## the background workers refresh it and the map reads it with refresh off
## (getting the last plots, possibly a day old).
static func pending_road_plots(region, refresh: bool = true) -> Array:
	var roads_by_city: Dictionary = {}
	var opening_by_city: Dictionary = {}
	var ids: Array = []
	for project in region.road_projects:
		if project.kind != "New road" or project.road_class not in [Roads.ARTERIAL, Roads.COLLECTOR] or project.points.size() < 2:
			continue
		var city_id: int = region.city_id_at_point(project.points[project.points.size() / 2])
		if city_id < 0:
			city_id = region.city_id_at_point(project.points[0])
		if city_id < 0:
			continue
		ids.append(project.id)
		if not roads_by_city.has(city_id):
			roads_by_city[city_id] = []
			opening_by_city[city_id] = 0
		roads_by_city[city_id].append(project.points)
		opening_by_city[city_id] = maxi(int(opening_by_city[city_id]), project.open_day_key)
	var key: int = hash([ids, region.road_geometry_revision, region.road_links.size(), region.neighborhoods.size()])
	var cached = region.development_area_cache.get("pending_plots")
	if cached is Dictionary and (int(cached["key"]) == key or not refresh):
		return cached["plots"] if not ids.is_empty() else []
	if not refresh:
		return []
	var plots: Array = []
	for city_id in roads_by_city:
		for area in preview_enclosed(region, city_id, roads_by_city[city_id]):
			plots.append({"city_id": city_id, "polygon": area["polygon"], "area_km2": area["area_km2"], "open_day_key": opening_by_city[city_id]})
	region.development_area_cache["pending_plots"] = {"key": key, "plots": plots}
	return plots


static func _rasterize(region, city_id: int, window: Rect2, extra_roads: Array = []) -> Dictionary:
	var origin_cell := Vector2i(roundi(window.position.x / CELL_KM), roundi(window.position.y / CELL_KM))
	var w: int = maxi(1, roundi(window.size.x / CELL_KM))
	var h: int = maxi(1, roundi(window.size.y / CELL_KM))
	var kinds := PackedByteArray()
	kinds.resize(w * h)
	kinds.fill(OUTSIDE)
	var city = region.jurisdictions[region.city_jurisdiction_ids[city_id]]
	_fill_polygon(kinds, w, h, window, city.polygon_km, OPEN, -1)
	# Built-up districts of any city, so infill stops at a neighbour's edge.
	for neighborhood in region.neighborhoods:
		if neighborhood.street_layout == null:
			continue
		# A growing district claims its whole planned layout, not just the
		# blocks built so far (its jurisdiction follows the built streets).
		if not neighborhood.street_layout.bounds.intersects(window):
			continue
		_fill_polygon(kinds, w, h, window, neighborhood.street_layout.polygon, BUILT, -1)
	var natural: PackedByteArray = _natural_mask(region, city_id, window, w, h)
	for index in range(w * h):
		if natural[index] == 1 and kinds[index] == OPEN:
			kinds[index] = NATURAL
	for link in region.road_links:
		if link.road_class == Roads.LOCAL or link.points.size() < 2:
			continue
		var kind: int = HIGHWAY if link.road_class == Roads.HIGHWAY else ACCESS_ROAD
		for index in range(link.points.size() - 1):
			_draw_segment(kinds, w, h, window, link.points[index], link.points[index + 1], kind)
	for points in extra_roads:
		for index in range(points.size() - 1):
			_draw_segment(kinds, w, h, window, points[index], points[index + 1], ACCESS_ROAD)
	return {"kinds": kinds, "w": w, "h": h, "window": window, "origin_cell": origin_cell, "label_count": 0}


## Water and steep ground per cell. Terrain never changes, so the mask is
## kept per city and window (the window grows only as the city does).
static func _natural_mask(region, city_id: int, window: Rect2, w: int, h: int) -> PackedByteArray:
	var key := "%d:%s" % [city_id, window]
	var cached = region.development_area_cache.get(key)
	if cached is PackedByteArray and cached.size() == w * h:
		return cached
	var mask := PackedByteArray()
	mask.resize(w * h)
	var terrain = region.terrain
	if terrain != null:
		for y in range(h):
			for x in range(w):
				var point: Vector2 = window.position + Vector2(float(x) + 0.5, float(y) + 0.5) * CELL_KM
				if terrain.water_at(point) or terrain.slope_at(point) > TerrainData.MAX_BUILDING_SLOPE:
					mask[y * w + x] = 1
		# Rivers are often narrower than a cell, so cell centres miss them.
		# Draw them as lines: a river divides land like a road does.
		for river in terrain.rivers:
			var points: PackedVector2Array = river.get("points", PackedVector2Array())
			for index in range(points.size() - 1):
				_draw_mask_segment(mask, w, h, window, points[index], points[index + 1])
	region.development_area_cache[key] = mask
	return mask


static func _draw_mask_segment(mask: PackedByteArray, w: int, h: int, window: Rect2, a: Vector2, b: Vector2) -> void:
	if not Rect2(a, Vector2.ZERO).expand(b).grow(CELL_KM).intersects(window):
		return
	var steps: int = maxi(1, ceili(a.distance_to(b) / (CELL_KM * 0.4)))
	for step in range(steps + 1):
		var point: Vector2 = a.lerp(b, float(step) / float(steps))
		var x: int = floori((point.x - window.position.x) / CELL_KM)
		var y: int = floori((point.y - window.position.y) / CELL_KM)
		if x >= 0 and y >= 0 and x < w and y < h:
			mask[y * w + x] = 1


## Fill a polygon with even-odd scanlines at cell centres. Only cells whose
## kind is `only` (or any when -1) change.
static func _fill_polygon(kinds: PackedByteArray, w: int, h: int, window: Rect2, polygon: PackedVector2Array, kind: int, only: int) -> void:
	if polygon.size() < 3:
		return
	var edges: Array[Vector4] = []
	for index in range(polygon.size()):
		var a: Vector2 = polygon[index]
		var b: Vector2 = polygon[(index + 1) % polygon.size()]
		if is_equal_approx(a.y, b.y):
			continue
		if maxf(a.y, b.y) < window.position.y or minf(a.y, b.y) > window.end.y:
			continue
		edges.append(Vector4(a.x, a.y, b.x, b.y))
	if edges.is_empty():
		return
	edges.sort_custom(func(p: Vector4, q: Vector4) -> bool: return minf(p.y, p.w) < minf(q.y, q.w))
	var crossings := PackedFloat32Array()
	for y in range(h):
		var sy: float = window.position.y + (float(y) + 0.5) * CELL_KM
		crossings.clear()
		for edge in edges:
			if minf(edge.y, edge.w) > sy:
				break
			if (edge.y <= sy) == (edge.w <= sy):
				continue
			crossings.append(edge.x + (sy - edge.y) / (edge.w - edge.y) * (edge.z - edge.x))
		if crossings.size() < 2:
			continue
		crossings.sort()
		for pair in range(0, crossings.size() - 1, 2):
			var first: int = maxi(0, ceili((crossings[pair] - window.position.x) / CELL_KM - 0.5))
			var last: int = mini(w - 1, floori((crossings[pair + 1] - window.position.x) / CELL_KM - 0.5))
			for x in range(first, last + 1):
				var index: int = y * w + x
				if only < 0 or kinds[index] == only:
					kinds[index] = kind


## Mark the cells a road segment passes through, stepping finely enough that
## the line is 8-connected (so a 4-connected flood fill cannot cross it).
static func _draw_segment(kinds: PackedByteArray, w: int, h: int, window: Rect2, a: Vector2, b: Vector2, kind: int) -> void:
	var box := Rect2(a, Vector2.ZERO).expand(b)
	if not box.grow(CELL_KM).intersects(window):
		return
	var steps: int = maxi(1, ceili(a.distance_to(b) / (CELL_KM * 0.4)))
	for step in range(steps + 1):
		var point: Vector2 = a.lerp(b, float(step) / float(steps))
		var x: int = floori((point.x - window.position.x) / CELL_KM)
		var y: int = floori((point.y - window.position.y) / CELL_KM)
		if x < 0 or y < 0 or x >= w or y >= h:
			continue
		var index: int = y * w + x
		if kinds[index] == OUTSIDE:
			continue
		if kinds[index] == OPEN or kinds[index] == NATURAL or kind == ACCESS_ROAD:
			kinds[index] = kind


## Label areas: seeds are open cells beyond CLOSING_KM from every barrier;
## each seed component then grows back over open land within that distance.
static func _label_areas(grid: Dictionary) -> PackedInt32Array:
	var kinds: PackedByteArray = grid["kinds"]
	var w: int = grid["w"]
	var h: int = grid["h"]
	var size: int = w * h
	# Chamfer distance (in cells × 10) to the nearest barrier cell.
	var distance := PackedInt32Array()
	distance.resize(size)
	var far: int = 1 << 28
	for index in range(size):
		var kind: int = kinds[index]
		distance[index] = 0 if kind in [ACCESS_ROAD, HIGHWAY, BUILT, NATURAL] else far
	for y in range(h):
		for x in range(w):
			var index: int = y * w + x
			var best: int = distance[index]
			if x > 0: best = mini(best, distance[index - 1] + 10)
			if y > 0:
				best = mini(best, distance[index - w] + 10)
				if x > 0: best = mini(best, distance[index - w - 1] + 14)
				if x < w - 1: best = mini(best, distance[index - w + 1] + 14)
			distance[index] = best
	for y in range(h - 1, -1, -1):
		for x in range(w - 1, -1, -1):
			var index: int = y * w + x
			var best: int = distance[index]
			if x < w - 1: best = mini(best, distance[index + 1] + 10)
			if y < h - 1:
				best = mini(best, distance[index + w] + 10)
				if x < w - 1: best = mini(best, distance[index + w + 1] + 14)
				if x > 0: best = mini(best, distance[index + w - 1] + 14)
			distance[index] = best
	var reach: int = roundi(CLOSING_KM / CELL_KM * 10.0)
	var labels := PackedInt32Array()
	labels.resize(size)
	labels.fill(-1)
	var count := 0
	var queue := PackedInt32Array()
	for start in range(size):
		if labels[start] >= 0 or kinds[start] != OPEN or distance[start] <= reach:
			continue
		labels[start] = count
		queue.clear()
		queue.append(start)
		var cursor := 0
		while cursor < queue.size():
			var index: int = queue[cursor]
			cursor += 1
			var x: int = index % w
			for next in [index - 1 if x > 0 else -1, index + 1 if x < w - 1 else -1, index - w, index + w]:
				if next < 0 or next >= size or labels[next] >= 0 or kinds[next] != OPEN or distance[next] <= reach:
					continue
				labels[next] = count
				queue.append(next)
		count += 1
	# Grow every seed back over open land, breadth first and all at once, so
	# land near two areas is split between them.
	var frontier := PackedInt32Array()
	for index in range(size):
		if labels[index] >= 0:
			frontier.append(index)
	var steps: int = ceili(CLOSING_KM / CELL_KM) + 1
	for _step in range(steps):
		var next_frontier := PackedInt32Array()
		for index in frontier:
			var label: int = labels[index]
			var x: int = index % w
			for next in [index - 1 if x > 0 else -1, index + 1 if x < w - 1 else -1, index - w, index + w]:
				if next < 0 or next >= size or labels[next] >= 0 or kinds[next] != OPEN:
					continue
				labels[next] = label
				next_frontier.append(next)
		frontier = next_frontier
	# Pockets too narrow to seed an area (a strip between a new road and the
	# town) become areas of their own when barriers close them in on every
	# side, so the town grows up to its roads without leaving gaps. Open land
	# that runs on past the window or into another area stays out.
	for start in range(size):
		if labels[start] >= 0 or kinds[start] != OPEN:
			continue
		labels[start] = count
		queue.clear()
		queue.append(start)
		var enclosed := true
		var cursor := 0
		while cursor < queue.size():
			var index: int = queue[cursor]
			cursor += 1
			var x: int = index % w
			if x == 0 or x == w - 1 or index < w or index >= size - w:
				enclosed = false
			for next in [index - 1 if x > 0 else -1, index + 1 if x < w - 1 else -1, index - w, index + w]:
				if next < 0 or next >= size:
					continue
				if kinds[next] == OUTSIDE or kinds[next] == OPEN and labels[next] >= 0 and labels[next] != count:
					enclosed = false
				if kinds[next] != OPEN or labels[next] >= 0:
					continue
				labels[next] = count
				queue.append(next)
		if enclosed and queue.size() * CELL_KM * CELL_KM >= MIN_AREA_KM2:
			count += 1
		else:
			for index in queue:
				labels[index] = POCKET_LEFT_OPEN
	for index in range(size):
		if labels[index] == POCKET_LEFT_OPEN:
			labels[index] = -1
	grid["label_count"] = count
	return labels


## Trace the area's outer boundary, grow it to the surrounding road
## centrelines and cut it by the roads and districts around it.
static func _outline(region, city_id: int, grid: Dictionary, labels: PackedInt32Array, label: int, extra_roads: Array = []) -> PackedVector2Array:
	var w: int = grid["w"]
	var h: int = grid["h"]
	var window: Rect2 = grid["window"]
	var traced: PackedVector2Array = _trace(labels, w, h, label, window)
	if traced.size() < 3:
		return PackedVector2Array()
	traced = _simplify(traced, SIMPLIFY_KM)
	if traced.size() < 3:
		return PackedVector2Array()
	var grown: Array[PackedVector2Array] = Geometry2D.offset_polygon(traced, CELL_KM * 1.6, Geometry2D.JOIN_MITER)
	if grown.is_empty():
		return PackedVector2Array()
	var pieces: Array[PackedVector2Array] = [_largest(grown)]
	# Straightening can cut a corner between two roads by up to SIMPLIFY_KM:
	# near the roads, grow that much further, so the roads (which cut it
	# below) set the edge right into the corner. Open edges stay put.
	var reach: Array[PackedVector2Array] = Geometry2D.offset_polygon(traced, CELL_KM * 1.6 + SIMPLIFY_KM, Geometry2D.JOIN_MITER)
	if not reach.is_empty():
		var far: PackedVector2Array = _largest(reach)
		var far_box: Rect2 = Geography._bounds(far)
		for link in region.road_links:
			if link.road_class == Roads.LOCAL or link.points.size() < 2 or not Geography._bounds(link.points).grow(CORNER_REACH_KM).intersects(far_box):
				continue
			for strip in Geometry2D.offset_polyline(link.points, CORNER_REACH_KM, Geometry2D.JOIN_MITER, Geometry2D.END_SQUARE):
				for extra in Geometry2D.intersect_polygons(far, strip):
					if extra.size() < 3 or Geometry2D.is_polygon_clockwise(extra):
						continue
					var joined: Array[PackedVector2Array] = Geometry2D.merge_polygons(pieces[0], extra)
					if not joined.is_empty():
						pieces = [_largest(joined)]
	var box: Rect2 = Geography._bounds(pieces[0]).grow(CELL_KM)
	var cutters: Array[PackedVector2Array] = []
	var near: Array = []
	var degree: Dictionary = {}
	for link in region.road_links:
		if link.road_class == Roads.LOCAL or link.points.size() < 2:
			continue
		var link_box := Rect2(link.points[0], Vector2.ZERO)
		for point in link.points:
			link_box = link_box.expand(point)
		if not link_box.grow(DEAD_END_REACH_KM).intersects(box):
			continue
		near.append(link)
		for node_id in [link.from_node_id, link.to_node_id]:
			degree[node_id] = int(degree.get(node_id, 0)) + 1
	for link in near:
		# A road that ends in the area (a town's arm, a spur) cuts on along
		# its line, so the land beside it is not joined around its end.
		var points: PackedVector2Array = link.points.duplicate()
		if int(degree[link.from_node_id]) == 1:
			points.insert(0, points[0] + (points[0] - points[1]).normalized() * DEAD_END_REACH_KM)
		if int(degree[link.to_node_id]) == 1:
			var last: int = points.size() - 1
			points.append(points[last] + (points[last] - points[last - 1]).normalized() * DEAD_END_REACH_KM)
		for strip in Geometry2D.offset_polyline(points, 0.004, Geometry2D.JOIN_MITER, Geometry2D.END_SQUARE):
			cutters.append(strip)
	for points in extra_roads:
		for strip in Geometry2D.offset_polyline(points, 0.004, Geometry2D.JOIN_MITER, Geometry2D.END_SQUARE):
			cutters.append(strip)
	for neighborhood in region.neighborhoods:
		if neighborhood.street_layout == null:
			continue
		if neighborhood.street_layout.bounds.intersects(box):
			cutters.append(neighborhood.street_layout.polygon)
	# A road wholly inside a piece would cut a hole. It waits until the roads
	# it joins have cut the piece and it reaches the piece's edge (the main
	# streets from a town's centre only cut once the others have); one that
	# never does (a closed loop inside the area) is left out.
	var pending: Array[PackedVector2Array] = cutters
	var progress := true
	while progress and not pending.is_empty():
		progress = false
		var waiting: Array[PackedVector2Array] = []
		for cutter in pending:
			var next: Array[PackedVector2Array] = []
			var hole := false
			for piece in pieces:
				var parts: Array[PackedVector2Array] = Geometry2D.clip_polygons(piece, cutter)
				for part in parts:
					if part.size() >= 3 and Geometry2D.is_polygon_clockwise(part) != Geometry2D.is_polygon_clockwise(piece):
						hole = true
				if hole:
					break
				next.append_array(parts)
			if hole:
				waiting.append(cutter)
				continue
			progress = true
			pieces = next
			if pieces.is_empty():
				return PackedVector2Array()
		pending = waiting
	# Keep the piece that covers most of the traced area.
	var best := PackedVector2Array()
	var best_overlap := 0.0
	for piece in pieces:
		var overlap := 0.0
		for shared in Geometry2D.intersect_polygons(piece, traced):
			overlap += Geography.polygon_area(shared)
		if overlap > best_overlap:
			best_overlap = overlap
			best = piece
	if best.size() < 3:
		return best
	# Close the slit a road's cut line leaves where it ends inside the piece.
	best = _closed(best, 0.006)
	best = _without_panhandles(best)
	if best.size() < 3:
		return best
	var city = region.jurisdictions[region.city_jurisdiction_ids[city_id]]
	if _leaves_city(best, city):
		best = _largest(Geometry2D.intersect_polygons(best, city.polygon_km))
	return _without_repeats(best)


## Parts of an area narrower than this (twice the value) are not built: a
## strip beyond a road holds one row of lots at most, and a district stops at
## the road instead of running on along it.
const PANHANDLE_KM = 0.04
## How far a dead-end road's line cuts on past its end.
const DEAD_END_REACH_KM = 0.4


## The polygon without its thin strips and the necks that join them: shrunk
## and grown back by PANHANDLE_KM (square corners stay square), largest part,
## inside the original. Done near the origin, where clipping is exact.
static func _without_panhandles(polygon: PackedVector2Array) -> PackedVector2Array:
	var anchor: Vector2 = polygon[0]
	var local := PackedVector2Array()
	for point in polygon:
		local.append(point - anchor)
	var shrunk: Array[PackedVector2Array] = Geometry2D.offset_polygon(local, -PANHANDLE_KM, Geometry2D.JOIN_MITER)
	if shrunk.is_empty():
		return polygon
	var core: PackedVector2Array = _largest(Geometry2D.offset_polygon(_largest(shrunk), PANHANDLE_KM, Geometry2D.JOIN_MITER))
	var kept: PackedVector2Array = _largest(Geometry2D.intersect_polygons(core, local))
	if kept.size() < 3:
		return polygon
	var result := PackedVector2Array()
	for point in kept:
		result.append(point + anchor)
	return result


## The polygon grown and shrunk back by `km`: gaps narrower than twice that
## close. Done near the origin.
static func _closed(polygon: PackedVector2Array, km: float) -> PackedVector2Array:
	var anchor: Vector2 = polygon[0]
	var local := PackedVector2Array()
	for point in polygon:
		local.append(point - anchor)
	var grown: Array[PackedVector2Array] = Geometry2D.offset_polygon(local, km, Geometry2D.JOIN_MITER)
	if grown.is_empty():
		return polygon
	var back: PackedVector2Array = _largest(Geometry2D.offset_polygon(_largest(grown), -km, Geometry2D.JOIN_MITER))
	if back.size() < 3:
		return polygon
	var result := PackedVector2Array()
	for point in back:
		result.append(point + anchor)
	return result


## Drop points within a metre of the one before: clipping leaves such pairs,
## and they break triangulation at world coordinates.
static func _without_repeats(polygon: PackedVector2Array) -> PackedVector2Array:
	var result := PackedVector2Array()
	for point in polygon:
		if result.is_empty() or result[result.size() - 1].distance_to(point) > 0.001:
			result.append(point)
	while result.size() > 3 and result[0].distance_to(result[result.size() - 1]) <= 0.001:
		result.remove_at(result.size() - 1)
	return result if result.size() >= 3 else PackedVector2Array()


static func _leaves_city(polygon: PackedVector2Array, city) -> bool:
	for point in polygon:
		if not city.contains_point(point):
			return true
	return false


static func _largest(parts: Array[PackedVector2Array]) -> PackedVector2Array:
	var best := PackedVector2Array()
	var best_area := 0.0
	for part in parts:
		var area: float = Geography.polygon_area(part)
		if area > best_area:
			best_area = area
			best = part
	return best


## Outer boundary of one label as a polygon along cell edges (square tracing
## over cell corners, keeping the label on the left).
static func _trace(labels: PackedInt32Array, w: int, h: int, label: int, window: Rect2) -> PackedVector2Array:
	var inside := func(x: int, y: int) -> bool:
		return x >= 0 and y >= 0 and x < w and y < h and labels[y * w + x] == label
	var start := Vector2i(-1, -1)
	for y in range(h):
		for x in range(w):
			if labels[y * w + x] == label:
				start = Vector2i(x, y)
				break
		if start.x >= 0:
			break
	if start.x < 0:
		return PackedVector2Array()
	# Walk corners. Directions: 0 right, 1 down, 2 left, 3 up (y grows down).
	var dirs: Array[Vector2i] = [Vector2i.RIGHT, Vector2i.DOWN, Vector2i.LEFT, Vector2i.UP]
	var corner: Vector2i = start
	var dir := 0
	var points := PackedVector2Array()
	var guard: int = 4 * (w + 1) * (h + 1)
	while guard > 0:
		guard -= 1
		points.append(window.position + Vector2(corner) * CELL_KM)
		# Cells around the corner, relative to the walking direction: the
		# label is kept on the right-hand side (clockwise in screen space).
		var turned := false
		for turn in [-1, 0, 1, 2]:
			var d: int = posmod(dir + turn, 4)
			var step: Vector2i = dirs[d]
			# Cell on the right of the edge from corner to corner + step.
			var right_cell: Vector2i
			var left_cell: Vector2i
			match d:
				0:
					right_cell = corner
					left_cell = corner + Vector2i(0, -1)
				1:
					right_cell = corner + Vector2i(-1, 0)
					left_cell = corner
				2:
					right_cell = corner + Vector2i(-1, -1)
					left_cell = corner + Vector2i(-1, 0)
				3:
					right_cell = corner + Vector2i(0, -1)
					left_cell = corner + Vector2i(-1, -1)
			if inside.call(right_cell.x, right_cell.y) and not inside.call(left_cell.x, left_cell.y):
				dir = d
				corner += step
				turned = true
				break
		if not turned or corner == start:
			break
	# Drop collinear corners.
	var result := PackedVector2Array()
	for index in range(points.size()):
		var previous: Vector2 = points[index - 1]
		var current: Vector2 = points[index]
		var following: Vector2 = points[(index + 1) % points.size()]
		if absf((current - previous).cross(following - current)) > 0.0000001:
			result.append(current)
	return result


static func _simplify(points: PackedVector2Array, tolerance: float) -> PackedVector2Array:
	if points.size() < 5:
		return points
	# Douglas–Peucker on the closed ring, split at the two farthest points.
	var far_index := 0
	var far_distance := 0.0
	for index in range(points.size()):
		var d: float = points[0].distance_squared_to(points[index])
		if d > far_distance:
			far_distance = d
			far_index = index
	var first := PackedVector2Array()
	for index in range(0, far_index + 1):
		first.append(points[index])
	var second := PackedVector2Array()
	for index in range(far_index, points.size()):
		second.append(points[index])
	second.append(points[0])
	var a: PackedVector2Array = _douglas_peucker(first, tolerance)
	var b: PackedVector2Array = _douglas_peucker(second, tolerance)
	var result := PackedVector2Array()
	for index in range(a.size() - 1):
		result.append(a[index])
	for index in range(b.size() - 1):
		result.append(b[index])
	return result


static func _douglas_peucker(points: PackedVector2Array, tolerance: float) -> PackedVector2Array:
	if points.size() < 3:
		return points
	var keep := PackedByteArray()
	keep.resize(points.size())
	keep[0] = 1
	keep[points.size() - 1] = 1
	var stack: Array[Vector2i] = [Vector2i(0, points.size() - 1)]
	while not stack.is_empty():
		var span: Vector2i = stack.pop_back()
		var best := -1
		var best_distance := tolerance
		for index in range(span.x + 1, span.y):
			var closest: Vector2 = Geometry2D.get_closest_point_to_segment(points[index], points[span.x], points[span.y])
			var d: float = points[index].distance_to(closest)
			if d > best_distance:
				best_distance = d
				best = index
		if best >= 0:
			keep[best] = 1
			stack.append(Vector2i(span.x, best))
			stack.append(Vector2i(best, span.y))
	var result := PackedVector2Array()
	for index in range(points.size()):
		if keep[index] == 1:
			result.append(points[index])
	return result


## The longest straight run of an access road along the area's edge. Infill
## streets run parallel to it.
static func _frontage(region, polygon: PackedVector2Array) -> Dictionary:
	var box: Rect2 = Geography._bounds(polygon).grow(0.05)
	var best := {}
	var best_length := 0.0
	for link in region.road_links:
		if link.road_class not in [Roads.ARTERIAL, Roads.COLLECTOR] or link.points.size() < 2:
			continue
		for index in range(link.points.size() - 1):
			var a: Vector2 = link.points[index]
			var b: Vector2 = link.points[index + 1]
			if not box.has_point(a) and not box.has_point(b):
				continue
			var middle: Vector2 = (a + b) * 0.5
			if _distance_to_ring(middle, polygon) > 0.03:
				continue
			var length: float = a.distance_to(b)
			if length > best_length:
				best_length = length
				best = {"first": a, "last": b, "link_id": link.id}
	return best


static func _distance_to_ring(point: Vector2, polygon: PackedVector2Array) -> float:
	var best := INF
	for index in range(polygon.size()):
		var closest: Vector2 = Geometry2D.get_closest_point_to_segment(point, polygon[index], polygon[(index + 1) % polygon.size()])
		best = minf(best, point.distance_to(closest))
	return best
