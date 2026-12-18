extends RefCounted
## A district's street classes painted by grid line (placement
## "street_classes": {line key: class}): every street along one line of a
## district's grid takes the class painted on it, in place of the one the
## layout would choose. A line is named by its direction and where it lies
## across, so the key is the same in the zoning ghost and the generator.

const Roads = preload("res://scripts/simulation/road_link_data.gd")

## Classes a line can be painted, and Auto (what the layout picks).
const AUTO := "Auto"
const CLASSES := [Roads.LOCAL, Roads.COLLECTOR, Roads.ARTERIAL]
## Lines are told apart to this many metres across and degrees of direction.
const OFFSET_STEP_M := 2.0
const ANGLE_STEP_DEG := 2.0


## The key of the grid line a street from `first` to `last` lies on.
static func key(first: Vector2, last: Vector2) -> String:
	var bucket: Vector2i = _bucket(first, last)
	return "%d:%d" % [bucket.x, bucket.y]


## The class painted on the street's line, or "" (Auto). A key in the
## neighbouring offset bucket counts, so rounding never splits a line.
static func painted(street_classes: Dictionary, first: Vector2, last: Vector2) -> String:
	if street_classes.is_empty():
		return ""
	var bucket: Vector2i = _bucket(first, last)
	for dy in [0, -1, 1]:
		var found = street_classes.get("%d:%d" % [bucket.x, bucket.y + dy])
		if found != null:
			return String(found)
	return ""


## Whether two streets lie on one grid line.
static func same_line(a_first: Vector2, a_last: Vector2, b_first: Vector2, b_last: Vector2) -> bool:
	var a: Vector2i = _bucket(a_first, a_last)
	var b: Vector2i = _bucket(b_first, b_last)
	return a.x == b.x and absi(a.y - b.y) <= 1


## [direction bucket (0..180° by ANGLE_STEP_DEG), offset across (m, by
## OFFSET_STEP_M)] of the line through two points.
static func _bucket(first: Vector2, last: Vector2) -> Vector2i:
	var degrees: float = fposmod(rad_to_deg((last - first).angle()), 180.0) # either way along names it
	var turns: int = roundi(180.0 / ANGLE_STEP_DEG)
	var angle: int = posmod(roundi(degrees / ANGLE_STEP_DEG), turns)
	# Measured across the bucket's own direction, so a line's streets agree.
	var direction: Vector2 = Vector2.from_angle(deg_to_rad(float(angle) * ANGLE_STEP_DEG))
	var across: float = ((first + last) * 0.5).dot(direction.orthogonal()) * 1000.0
	return Vector2i(angle, roundi(across / OFFSET_STEP_M))


## A street's class with its line's paint over the layout's own choice.
static func class_for(street_classes: Dictionary, first: Vector2, last: Vector2, chosen: String) -> String:
	var paint: String = painted(street_classes, first, last)
	return paint if paint in CLASSES else chosen
