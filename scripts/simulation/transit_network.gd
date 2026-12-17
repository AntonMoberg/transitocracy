extends RefCounted
## Transit lines the player draws, and the service they give each neighborhood pair.
##
## Stops are placed first (Stops tool) and lines connect them in order:
## stop {id, mode, name, point, city_id, heading (street direction, radians),
##  side (+1 right of heading, -1 left), road_class,
##  construction (metro: "tunnel" = underground, "elevated")}.
## Traffic keeps right, so vehicles serving a stop travel along its heading when
## it is on the right (side +1) and against it when on the left. Loops honour
## that; lines that run back and forth serve each stop from both directions.
## A stop is paid for when placed; a line pays for its track, tunnels and viaducts.
##
## A line is a Dictionary so region snapshots copy it with duplicate(true):
## {id, mode, name, color, city_id, city_ids, stop_ids, stop_points, path_points,
##  stop_offsets_km, length_km, loop, headway_min, fare, opened_day,
##  segments (metro: "tunnel"/"elevated" per leg), track_km (tram: new track laid)}
## Riders walk to the nearest stop of a line, wait half a headway, ride and walk
## from the stop nearest their destination.
##
## Each mode has its own right of way:
## - Bus runs along any street (local ones included) and slows in road congestion.
## - Tram runs on any street (local ones too), laying tracks where no tram runs yet;
##   it shares the street with cars, so congestion slows it a little.
## - Metro runs straight between stations, in tunnel or on a viaduct per leg; it
##   ignores traffic and may continue into neighboring cities.

const Streets = preload("res://scripts/simulation/transit_streets.gd")
const Times = preload("res://scripts/simulation/transit_times.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")

const BUS = "Bus"
const TRAM = "Tram"
const METRO = "Metro"
## Bus and tram: street_pace is how fast they drive, of the speed of cars, and
## stop_seconds what a stop costs, braking and pulling away included; signs and
## lights come on top (TransitTimes). speed_kmh is a metro's with its halts, and
## what a bus or tram usually comes to. Costs in dollars.
## congestion: how strongly peak road crowding slows the line (0 = not at all).
## cover_km: how far people walk to a stop. min_gap_km: closest stop spacing.
const MODES = {
	BUS: {"speed_kmh": 18.0, "street_pace": 0.9, "stop_seconds": 18.0, "capacity": 70, "vehicle_hour_cost": 110.0, "stop_cost": 25000.0, "km_cost": 0.0, "service_hours": 18.0, "congestion": 1.0, "cover_km": 0.8, "min_gap_km": 0.2},
	TRAM: {"speed_kmh": 22.0, "street_pace": 0.95, "stop_seconds": 20.0, "capacity": 200, "vehicle_hour_cost": 180.0, "stop_cost": 400000.0, "km_cost": 8000000.0, "service_hours": 18.0, "congestion": 0.35, "cover_km": 0.8, "min_gap_km": 0.3},
	METRO: {"speed_kmh": 38.0, "capacity": 900, "vehicle_hour_cost": 450.0, "stop_cost": 25000000.0, "km_cost": 60000000.0, "service_hours": 19.0, "congestion": 0.0, "cover_km": 1.1, "min_gap_km": 0.5},
}
const TUNNEL = "tunnel"
const ELEVATED = "elevated"
## Metro cost per km and per station by construction; a viaduct is cheaper but
## a tunnel can go anywhere without blighting the street.
const METRO_BUILD = {
	TUNNEL: {"km_cost": 60000000.0, "stop_cost": 25000000.0},
	ELEVATED: {"km_cost": 24000000.0, "stop_cost": 9000000.0},
}
## Peak volume/capacity on a city's roads above which street-running lines slow.
const CONGESTION_FREE_USE = 0.6
const TRACK_SHARE_KM = 0.02 # a tram path this close to an existing track reuses it
const OWN_TRACK_LAG_KM = 0.045 # a line's own track counts as laid this far behind it
const LINE_COLORS = ["d64545", "2f7fd1", "e39a1b", "3b9a4f", "8a4fc7", "e0559b", "1f9e9a", "7a5a3a"]
const WALK_KMH = 4.8
const COVER_KM = 0.8 # bus and tram: neighborhoods within this walk of a stop are served
const MIN_STOP_GAP_KM = 0.2
const DEFAULT_HEADWAY_MIN = 10.0
const DEFAULT_FARE = 2.5
## A stop's marker stands this far off the street's centre line (at its kerb),
## and at least this many screen pixels.
const STOP_KERB_KM = 0.007
const STOP_SIDE_PX = 11.0
## Lines take corners on this radius (bus and tram; metro runs straight).
const TURN_RADIUS_KM = {BUS: 0.012, TRAM: 0.02}
const CORNER_STEPS = 8
## A terminus: the single track from the tip back past the platform to the
## crossover, and the crossover's length.
const TERMINUS_SINGLE_KM = 0.036
const CROSSOVER_KM = 0.02
## With a platform on each side: the single track at the tip and the
## crossover, both in the stub past the platforms.
const TERMINUS_TWIN_KM = Vector2(0.004, 0.014)
const CROSSOVER_STEPS = 8
## A path turning back by more than this reverses rather than turns.
const REVERSAL_RAD = deg_to_rad(150.0)


## Snap clicked points to the nearest street of one city (local streets
## included) and route the line along
## streets between them; metro runs straight between stations and may cross into
## neighboring cities. segments gives each metro leg's construction (leg i runs
## from stop i to stop i + 1; missing entries are tunnels). Returns
## {"ok": true, "line": {...}} or {"ok": false, "reason": "..."}.
## Pass stop_ids (with points = their positions) to connect placed stops: they are
## kept as they are, and the line does not pay for them again.
static func plan_line(region, mode: String, points: Array, loop: bool = false, headway_min: float = DEFAULT_HEADWAY_MIN, segments: Array = [], stop_ids: Array = []) -> Dictionary:
	if not MODES.has(mode):
		return {"ok": false, "reason": "Unknown transit mode."}
	if points.size() < 2:
		return {"ok": false, "reason": "Place at least two stops."}
	var city_id: int = Streets.city_at(region, points[0])
	if city_id < 0:
		return {"ok": false, "reason": "Stops must be on a street in a city."}
	var gap: float = MODES[mode].min_gap_km
	var stops: Array = []
	var stop_cities: Array = []
	var stop_segments: Array = []
	for index in range(points.size()):
		var point: Vector2 = points[index]
		var stop_city: int = Streets.city_at(region, point)
		if mode != METRO and stop_city != city_id:
			return {"ok": false, "reason": "A %s line stays within one city; metro can cross city limits." % mode.to_lower()}
		var stop: Dictionary = Streets.snap(Streets.graph(region, stop_city, _street_kind(mode)), point)
		if stop.is_empty():
			return {"ok": false, "reason": "Stops must be on a street in a city."}
		if not stop_ids.is_empty():
			# Placed stops: two across the street from each other share a
			# point, so only the same stop twice is refused.
			if index > 0 and int(stop_ids[index]) == int(stop_ids[index - 1]):
				return {"ok": false, "reason": "A line can't stop twice in a row at the same stop."}
		elif not stops.is_empty() and stop.point.distance_to(stops[stops.size() - 1].point) < gap:
			continue
		stops.append(stop)
		stop_cities.append(stop_city)
		# The leg arriving at this stop was drawn with the construction chosen then.
		stop_segments.append(String(segments[index - 1]) if index > 0 and index - 1 < segments.size() else TUNNEL)
	if stops.size() < 2:
		return {"ok": false, "reason": "Place stops farther apart (at least %d m for %s)." % [roundi(gap * 1000.0), mode.to_lower()]}
	var path_points := PackedVector2Array([stops[0].point])
	var stop_offsets := PackedFloat32Array([0.0])
	var legs := PackedFloat32Array()
	var length := 0.0
	var turnbacks: Array = []
	var leg_count: int = stops.size() if loop else stops.size() - 1
	var street_graph: Dictionary = {} if mode == METRO else Streets.graph(region, city_id, _street_kind(mode))
	if loop and mode != METRO and stop_ids.size() == stops.size():
		for index in range(stops.size()):
			stops[index].dir = _stop_dir(street_graph, stops[index], find_stop(region, int(stop_ids[index])))
	for leg in range(leg_count):
		var to_index: int = (leg + 1) % stops.size()
		var piece: Dictionary
		if mode == METRO:
			piece = {"points": PackedVector2Array([stops[leg].point, stops[to_index].point]), "length": stops[leg].point.distance_to(stops[to_index].point)}
		else:
			piece = Streets.route(street_graph, stops[leg], stops[to_index], true)
		if piece.is_empty():
			return {"ok": false, "reason": "No street connects stops %d and %d." % [leg + 1, to_index + 1]}
		for index in range(1, piece.points.size()):
			path_points.append(piece.points[index])
		turnbacks.append_array(piece.get("turnbacks", []))
		length += float(piece.length)
		legs.append(float(piece.length))
		if leg + 1 < stops.size():
			stop_offsets.append(length)
	var stop_points := PackedVector2Array()
	for stop in stops:
		stop_points.append(stop.point)
	var city_ids: Array = []
	for stop_city in stop_cities:
		if not city_ids.has(stop_city):
			city_ids.append(stop_city)
	var line := {
		"id": -1, "mode": mode, "name": "", "color": LINE_COLORS[0], "city_id": city_id, "city_ids": city_ids,
		"stop_points": stop_points, "path_points": path_points,
		"stop_offsets_km": stop_offsets, "length_km": length, "loop": loop,
		"headway_min": headway_min, "fare": DEFAULT_FARE, "opened_day": -1,
	}
	if not stop_ids.is_empty():
		line.stop_ids = stop_ids.duplicate()
	if not turnbacks.is_empty():
		line.turnbacks = turnbacks.duplicate(true)
	if mode == METRO:
		# Leg i arrives at stop i + 1; the closing leg of a loop takes the last choice.
		var kinds: Array = []
		for leg in range(leg_count):
			kinds.append(stop_segments[leg + 1] if leg + 1 < stop_segments.size() else stop_segments[stop_segments.size() - 1])
		line.segments = kinds
		line.leg_km = legs
	if mode == TRAM:
		line.track_km = new_track_km(region, path_points, loop)
	return {"ok": true, "line": line}


## The way a line of `mode` would take from one point to another (the leg
## a draft line would add up to the pointer), with its corners rounded;
## empty where no street of the mode connects them. Metro runs straight.
static func ghost_leg(region, mode: String, from_point: Vector2, to_point: Vector2) -> PackedVector2Array:
	if mode == METRO:
		return PackedVector2Array([from_point, to_point])
	var city_id: int = Streets.city_at(region, from_point)
	if city_id < 0:
		return PackedVector2Array()
	var street_graph: Dictionary = Streets.graph(region, city_id, _street_kind(mode))
	var from_stop: Dictionary = Streets.snap(street_graph, from_point)
	var to_stop: Dictionary = Streets.snap(street_graph, to_point)
	if from_stop.is_empty() or to_stop.is_empty():
		return PackedVector2Array()
	var piece: Dictionary = Streets.route(street_graph, from_stop, to_stop, true)
	if piece.is_empty():
		return PackedVector2Array()
	return rounded_path(piece.points, mode)


## Buses and trams alike run on any street, and on busways or tramways of
## their own mode only.
static func _street_kind(mode: String) -> String:
	return mode if mode in [BUS, TRAM] else Streets.ALL


## Where a stop placed at this point would go: {point, city_id} or {}.
## Bus and tram stops stay in city_id (when given); metro stations may be in any city.
static func snap_stop(region, point: Vector2, city_id: int = -1, mode: String = BUS) -> Dictionary:
	var here: int = Streets.city_at(region, point)
	if city_id < 0 or mode == METRO:
		city_id = here
	if city_id < 0 or here != city_id:
		return {}
	var street_graph: Dictionary = Streets.graph(region, city_id, _street_kind(mode))
	var stop: Dictionary = Streets.snap(street_graph, point)
	if stop.is_empty():
		return {}
	var edge: Dictionary = street_graph.edges[stop.edge]
	var ahead: Vector2 = Streets._point_at(edge.path, minf(edge.length, stop.offset + 0.005))
	var behind: Vector2 = Streets._point_at(edge.path, maxf(0.0, stop.offset - 0.005))
	var heading: Vector2 = (ahead - behind).normalized()
	# The side of the street that was clicked (right of the street's heading = +1).
	var right := Vector2(-heading.y, heading.x)
	var side: int = 1 if (point - stop.point).dot(right) >= 0.0 else -1
	return {"point": stop.point, "city_id": city_id, "heading": heading.angle(), "side": side, "road_class": String(edge.get("class", "Local"))}


## +1 when vehicles serving the stop travel along the snapped edge, -1 against it.
static func _stop_dir(street_graph: Dictionary, snapped: Dictionary, stop: Dictionary) -> int:
	if stop.is_empty() or not stop.has("side"):
		return 0
	var edge: Dictionary = street_graph.edges[snapped.edge]
	var along: Vector2 = Streets._point_at(edge.path, minf(edge.length, snapped.offset + 0.005)) - Streets._point_at(edge.path, maxf(0.0, snapped.offset - 0.005))
	return 1 if along.dot(travel_vector(stop)) >= 0.0 else -1


## The direction vehicles travel past a stop (keeping right).
static func travel_vector(stop: Dictionary) -> Vector2:
	return Vector2.from_angle(float(stop.get("heading", 0.0))) * (1.0 if int(stop.get("side", 1)) > 0 else -1.0)


## Where a stop is drawn and picked: at the kerb on its side (metro stations
## on the line), and at least STOP_SIDE_PX screen pixels (at `km_per_px`) off
## the centre line, so both sides of a street stay apart when zoomed out.
static func stop_marker(stop: Dictionary, km_per_px: float = 0.0) -> Vector2:
	if String(stop.get("mode", "")) == METRO or not stop.has("side"):
		return stop.point
	var travel: Vector2 = travel_vector(stop)
	return stop.point + Vector2(-travel.y, travel.x) * maxf(STOP_KERB_KM, STOP_SIDE_PX * km_per_px)


## A line's path with its corners drawn round at the mode's turning radius
## (TURN_RADIUS_KM), as vehicles and tram track take them; reversals (a turn
## back at a terminus) stay sharp. `closed`: a loop, its first point also a
## corner.
static func rounded_path(path: PackedVector2Array, mode: String, closed: bool = false) -> PackedVector2Array:
	var radius: float = float(TURN_RADIUS_KM.get(mode, 0.0))
	var count: int = path.size()
	if count < 3 or radius <= 0.0:
		return path
	var result := PackedVector2Array()
	for index in range(count):
		var at: Vector2 = path[index]
		if not closed and (index == 0 or index == count - 1):
			result.append(at)
			continue
		var before: Vector2 = path[(index - 1 + count) % count]
		var after: Vector2 = path[(index + 1) % count]
		var incoming: float = before.distance_to(at)
		var outgoing: float = at.distance_to(after)
		if incoming < 0.000001 or outgoing < 0.000001:
			result.append(at)
			continue
		var turn: float = absf((at - before).angle_to(after - at))
		if turn < deg_to_rad(10.0) or turn > REVERSAL_RAD:
			result.append(at)
			continue
		var cut: float = minf(radius * tan(turn * 0.5), minf(incoming, outgoing) * 0.45)
		var start: Vector2 = at + (before - at) / incoming * cut
		var end: Vector2 = at + (after - at) / outgoing * cut
		for step in range(CORNER_STEPS + 1):
			var t: float = float(step) / float(CORNER_STEPS)
			result.append(start.lerp(at, t).lerp(at.lerp(end, t), t))
	return result


## How a line lies across its street, for drawing its lane and its track:
## `path` (as drawn: rounded, a loop closed) with points added, and per point
## its `place` (+1 the right-hand lane or track of travel, -1 the left, by
## travel_normal: at a reversal, of the way in), whether it is `near` a
## terminus and whether on its `single` track. Where the line turns back
## (line.turnbacks) the terminus is laid out like a tram's stub end: double
## track up to a crossover before the platform, then one track, on the
## platform's side, up to the tip where the vehicle reverses. So coming in the
## line crosses over to the platform's track, and going out it crosses back
## (or it already is on it). With platforms on both sides (single 0) the
## double track runs on past them and the crossover lies beyond, in the stub
## (TERMINUS_TWIN_KM).
static func lane_layout(line: Dictionary, path: PackedVector2Array) -> Dictionary:
	var tips: PackedInt32Array = reversals(path)
	# Points along each crossover, so it is drawn as a smooth S.
	var distances: Array = []
	for step in range(CROSSOVER_STEPS + 1):
		var t: float = float(step) / CROSSOVER_STEPS
		distances.append(TERMINUS_SINGLE_KM + CROSSOVER_KM * t)
		distances.append(TERMINUS_TWIN_KM.x + TERMINUS_TWIN_KM.y * t)
	var dense: PackedVector2Array = _with_terminus_points(path, tips, distances) if not tips.is_empty() else path
	# No repeated points (a loop's last stop point and its closing copy):
	# they have no direction to offset by.
	var cleaned := PackedVector2Array()
	for point in dense:
		if cleaned.is_empty() or cleaned[cleaned.size() - 1].distance_to(point) > 0.000005:
			cleaned.append(point)
	dense = cleaned
	tips = reversals(dense)
	var along := PackedFloat32Array([0.0])
	for index in range(1, dense.size()):
		along.append(along[index - 1] + dense[index - 1].distance_to(dense[index]))
	# A closed loop's distances wrap: a terminus at its first stop is
	# approached at the end of the path.
	var total: float = along[along.size() - 1]
	var closed: bool = dense.size() > 2 and dense[0].distance_to(dense[dense.size() - 1]) < 0.0005
	var gap_to := func(index: int, tip: int) -> float:
		var gap: float = along[index] - along[tip]
		if closed:
			gap = fposmod(gap + total * 0.5, total) - total * 0.5
		return gap
	var sides: Array = []
	for tip in tips:
		# The platform's side, relative to the way in; without a record
		# (an older save), the left: the far side of a street's end.
		var side := -1
		for turnback in line.get("turnbacks", []):
			if Vector2(turnback.tip).distance_to(dense[tip]) < 0.003:
				side = int(turnback.single)
		sides.append(side)
	var places := PackedFloat32Array()
	var near := PackedByteArray()
	var single_track := PackedByteArray()
	for index in range(dense.size()):
		var nearest := -1
		var reach := 0.0
		for k in range(tips.size()):
			var gap: float = absf(gap_to.call(index, tips[k]))
			var tip_reach: float = _terminus_reach(sides[k])
			if gap <= tip_reach + 0.0001 and (nearest < 0 or gap < absf(gap_to.call(index, tips[nearest]))):
				nearest = k
				reach = tip_reach
		if nearest < 0:
			places.append(1.0)
			near.append(0)
			single_track.append(0)
			continue
		var gap: float = gap_to.call(index, tips[nearest]) # < 0 coming in
		# Relative to the way in: the platform's track by the tip, the line's
		# own further off (right coming in, left going out), a crossover
		# between. Twin platforms: the way out's track by the tip.
		var single: float = TERMINUS_SINGLE_KM if int(sides[nearest]) != 0 else TERMINUS_TWIN_KM.x
		var crossover: float = CROSSOVER_KM if int(sides[nearest]) != 0 else TERMINUS_TWIN_KM.y
		var own: float = 1.0 if gap <= 0.0 else -1.0
		var share: float = smoothstep(0.0, 1.0, clampf((absf(gap) - single) / crossover, 0.0, 1.0))
		var relative: float = lerpf(float(sides[nearest]) if int(sides[nearest]) != 0 else -1.0, own, share)
		places.append(relative if gap <= 0.0 else -relative)
		near.append(1 if absf(gap) < reach - 0.0001 else 0)
		single_track.append(1 if absf(gap) <= single + 0.0001 else 0)
	return {"points": dense, "place": places, "near": near, "single": single_track}


static func _terminus_reach(side: int) -> float:
	return TERMINUS_SINGLE_KM + CROSSOVER_KM if side != 0 else TERMINUS_TWIN_KM.x + TERMINUS_TWIN_KM.y


## The lane a line drives in: `path` moved `offset_km` right of travel, laid
## out at its termini as lane_layout says.
## With `region`, a tram's lane moves out to the kerb lane where its street
## has no parking lane (tram_spread).
static func lane_path(line: Dictionary, path: PackedVector2Array, offset_km: float, region = null) -> PackedVector2Array:
	var tram: bool = region != null and String(line.get("mode", "")) == TRAM
	if tram:
		path = tram_lane_points(region, path)
	var layout: Dictionary = lane_layout(line, path)
	var points: PackedVector2Array = layout.points
	var spread: PackedFloat32Array = tram_spread(region, points) if tram else PackedFloat32Array()
	var result := PackedVector2Array()
	for index in range(points.size()):
		var out: float = spread[index] if tram else 1.0
		result.append(points[index] + travel_normal(points, index) * offset_km * float(layout.place[index]) * out)
	return result


## Trams run in the outer lane of a street with two or more lanes each way
## and no parking lane (a smaller street widened): there is no room for an
## island, and a stop never widens the street, so they stop at the kerb.
## Elsewhere they keep to the inner lane.
static func tram_kerb_lane(road_class: String, lanes: int) -> bool:
	return road_class != "Highway" and lanes >= 2 and Section.parking(road_class, lanes) <= 0.0


## Over this much of a street a tram's track moves between lanes (km).
const LANE_CHANGE_KM = 0.012
## The inner lane's track, from the centre line (km).
const TRAM_TRACK_KM = 0.00175


## The streets where trams run in the outer lane: [points, lanes] per road.
static func _kerb_lane_roads(region) -> Array:
	var result: Array = []
	for link in region.road_links:
		if link.points.size() >= 2 and tram_kerb_lane(String(link.road_class), int(link.lanes_per_direction)):
			result.append([link.points, int(link.lanes_per_direction), Section.lane_m(String(link.road_class))])
	return result


## A tram's path with points LANE_CHANGE_KM in from both ends of each long
## stretch, so its track can move between lanes over that much where its
## street changes (tram_spread). Unchanged where no street needs it.
static func tram_lane_points(region, path: PackedVector2Array) -> PackedVector2Array:
	if region == null or _kerb_lane_roads(region).is_empty() or path.size() < 2:
		return path
	var result := PackedVector2Array([path[0]])
	for index in range(1, path.size()):
		var a: Vector2 = path[index - 1]
		var b: Vector2 = path[index]
		var length: float = a.distance_to(b)
		if length > LANE_CHANGE_KM * 3.0:
			result.append(a.move_toward(b, LANE_CHANGE_KM))
			result.append(b.move_toward(a, LANE_CHANGE_KM))
		result.append(b)
	return result


## How far out each point's track lies, as a multiple of the inner lane's
## offset: 1, or out in the kerb lane along a street where trams run there
## (tram_kerb_lane). Points are tested along the way they travel.
static func tram_spread(region, points: PackedVector2Array) -> PackedFloat32Array:
	var result := PackedFloat32Array()
	result.resize(points.size())
	result.fill(1.0)
	if region == null:
		return result
	var roads: Array = _kerb_lane_roads(region)
	if roads.is_empty():
		return result
	for index in range(points.size()):
		var along: Vector2 = (points[mini(points.size() - 1, index + 1)] - points[maxi(0, index - 1)]).normalized()
		for road in roads:
			var road_points: PackedVector2Array = road[0]
			var found := false
			for k in range(1, road_points.size()):
				var segment: Vector2 = road_points[k] - road_points[k - 1]
				if segment.length() <= 0.0 or absf(segment.normalized().dot(along)) < 0.95:
					continue
				if points[index].distance_to(Geometry2D.get_closest_point_to_segment(points[index], road_points[k - 1], road_points[k])) < 0.003:
					found = true
					break
			if found:
				result[index] = (TRAM_TRACK_KM + float(road[2]) * 0.001 * float(int(road[1]) - 1)) / TRAM_TRACK_KM
				break
	return result


## Points added along `path` at the given distances before and after each
## tip in `tips`, so a crossover starts and ends where it should.
static func _with_terminus_points(path: PackedVector2Array, tips: PackedInt32Array, distances: Array) -> PackedVector2Array:
	var along := PackedFloat32Array([0.0])
	for index in range(1, path.size()):
		along.append(along[index - 1] + path[index - 1].distance_to(path[index]))
	var total: float = along[along.size() - 1]
	var closed: bool = path.size() > 2 and path[0].distance_to(path[path.size() - 1]) < 0.0005
	var wanted: Array = []
	for tip in tips:
		for distance in distances:
			for at in [along[tip] - float(distance), along[tip] + float(distance)]:
				# Round the seam of a closed loop.
				wanted.append(fposmod(at, total) if closed else at)
	wanted.sort()
	var result := PackedVector2Array([path[0]])
	var next := 0
	for index in range(1, path.size()):
		while next < wanted.size() and float(wanted[next]) <= along[index - 1] + 0.0002:
			next += 1
		while next < wanted.size() and float(wanted[next]) < along[index] - 0.0002:
			var t: float = (float(wanted[next]) - along[index - 1]) / maxf(0.000001, along[index] - along[index - 1])
			result.append(path[index - 1].lerp(path[index], t))
			next += 1
		result.append(path[index])
	return result


## The right-hand normal of travel at a path point; at a reversal, of the way
## in.
static func travel_normal(path: PackedVector2Array, index: int) -> Vector2:
	var count: int = path.size()
	var before: Vector2 = path[maxi(0, index - 1)]
	var after: Vector2 = path[mini(count - 1, index + 1)]
	var along: Vector2 = (after - before).normalized()
	var incoming: Vector2 = (path[index] - before).normalized()
	if along == Vector2.ZERO or (incoming != Vector2.ZERO and (after - path[index]).normalized().dot(incoming) < -0.85):
		along = incoming if incoming != Vector2.ZERO else (after - path[index]).normalized()
	return Vector2(-along.y, along.x)


## Where a path turns back on itself (a vehicle reversing): the indices of
## those points.
static func reversals(path: PackedVector2Array) -> PackedInt32Array:
	var result := PackedInt32Array()
	for index in range(1, path.size() - 1):
		var incoming: Vector2 = path[index] - path[index - 1]
		var outgoing: Vector2 = path[index + 1] - path[index]
		if incoming.length_squared() > 0.0 and outgoing.length_squared() > 0.0 and absf(incoming.angle_to(outgoing)) > REVERSAL_RAD:
			result.append(index)
	return result


## Cost of placing a stop (metro: underground or elevated station).
static func stop_cost(mode: String, construction: String = TUNNEL) -> float:
	if mode == METRO:
		return METRO_BUILD[construction].stop_cost
	return MODES[mode].stop_cost


## Place a snapped stop (from snap_stop) and charge its city. Returns the stored stop.
static func add_stop(region, mode: String, snapped: Dictionary, construction: String = TUNNEL) -> Dictionary:
	var stop := {
		"id": region.next_transit_stop_id, "mode": mode, "point": snapped.point, "city_id": int(snapped.city_id),
		"heading": float(snapped.get("heading", 0.0)), "side": int(snapped.get("side", 1)), "road_class": String(snapped.get("road_class", "Local")),
		"construction": construction if mode == METRO else "", "name": _stop_name(region, mode, snapped.point),
	}
	region.next_transit_stop_id += 1
	region.transit_stops.append(stop)
	region.transit_revision += 1
	if not region.dev_mode:
		region.jurisdictions[region.city_jurisdiction_ids[stop.city_id]].treasury -= stop_cost(mode, stop.construction)
	return stop


## Remove a stop no line uses. Returns false if a line still stops there.
static func remove_stop(region, stop_id: int) -> bool:
	if not lines_at_stop(region, stop_id).is_empty():
		return false
	for index in range(region.transit_stops.size()):
		if int(region.transit_stops[index].id) == stop_id:
			region.transit_stops.remove_at(index)
			region.transit_revision += 1
			return true
	return false


static func find_stop(region, stop_id: int) -> Dictionary:
	for stop in region.transit_stops:
		if int(stop.id) == stop_id:
			return stop
	return {}


## Lines that call at a stop.
static func lines_at_stop(region, stop_id: int) -> Array:
	var result: Array = []
	for line in region.transit_lines:
		if line.get("stop_ids", []).has(stop_id):
			result.append(line)
	return result


## The nearest placed stop of the mode within radius_km of the point, or -1.
## Stops are measured at their markers (stop_marker, `km_per_px` as there), so
## the two stops across a street are told apart; with `travel` only stops
## served in that direction (on that side) count.
static func stop_near(region, point: Vector2, radius_km: float, mode: String = "", km_per_px: float = 0.0, travel: Vector2 = Vector2.ZERO) -> int:
	var best := -1
	var best_distance: float = radius_km
	for stop in region.transit_stops:
		if not mode.is_empty() and stop.mode != mode:
			continue
		if travel != Vector2.ZERO and stop.mode != METRO and stop.has("side") and travel_vector(stop).dot(travel) < 0.0:
			continue
		var distance: float = point.distance_to(stop_marker(stop, km_per_px))
		if distance <= best_distance:
			best_distance = distance
			best = int(stop.id)
	return best


## "<neighborhood> station" for metro, "<neighborhood>" for other stops,
## numbered when the name is already taken.
static func _stop_name(region, mode: String, point: Vector2) -> String:
	var base: String = "Stop"
	if not region.neighborhoods.is_empty():
		base = region.neighborhoods[region.nearest_neighborhood_id(point)].name
	if mode == METRO:
		base += " station"
	var taken: Dictionary = {}
	for stop in region.transit_stops:
		taken[stop.name] = true
	var name: String = base
	var number := 2
	while taken.has(name):
		name = "%s %d" % [base, number]
		number += 1
	return name


## Kilometres of a tram path not already on another tram line's track, or on
## a road whose section has tram tracks (a tramway, or a street rebuilt with
## them: Roads › Street section), which were paid for with the road.
static func new_track_km(region, path: PackedVector2Array, loop: bool = false, ignore_line_id: int = -1) -> float:
	var tracks: Array = []
	for line in region.transit_lines:
		if line.mode == TRAM and int(line.id) != ignore_line_id:
			tracks.append(line.path_points)
	for link in region.road_links:
		if link.section != "" and not link.section.begins_with("@") and Section.count(Section.link_section(link), Section.TRAM) > 0:
			tracks.append(link.points)
	var points: PackedVector2Array = path
	if loop and path.size() > 1:
		points = path.duplicate()
		points.append(path[0])
	# Track the line has already laid counts too: a line that comes back
	# along the same street (stops on both sides, a turn back at a terminus)
	# uses the double track it laid on the way out. Its own points count once
	# the line is OWN_TRACK_LAG_KM further on, so a stretch never covers itself.
	var laid: Dictionary = {}
	var pending: Array = []
	var travelled := 0.0
	var fresh := 0.0
	for index in range(1, points.size()):
		var a: Vector2 = points[index - 1]
		var b: Vector2 = points[index]
		var step_km: float = a.distance_to(b)
		var samples: int = maxi(1, ceili(step_km / 0.01))
		for sample in range(samples):
			var at: Vector2 = a.lerp(b, (float(sample) + 0.5) / float(samples))
			var here: float = travelled + step_km * (float(sample) + 0.5) / float(samples)
			while not pending.is_empty() and float(pending[0].y) < here - OWN_TRACK_LAG_KM:
				var point: Vector2 = Vector2(pending[0].x, pending[0].z)
				var cell := Vector2i((point / TRACK_SHARE_KM).floor())
				if not laid.has(cell):
					laid[cell] = []
				laid[cell].append(point)
				pending.pop_front()
			pending.append(Vector3(at.x, here, at.y))
			if not _laid_near(laid, at) and not _on_track(tracks, at):
				fresh += step_km / float(samples)
		travelled += step_km
	return fresh


static func _laid_near(laid: Dictionary, point: Vector2) -> bool:
	var cell := Vector2i((point / TRACK_SHARE_KM).floor())
	for dx in [-1, 0, 1]:
		for dy in [-1, 0, 1]:
			for other in laid.get(cell + Vector2i(dx, dy), []):
				if other.distance_to(point) <= TRACK_SHARE_KM:
					return true
	return false


static func _on_track(tracks: Array, point: Vector2) -> bool:
	for track in tracks:
		for index in range(1, track.size()):
			if Geometry2D.get_closest_point_to_segment(point, track[index - 1], track[index]).distance_to(point) <= TRACK_SHARE_KM:
				return true
	return false


## Cities a line serves (a metro may cross city limits).
static func line_cities(line: Dictionary) -> Array:
	var ids: Array = line.get("city_ids", [])
	return ids if not ids.is_empty() else [int(line.city_id)]


## Average speed today, stops and junctions included: street-running lines slow
## when their city's roads are crowded at the peak (AreaSummaries stores each
## city's peak road use).
static func line_speed(region, line: Dictionary) -> float:
	var times: Dictionary = Times.of(region, line)
	if not times.is_empty():
		var round_km: float = line.length_km * (1.0 if line.loop else 2.0)
		return round_km / (times.drive * Times.crowding(region, line) + times.still) * 60.0
	var mode: Dictionary = MODES[line.mode]
	var use: float = road_use(region, int(line.city_id))
	return mode.speed_kmh / (1.0 + mode.congestion * maxf(0.0, use - CONGESTION_FREE_USE))


static func road_use(region, city_id: int) -> float:
	if not region.has_meta("city_peak_road_use"):
		return 0.0
	var uses: Dictionary = region.get_meta("city_peak_road_use")
	return float(uses.get(city_id, 0.0))


## Vehicles needed to run the line at its headway (round trip for open lines).
## Pass the region to account for today's congestion.
static func vehicles(line: Dictionary, region = null) -> int:
	if region != null and line.mode != METRO:
		return maxi(1, ceili(Times.round_minutes(region, line) / maxf(1.0, line.headway_min)))
	var cycle_km: float = line.length_km * (1.0 if line.loop else 2.0)
	var speed: float = float(MODES[line.mode].speed_kmh)
	var cycle_min: float = cycle_km / speed * 60.0 + (0.0 if line.loop else 6.0)
	return maxi(1, ceili(cycle_min / maxf(1.0, line.headway_min)))


## Lines built from placed stops (stop_ids) don't pay for the stops again.
static func build_cost(line: Dictionary) -> float:
	var mode: Dictionary = MODES[line.mode]
	var placed: bool = not line.get("stop_ids", []).is_empty()
	if line.mode == METRO and line.has("segments"):
		var split: Dictionary = metro_cost(line)
		return split.total - (split.stations if placed else 0.0)
	var track: float = float(line.get("track_km", line.length_km)) if line.mode == TRAM else line.length_km
	return (0.0 if placed else mode.stop_cost * line.stop_points.size()) + mode.km_cost * track


## Metro cost split by construction: {tunnel_km, elevated_km, total}. A station
## costs as its more expensive neighboring leg.
static func metro_cost(line: Dictionary) -> Dictionary:
	var kinds: Array = line.segments
	var legs: PackedFloat32Array = line.get("leg_km", PackedFloat32Array())
	var result := {"tunnel_km": 0.0, "elevated_km": 0.0, "total": 0.0, "stations": 0.0}
	for leg in range(kinds.size()):
		var km: float = legs[leg] if leg < legs.size() else float(line.length_km) / maxf(1.0, kinds.size())
		result[kinds[leg] + "_km"] += km
		result.total += METRO_BUILD[kinds[leg]].km_cost * km
	var stop_count: int = line.stop_points.size()
	for stop in range(stop_count):
		var touching: Array = []
		if stop < kinds.size():
			touching.append(kinds[stop])
		if stop > 0 and stop - 1 < kinds.size():
			touching.append(kinds[stop - 1])
		elif stop == 0 and line.loop and not kinds.is_empty():
			touching.append(kinds[kinds.size() - 1])
		var price: float = METRO_BUILD[ELEVATED].stop_cost
		if touching.is_empty() or touching.has(TUNNEL):
			price = METRO_BUILD[TUNNEL].stop_cost
		result.total += price
		result.stations += price
	return result


static func daily_operating_cost(line: Dictionary, region = null) -> float:
	var mode: Dictionary = MODES[line.mode]
	return vehicles(line, region) * mode.service_hours * mode.vehicle_hour_cost


## Daily seats offered in each direction, for crowding warnings.
static func daily_capacity(line: Dictionary) -> float:
	var mode: Dictionary = MODES[line.mode]
	return mode.capacity * mode.service_hours * 60.0 / maxf(1.0, line.headway_min) * 2.0


## Add a planned line to the region and charge its city. Returns the stored line.
static func add_line(region, line: Dictionary, day_key: int) -> Dictionary:
	var stored: Dictionary = line.duplicate(true)
	stored.id = region.next_transit_line_id
	region.next_transit_line_id += 1
	stored.color = LINE_COLORS[stored.id % LINE_COLORS.size()]
	if String(stored.name).is_empty():
		stored.name = "%s %d" % [stored.mode, stored.id + 1]
	stored.opened_day = day_key
	region.transit_lines.append(stored)
	region.transit_revision += 1
	if not region.dev_mode and stored.city_id >= 0:
		region.jurisdictions[region.city_jurisdiction_ids[stored.city_id]].treasury -= build_cost(stored)
	return stored


## What reshaping a built line into `line` costs: a tram pays for its new
## track only (plan_line counts the line's own as laid), others for what the
## new line costs beyond the old.
static func edit_cost(old: Dictionary, line: Dictionary) -> float:
	if old.is_empty():
		return build_cost(line)
	if String(line.mode) == TRAM:
		return build_cost(line)
	return maxf(0.0, build_cost(line) - build_cost(old))


## Put `line` (as plan_line gives it) in place of the built line `line_id`,
## keeping its name, colour, fare and opening day. `charge`: take
## edit_cost from the city. Returns what was charged.
static func replace_line(region, line_id: int, line: Dictionary, charge: bool = true) -> float:
	for index in range(region.transit_lines.size()):
		var old: Dictionary = region.transit_lines[index]
		if int(old.id) != line_id:
			continue
		var stored: Dictionary = line.duplicate(true)
		for field in ["id", "name", "color", "fare", "opened_day"]:
			if old.has(field):
				stored[field] = old[field]
		var cost: float = edit_cost(old, stored) if charge and not region.dev_mode and int(stored.city_id) >= 0 else 0.0
		region.transit_lines[index] = stored
		region.transit_revision += 1
		if cost > 0.0:
			region.jurisdictions[region.city_jurisdiction_ids[stored.city_id]].treasury -= cost
		return cost
	return 0.0


static func remove_line(region, line_id: int) -> bool:
	for index in range(region.transit_lines.size()):
		if int(region.transit_lines[index].id) == line_id:
			region.transit_lines.remove_at(index)
			region.transit_revision += 1
			return true
	return false


static func find_line(region, line_id: int) -> Dictionary:
	for line in region.transit_lines:
		if int(line.id) == line_id:
			return line
	return {}


static func set_headway(region, line_id: int, headway_min: float) -> void:
	var line: Dictionary = find_line(region, line_id)
	if not line.is_empty():
		line.headway_min = clampf(headway_min, 2.0, 60.0)
		region.transit_revision += 1


## Set each city's transit fares and operating costs for the day from riders per line.
static func settle_day(region, line_riders: Dictionary) -> void:
	for city_area_id in region.city_jurisdiction_ids:
		var area = region.jurisdictions[city_area_id]
		area.daily_transit_revenue = 0.0
		area.daily_transit_expense = 0.0
	for line in region.transit_lines:
		if int(line.city_id) < 0:
			continue
		var area = region.jurisdictions[region.city_jurisdiction_ids[line.city_id]]
		area.daily_transit_revenue += float(line_riders.get(int(line.id), 0.0)) * float(line.fare)
		area.daily_transit_expense += daily_operating_cost(line, region)


## Per-neighborhood access to each line, cached on the region until lines change.
static func service(region, lines: Array = []):
	var use_region_lines: bool = lines.is_empty()
	if use_region_lines:
		var cached = region.get_meta("transit_service") if region.has_meta("transit_service") else null
		if cached != null and cached.revision == region.transit_revision and cached.neighborhood_count == region.neighborhoods.size() and cached.road_key == _road_key(region):
			return cached
		lines = region.transit_lines
	var result := Service.new()
	var cities: Array = []
	for line in lines:
		result.times.append(Times.of(region, line))
		result.slower.append(Times.crowding(region, line))
		cities.append(line_cities(line))
	result.road_key = _road_key(region)
	result.build(region, lines, cities)
	if use_region_lines:
		region.set_meta("transit_service", result)
	return result


static func _road_key(region) -> int:
	var parts: Array = [region.get_meta("city_peak_road_use") if region.has_meta("city_peak_road_use") else {}]
	if not region.transit_lines.is_empty():
		parts.append(load("res://scripts/simulation/junction_delays.gd").survey(region).key)
	return hash(parts)


class Service:
	extends RefCounted
	var revision: int = -1
	var neighborhood_count: int = 0
	var road_key: int = 0
	var lines: Array = []
	## line index -> its TransitTimes, and how much longer driving takes today
	var times: Array = []
	var slower: PackedFloat32Array = PackedFloat32Array()
	## line index -> {neighborhood id: Vector2(stop index, walk km)}
	var access: Array = []
	## neighborhood id -> Array of line indices serving it
	var lines_at: Dictionary = {}

	func build(region, source_lines: Array, line_city_ids: Array) -> void:
		revision = region.transit_revision
		neighborhood_count = region.neighborhoods.size()
		lines = source_lines
		for line_index in range(lines.size()):
			var line: Dictionary = lines[line_index]
			var reach: Dictionary = {}
			var stops: PackedVector2Array = line.stop_points
			var candidates: Array = []
			if int(line.city_id) >= 0:
				for city_id in line_city_ids[line_index]:
					candidates.append_array(region.cities[city_id]["neighborhood_ids"])
			else:
				candidates = range(region.neighborhoods.size())
			var cover: float = MODES[line.mode].cover_km
			for neighborhood_id in candidates:
				var position: Vector2 = region.neighborhoods[neighborhood_id].position_km
				var best_stop := -1
				var best_walk: float = cover
				for stop_index in range(stops.size()):
					var walk: float = position.distance_to(stops[stop_index])
					if walk <= best_walk:
						best_walk = walk
						best_stop = stop_index
				if best_stop >= 0:
					reach[neighborhood_id] = Vector2(best_stop, best_walk)
					if not lines_at.has(neighborhood_id):
						lines_at[neighborhood_id] = []
					lines_at[neighborhood_id].append(line_index)
			access.append(reach)

	func is_empty() -> bool:
		return lines_at.is_empty()

	## Best door-to-door minutes by a drawn line and which line, or Vector2(INF, -1).
	func best(origin: int, destination: int) -> Vector2:
		if not lines_at.has(origin) or not lines_at.has(destination):
			return Vector2(INF, -1)
		var best_minutes: float = INF
		var best_line := -1
		for line_index in lines_at[origin]:
			var reach: Dictionary = access[line_index]
			if not reach.has(destination):
				continue
			var board: Vector2 = reach[origin]
			var alight: Vector2 = reach[destination]
			if int(board.x) == int(alight.x):
				continue
			var line: Dictionary = lines[line_index]
			var ride: float
			if times[line_index].is_empty():
				var offsets: PackedFloat32Array = line.stop_offsets_km
				var ride_km: float = absf(offsets[int(alight.x)] - offsets[int(board.x)])
				if line.loop:
					ride_km = minf(ride_km, float(line.length_km) - ride_km)
				ride = ride_km / MODES[line.mode].speed_kmh * 60.0
			else:
				ride = Times.ride(times[line_index], slower[line_index], bool(line.loop), int(board.x), int(alight.x))
			var minutes: float = (board.y + alight.y) / WALK_KMH * 60.0 + float(line.headway_min) * 0.5 + ride
			if minutes < best_minutes:
				best_minutes = minutes
				best_line = line_index
		return Vector2(best_minutes, best_line)
