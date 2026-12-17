extends SceneTree
## Tram and metro lines: trams lay track on main streets and share it, metro legs
## run straight in tunnel or on viaduct (priced differently), metro can cross into a
## neighboring city, and congestion slows buses most, trams a little, metro not at all.

const TestWorld = preload("res://tests/test_world.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const TransitStreets = preload("res://scripts/simulation/transit_streets.gd")
const TransitTool = preload("res://scripts/game/transit_tool.gd")
const LineSmoke = preload("res://tests/transit_line_smoke.gd")
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var built: Dictionary = TestWorld.build(1729)
	var region = built.region
	var clock = built.clock
	var flow = built.flow
	var city_id: int = LineSmoke.busiest_city(region)
	var points: Array = LineSmoke.stop_points_across(region, city_id, 6, TransitNetwork.TRAM)

	# Tram: main streets only, and a second line reuses the first one's track.
	var tram: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.TRAM, points)
	_check(tram.ok, "a tram line can be planned across the city (%s)" % tram.get("reason", ""))
	if not tram.ok:
		quit(1)
		return
	_check(absf(float(tram.line.track_km) - float(tram.line.length_km)) < 0.05 * float(tram.line.length_km), "a first tram lays track along its whole length (%.2f of %.2f km)" % [tram.line.track_km, tram.line.length_km])
	# Trams run on local streets too, as collectors do: a stop there is a
	# bulb, and a line along local streets lays its track there.
	var all_graph: Dictionary = TransitStreets.graph(region, city_id)
	var local_a := Vector2.INF
	var local_b := Vector2.INF
	for edge in all_graph.edges:
		if edge["class"] == "Local" and float(edge.length) > 0.12:
			var local_path: PackedVector2Array = edge.path
			local_a = local_path[0].lerp(local_path[-1], 0.3)
			local_b = local_path[0].lerp(local_path[-1], 0.75)
			break
	_check(local_a != Vector2.INF, "the town has a local street long enough for two stops")
	if local_a != Vector2.INF:
		var local_stop: Dictionary = TransitNetwork.snap_stop(region, local_a, city_id, TransitNetwork.TRAM)
		_check(not local_stop.is_empty() and String(local_stop.road_class) == "Local", "a tram stop snaps to a local street")
		# Placed as the line tool places them.
		var placed: Array = []
		for at in [local_a, local_b]:
			placed.append(TransitNetwork.add_stop(region, TransitNetwork.TRAM, TransitNetwork.snap_stop(region, at, city_id, TransitNetwork.TRAM)))
		var local_tram: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.TRAM, placed.map(func(stop: Dictionary) -> Vector2: return stop.point), false, 6.0, [], placed.map(func(stop: Dictionary) -> int: return int(stop.id)))
		for stop in placed:
			TransitNetwork.remove_stop(region, int(stop.id))
		_check(local_tram.ok and float(local_tram.line.track_km) > 0.0, "a tram line runs along a local street, laying track (%s)" % local_tram.get("reason", ""))
		_check(TransitTool.StopSites.kind_for("Tram", "Local", 1) == TransitTool.StopSites.BULB, "its stops there are bulbs taking the parking")
	var first_tram: Dictionary = TransitNetwork.add_line(region, tram.line, 0)
	var again: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.TRAM, points)
	_check(again.ok and float(again.line.track_km) < 0.1 * float(again.line.length_km), "a second tram on the same streets reuses the track (%.2f km new)" % float(again.line.get("track_km", -1.0)))
	_check(TransitNetwork.build_cost(again.line) < TransitNetwork.build_cost(first_tram), "shared track makes the second tram cheaper")
	TransitNetwork.remove_line(region, int(first_tram.id))

	# Metro: straight legs, tunnel dearer than viaduct.
	var legs: int = points.size() - 1
	var tunnel_kinds: Array = []
	var viaduct_kinds: Array = []
	for _leg in range(legs):
		tunnel_kinds.append(TransitNetwork.TUNNEL)
		viaduct_kinds.append(TransitNetwork.ELEVATED)
	var tunnel: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.METRO, points, false, 6.0, tunnel_kinds)
	var viaduct: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.METRO, points, false, 6.0, viaduct_kinds)
	_check(tunnel.ok and viaduct.ok, "metro lines can be planned (%s)" % tunnel.get("reason", ""))
	if tunnel.ok and viaduct.ok:
		var straight := 0.0
		for index in range(1, tunnel.line.stop_points.size()):
			straight += tunnel.line.stop_points[index - 1].distance_to(tunnel.line.stop_points[index])
		_check(absf(straight - float(tunnel.line.length_km)) < 0.001, "metro runs straight between stations")
		_check(tunnel.line.path_points.size() == tunnel.line.stop_points.size(), "metro path is just its stations")
		_check(TransitNetwork.build_cost(viaduct.line) < TransitNetwork.build_cost(tunnel.line) * 0.6, "a viaduct is much cheaper than a tunnel")
		# Three stations well apart (closer points merge into one), so each
		# leg gets its own construction.
		var first_station: Vector2 = tunnel.line.stop_points[0]
		var last_station: Vector2 = tunnel.line.stop_points[-1]
		var stations: Array = [first_station, first_station.lerp(last_station, 0.5), last_station]
		var mixed_kinds: Array = []
		for leg in range(stations.size() - 1):
			mixed_kinds.append(TransitNetwork.ELEVATED if leg == 0 else TransitNetwork.TUNNEL)
		var mixed: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.METRO, stations, false, 6.0, mixed_kinds)
		var split: Dictionary = TransitNetwork.metro_cost(mixed.line)
		_check(split.elevated_km > 0.0 and split.tunnel_km > 0.0, "construction is chosen per leg (%d stops, %s)" % [mixed.line.stop_points.size(), split])
		# The bus stops at the metro's stations (the metro merges close ones).
		var bus: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.BUS, Array(tunnel.line.stop_points), false, 6.0)
		var bus_preview: Dictionary = TransitTool.predict(region, flow, bus.line)
		var metro_preview: Dictionary = TransitTool.predict(region, flow, tunnel.line)
		print("Same stops every 6 min: bus %.0f riders, metro %.0f riders" % [bus_preview.riders, metro_preview.riders])
		_check(metro_preview.riders > bus_preview.riders, "a metro on the same stops draws more riders than a bus")

	# Metro may cross into a neighboring city; buses may not.
	var neighbor: int = _nearest_city(region, city_id)
	var here: Dictionary = TransitNetwork.snap_stop(region, region.cities[city_id]["center_km"], -1, TransitNetwork.METRO)
	var there: Dictionary = TransitNetwork.snap_stop(region, region.cities[neighbor]["center_km"], city_id, TransitNetwork.METRO)
	_check(not here.is_empty() and not there.is_empty() and int(there.city_id) == neighbor, "metro stations snap in either city")
	if not here.is_empty() and not there.is_empty():
		var crossing: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.METRO, [here.point, there.point])
		_check(crossing.ok and crossing.line.city_ids.size() == 2, "a metro line can join two cities (%s)" % crossing.get("reason", ""))
		_check(not TransitNetwork.plan_line(region, TransitNetwork.BUS, [here.point, there.point]).ok, "a bus line stays in one city")

	# Stops have a side; a loop passes each stop in the direction of traffic on its side.
	var street_graph: Dictionary = TransitStreets.graph(region, city_id)
	var long_edge: Dictionary = {}
	for edge in street_graph.edges:
		if edge.path.size() == 2 and edge.length > float(long_edge.get("length", 0.15)):
			long_edge = edge
	_check(not long_edge.is_empty(), "the city has a long straight street")
	if not long_edge.is_empty():
		var a: Vector2 = long_edge.path[0]
		var b: Vector2 = long_edge.path[1]
		var along: Vector2 = (b - a).normalized()
		var right := Vector2(-along.y, along.x)
		# Outbound stops on the right going a->b, return stops on the other side.
		var clicks: Array = [a.lerp(b, 0.2) + right * 0.01, a.lerp(b, 0.8) + right * 0.01, a.lerp(b, 0.7) - right * 0.01, a.lerp(b, 0.3) - right * 0.01]
		var ids: Array = []
		var stop_points: Array = []
		for click in clicks:
			var snapped: Dictionary = TransitNetwork.snap_stop(region, click, city_id, TransitNetwork.BUS)
			var stored: Dictionary = TransitNetwork.add_stop(region, TransitNetwork.BUS, snapped)
			ids.append(int(stored.id))
			stop_points.append(stored.point)
		_check(TransitNetwork.find_stop(region, ids[0]).side != TransitNetwork.find_stop(region, ids[2]).side or TransitNetwork.travel_vector(TransitNetwork.find_stop(region, ids[0])).dot(TransitNetwork.travel_vector(TransitNetwork.find_stop(region, ids[2]))) < 0.0, "stops on opposite sides serve opposite directions")
		var loop_plan: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.BUS, stop_points, true, 10.0, [], ids)
		_check(loop_plan.ok, "a loop over stops on both sides can be planned (%s)" % loop_plan.get("reason", ""))
		if loop_plan.ok:
			var path: PackedVector2Array = loop_plan.line.path_points
			var straight_km: float = 2.0 * a.distance_to(b) * 0.6
			print("Loop over both sides: %.2f km (stops span %.2f km each way)" % [loop_plan.line.length_km, a.distance_to(b) * 0.6])
			_check(loop_plan.line.length_km >= straight_km * 0.95 and loop_plan.line.length_km < straight_km + 4.0, "the loop goes out on one side and back on the other")
			for index in range(ids.size()):
				var stop: Dictionary = TransitNetwork.find_stop(region, ids[index])
				var heading_ok := false
				for j in range(path.size() - 1):
					if path[j].distance_to(stop.point) < 0.0005 and path[j + 1].distance_to(path[j]) > 0.0001:
						heading_ok = (path[j + 1] - path[j]).dot(TransitNetwork.travel_vector(stop)) > 0.0
						break
				_check(heading_ok, "the loop leaves stop %d in its direction of travel" % (index + 1))
		# A stop straight across the street from another: allowed, told apart
		# by side, and a loop out to it turns back there (a short reversal)
		# instead of going round a block.
		var across: Dictionary = TransitNetwork.snap_stop(region, a.lerp(b, 0.8) - right * 0.01, city_id, TransitNetwork.BUS)
		var same_side: int = TransitNetwork.stop_near(region, across.point, TransitNetwork.MODES[TransitNetwork.BUS].min_gap_km * 0.5, TransitNetwork.BUS, 0.0, TransitNetwork.travel_vector(across))
		_check(same_side < 0 or same_side == ids[2], "the far side of a street is free for its own stop")
		var terminus: Dictionary = TransitNetwork.add_stop(region, TransitNetwork.BUS, across)
		var near_side: Dictionary = TransitNetwork.find_stop(region, ids[1])
		_check(TransitNetwork.stop_near(region, TransitNetwork.stop_marker(terminus), 0.006, TransitNetwork.BUS) == int(terminus.id) and TransitNetwork.stop_near(region, TransitNetwork.stop_marker(near_side), 0.006, TransitNetwork.BUS) == ids[1], "the two stops across a street are picked at their own kerbs")
		var out_and_back: Array = [ids[0], ids[1], int(terminus.id), ids[3]]
		var out_points: Array = []
		for stop_id in out_and_back:
			out_points.append(TransitNetwork.find_stop(region, stop_id).point)
		var turn_plan: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.BUS, out_points, true, 10.0, [], out_and_back)
		_check(turn_plan.ok, "a loop can turn back at the stop across the street (%s)" % turn_plan.get("reason", ""))
		if turn_plan.ok:
			var span: float = a.distance_to(b) * 0.6
			print("Out and back with turns at both ends: %.3f km (span %.3f km)" % [turn_plan.line.length_km, span])
			_check(turn_plan.line.length_km < 2.0 * span + 4.0 * TransitStreets.REVERSE_STUB_KM + 0.01, "it reverses at the ends rather than going round blocks")
			_check(TransitNetwork.reversals(turn_plan.line.path_points).size() >= 1, "the path turns back on itself at the terminus")
			var laid: float = TransitNetwork.new_track_km(region, turn_plan.line.path_points, true)
			_check(laid < span + 0.15, "coming back along the same street lays no second track (%.3f km for %.3f km of street)" % [laid, span])
			# Each terminus: one track on the platform's side from the tip back
			# past the stop, both ways; a crossover before it.
			var closed: PackedVector2Array = turn_plan.line.path_points.duplicate()
			closed.append(closed[0])
			var layout: Dictionary = TransitNetwork.lane_layout(turn_plan.line, closed)
			var dense: PackedVector2Array = layout.points
			var lane: PackedVector2Array = TransitNetwork.lane_path(turn_plan.line, closed, 0.002)
			_check(turn_plan.line.get("turnbacks", []).size() == TransitNetwork.reversals(dense).size(), "every turn back is recorded")
			# Platforms on both sides at the far end: the double track runs past
			# both and crosses over beyond them; one platform (going on past a
			# stop to turn back): one track on its side from the tip back past
			# it.
			for tip in TransitNetwork.reversals(dense):
				var twin := false
				for turnback in turn_plan.line.turnbacks:
					if Vector2(turnback.tip).distance_to(dense[tip]) < 0.003:
						twin = int(turnback.single) == 0
				var right_side := true
				for index in range(dense.size()):
					var gap: float = dense[index].distance_to(dense[tip])
					var offset: Vector2 = lane[index] - dense[index]
					var travel: Vector2 = TransitNetwork.travel_normal(dense, index)
					if twin and gap > TransitStreets.REVERSE_STUB_KM + 0.001 and gap < 0.06:
						right_side = right_side and offset.dot(travel) > 0.0
				_check(not twin or right_side, "past twin platforms, each way keeps its own track (%s)" % dense[tip])
			_check(turn_plan.line.turnbacks.any(func(t): return int(t.single) == 0), "the stop across the street is a twin-platform terminus")
		# Without the stop across the street, the far stop has one platform: one
		# track on its side from the tip back past it, a crossover before.
		var single_ids: Array = [ids[0], ids[1], ids[3]]
		var single_points: Array = []
		for stop_id in single_ids:
			single_points.append(TransitNetwork.find_stop(region, stop_id).point)
		var single_plan: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.BUS, single_points, true, 10.0, [], single_ids)
		_check(single_plan.ok, "a loop can turn back at a one-sided stop (%s)" % single_plan.get("reason", ""))
		if single_plan.ok:
			var closed: PackedVector2Array = single_plan.line.path_points.duplicate()
			closed.append(closed[0])
			var dense: PackedVector2Array = TransitNetwork.lane_layout(single_plan.line, closed).points
			var lane: PackedVector2Array = TransitNetwork.lane_path(single_plan.line, closed, 0.002)
			var platform: Dictionary = TransitNetwork.find_stop(region, ids[1])
			var kerb: Vector2 = TransitNetwork.stop_marker(platform) - platform.point
			var tips: PackedInt32Array = TransitNetwork.reversals(dense)
			var found := false
			for tip in tips:
				if dense[tip].distance_to(platform.point) > TransitStreets.REVERSE_STUB_KM + 0.002:
					continue
				found = true
				var single := true
				var both := false
				for index in range(dense.size()):
					var gap: float = dense[index].distance_to(dense[tip])
					var side: float = (lane[index] - dense[index]).dot(kerb)
					if gap < TransitNetwork.TERMINUS_SINGLE_KM - 0.002:
						single = single and side > 0.0
					elif gap > TransitNetwork.TERMINUS_SINGLE_KM + TransitNetwork.CROSSOVER_KM - 0.002 and gap < 0.1 and side < 0.0:
						both = true
				_check(single, "one track, on the platform's side, from the tip back past the stop")
				_check(both, "double track before the crossover")
			_check(found, "the line turns back past the one-sided stop")
			# Every one-sided terminus, the one at the loop's seam too: the lane
			# keeps to one side of the street by its tip, from either way.
			for turnback in single_plan.line.turnbacks:
				if int(turnback.single) == 0:
					continue
				var tip_point: Vector2 = turnback.tip
				var across_street := Vector2.ZERO
				var sides := {}
				for index in range(dense.size()):
					if dense[index].distance_to(tip_point) >= TransitNetwork.TERMINUS_SINGLE_KM - 0.002:
						continue
					var offset: Vector2 = lane[index] - dense[index]
					if offset.length() < 0.0001:
						continue # (a loop's closing copy of its first point)
					if across_street == Vector2.ZERO:
						across_street = offset
					sides[signf(offset.dot(across_street))] = true
				_check(sides.size() == 1, "one track by the terminus at %s (seam or not)" % tip_point)
		# Corners are drawn round; turning back stays a sharp reversal.
		var corner := PackedVector2Array([Vector2(0, 0), Vector2(0.1, 0), Vector2(0.1, 0.1), Vector2(0.1, 0.05)])
		var rounded: PackedVector2Array = TransitNetwork.rounded_path(corner, TransitNetwork.TRAM)
		var sharpest := 0.0
		for index in range(1, rounded.size() - 2):
			sharpest = maxf(sharpest, absf((rounded[index] - rounded[index - 1]).angle_to(rounded[index + 1] - rounded[index])))
		_check(sharpest < deg_to_rad(20.0), "a right-angle corner is drawn as a curve (sharpest bend %.0f°)" % rad_to_deg(sharpest))
		_check(rounded[rounded.size() - 2].distance_to(Vector2(0.1, 0.1)) < 0.0001, "a reversal is not rounded off")
		var open_plan: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.BUS, [stop_points[0], stop_points[1]], false, 10.0, [], [ids[0], ids[1]])
		_check(open_plan.ok and absf(open_plan.line.length_km - a.distance_to(b) * 0.6) < 0.01, "a back-and-forth line runs straight between its stops")

	# Congestion slows street-running lines.
	var bus_line: Dictionary = {"mode": TransitNetwork.BUS, "city_id": city_id}
	var tram_line: Dictionary = {"mode": TransitNetwork.TRAM, "city_id": city_id}
	var metro_line: Dictionary = {"mode": TransitNetwork.METRO, "city_id": city_id}
	var free_bus: float = TransitNetwork.line_speed(region, bus_line)
	region.set_meta("city_peak_road_use", {city_id: 1.4})
	var jammed_bus: float = TransitNetwork.line_speed(region, bus_line)
	var jammed_tram: float = TransitNetwork.line_speed(region, tram_line)
	print("Jammed speeds: bus %.1f, tram %.1f, metro %.1f km/h" % [jammed_bus, jammed_tram, TransitNetwork.line_speed(region, metro_line)])
	_check(jammed_bus < free_bus * 0.7, "congestion slows buses")
	_check(jammed_tram / TransitNetwork.MODES.Tram.speed_kmh > jammed_bus / TransitNetwork.MODES.Bus.speed_kmh, "trams lose less speed than buses")
	_check(is_equal_approx(TransitNetwork.line_speed(region, metro_line), TransitNetwork.MODES.Metro.speed_kmh), "metro ignores traffic")
	if failures == 0:
		print("Transit modes smoke checks passed.")
	quit(1 if failures > 0 else 0)


static func _nearest_city(region, city_id: int) -> int:
	var best := -1
	var best_distance: float = INF
	for city in region.cities:
		if city["id"] == city_id or not region.starting_city_ids.has(int(city["id"])):
			continue
		var distance: float = Vector2(city["center_km"]).distance_to(region.cities[city_id]["center_km"])
		if distance < best_distance:
			best_distance = distance
			best = city["id"]
	return best


func _check(condition: bool, description: String) -> void:
	if not condition:
		failures += 1
		push_error(description)
