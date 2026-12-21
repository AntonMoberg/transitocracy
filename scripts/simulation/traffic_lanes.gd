extends RefCounted
## The directed lanes animated cars drive in, for one city: its main roads
## (highways included) and built local streets, split wherever another street
## joins them, with each travel lane offset to its place in the cross-section.
##
## `collect` copies what is needed from the region (main thread); `build` turns
## it into lanes and touches nothing else, so it can run on a worker. Distances
## are metres around the origin, (x, y) east and south, as in the City view.
##
## A way is one direction of a street between two junctions (2 * street + 0
## along the street's path, + 1 against it). Each of its lanes is a Track.

const Roads = preload("res://scripts/simulation/road_link_data.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")
const Junctions = preload("res://scripts/simulation/junction_types.gd")
const StopSites = preload("res://scripts/simulation/stop_sites.gd")

const MERGE_M := 2.5 # street ends this close are one junction
const TEE_M := 2.0 # an end this close to another street's line joins it there
const MIN_STREET_M := 6.0
## Where a lane opens or closes mid-block, lanes end this far either side
## of the cut, so cars move across over twice this.
const LANE_CHANGE_M := 7.0
## A lane an island closes opens again this far past the island's nose
## (the cut, less LANE_CHANGE_M: cars start across as they pass the nose).
const OPEN_PAST_M := StopSites.LANE_OPENS_M
const CELL_M := 60.0
const STOP_BACK_M := 7.5 # a waiting car's centre is this far before its lane's end: clear of the crosswalk
const CAR_FRONT_M := 2.8 # from a waiting car's centre to the stop line
const CLEARANCE_M := 2.3 # paths closer than this cross
const TRANSIT_LANE := 100 # Track.lane of a way's first transit lane (way_transit)

## What a way meets at its far end.
enum {FREE, GIVE_WAY, HALT, HALT_ALL, LIGHT}
## Traffic light timing in seconds: green for the main road and the side road.
const GREEN := [16.0, 11.0]
const YELLOW := 3.0
const ALL_RED := 1.5
const CYCLE := 36.0
const MAX_WAIT := 90.0 # seconds; beyond that cars queue (MultiScaleTraffic)
const ALL_STOP_FLOW := 1400.0 # cars an hour an all-way stop gets through, all together


## A line cars follow: a lane of a way, or a curve through a junction.
class Track:
	var points: PackedVector2Array
	var stations: PackedFloat32Array
	var length := 0.0
	var way := -1
	var lane := 0
	var key := ""
	## Curves only: the lane they lead to, the speed the turn allows (m/s), and
	## whether cars fade through (highway ramps are not part of the network).
	var target: Track = null
	## From the street's centre line to the lane's middle (m), and what drives
	## in it: StreetCrossSection.CAR, or BUS or TRAM in a transit lane.
	var offset := 0.0
	var kind := "car"
	var turn_speed := INF
	var bend := 0.0 # radians, right turns positive
	var ramp := false
	## Car ids, the one furthest along first (kept by the traffic layer).
	var cars: Array[int] = []
	var bikes: Array[int] = [] # cyclists likewise (BikeLayer)
	var active := false
	## Curves: their place in `curves`. Lanes: the curve a car last took into
	## them (an index, as a reference back would keep both alive for good).
	var curve_id := -1
	var source: Track # curves: the lane it comes from
	## The last bus or tram to leave it (its number in the TransitFleet, and what
	## it had driven by then), whose tail may still be here.
	var tail := -1
	var tail_odo := 0.0
	## A stretch a tram is drawn across though it is not its lane (by a
	## terminus, where its rails cross over): the TransitFleet ride's number
	## that holds it, and from where to where (car places).
	var zone_owner := -1
	var zone := Vector2.ZERO

	func set_points(value: PackedVector2Array) -> void:
		points = value
		stations = PackedFloat32Array([0.0])
		length = 0.0
		for index in range(1, points.size()):
			length += points[index - 1].distance_to(points[index])
			stations.append(length)

	func heading_at_start() -> Vector2:
		return (points[1] - points[0]).normalized()

	func heading_at_end() -> Vector2:
		return (points[-1] - points[-2]).normalized()


var node_points := PackedVector2Array()
var node_out: Array = [] # node -> [way]
var node_in: Array = []
var way_from := PackedInt32Array()
var way_to := PackedInt32Array()
var way_class := PackedStringArray()
var way_section := PackedStringArray() # its street's section id (StreetCrossSection)
var way_speed := PackedFloat32Array() # free speed, m/s
var way_length := PackedFloat32Array()
var way_tracks: Array = [] # way -> [Track], its car lanes from the centre line out
## way -> its bus lanes and tram tracks ([Track], from the centre out): lanes of
## their own that carry no cars (TransitFleet drives in them).
var way_transit: Array = []
## 1 for a way with no car lanes (a transit-only street): its one track is
## its transit lane, and cars do not route through it.
var way_no_cars := PackedByteArray()
## way -> its lanes' swings around tram islands (StopSites.lane_jog):
## [station (m along the way), half length, shift, taper], lanes 1 and up.
var way_jogs: Array = []
## How a way's lanes are used where the street straight on has a lane fewer,
## an island just past the junction taking one (StopSites.lane_jog): one
## lane goes straight on. LEFT_ONLY: the inner lane for left turns alone,
## the others straight on and right; RIGHT_ONLY (no left turn there): the
## outer lane for right turns alone, the others straight on; 0 as usual.
var way_pocket := PackedByteArray()
const LEFT_ONLY := 1
const RIGHT_ONLY := 2
## 1 for a way beside an island that closes one of its car lanes.
var way_closed := PackedByteArray()
var way_source := PackedInt32Array()
## Where each street's traffic comes from: [0, link index, link id] or
## [1, neighborhood id, edge id]. A way takes direction `way % 2` of it.
var sources: Array = []
var curves: Array = []
var node_curves: Array = [] # node -> the curves made there
var node_control := PackedStringArray() # a JunctionTypes control
var node_automatic := PackedStringArray() # what it would be without the player
var node_arms: Array = [] # node -> its streets (_arms)
var node_main := PackedVector2Array() # direction of the road that goes first
var node_chosen := PackedByteArray() # 1: the player chose
var revision := 0 # goes up when controls change
var node_offset := PackedFloat32Array() # traffic lights: seconds ahead
var way_control := PackedByteArray() # FREE, GIVE_WAY...
var way_phase := PackedByteArray() # traffic lights: 0 the main road, 1 across it
var way_stop := PackedFloat32Array() # where waiting cars stand, before the lane's end
var way_line: Array = [] # its painted line (StreetDetailGeometry's stop_lines), or {}
var _conflicts: Dictionary = {}
var _lookup: Dictionary = {}
var _rivals: Array[PackedInt32Array] = [] # way -> rivals, until controls change
var _curves: Dictionary = {}
## Junctions (km) given traffic lights whatever else they would have: where
## riders cross to a stop's island (StopSites.island_junctions).
var lit_points: Array = []


## The streets of the city, ready for `build`.
static func collect(region, city_id: int, reach: Rect2) -> Array:
	var result: Array = []
	var jogs: Array = StopSites.lane_jogs(region, city_id)
	var lit: Array = StopSites.island_junctions(region, city_id)
	for index in range(region.road_links.size()):
		var link = region.road_links[index]
		if link.points.size() < 2 or not reach.intersects(_bounds(link.points)):
			continue
		var stations := PackedFloat32Array()
		for junction in link.junctions:
			stations.append(float(junction["station_km"]) * 1000.0)
		result.append({"key": "r%d" % link.id, "path": link.points, "class": link.road_class, "section": Section.link_section(link), "lanes": Section.car_lanes(Section.link_section(link)), "speed": (RoadGraph.free_speed_kmh(link.road_class) if Section.transit_only(Section.link_section(link)) else RoadGraph.link_speed_kmh(region, link)) / 3.6, "source": [0, index, link.id], "stations": stations, "separated": link.road_class == Roads.HIGHWAY, "jogs": _jogs_on(link.points, jogs) if link.lanes_per_direction >= 2 or Section.count(Section.link_section(link), Section.TRAM) > 0 else [], "lit": lit})
	for neighborhood_id in region.cities[city_id]["neighborhood_ids"]:
		var neighborhood = region.neighborhoods[neighborhood_id]
		var layout = neighborhood.street_layout
		if layout == null or neighborhood.development_plan == null:
			continue
		for edge_id in range(layout.edges.size()):
			if layout.classes[edge_id] != Roads.LOCAL or layout.phases[edge_id] > neighborhood.development_plan.completed_phase or layout.closed_edges.has(edge_id):
				continue
			var ends: Vector2 = layout.edges[edge_id]
			var path: PackedVector2Array = layout.edge_paths.get(edge_id, PackedVector2Array([layout.nodes[int(ends.x)], layout.nodes[int(ends.y)]]))
			result.append({"key": "l%d:%d" % [neighborhood_id, edge_id], "path": path, "class": Roads.LOCAL, "section": Section.edge_section(layout, edge_id), "lanes": Section.car_lanes(Section.edge_section(layout, edge_id)), "speed": RoadGraph.free_speed_kmh(Roads.LOCAL) / 3.6, "source": [1, neighborhood_id, edge_id], "stations": PackedFloat32Array(), "separated": layout.grade_separated_edges.has(edge_id)})
	return result


## `busy`: JunctionTypes.busy_cells of the city.
## `driven` false: only the junctions and who goes first there (JunctionDelays).
static func build(streets: Array, origin_km: Vector2, busy: Dictionary = {}, driven: bool = true):
	var result = new()
	result._build(streets, origin_km, driven)
	result._set_controls(busy, origin_km)
	return result


func _build(streets: Array, origin_km: Vector2, driven: bool) -> void:
	var kept: Array = []
	for street in streets:
		var line := PackedVector2Array()
		for point in street.path:
			var at: Vector2 = (point - origin_km) * 1000.0
			if line.is_empty() or line[-1].distance_to(at) > 0.05:
				line.append(at)
		if line.size() < 2 or _length(line) < 1.0:
			continue
		street["line"] = line
		street["length"] = _length(line)
		kept.append(street)
	_find_tees(kept)
	for street in kept:
		_island_cuts(street)
	for street in kept:
		if street.has("lit"):
			lit_points = street.lit
			break
	var lookup: Dictionary = {}
	for street in kept:
		sources.append(street.source)
		var cuts: Array = [0.0]
		var stations: Array = Array(street.stations)
		stations.sort()
		for station in stations:
			if station - cuts[-1] > MIN_STREET_M and street.length - station > MIN_STREET_M:
				cuts.append(station)
		cuts.append(street.length)
		for index in range(1, cuts.size()):
			_add_street(street, _cut(street.line, cuts[index - 1], cuts[index]), index - 1, lookup, cuts[index - 1])
	# Where an island just past a junction takes a lane of the street
	# straight on, one lane fewer goes straight on (way_pocket).
	for way in range(way_from.size()):
		way_pocket[way] = _lane_use(way)
	for way in range(way_from.size()):
		if driven:
			_lay_tracks(way)


# --- Who goes first ---------------------------------------------------------------

## Each junction's control and what it means for each way into it.
## A way's way_pocket: LEFT_ONLY or RIGHT_ONLY where the way straight on is
## beside an island with fewer car lanes than it has, else 0.
func _lane_use(way: int) -> int:
	if way_no_cars[way] == 1 or way_tracks[way].size() < 2:
		return 0
	var heading: Vector2 = way_tracks[way][0].heading_at_end()
	var narrowed := false
	var left := false
	for out in node_out[way_to[way]]:
		if out / 2 == way / 2 or way_no_cars[out] == 1:
			continue
		var bend: float = heading.angle_to(way_tracks[out][0].heading_at_start())
		if absf(bend) < 0.6:
			narrowed = way_closed[out] == 1 and way_tracks[out].size() < way_tracks[way].size()
		elif bend < 0.0 and bend > -2.6:
			left = true
	if not narrowed:
		return 0
	return LEFT_ONLY if left else RIGHT_ONLY


## Where an island takes the inner car lane's room (StopSites.lane_jog), the
## street is cut where that lane opens again past it (and, mid-block, where
## it closes before it), so cars pick their lane there: the way beside the
## island has one lane fewer, the one beyond has them all, the inner one for
## turning at the next junction. A cut too near a junction is left out.
static func _island_cuts(street: Dictionary) -> void:
	var stations: PackedFloat32Array = street.stations
	var added := PackedFloat32Array()
	for jog in street.get("jogs", []):
		if jog.size() < 6 or int(jog[5]) != 1:
			continue
		var reach: float = float(jog[2]) + OPEN_PAST_M
		var ahead: float = 1.0 if int(jog[1]) == 0 else -1.0
		# Where it opens again past the island, unless the block is too
		# short (StopSites.lane_jog): then it stays closed to the junction.
		var at_cuts: Array = [float(jog[0]) - ahead * reach]
		if jog.size() <= 7 or int(jog[7]) == 1:
			at_cuts.append(float(jog[0]) + ahead * reach)
		for at in at_cuts:
			if at <= MIN_STREET_M + 1.0 or street.length - at <= MIN_STREET_M + 1.0:
				continue
			var clear := true
			for other in stations:
				clear = clear and absf(other - at) > MIN_STREET_M + 1.0
			if clear:
				added.append(at)
	stations.append_array(added)
	street.stations = stations


func _set_controls(busy: Dictionary, origin_km: Vector2) -> void:
	var nodes: int = node_points.size()
	node_control.resize(nodes)
	node_automatic.resize(nodes)
	node_main.resize(nodes)
	node_chosen.resize(nodes)
	node_offset.resize(nodes)
	way_control.resize(way_from.size())
	way_phase.resize(way_from.size())
	way_stop.resize(way_from.size())
	way_stop.fill(STOP_BACK_M)
	way_line.resize(way_from.size())
	way_line.fill({})
	var wanted: Array = []
	var lit: Array = []
	for node in range(nodes):
		node_curves.append([])
		var arms: Array = _arms(node)
		node_arms.append(arms)
		var classes: Array = arms.map(func(arm: Dictionary) -> String: return arm.class)
		var control: String = Junctions.control(classes, Junctions.busy_at(busy, origin_km + node_points[node] * 0.001))
		if arms.size() >= 3 and _lit_here(origin_km + node_points[node] * 0.001):
			node_automatic[node] = Junctions.SIGNALS # a crossing to an island
			continue
		if control == Junctions.SIGNALS:
			wanted.append([classes, node_points[node].length() * 0.001, node_points[node] * 0.001])
			lit.append(node)
			continue
		node_automatic[node] = control
	var kept: Array[bool] = Junctions.space_lights(wanted)
	for index in range(lit.size()):
		node_automatic[lit[index]] = Junctions.SIGNALS if kept[index] else Junctions.unlit(wanted[index][0])
	apply_choices([], origin_km)


func _lit_here(point_km: Vector2) -> bool:
	for point in lit_points:
		if point.distance_to(point_km) < 0.015:
			return true
	return false


## Control every junction automatically, or as the player chose (RegionData's
## junction_controls). Cars already on their way in carry on.
func apply_choices(choices: Array, origin_km: Vector2) -> void:
	revision += 1
	_rivals = []
	way_control.fill(FREE)
	for node in range(node_points.size()):
		var control: String = node_automatic[node]
		var main := Vector2.ZERO
		node_chosen[node] = 0
		if control != Junctions.NONE:
			for choice in choices:
				if Junctions.CHOICES.has(choice.control) and ((choice.point - origin_km) * 1000.0).distance_to(node_points[node]) < Junctions.MATCH_KM * 1000.0:
					control = choice.control
					main = choice.main
					node_chosen[node] = 1
		_control_node(node, control, node_arms[node], main)


## The same streets under other choices; these lanes stay as they are. Only the
## junctions and who goes first there: no lanes to drive in.
func controlled(choices: Array, origin_km: Vector2):
	var result = get_script().new()
	for field in ["node_points", "node_out", "node_in", "way_from", "way_to", "way_class", "way_section", "way_length", "way_speed", "way_tracks", "way_transit", "way_no_cars", "way_jogs", "way_pocket", "way_closed", "way_source", "sources", "node_automatic", "node_arms", "node_control", "node_main", "node_chosen", "node_offset", "way_control", "way_phase"]:
		result.set(field, get(field))
	result.apply_choices(choices, origin_km)
	return result


## Grid cells (CELL_M) with the junctions in them and the stretches of way
## through them: {nodes: cell -> [node], ways: cell -> [[way, a, b]]}.
func lookup() -> Dictionary:
	if not _lookup.is_empty():
		return _lookup
	var nodes: Dictionary = {}
	for node in range(node_points.size()):
		var cell := Vector2i((node_points[node] / CELL_M).floor())
		if not nodes.has(cell):
			nodes[cell] = []
		nodes[cell].append(node)
	var ways: Dictionary = {}
	for way in range(way_tracks.size()):
		var points: PackedVector2Array = way_tracks[way][0].points
		for index in range(1, points.size()):
			for cell in cells_along(points[index - 1], points[index], 10.0):
				if not ways.has(cell):
					ways[cell] = []
				ways[cell].append([way, points[index - 1], points[index]])
	_lookup = {"nodes": nodes, "ways": ways} # set when done: workers share lanes
	return _lookup


static func cells_along(a: Vector2, b: Vector2, reach: float) -> Array:
	var result: Array = []
	var box := Rect2(a, Vector2.ZERO).expand(b).grow(reach)
	for x in range(floori(box.position.x / CELL_M), floori(box.end.x / CELL_M) + 1):
		for y in range(floori(box.position.y / CELL_M), floori(box.end.y / CELL_M) + 1):
			result.append(Vector2i(x, y))
	return result


## The junction nearest to a point (metres), within `reach`, that can have signs
## or lights; -1 for none.
func pick(point: Vector2, reach: float) -> int:
	var best := -1
	for node in range(node_points.size()):
		var distance: float = node_points[node].distance_to(point)
		if distance < reach and node_automatic[node] != Junctions.NONE:
			best = node
			reach = distance
	return best


## The direction of the road that now gives way at a crossing of two roads;
## zero where there is no choice (a street ending at another).
func side_direction(node: int) -> Vector2:
	if node_arms[node].size() != 4:
		return Vector2.ZERO
	var best := Vector2.ZERO
	for arm in node_arms[node]:
		if best == Vector2.ZERO or absf(arm.direction.dot(node_main[node])) < absf(best.dot(node_main[node])):
			best = arm.direction
	return best


## The streets meeting at a junction: their class, direction out and ways in.
## Two streets on one line are one.
func _arms(node: int) -> Array:
	var result: Array = []
	for way in node_out[node]:
		var direction: Vector2 = way_tracks[way][0].heading_at_start()
		var same: Dictionary = {}
		for arm in result:
			if arm.direction.dot(direction) > 0.96:
				same = arm
		var arm_class: String = Junctions.TRANSITWAY if way_no_cars[way] == 1 else way_class[way]
		if same.is_empty():
			result.append({"class": arm_class, "direction": direction, "length": way_length[way], "ways": [way ^ 1]})
			continue
		same.ways.append(way ^ 1)
		if Junctions.RANK[arm_class] > Junctions.RANK[same.class]:
			same.class = arm_class
	return result


## `wanted`: the direction of the road that goes first, or zero.
func _control_node(node: int, control: String, arms: Array, wanted: Vector2 = Vector2.ZERO) -> void:
	node_control[node] = control
	node_main[node] = Vector2.ZERO
	if control == Junctions.NONE:
		return
	# The main road: the two biggest streets, as straight on as can be; between
	# equals the one with the longer blocks.
	var main: Array = []
	var best := -INF
	var classes: Array = arms.map(func(arm: Dictionary) -> String: return arm.class)
	for a in range(arms.size()):
		for b in range(a + 1, arms.size()):
			var ranks: int = Junctions.rank_of(arms[a].class, classes) + Junctions.rank_of(arms[b].class, classes)
			var score: float = ranks * 4.0 - arms[a].direction.dot(arms[b].direction) * 3.0 + minf(1.0, (arms[a].length + arms[b].length) / 500.0)
			if wanted != Vector2.ZERO:
				score = absf(arms[a].direction.dot(wanted)) + absf(arms[b].direction.dot(wanted)) - arms[a].direction.dot(arms[b].direction)
			if score > best:
				best = score
				main = [a, b]
	node_main[node] = arms[main[0]].direction
	# A green wave along the streets.
	node_offset[node] = fposmod(-(node_points[node].x + node_points[node].y) / 12.0, CYCLE)
	for index in range(arms.size()):
		var on_main: bool = main.has(index)
		for way in arms[index].ways:
			way_phase[way] = 0 if on_main else 1
			match control:
				Junctions.SIGNALS: way_control[way] = LIGHT
				Junctions.ALL_STOP: way_control[way] = HALT_ALL
				Junctions.STOP: way_control[way] = FREE if on_main else HALT
				Junctions.YIELD: way_control[way] = FREE if on_main else GIVE_WAY


## The light a way sees at `time`: 2 green, 1 yellow, 0 red.
func light(way: int, time: float) -> int:
	var at: float = fposmod(time + node_offset[way_to[way]], CYCLE)
	if way_phase[way] == 1:
		at -= GREEN[0] + YELLOW + ALL_RED
	if at < 0.0:
		return 0
	if at < GREEN[way_phase[way]]:
		return 2
	return 1 if at < GREEN[way_phase[way]] + YELLOW else 0


## Seconds an average car loses at the end of a way, with `traffic` cars an hour
## coming along the ways it has to let by (`rivals`).
static func wait_seconds(control: int, phase: int, traffic: float) -> float:
	match control:
		LIGHT:
			var red: float = CYCLE - GREEN[phase]
			return red * red / (2.0 * CYCLE) + 3.0
		HALT: return minf(MAX_WAIT, 5.0 + _gap_wait(traffic, 6.0))
		GIVE_WAY: return minf(MAX_WAIT, 2.0 + _gap_wait(traffic, 5.0))
		HALT_ALL: return minf(MAX_WAIT, 5.0 + 2.0 / maxf(0.02, 1.0 - traffic / ALL_STOP_FLOW))
	return 0.0


## Seconds until a gap of `gap` seconds in randomly spaced traffic.
static func _gap_wait(traffic: float, gap: float) -> float:
	var rate: float = minf(traffic, 3600.0) / 3600.0
	return 0.0 if rate < 0.0001 else (exp(rate * gap) - 1.0) / rate - gap


## The ways whose cars a way has to let by at its end.
func rivals(way: int) -> PackedInt32Array:
	if _rivals.is_empty():
		var found: Array[PackedInt32Array] = []
		for other in range(way_from.size()):
			found.append(_find_rivals(other))
		_rivals = found # set when done: workers share lanes
	return _rivals[way]


func _find_rivals(way: int) -> PackedInt32Array:
	var result := PackedInt32Array()
	if way_control[way] == FREE or way_control[way] == LIGHT:
		return result
	for other in node_in[way_to[way]]:
		if other != way and (way_control[way] == HALT_ALL or way_control[other] == FREE):
			result.append(other)
	return result


## Cars wait at the painted lines (StreetDetailGeometry's stop_lines, km).
func place_lines(lines: Array, origin_km: Vector2) -> void:
	var cells: Dictionary = {}
	for line in lines:
		var cell := Vector2i(((line.node - origin_km) * 1000.0 / 10.0).floor())
		if not cells.has(cell):
			cells[cell] = []
		cells[cell].append(line)
	for way in range(way_from.size()):
		way_line[way] = {}
		way_stop[way] = STOP_BACK_M
		if node_control[way_to[way]] == Junctions.NONE:
			continue
		var node: Vector2 = node_points[way_to[way]]
		var track: Track = way_tracks[way][0]
		var heading: Vector2 = track.heading_at_end()
		var cell := Vector2i((node / 10.0).floor())
		for dx in range(-1, 2):
			for dy in range(-1, 2):
				for line in cells.get(cell + Vector2i(dx, dy), []):
					if line.direction.dot(heading) < -0.95 and ((line.node - origin_km) * 1000.0).distance_to(node) < MERGE_M + 0.6:
						way_line[way] = line
						if line.has("crossing"):
							line["crossing_m"] = line.crossing.map(func(end: Vector2) -> Vector2: return (end - origin_km) * 1000.0)
						# How far before the lane's end the line crosses it.
						var back: float = (track.points[-1] - (line.point - origin_km) * 1000.0).dot(heading)
						way_stop[way] = clampf(back + CAR_FRONT_M, 2.0, 25.0)


## Whether cars on two ways through a junction would meet.
func conflict(a: Track, b: Track) -> bool:
	var key := Vector2i(mini(a.curve_id, b.curve_id), maxi(a.curve_id, b.curve_id))
	if _conflicts.has(key):
		return _conflicts[key]
	var result := false
	for i in range(1, a.points.size()):
		for j in range(1, b.points.size()):
			if not result:
				var near: PackedVector2Array = Geometry2D.get_closest_points_between_segments(a.points[i - 1], a.points[i], b.points[j - 1], b.points[j])
				result = near[0].distance_to(near[1]) < CLEARANCE_M
	_conflicts[key] = result
	return result


## Streets ending partway along another (not over or under it) join it there.
func _find_tees(streets: Array) -> void:
	var cells: Dictionary = {}
	for street_id in range(streets.size()):
		var street: Dictionary = streets[street_id]
		if street.separated:
			continue
		var station := 0.0
		for index in range(1, street.line.size()):
			var a: Vector2 = street.line[index - 1]
			var b: Vector2 = street.line[index]
			var box := Rect2(a, Vector2.ZERO).expand(b).grow(TEE_M)
			for x in range(floori(box.position.x / CELL_M), floori(box.end.x / CELL_M) + 1):
				for y in range(floori(box.position.y / CELL_M), floori(box.end.y / CELL_M) + 1):
					var cell := Vector2i(x, y)
					if not cells.has(cell):
						cells[cell] = []
					cells[cell].append([street_id, a, b, station])
			station += a.distance_to(b)
	for street_id in range(streets.size()):
		if streets[street_id].class == Roads.HIGHWAY:
			continue
		for end in [streets[street_id].line[0], streets[street_id].line[-1]]:
			for entry in cells.get(Vector2i(floori(end.x / CELL_M), floori(end.y / CELL_M)), []):
				if entry[0] == street_id:
					continue
				var closest: Vector2 = Geometry2D.get_closest_point_to_segment(end, entry[1], entry[2])
				if closest.distance_to(end) > TEE_M:
					continue
				var station: float = entry[3] + Vector2(entry[1]).distance_to(closest)
				var other: Dictionary = streets[entry[0]]
				if station > MIN_STREET_M and other.length - station > MIN_STREET_M:
					var stations: PackedFloat32Array = other.stations
					stations.append(station)
					other.stations = stations


func _node(point: Vector2, lookup: Dictionary) -> int:
	var cell := Vector2i(floori(point.x / MERGE_M), floori(point.y / MERGE_M))
	var best := -1
	var best_distance := MERGE_M
	for dx in range(-1, 2):
		for dy in range(-1, 2):
			for id in lookup.get(cell + Vector2i(dx, dy), []):
				var distance: float = node_points[id].distance_to(point)
				if distance < best_distance:
					best = id
					best_distance = distance
	if best >= 0:
		return best
	if not lookup.has(cell):
		lookup[cell] = []
	lookup[cell].append(node_points.size())
	node_points.append(point)
	node_out.append([])
	node_in.append([])
	return node_points.size() - 1


func _add_street(street: Dictionary, line: PackedVector2Array, part: int, lookup: Dictionary, from_m: float = 0.0) -> void:
	var length: float = _length(line)
	var a: int = _node(line[0], lookup)
	var b: int = _node(line[-1], lookup)
	if a == b and length < 20.0:
		return
	for direction in range(2):
		var way: int = way_from.size()
		way_from.append(a if direction == 0 else b)
		way_to.append(b if direction == 0 else a)
		way_class.append(street.class)
		way_section.append(street.get("section", Section.preset_id(street.class, int(street.lanes))))
		way_speed.append(street.speed)
		way_length.append(length)
		way_source.append(sources.size() - 1)
		node_out[way_from[way]].append(way)
		node_in[way_to[way]].append(way)
		var path: PackedVector2Array = line.duplicate()
		if direction == 1:
			path.reverse()
		var jogs: Array = []
		for jog in street.get("jogs", []):
			var station: float = float(jog[0]) - from_m
			if int(jog[1]) != direction or station < -float(jog[2]) - float(jog[4]) or station > length + float(jog[2]) + float(jog[4]):
				continue
			jogs.append([station if direction == 0 else length - station, jog[2], jog[3], jog[4], jog[5] if jog.size() > 5 else 0, jog[6] if jog.size() > 6 else 0])
		way_jogs.append(jogs)
		way_pocket.append(0) # set once every way is known (_build)
		# An island standing in the inner car lane (no parking lane to swing
		# into): that lane is closed along the way (cut short past the
		# island, _island_cuts), cars keep to the others.
		var closed_inner: bool = jogs.any(func(one: Array) -> bool: return int(one[4]) == 1 and float(one[0]) + float(one[1]) > 0.0 and float(one[0]) - float(one[1]) < length)
		var tracks: Array = []
		var transit: Array = []
		var closed_done := false
		var moving: Array = Section.moving(way_section[way], 1, way & 1) # forward ways (even) keep to the right side
		# Beside a tram or bus lane the island stands in the inner car lane;
		# where a tram shares the inner car lane, in the next one out.
		var close_at: int = 1 if not moving.is_empty() and moving[0][0] == Section.CAR else 0
		var car_index := 0
		for placed in moving:
			var track := Track.new()
			track.points = path
			track.way = way
			track.kind = placed[0]
			track.offset = float(placed[1])
			if placed[0] == Section.CAR:
				car_index += 1
				if closed_inner and not closed_done and car_index - 1 == close_at and Section.car_lanes(way_section[way], 1) >= 2:
					closed_done = true
					continue
				track.lane = tracks.size()
				tracks.append(track)
			else:
				track.lane = TRANSIT_LANE + transit.size()
				transit.append(track)
			track.key = "%s:%d:%d:%d" % [street.key, part, direction, track.lane]
		way_no_cars.append(1 if tracks.is_empty() else 0)
		if tracks.is_empty():
			# A transit-only street: its innermost transit lane is its lane.
			var only: Track = transit.pop_front() if not transit.is_empty() else Track.new()
			if only.points.is_empty():
				only.points = path
				only.way = way
				only.offset = 0.35 + Section.LANE_M * 0.5
				only.key = "%s:%d:%d:0" % [street.key, part, direction]
			only.lane = 0
			tracks.append(only)
		way_tracks.append(tracks)
		way_transit.append(transit)
		way_closed.append(1 if closed_done else 0)


## The way's own lane for `kind` (StreetCrossSection.BUS or TRAM), or null.
## Buses have a tram lane on a street with cars for theirs too.
func transit_track(way: int, kind: String) -> Track:
	if way < 0 or way >= way_transit.size():
		return null
	for track in way_transit[way]:
		if track.kind == kind:
			return track
	if way_no_cars[way] == 1 and way_tracks[way][0].kind == kind:
		return way_tracks[way][0]
	if kind == Section.BUS and way_no_cars[way] == 0:
		for track in way_transit[way]:
			if track.kind == Section.TRAM:
				return track
	return null


func _lay_tracks(way: int) -> void:
	var start: float = minf(_mouth(way_from[way], way), way_length[way] * 0.4)
	var finish: float = way_length[way] - minf(_mouth(way_to[way], way), way_length[way] * 0.4)
	for track in way_tracks[way] + way_transit[way]:
		var offset: float = track.offset
		var line: PackedVector2Array = _cut(track.points, start, finish)
		# Car lanes outside a stop's island swing round it: all of them where
		# a tram or bus lane has the middle of the street.
		var outside: bool = track.lane > 0 or (not way_transit[way].is_empty() and way_transit[way][0].offset < track.offset)
		if outside and track.lane < TRANSIT_LANE and not way_jogs[way].is_empty():
			track.set_points(_jogged(line, offset, way_jogs[way], start))
		else:
			track.set_points(_offset(line, offset))


## Where the islands of `jogs` (StopSites.lane_jogs) lie on a street's path
## (km): [station (m), 0 if their vehicles travel along the path else 1,
## half length, shift, taper, 1 if it closes the inner car lane].
static func _jogs_on(path: PackedVector2Array, jogs: Array) -> Array:
	var result: Array = []
	for jog in jogs:
		var point: Vector2 = jog[0]
		var along := 0.0
		for index in range(1, path.size()):
			var a: Vector2 = path[index - 1]
			var b: Vector2 = path[index]
			var length: float = a.distance_to(b)
			var closest: Vector2 = Geometry2D.get_closest_point_to_segment(point, a, b)
			if length > 0.0 and point.distance_to(closest) < StopSites.LINK_REACH_KM:
				var direction: int = 0 if (b - a).dot(jog[1]) >= 0.0 else 1
				result.append([(along + a.distance_to(closest)) * 1000.0, direction, jog[2], jog[3], jog[4], jog[5] if jog.size() > 5 else 0, jog[7] if jog.size() > 7 else 0, jog[9] if jog.size() > 9 else 1])
				break
			along += length
	return result


## A lane `offset` to the right of `line`, swung out further by the jogs
## ([station, half, shift, taper], stations less `start`): eased over each
## taper, points added along it so the swing is smooth.
static func _jogged(line: PackedVector2Array, offset: float, jogs: Array, start: float) -> PackedVector2Array:
	var marks: Array = []
	for jog in jogs:
		var middle: float = float(jog[0]) - start
		var half: float = jog[1]
		var taper: float = jog[3]
		for side in [-1.0, 1.0]:
			var step := 0.0
			while step <= taper:
				marks.append(middle + side * (half + step))
				step += 2.5
	marks.sort()
	var points := PackedVector2Array()
	var stations := PackedFloat32Array()
	var along := 0.0
	var mark := 0
	for index in range(line.size()):
		if index > 0:
			var a: Vector2 = line[index - 1]
			var length: float = a.distance_to(line[index])
			while mark < marks.size() and marks[mark] < along + length:
				if marks[mark] > along and length > 0.0 and marks[mark] - stations[-1] > 0.01:
					points.append(a.lerp(line[index], (marks[mark] - along) / length))
					stations.append(marks[mark])
				mark += 1
			along += length
		while index == 0 and mark < marks.size() and marks[mark] <= 0.0:
			mark += 1
		points.append(line[index])
		stations.append(along)
	var offsets := PackedFloat32Array()
	for station in stations:
		var extra := 0.0
		for jog in jogs:
			var away: float = absf(station - (float(jog[0]) - start)) - float(jog[1])
			extra += float(jog[2]) * (1.0 if away <= 0.0 else smoothstep(float(jog[3]), 0.0, away))
		offsets.append(offset + extra)
	return _offset(points, offset, offsets)


## How far from the junction a way's lanes end: clear of the streets across it.
func _mouth(node: int, way: int) -> float:
	var reach := 1.0
	var arms := 0
	for other in node_out[node]:
		arms += 1
		if other / 2 != way / 2:
			reach = maxf(reach, Section.carriageway(way_section[other]) * 0.5 + 3.0)
	if arms == 2 and _lanes_change(node):
		return LANE_CHANGE_M # a lane opening or closing past an island: room to move across
	return reach if arms > 2 else (4.0 if arms == 2 else 1.0)


## Whether the ways through a node have different numbers of car lanes.
func _lanes_change(node: int) -> bool:
	var counts: Dictionary = {}
	for way in node_out[node] + node_in[node]:
		counts[way_tracks[way].size()] = true
	return counts.size() > 1


## The curve from a lane into a lane of another way, made when first driven.
func curve(from: Track, to: Track) -> Track:
	var key: Array = [from.way, from.lane, to.way, to.lane]
	if _curves.has(key):
		return _curves[key]
	var a: Vector2 = from.points[-1]
	var b: Vector2 = to.points[0]
	var leaving: Vector2 = from.heading_at_end()
	var entering: Vector2 = to.heading_at_start()
	var handle: float = maxf(a.distance_to(b) * 0.39, 1.0)
	var line := PackedVector2Array()
	for step in range(9):
		line.append(a.bezier_interpolate(a + leaving * handle, b - entering * handle, b, step / 8.0))
	var result := Track.new()
	result.set_points(line)
	result.way = to.way
	result.lane = to.lane
	result.target = to
	result.source = from
	result.bend = leaving.angle_to(entering)
	var bend: float = absf(result.bend)
	if bend > 0.2:
		# About 2.5 m/s2 sideways on the turn's radius.
		result.turn_speed = clampf(sqrt(2.5 * result.length / bend), 2.5, 25.0)
	result.ramp = (way_class[from.way] == Roads.HIGHWAY) != (way_class[to.way] == Roads.HIGHWAY)
	result.curve_id = curves.size()
	curves.append(result)
	node_curves[way_to[from.way]].append(result)
	_curves[key] = result
	return result


## Turn shares at a junction: for each way in, the cars per hour leaving by each
## way out (node_out order) and, last, those ending their trip there; the final
## row is the trips starting there. Every street's in- and outflow is kept
## exactly where the junction allows it; turning back only happens when nothing
## else adds up (a dead end).
func turns(node: int, flow: PackedFloat32Array) -> Array:
	var entering: Array = node_in[node]
	var leaving: Array = node_out[node]
	var total_in := 0.0
	var total_out := 0.0
	for way in entering:
		total_in += flow[way]
	for way in leaving:
		total_out += flow[way]
	var rows: Array = []
	for row in range(entering.size() + 1):
		var starting: bool = row == entering.size()
		var values := PackedFloat32Array()
		for way in leaving:
			values.append(flow[way] * (0.0001 if not starting and way / 2 == entering[row] / 2 else 1.0))
		values.append(0.0 if starting else maxf(0.0, total_in - total_out))
		rows.append(values)
	for _pass in range(12):
		for row in range(rows.size()):
			var wanted: float = flow[entering[row]] if row < entering.size() else maxf(0.0, total_out - total_in)
			var sum := 0.0
			for value in rows[row]:
				sum += value
			var scale: float = wanted / sum if sum > 0.0 else 0.0
			for column in range(leaving.size() + 1):
				rows[row][column] *= scale
		for column in range(leaving.size() + 1):
			var wanted: float = flow[leaving[column]] if column < leaving.size() else maxf(0.0, total_in - total_out)
			var sum := 0.0
			for row in rows:
				sum += row[column]
			if sum > 0.0:
				for row in range(rows.size()):
					rows[row][column] *= wanted / sum
	return rows


static func _length(line: PackedVector2Array) -> float:
	var result := 0.0
	for index in range(1, line.size()):
		result += line[index - 1].distance_to(line[index])
	return result


static func _cut(line: PackedVector2Array, start: float, finish: float) -> PackedVector2Array:
	var result := PackedVector2Array()
	var along := 0.0
	for index in range(1, line.size()):
		var a: Vector2 = line[index - 1]
		var b: Vector2 = line[index]
		var length: float = a.distance_to(b)
		if along + length > start and along < finish and length > 0.0:
			if result.is_empty():
				result.append(a.lerp(b, clampf((start - along) / length, 0.0, 1.0)))
			result.append(a.lerp(b, clampf((finish - along) / length, 0.0, 1.0)))
		along += length
	return result


## A line moved to the right of travel, corners mitred; `offsets`, if
## given, per point.
static func _offset(line: PackedVector2Array, offset: float, offsets: PackedFloat32Array = PackedFloat32Array()) -> PackedVector2Array:
	var result := PackedVector2Array()
	for index in range(line.size()):
		var before: Vector2 = (line[index] - line[index - 1]).normalized() if index > 0 else Vector2.ZERO
		var after: Vector2 = (line[index + 1] - line[index]).normalized() if index < line.size() - 1 else before
		if index == 0:
			before = after
		var along: Vector2 = (before + after).normalized()
		if along == Vector2.ZERO:
			along = before
		var reach: float = (offsets[index] if not offsets.is_empty() else offset) / maxf(0.5, along.dot(before))
		result.append(line[index] + Vector2(-along.y, along.x) * reach)
	return result


static func _bounds(points: PackedVector2Array) -> Rect2:
	var result := Rect2(points[0], Vector2.ZERO)
	for point in points:
		result = result.expand(point)
	return result
