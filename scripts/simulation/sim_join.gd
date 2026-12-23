extends Node
## Processed after every other node: waits for the frame's simulation run
## (SimRunner) and publishes it, before deferred calls, drawing and the next
## frame's input. Processes even while the game itself is disabled.

var host # Main


func _init() -> void:
	name = "SimJoin"
	process_priority = 1 << 30
	process_mode = Node.PROCESS_MODE_ALWAYS


func _process(_delta: float) -> void:
	host._finish_sim()
