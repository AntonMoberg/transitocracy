using System;
using Godot;

namespace Transitocracy.Sim;

/// The C# garbage collector's counts, for the benchmarks: a collection stops
/// every C# thread, the main thread's frame included.
[GlobalClass]
public partial class GcStats : RefCounted
{
	/// {gen0, gen1, gen2: collections so far, pause_ms: their total pause,
	/// allocated_mb: all allocated so far}.
	public Godot.Collections.Dictionary Now() => new()
	{
		["gen0"] = GC.CollectionCount(0),
		["gen1"] = GC.CollectionCount(1),
		["gen2"] = GC.CollectionCount(2),
		["pause_ms"] = GC.GetTotalPauseDuration().TotalMilliseconds,
		["allocated_mb"] = GC.GetTotalAllocatedBytes(false) / 1048576.0,
	};

	/// The last collection: its generation, pause, what it promoted, the
	/// heap, and how many objects it left waiting for their finalizers.
	public Godot.Collections.Dictionary Last()
	{
		var info = GC.GetGCMemoryInfo(GCKind.Any);
		double pause = 0;
		foreach (var p in info.PauseDurations) pause += p.TotalMilliseconds;
		return new()
		{
			["generation"] = info.Generation,
			["pause_ms"] = pause,
			["promoted_mb"] = info.PromotedBytes / 1048576.0,
			["heap_mb"] = info.HeapSizeBytes / 1048576.0,
			["fragmented_mb"] = info.FragmentedBytes / 1048576.0,
			["compacted"] = info.Compacted,
			["concurrent"] = info.Concurrent,
			["server"] = System.Runtime.GCSettings.IsServerGC,
			["latency"] = System.Runtime.GCSettings.LatencyMode.ToString(),
			["finalization_pending"] = info.FinalizationPendingCount,
			["pinned"] = info.PinnedObjectsCount,
		};
	}
}
