extends SceneTree
## Organic growth G1: land enclosed by a drawn arterial loop fills a few
## blocks at a time, from its frontage inward, as the town's demand allows.
## No countdown: the district starts on the next day with demand. Every open
## block is reachable from the frontage over open streets.

const Setup = preload("res://scripts/simulation/region_setup.gd")
const InfillTest = preload("res://tests/infill_growth_smoke.gd")
const DayCalculator = preload("res://scripts/simulation/multiscale_day_calculator.gd")
const GrowthSteps = preload("res://scripts/simulation/growth_steps.gd")

const SEED = 8752568
const DAYS := 75

var errors := PackedStringArray()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var built: Dictionary = Setup.build(SEED, 0.1)
	if not built.errors.is_empty():
		return _finish(["Generation failed: %s" % built.errors])
	var region = built.region
	region.dev_mode = true
	var city: int = region.start_city_id
	# The district inside the loop: the strip between the town's square
	# frame and the loop also grows, from both roads at once.
	var frame: Rect2 = InfillTest.frame_open_land(region, city, 0, 1.6)
	# Towns do not start districts by themselves: place one in the loop.
	if InfillTest.place_district(region, city, frame) == null:
		return _finish(["No district could be placed inside the loop"])
	var rebuilt: Dictionary = InfillTest.rebuild(region, built.traffic_state)
	var flow = rebuilt.flow
	var state = rebuilt.traffic_state
	var district = null
	var openings: Array = [] # [day, completed step, open blocks]
	var start_day := -1
	var last_step := 0
	var started_ms: int = Time.get_ticks_msec()
	for day in range(1, DAYS + 1):
		var result: Dictionary = DayCalculator.advance_day(region, region.current_day_key + 1, flow, state)
		region = result.region
		flow = result.flow
		state = result.traffic_state
		if district == null:
			for neighborhood in region.neighborhoods:
				if neighborhood.city_id == city and neighborhood.development_plan != null and not neighborhood.initially_developed and frame.grow(-0.1).has_point(neighborhood.position_km):
					district = neighborhood
					start_day = day
					print("Day %d: %s started, %d blocks in %d steps" % [day, neighborhood.name, neighborhood.street_layout.blocks.size(), neighborhood.street_layout.phase_count()])
					break
		else:
			district = region.neighborhoods[district.id]
		if district == null:
			continue
		var step: int = district.development_plan.completed_phase
		if step != last_step:
			var open_blocks := 0
			for block in district.street_layout.blocks:
				if int(block.phase) <= step:
					open_blocks += 1
			openings.append([day, step, open_blocks])
			print("Day %d: step %d/%d open, %d blocks, %d residents, %d jobs" % [day, step, district.street_layout.phase_count(), open_blocks, district.population, district.jobs])
			_check_connected(district, step)
			last_step = step
	print("%d days simulated in %d ms" % [DAYS, Time.get_ticks_msec() - started_ms])
	if district != null:
		var behind := 0
		for b in district.buildings:
			if b.state == "Planned" and int(b.phase) + 3 <= district.development_plan.completed_phase:
				behind += 1
		if behind > 0:
			errors.append("%d buildings were left unbuilt three steps behind the front" % behind)
	if district == null:
		return _finish(["No district started inside the drawn loop"])
	if start_day > 3:
		errors.append("The district started on day %d; with demand it must start at once" % start_day)
	var layout = district.street_layout
	if layout.phase_count() < 6:
		errors.append("A district grows in at least 6 steps, got %d" % layout.phase_count())
	if openings.size() < 4:
		errors.append("Only %d growth steps opened in %d days; growth must be gradual and visible" % [openings.size(), DAYS])
	if not openings.is_empty() and openings[0][2] * 3 > layout.blocks.size():
		errors.append("The first step opened %d of %d blocks; a district must not appear at once" % [openings[0][2], layout.blocks.size()])
	# Blocks open from the frontage inward.
	var distance: Dictionary = GrowthSteps.node_distances(layout)
	var third: int = maxi(1, layout.phase_count() / 3)
	var first_mean: float = _mean_distance(layout, distance, 1, third)
	var last_mean: float = _mean_distance(layout, distance, layout.phase_count() - third + 1, layout.phase_count())
	print("Mean street distance from the frontage: first third of steps %.2f km, last third %.2f km" % [first_mean, last_mean])
	if first_mean >= last_mean:
		errors.append("Growth must start at the frontage: first step %.2f km, last %.2f km" % [first_mean, last_mean])
	_finish(errors)


static func _mean_distance(layout, distance: Dictionary, from_phase: int, to_phase: int) -> float:
	var total := 0.0
	var count := 0
	for block in layout.blocks:
		if int(block.phase) < from_phase or int(block.phase) > to_phase:
			continue
		var nearest := INF
		for node_id in block.nodes:
			nearest = minf(nearest, float(distance.get(int(node_id), INF)))
		if nearest < INF:
			total += nearest
			count += 1
	return total / maxf(1.0, float(count))


## Every open block touches a node reachable from the frontage over streets
## open at this step.
func _check_connected(district, step: int) -> void:
	var layout = district.street_layout
	var neighbours: Dictionary = {}
	for edge_id in range(layout.edges.size()):
		if layout.phases[edge_id] > step or layout.closed_edges.has(edge_id):
			continue
		var edge: Vector2 = layout.edges[edge_id]
		for pair in [[int(edge.x), int(edge.y)], [int(edge.y), int(edge.x)]]:
			if not neighbours.has(pair[0]):
				neighbours[pair[0]] = []
			neighbours[pair[0]].append(pair[1])
	var reached: Dictionary = {}
	var queue: Array = []
	for node_id in layout.arterial_nodes:
		reached[int(node_id)] = true
		queue.append(int(node_id))
	while not queue.is_empty():
		var current: int = queue.pop_back()
		for next in neighbours.get(current, []):
			if not reached.has(next):
				reached[next] = true
				queue.append(next)
	var cut_off := 0
	var open := 0
	for block in layout.blocks:
		if int(block.phase) > step or block.get("park", false):
			continue
		open += 1
		var touches := false
		for node_id in block.nodes:
			touches = touches or reached.has(int(node_id))
		if not touches:
			cut_off += 1
	# Blocks behind water or steep land may be planned without a street; a
	# few are tolerated, a pattern is not.
	if cut_off * 10 > open:
		errors.append("Step %d: %d of %d open blocks are not reachable over open streets" % [step, cut_off, open])


func _finish(found) -> void:
	if not found.is_empty():
		push_error("; ".join(found))
	quit(1 if not found.is_empty() else 0)
