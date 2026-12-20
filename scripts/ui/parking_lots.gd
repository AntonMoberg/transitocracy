extends RefCounted
## Surface parking lots, laid out a block at a time: the parking of a block's
## lots (behind its shops and flats, a core block's courtyard, an office
## park's front) is joined into one paved area, and stalls are laid over it
## on one grid along the block's street, rows back to back with an aisle
## between pairs. The City view paves the areas and paints the stall lines;
## ParkedCars parks the simulation's cars in the stalls.

## Stall size (m), the aisle between pairs of rows and the margin kept from
## the lot's edge.
const STALL_DEPTH_M := 5.0
const STALL_WIDTH_M := 2.6
const AISLE_M := 6.5
## A way in a lot is clear when this far (m) to either side of its middle
## misses the buildings: a car keeping right, and its width.
const LANE_CLEAR_M := 2.8
## What no car uses is planted: on a grid this fine (m), trees this far
## apart (m).
const GREEN_CELL_M := 1.5
const GREEN_TREE_SPACING_M := 7.0
const EDGE_M := 0.6
## The driveway across the rows (m wide).
const DRIVE_M := 6.5
## An entrance where the lot comes this close (m) to its block's edge.
const ENTRANCE_REACH_M := 16.0
## Other ways in, to reach the rest of a lot, may cross this far (m) to a
## street: a drive between buildings.
const ACCESS_REACH_M := 45.0
## Lots' pieces are grown this much (km) before they are joined, so lots that
## only touch become one.
const JOIN_KM := 0.0003


## A district's lots: [{polygon (km), axis, home, stalls: [[centre km,
## direction across the stall (unit)], ...], lines: [[a km, b km], ...]}].
## `home` lots belong to flats (residents park there); the others to shops
## and offices (workers and shoppers do).
static func for_neighborhood(neighborhood) -> Array:
	# Laid out once for each state of the neighborhood's buildings: the 3D
	# view and the parked cars both ask.
	var key: int = _signature(neighborhood)
	_lock.lock()
	var cached = _laid_out.get(key)
	_lock.unlock()
	if cached != null:
		return cached
	var result: Array = _lay_out(_inputs(neighborhood))
	_store(key, result)
	return result


## A district's lots as for_neighborhood, if laid out; if not, null, and they
## are laid out on a worker: a district's can take 80 ms, too long for a
## frame.
static func ready_for(neighborhood):
	var key: int = _signature(neighborhood)
	_lock.lock()
	var done: Array = _tasks.keys().filter(func(signature: int) -> bool: return WorkerThreadPool.is_task_completed(_tasks[signature]))
	var finished: Array = done.map(func(signature: int) -> int: return _tasks[signature])
	for signature in done:
		_tasks.erase(signature)
	var cached = _laid_out.get(key)
	var running: bool = _tasks.has(key)
	_lock.unlock()
	for task in finished:
		WorkerThreadPool.wait_for_task_completion(task)
	if cached != null:
		return cached
	if not running:
		var inputs: Array = _inputs(neighborhood)
		_lock.lock()
		_tasks[key] = WorkerThreadPool.add_task(func() -> void: _store(key, _lay_out(inputs)), true, "Parking lots")
		_lock.unlock()
	return null


## Waits for the lots being laid out: before the game quits, which a task
## still running would crash.
static func finish_all() -> void:
	_lock.lock()
	var running: Array = _tasks.values()
	_tasks.clear()
	_lock.unlock()
	for task in running:
		WorkerThreadPool.wait_for_task_completion(task)


static func _signature(neighborhood) -> int:
	var signature: Array = [neighborhood.id, neighborhood.street_layout.blocks.size() if neighborhood.street_layout != null else 0]
	for record in neighborhood.buildings:
		if record.get("parking") != null or record.state != "Planned":
			signature.append([record.block_id, record.state, record.get("parking", []), record.footprints])
	return hash(signature)


static func _store(key: int, lots: Array) -> void:
	_lock.lock()
	if _laid_out.size() > 256:
		_laid_out.clear()
	_laid_out[key] = lots
	_lock.unlock()


static var _laid_out: Dictionary = {} # signature -> lots
static var _tasks: Dictionary = {} # signature -> WorkerThreadPool task laying them out
static var _lock := Mutex.new()


## What laying out a district's lots needs, by block: [{block, pieces, axis,
## home, work, footprints, outline}], read on the caller's thread.
static func _inputs(neighborhood) -> Array:
	var groups: Dictionary = {}
	for record in neighborhood.buildings:
		if record.state != "Complete" or record.get("parking", []).is_empty():
			continue
		var key: int = int(record.block_id)
		if not groups.has(key):
			groups[key] = {"block": key, "pieces": [], "axis": Vector2(record.get("parking_axis", Vector2.RIGHT)), "home": 0, "work": 0, "footprints": [], "outline": PackedVector2Array()}
		var group: Dictionary = groups[key]
		group.pieces.append_array(record.parking)
		group["home" if record.zone == "Residential" else "work"] += 1
	if groups.is_empty():
		return []
	# Buildings the joined areas must not reach over.
	for record in neighborhood.buildings:
		if groups.has(int(record.block_id)) and record.state != "Planned":
			groups[int(record.block_id)].footprints.append_array(record.footprints)
	var blocks: Array = neighborhood.street_layout.blocks if neighborhood.street_layout != null else []
	for key in groups:
		if key >= 0 and key < blocks.size():
			groups[key].outline = blocks[key].polygon
	return groups.values()


## Lots from _inputs; any thread.
static func _lay_out(groups: Array) -> Array:
	var result: Array = []
	for group in groups:
		for area in _join(group.pieces):
			var lot: Dictionary = {"polygon": area, "block": group.block, "axis": group.axis.normalized(), "home": group.home > group.work, "stalls": [], "lines": [], "entrances": []}
			_stalls(lot, group.footprints, group.outline)
			result.append(lot)
	return result


## The pieces joined where they touch, near the first piece's corner: the
## world's coordinates are too large for the joins' precision.
static func _join(pieces: Array) -> Array:
	var anchor: Vector2 = pieces[0][0]
	var areas: Array = []
	for piece in pieces:
		var local := PackedVector2Array()
		for point in piece:
			local.append((point - anchor) * 1000.0)
		for grown in Geometry2D.offset_polygon(local, JOIN_KM * 1000.0, Geometry2D.JOIN_MITER):
			var merged: PackedVector2Array = grown
			var kept: Array = []
			for area in areas:
				var joined: Array = Geometry2D.merge_polygons(merged, area)
				var outer: Array = joined.filter(func(polygon: PackedVector2Array) -> bool: return not Geometry2D.is_polygon_clockwise(polygon))
				if outer.size() == 1:
					merged = outer[0]
				else:
					kept.append(area)
			kept.append(merged)
			areas = kept
	var result: Array = []
	for area in areas:
		var world := PackedVector2Array()
		for point in area:
			world.append(anchor + point / 1000.0)
		result.append(world)
	return result


## Stalls over the lot: rows along its axis from its street side, two rows
## back to back between aisles; only whole stalls inside it and clear of
## buildings. A two-way driveway across the rows (no stalls) joins the
## aisles; cars come in from the street where it, or the main aisle (the
## one nearest the lot's middle), meets the block's edge.
##
## The lot's roads are its aisles and the lanes across them (the driveway,
## and lanes round its ends when that reaches more stalls); entrances are
## where they meet the lot's edge by a street, enough of them that every
## stall can be driven to. A stall no car could reach is not laid out.
##
## lot.entrances: [{at (km), out (unit, towards the street), reach: to the
## block's edge (m)}]. Each stall: [centre, direction to its aisle, the
## point in the aisle before it, {entrance index: the shortest way from the
## entrance to that point, [km]}].
static func _stalls(lot: Dictionary, footprints: Array, block_outline: PackedVector2Array = PackedVector2Array()) -> void:
	var polygon: PackedVector2Array = lot.polygon
	var u: Vector2 = lot.axis
	var v: Vector2 = u.orthogonal()
	var anchor: Vector2 = polygon[0]
	var low := Vector2(INF, INF)
	var high := Vector2(-INF, -INF)
	for point in polygon:
		var local := Vector2((point - anchor).dot(u), (point - anchor).dot(v)) * 1000.0
		low = low.min(local)
		high = high.max(local)
	var to_world := func(x: float, y: float) -> Vector2: return anchor + (u * x + v * y) / 1000.0
	# The lot in this frame: the world's coordinates are too large for
	# Geometry2D's point tests.
	var shape := PackedVector2Array()
	for point in polygon:
		shape.append(Vector2((point - anchor).dot(u), (point - anchor).dot(v)) * 1000.0)
	var near_box: Rect2 = Rect2(anchor, Vector2.ZERO)
	for point in polygon:
		near_box = near_box.expand(point)
	var nearby: Array = footprints.filter(func(footprint: PackedVector2Array) -> bool:
		var box := Rect2(footprint[0], Vector2.ZERO)
		for point in footprint:
			box = box.expand(point)
		return box.intersects(near_box))
	# Buildings in the lot's frame (m), to keep the ways in clear of.
	# (Those near enough to matter: in the lot, or between it and a street.)
	var blocks: Array = []
	var block_boxes: Array[Rect2] = []
	var reach_box := Rect2(low, high - low).grow(ENTRANCE_REACH_M + LANE_CLEAR_M)
	for footprint in footprints:
		var local := PackedVector2Array()
		for point in footprint:
			local.append(Vector2((point - anchor).dot(u), (point - anchor).dot(v)) * 1000.0)
		var box := Rect2(local[0], Vector2.ZERO)
		for point in local:
			box = box.expand(point)
		if box.intersects(reach_box):
			blocks.append(local)
			block_boxes.append(box)
	var hits_block := func(shape: PackedVector2Array) -> bool:
		var box := Rect2(shape[0], Vector2.ZERO)
		for point in shape:
			box = box.expand(point)
		for index in range(blocks.size()):
			if block_boxes[index].intersects(box) and not Geometry2D.intersect_polygons(blocks[index], shape).is_empty():
				return true
		return false
	# Whether a car keeping right on its way from a to b, either way, misses
	# every building.
	var clear := func(a: Vector2, b: Vector2) -> bool:
		var along: Vector2 = (b - a).normalized()
		var side := Vector2(-along.y, along.x) * LANE_CLEAR_M
		return not hits_block.call(PackedVector2Array([a - side - along, b - side + along, b + side + along, a + side - along]))
	var clear_ways: Dictionary = {} # [a, b] -> clear, for ways many stalls share
	var clear_way := func(a: Vector2, b: Vector2) -> bool:
		var key := [a, b]
		if not clear_ways.has(key):
			clear_ways[key] = clear.call(a, b)
		return clear_ways[key]
	# The block's edge in the same frame: entrances only where the lot
	# reaches it.
	var edge := PackedVector2Array()
	for point in block_outline:
		edge.append(Vector2((point - anchor).dot(u), (point - anchor).dot(v)) * 1000.0)
	var to_street := func(at: Vector2) -> float:
		var nearest := INF if edge.size() >= 3 else 0.0
		for index in range(edge.size()):
			nearest = minf(nearest, Geometry2D.get_closest_point_to_segment(at, edge[index], edge[(index + 1) % edge.size()]).distance_to(at))
		return nearest
	# The driveway: across the rows, as near the middle as is clear of
	# buildings.
	var drive_x: float = (low.x + high.x) * 0.5
	var offsets: Array = [0.0]
	for step in range(1, int((high.x - low.x) / STALL_WIDTH_M)):
		offsets.append_array([step * STALL_WIDTH_M, -step * STALL_WIDTH_M])
	for offset in offsets:
		var x: float = (low.x + high.x) * 0.5 + offset
		if x > low.x + DRIVE_M and x < high.x - DRIVE_M and clear.call(Vector2(x, low.y), Vector2(x, high.y)):
			drive_x = x
			break
	# The rows and their aisles: the lot cut across at the buildings' sides,
	# each piece filled from a building with an aisle along its face, or
	# from the lot's edge.
	var bands: Array = [] # the buildings' extents across the rows, merged
	for block in blocks:
		var reach := Vector4(INF, -INF, INF, -INF) # x from, to, y from, to
		for point in block:
			reach = Vector4(minf(reach.x, point.x), maxf(reach.y, point.x), minf(reach.z, point.y), maxf(reach.w, point.y))
		if reach.y > low.x and reach.x < high.x and reach.w > low.y and reach.z < high.y:
			bands.append(Vector2(maxf(reach.z, low.y), minf(reach.w, high.y)))
	bands.sort_custom(func(a: Vector2, b: Vector2) -> bool: return a.x < b.x)
	var merged: Array = []
	for band in bands:
		if not merged.is_empty() and band.x <= merged[-1].y + 1.0:
			merged[-1] = Vector2(merged[-1].x, maxf(merged[-1].y, band.y))
		else:
			merged.append(band)
	# Ways to cut the rows: spans [from, to, laid from the top, start: 0 a
	# row, 1 an aisle, 2 a row on the aisle before it].
	var first: float = low.y + EDGE_M
	var last: float = high.y - EDGE_M * 0.5
	var plans: Array = [[[first, last, false, 0]], [[first, last, true, 0]]]
	for from_buildings in [true, false]:
		if merged.is_empty():
			break
		var spans: Array = []
		var at_y: float = first
		for index in range(merged.size()):
			var band: Vector2 = merged[index]
			if band.x > at_y:
				if from_buildings or index > 0:
					# From its face down, an aisle along it.
					spans.append([at_y, minf(band.x, last), true, 1])
				else:
					# From the lot's edge up to it.
					spans.append([at_y, minf(band.x, last), false, 0])
			# Beside it.
			spans.append([maxf(band.x, first), minf(band.y, last), false, 2 if from_buildings and band.x - at_y >= AISLE_M else 0])
			at_y = band.y
		if at_y < last:
			spans.append([at_y, last, not from_buildings, 1 if from_buildings else 0])
		plans.append(spans)
	# Each laid out: the one with the most stalls.
	var lay_out := func(spans: Array) -> Dictionary:
		var plan: Dictionary = {"stalls": [], "lines": [], "entrances": []}
		var rows: Array = [] # [y, facing, aisle y]
		for span in spans:
			var length: float = span[1] - span[0]
			var t := 0.0
			var after := true # the next row's aisle is after it
			if span[3] == 1:
				t = AISLE_M
				after = false
			elif span[3] == 2:
				after = false
			while true:
				if after:
					if t + STALL_DEPTH_M + AISLE_M > length:
						# No room for its aisle: a last row on the one before,
						# if there is one.
						break
				elif t + STALL_DEPTH_M > length:
					break
				# t from the span's start edge; to the lot's frame.
				var from_y: float = span[1] - t - STALL_DEPTH_M if span[2] else span[0] + t
				var ahead: float = 1.0 if after else -1.0 # its aisle, onward in t
				var facing: float = -ahead if span[2] else ahead
				var aisle_y: float = from_y + STALL_DEPTH_M + AISLE_M * 0.5 if facing > 0.0 else from_y - AISLE_M * 0.5
				rows.append([from_y, facing, aisle_y])
				t += STALL_DEPTH_M + (AISLE_M if after else 0.0)
				after = not after
		var aisles: Array = []
		for row in rows:
			if not aisles.has(row[2]):
				aisles.append(row[2])
		# Where stalls fit, row by row: [x, fits] slots (lanes across the
		# rows take some of them later).
		var slots_by_row: Array = []
		for row in rows:
			var y: float = row[0]
			var aisle_y: float = row[2]
			var slots: Array = []
			var x: float = low.x + EDGE_M
			while x + STALL_WIDTH_M <= high.x - EDGE_M + 0.01:
				var corners: Array = [to_world.call(x + 0.2, y + 0.2), to_world.call(x + STALL_WIDTH_M - 0.2, y + 0.2), to_world.call(x + STALL_WIDTH_M - 0.2, y + STALL_DEPTH_M - 0.2), to_world.call(x + 0.2, y + STALL_DEPTH_M - 0.2)]
				var fits: bool = [Vector2(x + 0.2, y + 0.2), Vector2(x + STALL_WIDTH_M - 0.2, y + 0.2), Vector2(x + STALL_WIDTH_M - 0.2, y + STALL_DEPTH_M - 0.2), Vector2(x + 0.2, y + STALL_DEPTH_M - 0.2)].all(func(corner: Vector2) -> bool: return Geometry2D.is_point_in_polygon(corner, shape))
				if fits:
					var outline := PackedVector2Array(corners)
					fits = not nearby.any(func(footprint: PackedVector2Array) -> bool: return not Geometry2D.intersect_polygons(footprint, outline).is_empty())
				if fits:
					# Its aisle in front must be open too, to drive out of it.
					var half: float = AISLE_M * 0.5
					fits = not hits_block.call(PackedVector2Array([Vector2(x, aisle_y - half), Vector2(x + STALL_WIDTH_M, aisle_y - half), Vector2(x + STALL_WIDTH_M, aisle_y + half), Vector2(x, aisle_y + half)]))
				slots.append([x, fits])
				x += STALL_WIDTH_M
			slots_by_row.append(slots)
		var paved_ways: Dictionary = {}
		# A way inside the lot that a car fits along.
		var paved := func(a: Vector2, b: Vector2) -> bool:
			var key := [a, b]
			if paved_ways.has(key):
				return paved_ways[key]
			var inside := true
			var steps: int = maxi(1, ceili(a.distance_to(b) / 3.0))
			for step in range(steps + 1):
				var point: Vector2 = a.lerp(b, float(step) / steps)
				if not Geometry2D.is_point_in_polygon(point, shape):
					inside = false
					break
			paved_ways[key] = inside and clear_way.call(a, b)
			return paved_ways[key]
		var sorted_aisles: Array = aisles.duplicate()
		sorted_aisles.sort()
		var middle: float = sorted_aisles[0] if not sorted_aisles.is_empty() else 0.0
		for aisle_y in sorted_aisles:
			if absf(aisle_y - (low.y + high.y) * 0.5) < absf(middle - (low.y + high.y) * 0.5):
				middle = aisle_y
		# The lot laid out with these lanes across the rows: its roads (nodes
		# where lanes meet aisles, edges along them where a car fits),
		# entrances enough to reach them all, and the stalls a car can reach.
		var evaluate := func(crossings: Array) -> Dictionary:
			var result: Dictionary = {"stalls": [], "lines": [], "entrances": []}
			var nodes: Array = [] # local points
			var node_at := func(point: Vector2) -> int:
				for index in range(nodes.size()):
					if nodes[index].distance_to(point) < 0.05:
						return index
				nodes.append(point)
				return nodes.size() - 1
			var links: Dictionary = {} # node -> [[node, metres]]
			var link := func(a: int, b: int) -> void:
				var length: float = nodes[a].distance_to(nodes[b])
				links.get_or_add(a, []).append([b, length])
				links.get_or_add(b, []).append([a, length])
			var along_aisle: Dictionary = {} # aisle y -> its nodes, by x
			for x in crossings:
				var previous := -1
				for aisle_y in sorted_aisles:
					var here: int = node_at.call(Vector2(x, aisle_y))
					along_aisle.get_or_add(aisle_y, []).append(here)
					if previous >= 0 and paved.call(nodes[previous], nodes[here]):
						link.call(previous, here)
					previous = here
			for aisle_y in along_aisle:
				var on: Array = along_aisle[aisle_y]
				on.sort_custom(func(a: int, b: int) -> bool: return nodes[a].x < nodes[b].x)
				for index in range(1, on.size()):
					if paved.call(nodes[on[index - 1]], nodes[on[index]]):
						link.call(on[index - 1], on[index])
			# Ways in from the street: where a lane or an aisle meets the
			# lot's edge near a street, the way out to it clear. [at, out,
			# the node it leads to, usual]
			var candidates: Array = []
			for x in crossings:
				if sorted_aisles.is_empty():
					break
				for end in range(2):
					var inner: float = sorted_aisles[0] if end == 0 else sorted_aisles[-1]
					candidates.append([Vector2(x, [low.y, high.y][end]), Vector2(0.0, [-1.0, 1.0][end]), node_at.call(Vector2(x, inner)), x == drive_x])
			for aisle_y in sorted_aisles:
				var on: Array = along_aisle.get(aisle_y, [])
				if on.is_empty():
					continue
				for end in range(2):
					candidates.append([Vector2([low.x, high.x][end], aisle_y), Vector2([-1.0, 1.0][end], 0.0), on[0] if end == 0 else on[-1], aisle_y == middle])
			var usable: Array = []
			for candidate in candidates:
				var at: Vector2 = candidate[0]
				var reach: float = to_street.call(at)
				if reach < (ENTRANCE_REACH_M if candidate[3] else ACCESS_REACH_M) and clear_way.call(at, at + candidate[1] * reach) and paved.call(nodes[candidate[2]], at + (nodes[candidate[2]] - at).normalized() * 0.5):
					usable.append([at, candidate[1], candidate[2], reach, candidate[3]])
			# The usual entrances, then more until every node can be reached.
			var reached := func(from: Array) -> Dictionary:
				var seen: Dictionary = {}
				var queue: Array = from.duplicate()
				while not queue.is_empty():
					var node: int = queue.pop_back()
					if seen.has(node):
						continue
					seen[node] = true
					for next in links.get(node, []):
						queue.append(next[0])
				return seen
			var chosen: Array = usable.filter(func(candidate: Array) -> bool: return candidate[4])
			var covered: Dictionary = reached.call(chosen.map(func(candidate: Array) -> int: return candidate[2]))
			while covered.size() < nodes.size():
				var best_gain := 0
				var best_candidate: Array = []
				for candidate in usable:
					if chosen.has(candidate) or covered.has(candidate[2]):
						continue
					var gain: int = reached.call([candidate[2]]).size()
					if gain > best_gain:
						best_gain = gain
						best_candidate = candidate
				if best_candidate.is_empty():
					break
				chosen.append(best_candidate)
				covered = reached.call(chosen.map(func(candidate: Array) -> int: return candidate[2]))
			# From each entrance, the shortest way to every node.
			var ways: Array = [] # per entrance: node -> [metres, previous node]
			for entrance in chosen:
				var best_to: Dictionary = {entrance[2]: [entrance[0].distance_to(nodes[entrance[2]]), -1]}
				var open_nodes: Array = [entrance[2]]
				while not open_nodes.is_empty():
					open_nodes.sort_custom(func(a: int, b: int) -> bool: return best_to[a][0] > best_to[b][0])
					var node: int = open_nodes.pop_back()
					for next in links.get(node, []):
						var cost: float = best_to[node][0] + next[1]
						if not best_to.has(next[0]) or cost < best_to[next[0]][0] - 0.01:
							best_to[next[0]] = [cost, node]
							open_nodes.append(next[0])
				ways.append(best_to)
				result.entrances.append({"at": to_world.call(entrance[0].x, entrance[0].y), "out": (u * entrance[1].x + v * entrance[1].y).normalized(), "reach": entrance[3]})
			# The ways cars drive on (kept clear of the planting).
			result["roads"] = []
			for a in links:
				for next in links[a]:
					if a < next[0]:
						result.roads.append([nodes[a], nodes[next[0]]])
			for entrance in chosen:
				result.roads.append([entrance[0], nodes[entrance[2]]])
			for row_index in range(rows.size()):
				var y: float = rows[row_index][0]
				var facing: float = rows[row_index][1]
				var aisle_y: float = rows[row_index][2]
				# A line along the row's back: between two rows back to back.
				var back_y: float = y if facing > 0.0 else y + STALL_DEPTH_M
				var on: Array = along_aisle.get(aisle_y, [])
				var run_start := INF # where the run of stalls began (none: INF)
				var x_end: float = low.x + EDGE_M
				for slot in slots_by_row[row_index]:
					var x: float = slot[0]
					var middle_x: float = x + STALL_WIDTH_M * 0.5
					x_end = x + STALL_WIDTH_M
					var fits: bool = slot[1] and crossings.all(func(lane_x: float) -> bool: return absf(middle_x - lane_x) > (DRIVE_M + STALL_WIDTH_M) * 0.5)
					# The way to it from each entrance: to a node on its aisle
					# either side, then the shortest way on.
					var paths: Dictionary = {}
					if fits:
						var front := Vector2(middle_x, aisle_y)
						var left := -1
						var right := -1
						for node in on:
							if nodes[node].x <= middle_x:
								left = node
							elif right < 0:
								right = node
						var sides: Array = []
						for node in [left, right]:
							if node >= 0 and paved.call(nodes[node], front):
								sides.append(node)
						for index in range(chosen.size()):
							var best_node := -1
							var best_cost := INF
							for node in sides:
								if ways[index].has(node) and ways[index][node][0] + nodes[node].distance_to(front) < best_cost:
									best_cost = ways[index][node][0] + nodes[node].distance_to(front)
									best_node = node
							if best_node < 0:
								continue
							var chain: Array = [front]
							var node: int = best_node
							while node >= 0:
								chain.push_front(nodes[node])
								node = ways[index][node][1]
							chain.push_front(chosen[index][0])
							paths[index] = chain
						fits = not paths.is_empty() # no stall nobody can drive to
					if fits:
						result.stalls.append([middle_x, y, facing, aisle_y, paths])
						result.lines.append([Vector2(x, y), Vector2(x, y + STALL_DEPTH_M)])
						if run_start == INF:
							run_start = x
					elif run_start < INF:
						result.lines.append([Vector2(x, y), Vector2(x, y + STALL_DEPTH_M)])
						result.lines.append([Vector2(run_start, back_y), Vector2(x, back_y)])
						run_start = INF
				if run_start < INF:
					result.lines.append([Vector2(x_end, y), Vector2(x_end, y + STALL_DEPTH_M)])
					result.lines.append([Vector2(run_start, back_y), Vector2(x_end, back_y)])
			return result
		# Lanes across the rows: the driveway, then whichever of these
		# reaches most stalls more, one at a time: at the lot's ends, and
		# along each building's sides.
		var options: Array = [low.x + EDGE_M + DRIVE_M * 0.5, high.x - EDGE_M - DRIVE_M * 0.5]
		for box in block_boxes:
			if box.end.x > low.x and box.position.x < high.x and box.end.y > low.y and box.position.y < high.y:
				options.append_array([box.position.x - DRIVE_M * 0.5 - 0.6, box.end.x + DRIVE_M * 0.5 + 0.6])
		options = options.filter(func(x: float) -> bool: return x >= low.x + EDGE_M + DRIVE_M * 0.5 - 0.01 and x <= high.x - EDGE_M - DRIVE_M * 0.5 + 0.01)
		var crossings: Array = [drive_x]
		var laid: Dictionary = evaluate.call(crossings)
		while true:
			var better: Dictionary = {}
			var better_x := 0.0
			for x in options:
				if crossings.any(func(lane_x: float) -> bool: return absf(lane_x - x) < DRIVE_M * 1.5):
					continue
				var tried: Dictionary = evaluate.call(crossings + [x])
				if tried.stalls.size() > (better.stalls.size() if not better.is_empty() else laid.stalls.size()):
					better = tried
					better_x = x
			if better.is_empty():
				break
			laid = better
			crossings.append(better_x)
		# To the world.
		plan["local"] = laid
		plan.entrances = laid.entrances
		for stall in laid.stalls:
			var paths: Dictionary = {}
			for index in stall[4]:
				paths[index] = stall[4][index].map(func(point: Vector2) -> Vector2: return to_world.call(point.x, point.y))
			plan.stalls.append([to_world.call(stall[0], stall[1] + STALL_DEPTH_M * 0.5), v * stall[2], to_world.call(stall[0], stall[3]), paths])
		for line in laid.lines:
			plan.lines.append([to_world.call(line[0].x, line[0].y), to_world.call(line[1].x, line[1].y)])

		return plan
	var best: Dictionary = {}
	for spans in plans:
		var plan: Dictionary = lay_out.call(spans)
		if best.is_empty() or plan.stalls.size() > best.stalls.size():
			best = plan
	lot.stalls.append_array(best.stalls)
	lot.lines.append_array(best.lines)
	lot.entrances.append_array(best.entrances)
	# What no car uses: grass, and trees where there is room.
	lot["greens"] = []
	lot["trees"] = []
	if best.has("local"):
		var used: Dictionary = {}
		var cell_of := func(point: Vector2) -> Vector2i: return Vector2i(floori((point.x - low.x) / GREEN_CELL_M), floori((point.y - low.y) / GREEN_CELL_M))
		var mark := func(from: Vector2, to: Vector2) -> void:
			var a: Vector2i = cell_of.call(from.min(to))
			var b: Vector2i = cell_of.call(from.max(to))
			for cx in range(a.x, b.x + 1):
				for cy in range(a.y, b.y + 1):
					used[Vector2i(cx, cy)] = true
		for stall in best.local.stalls:
			# The stall, and its aisle in front.
			var middle_x: float = stall[0]
			var ys: Array = [stall[1], stall[1] + STALL_DEPTH_M, stall[3] - AISLE_M * 0.5, stall[3] + AISLE_M * 0.5]
			mark.call(Vector2(middle_x - STALL_WIDTH_M * 0.5, ys.min()), Vector2(middle_x + STALL_WIDTH_M * 0.5, ys.max()))
		for road in best.local.roads:
			# Its width, on either side of its middle.
			var a: Vector2 = road[0]
			var b: Vector2 = road[1]
			var steps: int = maxi(1, ceili(a.distance_to(b) / GREEN_CELL_M))
			for step in range(steps + 1):
				var point: Vector2 = a.lerp(b, float(step) / steps)
				mark.call(point - Vector2.ONE * AISLE_M * 0.5, point + Vector2.ONE * AISLE_M * 0.5)
		var open: Dictionary = {}
		var size := Vector2i(ceili((high.x - low.x) / GREEN_CELL_M), ceili((high.y - low.y) / GREEN_CELL_M))
		for cx in range(size.x):
			for cy in range(size.y):
				var cell := Vector2i(cx, cy)
				if used.has(cell):
					continue
				var centre := low + (Vector2(cell) + Vector2(0.5, 0.5)) * GREEN_CELL_M
				if not Geometry2D.is_point_in_polygon(centre, shape):
					continue
				var in_building := false
				for index in range(blocks.size()):
					if block_boxes[index].has_point(centre) and Geometry2D.is_point_in_polygon(centre, blocks[index]):
						in_building = true
						break
				if not in_building:
					open[cell] = true
		# Planted only a cell in from the paving's edge, and in patches a
		# few metres across.
		var green: Dictionary = {}
		for cell in open:
			var inner := true
			for dx in range(-1, 2):
				for dy in range(-1, 2):
					inner = inner and open.has(cell + Vector2i(dx, dy))
			if inner:
				green[cell] = true
		for cy in range(size.y):
			var run := -1
			for cx in range(size.x + 1):
				if cx < size.x and green.has(Vector2i(cx, cy)):
					if run < 0:
						run = cx
				elif run >= 0:
					var a := low + Vector2(run, cy) * GREEN_CELL_M
					var b := low + Vector2(cx, cy + 1) * GREEN_CELL_M
					lot.greens.append(PackedVector2Array([to_world.call(a.x, a.y), to_world.call(b.x, a.y), to_world.call(b.x, b.y), to_world.call(a.x, b.y)]))
					run = -1
		var planted: Array = []
		for cell in green:
			var room := true
			for dx in range(-1, 2):
				for dy in range(-1, 2):
					room = room and green.has(cell + Vector2i(dx, dy))
			var centre := low + (Vector2(cell) + Vector2(0.5, 0.5)) * GREEN_CELL_M
			if room and planted.all(func(other: Vector2) -> bool: return other.distance_to(centre) > GREEN_TREE_SPACING_M):
				planted.append(centre)
				lot.trees.append(to_world.call(centre.x, centre.y))