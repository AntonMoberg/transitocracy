extends RefCounted
## How many people are out walking and cycling in a city in an hour of the day,
## by neighborhood: the trips people walk or cycle (ModeChoice, as everywhere),
## the walk to and from transit, and between a parked car and the door. Trips an
## hour times the hours each takes is how many are on their way at any moment.

const ModeChoice = preload("res://scripts/simulation/mode_choice.gd")
const TripChoices = preload("res://scripts/simulation/trip_choices.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")

## ModeChoice has one mode for both; by the minutes each takes, with a
## preference for walking (few people cycle in a car town).
const BIKE_DISLIKE := 1.5
const PER_MINUTE := 0.15
const TRANSIT_WALK_MINUTES := 3.5 # at each end of a transit trip
const PARKING_WALK_MINUTES := 0.75 # at each end of a car trip

var city_id := -1
var hour := -1
var ids: Array = []
var walking := PackedFloat32Array() # by place in `ids`: people out at any moment
var cycling := PackedFloat32Array()
var next_origin := 0
var fees := PackedFloat32Array()
var _walking := PackedFloat32Array()
var _cycling := PackedFloat32Array()


## Of those who walk or cycle `distance_km`, the share on foot.
static func on_foot(distance_km: float) -> float:
	var walk: float = distance_km / ModeChoice.WALK_SPEED_KMH * 60.0
	var bike: float = ModeChoice.BIKE_SETUP_MINUTES + distance_km / ModeChoice.BIKE_SPEED_KMH * 60.0
	return 1.0 / (1.0 + exp((walk - bike) * PER_MINUTE - BIKE_DISLIKE))


## Work on the count for an hour within a time budget; true when it is ready.
## The last one stands meanwhile.
func update(region, flow_profile, new_city: int, new_hour: int, budget_usec: int = 2000000000) -> bool:
	if flow_profile == null or new_hour >= flow_profile.hourly_od.size():
		return false
	if new_city != city_id or new_hour != hour or next_origin < 0 and ids.size() != region.cities[new_city].neighborhood_ids.size():
		if new_city != city_id:
			walking = PackedFloat32Array()
			cycling = PackedFloat32Array()
		city_id = new_city
		hour = new_hour
		ids = region.cities[city_id].neighborhood_ids.duplicate()
		next_origin = 0
		fees = ModeChoice.parking_fees_by_neighborhood(region)
		_walking = PackedFloat32Array()
		_walking.resize(ids.size())
		_cycling = _walking.duplicate()
	var deadline: int = Time.get_ticks_usec() + budget_usec
	while next_origin >= 0:
		_count(region, flow_profile, next_origin)
		next_origin += 1
		if next_origin >= ids.size():
			next_origin = -1
			walking = _walking
			cycling = _cycling
		elif Time.get_ticks_usec() > deadline:
			return false
	return true


func _count(region, flow_profile, from: int) -> void:
	var service = TransitNetwork.service(region)
	var origin: int = ids[from]
	var trips: PackedFloat32Array = flow_profile.hourly_od[hour][origin]
	for to in range(ids.size()):
		var destination: int = ids[to]
		if destination >= trips.size() or trips[destination] <= 0.0:
			continue
		var distance: float = maxf(TripChoices.SAME_PLACE_KM, region.neighborhoods[origin].position_km.distance_to(region.neighborhoods[destination].position_km))
		var line: float = service.best(origin, destination).x if not service.is_empty() else INF
		var split: Vector3 = ModeChoice.shares(distance, fees[destination], line, ModeChoice.car_minutes(region, origin, destination))
		var per_hour: float = trips[destination] / 60.0
		var foot: float = on_foot(distance)
		# On the way they are in the districts between, about evenly.
		_along(region, from, to, per_hour * split.z * foot * distance / ModeChoice.WALK_SPEED_KMH * 60.0, _walking)
		_along(region, from, to, per_hour * split.z * (1.0 - foot) * distance / ModeChoice.BIKE_SPEED_KMH * 60.0, _cycling)
		var ends: float = per_hour * (split.y * TRANSIT_WALK_MINUTES + split.x * PARKING_WALK_MINUTES)
		_walking[from] += ends
		_walking[to] += ends


func _along(region, from: int, to: int, people: float, into: PackedFloat32Array) -> void:
	if from == to:
		into[from] += people
		return
	var a: Vector2 = region.neighborhoods[ids[from]].position_km
	var b: Vector2 = region.neighborhoods[ids[to]].position_km
	into[from] += people * 0.25
	into[to] += people * 0.25
	for t in [0.33, 0.67]:
		var at: Vector2 = a.lerp(b, t)
		var nearest := from
		var best := INF
		for index in range(ids.size()):
			var distance: float = at.distance_squared_to(region.neighborhoods[ids[index]].position_km)
			if distance < best:
				best = distance
				nearest = index
		into[nearest] += people * 0.25
