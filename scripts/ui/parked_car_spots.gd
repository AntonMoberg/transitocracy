extends RefCounted
## Where places for parked cars lie by a lane (a TrafficLanes track):
## shared by ParkedCars and the TrafficLayer.

## The point `s` along a track (m).
static func point(track, s: float) -> Vector2:
	var points: PackedVector2Array = track.points
	var stations: PackedFloat32Array = track.stations
	for index in range(1, points.size()):
		if stations[index] >= s or index == points.size() - 1:
			var span: float = maxf(0.001, stations[index] - stations[index - 1])
			return points[index - 1].lerp(points[index], clampf((s - stations[index - 1]) / span, 0.0, 1.0))
	return points[0]


## Where a point lies by a track: Vector3(s along it, how far to its right,
## how far from it).
static func project(track, at: Vector2) -> Vector3:
	var points: PackedVector2Array = track.points
	var stations: PackedFloat32Array = track.stations
	var best := Vector3(0.0, 0.0, INF)
	for index in range(1, points.size()):
		var a: Vector2 = points[index - 1]
		var segment: Vector2 = points[index] - a
		var length: float = segment.length()
		if length < 0.001:
			continue
		var along: Vector2 = segment / length
		var t: float = clampf((at - a).dot(along), 0.0, length)
		var distance: float = at.distance_to(a + along * t)
		if distance < best.z:
			# Right of the way (the map's y runs south).
			best = Vector3(stations[index - 1] + t, along.cross(at - a), distance)
	return best


## Beyond this from a tilted camera (m), or with a top view wider than this
## (m), a car is a speck: nobody sees it come or go.
const SEEN_WITHIN_M := 900.0
const SEEN_TOP_VIEW_M := 1800.0


## Whether `camera` shows a car at `at` (m) as more than a speck.
static func sees(camera: Camera3D, at: Vector3) -> bool:
	if not _close_enough(camera, at.distance_to(camera.global_position)):
		return false
	return camera.is_position_in_frustum(at)


## Whether any of `box` may be seen so: not wholly outside any of the
## camera's planes.
static func sees_box(camera: Camera3D, box: AABB, planes: Array) -> bool:
	var eye: Vector3 = camera.global_position
	if not _close_enough(camera, eye.clamp(box.position, box.end).distance_to(eye)):
		return false
	for plane in planes:
		var outside := true
		for corner in range(8):
			if not plane.is_point_over(box.get_endpoint(corner)):
				outside = false
				break
		if outside:
			return false
	return true


static func _close_enough(camera: Camera3D, distance: float) -> bool:
	if camera.projection == Camera3D.PROJECTION_ORTHOGONAL:
		return camera.size < SEEN_TOP_VIEW_M
	return distance < SEEN_WITHIN_M
