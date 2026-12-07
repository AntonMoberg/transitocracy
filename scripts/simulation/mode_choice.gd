extends RefCounted
## How people choose between car, transit and walking/cycling for a trip.
##
## A multinomial logit over generalized minutes (time plus money at a value of time).
## With no fees and the baseline bus service the car share matches the previous
## fixed curve, clamp(0.20 + 0.035 * km, 0.20, 0.90), to within 4 points, so
## road volumes stay comparable. Parking fees and transit service now shift choices.

const CAR = 0
const TRANSIT = 1
const ACTIVE = 2 # walking or cycling
const MODE_NAMES = ["Car", "Transit", "Walk/bike"]

const VALUE_OF_TIME_PER_MINUTE = 0.30 # dollars
const SENSITIVITY = 0.033 # utility per generalized minute
const TRANSIT_CONSTANT = -2.0
const ACTIVE_CONSTANT = 0.95

## Effective speed over straight-line distance (longer trips use highways).
const CAR_SPEED_KMH = 95.0
const CAR_TERMINAL_MINUTES = 8.8 # getting to the car, parking and walking to the door
const CAR_COST_PER_KM = 0.15

const TRANSIT_ACCESS_MINUTES = 6.0
const BASELINE_TRANSIT_WAIT_MINUTES = 7.5 # half of a 15-minute baseline headway
const TRANSIT_BASE_SPEED_KMH = 14.0
const TRANSIT_SPEED_GAIN_PER_KM = 1.5 # longer trips use faster express services
const TRANSIT_MAX_SPEED_KMH = 60.0
const TRANSIT_FARE = 2.5

const WALK_SPEED_KMH = 4.8
const BIKE_SPEED_KMH = 15.0
const BIKE_SETUP_MINUTES = 3.0
const ACTIVE_FATIGUE_KM = 31.0


## In-motion minutes per mode (car, transit, active). Pass network car minutes
## when known; otherwise a straight-line estimate is used.
static func mode_minutes(distance_km: float, car_minutes: float = -1.0, transit_level: float = 1.0) -> Vector3:
	var car: float = car_minutes if car_minutes > 0.0 else CAR_TERMINAL_MINUTES + distance_km / CAR_SPEED_KMH * 60.0
	var transit: float = INF
	if transit_level > 0.0:
		var speed: float = minf(TRANSIT_MAX_SPEED_KMH, TRANSIT_BASE_SPEED_KMH + TRANSIT_SPEED_GAIN_PER_KM * distance_km)
		# Better service means more frequent vehicles and closer stops.
		transit = TRANSIT_ACCESS_MINUTES / sqrt(transit_level) + BASELINE_TRANSIT_WAIT_MINUTES / transit_level + distance_km / speed * 60.0
	var active: float = minf(distance_km / WALK_SPEED_KMH * 60.0, BIKE_SETUP_MINUTES + distance_km / BIKE_SPEED_KMH * 60.0)
	return Vector3(car, transit, active)


## Share of trips by car, transit and walk/bike; components sum to 1.
## transit_level scales service frequency and stop density (1 = baseline bus, 0 = no service).
static func shares(distance_km: float, parking_fee: float = 0.0, transit_level: float = 1.0, car_minutes: float = -1.0) -> Vector3:
	var minutes: Vector3 = mode_minutes(distance_km, car_minutes, transit_level)
	var car_cost: float = minutes.x + (CAR_COST_PER_KM * distance_km + maxf(0.0, parking_fee)) / VALUE_OF_TIME_PER_MINUTE
	var transit_cost: float = minutes.y + TRANSIT_FARE / VALUE_OF_TIME_PER_MINUTE
	var active_cost: float = minutes.z * (1.0 + distance_km / ACTIVE_FATIGUE_KM)
	var car_utility: float = -SENSITIVITY * car_cost
	var transit_utility: float = TRANSIT_CONSTANT - SENSITIVITY * transit_cost if is_finite(transit_cost) else -INF
	var active_utility: float = ACTIVE_CONSTANT - SENSITIVITY * active_cost
	var top: float = maxf(car_utility, maxf(transit_utility, active_utility))
	var car_weight: float = exp(car_utility - top)
	var transit_weight: float = exp(transit_utility - top) if is_finite(transit_utility) else 0.0
	var active_weight: float = exp(active_utility - top)
	var total: float = car_weight + transit_weight + active_weight
	return Vector3(car_weight, transit_weight, active_weight) / total


static func car_share(distance_km: float, parking_fee: float = 0.0, transit_level: float = 1.0) -> float:
	return shares(distance_km, parking_fee, transit_level).x


## Parking charge a car pays when arriving in a neighborhood (district plus city fee).
static func destination_parking_fee(region, neighborhood_id: int) -> float:
	var neighborhood = region.neighborhoods[neighborhood_id]
	var fee: float = region.jurisdictions[neighborhood.jurisdiction_id].parking_fee if neighborhood.jurisdiction_id >= 0 else 0.0
	if neighborhood.city_id >= 0 and neighborhood.city_id < region.city_jurisdiction_ids.size():
		fee += region.jurisdictions[region.city_jurisdiction_ids[neighborhood.city_id]].parking_fee
	return fee


static func parking_fees_by_neighborhood(region) -> PackedFloat32Array:
	var fees := PackedFloat32Array()
	fees.resize(region.neighborhoods.size())
	for index in range(fees.size()):
		fees[index] = destination_parking_fee(region, index)
	return fees


static func parking_fees_by_city(region) -> PackedFloat32Array:
	var fees := PackedFloat32Array()
	fees.resize(region.cities.size())
	for index in range(fees.size()):
		fees[index] = region.jurisdictions[region.city_jurisdiction_ids[index]].parking_fee
	return fees
