extends SceneTree
## Map preparation (MapGeometry.index_source) on a capture of the test world's
## map, with and without bike lanes on the start city's roads: the time of
## each stage, best of a few runs, and a digest of the result (features,
## their fingerprints and the grid) to check a change keeps it the same.
##
##   Godot_console.exe --headless --path <project> --script res://tools/map_index_benchmark.gd [-- --runs=3]

const UiFixture = preload("res://tests/ui_fixture.gd")
const Geometry = preload("res://scripts/ui/map_geometry.gd")
const StreetPolicies = preload("res://scripts/simulation/street_policies.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")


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
	var plain_marks: Dictionary = _bench("plain", plain, runs, {})
	# Kept markings (source.street_marks) must change nothing: the same
	# digest warm as cold.
	_bench("plain again", plain, runs, plain_marks)
	StreetPolicies.enact(main.region, Section.BIKE_LANE, StreetPolicies.area_scope(city_area, StreetPolicies.AREA_GROUPS[0]))
	StreetPolicies.enact(main.region, Section.BIKE_LANE, StreetPolicies.area_scope(city_area, StreetPolicies.AREA_GROUPS[1]))
	var bikes: Dictionary = _capture(renderer)
	_bench("bike lanes", bikes, runs, {})
	_bench("bike lanes after plain", bikes, runs, plain_marks)
	quit(0)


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
## the markings it kept.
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
		kept = source.get("street_marks", {})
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
