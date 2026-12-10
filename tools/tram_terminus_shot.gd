extends SceneTree
## A tram loop round a corner that turns back at both ends (stops on both sides
## of the street), shot in 3D with the line tool open: user://tram_terminus.png
## (line tool, top view), _3d.png (tilted). -- seed=N
const Fixture = preload("res://tests/ui_fixture.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const Streets = preload("res://scripts/simulation/transit_streets.gd")

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	var seed_value := 1729
	var one_sided := false
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("seed="): seed_value = int(argument.substr(5))
		if argument == "one_sided": one_sided = true
	root.size = Vector2i(1400, 950)
	var main = await Fixture.attach(self, seed_value)
	main.playing = false
	main.dev_mode_enabled = true
	main.region.dev_mode = true
	var region = main.region
	var city: int = region.start_city_id
	var graph: Dictionary = Streets.graph(region, city, Streets.MAIN)
	# Two straight main streets meeting at a right angle near the centre.
	var best: Array = []
	var best_distance := INF
	for node in range(graph.points.size()):
		for e1 in graph.adjacency[node]:
			for e2 in graph.adjacency[node]:
				if e1 >= e2: continue
				var a: Dictionary = graph.edges[e1]
				var b: Dictionary = graph.edges[e2]
				if a.length < 0.12 or b.length < 0.12: continue
				var da: Vector2 = (graph.points[a.b if a.a == node else a.a] - graph.points[node]).normalized()
				var db: Vector2 = (graph.points[b.b if b.a == node else b.a] - graph.points[node]).normalized()
				if absf(da.dot(db)) > 0.2: continue
				var distance: float = graph.points[node].distance_to(region.cities[city].center_km)
				if distance < best_distance:
					best_distance = distance
					best = [node, e1, e2]
	if best.is_empty():
		print("NO CORNER"); quit(1); return
	var corner: Vector2 = graph.points[best[0]]
	var far_a: Vector2 = graph.points[graph.edges[best[1]].b if graph.edges[best[1]].a == best[0] else graph.edges[best[1]].a]
	var far_b: Vector2 = graph.points[graph.edges[best[2]].b if graph.edges[best[2]].a == best[0] else graph.edges[best[2]].a]
	var along_a: Vector2 = (far_a - corner).normalized()
	var along_b: Vector2 = (far_b - corner).normalized()
	# Out from street A round the corner to the end of street B, back on the
	# other side: each stop on the side whose traffic goes the way the tram does.
	var wanted: Array = [
		[far_a.lerp(corner, 0.25), -along_a], [corner.lerp(far_b, 0.75), along_b],
		[corner.lerp(far_b, 0.75), -along_b], [far_a.lerp(corner, 0.25), along_a],
	]
	if one_sided:
		# The far stop on one side only: the tram turns back past it.
		wanted.remove_at(2)
	var ids: Array = []
	var points: Array = []
	for entry in wanted:
		var normal: Vector2 = entry[1].orthogonal()
		var snapped: Dictionary = TransitNetwork.snap_stop(region, entry[0] + normal * 0.01, city, TransitNetwork.TRAM)
		if TransitNetwork.travel_vector(snapped).dot(entry[1]) < 0.0:
			snapped = TransitNetwork.snap_stop(region, entry[0] - normal * 0.01, city, TransitNetwork.TRAM)
		var stop: Dictionary = TransitNetwork.add_stop(region, TransitNetwork.TRAM, snapped)
		ids.append(int(stop.id)); points.append(stop.point)
	var plan: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.TRAM, points, true, 10.0, [], ids)
	if not plan.ok:
		print("PLAN FAILED: ", plan.reason); quit(1); return
	print("loop %.3f km, %.3f km new track, reversals at %s" % [plan.line.length_km, plan.line.track_km, Array(TransitNetwork.reversals(plan.line.path_points)).map(func(i): return plan.line.path_points[i])])
	print("stops %s" % [points])
	TransitNetwork.add_line(region, plan.line, region.current_day_key)
	var box := Rect2(corner, Vector2.ZERO).expand(far_a).expand(far_b).grow(0.06)
	main.map_view.focus_bounds(box, false)
	for i in range(3):
		await Fixture.settle_map(self, main.map_view)
		for frame in range(60): await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://tram_terminus_3d_top.png")
	# The line tool: stops as circles, the pointer snapped to one.
	main.transit_tool._choose_mode(TransitNetwork.TRAM)
	main.transit_tool.start()
	main.transit_tool.hover(TransitNetwork.stop_marker(TransitNetwork.find_stop(region, ids[1]), main.transit_pick_km()) + Vector2(0.004, 0.004))
	main.transit_tool._sync_map()
	for frame in range(30): await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://tram_terminus.png")
	main.transit_tool.cancel()
	main.set_3d_view(true)
	for frame in range(300): await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://tram_terminus_3d.png")
	# Close to the far terminus: the stub track and its crossover.
	main.set_3d_view(false)
	var end: Vector2 = TransitNetwork.find_stop(region, ids[1]).point
	main.map_view.focus_bounds(Rect2(end - Vector2(0.06, 0.06), Vector2(0.12, 0.12)), false)
	for frame in range(60): await process_frame
	main.set_3d_view(true)
	for frame in range(300): await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://tram_terminus_3d_end.png")
	# Both termini from above, close: _end_top.png (far), _start_top.png.
	main.set_3d_view(false)
	for pair in [["end", ids[1]], ["start", ids[0]]]:
		var at: Vector2 = TransitNetwork.find_stop(region, pair[1]).point
		main.map_view.focus_bounds(Rect2(at - Vector2(0.045, 0.03), Vector2(0.09, 0.06)), false)
		for frame in range(120): await process_frame
		await RenderingServer.frame_post_draw
		root.get_texture().get_image().save_png("user://tram_terminus_%s_top.png" % pair[0])
	print("SHOT")
	quit(0)
