extends RefCounted

class FixtureMain:
	extends "res://scripts/main.gd"
	var fixture_size := 0
	var fixture_seed := 1729
	func _ready() -> void:
		set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		get_window().min_size = Vector2i(1024, 700)
		generation_rng.seed = fixture_seed
		_build_interface()
		map_size_selector.select(fixture_size)
		_generate_region(fixture_seed)

static func attach_small(tree: SceneTree):
	return await attach(tree, 0)

static func attach(tree: SceneTree, size_index: int, seed_value:int=1729):
	var main = FixtureMain.new()
	main.fixture_size = size_index
	main.fixture_seed = seed_value
	tree.root.add_child(main)
	while main.generation_start_pending or main.generation_thread != null or main.generation_render_pending:
		await tree.process_frame
	return main

static func settle_map(tree: SceneTree, map, timeout_ms: int = 15000) -> bool:
	await tree.process_frame
	var deadline := Time.get_ticks_msec() + timeout_ms
	if map.world_hidden:
		# The City level draws its world in the 3D view behind the map.
		var view = map.get_parent().city_view
		while not view.is_ready() and Time.get_ticks_msec() < deadline:
			await tree.process_frame
		await tree.process_frame
		return view.is_ready()
	while not map.chunk_renderer.is_settled() and Time.get_ticks_msec() < deadline:
		await tree.create_timer(0.005).timeout
	await tree.process_frame
	return map.chunk_renderer.is_settled()
