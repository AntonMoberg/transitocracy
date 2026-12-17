extends SceneTree
## Close-up shots of bus and tram stops where they meet the street
## (StopSites): bulbs across the parking lane on one-lane streets, and a
## tram's island platform on a street widened to two lanes each way (when
## the town's tram street has a second link to widen).
## A bus line along the tram's stops shares their platforms.
## Then the lines further out, a line being drawn and one being reshaped.
## Run with a graphical renderer; saves user://stop_site_*.png.

const UiFixture = preload("res://tests/ui_fixture.gd")
const LineSmoke = preload("res://tests/transit_line_smoke.gd")
const StopSites = preload("res://scripts/simulation/stop_sites.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const TransitTool = preload("res://scripts/game/transit_tool.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1600, 1000)
	var main = await UiFixture.attach_small(self)
	main.playing = false
	var region = main.region
	var city_id: int = region.start_city_id
	var tram_points: Array = LineSmoke.stop_points_across(region, city_id, 5, TransitNetwork.TRAM)
	# Widen the main road under the last tram stop to two lanes each way
	# (unless the first stops share it): there it becomes an island.
	var under: Array = tram_points.map(func(point: Vector2): return _link_at(region, point))
	var island: int = -1
	for index in range(under.size() - 1, 0, -1):
		if under[index] != null and not under.slice(0, 2).has(under[index]):
			under[index].lanes_per_direction = 2
			island = index
			break
	# A collector widened to two lanes each way keeps no parking lane: its
	# trams run in the kerb lane and stop at the kerb.
	var kerb_lane = null
	for link in region.road_links:
		if link.road_class == "Collector" and not under.has(link) and link.points.size() >= 2 and link.points[0].distance_to(link.points[-1]) > 0.3 and link.points[0].distance_to(region.cities[city_id].center_km) < 1.2:
			kerb_lane = link
			link.lanes_per_direction = 2
			break
	region.road_geometry_revision += 1
	main._navigate_to(region.city_jurisdiction_ids[city_id])
	await _settle(40)
	var trams: Array = _add(region, TransitNetwork.TRAM, tram_points, city_id)
	var buses: Array = _add(region, TransitNetwork.BUS, LineSmoke.stop_points_across(region, city_id, 6), city_id)
	# Clicked a few metres off each tram stop, they go onto its platform.
	var sharing: Array = _add(region, TransitNetwork.BUS, tram_points.map(func(point: Vector2) -> Vector2: return point + Vector2(0.008, 0.003)), city_id)
	print("bus stops on tram platforms: %d of %d" % [sharing.filter(func(id: int) -> bool: return trams.any(func(tram: int) -> bool: return TransitNetwork.find_stop(region, tram).point.distance_to(TransitNetwork.find_stop(region, id).point) < 0.0005)).size(), sharing.size()])
	# A tram along a local street: its stop is a bulb taking the parking.
	var local_trams: Array = []
	var all_graph: Dictionary = TransitNetwork.Streets.graph(region, city_id)
	for edge in all_graph.edges:
		if edge["class"] == "Local" and float(edge.length) > 0.15 and edge.path[0].distance_to(region.cities[city_id].center_km) < 1.0:
			local_trams = _add(region, TransitNetwork.TRAM, [edge.path[0].lerp(edge.path[-1], 0.3), edge.path[0].lerp(edge.path[-1], 0.75)], city_id)
			if local_trams.size() == 2:
				break
	# A bus stop in front of a drive (placed with Shift): a street stop.
	var street_stops: Array = []
	for entrance in StopSites.entrances(region, city_id):
		var in_front: Dictionary = TransitNetwork.snap_stop(region, Vector2(entrance[0]) + Vector2(entrance[1]) * 0.004, city_id, TransitNetwork.BUS)
		if not in_front.is_empty() and TransitTool.platform_fit(region, TransitNetwork.BUS, in_front).is_empty() and StopSites.street_stop(region, TransitNetwork.BUS, in_front) and in_front.point.distance_to(region.cities[city_id].center_km) < 1.2:
			street_stops.append(int(TransitNetwork.add_stop(region, TransitNetwork.BUS, in_front).id))
			break
	var kerb_trams: Array = []
	if kerb_lane != null:
		kerb_trams = _add(region, TransitNetwork.TRAM, [kerb_lane.points[0].lerp(kerb_lane.points[-1], 0.3), kerb_lane.points[0].lerp(kerb_lane.points[-1], 0.75)], city_id)
		print("kerb-lane trams on collector %d: %s" % [kerb_lane.id, kerb_trams])
	main.set_3d_view(true)
	var view = main.city_view
	var shots: Array = [["bus_bulb", buses[1]], ["tram_bulb", trams[0]]]
	if not kerb_trams.is_empty():
		shots.append(["tram_kerb", kerb_trams[0]])
	if not street_stops.is_empty():
		shots.append(["street_stop", street_stops[0]])
	if not local_trams.is_empty():
		shots.append(["tram_local", local_trams[0]])
	if island >= 0 and island < trams.size():
		shots.append(["tram_island", trams[island]])
	for shot in shots:
		var stop: Dictionary = TransitNetwork.find_stop(region, int(shot[1]))
		if stop.is_empty():
			continue
		view.show_city(city_id, stop.point, 0.09)
		view.yaw = float(stop.heading) + PI * 0.5
		for frame in range(120):
			await process_frame
		await RenderingServer.frame_post_draw
		root.get_texture().get_image().save_png("user://stop_site_%s.png" % shot[0])
		print("saved stop_site_%s (%s, %s)" % [shot[0], stop.mode, stop.road_class])
	# The road tools work tilted, drawn through the camera; and from above
	# it is the same camera looking straight down.
	var roads_at: Dictionary = TransitNetwork.find_stop(region, int(buses[1]))
	view.show_city(city_id, roads_at.point, 0.6)
	main.hud.select_section("Roads")
	main._on_road_tool_selected(0)
	await _shot("roads_tilted")
	main.set_3d_view(false)
	await _shot("roads_flat")
	main.set_3d_view(true)
	main.hud.select_section("")
	# Further out: the lines with a bar across them at each stop.
	var bus_stop: Dictionary = TransitNetwork.find_stop(region, int(buses[2]))
	view.show_city(city_id, bus_stop.point, 2.4)
	view.yaw = 0.0
	await _shot("lines")
	main.hud.select_section("Transit")
	await _settle(10)
	var tool = main.transit_tool
	# Placing a stop, tilted: the marker sits at the kerb of the side under
	# the pointer, with an arrow the way its buses will go.
	tool.start_stops()
	var street: Dictionary = TransitNetwork.find_stop(region, int(buses[3]))
	var heading := Vector2.from_angle(float(street.heading))
	var ahead: Vector2 = street.point + heading * 0.06
	view.show_city(city_id, ahead, 0.25)
	view.yaw = float(street.heading) + PI * 0.5
	view.rotate_by(0.0)
	await _settle(2)
	for side in [1.0, -1.0]:
		_move(main.map_view, ahead + heading.orthogonal() * -side * 0.004)
		await _shot("hover_side_%s" % ("right" if side > 0.0 else "left"))
	tool.cancel()
	# Removing stops: the chosen mode's stops to click, the one under the
	# pointer ringed.
	tool.start_removing()
	await _settle(2)
	_move(main.map_view, TransitNetwork.stop_marker(street, tool._px_km()))
	await _shot("remove_stops")
	tool.cancel()
	# Drawing a new line: the others step back, and the way to the pointer shows.
	tool.start()
	var first: Dictionary = TransitNetwork.find_stop(region, int(buses[1]))
	view.show_city(city_id, first.point, 0.4)
	await _settle(2)
	_click(main.map_view, TransitNetwork.stop_marker(first, tool._px_km()))
	# The pointer a block or two across from the next stop of the bus line.
	var next_stop: Dictionary = TransitNetwork.find_stop(region, int(buses[2]))
	var across: Vector2 = (next_stop.point - first.point).orthogonal().normalized()
	var pointer: Vector2 = next_stop.point + across * 0.18
	_move(main.map_view, pointer)
	view.show_city(city_id, first.point.lerp(pointer, 0.5), first.point.distance_to(pointer) * 1.6)
	await _settle(2)
	_move(main.map_view, pointer)
	print("draft: %d stops, way to the pointer %d points, hover %s" % [tool.stop_ids.size(), main.map_view.transit_ghost_path.size(), main.map_view.transit_hover_point])
	await _shot("line_draft")
	# Reshaping the bus line on the tram's stops: a leg dragged to a street
	# off the line.
	tool.cancel()
	var line_id: int = -1
	for line in region.transit_lines:
		if line.get("stop_ids", []).has(sharing[0]):
			line_id = int(line.id)
	tool.edit_line(line_id)
	var offsets: PackedFloat32Array = tool.planned.stop_offsets_km
	var path: PackedVector2Array = tool.planned.path_points
	var leg_middle: Vector2 = _path_point(path, (offsets[0] + offsets[1]) * 0.5)
	var off_line: Vector2 = leg_middle + (tool.points[1] - tool.points[0]).orthogonal().normalized() * 0.15
	view.show_city(city_id, leg_middle.lerp(off_line, 0.5), maxf(0.5, tool.points[0].distance_to(tool.points[1]) * 1.4))
	print("edit grab: %s" % tool.grab(leg_middle))
	tool.drag(off_line)
	print("editing: %d stops in the strip, way through the pointer %d points" % [tool.strip.stops.size(), main.map_view.transit_ghost_path.size()])
	await _shot("line_edit")
	quit(0)


static func _path_point(path: PackedVector2Array, station: float) -> Vector2:
	var along := 0.0
	for index in range(1, path.size()):
		var step: float = path[index - 1].distance_to(path[index])
		if along + step >= station:
			return path[index - 1].lerp(path[index], (station - along) / maxf(step, 0.000001))
		along += step
	return path[path.size() - 1]


func _shot(name: String) -> void:
	for frame in range(120):
		await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://stop_site_%s.png" % name)
	print("saved stop_site_%s" % name)


func _add(region, mode: String, points: Array, city: int) -> Array:
	var ids: Array = []
	var places: Array = []
	for point in points:
		var snapped: Dictionary = TransitTool.line_up(region, mode, TransitNetwork.snap_stop(region, point, city, mode))
		if snapped.is_empty():
			continue
		var stop: Dictionary = TransitNetwork.add_stop(region, mode, snapped)
		ids.append(int(stop.id))
		places.append(stop.point)
	var plan: Dictionary = TransitNetwork.plan_line(region, mode, places, false, 6.0, [], ids)
	if plan.ok:
		TransitNetwork.add_line(region, plan.line, 0)
	return ids


## The main road nearest a point.
func _link_at(region, point: Vector2):
	var best := INF
	var nearest = null
	for link in region.road_links:
		for index in range(1, link.points.size()):
			var distance: float = point.distance_to(Geometry2D.get_closest_point_to_segment(point, link.points[index - 1], link.points[index]))
			if distance < best:
				best = distance
				nearest = link
	return nearest


func _settle(frames: int = 20) -> void:
	for step in range(frames):
		await process_frame


## The pointer over a world point, through the map (the tool layer).
func _move(map, world: Vector2) -> void:
	var motion := InputEventMouseMotion.new()
	motion.position = map._world_to_screen(world)
	map._gui_input(motion)


func _click(map, world: Vector2) -> void:
	_move(map, world)
	for pressed in [true, false]:
		var button := InputEventMouseButton.new()
		button.button_index = MOUSE_BUTTON_LEFT
		button.pressed = pressed
		button.position = map._world_to_screen(world)
		map._gui_input(button)
