extends RefCounted
## Work split over helper threads of low priority.

## Calls work(index) for each index below `count`, spread over helper
## threads of low priority, as the map's preparation worker itself is, so
## background preparation never competes with the main thread as the
## worker pool's normal-priority threads would; the calling thread helps.
## Indices are handed out one at a time.
static func run(count: int, work: Callable) -> void:
	if count <= 0:
		return
	var helpers: int = mini(count, clampi(OS.get_processor_count() - 2, 1, 8)) - 1
	var lock := Mutex.new()
	var next: Array[int] = [0]
	var drain := func() -> void:
		while true:
			lock.lock()
			var index: int = next[0]
			next[0] += 1
			lock.unlock()
			if index >= count:
				return
			work.call(index)
	var threads: Array[Thread] = []
	for helper in range(helpers):
		var thread := Thread.new()
		if thread.start(drain, Thread.PRIORITY_LOW) == OK:
			threads.append(thread)
	drain.call()
	for thread in threads:
		thread.wait_to_finish()
