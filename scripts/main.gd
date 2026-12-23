extends Control

const RegionGenerator = preload("res://scripts/simulation/region_generator.gd")
const StateGeography = preload("res://scripts/simulation/state_geography.gd")
const AccessibilityCalculator = preload("res://scripts/simulation/accessibility_calculator.gd")
const TripFlowCalculator = preload("res://scripts/simulation/trip_flow_calculator.gd")
const NeighborhoodDynamics = preload("res://scripts/simulation/neighborhood_dynamics.gd")
const FlowProfile = preload("res://scripts/simulation/flow_profile.gd")
const CalendarClock = preload("res://scripts/simulation/calendar_clock.gd")
const RegionData = preload("res://scripts/simulation/region_data.gd")
const RegionMap = preload("res://scripts/ui/region_map.gd")
const GameHUD = preload("res://scripts/ui/game_hud.gd")
const FlowTimeline = preload("res://scripts/ui/flow_timeline.gd")
const RoadNetworkGenerator = preload("res://scripts/simulation/road_network_generator.gd")
const RoadPlanner = preload("res://scripts/simulation/road_planner.gd")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")
const RoadLinkData = preload("res://scripts/simulation/road_link_data.gd")
const RegionSnapshot = preload("res://scripts/simulation/region_snapshot.gd")
const FiscalCalculator = preload("res://scripts/simulation/fiscal_calculator.gd")
const MultiScaleTraffic = preload("res://scripts/simulation/multiscale_traffic.gd")
const MultiScaleDayCalculator = preload("res://scripts/simulation/multiscale_day_calculator.gd")
const MultiScaleWeekBuffer = preload("res://scripts/simulation/multiscale_week_buffer.gd")
const SimRunner = preload("res://scripts/simulation/sim_runner.gd")
const SimJoin = preload("res://scripts/simulation/sim_join.gd")
const RegionSetup = preload("res://scripts/simulation/region_setup.gd")
const RoadRebuild = preload("res://scripts/simulation/road_rebuild.gd")
const DevelopmentPlanner = preload("res://scripts/simulation/development_planner.gd")
const DistrictTemplates = preload("res://scripts/simulation/district_templates.gd")
const GapFill = preload("res://scripts/simulation/gap_fill.gd")
const UrbanFabric = preload("res://scripts/simulation/urban_fabric.gd")
## Fill colours for the shape bar's gap tools.
const FILL_TINTS := {"Park": Color("a9d9b5"), "Plaza": Color("e8dcc6"), "Parking": Color("c7ccd0")}
const GrowthDirector = preload("res://scripts/simulation/growth_director.gd")
const LandValue = preload("res://scripts/simulation/land_value.gd")
const GrowthPolicies = preload("res://scripts/simulation/growth_policies.gd")
const JunctionTypes = preload("res://scripts/simulation/junction_types.gd")
const DevelopmentBudget = preload("res://scripts/simulation/development_budget.gd")
const RoadTrafficSummary = preload("res://scripts/simulation/road_traffic_summary.gd")
const RoadRouteBuilder = preload("res://scripts/simulation/road_route_builder.gd")
const RoadDrawTool = preload("res://scripts/simulation/road_draw_tool.gd")
const CityUnlocks = preload("res://scripts/world/city_unlocks.gd")
const MainMenu = preload("res://scripts/ui/main_menu.gd")
const SaveGame = preload("res://scripts/game/save_game.gd")
const SpeedControls = preload("res://scripts/ui/speed_controls.gd")
const LevelStack = preload("res://scripts/levels/level_stack.gd")
const Breadcrumb = preload("res://scripts/ui/breadcrumb.gd")
const Minimap = preload("res://scripts/ui/minimap.gd")
const HoverCard = preload("res://scripts/ui/hover_card.gd")
const FocusMask = preload("res://scripts/ui/focus_mask.gd")
const UndoStack = preload("res://scripts/game/undo_stack.gd")
const UndoRebuild = preload("res://scripts/simulation/undo_rebuild.gd")
const AreaSummaries = preload("res://scripts/game/area_summaries.gd")
const InfoViews = preload("res://scripts/game/info_views.gd")
const FlowTrace = preload("res://scripts/game/flow_trace.gd")
const SummaryPanel = preload("res://scripts/ui/summary_panel.gd")
const ModeChoice = preload("res://scripts/simulation/mode_choice.gd")
const TransitTool = preload("res://scripts/game/transit_tool.gd")
const JunctionTool = preload("res://scripts/game/junction_tool.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const CityView3D = preload("res://scripts/ui/city_view_3d.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const StreetPolicies = preload("res://scripts/simulation/street_policies.gd")
const StreetLines = preload("res://scripts/simulation/street_lines.gd")
const DistrictRedesign = preload("res://scripts/simulation/district_redesign.gd")
## Toolbar sections and road tool indices offered at each level.
## Tools: 1 Road, 2 Highway, 3 Interchange, 4 Demolish, 5 Signs & lights.
const LEVEL_TOOLS = {
	"State": [["Map", "Statistics"], []],
	"Region": [["Roads", "Map", "Statistics"], [1, 2, 3, 4]],
	"City": [["Roads", "Transit", "Zoning", "Map", "Statistics"], [1, 4, 5]],
}
## Clock multipliers (pace_index): game seconds per real second are the
## simulation mode's unit (a minute in Minute steps) times one of these.
const PACES := [1.0, 5.0, 10.0, 20.0, 100.0]
## The animated streets run at most this many times faster than at 1× (at
## every speed now: past 20× they step coarser, and the motion blur draws the
## way each car went between frames).
const MAX_STREET_PACE := 100.0
## Game speeds as (simulation mode, pace index): a game minute a second, then
## five, ten, twenty and a hundred times that (a day in about 14 seconds),
## the animated streets sped up alike. Hour
## and day steps are for the region level later (the developer's mode
## selector reaches them now).
const SPEED_PRESETS = [[MultiScaleTraffic.MINUTE, 0], [MultiScaleTraffic.MINUTE, 1], [MultiScaleTraffic.MINUTE, 2], [MultiScaleTraffic.MINUTE, 3], [MultiScaleTraffic.MINUTE, 4]]
const ANIMATED_MAP_REDRAW_INTERVAL_MS = 150
## The road tools that draw: a collector or arterial of the chosen lanes
## (ROAD_TOOL), or a highway.
const ROAD_TOOL := "Road"
## How near a click must be to a staged district's street to pick it.
const STREET_PICK_KM := 0.02
const DRAWN_ROADS = [ROAD_TOOL, "Highway"]
## Classes the Road tool draws.
const ROAD_CLASSES := ["Collector", "Arterial"]


var region
var flow_profile
var next_day_profile
var traffic_profile
var traffic_state
var inspected_hour: int = -1
var inspected_minute: int = 0
var pending_day_thread: Thread
var week_thread: Thread
var week_buffer
var active_snapshot_buffers: Array = []
var deferred_region_edits: Array[Callable] = []
## Today's car demand being built again after a transit or street change
## (MultiScaleTraffic.begin_demand_refresh), some hours each frame so the
## change shows at once; {} when none is. Day workers wait for it.
var demand_refresh: Dictionary = {}
var deferred_mode_index: int = -1
var pending_day_key: int = -1
var pending_day_source_mode: int = -1
var pending_day_result: Dictionary = {}
var pending_day_result_key: int = -1
var retired_day_threads: Array[Thread] = []
var retired_data_threads: Array[Thread] = []
var retired_data_backlog: Array[Dictionary] = []
var day_worker_retry_at_msec: int = 0
var last_dynamics_day_key: int = -1
var week_timeline_start_key: int = -1
var week_timeline_history: Dictionary = {}
var flow_purpose: String = FlowProfile.ALL
var calendar_clock
var playing: bool = true
var speed_multiplier: float = 60.0 / 3600.0
var simulation_mode: int = MultiScaleTraffic.MINUTE
var pace_index: int = 0
var speed_level: int = 0
var preferred_speed_level: int = 0
var simulation_credit: float = 0.0
var real_rate_seconds: float = 0.0
var game_rate_seconds: float = 0.0
var measured_rate: float = 0.0
var map_view
var hud
var flow_timeline
var levels
var summaries
var transit_tool
var junction_tool
## The Road tool's class and lanes each way.
var road_design: HBoxContainer
## The selected city's or neighbourhood's street policies (StreetPolicies.AREA_GROUPS, picked streets).
var street_policy_box: VBoxContainer
## Picking streets by hand in an area's inspector, for lane policies on just
## those (StreetPolicies.PICK_CHOICES): the area (-1 when not picking) and the
## streets picked, as StreetPolicies.road_at gives them.
var street_pick_area: int = -1
var street_pick_refs: Array = []
## The area's streets that can be picked (StreetPolicies.pick_candidates),
## and the roads and policies they were found for.
var street_pick_candidates: Array = []
## A policy on picked streets whose streets are being picked again, or -1.
var street_pick_editing: int = -1
var street_pick_candidates_key: int = 0
var road_class_selector: OptionButton
var road_lanes_spin: SpinBox
## The active info view (InfoViews), and whether it switched the road traffic colours on.
var info_view := ""
var info_traffic_roads := false
var city_view
## The City level renders through city_view only: straight down under the 2D
## map's tools by default, or tilted (V) with the map hidden.
var city_tilted := false
var view_toggle: Button
var smoothed_day_rate := 0.0
var summary_panel
var last_day_traffic_profile
var breadcrumb
var minimap
var hover_card
var focus_mask
var undo_stack
var open_area_button: Button
var recording_undo := true
var pending_undo_label := ""
var hover_card_area_id := -1
var main_menu
var speed_controls
var world_info_label: Label
var menu_resume_playing := false
var seed_input: SpinBox
var seed_generate_button: Button
var generation_rng := RandomNumberGenerator.new()
var generate_button: Button
var generation_progress
var generation_overlay
var generation_render_pending:=false
var generation_start_pending:=false
var generation_previous_playing:=false
var generation_thread: Thread
var road_rebuild_thread: Thread
## The kind of region edit the worker is doing ("" for a plain rebuild).
var _pending_edit_kind := ""
var development_thread: Thread
var development_job
var development_dirty_cities: Array[int] = []
var park_preparation_request:Dictionary={}
var park_preview:Dictionary={}
var park_preview_serial:=0
var park_status:Label
var park_apply:Button
var park_tool_selector:OptionButton
## The district shape buttons in the HUD's shape bar, by template id.
var district_buttons: Dictionary = {}
## The district settings: shape id → button, and the block and size controls.
var district_settings: Dictionary = {}
var district_block := [4, 2]
var district_size := [4, 4, 2]
var district_status: Label
var district_quarter := 0
var district_cursor := Vector2.INF
## A placed district waiting to be built while its block types are chosen
## (docs/city_fabric_plan.md): {placement, city_id, layout, auto (block index
## → fabric), chosen (block index → fabric), selected (block index → true)};
## empty while the outline follows the cursor.
var district_staged: Dictionary = {}
## While adding a shape to a staged district: {city_id, parts, joins}; the
## ghost snaps against the parts and is placed as one more of them.
var district_fusing: Dictionary = {}
var district_join_button: Button
## The last placement's full buildability check, [key, plan]: laying out its
## streets takes a few milliseconds, so it runs once per snapped placement
## rather than on every mouse move.
var district_plan_cache: Array = ["", {}]
## The block type palette and its buttons, shown in the shape bar while a
## district is staged.
var fabric_controls: Array[Control] = []
## The block type buttons, and the street class buttons shown instead of them
## in Streets mode (StreetLines).
var fabric_type_buttons: Array[Control] = []
var street_class_buttons: Array[Control] = []
var streets_mode_button: Button
## The info view before placing a district switched the map to Growth.
var view_before_placing := "-"
var last_road_rebuild_publish_us:int=0
var last_road_rebuild_stages_us:Dictionary={}
var discard_road_rebuild: bool = false
var summary_label: Label
var dynamics_label: Label
var tax_input: SpinBox
var state_tax_controls: HBoxContainer
var jurisdiction_policy_controls: HBoxContainer
var selected_jurisdiction_id: int = 0
var policy_selector: OptionButton
var policy_input: SpinBox
var fiscal_label: Label
var scope_breadcrumb: RichTextLabel
var policy_options: Array[Dictionary] = []
var suppress_policy_input: bool = false
var calendar_label: Label
var hourly_trip_label: Label
var flow_detail_label: Label
var flow_detail_separator: HSeparator
var dev_mode_button: Button
var dev_mode_enabled: bool = false
var speed_selector: OptionButton
var mode_selector: OptionButton
var rate_label: Label
var purpose_selector: OptionButton
var inspector: RichTextLabel
var map_mode_selector: OptionButton
var growth_policy_controls: VBoxContainer
var urban_policy_inputs: Dictionary = {}
var suppress_urban_policy_input: bool = false
var review_queue: ItemList
var review_queue_label: Label
var review_queue_keys: Array[String] = []
## Growth policy tool (G5).
var policy_controls: VBoxContainer
var policy_kind_input: OptionButton
var policy_area_input: OptionButton
var policy_place_button: Button
var policy_list: ItemList
var policy_remove_button: Button
var policy_status: Label
var road_tool_selector: OptionButton
var road_draw_selector: OptionButton
var road_snap_toggle: CheckBox
var road_draw = RoadDrawTool.new()
var road_draw_notice := ""
var join_city_button: Button
## One-off message shown at the top of the next area inspector (e.g. a town joined).
var inspector_notice := ""
## Where Save and Load write and read (tests use their own file).
var save_path: String = SaveGame.DEFAULT_PATH
var road_build_button: Button
var road_cancel_button: Button
var zoning_tool_message: String = "Place districts from the list above. They fill in by themselves, a few blocks at a time, as the town has demand."
var toll_forward_input: SpinBox
var toll_reverse_input: SpinBox
var toll_label: Label
var toll_controls: VBoxContainer
var suppress_toll_input: bool = false
var road_status_label: Label
var pending_road_preview: Dictionary = {}
var selected_road_link_id: int = -1
var selected_candidate_id: int = -1
var selected_candidate_key: String = ""
var zoning_controls: VBoxContainer
var zoning_status_label: Label
var last_process_us: int = 0
var last_handoff_us: int = 0
var last_advance_us: int = 0 # the last simulation run, on its worker
var last_sim_wait_us: int = 0 # how long the frame waited for it
## The simulation steps on a worker during the frame (SimRunner); sim_plan is
## the run to start once this node's frame work is done.
var sim_runner = SimRunner.new()
var sim_plan: Array = []
var sim_publish_frames := 0
## How long before midnight (game seconds, whole hours) the next day is
## begun: an hour, or as many as the last one took at this speed, up to three.
var next_day_head_start := 3600
var day_queued_msec := 0
var day_took_msec := 1000 # the last next day's working out, real time (a guess till one is made)
var pending_day_revenue_mark := PackedFloat64Array() # see _queue_next_day
var last_publish_us := 0
var last_sync_us: int = 0
var last_handoff_breakdown: Dictionary = {}
var pending_inspector_refresh: bool = false
var last_live_road_redraw_msec: int = -ANIMATED_MAP_REDRAW_INTERVAL_MS
var last_trip_redraw_msec: int = -ANIMATED_MAP_REDRAW_INTERVAL_MS
var trip_redraw_pending: bool = false


func _init() -> void:
	# In _init, so scenes that replace _ready (tests, tools) have it too.
	var join = SimJoin.new()
	join.host = self
	add_child(join)


func _ready() -> void:
	get_window().min_size = Vector2i(1024, 700)
	generation_rng.randomize()
	_build_interface()
	main_menu.open(false, SaveGame.exists(save_path))


func _exit_tree() -> void:
	sim_runner.finish()
	if development_thread != null: development_thread.wait_to_finish()
	if generation_thread != null:
		generation_thread.wait_to_finish()
	if road_rebuild_thread != null:
		road_rebuild_thread.wait_to_finish()
	_discard_pending_day()
	for worker in retired_day_threads:
		worker.wait_to_finish()
	retired_day_threads.clear()
	for worker in retired_data_threads:
		worker.wait_to_finish()
	retired_data_threads.clear()


func _process(delta: float) -> void:
	var process_started: int = Time.get_ticks_usec()
	_finish_sim() # (normally done at the end of the last frame)
	sim_plan = []
	_poll_generation()
	_map_keys(delta)
	_poll_road_rebuild()
	_pump_road_draws()
	_poll_development_job()
	_reap_finished_day_threads()
	_reap_finished_data_threads()
	_poll_day_worker()
	if generation_start_pending or generation_thread!=null or generation_render_pending:
		return
	_pump_demand_refresh()
	if pending_inspector_refresh:
		pending_inspector_refresh = false
		_refresh_inspector(false)
	_refresh_undo_button()
	if simulation_mode == MultiScaleTraffic.DAY and traffic_state != null:
		_ensure_week_worker()
		_poll_week_worker()
	if _region_snapshot_busy():
		return
	if deferred_mode_index >= 0:
		var requested_mode: int = deferred_mode_index
		deferred_mode_index = -1
		_on_mode_selected(requested_mode)
	if not deferred_region_edits.is_empty():
		var edits: Array[Callable] = deferred_region_edits.duplicate()
		deferred_region_edits.clear()
		for edit in edits:
			edit.call()
	if _region_snapshot_busy():
		return
	_explore_next()
	if _region_snapshot_busy():
		return
	_start_development_job()
	if _region_snapshot_busy(): return
	var handoff_started: int = Time.get_ticks_usec()
	_ensure_day_profiles()
	last_handoff_us = Time.get_ticks_usec() - handoff_started
	_record_area_summaries()
	_sync_traffic_focus()
	if not playing or calendar_clock == null or traffic_state == null:
		return
	var target_rate: float = [1.0, 60.0, 3600.0, 86400.0][simulation_mode] * float(PACES[pace_index])
	var effective_rate: float = _effective_day_rate(target_rate) if simulation_mode == MultiScaleTraffic.DAY else target_rate
	speed_multiplier = target_rate / 3600.0
	next_day_head_start = clampi(ceili(target_rate * day_took_msec * 1.5 / 1000.0 / 3600.0), 1, 3) * 3600
	simulation_credit = minf(simulation_credit + delta * effective_rate, maxf(float(maxi(1, _whole_step_seconds())), effective_rate * 0.25))
	var day_end: int = (traffic_state.day_key + 1) * 86400
	if traffic_state.unix_seconds >= day_end and traffic_state.pending_finish_hour < 0:
		_queue_next_day(traffic_state.day_key)
	else:
		if traffic_state.unix_seconds >= day_end - next_day_head_start and simulation_mode != MultiScaleTraffic.DAY:
			_queue_next_day(traffic_state.day_key) # (once the hour before is summed up)
		if not _region_snapshot_busy():
			_plan_sim(day_end) # (at midnight, the day's last hour is finished first)
	calendar_clock.fractional_second = 0.0
	_show_credit()
	real_rate_seconds += delta
	if real_rate_seconds >= 1.0:
		measured_rate = game_rate_seconds / real_rate_seconds
		rate_label.text = "Actual %s/s%s" % [_format_sim_duration(measured_rate), "  •  capped" if measured_rate < target_rate * 0.9 else ""]
		real_rate_seconds = 0.0
		game_rate_seconds = 0.0
	inspected_hour = -1
	var sync_started: int = Time.get_ticks_usec()
	_sync_clock_view()
	last_sync_us = Time.get_ticks_usec() - sync_started
	last_process_us = Time.get_ticks_usec() - process_started
	# The simulation runs while the other nodes do their frames' work.
	if not sim_plan.is_empty():
		sim_runner.start(region, flow_profile, traffic_state, simulation_mode, sim_plan[0], sim_plan[1], sim_plan[2])
		sim_plan = []


## The next run: due policies take effect first (the worker leaves them to
## the game), then as much of the credit as whole steps allow, up to midnight.
## With less than a step of credit the run only prepares the next.
func _plan_sim(day_end: int) -> void:
	var pending_before: int = region.pending_policy_changes.size()
	if FiscalCalculator.apply_due_policies(region, traffic_state.unix_seconds):
		MultiScaleTraffic.invalidate(traffic_state)
	if region.pending_policy_changes.size() != pending_before:
		_refresh_fiscal_controls()
		_refresh_inspector(false)
	var now: int = traffic_state.unix_seconds
	var target: int = mini(day_end, now + floori(simulation_credit))
	var quantum: int = 60 if simulation_mode == MultiScaleTraffic.MINUTE else 3600
	var whole_step: int = _whole_step_seconds()
	if whole_step > 0:
		# A step costs the same however short it is, so only whole ones, aligned
		# so none is split at a bin edge; the clock shows the credit.
		quantum = 60 if simulation_mode == MultiScaleTraffic.MINUTE else 900
		whole_step = mini(whole_step, day_end - now)
		if simulation_credit < float(whole_step):
			target = now
		else:
			target = mini(day_end, now + whole_step + floori((simulation_credit - whole_step) / quantum) * quantum)
	sim_plan = [target, quantum, whole_step > 0]


## Waits for the frame's simulation run and takes in what it did; publishes
## the state for the other nodes. From SimJoin, after every other node.
func _finish_sim() -> void:
	if sim_runner.finish():
		MultiScaleTraffic.credit_revenue(region, traffic_state)
		var advanced: int = sim_runner.advanced
		simulation_credit = maxf(0.0, simulation_credit - advanced)
		last_advance_us = sim_runner.run_usec
		last_sim_wait_us = sim_runner.wait_usec
		game_rate_seconds += advanced
		if calendar_clock != null:
			calendar_clock.unix_seconds = traffic_state.unix_seconds
			_show_credit()
		if advanced > 0 and map_view.show_traffic_overlay and map_view.road_traffic_mode == RegionMap.ROAD_LIVE:
			var now_msec: int = Time.get_ticks_msec()
			if now_msec - last_live_road_redraw_msec >= ANIMATED_MAP_REDRAW_INTERVAL_MS:
				map_view.queue_redraw()
				last_live_road_redraw_msec = now_msec
		if traffic_state.unix_seconds >= (traffic_state.day_key + 1) * 86400:
			_queue_next_day(traffic_state.day_key)
		_publish_view()
		return
	last_sim_wait_us = 0
	# Changes between runs (edits while paused) show within half a second.
	sim_publish_frames += 1
	if sim_publish_frames >= 30 or sim_runner.view_source != traffic_state:
		_publish_view()


func _publish_view() -> void:
	var publish_started: int = Time.get_ticks_usec()
	sim_publish_frames = 0
	if sim_runner.publish(traffic_state) and map_view != null and map_view.live_traffic_state == sim_runner.view:
		map_view.live_state_replaced()
	last_publish_us = Time.get_ticks_usec() - publish_started


## What other nodes read of the simulation (they may run alongside it).
func traffic_view():
	if traffic_state == null:
		return null
	if sim_runner.view_source != traffic_state:
		_publish_view()
	return sim_runner.view


## The clock shows the credit short of a whole step as time passing.
func _show_credit() -> void:
	if _whole_step_seconds() > 0:
		calendar_clock.visual_offset_seconds = minf(simulation_credit, maxf(0.0, float(_whole_step_seconds()) - 0.001))
	else:
		calendar_clock.visual_offset_seconds = 0.0


## Seconds to the end of the current simulation step in Minute (60 s) and Hour
## (15 min) modes, or 0 when steps aren't batched.
func _whole_step_seconds() -> int:
	if traffic_state == null:
		return 0
	var step: int = 60 if simulation_mode == MultiScaleTraffic.MINUTE else (900 if simulation_mode == MultiScaleTraffic.HOUR else 0)
	if step == 0:
		return 0
	return step - posmod(traffic_state.unix_seconds, step)


func _input(event: InputEvent) -> void:
	if is_instance_valid(generation_overlay) or generation_start_pending or generation_thread!=null or generation_render_pending: return
	if main_menu.visible: return
	if not event is InputEventKey:
		return
	var key_event := event as InputEventKey
	if key_event.pressed and not key_event.echo and key_event.keycode == KEY_S and (key_event.ctrl_pressed or key_event.meta_pressed):
		_save_game()
		get_viewport().set_input_as_handled()
		return
	if key_event.pressed and not key_event.echo and key_event.keycode == KEY_Z and (key_event.ctrl_pressed or key_event.meta_pressed):
		var focus := get_viewport().gui_get_focus_owner()
		if not (focus is LineEdit or focus is TextEdit):
			_undo()
			get_viewport().set_input_as_handled()
		return
	if not key_event.pressed or key_event.echo or key_event.ctrl_pressed or key_event.alt_pressed or key_event.meta_pressed:
		return
	var focused_control := get_viewport().gui_get_focus_owner()
	if focused_control is LineEdit or focused_control is TextEdit:
		return
	if street_pick_area >= 0 and key_event.keycode == KEY_ESCAPE:
		stop_street_picking()
		get_viewport().set_input_as_handled()
		return
	if transit_tool.drawing and key_event.keycode in [KEY_ESCAPE, KEY_BACKSPACE, KEY_ENTER, KEY_KP_ENTER]:
		match key_event.keycode:
			KEY_ESCAPE:
				transit_tool.cancel()
			KEY_BACKSPACE:
				transit_tool.remove_last_point()
			_:
				transit_tool.build()
		get_viewport().set_input_as_handled()
		return
	match key_event.keycode:
		KEY_SPACE:
			_on_play_pressed()
		KEY_1, KEY_KP_1:
			_set_speed(0)
		KEY_2, KEY_KP_2:
			_set_speed(1)
		KEY_3, KEY_KP_3:
			_set_speed(2)
		KEY_4, KEY_KP_4:
			_set_speed(3)
		KEY_5, KEY_KP_5:
			_set_speed(4)
		KEY_6, KEY_7, KEY_8, KEY_9, KEY_0, KEY_KP_6, KEY_KP_7, KEY_KP_8, KEY_KP_9, KEY_KP_0:
			var index: int = InfoViews.KEYS.find(key_event.keycode)
			if index < 0:
				index = [KEY_KP_6, KEY_KP_7, KEY_KP_8, KEY_KP_9, KEY_KP_0].find(key_event.keycode)
			var view: String = InfoViews.VIEWS[index]
			set_info_view("" if view == info_view else view)
		KEY_R:
			if map_view == null or map_view.district_placing.is_empty():
				return
			_turn_district()
		KEY_V:
			if levels.level() == "City" and region != null:
				set_3d_view(not city_tilted)
		KEY_ESCAPE:
			_dismiss_hud()
		KEY_BACKSPACE:
			_navigate_up()
		KEY_ENTER, KEY_KP_ENTER:
			if region != null and levels.can_move_to(selected_jurisdiction_id):
				_navigate_to(selected_jurisdiction_id)
		_:
			return
	get_viewport().set_input_as_handled()


func _build_interface() -> void:
	map_view = RegionMap.new()
	map_view.road_draw = road_draw
	map_view.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	map_view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	map_view.neighborhood_selected.connect(_on_neighborhood_selected)
	map_view.candidate_selected.connect(_on_candidate_selected)
	map_view.policy_point_clicked.connect(_on_policy_point)
	map_view.street_pick_clicked.connect(_on_street_pick)
	map_view.street_pick_hovered.connect(_on_street_pick_hover)
	map_view.local_street_selected.connect(_on_local_street_selected)
	map_view.jurisdiction_selected.connect(_on_map_jurisdiction_selected)
	map_view.road_node_clicked.connect(_on_road_node_clicked)
	map_view.road_link_clicked.connect(_on_road_link_clicked)
	map_view.road_draw_clicked.connect(_on_road_draw_clicked)
	map_view.road_cancel_requested.connect(_cancel_road_preview)
	map_view.embedded_controls_enabled = false
	add_child(map_view)
	map_view.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	city_view = CityView3D.new()
	city_view.host = self
	city_view.map = map_view
	add_child(city_view)
	move_child(city_view, map_view.get_index()) # behind the map and its tools
	city_view.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	hud = GameHUD.new()
	add_child(hud)
	hud.section_selected.connect(_on_hud_section)
	hud.safe_area_changed.connect(map_view.set_hud_insets)
	levels = LevelStack.new()
	levels.host = self
	undo_stack = UndoStack.new()
	breadcrumb = Breadcrumb.new()
	breadcrumb.levels = levels
	breadcrumb.area_chosen.connect(_navigate_to)
	minimap = Minimap.new()
	minimap.levels = levels
	minimap.map = map_view
	minimap.point_chosen.connect(_on_minimap_point)
	hover_card = HoverCard.new()
	hud.attach_navigation(breadcrumb, minimap, hover_card)
	hud.build_info_bar(InfoViews.VIEWS, InfoViews.TIPS, InfoViews.KEYS)
	hud.info_view_selected.connect(set_info_view)
	focus_mask = FocusMask.new()
	focus_mask.map = map_view
	map_view.add_child(focus_mask)
	map_view.area_resolver = func(point: Vector2) -> int: return levels.area_at(point) if region != null else -1
	map_view.jurisdiction_activated.connect(_on_area_activated)
	map_view.area_hovered.connect(_on_area_hovered)
	transit_tool = TransitTool.new()
	transit_tool.host = self
	hud.slots.Transit.add_child(transit_tool)
	hud.add_side_panel("Transit").add_child(transit_tool.info)
	map_view.transit_point_added.connect(transit_tool.add_point)
	map_view.transit_hovered.connect(transit_tool.hover)
	# Drawing or editing a line, its stops and stretches are dragged.
	map_view.grab_target = transit_tool
	view_toggle = Button.new()
	view_toggle.toggle_mode = true
	view_toggle.focus_mode = Control.FOCUS_NONE
	view_toggle.text = "3D view"
	view_toggle.tooltip_text = "Switch between the map and the 3D city (V)"
	view_toggle.toggled.connect(set_3d_view)
	hud.add_child(view_toggle)
	view_toggle.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	view_toggle.offset_top = 12
	view_toggle.offset_bottom = 48
	view_toggle.offset_left = -60
	view_toggle.offset_right = 60
	view_toggle.visible = false
	map_view.transit_finish_requested.connect(func() -> void: transit_tool.build())
	hud.undo_button.pressed.connect(_undo)
	hud.funds_button.pressed.connect(func(): _on_jurisdiction_selected(selected_jurisdiction_id))
	main_menu = MainMenu.new()
	add_child(main_menu)
	main_menu.hide()
	main_menu.start_requested.connect(_generate_region)
	main_menu.continue_requested.connect(_close_main_menu)
	main_menu.quit_requested.connect(_on_quit_pressed)
	main_menu.save_requested.connect(_save_game)
	main_menu.load_requested.connect(func(): _generate_region(0, save_path))
	main_menu.delete_save_requested.connect(_delete_save)
	seed_input = main_menu.seed_input
	generate_button = main_menu.reroll_button
	seed_generate_button = main_menu.start_button
	var header: VBoxContainer = hud.slots.Menu
	world_info_label = Label.new()
	world_info_label.add_theme_color_override("font_color", Color("667d83"))
	world_info_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	header.add_child(world_info_label)
	for entry in [["Resume", "Close this menu • Escape", func(): hud.select_section("")], ["Main menu", "Start a new state or quit", _open_main_menu], ["Quit to desktop", "Close Transitocracy", _on_quit_pressed]]:
		var menu_button := Button.new()
		menu_button.text = entry[0]
		menu_button.tooltip_text = entry[1]
		menu_button.pressed.connect(entry[2])
		header.add_child(menu_button)
	header.add_child(HSeparator.new())
	var developer_label := Label.new()
	developer_label.text = "DEVELOPER"
	developer_label.add_theme_font_size_override("font_size", 12)
	developer_label.add_theme_color_override("font_color", Color("287b88"))
	header.add_child(developer_label)

	summary_label = Label.new()
	summary_label.add_theme_font_size_override("font_size", 14)
	summary_label.add_theme_color_override("font_color", Color("344957"))
	hud.slots.Statistics.add_child(summary_label)
	summary_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	dynamics_label = Label.new()
	dynamics_label.add_theme_color_override("font_color", Color("396e60"))
	hud.slots.Statistics.add_child(dynamics_label)
	dynamics_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART

	speed_controls = SpeedControls.new()
	hud.clock_slot.add_child(speed_controls)
	speed_controls.pause_toggled.connect(_on_play_pressed)
	speed_controls.speed_chosen.connect(_set_speed)
	dev_mode_button = Button.new()
	dev_mode_button.text = "Dev Mode: Off"
	dev_mode_button.toggle_mode = true
	dev_mode_button.tooltip_text = "Use unlimited funds for road projects and neighborhood development."
	dev_mode_button.toggled.connect(_on_dev_mode_toggled)
	header.add_child(dev_mode_button)
	mode_selector = OptionButton.new()
	for label in ["Minute steps", "Hour steps", "Day steps"]:
		mode_selector.add_item(label)
	mode_selector.selected = 0
	mode_selector.tooltip_text = "Simulation time step. Normally chosen by the game speed."
	mode_selector.item_selected.connect(func(item: int) -> void: _on_mode_selected(item + MultiScaleTraffic.MINUTE))
	header.add_child(mode_selector)
	speed_selector = OptionButton.new()
	for pace in PACES:
		speed_selector.add_item("%s×" % str(pace).trim_suffix(".0"))
	speed_selector.selected = pace_index
	speed_selector.tooltip_text = "Clock multiplier within the simulation detail"
	speed_selector.item_selected.connect(_on_speed_selected)
	header.add_child(speed_selector)
	rate_label = Label.new()
	rate_label.text = "Actual --"
	rate_label.custom_minimum_size.x = 120
	header.add_child(rate_label)
	purpose_selector = OptionButton.new()
	purpose_selector.add_item("All")
	purpose_selector.add_item("Work")
	purpose_selector.add_item("Commercial")
	purpose_selector.add_item("Social")
	purpose_selector.selected = 0
	purpose_selector.tooltip_text = "Filter the map and chart by trip purpose"
	purpose_selector.item_selected.connect(_on_purpose_selected)
	hud.slots.Statistics.add_child(purpose_selector)
	calendar_label = Label.new()
	calendar_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	calendar_label.add_theme_font_size_override("font_size", 17)
	calendar_label.add_theme_color_override("font_color", Color("344957"))
	calendar_label.clip_text = true
	calendar_label.add_theme_font_size_override("font_size", 13)
	hud.clock_slot.add_child(calendar_label)
	hud.clock_slot.move_child(calendar_label,0)
	hourly_trip_label = Label.new()
	hourly_trip_label.add_theme_color_override("font_color", Color("9a661e"))
	hud.slots.Statistics.add_child(hourly_trip_label)
	hourly_trip_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART

	var road_controls := HBoxContainer.new()
	road_controls.add_theme_constant_override("separation", 8)
	hud.slots.Roads.add_child(road_controls)
	map_mode_selector = OptionButton.new()
	map_mode_selector.add_item("Roads")
	map_mode_selector.add_item("Trips")
	map_mode_selector.add_item("Zoning")
	map_mode_selector.selected = 0
	map_mode_selector.item_selected.connect(_on_map_mode_selected)
	hud.add_child(map_mode_selector)
	map_mode_selector.hide()
	road_tool_selector = OptionButton.new()
	for tool_name in ["Inspect", ROAD_TOOL, "Highway", "Interchange", "Demolish", JunctionTool.TITLE]:
		road_tool_selector.add_item(tool_name)
	road_tool_selector.item_selected.connect(_on_road_tool_selected)
	hud.add_child(road_tool_selector)
	road_tool_selector.hide()
	for index in range(1,road_tool_selector.item_count):
		var title: String = road_tool_selector.get_item_text(index)
		hud.add_tool(title,index,"Roads",Callable(self,"_choose_hud_tool"))
	hud.slots.Roads.move_child(hud.slots.RoadsTools,0)
	road_design = HBoxContainer.new()
	road_design.visible = false
	road_class_selector = OptionButton.new()
	road_class_selector.focus_mode = Control.FOCUS_NONE
	road_class_selector.tooltip_text = "Collector: a through street. Arterial: a main road, on its wider right of way."
	for road_class in ROAD_CLASSES:
		road_class_selector.add_item(road_class)
	road_class_selector.item_selected.connect(func(_index: int) -> void:
		road_lanes_spin.max_value = Section.max_lanes(_road_class())
		road_lanes_spin.value = RoadLinkData.default_lanes(_road_class())
		_on_road_draw_selected(0))
	road_design.add_child(road_class_selector)
	var lanes_title := Label.new()
	lanes_title.text = "Lanes"
	road_design.add_child(lanes_title)
	road_lanes_spin = SpinBox.new()
	road_lanes_spin.min_value = 1
	road_lanes_spin.max_value = Section.max_lanes(ROAD_CLASSES[0])
	road_lanes_spin.value = RoadLinkData.default_lanes(ROAD_CLASSES[0])
	road_lanes_spin.tooltip_text = "Car lanes each way"
	road_lanes_spin.value_changed.connect(func(_value: float) -> void: _on_road_draw_selected(0))
	road_design.add_child(road_lanes_spin)
	road_controls.add_child(road_design)
	road_draw_selector = OptionButton.new()
	for mode_name in [RoadRouteBuilder.STRAIGHT, RoadRouteBuilder.CURVED]:
		road_draw_selector.add_item(mode_name)
	road_draw_selector.item_selected.connect(_on_road_draw_selected)
	road_draw_selector.visible = false
	road_controls.add_child(road_draw_selector)
	road_snap_toggle = CheckBox.new()
	road_snap_toggle.text = "Snapping"
	road_snap_toggle.tooltip_text = "Join roads and junctions under the cursor and follow 15° guides"
	road_snap_toggle.button_pressed = true
	road_snap_toggle.toggled.connect(_on_road_snap_toggled)
	road_snap_toggle.visible = false
	road_controls.add_child(road_snap_toggle)
	road_build_button = Button.new()
	road_build_button.text = "Build"
	road_build_button.disabled = true
	road_build_button.pressed.connect(_on_road_build_pressed)
	road_controls.add_child(road_build_button)
	road_cancel_button = Button.new()
	road_cancel_button.text = "Cancel"
	road_cancel_button.pressed.connect(_cancel_road_preview)
	road_controls.add_child(road_cancel_button)
	junction_tool = JunctionTool.new()
	junction_tool.host = self
	junction_tool.visible = false
	hud.slots.Roads.add_child(junction_tool)
	map_view.junction_clicked.connect(junction_tool.click)
	map_view.junction_hovered.connect(junction_tool.hover)
	road_status_label = Label.new()
	road_status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	road_status_label.clip_text = true
	road_status_label.add_theme_color_override("font_color", Color("667d83"))
	road_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	road_status_label.custom_minimum_size.y = 36
	hud.slots.Roads.add_child(road_status_label)
	toll_controls = VBoxContainer.new()
	toll_controls.add_theme_constant_override("separation", 8)
	hud.inspector_body.add_child(toll_controls)
	toll_controls.visible = false
	toll_label = Label.new()
	toll_label.text = "Select a road to set directional tolls"
	toll_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	toll_controls.add_child(toll_label)
	var forward_label := Label.new()
	forward_label.text = "Forward toll"
	toll_controls.add_child(forward_label)
	toll_forward_input = SpinBox.new()
	toll_forward_input.min_value = 0
	toll_forward_input.max_value = 50
	toll_forward_input.step = 0.25
	toll_forward_input.suffix = "$"
	toll_forward_input.editable = false
	toll_forward_input.value_changed.connect(func(value: float) -> void: _on_toll_changed("toll_forward", value))
	toll_controls.add_child(toll_forward_input)
	var reverse_label := Label.new()
	reverse_label.text = "Reverse toll"
	toll_controls.add_child(reverse_label)
	toll_reverse_input = SpinBox.new()
	toll_reverse_input.min_value = 0
	toll_reverse_input.max_value = 50
	toll_reverse_input.step = 0.25
	toll_reverse_input.suffix = "$"
	toll_reverse_input.editable = false
	toll_reverse_input.value_changed.connect(func(value: float) -> void: _on_toll_changed("toll_reverse", value))
	toll_controls.add_child(toll_reverse_input)

	var timeline_panel := PanelContainer.new()
	timeline_panel.add_theme_stylebox_override("panel", _panel_style(Color("f7f8f3"), 0))
	hud.slots.Statistics.add_child(timeline_panel)
	flow_timeline = FlowTimeline.new()
	flow_timeline.time_selected.connect(_on_time_selected)
	timeline_panel.add_child(flow_timeline)

	var inspector_layout: VBoxContainer = hud.inspector_body
	var inspector_controls_scroll := ScrollContainer.new()
	inspector_controls_scroll.custom_minimum_size.y = 200
	inspector_controls_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	# Keep newly visible controls from increasing the sidebar's minimum width.
	inspector_controls_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_SHOW_NEVER
	inspector_layout.add_child(inspector_controls_scroll)
	var inspector_controls := VBoxContainer.new()
	inspector_controls.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	inspector_controls.add_theme_constant_override("separation", 8)
	inspector_controls_scroll.add_child(inspector_controls)
	flow_detail_label = Label.new()
	flow_detail_label.add_theme_font_size_override("font_size", 14)
	flow_detail_label.add_theme_color_override("font_color", Color("9a661e"))
	flow_detail_label.autowrap_mode = TextServer.AUTOWRAP_OFF
	flow_detail_label.custom_minimum_size.y = 58
	hud.slots.Statistics.add_child(flow_detail_label)
	flow_detail_separator = HSeparator.new()
	hud.slots.Statistics.add_child(flow_detail_separator)
	flow_detail_label.visible = false
	flow_detail_separator.visible = false
	scope_breadcrumb = RichTextLabel.new()
	scope_breadcrumb.bbcode_enabled = true
	scope_breadcrumb.scroll_active = false
	scope_breadcrumb.custom_minimum_size.y = 44
	scope_breadcrumb.meta_clicked.connect(_on_inspector_meta_clicked)
	inspector_controls.add_child(scope_breadcrumb)
	fiscal_label = Label.new()
	fiscal_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	fiscal_label.add_theme_color_override("font_color", Color("396e60"))
	inspector_controls.add_child(fiscal_label)
	zoning_controls = VBoxContainer.new()
	zoning_controls.visible = false
	inspector_controls.add_child(zoning_controls)
	zoning_status_label = Label.new()
	zoning_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	zoning_status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	zoning_controls.add_child(zoning_status_label)
	_build_district_controls()
	_build_park_controls()
	review_queue_label = Label.new()
	review_queue_label.text = "GROWTH · districts filling in"
	review_queue_label.visible = false
	hud.slots.Zoning.add_child(review_queue_label)
	review_queue_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	review_queue = ItemList.new()
	review_queue.custom_minimum_size.y = 112
	review_queue.visible = false
	review_queue.item_activated.connect(func(index: int) -> void:
		if index >= 0 and index < review_queue_keys.size() and region != null:
			var candidate_id: int = int(region.development_candidate_keys.get(review_queue_keys[index], -1))
			if candidate_id >= 0:
				_on_candidate_selected(candidate_id))
	hud.slots.Zoning.add_child(review_queue)
	_build_policy_controls()
	growth_policy_controls = VBoxContainer.new()
	growth_policy_controls.visible = false
	inspector_controls.add_child(growth_policy_controls)
	for field in ["growth_focus", "block_design", "land_use_focus", "density"]:
		var row := HBoxContainer.new()
		growth_policy_controls.add_child(row)
		var label := Label.new()
		label.text = {"growth_focus": "Growth", "block_design": "Blocks", "land_use_focus": "Land use", "density": "Density"}[field]
		label.custom_minimum_size.x = 72
		row.add_child(label)
		var input := OptionButton.new()
		for option in {
			"growth_focus": ["Balanced", "Near center"],
			"block_design": ["Automatic", "Long across", "Long along"],
			"land_use_focus": ["Local mix", "Homes", "Jobs", "Mixed use"],
			"density": ["Low", "Medium", "High"],
		}[field]:
			input.add_item(option)
		input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		input.item_selected.connect(_on_urban_policy_selected.bind(field))
		row.add_child(input)
		urban_policy_inputs[field] = input
	state_tax_controls = HBoxContainer.new()
	state_tax_controls.add_theme_constant_override("separation", 8)
	inspector_controls.add_child(state_tax_controls)
	var tax_label := Label.new()
	tax_label.text = "State income tax"
	state_tax_controls.add_child(tax_label)
	tax_input = SpinBox.new()
	tax_input.min_value = 0
	tax_input.max_value = 40
	tax_input.step = 1
	tax_input.suffix = "%"
	tax_input.value = 10
	tax_input.custom_minimum_size.x = 94
	tax_input.tooltip_text = "Changes at the next midnight"
	tax_input.value_changed.connect(_on_tax_changed)
	state_tax_controls.add_child(tax_input)
	jurisdiction_policy_controls = HBoxContainer.new()
	jurisdiction_policy_controls.add_theme_constant_override("separation", 8)
	inspector_controls.add_child(jurisdiction_policy_controls)
	policy_selector = OptionButton.new()
	policy_selector.custom_minimum_size.x = 175
	policy_selector.item_selected.connect(_on_policy_selected)
	jurisdiction_policy_controls.add_child(policy_selector)
	policy_input = SpinBox.new()
	policy_input.custom_minimum_size.x = 105
	policy_input.value_changed.connect(_on_policy_changed)
	jurisdiction_policy_controls.add_child(policy_input)
	street_policy_box = VBoxContainer.new()
	street_policy_box.visible = false
	inspector_controls.add_child(street_policy_box)
	inspector_controls.add_child(HSeparator.new())
	open_area_button = Button.new()
	open_area_button.visible = false
	open_area_button.tooltip_text = "Open this area • Enter or double-click it on the map"
	open_area_button.pressed.connect(func(): _navigate_to(selected_jurisdiction_id))
	inspector_controls.add_child(open_area_button)
	join_city_button = Button.new()
	join_city_button.visible = false
	join_city_button.tooltip_text = "Make this town yours: you can edit it, and the towns around it are discovered"
	join_city_button.pressed.connect(_on_join_city_pressed)
	inspector_controls.add_child(join_city_button)
	summaries = AreaSummaries.new()
	summary_panel = SummaryPanel.new()
	summary_panel.summaries = summaries
	summary_panel.visible = false
	inspector_controls.add_child(summary_panel)
	inspector = RichTextLabel.new()
	inspector.bbcode_enabled = true
	inspector.selection_enabled = true
	inspector.meta_clicked.connect(_on_inspector_meta_clicked)
	inspector.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	inspector.custom_minimum_size.y = 90
	inspector.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	inspector.fit_content = true
	inspector.scroll_active = false
	inspector.add_theme_font_size_override("normal_font_size", 14)
	inspector_controls.add_child(inspector)
	hud.inspector_scroll = inspector_controls_scroll
	toll_controls.reparent(inspector_controls)
	inspector_controls.move_child(toll_controls,0)
	_build_hud_map_controls()
	hud._layout()



func _build_hud_map_controls() -> void:
	var navigation := HBoxContainer.new()
	hud.slots.Map.add_child(navigation)
	for title in ["−","+","Fit view"]:
		var button := Button.new()
		button.text = title
		button.focus_mode = Control.FOCUS_NONE
		button.pressed.connect(func():
			if title=="Fit view": _navigate_to(levels.area_id)
			else: map_view.zoom_by(1.6 if title=="+" else .625))
		navigation.add_child(button)
	var layers := HFlowContainer.new()
	hud.slots.Map.add_child(layers)
	for title in ["Terrain","Slope","Contours","Traffic","Transit"]:
		var toggle := CheckButton.new()
		toggle.text = title
		toggle.focus_mode = Control.FOCUS_NONE
		toggle.toggled.connect(func(enabled): map_view.set_overlay(title,enabled))
		layers.add_child(toggle)
		hud.map_buttons[title] = toggle
	map_view.overlay_changed.connect(func(title,enabled): hud.map_buttons[title].set_pressed_no_signal(enabled))
	hud.trips_toggle = CheckButton.new()
	hud.trips_toggle.text = "Show trips on map"
	hud.trips_toggle.toggled.connect(func(enabled): _on_map_mode_selected(1 if enabled else 0))
	hud.slots.Statistics.add_child(hud.trips_toggle)
	hud.slots.Statistics.move_child(hud.trips_toggle,2)


func _on_hud_section(value: String) -> void:
	if value != "Transit" and transit_tool.drawing:
		transit_tool.cancel()
	# Street policies show on the map while transit is planned.
	_show_street_policies(value == "Transit" or street_pick_area >= 0)
	_on_map_mode_selected(2 if value=="Zoning" else 0)
	_on_road_tool_selected(0)
	var available: Array = LEVEL_TOOLS.get(levels.level() if region != null else "State", [[], []])[1]
	if value == "Roads":
		_on_road_tool_selected(available[0] if not available.is_empty() and region != null else 1)
	elif value=="Statistics": hud.hide_inspector()


func _choose_hud_tool(index: int) -> void:
	hud.select_section("Roads",false)
	_on_map_mode_selected(0)
	_on_road_tool_selected(index)


func _dismiss_hud() -> void:
	if map_view != null and not map_view.flow_trace.is_empty():
		clear_flow_trace()
		return
	if not district_staged.is_empty():
		_unstage_district()
		return
	if not district_fusing.is_empty():
		_restage_fusing()
		return
	if map_view!=null and not map_view.district_placing.is_empty():
		_choose_district("")
		return
	if map_view!=null and not map_view.park_mode.is_empty():
		if not map_view.park_blocks.is_empty():
			map_view.park_blocks.clear()
			_request_park_preview()
			map_view.refresh_dynamic()
		else:
			park_tool_selector.select(0)
			_set_park_tool(0)
		return
	if junction_tool.visible and junction_tool.deselect():
		return
	if road_draw.active:
		road_draw.back()
		road_draw_notice = ""
		map_view.refresh_dynamic()
		_update_road_status()
	elif not pending_road_preview.is_empty():
		_cancel_road_preview()
	elif not hud.section.is_empty():
		hud.select_section("")
	elif hud.inspector_panel.visible:
		hud.hide_inspector()
	elif region != null and levels.parent_area() >= 0:
		_navigate_up()
	else:
		hud.select_section("Menu")


func _compact_count(value: int) -> String:
	if absi(value)>=1000000000: return "%.1fB" % (float(value)/1000000000.0)
	if absi(value)>=1000000: return "%.1fM" % (float(value)/1000000.0)
	if absi(value)>=10000: return "%.0fk" % (float(value)/1000.0)
	return _format_count(value)


func _panel_style(color: Color, padding: int) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.set_corner_radius_all(12)
	style.content_margin_left = padding
	style.content_margin_right = padding
	style.content_margin_top = padding
	style.content_margin_bottom = padding
	return style


func _on_generate_pressed() -> void:
	if generation_thread != null:
		return
	var seed_value: int = generation_rng.randi_range(1, int(seed_input.max_value))
	while seed_value == int(seed_input.value) or (region != null and seed_value == region.generation_seed):
		seed_value = generation_rng.randi_range(1, int(seed_input.max_value))
	_generate_region(seed_value)


func _on_quit_pressed() -> void:
	get_tree().quit()


func _on_play_pressed() -> void:
	playing = not playing
	if playing:
		inspected_hour = -1
	elif map_view != null and map_view.map_mode in ["Roads", "Trips"]:
		map_view.queue_redraw()
		trip_redraw_pending = false
	_show_speed_state()


func _set_speed(level: int) -> void:
	preferred_speed_level = clampi(level, 0, SPEED_PRESETS.size() - 1)
	if not playing:
		_on_play_pressed()
	_apply_speed()


## Every speed is available at every level; the simulation picks its own detail.
func _speed_limit() -> int:
	return SPEED_PRESETS.size() - 1


## Applies the preferred speed, capped by what the current inspection scope allows.
func _apply_speed() -> void:
	speed_level = mini(preferred_speed_level, _speed_limit())
	var preset: Array = SPEED_PRESETS[speed_level]
	_on_speed_selected(preset[1])
	if simulation_mode != preset[0]:
		_on_mode_selected(preset[0])
	_show_speed_state()


func _show_speed_state() -> void:
	if speed_controls == null:
		return
	# A developer mode choice can bypass the presets; reflect it unless a preset change is still deferred.
	if deferred_mode_index < 0:
		for level in range(SPEED_PRESETS.size()):
			if SPEED_PRESETS[level][0] == simulation_mode and SPEED_PRESETS[level][1] == pace_index:
				speed_level = level
	speed_controls.show_state(playing, speed_level, _speed_limit())


func _open_main_menu() -> void:
	if not main_menu.visible:
		menu_resume_playing = playing
	playing = false
	hud.select_section("")
	_show_speed_state()
	main_menu.open(region != null, SaveGame.exists(save_path))


func _close_main_menu() -> void:
	if region == null:
		return
	main_menu.hide()
	playing = menu_resume_playing
	_show_speed_state()


func _on_dev_mode_toggled(enabled: bool) -> void:
	dev_mode_enabled = enabled
	dev_mode_button.text = "Dev Mode: On" if enabled else "Dev Mode: Off"
	if region == null:
		return
	if _region_snapshot_busy():
		deferred_region_edits.append(Callable(self, "_apply_dev_mode"))
		return
	_apply_dev_mode()


func _apply_dev_mode() -> void:
	_discard_pending_day()
	region.dev_mode = dev_mode_enabled
	_refresh_region_summary()
	_update_road_status()
	_refresh_inspector(false)
	_queue_next_day(last_dynamics_day_key)


func _on_speed_selected(index: int) -> void:
	pace_index = clampi(index, 0, PACES.size() - 1)
	if speed_selector.selected != pace_index:
		speed_selector.select(pace_index)
	speed_multiplier = [1.0, 60.0, 3600.0, 86400.0][simulation_mode] * float(PACES[pace_index]) / 3600.0


## How many times faster than at 1× the animated streets run: the clock
## multiplier in Minute steps; in coarser steps the streets keep 1×.
func street_pace() -> float:
	return minf(float(PACES[pace_index]), MAX_STREET_PACE) if simulation_mode == MultiScaleTraffic.MINUTE else 1.0


func _on_mode_selected(index: int) -> void:
	# A new district changes the neighborhood count immediately, while its
	# matching demand and traffic profiles arrive from the rebuild worker.
	if region != null and _region_snapshot_busy():
		deferred_mode_index = index
		mode_selector.select(simulation_mode - MultiScaleTraffic.MINUTE)
		return
	if index < MultiScaleTraffic.MINUTE or index > MultiScaleTraffic.DAY:
		return
	var old_mode: int = simulation_mode
	if old_mode != index:
		simulation_credit = 0.0
		if calendar_clock != null:
			calendar_clock.visual_offset_seconds = 0.0
	if old_mode != index and (old_mode == MultiScaleTraffic.DAY or index == MultiScaleTraffic.DAY):
		_discard_pending_day(false)
	simulation_mode = index
	mode_selector.select(index - MultiScaleTraffic.MINUTE)
	if old_mode != index:
		week_timeline_history.clear()
		week_timeline_start_key = traffic_state.day_key if index == MultiScaleTraffic.DAY and traffic_state != null else -1
	if region != null and traffic_state != null:
		if traffic_state.unix_seconds < (traffic_state.day_key + 1) * 86400:
			MultiScaleTraffic.change_mode(region, flow_profile, traffic_state, old_mode, index)
		map_view.set_detail_level(_map_detail_level())
		map_view.queue_redraw()
	_on_speed_selected(pace_index)
	if simulation_mode == MultiScaleTraffic.DAY and traffic_state != null:
		_ensure_week_worker()
	if traffic_state != null and traffic_state.unix_seconds >= (traffic_state.day_key + 1) * 86400:
		_queue_next_day(traffic_state.day_key)
		if old_mode == MultiScaleTraffic.DAY and simulation_mode <= MultiScaleTraffic.MINUTE:
			pending_day_source_mode = old_mode
	if calendar_clock != null:
		_sync_clock_view()
	_show_speed_state()


func _format_sim_duration(seconds: float) -> String:
	if seconds >= 86400.0:
		return "%.2f d" % (seconds / 86400.0)
	if seconds >= 3600.0:
		return "%.1f h" % (seconds / 3600.0)
	if seconds >= 60.0:
		return "%.1f min" % (seconds / 60.0)
	return "%.1f s" % seconds


func _on_purpose_selected(index: int) -> void:
	flow_purpose = [FlowProfile.ALL, FlowProfile.WORK, FlowProfile.COMMERCIAL, FlowProfile.SOCIAL][index]
	map_view.set_purpose(flow_purpose)
	flow_timeline.set_purpose(flow_purpose)
	_update_flow_detail()


func _on_time_selected(hour: int, minute: int) -> void:
	inspected_hour = hour
	inspected_minute = minute
	playing = false
	_show_speed_state()
	_sync_clock_view()


func _on_tax_changed(value: float) -> void:
	if region == null:
		return
	if _region_snapshot_busy():
		deferred_region_edits.append(Callable(self, "_on_tax_changed").bind(value))
		return
	_record_setting_undo("State income tax", "policy:0:income_tax_rate", _pending_value(0, -1, "income_tax_rate"), func(old: float):
		tax_input.set_value_no_signal(old * 100.0)
		_on_tax_changed(old * 100.0))
	_discard_pending_day()
	FiscalCalculator.queue_policy(region, 0, "income_tax_rate", value / 100.0, calendar_clock.unix_seconds)
	_invalidate_traffic_forecast()
	_queue_next_day(last_dynamics_day_key)
	_refresh_fiscal_controls()
	_refresh_inspector(false)


func _on_jurisdiction_selected(area_id: int, show_panel: bool = true) -> void:
	if not show_panel:
		_on_jurisdiction_selected(area_id)
		hud.hide_inspector()
		return
	hud.show_inspector()
	if region == null or area_id < 0 or area_id >= region.jurisdictions.size():
		return
	map_view.selected_local_street = Vector2i(-1, -1)
	selected_candidate_id = -1
	selected_candidate_key = ""
	zoning_controls.visible = false
	map_view.set_selected_candidate(-1)
	selected_jurisdiction_id = area_id
	var area = region.jurisdictions[area_id]
	_refresh_growth_policy_controls()
	var enterable: bool = levels.is_child(area_id)
	open_area_button.visible = enterable
	_refresh_join_button(area)
	if enterable:
		open_area_button.text = "Open %s  ›" % area.name
	summary_panel.show_area(area_id)
	_cancel_road_preview()
	selected_road_link_id = -1
	_refresh_toll_controls()
	map_view.set_selected_road_link(-1)
	map_view.set_selected_jurisdiction(area.id)
	map_view.set_selected(-1)
	policy_options.clear()
	policy_selector.clear()
	match area.kind:
		"County":
			policy_options = [
				{"label": "Income tax", "property": "income_tax_rate", "max": 30.0, "step": 0.5, "percent": true},
				{"label": "Property tax", "property": "property_tax_rate", "max": 2.0, "step": 0.1, "percent": true},
				{"label": "Sales tax", "property": "sales_tax_rate", "max": 15.0, "step": 0.5, "percent": true},
			]
		"City":
			policy_options = [
				{"label": "Parking fee", "property": "parking_fee", "max": 50.0, "step": 0.25, "percent": false},
				{"label": "Congestion fee", "property": "congestion_fee", "max": 50.0, "step": 0.25, "percent": false},
				{"label": "Charge starts", "property": "congestion_start_hour", "max": 23.0, "step": 1.0, "percent": false},
				{"label": "Charge ends", "property": "congestion_end_hour", "max": 23.0, "step": 1.0, "percent": false},
			]
		"Neighborhood":
			policy_options = [{"label": "Parking fee", "property": "parking_fee", "max": 50.0, "step": 0.25, "percent": false}]
	for option in policy_options:
		policy_selector.add_item(option["label"])
	_refresh_street_policy_box()
	state_tax_controls.visible = area.kind == "State"
	jurisdiction_policy_controls.visible = not policy_options.is_empty()
	_on_policy_selected(0)
	_refresh_fiscal_controls()
	_refresh_scope_breadcrumb()
	_update_flow_detail()
	if area.kind == "Neighborhood":
		_on_neighborhood_selected(area.neighborhood_ids[0])
	else:
		_show_jurisdiction_inspector()
	_refresh_review_queue()


func _on_policy_selected(index: int) -> void:
	if region == null or policy_options.is_empty():
		return
	var option: Dictionary = policy_options[index]
	var area = region.jurisdictions[selected_jurisdiction_id]
	suppress_policy_input = true
	policy_input.min_value = 0.0
	policy_input.max_value = option["max"]
	policy_input.step = option["step"]
	policy_input.suffix = "%" if option["percent"] else ("h" if str(option["property"]).contains("hour") else "$")
	policy_input.value = float(area.get(option["property"])) * (100.0 if option["percent"] else 1.0)
	suppress_policy_input = false


func _on_policy_changed(value: float) -> void:
	if suppress_policy_input or region == null or policy_options.is_empty():
		return
	var option: Dictionary = policy_options[policy_selector.selected]
	var policy_value: float = value / 100.0 if option["percent"] else value
	if _region_snapshot_busy():
		deferred_region_edits.append(Callable(self, "_apply_specific_policy").bind(selected_jurisdiction_id, option["property"], policy_value))
		return
	_apply_specific_policy(selected_jurisdiction_id, option["property"], policy_value)


func _apply_specific_policy(area_id: int, property_name: String, policy_value: float) -> void:
	_record_setting_undo("%s %s" % [region.jurisdictions[area_id].name, property_name.replace("_", " ")], "policy:%d:%s" % [area_id, property_name], _pending_value(area_id, -1, property_name), func(old: float):
		_apply_specific_policy(area_id, property_name, old)
		if selected_jurisdiction_id == area_id: _on_policy_selected(policy_selector.selected))
	_discard_pending_day()
	FiscalCalculator.queue_policy(region, area_id, property_name, policy_value, calendar_clock.unix_seconds)
	_invalidate_traffic_forecast()
	_queue_next_day(last_dynamics_day_key)
	_refresh_fiscal_controls()


func _refresh_fiscal_controls() -> void:
	if region == null or selected_jurisdiction_id < 0 or selected_jurisdiction_id >= region.jurisdictions.size():
		return
	var area = region.jurisdictions[selected_jurisdiction_id]
	var pending_text := ""
	for policy in region.pending_policy_changes:
		if int(policy.get("jurisdiction_id", -1)) == area.id:
			var effective: Dictionary = Time.get_datetime_dict_from_unix_time(int(policy["effective_seconds"]))
			pending_text = "  •  Next change %02d:%02d" % [effective["hour"], effective["minute"]]
	var balance: float = area.treasury
	var income: float = area.daily_income_revenue
	var property: float = area.daily_property_revenue
	var sales: float = area.daily_sales_revenue
	var fees: float = area.daily_fee_revenue
	var grants: float = area.daily_grant_revenue
	var transfers: float = area.daily_transfer_expense
	var upkeep: float = area.daily_road_upkeep
	var child_balance := 0.0
	if area.kind == "Region":
		var stack: Array = area.child_ids.duplicate()
		while not stack.is_empty():
			var child = region.jurisdictions[stack.pop_back()]
			child_balance += child.treasury
			stack.append_array(child.child_ids)
	var totals: Dictionary = region.get_jurisdiction_totals(area.id)
	var available_text: String = "∞" if region.dev_mode else _format_count(roundi(balance))
	fiscal_label.text = "%s  •  $%s available  •  $%s reserved  •  $%s/day net%s" % [area.name, available_text, _format_count(region.reserved_development_funds(area.id)), _format_count(roundi(area.daily_net())), pending_text]
	fiscal_label.tooltip_text = "%s: %s people, %s jobs\nAvailable treasury $%s • Development reserves $%s\nIncome $%s/day  •  Property $%s/day\nSales $%s today  •  Fees $%s today\nState grants $%s/day  •  Transfers $%s/day\nRoad upkeep $%s/day · Parks $%s/day\nTransit fares $%s/day · Transit operations $%s/day" % [
		area.name, _format_count(totals["population"]), _format_count(totals["jobs"]), available_text, _format_count(region.reserved_development_funds(area.id)),
		_format_count(roundi(income)), _format_count(roundi(property)),
		_format_count(roundi(sales)), _format_count(roundi(fees)), _format_count(roundi(grants)), _format_count(roundi(transfers)), _format_count(roundi(upkeep)), _format_count(roundi(area.daily_park_upkeep)), _format_count(roundi(area.daily_transit_revenue)), _format_count(roundi(area.daily_transit_expense))]
	hud.population_label.text = "%s people" % _compact_count(int(totals.population))
	hud.population_label.tooltip_text = "%s • %s people" % [area.name,_format_count(int(totals.population))]
	hud.funds_button.text = "$%s" % ("∞" if region.dev_mode else _compact_count(roundi(balance)))
	hud.funds_button.tooltip_text = fiscal_label.tooltip_text
	if area.kind == "Region":
		fiscal_label.tooltip_text += "\nOther local treasuries $%s" % _format_count(roundi(child_balance))


func _refresh_scope_breadcrumb() -> void:
	var area = region.jurisdictions[selected_jurisdiction_id]
	if area.parent_id >= 0:
		var parent = region.jurisdictions[area.parent_id]
		scope_breadcrumb.text = "[url=jurisdiction:%d]← %s[/url]\n[b]%s · %s[/b]" % [parent.id, parent.name, area.kind, area.name]
	else:
		scope_breadcrumb.text = "[b]%s · %s[/b]" % [area.kind, area.name]


func _on_inspector_meta_clicked(meta: Variant) -> void:
	var link: String = str(meta)
	if link.begins_with("development:"):
		var neighborhood_id: int = int(link.trim_prefix("development:"))
		for candidate in region.development_candidates:
			if int(candidate["neighborhood_id"]) == neighborhood_id:
				_on_candidate_selected(candidate["id"])
				return
	if not link.begins_with("jurisdiction:"):
		return
	var id_text: String = link.trim_prefix("jurisdiction:")
	if id_text.is_valid_int():
		if levels.can_move_to(int(id_text)):
			_navigate_to(int(id_text))
		else:
			_on_jurisdiction_selected(int(id_text))


func _show_jurisdiction_inspector(reset_scroll: bool = true) -> void:
	var area = region.jurisdictions[selected_jurisdiction_id]
	_refresh_growth_policy_controls()
	if area.kind == "Neighborhood":
		_on_neighborhood_selected(area.neighborhood_ids[0], reset_scroll)
		return
	var totals: Dictionary = region.get_jurisdiction_totals(area.id)
	var lines := PackedStringArray()
	if not inspector_notice.is_empty():
		lines.append("[color=#287b88][b]%s[/b][/color]" % inspector_notice)
		inspector_notice = ""
	lines.append("[font_size=22][b]%s[/b][/font_size]" % area.name)
	lines.append("[color=#667d83]%s[/color]" % area.kind)
	if area.kind == "City":
		var city_id: int = region.city_jurisdiction_ids.find(area.id)
		var status: String = CityUnlocks.status(region, city_id)
		lines.append("[b]%s[/b]  •  Development: %s" % [status, region.city_development_state(area.id)])
		if status == CityUnlocks.DISCOVERED:
			lines.append("A neighbouring town: it grows on its own and trades commuters with yours. Join it to build and plan in it.")
		elif status == CityUnlocks.HIDDEN:
			lines.append("Unexplored land.")
	lines.append("")
	lines.append("Population: %s" % _format_count(totals["population"]))
	lines.append("Households: %s / %s homes" % [_format_count(totals["households"]), _format_count(totals["housing_capacity"])])
	lines.append("Jobs: %s / %s capacity" % [_format_count(totals["jobs"]), _format_count(totals["job_capacity"])])
	var visible_children: Array[int] = []
	for child_id in area.child_ids:
		var child = region.jurisdictions[child_id]
		if child.kind == "Neighborhood" and (child.neighborhood_ids.is_empty() or region.neighborhoods[child.neighborhood_ids[0]].street_layout == null):
			continue
		visible_children.append(child_id)
	if not visible_children.is_empty():
		var child_kind: String = region.jurisdictions[visible_children[0]].kind
		var child_heading: String = {"County": "COUNTIES", "City": "CITIES"}.get(child_kind, child_kind.to_upper() + "S")
		lines.append("")
		lines.append("[color=#287b88][b]%s · CLICK A NAME TO OPEN[/b][/color]" % child_heading)
		for child_id in visible_children:
			var child = region.jurisdictions[child_id]
			var child_totals: Dictionary = region.get_jurisdiction_totals(child_id)
			lines.append("[url=jurisdiction:%d][color=#287b88]%s[/color][/url]" % [child_id, child.name])
			lines.append("  %s people  •  %s jobs" % [_format_count(child_totals["population"]), _format_count(child_totals["jobs"])])
	var previous_scroll: float = inspector.get_v_scroll_bar().value
	inspector.text = "\n".join(lines)
	if reset_scroll:
		inspector.scroll_to_line(0)
	else:
		inspector.get_v_scroll_bar().value = previous_scroll


## Deletes the saved state (the menu asks first).
func _delete_save() -> void:
	var deleted: Dictionary = SaveGame.delete(save_path)
	main_menu.set_can_load(SaveGame.exists(save_path))
	main_menu.show_save_note("Save deleted." if deleted.ok else String(deleted.reason))


## Saves the published world (workers only read it). The game pauses for the
## moment it takes (well under a second for a few towns).
func _save_game() -> void:
	if region == null or is_instance_valid(generation_overlay) or generation_thread != null:
		return
	var saved: Dictionary = SaveGame.save(region, calendar_clock.unix_seconds, save_path)
	var text: String = "Saved at %s." % Time.get_time_string_from_system().left(5) if saved.ok else String(saved.reason)
	main_menu.show_save_note(text)
	main_menu.set_can_load(SaveGame.exists(save_path))
	inspector_notice = text
	_refresh_inspector(false)


## With a save path, loads that save instead of generating from the seed.
func _generate_region(seed_value: int, load_path: String = "") -> void:
	if generation_thread != null or generation_start_pending or generation_render_pending:
		return
	generation_start_pending=true
	if generation_progress==null or not generation_progress.status().failed:
		generation_previous_playing=playing
	playing=false
	_discard_pending_day()
	generation_progress=preload("res://scripts/simulation/generation_progress.gd").new()
	if is_instance_valid(generation_overlay): generation_overlay.queue_free()
	generation_overlay=preload("res://scripts/ui/generation_overlay.gd").new()
	generation_overlay.reporter=generation_progress
	generation_overlay.can_return=region!=null
	generation_overlay.retry_requested.connect(func():_generate_region(seed_value, load_path))
	generation_overlay.back_requested.connect(_dismiss_generation_failure)
	add_child(generation_overlay)
	discard_road_rebuild = road_rebuild_thread != null
	if development_job != null: development_job.cancel()
	development_dirty_cities.clear()
	park_preparation_request.clear()
	park_preview.clear()
	park_preview_serial+=1
	if map_view!=null: map_view.set_park_mode("")
	if park_tool_selector!=null:
		park_tool_selector.select(0)
		_set_park_tool(0)
	if load_path.is_empty(): seed_input.set_value_no_signal(seed_value)
	main_menu.set_busy(true)
	main_menu.hide()
	summary_label.text = "Generating a new world…" if load_path.is_empty() else "Loading the saved state…"
	# Show the loading interface before starting CPU work. Drain old workers
	# asynchronously so generation cannot race their shared routing helpers.
	await get_tree().process_frame
	await get_tree().process_frame
	while not retired_day_threads.is_empty() or road_rebuild_thread!=null or development_thread!=null:
		await get_tree().process_frame
	generation_start_pending=false
	var worker := Thread.new()
	var task := Callable(RegionSetup, "build").bind(seed_value, tax_input.value / 100.0, generation_progress)
	if not load_path.is_empty():
		generation_progress.report("Loading the saved state")
		task = Callable(SaveGame, "load_game").bind(load_path)
	if worker.start(task, Thread.PRIORITY_NORMAL) != OK:
		main_menu.set_busy(false)
		push_error("Could not start region generation worker.")
		_generation_failed("Could not start generation. Please retry.")
		return
	generation_thread = worker


func _poll_generation() -> void:
	if generation_render_pending and map_view.chunk_renderer.is_settled() and not map_view.terrain_base_textures.is_empty():
		generation_progress.report("Ready")
		print("State ready seed=%d cities=%d: %s"%[region.generation_seed,region.cities.size(),{ "seconds":generation_progress.status().seconds,"stages_us":generation_progress.status().timings,"measurements_us":generation_progress.status().measurements,"map_preparation_us":map_view.chunk_renderer.source.get("preparation_us",{})}])
		generation_render_pending=false
		map_view.chunk_renderer.preparing_world=false
		generation_overlay.queue_free()
		playing=true
		_show_speed_state()
	if generation_thread == null or generation_thread.is_alive():
		return
	var result: Dictionary = generation_thread.wait_to_finish()
	generation_thread = null
	main_menu.set_busy(false)
	if result.is_empty():
		push_error("Region generation returned no data.")
		_generation_failed("Generation returned no data. Please retry.")
		return
	if not result.get("errors",PackedStringArray()).is_empty():
		if not result.get("load_failed", false): push_error("Invalid generated region: "+str(result.errors))
		_generation_failed(String(result.errors[0]) if result.get("load_failed", false) else "The generated world failed validation. Try another seed or retry.")
		_retire_simulation_data(result)
		return
	_apply_generated_region(result)
	map_view.chunk_renderer.preparing_world=true
	playing=false
	generation_progress.report("Drawing the map")
	generation_render_pending=true


func _generation_failed(message:String) -> void:
	generation_progress.report(message)
	generation_progress.mutex.lock()
	generation_progress.failed=true
	generation_progress.mutex.unlock()
	playing=false


func _dismiss_generation_failure() -> void:
	if is_instance_valid(generation_overlay): generation_overlay.queue_free()
	playing=generation_previous_playing
	if region!=null: _refresh_region_summary()
	else: main_menu.open(false, SaveGame.exists(save_path))


func _apply_generated_region(result: Dictionary) -> void:
	_discard_pending_day()
	transit_tool.cancel()
	set_3d_view(false)
	city_view.clear()
	city_view.city_id = -1
	deferred_region_edits.clear()
	demand_refresh = {}
	deferred_mode_index = -1
	region = result["region"]
	region.dev_mode = dev_mode_enabled
	flow_profile = result["flow"]
	traffic_state = result["traffic_state"]
	calendar_clock = result["clock"]
	last_dynamics_day_key = traffic_state.day_key
	traffic_profile = traffic_state.profile
	week_timeline_history.clear()
	week_timeline_start_key = traffic_state.day_key if simulation_mode == MultiScaleTraffic.DAY else -1
	inspected_hour = -1
	var errors: PackedStringArray = result["errors"]
	if not errors.is_empty():
		push_error("Invalid generated region: " + "; ".join(errors))
		inspector.text = "[color=#b13f3f]Region generation failed validation.[/color]"
		return
	next_day_profile = null
	road_draw = RoadDrawTool.new()
	map_view.road_draw = road_draw
	pending_road_preview.clear()
	selected_road_link_id = -1
	selected_candidate_id = -1
	selected_candidate_key = ""
	zoning_controls.visible = false
	map_view.set_region(region)
	map_view.selected_local_street = Vector2i(-1, -1)
	map_view.set_map_mode("Roads")
	map_view.set_detail_level(_map_detail_level())
	map_mode_selector.select(0)
	road_tool_selector.select(0)
	road_build_button.text = "Build"
	map_view.set_road_tool("Inspect")
	map_view.set_traffic_profile(traffic_profile)
	map_view.set_flow_profile(flow_profile)
	flow_timeline.set_profile(flow_profile)
	_update_road_status()
	map_view.set_purpose(flow_purpose)
	flow_timeline.set_purpose(flow_purpose)
	_refresh_region_summary()
	_on_jurisdiction_selected(0)
	hud.select_section("",false)
	hud.hide_inspector()
	levels.reset()
	undo_stack.clear()
	summaries.clear()
	last_day_traffic_profile = null
	_navigate_to(levels.home_area(), false)
	_sync_clock_view()
	playing = true
	world_info_label.text = "%s  •  seed %d" % [region.state_name, region.generation_seed]
	_show_speed_state()
	simulation_credit = 0.0


func _refresh_region_summary(prepared_stats: Dictionary = {}) -> void:
	_refresh_demand()
	var totals: Dictionary = prepared_stats if not prepared_stats.is_empty() else region.get_region_totals()
	summary_label.text = "%s  •  %d regions  •  %d counties  •  %d cities  •  %d neighborhoods  •  %s people  •  %s jobs" % [
		region.state_name, region.region_ids.size(), region.county_ids.size(), region.cities.size(), region.neighborhoods.size(),
		_format_count(totals["population"]), _format_count(totals["jobs"]),
	]
	var balance: float = float(prepared_stats.get("balance", 0.0))
	var net: float = float(prepared_stats.get("net", 0.0))
	if prepared_stats.is_empty():
		for area in region.jurisdictions:
			balance += area.treasury
			net += area.daily_net()
		balance += region.reserved_development_funds()
	dynamics_label.text = "Today: %+d households / %+d people  •  Total funds $%s  •  Net $%s/day" % [
		region.last_household_change, region.last_population_change, "∞" if region.dev_mode else _format_count(roundi(balance)), _format_count(roundi(net))
	]
	_refresh_fiscal_controls()


func _ensure_day_profiles() -> void:
	if pending_day_result_key != last_dynamics_day_key + 1 or traffic_state == null:
		return
	if traffic_state.unix_seconds < pending_day_result_key * 86400 or traffic_state.pending_finish_hour >= 0:
		return
	_carry_last_hour(pending_day_result)
	if simulation_mode == MultiScaleTraffic.DAY:
		map_view.promote_day_road_summary()
	elif simulation_mode == MultiScaleTraffic.HOUR:
		map_view.set_hour_carry_summary(RoadTrafficSummary.completed_hour(traffic_state, 23))
	var handoff_started: int = Time.get_ticks_usec()
	last_handoff_breakdown.clear()
	if simulation_mode == MultiScaleTraffic.DAY and week_timeline_start_key >= 0:
		week_timeline_history[traffic_state.day_key] = flow_profile.get_daily_totals()
	var old_data: Dictionary = {"region": region, "flow": flow_profile, "traffic_state": traffic_state, "traffic_profile": traffic_profile}
	var summary_stats: Dictionary = pending_day_result.get("summary_stats", {})
	region = pending_day_result["region"]
	region.dev_mode = dev_mode_enabled
	flow_profile = pending_day_result["flow"]
	traffic_state = pending_day_result["traffic_state"]
	traffic_profile = traffic_state.profile
	if pending_day_source_mode >= 0 and pending_day_source_mode != simulation_mode:
		MultiScaleTraffic.change_mode(region, flow_profile, traffic_state, pending_day_source_mode, simulation_mode)
	pending_day_source_mode = -1
	pending_day_result = {}
	pending_day_result_key = -1
	last_dynamics_day_key = traffic_state.day_key
	calendar_clock.unix_seconds = traffic_state.unix_seconds
	map_view.region = region
	map_view.set_flow_profile(flow_profile)
	map_view.set_traffic_profile(traffic_profile)
	flow_timeline.set_profile(flow_profile)
	next_day_profile = null
	map_view.set_next_day_profile(null)
	flow_timeline.set_next_day_profile(null)
	last_handoff_breakdown["assign"] = Time.get_ticks_usec() - handoff_started
	_retire_simulation_data(old_data)
	last_handoff_breakdown["retire"] = Time.get_ticks_usec() - handoff_started
	_refresh_region_summary(summary_stats)
	last_handoff_breakdown["summary"] = Time.get_ticks_usec() - handoff_started
	pending_inspector_refresh = true
	_update_road_status()
	last_handoff_breakdown["total"] = Time.get_ticks_usec() - handoff_started


func _retire_simulation_data(payload: Dictionary) -> void:
	var worker := Thread.new()
	if worker.start(Callable(RegionSnapshot, "release_retired_data").bind(payload), Thread.PRIORITY_LOW) == OK:
		retired_data_threads.append(worker)
	else:
		# Keep the payload alive and retry on a later frame if a thread cannot start.
		retired_data_backlog.append(payload)


func _reap_finished_data_threads() -> void:
	for index in range(retired_data_threads.size() - 1, -1, -1):
		if not retired_data_threads[index].is_alive():
			retired_data_threads[index].wait_to_finish()
			retired_data_threads.remove_at(index)
	if not retired_data_backlog.is_empty():
		var payload: Dictionary = retired_data_backlog.pop_back()
		_retire_simulation_data(payload)


func _ensure_week_worker() -> void:
	if week_thread != null and not week_thread.is_alive():
		week_thread.wait_to_finish()
		week_thread = null
		week_buffer = null
	if week_thread != null or week_buffer != null or pending_day_thread != null or pending_day_result_key >= 0:
		return
	if _region_snapshot_busy() or not demand_refresh.is_empty():
		return
	if Time.get_ticks_msec() < day_worker_retry_at_msec:
		return
	var traffic_snapshot = MultiScaleTraffic.fork_for_week(traffic_state)
	var buffer = MultiScaleWeekBuffer.new()
	var worker := Thread.new()
	var task := Callable(MultiScaleDayCalculator, "produce_seven_day_windows").bind(region, flow_profile, traffic_snapshot, buffer)
	if worker.start(task, Thread.PRIORITY_LOW) != OK:
		day_worker_retry_at_msec = Time.get_ticks_msec() + 1000
		push_warning("Could not start seven-day worker; simulation will retry.")
		return
	week_buffer = buffer
	week_thread = worker
	active_snapshot_buffers.append(buffer)


func _region_snapshot_busy() -> bool:
	if road_rebuild_thread != null or sim_runner.running():
		return true
	for index in range(active_snapshot_buffers.size() - 1, -1, -1):
		if bool(active_snapshot_buffers[index].status()["snapshot_ready"]):
			active_snapshot_buffers.remove_at(index)
	return not active_snapshot_buffers.is_empty()


func _poll_week_worker() -> void:
	if week_buffer == null or pending_day_result_key >= 0:
		return
	var target_day_key: int = last_dynamics_day_key + 1
	var result: Dictionary = week_buffer.take(target_day_key)
	if result.is_empty():
		return
	pending_day_result = result
	pending_day_result_key = target_day_key
	pending_day_source_mode = MultiScaleTraffic.DAY
	_set_next_day_flow(pending_day_result["flow"])
	var completed_road_day: Dictionary = pending_day_result.get("completed_road_day", {})
	if int(completed_road_day.get("day_key", -1)) == traffic_state.day_key:
		map_view.set_current_day_road_summary(completed_road_day)


## Very fast speed plays prepared days. The clock follows the worker's measured
## output, slightly slower while no day is banked and slightly faster while days
## are, so it moves steadily instead of racing to midnight and stalling there.
func _effective_day_rate(target_rate: float) -> float:
	if week_buffer == null:
		return minf(target_rate, 86400.0)
	var status: Dictionary = week_buffer.status()
	var ready_days: int = int(status["ready"]) + int(pending_day_result_key == last_dynamics_day_key + 1)
	var production: float = float(status["rate"]) if int(status["produced"]) > 0 else 0.3
	var wanted: float = production * (0.85 + 0.1 * float(mini(ready_days, 4)))
	smoothed_day_rate = wanted if smoothed_day_rate <= 0.0 else lerpf(smoothed_day_rate, wanted, 0.03)
	return minf(target_rate, maxf(0.05, smoothed_day_rate) * 86400.0)


## The next day is worked out from the state at 23:00 (or earlier: next_day_head_start
## before midnight), so the clock need not stand at midnight while it is; the
## last hour's queues and revenue are carried in at midnight (_carry_last_hour).
## An edit in that hour throws it away, and it is worked out again at midnight.
func _queue_next_day(current_day_key: int) -> void:
	if traffic_state == null or traffic_state.unix_seconds < (current_day_key + 1) * 86400 - next_day_head_start or traffic_state.pending_finish_hour >= 0:
		return
	if simulation_mode == MultiScaleTraffic.DAY:
		_ensure_week_worker()
		_poll_week_worker()
		if week_buffer != null:
			return
	if Time.get_ticks_msec() < day_worker_retry_at_msec or not demand_refresh.is_empty():
		return
	var target_day_key: int = current_day_key + 1
	if pending_day_result_key == target_day_key or pending_day_key == target_day_key:
		return
	if pending_day_thread != null:
		_discard_pending_day()
	if _region_snapshot_busy():
		return
	# The worker copies the region itself: the game holds its edits until the
	# copy is made (the simulation waits at midnight for the day anyway).
	var copied = MultiScaleWeekBuffer.new()
	var worker := Thread.new()
	var traffic_snapshot = MultiScaleTraffic.fork_for_day(traffic_state)
	var task := Callable(MultiScaleDayCalculator, "advance_day_from_live").bind(region, target_day_key, flow_profile, traffic_snapshot, copied)
	if worker.start(task, Thread.PRIORITY_LOW) != OK:
		day_worker_retry_at_msec = Time.get_ticks_msec() + 1000
		push_warning("Could not start next-day worker; simulation will retry.")
		return
	active_snapshot_buffers.append(copied)
	pending_day_thread = worker
	pending_day_key = target_day_key
	pending_day_source_mode = simulation_mode
	day_queued_msec = Time.get_ticks_msec()
	# What the areas have earned so far: the copy has this much of today's.
	pending_day_revenue_mark = PackedFloat64Array()
	for area in region.jurisdictions:
		pending_day_revenue_mark.append(area.daily_sales_revenue + area.daily_fee_revenue)


## Into a next day worked out ahead (_queue_next_day): the queues on the
## streets at midnight, and what the areas earned after it was copied.
func _carry_last_hour(result: Dictionary) -> void:
	MultiScaleTraffic.carry_queues(result["traffic_state"], traffic_state)
	var next_region = result["region"]
	if pending_day_revenue_mark.size() == region.jurisdictions.size() and next_region.jurisdictions.size() == region.jurisdictions.size():
		for index in range(region.jurisdictions.size()):
			var area = region.jurisdictions[index]
			var late: float = area.daily_sales_revenue + area.daily_fee_revenue - pending_day_revenue_mark[index]
			next_region.jurisdictions[index].treasury += late
			next_region.jurisdictions[index].last_fiscal_change += late
	pending_day_revenue_mark = PackedFloat64Array()


func _poll_day_worker() -> void:
	if pending_day_thread == null or pending_day_thread.is_alive():
		return
	pending_day_result = pending_day_thread.wait_to_finish()
	day_took_msec = Time.get_ticks_msec() - day_queued_msec
	pending_day_result_key = pending_day_key
	pending_day_thread = null
	pending_day_key = -1
	_set_next_day_flow(pending_day_result["flow"])


func _set_next_day_flow(profile) -> void:
	next_day_profile = profile
	if map_view != null:
		map_view.set_next_day_profile(profile)
	if flow_timeline != null:
		flow_timeline.set_next_day_profile(profile)


func _discard_pending_day(clear_road_display: bool = true) -> void:
	_set_next_day_flow(null)
	if clear_road_display and map_view != null:
		map_view.clear_day_road_summaries()
	if week_buffer != null:
		week_buffer.cancel()
		week_buffer = null
	if week_thread != null:
		retired_day_threads.append(week_thread)
		week_thread = null
	if pending_day_thread != null:
		retired_day_threads.append(pending_day_thread)
		pending_day_thread = null
		pending_day_key = -1
	pending_day_result = {}
	pending_day_result_key = -1
	pending_day_source_mode = -1
	_reap_finished_day_threads()


func _reap_finished_day_threads() -> void:
	for index in range(retired_day_threads.size() - 1, -1, -1):
		if not retired_day_threads[index].is_alive():
			retired_day_threads[index].wait_to_finish()
			retired_day_threads.remove_at(index)


func _invalidate_traffic_forecast() -> void:
	if traffic_state == null:
		return
	MultiScaleTraffic.invalidate(traffic_state)
	traffic_profile = traffic_state.profile
	map_view.set_traffic_profile(traffic_profile)
	_discard_pending_day()


func _sync_clock_view() -> void:
	var hour: int = inspected_hour if inspected_hour >= 0 else calendar_clock.get_hour()
	var fraction: float = float(inspected_minute) / 60.0 if inspected_hour >= 0 else calendar_clock.get_hour_fraction()
	var weekend: bool = calendar_clock.is_weekend()
	var forecast: bool = inspected_hour >= 0 and hour * 60 + inspected_minute > calendar_clock.get_hour() * 60 + calendar_clock.get_minute()
	var requested_bin: int = hour * 4 + floori(fraction * 4.0)
	var traffic_ready: bool = requested_bin >= traffic_state.first_recorded_bin and requested_bin < traffic_state.next_bin
	var traffic_display_time: Vector2 = _display_traffic_time(hour, fraction)
	var inspection_status: String = ("uncalculated forecast" if forecast else "scheduled demand") if not traffic_ready else ("forecast" if forecast else "history")
	var next_day_pending: bool = traffic_state.unix_seconds >= (traffic_state.day_key + 1) * 86400 and pending_day_result_key != traffic_state.day_key + 1
	calendar_label.text = calendar_clock.get_display_text(false)
	if simulation_mode >= MultiScaleTraffic.HOUR:
		calendar_label.text += "  •  estimated traffic"
	if inspected_hour >= 0:
		calendar_label.text += "  •  Inspecting %02d:%02d %s" % [hour, inspected_minute, inspection_status]
	if next_day_pending:
		calendar_label.text += ("  •  Preparing seven-day cycle" if simulation_mode == MultiScaleTraffic.DAY else "  •  Preparing next day")
	hourly_trip_label.text = "%s trips/h  •  %s work  •  %s commercial  •  %s social" % [
		_format_count(roundi(flow_profile.get_interpolated_hourly_total(hour, fraction, FlowProfile.ALL, next_day_profile))),
		_format_count(roundi(flow_profile.get_interpolated_hourly_total(hour, fraction, FlowProfile.WORK, next_day_profile))),
		_format_count(roundi(flow_profile.get_interpolated_hourly_total(hour, fraction, FlowProfile.COMMERCIAL, next_day_profile))),
		_format_count(roundi(flow_profile.get_interpolated_hourly_total(hour, fraction, FlowProfile.SOCIAL, next_day_profile))),
	]
	calendar_label.tooltip_text = calendar_label.text
	flow_timeline.set_time(hour, fraction)
	flow_timeline.set_clock_time(calendar_clock.get_hour(), calendar_clock.get_hour_fraction())
	flow_timeline.set_weekend(weekend)
	if simulation_mode == MultiScaleTraffic.DAY:
		_sync_week_timeline()
	else:
		flow_timeline.set_week_mode(false)
	var latest_completed_hour: int = -1
	var previous_completed_hour: int = -1
	if simulation_mode == MultiScaleTraffic.HOUR and inspected_hour < 0:
		var candidate_hour: int = (traffic_state.unix_seconds - traffic_state.day_key * 86400) / 3600 - 1
		if candidate_hour >= 0 and candidate_hour * 4 + 3 < traffic_state.next_bin and candidate_hour * 4 + 3 >= traffic_state.first_recorded_bin:
			latest_completed_hour = candidate_hour
			if candidate_hour > 0 and (candidate_hour - 1) * 4 + 3 >= traffic_state.first_recorded_bin:
				previous_completed_hour = candidate_hour - 1
	map_view.set_hourly_road_history(previous_completed_hour, latest_completed_hour, fraction)
	var road_display_mode: int = RegionMap.ROAD_DAY if simulation_mode == MultiScaleTraffic.DAY else (RegionMap.ROAD_HISTORY if inspected_hour >= 0 else (RegionMap.ROAD_HOUR if simulation_mode == MultiScaleTraffic.HOUR else RegionMap.ROAD_LIVE))
	map_view.set_road_traffic_mode(road_display_mode, traffic_view())
	map_view.set_day_road_fraction(fposmod(calendar_clock.get_display_unix_seconds(), 86400.0) / 86400.0)
	if map_view.map_mode == "Trips":
		var trip_time_changed: bool = map_view.selected_hour != hour or not is_equal_approx(map_view.hour_fraction, fraction)
		map_view.set_time(hour, fraction, false)
		trip_redraw_pending = trip_redraw_pending or trip_time_changed
		var now_msec: int = Time.get_ticks_msec()
		if trip_redraw_pending and (not playing or inspected_hour >= 0 or now_msec - last_trip_redraw_msec >= ANIMATED_MAP_REDRAW_INTERVAL_MS):
			map_view.queue_redraw()
			last_trip_redraw_msec = now_msec
			trip_redraw_pending = false
	else:
		map_view.set_time(int(traffic_display_time.x), traffic_display_time.y)
	map_view.set_recorded_bin(traffic_state.next_bin, traffic_state.first_recorded_bin)
	_update_flow_detail()
	if selected_road_link_id >= 0 and map_mode_selector.selected == 0:
		_show_road_inspector(selected_road_link_id)


func _sync_week_timeline() -> void:
	if week_timeline_start_key < 0 or traffic_state.day_key >= week_timeline_start_key + 7:
		week_timeline_start_key = traffic_state.day_key
		week_timeline_history.clear()
	var totals: Dictionary = week_timeline_history.duplicate()
	totals[traffic_state.day_key] = flow_profile.get_daily_totals()
	if pending_day_result_key >= week_timeline_start_key and pending_day_result_key < week_timeline_start_key + 7:
		totals[pending_day_result_key] = pending_day_result["flow"].get_daily_totals()
	if week_buffer != null:
		var prepared_flows: Dictionary = week_buffer.snapshot_flows()
		for day_key in prepared_flows:
			if int(day_key) >= week_timeline_start_key and int(day_key) < week_timeline_start_key + 7:
				totals[day_key] = prepared_flows[day_key].get_daily_totals()
	flow_timeline.set_week_mode(true)
	flow_timeline.set_week_window(week_timeline_start_key, calendar_clock.get_display_unix_seconds(), totals)


func _display_traffic_time(hour: int, fraction: float) -> Vector2:
	var requested_bin: int = hour * 4 + floori(fraction * 4.0)
	if inspected_hour >= 0 or requested_bin < traffic_state.next_bin or traffic_state.next_bin <= traffic_state.first_recorded_bin:
		return Vector2(hour, fraction)
	var last_bin: int = traffic_state.next_bin - 1
	return Vector2(floori(float(last_bin) / 4.0), (float(last_bin % 4) + 0.999) / 4.0)


func _update_flow_detail() -> void:
	if flow_profile == null or calendar_clock == null:
		return
	var hour: int = inspected_hour if inspected_hour >= 0 else calendar_clock.get_hour()
	var minute: int = inspected_minute if inspected_hour >= 0 else calendar_clock.get_minute()
	var fraction: float = float(minute) / 60.0 if inspected_hour >= 0 else calendar_clock.get_hour_fraction()
	var neighborhood_id: int = map_view.selected_id
	if neighborhood_id < 0:
		flow_detail_label.text = "%02d:%02d  •  %s\nRegion: %s trips/h" % [hour, minute, flow_purpose, _format_count(roundi(flow_profile.get_interpolated_hourly_total(hour, fraction, flow_purpose, next_day_profile)))]
		return
	var totals: Vector3 = flow_profile.get_interpolated_neighborhood_totals(neighborhood_id, hour, fraction, flow_purpose, next_day_profile)
	flow_detail_label.text = "%02d:%02d  •  %s\nOut: %s/h     In: %s/h\nLocal: %s/h" % [
		hour, minute, flow_purpose, _format_count(roundi(totals.x)), _format_count(roundi(totals.y)), _format_count(roundi(totals.z))
	]


func _on_neighborhood_selected(neighborhood_id: int, reset_scroll: bool = true) -> void:
	if reset_scroll: hud.show_inspector()
	map_view.selected_local_street = Vector2i(-1, -1)
	selected_candidate_id = -1
	selected_candidate_key = ""
	zoning_controls.visible = false
	map_view.set_selected_candidate(-1)
	selected_road_link_id = -1
	_refresh_toll_controls()
	map_view.set_selected_road_link(-1)
	if neighborhood_id < 0:
		var current = region.jurisdictions[selected_jurisdiction_id]
		if current.kind == "Neighborhood":
			_on_jurisdiction_selected(current.parent_id)
		else:
			_show_jurisdiction_inspector(reset_scroll)
		return
	map_view.set_selected(neighborhood_id)
	selected_jurisdiction_id = region.neighborhoods[neighborhood_id].jurisdiction_id
	map_view.set_selected_jurisdiction(selected_jurisdiction_id)
	_refresh_scope_breadcrumb()
	state_tax_controls.visible = false
	jurisdiction_policy_controls.visible = true
	policy_options = [{"label": "Parking fee", "property": "parking_fee", "max": 50.0, "step": 0.25, "percent": false}]
	policy_selector.clear()
	policy_selector.add_item("Parking fee")
	_on_policy_selected(0)
	_refresh_fiscal_controls()
	_update_flow_detail()
	var neighborhood = region.neighborhoods[neighborhood_id]
	var city_totals: Dictionary = region.get_city_totals(neighborhood.city_id)
	var region_totals: Dictionary = region.get_region_totals()
	var access: float = region.accessibility[neighborhood_id]
	var share_of_jobs: float = 100.0 * access / maxf(1.0, float(region_totals["jobs"]))
	var text_lines := PackedStringArray()
	text_lines.append("[font_size=22][b]%s[/b][/font_size]" % neighborhood.name)
	text_lines.append("[color=#667d83]%s City  •  %.0f ha[/color]" % [region.get_city_name(neighborhood.city_id), neighborhood.land_area_ha])
	text_lines.append("[color=#667d83]Developable area: %.0f ha[/color]" % neighborhood.developable_area_ha)
	if neighborhood.development_plan != null:
		text_lines.append("[url=development:%d]Manage development budget and zoning[/url]" % neighborhood_id)
		text_lines.append("Plan: %s • Step %d/%d • Reserved $%d" % [neighborhood.development_plan.status, neighborhood.development_plan.completed_phase, neighborhood.street_layout.phase_count(), neighborhood.development_plan.reserved])
	text_lines.append("")
	text_lines.append("[color=#287b88][b]NEIGHBORHOOD[/b][/color]")
	text_lines.append("Development: %s" % neighborhood.development_state)
	if not neighborhood.character_profile.is_empty():
		text_lines.append("Character: %s" % neighborhood.character_profile)
	if neighborhood.development_state == "Dormant":
		text_lines.append("Connect this gateway to an established city to begin growth.")
	elif neighborhood.development_state == "Disconnected":
		text_lines.append("Road access lost. Residents and jobs are leaving gradually.")
	elif neighborhood.development_state == "Developing":
		text_lines.append("Connected land is attracting residents and jobs each day.")
	text_lines.append("Population: %s" % _format_count(neighborhood.population))
	text_lines.append("Households: %s / %s homes" % [_format_count(neighborhood.households), _format_count(neighborhood.housing_capacity)])
	if neighborhood.building_model_version>0:
		var constructing:=0
		var planned:=0
		var completed:=0
		for building in neighborhood.buildings:
			if building.state=="Constructing": constructing+=1
			elif building.state=="Complete": completed+=1
			else: planned+=1
		text_lines.append("Buildings: %s planned · %s constructing · %s complete" % [_format_count(planned),_format_count(constructing),_format_count(completed)])
		text_lines.append("Completed: %s homes · %s job spaces" % [_format_count(neighborhood.housing_capacity),_format_count(neighborhood.job_capacity)])
		text_lines.append("Full plan: %s homes · %s job spaces" % [_format_count(neighborhood.development_plan.target_housing),_format_count(neighborhood.development_plan.target_jobs)])
	text_lines.append("Today: %+d households" % neighborhood.last_household_change)
	text_lines.append("People: %+d today" % neighborhood.last_population_change)
	text_lines.append("Jobs: %s / %s capacity" % [_format_count(neighborhood.jobs), _format_count(neighborhood.job_capacity)])
	text_lines.append("Retail jobs: %s" % _format_count(roundi(neighborhood.shopping_attraction)))
	text_lines.append("")
	text_lines.append("[color=#287b88][b]HOUSING & WEALTH[/b][/color]")
	text_lines.append("Rent: $%s/mo" % _format_count(neighborhood.monthly_rent))
	text_lines.append("Income: $%s/mo" % _format_count(neighborhood.average_monthly_income))
	text_lines.append("After income tax: $%s/mo" % _format_count(roundi(FiscalCalculator.after_income_tax(region, neighborhood))))
	text_lines.append("Property tax in housing cost: $%s/mo" % _format_count(roundi(FiscalCalculator.property_cost_monthly(region, neighborhood))))
	text_lines.append("Wealth: $%s/household" % _format_count(roundi(neighborhood.average_household_wealth)))
	text_lines.append("")
	text_lines.append("[color=#287b88][b]DESIRABILITY[/b][/color]")
	text_lines.append("Desirability: %.1f / 100" % neighborhood.desirability)
	text_lines.append("Job access: [b]%s[/b]" % _format_count(roundi(access)))
	text_lines.append("Travel-weighted: %.1f%% of jobs" % share_of_jobs)
	text_lines.append("[color=#667d83]Rent • wealth • vacancy • tax[/color]")
	text_lines.append("[color=#667d83]Access • local amenities[/color]")
	text_lines.append("")
	text_lines.append("[color=#287b88][b]LAND USE · SHARE[/b][/color]")
	for zone in RegionData.ZONE_TYPES:
		text_lines.append("%s: %d%%" % [zone, neighborhood.zone_shares[zone]])
	var mix: String = _building_mix(neighborhood)
	if not mix.is_empty():
		text_lines.append("Buildings: %s" % mix)
	text_lines.append("")
	text_lines.append("[color=#287b88][b]JOBS BY SKILL[/b][/color]")
	for skill in ["Entry", "Skilled", "Professional"]:
		text_lines.append("%s: %s" % [skill, _format_count(neighborhood.jobs_by_skill[skill])])
	text_lines.append("")
	text_lines.append("[color=#287b88][b]TRAVEL TIMES[/b][/color]")
	var travel_order: Array[int] = []
	for id in range(region.neighborhoods.size()):
		if region.neighborhoods[id].street_layout != null:
			travel_order.append(id)
	travel_order.sort_custom(func(a: int, b: int) -> bool: return region.travel_time_between(neighborhood_id, a) < region.travel_time_between(neighborhood_id, b))
	for id in travel_order:
		var minutes: float = region.travel_time_between(neighborhood_id, id)
		if minutes >= 1000000.0:
			text_lines.append("%s: no road route" % region.neighborhoods[id].name)
		else:
			text_lines.append("%s: %.1f min" % [region.neighborhoods[id].name, minutes])
	text_lines.append("")
	text_lines.append("[color=#287b88][b]%s CITY TOTAL[/b][/color]" % region.get_city_name(neighborhood.city_id).to_upper())
	text_lines.append("Population: %s" % _format_count(city_totals["population"]))
	text_lines.append("Jobs: %s" % _format_count(city_totals["jobs"]))
	var previous_scroll: float = inspector.get_v_scroll_bar().value
	inspector.text = "\n".join(text_lines)
	if reset_scroll:
		inspector.scroll_to_line(0)
	else:
		inspector.get_v_scroll_bar().value = previous_scroll


func _current_day_key() -> int:
	return floori(float(calendar_clock.unix_seconds) / 86400.0)


func _on_local_street_selected(neighborhood_id: int, edge_id: int) -> void:
	_on_neighborhood_selected(neighborhood_id)
	map_view.selected_local_street = Vector2i(neighborhood_id, edge_id)
	_show_local_street_inspector()
	map_view.queue_redraw()


func _show_local_street_inspector(reset_scroll: bool = true) -> void:
	var neighborhood_id: int = map_view.selected_local_street.x
	var edge_id: int = map_view.selected_local_street.y
	if neighborhood_id < 0 or neighborhood_id >= region.neighborhoods.size():
		return
	var neighborhood = region.neighborhoods[neighborhood_id]
	var layout = neighborhood.street_layout
	var record: Dictionary = traffic_state.local_districts.get(neighborhood_id, {})
	var rate: Vector2 = preload("res://scripts/simulation/local_street_traffic.gd").edge_rate(record, edge_id) if not record.is_empty() else Vector2.ZERO
	var queues: Vector2 = record["queues"][edge_id] if not record.is_empty() else Vector2.ZERO
	var multiplier: float = neighborhood.development_plan.installed_multiplier
	var previous_scroll: float = inspector.get_v_scroll_bar().value
	inspector.text = "[font_size=22][b]Local street[/b][/font_size]\n%s • %.0f m\nCity-managed development infrastructure\n\nArrival demand: %.1f / %.1f vehicles/h\nQueued: %.1f / %.1f vehicles\nFree speed: 20 km/h\nCapacity: %.0f vehicles/h\nJunction-adjusted discharge: %.0f vehicles/h\n\n[url=development:%d]Manage neighborhood funding and zoning[/url]" % [neighborhood.name, layout.lengths[edge_id] * 1000.0, rate.x, rate.y, queues.x, queues.y, 300.0 * multiplier, 225.0 * multiplier, neighborhood_id]
	if reset_scroll:
		inspector.scroll_to_line(0)
	else:
		inspector.get_v_scroll_bar().value = previous_scroll


func _on_candidate_selected(candidate_id: int) -> void:
	if region == null or candidate_id < 0 or candidate_id >= region.development_candidates.size():
		return
	var candidate: Dictionary = region.development_candidates[candidate_id]
	_on_jurisdiction_selected(region.city_jurisdiction_ids[candidate["city_id"]])
	selected_candidate_id = candidate_id
	selected_candidate_key = candidate["key"]
	map_view.set_selected_candidate(candidate_id)
	map_view.set_selected(-1)
	growth_policy_controls.visible = false
	_show_candidate_inspector()


func _show_candidate_inspector(reset_scroll: bool = true) -> void:
	if region == null or selected_candidate_id < 0 or selected_candidate_id >= region.development_candidates.size():
		zoning_controls.visible = false
		return
	var candidate: Dictionary = region.development_candidates[selected_candidate_id]
	growth_policy_controls.visible = false
	var neighborhood_id: int = candidate["neighborhood_id"]
	var city_id: int = candidate["city_id"]
	var center: Vector2 = candidate["center_km"]
	var distance: float = center.distance_to(region.cities[city_id]["center_km"])
	var hectares: float = StateGeography.polygon_area(candidate["polygon"]) * 100.0
	zoning_controls.visible = true
	state_tax_controls.visible = false
	jurisdiction_policy_controls.visible = false
	zoning_status_label.text = GrowthDirector.describe(region, candidate)
	var lines := PackedStringArray()
	lines.append("[font_size=22][b]%s[/b][/font_size]" % ("Growing district" if neighborhood_id >= 0 else "Land the town will grow into"))
	lines.append("[color=#667d83]%s City  •  %.0f ha[/color]" % [region.get_city_name(city_id), hectares])
	lines.append("Distance to city center: %.1f km" % distance)
	lines.append("Land value for homes: %d / 100" % roundi(LandValue.polygon_value(region, city_id, candidate["polygon"])))
	lines.append("Streets: %d segments  •  Full cost: $%d" % [candidate["layout"].edges.size(), candidate["layout"].total_cost()])
	lines.append("Character: %s%s" % [candidate["character_profile"], " (Auto)" if neighborhood_id < 0 and candidate.get("character_override", "Auto") == "Auto" else ""])
	if neighborhood_id >= 0:
		var neighborhood = region.neighborhoods[neighborhood_id]
		lines.append("Development: %s" % neighborhood.development_state)
		lines.append("Population: %s  •  Jobs: %s" % [_format_count(neighborhood.population), _format_count(neighborhood.jobs)])
		lines.append("Desirability: %.1f / 100" % neighborhood.desirability)
		if neighborhood.development_plan != null:
			var plan = neighborhood.development_plan
			lines.append("Plan: %s • Step %d / %d" % [plan.status, plan.completed_phase, neighborhood.street_layout.phase_count() if neighborhood.street_layout != null else 3])
			lines.append("Reserved $%d • Spent $%d" % [plan.reserved, plan.spent])
			lines.append("Remaining construction $%d" % DevelopmentBudget.remaining_cost(neighborhood))
		lines.append("")
		lines.append("[color=#287b88][b]CURRENT LAND USE · SHARE[/b][/color]")
		for zone in RegionData.ZONE_TYPES:
			lines.append("%s: %d%%" % [zone, neighborhood.zone_shares[zone]])
		var mix: String = _building_mix(neighborhood)
		if not mix.is_empty():
			lines.append("Buildings: %s" % mix)
	else:
		var defaults: Dictionary = RegionGenerator.zone_defaults(region, city_id, candidate["grid"])
		lines.append("")
		lines.append("[color=#287b88][b]DEFAULT LAND USE · SHARE[/b][/color]")
		for zone in RegionData.ZONE_TYPES:
			lines.append("%s: %d%%" % [zone, defaults["shares"][zone]])
	lines.append("")
	lines.append("Place a district here to grow it. Streets open a few blocks at a time as the town has demand; buildings grow taller as land gains value.")
	var previous_scroll: float = inspector.get_v_scroll_bar().value
	inspector.text = "\n".join(lines)
	if reset_scroll:
		inspector.scroll_to_line(0)
	else:
		inspector.get_v_scroll_bar().value = previous_scroll


func _on_map_mode_selected(index: int) -> void:
	if index!=2 and map_view!=null and not map_view.district_placing.is_empty():
		_choose_district("")
	if index!=2 and map_view!=null and not map_view.park_mode.is_empty():
		park_tool_selector.select(0)
		_set_park_tool(0)
	map_mode_selector.select(index)
	if index==2: hud.select_section("Zoning",false)
	elif index==1: hud.select_section("Statistics",false)
	elif hud.section=="Zoning": hud.select_section("",false)
	hud.trips_toggle.set_pressed_no_signal(index==1)
	map_view.set_map_mode(["Roads", "Trips", "Zoning"][index])
	road_tool_selector.visible = false
	road_draw_selector.visible = index == 0 and road_tool_selector.get_item_text(road_tool_selector.selected) in DRAWN_ROADS
	road_snap_toggle.visible = road_draw_selector.visible
	road_build_button.visible = index == 0 and not road_draw_selector.visible
	road_cancel_button.visible = index == 0 and not road_draw_selector.visible
	flow_detail_label.visible = hud.section == "Statistics"
	flow_detail_separator.visible = hud.section == "Statistics"
	_cancel_road_preview()
	if index != 0:
		map_view.selected_local_street = Vector2i(-1, -1)
		selected_road_link_id = -1
		map_view.set_selected_road_link(-1)
		_refresh_toll_controls()
	if index != 2:
		selected_candidate_id = -1
		selected_candidate_key = ""
		zoning_controls.visible = false
		map_view.set_selected_candidate(-1)
	if index == 2:
		zoning_tool_message = "Place districts from the list above. They fill in by themselves, a few blocks at a time, as the town has demand."
	_refresh_inspector(false)
	_update_road_status()


func _scope_city_ids(area_id: int) -> Array[int]:
	var ids: Array[int] = []
	for city_id in range(region.cities.size()):
		var cursor: int = region.city_jurisdiction_ids[city_id]
		while cursor >= 0:
			if cursor == area_id:
				ids.append(city_id)
				break
			cursor = region.jurisdictions[cursor].parent_id
	return ids


func _refresh_growth_policy_controls() -> void:
	if growth_policy_controls == null or region == null:
		return
	var city_id: int = region.city_jurisdiction_ids.find(selected_jurisdiction_id)
	growth_policy_controls.visible = city_id >= 0 and selected_candidate_id < 0
	if not growth_policy_controls.visible:
		return
	var policy: Dictionary = region.cities[city_id].get("urban_policy", {})
	suppress_urban_policy_input = true
	for field in urban_policy_inputs:
		urban_policy_inputs[field].select(int(policy.get(field, 0)))
	suppress_urban_policy_input = false


func _on_urban_policy_selected(value: int, field: String) -> void:
	if suppress_urban_policy_input or region == null:
		return
	var city_id: int = region.city_jurisdiction_ids.find(selected_jurisdiction_id)
	if city_id < 0:
		return
	if _region_snapshot_busy():
		deferred_region_edits.append(Callable(self, "_on_urban_policy_selected").bind(value, field))
		return
	_discard_pending_day()
	var city: Dictionary = region.cities[city_id]
	var policy: Dictionary = city.get("urban_policy", {}).duplicate()
	policy[field] = value
	city["urban_policy"] = policy
	region.cities[city_id] = city
	DevelopmentPlanner.refresh_candidates(region, [city_id])
	_refresh_inspector(false)
	map_view.queue_redraw()



func _on_map_jurisdiction_selected(area_id: int) -> void:
	_on_jurisdiction_selected(area_id)


func _on_road_tool_selected(index: int) -> void:
	road_tool_selector.select(index)
	hud.mark_tool(index)
	var status_parent: Control = hud.slots.Roads
	if road_status_label.get_parent()!=status_parent: road_status_label.reparent(status_parent)
	map_view.set_road_tool(road_tool_selector.get_item_text(index))
	road_draw_selector.visible = road_tool_selector.get_item_text(index) in DRAWN_ROADS
	road_snap_toggle.visible = road_draw_selector.visible
	road_build_button.text = "Demolish" if road_tool_selector.get_item_text(index) == "Demolish" else "Build"
	junction_tool.set_active(road_tool_selector.get_item_text(index) == JunctionTool.TITLE)
	road_design.visible = road_tool_selector.get_item_text(index) == ROAD_TOOL
	road_build_button.visible = not road_draw_selector.visible and not junction_tool.visible
	road_cancel_button.visible = road_build_button.visible
	road_status_label.visible = not junction_tool.visible
	_cancel_road_preview()
	_update_road_snapping()
	_update_road_status()


func _on_road_draw_selected(_index: int) -> void:
	_cancel_road_preview()
	_update_road_snapping()


func _on_road_snap_toggled(_enabled: bool) -> void:
	_update_road_snapping()


func _update_road_snapping() -> void:
	road_draw.road_class = _road_class()
	road_draw.lanes = _road_lanes()
	road_draw.mode = _road_draw_mode()
	road_draw.snapping = road_snap_toggle.button_pressed
	map_view.set_road_input_mode(_road_draw_mode(), road_snap_toggle.button_pressed)


func _road_draw_mode() -> String:
	return road_draw_selector.get_item_text(road_draw_selector.selected)


func _road_class() -> String:
	match road_tool_selector.get_item_text(road_tool_selector.selected):
		"Highway":
			return RoadLinkData.HIGHWAY
		ROAD_TOOL:
			return ROAD_CLASSES[maxi(0, road_class_selector.selected)]
	return RoadLinkData.ARTERIAL


## Car lanes each way the Road tool draws (0: the class's usual).
func _road_lanes() -> int:
	if road_tool_selector.get_item_text(road_tool_selector.selected) == ROAD_TOOL:
		return int(road_lanes_spin.value)
	return 0


func _on_road_node_clicked(node_id: int) -> void:
	map_view.selected_local_street = Vector2i(-1, -1)
	var tool_name: String = road_tool_selector.get_item_text(road_tool_selector.selected)
	match tool_name:
		"Interchange":
			pending_road_preview = RoadPlanner.interchange_preview(region, node_id, -1, Vector2.ZERO, _current_day_key())
			map_view.set_road_preview(-1, PackedVector2Array(), pending_road_preview)
		_:
			var node = region.road_nodes[node_id]
			if node.neighborhood_id >= 0:
				_on_neighborhood_selected(node.neighborhood_id)
			else:
				selected_road_link_id = -1
				hud.show_inspector()
				var control: String = JunctionTypes.at(region, node_id)
				inspector.text = "[font_size=21][b]%s[/b][/font_size]\n\nNode %d  •  %.1f, %.1f km\nHighway access: %s" % [node.display_name(), node_id, node.position_km.x, node.position_km.y, "yes" if node.is_interchange else "no"]
				if control != "":
					inspector.text += "\n[b]%s[/b] (set by the roads that meet here)\n%s" % [control, JunctionTypes.DESCRIPTION[control]]
	_update_road_status()


func _on_road_link_clicked(link_id: int, world_position: Vector2) -> void:
	if _region_snapshot_busy():
		deferred_region_edits.append(Callable(self, "_on_road_link_clicked").bind(link_id, world_position))
		return
	var tool_name: String = road_tool_selector.get_item_text(road_tool_selector.selected)
	hud.show_inspector()
	map_view.selected_local_street = Vector2i(-1, -1)
	selected_road_link_id = link_id
	_refresh_toll_controls()
	map_view.set_selected_road_link(link_id)
	_show_road_inspector(link_id)
	_show_road_users(link_id)
	match tool_name:
		"Interchange":
			pending_road_preview = RoadPlanner.interchange_preview(region, -1, link_id, world_position, _current_day_key())
			map_view.set_road_preview(-1, PackedVector2Array(), pending_road_preview)
			_update_road_status()
		"Demolish":
			pending_road_preview = RoadPlanner.demolish_preview(region, link_id)
			map_view.set_road_preview(-1, PackedVector2Array(), pending_road_preview)
			_update_road_status()
		_:
			_update_road_status()


## Road drawing: every click starts the road, bends a curve or queues a
## segment, and the road carries on from there (see RoadDrawTool).
func _on_road_draw_clicked(world_position: Vector2, tolerance_km: float = -1.0) -> void:
	if region == null:
		return
	_update_road_snapping()
	var result: Dictionary = road_draw.click(region, world_position, tolerance_km if tolerance_km > 0.0 else map_view.road_snap_tolerance_km())
	match result.kind:
		"error":
			road_draw_notice = result.reason
		"segment":
			road_draw_notice = ""
			_pump_road_draws()
		_:
			road_draw_notice = ""
	map_view.refresh_dynamic()
	_update_road_status()


## Hand placed segments to the background builder, batching whatever was
## clicked while it was busy.
func _pump_road_draws() -> void:
	if road_draw.pending.is_empty() or road_rebuild_thread != null or region == null:
		return
	if _region_snapshot_busy():
		return
	_start_region_edit({"kind": "road_segments", "segments": road_draw.take_pending(), "day_key": _current_day_key()})





func _on_road_build_pressed() -> void:
	if _region_snapshot_busy():
		deferred_region_edits.append(Callable(self, "_on_road_build_pressed"))
		return
	_start_region_edit({"kind":"road","preview":pending_road_preview.duplicate(true),"day_key":_current_day_key()})


func _start_region_edit(request:Dictionary) -> void:
	var worker:=Thread.new()
	var task:=Callable(RoadRebuild,"edit").bind(region,traffic_state,calendar_clock.unix_seconds,flow_profile,request)
	if worker.start(task,Thread.PRIORITY_NORMAL)!=OK:
		road_status_label.text="Could not start construction planning. Please retry."
		return
	road_rebuild_thread=worker
	_pending_edit_kind=String(request.get("kind",""))
	road_build_button.disabled=true
	discard_road_rebuild=false
	_discard_pending_day()
	road_status_label.text="Preparing construction and road access…"


func _cancel_road_preview() -> void:
	road_draw.reset()
	road_draw_notice = ""
	pending_road_preview.clear()
	if map_view != null:
		map_view.set_road_preview(-1, PackedVector2Array(), {})
	_update_road_status()


func _update_road_status() -> void:
	if road_status_label == null or region == null:
		return
	if road_rebuild_thread!=null and not road_draw_selector.visible:
		road_build_button.disabled=true
		road_status_label.text="Preparing construction and road access…"
		return
	if map_view != null and map_view.map_mode == "Zoning":
		road_status_label.text = zoning_tool_message
		return
	var owner_id: int = int(pending_road_preview.get("owner_id", 0))
	road_build_button.disabled = pending_road_preview.is_empty() or not pending_road_preview.get("ok", false) or (not region.dev_mode and region.jurisdictions[owner_id].treasury < float(pending_road_preview.get("cost", 0)))
	if not pending_road_preview.is_empty():
		if not pending_road_preview.get("ok", false):
			road_status_label.text = pending_road_preview["reason"]
			return
		if pending_road_preview.get("kind", "") == RoadPlanner.DEMOLISH:
			road_status_label.text = "Remove %.1f km %s  •  No refund  •  Save $%s/day  •  %d road group%s after" % [
				pending_road_preview["length_km"], pending_road_preview["road_class"], _format_count(roundi(pending_road_preview["upkeep_saved"])), pending_road_preview["components_after"], "s" if pending_road_preview["components_after"] != 1 else ""]
			return
		pending_road_preview["open_day_key"] = _current_day_key() + int(pending_road_preview["days"])
		var opening: Dictionary = Time.get_datetime_dict_from_unix_time(int(pending_road_preview["open_day_key"]) * 86400)
		var funding_text: String = "Dev Mode funds" if region.dev_mode else "%s pays" % region.jurisdictions[owner_id].name
		road_status_label.text = "$%s  •  %s  •  Opens %d/%d/%d  •  %d days%s" % [
			_format_count(pending_road_preview["cost"]), funding_text, opening["year"], opening["month"], opening["day"], pending_road_preview["days"], "  •  Insufficient funds" if road_build_button.disabled else ""]
		var terrain_impact: Dictionary = pending_road_preview.get("terrain_impact", {})
		if float(terrain_impact.get("bridge_km", 0.0)) > 0.0:
			road_status_label.text += "  •  %.1f km bridge" % float(terrain_impact["bridge_km"])
		if float(terrain_impact.get("tunnel_km", 0.0)) > 0.0:
			road_status_label.text += "  •  %.1f km tunnel" % float(terrain_impact["tunnel_km"])
		if float(terrain_impact.get("earthwork_km", 0.0)) > 0.0:
			road_status_label.text += "  •  %.1f km grading" % float(terrain_impact["earthwork_km"])
	elif road_draw_selector.visible:
		var queued: int = road_draw.pending.size() + road_draw.sent.size()
		var queued_text: String = "  •  Preparing %d segment%s" % [queued, "s" if queued != 1 else ""] if queued > 0 else ""
		if not road_draw_notice.is_empty():
			road_status_label.text = road_draw_notice + queued_text
		elif not road_draw.active:
			road_status_label.text = ("Click an interchange or road to start the highway" if _road_class() == RoadLinkData.HIGHWAY else "Click a road or junction to start") + queued_text
		elif road_draw.mode == RoadRouteBuilder.CURVED and road_draw.guide == Vector2.INF:
			road_status_label.text = "Click where the curve should bend  •  Esc stops" + queued_text
		else:
			road_status_label.text = "Click to place the next point  •  Esc or right click stops" + queued_text
	elif road_tool_selector.get_item_text(road_tool_selector.selected) == "Demolish":
		road_status_label.text = "Click an open road to preview demolition."
	else:
		road_status_label.text = region.road_project_notice if not region.road_project_notice.is_empty() else "Draw between roads or nodes  •  Connections are included in the preview"






func _rebuild_after_road_change(changed_city_ids: Array[int] = [], new_district_only: bool = false) -> void:
	_discard_pending_day()
	map_view.set_hour_carry_summary({})
	var worker := Thread.new()
	var task := Callable(RoadRebuild, "build").bind(region, traffic_state, calendar_clock.unix_seconds, changed_city_ids, flow_profile, new_district_only)
	if worker.start(task, Thread.PRIORITY_NORMAL) == OK:
		road_rebuild_thread = worker
		_pending_edit_kind = ""
		discard_road_rebuild = false
		map_view.set_traffic_profile(null)
		map_view.set_recorded_bin(0, 0)
		road_status_label.text = "Recalculating road access and trips…"
		return
	push_warning("Could not start road rebuild worker; calculating on the main thread.")
	var previous_state = traffic_state
	DevelopmentPlanner.refresh_candidates(region, changed_city_ids)
	AccessibilityCalculator.recalculate(region)
	flow_profile = TripFlowCalculator.build(region)
	TripFlowCalculator.populate_day(flow_profile, region.generation_seed, calendar_clock.unix_seconds, CalendarClock.is_weekend_unix(calendar_clock.unix_seconds))
	traffic_state = MultiScaleTraffic.new_day(region, flow_profile, calendar_clock.unix_seconds, previous_state)
	traffic_profile = traffic_state.profile
	map_view.set_flow_profile(flow_profile)
	map_view.set_traffic_profile(traffic_profile)
	flow_timeline.set_profile(flow_profile)
	next_day_profile = null
	map_view.set_next_day_profile(null)
	flow_timeline.set_next_day_profile(null)
	_refresh_region_summary()
	_refresh_inspector(false)
	map_view.queue_redraw()


func _poll_road_rebuild() -> void:
	if road_rebuild_thread == null or road_rebuild_thread.is_alive():
		return
	var finished: Variant = road_rebuild_thread.wait_to_finish()
	road_rebuild_thread = null
	# A worker that hit a script error returns nothing: say so and carry on
	# rather than wait for it forever.
	var result: Dictionary = finished if finished is Dictionary else {"edit_failed": true, "reason": "That change failed (an error in the game; see the Output panel).", "edit_kind": _pending_edit_kind}
	if not finished is Dictionary:
		push_error("The road and district worker returned nothing for a %s edit." % _pending_edit_kind)
	if discard_road_rebuild:
		discard_road_rebuild = false
		road_draw.finish_sent()
		return
	if result.get("edit_kind","")=="road_segments":
		road_draw.finish_sent()
		var failures: Array = result.get("edit_outcome",{}).get("failures",[])
		road_draw_notice = "" if failures.is_empty() else "%d segment%s not built: %s" % [failures.size(), "s" if failures.size() != 1 else "", failures[0].reason]
	if result.get("edit_failed",false):
		_update_road_status()
		road_status_label.text=result.reason
		if result.edit_kind=="join_city" and selected_jurisdiction_id >= 0:
			_refresh_join_button(region.jurisdictions[selected_jurisdiction_id])
			join_city_button.text = result.reason
		if result.edit_kind in ["place_district", "fill_gap", "redesign_streets"]:
			district_status.text=result.reason
		if result.edit_kind=="parks":
			_request_park_preview()
			park_status.text=result.reason+"\nRefreshing park preview…"
		return
	if result.is_empty() or not result["errors"].is_empty():
		var errors: PackedStringArray = result.get("errors", PackedStringArray(["no result"]))
		push_error("Road recalculation failed: %s" % "; ".join(errors))
		# The change is not kept: say why where it was asked for.
		var reason: String = "That change was not kept: %s" % (errors[0] if not errors.is_empty() else "the region did not check out")
		road_status_label.text = reason
		if result.get("edit_kind", "") in ["place_district", "fill_gap"]:
			district_status.text = reason
		return
	var publish_started:=Time.get_ticks_usec()
	last_road_rebuild_stages_us=result.get("stages_us",{})
	var old_data: Dictionary = {"region": region, "flow": flow_profile, "traffic_state": traffic_state, "traffic_profile": traffic_profile}
	region = result["region"]
	region.dev_mode = dev_mode_enabled
	for city_id in result.get("refresh_cities", []):
		if not development_dirty_cities.has(int(city_id)): development_dirty_cities.append(int(city_id))
	flow_profile = result["flow"]
	traffic_state = result["traffic_state"]
	traffic_profile = traffic_state.profile
	map_view.region = region
	map_view.refresh_terrain()
	if result.get("edit_kind","")=="parks":
		map_view.park_blocks.clear()
		park_preview.clear()
		park_status.text=result.edit_outcome.reason
		park_apply.disabled=true
	if result.get("edit_kind","")=="road":
		_cancel_road_preview()
		if result.edit_outcome.has("components_after"):
			selected_road_link_id=-1
			map_view.set_selected_road_link(-1)
	var edit_kind: String = result.get("edit_kind","")
	if edit_kind == "fill_gap":
		_update_district_ghost()
		district_status.text = "Built %s for $%s." % [region.neighborhoods[int(result.edit_outcome.neighborhood_id)].name, _format_count(result.edit_outcome.cost)]
	if edit_kind == "place_district":
		_update_district_ghost()
		district_status.text = "District placed. Its streets open as the town grows."
	if edit_kind == "redesign_streets":
		var done: Dictionary = result.edit_outcome
		district_status.text = "Streets redesigned for $%s: %d block%s rebuilt." % [_format_count(done.cost), done.blocks, "s" if done.blocks != 1 else ""]
	if edit_kind in ["road", "road_segments", "parks", "join_city", "place_district", "fill_gap", "redesign_streets"]:
		undo_stack.push_region(_edit_label(result), old_data["region"], traffic_state.day_key)
	if levels.area_id >= region.jurisdictions.size() or not levels.can_enter(levels.area_id) and levels.area_id != levels.home_area():
		levels.reset()
	_refresh_navigation()
	if result.get("edit_kind","")=="join_city":
		inspector_notice = "%s joined. Exploring around it…" % region.cities[result.edit_outcome.joined].name
		_on_jurisdiction_selected(region.city_jurisdiction_ids[result.edit_outcome.joined])
	if result.get("edit_kind","")=="explore":
		var found: Array = result.edit_outcome.get("discovered", [])
		var names: Array = found.map(func(id): return region.cities[id].name)
		inspector_notice = "Explored around %s. Discovered: %s." % [region.cities[result.edit_outcome.explored].name, ", ".join(names) if not names.is_empty() else "no new towns"]
	map_view.set_hour_carry_summary({})
	map_view.set_flow_profile(flow_profile)
	map_view.set_traffic_profile(traffic_profile)
	flow_timeline.set_profile(flow_profile)
	next_day_profile = null
	map_view.set_next_day_profile(null)
	flow_timeline.set_next_day_profile(null)
	_retire_simulation_data(old_data)
	_refresh_region_summary()
	_refresh_inspector(false)
	_update_road_status()
	_refresh_toll_controls()
	if result.get("edit_kind","")=="road":
		if result.edit_outcome.has("components_after"):
			road_status_label.text="Road demolished. %d neighborhood road groups remain."%result.edit_outcome.components_after
		elif result.edit_outcome.has("project"):
			var project=result.edit_outcome.project
			road_status_label.text="%s funded. Opens in %d days."%[project.kind,project.days_remaining(_current_day_key())]
	if edit_kind == "undo":
		road_status_label.text = "Undid: %s" % pending_undo_label
		zoning_status_label.text = road_status_label.text
		pending_undo_label = ""
	map_view.queue_redraw()
	last_road_rebuild_publish_us=Time.get_ticks_usec()-publish_started


func _refresh_inspector(reset_scroll: bool = true) -> void:
	_refresh_review_queue()
	if not selected_candidate_key.is_empty():
		if selected_candidate_id < 0 or selected_candidate_id >= region.development_candidates.size() or region.development_candidates[selected_candidate_id]["key"] != selected_candidate_key:
			selected_candidate_id = int(region.development_candidate_keys.get(selected_candidate_key, -1))
			map_view.set_selected_candidate(selected_candidate_id)
			if selected_candidate_id < 0:
				selected_candidate_key = ""
	if selected_candidate_id >= 0 and map_view.map_mode == "Zoning":
		_show_candidate_inspector(reset_scroll)
	elif map_view.selected_local_street.x >= 0 and map_view.map_mode == "Roads":
		growth_policy_controls.visible = false
		_show_local_street_inspector(reset_scroll)
	elif selected_road_link_id >= 0 and map_mode_selector.selected == 0:
		growth_policy_controls.visible = false
		_show_road_inspector(selected_road_link_id)
	else:
		_show_jurisdiction_inspector(reset_scroll)


func _refresh_review_queue() -> void:
	if review_queue == null:
		return
	var showing: bool = region != null and map_view.map_mode == "Zoning" and map_view.park_mode.is_empty()
	# Growth sites exist only while towns start districts by themselves.
	review_queue_label.visible = showing and GrowthDirector.AUTO_DISTRICTS
	review_queue.visible = review_queue_label.visible
	if policy_controls != null:
		policy_controls.visible = showing
		if not showing and policy_place_button.button_pressed:
			policy_place_button.button_pressed = false
		elif showing and policy_list.item_count != region.growth_policies.size():
			_refresh_policy_list()
	if not showing:
		return
	var selected_keys: Dictionary = {}
	for index in review_queue.get_selected_items():
		if index < review_queue_keys.size():
			selected_keys[review_queue_keys[index]] = true
	review_queue.clear()
	review_queue_keys.clear()
	var city_filter: int = region.city_jurisdiction_ids.find(selected_jurisdiction_id)
	review_queue_label.text = "GROWTH · districts filling in (%s)" % ("this city" if city_filter >= 0 else "top 80; select a city for more")
	for candidate in region.development_candidates:
		if int(candidate["neighborhood_id"]) >= 0 or not candidate.has("area_piece"):
			continue
		if city_filter >= 0 and int(candidate["city_id"]) != city_filter:
			continue
		if city_filter < 0 and review_queue_keys.size() >= 80:
			break
		var key: String = candidate["key"]
		var city_name: String = region.cities[int(candidate["city_id"])]["name"]
		review_queue.add_item("%s · %.0f ha · $%s · %s" % [city_name, StateGeography.polygon_area(candidate["polygon"]) * 100.0, _format_count(candidate["layout"].total_cost()), GrowthDirector.describe(region, candidate)])
		review_queue_keys.append(key)
		if selected_keys.has(key):
			review_queue.select(review_queue_keys.size() - 1, false)


func _refresh_toll_controls() -> void:
	if toll_label == null:
		return
	var selected_link = null
	if region != null:
		for link in region.road_links:
			if link.id == selected_road_link_id:
				selected_link = link
				break
	toll_controls.visible = selected_link != null
	if region != null and state_tax_controls != null:
		scope_breadcrumb.visible = selected_link == null
		fiscal_label.visible = selected_link == null
		state_tax_controls.visible = selected_link == null and region.jurisdictions[selected_jurisdiction_id].kind == "State"
		jurisdiction_policy_controls.visible = selected_link == null and not policy_options.is_empty()
	suppress_toll_input = true
	toll_forward_input.editable = selected_link != null
	toll_reverse_input.editable = selected_link != null
	if selected_link == null:
		toll_label.text = "Select a road to set directional tolls"
		toll_forward_input.value = 0
		toll_reverse_input.value = 0
	else:
		toll_label.text = "Road %d  •  %s" % [selected_link.id, region.jurisdictions[selected_link.owner_jurisdiction_id].name]
		toll_forward_input.value = selected_link.toll_forward
		toll_reverse_input.value = selected_link.toll_reverse
	suppress_toll_input = false


func _on_toll_changed(property_name: String, value: float) -> void:
	if suppress_toll_input or selected_road_link_id < 0 or region == null:
		return
	if _region_snapshot_busy():
		deferred_region_edits.append(Callable(self, "_apply_specific_toll").bind(selected_road_link_id, property_name, value))
		return
	_apply_specific_toll(selected_road_link_id, property_name, value)


func _apply_specific_toll(link_id: int, property_name: String, value: float) -> void:
	_record_setting_undo("Road toll", "toll:%d:%s" % [link_id, property_name], _pending_value(-1, link_id, property_name), func(old: float):
		_apply_specific_toll(link_id, property_name, old)
		_refresh_toll_controls())
	_discard_pending_day()
	FiscalCalculator.queue_toll(region, link_id, property_name, value, calendar_clock.unix_seconds)
	_invalidate_traffic_forecast()
	road_status_label.text = "Toll change begins at the next 15-minute checkpoint."
	_show_road_inspector(link_id)


func _show_road_inspector(link_id: int) -> void:
	var index: int = -1
	for link_index in range(region.road_links.size()):
		if region.road_links[link_index].id == link_id:
			index = link_index
			break
	if index < 0:
		return
	var link = region.road_links[index]
	var road_metrics: Dictionary = map_view.get_road_traffic_metrics(index, link)
	if road_metrics.is_empty():
		inspector.text = "[font_size=22][b]%s %d[/b][/font_size]\n\nLength: %.1f km\nLanes: %d each direction\nOwner: %s\nToll: $%.2f forward / $%.2f reverse\n\n[color=#287b88]Directional road traffic for this time is still uncalculated.[/color]\nThe chart shows scheduled trip demand." % [
			link.road_class, link.id, link.length_km, link.lanes_per_direction,
			region.jurisdictions[link.owner_jurisdiction_id].name, link.toll_forward, link.toll_reverse]
		return
	var volume: Vector2 = road_metrics["demand"]
	var served: Vector2 = road_metrics["served"]
	var queue: Vector2 = road_metrics["queue"]
	var time: Vector2 = road_metrics["time"]
	var sample_label: String = road_metrics["label"]
	var capacity: float = RoadGraph.link_capacity(link)
	var project_text := ""
	for project in region.road_projects:
		if project.target_link_id == link_id:
			project_text += "\n%s: %d days left" % [project.kind, project.days_remaining(_current_day_key())]
	inspector.text = "[font_size=22][b]%s %d[/b][/font_size]\n\nLength: %.1f km\nLanes: %d each direction\nCapacity: %s vehicles/h each way\nOwner: %s\nToll: $%.2f forward / $%.2f reverse\n\n[color=#287b88][b]%s[/b][/color]\nForward demand: %s vehicles/h (%.0f%%)\nReverse demand: %s vehicles/h (%.0f%%)\nForward flow: %s vehicles/h\nReverse flow: %s vehicles/h\nForward queue: %s vehicles\nReverse queue: %s vehicles\nTime: %.1f / %.1f min\nFree flow: %.1f min\n\nUpkeep: $%s/day%s" % [
		link.road_class, link.id, link.length_km, link.lanes_per_direction, _format_count(roundi(capacity)),
		region.jurisdictions[link.owner_jurisdiction_id].name, link.toll_forward, link.toll_reverse,
		sample_label,
		_format_count(roundi(volume.x)), 100.0 * volume.x / capacity, _format_count(roundi(volume.y)), 100.0 * volume.y / capacity,
		_format_count(roundi(served.x)), _format_count(roundi(served.y)),
		_format_count(roundi(queue.x)), _format_count(roundi(queue.y)),
		time.x, time.y, link.length_km * 60.0 / RoadGraph.link_speed_kmh(region, link),
		_format_count(roundi(link.length_km * link.lanes_per_direction * RoadLinkData.upkeep(link.road_class))), project_text]


func _format_count(value: int) -> String:
	if value < 0:
		return "−" + _format_count(-value)
	var digits := str(value)
	var formatted := ""
	while digits.length() > 3:
		formatted = "," + digits.substr(digits.length() - 3, 3) + formatted
		digits = digits.substr(0, digits.length() - 3)
	return digits + formatted


func _start_development_job() -> void:
	if region == null or development_thread != null or road_rebuild_thread != null or _region_snapshot_busy(): return
	if generation_start_pending or generation_thread != null or generation_render_pending: return
	if not deferred_region_edits.is_empty(): return
	var request: Dictionary
	if not park_preparation_request.is_empty():
		request=park_preparation_request
		park_preparation_request={}
	elif not development_dirty_cities.is_empty():
		request = {"kind":"suggestions", "cities":development_dirty_cities.duplicate()}
	else: return
	development_job = preload("res://scripts/simulation/development_job.gd").new()
	development_job.source = region
	development_job.request = request
	var worker := Thread.new()
	if worker.start(Callable(development_job, "run"), Thread.PRIORITY_LOW) != OK:
		development_job = null
		return
	development_thread = worker
	active_snapshot_buffers.append(development_job)


func _poll_development_job() -> void:
	if development_thread == null or development_thread.is_alive(): return
	if _region_snapshot_busy(): return
	var cancelled: bool = development_job.status().cancelled
	var result: Dictionary = development_thread.wait_to_finish()
	development_thread = null
	development_job = null
	if generation_start_pending or generation_thread != null: return
	if cancelled: result = {}
	if result.get("kind", "") == "parks_preview":
		if result.serial==park_preview_serial:
			park_preview=result.packet
			_show_park_preview()
	elif region != null and preload("res://scripts/simulation/development_job.gd").publish_suggestions(region, result):
		development_dirty_cities.clear()
		_refresh_inspector(false)
		map_view.queue_redraw()


# --- Placed districts ------------------------------------------------------------

func _build_district_controls() -> void:
	district_status = hud.shape_status
	district_status.text = "Pick a district shape, then click the map to place it."
	for shape in DistrictTemplates.SHAPES:
		var shape_id: String = shape.id
		var button: Button = hud.add_shape_button(shape.name, "", PackedVector2Array(), [])
		button.pressed.connect(func() -> void: _choose_district("" if _placing_shape() == shape_id else _district_id(shape_id)))
		district_buttons[shape_id] = button
	var labels: Array = []
	for block in DistrictTemplates.BLOCK_SIZES:
		labels.append("%d×%d m" % [block[0] * 40, block[1] * 40])
	district_settings = hud.add_shape_settings(labels, DistrictTemplates.MAX_BLOCKS)
	district_settings.block.select(DistrictTemplates.BLOCK_SIZES.find(district_block))
	district_settings.width.value = district_size[0]
	district_settings.depth.value = district_size[1]
	district_settings.arm.value = district_size[2]
	district_settings.block.item_selected.connect(func(index: int) -> void:
		district_block = DistrictTemplates.BLOCK_SIZES[index]
		_district_settings_changed())
	district_settings.width.value_changed.connect(func(value: float) -> void:
		district_size[0] = int(value)
		_district_settings_changed())
	district_settings.depth.value_changed.connect(func(value: float) -> void:
		district_size[1] = int(value)
		_district_settings_changed())
	district_settings.arm.value_changed.connect(func(value: float) -> void:
		district_size[2] = int(value)
		_district_settings_changed())
	_refresh_shape_glyphs()
	hud.shape_row.add_child(VSeparator.new())
	# Gap fills: an irregular gap between districts.
	var gap := PackedVector2Array([Vector2(0, 0), Vector2(0.6, 0.05), Vector2(1.0, 0), Vector2(0.95, 0.5), Vector2(1.0, 0.8), Vector2(0.45, 0.75), Vector2(0.05, 0.8), Vector2(0.1, 0.4)])
	for kind in GapFill.ORDER:
		var spec: Dictionary = GapFill.KINDS[kind]
		var button: Button = hud.add_shape_button(spec.name, "%s\n%s\nClick a gap between districts. $%s a hectare." % [spec.name, spec.about, _format_count(spec.cost_per_ha)], gap, [], FILL_TINTS[kind])
		var fill_id: String = "fill:" + kind
		button.pressed.connect(func() -> void: _choose_district("" if map_view.district_placing == fill_id else fill_id))
		district_buttons[fill_id] = button
	map_view.district_hovered.connect(func(point: Vector2) -> void:
		district_cursor = point
		_update_district_ghost())
	map_view.district_turned.connect(_turn_district)
	map_view.district_clicked.connect(_place_district)
	map_view.district_block_clicked.connect(_click_staged_block)
	_build_fabric_controls()


## The template id for `shape` at the current block and district size.
func _district_id(shape: String) -> String:
	return DistrictTemplates.make_id(shape, district_block, district_size)


## The shape being placed, or "" (also for a gap fill).
func _placing_shape() -> String:
	if map_view == null or map_view.district_placing.is_empty() or map_view.district_placing.begins_with("fill:"):
		return ""
	return map_view.district_placing.get_slice(":", 0)


## Shape glyphs and tooltips for the current settings.
func _refresh_shape_glyphs() -> void:
	for shape in DistrictTemplates.SHAPES:
		var template: Dictionary = DistrictTemplates.by_id(_district_id(shape.id))
		var at_origin := {"template": template.id, "origin": Vector2.ZERO, "axis": Vector2.RIGHT}
		var size: Vector2 = DistrictTemplates.size_km(template) * 1000.0
		var button: Button = district_buttons[shape.id]
		hud.set_shape_glyph(button, DistrictTemplates.outline(at_origin), DistrictTemplates.preview_streets(at_origin))
		button.tooltip_text = "%s\n%d × %d m" % [template.name, roundi(size.x), roundi(size.y)]


func _district_settings_changed() -> void:
	_refresh_shape_glyphs()
	var shape: String = _placing_shape()
	district_settings.arm.editable = _shape_has_arm(shape)
	if not shape.is_empty():
		map_view.set_district_placing(_district_id(shape))
		_update_district_ghost()


func _shape_has_arm(shape_id: String) -> bool:
	for shape in DistrictTemplates.SHAPES:
		if shape.id == shape_id:
			return shape.arm
	return true


## Starts placing a district shape, or stops with "".
func _choose_district(template_id: String) -> void:
	if not district_staged.is_empty():
		_unstage_district(false)
	# Another shape while adding to a district is the next shape to add.
	if template_id.is_empty() or template_id.begins_with("fill:"):
		district_fusing = {}
	var pressed: String = template_id if template_id.begins_with("fill:") else template_id.get_slice(":", 0)
	if not district_settings.is_empty():
		# Only L- and T-shapes have an arm.
		district_settings.arm.editable = _shape_has_arm(pressed)
	for id in district_buttons:
		district_buttons[id].set_pressed_no_signal(id == pressed and not template_id.is_empty())
	if not template_id.is_empty() and park_tool_selector != null and park_tool_selector.selected != 0:
		park_tool_selector.select(0)
		_set_park_tool(0)
	map_view.set_district_placing(template_id)
	# While placing, the map shows where land is worth most (where the town
	# wants to grow); the previous view returns afterwards.
	if not template_id.is_empty() and view_before_placing == "-":
		view_before_placing = info_view
		set_info_view(InfoViews.GROWTH)
	elif template_id.is_empty() and view_before_placing != "-":
		set_info_view(view_before_placing)
		view_before_placing = "-"
	_refresh_demand()
	district_status.text = _district_hint() if not template_id.is_empty() else "Pick a district shape, then click the map to place it."
	if not template_id.is_empty():
		_update_district_ghost()


func _refresh_demand() -> void:
	if region == null or hud == null:
		return
	var city_id: int = region.city_jurisdiction_ids.find(selected_jurisdiction_id)
	if city_id < 0:
		city_id = region.start_city_id
	if city_id >= 0:
		hud.set_demand(GrowthDirector.demand(region, city_id))


func _district_hint() -> String:
	if map_view != null and map_view.district_placing.begins_with("fill:"):
		return "Click a gap between districts to fill it · Esc stops."
	if not district_fusing.is_empty():
		return "Click against the district to add this shape · R turns · Esc goes back."
	return "Click to place · R or right-click turns · Esc stops. Snaps to districts and main roads."


func _turn_district() -> void:
	district_quarter = (district_quarter + 1) % DistrictTemplates.turns(map_view.district_placing)
	_update_district_ghost()


func _district_city(point: Vector2) -> int:
	var city_id: int = region.city_id_at_point(point)
	return city_id if city_id >= 0 else region.start_city_id


func _update_district_ghost() -> void:
	if region == null or map_view.district_placing.is_empty() or district_cursor == Vector2.INF or not district_staged.is_empty():
		return
	var city_id: int = _district_city(district_cursor)
	if map_view.district_placing.begins_with("fill:"):
		_update_fill_ghost(city_id, map_view.district_placing.substr(5))
		return
	var others: Array = []
	if not district_fusing.is_empty():
		city_id = district_fusing.city_id
		others = district_fusing.parts.map(func(part: Dictionary) -> Dictionary: return DistrictTemplates.part_district(part))
	var placement: Dictionary = DistrictTemplates.snap(region, city_id, map_view.district_placing, district_cursor, district_quarter, others)
	if placement.is_empty():
		return
	var detached := false
	if not others.is_empty():
		var polygons: Array = others.map(func(other: Dictionary) -> PackedVector2Array: return other.polygon)
		if not DistrictTemplates.touches(DistrictTemplates.outline(placement), polygons):
			# Further off, it is pulled against the district: towards the
			# nearest point of its outline, the first spot where it touches.
			var pulled: Dictionary = _pull_to_district(city_id, others, polygons)
			if pulled.is_empty():
				detached = true
			else:
				placement = pulled
	var reason: String = DistrictTemplates.check(region, city_id, placement, others)
	if reason.is_empty() and detached:
		reason = "Place it against the district to add it."
	var shape_outline: PackedVector2Array = DistrictTemplates.outline(placement)
	var shape_streets: Array = DistrictTemplates.preview_streets(placement)
	# Added to a district being drawn: the ghost is the whole district.
	if not district_fusing.is_empty():
		var parts: Array = district_fusing.parts.duplicate()
		if not detached:
			parts.append(placement)
		var snapped: Array = placement.get("snapped", [])
		placement = DistrictTemplates.fuse(parts)
		placement["snapped"] = snapped
	if reason.is_empty():
		reason = String(_district_plan(city_id, placement).get("reason", ""))
	map_view.district_ghost = {"placement": placement, "city_id": city_id, "polygon": DistrictTemplates.outline(placement), "streets": DistrictTemplates.preview_streets(placement), "ok": reason.is_empty(), "reason": reason}
	# Not touching yet: the district as it is, and the shape on its own.
	if detached:
		map_view.district_ghost["detached"] = {"polygon": shape_outline, "streets": shape_streets}
	var worth: Array = InfoViews.why_here(region, city_id, StateGeography._bounds(map_view.district_ghost.polygon).get_center())
	var snapped: Array = placement.get("snapped", [])
	var to: String = "" if snapped.is_empty() else "  •  Snapped to " + " and ".join(snapped.map(func(kind): return "a district" if kind == "district" else "a main road"))
	var turned: String = DistrictTemplates.turn_name(map_view.district_placing, district_quarter)
	if not turned.is_empty():
		to += "  •  R: " + turned
	if road_rebuild_thread == null:
		district_status.text = (reason if not reason.is_empty() else "Click to place") + to + ("\n%s · %s" % [worth[0], String(worth[1]).to_lower()] if worth.size() >= 2 else "")
	map_view.refresh_dynamic()


## The shape being added, snapped where the cursor pulled towards the
## district (`others`) first leaves it touching, within PULL_KM; or {}.
func _pull_to_district(city_id: int, others: Array, polygons: Array) -> Dictionary:
	const PULL_KM := 0.6
	var nearest := Vector2.INF
	for polygon in polygons:
		for index in range(polygon.size()):
			var point: Vector2 = Geometry2D.get_closest_point_to_segment(district_cursor, polygon[index], polygon[(index + 1) % polygon.size()])
			if nearest == Vector2.INF or point.distance_to(district_cursor) < nearest.distance_to(district_cursor):
				nearest = point
	var distance: float = nearest.distance_to(district_cursor)
	if distance > PULL_KM:
		return {}
	var steps: int = maxi(1, ceili(distance / 0.06))
	for step in range(1, steps + 1):
		var cursor: Vector2 = district_cursor.lerp(nearest, float(step) / float(steps))
		var placement: Dictionary = DistrictTemplates.snap(region, city_id, map_view.district_placing, cursor, district_quarter, others)
		if not placement.is_empty() and DistrictTemplates.touches(DistrictTemplates.outline(placement), polygons) and DistrictTemplates.check(region, city_id, placement, others).is_empty():
			return placement
	return {}


## The placement's buildability (DistrictTemplates.plan_for), cached while
## the placement and the town's roads and districts stay the same.
func _district_plan(city_id: int, placement: Dictionary) -> Dictionary:
	var key: String = "%d|%d|%s|%d|%d" % [region.get_instance_id(), city_id, DistrictTemplates.placement_key(city_id, placement), region.road_geometry_revision, region.neighborhoods.size()]
	if district_plan_cache[0] != key:
		district_plan_cache = [key, DistrictTemplates.plan_for(region, city_id, placement)]
	return district_plan_cache[1]


func _update_fill_ghost(city_id: int, kind: String) -> void:
	var gap: Dictionary = GapFill.find(region, city_id, district_cursor)
	if not gap.has("polygon"):
		map_view.district_ghost = {}
		if road_rebuild_thread == null:
			district_status.text = gap.reason
		map_view.refresh_dynamic()
		return
	var price: int = GapFill.cost(kind, gap.area_km2)
	var affordable: bool = region.dev_mode or region.jurisdictions[region.city_jurisdiction_ids[city_id]].treasury >= price
	map_view.district_ghost = {"fill": kind, "point": district_cursor, "city_id": city_id, "polygon": gap.polygon, "streets": [], "ok": affordable, "reason": "" if affordable else "Not enough money."}
	if road_rebuild_thread == null:
		district_status.text = "%s · %.1f ha · $%s%s" % [GapFill.KINDS[kind].name, gap.area_km2 * 100.0, _format_count(price), "" if affordable else " · not enough money"]
	map_view.refresh_dynamic()


func _place_district(point: Vector2) -> void:
	district_cursor = point
	_update_district_ghost()
	var ghost: Dictionary = map_view.district_ghost
	if ghost.is_empty() or not ghost.ok:
		return
	if _region_snapshot_busy():
		district_status.text = "Still building the last change…"
		return
	if ghost.has("fill"):
		district_status.text = "Building the %s…" % String(GapFill.KINDS[ghost.fill].name).to_lower()
		_start_region_edit({"kind": "fill_gap", "city_id": ghost.city_id, "point": ghost.point, "fill": ghost.fill})
		return
	_stage_district(ghost)


# --- Block types of a placed district ---------------------------------------

## The palette: Auto and each fabric, then select all, build and cancel.
func _build_fabric_controls() -> void:
	var options: Array = [UrbanFabric.AUTO]
	options.append_array(UrbanFabric.ORDER)
	for fabric in options:
		var button := Button.new()
		button.text = fabric
		button.focus_mode = Control.FOCUS_NONE
		button.custom_minimum_size = Vector2(0, 72)
		button.icon = _swatch(UrbanFabric.COLORS.get(fabric, Color("f4f1e8")))
		button.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		button.vertical_icon_alignment = VERTICAL_ALIGNMENT_TOP
		button.tooltip_text = "Automatic: what the town would build here, denser towards its centre." if fabric == UrbanFabric.AUTO else UrbanFabric.FABRICS[fabric].blurb
		button.pressed.connect(_set_staged_fabric.bind(fabric))
		_add_fabric_control(button)
		fabric_type_buttons.append(button)
	# Streets mode: pick grid lines and give them a class.
	for street_class in [StreetLines.AUTO] + StreetLines.CLASSES:
		var button := Button.new()
		button.text = street_class
		button.focus_mode = Control.FOCUS_NONE
		button.custom_minimum_size = Vector2(0, 72)
		button.tooltip_text = {StreetLines.AUTO: "Automatic: the class the district's layout picks.", "Local": "Local street: 20 m of right of way, room for a bus or tram lane, or a bike lane, or both.", "Collector": "Collector, a through street: 22 m of right of way, room for a bus or tram lane and a protected bike lane.", "Arterial": "Arterial, a main road on 30 m; the district builds it as a road it manages, joined to the road it meets at its edge."}[street_class]
		button.pressed.connect(_set_staged_street_class.bind(street_class))
		_add_fabric_control(button)
		street_class_buttons.append(button)
	_add_fabric_control(VSeparator.new())
	streets_mode_button = Button.new()
	streets_mode_button.text = "Streets"
	streets_mode_button.toggle_mode = true
	streets_mode_button.focus_mode = Control.FOCUS_NONE
	streets_mode_button.custom_minimum_size = Vector2(0, 72)
	streets_mode_button.name = "FabricStreets"
	streets_mode_button.tooltip_text = "Streets: click a street to pick its whole grid line (shift adds), then choose its class. The class fixes how much land the street will ever have."
	streets_mode_button.toggled.connect(func(_on: bool) -> void:
		if district_staged.has("redesign"):
			streets_mode_button.set_pressed_no_signal(true) # a redesign is all streets
			return
		if not district_staged.is_empty():
			district_staged.lines = {}
		_refresh_staged_controls()
		_refresh_staged_ghost())
	_add_fabric_control(streets_mode_button)
	_add_fabric_control(VSeparator.new())
	district_join_button = Button.new()
	district_join_button.toggle_mode = true
	district_join_button.focus_mode = Control.FOCUS_NONE
	district_join_button.custom_minimum_size = Vector2(0, 72)
	district_join_button.name = "FabricJoin"
	district_join_button.pressed.connect(_toggle_join)
	_add_fabric_control(district_join_button)
	for action in [["Add shape", _add_staged_shape], ["Select all", _select_all_staged], ["Build", _build_staged_district], ["Cancel", _unstage_district]]:
		var button := Button.new()
		button.text = action[0]
		button.focus_mode = Control.FOCUS_NONE
		button.custom_minimum_size = Vector2(0, 72)
		button.pressed.connect(action[1])
		button.name = "Fabric" + String(action[0]).replace(" ", "")
		if action[0] == "Add shape":
			button.tooltip_text = "Add another shape to this district: it snaps against it, keeps its own street grid and is built with it as one district."
		_add_fabric_control(button)


func _add_fabric_control(control: Control) -> void:
	control.visible = false
	hud.shape_row.add_child(control)
	fabric_controls.append(control)


func _swatch(color: Color) -> ImageTexture:
	var image := Image.create(18, 18, false, Image.FORMAT_RGBA8)
	image.fill(color)
	for i in range(18):
		for edge in [0, 17]:
			image.set_pixel(i, edge, color.darkened(0.35))
			image.set_pixel(edge, i, color.darkened(0.35))
	return ImageTexture.create_from_image(image)


## Freezes the ghost where it was clicked and lays out its blocks, each
## mapped to the fabric the town would give it.
func _stage_district(ghost: Dictionary) -> void:
	var generated: Dictionary = _district_plan(ghost.city_id, ghost.placement)
	if generated.has("reason"):
		district_status.text = generated.reason
		return
	var layout = generated.layout
	var placement: Dictionary = ghost.placement.duplicate()
	var joins: int = int(district_fusing.get("joins", -1))
	district_fusing = {}
	# A district it borders that it can be joined to (one name and border).
	var neighbours: Array = DistrictTemplates.neighbours(region, DistrictTemplates.outline(placement))
	if joins >= 0 and neighbours.has(joins):
		placement["joins"] = joins
	district_staged = {"placement": placement, "city_id": ghost.city_id, "layout": layout, "auto": UrbanFabric.preview(region, ghost.city_id, layout), "chosen": {}, "selected": {}, "neighbours": neighbours, "lines": {}}
	for control in hud.shape_row.get_children():
		control.visible = fabric_controls.has(control)
	streets_mode_button.set_pressed_no_signal(false)
	_refresh_staged_controls()
	_refresh_district_join()
	_refresh_staged_ghost()


## Back to placing, to add another shape to the staged district: it snaps
## against the district's shapes, and the two are built as one district.
func _add_staged_shape() -> void:
	if district_staged.is_empty():
		return
	district_fusing = {"city_id": district_staged.city_id, "parts": DistrictTemplates.parts_of(district_staged.placement), "joins": int(district_staged.placement.get("joins", -1))}
	_unstage_district()


## Esc while adding a shape: the district as it was, staged again.
func _restage_fusing() -> void:
	var fused: Dictionary = DistrictTemplates.fuse(district_fusing.parts) if district_fusing.parts.size() > 1 else district_fusing.parts[0].duplicate()
	var ghost: Dictionary = {"placement": fused, "city_id": district_fusing.city_id}
	if _district_plan(ghost.city_id, fused).has("reason"):
		district_fusing = {}
		_unstage_district()
		return
	_stage_district(ghost)


## Joins the staged district to the built one it borders, or stops joining.
func _toggle_join() -> void:
	if district_staged.is_empty() or district_staged.neighbours.is_empty():
		return
	if district_staged.placement.has("joins"):
		district_staged.placement.erase("joins")
	else:
		district_staged.placement["joins"] = int(district_staged.neighbours[0])
	_refresh_district_join()


func _refresh_district_join() -> void:
	if district_join_button == null:
		return
	var neighbours: Array = district_staged.get("neighbours", [])
	district_join_button.visible = not district_staged.is_empty() and not neighbours.is_empty()
	if neighbours.is_empty():
		return
	var other = region.neighborhoods[int(neighbours[0])]
	if other.fused_with >= 0:
		other = region.neighborhoods[other.fused_with]
	district_join_button.set_pressed_no_signal(district_staged.placement.has("joins"))
	district_join_button.text = "Join\n%s" % other.name
	district_join_button.tooltip_text = "Build it as part of %s: one district with one name and border, its streets joined to %s's." % [other.name, other.name]


## Back to moving the outline (or, with `keep_placing` false, nothing).
func _unstage_district(keep_placing: bool = true) -> void:
	district_staged = {}
	for control in hud.shape_row.get_children():
		control.visible = not fabric_controls.has(control)
	if map_view == null:
		return
	map_view.district_ghost = {}
	if keep_placing:
		district_status.text = _district_hint()
		_update_district_ghost()
	map_view.refresh_dynamic()


## The fabric a staged block will be built as.
func _staged_fabric(index: int) -> String:
	return district_staged.chosen.get(index, district_staged.auto.get(index, ""))


func _click_staged_block(point: Vector2, add: bool) -> void:
	if district_staged.is_empty():
		return
	if streets_mode_button.button_pressed:
		_click_staged_street(point, add)
		return
	var hit := -1
	var blocks: Array = district_staged.layout.blocks
	for index in range(blocks.size()):
		if not blocks[index].park and Geometry2D.is_point_in_polygon(point, blocks[index].polygon):
			hit = index
			break
	if add:
		if hit >= 0:
			if district_staged.selected.has(hit):
				district_staged.selected.erase(hit)
			else:
				district_staged.selected[hit] = true
	else:
		district_staged.selected = {} if hit < 0 else {hit: true}
	_refresh_staged_ghost()


func _select_all_staged() -> void:
	if district_staged.is_empty():
		return
	district_staged.selected = {}
	for index in district_staged.auto:
		district_staged.selected[index] = true
	_refresh_staged_ghost()


## Sets the selected blocks (every block when none is selected) to
## `fabric`, or back to Auto.
func _set_staged_fabric(fabric: String) -> void:
	if district_staged.is_empty():
		return
	var targets: Array = district_staged.selected.keys() if not district_staged.selected.is_empty() else district_staged.auto.keys()
	for index in targets:
		if fabric == UrbanFabric.AUTO:
			district_staged.chosen.erase(index)
		else:
			district_staged.chosen[index] = fabric
	_refresh_staged_ghost()


## Block types or, in Streets mode, street classes.
func _refresh_staged_controls() -> void:
	var streets: bool = streets_mode_button != null and streets_mode_button.button_pressed and not district_staged.is_empty()
	for button in fabric_type_buttons:
		button.visible = not district_staged.is_empty() and not streets
	for button in street_class_buttons:
		button.visible = streets


## Streets mode: a click picks the grid line of the street under it (shift
## adds or removes lines).
func _click_staged_street(point: Vector2, add: bool) -> void:
	var layout = district_staged.layout
	var best: float = STREET_PICK_KM
	var hit: String = ""
	for edge_id in range(layout.edges.size()):
		var ends: Vector2 = layout.edges[edge_id]
		var first: Vector2 = layout.nodes[int(ends.x)]
		var last: Vector2 = layout.nodes[int(ends.y)]
		var distance: float = point.distance_to(Geometry2D.get_closest_point_to_segment(point, first, last))
		if distance < best:
			best = distance
			hit = StreetLines.key(first, last)
	if add:
		if hit != "":
			if district_staged.lines.has(hit):
				district_staged.lines.erase(hit)
			else:
				district_staged.lines[hit] = true
	else:
		district_staged.lines = {} if hit == "" else {hit: true}
	_refresh_staged_ghost()


## Gives the picked lines a class (or Auto) and lays the district out again:
## a wider class keeps its street where it was and the blocks beside it get
## shallower. Block types chosen stay with their blocks.
func _set_staged_street_class(street_class: String) -> void:
	if district_staged.is_empty() or district_staged.lines.is_empty():
		district_status.text = "Click a street first (shift adds more), then pick its class."
		return
	var placement: Dictionary = district_staged.placement.duplicate(true)
	var classes: Dictionary = placement.get("street_classes", {}).duplicate()
	for line in district_staged.lines:
		if street_class == StreetLines.AUTO:
			classes.erase(line)
		else:
			classes[line] = street_class
	if classes.is_empty():
		placement.erase("street_classes")
	else:
		placement["street_classes"] = classes
	if district_staged.has("redesign"):
		_preview_redesign(placement)
		return
	var generated: Dictionary = _district_plan(district_staged.city_id, placement)
	if generated.has("reason"):
		district_status.text = "Not with that class: %s" % generated.reason
		return
	# Blocks are matched by where they lie: the streets stay put.
	var old_blocks: Array = district_staged.layout.blocks
	var layout = generated.layout
	var chosen: Dictionary = {}
	for index in district_staged.chosen:
		if index >= old_blocks.size():
			continue
		var at: Vector2 = UrbanFabric.block_center(old_blocks[index])
		for other in range(layout.blocks.size()):
			if Geometry2D.is_point_in_polygon(at, layout.blocks[other].polygon):
				chosen[other] = district_staged.chosen[index]
				break
	district_staged.placement = placement
	district_staged.layout = layout
	district_staged.auto = UrbanFabric.preview(region, district_staged.city_id, layout)
	district_staged.chosen = chosen
	district_staged.selected = {}
	_refresh_staged_ghost()


## A redesign's classes: the layout it would have, the blocks it rebuilds
## and the cost, shown on the ghost.
func _preview_redesign(placement: Dictionary) -> void:
	var neighborhood = region.neighborhoods[int(district_staged.redesign)]
	district_staged.placement = placement
	var found: Dictionary = DistrictRedesign.plan(region, neighborhood, placement.get("street_classes", {}))
	district_staged.preview = found
	var lost: Array = []
	if found.has("layout"):
		district_staged.layout = found.layout
		for block_id in found.blocks:
			lost.append(neighborhood.street_layout.blocks[block_id].polygon)
	else:
		district_staged.layout = neighborhood.street_layout
	district_staged.lost = lost
	_refresh_staged_ghost()


func _redesign_status() -> String:
	var found: Dictionary = district_staged.get("preview", {})
	if found.is_empty() or found.get("reason", "") == DistrictRedesign.NOTHING:
		return "Click a street to pick its grid line (shift adds), then pick a class"
	if found.has("reason"):
		return "Not possible: %s." % found.reason
	var losses: String = "no lots lost" if found.blocks.is_empty() else "%d block%s rebuilt; %d homes and %d jobs move out" % [found.blocks.size(), "s" if found.blocks.size() != 1 else "", found.homes, found.jobs]
	return "%d street%s change class · %s · $%s" % [found.edges.size(), "s" if found.edges.size() != 1 else "", losses, _format_count(found.cost)]


func _refresh_staged_ghost() -> void:
	var blocks: Array = district_staged.layout.blocks
	var tiles: Array = []
	var counts: Dictionary = {}
	for index in range(blocks.size()):
		var fabric: String = _staged_fabric(index)
		if fabric.is_empty():
			continue
		tiles.append({"polygon": blocks[index].polygon, "color": UrbanFabric.COLORS[fabric], "selected": district_staged.selected.has(index), "chosen": district_staged.chosen.has(index)})
		counts[fabric] = int(counts.get(fabric, 0)) + 1
	# Its streets by class, as line weight; picked lines stand out.
	var lines: Array = []
	var layout = district_staged.layout
	var picked_lines: Dictionary = district_staged.get("lines", {})
	for edge_id in range(layout.edges.size()):
		var ends: Vector2 = layout.edges[edge_id]
		var first: Vector2 = layout.nodes[int(ends.x)]
		var last: Vector2 = layout.nodes[int(ends.y)]
		var on_picked := false
		for line in picked_lines:
			if StreetLines.painted({line: "x"}, first, last) != "":
				on_picked = true
				break
		lines.append({"points": PackedVector2Array([first, last]), "class": layout.classes[edge_id], "selected": on_picked})
	var outline: PackedVector2Array = layout.polygon if district_staged.has("redesign") else DistrictTemplates.outline(district_staged.placement)
	map_view.district_ghost = {"staged": true, "polygon": outline, "streets": [], "lines": lines, "tiles": [] if district_staged.has("redesign") else tiles, "lost": district_staged.get("lost", []), "ok": true, "city_id": district_staged.city_id, "placement": district_staged.placement}
	if district_staged.has("redesign"):
		var picked_count: int = picked_lines.size()
		district_status.text = ("%d line%s picked · " % [picked_count, "s" if picked_count != 1 else ""] if picked_count > 0 else "") + _redesign_status()
		district_status.tooltip_text = "Local 20 m, Collector 22 m, Arterial 30 m of right of way. Auto keeps a line as built. Lots shown red are demolished and rebuilt; the town pays the street works, demolition and rebuilding, and compensation."
		map_view.refresh_dynamic()
		return
	if streets_mode_button != null and streets_mode_button.button_pressed:
		var picked: int = picked_lines.size()
		district_status.text = ("%d line%s picked · shift-click adds; pick a class" % [picked, "s" if picked != 1 else ""]) if picked > 0 else "Click a street to pick its grid line (shift adds), then pick a class"
		district_status.tooltip_text = "Local 20 m, Collector 22 m, Arterial 30 m of right of way. Auto is what the layout picks."
		map_view.refresh_dynamic()
		return
	var mix: Array = []
	for fabric in UrbanFabric.ORDER:
		if counts.has(fabric):
			mix.append("%d %s" % [counts[fabric], fabric.to_lower()])
	var picked: int = district_staged.selected.size()
	var hint: String = ("%d selected · shift-click adds" % picked) if picked > 0 else "Click blocks (shift adds), pick a type"
	district_status.text = hint + "\n" + ", ".join(mix)
	district_status.tooltip_text = "Click a block to select it; shift-click adds or removes blocks. A type with nothing selected sets every block. Auto is what the town would build here, denser towards its centre.\n" + ", ".join(mix)
	map_view.refresh_dynamic()


func _build_staged_district() -> void:
	if district_staged.is_empty():
		return
	if _region_snapshot_busy():
		district_status.text = "Still building the last change…"
		return
	if district_staged.has("redesign"):
		var found: Dictionary = district_staged.get("preview", {})
		if found.is_empty() or found.has("reason"):
			district_status.text = _redesign_status()
			return
		var request: Dictionary = {"kind": "redesign_streets", "neighborhood_id": int(district_staged.redesign), "street_classes": district_staged.placement.get("street_classes", {}).duplicate(), "day_key": traffic_state.day_key}
		_unstage_district(false)
		district_status.text = "Rebuilding the district's streets…"
		_start_region_edit(request)
		return
	var placement: Dictionary = district_staged.placement.duplicate()
	placement["fabrics"] = district_staged.chosen.duplicate()
	placement["auto_fabrics"] = district_staged.auto.duplicate()
	var city_id: int = district_staged.city_id
	_unstage_district(false)
	district_status.text = "Laying out the district's streets…"
	_start_region_edit({"kind": "place_district", "city_id": city_id, "placement": placement})


func _build_park_controls() -> void:
	park_tool_selector=OptionButton.new()
	for title in ["Parks…","Create park","Return park to zoning"]: park_tool_selector.add_item(title)
	park_tool_selector.item_selected.connect(_set_park_tool)
	hud.slots.Zoning.add_child(park_tool_selector)
	park_status=Label.new()
	park_status.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	park_status.text="Click or drag over whole blocks. Middle-drag pans; right-click clears.\nParks improve desirability within 500 m."
	park_status.visible=false
	hud.slots.Zoning.add_child(park_status)
	park_apply=Button.new()
	park_apply.text="Apply park changes"
	park_apply.disabled=true
	park_apply.visible=false
	park_apply.pressed.connect(_apply_parks)
	hud.slots.Zoning.add_child(park_apply)
	map_view.park_selection_changed.connect(_request_park_preview)

func _request_park_preview() -> void:
	park_preview_serial+=1
	park_preview.clear()
	park_apply.disabled=true
	park_preparation_request.clear()
	if region==null or map_view.park_blocks.is_empty():
		park_status.text="Click or drag over completed blocks. Interior local streets become parkland; perimeter and through roads stay."
		return
	park_status.text="Preparing park costs and displacement…"
	park_preparation_request={"kind":"parks_preview","serial":park_preview_serial,"selection":map_view.park_blocks.duplicate(),"remove":map_view.park_mode=="Remove"}

func _show_park_preview() -> void:
	park_apply.disabled=not park_preview.get("ok",false)
	if park_preview.is_empty(): return
	var notice:String=park_preview.reason
	if notice.is_empty(): notice="Zoning and local streets restored for future construction." if park_preview.remove else "Park benefit: up to +8 desirability within 500 m."
	notice="%d interior street segments close · %d reopen.\n%s"%[park_preview.get("streets_closed",0),park_preview.get("streets_reopened",0),notice]
	park_status.text="%d blocks · %.1f ha · $%s\nUpkeep %s$%s/day · capacity removed %s homes / %s jobs\nDisplaced %s households / %s jobs\n%s"%[park_preview.selection.size(),park_preview.area_ha,_format_count(park_preview.cost),"−" if park_preview.upkeep<0 else "",_format_count(roundi(absf(park_preview.upkeep))),_format_count(park_preview.homes),_format_count(park_preview.jobs),_format_count(park_preview.occupied_homes),_format_count(park_preview.occupied_jobs),notice]
	park_status.tooltip_text="Parks provide up to +8 desirability within 500 m.\nInterior local streets close; perimeter, collector and arterial roads remain.\nCreation costs $100,000/ha plus clearing and displacement.\nPark upkeep is $50/ha/day; closed streets stop incurring upkeep.\nReturning a park to zoning restores its local streets and enables future construction, with no refund or immediate occupancy."

func _set_park_tool(index:int) -> void:
	if index>0 and map_view!=null and not map_view.district_placing.is_empty():
		_choose_district("")
	map_view.set_park_mode(["","Create","Remove"][index])
	park_status.visible=index>0
	park_apply.visible=index>0
	_refresh_review_queue()


func _apply_parks() -> void:
	if park_preview.is_empty() or not park_preview.get("ok",false): return
	park_apply.disabled=true
	park_status.text="Applying park changes…"
	_apply_park_packet(park_preview.duplicate(true))

func _apply_park_packet(packet:Dictionary) -> void:
	if _region_snapshot_busy():
		# Keep the reviewed selection and price even if the user keeps painting.
		deferred_region_edits.append(_apply_park_packet.bind(packet))
		return
	_start_region_edit({"kind":"parks","preview":packet})


# --- Level navigation -------------------------------------------------------

func _navigate_to(area_id: int, animate: bool = true) -> void:
	if region == null or area_id < 0 or area_id >= region.jurisdictions.size():
		return
	if area_id != levels.home_area() and not levels.can_enter(area_id):
		return
	levels.area_id = area_id
	var area = region.jurisdictions[area_id]
	hover_card.hide()
	hover_card_area_id = -1
	focus_mask.show_area(area)
	map_view.label_kinds = levels.label_kinds()
	map_view.border_area_ids = levels.border_areas()
	map_view.label_area_ids = map_view.border_area_ids if levels.level() in ["State", "Region"] else []
	var bounds: Rect2 = _focus_bounds(area)
	if area.kind == "State":
		# The whole-state view keeps the map's native framing (zoom 1), which its
		# label layout and static bakes are tuned for.
		map_view.zoom_min = 1.0
		map_view.zoom_max = levels.zoom_range()
		map_view.pan_bounds = bounds.grow(maxf(bounds.size.x, bounds.size.y) * 0.15)
		map_view.focus_bounds(bounds, animate, 0.35, 1.0)
	else:
		var fit: float = map_view.fit_zoom(bounds)
		map_view.zoom_min = maxf(1.0, fit * 0.85)
		map_view.zoom_max = fit * levels.zoom_range()
		map_view.pan_bounds = bounds.grow(maxf(bounds.size.x, bounds.size.y) * 0.15)
		map_view.focus_bounds(bounds, animate)
	_on_jurisdiction_selected(area_id, false)
	if map_view.detail_level != _map_detail_level():
		map_view.set_detail_level(_map_detail_level())
	view_toggle.visible = levels.level() == "City"
	refresh_info_view()
	_sync_city_renderer(bounds)
	var tools: Array = LEVEL_TOOLS[levels.level()]
	hud.set_sections(tools[0])
	hud.set_tools(tools[1])
	if road_tool_selector.selected > 0 and road_tool_selector.selected not in tools[1]:
		_on_road_tool_selected(0)
		hud.mark_tool(0)
	_refresh_navigation()


## What a level frames: a city's built-up neighborhoods rather than its whole
## (mostly rural) municipal territory; other levels frame their full area.
func _focus_bounds(area) -> Rect2:
	if area.kind != "City":
		return area.bounds_km
	var developed := Rect2()
	for child_id in levels.children(area.id):
		var child_bounds: Rect2 = region.jurisdictions[child_id].bounds_km
		developed = child_bounds if not developed.has_area() else developed.merge(child_bounds)
	if not developed.has_area():
		return area.bounds_km
	return developed.grow(maxf(1.5, maxf(developed.size.x, developed.size.y) * 0.25))


## Join appears on a discovered town; it explains what is still missing.
func _refresh_join_button(area) -> void:
	var city_id: int = region.city_jurisdiction_ids.find(area.id) if area.kind == "City" else -1
	join_city_button.visible = city_id >= 0 and CityUnlocks.status(region, city_id) == CityUnlocks.DISCOVERED
	if not join_city_button.visible:
		return
	var requirement: Dictionary = CityUnlocks.join_requirement(region, city_id)
	join_city_button.disabled = not requirement.ok or road_rebuild_thread != null
	join_city_button.text = "Join %s" % area.name if requirement.ok else "Join %s: %s" % [area.name, requirement.reason]


## Exploring around a joined town (founding the towns beyond, growing the
## world) runs in the background after the join, as its own region edit. It
## is not an undo step: undoing the join undoes both.
func _explore_next() -> void:
	# The player's own queued roads go first.
	if region == null or road_rebuild_thread != null or not road_draw.pending.is_empty():
		return
	var city_id: int = CityUnlocks.awaiting_exploration(region)
	if city_id >= 0:
		_start_region_edit({"kind": "explore", "city_id": city_id})
		road_status_label.text = "Exploring around %s…" % region.cities[city_id].name


func _on_join_city_pressed() -> void:
	var city_id: int = region.city_jurisdiction_ids.find(selected_jurisdiction_id)
	if city_id < 0 or not CityUnlocks.join_requirement(region, city_id).ok:
		return
	if _region_snapshot_busy():
		deferred_region_edits.append(Callable(self, "_on_join_city_pressed"))
		return
	join_city_button.disabled = true
	join_city_button.text = "Joining %s…" % region.cities[city_id].name
	_start_region_edit({"kind": "join_city", "city_id": city_id})


func _navigate_up() -> void:
	if region != null and levels.parent_area() >= 0 and levels.can_enter(levels.parent_area()):
		_navigate_to(levels.parent_area())


func _refresh_navigation() -> void:
	breadcrumb.refresh()
	minimap.refresh()
	focus_mask.show_area(levels.area())


func _on_area_activated(area_id: int) -> void:
	if levels.can_move_to(area_id):
		_navigate_to(area_id)


func _on_minimap_point(world_point: Vector2) -> void:
	var kind: String = "Region" if levels.level() == "State" else levels.level()
	var target: int = levels.area_of_kind_at(world_point, kind)
	if target >= 0 and levels.can_enter(target):
		_navigate_to(target)


## The pointer over the map: in the Growth view, "Why here?" for the land
## under it.
func _on_area_hovered(_area_id: int, screen_position: Vector2) -> void:
	var drawing: bool = road_tool_selector.selected > 0 or not map_view.park_mode.is_empty()
	# Growth view: "Why here?" for the land under the cursor.
	if info_view == InfoViews.GROWTH and region != null and not drawing:
		var city_id: int = int(map_view.info_overlay.get("city_id", -1))
		var lines: Array = InfoViews.why_here(region, city_id, map_view._screen_to_world(screen_position)) if city_id >= 0 else []
		if not lines.is_empty():
			hover_card_area_id = -1
			hover_card.show_at(screen_position, lines[0], lines[1], lines[2], lines[3])
			return
	# Areas under the pointer show no card: clicking one opens its inspector.
	hover_card.hide()
	hover_card_area_id = -1


# --- Undo -------------------------------------------------------------------

func _edit_label(result: Dictionary) -> String:
	var outcome: Dictionary = result.get("edit_outcome", {})
	match result.get("edit_kind", ""):
		"road":
			if outcome.has("components_after"):
				return "Demolish road"
			if outcome.has("project"):
				return "Fund %s" % str(outcome.project.kind).to_lower()
			return "Road change"
		"place_district":
			return "Place district"
		"fill_gap":
			return "Fill gap"
		"redesign_streets":
			return "Redesign streets"
		"join_city":
			return "Join %s" % region.cities[int(outcome.get("joined", 0))].name if outcome.has("joined") else "Join town"
		"road_segments":
			var built: int = int(outcome.get("built", 0))
			return "Build %d road segment%s" % [built, "s" if built != 1 else ""]
		"parks":
			return "Park changes"
	return "Development change"


## Value a policy or toll has after already-queued changes, i.e. what undo restores.
func _pending_value(area_id: int, link_id: int, property_name: String) -> float:
	for index in range(region.pending_policy_changes.size() - 1, -1, -1):
		var pending: Dictionary = region.pending_policy_changes[index]
		if pending["property"] == property_name and int(pending.get("jurisdiction_id", -1)) == area_id and int(pending.get("link_id", -1)) == link_id:
			return float(pending["value"])
	if link_id >= 0:
		for link in region.road_links:
			if link.id == link_id:
				return float(link.get(property_name))
		return 0.0
	return float(region.jurisdictions[area_id].get(property_name))


## Records an inverse for a setting change. Repeated nudges of the same setting
## (spin box arrows) merge into one entry that restores the value before the first.
func _record_setting_undo(label: String, key: String, old_value: float, restore: Callable) -> void:
	if not recording_undo or traffic_state == null:
		return
	if undo_stack.can_undo() and undo_stack.entries.back().get("key", "") == key:
		return
	undo_stack.push_action(label, restore.bind(old_value), traffic_state.day_key)
	undo_stack.entries.back()["key"] = key


func _undo() -> void:
	if region == null or not undo_stack.can_undo() or road_rebuild_thread != null or _region_snapshot_busy():
		return
	var entry: Dictionary = undo_stack.pop()
	if entry.has("undo"):
		recording_undo = false
		entry.undo.call()
		recording_undo = true
		road_status_label.text = "Undid: %s" % entry.label
		_refresh_inspector(false)
		return
	var worker := Thread.new()
	if worker.start(Callable(UndoRebuild, "restore").bind(entry.region, traffic_state, calendar_clock.unix_seconds, flow_profile), Thread.PRIORITY_NORMAL) != OK:
		undo_stack.entries.append(entry)
		return
	pending_undo_label = entry.label
	road_rebuild_thread = worker
	_pending_edit_kind = ""
	discard_road_rebuild = false
	_discard_pending_day()
	road_status_label.text = "Undoing %s…" % entry.label


func _refresh_undo_button() -> void:
	if undo_stack == null or hud == null:
		return
	if traffic_state != null:
		undo_stack.expire(traffic_state.day_key)
	var busy: bool = road_rebuild_thread != null
	hud.undo_button.disabled = not undo_stack.can_undo() or busy
	hud.undo_button.tooltip_text = ("Undo: %s  •  Ctrl+Z\nAvailable until midnight" % undo_stack.peek_label()) if undo_stack.can_undo() else "Nothing to undo"


# --- Area summaries -----------------------------------------------------------

## Records each area's figures once per day. Road use comes from the day that just
## finished (the new day's profile has no peak hours yet).
func _record_area_summaries() -> void:
	if region == null or traffic_state == null:
		return
	if traffic_state.day_key != summaries.last_day_key:
		var finished_profile = last_day_traffic_profile if last_day_traffic_profile != null else traffic_profile
		summaries.record(region, flow_profile, finished_profile, traffic_state.day_key, traffic_state.link_capacity_hr)
		if selected_jurisdiction_id >= 0:
			summary_panel.show_area(selected_jurisdiction_id)
		hover_card_area_id = -1
		refresh_info_view()
		_refresh_line_trace()
	last_day_traffic_profile = traffic_profile


## Map detail follows the level being viewed: local levels always draw individual
## roads, while State and Region keep the overview that matches the game speed.
func _map_detail_level() -> String:
	if region != null and levels.level() in ["City", "Neighborhood"]:
		return "Neighborhood"
	return "Neighborhood" if simulation_mode <= MultiScaleTraffic.MINUTE else ("Region" if simulation_mode == MultiScaleTraffic.HOUR else "State")


## The city being viewed routes every neighborhood pair; the rest of the state
## goes through city gateways (SimLayers).
func _sync_traffic_focus() -> void:
	if region == null or traffic_state == null:
		return
	var city_id: int = -1
	var city_area_id: int = levels.ancestor_of_kind(levels.area_id, "City") if levels.level() in ["City", "Neighborhood"] else -1
	if city_area_id >= 0:
		city_id = region.city_jurisdiction_ids.find(city_area_id)
	MultiScaleTraffic.set_focus(traffic_state, city_id)


# --- Transit ------------------------------------------------------------------

## Apply a transit change now, or once background workers release the region.
func edit_transit(change: Callable) -> void:
	if region == null:
		return
	if _region_snapshot_busy():
		deferred_region_edits.append(func() -> void: edit_transit(change))
		return
	change.call()
	_on_transit_changed()


func record_transit_undo(label: String, undo: Callable) -> void:
	if recording_undo:
		undo_stack.push_action(label, func() -> void:
			undo.call()
			_on_transit_changed(), _current_day_key())


## Lines changed: today's car demand, prepared days and the money all follow.
## Line policies follow the lines (StreetPolicies.resolve), unless the change
## resolved them already (`resolve_policies` false: a street policy edit).
## What shows changes now; the demand is built again over the next frames
## (_pump_demand_refresh).
func _on_transit_changed(resolve_policies: bool = true) -> void:
	if resolve_policies and StreetPolicies.resolve(region).changed:
		map_view.refresh_static()
	_refresh_street_policy_box()
	TransitNetwork.settle_day(region, region.transit_riders)
	_queue_demand_refresh()
	transit_tool.refresh_lines()
	_refresh_fiscal_controls()
	refresh_info_view()
	_refresh_line_trace()
	map_view.queue_redraw()


## Starts building today's demand again (begun anew if already under way);
## prepared days are dropped, and no new one starts until it is done.
func _queue_demand_refresh() -> void:
	_discard_pending_day()
	if traffic_state == null or flow_profile == null:
		demand_refresh = {}
		return
	demand_refresh = MultiScaleTraffic.begin_demand_refresh(region, flow_profile)


## One step of the demand being built again; the money and info views
## follow once it is in.
func _pump_demand_refresh() -> void:
	if demand_refresh.is_empty():
		return
	if traffic_state == null or flow_profile == null:
		demand_refresh = {}
		return
	if demand_refresh.region != region or demand_refresh.flow != flow_profile:
		# A new day came in meanwhile: build against it.
		_queue_demand_refresh()
	if MultiScaleTraffic.step_demand_refresh(demand_refresh, traffic_state, MultiScaleTraffic.demand_step_hours(region)):
		demand_refresh = {}
		_refresh_fiscal_controls()
		refresh_info_view()


## Finishes any demand being built again at once (saving, tests).
func finish_demand_refresh() -> void:
	while not demand_refresh.is_empty():
		_pump_demand_refresh()


## Kilometres per screen pixel in the view showing, for picking stops by click.
func transit_pick_km() -> float:
	return 1.0 / maxf(0.001, map_view._map_scale() * map_view.zoom)


# --- Street policies ------------------------------------------------------------

## Changes the street policies now, or once background workers release the
## region: `change` returns the cost charged ({cost}); undo puts the policies
## back and refunds it.
func edit_street_policies(label: String, change: Callable) -> void:
	if region == null:
		return
	if _region_snapshot_busy():
		deferred_region_edits.append(func() -> void: edit_street_policies(label, change))
		return
	var before: Array = region.street_policies.duplicate(true)
	var next_id: int = region.next_street_policy_id
	var treasuries: Dictionary = {}
	for index in range(region.jurisdictions.size()):
		treasuries[index] = region.jurisdictions[index].treasury
	var roads_before: int = region.road_geometry_revision
	change.call()
	if region.road_geometry_revision != roads_before:
		map_view.refresh_static()
	# What the change charged, by payer, to refund on undo.
	var spent: Dictionary = {}
	for index in treasuries:
		var paid: float = float(treasuries[index]) - region.jurisdictions[index].treasury
		if paid > 0.0:
			spent[index] = paid
	if recording_undo:
		undo_stack.push_action(label, func() -> void:
			region.street_policies.assign(before.duplicate(true))
			region.next_street_policy_id = next_id
			for index in spent:
				region.jurisdictions[index].treasury += float(spent[index])
			_on_transit_changed(), _current_day_key())
	# The change resolved the policies itself (StreetPolicies.enact, repeal…).
	_on_transit_changed(false)


## The selected city's or neighbourhood's street policies: a row for each
## area policy (StreetPolicies.AREA_GROUPS), its options in a list; then
## picking streets by hand for lane policies on just those, and the policies
## made so.
func _refresh_street_policy_box() -> void:
	if street_policy_box == null:
		return
	for child in street_policy_box.get_children():
		street_policy_box.remove_child(child)
		child.queue_free()
	_focus_streets([])
	var area_id: int = selected_jurisdiction_id
	var shown: bool = region != null and area_id >= 0 and area_id < region.jurisdictions.size() and region.jurisdictions[area_id].kind in ["City", "Neighborhood"] and _area_joined(area_id)
	street_policy_box.visible = shown
	if street_pick_area >= 0 and (not shown or street_pick_area != area_id):
		stop_street_picking(false)
	if not shown:
		return
	street_policy_box.add_child(_street_heading("STREETS"))
	for group in StreetPolicies.AREA_GROUPS:
		_add_area_row(area_id, group)
	_add_street_picking(area_id)
	var area = region.jurisdictions[area_id]
	if area.kind == "Neighborhood" and not area.neighborhood_ids.is_empty():
		var neighborhood = region.neighborhoods[area.neighborhood_ids[0]]
		if DistrictRedesign.can_redesign(neighborhood):
			var redesign := Button.new()
			redesign.text = "Redesign streets…"
			redesign.focus_mode = Control.FOCUS_NONE
			redesign.tooltip_text = "Give this district's grid lines another class. Streets stay where they are; lots that no longer fit beside a wider street are demolished and rebuilt, and their residents move out."
			redesign.pressed.connect(redesign_district_streets.bind(neighborhood.id))
			street_policy_box.add_child(redesign)


func _street_heading(text: String) -> Label:
	var heading := Label.new()
	heading.text = text
	heading.add_theme_font_size_override("font_size", 12)
	heading.add_theme_color_override("font_color", Color("287b88"))
	return heading


func _street_note(text: String) -> Label:
	var note := Label.new()
	note.text = text
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	note.add_theme_font_size_override("font_size", 12)
	note.add_theme_color_override("font_color", GameHUD.MUTED)
	return note


## An area policy's row: its label and a list of its options, the enacted
## one chosen, with its coverage below. Opening the list shows what each
## other option would cost and how much of it fits, in its tooltip.
func _add_area_row(area_id: int, group: Dictionary) -> void:
	var enacted: Dictionary = StreetPolicies.area_policy(region, area_id, group)
	var row := HBoxContainer.new()
	var label := Label.new()
	label.text = group.label
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.tooltip_text = group.tip
	label.mouse_filter = Control.MOUSE_FILTER_PASS
	row.add_child(label)
	var choice := OptionButton.new()
	choice.focus_mode = Control.FOCUS_NONE
	choice.custom_minimum_size.x = 104
	choice.tooltip_text = "%s Fits into each road's right of way; roads are never widened. Paid for by the km when enacted; repealing is free." % group.tip
	for option in group.options:
		choice.add_item(option[0])
	var current: int = 0
	for index in range(group.options.size()):
		if not enacted.is_empty() and group.options[index][1] == enacted.kind:
			current = index
	choice.select(current)
	choice.get_popup().about_to_popup.connect(func() -> void:
		for index in range(group.options.size()):
			var kind: String = group.options[index][1]
			var tip: String = "Free; the lanes come out." if kind == "" else ""
			if kind != "" and index != current:
				tip = StreetPolicies.preview_text(StreetPolicies.preview(region, kind, StreetPolicies.area_scope(area_id, group), {}, int(enacted.get("id", -1))))
			choice.get_popup().set_item_tooltip(index, tip))
	choice.item_selected.connect(func(index: int) -> void: set_area_policy(area_id, group, String(group.options[index][1])))
	row.add_child(choice)
	street_policy_box.add_child(row)
	if not enacted.is_empty():
		street_policy_box.add_child(_street_note(StreetPolicies.coverage_text(region, int(enacted.id))))


## Sets an area policy's row to `kind` ("" for none): the option enacted
## before is repealed, in the same step (one Undo).
func set_area_policy(area_id: int, group: Dictionary, kind: String) -> void:
	var enacted: Dictionary = StreetPolicies.area_policy(region, area_id, group)
	if (enacted.is_empty() and kind == "") or (not enacted.is_empty() and enacted.kind == kind):
		return
	edit_street_policies(String(group.label), func() -> void:
		var before: Dictionary = StreetPolicies.area_policy(region, area_id, group)
		if not before.is_empty():
			StreetPolicies.repeal(region, int(before.id))
		if kind != "":
			StreetPolicies.enact(region, kind, StreetPolicies.area_scope(area_id, group), {}, -1, _current_day_key()))


## The inspector's streets picked by hand: a button to start or stop
## picking; while picking, what is picked and the lane policies to give it,
## each with what it would cost and how much fits (or, editing a policy,
## saving its new streets); and the policies already given picked streets
## here, each to edit or repeal, its streets highlighted under the pointer.
func _add_street_picking(area_id: int) -> void:
	street_policy_box.add_child(_street_heading("PICKED STREETS"))
	var picking: bool = street_pick_area == area_id
	var editing: Dictionary = StreetPolicies.find(region, street_pick_editing) if picking and street_pick_editing >= 0 else {}
	var pick_button := Button.new()
	pick_button.text = ("Cancel editing" if not editing.is_empty() else "Done picking streets") if picking else "Pick streets…"
	pick_button.toggle_mode = true
	pick_button.button_pressed = picking
	pick_button.focus_mode = Control.FOCUS_NONE
	pick_button.tooltip_text = "Click streets here to pick them, then give just those a lane policy. It fits into each street's right of way; streets are never widened."
	pick_button.toggled.connect(func(on: bool) -> void:
		if on:
			start_street_picking(area_id)
		else:
			stop_street_picking())
	street_policy_box.add_child(pick_button)
	if picking:
		var km := 0.0
		for picked in street_pick_refs:
			km += float(picked.km)
		var count: String = "%d street%s, %.1f km" % [street_pick_refs.size(), "s" if street_pick_refs.size() != 1 else "", km]
		var refs: Array = street_pick_refs.map(func(picked: Dictionary) -> Dictionary: return picked.ref)
		if not editing.is_empty():
			street_policy_box.add_child(_street_note("Editing %s: %s. Click streets to add or drop them." % [String(StreetPolicies.KIND_NAMES.get(editing.kind, "the policy")).to_lower(), count]))
			var save := Button.new()
			save.text = "Save streets"
			save.focus_mode = Control.FOCUS_NONE
			save.disabled = refs.is_empty()
			save.pressed.connect(save_edited_streets)
			street_policy_box.add_child(save)
			if not refs.is_empty():
				street_policy_box.add_child(_street_note(StreetPolicies.preview_text(StreetPolicies.preview_streets(region, int(editing.id), refs))))
		elif street_pick_refs.is_empty():
			street_policy_box.add_child(_street_note("Click streets to pick them; click again to drop one. Escape stops."))
		else:
			var picked_row := HBoxContainer.new()
			var picked_note := _street_note("%s picked. Give them:" % count)
			picked_note.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			picked_row.add_child(picked_note)
			var clear := Button.new()
			clear.text = "Clear picks"
			clear.focus_mode = Control.FOCUS_NONE
			clear.tooltip_text = "Drop the picked streets and pick others."
			clear.pressed.connect(clear_street_picks)
			picked_row.add_child(clear)
			street_policy_box.add_child(picked_row)
			var grid := GridContainer.new()
			grid.columns = 2
			grid.add_theme_constant_override("h_separation", 8)
			for choice in StreetPolicies.PICK_CHOICES:
				var enact := Button.new()
				enact.text = choice[0]
				enact.focus_mode = Control.FOCUS_NONE
				enact.pressed.connect(enact_picked_streets.bind(String(choice[1])))
				grid.add_child(enact)
				var note := _street_note(StreetPolicies.preview_text(StreetPolicies.preview(region, String(choice[1]), StreetPolicies.pick_scope(area_id, refs))))
				note.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				grid.add_child(note)
			street_policy_box.add_child(grid)
	for policy in StreetPolicies.picked_policies(region, area_id):
		var id: int = int(policy.id)
		var row := HBoxContainer.new()
		row.mouse_filter = Control.MOUSE_FILTER_STOP
		var label := Label.new()
		var count: int = policy.scope[StreetPolicies.CORRIDOR].size()
		# Its kind and streets, then its coverage on a line of its own.
		label.text = "%s, %d street%s\n%s" % [StreetPolicies.KIND_NAMES.get(policy.kind, "Street policy"), count, "s" if count != 1 else "", StreetPolicies.coverage_text(region, id)]
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		label.add_theme_font_size_override("font_size", 12)
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		label.mouse_filter = Control.MOUSE_FILTER_PASS
		if id == street_pick_editing:
			label.add_theme_color_override("font_color", Color("1f9bb0"))
		row.add_child(label)
		var edit := Button.new()
		edit.text = "Edit"
		edit.focus_mode = Control.FOCUS_NONE
		edit.tooltip_text = "Pick its streets again: add some, drop some."
		edit.disabled = id == street_pick_editing
		edit.pressed.connect(edit_picked_streets.bind(area_id, id))
		edit.mouse_filter = Control.MOUSE_FILTER_PASS
		row.add_child(edit)
		var repeal := Button.new()
		repeal.text = "Repeal"
		repeal.focus_mode = Control.FOCUS_NONE
		repeal.tooltip_text = "Take these lanes away again; repealing is free."
		repeal.pressed.connect(func() -> void:
			if street_pick_editing == id:
				stop_street_picking(false)
			repeal_street_policy(id))
		repeal.mouse_filter = Control.MOUSE_FILTER_PASS
		row.add_child(repeal)
		# Its streets highlighted on the map while the pointer is on the row.
		row.mouse_entered.connect(func() -> void: _focus_streets(_policy_paths(id)))
		row.mouse_exited.connect(func() -> void:
			if not row.get_global_rect().has_point(row.get_global_mouse_position()):
				_focus_streets([]))
		street_policy_box.add_child(row)


## The streets of a policy on picked streets, as picks (pick_entry).
func _policy_paths(policy_id: int) -> Array:
	var entries: Array = []
	for ref in StreetPolicies.find(region, policy_id).get("scope", {}).get(StreetPolicies.CORRIDOR, []):
		var entry: Dictionary = StreetPolicies.pick_entry(region, ref)
		if not entry.is_empty():
			entries.append(entry)
	return entries


## Highlights streets (picks, pick_entry) on the map (2D and 3D) apart from
## any being picked.
func _focus_streets(entries: Array) -> void:
	if map_view == null or (entries.is_empty() and map_view.street_focus.is_empty()):
		return
	map_view.street_focus = entries.map(func(entry: Dictionary) -> PackedVector2Array: return entry.points)
	map_view.street_focus_halves = entries.map(func(entry: Dictionary) -> float: return float(entry.get("half_km", 0.0)))
	map_view.queue_redraw()


## Starts picking streets in an area's inspector: map clicks pick them, and
## the map shows street policies.
func start_street_picking(area_id: int) -> void:
	if transit_tool.drawing:
		transit_tool.cancel()
	street_pick_area = area_id
	street_pick_editing = -1
	street_pick_refs.clear()
	_sync_street_picks()
	_refresh_street_policy_box()


## Picks a policy's streets again, to add or drop some (save_edited_streets).
func edit_picked_streets(area_id: int, policy_id: int) -> void:
	start_street_picking(area_id)
	street_pick_editing = policy_id
	for ref in StreetPolicies.find(region, policy_id).get("scope", {}).get(StreetPolicies.CORRIDOR, []):
		var entry: Dictionary = StreetPolicies.pick_entry(region, ref)
		if not entry.is_empty():
			street_pick_refs.append(entry)
	_sync_street_picks()
	_refresh_street_policy_box()


func stop_street_picking(refresh: bool = true) -> void:
	street_pick_area = -1
	street_pick_editing = -1
	street_pick_refs.clear()
	_sync_street_picks()
	if refresh:
		_refresh_street_policy_box()


## Gives the policy being edited the streets now picked (one Undo), and
## stops picking.
func save_edited_streets() -> void:
	var policy_id: int = street_pick_editing
	if street_pick_area < 0 or policy_id < 0 or street_pick_refs.is_empty():
		return
	var refs: Array = street_pick_refs.map(func(picked: Dictionary) -> Dictionary: return picked.ref)
	stop_street_picking(false)
	edit_street_policies("Edit picked streets", func() -> void: StreetPolicies.set_streets(region, policy_id, refs))
	_refresh_street_policy_box()


## A click while picking streets: picks the street there, or drops it if it
## was picked.
func _on_street_pick(world: Vector2) -> void:
	if region == null or street_pick_area < 0:
		return
	var found: Dictionary = StreetPolicies.road_at(_street_pick_candidates(), world, 12.0 * transit_pick_km())
	if found.is_empty():
		return
	var at: int = street_pick_refs.map(func(picked: Dictionary) -> String: return picked.key).find(found.key)
	if at >= 0:
		street_pick_refs.remove_at(at)
	else:
		street_pick_refs.append(found)
	_sync_street_picks()
	_refresh_street_policy_box()


## The pointer while picking streets: the street a click would pick or drop,
## highlighted faintly.
func _on_street_pick_hover(world: Vector2) -> void:
	if region == null or street_pick_area < 0:
		return
	var found: Dictionary = StreetPolicies.road_at(_street_pick_candidates(), world, 12.0 * transit_pick_km())
	var points: PackedVector2Array = found.get("points", PackedVector2Array())
	if points != map_view.street_pick_hover:
		map_view.street_pick_hover = points
		map_view.street_pick_hover_half_km = float(found.get("half_km", 0.0))
		map_view.queue_redraw()


func _street_pick_candidates() -> Array:
	var key: int = hash([street_pick_area, region.road_geometry_revision, region.neighborhoods.size(), region.road_links.size()])
	if key != street_pick_candidates_key:
		street_pick_candidates_key = key
		street_pick_candidates = StreetPolicies.pick_candidates(region, street_pick_area)
	return street_pick_candidates


## Gives the picked streets a lane policy (undone with Undo) and starts a
## new pick.
func enact_picked_streets(kind: String) -> void:
	if street_pick_area < 0 or street_pick_refs.is_empty() or street_pick_editing >= 0:
		return
	var refs: Array = street_pick_refs.map(func(picked: Dictionary) -> Dictionary: return picked.ref)
	var area_id: int = street_pick_area
	# The streets stay picked, for a second policy on the same stretch.
	enact_street_policy(kind, StreetPolicies.pick_scope(area_id, refs))
	_refresh_street_policy_box()


## Drops every picked street, still picking.
func clear_street_picks() -> void:
	street_pick_refs.clear()
	_sync_street_picks()
	_refresh_street_policy_box()


func _sync_street_picks() -> void:
	if map_view == null:
		return
	map_view.street_picking = street_pick_area >= 0
	if street_pick_area < 0:
		map_view.street_pick_hover = PackedVector2Array()
		street_pick_candidates = []
		street_pick_candidates_key = 0
	map_view.street_picks = street_pick_refs.map(func(picked: Dictionary) -> PackedVector2Array: return picked.points)
	map_view.street_pick_halves = street_pick_refs.map(func(picked: Dictionary) -> float: return float(picked.get("half_km", 0.0)))
	_show_street_policies(street_pick_area >= 0 or (hud != null and hud.section == "Transit"))
	map_view.queue_redraw()


## Street policies' marks on the map, and their tooltips.
func _show_street_policies(on: bool) -> void:
	map_view.set_policy_overlay(on)
	if city_view != null:
		city_view.tooltip_text = " " if on else ""


## Opens Streets mode on a built district: its lines are picked and given
## classes as when it was zoned, over the district as it stands. The
## preview shows the blocks rebuilt and the cost; Build makes it so.
func redesign_district_streets(neighborhood_id: int) -> void:
	var neighborhood = region.neighborhoods[neighborhood_id]
	if not DistrictRedesign.can_redesign(neighborhood):
		return
	if hud.section != "Zoning":
		hud.select_section("Zoning")
	if not district_staged.is_empty():
		_unstage_district(false)
	district_staged = {"redesign": neighborhood_id, "placement": {}, "city_id": neighborhood.city_id, "layout": neighborhood.street_layout, "auto": UrbanFabric.preview(region, neighborhood.city_id, neighborhood.street_layout), "chosen": {}, "selected": {}, "neighbours": [], "lines": {}, "lost": [], "preview": {}}
	for control in hud.shape_row.get_children():
		control.visible = fabric_controls.has(control) and control.name in ["FabricStreets", "FabricBuild", "FabricCancel"]
	streets_mode_button.set_pressed_no_signal(true)
	_refresh_staged_controls()
	_refresh_staged_ghost()


## Whether an area lies in a town that is the player's.
func _area_joined(area_id: int) -> bool:
	var current: int = area_id
	while current >= 0 and region.jurisdictions[current].kind != "City":
		current = region.jurisdictions[current].parent_id
	var city_id: int = region.city_jurisdiction_ids.find(current) if current >= 0 else -1
	return city_id >= 0 and CityUnlocks.is_joined(region, city_id)


## A transit line's priority (StreetPolicies.PRIORITY_*).
func set_line_priority(line_id: int, priority: String) -> void:
	edit_street_policies("Line priority", func() -> void:
		var result: Dictionary = StreetPolicies.set_line_priority(region, line_id, priority, _current_day_key())
		if not result.ok:
			road_status_label.text = result.reason)


## Enacts a corridor or area policy.
func enact_street_policy(kind: String, scope: Dictionary, options: Dictionary = {}) -> void:
	edit_street_policies(StreetPolicies.KIND_NAMES.get(kind, "Street policy"), func() -> void:
		StreetPolicies.enact(region, kind, scope, options, -1, _current_day_key()))


func repeal_street_policy(policy_id: int) -> void:
	edit_street_policies("Repeal street policy", func() -> void: StreetPolicies.repeal(region, policy_id))


# --- Signs and lights ---------------------------------------------------------

## Control a junction the player's way (or automatically: "").
func set_junction_control(point_km: Vector2, control: String, main: Vector2, label: String) -> void:
	_edit_junctions(func() -> void:
		var before: Array = JunctionTypes.choose(region, point_km, control, main)
		if recording_undo:
			undo_stack.push_action(label, func() -> void: _edit_junctions(func() -> void: JunctionTypes.restore(region, before)), _current_day_key()))


## Apply now, or once background workers release the region.
func _edit_junctions(change: Callable) -> void:
	if region == null:
		return
	if _region_snapshot_busy():
		deferred_region_edits.append(func() -> void: _edit_junctions(change))
		return
	change.call()
	if traffic_state != null:
		MultiScaleTraffic._prepare_junctions(region, traffic_state)
	_discard_pending_day()


# --- Who uses this -------------------------------------------------------------

## Selecting a road shows where its rush-hour cars come from and go to.
func _show_road_users(link_id: int) -> void:
	var index: int = RoadGraph.link_index(region, link_id)
	var trace: Dictionary = FlowTrace.road_users(region, traffic_state, index)
	if not trace.is_empty():
		trace.link_id = link_id
	map_view.set_flow_trace(trace)
	transit_tool.refresh_lines()
	if trace.is_empty():
		inspector.text += "\n\n[color=#667d83]Who drives here shows once the day's traffic is routed.[/color]"
	elif trace.pairs.is_empty():
		inspector.text += "\n\n[b]Who drives here (7–9 am)[/b]\nNo cars use this road at rush hour."
	else:
		inspector.text += "\n\n" + FlowTrace.summary_text(trace)


## Show or hide who rides a line (from the Transit drawer's line list).
func toggle_line_riders(line_id: int) -> void:
	if String(map_view.flow_trace.get("kind", "")) == "line" and int(map_view.flow_trace.get("line_id", -1)) == line_id:
		clear_flow_trace()
		return
	map_view.set_flow_trace(FlowTrace.line_riders(region, flow_profile, line_id))
	transit_tool.refresh_lines()


## Keep a shown line trace current (new day, edits); drop it if the line is gone.
func _refresh_line_trace() -> void:
	if String(map_view.flow_trace.get("kind", "")) != "line":
		transit_tool.refresh_lines()
		return
	var line_id: int = int(map_view.flow_trace.line_id)
	map_view.set_flow_trace({} if TransitNetwork.find_line(region, line_id).is_empty() else FlowTrace.line_riders(region, flow_profile, line_id))
	transit_tool.refresh_lines()


func clear_flow_trace() -> void:
	map_view.set_flow_trace({})
	transit_tool.refresh_lines()


## The district's buildings by kind, most common first ("812 row houses,
## 40 apartments, 3 mid-rises"); lots grow taller by themselves (G3).
func _building_mix(neighborhood) -> String:
	var counts: Dictionary = {}
	for b in neighborhood.buildings:
		if b.state == "Complete":
			counts[b.type] = int(counts.get(b.type, 0)) + 1
	var kinds: Array = counts.keys()
	kinds.sort_custom(func(a, b): return counts[a] > counts[b])
	var parts: Array = []
	for kind in kinds.slice(0, 4):
		parts.append("%d %s%s" % [counts[kind], String(kind).to_lower(), "" if counts[kind] == 1 else "s"])
	return ", ".join(parts)


# --- Growth policies (G5) -------------------------------------------------------

func _build_policy_controls() -> void:
	policy_controls = VBoxContainer.new()
	policy_controls.visible = false
	hud.slots.Zoning.add_child(policy_controls)
	var heading := Label.new()
	heading.text = "POLICIES · steer what grows where"
	policy_controls.add_child(heading)
	var row := HBoxContainer.new()
	policy_controls.add_child(row)
	policy_kind_input = OptionButton.new()
	for kind in GrowthPolicies.ORDER:
		policy_kind_input.add_item(GrowthPolicies.KINDS[kind].name)
	policy_kind_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	policy_kind_input.item_selected.connect(func(_index: int) -> void: _refresh_policy_areas())
	row.add_child(policy_kind_input)
	policy_area_input = OptionButton.new()
	row.add_child(policy_area_input)
	policy_place_button = Button.new()
	policy_place_button.text = "Place on map"
	policy_place_button.toggle_mode = true
	policy_place_button.tooltip_text = "Then click a district, a stop, a road or any spot, depending on the area"
	policy_place_button.toggled.connect(func(on: bool) -> void:
		map_view.policy_placing = on
		policy_status.text = _policy_hint() if on else "")
	policy_controls.add_child(policy_place_button)
	policy_status = Label.new()
	policy_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	policy_controls.add_child(policy_status)
	policy_list = ItemList.new()
	policy_list.custom_minimum_size.y = 72
	policy_list.item_selected.connect(_show_policy_card)
	policy_controls.add_child(policy_list)
	policy_remove_button = Button.new()
	policy_remove_button.text = "Remove policy"
	policy_remove_button.pressed.connect(_remove_selected_policy)
	policy_controls.add_child(policy_remove_button)
	_refresh_policy_areas()


func _selected_policy_kind() -> String:
	return GrowthPolicies.ORDER[maxi(0, policy_kind_input.selected)]


func _refresh_policy_areas() -> void:
	policy_area_input.clear()
	for area in GrowthPolicies.KINDS[_selected_policy_kind()].areas:
		policy_area_input.add_item(area)
	var spec: Dictionary = GrowthPolicies.KINDS[_selected_policy_kind()]
	policy_kind_input.tooltip_text = "%s\nTrade-off: %s\nCost: $%d" % [spec.effect, spec.tradeoff, spec.cost]
	if policy_place_button != null and policy_place_button.button_pressed:
		policy_status.text = _policy_hint()


func _policy_hint() -> String:
	match policy_area_input.get_item_text(maxi(0, policy_area_input.selected)):
		"District": return "Click a district."
		"Stop radius": return "Click a transit stop."
		"Corridor": return "Click an arterial or collector."
	return "Click the centre of the area."


func _on_policy_point(world: Vector2) -> void:
	if region == null:
		return
	if _region_snapshot_busy():
		deferred_region_edits.append(Callable(self, "_on_policy_point").bind(world))
		return
	var area: Dictionary = GrowthPolicies.area_at(region, policy_area_input.get_item_text(maxi(0, policy_area_input.selected)), world)
	var result: Dictionary = GrowthPolicies.add(region, _selected_policy_kind(), area)
	if not result.ok:
		policy_status.text = result.reason
		return
	_discard_pending_day()
	policy_status.text = "%s set %s. It acts on future growth and rebuilding." % [GrowthPolicies.KINDS[result.policy.kind].name, result.policy.label]
	policy_place_button.button_pressed = false
	_refresh_policy_list()
	_refresh_region_summary()
	refresh_info_view()
	map_view.refresh_static()
	map_view.queue_redraw()


func _refresh_policy_list() -> void:
	if policy_list == null or region == null:
		return
	policy_list.clear()
	for policy in region.growth_policies:
		policy_list.add_item("%s · %s" % [GrowthPolicies.KINDS[policy.kind].name, policy.label])
	policy_remove_button.disabled = true


func _show_policy_card(index: int) -> void:
	if region == null or index < 0 or index >= region.growth_policies.size():
		return
	policy_remove_button.disabled = false
	var lines: PackedStringArray = GrowthPolicies.card(region, region.growth_policies[index])
	inspector.text = "[font_size=22][b]Policy[/b][/font_size]\n" + "\n".join(lines)
	inspector.scroll_to_line(0)


func _remove_selected_policy() -> void:
	if region == null or policy_list.get_selected_items().is_empty():
		return
	if _region_snapshot_busy():
		deferred_region_edits.append(Callable(self, "_remove_selected_policy"))
		return
	var index: int = policy_list.get_selected_items()[0]
	if index >= region.growth_policies.size():
		return
	_discard_pending_day()
	GrowthPolicies.remove(region, int(region.growth_policies[index].id))
	_refresh_policy_list()
	refresh_info_view()
	map_view.queue_redraw()


# --- Info views ---------------------------------------------------------------

## Colour the current level's areas by one figure (InfoViews), or "" for none.
## Traffic also colours the roads by how full they are.
func set_info_view(view: String) -> void:
	if view == info_view:
		hud.show_info_view(info_view, map_view.info_overlay.get("legend", {}))
		return
	if info_view == InfoViews.TRAFFIC and info_traffic_roads:
		map_view.set_overlay("Traffic", false)
	info_traffic_roads = false
	info_view = view
	if view == InfoViews.TRAFFIC and not map_view.show_traffic_overlay:
		map_view.set_overlay("Traffic", true)
		info_traffic_roads = true
	refresh_info_view()


func refresh_info_view() -> void:
	if map_view == null or hud == null:
		return
	var overlay: Dictionary = {}
	if region != null and not info_view.is_empty():
		overlay = InfoViews.build(info_view, region, summaries, levels.area_id, levels.children(levels.area_id))
	map_view.set_info_overlay(overlay)
	hud.show_info_view(info_view, overlay.get("legend", {}))


# --- 3D city view -------------------------------------------------------------

## Switch the City level between the 2D map and the 3D view, keeping the same
## place and scale in view.
func set_3d_view(on: bool) -> void:
	if region == null or levels.level() != "City":
		on = false
	if view_toggle != null:
		view_toggle.set_pressed_no_signal(on)
	if on == city_tilted:
		return
	city_tilted = on
	# One camera: the same place, scale and heading, tilted or from above.
	city_view.set_top_down(not on)
	map_view._sync_view()
	map_view.refresh_static()
	view_toggle.text = "Top view" if on else "3D view"
	hover_card.hide()
	hover_card_area_id = -1


## The City level draws its world in city_view (straight down unless tilted);
## other levels draw everything in the 2D map.
func _sync_city_renderer(bounds: Rect2) -> void:
	var city_level: bool = region != null and levels.level() == "City"
	if not city_level:
		if city_tilted:
			set_3d_view(false)
		city_view.hide_view()
		map_view.camera_3d = null
		map_view.set_world_hidden(false)
		return
	var city_id: int = region.city_jurisdiction_ids.find(levels.area_id)
	if city_view.city_id != city_id or not city_view.visible:
		city_view.set_top_down(not city_tilted)
		city_view.show_city(city_id, bounds.get_center(), maxf(bounds.size.x, bounds.size.y))
	city_view.set_top_down(not city_tilted)
	map_view.camera_3d = city_view
	map_view.set_world_hidden(true)


## The 2D map's keys, as in the 3D view (which handles its own): WASD or the
## arrows move it, Q/E turn it and Home faces north again.
func _map_keys(delta: float) -> void:
	if region == null or not map_view.visible or main_menu.visible or map_view.camera_3d != null:
		return # (at City level the 3D view's camera takes the keys itself)
	var focus: Control = get_viewport().gui_get_focus_owner()
	if focus is LineEdit or focus is TextEdit or focus is SpinBox:
		return
	if Input.is_key_pressed(KEY_CTRL) or Input.is_key_pressed(KEY_META):
		return # Ctrl+S saves
	var step := Vector2.ZERO
	if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
		step.y -= 1.0
	if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
		step.y += 1.0
	if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
		step.x -= 1.0
	if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
		step.x += 1.0
	if step != Vector2.ZERO:
		# About as fast as the 3D view: most of a screen's height a second.
		map_view.pan -= step.normalized() * map_view.size.y * 0.9 * delta
		map_view._sync_view()
		map_view.refresh_dynamic()
	var turn := 0.0
	if Input.is_key_pressed(KEY_Q):
		turn += 1.0
	if Input.is_key_pressed(KEY_E):
		turn -= 1.0
	if turn != 0.0:
		map_view.set_map_rotation(map_view.map_rotation + turn * 1.6 * delta)
	elif Input.is_key_pressed(KEY_HOME) and map_view.map_rotation != 0.0:
		map_view.set_map_rotation(0.0)
