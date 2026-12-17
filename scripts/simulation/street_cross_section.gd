extends RefCounted
## World-space dimensions shared by buildings and cartography, in metres.
## A street from its centre out: travel lanes, a parking lane (not on
## highways), the kerb and a grass verge, then the sidewalk. Local streets and collectors widen into
## their parking lanes (two lanes each way, no parking); arterials keep land
## behind their sidewalks to widen to three lanes each way.

## Kerbside parking, each side.
const PARKING_M := 2.4
const LANE_M := 3.25
const HIGHWAY_LANE_M := 3.6


static func parking(road_class:String, lanes:int=1) -> float:
	if road_class=="Highway" or road_class=="Transitway": return 0.0
	if road_class!="Arterial" and lanes>=2: return 0.0 # the parking lane became a travel lane
	return PARKING_M


## Kerb to kerb: travel lanes, the middle strip and both parking lanes.
static func carriageway(road_class:String, lanes:int=1) -> float:
	return travelway(road_class,lanes)+2.0*parking(road_class,lanes)


## The travel lanes and the middle strip alone, between the parking lanes.
static func travelway(road_class:String, lanes:int=1) -> float:
	return lanes*2.0*(HIGHWAY_LANE_M if road_class=="Highway" else LANE_M)+(3.0 if road_class=="Highway" else .7)

## Most lanes each way a road may be widened to (RoadPlanner.widen_preview).
static func max_lanes(road_class:String) -> int:
	match road_class:
		"Highway": return 5
		"Arterial": return 3
		"Transitway": return 1
	return 2


## Land an arterial keeps beside it for widening, each side, in metres: the
## lanes it may still gain. Lots run to the sidewalk; houses stand behind
## this. Other streets widen into their parking lanes and keep none.
static func widening(road_class:String, lanes:int=1) -> float:
	if road_class!="Arterial": return 0.0
	return maxf(0.0,float(max_lanes(road_class)-lanes))*LANE_M

## The paved walk, behind the verge.
static func sidewalk(road_class:String) -> float:
	return 0.0 if road_class=="Highway" or road_class=="Transitway" else 1.5


## The land in front of the lots along a street kept for its widening, each
## side, in metres (lawn; the houses stand behind it).
static func front(road_class:String, lanes:int=1) -> float:
	if road_class=="Highway": return 0.0
	return widening(road_class,lanes)


## From the carriageway's edge to the sidewalk: the kerb (KERB_M) and a strip
## of grass.
const KERB_M := 0.15
static func verge(road_class:String) -> float:
	return 0.0 if road_class=="Highway" else KERB_M+0.8


## From the carriageway's edge to the lots: verge and sidewalk.
static func roadside(road_class:String) -> float:
	return verge(road_class)+sidewalk(road_class)


## From the carriageway's edge to the middle of the sidewalk.
static func walk_middle(road_class:String) -> float:
	return verge(road_class)+sidewalk(road_class)*0.5

static func exclusion(points:PackedVector2Array,road_class:String,lanes:int=1) -> Array[PackedVector2Array]:
	return Geometry2D.offset_polyline(points,(carriageway(road_class,lanes)*.5+roadside(road_class)+.5)*.001,Geometry2D.JOIN_ROUND,Geometry2D.END_ROUND)
