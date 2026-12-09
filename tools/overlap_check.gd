extends SceneTree
## Reports overlapping blocks (within and across districts) and overlapping
## building lots in a start town, after N days. -- seed=N days=D

const Setup = preload("res://scripts/simulation/region_setup.gd")
const DayCalculator = preload("res://scripts/simulation/multiscale_day_calculator.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var seed_value := 7
	var days := 0
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("seed="):
			seed_value = int(argument.substr(5))
		elif argument.begins_with("days="):
			days = int(argument.substr(5))
	var built: Dictionary = Setup.build(seed_value, 0.1)
	var region = built.region
	var flow = built.flow
	var state = built.traffic_state
	for day in range(days):
		var result: Dictionary = DayCalculator.advance_day(region, region.current_day_key + 1, flow, state)
		region = result.region
		flow = result.flow
		state = result.traffic_state
	report(region)
	quit(0)


static func _local(polygon: PackedVector2Array, anchor: Vector2) -> PackedVector2Array:
	var out := PackedVector2Array()
	for p in polygon:
		out.append(p - anchor)
	return out


static func _area(parts: Array) -> float:
	var total := 0.0
	for part in parts:
		var twice := 0.0
		for i in range(part.size()):
			twice += part[i].cross(part[(i + 1) % part.size()])
		total += absf(twice) * 0.5
	return total


static func report(region) -> void:
	var city: int = region.start_city_id
	var blocks: Array = [] # [district id, block index, polygon, box]
	for n in region.neighborhoods:
		if n.city_id != city or n.street_layout == null:
			continue
		for index in range(n.street_layout.blocks.size()):
			var block: Dictionary = n.street_layout.blocks[index]
			if block.get("demolished", false):
				continue
			var polygon: PackedVector2Array = block.polygon
			var box := Rect2(polygon[0], Vector2.ZERO)
			for p in polygon:
				box = box.expand(p)
			blocks.append([n.id, index, polygon, box])
	var found := 0
	for i in range(blocks.size()):
		for j in range(i + 1, blocks.size()):
			if not blocks[i][3].grow(-0.002).intersects(blocks[j][3]):
				continue
			var anchor: Vector2 = blocks[i][2][0]
			var overlap: float = _area(Geometry2D.intersect_polygons(_local(blocks[i][2], anchor), _local(blocks[j][2], anchor))) * 1000000.0
			if overlap > 50.0:
				found += 1
				if found <= 12:
					print("block overlap %.0f m2: district %d block %d (%s) / district %d block %d (%s) at %s" % [overlap, blocks[i][0], blocks[i][1], region.neighborhoods[blocks[i][0]].street_layout.blocks[blocks[i][1]].get("canonical_id", "?"), blocks[j][0], blocks[j][1], region.neighborhoods[blocks[j][0]].street_layout.blocks[blocks[j][1]].get("canonical_id", "?"), blocks[i][3].get_center()])
	# Lots of buildings that overlap.
	var lots: Array = []
	for n in region.neighborhoods:
		if n.city_id != city:
			continue
		for record in n.buildings:
			var lot: PackedVector2Array = record.get("parcel", PackedVector2Array())
			if lot.size() < 3 or record.state == "Demolished":
				continue
			var box := Rect2(lot[0], Vector2.ZERO)
			for p in lot:
				box = box.expand(p)
			lots.append([n.id, record, lot, box])
	var cells := {}
	for index in range(lots.size()):
		var c := Vector2i(floori(lots[index][3].get_center().x / 0.05), floori(lots[index][3].get_center().y / 0.05))
		if not cells.has(c):
			cells[c] = []
		cells[c].append(index)
	var lot_overlaps := 0
	var same_block := 0
	for index in range(lots.size()):
		var c := Vector2i(floori(lots[index][3].get_center().x / 0.05), floori(lots[index][3].get_center().y / 0.05))
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				for other in cells.get(c + Vector2i(dx, dy), []):
					if other <= index or not lots[index][3].grow(-0.001).intersects(lots[other][3]):
						continue
					var anchor: Vector2 = lots[index][2][0]
					var overlap: float = _area(Geometry2D.intersect_polygons(_local(lots[index][2], anchor), _local(lots[other][2], anchor))) * 1000000.0
					if overlap > 20.0:
						lot_overlaps += 1
						var a = lots[index][1]
						var b = lots[other][1]
						if lots[index][0] == lots[other][0] and a.get("block_id", -1) == b.get("block_id", -2):
							same_block += 1
						if lot_overlaps <= 12:
							print("lot overlap %.0f m2: d%d %s %s %s / d%d %s %s %s at %s" % [overlap, lots[index][0], a.id, a.zone, a.state, lots[other][0], b.id, b.zone, b.state, lots[index][3].get_center()])
	# Streets of two districts that run side by side (a doubled street).
	var segments: Array = [] # [district, a, b, class]
	for n in region.neighborhoods:
		if n.city_id != city or n.street_layout == null:
			continue
		var layout = n.street_layout
		for edge_id in range(layout.edges.size()):
			if layout.closed_edges.has(edge_id):
				continue
			var edge: Vector2 = layout.edges[edge_id]
			segments.append([n.id, layout.nodes[int(edge.x)], layout.nodes[int(edge.y)], layout.classes[edge_id]])
	var doubled := 0
	var doubled_km := 0.0
	for i in range(segments.size()):
		for j in range(i + 1, segments.size()):
			if segments[i][0] == segments[j][0]:
				continue
			var a1: Vector2 = segments[i][1]
			var b1: Vector2 = segments[i][2]
			var a2: Vector2 = segments[j][1]
			var b2: Vector2 = segments[j][2]
			if minf(a1.x, b1.x) > maxf(a2.x, b2.x) + 0.015 or minf(a2.x, b2.x) > maxf(a1.x, b1.x) + 0.015 or minf(a1.y, b1.y) > maxf(a2.y, b2.y) + 0.015 or minf(a2.y, b2.y) > maxf(a1.y, b1.y) + 0.015:
				continue
			var d1: Vector2 = (b1 - a1).normalized()
			if absf(d1.cross((b2 - a2).normalized())) > 0.05:
				continue
			# Overlap along the first and distance across.
			var across: float = absf(d1.cross(a2 - a1))
			if across > 0.015:
				continue
			var t0: float = clampf((a2 - a1).dot(d1), 0.0, a1.distance_to(b1))
			var t1: float = clampf((b2 - a1).dot(d1), 0.0, a1.distance_to(b1))
			var shared: float = absf(t1 - t0)
			if shared > 0.02:
				doubled += 1
				doubled_km += shared
				if doubled <= 8:
					print("doubled street %.0f m long, %.1f m apart: d%d %s / d%d %s at %s" % [shared * 1000.0, across * 1000.0, segments[i][0], segments[i][3], segments[j][0], segments[j][3], a1])
	print("DOUBLED: %d street pairs, %.2f km" % [doubled, doubled_km])
	print("SUMMARY: %d overlapping block pairs, %d overlapping lot pairs (%d in one block), %d lots" % [found, lot_overlaps, same_block, lots.size()])
