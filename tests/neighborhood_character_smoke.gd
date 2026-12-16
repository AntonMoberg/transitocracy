extends SceneTree

const Planner = preload("res://scripts/simulation/development_planner.gd")
const Character = preload("res://scripts/simulation/neighborhood_character.gd")
const ParcelGeometry = preload("res://scripts/simulation/parcel_geometry.gd")
const Geography = preload("res://scripts/simulation/state_geography.gd")
const Snapshot = preload("res://scripts/simulation/region_snapshot.gd")

var errors := PackedStringArray()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var block := {"polygon": PackedVector2Array([Vector2.ZERO, Vector2(0.16, 0), Vector2(0.16, 0.11), Vector2(0, 0.11)]), "seed": 42, "park": false}
	var fine: Array[Dictionary] = ParcelGeometry.parcels(block, "Residential", 1, Character.FINE_GRAIN)
	var courtyard: Array[Dictionary] = ParcelGeometry.parcels(block, "Residential", 1, Character.COURTYARD)
	var garden: Array[Dictionary] = ParcelGeometry.parcels(block, "Residential", 1, Character.GARDEN)
	var large: Array[Dictionary] = ParcelGeometry.parcels(block, "Residential", 1, Character.LARGE_PLOT)
	_check(fine.size() > garden.size() and fine.size() > courtyard.size() and courtyard.size() > large.size() and garden.size() > large.size(), "character profiles must produce distinct parcel frontage")
	var fine_coverage := _coverage(fine)
	var garden_coverage := _coverage(garden)
	_check(garden_coverage < fine_coverage, "garden plots must leave more open land than fine-grain plots")
	# Courtyard blocks are perimeter blocks: wall to wall along every street
	# (the ends too), open in the middle.
	var middle := Vector2(0.08, 0.055)
	var kerb: PackedVector2Array = ParcelGeometry.kerb_polygon(block)
	var inner: PackedVector2Array = Geometry2D.offset_polygon(kerb, -0.004)[0]
	var covered := 0
	var samples := 0
	for index in range(inner.size()):
		for step in range(10):
			var point: Vector2 = inner[index].lerp(inner[(index + 1) % inner.size()], float(step) / 10.0)
			samples += 1
			if courtyard.any(func(parcel: Dictionary) -> bool: return parcel["buildings"].any(func(footprint: PackedVector2Array) -> bool: return Geometry2D.is_point_in_polygon(point, footprint))):
				covered += 1
	_check(float(covered) / float(samples) > 0.9, "courtyard blocks must be built wall to wall along their streets (%d of %d)" % [covered, samples])
	_check(not courtyard.any(func(parcel: Dictionary) -> bool: return parcel["buildings"].any(func(footprint: PackedVector2Array) -> bool: return Geometry2D.is_point_in_polygon(middle, footprint))), "courtyard blocks must keep their middle open")
	_check(ParcelGeometry.parcels(block, "Residential", 1, Character.COURTYARD) == courtyard, "parcel geometry must be deterministic")
	if errors.is_empty():
		print("Neighborhood character and parcel smoke checks passed.")
	else:
		for error in errors:
			push_error(error)
	quit(1 if not errors.is_empty() else 0)


func _coverage(parcels: Array[Dictionary]) -> float:
	var area := 0.0
	for parcel in parcels:
		for footprint in parcel["buildings"]:
			area += Geography.polygon_area(footprint)
	return area


func _check(condition: bool, message: String) -> void:
	if not condition:
		errors.append(message)
