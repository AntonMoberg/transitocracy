extends SceneTree
## Map preparation (MapGeometry.index_source) on a capture of the test world's
## map, with and without bike lanes on the start city's roads: the time of
## each stage, best of a few runs, and a digest of the result (features,
## their fingerprints and the grid) to check a change keeps it the same. And
## a patch of the plain map with each policy (MapGeometry.patch_source),
## checked feature by feature against the map prepared whole.
##
##   Godot_console.exe --headless --path <project> --script res://tools/map_index_benchmark.gd [-- --runs=3]

const UiFixture = preload("res://tests/ui_fixture.gd")
const Geometry = preload("res://scripts/ui/map_geometry.gd")
const StreetPolicies = preload("res://scripts/simulation/street_policies.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const Renderer = preload("res://scripts/ui/map_chunk_renderer.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var runs := 3
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--runs="):
			runs = int(arg.trim_prefix("--runs="))
	var main = await UiFixture.attach_small(self)
	main.playing = false
	var renderer = main.map_view.chunk_renderer
	var city_area: int = main.region.city_jurisdiction_ids[main.region.start_city_id]
	var plain: Dictionary = _capture(renderer)
	var plain_source: Dictionary = _bench("plain", plain, runs, {})
	var plain_marks: Dictionary = plain_source.street_marks
	# Kept markings (source.street_marks) must change nothing: the same
	# digest warm as cold.
	_bench("plain again", plain, runs, plain_marks)
	var district_area: int = main.region.neighborhoods[main.region.cities[main.region.start_city_id].neighborhood_ids[0]].jurisdiction_id
	var scenarios: Array = [
		["bike lanes on one district's streets", [StreetPolicies.AREA_GROUPS[1]], district_area],
		["bike lanes on main roads", [StreetPolicies.AREA_GROUPS[0]], city_area],
		["bike lanes on main roads and streets", [StreetPolicies.AREA_GROUPS[0], StreetPolicies.AREA_GROUPS[1]], city_area],
	]
	var failed := false
	for scenario in scenarios:
		var since: int = main.region.road_geometry_revision
		for group in scenario[1]:
			StreetPolicies.enact(main.region, Section.BIKE_LANE, StreetPolicies.area_scope(scenario[2], group))
		var sections = Renderer.section_changes(main.region, since)
		var full: Dictionary = _bench(scenario[0], _capture(renderer), runs, {})
		# A patch of the plain source must come to what preparing it all does.
		var plain_digest: String = _digest(plain_source)
		var best := 1 << 62
		var patched: Dictionary = {}
		for run in range(runs):
			var started := Time.get_ticks_usec()
			patched = Geometry.patch_source(plain_source, sections)
			best = mini(best, Time.get_ticks_usec() - started)
		print("%s, patched: %.0f ms %s (%d streets changed)" % [scenario[0], best / 1000.0, patched.preparation_us, sections.size()])
		failed = _compare(full, patched) or failed
		if _digest(plain_source) != plain_digest:
			print("  FAIL: the patch changed the source it was made from")
			failed = true
		_repeal(main)
	failed = _check_kept_kerbs(main, renderer, city_area, runs) or failed
	print("PATCH CHECK %s" % ("FAILED" if failed else "passed"))
	quit(0)


## A patch that keeps every kerb where it was: the main roads (bike lanes on
## them, so they carry sections) with a bus lane in their inner car lane's
## place, the same widths. Only those roads and their junctions are made
## again (the streets meeting them see nothing move); checked against the
## map prepared whole. True if it differs.
func _check_kept_kerbs(main, renderer, city_area: int, runs: int) -> bool:
	StreetPolicies.enact(main.region, Section.BIKE_LANE, StreetPolicies.area_scope(city_area, StreetPolicies.AREA_GROUPS[0]))
	var base: Dictionary = _capture(renderer)
	var base_source: Dictionary = _bench("main roads with bike lanes", base, 1, {})
	var kept: Dictionary = base.duplicate(true)
	var sections: Dictionary = {}
	for feature in kept.features:
		if feature.get("layer") != "roads" or feature.get("kind") != "line" or not feature.has("section"):
			continue
		var section: Dictionary = Section.of(String(feature.section), int(feature.get("lanes", 1)))
		var strips: Array = section.strips.duplicate(true)
		for strip in strips:
			if strip[0] == Section.CAR:
				strip[0] = Section.BUS
				break
		feature.section = Section.encode(section.row_m, strips)
		sections[String(feature.identity)] = feature.section
	var full: Dictionary = _bench("bus lanes in car lanes (kerbs kept)", kept, runs, {})
	var patched: Dictionary = {}
	var best := 1 << 62
	for run in range(runs):
		var started := Time.get_ticks_usec()
		patched = Geometry.patch_source(base_source, sections)
		best = mini(best, Time.get_ticks_usec() - started)
	print("bus lanes in car lanes (kerbs kept), patched: %.0f ms %s (%d streets changed)" % [best / 1000.0, patched.preparation_us, sections.size()])
	var failed: bool = _compare(full, patched)
	_repeal(main)
	return failed


## Every policy taken off again.
func _repeal(main) -> void:
	for policy in main.region.street_policies.duplicate():
		StreetPolicies.repeal(main.region, int(policy.id))


## Prints where a patched source differs from one prepared whole; true if it
## does.
func _compare(full: Dictionary, whole_patched: Dictionary) -> bool:
	# The patch leaves fingerprints as they were: its features hashed here.
	var patched: Dictionary = whole_patched.duplicate()
	patched.fingerprints = {}
	for feature in whole_patched.features:
		if feature.layer != "removed":
			patched.fingerprints[feature.get("identity", "")] = {"hash": hash(feature)}
	var missing: Array = []
	var extra: Array = []
	var differ: Array = []
	for identity in full.fingerprints:
		if not patched.fingerprints.has(identity):
			missing.append(identity)
		elif patched.fingerprints[identity].hash != full.fingerprints[identity].hash:
			differ.append(identity)
	for identity in patched.fingerprints:
		if not full.fingerprints.has(identity):
			extra.append(identity)
	var bays_full: Array = full.parking_bays.duplicate()
	var bays_patched: Array = patched.parking_bays.duplicate()
	bays_full.sort()
	bays_patched.sort()
	var stops_full: Array = full.stop_lines.map(func(line): return str(line))
	var stops_patched: Array = patched.stop_lines.map(func(line): return str(line))
	stops_full.sort()
	stops_patched.sort()
	var live := 0
	for feature in patched.features:
		if feature.layer != "removed":
			live += 1
	print("  features %d whole, %d patched; missing %d, extra %d, different %d; bays %s; stop lines %s" % [full.features.size(), live, missing.size(), extra.size(), differ.size(), "same" if bays_full == bays_patched else "DIFFERENT (%d / %d)" % [bays_full.size(), bays_patched.size()], "same" if stops_full == stops_patched else "DIFFERENT (%d / %d)" % [stops_full.size(), stops_patched.size()]])
	for label in ["missing", "extra", "different"]:
		var list: Array = {"missing": missing, "extra": extra, "different": differ}[label]
		if not list.is_empty():
			print("    %s e.g. %s" % [label, list.slice(0, 6)])
	return not (missing.is_empty() and extra.is_empty() and differ.is_empty() and bays_full == bays_patched and stops_full == stops_patched and live == full.features.size())


## The renderer's capture of the region as it stands, before preparation.
func _capture(renderer) -> Dictionary:
	while not renderer.workers.is_empty():
		renderer._poll_workers()
		OS.delay_msec(5)
	renderer._start_snapshot(renderer.signature())
	# A stand-in early-source job keeps the capture from handing itself to a worker.
	renderer.workers.append({"thread": null, "kind": "base_index", "epoch": -1})
	var started := Time.get_ticks_usec()
	while renderer.snapshot_stage < 6:
		renderer._capture_snapshot(Time.get_ticks_usec() + 1000000)
	print("capture %.0f ms" % ((Time.get_ticks_usec() - started) / 1000.0))
	renderer.workers.pop_back()
	var snapshot: Dictionary = renderer.snapshot
	snapshot.previous = {}
	renderer.snapshot = {}
	return snapshot


## Prepares `snapshot` with the markings `marks` kept from before; returns
## the source prepared.
func _bench(label: String, snapshot: Dictionary, runs: int, marks: Dictionary) -> Dictionary:
	var best: Dictionary = {}
	var digest := ""
	var kept: Dictionary = {}
	snapshot.street_marks = {}
	for run in range(runs):
		var copy: Dictionary = snapshot.duplicate(true)
		copy.street_marks = marks
		var started := Time.get_ticks_usec()
		var source: Dictionary = Geometry.index_source(copy)
		var total := Time.get_ticks_usec() - started
		var timings: Dictionary = source.preparation_us
		for stage in timings:
			best[stage] = mini(int(best.get(stage, 1 << 62)), int(timings[stage]))
		best["wall"] = mini(int(best.get("wall", 1 << 62)), total)
		digest = _digest(source)
		kept = source
		if run == 0 and OS.get_cmdline_user_args().has("--kinds"):
			var kinds: Dictionary = {}
			for feature in source.features:
				var parts: PackedStringArray = String(feature.get("identity", "")).split(":")
				var kind: String = feature.layer + "/" + (parts[0] if parts.size() < 4 else parts[0] + ".." + parts[3])
				kinds[kind] = int(kinds.get(kind, 0)) + 1
			var sorted: Array = kinds.keys()
			sorted.sort_custom(func(a, b): return kinds[a] > kinds[b])
			print("  kinds: %s" % ", ".join(sorted.slice(0, 25).map(func(k): return "%s %d" % [k, kinds[k]])))
	var parts: PackedStringArray = []
	for stage in best:
		parts.append("%s %.0f" % [stage, best[stage] / 1000.0])
	print("%s: %s ms | %s" % [label, ", ".join(parts), digest])
	return kept


## Features, fingerprints and grid, summed up.
func _digest(source: Dictionary) -> String:
	var identities: Array = source.fingerprints.keys()
	identities.sort()
	var prints: Array = []
	for identity in identities:
		prints.append(source.fingerprints[identity].hash)
	var cells := 0
	var entries := 0
	for layer in source.grid:
		for bucket in source.grid[layer]:
			for cell in source.grid[layer][bucket]:
				cells += 1
				entries += source.grid[layer][bucket][cell].size()
	return "%d features, fingerprints %x, grid %d cells %d entries, %d stop lines, %d bays" % [source.features.size(), hash([identities, prints]), cells, entries, source.get("stop_lines", []).size(), source.get("parking_bays", []).size()]
