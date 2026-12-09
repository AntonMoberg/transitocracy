extends RefCounted
## World-space dimensions shared by buildings and cartography, in metres.
## A street from its centre out: travel lanes, a parking lane (not on
## highways), then the sidewalk.

## Kerbside parking along every street but highways, each side.
const PARKING_M := 2.4
const LANE_M := 3.25
const HIGHWAY_LANE_M := 3.6


static func parking(road_class:String) -> float:
	return 0.0 if road_class=="Highway" else PARKING_M


## Kerb to kerb: travel lanes, the middle strip and both parking lanes.
static func carriageway(road_class:String, lanes:int=1) -> float:
	return travelway(road_class,lanes)+2.0*parking(road_class)


## The travel lanes and the middle strip alone, between the parking lanes.
static func travelway(road_class:String, lanes:int=1) -> float:
	return lanes*2.0*(HIGHWAY_LANE_M if road_class=="Highway" else LANE_M)+(3.0 if road_class=="Highway" else .7)

## Most lanes each way a road may be widened to (RoadPlanner.widen_preview).
static func max_lanes(road_class:String) -> int:
	return 5 if road_class=="Highway" else 3


## Land a street keeps beside it for widening, each side, in metres: the
## lanes it may still gain. Lots run to the sidewalk; houses stand behind this.
static func widening(road_class:String, lanes:int=1) -> float:
	return maxf(0.0,float(max_lanes(road_class)-lanes))*(HIGHWAY_LANE_M if road_class=="Highway" else LANE_M)

static func sidewalk(road_class:String) -> float:
	return 0.0 if road_class=="Highway" else 2.0

static func exclusion(points:PackedVector2Array,road_class:String,lanes:int=1) -> Array[PackedVector2Array]:
	return Geometry2D.offset_polyline(points,(carriageway(road_class,lanes)*.5+sidewalk(road_class)+.5)*.001,Geometry2D.JOIN_ROUND,Geometry2D.END_ROUND)
