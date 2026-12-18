extends RefCounted
## Continuous road drawing: click a road or junction to start, then click each
## next point. Every click queues one segment for construction at once and the
## road carries on from that point until Esc or a right click ends it. The
## ghost under the cursor is plain geometry so it follows the mouse; costs,
## land and joins are settled by the background builder when the segment is
## queued (RoadRebuild "road_segments").

const Roads = preload("res://scripts/simulation/road_link_data.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const Builder = preload("res://scripts/simulation/road_route_builder.gd")
const Topology = preload("res://scripts/simulation/road_topology.gd")
const Areas = preload("res://scripts/simulation/development_areas.gd")
const CityPlan = preload("res://scripts/simulation/city_street_plan.gd")
const Streets = preload("res://scripts/simulation/transit_streets.gd")

const STRAIGHT := Builder.STRAIGHT
const CURVED := Builder.CURVED
const ANGLE_STEP := PI / 12.0 # 15° guides, as in city builders
const ANGLE_MAGNET := 0.07 # within ~4° of a guide the cursor locks onto it
const MIN_LENGTH_KM := 0.1
const SAME_POINT_KM := 0.002
const GUIDE_REACH_KM := 1.2 # road ends this close offer extension guides
const GUIDE_DRAW_KM := 0.35 # how far a guide is drawn past the cursor
## Inside a town, arterials and collectors keep to its grid so placed
## districts fit along them: 45° steps from the grid axis, lengths in whole
## district cells, straight only.
const TOWN_STEP := PI / 4.0
const TOWN_CELL_KM := 0.04
const TOWN_ANGLE_SLACK := 0.035 # ~2°: a road joined at its end may be this far off

var road_class: String = Roads.ARTERIAL
## Car lanes each way of the roads drawn; 0 for the class's usual
## (RoadLinkData.default_lanes).
var lanes: int = 0
var mode: String = STRAIGHT
var snapping := true
var active := false # a start point is placed
var start := Vector2.INF
var start_node := -1 # existing road node the chain starts from, if any
var start_direction := Vector2.ZERO # heading the last placed segment ended with
var guide := Vector2.INF # curve control point, curved mode only
var pending: Array = [] # placed segments not yet handed to the builder
var sent: Array = [] # segments the builder is working on
var ghost: Dictionary = {}
## Land the drawn arterials or collectors would enclose for the town to fill
## in: [{polygon, area_km2, lines (rough street pattern)}].
var enclosed: Array = []

var _enclosed_key := 0
var _wanted_key := 0
var _wanted_at := 0
const ENCLOSED_SETTLE_MS := 120

var _boxes_revision := -1
var _boxes: Array = [] # [link index, Rect2] for links the tool may join


func reset() -> void:
	active = false
	start = Vector2.INF
	start_node = -1
	start_direction = Vector2.ZERO
	guide = Vector2.INF
	ghost = {}
	enclosed = []
	_enclosed_key = 0
	_wanted_key = 0


## Esc: drop the curve guide first, then stop drawing.
func back() -> void:
	if guide != Vector2.INF:
		guide = Vector2.INF
	else:
		reset()


func take_pending() -> Array:
	var segments: Array = pending
	pending = []
	sent.append_array(segments)
	return segments


func finish_sent() -> void:
	sent.clear()


## Ends of placed segments still waiting for construction, so the next road
## can join them before they exist in the network.
func waiting_ends() -> PackedVector2Array:
	var ends := PackedVector2Array()
	for segment in pending + sent:
		ends.append(segment.start)
		ends.append(segment.end)
	return ends


## The point the cursor joins: an existing junction, a placed end, a point on
## a road, or free land (with 15° guides relative to the previous segment).
func snap(region, world: Vector2, tolerance_km: float) -> Dictionary:
	var best: Dictionary = {"position": world, "kind": "free", "node": -1, "link_id": -1}
	var best_distance: float = tolerance_km * 1.25 # junctions pull a bit harder than road sides
	for node in region.road_nodes:
		if node.is_urban_street or node.position_km.distance_to(world) >= best_distance:
			continue
		best_distance = node.position_km.distance_to(world)
		best = {"position": node.position_km, "kind": "node", "node": node.id, "link_id": -1}
	for point in waiting_ends():
		if point.distance_to(world) < best_distance:
			best_distance = point.distance_to(world)
			best = {"position": point, "kind": "node", "node": -1, "link_id": -1}
	if best.kind != "free":
		return best
	_refresh_boxes(region)
	best_distance = tolerance_km
	for entry in _boxes:
		if not entry[1].grow(tolerance_km).has_point(world):
			continue
		var link = region.road_links[entry[0]]
		var near: Dictionary = Topology.project(link.points, world)
		if near.distance < best_distance:
			best_distance = near.distance
			best = {"position": near.point, "kind": "road", "node": -1, "link_id": link.id}
	if best.kind != "free" or not active or not snapping:
		return best
	return _snap_to_guides(world, _guide_lines(region, world, tolerance_km), tolerance_km, best)


## Guidelines, as in city builders: each is {origin, dir, kind, forward,
## magnet}. kind is "angle" (15° steps from the previous segment), "extend"
## (an existing road carried on straight past its end), "square" (square to a
## road at its end) or "grid" (the town's street grid, so new frames line up
## with the blocks infill will lay out).
func _guide_lines(region, world: Vector2, tolerance_km: float) -> Array:
	var lines: Array = []
	var origin: Vector2 = _origin()
	var delta: Vector2 = world - origin
	if delta.length() > 0.001:
		var axis: Vector2 = start_direction if start_direction != Vector2.ZERO else Vector2.RIGHT
		for step in range(int(TAU / ANGLE_STEP)):
			var direction: Vector2 = axis.rotated(step * ANGLE_STEP)
			if direction.dot(delta) > 0.0:
				lines.append({"origin": origin, "dir": direction, "kind": "angle", "forward": true,
					"magnet": minf(tolerance_km, delta.length() * ANGLE_MAGNET), "angle_deg": roundi(rad_to_deg(wrapf(step * ANGLE_STEP, -PI, PI)))})
	_refresh_boxes(region)
	var ends: Array = []
	for entry in _boxes:
		if not entry[1].grow(GUIDE_REACH_KM).has_point(world):
			continue
		var points: PackedVector2Array = region.road_links[entry[0]].points
		for at_end in [false, true]:
			var tip: Vector2 = points[-1] if at_end else points[0]
			var before: Vector2 = points[-2] if at_end else points[1]
			if tip.distance_to(world) < GUIDE_REACH_KM and tip.distance_to(before) > 0.001:
				ends.append([tip.distance_to(world), tip, (tip - before).normalized()])
	ends.sort_custom(func(a, b): return a[0] < b[0])
	for end in ends.slice(0, 12):
		if end[1].distance_to(origin) < 0.005:
			continue # the road being drawn starts here: the angle guides cover it
		lines.append({"origin": end[1], "dir": end[2], "kind": "extend", "forward": true, "magnet": tolerance_km * 0.8})
		lines.append({"origin": end[1], "dir": end[2].orthogonal(), "kind": "square", "forward": false, "magnet": tolerance_km * 0.6})
	var city_id: int = Streets.city_at(region, world)
	if city_id >= 0 and not region.cities[city_id].get("street_plan", {}).is_empty():
		var plan: Dictionary = region.cities[city_id].street_plan
		var cell: Vector2i = CityPlan.address(world, plan)
		var corner: Vector2 = CityPlan.base_junction(plan, cell)
		var along: Vector2 = Vector2(plan.axis).normalized()
		lines.append({"origin": corner, "dir": along, "kind": "grid", "forward": false, "magnet": tolerance_km * 0.6})
		lines.append({"origin": corner, "dir": along.orthogonal(), "kind": "grid", "forward": false, "magnet": tolerance_km * 0.6})
	return lines


## The cursor locks onto the crossing of two guides when it is near both, or
## else onto the nearest guide. The guides used are returned for drawing.
func _snap_to_guides(world: Vector2, lines: Array, tolerance_km: float, best: Dictionary) -> Dictionary:
	var near: Array = []
	for line in lines:
		var along: float = (world - line.origin).dot(line.dir)
		if line.forward and along < 0.02:
			continue
		var distance: float = (line.origin + line.dir * along).distance_to(world)
		if distance < line.magnet:
			near.append([distance, line])
	if near.is_empty():
		return best
	near.sort_custom(func(a, b): return a[0] < b[0])
	var crossing := Vector2.INF
	var pair: Array = []
	for i in range(mini(near.size(), 6)):
		for j in range(i + 1, mini(near.size(), 6)):
			var a: Dictionary = near[i][1]
			var b: Dictionary = near[j][1]
			if absf(a.dir.cross(b.dir)) < 0.2:
				continue
			var hit = Geometry2D.line_intersects_line(a.origin, a.dir, b.origin, b.dir)
			if hit != null and hit.distance_to(world) < tolerance_km and (crossing == Vector2.INF or hit.distance_to(world) < crossing.distance_to(world)):
				crossing = hit
				pair = [a, b]
	var used: Array = pair if crossing != Vector2.INF else [near[0][1]]
	var position: Vector2 = crossing if crossing != Vector2.INF else used[0].origin + used[0].dir * (world - used[0].origin).dot(used[0].dir)
	best.position = position
	best.kind = "guide"
	best["guides"] = []
	for line in used:
		var from: Vector2 = line.origin if line.forward else position - line.dir * GUIDE_DRAW_KM
		best.guides.append({"from": from, "to": position + line.dir * GUIDE_DRAW_KM * (1.0 if (position - line.origin).dot(line.dir) >= 0.0 or not line.forward else -1.0), "kind": line.kind})
		if line.kind == "angle":
			best["angle_deg"] = line.angle_deg
	return best


## Recompute the ghost for the cursor. Cheap enough to run on every mouse move.
func hover(region, world: Vector2, tolerance_km: float) -> Dictionary:
	var target: Dictionary = snap(region, world, tolerance_km)
	var town_rule: String = _keep_to_town_grid(region, target)
	ghost = {"cursor": target.position, "snap": target.kind, "ok": false, "points": PackedVector2Array(), "label": "", "reason": ""}
	if target.has("angle_deg"):
		ghost["angle_deg"] = target.angle_deg
	if target.has("guides"):
		ghost["guides"] = target.guides
	if not active:
		ghost.ok = target.kind in ["node", "road"]
		ghost.reason = "" if ghost.ok else "Start on a road or junction."
		ghost.label = "Click to start" if ghost.ok else ghost.reason
		return ghost
	if not town_rule.is_empty():
		ghost.points = PackedVector2Array([start, target.position])
		ghost.reason = town_rule
		ghost.label = town_rule
		return ghost
	if mode == CURVED and guide == Vector2.INF:
		ghost.points = PackedVector2Array([start, target.position])
		ghost.ok = start.distance_to(target.position) >= 0.02
		ghost.guide_only = true
		ghost.label = "Click to bend the curve here"
		return ghost
	var end_node: int = target.node
	var anchors := PackedVector2Array([guide]) if mode == CURVED else PackedVector2Array()
	var start_tangent: Vector2 = Topology.continuation(region, start_node) if start_node >= 0 else Vector2.ZERO
	var end_tangent: Vector2 = -Topology.continuation(region, end_node) if end_node >= 0 else Vector2.ZERO
	if road_class == Roads.HIGHWAY:
		start_tangent = Vector2.ZERO
		end_tangent = Vector2.ZERO
	var points: PackedVector2Array = Builder.build_player(region, start, target.position, road_class, anchors, mode, start_tangent, end_tangent)
	if points.size() < 2:
		points = PackedVector2Array([start, target.position]) if mode == STRAIGHT else _rough_curve(start, guide, target.position)
		ghost.points = points
		ghost.reason = "Too short." if start.distance_to(target.position) < MIN_LENGTH_KM else "Keep the road on land."
		ghost.label = ghost.reason
		_want_enclosed(region)
		return ghost
	ghost.points = points
	var length: float = _length(points)
	ghost["length_km"] = length
	ghost["estimate"] = roundi(length * drawn_lanes() * Roads.construction_cost(road_class))
	ghost["end_node"] = end_node
	if length < MIN_LENGTH_KM:
		ghost.reason = "Too short."
	elif road_class == Roads.HIGHWAY and target.kind == "free":
		ghost.reason = "Finish the highway on a road or interchange."
	elif start.distance_to(target.position) < SAME_POINT_KM:
		ghost.reason = "Too short."
	ghost.ok = ghost.reason.is_empty()
	_want_enclosed(region)
	var angle: String = "  ·  %d°" % absi(int(ghost.angle_deg)) if ghost.has("angle_deg") and start_direction != Vector2.ZERO else ""
	ghost.label = ghost.reason if not ghost.ok else "%d m%s  ·  ≈$%s" % [roundi(length * 1000.0), angle, _short_money(ghost.estimate)]
	return ghost


## Recompute the land the drawn roads (placed segments and the ghost) would
## enclose, now. The analysis takes a tenth of a second, so while drawing the
## map asks for it through tick() once the cursor has settled.
func refresh_enclosed(region) -> void:
	_wanted_key = 0
	# Only while towns fill enclosed land by themselves (GrowthDirector).
	if not preload("res://scripts/simulation/growth_director.gd").AUTO_DISTRICTS:
		return
	var key: int = _drawing_key(region)
	if key == _enclosed_key:
		return
	_enclosed_key = key
	enclosed = []
	var roads: Array = _drawn_roads()
	if key == 0 or roads.is_empty():
		return
	var city_id: int = Streets.city_at(region, start)
	if city_id < 0:
		return
	var plan: Dictionary = CityPlan.guide(region, city_id, start)
	for area in Areas.preview_enclosed(region, city_id, roads):
		enclosed.append({"polygon": area.polygon, "area_km2": area.area_km2, "lines": CityPlan.grid_lines(plan, area.polygon)})


## Called every frame while drawing: refreshes the enclosed land once the
## drawing has stayed put for ENCLOSED_SETTLE_MS. True when it changed.
func tick(region) -> bool:
	if _wanted_key == 0 or Time.get_ticks_msec() - _wanted_at < ENCLOSED_SETTLE_MS:
		return false
	var before: Array = enclosed
	refresh_enclosed(region)
	return before != enclosed


func _want_enclosed(region) -> void:
	if not preload("res://scripts/simulation/growth_director.gd").AUTO_DISTRICTS:
		return
	var key: int = _drawing_key(region)
	if key == _enclosed_key:
		_wanted_key = 0
	elif key != _wanted_key:
		_wanted_key = key
		_wanted_at = Time.get_ticks_msec()


func _drawn_roads() -> Array:
	var roads: Array = []
	for segment in sent + pending:
		roads.append(segment.points)
	if ghost.get("ok", false) and ghost.get("points", PackedVector2Array()).size() >= 2 and not ghost.get("guide_only", false):
		roads.append(ghost.points)
	return roads


## Identifies the drawing to about a raster cell; 0 when nothing is shown
## (not drawing, or a class that does not frame districts).
func _drawing_key(region) -> int:
	if road_class != Roads.ARTERIAL and road_class != Roads.COLLECTOR or not active:
		return 0
	var cells: Array = []
	for points in _drawn_roads():
		for point in points:
			cells.append(Vector2i((point / Areas.CELL_KM).round()))
	return hash([cells, road_class, region.road_geometry_revision, region.neighborhoods.size()])


## A click: start the road, place the curve guide, or queue a segment and
## carry on from its end. Returns {"kind": started|guide|segment|error, ...}.
func click(region, world: Vector2, tolerance_km: float) -> Dictionary:
	var target: Dictionary = snap(region, world, tolerance_km)
	_keep_to_town_grid(region, target)
	hover(region, world, tolerance_km)
	if not active:
		if not ghost.ok:
			return {"kind": "error", "reason": ghost.reason}
		active = true
		start = target.position
		start_node = target.node
		start_direction = Topology.continuation(region, start_node) if start_node >= 0 else Vector2.ZERO
		ghost = {}
		return {"kind": "started"}
	if mode == CURVED and guide == Vector2.INF:
		if not ghost.ok:
			return {"kind": "error", "reason": "Move the curve guide away from its start."}
		guide = target.position
		return {"kind": "guide"}
	if not ghost.ok:
		return {"kind": "error", "reason": ghost.reason}
	var points: PackedVector2Array = ghost.points
	var segment: Dictionary = {"start": start, "end": target.position, "guides": PackedVector2Array([guide]) if mode == CURVED else PackedVector2Array(),
		"mode": mode, "road_class": road_class, "lanes": drawn_lanes(), "points": points, "estimate": int(ghost.estimate)}
	pending.append(segment)
	start_direction = (points[-1] - points[-2]).normalized()
	if road_class == Roads.HIGHWAY:
		reset()
	else:
		start = target.position
		start_node = target.node
		guide = Vector2.INF
	ghost = {}
	return {"kind": "segment", "segment": segment}


## The town grid's axis where the road being drawn starts, for arterials and
## collectors; ZERO outside towns or for other roads.
func _town_axis(region) -> Vector2:
	if road_class not in [Roads.ARTERIAL, Roads.COLLECTOR] or start == Vector2.INF:
		return Vector2.ZERO
	var city_id: int = Streets.city_at(region, start)
	if city_id < 0:
		return Vector2.ZERO
	var axis: Vector2 = region.cities[city_id].get("street_axis", Vector2.ZERO)
	return axis.normalized() if axis.length_squared() > 0.01 else Vector2.ZERO


## Inside a town, moves a free end onto the grid (45° steps, whole cells) and
## refuses a join off it or a curve. Returns why the road cannot go, or "".
func _keep_to_town_grid(region, target: Dictionary) -> String:
	if not active:
		return ""
	var axis: Vector2 = _town_axis(region)
	if axis == Vector2.ZERO:
		return ""
	if mode == CURVED:
		return "In town, main roads run straight along the town grid. Curve them outside town."
	var delta: Vector2 = target.position - start
	if delta.length() < 0.001:
		return ""
	var direction: Vector2 = axis
	for step in range(8):
		var option: Vector2 = axis.rotated(float(step) * TOWN_STEP)
		if option.dot(delta) > direction.dot(delta):
			direction = option
	if target.kind in ["node", "road"]:
		if absf(direction.angle_to(delta)) > TOWN_ANGLE_SLACK:
			return "In town, main roads follow the town grid (45° steps): this join is off it."
		return ""
	var length: float = maxf(TOWN_CELL_KM, snappedf(delta.dot(direction), TOWN_CELL_KM))
	target.position = start + direction * length
	target.kind = "grid"
	target.erase("guides")
	target.erase("angle_deg")
	return ""


func _origin() -> Vector2:
	return guide if guide != Vector2.INF else start


func _refresh_boxes(region) -> void:
	if _boxes_revision == region.road_geometry_revision and _boxes.size() <= region.road_links.size():
		return
	_boxes_revision = region.road_geometry_revision
	_boxes.clear()
	for index in range(region.road_links.size()):
		var link = region.road_links[index]
		if not load("res://scripts/simulation/road_build_plan.gd").joinable(link) or link.points.size() < 2:
			continue
		var box := Rect2(link.points[0], Vector2.ZERO)
		for point in link.points:
			box = box.expand(point)
		_boxes.append([index, box])


static func _rough_curve(a: Vector2, control: Vector2, b: Vector2) -> PackedVector2Array:
	var points := PackedVector2Array()
	for step in range(17):
		var t: float = float(step) / 16.0
		points.append(a.lerp(control, t).lerp(control.lerp(b, t), t))
	return points


static func _length(points: PackedVector2Array) -> float:
	var total := 0.0
	for index in range(1, points.size()):
		total += points[index - 1].distance_to(points[index])
	return total


static func _short_money(value: int) -> String:
	if value >= 1000000:
		return "%.1fM" % (value / 1000000.0)
	if value >= 1000:
		return "%dk" % roundi(value / 1000.0)
	return str(value)


## Car lanes each way the roads drawn get.
func drawn_lanes() -> int:
	return clampi(lanes, 1, Section.max_lanes(road_class)) if lanes > 0 else Roads.default_lanes(road_class)
