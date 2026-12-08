extends RefCounted

const Roads = preload("res://scripts/simulation/road_link_data.gd")
const Spatial = preload("res://scripts/simulation/street_spatial_index.gd")

const ROAD_INFLUENCE_KM = 1.4
const MAX_ROAD_SEGMENTS = 24


# The city axis is fixed when its starter streets are laid out. Built arterials
# are local constraints on that persistent, seeded field; adding one changes
# future plans nearby without moving streets in approved districts.
static func city_context(region, city_id: int, bounds: Rect2) -> Dictionary:
	var city: Dictionary = region.cities[city_id]
	var base_axis: Vector2 = city.get("street_axis", Vector2.ZERO)
	if base_axis.length_squared() < 0.01:
		var phase: float = float(posmod(hash("%d:city-field:%d" % [region.generation_seed, city_id]), 100000)) / 100000.0
		base_axis = Vector2.from_angle(phase * PI)
	var context := {"base_axis": base_axis.normalized(), "roads": []}
	if region.road_links.is_empty():
		return context
	var search: Rect2 = bounds.grow(ROAD_INFLUENCE_KM)
	var index: Dictionary = Spatial.cache(region)
	var seen: Dictionary = {}
	var segments: Array[Dictionary] = []
	for cell_y in range(floori(search.position.y), ceili(search.end.y) + 1):
		for cell_x in range(floori(search.position.x), ceili(search.end.x) + 1):
			for link_index in index["arterials"].get(Vector2i(cell_x, cell_y), []):
				if seen.has(link_index):
					continue
				seen[link_index] = true
				var link = region.road_links[link_index]
				if link.road_class != Roads.ARTERIAL:
					continue
				for segment in range(1, link.points.size()):
					var first: Vector2 = link.points[segment - 1]
					var last: Vector2 = link.points[segment]
					if first.distance_squared_to(last) < 0.0001 or not Rect2(first.min(last), (last - first).abs()).grow(ROAD_INFLUENCE_KM).intersects(bounds):
						continue
					var near: Vector2 = Geometry2D.get_closest_point_to_segment(bounds.get_center(), first, last)
					var segment_axis: Vector2 = (last - first).normalized()
					var center_side: float = signf(segment_axis.cross(city["center_km"] - near))
					if center_side == 0.0:
						center_side = 1.0
					segments.append({"first": first, "last": last, "axis": segment_axis, "pivot": (link.points[0] + link.points[-1]) * 0.5, "chord_first": link.points[0], "chord_last": link.points[-1], "center_side": center_side, "distance": near.distance_squared_to(bounds.get_center())})
	segments.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a["distance"]) < float(b["distance"]))
	if segments.size() > MAX_ROAD_SEGMENTS:
		segments.resize(MAX_ROAD_SEGMENTS)
	context["roads"] = segments
	return context

# Road directions are axial: a street heading east is the same street heading
# west. Blending doubled angles avoids a false cancellation at 180 degrees.
static func axis(seed_value: int, city_id: int, point: Vector2, base: Vector2, inherited: Vector2 = Vector2.ZERO, organic: bool = false, radial_center: Vector2 = Vector2.INF, context: Dictionary = {}) -> Vector2:
	var reference_axis: Vector2 = base.normalized() if base.length_squared() > 0.000001 else Vector2.RIGHT
	var doubled: Vector2 = _axial(reference_axis) * (2.6 if not organic else 1.1)
	if context.has("base_axis"):
		doubled += _axial(_family_axis(context["base_axis"], reference_axis)) * (1.1 if not organic else 1.3)
	if inherited.length_squared() > 0.000001:
		doubled += _axial(_family_axis(inherited, reference_axis)) * (3.0 if not organic else 0.85)
	var nearest_weight := 0.0
	var nearest_axis := Vector2.ZERO
	for road in context.get("roads", []):
		var distance: float = point.distance_to(Geometry2D.get_closest_point_to_segment(point, road["first"], road["last"]))
		if distance >= ROAD_INFLUENCE_KM:
			continue
		var near: Vector2 = Geometry2D.get_closest_point_to_segment(point, road["first"], road["last"])
		var side: float = signf(road["axis"].cross(point - near))
		var side_weight: float = 1.0 if side != float(road.get("center_side", 1.0)) else 0.28
		var entry: float = smoothstep(0.035, 0.22, distance)
		var exit_weight: float = 1.0 - smoothstep(0.95, ROAD_INFLUENCE_KM, distance)
		var strength: float = entry * exit_weight * side_weight
		if strength > nearest_weight:
			nearest_weight = strength
			nearest_axis = road["axis"]
	if nearest_weight > 0.0:
		doubled += _axial(_family_axis(nearest_axis, reference_axis)) * nearest_weight * (4.5 if not organic else 2.4)
	if organic and radial_center.is_finite() and point.distance_squared_to(radial_center) > 0.04:
		doubled += _axial(_family_axis(point - radial_center, reference_axis)) * 0.38
	doubled = doubled.normalized()
	var phase: float = float(posmod(hash("%d:field:%d" % [seed_value, city_id]), 100000)) * TAU / 100000.0
	var wave: float = sin(point.x * 2.3 + phase) * 0.55 + sin(point.y * 3.1 - phase * 1.31) * 0.45
	var angle: float = atan2(doubled.y, doubled.x) * 0.5 + wave * (0.46 if organic else 0.055)
	var result := Vector2.from_angle(angle)
	return result if result.dot(reference_axis) >= 0.0 else -result


static func _family_axis(candidate: Vector2, reference_axis: Vector2) -> Vector2:
	var direction: Vector2 = candidate.normalized()
	return direction.orthogonal() if absf(direction.dot(reference_axis)) < 0.707 else direction


static func _axial(direction: Vector2) -> Vector2:
	var angle: float = direction.angle() * 2.0
	return Vector2(cos(angle), sin(angle))


# A bounded citywide warp lets a diagonal arterial establish a modest second
# grid orientation without choosing a fresh origin for each district.