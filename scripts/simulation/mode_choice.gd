extends RefCounted
## How people choose between car, transit and walking/cycling for a trip.
##
## A multinomial logit over generalized minutes (time plus money at a value of time).
## The baseline is a sparse bus (every 30 minutes, 8 minutes' walk to a stop) that
## exists everywhere; drawn lines (TransitNetwork) replace it where they are quicker.
## Calibrated so the car share stays within 8 points of the previous fixed curve,
## clamp(0.20 + 0.035 * km, 0.20, 0.90), while a frequent bus line raises transit
## use by about half and a metro roughly triples it on 8-15 km trips.

const CAR = 0
const TRANSIT = 1
const ACTIVE = 2 # walking or cycling
const MODE_NAMES = ["Car", "Transit", "Walk/bike"]

const VALUE_OF_TIME_PER_MINUTE = 0.30 # dollars
const SENSITIVITY = 0.035 # utility per generalized minute
const TRANSIT_CONSTANT = -0.05
const ACTIVE_CONSTANT = 0.8

## Effective speed over straight-line distance, including detours and traffic.
const CAR_SPEED_KMH = 30.0
const CAR_TERMINAL_MINUTES = 6.3 # getting to the car, parking and walking to the door
const CAR_COST_PER_KM = 0.15

const TRANSIT_ACCESS_MINUTES = 8.0
const BASELINE_TRANSIT_WAIT_MINUTES = 15.0 # half of a 30-minute baseline headway
const TRANSIT_SPEED_KMH = 16.0
const TRANSIT_FARE = 2.5

const WALK_SPEED_KMH = 4.8
const BIKE_SPEED_KMH = 15.0
const BIKE_SETUP_MINUTES = 3.0
const ACTIVE_FATIGUE_KM = 15.7


## In-motion minutes per mode (car, transit, active). Pass network car minutes
## when known; otherwise a straight-line estimate is used.
static func mode_minutes(distance_km: float, car_minutes: float = -1.0, transit_level: float = 1.0) -> Vector3:
	var car: float = car_minutes if car_minutes > 0.0 else CAR_TERMINAL_MINUTES + distance_km / CAR_SPEED_KMH * 60.0
	var transit: float = INF
	if transit_level > 0.0:
		# Better service means more frequent vehicles and closer stops.
		transit = TRANSIT_ACCESS_MINUTES / sqrt(transit_level) + BASELINE_TRANSIT_WAIT_MINUTES / transit_level + distance_km / TRANSIT_SPEED_KMH * 60.0
	var active: float = minf(distance_km / WALK_SPEED_KMH * 60.0, BIKE_SETUP_MINUTES + distance_km / BIKE_SPEED_KMH * 60.0)
	return Vector3(car, transit, active)


## Share of trips by car, transit and walk/bike; components sum to 1.
## transit_level scales baseline service frequency and stop density (1 = baseline
## bus, 0 = no service). line_minutes is the door-to-door time by a drawn line
## (TransitNetwork); riders take whichever transit option is quicker.
static func shares(distance_km: float, parking_fee: float = 0.0, transit_level: float = 1.0, car_minutes: float = -1.0, line_minutes: float = INF) -> Vector3:
	var minutes: Vector3 = mode_minutes(distance_km, car_minutes, transit_level)
	minutes.y = minf(minutes.y, line_minutes)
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


static func car_share(distance_km: float, parking_fee: float = 0.0, transit_level: float = 1.0, line_minutes: float = INF) -> float:
	return shares(distance_km, parking_fee, transit_level, -1.0, line_minutes).x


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
