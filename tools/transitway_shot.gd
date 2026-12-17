extends SceneTree
## Close-ups of a tramway and a busway built across the town's blocks
## (Transitways), with a line and its stops on each: where it crosses a
## street, and a stop's platforms. Run with a graphical renderer; saves
## user://transitway_*.png.

const UiFixture = preload("res://tests/ui_fixture.gd")
const WaysSmoke = preload("res://tests/transitways_smoke.gd")
const Transitways = preload("res://scripts/simulation/transitways.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const TransitStreets = preload("res://scripts/simulation/transit_streets.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1600, 1000)
	var main = await UiFixture.attach_small(self)
	main.playing = false
	var city_id: int = main.region.start_city_id
	main._navigate_to(main.region.city_jurisdiction_ids[city_id])
	await _frames(40)
	var view = main.city_view
	for mode in [TransitNetwork.TRAM, TransitNetwork.BUS]:
		var ends: Array = WaysSmoke.shortcut(main.region, city_id)
		if ends.is_empty():
			print("no short cut for a %s" % mode)
			continue
		main.region.jurisdictions[main.region.city_jurisdiction_ids[city_id]].treasury = 1.0e9
		if mode == TransitNetwork.TRAM:
			# Drawing it with the tool: started on a street, run on to the
			# other, the panel saying what it takes.
			main.hud.select_section("Transit")
			await _frames(10)
			var tool = main.transit_tool
			tool._choose_mode(mode)
			tool.start_way()
			tool.add_point(ends[0])
			tool.add_point(ends[1])
			view.show_city(city_id, (Vector2(ends[0]) + Vector2(ends[1])) * 0.5, Vector2(ends[0]).distance_to(ends[1]) * 1.6)
			await _shot("drawing")
			tool.cancel()
			main.hud.select_section("")
		var count: int = main.region.transitways.size()
		main.edit_region({"kind": "transitway", "mode": mode, "points": Transitways.path_for(mode, ends), "city_id": city_id, "day_key": main._current_day_key()})
		var deadline: int = Time.get_ticks_msec() + 120000
		while main.region.transitways.size() == count and Time.get_ticks_msec() < deadline:
			await process_frame
		if main.region.transitways.size() == count:
			print("the %s was not built" % mode)
			continue
		var region = main.region
		var way: Dictionary = region.transitways[-1]
		# Stops on both sides in the middle of its longest piece, and at the
		# middle of another; a line between them, back and forth.
		var pieces: Array = TransitStreets.graph(region, city_id, mode).edges.filter(func(edge: Dictionary) -> bool: return String(edge["class"]) == Roads.TRANSITWAY and int(edge.get("way", -1)) == int(way.id))
		pieces.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a.length) > float(b.length))
		var ids: Array = []
		var places: Array = []
		for piece in pieces.slice(0, 2):
			var middle: Vector2 = TransitStreets._point_at(piece.path, float(piece.length) * 0.5)
			var snapped: Dictionary = TransitNetwork.snap_stop(region, middle, city_id, mode)
			if snapped.is_empty():
				continue
			var stop: Dictionary = TransitNetwork.add_stop(region, mode, snapped)
			ids.append(int(stop.id))
			places.append(stop.point)
		places.sort_custom(func(a: Vector2, b: Vector2) -> bool: return WaysSmoke._station(way.points, a) < WaysSmoke._station(way.points, b))
		if places.size() == 2:
			var plan: Dictionary = TransitNetwork.plan_line(region, mode, places, false, 6.0, [], ids)
			if plan.ok:
				TransitNetwork.add_line(region, plan.line, 0)
			else:
				print("no line: %s" % plan.reason)
		main._on_transit_changed()
		var word: String = "tramway" if mode == TransitNetwork.TRAM else "busway"
		var heading: float = (Vector2(way.points[-1]) - Vector2(way.points[0])).angle()
		# Its stop.
		if not places.is_empty():
			view.show_city(city_id, places[0], 0.1)
			view.yaw = heading + PI * 0.5
			view.rotate_by(0.0)
			await _shot("%s_stop" % word)
		# A crossing.
		var cuts: PackedFloat32Array = Transitways.crossings(way.points, Transitways.street_paths(region, city_id))
		if not cuts.is_empty():
			view.show_city(city_id, Transitways._point_at(way.points, cuts[0]), 0.12)
			view.yaw = heading + PI * 0.3
			view.rotate_by(0.0)
			await _shot("%s_crossing" % word)
		# The whole of it from above.
		view.show_city(city_id, Transitways._point_at(way.points, Transitways.length_km(way.points) * 0.5), Transitways.length_km(way.points) * 1.3)
		main.set_3d_view(false)
		await _shot("%s_above" % word)
		main.set_3d_view(true)
	quit()


func _frames(count: int) -> void:
	for frame in range(count):
		await process_frame


func _shot(name: String) -> void:
	await _frames(150)
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://transitway_%s.png" % name)
	print("saved transitway_%s" % name)
