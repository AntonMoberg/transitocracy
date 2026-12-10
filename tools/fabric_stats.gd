extends SceneTree
## Blocks, homes and jobs by fabric (docs/city_fabric_plan.md) in each
## starting town. Arguments: -- seed=N (default 1729).

const Setup = preload("res://scripts/simulation/region_setup.gd")
const LandValue = preload("res://scripts/simulation/land_value.gd")
const Fabric = preload("res://scripts/simulation/urban_fabric.gd")


func _initialize() -> void:
	var seed_value := 1729
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("seed="):
			seed_value = int(argument.substr(5))
	var region = Setup.build(seed_value, 0.1).region
	for city_id in range(region.cities.size()):
		var city: Dictionary = region.cities[city_id]
		if city.get("neighborhood_ids", []).is_empty():
			continue
		var rows: Dictionary = {}
		var people := 0
		for neighborhood_id in city.neighborhood_ids:
			var neighborhood = region.neighborhoods[neighborhood_id]
			people += neighborhood.population
			if neighborhood.street_layout == null:
				continue
			for block in neighborhood.street_layout.blocks:
				if block.park:
					continue
				var fabric: String = block.get("fabric", "-")
				if not rows.has(fabric):
					rows[fabric] = [0, 0, 0, []]
				rows[fabric][0] += 1
				var factors: Dictionary = LandValue.sample(region, city_id, Fabric.block_center(block))
				if not factors.is_empty():
					rows[fabric][3].append(LandValue.value(factors, "Residential"))
			for building in neighborhood.buildings:
				var block: Dictionary = neighborhood.street_layout.blocks[building.block_id]
				var fabric: String = block.get("fabric", "-")
				if rows.has(fabric):
					rows[fabric][1] += int(building.housing)
					rows[fabric][2] += int(building.jobs)
		print("%s (radius %.2f km, %d people)" % [city.name, float(city.get("fabric_radius_km", 0.0)), people])
		for fabric in rows:
			var values: Array = rows[fabric][3]
			values.sort()
			var spread: String = "" if values.is_empty() else "  homes value p10 %.0f · median %.0f · p90 %.0f" % [values[values.size() / 10], values[values.size() / 2], values[values.size() * 9 / 10]]
			print("  %-12s %4d blocks %6d homes %6d jobs%s" % [fabric, rows[fabric][0], rows[fabric][1], rows[fabric][2], spread])
	quit()
