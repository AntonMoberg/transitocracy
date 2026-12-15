extends SceneTree

const TestWorld = preload("res://tests/test_world.gd")
const Traffic = preload("res://scripts/simulation/multiscale_traffic.gd")
const Local = preload("res://scripts/simulation/local_street_traffic.gd")

var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var setup: Dictionary = TestWorld.build(1729)
	var region = setup["region"]
	var state = setup["traffic_state"]
	var profile = setup["flow"]
	var start: int = state.unix_seconds
	var one_step = Traffic.fork_for_week(state)
	var chunks = Traffic.fork_for_week(state)
	for probe in [one_step, chunks]:
		for record in probe.local_districts.values():
			record["capacity"] = 0.001
	Local.advance_to(region, profile, one_step, start + 900)
	for offset in range(60, 901, 60):
		Local.advance_to(region, profile, chunks, start + offset)
	var queue_total := 0.0
	for neighborhood_id in one_step.local_districts:
		var whole: Dictionary = one_step.local_districts[neighborhood_id]
		var split: Dictionary = chunks.local_districts[neighborhood_id]
		queue_total += whole["queued"]
		_check(absf(whole["queued"] - split["queued"]) < 0.01, "local queue integration must not depend on frame batching: %.4f vs %.4f" % [whole["queued"], split["queued"]])
		_check(absf(whole["entered"] - whole["discharged"] - whole["queued"]) < 0.01, "congested local queues must conserve flow")
		_check(state.local_districts[neighborhood_id]["entered"] == 0.0, "forked local traffic must not mutate live counters")
	_check(queue_total > 1.0, "capacity-limited streets must build real queues")
	var before: Dictionary = Local.copy_districts(one_step.local_districts)
	Traffic.change_mode(region, profile, one_step, Traffic.MINUTE, Traffic.DAY)
	Traffic.change_mode(region, profile, one_step, Traffic.DAY, Traffic.MINUTE)
	var home: int = region.cities[region.start_city_id]["neighborhood_ids"][0] # hidden towns have no streets
	_check(one_step.local_clock == start + 900 and one_step.local_districts[home]["queues"] == before[home]["queues"], "zoom and simulation mode changes must preserve local queues")
	# Somewhere in town, trips blocked on one local street go round by another.
	var used := 0
	var rerouted := false
	for district_id in region.cities[region.start_city_id]["neighborhood_ids"]:
		if rerouted or not one_step.local_districts.has(district_id) or region.neighborhoods[district_id].street_layout == null:
			continue
		var layout = region.neighborhoods[district_id].street_layout
		var record: Dictionary = one_step.local_districts[district_id]
		for edge_id in range(layout.edges.size()):
			if rerouted or layout.classes[edge_id] != "Local" or Local.edge_rate(record, edge_id).length() <= 0.0:
				continue
			used += 1
			var queues: PackedVector2Array = record["queues"]
			queues.fill(Vector2.ZERO)
			record["queues"] = queues
			Local._reroute(region.neighborhoods[district_id], record)
			var old_weights: PackedVector2Array = record["weights"].duplicate()
			queues[edge_id] = Vector2(1000000, 1000000)
			record["queues"] = queues
			Local._reroute(region.neighborhoods[district_id], record)
			rerouted = record["weights"] != old_weights
	_check(used > 0, "actual neighborhood trips must reach local streets")
	_check(rerouted, "hourly local routing must react to queued delay and use alternatives")
	if failures == 0:
		print("Congested local flow, conservation, batching, mode invariance, and alternatives passed.")
	quit(1 if failures > 0 else 0)


func _check(condition: bool, description: String) -> void:
	if not condition:
		failures += 1
		push_error(description)
