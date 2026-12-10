extends SceneTree
## Places a district across or beside the start town's river, opens all of
## it and builds it out, then shoots it from above and in 3D:
## user://river_district_<seed>.png and _3d.png. -- seed=N template=ID
const Fixture = preload("res://tests/ui_fixture.gd")
const Templates = preload("res://scripts/simulation/district_templates.gd")
const Streets = preload("res://scripts/simulation/street_network.gd")
const Inventory = preload("res://scripts/simulation/building_inventory.gd")

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	var seed_value := 15
	var template_id := "rect:2x2:3x3"
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("seed="): seed_value = int(argument.substr(5))
		elif argument.begins_with("template="): template_id = argument.substr(9)
	root.size = Vector2i(1400, 950)
	var main = await Fixture.attach(self, seed_value)
	main.playing = false
	main.dev_mode_enabled = true
	main.region.dev_mode = true
	var region = main.region
	var city: int = region.start_city_id
	var center: Vector2 = region.cities[city].center_km
	var axis: Vector2 = region.cities[city].get("street_axis", Vector2.RIGHT).normalized()
	# The open spot nearest the centre whose district takes in some water.
	var best: Dictionary = {}
	var best_distance := INF
	for y in range(-30, 31):
		for x in range(-30, 31):
			var cursor: Vector2 = center + axis * float(x) * 0.05 + axis.orthogonal() * float(y) * 0.05
			if cursor.distance_to(center) >= best_distance or region.terrain.water_at(cursor):
				continue
			var placement: Dictionary = Templates.snap(region, city, template_id, cursor, 0)
			if placement.is_empty() or not Templates.check(region, city, placement).is_empty():
				continue
			var wet := false
			var outline: PackedVector2Array = Templates.outline(placement)
			for i in range(25):
				var point: Vector2 = outline[0].lerp(outline[1], float(i % 5) / 4.0).lerp(outline[3].lerp(outline[2], float(i % 5) / 4.0), float(i / 5) / 4.0)
				wet = wet or region.terrain.water_at(point)
			if not wet or Templates.buildable(region, city, placement).is_empty():
				continue
			best = {"cursor": cursor, "placement": placement}
			best_distance = cursor.distance_to(center)
	if best.is_empty():
		print("NO RIVER SPOT")
		quit(1)
		return
	print("placing at %s" % best.cursor)
	main._on_map_mode_selected(2)
	main._choose_district(template_id)
	main._place_district(best.cursor)
	if main.district_staged.is_empty():
		print("NOT STAGED: %s" % main.district_status.text)
		quit(1)
		return
	var before: int = region.neighborhoods.size()
	main._build_staged_district()
	for frame in range(1200):
		await process_frame
		if main.region.neighborhoods.size() > before and not main._region_snapshot_busy():
			break
	region = main.region
	var n = region.neighborhoods[-1]
	print("placed %s: %s" % [n.name, main.district_status.text])
	n.initially_developed = true
	for phase in range(1, n.street_layout.phase_count() + 1):
		Streets.open_phase(region, n, phase)
		n.development_plan.completed_phase = phase
	Inventory.rebuild(region, n, true)
	var parks := 0
	var bridges := 0
	for block in n.street_layout.blocks:
		if block.park: parks += 1
	for id in n.street_layout.grade_separated_edges: bridges += 1
	print("blocks %d (green %d), streets %d (closed %d, bridges %d), buildings %d" % [n.street_layout.blocks.size(), parks, n.street_layout.edges.size(), n.street_layout.closed_edges.size(), bridges, n.buildings.size()])
	main._choose_district("")
	main._on_map_mode_selected(0)
	main.map_view.region = region
	main.map_view.refresh_terrain()
	var box: Rect2 = n.street_layout.bounds.grow(0.15)
	main.map_view.focus_bounds(box, false)
	for i in range(3):
		await Fixture.settle_map(self, main.map_view)
		for frame in range(60):
			await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://river_district_%d.png" % seed_value)
	main.set_3d_view(true)
	for frame in range(300):
		await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://river_district_%d_3d.png" % seed_value)
	print("SHOT")
	quit(0)
