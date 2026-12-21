extends RefCounted
## Pure CPU geometry preparation. Inputs are owned snapshots, never scene nodes.
const Style = preload("res://scripts/ui/map_style.gd")
const ParcelGeometry = preload("res://scripts/simulation/parcel_geometry.gd")
const RoadLand = preload("res://scripts/simulation/road_land.gd")
const RiverGeometry = preload("res://scripts/ui/river_geometry.gd")
const StreetDetail = preload("res://scripts/ui/street_detail_geometry.gd")
const Topology = preload("res://scripts/simulation/road_topology.gd")
const CrossSection = preload("res://scripts/simulation/street_cross_section.gd")
const LowJobs = preload("res://scripts/ui/low_jobs.gd")
const GRID = 64
const MAX_VERTICES = 12288

## Lawn colour of the lots (yards) under buildings.
## Alpha stays under 0.9: the map shader greys building colours above it.
const YARD_COLOR := Color("d9e6c8", .85)
const SIDEWALK_COLOR := Style.SIDEWALK

static func building_parts(feature:Dictionary) -> Array:
	var parts:Array=[]
	var lot:PackedVector2Array=feature.get("points",PackedVector2Array())
	if lot.size()>=3:
		# The lot is drawn first, so yards show around the building.
		var indices:=_local_triangulation(lot)
		if not indices.is_empty(): parts.append({"polygon":lot,"indices":indices,"color":YARD_COLOR})
	for polygon in feature.footprints:
		parts.append({"polygon":polygon,"indices":_local_triangulation(polygon),"color":Color("cdd1dc",.85)})
		for inset in Geometry2D.offset_polygon(polygon,-.00018):
			parts.append({"polygon":inset,"indices":_local_triangulation(inset),"color":Color("f3f2f1",.8) if feature.constructing else feature.color})
	return parts

## Triangle indices of a polygon, found near the origin (triangulation at
## world coordinates can fail for long thin shapes).
static func _local_triangulation(polygon:PackedVector2Array) -> PackedInt32Array:
	var local:=PackedVector2Array()
	for point in polygon: local.append(point-polygon[0])
	return Geometry2D.triangulate_polygon(local)

static func bounds(points: PackedVector2Array) -> Rect2:
	if points.is_empty():
		return Rect2()
	var result := Rect2(points[0], Vector2.ZERO)
	for point in points:
		result = result.expand(point)
	return result

static func index_source(source: Dictionary) -> Dictionary:
	var started:=Time.get_ticks_usec()
	var measured:=started
	var timings:Dictionary={}
	# A narrow land-cover skirt closes street-width gaps between completed
	# blocks. It never includes undeveloped administrative city polygons.
	# Each block's skirt is its own: on helper threads, a run of features to
	# a part, joined in order.
	var captured:Array=source.features
	var cover_parts:Array=[]
	for start in range(0,captured.size(),1024):
		cover_parts.append({"from":start,"to":mini(captured.size(),start+1024),"features":[]})
	var exclusions=source.terrain.water_exclusions if source.get("terrain")!=null else null
	var cover:=func(part_index:int)->void:
		var part:Dictionary=cover_parts[part_index]
		for index in range(part.from,part.to):
			var feature:Dictionary=captured[index]
			if feature.layer == "water" and feature.kind == "line": RiverGeometry.prepare(feature)
			if feature.get("urban_fill", false):
				var expanded: Array[PackedVector2Array] = Geometry2D.offset_polygon(feature.points, 0.012)
				var part_id:=0
				for polygon in expanded:
					var dry:Array=[polygon]
					if exclusions!=null: dry=exclusions.clip(polygon)
					for piece in dry:
						var skirt:Dictionary=feature.duplicate()
						skirt.points=piece
						skirt.identity=feature.identity+":dry:%d"%part_id
						part.features.append(skirt); part_id+=1
			else: part.features.append(feature)
	LowJobs.run(cover_parts.size(),cover)
	var features:Array=[]
	for part in cover_parts: features.append_array(part.features)
	source.features=features
	timings["landcover"]=Time.get_ticks_usec()-measured
	measured=Time.get_ticks_usec()
	_prepare_junctions_and_crossings(source)
	_prepare_tee_junctions(source)
	_prepare_end_cuts(source)
	preload("res://scripts/ui/street_detail_geometry.gd").prepare(source)
	preload("res://scripts/ui/interchange_geometry.gd").prepare(source)
	timings["street_details"]=Time.get_ticks_usec()-measured
	measured=Time.get_ticks_usec()
	var prepared:Dictionary={}
	var prepared_bytes:=0
	var buildings:Array=[]
	var pending:Array=[]
	for feature in source.features:
		if feature.kind=="building_inventory": buildings.append({"feature":feature,"stamp":0,"parts":[]})
	# Stamped on helper threads: hashing every building took 60 ms.
	var stamp_run:=func(batch:int)->void:
		for i in range(batch*512,mini((batch+1)*512,buildings.size())):
			var feature:Dictionary=buildings[i].feature
			buildings[i].stamp=hash([feature.points,feature.footprints,feature.color,feature.constructing])
	LowJobs.run(ceili(float(buildings.size())/512),stamp_run)
	var prepared_before:Dictionary=source.get("prepared_buildings",{})
	for entry in buildings:
		var old:Dictionary=prepared_before.get(entry.feature.identity,{})
		if old.get("stamp",0)==entry.stamp: entry.parts=old.parts
		else: pending.append(entry)
	# Owned feature packets can be tessellated independently. Batch small
	# houses to avoid one worker-pool dispatch per footprint.
	var batch_size:=128
	var work:=func(batch:int):
		for i in range(batch*batch_size,mini((batch+1)*batch_size,pending.size())):
			pending[i].parts=building_parts(pending[i].feature)
	LowJobs.run(ceili(float(pending.size())/batch_size),work)
	for entry in buildings:
		var feature:Dictionary=entry.feature
		var parts:Array=entry.parts
		var stamp:int=entry.stamp
		var bytes:=0
		for part in parts: bytes+=part.polygon.size()*8+part.indices.size()*4
		if prepared_bytes+bytes<=64*1024*1024:
			feature["render_parts"]=parts
			prepared[feature.identity]={"stamp":stamp,"parts":parts}
			prepared_bytes+=bytes
	source["prepared_buildings"]=prepared
	source["prepared_building_bytes"]=prepared_bytes
	timings["buildings"]=Time.get_ticks_usec()-measured
	measured=Time.get_ticks_usec()
	var grid := {}
	var fingerprints := {}
	var changed := {}
	var previous: Dictionary = source.get("previous", {})
	var extent: Rect2 = source.bounds
	# Bounds, fingerprints and grid cells are each feature's own: on helper
	# threads (LowJobs), a run of features to a part, joined in order.
	var indexed: Array = source.features
	var hash_parts: Array = []
	for start in range(0, indexed.size(), 2048):
		hash_parts.append({"from": start, "to": mini(indexed.size(), start + 2048)})
	var resolution:int=clampi(ceili(extent.size.x/.5),64,4096)
	var fingerprint_run := func(part_index: int) -> void:
		var part: Dictionary = hash_parts[part_index]
		var hashes := PackedInt64Array()
		var part_grid: Dictionary = {}
		for index in range(part.from, part.to):
			var feature: Dictionary = indexed[index]
			feature["bounds"] = bounds(feature.points).grow(RiverGeometry.coverage_margin(feature) if feature.has("river_corners") else .04)
			hashes.append(hash(feature))
			if not part_grid.has(feature.layer): part_grid[feature.layer]={"coarse":{},"fine":{}}
			var first:=cell(feature.bounds.position,extent,resolution)
			var last:=cell(feature.bounds.end,extent,resolution)
			var bucket:String="fine"
			# Long rivers, borders and regional roads keep a coarse footprint; city
			# features use a sparse 500 m grid instead of scanning an entire metropolis.
			if (last.x-first.x+1)*(last.y-first.y+1)>64:
				bucket="coarse"; first=cell(feature.bounds.position,extent); last=cell(feature.bounds.end,extent)
			var layer_grid:Dictionary=part_grid[feature.layer][bucket]
			for y in range(first.y,last.y+1):
				for x in range(first.x,last.x+1):
					var key:=Vector2i(x,y)
					if not layer_grid.has(key): layer_grid[key]=PackedInt32Array()
					layer_grid[key].append(index)
		part["grid"] = part_grid
		# Fingerprints, and where features changed since the previous source.
		var part_prints: Dictionary = {}
		var part_changed: Dictionary = {}
		for index in range(part.from, part.to):
			var feature: Dictionary = indexed[index]
			var identity: String = feature.get("identity", "%s:%d" % [feature.layer, index])
			var fingerprint: int = hashes[index - part.from]
			part_prints[identity] = {"hash": fingerprint, "bounds": feature.bounds, "layer": feature.layer}
			var old: Dictionary = previous.get(identity, {})
			if old.is_empty() or old.hash != fingerprint:
				if not part_changed.has(feature.layer):
					part_changed[feature.layer] = []
				part_changed[feature.layer].append(feature.bounds)
				if not old.is_empty():
					part_changed[feature.layer].append(old.bounds)
		part["prints"] = part_prints
		part["changed"] = part_changed
	LowJobs.run(hash_parts.size(), fingerprint_run)
	timings["fingerprints"] = Time.get_ticks_usec() - measured
	for part in hash_parts:
		fingerprints.merge(part.prints, true)
		for layer in part.changed:
			if not changed.has(layer):
				changed[layer] = []
			changed[layer].append_array(part.changed[layer])
	# The parts' grids joined, in order: each cell's features stay in order.
	for part in hash_parts:
		for layer in part.grid:
			if not grid.has(layer): grid[layer]={"coarse":{},"fine":{}}
			for bucket in part.grid[layer]:
				var layer_grid:Dictionary=grid[layer][bucket]
				var part_cells:Dictionary=part.grid[layer][bucket]
				for key in part_cells:
					if layer_grid.has(key): layer_grid[key].append_array(part_cells[key])
					else: layer_grid[key]=part_cells[key]
	for identity in previous:
		if not fingerprints.has(identity):
			var old: Dictionary = previous[identity]
			if not changed.has(old.layer):
				changed[old.layer] = []
			changed[old.layer].append(old.bounds)
	# Where patches changed the source those fingerprints came from.
	for layer in source.get("unprinted", {}):
		changed.get_or_add(layer, []).append_array(source.unprinted[layer])
	source.erase("unprinted")
	source.erase("previous")
	source["fingerprints"] = fingerprints
	source["changed"] = changed
	source["grid"] = grid
	timings["index"]=Time.get_ticks_usec()-measured
	timings["total"]=Time.get_ticks_usec()-started
	source["preparation_us"]=timings
	return source

## Layers whose features a patch makes again: street markings, the walks
## along streets, junction patches and corners.
const PATCHED_LAYERS = ["street_details", "sidewalks", "junctions"]
## How far round the streets a patch marks again it takes the roads (km):
## enough for the junctions near theirs, and those junctions' neighbours.
const PATCH_ROADS_KM := 0.35
## How far it takes the blocks (km): a main road is in town where blocks lie
## in the 500 m cells along it (StreetDetail._town_runs).
const PATCH_BLOCKS_KM := 0.6
const PATCH_CELL_KM := 0.25


## A source with streets' cross sections changed (`sections`: road identity
## -> its section id, "" for none), made from `old` without preparing the
## world again: their geometry is the same, so only their markings, the
## junctions on them and near them (crosswalks look at their neighbours), the
## roads meeting those junctions and their corners are made again, from the
## roads and blocks round them (StreetDetail.prepare on those), and patched
## in. `old` is left as it is: it is still drawn. A removed feature leaves a
## "removed" one in its place, so indices in the grid hold.
static func patch_source(old: Dictionary, sections: Dictionary) -> Dictionary:
	var started := Time.get_ticks_usec()
	var features: Array = old.features.duplicate()
	var changed: Dictionary = {}
	var note_change := func(layer: String, rect: Rect2) -> void:
		if not changed.has(layer):
			changed[layer] = []
		changed[layer].append(rect)
	# The changed roads, their sections put in.
	# Road lines and blocks, found on helper threads.
	var scan_runs: Array = []
	for start in range(0, features.size(), 8192):
		scan_runs.append({"from": start, "to": mini(features.size(), start + 8192), "roads": PackedInt32Array(), "blocks": PackedInt32Array()})
	LowJobs.run(scan_runs.size(), func(part_index: int) -> void:
		var part: Dictionary = scan_runs[part_index]
		for index in range(part.from, part.to):
			var feature: Dictionary = features[index]
			if feature.layer == "roads" and feature.kind == "line":
				part.roads.append(index)
			elif feature.layer == "blocks" and feature.kind == "block":
				part.blocks.append(index))
	var roads := PackedInt32Array() # indices of every road line
	var blocks := PackedInt32Array()
	for part in scan_runs:
		roads.append_array(part.roads)
		blocks.append_array(part.blocks)
	var edited: Array = []
	var reshaped: Array = [] # of those, the ones whose widths at a junction changed
	for index in roads:
		var feature: Dictionary = features[index]
		var identity: String = feature.get("identity", "")
		if not sections.has(identity):
			continue
		var copy: Dictionary = feature.duplicate()
		if String(sections[identity]).is_empty():
			copy.erase("section")
		elif copy.has("section"):
			copy["section"] = sections[identity]
		else:
			# Where the capture puts it: a feature's fingerprint follows the
			# order of its keys.
			copy = {}
			var before: String = "from_node" if feature.has("from_node") else "street_name"
			for key in feature:
				if key == before:
					copy["section"] = sections[identity]
				copy[key] = feature[key]
		features[index] = copy
		edited.append(index)
		if _shape_changed(feature, copy):
			reshaped.append(index)
		note_change.call("roads", copy.bounds)
	# Made again: the changed roads and the junctions at their nodes (their
	# arms changed: lane arrows, stop lines). Where a road's widths at a
	# junction changed (its kerb or sidewalk line: the junction's crosswalks
	# and paving move), also the roads meeting those
	# junctions and the junctions at those roads' other ends: their
	# crosswalks look along their arms at the changed junctions (StreetDetail
	# _neighbour_along). Nodes by StreetDetail's key.
	var remade_roads: Dictionary = {} # identity -> true
	var remade_junctions: Dictionary = {} # "%s" % node key -> true
	var changed_nodes: Dictionary = {} # "%s" % node key -> true
	for index in edited:
		remade_roads[features[index].identity] = true
		for point in _road_nodes(features[index]):
			remade_junctions["%s" % StreetDetail.node_key(point)] = true
	for index in reshaped:
		for point in _road_nodes(features[index]):
			changed_nodes["%s" % StreetDetail.node_key(point)] = true
	# Made again: the roads meeting those junctions, and the junctions at
	# their nodes. Each road looked at on helper threads, a run to a part.
	var road_runs: Array = []
	for start in range(0, roads.size(), 1024):
		road_runs.append({"from": start, "to": mini(roads.size(), start + 1024), "roads": [], "junctions": []})
	LowJobs.run(road_runs.size(), func(part_index: int) -> void:
		var part: Dictionary = road_runs[part_index]
		for position in range(part.from, part.to):
			var feature: Dictionary = features[roads[position]]
			var keys: Array = []
			var touches := false
			for point in _road_nodes(feature):
				var key: String = "%s" % StreetDetail.node_key(point)
				keys.append(key)
				touches = touches or changed_nodes.has(key)
			if touches:
				part.roads.append(roads[position])
				part.junctions.append_array(keys))
	var road_cells: Dictionary = {} # PATCH_CELL_KM cells of the roads taken
	var block_cells: Dictionary = {}
	for part in road_runs:
		for key in part.junctions:
			remade_junctions[key] = true
		for index in part.roads:
			remade_roads[features[index].identity] = true
	for index in roads:
		var feature: Dictionary = features[index]
		if remade_roads.has(feature.identity):
			_mark_cells(road_cells, feature.bounds.grow(PATCH_ROADS_KM))
			_mark_cells(block_cells, feature.bounds.grow(PATCH_BLOCKS_KM))
	# The roads and blocks round them, as StreetDetail saw them (copies: the
	# end cuts are put in again), in the source's order.
	var sub_features: Array = []
	for index in roads:
		var feature: Dictionary = features[index]
		if _in_cells(road_cells, feature.bounds):
			var copy: Dictionary = feature.duplicate()
			copy.erase("bounds")
			sub_features.append(copy)
	for index in blocks:
		if _in_cells(block_cells, features[index].bounds):
			sub_features.append(features[index])
	var sub: Dictionary = {"features": sub_features, "interchanges": old.get("interchanges", {}), "street_marks": old.get("street_marks", {}), "only_owners": {"roads": remade_roads, "junctions": remade_junctions}}
	var taken: int = sub_features.size()
	var timings: Dictionary = {"setup": Time.get_ticks_usec() - started}
	var measured := Time.get_ticks_usec()
	_prepare_end_cuts(sub)
	StreetDetail.prepare(sub)
	timings["street_details"] = Time.get_ticks_usec() - measured
	measured = Time.get_ticks_usec()
	var is_remade := func(identity: String) -> bool:
		var owner: String = _owner(identity)
		return remade_junctions.has(owner) if owner.begins_with("(") else remade_roads.has(owner)
	# The old features of what is made again, found on helper threads, with
	# their cells in the grid and the PATCH_CELL_KM cells they changed.
	var extent: Rect2 = old.bounds
	var resolution: int = clampi(ceili(extent.size.x / .5), 64, 4096)
	var feature_runs: Array = []
	for start in range(0, features.size(), 4096):
		feature_runs.append({"from": start, "to": mini(features.size(), start + 4096), "removed": PackedInt32Array(), "gone": {}, "changed": {}})
	LowJobs.run(feature_runs.size(), func(part_index: int) -> void:
		var part: Dictionary = feature_runs[part_index]
		for index in range(part.from, part.to):
			var feature: Dictionary = features[index]
			if not PATCHED_LAYERS.has(feature.layer) or not _in_cells(road_cells, feature.bounds) or not is_remade.call(String(feature.get("identity", ""))):
				continue
			part.removed.append(index)
			var place: Array = _grid_cells(feature.bounds, extent, resolution)
			for y in range(place[1].y, place[2].y + 1):
				for x in range(place[1].x, place[2].x + 1):
					part.gone[[feature.layer, place[0], Vector2i(x, y)]] = true
			_mark_cells(part.changed.get_or_add(feature.layer, {}), feature.bounds))
	var removed := PackedInt32Array()
	var gone: Dictionary = {} # [layer, bucket, cell] -> true
	var changed_cells: Dictionary = {} # layer -> PATCH_CELL_KM cell -> true
	for part in feature_runs:
		removed.append_array(part.removed)
		gone.merge(part.gone)
		for layer in part.changed:
			changed_cells.get_or_add(layer, {}).merge(part.changed[layer])
	# One stand-in for every feature removed: nothing writes to it.
	var stand_in: Dictionary = {"identity": "", "layer": "removed", "kind": "removed", "points": PackedVector2Array(), "bounds": Rect2()}
	var dead := PackedByteArray()
	dead.resize(features.size())
	for index in removed:
		features[index] = stand_in
		dead[index] = 1
	# And theirs made again, in the order made: picked, given bounds and
	# filed by grid cell on helper threads.
	var sub_runs: Array = []
	for start in range(taken, sub.features.size(), 2048):
		sub_runs.append({"from": start, "to": mini(sub.features.size(), start + 2048), "picked": [], "cells": {}, "changed": {}})
	LowJobs.run(sub_runs.size(), func(part_index: int) -> void:
		var part: Dictionary = sub_runs[part_index]
		for index in range(part.from, part.to):
			var feature: Dictionary = sub.features[index]
			if not PATCHED_LAYERS.has(feature.layer) or not is_remade.call(String(feature.get("identity", ""))):
				continue
			feature["bounds"] = bounds(feature.points).grow(.04)
			part.picked.append(feature)
			_mark_cells(part.changed.get_or_add(feature.layer, {}), feature.bounds))
	var added := PackedInt32Array()
	for part in sub_runs:
		for feature in part.picked:
			added.append(features.size())
			features.append(feature)
		for layer in part.changed:
			changed_cells.get_or_add(layer, {}).merge(part.changed[layer])
	var added_runs: Array = []
	for start in range(0, added.size(), 2048):
		added_runs.append({"from": start, "to": mini(added.size(), start + 2048), "cells": {}})
	LowJobs.run(added_runs.size(), func(part_index: int) -> void:
		var part: Dictionary = added_runs[part_index]
		for position in range(part.from, part.to):
			var index: int = added[position]
			var feature: Dictionary = features[index]
			var place: Array = _grid_cells(feature.bounds, extent, resolution)
			for y in range(place[1].y, place[2].y + 1):
				for x in range(place[1].x, place[2].x + 1):
					var key: Array = [feature.layer, place[0], Vector2i(x, y)]
					if not part.cells.has(key):
						part.cells[key] = PackedInt32Array()
					part.cells[key].append(index))
	for layer in changed_cells:
		for key in changed_cells[layer]:
			note_change.call(layer, Rect2(Vector2(key) * PATCH_CELL_KM, Vector2.ONE * PATCH_CELL_KM))
	# The grid: the removed out of their cells, the added in. Cells are
	# copied before they change: the old source's are still read.
	var grid: Dictionary = old.grid.duplicate()
	for layer in PATCHED_LAYERS:
		if grid.has(layer):
			grid[layer] = {"coarse": grid[layer].coarse.duplicate(), "fine": grid[layer].fine.duplicate()}
		else:
			grid[layer] = {"coarse": {}, "fine": {}}
	var gone_cells: Array = gone.keys()
	var kept: Array = []
	kept.resize(gone_cells.size())
	LowJobs.run(gone_cells.size(), func(position: int) -> void:
		var entry: Array = gone_cells[position]
		var list := PackedInt32Array()
		for index in old.grid[entry[0]][entry[1]].get(entry[2], PackedInt32Array()):
			if dead[index] == 0:
				list.append(index)
		kept[position] = list)
	for position in range(gone_cells.size()):
		var entry: Array = gone_cells[position]
		grid[entry[0]][entry[1]][entry[2]] = kept[position]
	for part in added_runs:
		for key in part.cells:
			var cells: Dictionary = grid[key[0]][key[1]]
			var list: PackedInt32Array = cells.get(key[2], PackedInt32Array())
			list.append_array(part.cells[key])
			cells[key[2]] = list
	# Bays and stop lines, each road's and junction's in their order.
	var by_owner: Dictionary = old.get("marks_by_owner", {}).duplicate()
	var sub_owners: Dictionary = sub.get("marks_by_owner", {})
	for owner in sub_owners:
		if remade_junctions.has(owner) if owner.begins_with("(") else remade_roads.has(owner):
			by_owner[owner] = sub_owners[owner]
	var bays: Array = []
	var stop_lines: Array = []
	for owner in by_owner:
		bays.append_array(by_owner[owner].bays)
		stop_lines.append_array(by_owner[owner].stop_lines)
	var marks: Dictionary = old.get("street_marks", {}).duplicate()
	marks.merge(sub.get("street_marks", {}), true)
	var result: Dictionary = old.duplicate()
	result.features = features
	result.grid = grid
	# Fingerprints stay the old source's: the next preparation of the whole
	# map compares with them, so it is told where the patches changed things.
	var unprinted: Dictionary = {}
	for layer in old.get("unprinted", {}):
		unprinted[layer] = old.unprinted[layer].duplicate()
	for layer in changed:
		unprinted.get_or_add(layer, []).append_array(changed[layer])
	result.unprinted = unprinted
	result.changed = changed
	result.parking_bays = bays
	result.stop_lines = stop_lines
	result.marks_by_owner = by_owner
	result.street_marks = marks
	timings["removed"] = removed.size()
	# Stand-ins left by patches: MapChunkRenderer prepares the whole map
	# again, which leaves none, once they are many.
	result["removed_count"] = int(old.get("removed_count", 0)) + removed.size()
	timings["changed"] = changed.values().reduce(func(sum, rects): return sum + rects.size(), 0)
	timings["added"] = added.size()
	timings["index"] = Time.get_ticks_usec() - measured
	timings["total"] = Time.get_ticks_usec() - started
	timings["roads"] = remade_roads.size()
	timings["taken"] = taken
	result.preparation_us = timings
	return result


## Where StreetDetail finds a road's nodes: its points and its junctions.
## Whether a road's widths where it meets a junction differ between two of
## its features, as the streets meeting it see them (StreetDetail's arms:
## its carriageway and sidewalk line place their crosswalks and kerbs).
static func _shape_changed(before: Dictionary, after: Dictionary) -> bool:
	var lanes: int = before.get("lanes", 1)
	var old: String = StreetDetail._street(before)
	var new: String = StreetDetail._street(after)
	return not (is_equal_approx(CrossSection.carriageway(old, lanes), CrossSection.carriageway(new, lanes)) and is_equal_approx(CrossSection.crossing_line(old, lanes), CrossSection.crossing_line(new, lanes)))


static func _road_nodes(feature: Dictionary) -> PackedVector2Array:
	var points: PackedVector2Array = feature.points.duplicate()
	for junction in feature.get("junctions", []):
		points.append(Topology.sample(feature.points, junction.station_km).point)
	return points


## Who made a feature: a road's identity ("road:3", "street:4:7"), a
## junction's node key ("(x, y)"), or "".
static func _owner(identity: String) -> String:
	var open: int = identity.find("(")
	if open >= 0:
		return identity.substr(open, identity.find(")", open) - open + 1)
	if identity.begins_with("road:"):
		return "road:" + identity.get_slice(":", 1)
	if identity.begins_with("street:"):
		return "street:%s:%s" % [identity.get_slice(":", 1), identity.get_slice(":", 2)]
	return ""


static func _mark_cells(cells: Dictionary, rect: Rect2) -> void:
	for y in range(floori(rect.position.y / PATCH_CELL_KM), floori(rect.end.y / PATCH_CELL_KM) + 1):
		for x in range(floori(rect.position.x / PATCH_CELL_KM), floori(rect.end.x / PATCH_CELL_KM) + 1):
			cells[Vector2i(x, y)] = true


## Whether `rect` reaches a cell marked.
static func _in_cells(cells: Dictionary, rect: Rect2) -> bool:
	for y in range(floori(rect.position.y / PATCH_CELL_KM), floori(rect.end.y / PATCH_CELL_KM) + 1):
		for x in range(floori(rect.position.x / PATCH_CELL_KM), floori(rect.end.x / PATCH_CELL_KM) + 1):
			if cells.has(Vector2i(x, y)):
				return true
	return false


## A feature's place in the grid: [bucket, first cell, last cell], as
## index_source files it.
static func _grid_cells(rect: Rect2, extent: Rect2, resolution: int) -> Array:
	var first := cell(rect.position, extent, resolution)
	var last := cell(rect.end, extent, resolution)
	if (last.x - first.x + 1) * (last.y - first.y + 1) > 64:
		return ["coarse", cell(rect.position, extent), cell(rect.end, extent)]
	return ["fine", first, last]


static func cell(point: Vector2, extent: Rect2, resolution:int=GRID) -> Vector2i:
	var relative: Vector2 = (point - extent.position) / extent.size * resolution
	return Vector2i(clampi(floori(relative.x), 0, resolution - 1), clampi(floori(relative.y), 0, resolution - 1))

static func query(source: Dictionary, rect: Rect2, layer:String="") -> Array:
	var seen:Dictionary={}
	for name in source.grid:
		if not layer.is_empty() and name!=layer: continue
		for bucket in ["coarse","fine"]:
			var resolution:int=GRID if bucket=="coarse" else clampi(ceili(source.bounds.size.x/.5),64,4096)
			var first:=cell(rect.position,source.bounds,resolution)
			var last:=cell(rect.end,source.bounds,resolution)
			var grid:Dictionary=source.grid[name][bucket]
			# Overview requests may cover millions of empty sparse cells.
			if (last.x-first.x+1)*(last.y-first.y+1)>grid.size()*2:
				for key in grid:
					if key.x<first.x or key.y<first.y or key.x>last.x or key.y>last.y: continue
					for id in grid[key]:
						if not seen.has(id) and source.features[id].bounds.intersects(rect): seen[id]=true
			else:
				for y in range(first.y,last.y+1):
					for x in range(first.x,last.x+1):
						for id in grid.get(Vector2i(x,y),[]):
							if not seen.has(id) and source.features[id].bounds.intersects(rect): seen[id]=true
	var ids:=seen.keys(); ids.sort()
	return ids

static func tile_rect(extent: Rect2, key: Vector3i) -> Rect2:
	var width: float = extent.size.x / pow(2.0, key.x)
	return Rect2(extent.position + Vector2(key.y, key.z) * width, Vector2.ONE * width)

static func build_batch(source: Dictionary, jobs: Array) -> Dictionary:
	var results: Array = []
	for job in jobs:
		results.append(build(source, job.key, job.layer))
	return {"results": results}

static func build(source: Dictionary, key: Vector3i, layer: String) -> Dictionary:
	var rect := tile_rect(source.bounds, key)
	var ppk: float = 512.0 / rect.size.x
	var chunks: Array = []
	var buffer := new_buffer()
	var count := 0
	var streets := 0
	var districts := 0
	# Clip in the fragment shader, retaining original joins and junction endpoints.
	# The buffer is split into small uploads, including within a single feature.
	var ids:=query(source,rect.grow(24.0 / ppk),layer)
	for id in ids:
		var feature: Dictionary = source.features[id]
		if feature.layer != layer or float(feature.get("min_ppk", 0.0)) > ppk * 2.0 or feature.get("view_only", false):
			continue
		if feature.get("local", false):
			streets += 1
		if str(feature.get("identity", "")).begins_with("border:") and float(feature.get("min_ppk", 0.0)) >= 25.0:
			districts += 1
		buffer["style"] = feature.get("style", Style.RoadStyle.HIGHWAY if feature.get("highway", false) else Style.RoadStyle.ARTERIAL)
		buffer["fade"] = feature.get("fade", Vector2(float(feature.get("min_ppk", 0.0)), float(feature.get("min_ppk", 0.0)) * 1.1))
		if feature.kind == "line":
			if not buffer.get("line", false) and not buffer.vertices.is_empty():
				flush(buffer, chunks)
			buffer["line"] = true
			var points: PackedVector2Array = simplify(feature.points, 0.65 / ppk, feature.get("fixed", PackedInt32Array()))
			var slot: int = feature.get("slot", -1)
			var width: float = feature.get("meters", 0.0)
			var pixel_width: float = feature.get("pixels", 1.0)
			if feature.get("kerb",false):
				# A kerb round a corner: drawn as the roads' casing is.
				append_line(buffer,chunks,points,rect,Color(width*.5,0.0,0.0,1.0))
			elif feature.get("slip_road",false):
				append_line(buffer,chunks,points,rect,Color(2.75,.85,slot+1,1.0))
				append_line(buffer,chunks,points,rect,Color(1.75,.65,slot+1,4.0))
			elif layer == "roads" or feature.get("elevated", false):
				var lanes: int = feature.get("lanes", 1)
				var highway: bool = feature.get("highway", false)
				var lane_m: float = CrossSection.lane_m("Highway" if highway else String(feature.get("road_class", "Local")))
				var median_m: float = 1.5 if highway else 0.35
				if feature.get("elevated", false):
					append_line(buffer, chunks, points, rect, Color(lanes * lane_m + median_m + 3.0, 4.5, -2.0, 0.0))
				var local: bool = feature.get("local", false)
				var body_min: float = 0.5 if local else (1.55 if highway else (0.7 if int(buffer.style) == Style.RoadStyle.COLLECTOR else 1.0))
				var road_half_m: float = preload("res://scripts/simulation/street_cross_section.gd").carriageway(String(feature.section) if feature.has("section") else "Highway" if highway else String(feature.get("road_class","Local")),lanes)*.5
				# A continuous road bed remains visible at every scale. Individual
				# lanes only appear when their physical widths are resolvable.
				var cuts: Array = feature.get("end_normals", [])
				var breaks: Dictionary = feature.get("breaks", {})
				append_line(buffer, chunks, points, rect, Color(road_half_m + (2.0 if highway else CrossSection.KERB_M), body_min + (0.35 if local else 0.45), slot + 1, 1.0), 0.0, cuts, breaks)
				append_line(buffer, chunks, points, rect, Color(road_half_m, body_min, slot + 1, 4.0), 0.0, cuts, breaks)
				if ppk >= 500.0 and not local:
					for direction in range(2):
						for lane in range(lanes):
							var offset: float = (median_m + lane_m * (lane + 0.5)) * (-1.0 if direction == 0 else 1.0)
							append_line(buffer, chunks, points, rect, Color(lane_m * 0.43, 0.0, slot + 1, 2.0 + direction), offset, cuts, breaks)
					flush(buffer, chunks)
					buffer["line"] = false
					append_arrows(buffer, chunks, points, rect, ppk, lanes, highway, CrossSection.lane_m("Highway" if highway else String(feature.get("road_class", "Local"))))
			else:
				if layer == "water":
					append_river(buffer, chunks, feature, rect, ppk, slot)
				else:
					append_line(buffer, chunks, points, rect, Color(width * 0.5, pixel_width * 0.5, slot + 1, 0.0), 0.0, feature.get("end_normals", []), feature.get("breaks", {}))
		elif feature.kind == "block":
			if buffer.get("line", false) and not buffer.vertices.is_empty():
				flush(buffer, chunks)
			buffer["line"] = false
			if feature.has("pieces"):
				# A painted symbol: each of its convex pieces.
				for piece in feature.pieces:
					append_polygon(buffer, chunks, piece, feature.color, rect)
			else:
				append_polygon(buffer, chunks, feature.points, feature.color, rect)
		elif feature.kind == "buildings":
			var buildings: Array = ParcelGeometry.buildings(feature.block, feature.zone, feature.density, feature.character, source.terrain)
			for building_id in range(buildings.size()):
				if float(posmod(int(feature.block.seed) + building_id * 7919, 1000)) / 1000.0 > float(feature.developed):
					continue
				var polygon: PackedVector2Array = buildings[building_id]
				if not bounds(polygon).intersects(rect) or RoadLand.polygon_intersects_masks(polygon, feature.masks):
					continue
				append_polygon(buffer, chunks, polygon, feature.color, rect)
				count += 1
		elif feature.kind == "building_inventory":
			var render_parts:Array=feature.render_parts if feature.has("render_parts") else building_parts(feature)
			for part in render_parts:
				if bounds(part.polygon).intersects(rect): append_polygon(buffer,chunks,part.polygon,part.color,rect,part.indices)
			count+=feature.footprints.size()
	flush(buffer, chunks)
	return {"key": key, "layer": layer, "parts": chunks, "buildings": count, "streets": streets, "districts": districts, "epoch": source.epoch}

static func new_buffer() -> Dictionary:
	return {"vertices": PackedVector2Array(), "uv": PackedVector2Array(), "colors": PackedColorArray(), "sides": PackedFloat32Array(), "styles": PackedFloat32Array()}

static func flush(buffer: Dictionary, chunks: Array) -> void:
	if buffer.vertices.is_empty():
		return
	chunks.append(buffer.duplicate())
	buffer.vertices = PackedVector2Array()
	buffer.uv = PackedVector2Array()
	buffer.colors = PackedColorArray()
	buffer.sides = PackedFloat32Array()
	buffer.styles = PackedFloat32Array()

static func emit_triangle(buffer: Dictionary, chunks: Array, points: Array, normals: Array, color: Color, sides: Array = [], colors: Array = [], fades: Array = []) -> void:
	for i in range(3):
		buffer.vertices.append(points[i])
		buffer.uv.append(normals[i])
		buffer.colors.append(color if colors.is_empty() else colors[i])
		var side: float = float(sides[i]) if not sides.is_empty() else 0.0
		buffer.sides.append(side)
		var fade: Vector2 = buffer.get("fade", Vector2.ZERO) if fades.is_empty() else fades[i]
		buffer.styles.append(side)
		buffer.styles.append(float(buffer.get("style", 0)))
		buffer.styles.append(fade.x)
		buffer.styles.append(fade.y)
	if buffer.vertices.size() >= MAX_VERTICES:
		flush(buffer, chunks)

static func normal(points: PackedVector2Array, i: int) -> Vector2:
	var before := (points[i] - points[maxi(0, i - 1)]).normalized()
	var after := (points[mini(points.size() - 1, i + 1)] - points[i]).normalized()
	if before == Vector2.ZERO:
		before = after
	if after == Vector2.ZERO:
		after = before
	var bisector := (before.orthogonal() + after.orthogonal()).normalized()
	return after.orthogonal() if bisector == Vector2.ZERO else bisector / maxf(0.35, bisector.dot(after.orthogonal()))

static func append_river(buffer: Dictionary, chunks: Array, feature: Dictionary, rect: Rect2, ppk: float, slot: int) -> void:
	for segment in RiverGeometry.segments(feature, rect, ppk):
		var a: Vector2 = segment.a
		var b: Vector2 = segment.b
		var na: Vector2 = segment.na
		var nb: Vector2 = segment.nb
		var ca := Color(segment.wa*500.0,.35,slot+1,0.0)
		var cb := Color(segment.wb*500.0,.35,slot+1,0.0)
		var fa := Style.river_range(segment.wa)
		var fb := Style.river_range(segment.wb)
		emit_triangle(buffer,chunks,[a,a,b],[-na,na,nb],ca,[-1.0,1.0,1.0],[ca,ca,cb],[fa,fa,fb])
		emit_triangle(buffer,chunks,[a,b,b],[-na,nb,-nb],ca,[-1.0,1.0,-1.0],[ca,cb,cb],[fa,fb,fb])

static func append_line(buffer: Dictionary, chunks: Array, points: PackedVector2Array, rect: Rect2, color: Color, offset_m: float = 0.0, end_normals: Array = [], breaks: Dictionary = {}) -> void:
	var expanded := rect.grow(maxf(0.04, rect.size.x * 0.05))
	for i in range(1, points.size()):
		if not Rect2(points[i - 1], Vector2.ZERO).expand(points[i]).grow(expanded.size.x * 0.001).intersects(expanded):
			continue
		var a_normal := normal(points, i - 1)
		var b_normal := normal(points, i)
		# Ends cut along the road they meet (_prepare_end_cuts).
		if not end_normals.is_empty():
			if i == 1 and end_normals[0] != Vector2.ZERO:
				a_normal = end_normals[0]
			if i == points.size() - 1 and end_normals[1] != Vector2.ZERO:
				b_normal = end_normals[1]
		# A sharp turn at a junction: two ends there, each cut.
		if not breaks.is_empty():
			if i > 1 and breaks.has(StreetDetail.node_key(points[i - 1])):
				a_normal = _or_square(breaks[StreetDetail.node_key(points[i - 1])][1], points[i] - points[i - 1])
			if i < points.size() - 1 and breaks.has(StreetDetail.node_key(points[i])):
				b_normal = _or_square(breaks[StreetDetail.node_key(points[i])][0], points[i] - points[i - 1])
		var a: Vector2 = points[i - 1] + a_normal * offset_m * 0.001
		var b: Vector2 = points[i] + b_normal * offset_m * 0.001
		emit_triangle(buffer, chunks, [a, a, b], [-a_normal, a_normal, b_normal], color, [-1.0, 1.0, 1.0])
		emit_triangle(buffer, chunks, [a, b, b], [-a_normal, b_normal, -b_normal], color, [-1.0, 1.0, -1.0])

## A break's cut, or the square end of a segment along `direction`.
static func _or_square(cut: Vector2, direction: Vector2) -> Vector2:
	return cut if cut != Vector2.ZERO else direction.normalized().orthogonal()


static func append_polygon(buffer: Dictionary, chunks: Array, polygon: PackedVector2Array, color: Color, rect: Rect2, prepared:PackedInt32Array=PackedInt32Array()) -> void:
	# Clip triangles, not concave polygons, so disconnected pieces remain valid.
	var indices := prepared if not prepared.is_empty() else Geometry2D.triangulate_polygon(polygon)
	for i in range(0, indices.size(), 3):
		var triangle := PackedVector2Array([polygon[indices[i]], polygon[indices[i + 1]], polygon[indices[i + 2]]])
		var clipped := clip_polygon(triangle, rect)
		for j in range(1, clipped.size() - 1):
			emit_triangle(buffer, chunks, [clipped[0], clipped[j], clipped[j + 1]], [Vector2.ZERO, Vector2.ZERO, Vector2.ZERO], color)

static func clip_polygon(polygon: PackedVector2Array, rect: Rect2) -> PackedVector2Array:
	for axis in range(2):
		for upper in [false, true]:
			if polygon.is_empty():
				return polygon
			var boundary: float = rect.end[axis] if upper else rect.position[axis]
			var output := PackedVector2Array()
			var previous := polygon[-1]
			var was_inside: bool = previous[axis] <= boundary if upper else previous[axis] >= boundary
			for point in polygon:
				var inside: bool = point[axis] <= boundary if upper else point[axis] >= boundary
				if inside != was_inside:
					output.append(previous.lerp(point, (boundary - previous[axis]) / (point[axis] - previous[axis])))
				if inside:
					output.append(point)
				previous = point
				was_inside = inside
			polygon = output
	return polygon

static func simplify(points: PackedVector2Array, tolerance: float, fixed: PackedInt32Array = PackedInt32Array()) -> PackedVector2Array:
	# Iterative Douglas-Peucker; endpoints are invariant across adjacent tiles.
	if points.size() < 3:
		return points
	var keep := {0: true, points.size() - 1: true}
	var boundaries: Array[int] = [0]
	for index in fixed:
		if index > 0 and index < points.size() - 1:
			keep[index] = true
			boundaries.append(index)
	boundaries.append(points.size() - 1)
	boundaries.sort()
	var stack: Array[Vector2i] = []
	for i in range(1, boundaries.size()):
		stack.append(Vector2i(boundaries[i - 1], boundaries[i]))
	while not stack.is_empty():
		var span: Vector2i = stack.pop_back()
		var best := tolerance * tolerance
		var split := -1
		for i in range(span.x + 1, span.y):
			var distance := points[i].distance_squared_to(Geometry2D.get_closest_point_to_segment(points[i], points[span.x], points[span.y]))
			if distance > best:
				best = distance
				split = i
		if split >= 0:
			keep[split] = true
			stack.append(Vector2i(span.x, split))
			stack.append(Vector2i(split, span.y))
	var ids := keep.keys()
	ids.sort()
	var result := PackedVector2Array()
	for i in ids:
		result.append(points[i])
	return result

static func _prepare_junctions_and_crossings(source: Dictionary) -> void:
	var structures: Array = []
	for feature in source.features:
		if feature.layer != "roads" or not feature.has("slot"):
			continue
		var points: PackedVector2Array = feature.points
		var stations: Array[float] = []
		for junction in feature.get("junctions", []):
			stations.append(float(junction.station_km))
		stations.sort()
		var fixed := PackedInt32Array()
		var protected := PackedVector2Array()
		var station := 0.0
		var cursor := 0
		if not points.is_empty():
			protected.append(points[0])
		for i in range(1, points.size()):
			var distance := points[i - 1].distance_to(points[i])
			while cursor < stations.size() and stations[cursor] <= station + distance:
				if stations[cursor] > station + 0.000001 and distance > 0.000001:
					protected.append(points[i - 1].lerp(points[i], (stations[cursor] - station) / distance))
					fixed.append(protected.size() - 1)
				cursor += 1
			protected.append(points[i])
			# LOD simplification must retain the approach tangent at both ends.
			if i==1 or i==points.size()-2:
				fixed.append(protected.size()-1)
			station += distance
		feature.points = protected
		feature["fixed"] = fixed
		var crossing_index := 0
		for crossing in feature.get("crossings", []):
			if not crossing.above:
				continue
			var direction := Vector2.RIGHT
			var best := INF
			for i in range(1, points.size()):
				var distance: float = crossing.point.distance_squared_to(Geometry2D.get_closest_point_to_segment(crossing.point, points[i - 1], points[i]))
				if distance < best:
					best = distance
					direction = (points[i] - points[i - 1]).normalized()
			var line := PackedVector2Array([crossing.point - direction * 0.055, crossing.point + direction * 0.055])
			structures.append({"identity": "%s:crossing:%d" % [feature.identity, crossing_index], "kind": "line", "layer": "structures", "points": line, "lanes": feature.lanes, "highway": feature.get("highway",false), "elevated": true, "slot": feature.slot, "style": feature.get("style", Style.RoadStyle.HIGHWAY if feature.get("highway",false) else Style.RoadStyle.ARTERIAL), "fade": Vector2(maxf(60.0, feature.get("fade",Vector2.ZERO).x),maxf(66.0,feature.get("fade",Vector2.ZERO).y)), "min_ppk": maxf(60.0,feature.get("min_ppk",0.0))})
			crossing_index += 1
		var span_index := 0
		for span in feature.get("terrain_spans", []):
			if span.kind in ["Bridge", "Tunnel"]:
				var path: PackedVector2Array = span.get("points", PackedVector2Array([span["from"],span["to"]]))
				structures.append({"identity": "%s:span:%d" % [feature.identity,span_index], "kind":"line", "layer":"structures", "points":path, "pixels":2.2, "slot":-4 if span.kind == "Bridge" else -5, "min_ppk":60.0})
			span_index += 1
	source.features.append_array(structures)

## A street ending partway along another road's segment (a district's
## street ending on its neighbour's street, between that street's own
## junctions) is a junction like any other: its end is moved onto that road's
## centre line and the point put into the road's line, so the road has a
## node there for junction details, cuts and markings to find.
const TEE_KM := 0.002
static func _prepare_tee_junctions(source: Dictionary) -> void:
	const CELL := 0.05
	var roads: Array = source.features.filter(func(f: Dictionary) -> bool: return f.layer == "roads" and f.kind == "line" and not f.get("elevated", false) and not f.get("slip_road", false) and f.points.size() >= 2)
	var grid: Dictionary = {}
	for road_id in range(roads.size()):
		var points: PackedVector2Array = roads[road_id].points
		for i in range(1, points.size()):
			var box := Rect2(points[i - 1], Vector2.ZERO).expand(points[i]).grow(TEE_KM)
			for y in range(floori(box.position.y / CELL), floori(box.end.y / CELL) + 1):
				for x in range(floori(box.position.x / CELL), floori(box.end.x / CELL) + 1):
					var cell := Vector2i(x, y)
					if not grid.has(cell):
						grid[cell] = []
					grid[cell].append(Vector2i(road_id, i))
	var inserts: Dictionary = {}
	for road_id in range(roads.size()):
		var road: Dictionary = roads[road_id]
		var points: PackedVector2Array = road.points
		# Its ends, and the corners of a path turning there.
		for index in range(points.size()):
			var point: Vector2 = points[index]
			var best := TEE_KM
			var at := Vector2.ZERO
			var hits: Array = []
			# Ending a metre or three from one of the road's own junctions
			# (too near to be a junction of its own, too far to share its
			# point): it meets that junction.
			var vertex := Vector2.INF
			var shared := false
			for entry in grid.get(Vector2i(floori(point.x / CELL), floori(point.y / CELL)), []):
				if entry.x == road_id:
					continue
				var other: PackedVector2Array = roads[entry.x].points
				var a: Vector2 = other[entry.y - 1]
				var b: Vector2 = other[entry.y]
				var closest := Geometry2D.get_closest_point_to_segment(point, a, b)
				var distance := closest.distance_to(point)
				if point.distance_to(a) < 0.0001 or point.distance_to(b) < 0.0001:
					shared = true
				if distance < TEE_KM:
					for end in [a, b]:
						if point.distance_to(end) > 0.0001 and point.distance_to(end) < 0.004 and closest.distance_to(end) <= 0.003 and (vertex == Vector2.INF or point.distance_to(end) < point.distance_to(vertex)):
							vertex = end
				# Well inside the segment: not at one of its own junctions.
				if distance < TEE_KM and closest.distance_to(a) > 0.003 and closest.distance_to(b) > 0.003:
					hits.append(entry)
					if distance < best or at == Vector2.ZERO:
						best = distance
						at = closest
			if hits.is_empty():
				if vertex != Vector2.INF and not shared:
					points[index] = vertex
				continue
			# Two streets ending at one point (within half a metre): put in
			# once, and both end there.
			for entry in hits:
				for known in inserts.get(entry.x, []):
					if Vector2(known[1]).distance_to(at) < 0.0005:
						at = known[1]
			points[index] = at
			# Two districts' streets along one seam both get the point.
			for entry in hits:
				if not inserts.has(entry.x):
					inserts[entry.x] = []
				if not inserts[entry.x].any(func(known: Array) -> bool: return Vector2(known[1]).distance_to(at) < 0.0005):
					inserts[entry.x].append([entry.y, at])
		road.points = points
	for road_id in inserts:
		var road: Dictionary = roads[road_id]
		var points: PackedVector2Array = road.points
		var fixed: PackedInt32Array = road.get("fixed", PackedInt32Array())
		var entries: Array = inserts[road_id]
		# Back to front, and along each segment from its far end, so the
		# indices still to come stay valid.
		entries.sort_custom(func(p: Array, q: Array) -> bool: return p[0] > q[0] or (p[0] == q[0] and Vector2(p[1]).distance_to(points[p[0] - 1]) > Vector2(q[1]).distance_to(points[q[0] - 1])))
		for entry in entries:
			var index: int = entry[0]
			points.insert(index, entry[1])
			for k in range(fixed.size()):
				if fixed[k] >= index:
					fixed[k] += 1
			fixed.append(index)
		road.points = points
		if road.has("fixed") or not fixed.is_empty():
			fixed.sort()
			road["fixed"] = fixed


## How each road's ends are cut where it meets other roads ("end_normals",
## the extrusion at its first and last point; ZERO keeps the square end).
## Ending on a road that runs through, it is cut along that road, so a
## street meeting it at a slant stops on its centre line rather than poking
## out past its far kerb. Meeting one other road end to end, the two are
## mitred along the bisector of their angle. Where three or more roads end
## at a corner with none running through (two arterials and a diagonal
## street between them), each ends square at the corner and a pad, the hull
## of their edges there, fills it. A path turning sharply at a junction on
## its way (a collector down one street and up the next) is drawn as two
## ends there ("breaks", by node key: the cut in and the cut out), not
## mitred: a mitre that sharp pokes out past the road it turns on.
static func _prepare_end_cuts(source: Dictionary) -> void:
	var arms: Dictionary = {}
	var points_at: Dictionary = {}
	var add := func(point: Vector2, direction: Vector2, feature: Dictionary) -> void:
		if direction == Vector2.ZERO:
			return
		var key: Vector2i = StreetDetail.node_key(point)
		if not arms.has(key):
			arms[key] = []
			points_at[key] = point
		if arms[key].any(func(arm: Dictionary) -> bool: return Vector2(arm.direction).dot(direction) > 0.995):
			return
		var highway: bool = feature.get("highway", false)
		var half_m: float = CrossSection.carriageway(String(feature.section) if feature.has("section") else "Highway" if highway else String(feature.get("road_class", "Local")), feature.get("lanes", 1)) * 0.5
		var style: int = int(feature.get("style", Style.RoadStyle.HIGHWAY if highway else Style.RoadStyle.ARTERIAL))
		arms[key].append({"direction": direction, "half": half_m * 0.001, "casing": (half_m + (2.0 if highway else CrossSection.KERB_M)) * 0.001, "style": style})
	var roads: Array = []
	for feature in source.features:
		if feature.layer != "roads" or feature.kind != "line" or feature.get("elevated", false) or feature.points.size() < 2:
			continue
		roads.append(feature)
		var points: PackedVector2Array = feature.points
		add.call(points[0], (points[1] - points[0]).normalized(), feature)
		add.call(points[-1], (points[-2] - points[-1]).normalized(), feature)
		# Through points (junction stations, a managed path's corners).
		for index in range(1, points.size() - 1):
			add.call(points[index], (points[index - 1] - points[index]).normalized(), feature)
			add.call(points[index], (points[index + 1] - points[index]).normalized(), feature)
	var corners: Dictionary = {}
	# The extrusion for an end at `point` leaving along `own` (`sign` 1 for a
	# start, -1 for a finish), or ZERO for the square end.
	var cut := func(point: Vector2, own: Vector2, sign_value: float) -> Vector2:
		var key: Vector2i = StreetDetail.node_key(point)
		var others: Array = arms.get(key, []).map(func(arm: Dictionary) -> Vector2: return arm.direction).filter(func(arm: Vector2) -> bool: return arm.dot(own) < 0.995)
		var along := Vector2.ZERO
		for a in others:
			for b in others:
				if a.dot(b) < -0.95:
					along = a
		var side: Vector2 = own.orthogonal()
		if along == Vector2.ZERO and others.size() >= 2:
			corners[key] = true
			return side * sign_value
		if along == Vector2.ZERO and others.size() == 1 and (own + others[0]).length() > 0.1:
			along = (own + others[0]).normalized()
		if along == Vector2.ZERO or absf(along.dot(side)) < 0.35:
			return Vector2.ZERO
		return along / along.dot(side) * sign_value
	for feature in roads:
		var points: PackedVector2Array = feature.points
		var cuts: Array = [cut.call(points[0], (points[1] - points[0]).normalized(), 1.0), cut.call(points[-1], (points[-2] - points[-1]).normalized(), -1.0)]
		if cuts[0] != Vector2.ZERO or cuts[1] != Vector2.ZERO:
			feature["end_normals"] = cuts
		var breaks: Dictionary = {}
		for index in range(1, points.size() - 1):
			var back: Vector2 = (points[index - 1] - points[index]).normalized()
			var ahead: Vector2 = (points[index + 1] - points[index]).normalized()
			var key: Vector2i = StreetDetail.node_key(points[index])
			if back.dot(ahead) < -0.5 or arms.get(key, []).size() < 3:
				continue
			breaks[key] = [cut.call(points[index], back, -1.0), cut.call(points[index], ahead, 1.0)]
		if not breaks.is_empty():
			feature["breaks"] = breaks
	for key in corners:
		var point: Vector2 = points_at[key]
		var casing := PackedVector2Array()
		var bed := PackedVector2Array()
		var widest: Dictionary = {}
		for arm in arms[key]:
			var side: Vector2 = Vector2(arm.direction).orthogonal()
			# Out along the arm to where its kerbs meet the others' (a wide
			# road ending among narrow streets keeps its width to its mouth
			# and does not spread sideways past theirs).
			var reach := 0.0
			for other in arms[key]:
				if absf(Vector2(arm.direction).dot(other.direction)) < 0.95:
					reach = maxf(reach, StreetDetail._mouth(arm, other))
			reach = minf(reach, 0.055)
			var out: Vector2 = Vector2(arm.direction) * reach
			for sign_value in [-1.0, 1.0]:
				casing.append(point + out + side * arm.casing * sign_value)
				bed.append(point + out + side * arm.half * sign_value)
			if widest.is_empty() or arm.casing > widest.casing:
				widest = arm
		var style: int = widest.style
		var bed_color: Color = Color(0.68, 0.74, 0.80) if style <= Style.RoadStyle.COLLECTOR else Style.ROAD_COLORS[style]
		# Under the junction patches, over the roads; the map's own road
		# shader draws its corners from the square ends (city view only).
		source.features.append({"identity": "corner:casing:%s" % key, "kind": "block", "layer": "junctions", "points": Geometry2D.convex_hull(casing), "color": Style.kerb_color(style), "lift": 0.095, "view_only": true, "min_ppk": 0.0})
		source.features.append({"identity": "corner:bed:%s" % key, "kind": "block", "layer": "junctions", "points": Geometry2D.convex_hull(bed), "color": bed_color, "lift": 0.112, "view_only": true, "min_ppk": 0.0})


static func append_arrows(buffer: Dictionary, chunks: Array, points: PackedVector2Array, rect: Rect2, ppk: float, lanes: int, highway: bool, lane_m: float = 3.25) -> void:
	var spacing: float = 180.0 / ppk
	var offset: float = (1.5 if highway else 0.35) * 0.001 + lanes * lane_m * 0.0005
	var length: float = maxf(5.0 / ppk, 0.0015)
	var corners := [rect.position, Vector2(rect.end.x, rect.position.y), rect.end, Vector2(rect.position.x, rect.end.y)]
	var traveled := 0.0
	var total := 0.0
	for i in range(1, points.size()):
		total += points[i - 1].distance_to(points[i])
	for i in range(1, points.size()):
		var distance := points[i - 1].distance_to(points[i])
		if distance < 0.000001:
			continue
		var tangent := (points[i] - points[i - 1]) / distance
		var first := INF
		var last := -INF
		for corner in corners:
			var along: float = (corner - points[i - 1]).dot(tangent)
			first = minf(first, along)
			last = maxf(last, along)
		var begin := ceili((traveled + maxf(0.0, first)) / spacing)
		var end := floori((traveled + minf(distance, last)) / spacing)
		for arrow in range(begin, end + 1):
			# None at its ends: those are junctions.
			if arrow * spacing < 0.015 or arrow * spacing > total - 0.015:
				continue
			var point := points[i - 1] + tangent * (arrow * spacing - traveled)
			for sign_value in [-1.0, 1.0]:
				var tip: Vector2 = point + tangent.orthogonal() * offset * sign_value
				var base: Vector2 = tip + tangent * length * sign_value
				var wing := tangent.orthogonal() * length * 0.4
				append_polygon(buffer, chunks, PackedVector2Array([tip,base + wing,base - wing]), Color("f1f7fa"), rect)
		traveled += distance
