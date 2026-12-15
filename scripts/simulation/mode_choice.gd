extends RefCounted
## How people choose between car, transit and walking/cycling for a trip.
##
## A multinomial logit over generalized minutes (time plus money at a value of time).
## There is no transit until the player builds it: riders come only from drawn
## lines (TransitNetwork) that serve both ends of a trip. Calibrated to a
## car-dependent town: without transit about four in five trips are driven and
## the rest walked or cycled; a good line takes about a fifth of the trips it serves.
## Driving takes what the road network says (car_minutes), waits at signs and
## lights included.

const CAR = 0
const TRANSIT = 1
const ACTIVE = 2 # walking or cycling
const MODE_NAMES = ["Car", "Transit", "Walk/bike"]

const VALUE_OF_TIME_PER_MINUTE = 0.30 # dollars
const SENSITIVITY = 0.035 # utility per generalized minute
const TRANSIT_CONSTANT = -0.3
const ACTIVE_CONSTANT = -1.6

## Effective speed over straight-line distance, including detours and traffic.
const CAR_SPEED_KMH = 30.0
const CAR_TERMINAL_MINUTES = 4.0 # getting to the car, parking and walking to the door
const PARKING_MINUTES = 3.0 # on top of network times: to the car, parking, to the door
const CAR_COST_PER_KM = 0.15

## People in a car, by what the trip is for.
const PER_CAR_WORK = 1.2
const PER_CAR_SHOPPING = 1.5
const PER_CAR_SOCIAL = 1.8
## Cars on the road for each one a resident drives: delivery vans, trades, trucks.
const WITH_VANS = 1.2

const TRANSIT_FARE = 2.5

const WALK_SPEED_KMH = 4.8
const BIKE_SPEED_KMH = 15.0
const BIKE_SETUP_MINUTES = 3.0
const ACTIVE_FATIGUE_KM = 15.7


## Door-to-door minutes by car over the roads as they are, or -1 if unknown.
static func car_minutes(region, origin: int, destination: int) -> float:
	if origin == destination or origin >= region.travel_times.size() or destination >= region.travel_times[origin].size():
		return -1.0
	var minutes: float = region.travel_times[origin][destination]
	return minutes + PARKING_MINUTES if minutes < 100000.0 else -1.0


## Door-to-door minutes per mode (car, transit, active). Pass network car minutes
## when known; otherwise a straight-line estimate is used. line_minutes is the
## time by the best drawn line (INF: none).
static func mode_minutes(distance_km: float, by_car: float = -1.0, line_minutes: float = INF) -> Vector3:
	var car: float = by_car if by_car > 0.0 else CAR_TERMINAL_MINUTES + distance_km / CAR_SPEED_KMH * 60.0
	var active: float = minf(distance_km / WALK_SPEED_KMH * 60.0, BIKE_SETUP_MINUTES + distance_km / BIKE_SPEED_KMH * 60.0)
	return Vector3(car, line_minutes, active)


## Share of trips by car, transit and walk/bike; components sum to 1.
static func shares(distance_km: float, parking_fee: float = 0.0, line_minutes: float = INF, by_car: float = -1.0) -> Vector3:
	var minutes: Vector3 = mode_minutes(distance_km, by_car, line_minutes)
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


static func car_share(distance_km: float, parking_fee: float = 0.0, line_minutes: float = INF, by_car: float = -1.0) -> float:
	return shares(distance_km, parking_fee, line_minutes, by_car).x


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
