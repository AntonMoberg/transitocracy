extends RefCounted
## Every street a bus can use in one city, local streets included: the region's
## arterials and collectors plus each neighborhood's built street layout, joined
## where their junctions meet. Stops snap to any point along a street and lines
## follow the shortest street path between consecutive stops.
##
## Graphs are cached on the region (meta "transit_streets") until roads change.

const Roads = preload("res://scripts/simulation/road_link_data.gd")
const Transitways = preload("res://scripts/simulation/transitways.gd")

const SNAP_KM = 0.3 # a click must land this close to a street
const CELL_KM = 0.25 # snapping grid
const MERGE_KM = 0.0015 # junctions closer than this are the same place
## Buses prefer through streets a little, so lines don't zig-zag through blocks
## unless a stop asks for it.
## Rights of way (Transitways) cost less: a line takes one where it is not
## much of a detour.
const CLASS_FACTOR = {Roads.LOCAL: 1.15, Roads.TRANSITWAY: 0.6}
## Graph kinds: every street and right of way, arterials and collectors only
## (to find main roads), or what one mode runs on: every street and the
## rights of way of that mode ("Bus", "Tram").
const ALL = "all"
const MAIN = "main"
## Turning back at a stop: how far past it the vehicle runs before reversing
## (a tram's stub track and crossover), and what the manoeuvre costs, in km of
## street, so a short way round a block still wins over it.
const REVERSE_STUB_KM = 0.02
const REVERSE_PENALTY_KM = 0.15


## The street graph of one city: {points, edges: [{a, b, path, length, cost}],
## adjacency: node -> [edge ids], cells: Vector2i -> [edge ids]}.
## kind MAIN leaves out local streets.
static func graph(region, city_id: int, kind: String = ALL) -> Dictionary:
	var key: int = _revision(region)
	var cache: Dictionary = region.get_meta("transit_streets") if region.has_meta("transit_streets") else {}
	if cache.get("key", -1) != key:
		cache = {"key": key, "cities": {}}
		region.set_meta("transit_streets", cache)
	var cache_key: String = "%d:%s" % [city_id, kind]
	if not cache.cities.has(cache_key):
		cache.cities[cache_key] = _build(region, city_id, kind == MAIN, "" if kind == ALL or kind == MAIN else kind)
	return cache.cities[cache_key]


static func _revision(region) -> int:
	var phases := 0
	var closed := 0
	for neighborhood in region.neighborhoods:
		if neighborhood.street_layout != null and neighborhood.development_plan != null:
			phases += neighborhood.development_plan.completed_phase
			closed += neighborhood.street_layout.closed_edges.size()
	return hash([region.road_geometry_revision, region.road_links.size(), region.neighborhoods.size(), phases, closed, Transitways.revision(region)])


static func _build(region, city_id: int, main_only: bool = false, mode: String = "") -> Dictionary:
	var result := {"points": PackedVector2Array(), "edges": [], "adjacency": [], "cells": {}, "lookup": {}, "legs": {}}
	for link in region.road_links:
		if link.road_class == Roads.HIGHWAY or link.points.size() < 2:
			continue
		var cities: Array = [region.road_nodes[link.from_node_id].city_id, region.road_nodes[link.to_node_id].city_id, link.border_city_ids.x, link.border_city_ids.y]
		if cities.has(city_id):
			_add_edge(result, link.points, link.road_class)
	for neighborhood_id in region.cities[city_id]["neighborhood_ids"]:
		var neighborhood = region.neighborhoods[neighborhood_id]
		var layout = neighborhood.street_layout
		if layout == null or neighborhood.development_plan == null:
			continue
		var built: int = neighborhood.development_plan.completed_phase
		for edge_id in range(layout.edges.size()):
			if layout.phases[edge_id] > built or layout.closed_edges.has(edge_id):
				continue
			if main_only and layout.classes[edge_id] == Roads.LOCAL:
				continue
			var path: PackedVector2Array
			if layout.edge_paths.has(edge_id):
				path = layout.edge_paths[edge_id]
			else:
				var edge: Vector2 = layout.edges[edge_id]
				path = PackedVector2Array([layout.nodes[int(edge.x)], layout.nodes[int(edge.y)]])
			_add_edge(result, path, layout.classes[edge_id])
	if not main_only:
		var streets: int = result.edges.size()
		for piece in Transitways.pieces(region, city_id):
			if mode.is_empty() or String(piece.mode) == mode:
				_add_edge(result, piece.path, Roads.TRANSITWAY)
				result.edges[-1]["way"] = int(piece.id)
		# A right of way's ends (and crossings) meet streets along them: the
		# street is cut there so the two join.
		for edge_id in range(streets, result.edges.size()):
			for node in [result.edges[edge_id].a, result.edges[edge_id].b]:
				_join_street(result, node, streets)
	result.erase("lookup")
	return result


## Cut the street that passes through `node` between its ends, so the node
## joins it.
static func _join_street(result: Dictionary, node: int, streets: int) -> void:
	var point: Vector2 = result.points[node]
	for edge_id in result.cells.get(_cell(point), []):
		var edge: Dictionary = result.edges[edge_id]
		if String(edge["class"]) == Roads.TRANSITWAY:
			continue
		if edge.a == node or edge.b == node:
			continue
		var path: PackedVector2Array = edge.path
		var along := 0.0
		for index in range(1, path.size()):
			var closest: Vector2 = Geometry2D.get_closest_point_to_segment(point, path[index - 1], path[index])
			if closest.distance_to(point) < Transitways.JOIN_KM:
				var at: float = along + path[index - 1].distance_to(closest)
				if at < MERGE_KM or at > edge.length - MERGE_KM:
					break
				var first := PackedVector2Array(path.slice(0, index))
				first.append(point)
				var second := PackedVector2Array([point])
				second.append_array(path.slice(index))
				var factor: float = float(edge.cost) / maxf(float(edge.length), 0.000001)
				# The first half keeps the edge's id; the second is a new edge.
				var far: int = edge.b
				result.adjacency[far].erase(edge_id)
				edge.path = first
				edge.b = node
				edge.length = at
				edge.cost = at * factor
				result.adjacency[node].append(edge_id)
				var second_id: int = result.edges.size()
				result.edges.append({"a": node, "b": far, "path": second, "length": _length(second), "cost": _length(second) * factor, "class": edge["class"]})
				result.adjacency[node].append(second_id)
				result.adjacency[far].append(second_id)
				for at_index in range(1, second.size()):
					var a: Vector2 = second[at_index - 1]
					var b: Vector2 = second[at_index]
					var steps: int = maxi(1, ceili(a.distance_to(b) / (CELL_KM * 0.5)))
					for step in range(steps + 1):
						var cell: Vector2i = _cell(a.lerp(b, float(step) / float(steps)))
						if not result.cells.has(cell):
							result.cells[cell] = []
						if not result.cells[cell].has(second_id):
							result.cells[cell].append(second_id)
				return
			along += path[index - 1].distance_to(path[index])


static func _length(path: PackedVector2Array) -> float:
	var total := 0.0
	for index in range(1, path.size()):
		total += path[index - 1].distance_to(path[index])
	return total


static func _add_edge(result: Dictionary, path: PackedVector2Array, road_class: String) -> void:
	var length := 0.0
	for index in range(1, path.size()):
		length += path[index - 1].distance_to(path[index])
	if length < 0.001:
		return
	var a: int = _node(result, path[0])
	var b: int = _node(result, path[path.size() - 1])
	if a == b:
		return
	var edge_id: int = result.edges.size()
	result.edges.append({"a": a, "b": b, "path": path, "length": length, "cost": length * float(CLASS_FACTOR.get(road_class, 1.0)), "class": road_class})
	result.adjacency[a].append(edge_id)
	result.adjacency[b].append(edge_id)
	var cells: Dictionary = {}
	for index in range(1, path.size()):
		var first: Vector2 = path[index - 1]
		var last: Vector2 = path[index]
		var steps: int = maxi(1, ceili(first.distance_to(last) / (CELL_KM * 0.5)))
		for step in range(steps + 1):
			cells[_cell(first.lerp(last, float(step) / float(steps)))] = true
	for cell in cells:
		if not result.cells.has(cell):
			result.cells[cell] = []
		result.cells[cell].append(edge_id)


static func _node(result: Dictionary, point: Vector2) -> int:
	var key := Vector2i(roundi(point.x / MERGE_KM), roundi(point.y / MERGE_KM))
	for dx in [-1, 0, 1]:
		for dy in [-1, 0, 1]:
			var found = result.lookup.get(key + Vector2i(dx, dy), -1)
			if found >= 0:
				return found
	var node_id: int = result.points.size()
	result.points.append(point)
	result.adjacency.append([])
	result.lookup[key] = node_id
	return node_id


static func _cell(point: Vector2) -> Vector2i:
	return Vector2i(floori(point.x / CELL_KM), floori(point.y / CELL_KM))


## The city whose area holds the point, or the nearest city center.
static func city_at(region, point: Vector2) -> int:
	var nearest := -1
	var nearest_distance: float = INF
	for city in region.cities:
		var area = region.jurisdictions[region.city_jurisdiction_ids[city["id"]]]
		if area.bounds_km.grow(0.1).has_point(point) and area.contains_point(point):
			return city["id"]
		var distance: float = point.distance_to(city["center_km"])
		if distance < nearest_distance:
			nearest_distance = distance
			nearest = city["id"]
	return nearest


## The nearest point on a street of the city: {edge, offset (km along the edge),
## point}, or {} when no street is within SNAP_KM.
static func snap(street_graph: Dictionary, point: Vector2, reach: float = SNAP_KM) -> Dictionary:
	var center: Vector2i = _cell(point)
	var span: int = ceili(reach / CELL_KM)
	var best := {}
	var best_distance: float = reach
	var seen: Dictionary = {}
	for dx in range(-span, span + 1):
		for dy in range(-span, span + 1):
			for edge_id in street_graph.cells.get(center + Vector2i(dx, dy), []):
				if seen.has(edge_id):
					continue
				seen[edge_id] = true
				var path: PackedVector2Array = street_graph.edges[edge_id].path
				var along := 0.0
				for index in range(1, path.size()):
					var closest: Vector2 = Geometry2D.get_closest_point_to_segment(point, path[index - 1], path[index])
					var distance: float = closest.distance_to(point)
					if distance < best_distance:
						best_distance = distance
						best = {"edge": edge_id, "offset": along + path[index - 1].distance_to(closest), "point": closest}
					along += path[index - 1].distance_to(path[index])
	return best


## Street path between two snapped stops: {points, length, cost} or {} if
## unconnected. A stop's "dir" (+1 along its edge, -1 against it, 0 either) is
## the way vehicles must travel past it: they leave and arrive in that
## direction. With can_reverse a vehicle may instead turn back at the stop it
## leaves: it runs on REVERSE_STUB_KM past the stop and reverses (a tram over a
## crossover onto the other track), rather than going round a block.
static func route(street_graph: Dictionary, from_stop: Dictionary, to_stop: Dictionary, can_reverse: bool = false) -> Dictionary:
	var leg_key: String = "%d:%.4f:%d>%d:%.4f:%d:%s" % [from_stop.edge, from_stop.offset, int(from_stop.get("dir", 0)), to_stop.edge, to_stop.offset, int(to_stop.get("dir", 0)), can_reverse]
	if street_graph.legs.has(leg_key):
		return street_graph.legs[leg_key]
	var result: Dictionary = _route(street_graph, from_stop, to_stop)
	if can_reverse:
		# Turning back after the stop it leaves, just past the stop it is
		# heading for, or both.
		for turns in [[true, false], [false, true], [true, true]]:
			if (turns[0] and int(from_stop.get("dir", 0)) == 0) or (turns[1] and int(to_stop.get("dir", 0)) == 0):
				continue
			var turned: Dictionary = _reverse_at(street_graph, from_stop, to_stop, turns[0], turns[1])
			if not turned.is_empty() and (result.is_empty() or float(turned.cost) < float(result.cost)):
				result = turned
	if street_graph.legs.size() > 256:
		street_graph.legs.clear()
	street_graph.legs[leg_key] = result
	return result


## A leg with a turn back: at `at_start` the vehicle leaves `from_stop` the
## wrong way, runs on up to REVERSE_STUB_KM and reverses through the stop; at
## `at_end` it passes `to_stop`'s place the wrong way, runs on and reverses
## back into it.
static func _reverse_at(street_graph: Dictionary, from_stop: Dictionary, to_stop: Dictionary, at_start: bool = true, at_end: bool = false) -> Dictionary:
	var start: Dictionary = from_stop.duplicate()
	var finish: Dictionary = to_stop.duplicate()
	var before := PackedVector2Array()
	var after := PackedVector2Array()
	var extra_length := 0.0
	var extra_cost := 0.0
	# Each turn back: its tip and the side of the single track running up to
	# it (+1 right of the way the vehicle comes in, -1 left): the stop's side,
	# where its platform is (TransitNetwork.lane_layout).
	var turnbacks: Array = []
	if at_start:
		# Served on its own side, then on past the stop and back.
		var stub: Array = _stub(street_graph, from_stop, int(from_stop.dir))
		before = stub[0]
		extra_length += stub[1]
		extra_cost += stub[2] + REVERSE_PENALTY_KM
		start.dir = -int(from_stop.dir)
		turnbacks.append({"tip": stub[3], "single": 1})
	if at_end:
		# Run on past the stop the way it was approached, then back into it.
		var stub: Array = _stub(street_graph, to_stop, -int(to_stop.dir))
		after = stub[0]
		after.reverse()
		extra_length += stub[1]
		extra_cost += stub[2] + REVERSE_PENALTY_KM
		finish.dir = -int(to_stop.dir)
		turnbacks.append({"tip": stub[3], "single": -1})
	var rest: Dictionary
	if finish.edge == start.edge and absf(finish.offset - start.offset) < 0.0005 and int(finish.get("dir", 0)) == int(start.get("dir", 0)):
		# Turned round, the stop is right there (across the street): one
		# platform each side, so the vehicle reverses past both (0: no
		# single track up to the tip).
		rest = {"points": PackedVector2Array([start.point]), "length": 0.0, "cost": 0.0}
		for turnback in turnbacks:
			turnback.single = 0
	else:
		rest = _route(street_graph, start, finish)
	if rest.is_empty():
		return {}
	var points := PackedVector2Array()
	_append(points, before)
	_append(points, rest.points)
	_append(points, after)
	return {"points": points, "length": float(rest.length) + extra_length, "cost": float(rest.cost) + extra_cost, "turnbacks": turnbacks}


## From a stop on along its street (`direction` +1 along the edge, -1
## against) up to REVERSE_STUB_KM and back to it: [points, length, cost, tip].
static func _stub(street_graph: Dictionary, stop: Dictionary, direction: int) -> Array:
	var edge: Dictionary = street_graph.edges[stop.edge]
	var stub_end: float = clampf(stop.offset + float(direction) * REVERSE_STUB_KM, 0.0, edge.length)
	var stub: float = absf(stub_end - stop.offset)
	var points: PackedVector2Array = _slice(edge.path, stop.offset, stub_end)
	_append(points, _slice(edge.path, stub_end, stop.offset))
	return [points, 2.0 * stub, 2.0 * stub * edge.cost / edge.length, _point_at(edge.path, stub_end)]


static func _route(street_graph: Dictionary, from_stop: Dictionary, to_stop: Dictionary) -> Dictionary:
	var first: Dictionary = street_graph.edges[from_stop.edge]
	var last: Dictionary = street_graph.edges[to_stop.edge]
	var best_cost: float = INF
	var best: Dictionary = {}
	var leave: int = int(from_stop.get("dir", 0))
	var arrive: int = int(to_stop.get("dir", 0))
	var forward: bool = to_stop.offset >= from_stop.offset
	# Straight along one street, if the stops' directions allow it.
	var direct: bool = (leave == 0 or (leave > 0) == forward) and (arrive == 0 or (arrive > 0) == forward)
	if from_stop.edge == to_stop.edge and direct:
		best_cost = absf(to_stop.offset - from_stop.offset) * first.cost / first.length
		best = {"points": _slice(first.path, from_stop.offset, to_stop.offset), "length": absf(to_stop.offset - from_stop.offset), "cost": best_cost}
	# Dijkstra from both ends of the first street, to both ends of the last.
	var count: int = street_graph.points.size()
	var distance := PackedFloat32Array()
	distance.resize(count)
	distance.fill(INF)
	var previous_edge := PackedInt32Array()
	previous_edge.resize(count)
	previous_edge.fill(-1)
	var heap: Array = []
	var start_costs: Dictionary = {}
	if leave <= 0:
		start_costs[first.a] = from_stop.offset * first.cost / first.length
	if leave >= 0:
		start_costs[first.b] = (first.length - from_stop.offset) * first.cost / first.length
	for node_id in start_costs:
		if start_costs[node_id] < distance[node_id]:
			distance[node_id] = start_costs[node_id]
			_push(heap, Vector2(start_costs[node_id], node_id))
	# Arriving along the edge (dir +1) means coming in from its a end.
	var targets: Dictionary = {}
	if arrive >= 0:
		targets[last.a] = to_stop.offset * last.cost / last.length
	if arrive <= 0:
		targets[last.b] = (last.length - to_stop.offset) * last.cost / last.length
	var settled_targets := 0
	while not heap.is_empty():
		var entry: Vector2 = _pop(heap)
		var node_id: int = int(entry.y)
		if entry.x > distance[node_id]:
			continue
		if entry.x >= best_cost:
			break
		if targets.has(node_id):
			settled_targets += 1
			if settled_targets >= targets.size():
				break
		for edge_id in street_graph.adjacency[node_id]:
			var edge: Dictionary = street_graph.edges[edge_id]
			var other: int = edge.b if edge.a == node_id else edge.a
			var cost: float = entry.x + edge.cost
			if cost < distance[other]:
				distance[other] = cost
				previous_edge[other] = edge_id
				_push(heap, Vector2(cost, other))
	for target in targets:
		var total: float = distance[target] + targets[target]
		if total >= best_cost:
			continue
		# Walk back from the target to whichever end of the first street began it.
		var chain: Array = []
		var cursor: int = target
		while previous_edge[cursor] >= 0:
			var edge: Dictionary = street_graph.edges[previous_edge[cursor]]
			chain.append(previous_edge[cursor])
			cursor = edge.a if edge.b == cursor else edge.b
		chain.reverse()
		# No turning back at a junction or a street's end (driving up a street
		# and back down it): a vehicle turns back just past a stop instead
		# (_reverse_at), and a tram never reverses in an intersection.
		if (chain.is_empty() and from_stop.edge == to_stop.edge and cursor == target) or (not chain.is_empty() and (chain[0] == from_stop.edge or chain[chain.size() - 1] == to_stop.edge)):
			continue
		var points := PackedVector2Array()
		var length := 0.0
		var start_offset: float = 0.0 if cursor == first.a else first.length
		_append(points, _slice(first.path, from_stop.offset, start_offset))
		length += absf(from_stop.offset - start_offset)
		var at: int = cursor
		for edge_id in chain:
			var edge: Dictionary = street_graph.edges[edge_id]
			_append(points, edge.path if edge.a == at else _reversed(edge.path))
			length += edge.length
			at = edge.b if edge.a == at else edge.a
		var end_offset: float = 0.0 if target == last.a else last.length
		_append(points, _slice(last.path, end_offset, to_stop.offset))
		length += absf(to_stop.offset - end_offset)
		best_cost = total
		best = {"points": points, "length": length, "cost": total}
	return best


## The part of a polyline between two distances along it, in that direction.
static func _slice(path: PackedVector2Array, from_km: float, to_km: float) -> PackedVector2Array:
	var reverse: bool = to_km < from_km
	var low: float = minf(from_km, to_km)
	var high: float = maxf(from_km, to_km)
	var result := PackedVector2Array([_point_at(path, low)])
	var along := 0.0
	for index in range(1, path.size()):
		along += path[index - 1].distance_to(path[index])
		if along > low and along < high:
			result.append(path[index])
	result.append(_point_at(path, high))
	return _reversed(result) if reverse else result


static func _point_at(path: PackedVector2Array, km: float) -> Vector2:
	var along := 0.0
	for index in range(1, path.size()):
		var step: float = path[index - 1].distance_to(path[index])
		if along + step >= km and step > 0.0:
			return path[index - 1].lerp(path[index], clampf((km - along) / step, 0.0, 1.0))
		along += step
	return path[path.size() - 1]


static func _reversed(path: PackedVector2Array) -> PackedVector2Array:
	var copy: PackedVector2Array = path.duplicate()
	copy.reverse()
	return copy


static func _append(points: PackedVector2Array, more: PackedVector2Array) -> void:
	for point in more:
		if points.is_empty() or points[points.size() - 1].distance_to(point) > 0.0005:
			points.append(point)


static func _push(heap: Array, entry: Vector2) -> void:
	heap.append(entry)
	var index: int = heap.size() - 1
	while index > 0:
		var parent: int = (index - 1) >> 1
		if heap[parent].x <= entry.x:
			break
		heap[index] = heap[parent]
		index = parent
	heap[index] = entry


static func _pop(heap: Array) -> Vector2:
	var top: Vector2 = heap[0]
	var last: Vector2 = heap.pop_back()
	if heap.is_empty():
		return top
	var index := 0
	var count: int = heap.size()
	while true:
		var child: int = index * 2 + 1
		if child >= count:
			break
		if child + 1 < count and heap[child + 1].x < heap[child].x:
			child += 1
		if heap[child].x >= last.x:
			break
		heap[index] = heap[child]
		index = child
	heap[index] = last
	return top
