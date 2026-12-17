extends RefCounted
## How long bus and tram lines take: driving at the speed of their streets, a
## halt at every stop and the same waits at signs and lights as cars have
## (JunctionDelays). Roads crowded at the peak slow the driving.
##
## Kept on the region until streets, controls or lines change.

const Routes = preload("res://scripts/simulation/transit_routes.gd")
const Delays = preload("res://scripts/simulation/junction_delays.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")

const CACHE := "transit_times" # region meta
const LAYOVER_MINUTES := 3.0 # at each end of a line that runs back and forth
const NO_STREET_KMH := 25.0


## {out, back: minutes from the first stop to each stop going out, and from the
## last one coming back (a loop: only out); drive: minutes driving one round;
## still: minutes at stops, signs and lights one round; round: both together}.
## Metro: {}.
static func of(region, line: Dictionary) -> Dictionary:
	if line.mode == TransitNetwork.METRO or not line.has("path_points") or line.path_points.size() < 2:
		return {}
	var surveyed: Dictionary = Delays.survey(region)
	var cached: Dictionary = region.get_meta(CACHE) if region.has_meta(CACHE) else {}
	if cached.get("key", 0) != surveyed.key:
		cached = {"key": surveyed.key, "lines": {}}
	var key: int = hash([line.mode, line.path_points, line.stop_offsets_km, line.get("loop", false), int(line.city_id)])
	if cached.lines.has(key):
		return cached.lines[key]
	var result: Dictionary = _time(region, line, surveyed)
	# Replaced, not edited: workers may be reading it.
	var lines: Dictionary = cached.lines.duplicate() if cached.lines.size() < 200 else {}
	lines[key] = result
	region.set_meta(CACHE, {"key": surveyed.key, "lines": lines})
	return result


static func _time(region, line: Dictionary, surveyed: Dictionary) -> Dictionary:
	var mode: Dictionary = TransitNetwork.MODES[line.mode]
	var origin: Vector2 = region.cities[int(line.city_id)].center_km if int(line.city_id) >= 0 else line.path_points[0]
	var known: Array = surveyed.cities.get(int(line.city_id), [])
	var lanes = known[2] if not known.is_empty() else null
	var result := {"drive": 0.0, "still": 0.0, "own": 0.0, "matched": true}
	var own_kind: String = "tram" if line.mode == TransitNetwork.TRAM else "bus"
	var own := 0.0 # minutes driving in lanes of its own
	var rows: Array = []
	var back := false
	var clock := Vector2.ZERO # driving, standing still
	var total := Vector2.ZERO
	var row: Array = []
	row.resize(line.stop_points.size())
	row.fill(Vector2.ZERO)
	for run in Routes.runs(line, origin):
		var steps: Array = Routes.follow(lanes, run) if lanes != null else []
		if steps.is_empty():
			result.matched = false
			steps = [{"way": -1, "from": 0.0, "to": run.length}]
		if run.back and not back:
			back = true
			rows.append(row.duplicate())
			total = clock
			clock = Vector2.ZERO
		for step in steps:
			var pace: float = (lanes.way_speed[step.way] if step.way >= 0 else NO_STREET_KMH / 3.6) * mode.street_pace * 60.0 # metres a minute
			for stop in run.stops:
				# A closed run's last way goes on over the start.
				var at: float = stop[0] if stop[0] >= steps[0].from or not run.closed else stop[0] + run.length
				if at >= step.from and (at < step.to or (step == steps[-1] and at <= step.to + 0.01)):
					row[stop[1]] = clock + Vector2((at - step.from) / pace, 0.0)
					clock.y += mode.stop_seconds / 60.0
			clock.x += (step.to - step.from) / pace
			if step.way >= 0 and lanes.transit_track(step.way, own_kind) != null:
				own += (step.to - step.from) / pace
			if step.way >= 0 and (run.closed or step != steps[-1]):
				clock.y += Delays.usual_seconds(lanes, step.way) / 60.0
	rows.append(row)
	result.drive = total.x + clock.x
	result.still = total.y + clock.y
	result.own = own
	result["rows"] = rows
	return result


## How much longer driving takes in today's traffic. Driving in lanes of its
## own (bus lanes, tram tracks of a section) is not held up.
static func crowding(region, line: Dictionary) -> float:
	var mode: Dictionary = TransitNetwork.MODES[line.mode]
	var shared := 1.0
	var times: Dictionary = of(region, line) if line.mode != TransitNetwork.METRO and line.has("path_points") and line.path_points.size() >= 2 else {}
	if float(times.get("drive", 0.0)) > 0.0:
		shared = clampf(1.0 - float(times.get("own", 0.0)) / float(times.drive), 0.0, 1.0)
	return 1.0 + mode.congestion * shared * maxf(0.0, TransitNetwork.road_use(region, int(line.city_id)) - TransitNetwork.CONGESTION_FREE_USE)


## Minutes for a whole round, layovers included.
static func round_minutes(region, line: Dictionary) -> float:
	var times: Dictionary = of(region, line)
	return times.drive * crowding(region, line) + times.still + (0.0 if bool(line.get("loop", false)) else 2.0 * LAYOVER_MINUTES)


## Minutes on board between two stops.
static func ride(times: Dictionary, slower: float, loop: bool, board: int, alight: int) -> float:
	if loop:
		var on: Vector2 = times.rows[0][alight] - times.rows[0][board]
		var way: float = absf(on.x * slower + on.y)
		return minf(way, times.drive * slower + times.still - way)
	var row: Array = times.rows[0] if alight > board else times.rows[1]
	var on: Vector2 = row[alight] - row[board]
	return on.x * slower + on.y
