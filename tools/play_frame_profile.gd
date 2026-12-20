extends SceneTree
## Frame times while the game plays in the City level, at each speed, on the
## 2D map and in the 3D view (overview and street level), and which node's
## _process the slow frames went to. Run with a graphical renderer:
##
##   Godot_console.exe --path <project> --script res://tools/play_frame_profile.gd [-- --seconds=8]

const UiFixture = preload("res://tests/ui_fixture.gd")

var main
var stamps: PackedInt64Array = PackedInt64Array()
var watched: Array = []


## Stamps the time after the node before it in process order.
class Stamp:
	extends Node
	var tool
	var slot := 0
	func _process(_delta: float) -> void:
		tool.stamps[slot] = Time.get_ticks_usec()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1600, 1000)
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	var seconds := 8.0
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--seconds="):
			seconds = float(arg.trim_prefix("--seconds="))
	main = await UiFixture.attach_small(self)
	main.playing = false
	var city_area: int = main.region.city_jurisdiction_ids[main.region.start_city_id]
	main._navigate_to(city_area)
	for i in range(30):
		await process_frame
	await UiFixture.settle_map(self, main.map_view, 30000)
	_instrument()
	for speed in range(3):
		main._set_speed(speed)
		await _profile("2D map, speed %d" % (speed + 1), seconds)
	main.playing = false
	main.view_toggle.button_pressed = true
	var view = main.city_view
	var deadline: int = Time.get_ticks_msec() + 120000
	while not view.is_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	_instrument()
	for speed in range(3):
		main._set_speed(speed)
		await _profile("3D overview, speed %d" % (speed + 1), seconds)
	main.playing = false
	# Down among the streets, where cars, people and parked cars show.
	var focus: Vector2 = main.region.cities[main.region.start_city_id].center_km
	view.look_at_km(focus, 0.35)
	deadline = Time.get_ticks_msec() + 60000
	while not view.is_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	for i in range(60):
		await process_frame
	_instrument()
	for speed in range(3):
		main._set_speed(speed)
		await _profile("3D street level, speed %d" % (speed + 1), seconds)
	main.playing = false
	quit(0)


## Every processing node gets its own process priority with a stamp after
## it, so a frame's _process time can be split by node.
func _instrument() -> void:
	for node in watched:
		if is_instance_valid(node):
			node.process_priority = 0
	for child in root.get_children():
		if child is Stamp:
			child.queue_free()
	watched.clear()
	var stack: Array = [root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node.is_processing() and not node is Stamp and node.get_script() != null and node.has_method("_process"):
			watched.append(node)
		stack.append_array(node.get_children())
	stamps.resize(watched.size() + 1)
	var first := Stamp.new()
	first.tool = self
	first.process_priority = -1000000
	root.add_child(first)
	for i in range(watched.size()):
		watched[i].process_priority = 2 * i + 1
		var after := Stamp.new()
		after.tool = self
		after.slot = i + 1
		after.process_priority = 2 * i + 2
		root.add_child(after)


func _profile(label: String, seconds: float) -> void:
	var frames: Array[int] = []
	var by_node: Dictionary = {}
	var hitches: Array = []
	var started: int = Time.get_ticks_usec()
	var last: int = started
	while Time.get_ticks_usec() - started < int(seconds * 1000000.0):
		await process_frame
		var now: int = Time.get_ticks_usec()
		var frame: int = now - last
		last = now
		frames.append(frame)
		var spent: Array = []
		for i in range(watched.size()):
			var us: int = stamps[i + 1] - stamps[i]
			if us > 0 and is_instance_valid(watched[i]):
				var name: String = _name_of(watched[i])
				by_node[name] = int(by_node.get(name, 0)) + us
				spent.append([us, name])
		if frame > 25000:
			spent.sort_custom(func(a, b): return a[0] > b[0])
			hitches.append("%.0f ms (%s)" % [frame / 1000.0, ", ".join(spent.slice(0, 3).map(func(entry): return "%s %.1f" % [entry[1], entry[0] / 1000.0]))])
	var sorted: Array[int] = frames.duplicate()
	sorted.sort()
	var total := 0
	for f in frames:
		total += f
	var nodes: Array = by_node.keys()
	nodes.sort_custom(func(a, b): return by_node[a] > by_node[b])
	print("=== %s: %d frames, mean %.1f ms, p50 %.1f, p95 %.1f, p99 %.1f, max %.1f, >25ms: %d, rate %s" % [label, frames.size(), total / 1000.0 / frames.size(), sorted[sorted.size() / 2] / 1000.0, sorted[int(sorted.size() * 0.95)] / 1000.0, sorted[int(sorted.size() * 0.99)] / 1000.0, sorted[-1] / 1000.0, hitches.size(), main.rate_label.text])
	print("    _process per frame: %s" % ", ".join(nodes.slice(0, 6).map(func(n): return "%s %.2f ms" % [n, by_node[n] / 1000.0 / frames.size()])))
	for hitch in hitches.slice(0, 8):
		print("    hitch %s" % hitch)


func _name_of(node: Node) -> String:
	return node.get_script().resource_path.get_file().get_basename() if node.get_script() != null else node.get_class()
