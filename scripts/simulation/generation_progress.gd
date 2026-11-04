extends RefCounted
var mutex:=Mutex.new()
var stage:="Preparing world"
var preview:Dictionary={}
var started:=Time.get_ticks_msec()
var timings:Dictionary={}
var measurements:Dictionary={}
var stage_started:=Time.get_ticks_usec()
var revision:=0
var completed:=0
var total:=0
var failed:=false
var last_preview_ms:=-1000
const STAGES={"Shaping terrain and placing cities":1,"Mapping settlement opportunities":1,"Tracing historical trade routes":1,"Growing settlement clusters":1,"Drawing settlement territories":1,"Placing city streets":2,"Building historical regional roads":3,"Routing highways":3,"Connecting regional roads":4,"Installing regional roads":4,"Refining road connections":5,"Preparing land and buildings":6,"Finding development opportunities":7,"Preparing simulation":8,"Drawing the map":9}
func measure(label:String,started_us:int) -> void:
	mutex.lock()
	measurements[label]=int(measurements.get(label,0))+Time.get_ticks_usec()-started_us
	mutex.unlock()
func advance(count:int, maximum:int) -> void:
	mutex.lock()
	completed+=count
	total=maximum
	mutex.unlock()
func report(label:String,region=null) -> void:
	var packet:Dictionary={}
	var now:=Time.get_ticks_msec()
	if region!=null and (STAGES.get(label,0)!=STAGES.get(stage,0) or now-last_preview_ms>=500):
		last_preview_ms=now
		packet={"outline":region.jurisdictions[0].polygon_km.duplicate(),"bounds":region.jurisdictions[0].bounds_km,"roads":[],"cities":[],"water":[],"road_guides":false}
		for link in region.road_links: packet.roads.append(link.points.duplicate())
		# Municipal records also include dormant territory. Preview markers
		# represent actual settlements, not every possible future city site.
		for city_id in region.starting_city_ids:
			var city:Dictionary=region.cities[city_id]
			if city.center_km!=Vector2.ZERO: packet.cities.append(city.center_km)
		if region.road_links.is_empty():
			for route in region.historical_routes: packet.roads.append(route.points.duplicate())
			packet.road_guides=not region.historical_routes.is_empty()
		if region.terrain!=null:
			for river in region.terrain.rivers: packet.water.append(river.points.duplicate())
	mutex.lock()
	timings[stage]=int(timings.get(stage,0))+Time.get_ticks_usec()-stage_started
	stage_started=Time.get_ticks_usec()
	stage=label
	completed=0
	total=0
	if not packet.is_empty():
		preview=packet
		revision+=1
	mutex.unlock()
func status() -> Dictionary:
	mutex.lock()
	var result:Dictionary={"stage":stage,"stage_number":STAGES.get(stage,0),"preview":preview,"revision":revision,"completed":completed,"total":total,"failed":failed,"timings":timings.duplicate(),"measurements":measurements.duplicate(),"seconds":(Time.get_ticks_msec()-started)/1000.0}
	mutex.unlock()
	return result
