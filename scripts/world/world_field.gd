extends RefCounted
## Pure world fields for the province world (docs/level_views_plan.md, 7b):
## land and sea, distance to the coast and macro elevation. Every value is a
## function of the seed and the position only, so provinces generated in any
## order meet without seams. Drainage, which is not local, lives elsewhere
## (scripts/world/drainage.gd).

const Provinces = preload("res://scripts/world/province_grid.gd")
const RANGE_CELL_KM := 170.0
const RANGE_CHANCE := 0.5
const COAST_RAMP_KM := 18.0
## Land rises inland along a seeded direction, so one side of the start is
## an endless continent and the other open sea.
const INLAND_SCALE_KM := 380.0
const START_MARGIN := 0.06

var seed_value: int
var start_km: Vector2
var inland: Vector2
var base: FastNoiseLite
var middle: FastNoiseLite
var fine: FastNoiseLite
var broad: FastNoiseLite
var hills: FastNoiseLite
var ridges: FastNoiseLite
var ridge_warp: FastNoiseLite
var _start_base: float
var _start_middle: float
var _start_fine: float
var _range_cache: Dictionary = {}
var _range_mutex := Mutex.new()


func _init(seed_value_in: int) -> void:
	seed_value = seed_value_in
	start_km = Provinces.site(seed_value, Vector2i.ZERO)
	inland = Vector2.from_angle(Provinces.random(seed_value, Vector2i(-7, 11), 3) * TAU)
	base = _noise(seed_value + 1301, 1.0 / 520.0, 3)
	middle = _noise(seed_value + 1307, 1.0 / 70.0, 3)
	fine = _noise(seed_value + 1319, 1.0 / 14.0, 2)
	_start_base = base.get_noise_2d(start_km.x, start_km.y)
	_start_middle = middle.get_noise_2d(start_km.x, start_km.y)
	_start_fine = fine.get_noise_2d(start_km.x, start_km.y)
	# The same relief noise as the fixed-state terrain (frequencies per metre).
	broad = _noise(seed_value + 71, 0.000018 * 1000.0, 3)
	hills = _noise(seed_value + 179, 0.00009 * 1000.0, 3)
	ridges = _noise(seed_value + 307, 0.00020 * 1000.0, 3)
	ridge_warp = _noise(seed_value + 389, 0.000025 * 1000.0, 2)


## Positive on land, negative at sea; the coast is the zero contour. Every
## term is zero at the start province's site except a small margin, so the
## start is always on land a few kilometres from the coast.
func continentalness(point: Vector2) -> float:
	var trend: float = (point - start_km).dot(inland) / INLAND_SCALE_KM
	var large: float = (base.get_noise_2d(point.x, point.y) - _start_base) * 0.9
	var small: float = (middle.get_noise_2d(point.x, point.y) - _start_middle) * 0.22 + (fine.get_noise_2d(point.x, point.y) - _start_fine) * 0.05
	return trend + large + small + START_MARGIN


## Signed distance to the coast in km (positive inland), estimated from the
## field and its gradient; accurate near the coast, where it matters.
func coast_distance(point: Vector2) -> float:
	var value: float = continentalness(point)
	var step := 0.5
	var gradient := Vector2(continentalness(point + Vector2(step, 0.0)) - continentalness(point - Vector2(step, 0.0)), continentalness(point + Vector2(0.0, step)) - continentalness(point - Vector2(0.0, step))) / (2.0 * step)
	return value / maxf(gradient.length(), 0.0005)


func is_land(point: Vector2) -> bool:
	return continentalness(point) > 0.0


## Macro elevation in metres before smoothing: relief noise, mountain ranges
## and a ramp down to sea level at the coast.
func raw_elevation(point: Vector2) -> float:
	var distance: float = coast_distance(point)
	if distance <= 0.0:
		return 2.0
	var bx: float = broad.get_noise_2d(point.x, point.y)
	var hx: float = hills.get_noise_2d(point.x, point.y)
	var rx: float = ridges.get_noise_2d(point.x, point.y)
	var warp: float = ridge_warp.get_noise_2d(point.x, point.y)
	var uplift := 0.0
	var cell := Vector2i(floori(point.x / RANGE_CELL_KM), floori(point.y / RANGE_CELL_KM))
	for offset_y in range(-2, 3):
		for offset_x in range(-2, 3):
			var range_data: Dictionary = _range(cell + Vector2i(offset_x, offset_y))
			if range_data.is_empty():
				continue
			var relative: Vector2 = point - range_data["center"]
			var along: float = relative.dot(range_data["axis"])
			var length_km: float = range_data["length"]
			var envelope: float = smoothstep(-length_km * 0.55, -length_km * 0.36, along) * (1.0 - smoothstep(length_km * 0.36, length_km * 0.55, along))
			if envelope <= 0.0:
				continue
			var width_km: float = range_data["width"]
			var bend: float = sin(along / range_data["bend_scale"] + range_data["phase"]) * width_km * 0.28 + warp * width_km * 0.8
			var across: float = absf(relative.dot(range_data["normal"]) - bend)
			if across > width_km * 4.0:
				continue
			var shoulder: float = exp(-0.5 * pow(across / width_km, 2.0))
			var crest: float = exp(-0.5 * pow(across / (width_km * 0.35), 2.0))
			var gully: float = pow(maxf(0.0, 1.0 - absf(rx) / 0.20), 2.0)
			var spur: float = 1.0 + rx * 0.30 + hx * 0.15 - gully * 0.55
			uplift = maxf(uplift, range_data["height"] * envelope * (shoulder * 0.70 + crest * 0.30) * maxf(0.35, spur))
	var inland_elevation: float = maxf(2.0, 75.0 + bx * 65.0 + hx * 45.0 + uplift)
	return lerpf(2.0, inland_elevation, smoothstep(0.0, COAST_RAMP_KM, distance))


## A mountain range anchored in a coarse cell, or {} if the cell has none.
## Ranges keep away from the start so the first town sits in lowland.
func _range(cell: Vector2i) -> Dictionary:
	_range_mutex.lock()
	var cached = _range_cache.get(cell)
	_range_mutex.unlock()
	if cached != null:
		return cached
	var result: Dictionary = {}
	var salt := Vector2i(cell.x + 9001, cell.y - 7919)
	if Provinces.random(seed_value, salt, 0) < RANGE_CHANCE:
		var center := (Vector2(cell) + Vector2(Provinces.random(seed_value, salt, 1), Provinces.random(seed_value, salt, 2))) * RANGE_CELL_KM
		if center.distance_to(start_km) > 90.0:
			var axis := Vector2.from_angle(Provinces.random(seed_value, salt, 3) * PI)
			var major: bool = Provinces.random(seed_value, salt, 4) < 0.35
			result = {
				"center": center,
				"axis": axis,
				"normal": axis.orthogonal(),
				"length": lerpf(120.0, 300.0, Provinces.random(seed_value, salt, 5)),
				"width": lerpf(17.0, 34.0, Provinces.random(seed_value, salt, 6)),
				"height": lerpf(2800.0, 3900.0, Provinces.random(seed_value, salt, 7)) if major else lerpf(950.0, 1800.0, Provinces.random(seed_value, salt, 7)),
				"bend_scale": lerpf(70.0, 145.0, Provinces.random(seed_value, salt, 8)),
				"phase": Provinces.random(seed_value, salt, 9) * TAU,
			}
	_range_mutex.lock()
	_range_cache[cell] = result
	_range_mutex.unlock()
	return result


static func _noise(noise_seed: int, frequency: float, octaves: int) -> FastNoiseLite:
	var noise := FastNoiseLite.new()
	noise.seed = noise_seed
	noise.frequency = frequency
	noise.fractal_type = FastNoiseLite.FRACTAL_FBM
	noise.fractal_octaves = octaves
	return noise
