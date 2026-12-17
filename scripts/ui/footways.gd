extends RefCounted
## Where people walk in the City view: a sidewalk along either side of every
## street (TrafficLanes), corners where they meet, and the painted crosswalks
## (StreetDetailGeometry) between corners. Metres around the lanes' origin.

const Section = preload("res://scripts/simulation/street_cross_section.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")



## A stretch people walk along, between two corners.
class Walk:
	var points: PackedVector2Array
	var length := 0.0
	var corners := Vector2i(-1, -1) # at its first and last point
	var key := ""
	var way := -1 # a sidewalk: the way it is on the right of; a crosswalk: -1
	var district := -1 # its place in the list of districts
	var weight := 0.0 # how many people it gets; 0: nobody lives or works there
	## Crosswalks: the junction, and the ways into and out of it they lie across.
	var node := -1
	var ways_in: Array = []
	var ways_out: Array = []
	var exits := PackedFloat32Array() # by way out: how far along its lanes
	var people: Array[int] = [] # on it now
	var claimed := -100.0 # when someone last waited for cars to let them cross
	var emptied := -100.0


var walks: Array = []
var corner_points := PackedVector2Array()
var corner_walks: Array = [] # corner -> walks that end there
var crossings: Dictionary = {} # way -> the crosswalk across its street, at the junction it enters (way) or leaves (-1 - way)
var sidewalk: Dictionary = {} # way -> its walk


## `lanes` with its painted lines placed. `built`: cells of `cell_m` metres with
## a building near; `district_at`: way -> district.
static func build(lanes, built: Dictionary, cell_m: float, districts: PackedInt32Array):
	var result = new()
	var ends: Dictionary = {} # way -> [corner at its start, at its end], on its right
	var paths: Dictionary = {}
	for way in range(lanes.way_from.size()):
		if lanes.way_class[way] == Roads.HIGHWAY or lanes.way_class[way] == Roads.TRANSITWAY:
			continue
		var tracks: Array = lanes.way_tracks[way]
		var lane_m: float = 0.35 + Section.LANE_M * (tracks.size() - 0.5)
		var out: float = Section.carriageway(lanes.way_class[way], tracks.size()) * 0.5 + Section.walk_middle(lanes.way_class[way]) - lane_m
		paths[way] = lanes._offset(tracks[-1].points, out)
		ends[way] = [-1, -1]
	for node in range(lanes.node_points.size()):
		result._join(lanes, node, paths, ends, districts)
	for way in paths:
		var walk := Walk.new()
		walk.way = way
		walk.key = lanes.way_tracks[way][0].key
		walk.corners = Vector2i(ends[way][0], ends[way][1])
		if walk.corners.x < 0 or walk.corners.y < 0:
			continue
		walk.points = PackedVector2Array([result.corner_points[walk.corners.x]])
		walk.points.append_array(paths[way])
		walk.points.append(result.corner_points[walk.corners.y])
		walk.district = districts[way]
		result._add(walk)
		result.sidewalk[way] = walk
		var near := 0
		var steps: int = maxi(1, ceili(walk.length / cell_m))
		for step in range(steps + 1):
			var cell := Vector2i((_at(walk.points, walk.length * step / steps) / cell_m).floor())
			var found := false
			for dx in range(-1, 2):
				for dy in range(-1, 2):
					found = found or built.has(cell + Vector2i(dx, dy))
			near += 1 if found else 0
		# Shops and bus stops are along the bigger streets.
		if walk.district >= 0:
			walk.weight = walk.length * near / (steps + 1.0) * (1.0 if lanes.way_class[way] == Roads.LOCAL else 1.6)
	return result


func _add(walk: Walk) -> void:
	for index in range(1, walk.points.size()):
		walk.length += walk.points[index - 1].distance_to(walk.points[index])
	walks.append(walk)
	corner_walks[walk.corners.x].append(walk)
	if walk.corners.y != walk.corners.x:
		corner_walks[walk.corners.y].append(walk)


func _corner(at: Vector2) -> int:
	corner_points.append(at)
	corner_walks.append([])
	return corner_points.size() - 1


## A junction's corners, each between two streets next to one another, and the
## crosswalks from corner to corner.
func _join(lanes, node: int, paths: Dictionary, ends: Dictionary, districts: PackedInt32Array) -> void:
	var arms: Array = []
	for way in lanes.node_out[node]:
		if not paths.has(way) or not paths.has(way ^ 1):
			continue
		var direction: Vector2 = lanes.way_tracks[way][0].heading_at_start()
		var same = null
		for arm in arms:
			if arm.direction.dot(direction) > 0.96:
				same = arm
		if same == null:
			same = {"direction": direction, "out": [], "angle": direction.angle()}
			arms.append(same)
		same.out.append(way)
	if arms.is_empty():
		return
	arms.sort_custom(func(a, b) -> bool: return a.angle < b.angle)
	var corners: Array = []
	for index in range(arms.size()):
		# Outward traffic keeps right, so its sidewalk is on the side of the next
		# street round; there it meets the sidewalk of traffic coming in.
		var arm: Dictionary = arms[index]
		var next: Dictionary = arms[(index + 1) % arms.size()]
		var leaving: PackedVector2Array = paths[arm.out[0]]
		var coming: PackedVector2Array = paths[next.out[0] ^ 1]
		var at: Vector2 = (leaving[0] + coming[-1]) * 0.5
		if arms.size() > 1:
			var meet = Geometry2D.line_intersects_line(leaving[0], arm.direction, coming[-1], next.direction)
			if meet != null and absf(arm.direction.cross(next.direction)) > 0.3 and meet.distance_to(at) < 25.0:
				at = meet
		var corner: int = _corner(at)
		corners.append(corner)
		for way in arm.out:
			ends[way][0] = corner
		for way in next.out:
			ends[way ^ 1][1] = corner
	for index in range(arms.size()):
		var arm: Dictionary = arms[index]
		var line: Dictionary = {}
		for way in arm.out:
			if not lanes.way_line[way ^ 1].is_empty():
				line = lanes.way_line[way ^ 1]
		if not line.has("crossing") or arms.size() < 3:
			continue
		var from: int = corners[posmod(index - 1, arms.size())]
		var to: int = corners[index]
		var a: Vector2 = line.crossing_m[0]
		var b: Vector2 = line.crossing_m[1]
		if a.distance_to(corner_points[from]) > b.distance_to(corner_points[from]):
			var swap: Vector2 = a
			a = b
			b = swap
		var walk := Walk.new()
		walk.points = PackedVector2Array([corner_points[from], a, b, corner_points[to]])
		walk.corners = Vector2i(from, to)
		walk.node = node
		walk.district = districts[arm.out[0]]
		for way in arm.out:
			walk.ways_out.append(way)
			walk.ways_in.append(way ^ 1)
			crossings[way ^ 1] = walk
			crossings[-1 - way] = walk
			var lane: PackedVector2Array = lanes.way_tracks[way][0].points
			walk.exits.append(maxf(0.0, ((a + b) * 0.5 - lane[0]).dot(arm.direction)))
		_add(walk)


static func _at(points: PackedVector2Array, station: float) -> Vector2:
	var along := 0.0
	for index in range(1, points.size()):
		var step: float = points[index - 1].distance_to(points[index])
		if along + step >= station and step > 0.0001:
			return points[index - 1].lerp(points[index], (station - along) / step)
		along += step
	return points[-1]
