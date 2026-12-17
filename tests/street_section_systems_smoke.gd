extends SceneTree
## Systems read a street's section (StreetCrossSection): the traffic layer
## lays car lanes where its car strips are and bus lanes and tram tracks as
## lanes of their own that carry no cars; stops follow the strips; the map
## paints the strips.

const Section = preload("res://scripts/simulation/street_cross_section.gd")
const Lanes = preload("res://scripts/simulation/traffic_lanes.gd")
const StopSites = preload("res://scripts/simulation/stop_sites.gd")
const Detail = preload("res://scripts/ui/street_detail_geometry.gd")
var errors: Array[String] = []


func _initialize() -> void:
	var middle_tram: String = Section.encode(26.0, [["median", 0.35], ["tram", 3.25], ["car", 3.25], ["parking", 2.4], ["kerb", 0.15], ["verge", 0.8], ["sidewalk", 2.0]])
	var kerb_bus: String = Section.encode(24.0, [["median", 0.35], ["car", 3.25], ["bus", 3.25], ["bike", 1.8], ["kerb", 0.15], ["verge", 0.8], ["sidewalk", 2.0]])
	var transit_only: String = Section.encode(14.0, [["median", 0.35], ["tram", 3.25], ["kerb", 0.15], ["verge", 0.8], ["sidewalk", 2.0]])
	var streets: Array = []
	var x := 0.0
	for section in [middle_tram, kerb_bus, transit_only, "collector-2"]:
		streets.append({"key": "s%d" % streets.size(), "path": PackedVector2Array([Vector2(x, 0.0), Vector2(x, 0.3)]), "class": "Collector", "section": section,
			"lanes": Section.car_lanes(section), "speed": 10.0, "source": [0, streets.size(), streets.size()], "stations": PackedFloat32Array(), "separated": false})
		x += 0.2
	var lanes = Lanes.build(streets, Vector2.ZERO)
	var by_section: Dictionary = {}
	for way in range(lanes.way_from.size()):
		by_section[lanes.way_section[way]] = way
	var tram_way: int = by_section[middle_tram]
	_check(lanes.way_tracks[tram_way].size() == 1 and lanes.way_tracks[tram_way][0].kind == "car", "a middle tram street has one car lane each way")
	_check(is_equal_approx(lanes.way_tracks[tram_way][0].offset, 0.35 + 3.25 + 1.625), "its car lane lies outside the tram (%.2f m)" % lanes.way_tracks[tram_way][0].offset)
	var tram = lanes.transit_track(tram_way, "tram")
	_check(tram != null and is_equal_approx(tram.offset, 0.35 + 1.625), "the tram has its own track beside the middle")
	_check(lanes.transit_track(tram_way, "bus") == null, "buses share the cars' lane there")
	var bus_way: int = by_section[kerb_bus]
	_check(lanes.transit_track(bus_way, "bus") != null and lanes.way_tracks[bus_way].size() == 1, "a kerbside bus lane is a lane of its own")
	_check(lanes.way_no_cars[bus_way] == 0 and lanes.way_no_cars[by_section[transit_only]] == 1, "a transit-only street carries no cars")
	_check(lanes.transit_track(by_section[transit_only], "tram") != null, "its one lane is the tram's")
	var preset: int = by_section["collector-2"]
	_check(lanes.way_tracks[preset].size() == 2 and lanes.way_transit[preset].is_empty(), "a preset street is as before")
	_check(is_equal_approx(lanes.way_tracks[preset][1].offset, 0.35 + 3.25 * 1.5), "its lanes lie where they did")
	# Stops follow the strips.
	_check(StopSites.kind_for("Tram", "Collector", 1, middle_tram) == StopSites.ISLAND, "a middle tram pair stops at an island")
	_check(StopSites.kind_for("Bus", "Collector", 1, kerb_bus) == StopSites.KERB, "a kerbside bus lane stops at the kerb")
	_check(StopSites.kind_for("Bus", "Collector", 1, middle_tram) == StopSites.BULB, "a bus beside parking stops on a bulb")
	_check(StopSites.kind_for("Tram", "Arterial", 2, Section.preset_id("Arterial", 2)) == StopSites.kind_for("Tram", "Arterial", 2), "presets keep their stops")
	var site: Dictionary = StopSites.site({"id": 1, "mode": "Tram", "point": Vector2.ZERO, "heading": 0.0, "road_class": "Collector"}, 1, 1, middle_tram)
	_check(site.kind == StopSites.ISLAND and is_equal_approx(float(site.edge_m), 0.35 + 3.25), "the island stands at the tram track's outer edge")
	# The map paints them.
	var additions: Array = []
	Detail._markings(additions, {"identity": "t", "road_class": "Collector", "lanes": 1, "section": kerb_bus}, PackedVector2Array([Vector2.ZERO, Vector2(0.0, 0.2)]), "t")
	var kinds: Dictionary = {}
	for addition in additions:
		if ":strip:" in String(addition.identity):
			kinds[String(addition.identity).get_slice(":strip:", 1).get_slice(":", 0)] = true
	_check(kinds.has("bus") and kinds.has("bike"), "bus and bike lanes are painted (%s)" % str(kinds.keys()))
	_finish()


func _finish() -> void:
	for error in errors:
		push_error(error)
	quit(1 if not errors.is_empty() else 0)


func _check(ok: bool, message: String) -> void:
	if not ok:
		errors.append(message)
