extends SceneTree

const Network = preload("res://scripts/simulation/road_network_generator.gd")
const Graph = preload("res://scripts/simulation/road_graph.gd")
const Route = preload("res://scripts/simulation/road_route_builder.gd")
const Topology = preload("res://scripts/simulation/road_topology.gd")
const RegionalRoutes = preload("res://scripts/simulation/regional_route_plan.gd")
var errors: Array[String] = []
const Setup = preload("res://scripts/simulation/region_setup.gd")

func _initialize() -> void:
	var seeds := [1729, 3819, 7601356]
	var sizes := [256, 768]
	for arg in OS.get_cmdline_user_args():
		if arg=="--matrix": sizes=[32,256,768]
		if arg.begins_with("seed="): seeds = [int(arg.substr(5))]
		if arg.begins_with("cities="): sizes = [int(arg.substr(7))]
	for cities in sizes:
		for seed_value in seeds:
			var started := Time.get_ticks_msec()
			var region
			if OS.get_cmdline_user_args().has("--roads-only"):
				var generator=preload("res://scripts/simulation/region_generator.gd")
				region=generator.generate_region(seed_value) if cities==32 else generator.generate_large_region(seed_value,cities)
				Network.generate(region)
				preload("res://scripts/simulation/accessibility_calculator.gd").recalculate(region)
			else: region=Setup.build(seed_value,cities,0.10).region
			_check(region.validation_errors().is_empty(),"region validation failed: %s" % region.validation_errors())
			var totals := {}
			var topology:=Topology.audit(region,true)
			var quality:=RegionalRoutes.audit(region)
			var coverage:=_coverage(region)
			_check(coverage.p95_km<=Network.COUNTRYSIDE_SPACING_KM*1.5,"rural lowland coverage became too sparse")
			print("CORRIDOR_AUDIT ",JSON.stringify(quality))
			if OS.get_cmdline_user_args().has("--inspect-shared"):
				for link in region.road_links:
					for interval in RegionalRoutes.shared_intervals(region,link.points,link.road_class,link.id,link):
						if link.managed_neighborhood_id>=0: continue
						var piece:Dictionary=interval.pieces[0]
						var run:Dictionary=interval.pieces[-1]
						var prefix:=Topology.fragment(region,link,0,interval.first,link.points[0],Topology.sample(piece.link.points,piece.entry).point)
						var suffix:=Topology.fragment(region,link,interval.last,link.length_km,Topology.sample(run.link.points,run.exit).point,link.points[-1])
						print("SHARED_DETAIL ",JSON.stringify({"id":link.id,"class":link.road_class,"km":link.length_km,"from":link.points[0],"to":link.points[-1],"first":interval.first,"last":interval.last,"target":piece.link.id,"target_class":piece.link.road_class,"entry":piece.entry,"exit":run.exit,"prefix":not prefix.is_empty(),"suffix":not suffix.is_empty(),"junctions":link.junctions,"protected":RegionalRoutes._protected_service(region,link,interval)}))
						var cleanup=preload("res://scripts/simulation/regional_road_cleanup.gd")
						var first_join:=RegionalRoutes._anchor(region,piece.link,piece.entry)
						var last_join:=RegionalRoutes._anchor(region,run.link,run.exit)
						var fixed_prefix:Dictionary=cleanup.fragment(region,link,0,interval.first,link.points[0],first_join.point,piece.link)
						var fixed_suffix:Dictionary=cleanup.fragment(region,link,interval.last,link.length_km,last_join.point,link.points[-1],run.link)
						print("SHARED_CONNECTORS ",JSON.stringify({"id":link.id,"prefix":not fixed_prefix.is_empty(),"suffix":not fixed_suffix.is_empty(),"entry":first_join.station,"exit":last_join.station,"runs":RegionalRoutes.consolidation_runs(region,link).map(func(item):return {"first":item.first,"last":item.last,"entry":item.entry,"exit":item.exit,"gap":item.max_gap})}))
			print("TOPOLOGY_AUDIT ",topology)
			for id in topology.attachments:
				for link in region.road_links:
					if link.id!=id: continue
					print("Attachment ",id," endpoints ",link.points[0].distance_to(region.road_nodes[link.from_node_id].position_km),"/",link.points[-1].distance_to(region.road_nodes[link.to_node_id].position_km))
					for junction in link.junctions:
						var gap:float=Topology.sample(link.points,junction.station_km).point.distance_to(region.road_nodes[junction.node_id].position_km)
						if gap>Topology.EPS: print(" interior ",junction," gap ",gap)
			for id in topology.dead_ends: print("Dead end ",id," ",Topology.node_approaches(region,id).map(func(a):return [a.link.id,a.link.road_class,a.link.length_km]))
			_check(topology.dead_ends.is_empty(),"generated rural dead ends")
			_check(topology.kinks.is_empty(),"discontinuous two-arm joins")
			_check(topology.attachments.is_empty(),"road geometry detached from nodes")
			for neighborhood in region.neighborhoods:
				if neighborhood.initially_developed:
					_check(region.neighborhood_development_connected[neighborhood.id]!=0,"disconnected developed district %d" % neighborhood.id)
			for link in region.road_links:
				var key: String = link.road_class
				if not totals.has(key): totals[key] = {"count": 0, "km": 0.0}
				totals[key].count += 1
				totals[key].km += link.length_km
			var components := Network._road_components(Graph.adjacency(region))
			var component := -1
			_check(region.road_links.any(func(link):return link.road_class=="Highway"),"generated state has no highway backbone")
			for city_id in region.starting_city_ids:
				var hub: int = region.city_hub_node_ids[city_id]
				if component < 0: component = components[hub]
				_check(component == components[hub], "disconnected starting city %d, seed %d/%d" % [city_id,seed_value,cities])
				var access: int = region.city_highway_access_node_ids[city_id]
				_check(access >= 0 and components[access] == component,"missing reachable highway access, seed %d/%d" % [seed_value,cities])
			for link in region.road_links:
				if link.road_class != "Highway": continue
				_check(components[link.from_node_id] == component,"disconnected highway component")
				_check(link.trunk_route_id >= 0 and link.map_major,"missing trunk identity or overview importance")
				_check(Route.significant_curve_radius(link.points) >= 1.99,"highway curvature below minimum")
				var tunnel_km := 0.0
				for span in link.terrain_spans:
					if span.kind == "Tunnel":
						tunnel_km += span.length_km
						_check(span.length_km <= 3.05,"tunnel exceeds exceptional length")
				_check(tunnel_km <= link.length_km * .05,"too much of highway in tunnels")
				for i in range(1,link.points.size()):
					var grade: float = absf(link.elevation_profile_m[i]-link.elevation_profile_m[i-1])/maxf(.001,link.points[i].distance_to(link.points[i-1])*1000.0)
					_check(grade <= .0601,"highway grade exceeds six percent")
			print("NETWORK_METRICS ", JSON.stringify({"seed":seed_value,"cities":cities,"ms":Time.get_ticks_msec()-started,"roads":totals,"coverage":coverage,"sharing":Network.route_plan_stats,"shared_candidates":quality.shared_corridors.size(),"hooks":quality.backtracking.size()}))
	print("Network invariants: ", "PASS" if errors.is_empty() else errors)
	quit(0 if errors.is_empty() else 1)

func _check(ok: bool, message: String) -> void:
	if not ok and not errors.has(message): errors.append(message)


func _coverage(region) -> Dictionary:
	var samples:=PackedVector2Array()
	for link in region.road_links:
		if link.managed_neighborhood_id>=0: continue
		var query:=Topology.PathQuery.new(link.points)
		for i in range(ceili(link.length_km/2.0)+1): samples.append(query.sample_at(minf(link.length_km,i*2.0)).point)
	var bounds:Rect2=region.jurisdictions[0].bounds_km
	var distances:Array[float]=[]
	for y in range(floori(bounds.position.y/30),ceili(bounds.end.y/30)):
		for x in range(floori(bounds.position.x/30),ceili(bounds.end.x/30)):
			var point:Vector2=(Vector2(x,y)+Vector2(.5,.5))*30.0
			if not region.jurisdictions[0].contains_point(point) or region.terrain.water_at(point) or region.terrain.slope_at(point)>.13 or region.terrain.elevation_at(point)>1000: continue
			var distance:=INF
			for sample in samples: distance=minf(distance,point.distance_squared_to(sample))
			distances.append(sqrt(distance))
	distances.sort()
	return {"samples":distances.size(),"p95_km":distances[floori((distances.size()-1)*.95)],"max_km":distances[-1]}
