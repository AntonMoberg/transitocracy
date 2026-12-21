extends RefCounted
## A street's shape across, in metres: its right of way (the land it holds)
## and its section, the strips from its centre line out to one side (the
## other side mirrors it). Strip kinds: median (half of it on each side), car
## lane, bus lane, tram track, parking, separator (a raised kerb island
## between the traffic and a protected bike lane), bike lane, kerb, verge,
## sidewalk and reserve (lawn; only in old saves).
## A street's strips fill its right of way: what its lanes leave widens the
## sidewalk, up to WALK_MAX_M, and past that the lawn verge between the kerb
## and the sidewalk (fill_roadside). That room is also what a bus or bike
## lane takes first, down to the narrowest walk and verge.
##
## A street names its section by an id (StreetCrossSection.link_section,
## edge_section):
##  - a preset, "<class>-<lanes>" such as "local-1" or "arterial-2": today's
##    streets. Local streets and collectors widen into their parking lanes (two
##    lanes each way, no parking); arterials keep land behind their sidewalks to
##    widen to three lanes each way;
##  - any id followed by "@<metres>": the same street on another right of way;
##  - "s:<right of way m>:<code><width>|..." for an edited section (encode),
##    one side mirrored; "s:<m>:<right side>/<left side>" gives each side its
##    own strips. The right side is the one to the right of the street's drawn
##    direction (traffic keeps right: the forward lanes); SIDE_RIGHT, SIDE_LEFT.
##
## Values of the whole street (carriageway, parking, verge...) are those of
## its wider side, so a street is paved and fronted as if both sides were it;
## car_lanes and counts are the fewer of the two sides'. Pass `side` where
## each side matters (lanes, walks, bike lanes, stops).
##
## The road class stays the street's role in the network (junction priority,
## route preferences); every helper here takes a section id or, for today's
## callers, a road class and its lanes each way (the class's preset).

## Kerbside parking, each side.
const PARKING_M := 2.4
## A lane on a main road (arterials, and new bus lanes and lanes added in
## the editor); local streets and collectors have narrower lanes.
const LANE_M := 3.25
const STREET_LANE_M := 3.0
const HIGHWAY_LANE_M := 3.6
const KERB_M := 0.2
const BIKE_M := 1.8
const TRAM_M := 3.25
## The narrowest verge (behind the kerb) and sidewalk of a street.
const VERGE_M := 0.5
const WALK_M := 1.5
## A sidewalk is widened to this; room beyond it is lawn verge.
const WALK_MAX_M := 3.0
## A crosswalk's middle stands at least this far past the kerb of the street
## it runs along: half its 3 m and 0.3 m clear of the kerb.
const CROSSING_MIN_M := 1.8

const MEDIAN := "median"
const CAR := "car"
const BUS := "bus"
const TRAM := "tram"
const PARKING := "parking"
const BIKE := "bike"
const KERB := "kerb"
const VERGE := "verge"
const SIDEWALK := "sidewalk"
const RESERVE := "reserve"
## A raised kerb island on the carriageway: it keeps the traffic out of the
## protected bike lane beside it.
const SEPARATOR := "separator"
const TRANSITWAY_ROW_M := 14.0
const SIDE_RIGHT := 0
const SIDE_LEFT := 1
const KINDS := [MEDIAN, CAR, BUS, TRAM, PARKING, SEPARATOR, BIKE, KERB, VERGE, SIDEWALK, RESERVE]
const CODES := {MEDIAN: "m", CAR: "c", BUS: "b", TRAM: "t", PARKING: "p", SEPARATOR: "d", BIKE: "y", KERB: "k", VERGE: "v", SIDEWALK: "w", RESERVE: "r"}
## Strips vehicles drive in.
const MOVING := [CAR, BUS, TRAM]
## Strips that lie on the carriageway, inside the kerb.
const CARRIAGEWAY := [MEDIAN, CAR, BUS, TRAM, PARKING, SEPARATOR]
## Strips outside the carriageway: the kerb and what lies behind it.
const ROADSIDE := [KERB, VERGE, SIDEWALK, RESERVE]

const CLASSES := ["Local", "Collector", "Arterial", "Highway"]
## Right of way of each class's presets, in km (RoadLand.width_for): an
## arterial's holds three lanes each way with parking and sidewalks (fewer
## lanes leave it a wide sidewalk and lawn verge); a local street or
## collector its carriageway, verges and sidewalks.
const ROW_KM := {"Highway": 0.050, "Arterial": 0.030, "Collector": 0.022, "Local": 0.020}
## Presets built ahead for lane counts up to this; more are built on demand.
const PRESET_LANES := 8

static var _presets: Dictionary = _build_presets()
static var _parsed: Dictionary = {}
static var _lock := Mutex.new()


## The section of an id, or of a road class with its lanes each way: a
## read-only dictionary {id, row_m, row_km, strips: [[kind, m], ...] from the
## centre out, car_lanes, carriageway, travelway, parking, verge, sidewalk,
## roadside, walk_middle, widening, front}.
static func of(street: String, lanes: int = 1) -> Dictionary:
	var by_class = _presets.get(street)
	if by_class != null:
		if lanes >= 0 and lanes <= PRESET_LANES:
			return by_class[lanes]
		return _preset(street, lanes)
	if not street.contains("-") and not street.begins_with("s:"):
		return of("Local", lanes) # not a class nor an id: as before sections, a street
	_lock.lock()
	var section = _parsed.get(street)
	_lock.unlock()
	if section != null:
		return section
	section = _parse(street)
	_lock.lock()
	_parsed[street] = section
	_lock.unlock()
	return section


## Width of a lane of a class's presets.
static func lane_m(road_class: String) -> float:
	match road_class:
		"Highway": return HIGHWAY_LANE_M
		"Arterial": return LANE_M
	return STREET_LANE_M


static func preset_id(road_class: String, lanes: int = 1) -> String:
	return "%s-%d" % [_class_of(road_class).to_lower(), lanes]


## A road link's section id: its class's preset with its lanes on its right
## of way, with the road's treatments fitted in (derive).
static func link_section(link) -> String:
	var base: String = resolve(link.section, link.road_class, link.lanes_per_direction)
	if link.treatments.is_empty():
		return base
	return derive_id(link.road_class, link.lanes_per_direction, row_m(base), link.treatments)


## A road link's section as built, before its treatments: what its land and
## the lots beside it follow (a treatment never widens a road).
static func base_link_section(link) -> String:
	return resolve(link.section, link.road_class, link.lanes_per_direction)


## A district street's section id: its class's one-lane preset, with the
## street's treatments fitted in (derive).
static func edge_section(layout, edge_id: int) -> String:
	var treatments: Dictionary = layout.treatments.get(edge_id, {})
	var base: String = base_edge_section(layout, edge_id)
	if treatments.is_empty():
		return base
	return derive_id(layout.classes[edge_id], 1, row_m(base), treatments)


## A district street's section before its treatments.
static func base_edge_section(layout, edge_id: int) -> String:
	return preset_id(layout.classes[edge_id], 1)


## A stored section: "" is the class's preset with `lanes` lanes each way,
## "@<metres>" that preset on a wider right of way; anything else is an id.
static func resolve(stored: String, road_class: String, lanes: int = 1) -> String:
	if stored == "":
		return preset_id(road_class, lanes)
	if stored.begins_with("@"):
		return preset_id(road_class, lanes) + stored
	return stored


## True for an id that is a class preset on its own right of way.
static func is_preset(id: String) -> bool:
	return not id.begins_with("s:") and not id.contains("@")


## The same strips on a right of way of `row_m` metres.
static func with_row(id: String, row_m: float) -> String:
	if id.begins_with("s:"):
		var parts: PackedStringArray = id.split(":", true, 2)
		return "s:%s:%s" % [_number(row_m), parts[2] if parts.size() > 2 else ""]
	var base: String = id.get_slice("@", 0)
	return "%s@%s" % [base, _number(row_m)]


## An edited section's id: `strips` [[kind, metres], ...] from the centre out
## on the right side, and on the left (empty or the same: mirrored).
static func encode(row_m: float, strips: Array, left: Array = []) -> String:
	var right: String = _encode_side(strips)
	var other: String = _encode_side(left) if not left.is_empty() else right
	return "s:%s:%s" % [_number(row_m), right if other == right else right + "/" + other]


static func _encode_side(strips: Array) -> String:
	var parts := PackedStringArray()
	for strip in strips:
		parts.append("%s%s" % [CODES[strip[0]], _number(float(strip[1]))])
	return "|".join(parts)


## The strips of a side (the right one by default), from the centre out.
static func strips(street: String, lanes: int = 1, side: int = SIDE_RIGHT) -> Array:
	return _side(street, lanes, side).strips


## Whether both sides have the same strips.
static func mirrored(street: String, lanes: int = 1) -> bool:
	return of(street, lanes).get("sides", []).is_empty()


## A side's own values (as `of`, for that side as if mirrored).
static func _side(street: String, lanes: int, side: int) -> Dictionary:
	var section: Dictionary = of(street, lanes)
	var sides: Array = section.get("sides", [])
	return section if sides.is_empty() else sides[side]


## A side's half of the carriageway, from the centre line to its kerb.
static func half_carriageway(street: String, lanes: int = 1, side: int = SIDE_RIGHT) -> float:
	return _side(street, lanes, side).carriageway * 0.5


static func row_km(street: String, lanes: int = 1) -> float:
	return of(street, lanes).row_km


static func row_m(street: String, lanes: int = 1) -> float:
	return of(street, lanes).row_m


## Car lanes each way.
static func car_lanes(street: String, lanes: int = 1) -> int:
	return of(street, lanes).car_lanes


## Lanes each way of a kind (CAR, BUS, TRAM...): on one side, or the fewer
## of the two (side -1).
static func count(street: String, kind: String, lanes: int = 1, side: int = -1) -> int:
	if side < 0 and not mirrored(street, lanes):
		return mini(count(street, kind, lanes, SIDE_RIGHT), count(street, kind, lanes, SIDE_LEFT))
	var total := 0
	for strip in _side(street, lanes, maxi(side, 0)).strips:
		if strip[0] == kind:
			total += 1
	return total


## Lanes each way that carry cars, buses or trams.
## A road of one transit mode (BUS or TRAM) and no cars: one lane or track
## each way, a kerb, verge and sidewalk to its stops, on 14 m.
static func transitway(kind: String) -> String:
	return encode(TRANSITWAY_ROW_M, [[MEDIAN, 0.35], [kind, TRAM_M if kind == TRAM else LANE_M], [KERB, KERB_M], [VERGE, 0.8], [SIDEWALK, 2.0]])


## No car lane at all, either side: the street carries only buses or trams.
static func transit_only(street: String, lanes: int = 1) -> bool:
	if street == "":
		return false
	if mirrored(street, lanes):
		return car_lanes(street, lanes) == 0
	return count(street, CAR, lanes, SIDE_RIGHT) + count(street, CAR, lanes, SIDE_LEFT) == 0


## Whether `kind`'s vehicles (BUS or TRAM) may run on it: any street with cars
## carries both; a transit-only one only its own.
static func carries(street: String, kind: String, lanes: int = 1) -> bool:
	return not transit_only(street, lanes) or count(street, kind, lanes) > 0


static func moving_lanes(street: String, lanes: int = 1, side: int = SIDE_RIGHT) -> int:
	var total := 0
	for strip in _side(street, lanes, side).strips:
		if strip[0] in MOVING:
			total += 1
	return total


## Kerbside parking, each side (side -1: the wider).
static func parking(street: String, lanes: int = 1, side: int = -1) -> float:
	return of(street, lanes).parking if side < 0 else _side(street, lanes, side).parking


## Kerb to kerb: travel lanes, the middle strip and both parking lanes.
static func carriageway(street: String, lanes: int = 1) -> float:
	return of(street, lanes).carriageway


## The travel lanes and the middle strip alone, between the parking lanes.
static func travelway(street: String, lanes: int = 1) -> float:
	return of(street, lanes).travelway


## Most lanes each way a road of this class may have.
static func max_lanes(road_class: String) -> int:
	match road_class:
		"Highway": return 5
		"Arterial": return 3
	return 2


## Room a street's lanes leave each side, in metres: the sidewalk and verge
## past their narrowest (VERGE_M, WALK_M). Lanes added or a bus or bike lane
## take it first.
static func widening(street: String, lanes: int = 1) -> float:
	return of(street, lanes).widening


## The paved walk, behind the verge.
static func sidewalk(street: String, lanes: int = 1) -> float:
	return of(street, lanes).sidewalk


## Right of way along a street its strips leave unused, each side, in metres:
## lawn in front of the lots. None on today's streets, whose sidewalk and
## verge fill their right of way; old saves' reserve strips and the ends of
## hand-built sections.
static func front(street: String, lanes: int = 1) -> float:
	return of(street, lanes).front


## From the carriageway's edge to the sidewalk: the kerb (KERB_M) and a strip
## of grass (at least VERGE_M).
static func verge(street: String, lanes: int = 1) -> float:
	return of(street, lanes).verge


## From the carriageway's edge to the middle of the sidewalk, in metres, but
## at least CROSSING_MIN_M: where the middle of a crosswalk over a street
## this one meets stands, past that street's kerb, so it continues this
## street's sidewalk (StreetDetailGeometry, StopSites).
static func crossing_line(street: String, lanes: int = 1) -> float:
	return maxf(verge(street, lanes) + sidewalk(street, lanes) * 0.5, CROSSING_MIN_M)


## From the carriageway's edge to the lots: verge and sidewalk.
static func roadside(street: String, lanes: int = 1) -> float:
	return of(street, lanes).roadside


## From the carriageway's edge to the middle of the sidewalk (side -1: the
## wider street's).
static func walk_middle(street: String, lanes: int = 1, side: int = -1) -> float:
	return of(street, lanes).walk_middle if side < 0 else _side(street, lanes, side).walk_middle


## A side's sidewalk width (side -1: the wider street's).
static func side_sidewalk(street: String, lanes: int = 1, side: int = SIDE_RIGHT) -> float:
	return _side(street, lanes, side).sidewalk


static func exclusion(points: PackedVector2Array, street: String, lanes: int = 1) -> Array[PackedVector2Array]:
	return Geometry2D.offset_polyline(points, (carriageway(street, lanes) * .5 + roadside(street, lanes) + .5) * .001, Geometry2D.JOIN_ROUND, Geometry2D.END_ROUND)


## Where each strip lies, each side: [[kind, inner m, outer m], ...] from
## the centre out.
static func layout(street: String, lanes: int = 1, side: int = SIDE_RIGHT) -> Array:
	var result: Array = []
	var at := 0.0
	for strip in _side(street, lanes, side).strips:
		result.append([strip[0], at, at + float(strip[1])])
		at += float(strip[1])
	return result


## The lanes vehicles drive in on a side, from the centre out:
## [[kind, middle m], ...].
static func moving(street: String, lanes: int = 1, side: int = SIDE_RIGHT) -> Array:
	return _side(street, lanes, side).moving


## Middle of the first strip of `kind` from the centre on a side, in metres,
## or -1.
static func strip_middle(street: String, kind: String, lanes: int = 1, side: int = SIDE_RIGHT) -> float:
	for placed in layout(street, lanes, side):
		if placed[0] == kind:
			return (float(placed[1]) + float(placed[2])) * 0.5
	return -1.0


## Problems with an edited section, as sentences (empty when it is valid):
## its strips fit its right of way; a bus lane sits at the kerb or in the
## middle; tram tracks run as a pair (one each way) beside the middle or at
## the kerb.
static func problems(id: String, fit_m: float = -1.0) -> PackedStringArray:
	var result := PackedStringArray()
	var section: Dictionary = of(id)
	var used: float = used_m(id)
	var room: float = maxf(section.row_m, fit_m)
	if used > room + 0.01:
		result.append("The strips need %.1f m but the right of way holds %.1f m." % [used, room])
	for side in ([SIDE_RIGHT] if mirrored(id) else [SIDE_RIGHT, SIDE_LEFT]):
		for problem in _side_problems(_side(id, 1, side).strips):
			if not result.has(problem):
				result.append(problem)
	return result


## Metres across both sides' strips, reserve lawn left out.
static func used_m(id: String, lanes: int = 1) -> float:
	var total := 0.0
	for side in [SIDE_RIGHT, SIDE_LEFT]:
		for strip in _side(id, lanes, side).strips:
			if strip[0] != RESERVE:
				total += float(strip[1])
	return total


## Index of a side's first strip outside the carriageway (its kerb, verge,
## sidewalk or reserve), or its size where there is none.
static func first_roadside(strips: Array) -> int:
	for index in range(strips.size()):
		if strips[index][0] in ROADSIDE:
			return index
	return strips.size()


## Index just past a side's last strip on the carriageway (0 for none).
static func after_carriageway(strips: Array) -> int:
	var at := 0
	for index in range(strips.size()):
		if strips[index][0] in CARRIAGEWAY:
			at = index + 1
	return at


static func _side_problems(strips: Array) -> PackedStringArray:
	var result := PackedStringArray()
	var moving: Array = []
	for strip in strips:
		if strip[0] in MOVING:
			moving.append(strip[0])
	if moving.is_empty():
		result.append("A street needs at least one lane each way.")
	var outside: int = first_roadside(strips)
	for index in range(outside, strips.size()):
		if strips[index][0] in CARRIAGEWAY:
			result.append("Lanes, parking and medians go inside the kerb.")
			break
	var parked: int = -1
	for index in range(strips.size()):
		if strips[index][0] == PARKING and parked < 0:
			parked = index
		if strips[index][0] in MOVING and parked >= 0:
			result.append("Parking lies at the kerb, outside the lanes.")
			break
	if moving.count(TRAM) > 1:
		result.append("Tram tracks run as one pair, a track each way.")
	for index in range(moving.size()):
		if moving[index] == BUS and index != 0 and index != moving.size() - 1:
			result.append("A bus lane sits at the kerb or in the middle.")
			break
	for index in range(moving.size()):
		if moving[index] == TRAM and index != 0 and index != moving.size() - 1:
			result.append("Tram tracks run beside the middle or at the kerb.")
			break
	return result


static func _class_of(road_class: String) -> String:
	return road_class if road_class in CLASSES else "Local"


static func _build_presets() -> Dictionary:
	var result: Dictionary = {}
	for road_class in CLASSES:
		var by_lanes: Array = []
		for lanes in range(PRESET_LANES + 1):
			by_lanes.append(_preset(road_class, lanes))
		result[road_class] = by_lanes
	return result


## A class's section with `lanes` lanes each way on its right of way (or
## `row_m`). Lanes and parking are those the streets were built to before
## sections existed; the sidewalk and verge fill the rest (fill_roadside).
static func _preset(road_class: String, lanes: int, row_m: float = -1.0) -> Dictionary:
	var highway: bool = road_class == "Highway"
	var arterial: bool = road_class == "Arterial"
	var lane_width: float = lane_m(road_class)
	var parking_m: float = 0.0 if highway or (not arterial and lanes >= 2) else PARKING_M
	var row: float = row_m * 0.001 if row_m >= 0.0 else ROW_KM.get(road_class, ROW_KM["Local"])
	var median_m: float = median_half_m(road_class)
	var strips: Array = [[MEDIAN, median_m]] if median_m > 0.0 else []
	for lane in range(lanes):
		strips.append([CAR, lane_width])
	if parking_m > 0.0:
		strips.append([PARKING, parking_m])
	var walk_m := 0.0
	var verge_m := 0.0
	var room := 0.0
	if not highway:
		var used: float = KERB_M + VERGE_M + WALK_M
		for strip in strips:
			used += float(strip[1])
		room = maxf(0.0, row * 500.0 - used)
		var filled: Vector2 = fill_roadside(VERGE_M, WALK_M, room)
		filled = Vector2(snappedf(filled.x, 0.01), snappedf(filled.y, 0.01))
		verge_m = KERB_M + filled.x
		walk_m = filled.y
		strips.append_array([[KERB, KERB_M], [VERGE, filled.x], [SIDEWALK, filled.y]])
	var travel: float = lanes * 2.0 * lane_width + median_m * 2.0
	var moving: Array = []
	for lane in range(lanes):
		moving.append([CAR, median_m + lane_width * (lane + 0.5)])
	return {
		"id": preset_id(road_class, lanes), "row_km": row, "row_m": row * 1000.0, "strips": strips, "car_lanes": lanes, "moving": moving,
		"carriageway": travel + 2.0 * parking_m, "travelway": travel, "parking": parking_m,
		"verge": verge_m, "sidewalk": walk_m, "roadside": verge_m + walk_m, "walk_middle": verge_m + walk_m * 0.5,
		"widening": room, "front": 0.0,
	}


## A verge and sidewalk (m) widened by `room`: the sidewalk first, up to
## WALK_MAX_M, then the lawn verge between it and the kerb. (verge, walk).
static func fill_roadside(verge_m: float, walk_m: float, room: float) -> Vector2:
	var to_walk: float = clampf(WALK_MAX_M - walk_m, 0.0, maxf(0.0, room))
	return Vector2(verge_m + maxf(0.0, room - to_walk), walk_m + to_walk)


static func _parse(id: String) -> Dictionary:
	var row_override := -1.0
	var base: String = id
	if id.contains("@"):
		base = id.get_slice("@", 0)
		row_override = id.get_slice("@", 1).to_float()
	var section: Dictionary
	if base.begins_with("s:"):
		var parts: PackedStringArray = base.split(":", true, 2)
		var halves: PackedStringArray = parts[2].split("/") if parts.size() > 2 else PackedStringArray([""])
		var row: float = parts[1].to_float() if parts.size() > 1 else 0.0
		var right: Array = _parse_side(halves[0])
		if halves.size() > 1:
			section = _derive_sides(id, right, _parse_side(halves[1]), row)
		else:
			section = _derive(id, right, row)
	else:
		var dash: int = base.rfind("-")
		var road_class: String = base.left(dash).capitalize() if dash > 0 else "Local"
		var lanes: int = base.substr(dash + 1).to_int() if dash > 0 else 1
		# A preset on another right of way: its walks fill that one.
		section = (_preset(_class_of(road_class), lanes, row_override) if row_override >= 0.0 else of(_class_of(road_class), lanes)).duplicate()
		section.id = id
		return section
	if row_override >= 0.0:
		section = section.duplicate()
		section.id = id
		section.row_m = row_override
		section.row_km = row_override * 0.001
		var used := 0.0
		for strip in section.strips:
			used += float(strip[1])
		section.front = section.widening + maxf(0.0, row_override * 0.5 - used)
	return section


static func _parse_side(text: String) -> Array:
	var strips: Array = []
	for part in text.split("|", false):
		var kind: String = CODES.find_key(part.left(1)) if CODES.values().has(part.left(1)) else ""
		if kind != "":
			strips.append([kind, part.substr(1).to_float()])
	return strips


## Each side derived on its own (as if it were mirrored), and the whole street
## as its wider side, with the fewer car lanes.
static func _derive_sides(id: String, right: Array, left: Array, row: float) -> Dictionary:
	var used := [0.0, 0.0]
	for index in range(2):
		for strip in [right, left][index]:
			used[index] += float(strip[1])
	var sides: Array = []
	for index in range(2):
		sides.append(_derive(id, [right, left][index], row))
	# Room this side's strips leave for its front: the right of way less both
	# sides' strips, shared alike.
	var spare: float = maxf(0.0, row * 0.5 - (used[0] + used[1]) * 0.5)
	for index in range(2):
		sides[index].front = sides[index].widening + spare
	var wide: Dictionary = (sides[0] if sides[0].carriageway >= sides[1].carriageway else sides[1]).duplicate()
	wide.id = id
	wide.row_m = row
	wide.row_km = row * 0.001
	wide.strips = right
	wide.car_lanes = mini(sides[0].car_lanes, sides[1].car_lanes)
	# A side with no car lane (a one-way street, or a bus lane against its
	# flow): the road network still counts a lane each way.
	if wide.car_lanes == 0 and sides[0].car_lanes + sides[1].car_lanes > 0:
		wide.car_lanes = 1
	for name in ["parking", "verge", "sidewalk", "roadside", "walk_middle", "widening", "front"]:
		wide[name] = maxf(float(sides[0][name]), float(sides[1][name]))
	wide.moving = sides[0].moving
	wide["sides"] = sides
	return wide


static func _derive(id: String, strips: Array, row: float) -> Dictionary:
	var travel := 0.0
	var parking_m := 0.0
	var carriage := 0.0
	var verge_m := 0.0
	var walk_m := 0.0
	var bike_out := 0.0
	var widening_m := 0.0
	var cars := 0
	var used := 0.0
	var kerbed := false
	var moving: Array = []
	for strip in strips:
		var kind: String = strip[0]
		var width: float = float(strip[1])
		if kind in MOVING:
			moving.append([kind, used + width * 0.5])
		used += width
		if kind == CAR:
			cars += 1
		if kind == KERB:
			kerbed = true
		if kind in MOVING or kind == MEDIAN:
			travel += width
		match kind:
			PARKING: parking_m += width
			KERB, VERGE: verge_m += width
			SIDEWALK: walk_m += width
			RESERVE: widening_m += width
			BIKE:
				if kerbed:
					bike_out += width
		if not kerbed:
			carriage += width
	# A bike lane outside the kerb is a cycle track: it lies between the verge
	# and the walk.
	var roadside_m: float = verge_m + bike_out + walk_m
	return {
		"id": id, "row_km": row * 0.001, "row_m": row, "strips": strips, "car_lanes": cars, "moving": moving,
		"carriageway": carriage * 2.0, "travelway": travel * 2.0, "parking": parking_m,
		"verge": verge_m, "sidewalk": walk_m, "roadside": roadside_m, "walk_middle": roadside_m - walk_m * 0.5,
		"widening": widening_m, "front": widening_m + maxf(0.0, row * 0.5 - used),
	}


static func _number(value: float) -> String:
	var rounded: float = snappedf(value, 0.01)
	return str(int(rounded)) if is_equal_approx(rounded, roundf(rounded)) else String.num(rounded, 2)


# --- Treatments ---------------------------------------------------------------
# A street's policies (StreetPolicies) give it treatments: a bus lane, a tram
# lane, a painted or protected bike lane, no parking. derive fits each into the
# right of way the street already has, never widening it.

const BUS_LANE := "bus_lane"
const TRAM_LANE := "tram_lane"
const BIKE_LANE := "bike_lane"
const BIKE_PROTECTED := "bike_protected"
const NO_PARKING := "no_parking"
## The order treatments are fitted in: an earlier one takes room first.
const TREATMENTS := [TRAM_LANE, BUS_LANE, BIKE_PROTECTED, BIKE_LANE, NO_PARKING]
## Which way a treatment applies: both sides, or the forward (right) or
## reverse (left) side alone.
const BOTH := "both"
const FORWARD := "forward"
const REVERSE := "reverse"
## Key of a street's treatments listing those allowed to take a car lane.
const DIET_KEY := "road_diet"
## Width each side a treatment needs, in metres. A protected bike lane is a
## 2.0 m lane on the road at the kerb, behind a 0.55 m raised separator.
const PROTECTED_BIKE_M := 2.0
const SEPARATOR_M := 0.55
const TREATMENT_M := {TRAM_LANE: TRAM_M, BUS_LANE: LANE_M, BIKE_LANE: BIKE_M, BIKE_PROTECTED: PROTECTED_BIKE_M + SEPARATOR_M, NO_PARKING: 0.0}
## Sources of room, in the order they are taken from.
const SPARE := "spare"
const FROM_PARKING := "parking"
const NARROWING := "narrowing"
const DIET := "car_lane"
## Why a treatment is missing on a street.
const NO_ROOM := "no room"
const LAST_CAR_LANE := "would take the last car lane"
const NEEDS_DIET := "would take a car lane"
const BESIDE_TRANSIT := "no room beside the transit lane"
const NOT_HERE := "not on this road"

static var _derived: Dictionary = {}


## The section id of a street with treatments (derive), cached.
static func derive_id(road_class: String, lanes: int, row: float, treatments: Dictionary) -> String:
	return String(derive(road_class, lanes, row, treatments, treatments.get(DIET_KEY, [])).id)


## The section of a street of `road_class` with `lanes` car lanes each way on
## a right of way of `row` metres, with `treatments` ({kind: side}) fitted in
## the order of TREATMENTS. Each takes room, each side, from the first source
## that has some, then the next: spare right of way (reserve lawn and unused
## land; for a protected bike lane the verge too, its kerb moved out), the
## parking lane, car
## lanes narrowed to their class's narrowest, and last one car lane where
## `allow_diet` (true, or an Array of the kinds allowed) lets it and a car lane
## each way would remain. Room taken and not used becomes verge. Tram lanes
## are a pair: both sides or neither.
## Returns {id, applied: {FORWARD/REVERSE: {kind: [{source, m}]}},
## missing: [{kind, side, reason}]}; id is the class's preset where nothing
## was applied.
static func derive(road_class: String, lanes: int, row: float, treatments: Dictionary, allow_diet = false) -> Dictionary:
	var key: String = "%s|%d|%s|%s|%s" % [road_class, lanes, _number(row), _treatment_key(treatments), str(allow_diet)]
	_lock.lock()
	var cached = _derived.get(key)
	_lock.unlock()
	if cached != null:
		return cached
	var result: Dictionary = _derive_treatments(road_class, lanes, row, treatments, allow_diet)
	_lock.lock()
	_derived[key] = result
	_lock.unlock()
	return result


static func _treatment_key(treatments: Dictionary) -> String:
	var parts := PackedStringArray()
	for kind in TREATMENTS:
		if treatments.has(kind):
			parts.append("%s=%s" % [kind, treatments[kind]])
	return ",".join(parts)


## Whether `side` (FORWARD or REVERSE) gets a treatment applied `to`.
static func on_side(to: String, side: String) -> bool:
	return to == BOTH or to == side


static func _derive_treatments(road_class: String, lanes: int, row: float, treatments: Dictionary, allow_diet) -> Dictionary:
	var base: String = preset_id(road_class, lanes)
	if not is_equal_approx(row, of(road_class, lanes).row_m):
		base = with_row(base, row)
	var result: Dictionary = {"id": base, "applied": {FORWARD: {}, REVERSE: {}}, "missing": []}
	var wanted: Array = TREATMENTS.filter(func(kind: String) -> bool: return treatments.has(kind))
	if wanted.is_empty():
		return result
	if road_class == "Highway" or lanes <= 0:
		for kind in wanted:
			for side in [FORWARD, REVERSE]:
				if on_side(String(treatments[kind]), side):
					result.missing.append({"kind": kind, "side": side, "reason": NOT_HERE})
		return result
	var sides: Dictionary = {FORWARD: _side_state(road_class, lanes, row), REVERSE: _side_state(road_class, lanes, row)}
	var applied_any := false
	for kind in wanted:
		var to: String = String(treatments[kind])
		var diet: bool = (allow_diet is bool and allow_diet) or (allow_diet is Array and (allow_diet as Array).has(kind))
		# A tram lane and a bus lane are one lane (the buses share the
		# tram's): either one allowed to take a car lane lets the pair.
		if (kind == TRAM_LANE and wanted.has(BUS_LANE)) or (kind == BUS_LANE and wanted.has(TRAM_LANE)):
			var other: String = BUS_LANE if kind == TRAM_LANE else TRAM_LANE
			diet = diet or (allow_diet is Array and (allow_diet as Array).has(other))
		if kind == TRAM_LANE:
			to = BOTH # a pair, a track each way
		var trial: Dictionary = {}
		var reasons: Dictionary = {}
		for side in [FORWARD, REVERSE]:
			if not on_side(to, side):
				continue
			var state: Dictionary = sides[side].duplicate(true)
			var taken: Variant = _fit(state, kind, diet, road_class, lanes)
			if taken is String:
				reasons[side] = taken
			else:
				trial[side] = [state, taken]
		if kind == TRAM_LANE and not reasons.is_empty():
			var why: String = reasons.values()[0]
			for side in [FORWARD, REVERSE]:
				result.missing.append({"kind": kind, "side": side, "reason": reasons.get(side, why)})
			continue
		for side in reasons:
			result.missing.append({"kind": kind, "side": side, "reason": reasons[side]})
		for side in trial:
			sides[side] = trial[side][0]
			result.applied[side][kind] = trial[side][1]
			applied_any = applied_any or not trial[side][1].is_empty() or kind != NO_PARKING
	if applied_any:
		result.id = encode(row, _assemble(sides[FORWARD]), _assemble(sides[REVERSE]))
	return result


## One side of a class's preset, as parts to fit treatments into.
static func _side_state(road_class: String, lanes: int, row: float) -> Dictionary:
	var preset: Dictionary = of(road_class, lanes)
	var state: Dictionary = {"median": 0.0, "bus_m": LANE_M, "tram_m": TRAM_M, "cars": [], "tram": "", "bus": "", "bus_on_tram": false, "parking": 0.0, "bike": 0.0, "protected": false,
		"verge": 0.0, "sidewalk": 0.0, "reserve": 0.0, "unused": 0.0, "slack": 0.0}
	var used := 0.0
	for strip in preset.strips:
		var width: float = float(strip[1])
		used += width
		match strip[0]:
			MEDIAN: state.median = width
			CAR: state.cars.append(width)
			PARKING: state.parking = width
			VERGE: state.verge = width
			SIDEWALK: state.sidewalk = width
			RESERVE: state.reserve = width
	# The verge and sidewalk at their narrowest: the room the preset gave
	# them is spare for treatments, and what is left fills back in (_assemble).
	if state.sidewalk > 0.0:
		used += VERGE_M + WALK_M - state.verge - state.sidewalk
		state.verge = VERGE_M
		state.sidewalk = WALK_M
	state.unused = maxf(0.0, row * 0.5 - used)
	return state


## Fits `kind` into a side, changing `state`: the room taken, [{source, m}],
## or why it does not fit.
static func _fit(state: Dictionary, kind: String, diet: bool, road_class: String, lanes: int) -> Variant:
	if kind == NO_PARKING:
		if state.parking <= 0.0:
			return []
		var freed: float = state.parking
		state.parking = 0.0
		state.slack += freed
		return [{"source": FROM_PARKING, "m": freed}]
	# A tram lane is the buses' lane too: a bus lane shares it, where the
	# tram's tracks are, and takes no room of its own.
	if kind == BUS_LANE and state.tram != "":
		state.bus_on_tram = true
		return []
	if (kind == BUS_LANE and state.bus != "") or (kind == TRAM_LANE and state.tram != "") or (kind == BIKE_LANE and (state.bike > 0.0 or state.protected)) or (kind == BIKE_PROTECTED and state.protected):
		return []
	var need: float = treatment_m(kind, road_class)
	var narrowest: float = LANE_M if road_class == "Arterial" else STREET_LANE_M
	var spare: float = state.reserve + state.unused + state.slack + (state.verge if kind == BIKE_PROTECTED else 0.0)
	var narrowing := 0.0
	for width in state.cars:
		narrowing += maxf(0.0, float(width) - narrowest)
	var without_diet: float = spare + state.parking + narrowing
	var lane_m_freed: float = float(state.cars.back()) if not state.cars.is_empty() else 0.0
	var dieting := false
	if without_diet + 0.001 < need:
		# A bike lane that would need the only car lane, next to a bus or
		# tram lane: that lane is what took the room.
		if kind in [BIKE_LANE, BIKE_PROTECTED] and (state.bus != "" or state.tram != "") and state.cars.size() < 2:
			return BESIDE_TRANSIT
		if without_diet + lane_m_freed + 0.001 < need:
			return NO_ROOM
		if state.cars.size() < 2:
			return LAST_CAR_LANE
		if not diet:
			return NEEDS_DIET
		dieting = true
	var taken: Array = []
	var left: float = need
	# Spare right of way: unused room first, then the reserve lawn (and for
	# a protected bike lane the verge: the kerb moves out over it).
	var parts: Array = ["slack", "unused", "reserve"]
	if kind == BIKE_PROTECTED:
		parts.append("verge")
	for part in parts:
		var from: float = minf(left, float(state[part]))
		if from > 0.0:
			state[part] -= from
			left -= from
	if need - left > 0.0:
		taken.append({"source": SPARE, "m": need - left})
	if left > 0.001 and state.parking > 0.0:
		var parked: float = state.parking
		state.parking = 0.0
		taken.append({"source": FROM_PARKING, "m": parked})
		state.slack += maxf(0.0, parked - left)
		left = maxf(0.0, left - parked)
	if left > 0.001 and narrowing > 0.0:
		var narrowed := 0.0
		for index in range(state.cars.size()):
			var cut: float = minf(left - narrowed, maxf(0.0, float(state.cars[index]) - narrowest))
			state.cars[index] = float(state.cars[index]) - cut
			narrowed += cut
		taken.append({"source": NARROWING, "m": narrowed})
		left -= narrowed
	if left > 0.001 and dieting:
		var lane: float = float(state.cars.pop_back())
		taken.append({"source": DIET, "m": lane})
		state.slack += maxf(0.0, lane - left)
		left = 0.0
	match kind:
		BUS_LANE:
			state.bus = "kerb" if transit_at_kerb(road_class, lanes) else "middle"
			state.bus_m = need
		TRAM_LANE:
			state.tram = "kerb" if transit_at_kerb(road_class, lanes) else "middle"
			state.tram_m = need
		BIKE_LANE: state.bike = BIKE_M
		BIKE_PROTECTED:
			state.protected = true
			state.bike = 0.0
	return taken


## Whether a reserved bus or tram lane runs at the kerb: on local streets
## and collectors (their stops kerbside, no island platforms), and on a road
## of two or more car lanes each way without parking, where trams already
## keep to the kerb lane; else (an arterial's) it lies beside the middle,
## stops on islands. Bus and tram lanes lie in the same place, so a street
## with both has one lane, the tram's, for both.
static func transit_at_kerb(road_class: String, lanes: int) -> bool:
	return road_class in ["Local", "Collector"] or (road_class != "Highway" and lanes >= 2 and parking(road_class, lanes) <= 0.0)


## Width a treatment needs each side on a street of `road_class`, in metres:
## TREATMENT_M, but a local street's own bus or tram lane is as narrow as its
## car lane (STREET_LANE_M): traffic there is slow.
static func treatment_m(kind: String, road_class: String) -> float:
	if road_class == "Local" and kind in [BUS_LANE, TRAM_LANE]:
		return STREET_LANE_M
	return TREATMENT_M[kind]


## Half the strip between the two directions, in metres: a highway's
## median, the painted centre line's room on collectors and arterials, and
## none on a local street (no centre line).
static func median_half_m(road_class: String) -> float:
	match road_class:
		"Highway": return 1.5
		"Local": return 0.0
	return 0.35


## A side's strips from its parts, centre out. Room left over widens the
## sidewalk and verge (fill_roadside).
static func _assemble(state: Dictionary) -> Array:
	var strips: Array = [[MEDIAN, state.median]] if float(state.median) > 0.0 else []
	if state.tram == "middle":
		strips.append([TRAM, state.tram_m])
	if state.bus == "middle":
		strips.append([BUS, state.bus_m])
	for width in state.cars:
		strips.append([CAR, snappedf(float(width), 0.01)])
	if state.bus == "kerb":
		strips.append([BUS, state.bus_m])
	if state.tram == "kerb":
		strips.append([TRAM, state.tram_m])
	if state.parking > 0.0:
		strips.append([PARKING, state.parking])
	if state.bike > 0.0:
		strips.append([BIKE, state.bike])
	if state.protected:
		# On the road at the kerb, behind a raised separator: outside the
		# parking, so parked cars shield it too and no door opens into it.
		strips.append([SEPARATOR, SEPARATOR_M])
		strips.append([BIKE, PROTECTED_BIKE_M])
	strips.append([KERB, KERB_M])
	var room: float = float(state.slack) + float(state.unused) + float(state.reserve)
	var filled: Vector2 = fill_roadside(float(state.verge), float(state.sidewalk), room) if state.sidewalk > 0.0 else Vector2(float(state.verge) + room, 0.0)
	if filled.x > 0.01:
		strips.append([VERGE, snappedf(filled.x, 0.01)])
	if filled.y > 0.0:
		strips.append([SIDEWALK, snappedf(filled.y, 0.01)])
	return strips
