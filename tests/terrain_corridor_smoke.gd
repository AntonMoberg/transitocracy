extends SceneTree
const Planner = preload("res://scripts/simulation/terrain_route_planner.gd")
const Route = preload("res://scripts/simulation/road_route_builder.gd")
class Area:
	var bounds_km := Rect2(0,0,240,120)
	var polygon_km:=PackedVector2Array([Vector2.ZERO,Vector2(240,0),Vector2(240,120),Vector2(0,120)])
	func contains_point(p: Vector2) -> bool: return bounds_km.has_point(p)
class Terrain:
	var barrier := false
	func elevation_at(p: Vector2) -> float:
		return 100.0 + 1400.0 * exp(-pow((p.x-120.0)/12.0,2)) * (1.0-exp(-pow((p.y-24.0)/16.0,2)))
	func slope_at(p: Vector2) -> float:
		return Vector2(elevation_at(p+Vector2(.1,0))-elevation_at(p-Vector2(.1,0)),elevation_at(p+Vector2(0,.1))-elevation_at(p-Vector2(0,.1))).length()/200.0
	func water_at(p: Vector2) -> bool: return barrier and p.x > 108.0 and p.x < 132.0
class NarrowRidge:
	func elevation_at(p: Vector2) -> float: return 100.0 + 200.0 * exp(-pow((p.x-120.0)/0.5,2))
	func slope_at(_p: Vector2) -> float: return 0.0
	func water_at(_p: Vector2) -> bool: return false
class BayArea:
	var bounds_km:=Rect2(0,0,240,120)
	var polygon_km:=PackedVector2Array([Vector2.ZERO,Vector2(104,0),Vector2(116,28),Vector2(128,0),Vector2(240,0),Vector2(240,120),Vector2(0,120)])
	func contains_point(point:Vector2) -> bool: return Geometry2D.is_point_in_polygon(point,polygon_km)
class FlatTerrain:
	func elevation_at(_point:Vector2) -> float: return 100.0
	func slope_at(_point:Vector2) -> float: return 0.0
	func water_at(_point:Vector2) -> bool: return false
class Region:
	var jurisdictions := [Area.new()]
	var terrain = Terrain.new()
var errors: Array[String] = []
func _initialize() -> void:
	var region := Region.new()
	var macro := Planner.new(region,8.0)
	var trace: Dictionary = macro.plan_corridor(Vector2(16,80),Vector2(224,80))
	_check(not trace.is_empty(), "surface pass must be discoverable")
	if not trace.is_empty():
		var crosses_pass := false
		for p in trace.points:
			if absf(p.x-120)<9 and p.y < 42: crosses_pass = true
		_check(crosses_pass,"corridor must seek the saddle instead of crossing the ridge")
		var detail := Planner.new(region,4.0)
		var alignment := detail.align_corridor(trace.points)
		_check(not alignment.is_empty(),"macro corridor must refine into a valid highway")
		if not alignment.is_empty():
			_check(Route.significant_curve_radius(alignment.points)>=2.0,"pass curves must retain highway radius")
			for i in range(1,alignment.points.size()):
				var grade: float = absf(alignment.elevations_m[i]-alignment.elevations_m[i-1])/maxf(.001,alignment.points[i].distance_to(alignment.points[i-1])*1000.0)
				_check(grade<=.0601,"surface pass exceeds highway grade")
			for span in alignment.terrain_spans: _check(span.kind!="Tunnel","a feasible surface pass must not tunnel")
		var repeat: Dictionary = macro.plan_corridor(Vector2(16,80),Vector2(224,80))
		_check(repeat.points == trace.points,"corridor selection must be deterministic")
	region.terrain.barrier = true
	var blocked := Planner.new(region,8.0)
	_check(blocked.plan_corridor(Vector2(16,80),Vector2(224,80)).is_empty(),"impossible water barrier must not gain a straight fallback")
	var bay_region:=Region.new()
	bay_region.jurisdictions=[BayArea.new()]
	bay_region.terrain=FlatTerrain.new()
	var coast_planner:=Planner.new(bay_region,8.0)
	_check(bay_region.jurisdictions[0].contains_point(Vector2(112,24)) and bay_region.jurisdictions[0].contains_point(Vector2(120,24)),"bay fixture must have two dry grid endpoints")
	_check(coast_planner._travel_cost(Vector2i(14,3),Vector2i(15,3),0,.06)==INF,"search must reject an edge crossing a bay despite two dry endpoints")
	var coastal_trace:=coast_planner.plan_corridor(Vector2(16,24),Vector2(224,24))
	_check(not coastal_trace.is_empty(),"highway guide must find the inland route around a bay")
	if not coastal_trace.is_empty():
		for i in range(1,coastal_trace.points.size()):
			_check(Planner.Geography.segment_on_land(bay_region.jurisdictions[0].polygon_km,coastal_trace.points[i-1],coastal_trace.points[i]),"coastal search must not cut across the sea between dry grid cells")
		_check(not Planner.new(bay_region,4.0).align_corridor(coastal_trace.points).is_empty(),"inland coastal guide must refine into a valid highway")
	# Reusing a planner across classes must not reuse a permissive grade cost.
	var reused := Planner.new(Region.new(),4.0)
	reused.route(Vector2(80,80),Vector2(160,80),"Collector",Vector2.ZERO,Vector2.ZERO,false)
	var highway: Dictionary = reused.route(Vector2(80,80),Vector2(160,80),"Highway",Vector2.ZERO,Vector2.ZERO,false)
	var fresh := Planner.new(reused.region,4.0)
	_check(highway == fresh.route(Vector2(80,80),Vector2(160,80),"Highway",Vector2.ZERO,Vector2.ZERO,false),"route result must not depend on previous road class")
	var unbounded:=Planner.new(reused.region,4.0)
	unbounded.use_tunnel_cost_bound=false
	_check(highway==unbounded.route(Vector2(80,80),Vector2(160,80),"Highway",Vector2.ZERO,Vector2.ZERO,false),"cost bound must preserve mountain route results")
	# A lazily retained fine planner must see later policy changes as well.
	reused.fine_planner=Planner.new(reused.region,1.0)
	reused.set_avoidance(PackedFloat32Array([3.0]),Vector2i.ZERO,1000.0,Vector2i.ONE)
	_check(reused.fine_planner._avoid_at(Vector2(80,80))==3.0,"fine routing must receive updated avoidance policies")
	reused.set_avoidance(PackedFloat32Array(),Vector2i.ZERO,4.0,Vector2i.ZERO)
	_check(reused.fine_planner._avoid_at(Vector2(80,80))==0.0,"clearing avoidance must clear retained fine routing too")
	var tunnel_region := Region.new()
	tunnel_region.terrain = NarrowRidge.new()
	var tunneling := Planner.new(tunnel_region,1.0)
	tunneling.generated_highway = true
	tunneling.tunnel_limit_km = 3.0
	_check(tunneling._tunnel_cost(Vector2i(119,60),Vector2i(121,60),.04) < INF,"short tunnel with valid cover must be feasible")
	var tunnel_fresh:=Planner.new(tunnel_region,1.0)
	for grade_limit in [.01,.04,.06]:
		_check(tunneling._tunnel_cost(Vector2i(119,60),Vector2i(121,60),grade_limit)==tunnel_fresh._tunnel_cost(Vector2i(119,60),Vector2i(121,60),grade_limit),"retained tunnel measurements must preserve grade decisions")
	var line := PackedVector2Array()
	for x in range(32,449): line.append(Vector2(x*.5,60))
	var short_tunnel := tunneling._profile(line,"Highway",[{"from":Vector2(119,60),"to":Vector2(121,60)}])
	var profile_only:=Planner.new(tunnel_region,1.0)
	_check(profile_only.cell_filled.is_empty() and profile_only.edge_costs.is_empty(),"unused planners must not allocate terrain search grids")
	profile_only._profile(line,"Collector",[])
	_check(profile_only.cell_filled.is_empty() and profile_only.edge_costs.is_empty(),"geometry validation must not allocate terrain search grids")
	_check(not short_tunnel.is_empty(),"exceptional short tunnel must pass final profile validation")
	_check(tunneling._profile(line,"Highway",[{"from":Vector2(112,60),"to":Vector2(128,60)}]).is_empty(),"long tunnel must fail final profile validation")
	print("Terrain corridors: ", "PASS" if errors.is_empty() else errors)
	quit(0 if errors.is_empty() else 1)
func _check(ok: bool, message: String) -> void:
	if not ok and not errors.has(message): errors.append(message)
