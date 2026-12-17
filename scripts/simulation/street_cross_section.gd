extends RefCounted
## A street's shape across, in metres: its right of way (the land it holds)
## and its section, the strips from its centre line out to one side (the
## other side mirrors it). Strip kinds: median (half of it on each side), car
## lane, bus lane, tram track, parking, bike lane, kerb, verge, sidewalk and
## reserve (lawn kept for widening).
##
## A street names its section by an id (StreetCrossSection.link_section,
## edge_section):
##  - a preset, "<class>-<lanes>" such as "local-1" or "arterial-2": today's
##    streets. Local streets and collectors widen into their parking lanes (two
##    lanes each way, no parking); arterials keep land behind their sidewalks to
##    widen to three lanes each way;
##  - any id followed by "@<metres>": the same strips on another right of way
##    (the rest of it is reserve lawn);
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
const KERB_M := 0.15
const BIKE_M := 1.8
const TRAM_M := 3.25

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
const TRANSITWAY_ROW_M := 14.0
const SIDE_RIGHT := 0
const SIDE_LEFT := 1
const KINDS := [MEDIAN, CAR, BUS, TRAM, PARKING, BIKE, KERB, VERGE, SIDEWALK, RESERVE]
const CODES := {MEDIAN: "m", CAR: "c", BUS: "b", TRAM: "t", PARKING: "p", BIKE: "y", KERB: "k", VERGE: "v", SIDEWALK: "w", RESERVE: "r"}
## Strips vehicles drive in.
const MOVING := [CAR, BUS, TRAM]
## Strips that lie on the carriageway, inside the kerb.
const CARRIAGEWAY := [MEDIAN, CAR, BUS, TRAM, PARKING]
## Strips outside the carriageway: the kerb and what lies behind it.
const ROADSIDE := [KERB, VERGE, SIDEWALK, RESERVE]

const CLASSES := ["Local", "Collector", "Arterial", "Highway"]
## Right of way of each class's presets, in km (RoadLand.width_for): an
## arterial's holds three lanes each way with parking and sidewalks; a local
## street or collector its carriageway and sidewalks with a strip of lawn
## each side (0.8 m on a local street, 1.8 m on a collector).
const ROW_KM := {"Highway": 0.050, "Arterial": 0.030, "Collector": 0.020, "Local": 0.018}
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


## A road link's section id: its own, or its class's preset.
static func link_section(link) -> String:
	return resolve(link.section, link.road_class, link.lanes_per_direction)


## A district street's section id: its own, or its class's one-lane preset on
## the district's right of way for its role (StreetLayout.row_widths).
static func edge_section(layout, edge_id: int) -> String:
	var own: String = layout.sections.get(edge_id, "")
	var road_class: String = layout.classes[edge_id]
	if own == "" and layout.row_widths.has(road_class):
		own = "@" + _number(float(layout.row_widths[road_class]))
	return resolve(own, road_class, 1)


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


## Land a street keeps beside it for widening, each side, in metres: its
## reserve strips. Lots run to the sidewalk; houses stand behind this.
static func widening(street: String, lanes: int = 1) -> float:
	return of(street, lanes).widening


## The paved walk, behind the verge.
static func sidewalk(street: String, lanes: int = 1) -> float:
	return of(street, lanes).sidewalk


## The land in front of the lots along a street kept for its widening, each
## side, in metres (lawn; the houses stand behind it): its reserve strips and
## any right of way its strips leave unused.
static func front(street: String, lanes: int = 1) -> float:
	return of(street, lanes).front


## From the carriageway's edge to the sidewalk: the kerb (KERB_M) and a strip
## of grass.
static func verge(street: String, lanes: int = 1) -> float:
	return of(street, lanes).verge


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


## A class's section with `lanes` lanes each way. The numbers are those the
## streets were built to before sections existed.
static func _preset(road_class: String, lanes: int) -> Dictionary:
	var highway: bool = road_class == "Highway"
	var arterial: bool = road_class == "Arterial"
	var lane_width: float = lane_m(road_class)
	var parking_m: float = 0.0 if highway or (not arterial and lanes >= 2) else PARKING_M
	var walk_m: float = 0.0 if highway else 1.5
	var verge_m: float = 0.0 if highway else KERB_M + 0.8
	var widening_m: float = maxf(0.0, float(3 - lanes)) * LANE_M if arterial else 0.0
	var strips: Array = [[MEDIAN, 1.5 if highway else 0.35]]
	for lane in range(lanes):
		strips.append([CAR, lane_width])
	if parking_m > 0.0:
		strips.append([PARKING, parking_m])
	if not highway:
		strips.append_array([[KERB, KERB_M], [VERGE, 0.8], [SIDEWALK, walk_m]])
	if widening_m > 0.0:
		strips.append([RESERVE, widening_m])
	var travel: float = lanes * 2.0 * lane_width + (3.0 if highway else .7)
	var row: float = ROW_KM.get(road_class, ROW_KM["Local"])
	var used := 0.0
	for strip in strips:
		used += float(strip[1])
	# Right of way the strips leave: lawn in front of the lots.
	var spare: float = 0.0 if highway else maxf(0.0, row * 500.0 - used)
	var moving: Array = []
	for lane in range(lanes):
		moving.append([CAR, (1.5 if highway else 0.35) + lane_width * (lane + 0.5)])
	return {
		"id": preset_id(road_class, lanes), "row_km": row, "row_m": row * 1000.0, "strips": strips, "car_lanes": lanes, "moving": moving,
		"carriageway": travel + 2.0 * parking_m, "travelway": travel, "parking": parking_m,
		"verge": verge_m, "sidewalk": walk_m, "roadside": verge_m + walk_m, "walk_middle": verge_m + walk_m * 0.5,
		"widening": widening_m, "front": 0.0 if highway else widening_m + spare,
	}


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
		section = of(_class_of(road_class), lanes).duplicate()
		section.id = id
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
