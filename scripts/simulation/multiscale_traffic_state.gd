extends RefCounted

var unix_seconds: int = 0
var day_key: int = -1
var next_bin: int = 0
var first_recorded_bin: int = 0
var link_ids: PackedInt32Array = PackedInt32Array()
var queues: PackedVector2Array = PackedVector2Array()
var last_arrivals: PackedVector2Array = PackedVector2Array()
var last_served: PackedVector2Array = PackedVector2Array()
var last_speed_kmh: PackedVector2Array = PackedVector2Array()
var profile
var cached_hour: int = -1
## An hour whose summary (_finish_hour) is still owed: the game defers it from
## the step that ends the hour to a frame between steps.
var pending_finish_hour: int = -1
var cached_mode: int = -1
var cached_links: PackedVector2Array = PackedVector2Array()
var cached_revenue: Dictionary = {}
var paths_by_mode: Dictionary = {}
var link_capacity_hr: PackedFloat32Array = PackedFloat32Array()
var link_from_nodes: PackedInt32Array = PackedInt32Array()
var link_to_nodes: PackedInt32Array = PackedInt32Array()
var free_link_costs: PackedVector2Array = PackedVector2Array()
var free_pair_times: Array = []
var junction_capacity_hr: PackedFloat32Array = PackedFloat32Array()
var driving_costs: PackedVector2Array = PackedVector2Array() # minutes per link without a stop
var junction_waits: Dictionary = {} # JunctionDelays.survey
## Car trips per hour between neighborhoods (24 matrices).
var hourly_demand: Array = []
## City routed per neighborhood (SimLayers); -1 routes every city through its gateway.
var focus_city_id: int = -1
var layers: Dictionary = {}
## hour -> demand aggregated into the current layers
var layer_demand: Dictionary = {}
var hourly_fiscal_base: Array[Dictionary] = []
var departed_trips: float = 0.0
var served_cars: float = 0.0
var estimated: bool = false
var has_live_sample: bool = false
var local_districts: Dictionary = {}
var local_clock: int = 0
## Stepped on a worker (SimRunner): due policies are left to the game, and
## revenue is kept in revenue_sink (area id -> [sales, fees]) for the game to
## credit, so the worker never writes the region's areas.
var threaded: bool = false
## An hour's edge in pieces (MultiScaleTraffic.prepare_step): the last hour's
## summary and the new hour's link demand, part done.
var finish_job: Dictionary = {}
var build_job: Dictionary = {}
var link_step = null # the C# step of the main roads (MultiScaleTraffic._link_step)
var link_step_sent: Dictionary = {} # what it returned last, so it keeps it
var revenue_sink: Dictionary = {}


func queued_cars() -> float:
	var result := 0.0
	for lane in queues:
		result += lane.x + lane.y
	for district in local_districts.values():
		result += district["queued"]
	return result


func visual_link(index: int) -> Dictionary:
	if index < 0 or index >= queues.size():
		return {}
	return {"arrival_vehicles_per_hour": last_arrivals[index], "served_vehicles_per_hour": last_served[index], "queue_vehicles": queues[index], "speed_kmh": last_speed_kmh[index], "estimated": estimated}
