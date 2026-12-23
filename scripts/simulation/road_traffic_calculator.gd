extends RefCounted
## Travel times between neighbourhoods over the day, as the traffic made them.

const Routing = preload("res://scripts/cs/sim/Routing.cs")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")


static func generalized_travel_times(region, flow_profile, traffic_profile) -> Array[PackedFloat32Array]:
	var free_times: Array = RoadGraph.route_pairs(region, RoadGraph.free_flow_costs(region), [], false)["times"]
	var result: Array[PackedFloat32Array] = []
	result.assign(Routing.new().WeightedTimes(flow_profile.hourly_od, traffic_profile.hourly_pair_times, free_times, RoadGraph.LOCAL_ACCESS_MINUTES))
	return result
