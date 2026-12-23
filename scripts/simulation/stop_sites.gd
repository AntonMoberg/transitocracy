extends RefCounted
## How a bus or tram stop meets its street: the stretch of street a stop
## takes over (its "site"), shared by the City view, parked cars and the
## cars' lanes so they all agree on where the platform is.
##
## A site is one side of a stop, the side its vehicles keep right on; a stop
## served both ways (a line that runs back and forth) has one each side.
## Kinds:
## - BULB: the sidewalk is built out across the parking lane to the travel
##   lane for the platform's length, tapering back to the kerb at its ends.
##   Buses and trams halt in their lane beside it.
## - ISLAND: a tram on a street of two or more lanes each way runs in the
##   inner lane, as does a bus in a bus or tram lane beside the middle, so
##   its platform is a refuge island beside that lane. The island stands
##   just past the junction its vehicles have crossed (far side), its square
##   end at the crosswalk, so riders reach it over the junction's crossing
##   (signalled where its street has two or more car lanes each way), never
##   across the traffic mid-block. The lanes outside it swing out by the
##   island's width into the parking lane where there is one; where there
##   is none the island takes the inner car lane's room: that lane starts
##   past the island and tapers in, a turning lane at the next junction.
## - KERB: a bus on a street with no parking lane halts at the kerb in its
##   lane; the stop is a painted box and a shelter on the sidewalk.
##
## A bus stop beside a tram stop (same side, within SHARE_M) shares the tram's
## platform: its site is marked `shared` with the tram's kind, nothing of its
## own is built, and buses halt in the tram's lane at the island.
##
## Distances along and across the street are metres; points are km, as the
## region's. `right` points from the street's centre to the site's side.

const Section = preload("res://scripts/simulation/street_cross_section.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")
const Streets = preload("res://scripts/simulation/transit_streets.gd")

const BULB := "bulb"
const ISLAND := "island"
const KERB := "kerb"
## Where a bulb would cover a driveway or a lot's entrance: nothing is built;
## the parking is cleared along the stop and riders board from the kerb
## across it (a bus or tram halts in its lane beside it).
const STREET := "street"
const Driveways = preload("res://scripts/ui/driveways.gd")
const ParkingLots = preload("res://scripts/ui/parking_lots.gd")
## A lot's entrance keeps this much kerb clear either side of its middle (m);
## a drive says its own.
const LOT_ENTRANCE_CLEAR_M := 4.0
## Platform length, by mode: as long as the vehicle (TransitFleet's
## TRAM_LENGTH and BUS_LENGTH).
const PLATFORM_M := {"Bus": 12.0, "Tram": 30.0}
## A bulb's ends slope from its edge back to the kerb over this length.
const BULB_TAPER_M := 4.0
## An island's ends come to a point over this length.
const NOSE_M := 3.0
## The lanes beside an island swing out over this length, each end (it may
## start back across a junction: only the platform keeps clear of one).
const LANE_TAPER_M := 15.0
## A lane an island closes opens again this far past its nose (where cars
## start across: TrafficLanes), if its block leaves at least TURN_LANE_MIN_M
## of it before the next junction's crosswalk; else it stays closed there.
const LANE_OPENS_M := 6.0
const TURN_LANE_MIN_M := 15.0
## An island is as wide as a parking lane, so the lanes beside it swing
## into the parking lane and the kerb stays where it is.
const ISLAND_M := Section.PARKING_M
## A bus stop this close to a tram stop's site on the same side shares it (m);
## a new stop this close to one of the other mode is placed on it (SNAP_M),
## and one this close to one of its own across the street mirrors it
## (MIRROR_M: only near-misses, so stops can still be staggered on purpose).
const SHARE_M := 16.0
const SNAP_M := 30.0
const MIRROR_M := 8.0
## A stop's street is looked for this close to the stop (km).
const LINK_REACH_KM := 0.004
## The inner lane's outer edge, from the centre line (m).
const INNER_EDGE_M := 0.35 + Section.LANE_M


## The kind of site a stop of `mode` gets on a street of this class and
## lanes, or of `section` (StreetCrossSection) when given: a tram pair in the
## middle gets an island, a bus lane or tram track at the kerb a kerb stop.
## `side`: the side of the street the stop stands on (Section.SIDE_RIGHT/LEFT).
static func kind_for(mode: String, road_class: String, lanes: int, section: String = "", side: int = Section.SIDE_RIGHT) -> String:
	var street: String = section if section != "" else road_class
	if section != "":
		var moving: Array = Section.moving(section, lanes, side)
		# A busway or tramway: platforms at its kerbs.
		if Section.transit_only(section):
			return KERB
		# Its own lane beside the middle: an island. A bus's own lane is a
		# bus lane or the tram's (a tram lane is the buses' too).
		var own: Array = [Section.TRAM] if mode == "Tram" else [Section.BUS, Section.TRAM]
		if moving.size() > 1 and moving[0][0] in own:
			return ISLAND
		if not moving.is_empty() and moving[-1][0] in own:
			return KERB
	# A tram sharing the inner lane of a street built with parking and two
	# or more lanes each way (an arterial: TransitNetwork.tram_kerb_lane)
	# stops at an island, never at the kerb across the traffic: the lanes
	# outside swing into the parking lane, or where that has gone (to a
	# bike lane), the island takes the next lane's room.
	if mode == "Tram" and lanes >= 2 and Section.parking(road_class, lanes) > 0.0:
		return ISLAND
	return BULB if Section.parking(street, lanes, side) > 0.0 else KERB


## The section of the street of `road_class` at a point (km): the nearest
## road's, or a district street's (StreetCrossSection).
static func section_at(region, point: Vector2, road_class: String) -> String:
	if road_class != Roads.LOCAL:
		var best := LINK_REACH_KM
		var found: String = Section.preset_id(road_class, 1)
		for link in region.road_links:
			if link.road_class != road_class or link.points.size() < 2:
				continue
			var points: PackedVector2Array = link.points
			for index in range(1, points.size()):
				var distance: float = point.distance_to(Geometry2D.get_closest_point_to_segment(point, points[index - 1], points[index]))
				if distance < best:
					best = distance
					found = Section.link_section(link)
		return found
	var best := LINK_REACH_KM
	var found: String = Section.preset_id(Roads.LOCAL, 1)
	for neighborhood in region.neighborhoods:
		var layout = neighborhood.street_layout
		if layout == null or layout.treatments.is_empty() or not layout.bounds.grow(LINK_REACH_KM).has_point(point):
			continue
		for edge_id in range(layout.edges.size()):
			if layout.classes[edge_id] != Roads.LOCAL:
				continue
			var ends: Vector2 = layout.edges[edge_id]
			var path: PackedVector2Array = layout.edge_paths.get(edge_id, PackedVector2Array([layout.nodes[int(ends.x)], layout.nodes[int(ends.y)]]))
			for index in range(1, path.size()):
				var distance: float = point.distance_to(Geometry2D.get_closest_point_to_segment(point, path[index - 1], path[index]))
				if distance < best:
					best = distance
					found = Section.edge_section(layout, edge_id)
	return found


## Travel lanes each way of the street at a point: the nearest main road of
## the class, or 1 for a local street.
static func lanes_at(region, point: Vector2, road_class: String) -> int:
	if road_class == Roads.LOCAL:
		return 1
	var best := LINK_REACH_KM
	var lanes := 1
	for link in region.road_links:
		if link.road_class != road_class or link.points.size() < 2:
			continue
		var points: PackedVector2Array = link.points
		for index in range(1, points.size()):
			var distance: float = point.distance_to(Geometry2D.get_closest_point_to_segment(point, points[index - 1], points[index]))
			if distance < best:
				best = distance
				lanes = int(link.lanes_per_direction)
	return lanes


## Stops of the city served both ways: those of a line that runs back and forth.
static func both_ways(region) -> Dictionary:
	var result: Dictionary = {}
	for line in region.transit_lines:
		if not bool(line.get("loop", false)):
			for stop_id in line.get("stop_ids", []):
				result[int(stop_id)] = true
	return result


## Every bus and tram stop site in a city.
static func for_city(region, city_id: int) -> Array:
	var result: Array = []
	var twice: Dictionary = both_ways(region)
	var ends: Dictionary = _line_ends(region)
	var stops: Dictionary = {}
	for stop in region.transit_stops:
		if int(stop.city_id) != city_id or not PLATFORM_M.has(String(stop.mode)):
			continue
		var road_class: String = String(stop.get("road_class", Roads.LOCAL))
		var lanes: int = lanes_at(region, stop.point, road_class)
		var section: String = section_at(region, stop.point, road_class)
		var side: int = int(stop.get("side", 1))
		for sign in ([side, -side] if twice.has(int(stop.id)) else [side]):
			var one: Dictionary = site(stop, lanes, sign, section)
			if String(one.kind) == BULB and _covers_entrance(one, entrances(region, city_id)):
				one.kind = STREET
			stops[int(stop.id)] = stop
			result.append(one)
	_share(result)
	# Islands to their junctions, once the stops sharing them are known: a
	# line ending at any of them keeps the island on its route.
	for one in result:
		if String(one.kind) != ISLAND or one.has("shared"):
			continue
		var sharing: Array = result.filter(func(other: Dictionary) -> bool: return int(other.get("shared", -1)) == int(one.stop_id) and Vector2(other.along).dot(one.along) > 0.7)
		var onward := Vector2.ZERO
		var torn := false # lines ending here run off both ways: it stays
		for id in [int(one.stop_id)] + sharing.map(func(other: Dictionary) -> int: return int(other.stop_id)):
			var way: Vector2 = ends.get(id, Vector2.ZERO)
			if way == Vector2.ZERO:
				continue
			torn = torn or (onward != Vector2.ZERO and onward.dot(way) < 0.0)
			onward = way
		if torn:
			continue
		_to_junction(region, one, stops[int(one.stop_id)], onward)
		for other in sharing:
			for field in ["point", "shift_m", "square_end", "junction"]:
				if one.has(field):
					other[field] = one[field]
	return result


## Where drives and lots' entrances meet the city's streets: [mouth (km, at
## the block's edge), out (unit, towards the street), clear (m, half the
## kerb kept clear)] each; read once until the city's buildings change.
static func entrances(region, city_id: int) -> Array:
	var key_parts: Array = [region.road_geometry_revision, city_id]
	for id in region.cities[city_id]["neighborhood_ids"]:
		var neighborhood = region.neighborhoods[id]
		key_parts.append([neighborhood.buildings.size(), neighborhood.building_model_version, neighborhood.development_plan.completed_phase if neighborhood.development_plan != null else -1])
	var key: int = hash(key_parts)
	var cache: Dictionary = region.get_meta("stop_entrances") if region.has_meta("stop_entrances") else {}
	if cache.get(city_id, {}).get("key", 0) == key:
		return cache[city_id].entrances
	var found: Array = []
	for id in region.cities[city_id]["neighborhood_ids"]:
		var neighborhood = region.neighborhoods[id]
		if neighborhood.street_layout == null:
			continue
		for parking in ParkingLots.for_neighborhood(neighborhood):
			for entrance in parking.entrances:
				found.append([entrance.at, entrance.out, LOT_ENTRANCE_CLEAR_M])
		for drive in Driveways.for_neighborhood(neighborhood):
			found.append([drive.entrance.at, drive.entrance.out, float(drive.entrance.clear)])
	cache[city_id] = {"key": key, "entrances": found}
	region.set_meta("stop_entrances", cache)
	return found


## Whether a bulb at `site` would cover one of `entrances` on its side: a
## mouth just behind its kerb, facing the street, within the bulb's length.
static func _covers_entrance(site: Dictionary, entrances: Array) -> bool:
	var reach: float = float(site.half_m) + BULB_TAPER_M
	for entrance in entrances:
		var away: Vector2 = (Vector2(entrance[0]) - Vector2(site.point)) * 1000.0
		var out_m: float = away.dot(site.right)
		if out_m < float(site.kerb_m) - 1.0 or out_m > float(site.kerb_m) + 12.0:
			continue
		if Vector2(entrance[1]).dot(-Vector2(site.right)) < 0.7:
			continue
		if absf(away.dot(site.along)) < reach + float(entrance[2]):
			return true
	return false


## Whether a new stop at `snapped` would be a street stop for a driveway or
## lot entrance (on its side; a stop served both ways is checked when built).
static func street_stop(region, mode: String, snapped: Dictionary) -> bool:
	if not PLATFORM_M.has(mode) or snapped.is_empty():
		return false
	var road_class: String = String(snapped.get("road_class", Roads.LOCAL))
	var probe: Dictionary = snapped.duplicate()
	probe.id = -1
	probe.mode = mode
	var one: Dictionary = site(probe, lanes_at(region, snapped.point, road_class), int(snapped.get("side", 1)), section_at(region, snapped.point, road_class))
	return String(one.kind) == BULB and _covers_entrance(one, entrances(region, int(snapped.city_id)))


## Bus sites beside a tram site on the same side take on its platform.
static func _share(sites: Array) -> void:
	for bus in sites:
		if String(bus.mode) != "Bus":
			continue
		for tram in sites:
			if String(tram.mode) == "Tram" and tram.along.dot(bus.along) > 0.7 and tram.point.distance_to(bus.point) * 1000.0 < SHARE_M:
				bus.shared = int(tram.stop_id)
				for field in ["kind", "edge_m", "lanes", "road_class", "section"]:
					bus[field] = tram[field]
				break


## Where buses halt at a tram's island: [point (km), travel unit] per site.
static func shared_islands(region, city_id: int) -> Array:
	var result: Array = []
	for one in for_city(region, city_id):
		if one.has("shared") and String(one.kind) == ISLAND:
			result.append([one.point, one.along])
	return result


## One side of a stop. `sign` +1: right of the street's heading. `section`:
## its street's (section_at), or "" for its class's preset with `lanes`.
static func site(stop: Dictionary, lanes: int, sign: int, section: String = "") -> Dictionary:
	var road_class: String = String(stop.get("road_class", Roads.LOCAL))
	if section == "":
		section = Section.preset_id(road_class, lanes)
	var mode: String = String(stop.mode)
	var heading := Vector2.from_angle(float(stop.get("heading", 0.0)))
	var travel: Vector2 = heading * float(sign)
	# The street's right side is the one right of its heading.
	var side: int = Section.SIDE_RIGHT if sign > 0 else Section.SIDE_LEFT
	var kind: String = kind_for(mode, road_class, lanes, section, side)
	var parking: float = Section.parking(section, lanes, side)
	# An island stands beside the inner lane: its outer edge.
	var inner: Array = Section.layout(section, lanes, side).filter(func(placed: Array) -> bool: return placed[0] in Section.MOVING)
	var edge_m: float = (float(inner[0][2]) if not inner.is_empty() else INNER_EDGE_M) if kind == ISLAND else Section.travelway(section) * 0.5
	# The parking lane's inner edge: a bike lane may lie between it and the kerb.
	var parked: Array = Section.layout(section, lanes, side).filter(func(placed: Array) -> bool: return placed[0] == Section.PARKING)
	var kerb_m: float = Section.carriageway(section) * 0.5
	return {
		"stop_id": int(stop.id), "mode": mode, "kind": kind, "point": stop.point,
		"along": travel, "right": Vector2(-travel.y, travel.x), "sign": sign,
		"road_class": road_class, "lanes": lanes, "section": section, "half_m": float(PLATFORM_M[mode]) * 0.5,
		# Where the platform's edge meets the vehicle, and the kerb.
		"edge_m": edge_m, "kerb_m": kerb_m,
		"parking_m": parking,
		# From the kerb to the parking lane's inner edge (m).
		"parking_reach_m": kerb_m - float(parked[0][1]) if not parked.is_empty() else parking,
		# An island on a street with no parking lane widens it this much.
	}


## A point of the site: `along_m` ahead of the stop, `out_m` from the centre
## line towards its side.
static func at(site: Dictionary, along_m: float, out_m: float) -> Vector2:
	return site.point + (site.along * along_m + site.right * out_m) * 0.001


## The raised part, as a polygon (km): the bulb out to the travel lane, its
## paving across the verge to the sidewalk, or the island.
static func platform(site: Dictionary) -> PackedVector2Array:
	var half: float = site.half_m
	match String(site.kind):
		BULB:
			var back: float = site.kerb_m + Section.verge(site.get("section", site.road_class))
			var reach: float = half + BULB_TAPER_M
			return PackedVector2Array([at(site, -reach, back), at(site, -reach, site.kerb_m), at(site, -half, site.edge_m), at(site, half, site.edge_m), at(site, reach, site.kerb_m), at(site, reach, back)])
		ISLAND:
			var inner: float = site.edge_m
			var outer: float = inner + ISLAND_M
			var middle: float = (inner + outer) * 0.5
			# Its end at the junction square, on the crosswalk; the other a nose.
			match int(site.get("square_end", 0)):
				-1: return PackedVector2Array([at(site, -half - NOSE_M, inner), at(site, half, inner), at(site, half + NOSE_M, middle), at(site, half, outer), at(site, -half - NOSE_M, outer)])
				1: return PackedVector2Array([at(site, -half - NOSE_M, middle), at(site, -half, inner), at(site, half + NOSE_M, inner), at(site, half + NOSE_M, outer), at(site, -half, outer)])
			return PackedVector2Array([at(site, -half - NOSE_M, middle), at(site, -half, inner), at(site, half, inner), at(site, half + NOSE_M, middle), at(site, half, outer), at(site, -half, outer)])
	return PackedVector2Array()


## The stretch of kerb (and parking lane) the site takes over, as a zone for
## ParkedCars.in_zones: [kerb point, unit towards the centre, half length,
## reach] (km, unit, m, m); empty where it leaves the parking lane alone.
static func kerb_zone(site: Dictionary) -> Array:
	if float(site.parking_m) <= 0.0 or site.has("shared"):
		return []
	var half: float
	match String(site.kind):
		BULB:
			half = site.half_m + BULB_TAPER_M
		ISLAND:
			half = site.half_m + NOSE_M + LANE_TAPER_M
		STREET:
			half = site.half_m + 1.0
		_:
			return []
	var reach: float = float(site.get("parking_reach_m", site.parking_m)) + 1.0
	if String(site.kind) == ISLAND and site.has("block_m"):
		# An island at a junction: no parking along the rest of its block,
		# where a stall or two would be left beside the swinging lanes.
		var ahead: float = maxf(half, float(site.block_m))
		return [at(site, (ahead - half) * 0.5, site.kerb_m), -Vector2(site.right), (ahead + half) * 0.5, reach]
	return [at(site, 0.0, site.kerb_m), -Vector2(site.right), half, reach]


## How the lanes beside an island swing out: [stop point (km), travel unit,
## platform half length incl. noses (m), shift (m), taper (m), 1 where the
## island closes a car lane instead (no parking lane) else 0, the island's
## inner edge from the centre line (m), 1 where the lane it closes is the
## inner car lane (beside a tram or bus lane), so past the island it opens
## again as a turning lane else 0, how far its block runs on past it (m),
## 1 where the closed lane opens again before the next junction, 0 where
## the block is too short for that (it stays closed to the junction), the
## junction it stands past (km) or null mid-block]; empty for other sites.
static func lane_jog(site: Dictionary) -> Array:
	if String(site.kind) != ISLAND or site.has("shared"):
		return []
	var block: float = float(site.get("block_m", float(site.half_m) + NOSE_M + LANE_TAPER_M))
	var opens: int = 1 if not site.has("block_m") or block - float(site.half_m) - NOSE_M - LANE_OPENS_M >= TURN_LANE_MIN_M else 0
	# No parking lane to swing into: the island stands in a car lane, closed
	# beside it (TrafficLanes), and nothing swings.
	if float(site.parking_m) <= 0.0:
		var moving: Array = Section.moving(String(site.section), int(site.lanes), Section.SIDE_RIGHT if int(site.sign) > 0 else Section.SIDE_LEFT)
		var pocket: int = 1 if not moving.is_empty() and moving[0][0] != Section.CAR else 0
		return [site.point, site.along, float(site.half_m) + NOSE_M, 0.0, LANE_TAPER_M, 1, float(site.edge_m), pocket, block, opens, site.get("junction", null)]
	return [site.point, site.along, float(site.half_m) + NOSE_M, ISLAND_M, LANE_TAPER_M, 0, float(site.edge_m), 0, block, 1, site.get("junction", null)]


## The lane jogs of a city's islands, and a key that changes with them.
static func lane_jogs(region, city_id: int) -> Array:
	var result: Array = []
	for one in for_city(region, city_id):
		var jog: Array = lane_jog(one)
		if not jog.is_empty():
			result.append(jog)
	return result


## The stop a new stop of `mode` at `snapped` lines up with, the nearest
## within SNAP_M on the same street and its line: one of the other platform
## mode (bus <-> tram), on either side, whose platform a bus shares; or one
## of its own mode across the street (its vehicles going the other way)
## within MIRROR_M, so the pair mirror each other. {} if none.
static func partner(region, mode: String, snapped: Dictionary) -> Dictionary:
	if not PLATFORM_M.has(mode) or snapped.is_empty():
		return {}
	var other: String = "Tram" if mode == "Bus" else "Bus"
	var heading := Vector2.from_angle(float(snapped.get("heading", 0.0)))
	var travel: Vector2 = heading * signf(float(snapped.get("side", 1)))
	var best: Dictionary = {}
	var best_m: float = SNAP_M
	for stop in region.transit_stops:
		if int(stop.city_id) != int(snapped.city_id) or String(stop.get("road_class", Roads.LOCAL)) != String(snapped.get("road_class", Roads.LOCAL)):
			continue
		var reach: float = SNAP_M
		if String(stop.mode) == mode:
			reach = MIRROR_M
			var stop_travel: Vector2 = Vector2.from_angle(float(stop.get("heading", 0.0))) * signf(float(stop.get("side", 1)))
			if stop_travel.dot(travel) >= 0.0:
				continue # the same side: too close, not a mirror
		elif String(stop.mode) != other:
			continue
		var away: Vector2 = (stop.point - snapped.point) * 1000.0
		var parallel: float = absf(Vector2.from_angle(float(stop.get("heading", 0.0))).dot(heading))
		if parallel > 0.95 and absf(away.cross(heading)) < 1.0 and away.length() < minf(best_m, reach):
			best_m = away.length()
			best = stop
	return best


## `snapped` moved onto `stop` (partner): its point and heading, keeping the
## side its vehicles travel on.
static func onto(snapped: Dictionary, stop: Dictionary) -> Dictionary:
	var travel: Vector2 = Vector2.from_angle(float(snapped.get("heading", 0.0))) * float(snapped.get("side", 1))
	var heading: float = float(stop.get("heading", 0.0))
	var moved: Dictionary = snapped.duplicate()
	moved.point = stop.point
	moved.heading = heading
	moved.side = 1 if Vector2.from_angle(heading).dot(travel) >= 0.0 else -1
	return moved


## How far along the street a stop's platform reaches either side of it (m),
## its sloped or pointed ends included: two on the same side must keep this
## far apart between them.
static func reach_m(mode: String, road_class: String, lanes: int) -> float:
	if not PLATFORM_M.has(mode):
		return 0.0
	var half: float = float(PLATFORM_M[mode]) * 0.5
	match kind_for(mode, road_class, lanes):
		BULB:
			half += BULB_TAPER_M
		ISLAND:
			half += NOSE_M
	return half


## How much of a street a stop of `mode` needs either side of it, clear of
## a junction's mouth (km): its platform and its ends. (An island's lanes
## swing out round it over LANE_TAPER_M, which may start in the junction.)
static func room_needed_km(mode: String, road_class: String, lanes: int) -> float:
	return reach_m(mode, road_class, lanes) * 0.001


## How far a junction's mouth reaches up a street from its middle (m): the
## widest street crossing it, its crosswalk continuing that street's
## sidewalk (Section.crossing_line), the crosswalk's far half and the stretch
## kept clear past it (as StreetDetailGeometry paints them), and a metre to
## spare. A street's own dead end has no crosswalk.
const CROSSWALK_CLEAR_M := 1.5 + 1.5 + 1.0

static func _mouth_m(region, street_graph: Dictionary, node_id: int, heading: Vector2) -> float:
	var node: Vector2 = street_graph.points[node_id]
	var widest := 0.0
	for edge_id in street_graph.adjacency[node_id]:
		var edge: Dictionary = street_graph.edges[edge_id]
		var path: PackedVector2Array = edge.path
		var out: Vector2 = (path[1] - path[0]) if int(edge.a) == node_id else (path[-2] - path[-1])
		if out.length() <= 0.0 or absf(out.normalized().dot(heading)) > 0.95:
			continue # the stop's own street, going on through
		var road_class: String = String(edge.get("class", Roads.LOCAL))
		var lanes: int = lanes_at(region, node + out.normalized() * 0.01, road_class)
		var half: float = Section.carriageway(road_class, lanes) * 0.5 + Section.crossing_line(road_class, lanes)
		# At a slant the crossing street's kerb is further up this one.
		var sine: float = maxf(0.3, absf(out.normalized().cross(heading)))
		widest = maxf(widest, half / sine)
	return widest + CROSSWALK_CLEAR_M if widest > 0.0 else 2.0


## An island site moved along its street to stand just past the junction
## its vehicles have crossed (within ISLAND_REACH_KM; at a line's end,
## `onward`, one on its route), its square end at the crosswalk:
## `point` moved, `shift_m` how far along its travel, `square_end` (+1 the
## end ahead of its travel, -1 the one behind) and `junction` (km).
const ISLAND_REACH_KM := 0.2
## The next junction on, where an island's block ends, is looked for this far.
const BLOCK_REACH_KM := 0.5

## Stops where a line (not a loop) ends: {stop id: the way its line runs
## on from there (unit)}. Their islands keep to that side, on its route.
static func _line_ends(region) -> Dictionary:
	var result: Dictionary = {}
	for line in region.transit_lines:
		var ids: Array = line.get("stop_ids", [])
		var path: PackedVector2Array = line.get("path_points", PackedVector2Array())
		if ids.is_empty() or path.size() < 2 or bool(line.get("loop", false)):
			continue
		result[int(ids[0])] = (path[1] - path[0]).normalized()
		result[int(ids[-1])] = (path[-2] - path[-1]).normalized()
	return result


static func _to_junction(region, one: Dictionary, stop: Dictionary, onward: Vector2 = Vector2.ZERO) -> void:
	var street_graph: Dictionary = Streets.graph(region, int(stop.city_id), Streets.ALL)
	var heading := Vector2.from_angle(float(stop.get("heading", 0.0)))
	var point: Vector2 = stop.point
	var across_km: float = (Section.carriageway(String(stop.get("road_class", Roads.LOCAL)), 3) * 0.5 + 4.0) * 0.001
	var best := INF
	var target := 0.0 # along `heading` from the stop (km)
	var found := Vector2.ZERO
	var ahead_best := INF # the next junction on: the block's end
	var ahead_along := 0.0
	var ahead_mouth := 0.0
	for node_id in range(street_graph.points.size()):
		if street_graph.adjacency[node_id].size() < 3:
			continue
		var away: Vector2 = street_graph.points[node_id] - point
		if absf(away.x) > BLOCK_REACH_KM or absf(away.y) > BLOCK_REACH_KM or absf(away.cross(heading)) >= across_km:
			continue
		var mouth_m: float = _mouth_m(region, street_graph, node_id, heading)
		if mouth_m <= 2.0:
			continue
		var along: float = away.dot(heading)
		# Only the junction it has just crossed: past the island its lane
		# opens again before the next junction, there a turning lane.
		if away.dot(one.along) >= 0.0:
			if absf(along) < ahead_best:
				ahead_best = absf(along)
				ahead_along = along
				ahead_mouth = mouth_m
			continue
		if absf(along) > ISLAND_REACH_KM or absf(along) >= best or (onward != Vector2.ZERO and away.dot(onward) <= 0.0):
			continue
		best = absf(along)
		# The square end at the crosswalk's outer edge: the mouth less what
		# is kept clear past the crossing.
		var reach_m: float = mouth_m - (CROSSWALK_CLEAR_M - 1.5) + float(one.half_m) + NOSE_M
		target = along - signf(along) * reach_m * 0.001
		found = street_graph.points[node_id]
	if best == INF:
		return
	var travel: Vector2 = one.along
	one.point = point + heading * target
	one.shift_m = target * 1000.0 * signf(heading.dot(travel))
	# The end facing the junction, in the site's travel.
	one.square_end = 1 if (found - Vector2(one.point)).dot(travel) > 0.0 else -1
	one.junction = found
	# How far on its block runs, to the next junction's crosswalk (m).
	one.block_m = absf(ahead_along - target) * 1000.0 - ahead_mouth + (CROSSWALK_CLEAR_M - 1.5) if ahead_best < INF else float(one.half_m) + NOSE_M + LANE_TAPER_M


## Where a stop's vehicles halt, by stop and way: {stop id: [[point (km),
## travel unit]]} for the sites moved to a junction (islands); elsewhere
## they halt at the stop.
static func halts(region, city_id: int) -> Dictionary:
	var result: Dictionary = {}
	for one in for_city(region, city_id):
		if one.has("shift_m"):
			result.get_or_add(int(one.stop_id), []).append([one.point, one.along])
	return result


## The junctions islands stand against whose streets have two or more car
## lanes each way: they get traffic lights, for the crossing to the island.
static func island_junctions(region, city_id: int) -> Array:
	var result: Array = []
	for one in for_city(region, city_id):
		if one.has("junction") and Section.car_lanes(String(one.section), int(one.lanes)) >= 2:
			result.append(one.junction)
	return result


## How much of its street a snapped stop has clear on its nearer side (km):
## from the stop to the mouth of the nearest junction (_mouth_m), or to the
## street's end, measured on the city's full street graph.
static func junction_room_km(region, snapped: Dictionary) -> float:
	var street_graph: Dictionary = Streets.graph(region, int(snapped.city_id), Streets.ALL)
	var heading := Vector2.from_angle(float(snapped.get("heading", 0.0)))
	var point: Vector2 = snapped.point
	var room := INF
	var across_km: float = (Section.carriageway(String(snapped.get("road_class", Roads.LOCAL)), 3) * 0.5 + 4.0) * 0.001
	for node_id in range(street_graph.points.size()):
		# Where a street just goes on (two edges meeting) is no junction.
		if street_graph.adjacency[node_id].size() == 2:
			continue
		var away: Vector2 = street_graph.points[node_id] - point
		if absf(away.x) > 0.08 or absf(away.y) > 0.08:
			continue
		if absf(away.cross(heading)) < across_km:
			var mouth_m: float = _mouth_m(region, street_graph, node_id, heading)
			# Where streets only run on along this one (pieces of it
			# meeting), nothing crosses: no junction. A street's end is.
			if mouth_m <= 2.0 and street_graph.adjacency[node_id].size() > 1:
				continue
			room = minf(room, absf(away.dot(heading)) - mouth_m * 0.001)
	return room
