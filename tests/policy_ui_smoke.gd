extends SceneTree
## The policy tool (G5): in the Zoning view, pick a policy and an area, place
## it with a map click, see it listed with its trade-off card, and remove it.

const Fixture = preload("res://tests/ui_fixture.gd")
const Policies = preload("res://scripts/simulation/growth_policies.gd")

var errors := PackedStringArray()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = await Fixture.attach(self)
	main.playing = false
	main.dev_mode_enabled = true
	main.region.dev_mode = true
	main._on_map_mode_selected(2)
	main._refresh_review_queue()
	await process_frame
	if not main.policy_controls.visible:
		errors.append("The policy tool is not shown in the Zoning view")
	var district = null
	for neighborhood in main.region.neighborhoods:
		if neighborhood.city_id == main.region.start_city_id and neighborhood.initially_developed:
			district = neighborhood
			break
	main.policy_kind_input.select(Policies.ORDER.find("height_limit"))
	main.policy_kind_input.item_selected.emit(main.policy_kind_input.selected)
	main.policy_place_button.button_pressed = true
	if not main.map_view.policy_placing:
		errors.append("Place on map did not arm the map")
	main.map_view.policy_point_clicked.emit(district.position_km)
	while not main.deferred_region_edits.is_empty() or main._region_snapshot_busy():
		await process_frame
	if main.region.growth_policies.size() != 1 or main.region.growth_policies[0].kind != "height_limit":
		errors.append("Clicking a district did not add a height limit: %s" % main.policy_status.text)
	elif main.policy_list.item_count != 1:
		errors.append("The new policy is not listed")
	else:
		main.policy_list.select(0)
		main.policy_list.item_selected.emit(0)
		if not main.inspector.get_parsed_text().contains("Trade-off"):
			errors.append("The policy card does not show its trade-off")
		main._remove_selected_policy()
		while not main.deferred_region_edits.is_empty() or main._region_snapshot_busy():
			await process_frame
		if not main.region.growth_policies.is_empty():
			errors.append("Remove policy left it in place")
	if main.map_view.policy_placing:
		errors.append("The map is still placing after a policy was set")
	main.queue_free()
	if errors.is_empty():
		print("Policy tool: PASS")
		quit(0)
	else:
		for message in errors:
			push_error(message)
		quit(1)
