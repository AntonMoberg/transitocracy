extends RefCounted
## Visual slip roads only. These never enter the routing graph or road inventory.
const Topology=preload("res://scripts/simulation/road_topology.gd")
const Section=preload("res://scripts/simulation/street_cross_section.gd")

static func prepare(source:Dictionary) -> void:
	var nodes:Dictionary={}
	var interchanges:Dictionary=source.get("interchanges",{})
	if interchanges.is_empty(): return
	for feature in source.features:
		if feature.layer!="roads" or feature.kind!="line": continue
		# Measured only for a road reaching an interchange: most do not.
		var contacts:Array=[]
		for endpoint in ["from","to"]:
			var id:int=feature.get(endpoint+"_node",-1)
			if interchanges.has(id): contacts.append({"id":id,"station":-1.0 if endpoint=="to" else 0.0})
		for junction in feature.get("junctions",[]):
			if interchanges.has(junction.node_id): contacts.append({"id":junction.node_id,"station":junction.station_km})
		if contacts.is_empty(): continue
		var length:=Topology.length(feature.points)
		for contact in contacts:
			if contact.station<0.0: contact.station=length
		for contact in contacts:
			if not nodes.has(contact.id): nodes[contact.id]={"highway":[],"feeder":[],"point":source.interchanges[contact.id]}
			for sign_value in [-1.0,1.0]:
				var available:float=contact.station if sign_value<0 else length-contact.station
				if available<.035: continue
				var distance:float=minf(.25 if feature.get("highway",false) else .11,available*.8)
				var sample:=Topology.sample(feature.points,contact.station+sign_value*distance)
				var half:float=Section.carriageway("Highway" if feature.get("highway",false) else "Arterial",feature.get("lanes",1))*.0005
				var direction:Vector2=(sample.point-nodes[contact.id].point).normalized()
				var arm:Dictionary={"point":sample.point,"direction":direction,"half":half,"slot":feature.get("slot",-1),"distance":distance,"lanes":feature.get("lanes",1)}
				var kind:String="highway" if feature.get("highway",false) else "feeder"
				if not nodes[contact.id][kind].any(func(other):return other.direction.dot(direction)>.98): nodes[contact.id][kind].append(arm)
	var additions:Array=[]
	for id in nodes:
		var node:Dictionary=nodes[id]
		if node.highway.size()<2 or node.feeder.is_empty(): continue
		if node.feeder.size()==2 and node.feeder[0].direction.dot(node.feeder[1].direction)<-.8:
			var first:Dictionary=node.feeder[0]
			var last:Dictionary=node.feeder[1]
			var deck:=PackedVector2Array([node.point+first.direction*.035,node.point,node.point+last.direction*.035])
			additions.append({"identity":"interchange-deck:%d"%id,"kind":"line","layer":"structures","points":deck,"elevated":true,"highway":false,"lanes":first.lanes,"slot":first.slot,"style":3,"min_ppk":110.0})
		var ramp_id:=0
		for highway in node.highway:
			for feeder in node.feeder:
				if absf(highway.direction.dot(feeder.direction))>.92: continue
				var side:float=signf(highway.direction.orthogonal().dot(feeder.direction))
				var a:Vector2=highway.point+highway.direction.orthogonal()*(highway.half+.002)*side
				var b:Vector2=feeder.point+feeder.direction.orthogonal()*(feeder.half+.001)*signf(feeder.direction.orthogonal().dot(highway.direction))
				var p:Vector2=a-highway.direction*highway.distance*.55
				var q:Vector2=b-feeder.direction*feeder.distance*.65
				var curve:=PackedVector2Array()
				for i in range(25):
					var t:float=i/24.0
					curve.append(a*pow(1-t,3)+p*3*t*pow(1-t,2)+q*3*t*t*(1-t)+b*t*t*t)
				additions.append({"identity":"ramp:%d:%d"%[id,ramp_id],"kind":"line","layer":"structures","points":curve,"slip_road":true,"slot":highway.slot,"style":4,"fade":Vector2(110,121),"min_ppk":110.0})
				# Tapered gore separates the slip lane from the main carriageway.
				var tip:Vector2=a+highway.direction*.028
				var gore:=PackedVector2Array([tip,curve[4],a-highway.direction*.04])
				additions.append({"identity":"gore:%d:%d"%[id,ramp_id],"kind":"block","layer":"street_details","points":gore,"color":Color("f4f2df"),"min_ppk":1500.0})
				ramp_id+=1
	source.features.append_array(additions)
