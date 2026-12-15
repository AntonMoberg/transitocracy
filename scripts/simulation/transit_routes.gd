extends RefCounted
## Where bus and tram lines run in the lanes cars drive in (TrafficLanes), for
## their timetable (TransitTimes) and for the vehicles on the street
## (TransitFleet), so both stop at the same signs and lights.
##
## A line is driven as runs: an open line goes out and comes back; a loop goes
## round, in one run or in several between the places it turns back. Distances
## are metres, points metres around the lanes' origin.

const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const Lanes = preload("res://scripts/simulation/traffic_lanes.gd")

const NODE_REACH_M := 2.5
const WAY_REACH_M := 9.0


## The runs of a line: {points, start (station on its path), length, stops:
## [[station, stop index]], closed (ends where it starts, and goes on), back (an
## open line's way home)}.
static func runs(line: Dictionary, origin_km: Vector2) -> Array:
	var path := PackedVector2Array()
	for point in line.path_points:
		path.append((point - origin_km) * 1000.0)
	if path.size() < 2:
		return []
	var stations: Array = Array(line.stop_offsets_km).map(func(km: float) -> float: return km * 1000.0)
	var loop: bool = bool(line.get("loop", false))
	if not loop:
		var back: PackedVector2Array = path.duplicate()
		back.reverse()
		var total: float = length(path)
		return _runs(path, stations, false, false) + _runs(back, stations.map(func(at: float) -> float: return maxf(0.0, total - at)), false, true)
	if path[0].distance_to(path[-1]) > 0.3:
		path.append(path[0])
	return _runs(path, stations, true, false)


static func _runs(path: PackedVector2Array, stations: Array, loop: bool, back: bool) -> Array:
	var total: float = length(path)
	var pieces: Array = split(path, loop)
	var result: Array = []
	var served: Dictionary = {}
	for piece in pieces:
		var stops: Array = []
		for index in range(stations.size()):
			var at: float = fposmod(stations[index] - piece.start, total) if loop else minf(stations[index], total) - piece.start
			if at > -0.5 and at <= piece.length + 0.5 and not served.has(index):
				served[index] = true
				stops.append([clampf(at, 0.0, piece.length), index])
		stops.sort()
		result.append({"points": piece.points, "start": piece.start, "length": piece.length, "stops": stops, "closed": loop and not piece.turned, "back": back})
	return result


## A path cut where it turns back: [{points, start (station), length, turned
## (a loop: there is such a place)}].
static func split(path: PackedVector2Array, loop: bool) -> Array:
	var tips: Array = Array(TransitNetwork.reversals(path))
	var along := PackedFloat32Array([0.0])
	for index in range(1, path.size()):
		along.append(along[index - 1] + path[index - 1].distance_to(path[index]))
	var result: Array = []
	if not loop:
		tips.push_front(0)
		tips.append(path.size() - 1)
		for index in range(1, tips.size()):
			var points: PackedVector2Array = path.slice(tips[index - 1], tips[index] + 1)
			result.append({"points": points, "start": along[tips[index - 1]], "length": length(points), "turned": tips.size() > 2})
		return result
	var seam: bool = absf((path[-1] - path[-2]).angle_to(path[1] - path[0])) > TransitNetwork.REVERSAL_RAD
	if seam:
		tips.push_front(0)
	if tips.is_empty():
		return [{"points": path, "start": 0.0, "length": along[-1], "turned": false}]
	for index in range(tips.size()):
		var first: int = tips[index]
		var last: int = tips[(index + 1) % tips.size()]
		var points: PackedVector2Array
		if last > first:
			points = path.slice(first, last + 1)
		else:
			points = path.slice(first)
			points.append_array(path.slice(1, last + 1))
		result.append({"points": points, "start": along[first], "length": length(points), "turned": true})
	return result


## The ways a run drives along, in order: [{way, from, to}] with stations of the
## run; empty if it leaves the streets. A closed run's last way carries on
## over the start (`to` beyond the run's length).
static func follow(lanes, run: Dictionary) -> Array:
	var points: PackedVector2Array = run.points
	var index: Dictionary = lanes.lookup()
	var cuts: Array = [0.0, run.length]
	var station := 0.0
	for at in range(1, points.size()):
		var a: Vector2 = points[at - 1]
		var b: Vector2 = points[at]
		var step: float = a.distance_to(b)
		var seen: Dictionary = {}
		for cell in Lanes.cells_along(a, b, NODE_REACH_M):
			for node in index.nodes.get(cell, []):
				if seen.has(node):
					continue
				seen[node] = true
				var near: Vector2 = Geometry2D.get_closest_point_to_segment(lanes.node_points[node], a, b)
				if near.distance_to(lanes.node_points[node]) < NODE_REACH_M:
					cuts.append(station + a.distance_to(near))
		station += step
	cuts.sort()
	var steps: Array = []
	for at in range(1, cuts.size()):
		var from: float = cuts[at - 1]
		var to: float = cuts[at]
		if to - from < 1.0:
			continue
		var place: Dictionary = sample(points, (from + to) * 0.5)
		var way: int = _way_at(lanes, index, place.point, place.direction)
		if way < 0:
			if to - from < 8.0:
				continue
			return []
		if not steps.is_empty() and steps[-1].way == way:
			steps[-1].to = to
			continue
		if not steps.is_empty() and lanes.way_to[steps[-1].way] != lanes.way_from[way]:
			return []
		steps.append({"way": way, "from": (from if run.closed else 0.0) if steps.is_empty() else steps[-1].to, "to": to})
	if not run.closed and not steps.is_empty():
		steps[-1].to = run.length
	if run.closed and steps.size() > 1:
		if steps[0].way == steps[-1].way:
			steps[-1].to = run.length + steps[0].to
			steps.pop_front()
		elif lanes.way_to[steps[-1].way] != lanes.way_from[steps[0].way]:
			return []
	return steps


static func _way_at(lanes, index: Dictionary, point: Vector2, direction: Vector2) -> int:
	var best := -1
	var best_distance := WAY_REACH_M
	for entry in index.ways.get(Vector2i((point / Lanes.CELL_M).floor()), []):
		if (entry[2] - entry[1]).normalized().dot(direction) < 0.8:
			continue
		var distance: float = Geometry2D.get_closest_point_to_segment(point, entry[1], entry[2]).distance_to(point)
		if distance < best_distance:
			best = entry[0]
			best_distance = distance
	return best


static func length(points: PackedVector2Array) -> float:
	var result := 0.0
	for index in range(1, points.size()):
		result += points[index - 1].distance_to(points[index])
	return result


## The place at a station: {point, direction}.
static func sample(points: PackedVector2Array, station: float) -> Dictionary:
	var along := 0.0
	for index in range(1, points.size()):
		var step: float = points[index - 1].distance_to(points[index])
		if step > 0.0001 and (along + step >= station or index == points.size() - 1):
			var direction: Vector2 = (points[index] - points[index - 1]) / step
			return {"point": points[index - 1] + direction * (station - along), "direction": direction}
		along += step
	return {"point": points[-1], "direction": (points[-1] - points[-2]).normalized()}


## The station of the place on a line nearest to a point, between two stations.
static func project(points: PackedVector2Array, point: Vector2, from: float = -INF, to: float = INF) -> float:
	var along := 0.0
	var best := INF
	var result: float = maxf(0.0, from)
	for index in range(1, points.size()):
		var a: Vector2 = points[index - 1]
		var step: float = a.distance_to(points[index])
		if step > 0.0001 and along + step >= from and along <= to:
			var at: float = clampf((point - a).dot(points[index] - a) / step, maxf(0.0, from - along), minf(step, to - along))
			var distance: float = (a + (points[index] - a) / step * at).distance_to(point)
			if distance < best:
				best = distance
				result = along + at
		along += step
	return result
