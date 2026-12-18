extends SceneTree
## Close-ups of street corners in the city view, from above: a junction of
## two main roads and one of a district's local streets, to see the kerbs,
## the corner paving and the crosswalks meet.
## Run with a graphical renderer; saves user://junction_*.png.

const UiFixture = preload("res://tests/ui_fixture.gd")
const Topology = preload("res://scripts/simulation/road_topology.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1400, 1000)
	var main = await UiFixture.attach_small(self)
	main.playing = false
	var region = main.region
	var city_id: int = region.start_city_id
	var center: Vector2 = region.cities[city_id].center_km
	main._navigate_to(region.city_jurisdiction_ids[city_id])
	await _settle(40)
	var shots: Array = []
	# Main roads crossing: the end shared by four non-highway links nearest
	# the city's centre.
	var ends: Dictionary = {}
	for link in region.road_links:
		if link.road_class == "Highway" or link.points.size() < 2:
			continue
		for point in [link.points[0], link.points[-1]]:
			var key := Vector2i((point / 0.0005).round())
			if not ends.has(key):
				ends[key] = [point, []]
			ends[key][1].append(link.road_class)
	var best: Variant = null
	for key in ends:
		if ends[key][1].size() >= 4 and (best == null or ends[key][0].distance_to(center) < best.distance_to(center)):
			best = ends[key][0]
	if best != null:
		shots.append(["main", best, Vector2.RIGHT])
		# A bus lane and a bike lane on the roads leaving it, to see their
		# painted symbols.
		var refs: Array = []
		for link in region.road_links:
			if link.road_class != "Highway" and link.points.size() >= 2 and (link.points[0].distance_to(best) < 0.001 or link.points[-1].distance_to(best) < 0.001):
				refs.append({"link_id": link.id})
		main.enact_street_policy("bus_lane", {"corridor": refs.slice(0, 2)})
		main.enact_street_policy("bike_lane", {"corridor": refs.slice(0, 2)})
		await _settle(60)
	# A district's local streets: a node where four of its streets meet.
	for neighborhood in region.neighborhoods:
		var layout = neighborhood.street_layout
		if layout == null or neighborhood.development_plan == null:
			continue
		var degree: Dictionary = {}
		for edge_id in range(layout.edges.size()):
			if layout.phases[edge_id] > neighborhood.development_plan.completed_phase:
				continue
			for end in [int(layout.edges[edge_id].x), int(layout.edges[edge_id].y)]:
				degree[end] = int(degree.get(end, 0)) + 1
		for node in degree:
			if degree[node] == 4:
				shots.append(["local", layout.nodes[node], Vector2.RIGHT])
				# A painted bike lane on its streets.
				var local_refs: Array = []
				for edge_id in range(layout.edges.size()):
					if int(layout.edges[edge_id].x) == node or int(layout.edges[edge_id].y) == node:
						local_refs.append({"neighborhood_id": neighborhood.id, "edge_id": edge_id})
				main.enact_street_policy("bike_lane", {"corridor": local_refs})
				await _settle(60)
				var last: Dictionary = region.street_policies[-1]
				print("local bike lane: %s %s" % [str(local_refs), preload("res://scripts/simulation/street_policies.gd").coverage_text(region, int(last.id))])
				break
		if shots.size() >= 2:
			break
	# Policy edits wait for background workers, and the streets are then
	# captured again a little each frame: wait until they are published.
	var renderer = main.map_view.chunk_renderer
	for attempt in range(6000):
		if main.deferred_region_edits.is_empty() and not main._region_snapshot_busy() and renderer.requested_signature == renderer.signature() and not renderer._snapshot_running() and int(renderer.source.get("epoch", -1)) == renderer.epoch:
			break
		await process_frame
	await _settle(60)
	main.set_3d_view(true)
	await _settle(200)
	var view = main.city_view
	for shot in shots:
		view.show_city(city_id, shot[1], 0.07)
		view.yaw = 0.0
		view.set_top_down(true)
		await _settle(5)
		view.look_at_km(shot[1], 0.07)
		await _shot(shot[0])
		# One corner up close.
		view.look_at_km(shot[1] + Vector2(0.0095, -0.0095), 0.012)
		view.distance = 14.0
		view._update_camera()
		await _shot(shot[0] + "_corner")
		# The approach along the street to its right, closer.
		view.look_at_km(shot[1] + Vector2(0.016, -0.004), 0.03)
		view.distance = 35.0
		view._update_camera()
		await _shot(shot[0] + "_approach")
	# Along the main road's streets away from the junction.
	if best != null:
		for offset in [Vector2(0.06, 0.0), Vector2(0.0, 0.06), Vector2(-0.06, 0.0), Vector2(0.0, -0.06)]:
			view.look_at_km(best + offset, 0.08)
			await _shot("along_%d_%d" % [roundi(offset.x * 100), roundi(offset.y * 100)])
		# The approach to the junction, close: lane arrows and lane symbols.
		for offset in [Vector2(0.03, 0.0), Vector2(0.0, 0.03), Vector2(-0.03, 0.0), Vector2(0.0, -0.03)]:
			view.look_at_km(best + offset, 0.04)
			view.distance = 45.0
			view._update_camera()
			await _shot("near_%d_%d" % [roundi(offset.x * 100), roundi(offset.y * 100)])
	# The same on the map.
	main.set_3d_view(false)
	for shot in shots:
		main.map_view.focus_bounds(Rect2(shot[1] - Vector2(0.025, 0.018), Vector2(0.05, 0.036)), false)
		await _shot(shot[0] + "_map")
	quit(0)


func _settle(frames: int) -> void:
	for frame in range(frames):
		await process_frame


func _shot(name: String) -> void:
	await _settle(150)
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://junction_%s.png" % name)
	print("saved junction_%s" % name)
