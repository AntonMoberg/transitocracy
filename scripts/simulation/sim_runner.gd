extends RefCounted
## Runs the traffic simulation's steps on a worker thread, overlapping the
## frame's other work, and publishes what readers see.
##
## The game starts a run at the end of its own frame work (start) and waits
## for it before the frame is drawn (finish, from a node processed last), so
## a run never outlives its frame: input, deferred calls and drawing always
## find the simulation idle. While it runs:
## - the worker owns the traffic state (MultiScaleTrafficState) and only reads
##   the region: due policies and revenue are left to the game (the state's
##   `threaded`), and the game holds region edits (Main._region_snapshot_busy);
## - every other node reads `view`, a copy published after each run that
##   shares the state's arrays (packed arrays copy on write, so the worker's
##   writes never reach it) and has its own dictionaries of what the worker
##   changes in place (the local streets' records, the profile's bins).

const MultiScaleTraffic = preload("res://scripts/simulation/multiscale_traffic.gd")
const State = preload("res://scripts/simulation/multiscale_traffic_state.gd")
const RoadTrafficProfile = preload("res://scripts/simulation/road_traffic_profile.gd")

## A run stops starting steps after this long (µs); a minute step of a large
## town costs about 3 ms, and 100× needs 100 of them a second.
const BUDGET_USEC := 7000

var view = State.new() # what readers see; the same object from run to run
var view_source = null # the state it was last published from
var task := -1
var state = null
var started_seconds := 0
## Of the last run: game seconds stepped, its time on the worker, and how long
## the game waited for it at the frame's end (µs).
var advanced := 0
var run_usec := 0
var wait_usec := 0

var _region
var _flow
var _mode := 0
var _target := 0
var _quantum := 60
var _defer := false


func running() -> bool:
	return task >= 0


## Steps `traffic` towards `target` (game seconds) on a worker, to each whole
## `quantum` in turn, preparing each hour's edge as it comes; with nothing to step it only
## prepares the next.
func start(region, flow, traffic, mode: int, target: int, quantum: int, defer_finish: bool) -> void:
	if running():
		return
	_region = region
	_flow = flow
	state = traffic
	_mode = mode
	_target = target
	_quantum = maxi(1, quantum)
	_defer = defer_finish
	started_seconds = traffic.unix_seconds
	state.threaded = true
	task = WorkerThreadPool.add_task(_run, true, "Traffic simulation")


func _run() -> void:
	var begun: int = Time.get_ticks_usec()
	var deadline: int = begun + BUDGET_USEC
	while true:
		if MultiScaleTraffic.prepare_step(_region, _flow, state, _mode, 2000):
			if Time.get_ticks_usec() > deadline:
				break
			continue
		if state.unix_seconds >= _target or Time.get_ticks_usec() > deadline:
			break
		# To the next whole quantum (game time is aligned to days).
		MultiScaleTraffic.advance(_region, _flow, state, mini(_target, (state.unix_seconds / _quantum + 1) * _quantum), _mode, _defer)
	run_usec = Time.get_ticks_usec() - begun


## Waits for the run, if one is going. True if one finished. The caller
## credits the revenue (MultiScaleTraffic.credit_revenue) and publishes.
func finish() -> bool:
	if not running():
		return false
	var waited: int = Time.get_ticks_usec()
	WorkerThreadPool.wait_for_task_completion(task)
	wait_usec = Time.get_ticks_usec() - waited
	task = -1
	state.threaded = false
	advanced = state.unix_seconds - started_seconds
	return true


## Copies `traffic` into `view` for readers. True if it is another state
## than last time (a new day).
func publish(traffic) -> bool:
	var replaced: bool = traffic != view_source
	view_source = traffic
	if traffic == null:
		return replaced
	for property in traffic.get_property_list():
		if not (property.usage & PROPERTY_USAGE_SCRIPT_VARIABLE):
			continue
		var value = traffic.get(property.name)
		if value is Dictionary:
			value = value.duplicate()
		view.set(property.name, value)
	var records: Dictionary = {}
	for key in traffic.local_districts:
		records[key] = traffic.local_districts[key].duplicate()
	view.local_districts = records
	if traffic.profile != null:
		if view.profile == null or view.profile == traffic.profile:
			view.profile = RoadTrafficProfile.new()
		for property in traffic.profile.get_property_list():
			if property.usage & PROPERTY_USAGE_SCRIPT_VARIABLE:
				var value = traffic.profile.get(property.name)
				view.profile.set(property.name, value.duplicate() if value is Array or value is Dictionary else value)
	else:
		view.profile = null
	view.threaded = false
	view.revenue_sink = {}
	return replaced
