extends MultiMeshInstance3D
## Animated cars in the City view, as many as the simulation has: each street
## carries its simulated cars per hour at its free speed, plus its queue. For a
## livelier picture the streets run at PACE times real speed. Only a picture: the
## simulation never reads the cars back.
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
const TransitFleet = preload("res://scripts/ui/transit_fleet.gd")
const PeopleLayer = preload("res://scripts/ui/people_layer.gd")
const BikeLayer = preload("res://scripts/ui/bike_layer.gd")

const PACE := 2.0 # seconds on the streets (cars, lights, stops) in one of the player's
const STEP_SECONDS := 0.1 # at most, of the streets' time
const MAX_CARS := 2000
const SHOW_WITHIN_M := 3000.0 # camera distance; cars are specks beyond
const SPACING_M := 7.0 # centre to centre in a standing queue
const CAR_FRONT := 2.8 # from a car's middle to the line it waits at (TrafficLanes.CAR_FRONT_M)
const START_M := 10.0 # trips start this far into a street, past its crosswalk
const ZONE_M := 2.6 # a car's middle stays this far out of a stretch a tram holds
const CLOSE_M := 4.8 # ... from the rear of the one ahead to the next one's centre
const GAP_SECONDS := 5.0 # room a car wants in the traffic it gives way to...
const SHORT_GAP_SECONDS := 2.5 # ... and what it makes do with after half a minute
const COMFORT_BRAKING := 2.45
const ACCELERATION := 2.5
const HEAVY_ACCELERATION := 1.4 # buses and trams
const BRAKING := 3.5
const FADE_SECONDS := 0.5
const OVERHANG_M := 4.0 # of a bus or tram may be left on a junction in a queue
const LET_IN_SECONDS := 15.0 # others let a bus or tram in that has waited this long
const REFRESH_SECONDS := 0.5
const REFRESH_BUDGET_USEC := 800
const ROAD_HEIGHT := 0.16
## Mostly white, greys and black, as on real streets.
const COLORS := [Color("f4f4f1"), Color("f4f4f1"), Color("d5d9dc"), Color("d5d9dc"), Color("8d969c"), Color("8d969c"), Color("3f474d"), Color("3f474d"), Color("3f474d"), Color("b5483f"), Color("3f6f9e"), Color("5d7f63"), Color("d8b25a")]

var region
var pace := PACE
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
var car_tail := PackedFloat32Array() # from its place back to its rear
var car_plan := PackedInt32Array() # the way it will take at the end of its lane; -1 not settled, -2 none
var car_ride := PackedInt32Array() # a bus or tram: its number in the fleet; -1 a car
var let_in: Dictionary = {} # junction -> the bus or tram the others let in
var let_in_full: Dictionary = {} # ... whether it waits for room in the street beyond
var fleet: TransitFleet # not in `count` and way_count: those are cars
var people: PeopleLayer
var bikes: BikeLayer # they have ids of their own among the cars'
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
	fleet = TransitFleet.new()
	fleet.layer = self
	add_child(fleet)
	people = PeopleLayer.new()
	people.layer = self
	add_child(people)
	bikes = BikeLayer.new()
	bikes.layer = self
	add_child(bikes)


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
	fleet.recall()
	bikes.clear()
	bikes.set_ways(null)
	people.ready_to_walk = false # until the sidewalks are laid out again
	var staying: Dictionary = {}
	for track in active:
		if track.target == null:
			staying[track.key] = track
	lanes = new_lanes
	let_in.clear()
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
	fleet.recall()
	bikes.clear()
	people.clear()
	for track in active:
		track.cars.clear()
		track.active = false
	active.clear()
	way_count.fill(0)
	car_track.clear()
	car_next.clear()
	free_ids.clear()
	for field in [car_decided, car_s, car_speed, car_pace, car_size, car_leaving, car_wait, car_go, car_halted, car_color, car_tail, car_ride, car_plan]:
		field.clear()
	count = 0
	let_in.clear()
	fresh = false
	refresh_wait = 0.0


## One frame. `delta` 0 (paused) still fills in and corrects the picture.
func advance(delta: float) -> void:
	if lanes == null or region == null:
		return
	var started: int = Time.get_ticks_usec()
	_refresh(delta, started + REFRESH_BUDGET_USEC)
	if fresh:
		var remaining: float = minf(delta, 0.1) * pace
		var steps: int = maxi(1, ceili(remaining / STEP_SECONDS - 0.001))
		for _step in range(steps):
			now += remaining / steps
			_start_trips(remaining / steps)
			fleet.set_off(remaining / steps)
			_drive(remaining / steps)
			if people.visible:
				people.step(remaining / steps)
				bikes.step(remaining / steps)
	_draw_cars()
	fleet.draw()
	if people.visible:
		people.draw(delta * pace)
		bikes.draw(delta * pace)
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
	if not fresh:
		fleet.set_off(0.0, true)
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
				if not track.cars.is_empty() and car_ride[track.cars[-1]] < 0:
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


## Where people walk and cycle, once the crosswalks are painted.
func set_footways(footways, districts: int) -> void:
	people.set_ways(footways, districts)
	bikes.set_ways(footways)


## People and bikes come and go with the camera's height.
func show_people(on: bool) -> void:
	if people.visible == on:
		return
	people.visible = on
	bikes.visible = on
	if not on:
		people.clear()
		bikes.clear()


## An id for someone who keeps the cars' rules but is none of them.
func take_id() -> int:
	var id: int
	if free_ids.is_empty():
		id = car_track.size()
		car_track.append(null)
		car_next.append(null)
		for field in [car_decided, car_s, car_speed, car_pace, car_size, car_leaving, car_wait, car_go, car_halted, car_color, car_tail, car_ride, car_plan]:
			field.append(0)
	else:
		id = free_ids.pop_back()
	car_next[id] = null
	car_decided[id] = 0
	car_s[id] = 0.0
	car_speed[id] = 0.0
	car_wait[id] = 0.0
	car_go[id] = 0
	car_halted[id] = -1.0
	car_ride[id] = -1
	return id


func free_id(id: int) -> void:
	car_next[id] = null
	free_ids.append(id)


func _new_car(track, s: float, speed: float, at: int) -> int:
	var id: int = take_id()
	car_track[id] = track
	car_s[id] = s
	car_speed[id] = speed
	car_pace[id] = rng.randf_range(0.92, 1.08)
	car_size[id] = 0.0 if fresh else 1.0
	car_leaving[id] = 0
	car_color[id] = rng.randi() % COLORS.size()
	car_tail[id] = SPACING_M - CLOSE_M
	car_plan[id] = -1
	track.cars.insert(at, id)
	way_count[track.way] += 1
	count += 1
	_activate(track)
	return id


## A bus or tram: a long car that the counts leave out.
func add_ride(track, s: float, at: int, number: int, tail: float) -> int:
	var id: int = _new_car(track, s, 0.0, at)
	car_ride[id] = number
	car_tail[id] = tail
	car_pace[id] = 0.92
	way_count[track.way] -= 1
	count -= 1
	return id


func remove_ride(track, id: int) -> void:
	_remove_car(track, id)
	way_count[track.way] += 1
	count += 1


## How far behind a car's place the next one stands.
func room(id: int) -> float:
	return car_tail[id] + CLOSE_M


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
		s -= fleet.tail_on(track)
		while at < track.cars.size() and car_s[track.cars[at]] > s - SPACING_M:
			s = car_s[track.cars[at]] - room(track.cars[at])
			at += 1
		if s >= 0.0 and not zoned(track, s):
			_new_car(track, s, 0.0, at)
		return
	for _try in range(4):
		var s: float = rng.randf() * maxf(0.0, track.length - lanes.way_stop[way])
		var at := 0
		while at < track.cars.size() and car_s[track.cars[at]] > s:
			at += 1
		if zoned(track, s):
			continue
		if (at == 0 or car_s[track.cars[at - 1]] - s > room(track.cars[at - 1])) and (at == track.cars.size() or s - car_s[track.cars[at]] > SPACING_M):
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
				var s: float = minf(START_M, track.length * 0.3)
				if (track.cars.is_empty() or car_s[track.cars[-1]] > s + room(track.cars[-1])) and not zoned(track, s):
					_new_car(track, s, 1.0, track.cars.size())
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
	if car_ride[id] >= 0:
		car_next[id] = fleet.way_on(fleet.rides[car_ride[id]])
		return
	var node: int = lanes.way_to[track.way]
	var way: int = car_plan[id]
	if way == -1:
		way = _pick_way(node, lanes.node_in[node].find(track.way))
	car_plan[id] = -1
	if way < 0:
		car_next[id] = null
		return
	# The lane for its turn after this one: left turns from the inner lane,
	# right turns from the outer; otherwise it keeps its lane, unless that is a
	# good deal fuller.
	var tracks: Array = lanes.way_tracks[way]
	var best = tracks[mini(track.lane, tracks.size() - 1)]
	if tracks.size() > 1:
		var beyond: int = lanes.way_to[way]
		var after: int = _pick_way(beyond, lanes.node_in[beyond].find(way))
		car_plan[id] = after if after >= 0 else -2
		var bend: float = tracks[0].heading_at_end().angle_to(lanes.way_tracks[after][0].heading_at_start()) if after >= 0 else 0.0
		if absf(bend) > 0.6:
			best = tracks[0] if bend < 0.0 else tracks[-1]
		else:
			for other in tracks:
				if other.cars.size() + 2 < best.cars.size():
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
			var full := false
			var ride = fleet.rides[car_ride[id]] if car_ride[id] >= 0 else null
			var hold := INF # a bus or tram: its next stop
			if ride != null and not on_curve and car_leaving[id] == 0:
				hold = fleet.hold(ride, s, speed)
				if hold == -INF:
					first = false
					ahead = s # turned back; those behind move up next time
					continue
			if first:
				var tail: float = fleet.tail_on(track)
				if tail > 0.0:
					ahead = track.length - tail - CLOSE_M
				if on_curve:
					next = track.target
					if not next.cars.is_empty():
						ahead = minf(ahead, track.length + car_s[next.cars[-1]] - room(next.cars[-1]))
				elif hold == INF and (ride == null or car_leaving[id] == 0):
					if car_decided[id] == 0:
						_decide(id, track)
					next = car_next[id]
					var stop: float = maxf(0.0, track.length - lanes.way_stop[track.way])
					if car_go[id] == 1 and s < stop + 0.3 and lanes.way_control[track.way] == Lanes.LIGHT and stop + 0.3 - s >= speed * speed / (2.0 * BRAKING) and lanes.light(track.way, now) == 0:
						car_go[id] = 0 # held up, and now it is red
					if car_go[id] == 0:
						gated = queue[track.way] >= 0.5 and now < next_release[track.way]
						blocked = gated
						var braking: float = speed * speed / (2.0 * COMFORT_BRAKING)
						if next != null and not gated and stop - s < braking + speed * 0.5 + 3.0:
							var answer: int = _may_enter(id, track, next, stop - s)
							blocked = answer != GO
							gated = answer == RED
							full = answer == FULL
							if answer == GO and stop - s <= braking + 0.5:
								car_go[id] = 1
						if lanes.way_control[track.way] == Lanes.GIVE_WAY and stop - s < 25.0:
							wanted = minf(wanted, 5.0 + maxf(0.0, stop - s) * 0.3)
					if next != null:
						if not next.cars.is_empty():
							ahead = minf(ahead, track.length + car_s[next.cars[-1]] - room(next.cars[-1]))
						for curve in lanes.node_curves[lanes.way_to[track.way]]:
							# The one before it, turning off another way.
							if curve.source == track and curve != next and not curve.cars.is_empty():
								var last: int = curve.cars[-1]
								ahead = minf(ahead, track.length + car_s[last] - room(last) - maxf(0.0, speed - car_speed[last]) * 0.8)
						if next.turn_speed < wanted:
							wanted = minf(wanted, sqrt(next.turn_speed * next.turn_speed + 2.0 * BRAKING * 0.6 * maxf(0.0, track.length - s)))
					if blocked:
						ahead = minf(ahead, maxf(s, stop))
						if speed < 0.5 and stop - s < 1.5 and car_halted[id] < 0.0:
							car_halted[id] = now
			else:
				car_go[id] = 0 # a car that pulled out in front goes first; look again
				if not on_curve and lanes.way_control[track.way] == Lanes.LIGHT:
					# The one ahead may make the light and this one not.
					var line: float = maxf(0.0, track.length - lanes.way_stop[track.way])
					if s < line + 0.3 and line + 0.3 - s >= speed * speed / (2.0 * BRAKING) and lanes.light(track.way, now) < 2:
						ahead = minf(ahead, maxf(s, line))
				if not on_curve and people.before(track.way):
					var line: float = maxf(0.0, track.length - lanes.way_stop[track.way])
					if s < line + 0.3 and line - s < 40.0 and line + 0.3 - s >= speed * speed / (2.0 * BRAKING):
						ahead = minf(ahead, maxf(s, line))
			if car_ride[id] != track.zone_owner and track.zone_owner >= 0 and s < track.zone.x and fleet.zone_of(track) != null and not fleet.ahead_of_owner(track, s):
				ahead = minf(ahead, track.zone.x - ZONE_M)
			elif on_curve and track.target.zone_owner >= 0 and car_ride[id] != track.target.zone_owner and fleet.zone_of(track.target) != null:
				ahead = minf(ahead, track.length + track.target.zone.x - ZONE_M)
			ahead = minf(ahead, hold)
			if ride != null and car_leaving[id] == 1:
				ahead = minf(ahead, s)
			if ahead < INF:
				wanted = minf(wanted, sqrt(2.0 * BRAKING * 0.7 * maxf(0.0, ahead - s)))
			speed = minf(wanted, speed + (ACCELERATION if ride == null else HEAVY_ACCELERATION) * delta) if wanted > speed else maxf(wanted, speed - BRAKING * 2.0 * delta)
			s += speed * delta
			if s > ahead:
				s = maxf(car_s[id], ahead)
				speed = 0.0
			if blocked and not gated and speed < 0.2:
				car_wait[id] += delta
				if ride != null and car_wait[id] > LET_IN_SECONDS:
					var node: int = lanes.way_to[track.way]
					if not _let_in(node, id):
						let_in[node] = id
						let_in_full[node] = full
				if car_wait[id] > 60.0 and ride == null:
					car_leaving[id] = 1 # gridlock: give up rather than block for good
				elif fmod(car_wait[id], 15.0) < delta:
					car_decided[id] = 0 # try another way out
					car_plan[id] = -1
					car_go[id] = 0
			car_size[id] = clampf(car_size[id] + (-delta if car_leaving[id] == 1 else delta) / FADE_SECONDS, 0.0, 1.0)
			if ride != null:
				ride.odo += s - car_s[id]
			car_s[id] = s
			car_speed[id] = speed
			if car_leaving[id] == 1 and car_size[id] <= 0.0:
				if ride != null:
					remove_ride(track, id)
					fleet.gone(ride)
				else:
					_remove_car(track, id)
				continue
			# A trip that ends here ends before the line and the crosswalk.
			var last_m: float = track.length if on_curve or next != null or not first or ride != null or car_decided[id] == 0 else maxf(track.length * 0.5, track.length - lanes.way_stop[track.way])
			if s >= last_m and not blocked and (ride == null or next != null):
				if not on_curve:
					_release(track.way)
				if next == null:
					# The trip ends here.
					_remove_car(track, id)
					continue
				track.cars.erase(id)
				if ride == null:
					way_count[track.way] -= 1
					way_count[next.way] += 1
				else:
					fleet.moved(ride, track, s - track.length)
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
			if next == null and first and not on_curve and ride == null and last_m - s < speed * FADE_SECONDS:
				car_size[id] = minf(car_size[id], (last_m - s) / maxf(0.1, speed * FADE_SECONDS))
			ahead = s - room(id)
			first = false
		if track.cars.is_empty():
			track.active = false
		else:
			active.append(track)


enum {GO, WAIT, RED, FULL} # FULL: no room beyond the junction


## Whether the first car of a lane, `left` metres before the line, may drive
## into the junction now.
func _may_enter(id: int, track, next, left: float) -> int:
	# No room beyond: keep the junction clear.
	if not next.cars.is_empty() and car_s[next.cars[-1]] < room(next.cars[-1]):
		return FULL
	var target = next.target
	if target.curve_id >= 0 and target.curve_id != next.curve_id and not lanes.curves[target.curve_id].cars.is_empty():
		return WAIT # another car is turning into that lane
	if not target.cars.is_empty():
		var last: int = target.cars[-1]
		# A long one also wants room for its own length, if the street has it.
		var wanted: float = room(last) + (minf(car_tail[id] - OVERHANG_M, target.length - lanes.way_stop[target.way] - room(last)) if car_ride[id] >= 0 else 0.0)
		if car_s[last] < wanted and (car_speed[last] < 1.0 or car_ride[last] >= 0 or car_ride[id] >= 0):
			return FULL
	var node: int = lanes.way_to[track.way]
	var control: int = lanes.way_control[track.way]
	if next.ramp or (control == Lanes.FREE and lanes.node_in[node].size() < 3):
		return GO
	var halted: float = car_halted[id]
	var rank: int = _rank(track.way)
	match control:
		Lanes.LIGHT:
			if rank < 0 and left < -0.3 and car_speed[id] > 1.0:
				rank = 1 # over the line before it turned red: clear the junction
			if rank < 0:
				return RED
			# On yellow only who cannot stop any more, braking hard (a car that
			# brakes gently for it stays well clear of this), and who waited at
			# the line to turn left, once oncoming cars stop.
			if rank == 1 and left > car_speed[id] * car_speed[id] / (2.0 * BRAKING) - 0.5:
				if halted < 0.0 or next.bend > -0.6 or lanes.light(track.way, now + 1.8) == 0:
					return RED
				rank = 0
		Lanes.HALT, Lanes.HALT_ALL:
			if halted < 0.0 or now - halted < 0.7:
				return WAIT
	if _let_in(node, id):
		var waiting: int = let_in[node]
		if car_track[waiting] != track:
			# Waiting for room beyond: nobody else takes it, the rest may cross.
			if let_in_full.get(node, false):
				if car_next[waiting].target == next.target:
					return WAIT
			elif _rank(car_track[waiting].way) >= 0 and lanes.conflict(car_next[waiting], next):
				return WAIT
	if target.zone_owner >= 0 and car_ride[id] != target.zone_owner and fleet.zone_of(target) != null and target.zone.x < ZONE_M + room(id):
		return WAIT # a tram is drawn across the start of that lane
	if next.zone_owner >= 0 and car_ride[id] != next.zone_owner and fleet.zone_of(next) != null:
		return WAIT # ... or across the junction
	if people.visible and (people.blocks(next, left < car_speed[id] * car_speed[id] / (2.0 * BRAKING) - 0.5) or bikes.blocks(id, track, next, rank)):
		return WAIT
	for curve in lanes.node_curves[node]:
		if curve.source == track and curve.tail < 0:
			continue # it follows that one at a distance
		if curve != next and (not curve.cars.is_empty() or (curve.tail >= 0 and fleet.tail_on(curve) > 0.0)) and lanes.conflict(curve, next):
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
	if car_ride[id] >= 0:
		var ride = fleet.rides[car_ride[id]]
		if not fleet.claim(ride, (ride.step + 1) % ride.plan.steps.size(), car_wait[id] > LET_IN_SECONDS):
			return WAIT
	return GO


## Whether no car, bus or cyclist but `except` is on a stretch of a lane or
## curve, or comes onto it before it can stop. `insist`: cars standing on it
## leave (they fade out).
func clear_for(track, zone: Vector2, except: int, insist: bool) -> bool:
	var feeding: Array = [[track, 0.0]]
	if track.target != null:
		# A curve: nobody on it, nor told to take it.
		for id in track.source.cars.slice(0, 1):
			if car_go[id] == 1 and car_next[id] == track and id != except:
				return false
	else:
		for curve in lanes.node_curves[lanes.way_from[track.way]]:
			if curve.target == track:
				feeding.append([curve, curve.length])
				# Near the start: none may be left standing in the junction.
				if zone.x < ZONE_M + 12.0:
					if not curve.cars.is_empty():
						return false
					for id in curve.source.cars.slice(0, 1):
						if car_go[id] == 1 and car_next[id] == curve:
							return false
	var clear := true
	for entry in feeding:
		for id in Array(entry[0].cars) + Array(entry[0].bikes):
			if id == except:
				continue
			var s: float = car_s[id] - entry[1]
			var front: float = s + (2.2 if car_track[id] != null else 1.0)
			var rear: float = s - (car_tail[id] if car_ride[id] >= 0 else (2.2 if car_track[id] != null else 1.0))
			if front > zone.x - 0.5 and rear < zone.y + 0.5:
				if insist and car_ride[id] < 0 and car_track[id] != null and car_speed[id] < 0.5:
					car_leaving[id] = 1
				clear = false
				continue
			var speed: float = car_speed[id]
			if s < zone.x and zone.x - ZONE_M - s < speed * speed / (2.0 * COMFORT_BRAKING) + speed * 0.3:
				clear = false
	return clear


## Whether a new car at `s` would stand in a stretch a tram holds.
func zoned(track, s: float) -> bool:
	return track.zone_owner >= 0 and s > track.zone.x - ZONE_M - 5.0 and s < track.zone.y + ZONE_M + 5.0 and fleet.zone_of(track) != null


## Whether the others at a junction are letting a bus or tram in that is not `id`.
func _let_in(node: int, id: int) -> bool:
	var waiting: int = let_in.get(node, -1)
	if waiting < 0 or waiting == id:
		return false
	var track = car_track[waiting]
	if car_ride[waiting] >= 0 and track != null and track.target == null and lanes.way_to[track.way] == node and car_wait[waiting] > LET_IN_SECONDS and car_next[waiting] != null:
		return true
	let_in.erase(node)
	return false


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
			if car_ride[id] >= 0:
				continue # TransitFleet draws it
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
