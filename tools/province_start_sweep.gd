extends SceneTree
## Generates new province worlds for many seeds and reports failures, times
## and the start town. Usage: Godot --headless --script res://tools/province_start_sweep.gd [-- count=20 first=1]

const Setup = preload("res://scripts/simulation/region_setup.gd")


func _initialize() -> void:
	var count := 20
	var first := 1
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("count="): count = int(argument.substr(6))
		if argument.begins_with("first="): first = int(argument.substr(6))
	var failures := 0
	var total_ms := 0.0
	for seed_value in range(first, first + count):
		var started := Time.get_ticks_msec()
		var built: Dictionary = Setup.build(seed_value, 0.1)
		var ms: int = Time.get_ticks_msec() - started
		total_ms += ms
		var region = built.region
		if not built.errors.is_empty():
			failures += 1
			print("SWEEP seed %d FAILED in %d ms: %s" % [seed_value, ms, built.errors.slice(0, 3)])
			continue
		var start: Dictionary = region.cities[region.start_city_id]
		var residents := 0
		for id in start.neighborhood_ids:
			residents += region.neighborhoods[id].population
		var rooted: PackedByteArray = preload("res://scripts/simulation/road_graph.gd").neighborhoods_connected_to_start(region)
		var cut := 0
		for city_id in region.starting_city_ids:
			if rooted[region.cities[city_id].neighborhood_ids[0]] == 0:
				cut += 1
		print("SWEEP seed %d ok in %d ms: %d provinces, %d towns (%d inhabited), start %s (%s, %s) %d residents; %d of %d generated towns cut off" % [seed_value, ms, region.provinces.size(), region.cities.size(), region.inhabited_city_ids.size(), start.name, start.settlement_role, start.founding_reason, residents, cut, region.starting_city_ids.size()])
	print("SWEEP %d of %d failed; average %.1f s" % [failures, count, total_ms / count / 1000.0])
	quit()
