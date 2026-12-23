extends Node3D
## Buses and trams on the streets of the City view, as many as each line runs
## (TransitNetwork.vehicles) during its service hours. They are long cars of the
## TrafficLayer: in its lanes, its queues and at its signs and lights, holding up
## who is behind them at a stop. They know their way (TransitRoutes) and halt at
## every stop of their line.
##
## Buses drive in the kerb lane, trams in the middle one, drawn on their rails;
## a bus stopping at a tram's island (StopSites.shared_islands) keeps to the
## tram's lane along that street. At
## the end of a line, or where it turns back, a bus disappears for a moment and
## comes back on the other side; a tram just drives off the other way.

const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const Routes = preload("res://scripts/simulation/transit_routes.gd")
const StopSites = preload("res://scripts/simulation/stop_sites.gd")

const CAR_FRONT := 2.2 # from the place a car is at to its front, as for a car
const BUS_LENGTH := 12.0
const TRAM_LENGTH := 30.0
const TRAM_SECTIONS := 3
const RAIL_OFFSET_KM := 0.00175
const HALF_WIDTH := 1.28
const STOP_SECONDS := Vector2(8.0, 13.0)
const LAYOVER_SECONDS := 6.0
const PATIENCE_SECONDS := 5.0 # then cars in the way of one setting off make room
const FIRST_HOUR := 5.0 # lines run from here for their service hours
const HEIGHT := 0.16
const ZONE_SIDE_M := 2.5 # a car's middle this near the drawn tram's: in the way
const ZONE_PAD_M := 1.5 # along the lane: where it crosses over at a slant, its corners reach further
const TIP_REACH_M := 1000.0 * (TransitNetwork.TERMINUS_SINGLE_KM + TransitNetwork.CROSSOVER_KM) + 5.0

enum {GO, TURN, FADE}


## A stretch of one lane on a line's round. Places on the lane are of the
## vehicle's `car_s`.
class Step:
	var track
	var from := 0.0
	var to := 0.0 # where it leaves the lane: its end, or where it turns back
	var stops := PackedFloat32Array()
	var ending := GO
	var run := 0
	var a := 0.0 # stations of the run
	var b := 0.0
	var rail_from := 0.0 # the same places along the drawn rails
	var rail_to := 0.0
	var zones: Array = [] # [other lane, Vector2 stretch, rail place]: drawn over it until its front is past that place


class Plan:
	var line_id := -1
	var key := 0
	var count := 0
	var tram := false
	var color := Color.WHITE
	var length := BUS_LENGTH
	var steps: Array = []
	var rails: Array = [] # run -> {points, closed, length}; empty: drawn in the lane


class Ride:
	var number := -1
	var plan: Plan
	var step := 0
	var id := -1 # in the traffic layer; -1 while off the street
	var place := -1.0 # where in the step it sets off, -1: at its start
	var stop := 0
	var until := -1.0
	var odo := 0.0
	var waited := 0.0
	var trail: Array = [] # the lanes and curves it came from, latest first
	var retired := false
	var claimed: Array = [] # lanes whose zone it holds


var layer # TrafficLayer
var plans: Dictionary = {} # line id -> Plan
var rides: Dictionary = {} # number -> Ride
var next_number := 0
var sync_key := 0
var known_paths: Array = []
var region_ref = null # the region of the last sync: where trams' tracks move to the kerb lane
var islands: Array = [] # [point (m around the origin), travel unit]: where buses halt at a tram's island
## Where vehicles halt at stops whose island stands against a junction, away
## from the stop itself (StopSites.halts): {stop id: [[point (m around the
## origin), travel unit]]}.
var halts: Dictionary = {}
var buses := MultiMeshInstance3D.new()
var trams := MultiMeshInstance3D.new()


func _init() -> void:
	name = "Transit"
	for entry in [[buses, _body_mesh(BUS_LENGTH, 2.55, 3.0)], [trams, _body_mesh(TRAM_LENGTH / TRAM_SECTIONS - 0.35, 2.5, 3.4)]]:
		var node: MultiMeshInstance3D = entry[0]
		node.multimesh = MultiMesh.new()
		node.multimesh.transform_format = MultiMesh.TRANSFORM_3D
		node.multimesh.use_colors = true
		node.multimesh.mesh = entry[1]
		node.custom_aabb = AABB(Vector3(-50000, -10, -50000), Vector3(100000, 100, 100000))
		add_child(node)


# --- Lines ------------------------------------------------------------------------

## Follow the city's lines; `hour` is the time of day.
func sync(region, city_id: int, origin_km: Vector2, hour: float) -> void:
	if layer.lanes == null:
		return
	var running: Array = []
	for line in region.transit_lines:
		if line.mode != TransitNetwork.METRO and int(line.city_id) == city_id:
			running.append([line, fposmod(hour - FIRST_HOUR, 24.0) < TransitNetwork.MODES[line.mode].service_hours])
	var key: int = hash([layer.lanes.get_instance_id(), city_id, region.transit_revision, region.junction_control_revision, region.current_day_key, running.map(func(entry: Array) -> Array: return [int(entry[0].id), entry[1]])])
	if key == sync_key:
		return
	sync_key = key
	region_ref = region
	islands = StopSites.shared_islands(region, city_id).map(func(entry: Array) -> Array: return [(entry[0] - origin_km) * 1000.0, entry[1]])
	halts = {}
	var found: Dictionary = StopSites.halts(region, city_id)
	for stop_id in found:
		halts[stop_id] = found[stop_id].map(func(entry: Array) -> Array: return [(entry[0] - origin_km) * 1000.0, entry[1]])
	var kept: Dictionary = {}
	for entry in running:
		var line: Dictionary = entry[0]
		var line_id: int = int(line.id)
		var plan_key: int = hash([layer.lanes.get_instance_id(), line.mode, line.path_points, line.stop_offsets_km, line.loop, line.color, islands, halts])
		var old: Plan = plans.get(line_id)
		var plan: Plan = old if old != null and old.key == plan_key else make_plan(line, origin_km)
		if plan == null:
			continue
		plan.key = plan_key
		plan.count = TransitNetwork.vehicles(line, region) if entry[1] else 0
		kept[line_id] = plan
		if old != null and old != plan:
			_move_over(old, plan)
	for number in rides.keys():
		var ride: Ride = rides[number]
		if kept.get(ride.plan.line_id) != ride.plan:
			_take_off(ride)
			rides.erase(number)
	plans = kept
	known_paths = []
	for line_id in plans:
		_staff(plans[line_id])


## As many vehicles as the line runs: new ones spread over its round, those too
## many leave from their next stop.
func _staff(plan: Plan) -> void:
	var mine: Array = rides.values().filter(func(ride: Ride) -> bool: return ride.plan == plan and not ride.retired)
	for index in range(plan.count, mine.size()):
		mine[index].retired = true
	var round_m := 0.0
	for step in plan.steps:
		round_m += step.b - step.a
	for index in range(mine.size(), plan.count):
		var ride := Ride.new()
		ride.number = next_number
		next_number += 1
		ride.plan = plan
		var at: float = round_m * (float(index) + 0.3) / float(plan.count)
		for step_id in range(plan.steps.size()):
			var step: Step = plan.steps[step_id]
			if at <= step.b - step.a or step_id == plan.steps.size() - 1:
				_put(ride, step_id, clampf(at / maxf(0.1, step.b - step.a), 0.0, 1.0))
				break
			at -= step.b - step.a
		rides[ride.number] = ride


## Vehicles of a line carry on at the same place of its new plan.
func _move_over(old: Plan, plan: Plan) -> void:
	for ride in rides.values():
		if ride.plan != old:
			continue
		_take_off(ride)
		var from: Step = old.steps[ride.step]
		var along: float = 0.0 if ride.place < 0.0 else clampf((ride.place - from.from) / maxf(0.1, from.to - from.from), 0.0, 1.0)
		var station: float = lerpf(from.a, from.b, along)
		ride.plan = plan
		var best := 0
		var best_gap := INF
		for step_id in range(plan.steps.size()):
			var step: Step = plan.steps[step_id]
			var gap: float = maxf(0.0, maxf(step.a - station, station - step.b)) if step.run == from.run else 1.0e9
			if gap < best_gap:
				best = step_id
				best_gap = gap
		var to: Step = plan.steps[best]
		_put(ride, best, clampf((station - to.a) / maxf(0.1, to.b - to.a), 0.0, 1.0))


func _put(ride: Ride, step_id: int, along: float) -> void:
	var step: Step = ride.plan.steps[step_id]
	ride.step = step_id
	ride.place = lerpf(step.from, step.to, along)
	ride.stop = 0
	ride.until = -1.0
	while ride.stop < step.stops.size() and step.stops[ride.stop] < ride.place - 0.5:
		ride.stop += 1


## A line's round over the lanes; null where it does not follow the streets.
func make_plan(line: Dictionary, origin_km: Vector2) -> Plan:
	var lanes = layer.lanes
	var plan := Plan.new()
	plan.line_id = int(line.id)
	plan.tram = line.mode == TransitNetwork.TRAM
	plan.color = Color(String(line.color))
	plan.length = TRAM_LENGTH if plan.tram else BUS_LENGTH
	var runs: Array = Routes.runs(line, origin_km)
	if plan.tram:
		plan.rails = _rails(line, origin_km, runs)
	var last: Step = null
	for run_id in range(runs.size()):
		var run: Dictionary = _with_halts(line, runs[run_id])
		var parts: Array = Routes.follow(lanes, run)
		if parts.is_empty():
			return null
		var rail: Dictionary = plan.rails[run_id] if not plan.rails.is_empty() else {}
		var scale: float = rail.length / maxf(1.0, run.length) if not rail.is_empty() else 1.0
		# Where the next run starts across the street (or goes on the other way).
		var ends_line: bool = runs[(run_id + 1) % runs.size()].back != run.back
		for index in range(parts.size()):
			var part: Dictionary = parts[index]
			var step := Step.new()
			var tracks: Array = lanes.way_tracks[part.way]
			# Trams keep to the inner lane but where their street has no
			# parking lane (in the kerb lane there); buses keep to the kerb
			# but where they halt at a tram's island.
			var own = lanes.transit_track(part.way, "tram" if plan.tram else "bus")
			if own != null:
				step.track = own # its own lane (StreetCrossSection), clear of cars
			elif plan.tram:
				step.track = tracks[-1] if TransitNetwork.tram_kerb_lane(String(lanes.way_class[part.way]), tracks.size()) else tracks[0]
			else:
				step.track = tracks[0] if _halts_at_island(run, part, index == parts.size() - 1, parts[0].from) else tracks[-1]
			step.run = run_id
			step.a = part.from
			step.b = part.to
			var line_up: float = maxf(0.0, step.track.length - lanes.way_stop[part.way])
			step.to = step.track.length
			if not run.closed and index == 0:
				# A tram's tail is where its front was; a bus pulls out beyond
				# the place it turned at.
				var start: float = Routes.project(step.track.points, run.points[0])
				step.from = minf(line_up, start + (plan.length if plan.tram else 10.0) - CAR_FRONT)
			if not run.closed and index == parts.size() - 1:
				step.ending = TURN if plan.tram and not ends_line else FADE
				step.to = clampf(Routes.project(step.track.points, run.points[-1]) - CAR_FRONT, step.from, maxf(step.from, step.track.length - 0.5))
			for stop in run.stops:
				var station: float = stop[0] if stop[0] >= parts[0].from or not run.closed else stop[0] + run.length
				if station < part.from or (station >= part.to and not (index == parts.size() - 1 and station <= part.to + 1.0)):
					continue
				# Its middle at the stop (or its island: _with_halts).
				var at: float = Routes.project(step.track.points, Routes.sample(run.points, stop[0]).point) + plan.length * 0.5 - CAR_FRONT
				if index == 0 and ends_line_before(runs, run_id) and stop[0] < 1.0:
					step.from = minf(line_up, at) # sets off from its first stop
				step.stops.append(clampf(at, step.from, maxf(step.from, line_up if step.ending == GO else step.track.length - 0.5)))
			step.stops.sort()
			if step.ending != GO and not step.stops.is_empty():
				if ends_line or step.stops[-1] > step.to:
					step.to = step.stops[-1]
			if not rail.is_empty():
				var near: float = last.rail_to if last != null and last.run == run_id else 0.0
				step.rail_from = Routes.project(rail.points, Routes.sample(step.track.points, step.from).point, maxf(near, step.a * scale - 60.0), step.a * scale + 60.0)
				if step.from > 0.0 and not ends_line_before(runs, run_id):
					step.rail_from = minf(plan.length - CAR_FRONT, rail.length)
				step.rail_to = Routes.project(rail.points, Routes.sample(step.track.points, step.to).point, maxf(step.rail_from, step.b * scale - 60.0), maxf(step.rail_from, step.b * scale + 60.0))
				if step.ending == TURN:
					step.rail_to = maxf(step.rail_from, rail.length - CAR_FRONT)
			plan.steps.append(step)
			last = step
	if not plan.rails.is_empty():
		for index in range(plan.steps.size()):
			_find_zones(plan, index)
	return plan


## A run with its stops ([station, stop index]) moved to where it halts: at
## a stop's island where that stands against a junction (halts).
func _with_halts(line: Dictionary, run: Dictionary) -> Dictionary:
	var ids: Array = line.get("stop_ids", [])
	if halts.is_empty() or ids.is_empty():
		return run
	var stops: Array = []
	for stop in run.stops:
		var station: float = stop[0]
		if int(stop[1]) < ids.size():
			var here: Dictionary = Routes.sample(run.points, station)
			for halt in halts.get(int(ids[int(stop[1])]), []):
				if Vector2(here.direction).dot(halt[1]) > 0.7:
					station = clampf(Routes.project(run.points, halt[0], station - 250.0, station + 250.0), 0.0, float(run.length))
					break
		stops.append([station, stop[1]])
	stops.sort()
	var moved: Dictionary = run.duplicate()
	moved.stops = stops
	return moved


## Whether a bus halts at a tram's island on this part of its run (islands).
func _halts_at_island(run: Dictionary, part: Dictionary, last: bool, first_from: float) -> bool:
	if islands.is_empty():
		return false
	for stop in run.stops:
		var station: float = stop[0] if stop[0] >= first_from or not run.closed else stop[0] + run.length
		if station < part.from or (station >= part.to and not (last and station <= part.to + 1.0)):
			continue
		var here: Dictionary = Routes.sample(run.points, stop[0])
		for island in islands:
			if here.point.distance_to(island[0]) < 4.0 and here.direction.dot(island[1]) > 0.7:
				return true
	return false


## The stretches of other lanes a tram is drawn across by a terminus, while on a
## step (and the curve after it), where its rails cross over to the platform's
## track: its whole body, along the rails, as place() puts it. (Elsewhere the
## rails keep to its lane but for a metre or two in corners.)
func _find_zones(plan: Plan, index: int) -> void:
	var lanes = layer.lanes
	var count: int = plan.steps.size()
	var step: Step = plan.steps[index]
	if step.ending != TURN and plan.steps[posmod(index - 1, count)].ending != TURN:
		return
	var rail: Dictionary = plan.rails[step.run]
	var next: Step = plan.steps[(index + 1) % count]
	var first: float = step.rail_from
	var last: float = step.rail_to
	if step.ending == GO and next.run == step.run:
		last = next.rail_from + (rail.length if next.rail_from < step.rail_to - 1.0 and rail.closed else 0.0)
	if rail.closed and first < plan.length:
		first += rail.length
		last += rail.length if last < plan.length else 0.0
	# Its lanes: this one, and those it drives on from or into without turning
	# back (where its tail or front is, as the cars behind it know).
	var before: Step = plan.steps[posmod(index - 1, count)]
	var own: Array = [step.track]
	if step.ending == GO:
		own.append_array([lanes.curve(step.track, next.track), next.track])
	if before.ending == GO:
		own.append_array([lanes.curve(before.track, step.track), before.track])
	var others: Array = []
	for offset in [-1, 0, 1]:
		var other: Step = plan.steps[posmod(index + offset, count)]
		for way in [other.track.way, other.track.way ^ 1]:
			for track in lanes.way_tracks[way]:
				if not others.has(track):
					others.append(track)
		# The junctions at either end too: a tip may reach into one.
		for node in [lanes.way_from[other.track.way], lanes.way_to[other.track.way]]:
			for curve in lanes.node_curves[node]:
				if not others.has(curve):
					others.append(curve)
	others = others.filter(func(track) -> bool: return not own.has(track))
	own = own.filter(func(track) -> bool: return track != null)
	var found: Dictionary = {}
	var at: float = first - plan.length + CAR_FRONT
	while at <= last + CAR_FRONT:
		var point: Vector2 = Routes.sample(rail.points, at).point
		at += 1.0
		if at - 1.0 > TIP_REACH_M and at - 1.0 < rail.length - TIP_REACH_M:
			continue
		var off := INF
		for track in own:
			off = minf(off, point.distance_to(Routes.sample(track.points, Routes.project(track.points, point)).point))
		if off < 0.8:
			continue # where it is driving
		for track in others:
			var s: float = Routes.project(track.points, point)
			if s > 0.0 and s < track.length and point.distance_to(Routes.sample(track.points, s).point) < ZONE_SIDE_M:
				var span: Vector3 = found.get(track, Vector3(s, s, 0.0))
				# Its tail is clear of it when its front is a length further on.
				found[track] = Vector3(minf(span.x, s), maxf(span.y, s), at - 1.0 + plan.length - CAR_FRONT + ZONE_PAD_M)
	for track in found:
		step.zones.append([track, Vector2(found[track].x - ZONE_PAD_M, found[track].y + ZONE_PAD_M), found[track].z])


## Where on its rails a tram's front is, on a step's lane at `s`, as place().
static func _front_rail(plan: Plan, step: Step, s: float) -> float:
	var at: float = lerpf(step.rail_from, step.rail_to, clampf((s - step.from) / maxf(0.1, step.to - step.from), 0.0, 1.0))
	if plan.rails[step.run].closed and at < plan.length:
		at += plan.rails[step.run].length
	return at


## Lets go of the stretches of this step its tail has left.
func _shed(ride: Ride, s: float) -> void:
	var step: Step = ride.plan.steps[ride.step]
	if step.zones.is_empty() or ride.claimed.is_empty():
		return
	var at: float = _front_rail(ride.plan, step, s)
	var needed: Dictionary = {}
	for zone in zones_for(ride.plan, ride.step):
		if zone[2] >= at or not step.zones.has(zone):
			needed[zone[0]] = true
	for track in ride.claimed.duplicate():
		if not needed.has(track):
			if track.zone_owner == ride.number:
				track.zone_owner = -1
			ride.claimed.erase(track)


## The stretches a tram needs on a step: by a turn-back, those on the way back
## too, so cars do not queue behind it where it will swing out.
func zones_for(plan: Plan, step_id: int) -> Array:
	var step: Step = plan.steps[step_id]
	if step.ending != TURN:
		return step.zones
	return step.zones + plan.steps[(step_id + 1) % plan.steps.size()].zones


## Whether a tram may go on into a step: the stretches it will be drawn across
## are its own, or are clear and now made so. `insist`: cars standing there
## leave.
func claim(ride: Ride, step_id: int, insist: bool = false) -> bool:
	var zones: Array = zones_for(ride.plan, step_id)
	var clear := true
	for zone in zones:
		var track = zone[0]
		if zone_of(track) != null and track.zone_owner != ride.number:
			return false
		if track.zone_owner != ride.number and not layer.clear_for(track, zone[1], ride.id, insist):
			clear = false
	if not clear:
		return false
	for zone in zones:
		var track = zone[0]
		if track.zone_owner == ride.number:
			track.zone = Vector2(minf(track.zone.x, zone[1].x), maxf(track.zone.y, zone[1].y))
		else:
			track.zone_owner = ride.number
			track.zone = zone[1]
			ride.claimed.append(track)
	return true


## Lets go of the stretches it no longer needs: all but those of `keep_step`.
func release(ride: Ride, keep_step: int = -1) -> void:
	var keep: Dictionary = {}
	if keep_step >= 0:
		for zone in zones_for(ride.plan, keep_step):
			keep[zone[0]] = zone[1] if not keep.has(zone[0]) else Vector2(minf(keep[zone[0]].x, zone[1].x), maxf(keep[zone[0]].y, zone[1].y))
	for track in ride.claimed.duplicate():
		if track.zone_owner != ride.number:
			ride.claimed.erase(track)
		elif keep.has(track):
			track.zone = keep[track]
		else:
			track.zone_owner = -1
			ride.claimed.erase(track)


## Whether a place on a lane is ahead of the tram that holds a stretch of it,
## in that lane: cars there drive on (where else could they go?).
func ahead_of_owner(track, s: float) -> bool:
	var ride: Ride = rides.get(track.zone_owner)
	return ride != null and ride.id >= 0 and layer.car_track[ride.id] == track and s > layer.car_s[ride.id]


## The stretch of a lane a tram holds; null if none.
func zone_of(track):
	if track.zone_owner < 0:
		return null
	var ride: Ride = rides.get(track.zone_owner)
	if ride == null or ride.id < 0 or not ride.claimed.has(track):
		track.zone_owner = -1
		return null
	return track.zone


## Whether a run sets off from the end of an open line.
static func ends_line_before(runs: Array, run_id: int) -> bool:
	return runs[posmod(run_id - 1, runs.size())].back != runs[run_id].back


## The rails as they are drawn (CityView3D._add_rails), by run; empty if they do
## not turn back where the line does.
func _rails(line: Dictionary, origin_km: Vector2, runs: Array) -> Array:
	var loop: bool = bool(line.get("loop", false))
	var result: Array = []
	for back in ([false] if loop else [false, true]):
		var path: PackedVector2Array = TransitNetwork.rounded_path(line.path_points, TransitNetwork.TRAM, loop).duplicate()
		if loop:
			path.append(path[0])
		if back:
			path.reverse()
		var points := PackedVector2Array()
		for point in TransitNetwork.lane_path(line, path, RAIL_OFFSET_KM, region_ref):
			var at: Vector2 = (point - origin_km) * 1000.0
			if points.is_empty() or points[-1].distance_to(at) > 0.01:
				points.append(at)
		for piece in Routes.split(points, loop):
			var closed: bool = loop and not piece.turned
			var line_points: PackedVector2Array = piece.points
			if closed:
				line_points = line_points.duplicate() # twice round, so a tail can lie across the start
				line_points.append_array(piece.points.slice(1))
			result.append({"points": line_points, "closed": closed, "length": piece.length})
	return result if result.size() == runs.size() else []


# --- Corners --------------------------------------------------------------------------

## The ways vehicles take, for corners(): [[points, length of one stiff part]].
func paths() -> Array:
	if not known_paths.is_empty():
		return known_paths
	var result: Array = []
	for plan in plans.values():
		if plan.tram and not plan.rails.is_empty():
			for rail in plan.rails:
				result.append([rail.points, TRAM_LENGTH / TRAM_SECTIONS])
			continue
		var points := PackedVector2Array()
		for step_id in range(plan.steps.size()):
			var step: Step = plan.steps[step_id]
			points.append_array(step.track.points)
			var next: Step = plan.steps[(step_id + 1) % plan.steps.size()]
			if step.ending == GO:
				points.append_array(layer.lanes.curve(step.track, next.track).points)
				if step_id < plan.steps.size() - 1:
					continue
				points.append_array(next.track.points) # over the start
			result.append([points, plan.length / (TRAM_SECTIONS if plan.tram else 1)])
			points = PackedVector2Array()
	known_paths = result
	return result


## What vehicles sweep over where they turn, cutting the corner: four-cornered
## pieces, `margin` metres wider than they are. Straight ahead they keep to
## their lane. Static, for workers.
static func corners(ways: Array, margin: float) -> Array:
	var result: Array = []
	var seen: Dictionary = {}
	for way in ways:
		var points := PackedVector2Array()
		var along := PackedFloat32Array()
		for point in way[0]:
			if points.is_empty() or points[-1].distance_to(point) > 0.01:
				along.append(0.0 if points.is_empty() else along[-1] + points[-1].distance_to(point))
				points.append(point)
		if points.size() < 3:
			continue
		var ahead := 1
		var behind := 1
		var station: float = way[1]
		while station < along[-1]:
			while along[ahead] < station:
				ahead += 1
			while along[behind] < station - way[1]:
				behind += 1
			# On one straight stretch from end to end?
			if ahead != behind:
				var front: Vector2 = points[ahead - 1].lerp(points[ahead], (station - along[ahead - 1]) / (along[ahead] - along[ahead - 1]))
				var rear: Vector2 = points[behind - 1].lerp(points[behind], (station - way[1] - along[behind - 1]) / (along[behind] - along[behind - 1]))
				var body: Vector2 = (front - rear).normalized()
				var off := 0.0
				for index in range(behind, ahead):
					off = maxf(off, absf(body.cross(points[index] - rear)))
				var place := Vector4i(roundi(front.x), roundi(front.y), roundi(rear.x), roundi(rear.y))
				if off > 0.1 and not seen.has(place):
					seen[place] = true
					var side := Vector2(-body.y, body.x) * (HALF_WIDTH + margin)
					var end: Vector2 = body * margin
					result.append(PackedVector2Array([rear - end - side, front + end - side, front + end + side, rear - end + side]))
			station += 1.0
	return result


# --- On the street ------------------------------------------------------------------

## Vehicles due on the street set off; on an empty street (`first`) at once.
func set_off(delta: float, first: bool = false) -> void:
	for number in rides.keys():
		var ride: Ride = rides[number]
		if ride.id < 0 and ride.retired:
			rides.erase(number)
			continue
		if ride.id >= 0 or (layer.now < ride.until and not first):
			continue
		var step: Step = ride.plan.steps[ride.step]
		var s: float = step.from if ride.place < 0.0 else ride.place
		ride.waited += delta
		var clear: bool = _room(ride, step, s, ride.waited > PATIENCE_SECONDS, first)
		while not clear and s > step.from and (first or ride.waited > PATIENCE_SECONDS * 4.0):
			# Another bus stands there: further back.
			s = maxf(step.from, s - 15.0)
			clear = _room(ride, step, s, true, first)
		if clear and claim(ride, ride.step, ride.waited > PATIENCE_SECONDS):
			_enter(ride, step, s)


## Whether there is room at a place; `insist`: cars in the way leave, `first`: at
## once.
func _room(ride: Ride, step: Step, s: float, insist: bool, first: bool = false) -> bool:
	var tail: float = ride.plan.length - CAR_FRONT
	var clear := true
	for other in step.track.cars.duplicate():
		if other == ride.id:
			continue
		var at: float = layer.car_s[other]
		if at - layer.room(other) < s and s - tail - layer.CLOSE_M < at:
			if first and layer.car_ride[other] < 0:
				layer._remove_car(step.track, other)
				continue
			clear = false
			if insist and layer.car_ride[other] < 0:
				layer.car_leaving[other] = 1
	return clear


func _enter(ride: Ride, step: Step, s: float) -> void:
	var at := 0
	while at < step.track.cars.size() and layer.car_s[step.track.cars[at]] > s:
		at += 1
	ride.id = layer.add_ride(step.track, s, at, ride.number, ride.plan.length - CAR_FRONT)
	ride.place = -1.0
	ride.until = -1.0
	ride.waited = 0.0
	ride.trail = []


## Off the street, remembering the place.
func _take_off(ride: Ride) -> void:
	if ride.id < 0:
		return
	var step: Step = ride.plan.steps[ride.step]
	var track = layer.car_track[ride.id]
	ride.place = layer.car_s[ride.id] if track == step.track else step.to
	release(ride)
	layer.remove_ride(track, ride.id)
	ride.id = -1
	ride.until = -1.0
	ride.trail = []


## All of them, before the lanes change or the cars are cleared.
func recall() -> void:
	for ride in rides.values():
		_take_off(ride)


## The place a vehicle may not pass for now (its next stop, where it turns
## back); INF if none; -INF: it is gone from this lane.
func hold(ride: Ride, s: float, speed: float) -> float:
	var step: Step = ride.plan.steps[ride.step]
	_shed(ride, s)
	while ride.stop < step.stops.size():
		var stop: float = step.stops[ride.stop]
		if ride.until < 0.0 and speed < 0.4 and stop - s < 0.7:
			ride.until = layer.now + layer.rng.randf_range(STOP_SECONDS.x, STOP_SECONDS.y)
		if ride.until < 0.0 or layer.now < ride.until:
			return maxf(stop, s)
		ride.until = -1.0
		if ride.retired:
			layer.car_leaving[ride.id] = 1
			return s
		ride.stop += 1
	if step.ending == GO:
		return INF
	if step.to - s > 0.7 or speed > 0.4:
		return maxf(step.to, s)
	if step.ending == FADE:
		layer.car_leaving[ride.id] = 1
		return s
	# The other way: what was its tail is its front.
	var next_id: int = (ride.step + 1) % ride.plan.steps.size()
	var next: Step = ride.plan.steps[next_id]
	ride.waited += 0.02
	if not _room(ride, next, next.from, ride.waited > 1.0) or not claim(ride, next_id, ride.waited > 1.0):
		return s
	layer.remove_ride(step.track, ride.id)
	ride.step = next_id
	release(ride, next_id)
	ride.stop = 0
	_enter(ride, next, next.from)
	layer.car_size[ride.id] = 1.0
	return -INF


## The curve into the line's next lane; null where it turns back.
func way_on(ride: Ride):
	var step: Step = ride.plan.steps[ride.step]
	return null if step.ending != GO else layer.lanes.curve(step.track, ride.plan.steps[(ride.step + 1) % ride.plan.steps.size()].track)


## Drove from one lane or curve into the next.
func moved(ride: Ride, from, over: float) -> void:
	from.tail = ride.number
	from.tail_odo = ride.odo - over
	ride.trail.push_front(from)
	if ride.trail.size() > 8:
		ride.trail.pop_back()
	if from.target != null:
		ride.step = (ride.step + 1) % ride.plan.steps.size()
		ride.stop = 0
		ride.until = -1.0
		release(ride, ride.step)


## Faded out: at the end of the line, or for good.
func gone(ride: Ride) -> void:
	release(ride)
	ride.id = -1
	ride.trail = []
	if ride.retired:
		rides.erase(ride.number)
		return
	ride.step = (ride.step + 1) % ride.plan.steps.size()
	ride.stop = 0
	ride.place = -1.0
	ride.until = layer.now + LAYOVER_SECONDS


## How far a lane's last long vehicle still sticks out behind its end (metres);
## 0 when it is clear.
func tail_on(track) -> float:
	if track.tail < 0:
		return 0.0
	var ride: Ride = rides.get(track.tail)
	if ride != null and ride.id >= 0 and ride.trail.has(track):
		var left: float = ride.plan.length - CAR_FRONT - (ride.odo - track.tail_odo)
		if left > 0.0:
			return left
	track.tail = -1
	return 0.0


# --- Drawing ------------------------------------------------------------------------

func draw() -> void:
	var bus_at: Array = []
	var tram_at: Array = []
	for ride in rides.values():
		if ride.id < 0:
			continue
		var sections: int = TRAM_SECTIONS if ride.plan.tram else 1
		var each: float = ride.plan.length / sections
		for index in range(sections):
			var front: Vector2 = place(ride, each * index)
			var rear: Vector2 = place(ride, each * (index + 1))
			(tram_at if ride.plan.tram else bus_at).append([front, rear, layer.car_size[ride.id], ride.plan.color])
	_fill(buses.multimesh, bus_at)
	_fill(trams.multimesh, tram_at)


func _fill(mesh: MultiMesh, bodies: Array) -> void:
	if mesh.instance_count < bodies.size():
		mesh.instance_count = maxi(16, nearest_po2(bodies.size()))
	for index in range(bodies.size()):
		var body: Array = bodies[index]
		var along: Vector2 = (body[0] - body[1]).normalized() * maxf(0.01, body[2])
		var middle: Vector2 = (body[0] + body[1]) * 0.5
		mesh.set_instance_transform(index, Transform3D(Basis(Vector3(along.x, 0.0, along.y), Vector3(0.0, maxf(0.01, body[2]), 0.0), Vector3(-along.y, 0.0, along.x)), Vector3(middle.x, HEIGHT, middle.y)))
		mesh.set_instance_color(index, body[3])
	mesh.visible_instance_count = bodies.size()


## A point of a vehicle's middle line, `behind` metres from its front.
func place(ride: Ride, behind: float) -> Vector2:
	var track = layer.car_track[ride.id]
	var s: float = layer.car_s[ride.id]
	var back: float = behind - CAR_FRONT
	if not ride.plan.rails.is_empty():
		var step: Step = ride.plan.steps[ride.step]
		var rail: Dictionary = ride.plan.rails[step.run]
		var at: float
		if track.target == null:
			at = lerpf(step.rail_from, step.rail_to, clampf((s - step.from) / maxf(0.1, step.to - step.from), 0.0, 1.0))
		else:
			var next: Step = ride.plan.steps[(ride.step + 1) % ride.plan.steps.size()]
			var entry: float = next.rail_from + (rail.length if next.rail_from < step.rail_to - 1.0 and rail.closed else 0.0)
			at = lerpf(step.rail_to, entry, clampf(s / track.length, 0.0, 1.0))
		if rail.closed and at < ride.plan.length:
			at += rail.length
		return Routes.sample(rail.points, at - back).point
	if back <= s:
		if s - back > track.length and track.target == null and layer.car_decided[ride.id] == 1 and layer.car_next[ride.id] != null:
			return Routes.sample(layer.car_next[ride.id].points, s - back - track.length).point
		if s - back > track.length and track.target != null:
			return Routes.sample(track.target.points, s - back - track.length).point
		return Routes.sample(track.points, s - back).point
	var left: float = back - s
	for earlier in ride.trail:
		if left <= earlier.length:
			return Routes.sample(earlier.points, earlier.length - left).point
		left -= earlier.length
	var first = ride.trail[-1] if not ride.trail.is_empty() else track
	return Routes.sample(first.points, -left).point


## A bus, or a section of a tram, along +x: body in the line's colour, a band of
## dark windows, a pale roof.
static func _body_mesh(length: float, width: float, height: float) -> ArrayMesh:
	var layer_script = load("res://scripts/ui/traffic_layer.gd")
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	var x: float = length * 0.5
	var z: float = width * 0.5
	layer_script._box(tool, Vector3(-x, 0.3, -z), Vector3(x, height * 0.45, z), 0.0, Color.WHITE)
	layer_script._box(tool, Vector3(-x + 0.05, height * 0.45, -z + 0.05), Vector3(x - 0.05, height * 0.8, z - 0.05), 0.0, Color(0.16, 0.18, 0.21))
	layer_script._box(tool, Vector3(-x, height * 0.8, -z), Vector3(x, height, z), 0.0, Color.WHITE)
	layer_script._box(tool, Vector3(-x * 0.55, height, -z * 0.55), Vector3(x * 0.55, height + 0.22, z * 0.55), 0.0, Color(0.78, 0.8, 0.82))
	for wheel in [-x * 0.62, x * 0.62]:
		layer_script._box(tool, Vector3(wheel - 0.5, 0.0, -z - 0.02), Vector3(wheel + 0.5, 0.7, z + 0.02), 0.0, Color(0.12, 0.12, 0.13))
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.vertex_color_is_srgb = true
	material.roughness = 0.55
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	tool.set_material(material)
	return tool.commit()
