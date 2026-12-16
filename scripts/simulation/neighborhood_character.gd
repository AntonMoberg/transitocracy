extends RefCounted

const AUTO = "Auto"
const FINE_GRAIN = "Fine Grain"
const COURTYARD = "Courtyard"
const GARDEN = "Garden"
const LARGE_PLOT = "Large Plot"
const PROFILES = [FINE_GRAIN, COURTYARD, GARDEN, LARGE_PLOT]


static func resolve(region, city_id: int, center: Vector2, street_style: String, shares: Dictionary, densities: Dictionary, override_name: String = AUTO) -> String:
	if PROFILES.has(override_name):
		return override_name
	var industrial: int = int(shares.get("Industry", 0))
	var residential: int = int(shares.get("Residential", 0))
	var mixed: int = int(shares.get("Mixed", 0))
	var weighted_density := 0.0
	for zone in shares:
		weighted_density += float(shares[zone]) * float(densities.get(zone, 0)) / 100.0
	if industrial >= 35:
		return LARGE_PLOT
	if street_style == "Industrial":
		return LARGE_PLOT
	if street_style in ["Organic", "Loops"] and residential >= 35:
		return GARDEN
	if weighted_density >= 1.3:
		return COURTYARD
	# A city-wide field keeps several adjoining districts in the same family.
	var district_band := Vector2i(floori(center.x / 4.8), floori(center.y / 4.8))
	var value: int = posmod(hash("%d:character:%d:%d:%d" % [region.generation_seed, city_id, district_band.x, district_band.y]), 100)
	if residential >= 45 and weighted_density < 0.65 and value < 60:
		return GARDEN
	if mixed + int(shares.get("Commercial", 0)) >= 45 and value < 25:
		return COURTYARD
	return FINE_GRAIN


## Lot width along the street. Lot widths from grid cities: 25-30 ft for row
## houses (New York, San Francisco, Chicago), 45-65 ft for detached houses
## (Portland, Sacramento, suburbs), about 100 ft for apartment buildings and
## courtyard blocks, wider for industry. Homes step up with density:
## detached houses (low), row houses (medium), apartment buildings (high).
static func frontage_km(profile: String, density: int = 1, zone: String = "Residential") -> float:
	match profile:
		COURTYARD:
			return 0.036
		LARGE_PLOT:
			return 0.075
	# Offices out of the centre, and stores in garden suburbs, stand on
	# wide lots with parking in front.
	if zone == "Office" or zone == "Commercial" and profile == GARDEN:
		return 0.036
	if zone != "Residential":
		return 0.009 if profile != GARDEN else 0.016
	if density >= 2:
		return 0.030
	if profile == GARDEN:
		return 0.020 if density == 0 else 0.016
	return 0.014 if density == 0 else 0.009


## Detached-house lot widths: tight 40 ft lots to airy 100 ft ones. Garden
## suburbs lean wide.
const DETACHED_LOTS_KM := [0.012, 0.014, 0.016, 0.019, 0.023, 0.028]
## Lot size changes over this distance, so neighbouring blocks match.
const LOT_FIELD_KM := 0.45


## The detached-house lot width around `point`: a field over the town, so a
## neighbourhood has one lot size and the next another.
static func detached_lot_km(profile: String, point: Vector2) -> float:
	var cell := Vector2i(floori(point.x / LOT_FIELD_KM), floori(point.y / LOT_FIELD_KM))
	var value: int = posmod(hash("lots:%d:%d" % [cell.x, cell.y]), 1000)
	var count: int = DETACHED_LOTS_KM.size()
	var index: int = value * count / 1000
	if profile == GARDEN:
		index = mini(count - 1, index + 2)
	return DETACHED_LOTS_KM[index]


## Whether a lot holds a detached house with side yards.
static func detached(profile: String, density: int, zone: String) -> bool:
	return zone == "Residential" and (density == 0 and profile in [FINE_GRAIN, GARDEN] or density == 1 and profile == GARDEN)


static func margins_km(profile: String, density: int, zone: String = "Residential") -> Vector3:
	# Front, side and rear distances in kilometres.
	match profile:
		COURTYARD:
			# Town centres: wall to wall at the back of the sidewalk.
			return Vector3(0.0015, 0.0, 0.006)
		LARGE_PLOT:
			return Vector3(0.006, 0.006, 0.010)
	if detached(profile, density, zone):
		return Vector3(0.007 if profile == GARDEN else 0.005, 0.0025 if profile == GARDEN else 0.0018, 0.008)
	if zone == "Residential" and density >= 2:
		# Apartment buildings: a short gap between neighbours, lawn in front.
		return Vector3(0.005, 0.002, 0.008)
	if profile == GARDEN:
		return Vector3(0.006, 0.0015, 0.008)
	# Row houses and shops: shared side walls, a small step back.
	return Vector3(0.002 if density >= 1 else 0.003, 0.0, 0.006)
