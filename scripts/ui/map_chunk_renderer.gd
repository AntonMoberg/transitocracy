extends Node2D
## Persistent world-space GPU chunks. Only this node publishes worker results.
const Style = preload("res://scripts/ui/map_style.gd")
const LocalTraffic = preload("res://scripts/simulation/local_street_traffic.gd")
const Geometry = preload("res://scripts/ui/map_geometry.gd")
const CrossSection = preload("res://scripts/simulation/street_cross_section.gd")
const DistrictTemplates = preload("res://scripts/simulation/district_templates.gd")
const FILL_SHADER = preload("res://scripts/ui/shaders/map_fill.gdshader")
const LINE_SHADER = preload("res://scripts/ui/shaders/map_line.gdshader")
const LAYERS = ["water", "borders", "blocks", "clearance", "sidewalks", "roads", "junctions", "structures", "street_details", "buildings"]
const BUDGET_US = 1000
## Capturing the world after the player changed its streets: they wait to
## see the change, so a frame gives the capture more (0.3 s at BUDGET_US,
## 0.2 s at this, its frames still well within 60 fps).
const EDIT_BUDGET_US = 6000
const CACHE_BYTES = 192 * 1024 * 1024
const MAX_WORKERS = 2
# Publish topology and water before expensive decorative detail, at every LOD.
const JOB_LAYERS = ["water", "roads", "structures", "blocks", "buildings", "junctions", "sidewalks", "street_details", "clearance", "borders"]

var map
var preparing_world:=false
var captured_roads := -1 # road_geometry_revision of the last capture
var edit_capture := false # this capture follows a street edit (EDIT_BUDGET_US)
var source: Dictionary = {}
var snapshot: Dictionary = {}
var snapshot_region
var snapshot_cursor := 0
var snapshot_stage := 0
var neighborhood_part := 0
var reservation_part := 0
var base_snapshot_started := false
var neighborhood_masks: Array[PackedVector2Array] = []
var requested_signature := ""
var epoch := 0
var workers: Array[Dictionary] = []
var retirement_threads:Array[Thread]=[]
var retirement_backlog:Array[Dictionary]=[]
var chunks: Dictionary = {}
var requests: Dictionary = {}
var uploads: Array[Dictionary] = []
var upload_heap_count := 0
var upload_view := Rect2()
var upload_epoch := -1
var retire: Array[Node] = []
var cache_bytes := 0
var build_count := 0
var publish_count := 0
var discarded_count := 0
var last_publish_us := 0
var last_tick_us := 0
var target_level := 0
var visible_world := Rect2()
var traffic_image: Image
var traffic_texture: ImageTexture
var previous_texture: ImageTexture
var traffic_slots: Dictionary = {}
var traffic_cursor := 0
var traffic_next := 0
var traffic_published := 0
var traffic_pending := false
var traffic_signature := ""
var tick_id := 0
var watch_cursor := 0
var watched: Dictionary = {}
var traffic_revision := 0
var fill_material := ShaderMaterial.new()
var line_material := ShaderMaterial.new()
var current_materials: Array[ShaderMaterial] = []

func _ready() -> void:
	fill_material.shader = FILL_SHADER
	line_material.shader = LINE_SHADER
	line_material.set_shader_parameter("road_colors", PackedColorArray(Style.ROAD_COLORS))
	line_material.set_shader_parameter("water_color", Style.WATER)
	current_materials.append(line_material)
var visible_buildings := 0
var visible_streets := 0
var visible_districts := 0

func _exit_tree() -> void:
	for worker in workers:
		worker.thread.wait_to_finish()
	for thread in retirement_threads: thread.wait_to_finish()

func _retire_cpu_data(payload:Dictionary) -> void:
	# Payloads contain CPU snapshots, never scene nodes or GPU resources.
	# Drop the renderer's references before launching this release job.
	if retirement_threads.size()>=2:
		retirement_backlog.append(payload)
		return
	var thread:=Thread.new()
	if thread.start(Callable(preload("res://scripts/simulation/region_snapshot.gd"),"release_retired_data").bind(payload),Thread.PRIORITY_LOW)==OK:
		retirement_threads.append(thread)
	else: retirement_backlog.append(payload)

func _reap_cpu_data() -> void:
	for i in range(retirement_threads.size()-1,-1,-1):
		if not retirement_threads[i].is_alive():
			retirement_threads[i].wait_to_finish()
			retirement_threads.remove_at(i)
	if not retirement_backlog.is_empty() and retirement_threads.size()<2:
		_retire_cpu_data(retirement_backlog.pop_back())

func signature() -> String:
	# O(1) gate. Daily snapshots may replace objects without changing geography.
	return "%s:%d:%d:%d:%d:%d" % [map.region.terrain.get_instance_id(), map.region.road_geometry_revision, map.region.neighborhoods.size(), map.region.current_day_key, map.region.road_reservations.size(), map.region.development_candidates.size()]

func invalidate() -> void:
	requested_signature = ""

func _neighborhood_signature(neighborhood) -> int:
	return hash([neighborhood.street_layout.get_instance_id() if neighborhood.street_layout != null else 0, hash(neighborhood.block_zoning), neighborhood.built_fraction, neighborhood.character_profile, neighborhood.building_geometry_revision, neighborhood.development_plan.completed_phase if neighborhood.development_plan != null else -1])

func _watch_geometry(deadline: int) -> void:
	if not snapshot.is_empty() or map.region.neighborhoods.is_empty():
		return
	for worker in workers:
		if worker.kind in ["index", "patch"]:
			return
	while Time.get_ticks_usec() < deadline:
		watch_cursor = watch_cursor % map.region.neighborhoods.size()
		var neighborhood = map.region.neighborhoods[watch_cursor]
		var stamp := _neighborhood_signature(neighborhood)
		if watched.has(neighborhood.id) and watched[neighborhood.id] != stamp:
			invalidate()
			watched[neighborhood.id] = stamp
			return
		watched[neighborhood.id] = stamp
		watch_cursor += 1
		if watch_cursor >= map.region.neighborhoods.size():
			return

## features_only keeps the map's feature data (source) current without building
## or showing tiles: the City level's 3D view draws its streets from it.
func tick(features_only: bool = false) -> void:
	if map.region == null:
		return
	var started := Time.get_ticks_usec()
	_reap_cpu_data()
	tick_id += 1
	transform = map._screen_transform()
	var ppk: float = map._map_scale() * map.zoom
	visible_world = map.world_bounds_of(Rect2(Vector2.ZERO, map.size))
	_watch_geometry(started + 200)
	var next_signature := signature()
	if next_signature != requested_signature and not _snapshot_running() and not _start_patch(next_signature):
		_start_snapshot(next_signature)
	_poll_workers()
	# Capture and publication share the budget. Once a mesh is ready, capture
	# must leave room for it instead of starving uploads for the entire city.
	# Loading has no active simulation/input workload. Spend up to 8 ms on
	# capture/publication there, then restore the normal 1 ms navigation budget.
	var budget:int=8000 if preparing_world else (EDIT_BUDGET_US if edit_capture and not snapshot.is_empty() else BUDGET_US)
	_capture_snapshot(started + (budget / 2 if not uploads.is_empty() else budget))
	_publish(started + budget)
	if not source.is_empty() and not features_only:
		var desired := maxi(0, floori(log(maxf(1.0, source.bounds.size.x * ppk / 512.0)) / log(2.0)))
		if desired > target_level and source.bounds.size.x * ppk / pow(2.0, target_level + 1) > 512.0 * 1.15:
			target_level = desired
		elif desired < target_level and source.bounds.size.x * ppk / pow(2.0, target_level) < 512.0 * 0.85:
			target_level = desired
		target_level = mini(target_level, 18)
		_select_chunks(ppk)
		_start_jobs()
		_update_traffic(started + 2000)
		_update_materials(ppk)
		_evict(started + 2000)
	last_tick_us = Time.get_ticks_usec() - started

## Whether a capture of the same world is still being taken or indexed. A
## newer state waits for it to publish rather than restart it: at fast speed a
## day passes before a capture finishes, and restarting every day published
## nothing, so streets opened while playing never appeared. A new world
## (other terrain) restarts at once.
## A road's section id where its treatments are drawn, "" where its class is.
static func _link_section(link) -> String:
	if link.treatments.is_empty():
		return ""
	var drawn: String = CrossSection.link_section(link)
	return drawn if drawn.begins_with("s:") else ""


static func _edge_section(layout, edge_id: int) -> String:
	if not layout.treatments.has(edge_id):
		return ""
	var drawn: String = CrossSection.edge_section(layout, edge_id)
	return drawn if drawn.begins_with("s:") else ""


## The sections of the streets changed since roads revision `since`, by the
## identities the capture gives them ({identity: section, "" for none}), if
## every road change since only changed streets' sections (policies:
## RegionData.street_section_edits); null if any did more.
static func section_changes(region, since: int):
	var links: Dictionary = {}
	var edges: Dictionary = {}
	for revision in range(since + 1, region.road_geometry_revision + 1):
		var edit = region.street_section_edits.get(revision)
		if edit == null:
			return null
		for id in edit.links:
			links[int(id)] = true
		for neighborhood_id in edit.edges:
			for edge_id in edit.edges[neighborhood_id]:
				edges[Vector2i(int(neighborhood_id), int(edge_id))] = true
	var sections: Dictionary = {}
	if not links.is_empty():
		for link in region.road_links:
			if links.has(link.id):
				sections["road:%d" % link.id] = _link_section(link)
	for edge in edges:
		var layout = region.neighborhoods[edge.x].street_layout
		if layout != null and edge.y < layout.edges.size():
			sections["street:%d:%d" % [edge.x, edge.y]] = _edge_section(layout, edge.y)
	return sections


## Patches the streets a policy changed into the source (MapGeometry.patch_
## source, on a worker) instead of capturing the world again, when nothing
## else about the world changed. False if it cannot.
func _start_patch(next_signature: String) -> bool:
	if source.is_empty() or source.get("base_only", false) or not snapshot.is_empty() or source.get("terrain") != map.region.terrain:
		return false
	# Many features stood in for: the whole map prepared again drops them.
	if int(source.get("removed_count", 0)) * 2 > source.features.size():
		return false
	if workers.size() + map.terrain_detail_workers.size() >= MAX_WORKERS:
		return false
	# The same world but for its roads' revision.
	var now: PackedStringArray = next_signature.split(":")
	var then: PackedStringArray = String(source.get("signature", "")).split(":")
	if now.size() != then.size() or now.size() < 2:
		return false
	for index in range(now.size()):
		if index != 1 and now[index] != then[index]:
			return false
	var sections = section_changes(map.region, int(then[1]))
	if sections == null:
		return false
	epoch += 1
	requested_signature = next_signature
	captured_roads = map.region.road_geometry_revision
	# The districts whose layouts the policy copied are as watched.
	for identity in sections:
		if String(identity).begins_with("street:"):
			var neighborhood = map.region.neighborhoods[int(String(identity).get_slice(":", 1))]
			watched[neighborhood.id] = _neighborhood_signature(neighborhood)
	var thread := Thread.new()
	var old: Dictionary = source
	var job_epoch: int = epoch
	var job := func() -> Dictionary:
		var patched: Dictionary = Geometry.patch_source(old, sections)
		patched.epoch = job_epoch
		patched.baseline_epoch = old.get("epoch", -1)
		patched.signature = next_signature
		return patched
	if thread.start(job, Thread.PRIORITY_LOW) != OK:
		return false
	workers.append({"thread": thread, "kind": "patch", "epoch": epoch})
	return true


func _snapshot_running() -> bool:
	if snapshot_region == null or map.region.terrain != snapshot_region.terrain:
		return false
	if not snapshot.is_empty():
		return true
	for worker in workers:
		if worker.kind in ["index", "base_index", "patch"] and int(worker.epoch) == epoch:
			return true
	return false

func _start_snapshot(next_signature: String) -> void:
	var old_data:Dictionary={"region":snapshot_region,"snapshot":snapshot}
	epoch += 1
	requested_signature = next_signature
	snapshot_region = map.region
	edit_capture = captured_roads >= 0 and snapshot_region.road_geometry_revision != captured_roads and source.get("terrain") == snapshot_region.terrain
	captured_roads = snapshot_region.road_geometry_revision
	var bounds: Rect2 = snapshot_region.jurisdictions[0].bounds_km
	var width: float = pow(2.0, ceilf(log(maxf(bounds.size.x, bounds.size.y)) / log(2.0)))
	var same_terrain: bool = source.get("terrain") == snapshot_region.terrain
	if not same_terrain:
		# Empty areas in a new world produce no changed-feature bounds. Keeping
		# old chunks there would draw the previous world's roads over new sea.
		for chunk in chunks.values():
			for node in chunk.nodes:
				node.hide()
				retire.append(node)
		for upload in uploads:
			for node in upload.nodes:
				node.hide()
				retire.append(node)
		old_data["source"]=source
		old_data["uploads"]=uploads
		source={}
		uploads=[]
		chunks.clear()
		requests.clear()
		watched.clear()
		watch_cursor=0
		cache_bytes=0
		target_level=0
		traffic_slots={}
		traffic_image=null
		traffic_texture=null
		previous_texture=null
		traffic_signature=""
		traffic_pending=false
	snapshot = {"features": [], "interchanges":{}, "bounds": Rect2(bounds.position, Vector2.ONE * width), "terrain": snapshot_region.terrain, "epoch": epoch, "slots": source.get("slots", {}).duplicate() if same_terrain else {}, "previous": source.get("fingerprints", {}) if same_terrain else {}, "local_slots": [], "signature": next_signature}
	snapshot_cursor = 0
	snapshot_stage = 0
	neighborhood_part = 0
	reservation_part = 0
	base_snapshot_started = false
	snapshot["prepared_buildings"]=source.get("prepared_buildings",{}) if same_terrain else {}
	snapshot["street_marks"]=source.get("street_marks",{}) if same_terrain else {}
	snapshot["unprinted"]=source.get("unprinted",{}) if same_terrain else {}
	# The source its changes are found against (fingerprints): views that drew
	# that one redraw only where things changed.
	snapshot["baseline_epoch"]=source.get("epoch",-1) if same_terrain else -1
	_retire_cpu_data(old_data)

func _capture_snapshot(deadline: int) -> void:
	if snapshot.is_empty():
		return
	while Time.get_ticks_usec() < deadline:
		var region = snapshot_region
		match snapshot_stage:
			0:
				if snapshot_cursor >= region.road_links.size():
					_next_stage()
					continue
				var link = region.road_links[snapshot_cursor]
				var style: int = Style.road_style(link)
				var limits: Vector2 = Style.road_range(style, link.map_major)
				var slot: int = snapshot.slots.get(link.id, snapshot.slots.size())
				snapshot.slots[link.id] = slot
				snapshot.features.append({"identity": "road:%d" % link.id, "kind": "line", "layer": "roads", "points": link.points.duplicate(), "lanes": link.lanes_per_direction, "highway": link.road_class == "Highway", "road_class": link.road_class, "slot": slot, "min_ppk": limits.x, "fade": limits, "style": style, "junctions": link.junctions.duplicate(true), "crossings": link.crossings.duplicate(true), "terrain_spans": link.terrain_spans.duplicate(true)})
				var feature:Dictionary=snapshot.features[-1]
				var drawn:String=_link_section(link)
				if not drawn.is_empty(): feature["section"]=drawn # treated: its strips are drawn
				feature["from_node"]=link.from_node_id
				feature["to_node"]=link.to_node_id
				var contacts:Array=[link.from_node_id,link.to_node_id]
				for junction in link.junctions: contacts.append(junction.node_id)
				for id in contacts:
					if region.road_nodes[id].is_interchange: snapshot.interchanges[id]=region.road_nodes[id].position_km
				snapshot.features[-1]["street_name"]=link.street_name
				snapshot.features[-1]["urban"]=link.managed_neighborhood_id>=0 or (link.length_km<2.0 and region.road_nodes[link.from_node_id].city_id==region.road_nodes[link.to_node_id].city_id and region.road_nodes[link.from_node_id].is_urban_street and region.road_nodes[link.to_node_id].is_urban_street)
			1:
				if snapshot_cursor >= region.jurisdictions.size():
					_next_stage()
					continue
				var area = region.jurisdictions[snapshot_cursor]
				if area.kind == "Neighborhood" and (area.neighborhood_ids.is_empty() or region.neighborhoods[area.neighborhood_ids[0]].street_layout == null):
					snapshot_cursor += 1
					continue
				var polygon: PackedVector2Array = area.polygon_km.duplicate()
				# Districts joined into one (DistrictTemplates.join) share
				# one border, drawn round the group by its first district.
				if area.kind == "Neighborhood" and not area.neighborhood_ids.is_empty():
					polygon = _group_border(region, region.neighborhoods[area.neighborhood_ids[0]], polygon)
				if not polygon.is_empty():
					polygon.append(polygon[0])
					snapshot.features.append({"identity": "border:%d" % area.id, "kind": "line", "layer": "borders", "points": polygon, "min_ppk": 25.0 if area.kind == "Neighborhood" else (3.0 if area.kind == "City" else 0.0), "pixels": 1.0})
			2:
				if snapshot_cursor >= region.terrain.rivers.size():
					_next_stage()
					continue
				var river: Dictionary = region.terrain.rivers[snapshot_cursor]
				snapshot.features.append({"identity": "river:%d" % snapshot_cursor, "kind": "line", "layer": "water", "points": river.points.duplicate(), "meters": float(river.width_km) * 1000.0, "pixels": 1.0, "slot": -2, "widths": river.get("widths_km", PackedFloat32Array()).duplicate(), "fade": Style.river_range(float(river.width_km)), "min_ppk": Style.river_range(float(river.width_km)).x})
			3:
				if snapshot_cursor >= region.terrain.lakes.size():
					_next_stage()
					continue
				var lake: Dictionary = region.terrain.lakes[snapshot_cursor]
				snapshot.features.append({"identity": "lake:%d" % snapshot_cursor, "kind": "block", "layer": "water", "points": lake.polygon.duplicate(), "color": Style.WATER})
			4:
				# On a new world, roads/rivers/interchanges need no building
				# inventory. Publish this small immutable snapshot while the
				# budgeted city capture continues, then refine it in place.
				if source.is_empty() and not base_snapshot_started:
					if workers.size() + map.terrain_detail_workers.size() >= MAX_WORKERS: return
					var base_thread := Thread.new()
					var base_source:Dictionary=snapshot.duplicate(true)
					base_source["base_only"]=true
					if base_thread.start(Callable(Geometry, "index_source").bind(base_source), Thread.PRIORITY_LOW) == OK:
						workers.append({"thread":base_thread,"kind":"base_index","epoch":epoch})
						base_snapshot_started = true
					else: return
				if snapshot_cursor >= region.neighborhoods.size():
					_next_stage()
					continue
				if not _capture_neighborhood(region.neighborhoods[snapshot_cursor]):
					continue
			5:
				if snapshot_cursor >= region.road_reservations.size():
					_next_stage()
					continue
				var reservation: Dictionary = region.road_reservations[snapshot_cursor]
				if reservation_part < reservation.masks.size():
					snapshot.features.append({"identity": "clearance:%d:%d" % [snapshot_cursor, reservation_part], "kind": "block", "layer": "clearance", "points": reservation.masks[reservation_part].duplicate(), "color": Color("24343b"), "min_ppk": 25.0})
					reservation_part += 1
					continue
				reservation_part = 0
			_:
				if workers.size() + map.terrain_detail_workers.size() >= MAX_WORKERS:
					return
				# Keep the final source after the early source, regardless of
				# worker completion order. Unchanged water/roads reuse meshes.
				if workers.any(func(worker):return worker.kind == "base_index"): return
				var thread := Thread.new()
				if source.get("epoch",-1) == epoch:
					snapshot.previous = source.get("fingerprints",{})
					snapshot.unprinted = source.get("unprinted",{})
					snapshot.baseline_epoch = source.get("epoch",-1)
				var owned := snapshot
				snapshot = {}
				if thread.start(Callable(Geometry, "index_source").bind(owned), Thread.PRIORITY_LOW) == OK:
					workers.append({"thread": thread, "kind": "index", "epoch": epoch})
				else:
					snapshot = owned
				return
		snapshot_cursor += 1

func _next_stage() -> void:
	snapshot_stage += 1
	snapshot_cursor = 0

func _capture_neighborhood(neighborhood) -> bool:
	var layout = neighborhood.street_layout
	var plan = neighborhood.development_plan
	if layout == null or plan == null:
		neighborhood_part = 0
		return true
	# Capture one edge/block per budget check, not an entire district at once.
	if neighborhood_part == 0:
		watched[neighborhood.id] = _neighborhood_signature(neighborhood)
		neighborhood_masks = []
		for reservation in snapshot_region.road_reservations:
			if reservation.bounds.intersects(layout.bounds):
				neighborhood_masks.append_array(reservation.masks)
	if neighborhood_part < layout.edges.size():
		var edge_id: int = neighborhood_part
		neighborhood_part += 1
		if layout.classes[edge_id] == "Local" and not layout.closed_edges.has(edge_id) and layout.phases[edge_id] <= plan.completed_phase:
			var edge: Vector2 = layout.edges[edge_id]
			var points: PackedVector2Array = layout.edge_paths.get(edge_id, PackedVector2Array([layout.nodes[int(edge.x)], layout.nodes[int(edge.y)]]))
			var address := Vector2i(neighborhood.id, edge_id)
			var slot: int = snapshot.slots.get(address, snapshot.slots.size())
			snapshot.slots[address] = slot
			snapshot.local_slots.append(address)
			snapshot.features.append({"slot": slot, "identity": "street:%d:%d" % [neighborhood.id, edge_id], "kind": "line", "layer": "roads", "points": points.duplicate(), "lanes": 1, "local": true, "style": Style.RoadStyle.LOCAL, "fade": Style.road_range(Style.RoadStyle.LOCAL), "min_ppk": 110.0})
			var drawn: String = _edge_section(layout, edge_id)
			if not drawn.is_empty():
				snapshot.features[-1]["section"] = drawn
			var name_key:=preload("res://scripts/simulation/street_names.gd").local_key(neighborhood.city_id,points)
			snapshot.features[-1]["street_name"]=layout.street_names.get(name_key,"")
			snapshot.features[-1]["separated"]=layout.grade_separated_edges.has(edge_id)
		return false
	var block_id: int = neighborhood_part - layout.edges.size()
	if block_id >= layout.blocks.size():
		var building_id:int=block_id-layout.blocks.size()
		if neighborhood.building_model_version>0 and building_id<neighborhood.buildings.size():
			neighborhood_part+=1
			var building:Dictionary=neighborhood.buildings[building_id]
			if building.state!="Planned":
				snapshot.features.append({"identity":"building:"+building.id,"kind":"building_inventory","layer":"buildings","points":building.parcel,"apron":building.get("apron",[]).duplicate(),"footprints":building.footprints.duplicate(),"constructing":building.state=="Constructing","color":map.urban_layer.ZoneColors[building.zone],"min_ppk":100.0})
				var parcel:PackedVector2Array=building.parcel.duplicate()
				parcel.append(parcel[0])
				snapshot.features.append({"identity":"parcel:"+building.id,"kind":"line","layer":"street_details","points":parcel,"meters":.10,"pixels":.6,"slot":-9,"min_ppk":500.0})
			return false
		neighborhood_part = 0
		return true
	neighborhood_part += 1
	var block: Dictionary = layout.blocks[block_id]
	if int(block.phase) > plan.completed_phase or block.get("demolished", false):
		return false
	snapshot.features.append({"identity": "block:%d:%d" % [neighborhood.id, block_id], "kind": "block", "layer": "blocks", "points": block.polygon.duplicate(), "color": Style.block_color(block), "urban_fill": not block.park, "min_ppk": 0.0})
	if not block.park:
		var walks: Array = Geometry.ParcelGeometry.walk_polygons(block)
		for walk_id in range(walks.size()):
			snapshot.features.append({"identity": "walk:%d:%d:%d" % [neighborhood.id, block_id, walk_id], "kind": "block", "layer": "sidewalks", "points": walks[walk_id], "color": Style.SIDEWALK, "min_ppk": 500.0})
	if neighborhood.building_model_version>0: return false
	if block.park or block_id >= neighborhood.block_zoning.size() or neighborhood.block_zoning[block_id] == 0:
		return false
	var code: int = neighborhood.block_zoning[block_id] - 1
	var zone: String = ["Residential", "Commercial", "Office", "Mixed", "Industry"][code / 3]
	var developed: float = neighborhood.built_fraction
	if int(block.get("redevelopment_day", -1)) >= 0:
		developed = minf(developed, clampf(float(snapshot_region.current_day_key - int(block.redevelopment_day)) / 180.0, 0.0, 1.0))
	snapshot.features.append({"identity": "building:%d:%d" % [neighborhood.id, block_id], "kind": "buildings", "layer": "buildings", "points": block.polygon.duplicate(), "block": block.duplicate(true), "zone": zone, "density": code % 3, "character": neighborhood.character_profile, "developed": developed, "masks": neighborhood_masks, "color": map.urban_layer.ZoneColors[zone], "min_ppk": 200.0})
	return false

## The border to draw for a district: none for one joined to another, the
## outline round the whole group for a group's first district.
func _group_border(region, neighborhood, polygon: PackedVector2Array) -> PackedVector2Array:
	if neighborhood.fused_with >= 0:
		return PackedVector2Array()
	var members: Array = [polygon]
	for other in region.neighborhoods:
		if other.fused_with == neighborhood.id:
			members.append(region.jurisdictions[other.jurisdiction_id].polygon_km)
	if members.size() == 1:
		return polygon
	return DistrictTemplates._union(members)

func _poll_workers() -> void:
	for i in range(workers.size() - 1, -1, -1):
		var job: Dictionary = workers[i]
		if job.thread.is_alive():
			continue
		var result: Dictionary = job.thread.wait_to_finish()
		workers.remove_at(i)
		if int(job.epoch) != epoch:
			discarded_count += 1
			var discarded:Dictionary={"result":result}
			result={}
			_retire_cpu_data(discarded)
			continue
		if job.kind in ["index", "base_index", "patch"]:
			if job.kind == "index" and source.get("base_only",false):
				# The final source adds local streets/junction context. Reject
				# still-running coarse-source jobs even though the world itself
				# has not changed; they must not overwrite refined road meshes.
				epoch += 1
				result.epoch = epoch
			# Old chunks remain visible until their replacements are published.
			var old_source:Dictionary={"source":source}
			source = result
			for id in chunks:
				var fields: PackedStringArray = id.split(":")
				var key := Vector3i(int(fields[1]), int(fields[2]), int(fields[3]))
				var rect := Geometry.tile_rect(source.bounds, key)
				var dirty := false
				for changed_rect in source.changed.get(fields[0], []):
					if rect.intersects(changed_rect):
						dirty = true
						break
				if not dirty:
					chunks[id].epoch = epoch
			requests.clear()
			var resized: bool = traffic_image == null or traffic_slots.size() != source.slots.size()
			traffic_slots = source.slots
			traffic_signature = ""
			if resized:
				_setup_traffic()
			_retire_cpu_data(old_source)
		else:
			for packet in result.get("results", [result]):
				packet["part"] = 0
				packet["nodes"] = []
				packet["bytes"] = 0
				_enqueue_upload(packet)

func _chunk_id(key: Vector3i, layer: String) -> String:
	return "%s:%d:%d:%d" % [layer, key.x, key.y, key.z]

func _request(key: Vector3i, layer: String) -> void:
	var id := _chunk_id(key, layer)
	if chunks.has(id) and chunks[id].epoch == epoch:
		return
	if not requests.has(id):
		requests[id] = {"key": key, "layer": layer, "epoch": epoch, "running": false}

func _select_chunks(ppk: float) -> void:
	for entry in chunks.values():
		entry.wanted = false
	visible_buildings = 0
	visible_streets = 0
	visible_districts = 0
	for layer in LAYERS:
		if source.get("base_only",false) and layer not in ["water","roads","structures","borders"]: continue
		var minimum: float = 100.0 if layer == "buildings" else 0.0
		if ppk < minimum:
			continue
		# Request the destination LOD immediately, not a staircase of parents.
		if layer in ["roads", "water", "borders", "blocks"]:
			_request(Vector3i.ZERO, layer)
		var width: float = source.bounds.size.x / pow(2.0, target_level)
		var count: int = int(pow(2.0, target_level))
		var first := Vector2i((visible_world.position - source.bounds.position) / width).clamp(Vector2i.ZERO, Vector2i.ONE * (count - 1))
		var last := Vector2i((visible_world.end - source.bounds.position) / width).clamp(Vector2i.ZERO, Vector2i.ONE * (count - 1))
		for y in range(maxi(0,first.y - 1), mini(count,last.y + 2)):
			for x in range(maxi(0,first.x - 1), mini(count,last.x + 2)):
				_request(Vector3i(target_level,x,y), layer)
		var coverage := _coverage(Vector3i.ZERO, layer)
		for id in coverage.ids:
			chunks[id].wanted = true
	for entry in chunks.values():
		for node in entry.nodes:
			node.visible = entry.wanted
		if entry.wanted:
			entry.used = tick_id
			visible_buildings += entry.get("buildings", 0)
			visible_streets += entry.get("streets", 0)
			visible_districts += entry.get("districts", 0)

func _coverage(key: Vector3i, layer: String) -> Dictionary:
	var rect := Geometry.tile_rect(source.bounds, key)
	if not rect.intersects(visible_world):
		return {"ids": [], "complete": true}
	var id := _chunk_id(key, layer)
	if key.x >= target_level:
		return {"ids": [id] if chunks.has(id) else [], "complete": chunks.has(id)}
	var ids: Array = []
	var complete := true
	for y in range(2):
		for x in range(2):
			var child := _coverage(Vector3i(key.x + 1,key.y * 2 + x,key.z * 2 + y),layer)
			ids.append_array(child.ids)
			complete = complete and child.complete
	if not complete and chunks.has(id) and not chunks[id].nodes.is_empty():
		return {"ids": [id], "complete": true}
	return {"ids": ids, "complete": complete}

func _job_priority(job: Dictionary) -> float:
	var rect := Geometry.tile_rect(source.bounds, job.key)
	var visible := rect.intersects(visible_world)
	var priority: float = 0.0 if visible else 100.0
	if job.key.x == 0:
		priority -= 10.0
	priority += JOB_LAYERS.find(job.layer)
	return priority + minf(0.9, rect.get_center().distance_to(visible_world.get_center()) / maxf(1.0,visible_world.size.length()) * 0.1)

func _start_jobs() -> void:
	if map.terrain_base_pending or source.epoch != epoch:
		return
	if workers.size() + map.terrain_detail_workers.size() >= MAX_WORKERS:
		return
	var pending: Array = []
	for id in requests.keys():
		var job: Dictionary = requests[id]
		if job.running or job.epoch != epoch:
			continue
		var rect := Geometry.tile_rect(source.bounds, job.key)
		if not rect.intersects(visible_world.grow(rect.size.x)) or job.key.x not in [0, target_level]:
			requests.erase(id)
			continue
		job["priority"] = _job_priority(job)
		pending.append(id)
	pending.sort_custom(func(a: String, b: String) -> bool: return requests[a].priority < requests[b].priority)
	while not pending.is_empty() and workers.size() + map.terrain_detail_workers.size() < MAX_WORKERS:
		var batch: Array = []
		var ids: Array = []
		var first: Dictionary = requests[pending[0]]
		var limit := 1 if first.layer == "buildings" else 4
		while not pending.is_empty() and batch.size() < limit:
			var id: String = pending[0]
			# A visible tile must not wait for an offscreen tile in its batch.
			if requests[id].layer != first.layer or (requests[id].priority >= 100.0) != (first.priority >= 100.0):
				break
			pending.pop_front()
			ids.append(id)
			batch.append(requests[id].duplicate())
		var thread := Thread.new()
		if thread.start(Callable(Geometry, "build_batch").bind(source, batch), Thread.PRIORITY_LOW) == OK:
			for id in ids:
				requests[id].running = true
			workers.append({"thread": thread, "kind": "chunks", "epoch": epoch,"ids":ids})
			build_count += batch.size()


func _publish(deadline: int) -> void:
	var started := Time.get_ticks_usec()
	# Priorities are cached in a heap. Sorting the whole backlog every frame
	# could consume the entire upload budget and permanently starve all meshes.
	_prepare_upload_heap()
	while not uploads.is_empty() and Time.get_ticks_usec() < deadline:
		var result: Dictionary = uploads[0]
		if result.epoch != epoch:
			for node in result.nodes:
				retire.append(node)
			_pop_upload()
			continue
		if result.part < result.parts.size():
			var part: Dictionary = result.parts[result.part]
			var arrays: Array = []
			arrays.resize(Mesh.ARRAY_MAX)
			arrays[Mesh.ARRAY_VERTEX] = part.vertices
			arrays[Mesh.ARRAY_TEX_UV] = part.uv
			var tile_bounds := Geometry.tile_rect(source.bounds, result.key)
			var flags := 0
			# Line metadata uses float custom attributes, not clamped vertex colors.
			var is_line: bool = part.get("line", false)
			if is_line:
				arrays[Mesh.ARRAY_CUSTOM0] = part.colors.to_byte_array().to_float32_array()
				var styles:PackedFloat32Array=part.styles.duplicate()
				var tile_meta:int=1+result.key.x+32*(result.key.y>>16)+128*(result.key.z>>16)
				for vertex in range(part.vertices.size()): styles[vertex*4]*=tile_meta
				arrays[Mesh.ARRAY_CUSTOM1] = styles
				# Vertex metadata avoids Godot's finite global instance-uniform
				# buffer, including for retained/offscreen and retiring meshes.
				var tiles:=PackedColorArray()
				tiles.resize(part.vertices.size())
				tiles.fill(Color((result.key.y&255)/255.0,((result.key.y>>8)&255)/255.0,(result.key.z&255)/255.0,((result.key.z>>8)&255)/255.0))
				arrays[Mesh.ARRAY_COLOR]=tiles
				flags = (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT) | (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT)
			else:
				arrays[Mesh.ARRAY_COLOR] = part.colors
				var role:float={"water":0,"blocks":1,"buildings":2,"clearance":3,"roads":5,"junctions":6,"street_details":7}.get(result.layer,4)
				var roles:=PackedVector2Array()
				roles.resize(part.vertices.size())
				roles.fill(Vector2(role,0))
				arrays[Mesh.ARRAY_TEX_UV]=roles
			var mesh := ArrayMesh.new()
			mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, flags)
			if mesh.get_surface_count() == 0:
				for failed_node in result.nodes:
					retire.append(failed_node)
				requests.erase(_chunk_id(result.key, result.layer))
				_pop_upload()
				push_error("Map mesh upload failed; retaining previous coverage.")
				continue
			var node := MeshInstance2D.new()
			mesh.custom_aabb = AABB(Vector3(tile_bounds.position.x, tile_bounds.position.y, 0.0), Vector3(tile_bounds.size.x, tile_bounds.size.y, 0.0))
			node.mesh = mesh
			node.visible = false
			node.z_index = LAYERS.find(result.layer) * 2
			if is_line:
				node.material = line_material
			else:
				node.material = fill_material
			add_child(node)
			result.nodes.append(node)
			result.bytes += part.vertices.size() * (52 if is_line else 32)
			result.parts[result.part] = {} # Release CPU arrays as each part reaches the GPU.
			result.part += 1
			continue
		var id := _chunk_id(result.key, result.layer)
		if chunks.has(id):
			cache_bytes -= int(chunks[id].bytes)
			for node in chunks[id].nodes:
				node.hide()
				retire.append(node)
		chunks[id] = {"nodes": result.nodes, "epoch": result.epoch, "bytes": result.bytes, "used": tick_id, "wanted": false, "buildings": result.buildings, "streets": result.streets, "districts": result.districts}
		cache_bytes += result.bytes
		requests.erase(id)
		_pop_upload()
		publish_count += 1
	last_publish_us = Time.get_ticks_usec() - started


func _prepare_upload_heap() -> void:
	if upload_heap_count == uploads.size() and upload_epoch == epoch and upload_view == visible_world: return
	upload_epoch = epoch
	upload_view = visible_world
	for packet in uploads: packet["upload_priority"] = _job_priority(packet)
	# Bottom-up heap construction is linear and happens only after navigation,
	# a source replacement, or a caller directly supplying upload packets.
	for i in range(uploads.size() / 2 - 1, -1, -1): _sift_upload_down(i)
	upload_heap_count = uploads.size()


func _enqueue_upload(packet: Dictionary) -> void:
	_prepare_upload_heap()
	packet["upload_priority"] = _job_priority(packet)
	var cursor: int = uploads.size()
	uploads.append(packet)
	while cursor > 0:
		var parent: int = (cursor - 1) / 2
		if uploads[parent].upload_priority <= packet.upload_priority: break
		uploads[cursor] = uploads[parent]
		cursor = parent
	uploads[cursor] = packet
	upload_heap_count = uploads.size()


func _pop_upload() -> void:
	var last: Dictionary = uploads.pop_back()
	if not uploads.is_empty():
		uploads[0] = last
		_sift_upload_down(0)
	upload_heap_count = uploads.size()


func _sift_upload_down(cursor: int) -> void:
	var packet: Dictionary = uploads[cursor]
	while cursor * 2 + 1 < uploads.size():
		var child: int = cursor * 2 + 1
		if child + 1 < uploads.size() and uploads[child + 1].upload_priority < uploads[child].upload_priority: child += 1
		if uploads[child].upload_priority >= packet.upload_priority: break
		uploads[cursor] = uploads[child]
		cursor = child
	uploads[cursor] = packet

func _evict(deadline: int) -> void:
	if cache_bytes > CACHE_BYTES or chunks.size() > 768:
		var oldest := ""
		var age := tick_id
		for id in chunks:
			var entry: Dictionary = chunks[id]
			if not entry.wanted and entry.used < age and not id.ends_with(":0:0:0"):
				oldest = id
				age = entry.used
		if oldest != "":
			for node in chunks[oldest].nodes:
				retire.append(node)
			cache_bytes -= int(chunks[oldest].bytes)
			chunks.erase(oldest)
	while not retire.is_empty() and Time.get_ticks_usec() < deadline:
		var node: Node = retire.pop_back()
		node.free()

func _setup_traffic() -> void:
	traffic_image = Image.create(256, maxi(2, ceili(float(traffic_slots.size()) / 256.0) * 2), false, Image.FORMAT_RGBA8)
	traffic_image.fill(Color("647687"))
	traffic_texture = ImageTexture.create_from_image(traffic_image)
	previous_texture = traffic_texture
	traffic_cursor = 0
	traffic_pending = false
	traffic_next = 0

func _update_traffic(deadline: int) -> void:
	var now := Time.get_ticks_msec()
	if traffic_image == null or not map.show_traffic_overlay:
		return
	var stamp: String = "%d:%d:%d:%f:%f:%d:%d:%d:%f:%d" % [map.road_traffic_mode, map.selected_hour, map.recorded_bin, map.hour_fraction, map.day_road_fraction, map.road_history_current_hour, map.live_traffic_state.unix_seconds if map.live_traffic_state != null else 0, map.current_day_road_summary.size(), map.road_history_fraction, traffic_revision]
	if not traffic_pending:
		if now < traffic_next or stamp == traffic_signature:
			return
		traffic_signature = stamp
		traffic_pending = true
		traffic_cursor = 0
	var road_count: int = map.region.road_links.size()
	while traffic_cursor < road_count and Time.get_ticks_usec() < deadline:
		var link = map.region.road_links[traffic_cursor]
		var slot: int = traffic_slots.get(link.id, -1)
		if slot >= 0:
			var load: Vector3 = map._road_load_ratio(traffic_cursor, link)
			for direction in range(2):
				traffic_image.set_pixel(slot % 256, (slot / 256) * 2 + direction, map._congestion_color(load[direction]) if load.z > 0.0 else Color("647687"))
		traffic_cursor += 1
	while traffic_cursor >= road_count and traffic_cursor < road_count + source.local_slots.size() and Time.get_ticks_usec() < deadline:
		var address: Vector2i = source.local_slots[traffic_cursor - road_count]
		var slot: int = traffic_slots[address]
		var color := Color("89978e")
		if map.live_traffic_state != null:
			var record: Dictionary = map.live_traffic_state.local_districts.get(address.x, {})
			if not record.is_empty() and address.y < record.queues.size():
				var rate: Vector2 = LocalTraffic.edge_rate(record, address.y)
				var queue: Vector2 = record.queues[address.y]
				color = map._congestion_color(maxf(rate.x, rate.y) / record.capacity + (queue.x + queue.y) / 100.0).lerp(Color("84928b"), 0.5)
		for direction in range(2):
			traffic_image.set_pixel(slot % 256, (slot / 256) * 2 + direction, color)
		traffic_cursor += 1
	if traffic_cursor == road_count + source.local_slots.size():
		var reusable := previous_texture
		previous_texture = traffic_texture
		if reusable == previous_texture:
			traffic_texture = ImageTexture.create_from_image(traffic_image)
		else:
			traffic_texture = reusable
			traffic_texture.update(traffic_image)
		traffic_published = now
		traffic_next = now + 67
		traffic_pending = false

func _update_materials(ppk: float) -> void:
	fill_material.set_shader_parameter("pixels_per_km", ppk)
	fill_material.set_shader_parameter("zoning", map.map_mode == "Zoning")
	fill_material.set_shader_parameter("traffic_enabled",map.show_traffic_overlay)
	var mix_value: float = clampf(float(Time.get_ticks_msec() - traffic_published) / 67.0, 0.0, 1.0)
	for material in current_materials:
		material.set_shader_parameter("tile_origin",source.bounds.position)
		material.set_shader_parameter("tile_extent",source.bounds.size.x)
		material.set_shader_parameter("pixels_per_km", ppk)
		material.set_shader_parameter("traffic_enabled", map.show_traffic_overlay)
		material.set_shader_parameter("trips", map.map_mode == "Trips")
		material.set_shader_parameter("traffic_previous", previous_texture)
		material.set_shader_parameter("traffic_current", traffic_texture)
		material.set_shader_parameter("traffic_mix", mix_value)
		material.set_shader_parameter("traffic_height", traffic_image.get_height())
		material.set_shader_parameter("selected_slot", traffic_slots.get(map.selected_local_street if map.selected_local_street.x >= 0 else map.selected_road_link_id, -1))

func is_settled() -> bool:
	return not source.is_empty() and source.epoch == epoch and snapshot.is_empty() and workers.is_empty() and uploads.is_empty() and requests.is_empty()
