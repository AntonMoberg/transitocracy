extends SceneTree
## Treatments fitted into a street's right of way (StreetCrossSection.derive):
## each takes room from spare right of way first, then parking, then narrower
## car lanes, then a car lane where a road diet is allowed; it never widens
## the street, and what does not fit is listed as missing with a reason.

const Section = preload("res://scripts/simulation/street_cross_section.gd")
var errors: Array[String] = []


func _initialize() -> void:
	var local_row: float = Section.row_m("Local")
	var collector_row: float = Section.row_m("Collector")
	var arterial_row: float = Section.row_m("Arterial")
	# Nothing to fit: the class's preset.
	_check(Section.derive("Local", 1, local_row, {}).id == "local-1", "no treatments, the preset")
	# A painted bike lane on a local street: the spare right of way holds it,
	# so the parking stays.
	var bike: Dictionary = Section.derive("Local", 1, local_row, {Section.BIKE_LANE: Section.BOTH})
	_check(bike.missing.is_empty(), "a bike lane fits a local street")
	var sources: Array = bike.applied[Section.FORWARD][Section.BIKE_LANE].map(func(taken: Dictionary) -> String: return taken.source)
	_check(sources == [Section.SPARE], "spare right of way before parking (%s)" % str(sources))
	_check(Section.count(bike.id, Section.BIKE) == 1 and Section.parking(bike.id) == Section.PARKING_M, "the bike lane beside the parking")
	# A bus lane takes the parking; with a bike lane too, both fit.
	var bus_bike: Dictionary = Section.derive("Local", 1, local_row, {Section.BUS_LANE: Section.BOTH, Section.BIKE_LANE: Section.BOTH})
	_check(bus_bike.missing.is_empty() and Section.count(bus_bike.id, Section.BUS) == 1 and Section.count(bus_bike.id, Section.BIKE) == 1 and Section.car_lanes(bus_bike.id) == 1, "a local street holds a bus lane and a bike lane (%s)" % str(Section.strips(bus_bike.id)))
	# A collector holds a transit lane and a protected bike lane.
	for transit in [Section.BUS_LANE, Section.TRAM_LANE]:
		var both_ways: Dictionary = Section.derive("Collector", 1, Section.row_m("Collector"), {transit: Section.BOTH, Section.BIKE_PROTECTED: Section.BOTH})
		_check(both_ways.missing.is_empty() and Section.car_lanes(both_ways.id) == 1, "a collector holds a %s and a protected bike lane (%s)" % [transit, str(both_ways.missing)])
	# On a collector the lawn alone holds it, so the parking stays and the
	# bike lane lies outside it.
	var wide_bike: Dictionary = Section.derive("Collector", 1, collector_row, {Section.BIKE_LANE: Section.BOTH})
	_check(Section.parking(wide_bike.id) == Section.PARKING_M, "a collector keeps its parking beside a bike lane")
	var kinds: Array = Section.strips(wide_bike.id).map(func(strip: Array) -> String: return strip[0])
	_check(kinds.find(Section.BIKE) == kinds.find(Section.PARKING) + 1, "the bike lane lies outside the parking (%s)" % str(kinds))
	# A bus lane: on a collector at the kerb, in place of the parking.
	var bus: Dictionary = Section.derive("Collector", 1, collector_row, {Section.BUS_LANE: Section.BOTH})
	_check(bus.missing.is_empty() and Section.count(bus.id, Section.BUS) == 1 and Section.car_lanes(bus.id) == 1, "a collector takes a bus lane each way")
	# A local street has 3.2 m to spare a side, short of a lane, and one car
	# lane: never the last one.
	var tight: Dictionary = Section.derive("Local", 1, local_row, {Section.BUS_LANE: Section.BOTH, Section.BIKE_PROTECTED: Section.BOTH}, true)
	_check(tight.missing.size() == 2 and tight.missing[0].kind == Section.BIKE_PROTECTED and tight.missing[0].reason == Section.BESIDE_TRANSIT and Section.car_lanes(tight.id) == 1, "a protected bike lane has no room beside a local bus lane (%s)" % str(tight.missing))
	# A local street's own bus or tram lane: 3.0 m in place of the parking, at
	# the kerb (kerbside stops). A collector's tram lane is at the kerb too.
	for kind in [Section.BUS_LANE, Section.TRAM_LANE]:
		var local_lane: Dictionary = Section.derive("Local", 1, local_row, {kind: Section.BOTH})
		var moving: Array = Section.moving(local_lane.id)
		_check(local_lane.missing.is_empty() and moving[-1][0] == (Section.BUS if kind == Section.BUS_LANE else Section.TRAM) and is_equal_approx(float(Section.strips(local_lane.id).filter(func(strip: Array) -> bool: return strip[0] == moving[-1][0])[0][1]), Section.STREET_LANE_M) and Section.parking(local_lane.id) == 0.0, "a local %s at the kerb, 3.0 m (%s)" % [kind, str(Section.strips(local_lane.id))])
	_check(Section.moving(Section.derive("Collector", 1, collector_row, {Section.TRAM_LANE: Section.BOTH}).id)[-1][0] == Section.TRAM, "a collector's tram lane at the kerb")
	# A local street keeps its parking beside a protected bike lane.
	var local_track: Dictionary = Section.derive("Local", 1, local_row, {Section.BIKE_PROTECTED: Section.BOTH})
	_check(local_track.missing.is_empty() and Section.parking(local_track.id) == Section.PARKING_M, "a local street keeps its parking beside a protected bike lane")
	# An arterial: the reserve lawn holds a bus lane; the parking stays and the
	# bus lane lies inside it.
	var arterial: Dictionary = Section.derive("Arterial", 2, arterial_row, {Section.BUS_LANE: Section.BOTH})
	_check(arterial.missing.is_empty() and Section.parking(arterial.id) == Section.PARKING_M and Section.car_lanes(arterial.id) == 2, "an arterial's lawn holds a bus lane")
	kinds = Section.strips(arterial.id).map(func(strip: Array) -> String: return strip[0])
	_check(kinds.find(Section.BUS) < kinds.find(Section.PARKING), "the bus lane lies inside the parking")
	_check(Section.moving(arterial.id)[0][0] == Section.BUS, "an arterial's bus lane lies beside the middle, where a tram's would")
	# A tram pair and a bus lane: one lane, the tram's, which buses share; no
	# car lane is taken for the bus.
	var both: Dictionary = {Section.TRAM_LANE: Section.BOTH, Section.BUS_LANE: Section.BOTH}
	var shared: Dictionary = Section.derive("Arterial", 2, arterial_row, both)
	_check(Section.count(shared.id, Section.TRAM) == 1 and Section.count(shared.id, Section.BUS) == 0 and Section.car_lanes(shared.id) == 2, "bus and tram share the tram's lane (%s)" % str(Section.strips(shared.id)))
	_check(shared.missing.is_empty() and shared.applied[Section.FORWARD][Section.BUS_LANE].is_empty(), "the shared bus lane takes no room (%s)" % str(shared.missing))
	_check(Section.derive("Arterial", 2, arterial_row, both, [Section.BUS_LANE]).id == shared.id, "a road diet changes nothing for it")
	# A road diet the bus lane may take is the tram's too: the shared lane,
	# never a bus lane in the middle and the tram left in the traffic.
	var three_row: float = Section.row_m(Section.preset_id("Arterial", 3))
	var dieted: Dictionary = Section.derive("Arterial", 3, three_row, both, [Section.BUS_LANE])
	_check(Section.count(dieted.id, Section.TRAM) == 1 and Section.count(dieted.id, Section.BUS) == 0 and dieted.missing.is_empty(), "a bus lane's road diet lets the tram take the lane (%s)" % str(Section.strips(dieted.id)))
	var tram_moving: Array = Section.moving(shared.id)
	_check(tram_moving[0][0] == Section.TRAM, "the tram lane lies beside the median")
	var collector_both: Dictionary = Section.derive("Collector", 1, collector_row, both)
	_check(Section.count(collector_both.id, Section.TRAM) == 1 and Section.count(collector_both.id, Section.BUS) == 0 and Section.moving(collector_both.id)[-1][0] == Section.TRAM, "on a collector they share the kerb lane")
	# A tram lane is a pair, even when asked for one way.
	var one_way: Dictionary = Section.derive("Arterial", 2, arterial_row, {Section.TRAM_LANE: Section.FORWARD})
	_check(Section.count(one_way.id, Section.TRAM, 1, Section.SIDE_LEFT) == 1, "a tram lane each way")
	# A bus lane one way only.
	var forward: Dictionary = Section.derive("Collector", 1, collector_row, {Section.BUS_LANE: Section.FORWARD})
	_check(Section.count(forward.id, Section.BUS, 1, Section.SIDE_RIGHT) == 1 and Section.count(forward.id, Section.BUS, 1, Section.SIDE_LEFT) == 0, "a one-way bus lane")
	# A protected bike lane: on the road at the kerb, behind a raised
	# separator outside the parking; the kerb moves out over the verge.
	var track: Dictionary = Section.derive("Collector", 1, collector_row, {Section.BIKE_PROTECTED: Section.BOTH})
	kinds = Section.strips(track.id).map(func(strip: Array) -> String: return strip[0])
	_check(track.missing.is_empty() and kinds.find(Section.BIKE) == kinds.find(Section.KERB) - 1 and kinds.find(Section.SEPARATOR) == kinds.find(Section.BIKE) - 1 and kinds.find(Section.PARKING) == kinds.find(Section.SEPARATOR) - 1, "a collector's protected bike lane lies on the road at the kerb, behind a separator outside the parking (%s)" % str(kinds))
	var plain: float = Section.carriageway(Section.preset_id("Collector", 1))
	_check(is_equal_approx(Section.carriageway(track.id), plain + 2.0 * (Section.PROTECTED_BIKE_M + Section.SEPARATOR_M)), "the carriageway holds the bike lane and its separator (%.2f m)" % Section.carriageway(track.id))
	_check(Section.problems(track.id).is_empty(), "the protected section is valid (%s)" % str(Section.problems(track.id)))
	# No parking frees the parking lanes.
	_check(Section.parking(Section.derive("Local", 1, local_row, {Section.NO_PARKING: Section.BOTH}).id) == 0.0, "no parking")
	# Never wider than the right of way, whatever is asked.
	var everything: Dictionary = {Section.TRAM_LANE: Section.BOTH, Section.BUS_LANE: Section.BOTH, Section.BIKE_PROTECTED: Section.BOTH, Section.BIKE_LANE: Section.BOTH, Section.NO_PARKING: Section.BOTH}
	for road_class in ["Local", "Collector", "Arterial"]:
		for lanes in range(1, Section.max_lanes(road_class) + 1):
			for allow in [false, true]:
				var row: float = Section.row_m(road_class, lanes)
				var derived: Dictionary = Section.derive(road_class, lanes, row, everything, allow)
				_check(Section.used_m(derived.id) <= row + 0.02, "%s %d (diet %s) fits its %.1f m (%.2f m)" % [road_class, lanes, allow, row, Section.used_m(derived.id)])
				_check(Section.car_lanes(derived.id) >= 1, "%s %d keeps a car lane each way" % [road_class, lanes])
				if not allow:
					_check(Section.car_lanes(derived.id) == lanes, "%s %d keeps its car lanes without a road diet" % [road_class, lanes])
	# Highways take none.
	_check(Section.derive("Highway", 2, 50.0, {Section.BUS_LANE: Section.BOTH}).missing[0].reason == Section.NOT_HERE, "highways take no treatments")
	for error in errors:
		push_error(error)
	quit(1 if not errors.is_empty() else 0)


func _check(ok: bool, message: String) -> void:
	if not ok:
		errors.append(message)
