extends SceneTree

const Setup = preload("res://scripts/simulation/region_setup.gd")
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
	_check(fine.size() > garden.size() and garden.size() > courtyard.size() and courtyard.size() > large.size(), "character profiles must produce distinct parcel frontage")
	var fine_coverage := _coverage(fine)
	var garden_coverage := _coverage(garden)
	_check(garden_coverage < fine_coverage, "garden plots must leave more open land than fine-grain plots")
	var courtyard_buildings := 0
	for parcel in courtyard:
		courtyard_buildings += parcel["buildings"].size()
	_check(courtyard_buildings > courtyard.size(), "courtyard parcels must form several wings around open space")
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
