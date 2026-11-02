extends SceneTree
const Plans=preload("res://scripts/simulation/regional_route_plan.gd")
const Generator=preload("res://scripts/simulation/road_network_generator.gd")
const Topology=preload("res://scripts/simulation/road_topology.gd")
const Region=preload("res://scripts/simulation/region_data.gd")
const Jurisdiction=preload("res://scripts/simulation/jurisdiction_data.gd")
const NodeData=preload("res://scripts/simulation/road_node_data.gd")
const Roads=preload("res://scripts/simulation/road_link_data.gd")
const Graph=preload("res://scripts/simulation/road_graph.gd")
const Cleanup=preload("res://scripts/simulation/regional_road_cleanup.gd")
class FlatTerrain:
	func water_at(_point:Vector2) -> bool: return false
	func slope_at(_point:Vector2) -> float: return 0.0
class RetryPlanner:
	var route_calls:=0
	func align_corridor(_guide:PackedVector2Array) -> Dictionary: return {}
	func route(first:Vector2,last:Vector2,_road_class:String,_incoming:Vector2,_outgoing:Vector2,_fine:bool,_long:bool) -> Dictionary:
		route_calls+=1
		return {"points":PackedVector2Array([first,last]),"elevations_m":PackedFloat32Array([100,100]),"terrain_spans":[],"length_km":first.distance_to(last)}
var errors:Array[String]=[]

func _initialize() -> void:
	var region=_region()
	for x in [0,2,4,6]: _node(region,Vector2(x,0))
	for i in range(3): _link(region,i,i+1,Roads.HIGHWAY)
	var path:=PackedVector2Array([Vector2(0,.04),Vector2(6,.04)])
	var intervals:=Plans.shared_intervals(region,path,Roads.ARTERIAL)
	_check(intervals.size()==1 and intervals[0].pieces.size()==3,"shared corridor must continue across physical link boundaries")
	var first:=_node(region,path[0])
	var last:=_node(region,path[-1])
	var before:int=region.road_nodes.size()
	var packet:=Topology.alignment(region,path,Roads.ARTERIAL)
	var plan:=Plans.prepare(region,first,last,Roads.ARTERIAL,packet)
	_check(region.road_nodes.size()==before and region.road_links.size()==3,"preparing reuse must leave accepted graph untouched")
	_check(not plan.reused.is_empty(),"regional intent must reuse the existing highway")
	Generator._install(region,first,last,Roads.ARTERIAL,packet)
	_check(region.road_links.size()==5,"shared road must add only its two short access branches")
	_check(Generator._nodes_reachable(region,first)[last]!=0,"reused corridor must physically connect both required endpoints")
	_check(Generator._existing_route_km(region,first,last,8.0)<8.0,"an existing through journey must satisfy later historical route intents")
	_check(Topology.audit(region).attachments.is_empty(),"reused junctions must lie exactly on accepted geometry")
	var signature:Array=region.road_links.slice(0,3).map(func(link):return link.points)
	_check(signature==[PackedVector2Array([Vector2(0,0),Vector2(2,0)]),PackedVector2Array([Vector2(2,0),Vector2(4,0)]),PackedVector2Array([Vector2(4,0),Vector2(6,0)])],"adding access must preserve the dominant through alignment")
	# A 700 m repeat used to fall below the 5 km broad-corridor threshold.
	region=_region()
	_node(region,Vector2.ZERO)
	_node(region,Vector2(3,0))
	_link(region,0,1,Roads.ARTERIAL)
	path=PackedVector2Array([Vector2(0,.01),Vector2(.7,.01),Vector2(2,2)])
	_check(not Plans.shared_intervals(region,path,Roads.COLLECTOR).is_empty(),"short parallel approach must be recognized")
	# Proximity alone must not merge distinct local access or a grade-separated road.
	region.road_links[0].managed_neighborhood_id=0
	_check(Plans.shared_intervals(region,path,Roads.COLLECTOR).is_empty(),"managed local frontage must remain independent")
	region.road_links[0].managed_neighborhood_id=-1
	region.road_links[0].terrain_spans.assign([{"kind":"Bridge","from":Vector2.ZERO,"to":Vector2(3,0),"points":PackedVector2Array([Vector2.ZERO,Vector2(3,0)])}])
	_check(Plans.shared_intervals(region,PackedVector2Array([Vector2.ZERO,Vector2(3,0)]),Roads.COLLECTOR).is_empty(),"grade-separated span must not become a surface merge")
	region.road_links[0].terrain_spans.clear()
	_check(Plans.shared_intervals(region,PackedVector2Array([Vector2(0,.8),Vector2(1,.8)]),Roads.COLLECTOR).is_empty(),"a nearby but distinct short corridor must not be merged")
	var first_gate:Dictionary={"point":Vector2(6,0),"tangent":Vector2.RIGHT}
	var last_gate:Dictionary={"point":Vector2(14,0),"tangent":Vector2.LEFT}
	var guide:=Generator._trim_regional_guide(PackedVector2Array([Vector2.ZERO,Vector2(4,0),Vector2(8,0),Vector2(12,0),Vector2(16,0),Vector2(20,0)]),first_gate,last_gate)
	_check(guide==PackedVector2Array([Vector2(6,0),Vector2(8,0),Vector2(12,0),Vector2(14,0)]),"city approaches must discard guide anchors swallowed by enlarged city footprints")
	region=_region()
	for point in [Vector2(-8,0),Vector2.ZERO,Vector2(8,5),Vector2(0,-5)]: _node(region,point)
	_link(region,0,1,Roads.ARTERIAL)
	_link(region,1,2,Roads.ARTERIAL)
	_link(region,1,3,Roads.COLLECTOR)
	var joint:Vector2=region.road_nodes[1].position_km
	var branch:PackedVector2Array=region.road_links[2].points.duplicate()
	_check(Plans.refine_through_junctions(region)==1,"dominant arterial arms must flow through a feeder intersection")
	_check(Topology.join_error(Topology.approaches(region)[1].slice(0,2))<1.0,"through arms must share a tangent")
	_check(region.road_nodes[1].position_km==joint and region.road_links[2].points==branch,"through repair must keep the intersection and feeder fixed")
	region=_region()
	_node(region,Vector2.ZERO)
	_node(region,Vector2(10,0))
	_link(region,0,1,Roads.HIGHWAY)
	var neighborhood=preload("res://scripts/simulation/neighborhood_data.gd").new()
	var layout=preload("res://scripts/simulation/street_layout.gd").new()
	layout.bounds=Rect2(4,-.1,2,.3)
	layout.polygon=PackedVector2Array([Vector2(4,-.1),Vector2(6,-.1),Vector2(6,.2),Vector2(4,.2)])
	neighborhood.street_layout=layout
	region.neighborhoods.append(neighborhood)
	path=PackedVector2Array([Vector2(0,.04),Vector2(10,.04)])
	var source=Roads.new()
	source.points=path
	source.recalculate_length()
	intervals=Plans.shared_intervals(region,path,Roads.ARTERIAL,-1,source)
	_check(intervals.size()==2 and intervals[0].last<4 and intervals[1].first>6,"local frontage must protect just the served interval, while countryside on either side still shares the highway")
	region.cities.append({"id":0,"center_km":Vector2(5,0)})
	region.terrain=FlatTerrain.new()
	var gateway:=Generator._highway_gateway(region,[{"city":0,"point":Vector2(6,0),"tangent":Vector2.RIGHT,"node":1}],0)
	_check(not gateway.is_empty() and Generator._developed_clearance(region,gateway.point)>=1.998,"highway gateways must stay outside actual developed footprints")
	_check(not Generator._clears_development(region,PackedVector2Array([Vector2.ZERO,Vector2(10,0)])),"highway smoothing must not cut through developed land")
	# A legal physical gate must also have dry, clear coarse-search anchors.
	layout.bounds=Rect2(5,6,4,4)
	layout.polygon=PackedVector2Array([Vector2(5,6),Vector2(9,6),Vector2(9,10),Vector2(5,10)])
	region.cities[0].center_km=Vector2(7,8)
	gateway=Generator._highway_gateway(region,[{"city":0,"point":Vector2(9,8),"tangent":Vector2.RIGHT,"node":1}],0)
	_check(not gateway.is_empty(),"No safe highway routing gate")
	if not gateway.is_empty():
		for spacing in [4.0,8.0]:
			var anchor:Vector2=(gateway.point/spacing).round()*spacing
			_check(Generator._developed_clearance(region,anchor)>=.5 and Generator._clears_development(region,PackedVector2Array([gateway.point,anchor])),"Highway gate rounded back inside a city")
	_shared_tail()
	_cross_and_rejoin()
	_separated_cross_and_rejoin()
	_distinct_branch()
	_side_access()
	_protected_bridge()
	_short_rejoin()
	_preserved_connector_body()
	_frontage_consolidation()
	_gapped_corridor()
	_curved_shared_endpoint()
	_highway_retry()
	print("Regional route plans: ","PASS" if errors.is_empty() else errors)
	quit(0 if errors.is_empty() else 1)

func _shared_tail() -> void:
	var region=_region()
	for point in [Vector2(-40,0),Vector2(40,0),Vector2(-15,15),Vector2(30,0)]: _node(region,point)
	_link(region,0,1,Roads.HIGHWAY)
	var trunk=region.road_links[0]
	Topology.attach_exact(region,trunk,3)
	_link(region,2,3,Roads.ARTERIAL)
	var branch=region.road_links[1]
	branch.points=Topology.rounded(region,PackedVector2Array([Vector2(-15,15),Vector2(0,.08),Vector2(29,.08),Vector2(30,0)]),Roads.ARTERIAL)
	branch.recalculate_length()
	var original:PackedVector2Array=trunk.points.duplicate()
	var result:=Cleanup.refine(region)
	_check(result.stems>0,"an 80 m offset must not leave a 30 km duplicate beside the highway")
	_check(region.road_nodes[branch.to_node_id].position_km.x<2.0,"shared tail must join at the actual divergence, not its old far end")
	_check(trunk.points==original,"sharing a stem must preserve the highway alignment")
	_check(Generator._nodes_reachable(region,2)[0]!=0,"moving the fork must keep city access connected")
	_check(Topology.audit(region).attachments.is_empty(),"stem relocation must preserve exact graph attachments")
	_check(Topology.Route.significant_curve_radius(branch.points)>=.395,"a relocated arterial approach must retain its curve radius")

func _cross_and_rejoin() -> void:
	var region=_region()
	for point in [Vector2(-20,0),Vector2(20,0),Vector2(-10,-8),Vector2.ZERO,Vector2(8,0)]: _node(region,point)
	_link(region,0,1,Roads.ARTERIAL)
	var trunk=region.road_links[0]
	Topology.attach_exact(region,trunk,3)
	Topology.attach_exact(region,trunk,4)
	_link(region,2,4,Roads.COLLECTOR)
	var branch=region.road_links[1]
	branch.points=Topology.rounded(region,PackedVector2Array([Vector2(-10,-8),Vector2(-1,-.15),Vector2.ZERO,Vector2(4,.6),Vector2(8,0)]),Roads.COLLECTOR)
	branch.recalculate_length()
	Topology.attach_exact(region,branch,3)
	var original:PackedVector2Array=trunk.points.duplicate()
	var result:=Cleanup.refine(region)
	_check(result.bubbles>0,"a road crossing and later rejoining the same corridor must lose its duplicate loop")
	_check(region.road_links.size()==2,"a crossing/rejoining loop must become one feeder and one through road")
	_check(region.road_nodes[region.road_links[1].to_node_id].position_km.x<=.002,"feeder must join before it crosses and loops back")
	_check(trunk.points==original,"loop removal must leave the preferred corridor intact")
	_check(Generator._nodes_reachable(region,2)[4]!=0,"loop removal must retain access through the shared road")
	_check(Topology.audit(region).attachments.is_empty(),"loop slicing must keep interior junctions attached")

func _separated_cross_and_rejoin() -> void:
	var region=_region()
	for point in [Vector2(-20,0),Vector2(20,0),Vector2(-10,-8),Vector2(8,0)]: _node(region,point)
	_link(region,0,1,Roads.HIGHWAY)
	var trunk=region.road_links[0]
	Topology.attach_exact(region,trunk,3)
	_link(region,2,3,Roads.COLLECTOR)
	var branch=region.road_links[1]
	branch.points=Topology.rounded(region,PackedVector2Array([Vector2(-10,-8),Vector2(-1,-.15),Vector2.ZERO,Vector2(4,.6),Vector2(8.25,.85),Vector2(8,0)]),Roads.COLLECTOR)
	branch.recalculate_length()
	branch.crossings.append({"link_id":trunk.id,"point":Vector2.ZERO,"above":false,"key":"cross"})
	var result:=Cleanup.refine(region)
	var joint=region.road_nodes[branch.to_node_id]
	_check(result.stems>0 and joint.position_km.x<=.002,"a feeder which later joins a highway must terminate before its earlier crossing")
	_check(joint.is_interchange,"moving a highway attachment must create a real interchange")
	_check(branch.crossings.is_empty(),"removed crossings must not survive in bridge metadata")
	_check(Generator._nodes_reachable(region,2)[0]!=0,"earlier highway merge must keep access connected")

func _distinct_branch() -> void:
	var region=_region()
	for point in [Vector2(-10,0),Vector2(10,0),Vector2.ZERO,Vector2(5,5)]: _node(region,point)
	_link(region,0,1,Roads.ARTERIAL)
	Topology.attach_exact(region,region.road_links[0],2)
	_link(region,2,3,Roads.COLLECTOR)
	var branch=region.road_links[1]
	var points:PackedVector2Array=branch.points.duplicate()
	var result:=Cleanup.refine(region)
	_check(result.stems==0 and result.bubbles==0 and branch.points==points,"ordinary diverging roads must not be mistaken for a shared stem")

func _side_access() -> void:
	var region=_region()
	for point in [Vector2(-40,0),Vector2(40,0),Vector2(-15,15),Vector2(30,0),Vector2(10,.08),Vector2(10,5)]: _node(region,point)
	_link(region,0,1,Roads.HIGHWAY)
	Topology.attach_exact(region,region.road_links[0],3)
	_link(region,2,3,Roads.ARTERIAL)
	var branch=region.road_links[1]
	branch.points=Topology.rounded(region,PackedVector2Array([Vector2(-15,15),Vector2(0,.08),Vector2(29,.08),Vector2(30,0)]),Roads.ARTERIAL)
	branch.recalculate_length()
	Topology.attach_exact(region,branch,4)
	_link(region,4,5,Roads.COLLECTOR)
	var side=region.road_links[2]
	var side_points:PackedVector2Array=side.points.duplicate()
	var result:=Cleanup.refine(region)
	_check(result.stems>0,"a nearby access node must leave room to merge earlier with a legal curve")
	_check(Generator._nodes_reachable(region,5)[0]!=0,"shared-stem cleanup must preserve a distinct side-road destination")
	_check(side.points==side_points and region.road_nodes[4].position_km==Vector2(10,.08),"side access geometry must remain fixed")
	_check(Topology.audit(region).attachments.is_empty(),"preserved side access must remain exactly attached")

func _protected_bridge() -> void:
	var region=_region()
	for point in [Vector2(-10,0),Vector2(10,0),Vector2.ZERO,Vector2(8,0)]: _node(region,point)
	_link(region,0,1,Roads.ARTERIAL)
	Topology.attach_exact(region,region.road_links[0],2)
	Topology.attach_exact(region,region.road_links[0],3)
	_link(region,2,3,Roads.COLLECTOR)
	var bridge=region.road_links[1]
	bridge.terrain_spans.append({"kind":"Bridge","from":Vector2.ZERO,"to":Vector2(8,0),"points":bridge.points})
	var result:=Cleanup.refine(region)
	_check(result.bubbles==0 and result.stems==0 and region.road_links.has(bridge),"grade-separated bridge intervals must not be deleted as duplicate surface roads")

func _short_rejoin() -> void:
	var region=_region()
	for point in [Vector2(-10,0),Vector2(10,0),Vector2.ZERO,Vector2(2,0)]: _node(region,point)
	_link(region,0,1,Roads.ARTERIAL)
	Topology.attach_exact(region,region.road_links[0],2)
	Topology.attach_exact(region,region.road_links[0],3)
	_link(region,2,3,Roads.COLLECTOR)
	var branch=region.road_links[1]
	branch.points=Topology.rounded(region,PackedVector2Array([Vector2.ZERO,Vector2(1,.8),Vector2(2,0)]),Roads.COLLECTOR)
	branch.recalculate_length()
	var result:=Cleanup.refine(region)
	_check(result.bubbles==1 and region.road_links.size()==1,"a short curved detour with no additional access must share the existing through road")

func _preserved_connector_body() -> void:
	var region=_region()
	for point in [Vector2(-40,0),Vector2(40,0),Vector2(-10,10),Vector2(10,10),Vector2(10,2),Vector2(15,2)]: _node(region,point)
	_link(region,0,1,Roads.HIGHWAY)
	_link(region,2,3,Roads.COLLECTOR)
	var branch=region.road_links[1]
	branch.points=PackedVector2Array([Vector2(-10,10),Vector2(0,.04),Vector2(8,.04),Vector2(10,2),Vector2(10,10)])
	branch.recalculate_length()
	Topology.attach_exact(region,branch,4)
	_link(region,4,5,Roads.COLLECTOR)
	var cut:float=Topology.project(branch.points,Vector2(8,.04)).station
	var join:=Vector2(8,0)
	_check(Topology.fragment(region,branch,cut,branch.length_km,join,branch.points[-1]).is_empty(),"fixture must exercise a connector beside a fixed access junction")
	var packet:=Cleanup.fragment(region,branch,cut,branch.length_km,join,branch.points[-1],region.road_links[0])
	_check(not packet.is_empty(),"shared-corridor connector must preserve the existing body instead of rounding its access junction")
	if packet.is_empty(): return
	_check(packet.points[0]==join and packet.points[-1]==Vector2(10,10),"connector must retain its requested endpoints")
	_check(packet.junctions.size()==1 and Topology.sample(packet.points,packet.junctions[0].station_km).point.distance_to(Vector2(10,2))<Topology.EPS,"connector must retain exact side access")
	_check(not Cleanup._crosses_trunk(region,packet.points,region.road_links[0],join),"new connector must not cross the through road again")

func _frontage_consolidation() -> void:
	var region=_region()
	for point in [Vector2(-40,0),Vector2(40,0),Vector2(-20,.04),Vector2(20,.04)]: _node(region,point)
	_link(region,0,1,Roads.HIGHWAY)
	_link(region,2,3,Roads.ARTERIAL)
	var neighborhood=preload("res://scripts/simulation/neighborhood_data.gd").new()
	var layout=preload("res://scripts/simulation/street_layout.gd").new()
	layout.bounds=Rect2(-2,-.1,4,.3)
	layout.polygon=PackedVector2Array([Vector2(-2,-.1),Vector2(2,-.1),Vector2(2,.2),Vector2(-2,.2)])
	neighborhood.street_layout=layout
	region.neighborhoods.append(neighborhood)
	var options:Dictionary={"minimum_km":.4,"spacing_km":.1,"nearest":true,
		"find_runs":func(link):return Plans.consolidation_runs(region,link),
		"accept_run":func(link,run):return not Plans._protected_service(region,link,run),
		"build_fragment":func(link,first,last,start,end,target):return Cleanup.fragment(region,link,first,last,start,end,target)}
	var merged:=0
	for _pass in range(2): merged+=Topology.consolidate(region,-1,options).merged
	_check(merged>=2,"local frontage must not prevent shared countryside on both sides from being consolidated")
	_check(Generator._nodes_reachable(region,2)[3]!=0,"frontage and outer access must remain connected")
	var kept_frontage:=false
	for link in region.road_links:
		if link.road_class!=Roads.HIGHWAY and Topology.project(link.points,Vector2(0,.04)).distance<Topology.EPS: kept_frontage=true
	_check(kept_frontage,"consolidation must preserve the road serving the developed interval")
	_check(Topology.audit(region).attachments.is_empty(),"consolidation around frontage must retain exact attachments")

func _gapped_corridor() -> void:
	var region=_region()
	for point in [Vector2(-10,0),Vector2(10,0),Vector2(0,.3),Vector2(2.3,.3)]: _node(region,point)
	_link(region,0,1,Roads.HIGHWAY)
	_link(region,2,3,Roads.COLLECTOR)
	var branch=region.road_links[1]
	branch.points=PackedVector2Array([Vector2(0,.3),Vector2(1,.3),Vector2(1.05,.35),Vector2(1.1,.3),Vector2(2.3,.3)])
	branch.recalculate_length()
	var runs:=Plans.consolidation_runs(region,branch)
	_check(runs.size()==1 and runs[0].last-runs[0].first>2,"a brief change of tangent must not split one continuous shared interval")
	var options:Dictionary={"minimum_km":.4,"find_runs":func(link):return Plans.consolidation_runs(region,link),
		"build_fragment":func(link,first,last,start,end,target):return Cleanup.fragment(region,link,first,last,start,end,target)}
	_check(Topology.consolidate(region,-1,options).merged==1,"a curved shared stretch must use one physical corridor")
	_check(Generator._nodes_reachable(region,2)[3]!=0,"merging a sampled shared interval must preserve both endpoints")

func _curved_shared_endpoint() -> void:
	var region=_region()
	for point in [Vector2(1.14,-10),Vector2.ZERO,Vector2(5.54,-15.28)]: _node(region,point)
	_link(region,0,1,Roads.HIGHWAY)
	var trunk=region.road_links[0]
	var curve:=PackedVector2Array([Vector2(1.14,-10)])
	Topology.Route._sample_player_curve(region.jurisdictions[0].polygon_km,curve,curve[0],Vector2(1.14,-5),Vector2(1.5,-1.5),Vector2.ZERO,0)
	trunk.points=curve
	trunk.recalculate_length()
	_link(region,1,2,Roads.COLLECTOR)
	var branch=region.road_links[1]
	var runs:=Plans.consolidation_runs(region,branch)
	_check(not runs.is_empty() and runs[0].first==0 and runs[0].entry==trunk.length_km,"curved shared endpoint must reuse its existing node despite a different local tangent")
	var options:Dictionary={"minimum_km":.4,"find_runs":func(link):return Plans.consolidation_runs(region,link),
		"build_fragment":func(link,first,last,start,end,target):return Cleanup.fragment(region,link,first,last,start,end,target)}
	_check(Topology.consolidate(region,-1,options).merged==1,"curved shared endpoint must not leave a return loop")
	_check(Generator._nodes_reachable(region,2)[0]!=0,"curved endpoint consolidation must preserve the through journey")

func _highway_retry() -> void:
	var region=_region()
	var planner:=RetryPlanner.new()
	var guide:=PackedVector2Array([Vector2(-10,0),Vector2(10,0)])
	_check(not Generator._highway_alignment(region,planner,guide).is_empty() and planner.route_calls==1,"rejected guide alignment must retry terrain routing without fixed anchors")
	var neighborhood=preload("res://scripts/simulation/neighborhood_data.gd").new()
	var layout=preload("res://scripts/simulation/street_layout.gd").new()
	layout.bounds=Rect2(-1,-1,2,2)
	layout.polygon=PackedVector2Array([Vector2(-1,-1),Vector2(1,-1),Vector2(1,1),Vector2(-1,1)])
	neighborhood.street_layout=layout
	region.neighborhoods.append(neighborhood)
	_check(Generator._highway_alignment(region,planner,guide).is_empty(),"highway retry must still reject routes through developed streets")

func _region():
	var region=Region.new()
	var state=Jurisdiction.new()
	state.id=0
	state.polygon_km=PackedVector2Array([Vector2(-50,-50),Vector2(50,-50),Vector2(50,50),Vector2(-50,50)])
	state.bounds_km=Rect2(-50,-50,100,100)
	region.jurisdictions.append(state)
	return region

func _node(region,point:Vector2) -> int:
	var node=NodeData.new()
	node.id=region.road_nodes.size()
	node.position_km=point
	region.road_nodes.append(node)
	return node.id

func _link(region,first:int,last:int,road_class:String) -> void:
	var link=Roads.new()
	link.id=region.next_road_link_id
	region.next_road_link_id+=1
	link.from_node_id=first
	link.to_node_id=last
	link.road_class=road_class
	link.points=PackedVector2Array([region.road_nodes[first].position_km,region.road_nodes[last].position_km])
	link.recalculate_length()
	region.road_links.append(link)

func _check(ok:bool,message:String) -> void:
	if not ok and not errors.has(message): errors.append(message)
