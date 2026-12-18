extends SceneTree
## Street sections (StreetCrossSection): the class presets (3 m lanes on
## local streets and collectors, 3.25 m on arterials); ids round-trip; edited sections are
## measured from their strips and checked.
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const RoadLand = preload("res://scripts/simulation/road_land.gd")
var errors: Array[String] = []


func _initialize() -> void:
	for road_class in ["Local", "Collector", "Arterial", "Highway"]:
		for lanes in range(0, 7):
			var highway: bool = road_class == "Highway"
			var parking: float = 0.0 if highway or (road_class != "Arterial" and lanes >= 2) else 2.4
			var lane: float = 3.6 if highway else (3.25 if road_class == "Arterial" else 3.0)
			var travel: float = lanes * 2.0 * lane + Section.median_half_m(road_class) * 2.0
			var label: String = "%s %d" % [road_class, lanes]
			_check(Section.parking(road_class, lanes) == parking, label + " parking")
			_check(Section.travelway(road_class, lanes) == travel, label + " travelway")
			_check(Section.carriageway(road_class, lanes) == travel + 2.0 * parking, label + " carriageway")
			var used: float = 0.0
			for strip in Section.strips(road_class, lanes):
				used += float(strip[1])
			if not highway:
				# The walks fill the right of way where the lanes leave room.
				var room: float = Section.row_m(road_class, lanes) * 0.5 - (travel * 0.5 + parking + Section.KERB_M + Section.VERGE_M + Section.WALK_M)
				if room >= 0.0:
					_check(is_equal_approx(snappedf(used, 0.01), Section.row_m(road_class, lanes) * 0.5), label + " fills its right of way (%.2f)" % used)
					_check(is_equal_approx(Section.widening(road_class, lanes), room), label + " widening")
				_check(Section.sidewalk(road_class, lanes) >= 1.5 and Section.sidewalk(road_class, lanes) <= Section.WALK_MAX_M, label + " sidewalk")
				_check(Section.verge(road_class, lanes) >= Section.KERB_M + Section.VERGE_M - 0.001, label + " verge")
			_check(Section.front(road_class, lanes) == 0.0, label + " leaves no lawn in front of the lots")
			_check(Section.car_lanes(road_class, lanes) == lanes, label + " car lanes")
			var id: String = Section.preset_id(road_class, lanes)
			_check(Section.carriageway(id) == Section.carriageway(road_class, lanes), label + " by id")
			_check(Section.of(id + "@40").row_m == 40.0, label + " row override")
		_check(is_equal_approx(Section.sidewalk(road_class), {"Highway": 0.0, "Local": 2.9, "Collector": 3.0, "Arterial": 3.0}[road_class]), road_class + " sidewalk (%.2f)" % Section.sidewalk(road_class))
		_check(is_equal_approx(Section.verge(road_class), {"Highway": 0.0, "Local": 0.7, "Collector": 1.25, "Arterial": 6.0}[road_class]), road_class + " verge (%.2f)" % Section.verge(road_class))
	_check(RoadLand.width_for("Local") == 0.018 and RoadLand.width_for("Collector") == 0.020, "street land")
	_check(RoadLand.width_for("Arterial") == 0.030 and RoadLand.width_for("Highway") == 0.050, "main road land")
	_check(is_equal_approx(RoadLand.width_for("local-1@20"), 0.020), "a section's right of way is its land")
	# On a wider right of way the sidewalk widens, then the verge.
	_check(is_equal_approx(Section.sidewalk("local-1@20"), 3.0) and is_equal_approx(Section.verge("local-1@20"), 10.0 - 3.0 - Section.PARKING_M - Section.WALK_MAX_M), "a wider right of way widens the walk, then the lawn (%.2f, %.2f)" % [Section.sidewalk("local-1@20"), Section.verge("local-1@20")])
	_check(Section.front("local-1@20") == 0.0, "and leaves no lawn in front of the lots")
	_check(is_equal_approx(Section.sidewalk("local-1@8"), 1.5), "a narrow right of way keeps the narrowest walk")
	# An edited section: a tram pair in the middle, a car lane and a bike lane each way.
	var outside: String = Section.encode(30.0, [["median", 0.35], ["car", 3.25], ["kerb", 0.15], ["verge", 0.8], ["sidewalk", 1.5], ["bus", 3.25]])
	_check(not Section.problems(outside).is_empty(), "a lane outside the kerb is refused")
	var strips: Array = [["median", 0.35], ["tram", 3.25], ["car", 3.25], ["bike", 1.8], ["kerb", 0.15], ["verge", 0.8], ["sidewalk", 2.0]]
	var id: String = Section.encode(24.0, strips)
	_check(Section.of(id).strips == strips, "an edited section round-trips (%s)" % id)
	_check(Section.car_lanes(id) == 1 and Section.count(id, "tram") == 1, "edited lanes")
	_check(is_equal_approx(Section.carriageway(id), 2.0 * (0.35 + 3.25 + 3.25 + 1.8)), "kerb to kerb")
	_check(is_equal_approx(Section.travelway(id), 2.0 * (0.35 + 6.5)), "travel lanes")
	_check(is_equal_approx(Section.strip_middle(id, "tram"), 0.35 + 1.625), "tram track middle")
	_check(Section.problems(id).is_empty(), "valid section: %s" % ", ".join(Section.problems(id)))
	_check(not Section.problems(Section.with_row(id, 18.0)).is_empty(), "the strips must fit the right of way")
	var stray: String = Section.encode(30.0, [["median", 0.35], ["car", 3.25], ["bus", 3.25], ["car", 3.25], ["kerb", 0.15]])
	_check(not Section.problems(stray).is_empty(), "a bus lane between car lanes is refused")
	var transit: String = Section.encode(14.0, [["median", 0.35], ["tram", 3.25], ["kerb", 0.15], ["verge", 0.8], ["sidewalk", 2.0]])
	_check(Section.problems(transit).is_empty() and Section.car_lanes(transit) == 0, "a transit-only section")
	quit(1 if not errors.is_empty() else 0)


func _check(ok: bool, message: String) -> void:
	if not ok:
		errors.append(message)
		push_error(message)
