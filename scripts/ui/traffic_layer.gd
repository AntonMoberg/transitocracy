extends MultiMeshInstance3D
## Animated cars in the City view, as many as the simulation has: each street
## carries its simulated cars per hour at its free speed, plus its queue. Only a
## picture: the simulation never reads the cars back.
##
## Cars have no trips. At each junction a car picks its way out by the simulated
## flows (TrafficLanes.turns); where more cars leave a junction than reach it,
## trips start, and the other way round they end. Cars drive at street speed
## whatever the game speed (a minute of game time is not a minute of driving);
## the counts follow the clock.
##
## At junctions cars follow the signs and lights (TrafficLanes.way_control):
## they stop at a red light or stop sign, give way to the bigger road and to
## oncoming traffic when turning left, and take turns at all-way stops. A car
## that may go is committed (car_go) and the others keep out of its path.
##
## Where the simulation has a queue, the street's end lets cars through only at
## the simulated rate, so cars stand in line; a queue longer than its street
## carries on into the streets that feed it.

const Lanes = preload("res://scripts/simulation/traffic_lanes.gd")
const LocalTraffic = preload("res://scripts/simulation/local_street_traffic.gd")
const Junctions = preload("res://scripts/simulation/junction_types.gd")

const MAX_CARS := 2000
const SHOW_WITHIN_M := 3000.0 # camera distance; cars are specks beyond
const SPACING_M := 7.0 # centre to centre in a standing queue
const GAP_SECONDS := 5.0 # room a car wants in the traffic it gives way to...
const SHORT_GAP_SECONDS := 2.5 # ... and what it makes do with after half a minute
const COMFORT_BRAKING := 2.45
const ACCELERATION := 2.5
const BRAKING := 3.5
const FADE_SECONDS := 0.5
const REFRESH_SECONDS := 0.5
const REFRESH_BUDGET_USEC := 800
const ROAD_HEIGHT := 0.16
## Mostly white, greys and black, as on real streets.
const COLORS := [Color("f4f4f1"), Color("f4f4f1"), Color("d5d9dc"), Color("d5d9dc"), Color("8d969c"), Color("8d969c"), Color("3f474d"), Color("3f474d"), Color("3f474d"), Color("b5483f"), Color("3f6f9e"), Color("5d7f63"), Color("d8b25a")]

var region
## (link index, link) -> Vector4(served x, served y, queue x, queue y); x is INF
## without data. The map's _road_sample in the game.
var road_sample: Callable
var local_districts: Dictionary = {}
var lanes # TrafficLanes
var rng := RandomNumberGenerator.new()

var build_thread: Thread
var build_key := 0
var wanted_key := 0
var choices_key := 0

# Per way, from the simulation.
var flow := PackedFloat32Array()
var queue := PackedFloat32Array() # cars standing, after spilling back
var raw_queue := PackedFloat32Array()
var next_release := PackedFloat32Array()
var way_count := PackedInt32Array()
# Per node: turn rows, the flows they were made for, and trips starting per second.
var node_turns: Array = []
var node_flows: Array = []
var node_starts := PackedFloat32Array()
var starts_total := 0.0
var refresh_cursor := -1 # -1 idle; sources, then nodes
var refresh_wait := 0.0
var fresh := false # a refresh completed since the cars were cleared
var now := 0.0

# Per car; freed ids are reused.
var car_track: Array = []
var car_next: Array = [] # the Track after this one, null: ends its trip there
var car_decided := PackedByteArray()
var car_s := PackedFloat32Array()
var car_speed := PackedFloat32Array()
var car_pace := PackedFloat32Array()
var car_size := PackedFloat32Array() # grows in, shrinks out
var car_leaving := PackedByteArray()
var car_wait := PackedFloat32Array()
var car_go := PackedByteArray() # cleared to enter the junction ahead
var car_halted := PackedFloat32Array() # when it came to a stop at the line; -1 not yet
var car_color := PackedInt32Array()
var free_ids: Array[int] = []
var count := 0
var active: Array = [] # Tracks with cars
var buffer := PackedFloat32Array()
var last_step_usec := 0


func _init() -> void:
	name = "Cars"
	multimesh = MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.use_colors = true
	multimesh.mesh = car_mesh()
	custom_aabb = AABB(Vector3(-50000, -10, -50000), Vector3(100000, 100, 100000))


func _exit_tree() -> void:
	_finish_build(true)


## Follow a city's streets: rebuilds the lanes on a worker when `key` changes.
func sync_streets(new_region, city_id: int, reach: Rect2, origin_km: Vector2, key: int) -> void:
	region = new_region
	if build_thread != null and not build_thread.is_alive():
		_finish_build(false)
	if lanes != null:
		var choices: int = hash([lanes.get_instance_id(), region.junction_control_revision, region.junction_controls.size()])
		if choices != choices_key:
			choices_key = choices
			lanes.apply_choices(region.junction_controls, origin_km)
	if key == wanted_key or build_thread != null:
		return
	wanted_key = key
	build_key = key
	build_thread = Thread.new()
	build_thread.start(Lanes.build.bind(Lanes.collect(region, city_id, reach), origin_km, Junctions.busy_cells(region, region.cities[city_id]["neighborhood_ids"])), Thread.PRIORITY_LOW)


func _finish_build(discard: bool) -> void:
	if build_thread == null:
		return
	var built = build_thread.wait_to_finish()
	build_thread = null
	if not discard:
		set_lanes(built)


## Drive on new lanes; cars on streets that did not change stay where they are.
func set_lanes(new_lanes) -> void:
	var staying: Dictionary = {}
	for track in active:
		if track.target == null:
			staying[track.key] = track
	lanes = new_lanes
	active = []
	var ways: int = lanes.way_from.size()
	way_count = PackedInt32Array()
	for field in [flow, queue, raw_queue, next_release]:
		field.clear()
	way_count.resize(ways)
	flow.resize(ways)
	queue.resize(ways)
	raw_queue.resize(ways)
	next_release.resize(ways)
	var kept: Dictionary = {}
	for tracks in lanes.way_tracks:
		for track in tracks:
			var old = staying.get(track.key)
			if old == null or absf(old.length - track.length) > 1.0:
				continue
			for id in old.cars:
				car_track[id] = track
				car_decided[id] = 0
				car_next[id] = null
				car_go[id] = 0
				car_halted[id] = -1.0
				kept[id] = true
				track.cars.append(id)
				way_count[track.way] += 1
			_activate(track)
	for id in range(car_track.size()):
		if car_track[id] != null and not kept.has(id):
			car_track[id] = null
			car_next[id] = null
			free_ids.append(id)
			count -= 1
	var nodes: int = lanes.node_points.size()
	node_turns = []
	node_turns.resize(nodes)
	node_flows = []
	node_flows.resize(nodes)
	node_starts = PackedFloat32Array()
	node_starts.resize(nodes)
	starts_total = 0.0
	refresh_cursor = 0
	fresh = false


func clear_cars() -> void:
	for track in active:
		track.cars.clear()
		track.active = false
	active.clear()
	way_count.fill(0)
	car_track.clear()
	car_next.clear()
	free_ids.clear()
	for field in [car_decided, car_s, car_speed, car_pace, car_size, car_leaving, car_wait, car_go, car_halted, car_color]:
		field.clear()
	count = 0
	fresh = false
	refresh_wait = 0.0


## One frame. `delta` 0 (paused) still fills in and corrects the picture.
func advance(delta: float) -> void:
	if lanes == null or region == null:
		return
	var started: int = Time.get_ticks_usec()
	_refresh(delta, started + REFRESH_BUDGET_USEC)
	if fresh:
		var remaining: float = minf(delta, 0.1)
		now += remaining
		_start_trips(remaining)
		_drive(remaining)
	_draw_cars()
	last_step_usec = Time.get_ticks_usec() - started


# --- Counts from the simulation -------------------------------------------------

func _refresh(delta: float, deadline: int) -> void:
	refresh_wait -= delta
	if refresh_cursor < 0:
		if refresh_wait > 0.0 or (delta <= 0.0 and fresh):
			return
		refresh_cursor = 0
	var ways: int = lanes.way_from.size()
	var nodes: int = lanes.node_points.size()
	while refresh_cursor < ways:
		_read_street(refresh_cursor)
		refresh_cursor += 2
		if fresh and Time.get_ticks_usec() > deadline:
			return
	while refresh_cursor < ways + nodes:
		_read_node(refresh_cursor - ways)
		refresh_cursor += 1
		if fresh and Time.get_ticks_usec() > deadline:
			return
	if fresh and Time.get_ticks_usec() > deadline - REFRESH_BUDGET_USEC / 2:
		return # the recount takes a frame of its own
	refresh_cursor = -1
	refresh_wait = REFRESH_SECONDS
	_spill_queues()
	_correct_counts(not fresh and count == 0) # new lanes keep their cars
	fresh = true


func _read_street(way: int) -> void:
	var source: Array = lanes.sources[lanes.way_source[way]]
	var sample := Vector4.ZERO
	if source[0] == 0:
		var index: int = source[1]
		if index < region.road_links.size() and region.road_links[index].id == source[2]:
			sample = road_sample.call(index, region.road_links[index])
			if not is_finite(sample.x):
				sample = Vector4.ZERO
	else:
		var record: Dictionary = local_districts.get(source[1], {})
		if not record.is_empty() and int(source[2]) < record.queues.size():
			var rate: Vector2 = LocalTraffic.edge_rate(record, source[2])
			var standing: Vector2 = record.queues[source[2]]
			sample = Vector4(minf(rate.x, record.capacity), minf(rate.y, record.capacity), standing.x, standing.y)
	for direction in range(2):
		flow[way + direction] = maxf(0.0, sample[direction])
		# A road split at junctions has one queue, at its far end.
		var node: int = lanes.way_to[way + direction]
		var last := true
		for other in lanes.node_out[node]:
			if other != way + direction and other % 2 == direction and lanes.way_source[other] == lanes.way_source[way]:
				last = false
		raw_queue[way + direction] = maxf(0.0, sample[2 + direction]) if last else 0.0


func _read_node(node: int) -> void:
	var flows := PackedFloat32Array()
	for way in lanes.node_in[node]:
		flows.append(flow[way])
	for way in lanes.node_out[node]:
		flows.append(flow[way])
	if node_flows[node] == flows:
		return
	node_flows[node] = flows
	var rows: Array = lanes.turns(node, flow)
	node_turns[node] = rows
	var starts := 0.0
	for value in rows[-1]:
		starts += value / 3600.0
	starts_total += starts - node_starts[node]
	node_starts[node] = starts


func _storage(way: int) -> float:
	var result := 0.0
	for track in lanes.way_tracks[way]:
		result += floorf(track.length / SPACING_M) + 1.0
	return result


## A queue longer than its street stands in the streets feeding it.
func _spill_queues() -> void:
	queue = raw_queue.duplicate()
	var open: Array = []
	for way in range(queue.size()):
		if queue[way] > 0.5:
			open.append(way)
	var steps := 0
	while not open.is_empty() and steps < 400:
		steps += 1
		var way: int = open.pop_front()
		var room: float = _storage(way)
		var excess: float = queue[way] - room
		if excess < 0.5:
			continue
		queue[way] = room
		var node: int = lanes.way_from[way]
		var rows: Array = node_turns[node]
		var column: int = lanes.node_out[node].find(way)
		var feeding := 0.0
		for row in range(rows.size() - 1):
			feeding += rows[row][column]
		if feeding <= 0.0:
			continue
		for row in range(rows.size() - 1):
			var share: float = excess * rows[row][column] / feeding
			if share > 0.5:
				var upstream: int = lanes.node_in[node][row]
				queue[upstream] += share
				open.append(upstream)


## Cars on a way: those driving along it or waiting their turn at its end,
## and its queue.
func expected(way: int) -> float:
	if flow[way] <= 0.0 and queue[way] <= 0.0:
		return 0.0
	var seconds: float = lanes.way_length[way] / lanes.way_speed[way] + _wait(way)
	return minf(_storage(way), flow[way] / 3600.0 * seconds + queue[way])


## Seconds the cars through a junction wait there on average, in the traffic of
## the moment; -1 without any.
func node_wait(node: int) -> float:
	var cars := 0.0
	var seconds := 0.0
	for way in lanes.node_in[node]:
		cars += flow[way]
		seconds += flow[way] * _wait(way)
	return seconds / cars if cars > 0.0 else -1.0


## Seconds a car waits at the end of a way.
func _wait(way: int) -> float:
	var traffic := 0.0
	for rival in lanes.rivals(way):
		traffic += flow[rival]
	return Lanes.wait_seconds(lanes.way_control[way], lanes.way_phase[way], traffic)


func expected_total() -> float:
	var result := 0.0
	for way in range(flow.size()):
		result += expected(way)
	return result


## Flows keep the counts right by themselves; this catches up when the clock
## outruns the cars (fast game speeds, a jump in time) and fills queues.
func _correct_counts(everything: bool) -> void:
	var targets := PackedFloat32Array()
	targets.resize(flow.size())
	var total := 0.0
	for way in range(targets.size()):
		targets[way] = expected(way)
		total += targets[way]
	var scale: float = minf(1.0, MAX_CARS / maxf(1.0, total))
	var missing: Array = []
	var missing_sum := 0.0
	var surplus: Array = []
	var free_total := 0.0
	var free_count := 0
	for way in range(targets.size()):
		var target: float = targets[way] * scale
		if everything:
			for _car in range(_poisson(target) if queue[way] < 0.5 else roundi(target)):
				_place(way, queue[way] >= 0.5)
			continue
		if queue[way] >= 0.5:
			for _car in range(mini(6, roundi(target) - way_count[way])):
				_place(way, true)
			continue
		free_total += target
		free_count += way_count[way]
		if target > way_count[way]:
			missing_sum += target - way_count[way]
			missing.append([way, missing_sum])
		elif way_count[way] > target + 1.0:
			surplus.append(way)
	if everything:
		return
	var slack: float = 2.0 * sqrt(free_total) + 1.0
	var error: float = free_total - free_count
	if error > slack and missing_sum > 0.0:
		for _car in range(ceili((error - slack) * 0.5)):
			var pick: float = rng.randf() * missing_sum
			var found: int = missing.bsearch_custom(pick, func(entry, value) -> bool: return entry is Array and entry[1] < value)
			_place(missing[mini(found, missing.size() - 1)][0], false)
	elif error < -slack:
		surplus.shuffle()
		for index in range(mini(surplus.size(), ceili((-error - slack) * 0.5))):
			for track in lanes.way_tracks[surplus[index]]:
				if not track.cars.is_empty():
					car_leaving[track.cars[-1]] = 1
					break


func _poisson(mean: float) -> int:
	if mean > 30.0:
		return maxi(0, roundi(rng.randfn(mean, sqrt(mean))))
	var limit: float = exp(-mean)
	var product: float = rng.randf()
	var result := 0
	while product > limit:
		result += 1
		product *= rng.randf()
	return result


# --- Cars -------------------------------------------------------------------------

func _activate(track) -> void:
	if not track.active:
		track.active = true
		active.append(track)


func _new_car(track, s: float, speed: float, at: int) -> void:
	var id: int
	if free_ids.is_empty():
		id = car_track.size()
		car_track.append(null)
		car_next.append(null)
		for field in [car_decided, car_s, car_speed, car_pace, car_size, car_leaving, car_wait, car_go, car_halted, car_color]:
			field.append(0)
	else:
		id = free_ids.pop_back()
	car_track[id] = track
	car_next[id] = null
	car_decided[id] = 0
	car_s[id] = s
	car_speed[id] = speed
	car_pace[id] = rng.randf_range(0.92, 1.08)
	car_size[id] = 0.0 if fresh else 1.0
	car_leaving[id] = 0
	car_wait[id] = 0.0
	car_go[id] = 0
	car_halted[id] = -1.0
	car_color[id] = rng.randi() % COLORS.size()
	track.cars.insert(at, id)
	way_count[track.way] += 1
	count += 1
	_activate(track)


func _remove_car(track, id: int) -> void:
	track.cars.erase(id)
	way_count[track.way] -= 1
	car_track[id] = null
	car_next[id] = null
	free_ids.append(id)
	count -= 1


## Put a car on a street: at the back of its queue, or anywhere there is room.
func _place(way: int, standing: bool) -> void:
	if count >= MAX_CARS:
		return
	var tracks: Array = lanes.way_tracks[way]
	var track = tracks[rng.randi() % tracks.size()]
	if standing:
		for other in tracks:
			if other.cars.size() < track.cars.size():
				track = other
		var s: float = track.length - lanes.way_stop[way]
		var at := 0
		# Behind the cars standing in line, ahead of any still arriving.
		while at < track.cars.size() and car_s[track.cars[at]] > s - SPACING_M:
			s = car_s[track.cars[at]] - SPACING_M
			at += 1
		if s >= 0.0:
			_new_car(track, s, 0.0, at)
		return
	for _try in range(4):
		var s: float = rng.randf() * maxf(0.0, track.length - lanes.way_stop[way])
		var at := 0
		while at < track.cars.size() and car_s[track.cars[at]] > s:
			at += 1
		if (at == 0 or car_s[track.cars[at - 1]] - s > SPACING_M) and (at == track.cars.size() or s - car_s[track.cars[at]] > SPACING_M):
			_new_car(track, s, lanes.way_speed[way] * 0.9, at)
			return


## New trips where junctions send out more cars than reach them.
func _start_trips(delta: float) -> void:
	if starts_total <= 0.0 or delta <= 0.0:
		return
	for _car in range(_poisson(starts_total * delta)):
		if count >= MAX_CARS:
			return
		var pick: float = rng.randf() * starts_total
		for node in range(node_starts.size()):
			pick -= node_starts[node]
			if pick > 0.0 or node_starts[node] <= 0.0:
				continue
			var way: int = _pick_way(node, node_turns[node].size() - 1)
			if way >= 0:
				var tracks: Array = lanes.way_tracks[way]
				var track = tracks[rng.randi() % tracks.size()]
				if track.cars.is_empty() or car_s[track.cars[-1]] > SPACING_M:
					_new_car(track, 0.0, 3.0, track.cars.size())
			break


## A way out of a junction by its turn shares; -1 ends the trip.
func _pick_way(node: int, row: int) -> int:
	var values: PackedFloat32Array = node_turns[node][row]
	var total := 0.0
	for value in values:
		total += value
	var leaving: Array = lanes.node_out[node]
	if total <= 0.0:
		# No cars are simulated here any more: carry on along any street with
		# traffic, or end the trip.
		for way in leaving:
			if flow[way] > 0.0 and way / 2 != lanes.node_in[node][row] / 2:
				return way
		return -1
	var pick: float = rng.randf() * total
	for column in range(leaving.size()):
		pick -= values[column]
		if pick < 0.0:
			return leaving[column]
	return -1


func _decide(id: int, track) -> void:
	car_decided[id] = 1
	var node: int = lanes.way_to[track.way]
	var way: int = _pick_way(node, lanes.node_in[node].find(track.way))
	if way < 0:
		car_next[id] = null
		return
	# The lane with the fewest cars, keeping to this one when they are equal.
	var tracks: Array = lanes.way_tracks[way]
	var best = tracks[mini(track.lane, tracks.size() - 1)]
	for other in tracks:
		if other.cars.size() < best.cars.size():
			best = other
	car_next[id] = lanes.curve(track, best)


func _drive(delta: float) -> void:
	var tracks: Array = active
	active = []
	for track in tracks:
		# Cars moving on add themselves to another track, so go through a copy.
		var speed_limit: float = lanes.way_speed[track.way]
		var on_curve: bool = track.target != null
		if on_curve:
			speed_limit = minf(speed_limit, track.turn_speed)
		var ahead := INF # the place this car may not pass
		var first := true
		for id in track.cars.duplicate():
			var s: float = car_s[id]
			var speed: float = car_speed[id]
			var wanted: float = speed_limit * car_pace[id]
			var next = null
			var blocked := false
			var gated := false
			if first:
				if on_curve:
					next = track.target
					if not next.cars.is_empty():
						ahead = track.length + car_s[next.cars[-1]] - SPACING_M
				else:
					if car_decided[id] == 0:
						_decide(id, track)
					next = car_next[id]
					var stop: float = maxf(0.0, track.length - lanes.way_stop[track.way])
					if car_go[id] == 0:
						gated = queue[track.way] >= 0.5 and now < next_release[track.way]
						blocked = gated
						var braking: float = speed * speed / (2.0 * COMFORT_BRAKING)
						if next != null and not gated and stop - s < braking + speed * 0.5 + 3.0:
							var answer: int = _may_enter(id, track, next, stop - s)
							blocked = answer != GO
							gated = answer == RED
							if answer == GO and stop - s <= braking + 0.5:
								car_go[id] = 1
						if lanes.way_control[track.way] == Lanes.GIVE_WAY and stop - s < 25.0:
							wanted = minf(wanted, 5.0 + maxf(0.0, stop - s) * 0.3)
					if next != null:
						if not next.cars.is_empty():
							ahead = track.length + car_s[next.cars[-1]] - SPACING_M
						if next.turn_speed < wanted:
							wanted = minf(wanted, sqrt(next.turn_speed * next.turn_speed + 2.0 * BRAKING * 0.6 * maxf(0.0, track.length - s)))
					if blocked:
						ahead = minf(ahead, maxf(s, stop))
						if speed < 0.5 and stop - s < 1.5 and car_halted[id] < 0.0:
							car_halted[id] = now
			else:
				car_go[id] = 0 # a car that pulled out in front goes first; look again
			if ahead < INF:
				wanted = minf(wanted, sqrt(2.0 * BRAKING * 0.7 * maxf(0.0, ahead - s)))
			speed = minf(wanted, speed + ACCELERATION * delta) if wanted > speed else maxf(wanted, speed - BRAKING * 2.0 * delta)
			s += speed * delta
			if s > ahead:
				s = maxf(car_s[id], ahead)
				speed = 0.0
			if blocked and not gated and speed < 0.2:
				car_wait[id] += delta
				if car_wait[id] > 60.0:
					car_leaving[id] = 1 # gridlock: give up rather than block for good
				elif fmod(car_wait[id], 15.0) < delta:
					car_decided[id] = 0 # try another way out
					car_go[id] = 0
			car_size[id] = clampf(car_size[id] + (-delta if car_leaving[id] == 1 else delta) / FADE_SECONDS, 0.0, 1.0)
			car_s[id] = s
			car_speed[id] = speed
			if car_leaving[id] == 1 and car_size[id] <= 0.0:
				_remove_car(track, id)
				continue
			if s >= track.length and not blocked:
				if not on_curve:
					_release(track.way)
				if next == null:
					# The trip ends here.
					_remove_car(track, id)
					continue
				track.cars.erase(id)
				way_count[track.way] -= 1
				way_count[next.way] += 1
				car_s[id] = s - track.length
				car_track[id] = next
				car_wait[id] = 0.0
				car_go[id] = 0
				car_halted[id] = -1.0
				if on_curve:
					car_decided[id] = 0
					car_next[id] = null
				next.cars.append(id)
				if not on_curve:
					next.target.curve_id = next.curve_id
				_activate(next)
				continue
			if next == null and first and not on_curve and track.length - s < speed * FADE_SECONDS:
				car_size[id] = minf(car_size[id], (track.length - s) / maxf(0.1, speed * FADE_SECONDS))
			ahead = s - SPACING_M
			first = false
		if track.cars.is_empty():
			track.active = false
		else:
			active.append(track)


enum {GO, WAIT, RED}


## Whether the first car of a lane, `left` metres before the line, may drive
## into the junction now.
func _may_enter(id: int, track, next, left: float) -> int:
	# No room beyond: keep the junction clear.
	if not next.cars.is_empty() and car_s[next.cars[-1]] < SPACING_M:
		return WAIT
	var target = next.target
	if target.curve_id >= 0 and target.curve_id != next.curve_id and not lanes.curves[target.curve_id].cars.is_empty():
		return WAIT # another car is turning into that lane
	if not target.cars.is_empty() and car_s[target.cars[-1]] < SPACING_M and car_speed[target.cars[-1]] < 1.0:
		return WAIT
	var node: int = lanes.way_to[track.way]
	var control: int = lanes.way_control[track.way]
	if next.ramp or (control == Lanes.FREE and lanes.node_in[node].size() < 3):
		return GO
	var halted: float = car_halted[id]
	var rank: int = _rank(track.way)
	match control:
		Lanes.LIGHT:
			if rank < 0 or (rank == 1 and left > car_speed[id] * car_speed[id] / (2.0 * COMFORT_BRAKING) - 0.5):
				# Right on red, after a stop.
				if rank == 1 or next.bend < 0.6 or halted < 0.0 or now - halted < 1.5:
					if rank != 1 or halted < 0.0 or next.bend > -0.6:
						return RED
					# Turning left on yellow once oncoming cars stop.
				rank = 0
		Lanes.HALT, Lanes.HALT_ALL:
			if halted < 0.0 or now - halted < 0.7:
				return WAIT
	for curve in lanes.node_curves[node]:
		if curve != next and not curve.cars.is_empty() and lanes.conflict(curve, next):
			return WAIT
	var gap: float = lerpf(GAP_SECONDS, SHORT_GAP_SECONDS, clampf(car_wait[id] / 30.0, 0.0, 1.0))
	for way in lanes.node_in[node]:
		var other_rank: int = _rank(way)
		for other in lanes.way_tracks[way]:
			if other == track:
				continue
			for car in other.cars:
				var path = car_next[car] if car_decided[car] == 1 else null
				if car_decided[car] == 1 and (path == null or not lanes.conflict(path, next)):
					continue # its trip ends here, or it goes clear of this one
				if car_go[car] == 1:
					return WAIT
				if way == track.way:
					break
				if control == Lanes.HALT_ALL:
					if car_halted[car] >= 0.0 and (car_halted[car] < halted or (car_halted[car] == halted and car < id)):
						return WAIT
					break
				# Who gives way: the lower rank; between equals, who turns left.
				if other_rank < rank or (other_rank == rank and (next.bend > -0.6 or (path != null and path.bend < -0.6))):
					break
				var speed: float = car_speed[car]
				if speed < 0.5:
					# Oncoming cars starting off at a green light go first.
					if other_rank == 2 and lanes.way_control[way] == Lanes.LIGHT and car_halted[car] >= 0.0 and car_wait[car] < 1.0:
						return WAIT
					break
				var away: float = other.length - car_s[car]
				if other_rank == 1 and away - lanes.way_stop[way] > speed * speed / (2.0 * COMFORT_BRAKING):
					break # stopping for the yellow light
				if away / maxf(speed, 4.0) < gap:
					return WAIT
				break
	return GO


## A way's standing at its junction: 2 goes first, 1 yellow light, 0 gives way,
## -1 red light.
func _rank(way: int) -> int:
	match lanes.way_control[way]:
		Lanes.FREE: return 2
		Lanes.LIGHT: return [-1, 1, 2][lanes.light(way, now)]
	return 0


## Count a car over the line; a queued street's next one waits its turn.
func _release(way: int) -> void:
	if queue[way] < 0.5:
		return
	var interval: float = 3600.0 / maxf(30.0, flow[way])
	if way_count[way] > expected(way) * 1.15 + 1.0:
		interval *= 0.5 # the simulated queue is shorter already
	if lanes.way_control[way] == Lanes.LIGHT:
		# A green light makes up for the red before it.
		next_release[way] = maxf(next_release[way] + interval, now - Lanes.CYCLE)
		return
	next_release[way] = maxf(now, next_release[way] + interval) if now - next_release[way] < interval else now + interval


# --- Drawing ------------------------------------------------------------------------

func _draw_cars() -> void:
	if multimesh.instance_count < count:
		multimesh.instance_count = maxi(256, nearest_po2(count))
		buffer.resize(multimesh.instance_count * 16)
	var o := 0
	for track in active:
		var points: PackedVector2Array = track.points
		var stations: PackedFloat32Array = track.stations
		var index: int = points.size() - 1
		for id in track.cars:
			var s: float = clampf(car_s[id], 0.0, track.length)
			# Cars come furthest along first, so the search only goes back.
			while index > 1 and stations[index - 1] > s:
				index -= 1
			var a: Vector2 = points[index - 1]
			var along: Vector2 = (points[index] - a) / maxf(0.001, stations[index] - stations[index - 1])
			var at: Vector2 = a + along * (s - stations[index - 1])
			var size: float = car_size[id]
			if track.ramp:
				size *= absf(1.0 - 2.0 * s / track.length)
			along *= size
			var color: Color = COLORS[car_color[id]]
			buffer[o] = along.x
			buffer[o + 1] = 0.0
			buffer[o + 2] = -along.y
			buffer[o + 3] = at.x
			buffer[o + 4] = 0.0
			buffer[o + 5] = size
			buffer[o + 6] = 0.0
			buffer[o + 7] = ROAD_HEIGHT
			buffer[o + 8] = along.y
			buffer[o + 9] = 0.0
			buffer[o + 10] = along.x
			buffer[o + 11] = at.y
			buffer[o + 12] = color.r
			buffer[o + 13] = color.g
			buffer[o + 14] = color.b
			buffer[o + 15] = 1.0
			o += 16
	if multimesh.instance_count > 0 and o > 0:
		multimesh.buffer = buffer
	multimesh.visible_instance_count = o / 16


## A low-poly car along +x: body in the car's colour, dark glass, lighter roof.
static func car_mesh() -> ArrayMesh:
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	_box(tool, Vector3(-2.2, 0.25, -0.9), Vector3(2.2, 0.85, 0.9), 0.0, Color.WHITE)
	_box(tool, Vector3(-1.6, 0.85, -0.8), Vector3(0.9, 1.35, 0.8), 0.35, Color(0.2, 0.24, 0.28))
	_box(tool, Vector3(-1.2, 1.35, -0.62), Vector3(0.5, 1.43, 0.62), 0.0, Color.WHITE)
	for x in [-1.35, 1.35]:
		_box(tool, Vector3(x - 0.33, 0.0, -0.93), Vector3(x + 0.33, 0.6, 0.93), 0.0, Color(0.12, 0.12, 0.13))
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.vertex_color_is_srgb = true
	material.roughness = 0.6
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	tool.set_material(material)
	return tool.commit()


## A box whose top is drawn in by `taper` along x.
static func _box(tool: SurfaceTool, low: Vector3, high: Vector3, taper: float, color: Color) -> void:
	var corner := func(x: int, y: int, z: int) -> Vector3:
		var inset: float = taper * y * (1.0 if x == 0 else -1.0)
		return Vector3((high.x if x else low.x) + inset, high.y if y else low.y, high.z if z else low.z)
	var faces: Array = [
		[[0, 1, 0], [1, 1, 0], [1, 1, 1], [0, 1, 1]],
		[[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0]],
		[[0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1]],
		[[0, 0, 0], [0, 0, 1], [0, 1, 1], [0, 1, 0]],
		[[1, 0, 0], [1, 0, 1], [1, 1, 1], [1, 1, 0]],
	]
	var middle: Vector3 = (low + high) * 0.5
	for face in faces:
		var p: Array = face.map(func(c: Array) -> Vector3: return corner.call(c[0], c[1], c[2]))
		var normal: Vector3 = (p[1] - p[0]).cross(p[2] - p[0]).normalized()
		if normal.dot((p[0] + p[2]) * 0.5 - middle) < 0.0:
			normal = -normal
		for index in [0, 1, 2, 0, 2, 3]:
			tool.set_color(color)
			tool.set_normal(normal)
			tool.add_vertex(p[index])
