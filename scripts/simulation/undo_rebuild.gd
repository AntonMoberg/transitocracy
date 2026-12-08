extends RefCounted
## Worker task: republish a pre-edit region with traffic rebuilt for the current time.

const RoadRebuild = preload("res://scripts/simulation/road_rebuild.gd")


static func restore(old_region, previous_state, unix_seconds: int, previous_flow) -> Dictionary:
	var unchanged: Array[int] = []
	# Copy so the snapshot can't be mutated by traffic setup if this result is discarded.
	var result: Dictionary = RoadRebuild.build(old_region, previous_state, unix_seconds, unchanged, previous_flow)
	result["edit_kind"] = "undo"
	result["edit_outcome"] = {}
	return result
