extends RefCounted
## Land value (docs/organic_growth_plan.md §3.1, G2). One raster per town with
## ~60 m cells. Each cell holds a few 0–1 factors:
## - access: the town centre, arterials, transit stops (by mode), highways;
## - setting: water and parks nearby, flat ground, highway and industry noise;
## - momentum: land that is already built.
## Each land use weighs the factors in its own way (USE_WEIGHTS) into a value
## of 0–100. Growth fronts open the best blocks first, and towns start new
## districts where land is worth most.
##
## The raster is rebuilt when the town's roads, stops or built land change,
## and is cached by a stamp of those (thread-safe: day steps run on workers).

const Roads = preload("res://scripts/simulation/road_link_data.gd")
const Policies = preload("res://scripts/simulation/growth_policies.gd")

const CELL_KM := 0.06
## The raster covers the town around its centre, at most this far out.
const REACH_KM := 4.5

const FACTORS := ["centre", "arterial", "stop", "highway", "water", "park", "flat", "built", "noise", "industry"]
## Per-use land value multipliers from growth policies (G5), stored with the
## factors when a policy touches the town.
const POLICY_KEYS := ["policy:Residential", "policy:Commercial", "policy:Mixed", "policy:Office", "policy:Industry"]
const GROUPS := {
	"centre": "access", "arterial": "access", "stop": "access", "highway": "access",
	"water": "setting", "park": "setting", "flat": "setting", "noise": "setting", "industry": "setting",
	"built": "momentum",
}
## Weights per land use. Positive weights add up to about 1.
const USE_WEIGHTS := {
	"Residential": {"centre": 0.18, "arterial": 0.08, "stop": 0.22, "water": 0.14, "park": 0.10, "flat": 0.10, "built": 0.18, "noise": -0.25, "industry": -0.20},
	"Commercial": {"centre": 0.25, "arterial": 0.30, "stop": 0.22, "water": 0.04, "flat": 0.04, "built": 0.15, "noise": -0.05, "industry": -0.05},
	"Office": {"centre": 0.33, "arterial": 0.14, "stop": 0.33, "water": 0.04, "flat": 0.04, "built": 0.12, "noise": -0.05, "industry": -0.10},
	"Industry": {"centre": 0.05, "arterial": 0.20, "highway": 0.40, "flat": 0.30, "built": 0.05, "industry": 0.10},
}
## How far each factor reaches (km, e-folding distance).
const REACH := {"centre": 1.4, "arterial": 0.25, "highway": 0.6, "water": 0.2, "park": 0.2, "built": 0.15, "noise": 0.12, "industry": 0.15}
## Stops by mode: weight and reach (km).
const STOP_MODES := {"Metro": [1.0, 0.6], "Tram": [0.8, 0.4], "Bus": [0.45, 0.3]}

static var _cache: Dictionary = {}
static var _mutex := Mutex.new()


## The town's raster: {window, w, h, factors: {name: PackedFloat32Array},
## dry: PackedByteArray}. Empty when the town has no centre.
static func field(region, city_id: int) -> Dictionary:
	if city_id < 0 or city_id >= region.cities.size():
		return {}
	var window: Rect2 = _window(region, city_id)
	if not window.has_area():
		return {}
	var key: int = stamp(region, city_id, window)
	_mutex.lock()
	var cached: Dictionary = _cache.get(key, {})
	_mutex.unlock()
	if not cached.is_empty():
		return cached
	var built: Dictionary = _compute(region, city_id, window)
	_mutex.lock()
	if _cache.size() > 24:
		_cache.clear()
	_cache[key] = built
	_mutex.unlock()
	return built


## What the raster depends on: roads, stops, opened blocks, the terrain.
static func stamp(region, city_id: int, window: Rect2 = Rect2()) -> int:
	if not window.has_area():
		window = _window(region, city_id)
	var built: Array = []
	for neighborhood in region.neighborhoods:
		if neighborhood.street_layout == null or not neighborhood.street_layout.bounds.intersects(window):
			continue
		var plan = neighborhood.development_plan
		built.append([neighborhood.id, plan.completed_phase if plan != null else -1, neighborhood.building_geometry_revision if neighborhood.zone_shares.get("Industry", 0) > 0 else 0])
	return hash([city_id, window, region.road_geometry_revision, region.road_links.size(), region.transit_revision, region.transit_stops.size(), built, region.terrain.get_instance_id() if region.terrain != null else 0, region.growth_policy_revision])


## The factors at a point (nearest cell), or {} off the raster or on water.
static func sample(region, city_id: int, point: Vector2) -> Dictionary:
	var data: Dictionary = field(region, city_id)
	if data.is_empty():
		return {}
	var cell := Vector2i(((point - data.window.position) / CELL_KM).floor())
	if cell.x < 0 or cell.y < 0 or cell.x >= data.w or cell.y >= data.h:
		return {}
	var index: int = cell.y * data.w + cell.x
	if data.dry[index] == 0:
		return {}
	return _cell(data, index)


## 0–100 value of factors for a land use ("Mixed" averages homes and shops).
static func value(factors: Dictionary, use: String = "Residential") -> float:
	if factors.is_empty():
		return 0.0
	var policy: float = float(factors.get("policy:" + use, 1.0))
	if use == "Mixed":
		var base: float = 0.5 * (_base_value(factors, "Residential") + _base_value(factors, "Commercial"))
		return clampf(base * policy, 0.0, 100.0)
	return clampf(_base_value(factors, use) * policy, 0.0, 100.0)


static func _base_value(factors: Dictionary, use: String) -> float:
	var weights: Dictionary = USE_WEIGHTS.get(use, USE_WEIGHTS["Residential"])
	var total := 0.0
	for name in weights:
		total += float(weights[name]) * float(factors.get(name, 0.0))
	return clampf(total, 0.0, 1.0) * 100.0


## A value split by group, for the "Why here?" tooltip: {access, setting,
## momentum, policy, total}, in value points.
static func explain(factors: Dictionary, use: String = "Residential") -> Dictionary:
	var parts := {"access": 0.0, "setting": 0.0, "momentum": 0.0, "policy": 0.0, "total": value(factors, use)}
	if factors.is_empty():
		return parts
	var plain: Dictionary = factors.duplicate()
	for key in POLICY_KEYS:
		plain.erase(key)
	parts.policy = parts.total - value(plain, use)
	var uses: Array = ["Residential", "Commercial"] if use == "Mixed" else [use]
	for each in uses:
		var weights: Dictionary = USE_WEIGHTS.get(each, USE_WEIGHTS["Residential"])
		for name in weights:
			parts[GROUPS[name]] += float(weights[name]) * float(factors.get(name, 0.0)) * 100.0 / uses.size()
	return parts


static func value_at(region, city_id: int, point: Vector2, use: String = "Residential") -> float:
	return value(sample(region, city_id, point), use)


## Mean value over a polygon's cells (its centre when smaller than a cell).
static func polygon_value(region, city_id: int, polygon: PackedVector2Array, use: String = "Residential") -> float:
	var data: Dictionary = field(region, city_id)
	if data.is_empty() or polygon.size() < 3:
		return 0.0
	var box := Rect2(polygon[0], Vector2.ZERO)
	for point in polygon:
		box = box.expand(point)
	var total := 0.0
	var count := 0
	var low := Vector2i(((box.position - data.window.position) / CELL_KM).floor())
	var high := Vector2i(((box.end - data.window.position) / CELL_KM).ceil())
	for y in range(maxi(0, low.y), mini(data.h, high.y)):
		for x in range(maxi(0, low.x), mini(data.w, high.x)):
			var center: Vector2 = data.window.position + (Vector2(x, y) + Vector2(0.5, 0.5)) * CELL_KM
			if not Geometry2D.is_point_in_polygon(center, polygon):
				continue
			total += value(_cell(data, y * data.w + x), use)
			count += 1
	if count == 0:
		var center := Vector2.ZERO
		for point in polygon:
			center += point
		return value_at(region, city_id, center / polygon.size(), use)
	return total / count


## The town a point lies in, or -1.
static func city_at(region, point: Vector2) -> int:
	for city in region.cities:
		var id: int = int(city["id"])
		if id < region.city_jurisdiction_ids.size() and region.jurisdictions[region.city_jurisdiction_ids[id]].contains_point(point):
			return id
	return -1


static func _cell(data: Dictionary, index: int) -> Dictionary:
	if data.dry[index] == 0:
		return {}
	var result: Dictionary = {}
	for name in FACTORS:
		result[name] = data.factors[name][index]
	for key in POLICY_KEYS:
		if data.factors.has(key):
			result[key] = data.factors[key][index]
	return result


static func _window(region, city_id: int) -> Rect2:
	var city: Dictionary = region.cities[city_id]
	var center: Vector2 = city.get("center_km", Vector2.ZERO)
	var box := Rect2(center - Vector2.ONE * REACH_KM, Vector2.ONE * REACH_KM * 2.0)
	if city_id < region.city_jurisdiction_ids.size():
		var area: Rect2 = region.jurisdictions[region.city_jurisdiction_ids[city_id]].bounds_km
		if area.has_area():
			box = box.intersection(area.grow(CELL_KM))
	if not box.has_area():
		return Rect2()
	var low := Vector2i((box.position / CELL_KM).floor())
	var high := Vector2i((box.end / CELL_KM).ceil())
	return Rect2(Vector2(low) * CELL_KM, Vector2(high - low) * CELL_KM)


static func _compute(region, city_id: int, window: Rect2) -> Dictionary:
	var w: int = roundi(window.size.x / CELL_KM)
	var h: int = roundi(window.size.y / CELL_KM)
	var n: int = w * h
	var seeds: Dictionary = {}
	for name in ["arterial", "highway", "park", "built", "industry"]:
		var mask := PackedByteArray()
		mask.resize(n)
		seeds[name] = mask
	var stops: Dictionary = {}
	# Water, sea and slope never change: cached per window and terrain.
	var ground: Dictionary = _ground(region, window, w, h)
	var dry: PackedByteArray = ground.dry
	var flat: PackedFloat32Array = ground.flat
	# Roads.
	for link in region.road_links:
		var points: PackedVector2Array = link.points
		if points.size() < 2:
			continue
		var kind: String = "highway" if link.road_class == Roads.HIGHWAY else ("arterial" if link.road_class in [Roads.ARTERIAL, Roads.COLLECTOR] else "")
		if kind.is_empty():
			continue
		var box := Rect2(points[0], Vector2.ZERO)
		for point in points:
			box = box.expand(point)
		if not box.grow(0.01).intersects(window):
			continue
		for index in range(points.size() - 1):
			_mark_segment(seeds[kind], w, h, window, points[index], points[index + 1])
	# Transit stops, per mode.
	for stop in region.transit_stops:
		var mode: String = String(stop.get("mode", "Bus"))
		if not STOP_MODES.has(mode):
			continue
		var cell := Vector2i(((Vector2(stop.point) - window.position) / CELL_KM).floor())
		if cell.x < 0 or cell.y < 0 or cell.x >= w or cell.y >= h:
			continue
		if not stops.has(mode):
			var mask := PackedByteArray()
			mask.resize(n)
			stops[mode] = mask
		stops[mode][cell.y * w + cell.x] = 1
	# Parks, built blocks and industry.
	for neighborhood in region.neighborhoods:
		var layout = neighborhood.street_layout
		if layout == null or not layout.bounds.intersects(window):
			continue
		var step: int = neighborhood.development_plan.completed_phase if neighborhood.development_plan != null else 1 << 20
		if neighborhood.initially_developed:
			step = 1 << 20
		for block in layout.blocks:
			if int(block.get("phase", 1)) > step or block.get("demolished", false):
				continue
			_mark_polygon(seeds.park if block.get("park", false) else seeds.built, w, h, window, block.polygon)
		for building in neighborhood.buildings:
			if building.zone == "Industry" and building.state != "Planned":
				var center: Vector2 = Rect2(building.parcel[0], Vector2.ZERO).expand(building.parcel[building.parcel.size() / 2]).get_center()
				var cell := Vector2i(((center - window.position) / CELL_KM).floor())
				if cell.x >= 0 and cell.y >= 0 and cell.x < w and cell.y < h:
					seeds.industry[cell.y * w + cell.x] = 1
	# Distances (km) to the seeds, turned into 0–1 factors.
	var factors: Dictionary = {}
	var center: Vector2 = region.cities[city_id].get("center_km", window.get_center())
	var centre := PackedFloat32Array()
	centre.resize(n)
	for y in range(h):
		for x in range(w):
			var point: Vector2 = window.position + (Vector2(x, y) + Vector2(0.5, 0.5)) * CELL_KM
			centre[y * w + x] = exp(-point.distance_to(center) / REACH.centre)
	factors["centre"] = centre
	factors["flat"] = flat
	var distances: Dictionary = {}
	for name in seeds:
		if name != "water":
			distances[name] = _distance(seeds[name], w, h)
	factors["arterial"] = _falloff(distances.arterial, REACH.arterial)
	factors["highway"] = _falloff(distances.highway, REACH.highway)
	factors["noise"] = _falloff(distances.highway, REACH.noise)
	factors["water"] = ground.water
	factors["park"] = _falloff(distances.park, REACH.park)
	factors["built"] = _falloff(distances.built, REACH.built)
	factors["industry"] = _falloff(distances.industry, REACH.industry)
	var stop := PackedFloat32Array()
	stop.resize(n)
	for mode in stops:
		var weight: float = STOP_MODES[mode][0]
		var reach: float = STOP_MODES[mode][1]
		var falloff: PackedFloat32Array = _falloff(_distance(stops[mode], w, h), reach)
		for index in range(n):
			stop[index] = maxf(stop[index], falloff[index] * weight)
	factors["stop"] = stop
	# Growth policies: per-use multipliers over their areas.
	for policy in region.growth_policies:
		if not Rect2(policy.bounds).intersects(window):
			continue
		for key in POLICY_KEYS:
			if not factors.has(key):
				var ones := PackedFloat32Array()
				ones.resize(n)
				ones.fill(1.0)
				factors[key] = ones
		var mask := PackedByteArray()
		mask.resize(n)
		_mark_polygon(mask, w, h, window, policy.polygon)
		for index in range(n):
			if mask[index] == 0:
				continue
			for use in Policies.USES:
				factors["policy:" + use][index] *= Policies.weight([policy], use)
	return {"window": window, "w": w, "h": h, "factors": factors, "dry": dry, "city_id": city_id}


static func _ground(region, window: Rect2, w: int, h: int) -> Dictionary:
	var terrain = region.terrain
	var key: int = hash(["ground", window, terrain.get_instance_id() if terrain != null else 0, region.jurisdictions[0].get_instance_id() if not region.jurisdictions.is_empty() else 0])
	_mutex.lock()
	var cached: Dictionary = _cache.get(key, {})
	_mutex.unlock()
	if not cached.is_empty():
		return cached
	var n: int = w * h
	var wet := PackedByteArray()
	wet.resize(n)
	var dry := PackedByteArray()
	dry.resize(n)
	var flat := PackedFloat32Array()
	flat.resize(n)
	var land = region.jurisdictions[0] if not region.jurisdictions.is_empty() else null
	for y in range(h):
		for x in range(w):
			var index: int = y * w + x
			var point: Vector2 = window.position + (Vector2(x, y) + Vector2(0.5, 0.5)) * CELL_KM
			var water: bool = (land != null and not land.contains_point(point)) or (terrain != null and terrain.water_at(point))
			dry[index] = 0 if water else 1
			wet[index] = 1 if water else 0
			if not water and terrain != null and x % 2 == 0 and y % 2 == 0:
				flat[index] = 1.0 - smoothstep(0.03, 0.15, terrain.slope_at(point))
	# Slope is smooth: sample every other cell and copy to the neighbours.
	for y in range(h):
		for x in range(w):
			if x % 2 != 0 or y % 2 != 0:
				flat[y * w + x] = flat[(y - y % 2) * w + (x - x % 2)]
	if terrain != null:
		for river in terrain.rivers:
			var points: PackedVector2Array = river.get("points", PackedVector2Array())
			for index in range(points.size() - 1):
				_mark_segment(wet, w, h, window, points[index], points[index + 1])
	var result := {"dry": dry, "flat": flat, "water": _falloff(_distance(wet, w, h), REACH.water)}
	_mutex.lock()
	_cache[key] = result
	_mutex.unlock()
	return result


static func _falloff(distance: PackedFloat32Array, reach: float) -> PackedFloat32Array:
	var result := PackedFloat32Array()
	result.resize(distance.size())
	for index in range(distance.size()):
		result[index] = exp(-distance[index] * CELL_KM / reach)
	return result


## Chamfer distance (in cells) to the nearest marked cell.
static func _distance(mask: PackedByteArray, w: int, h: int) -> PackedFloat32Array:
	var far: float = float(w + h) * 2.0
	var d := PackedFloat32Array()
	d.resize(w * h)
	for index in range(w * h):
		d[index] = 0.0 if mask[index] != 0 else far
	const DIAGONAL := 1.4142
	for y in range(h):
		for x in range(w):
			var index: int = y * w + x
			var best: float = d[index]
			if best == 0.0:
				continue
			if x > 0:
				best = minf(best, d[index - 1] + 1.0)
			if y > 0:
				best = minf(best, d[index - w] + 1.0)
				if x > 0:
					best = minf(best, d[index - w - 1] + DIAGONAL)
				if x < w - 1:
					best = minf(best, d[index - w + 1] + DIAGONAL)
			d[index] = best
	for y in range(h - 1, -1, -1):
		for x in range(w - 1, -1, -1):
			var index: int = y * w + x
			var best: float = d[index]
			if best == 0.0:
				continue
			if x < w - 1:
				best = minf(best, d[index + 1] + 1.0)
			if y < h - 1:
				best = minf(best, d[index + w] + 1.0)
				if x < w - 1:
					best = minf(best, d[index + w + 1] + DIAGONAL)
				if x > 0:
					best = minf(best, d[index + w - 1] + DIAGONAL)
			d[index] = best
	return d


static func _mark_segment(mask: PackedByteArray, w: int, h: int, window: Rect2, a: Vector2, b: Vector2) -> void:
	var steps: int = maxi(1, ceili(a.distance_to(b) / (CELL_KM * 0.5)))
	for index in range(steps + 1):
		var point: Vector2 = a.lerp(b, float(index) / float(steps))
		var cell := Vector2i(((point - window.position) / CELL_KM).floor())
		if cell.x >= 0 and cell.y >= 0 and cell.x < w and cell.y < h:
			mask[cell.y * w + cell.x] = 1


static func _mark_polygon(mask: PackedByteArray, w: int, h: int, window: Rect2, polygon: PackedVector2Array) -> void:
	if polygon.size() < 3:
		return
	var box := Rect2(polygon[0], Vector2.ZERO)
	for point in polygon:
		box = box.expand(point)
	var low := Vector2i(((box.position - window.position) / CELL_KM).floor())
	var high := Vector2i(((box.end - window.position) / CELL_KM).ceil())
	var marked := false
	for y in range(maxi(0, low.y), mini(h, high.y)):
		for x in range(maxi(0, low.x), mini(w, high.x)):
			if Geometry2D.is_point_in_polygon(window.position + (Vector2(x, y) + Vector2(0.5, 0.5)) * CELL_KM, polygon):
				mask[y * w + x] = 1
				marked = true
	if not marked:
		var cell := Vector2i(((box.get_center() - window.position) / CELL_KM).floor())
		if cell.x >= 0 and cell.y >= 0 and cell.x < w and cell.y < h:
			mask[cell.y * w + cell.x] = 1
