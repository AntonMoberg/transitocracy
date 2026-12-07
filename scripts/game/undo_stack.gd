extends RefCounted
## Undo for player edits within the current in-game day.
## Region edits keep the pre-edit region object (workers edit a copy, so it is unchanged);
## undoing republishes it with fresh traffic. Simple settings store an inverse callable.
## Entries expire at midnight because daily growth would be lost by restoring an older region.

const MAX_REGION_SNAPSHOTS = 3

var entries: Array[Dictionary] = []
var day_key: int = -1


func clear() -> void:
	entries.clear()


func expire(current_day_key: int) -> void:
	if current_day_key != day_key:
		day_key = current_day_key
		entries.clear()


func push_region(label: String, old_region, current_day_key: int) -> void:
	expire(current_day_key)
	entries.append({"label": label, "region": old_region})
	# Region snapshots are large; keep only the latest few (and anything newer than them).
	var snapshots := 0
	for index in range(entries.size() - 1, -1, -1):
		if entries[index].has("region"):
			snapshots += 1
			if snapshots > MAX_REGION_SNAPSHOTS:
				entries = entries.slice(index + 1)
				break


func push_action(label: String, undo: Callable, current_day_key: int) -> void:
	expire(current_day_key)
	entries.append({"label": label, "undo": undo})


func can_undo() -> bool:
	return not entries.is_empty()


func peek_label() -> String:
	return entries.back().label if can_undo() else ""


func pop() -> Dictionary:
	return entries.pop_back() if can_undo() else {}
