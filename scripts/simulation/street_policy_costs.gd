extends RefCounted
## What street policies cost (StreetPolicies), in one table: a one-off cost
## a km of street (both sides) by the work a treatment needed there, and its
## upkeep a km a day. Repealing costs nothing. Approval is to hook in here.

const Section = preload("res://scripts/simulation/street_cross_section.gd")

## Work a treatment needs on a street.
const PAINT := "paint"     # lines, symbols and signs only
const KERB := "kerb"       # a kerb moved: the carriageway rebuilt wider or narrower
const BARRIER := "barrier" # a protected bike lane's kerbed buffer
const TRACK := "track"     # tram track (laid by the line itself: never charged here)

## One-off cost a km of street, both sides.
const ONE_OFF_PER_KM := {PAINT: 15000.0, KERB: 450000.0, BARRIER: 180000.0, TRACK: 0.0}
## Upkeep a km a day, by treatment.
const UPKEEP_PER_KM_DAY := {
	Section.BUS_LANE: 12.0, Section.TRAM_LANE: 12.0, Section.BIKE_LANE: 6.0, Section.BIKE_PROTECTED: 14.0, Section.NO_PARKING: 2.0, Section.NARROW_LANES: 2.0,
}


## The work `kind` needed on one side, from the room it took
## (StreetCrossSection.derive's applied entries).
static func works(kind: String, taken: Array) -> Array:
	var result: Array = [PAINT]
	for entry in taken:
		# Room from beyond the kerb moves the kerb; room taken inside it is paint.
		if entry.source == Section.SPARE and kind != Section.BIKE_PROTECTED:
			result.append(KERB)
			break
	if kind == Section.BIKE_PROTECTED:
		result.append(BARRIER)
	if kind == Section.TRAM_LANE:
		result.append(TRACK)
	return result


## One-off cost of `kind` along `km` of street, from derive's applied
## entries for each side ({FORWARD/REVERSE: [{source, m}]}).
static func one_off(kind: String, applied_by_side: Dictionary, km: float) -> int:
	var total := 0.0
	for side in applied_by_side:
		for work in works(kind, applied_by_side[side]):
			total += float(ONE_OFF_PER_KM[work]) * 0.5 # half the street each side
	return roundi(total * km)


## Upkeep a day of `kind` along `km` of street.
static func upkeep(kind: String, km: float) -> float:
	return float(UPKEEP_PER_KM_DAY.get(kind, 0.0)) * km
