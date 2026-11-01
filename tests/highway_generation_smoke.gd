extends SceneTree

const Generator=preload("res://scripts/simulation/region_generator.gd")
const Network=preload("res://scripts/simulation/road_network_generator.gd")
const Topology=preload("res://scripts/simulation/road_topology.gd")
var errors:Array[String]=[]

func _initialize() -> void:
	var seed_value:=8353461
	var cities:=256
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("seed="): seed_value=int(argument.trim_prefix("seed="))
		if argument.begins_with("cities="): cities=int(argument.trim_prefix("cities="))
	var region=Generator.generate_large_region(seed_value,cities) if cities!=32 else Generator.generate_region(seed_value)
	errors.append_array(region.generation_errors)
	if not errors.is_empty(): _finish(); return
	Network._build_city_streets(region)
	var sites:Array[Dictionary]=Network._sites(region)
	Network._build_highways(region,Network.Planner.new(region),sites)
	var highways:Array=region.road_links.filter(func(link):return link.road_class=="Highway")
	_check(not highways.is_empty(),"seed %d/%d must generate a highway backbone" % [seed_value,cities])
	for link in highways:
		_check(link.trunk_route_id>=0 and link.map_major,"highway must retain trunk identity and visibility")
		_check(Topology.Route.significant_curve_radius(link.points)>=1.99,"highway curves must retain their minimum radius")
		_check(Network._clears_development(region,link.points),"highway must stay outside developed streets")
		for i in range(1,link.points.size()):
			var grade:float=absf(link.elevation_profile_m[i]-link.elevation_profile_m[i-1])/maxf(.001,link.points[i].distance_to(link.points[i-1])*1000.0)
			_check(grade<=.0601,"highway grade must remain within six percent")
		var tunnel_km:=0.0
		for span in link.terrain_spans:
			if span.kind=="Tunnel":
				tunnel_km+=span.length_km
				_check(span.length_km<=3.05,"highway tunnels must remain short")
		_check(tunnel_km<=link.length_km*.05,"highway must not tunnel through a mountain range")
	print("Highway backbone seed %d/%d: %d links" % [seed_value,cities,highways.size()])
	_finish()

func _check(ok:bool,message:String) -> void:
	if not ok and not errors.has(message): errors.append(message)

func _finish() -> void:
	print("Highway generation: ","PASS" if errors.is_empty() else errors)
	quit(0 if errors.is_empty() else 1)
