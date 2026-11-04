extends SceneTree
const Shape=preload("res://scripts/simulation/mainland_shape.gd")
const Terrain=preload("res://scripts/simulation/terrain_generator.gd")
const Geography=preload("res://scripts/simulation/state_geography.gd")
func _initialize() -> void:
	call_deferred("_run")
func _run() -> void:
	for seed_value in [4337453,9308778,1730]:
		var shape:=Shape.generate(seed_value)
		var bounds:=Geography._bounds(shape.polygon)
		var land=preload("res://scripts/simulation/land_query.gd").new(shape.polygon)
		var serial=Terrain.generate(seed_value,shape.polygon,bounds,shape.coastline,land,false)
		var parallel=Terrain.generate(seed_value,shape.polygon,bounds,shape.coastline,land,true)
		if serial.elevations!=parallel.elevations or serial.lakes!=parallel.lakes or serial.rivers!=parallel.rivers:
			push_error("Parallel terrain changed elevations or hydrology for seed %d"%seed_value); quit(1); return
	print("Parallel terrain: identical height fields, lakes and rivers for three seeds: PASS")
	quit()
