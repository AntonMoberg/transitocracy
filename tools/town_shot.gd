extends SceneTree
## Screenshot of the start town as founded (needs a graphical renderer).
## Arguments: -- seed=N found=K (also found the K towns nearest the start
## town, as joining them does, and shoot each). Saves
## user://town_<seed>[_<city>].png. close=KM also saves a KM-wide close-up
## of each town's first park (or centre, at=X,Y km, or near=X,Y km from the
## town's centre along its grid) as user://town_<seed>_close.png;
## with tilt, also the same view in 3D as user://town_<seed>_<city>_3d.png
## (and with hour=H,..., at those hours as ..._3d_<HH>.png).
## zoning also saves the town with the Zoning panel open and a district
## ghost under the cursor as user://town_<seed>_zoning.png, and the park fill
## over a gap as user://town_<seed>_fill.png.

const Fixture = preload("res://tests/ui_fixture.gd")
const InfillSmoke = preload("res://tests/infill_growth_smoke.gd")
const CityUnlocks = preload("res://scripts/world/city_unlocks.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var seed_value := 1729
	var found := 0
	var close := 0.0
	var at := Vector2.INF
	var tilt := false
	var near := Vector2.INF # km from the town's centre, along its grid
	var zoning := false
	var hours: Array = [] # hour=H[,H...]: the 3D view at these hours too
	var frames := 0 # frames=N: then N shots a few frames apart, the game playing
	var jump := 0 # jump=H: the clock on H hours as those start
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("seed="):
			seed_value = int(argument.substr(5))
		elif argument.begins_with("found="):
			found = int(argument.substr(6))
		elif argument.begins_with("at="):
			var parts: PackedStringArray = argument.substr(3).split(",")
			at = Vector2(float(parts[0]), float(parts[1]))
		elif argument.begins_with("near="):
			var parts: PackedStringArray = argument.substr(5).split(",")
			near = Vector2(float(parts[0]), float(parts[1]))
		elif argument == "tilt":
			tilt = true
		elif argument.begins_with("hour="):
			hours = Array(argument.substr(5).split(",")).map(func(text: String) -> int: return int(text))
		elif argument.begins_with("jump="):
			jump = int(argument.substr(5))
		elif argument.begins_with("frames="):
			frames = int(argument.substr(7))
		elif argument == "zoning":
			zoning = true
		elif argument.begins_with("close="):
			close = float(argument.substr(6))
	root.size = Vector2i(1400, 950)
	var main = await Fixture.attach(self, seed_value)
	main.playing = false
	main._on_map_mode_selected(0)
	var cities: Array = [main.region.start_city_id]
	var region = main.region
	main.dev_mode_enabled = true
	region.dev_mode = true
	for city_id in CityUnlocks.nearest_hidden(region, region.start_city_id, found, true):
		main.selected_jurisdiction_id = region.city_jurisdiction_ids[city_id]
		main._on_join_city_pressed()
		for frame in range(1200):
			await process_frame
			if main.region.cities[city_id].get("neighborhood_ids", []).size() > 0 and not main._region_snapshot_busy() and main.deferred_region_edits.is_empty():
				break
		region = main.region
		print("Joined %s: %d districts" % [region.cities[city_id].name, region.cities[city_id].get("neighborhood_ids", []).size()])
		cities.append(city_id)
	var all_towns: bool = found > 0
	for city_id in cities:
		var town := Rect2()
		for n in main.region.neighborhoods:
			if n.city_id == city_id and n.street_layout != null:
				town = n.street_layout.bounds if not town.has_area() else town.merge(n.street_layout.bounds)
		print("%s bounds %s" % [main.region.cities[city_id].name, town])
		var area: int = main.region.city_jurisdiction_ids[city_id]
		if main.levels.can_enter(area):
			main._navigate_to(area)
			for i in range(5):
				await process_frame
		main.hud.hide_inspector() if main.hud.has_method("hide_inspector") else null
		main.map_view.focus_bounds(town.grow(0.4), false)
		await Fixture.settle_map(self, main.map_view)
		for i in range(10):
			await process_frame
		await RenderingServer.frame_post_draw
		var path := "user://town_%d.png" % seed_value if not all_towns else "user://town_%d_%d.png" % [seed_value, city_id]
		root.get_texture().get_image().save_png(path)
		print("SHOT %s %s" % [main.region.cities[city_id].name, ProjectSettings.globalize_path(path)])
		if zoning:
			var Templates = load("res://scripts/simulation/district_templates.gd")
			main._on_map_mode_selected(2)
			main._choose_district("t:3x2:6x8x2")
			var placement: Dictionary = Templates.first_fit(main.region, city_id, "t:3x2:6x8x2", main.region.cities[city_id].center_km)
			if not placement.is_empty():
				main.map_view.district_hovered.emit(Templates.outline(placement)[0].lerp(Templates.outline(placement)[2], 0.4))
			for i in range(20):
				await process_frame
			await RenderingServer.frame_post_draw
			var zoning_path := "user://town_%d_zoning.png" % seed_value
			root.get_texture().get_image().save_png(zoning_path)
			print("SHOT zoning %s" % ProjectSettings.globalize_path(zoning_path))
			# Click to stage it: its blocks in their types; two picked and
			# set to row houses.
			if not placement.is_empty():
				main.map_view.district_clicked.emit(Templates.outline(placement)[0].lerp(Templates.outline(placement)[2], 0.4))
				if not main.district_staged.is_empty():
					var picks: Array = main.district_staged.auto.keys().slice(0, 3)
					for pick in picks:
						main.map_view.district_block_clicked.emit(main.UrbanFabric.block_center(main.district_staged.layout.blocks[pick]), pick != picks[0])
					main._set_staged_fabric(main.UrbanFabric.ROWS)
					main.map_view.focus_bounds(StateGeography_bounds(Templates.outline(placement)).grow(0.5), false)
					await Fixture.settle_map(self, main.map_view)
					for i in range(20):
						await process_frame
					await RenderingServer.frame_post_draw
					var staged_path := "user://town_%d_staged.png" % seed_value
					root.get_texture().get_image().save_png(staged_path)
					print("SHOT staged %s" % ProjectSettings.globalize_path(staged_path))
					main._unstage_district(false)
			# The park fill over the first gap found near the centre.
			main._choose_district("fill:Park")
			var Fill = load("res://scripts/simulation/gap_fill.gd")
			var gap_point := Vector2.INF
			for y in range(-15, 16):
				for x in range(-15, 16):
					var point: Vector2 = main.region.cities[city_id].center_km + Vector2(x, y) * 0.07
					if gap_point == Vector2.INF and Fill.find(main.region, city_id, point).has("polygon"):
						gap_point = point
			if gap_point != Vector2.INF:
				main.map_view.district_hovered.emit(gap_point)
			for i in range(20):
				await process_frame
			await RenderingServer.frame_post_draw
			var fill_path := "user://town_%d_fill.png" % seed_value
			root.get_texture().get_image().save_png(fill_path)
			print("SHOT fill %s" % ProjectSettings.globalize_path(fill_path))
			main._choose_district("")
			main._on_map_mode_selected(0)
		if close > 0.0:
			if near != Vector2.INF:
				var axis: Vector2 = main.region.cities[city_id].get("street_axis", Vector2.RIGHT).normalized()
				at = main.region.cities[city_id].center_km + axis * near.x + axis.orthogonal() * near.y
			var focus: Vector2 = town.get_center() if at == Vector2.INF else at
			for n in main.region.neighborhoods:
				if n.city_id != city_id or n.street_layout == null or at != Vector2.INF:
					continue
				for block in n.street_layout.blocks:
					if block.get("park_kind", "") == "Municipal":
						focus = block.polygon[0]
						break
			main.map_view.focus_bounds(Rect2(focus - Vector2(close, close) * 0.5, Vector2(close, close)), false)
			# Close-up tiles are prepared on worker threads; give them time.
			for i in range(3):
				await Fixture.settle_map(self, main.map_view)
				for frame in range(60):
					await process_frame
			await RenderingServer.frame_post_draw
			var close_path := "user://town_%d_%d_close.png" % [seed_value, city_id]
			root.get_texture().get_image().save_png(close_path)
			print("SHOT close %s" % ProjectSettings.globalize_path(close_path))
			if tilt:
				main.set_3d_view(true)
				for i in range(3):
					for frame in range(90):
						await process_frame
				await RenderingServer.frame_post_draw
				var tilt_path := "user://town_%d_%d_3d.png" % [seed_value, city_id]
				root.get_texture().get_image().save_png(tilt_path)
				print("SHOT 3d %s" % ProjectSettings.globalize_path(tilt_path))
				for hour in hours:
					var state = main.traffic_state
					state.unix_seconds = state.day_key * 86400 + int(hour) * 3600
					for frame in range(60):
						await process_frame
					await RenderingServer.frame_post_draw
					var hour_path := "user://town_%d_%d_3d_%02d.png" % [seed_value, city_id, int(hour)]
					root.get_texture().get_image().save_png(hour_path)
					print("SHOT 3d %02d:00 %s" % [int(hour), ProjectSettings.globalize_path(hour_path)])
				if frames > 0:
					main.playing = true
					main.traffic_state.unix_seconds += jump * 3600
					if main.city_view.cars_node != null:
						main.city_view.cars_node.pace = 8.0 # the streets fast, to see trips through
					for shot in range(frames):
						for frame in range(6):
							await process_frame
						await RenderingServer.frame_post_draw
						var frame_path := "user://town_%d_%d_seq_%02d.png" % [seed_value, city_id, shot]
						root.get_texture().get_image().save_png(frame_path)
					var traffic = main.city_view.cars_node
					print("SHOT %d frames; %s cars, trips %s, parking %s" % [frames, traffic.count if traffic != null else -1, traffic.trip_ends if traffic != null else {}, traffic.parking != null if traffic != null else false])
					main.playing = false
				main.set_3d_view(false)
	quit(0)


static func StateGeography_bounds(points: PackedVector2Array) -> Rect2:
	var box := Rect2(points[0], Vector2.ZERO)
	for point in points:
		box = box.expand(point)
	return box
