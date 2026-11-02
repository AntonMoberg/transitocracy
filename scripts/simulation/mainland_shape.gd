extends RefCounted
## Seeded mainland outlines. The closing edge is inland; the open chain is sea.
const AREA_KM2:=400000.0

static func generate(seed_value:int) -> Dictionary:
	var rng:=RandomNumberGenerator.new()
	rng.seed=seed_value*7919+104729
	var family:int=posmod(seed_value,3)
	var controls:=PackedVector2Array()
	if family==0:
		controls=PackedVector2Array([Vector2(0,0),Vector2(1,0),Vector2(1,.72),Vector2(.88,.94),Vector2(.71,.86),Vector2(.59,.65),Vector2(.48,.78),Vector2(.35,1),Vector2(.16,.90),Vector2(0,.70)])
	elif family==1:
		controls=PackedVector2Array([Vector2(.35,0),Vector2(.65,0),Vector2(.73,.18),Vector2(.94,.38),Vector2(1,.69),Vector2(.82,.94),Vector2(.52,1),Vector2(.23,.90),Vector2(0,.61),Vector2(.13,.32),Vector2(.30,.14)])
	else:
		controls=PackedVector2Array([Vector2(0,0),Vector2(1,0),Vector2(1,.78),Vector2(.85,.97),Vector2(.70,.94),Vector2(.685,.87),Vector2(.76,.70),Vector2(.79,.52),Vector2(.70,.38),Vector2(.54,.36),Vector2(.44,.46),Vector2(.46,.61),Vector2(.56,.73),Vector2(.655,.87),Vector2(.62,1),Vector2(.30,.96),Vector2(0,.78)])
	# Vary the major headlands without collapsing the narrow bay entrance.
	for i in range(2,controls.size()):
		if family==2 and i in [5,13]: continue
		controls[i]+=Vector2(rng.randf_range(-.018,.018),rng.randf_range(-.018,.018))
	var shore_controls:=PackedVector2Array()
	shore_controls.append_array(controls.slice(1))
	shore_controls.append(controls[0])
	var shore:=PackedVector2Array([shore_controls[0]])
	var phase:=rng.randf_range(0,TAU)
	for i in range(1,shore_controls.size()-1):
		var p:Vector2=shore_controls[i]
		var incoming:Vector2=(p-shore_controls[i-1]).normalized()
		var outgoing:Vector2=(shore_controls[i+1]-p).normalized()
		var adjacent:float=minf(p.distance_to(shore_controls[i-1]),p.distance_to(shore_controls[i+1]))
		var trim:float=minf(.018,adjacent*.18)
		if family==2 and i+1 in [5,13]: trim=.0003
		var a:=p-incoming*trim
		var b:=p+outgoing*trim
		_line(shore,a,phase)
		var steps:int=maxi(2,ceili(a.distance_to(b)/.001))
		for step in range(1,steps+1):
			var t:=float(step)/steps
			shore.append(a*(1-t)*(1-t)+p*2*t*(1-t)+b*t*t)
	_line(shore,shore_controls[-1],phase)
	var aspect:=rng.randf_range(1.2,2.8)
	var angle:=rng.randi_range(0,3)*PI*.5+rng.randf_range(-.15,.15)
	for i in range(shore.size()): shore[i]=(shore[i]*Vector2(aspect,1)).rotated(angle)
	var area:=0.0
	for i in range(shore.size()): area+=shore[i].cross(shore[(i+1)%shore.size()])*.5
	var scale:=sqrt(AREA_KM2/absf(area))
	var low:=shore[0]
	for point in shore: low=low.min(point)
	for i in range(shore.size()): shore[i]=(shore[i]-low)*scale
	return {"polygon":shore.duplicate(),"coastline":shore,"shorelines":[shore],"kind":["Coastal","Peninsula","Sheltered Bay"][family]}

static func _line(points:PackedVector2Array,last:Vector2,phase:float) -> void:
	var first:Vector2=points[-1]
	var distance:=first.distance_to(last)
	var normal:Vector2=(last-first).normalized().orthogonal()
	var count:int=maxi(1,ceili(distance/.0018))
	for i in range(1,count+1):
		var t:=float(i)/count
		var point:=first.lerp(last,t)
		var wave:=sin(point.x*71+phase)*.0018+sin(point.y*137-phase)*.0012+sin((point.x+point.y)*391+phase)*.00045
		points.append(point+normal*wave*sin(t*PI)*minf(1,distance/.05))
