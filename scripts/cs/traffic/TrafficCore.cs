using System;
using System.Collections.Generic;
using Godot;
using Transitocracy.Traffic;

/// The animated streets of the City view (TrafficLayer's engine), as many
/// cars as the simulation has: each street carries its simulated cars per
/// hour at its free speed, plus its queue, at `Pace` times real speed. Only a
/// picture: the simulation never reads the cars back.
///
/// Cars have no trips. At each junction a car picks its way out by the
/// simulated flows (turn shares); where more cars leave a junction than reach
/// it, trips start, and the other way round they end. At junctions cars keep
/// to the signs and lights, give way to the bigger road and to oncoming
/// traffic when turning left, and take turns at all-way stops; a car that may
/// go is committed (go) and the others keep out of its path. Trips start from
/// parked cars and end in free places (ParkedCars, through the layer); with
/// none near, a car fades in or out. Where the simulation has a queue, the
/// street's end lets cars through only at the simulated rate.
///
/// Buses and trams (Fleet) are long cars the counts leave out; cyclists
/// (Riders) take car ids for the junction rules; people (Walkers) cross by
/// the same lights. Cars drive only in a window round what the camera sees.
[GlobalClass]
public partial class TrafficCore : RefCounted
{
	public const float PaceAt1x = 2f;
	const float StepSeconds = 0.1f;
	const float MaxFrameStreetSeconds = 4f / 3f;
	public const int MaxStepsAFrame = 4;
	public const int MaxCars = 2000;
	const float SpacingM = 7f;
	public const float CarFront = 2.8f;
	const float StartM = 10f;
	public const float ZoneM = 2.6f;
	public const float CloseM = 4.8f;
	const float GapSeconds = 5f, ShortGapSeconds = 2.5f;
	public const float ComfortBraking = 2.45f;
	const float Acceleration = 2.5f, HeavyAcceleration = 1.4f;
	public const float Braking = 3.5f;
	const float FadeSeconds = 0.5f;
	const float OverhangM = 4f;
	public const float LetInSeconds = 15f;
	const float RefreshSeconds = 1f;
	public const float RoadHeight = 0.16f;
	const float ServeSeconds = 0.2f;
	const int RouteSearch = 4000;
	const float LaneCellM = 40f;
	const float YardSpeed = 3.5f, BackSpeed = 1.5f, YardPatience = 30f;
	const float TurnM = 5f, YardTurnM = 3f, DriveSwingM = 4.5f, DriveJunctionM = 12f, HoldRearM = 3.5f, LotLaneM = 1.6f;
	const float PullSpeed = 4.5f, PullStretch = 2.2f, PullMinM = 9f, PullMaxM = 45f, PullClearM = 12f;
	const float MergeGapM = 6f;
	const float SeenWithinM = 900f, SeenTopViewM = 1800f;
	public const int Colors = 13; // TrafficLayer.COLORS
	public const int Go = 0, Wait = 1, Red = 2, Full = 3;

	public float Pace = PaceAt1x;
	public float Now;
	public Net Net;
	public readonly Rng Random = new();
	public Fleet Fleet;
	public Walkers People;
	public Riders Bikes;
	GodotObject host; // TrafficLayer: the parking bridge (p_*)
	bool parking;

	// Per way, from the simulation.
	float[] flow = Array.Empty<float>();
	float[] queue = Array.Empty<float>();
	readonly Queue<int> spillOpen = new(); // SpillQueues' ways to look at, reused
	float[] rawQueue = Array.Empty<float>();
	float[] nextRelease = Array.Empty<float>();
	int[] wayCount = Array.Empty<int>();
	byte[] wayLive = Array.Empty<byte>(); // empty: every way (no camera)
	Rect2[] wayBox = Array.Empty<Rect2>();
	Rect2 window;
	// Per node: turn rows, and trips starting a second.
	float[][][] nodeTurns = Array.Empty<float[][]>();
	float[] nodeStarts = Array.Empty<float>();
	bool[] nodeDirty = Array.Empty<bool>();
	float startsTotal;
	bool samplesNew;
	float refreshWait;
	float sinceCorrection;
	bool overfull; // more cars than the counts want: no new trips start

	public bool Fresh; // the counts were put right since the cars were cleared

	// Per car (and bus, tram and cyclist); freed ids are reused.
	public Lane[] CarTrack = new Lane[64];
	public Lane[] CarNext = new Lane[64]; // the lane after this one; null: ends its trip there
	public byte[] CarDecided = new byte[64];
	public float[] CarS = new float[64];
	public float[] CarSpeed = new float[64];
	float[] carPace = new float[64];
	public float[] CarSize = new float[64];
	public byte[] CarLeaving = new byte[64];
	public float[] CarWait = new float[64];
	public byte[] CarGo = new byte[64]; // cleared to enter the junction ahead
	public float[] CarHalted = new float[64]; // when it stopped at the line; -1 not yet
	int[] carColor = new int[64];
	public float[] CarTail = new float[64]; // from its place back to its rear
	int[] carPlan = new int[64]; // its way at the end of its lane; -1 not settled, -2 none
	public int[] CarRide = new int[64]; // a bus or tram: its ride number; -1 a car
	byte[] carMove = new byte[64]; // 0 on its lane; 1 pulling out; 2 pulling in; 3 turning into a lot
	float[] carAnchor = new float[64];
	float[] carSpan = new float[64];
	Vector2[] carOffset = new Vector2[64];
	Vector2[] carFacing = new Vector2[64];
	Godot.Collections.Dictionary[] carSpot = new Godot.Collections.Dictionary[64];
	List<int>[] carRoute = new List<int>[64];
	Vector2[] carWas = new Vector2[64];
	int[] carDrawn = new int[64];
	List<Vector2>[] carWay = new List<Vector2>[64]; // its places after this frame's steps, for its streak
	int capacity = 64;
	int used; // ids handed out so far
	readonly Stack<int> freeIds = new();
	public int Count; // cars (not buses, trams or cyclists)
	public List<Lane> Active = new(); // lanes with cars

	readonly List<Yard> yards = new();
	readonly Dictionary<Lane, List<Vector2>> laneHolds = new();
	readonly Dictionary<int, int> letIn = new(); // junction -> the bus or tram the others let in
	readonly Dictionary<int, bool> letInFull = new();
	readonly Dictionary<(Lane, Lane), bool> sweeps = new();
	float serveWait;
	public readonly int[] TripsOut = new int[3], TripsIn = new int[3];
	public int Appeared, Faded, Stuck, Sent, NoWay;
	public long LastStepUsec;

	// The camera: frustum planes (outward), where it is, and how it looks.
	bool hasCamera;
	Plane[] planes = Array.Empty<Plane>();
	Vector3 eye;
	bool ortho;
	float orthoSize;

	public TrafficCore()
	{
		Fleet = new Fleet(this);
		People = new Walkers(this);
		Bikes = new Riders(this);
	}

	public void SetHost(GodotObject layer) => host = layer;
	public void SetParking(bool on) => parking = on;

	/// The camera of this frame; `ground`: the ground it may see, with a
	/// margin (cars drive only on streets there). No camera: everywhere.
	public void SetCamera(bool has, Vector3 position, Godot.Collections.Array frustum, bool orthogonal, float size, Rect2 ground)
	{
		// Called every frame: the frustum's wrapper is let go at once rather
		// than left to a finalizer (TrafficCore.Parking's Host).
		using (frustum) TakeCamera(has, position, frustum, orthogonal, size, ground);
	}

	void TakeCamera(bool has, Vector3 position, Godot.Collections.Array frustum, bool orthogonal, float size, Rect2 ground)
	{
		hasCamera = has;
		if (!has)
		{
			if (wayLive.Length != 0)
			{
				wayLive = Array.Empty<byte>();
				MarkAllNodes();
			}
			return;
		}
		eye = position;
		ortho = orthogonal;
		orthoSize = size;
		if (planes.Length != frustum.Count) planes = new Plane[frustum.Count];
		for (int i = 0; i < frustum.Count; i++) planes[i] = frustum[i].AsPlane();
		if (Net == null || (wayLive.Length == Net.Ways && ground == window)) return;
		window = ground;
		var was = wayLive;
		wayLive = new byte[Net.Ways];
		for (int way = 0; way < Net.Ways; way++) wayLive[way] = (byte)(ground.Intersects(wayBox[way], true) ? 1 : 0);
		if (was.Length != wayLive.Length)
		{
			MarkAllNodes();
			return;
		}
		for (int way = 0; way < wayLive.Length; way++)
			if (was[way] != wayLive[way])
			{
				nodeDirty[Net.WayFrom[way]] = true;
				nodeDirty[Net.WayTo[way]] = true;
			}
	}

	void MarkAllNodes()
	{
		for (int n = 0; n < nodeDirty.Length; n++) nodeDirty[n] = true;
	}

	bool Live(int way) => wayLive.Length == 0 || wayLive[way] == 1;

	// --- Lanes --------------------------------------------------------------------

	/// Drive on new lanes (TrafficLayer's export of TrafficLanes); cars on lanes
	/// that did not change stay where they are.
	public void SetLanes(Godot.Collections.Dictionary data)
	{
		Fleet.LanesChanged();
		Bikes.Clear();
		Bikes.SetWays(null);
		People.ReadyToWalk = false; // until the sidewalks are laid out again
		var staying = new Dictionary<string, Lane>();
		foreach (var lane in Active)
			if (!lane.IsCurve) staying[lane.Key] = lane;
		Net = Net.From(data);
		int ways = Net.Ways;
		wayBox = new Rect2[ways];
		for (int way = 0; way < ways; way++)
		{
			bool first = true;
			var box = new Rect2();
			foreach (var lane in Net.WayTracks[way])
				foreach (var point in lane.Points)
				{
					box = first ? new Rect2(point, Vector2.Zero) : box.Expand(point);
					first = false;
				}
			wayBox[way] = box;
		}
		wayLive = Array.Empty<byte>();
		window = new Rect2();
		laneCells = null;
		sweeps.Clear();
		letIn.Clear();
		Active = new List<Lane>();
		flow = new float[ways];
		queue = new float[ways];
		rawQueue = new float[ways];
		nextRelease = new float[ways];
		wayCount = new int[ways];
		var kept = new HashSet<int>();
		for (int way = 0; way < ways; way++)
			foreach (var lane in Net.WayTracks[way])
			{
				if (!staying.TryGetValue(lane.Key, out var old) || Math.Abs(old.Length - lane.Length) > 1f) continue;
				foreach (int id in old.Cars)
				{
					CarTrack[id] = lane;
					CarDecided[id] = 0;
					CarNext[id] = null;
					CarGo[id] = 0;
					CarHalted[id] = -1f;
					kept.Add(id);
					lane.Cars.Add(id);
					wayCount[way]++;
				}
				Activate(lane);
			}
		for (int id = 0; id < used; id++)
			if (CarTrack[id] != null && !kept.Contains(id))
			{
				CarTrack[id] = null;
				CarNext[id] = null;
				freeIds.Push(id);
				Count--;
			}
		int nodes = Net.Nodes;
		nodeTurns = new float[nodes][][];
		nodeStarts = new float[nodes];
		nodeDirty = new bool[nodes];
		MarkAllNodes();
		startsTotal = 0f;
		Fresh = false;
		refreshWait = 0f;
	}

	/// New signs, lights or stop lines on the same lanes.
	public void SetControls(Godot.Collections.Dictionary data)
	{
		if (Net != null && Net.SetControls(data)) MarkAllNodes();
	}

	public void ClearCars()
	{
		Fleet.Recall();
		Bikes.Clear();
		People.Clear();
		foreach (var lane in Active)
		{
			lane.Cars.Clear();
			lane.Active = false;
		}
		Active.Clear();
		Array.Clear(wayCount);
		for (int id = 0; id < used; id++)
		{
			CarTrack[id] = null;
			CarNext[id] = null;
			carSpot[id] = null;
			carRoute[id]?.Clear();
			carWay[id]?.Clear();
		}
		used = 0;
		freeIds.Clear();
		yards.Clear();
		laneHolds.Clear();
		if (parking) Host(Calls.ReleaseAll);
		Count = 0;
		letIn.Clear();
		Fresh = false;
		refreshWait = 0f;
	}

	// --- A frame ------------------------------------------------------------------------

	/// One frame of `delta` real seconds; 0 (paused) still fills in the picture.
	public void Advance(float delta)
	{
		if (Net == null) return;
		long started = (long)Time.GetTicksUsec();
		Refresh(delta);
		if (Fresh)
		{
			float remaining = Math.Min(Math.Min(delta, 0.1f) * Pace, Math.Max(MaxFrameStreetSeconds, Pace / 30f));
			float stepSeconds = Math.Max(StepSeconds * Math.Clamp(Pace / (PaceAt1x * 10f), 1f, 2f), remaining / MaxStepsAFrame);
			int steps = Math.Max(1, (int)MathF.Ceiling(remaining / stepSeconds - 0.001f));
			bool tracing = remaining > 0.25f; // fast enough to streak (about 10× and up)
			sinceCorrection += remaining;
			float each = remaining / steps;
			for (int step = 0; step < steps; step++)
			{
				Now += each;
				StartTrips(each);
				ServeParking(each);
				Fleet.SetOff(each);
				Drive(each);
				DriveYards(each);
				if (tracing && step < steps - 1) TraceCars();
				if (People.Visible)
				{
					People.Step(each);
					Bikes.Step(each);
				}
			}
		}
		LastStepUsec = (long)Time.GetTicksUsec() - started;
	}

	// --- Counts from the simulation ---------------------------------------------------

	/// The simulation's traffic: per street (pairs of ways), Vector4(cars an hour
	/// forward, back, standing forward, back), from TrafficLayer's reading.
	public void SetSamples(float[] samples)
	{
		if (Net == null) return;
		for (int way = 0; way + 1 < Net.Ways; way += 2)
		{
			int at = way / 2 * 4;
			if (at + 3 >= samples.Length) break;
			for (int direction = 0; direction < 2; direction++)
			{
				int w = way + direction;
				float value = Math.Max(0f, samples[at + direction]);
				if (value != flow[w])
				{
					flow[w] = value;
					nodeDirty[Net.WayFrom[w]] = true;
					nodeDirty[Net.WayTo[w]] = true;
				}
				// A road split at junctions has one queue, at its far end.
				int node = Net.WayTo[w];
				bool last = true;
				foreach (int other in Net.NodeOut[node])
					if (other != w && other % 2 == direction && Net.WaySource[other] == Net.WaySource[w]) last = false;
				rawQueue[w] = last ? Math.Max(0f, samples[at + 2 + direction]) : 0f;
			}
		}
		samplesNew = true;
	}

	void Refresh(float delta)
	{
		refreshWait -= Math.Min(delta, 0.1f) * Pace;
		if (!samplesNew && (refreshWait > 0f || (delta <= 0f && Fresh))) return;
		if (!samplesNew && !Fresh) return; // nothing read yet
		samplesNew = false;
		refreshWait = RefreshSeconds;
		ReadNodes();
		SpillQueues();
		if (!Fresh) Fleet.SetOff(0f, true);
		DropOutside();
		CorrectCounts(!Fresh && Count == 0); // new lanes keep their cars
		Fresh = true;
	}

	readonly List<int> dirtyNodes = new();

	/// The turn tables of the junctions whose streets' flows changed: at speed
	/// nearly every junction in view, every reading. Each table depends only on
	/// its own junction, so they are worked out in parallel; the starts add up
	/// here, in junction order.
	void ReadNodes()
	{
		dirtyNodes.Clear();
		for (int node = 0; node < nodeDirty.Length; node++)
			if (nodeDirty[node])
			{
				nodeDirty[node] = false;
				dirtyNodes.Add(node);
			}
		if (dirtyNodes.Count < 64)
			foreach (int node in dirtyNodes) nodeTurns[node] = NodeTurns(node);
		else
			System.Threading.Tasks.Parallel.For(0, dirtyNodes.Count, i => nodeTurns[dirtyNodes[i]] = NodeTurns(dirtyNodes[i]));
		foreach (int node in dirtyNodes)
		{
			float starts = 0f;
			foreach (float value in nodeTurns[node][^1]) starts += value / 3600f;
			startsTotal += starts - nodeStarts[node];
			nodeStarts[node] = starts;
		}
	}

	float[][] NodeTurns(int node)
	{
		var rows = Net.Turns(node, flow, nodeTurns[node]);
		if (wayLive.Length != 0)
		{
			// At the window's edge the cars from streets outside it start here;
			// nothing starts onto streets outside it.
			int[] leaving = Net.NodeOut[node];
			var start = rows[^1];
			int[] entering = Net.NodeIn[node];
			for (int row = 0; row < entering.Length; row++)
				if (!Live(entering[row]))
					for (int c = 0; c < leaving.Length; c++) start[c] += rows[row][c];
			for (int c = 0; c < leaving.Length; c++)
				if (!Live(leaving[c])) start[c] = 0f;
			start[leaving.Length] = 0f;
		}
		return rows;
	}

	float Storage(int way)
	{
		float result = 0f;
		foreach (var lane in Net.WayTracks[way]) result += MathF.Floor(lane.Length / SpacingM) + 1f;
		return result;
	}

	/// A queue longer than its street stands in the streets feeding it.
	void SpillQueues()
	{
		if (queue.Length != rawQueue.Length) queue = new float[rawQueue.Length];
		Array.Copy(rawQueue, queue, rawQueue.Length);
		var open = spillOpen;
		open.Clear();
		for (int way = 0; way < queue.Length; way++)
			if (queue[way] > 0.5f) open.Enqueue(way);
		int steps = 0;
		while (open.Count > 0 && steps < 400)
		{
			steps++;
			int way = open.Dequeue();
			float room = Storage(way);
			float excess = queue[way] - room;
			if (excess < 0.5f) continue;
			queue[way] = room;
			int node = Net.WayFrom[way];
			var rows = nodeTurns[node];
			if (rows == null) continue;
			int column = Array.IndexOf(Net.NodeOut[node], way);
			float feeding = 0f;
			for (int row = 0; row < rows.Length - 1; row++) feeding += rows[row][column];
			if (feeding <= 0f) continue;
			for (int row = 0; row < rows.Length - 1; row++)
			{
				float share = excess * rows[row][column] / feeding;
				if (share > 0.5f)
				{
					int upstream = Net.NodeIn[node][row];
					queue[upstream] += share;
					open.Enqueue(upstream);
				}
			}
		}
	}

	/// Cars on a way: driving along it or waiting at its end, and its queue.
	public float Expected(int way)
	{
		if ((flow[way] <= 0f && queue[way] <= 0f) || !Live(way)) return 0f;
		float seconds = Net.WayLength[way] / Net.WaySpeed[way] + WaitAt(way);
		return Math.Min(Storage(way), flow[way] / 3600f * seconds + queue[way]);
	}

	public float ExpectedTotal()
	{
		float result = 0f;
		if (Net == null) return result;
		for (int way = 0; way < Net.Ways; way++) result += Expected(way);
		return result;
	}

	/// Seconds the cars through a junction wait there on average; -1 without any.
	public float NodeWait(int node)
	{
		float cars = 0f, seconds = 0f;
		foreach (int way in Net.NodeIn[node])
		{
			cars += flow[way];
			seconds += flow[way] * WaitAt(way);
		}
		return cars > 0f ? seconds / cars : -1f;
	}

	float WaitAt(int way)
	{
		float traffic = 0f;
		foreach (int rival in Net.Rivals(way)) traffic += flow[rival];
		return Net.WaitSeconds(Net.WayControl[way], Net.WayPhase[way], traffic);
	}

	/// Cars on streets outside the window go where nobody sees them.
	void DropOutside()
	{
		if (wayLive.Length == 0) return;
		foreach (var lane in Active)
		{
			if (Live(lane.Way) || Seen(lane)) continue;
			for (int at = lane.Cars.Count - 1; at >= 0; at--)
			{
				int id = lane.Cars[at];
				if (CarRide[id] < 0 && carMove[id] == 0 && carSpot[id] == null) RemoveCar(lane, id);
			}
		}
	}

	/// Flows keep the counts right by themselves; this catches up when the clock
	/// outruns the cars (fast game speeds, a jump in time) and fills queues.
	// CorrectCounts' buffers, reused: it runs on every reading.
	float[] countTargets = Array.Empty<float>();
	readonly List<(int way, float sum)> countMissing = new();
	readonly List<int> countSurplus = new();

	void CorrectCounts(bool everything)
	{
		int ways = Net.Ways;
		if (countTargets.Length != ways) countTargets = new float[ways];
		var targets = countTargets;
		float total = 0f;
		for (int way = 0; way < ways; way++)
		{
			targets[way] = Expected(way);
			total += targets[way];
		}
		float scale = Math.Min(1f, MaxCars / Math.Max(1f, total));
		var missing = countMissing;
		missing.Clear();
		float missingSum = 0f;
		var surplus = countSurplus;
		surplus.Clear();
		float freeTotal = 0f;
		int freeCount = 0;
		for (int way = 0; way < ways; way++)
		{
			float target = targets[way] * scale;
			if (everything)
			{
				int n = queue[way] < 0.5f ? Random.Poisson(target) : (int)MathF.Round(target);
				for (int car = 0; car < n; car++) Place(way, queue[way] >= 0.5f);
				continue;
			}
			if (queue[way] >= 0.5f)
			{
				int n = Math.Min(6, (int)MathF.Round(target) - wayCount[way]);
				for (int car = 0; car < n; car++) Place(way, true);
				continue;
			}
			freeTotal += target;
			freeCount += wayCount[way];
			if (target > wayCount[way])
			{
				missingSum += target - wayCount[way];
				missing.Add((way, missingSum));
			}
			// Half a car over is surplus: in the evening the extra cars are spread
			// one to a quiet street (0.3 expected), none of them "one too many".
			else if (wayCount[way] >= target + 0.5f) surplus.Add(way);
		}
		if (everything) return;
		float slack = 2f * MathF.Sqrt(freeTotal) + 1f;
		float error = freeTotal - freeCount;
		// Half the error each RefreshSeconds of the streets' time; all of it
		// where longer went by (a busy frame, fast streets).
		float gain = Math.Clamp(0.5f * sinceCorrection / RefreshSeconds, 0.5f, 1f);
		sinceCorrection = 0f;
		overfull = error < -slack;
		if (error > slack && missingSum > 0f)
		{
			int n = (int)MathF.Ceiling((error - slack) * gain);
			for (int car = 0; car < n; car++)
			{
				float pick = Random.RandF() * missingSum;
				int lo = 0, hi = missing.Count - 1;
				while (lo < hi)
				{
					int mid = (lo + hi) / 2;
					if (missing[mid].sum < pick) lo = mid + 1; else hi = mid;
				}
				Place(missing[lo].way, false);
			}
		}
		else if (error < -slack)
		{
			Random.Shuffle(surplus);
			// Streets out of sight first: a car taken off there just goes.
			var ordered = new List<int>();
			var seen = new List<int>();
			foreach (int way in surplus)
				if (Net.WayTracks[way].Length == 0 || !Seen(Net.WayTracks[way][0])) ordered.Add(way); else seen.Add(way);
			ordered.AddRange(seen);
			int toGo = (int)MathF.Ceiling((-error - slack) * gain);
			// Far too many (places filling up in the evening): cars with no
			// place in reach fade even in sight, rather than circle and jam.
			bool farTooMany = -error > 3f * slack;
			var taken = new HashSet<int>();
			var off = new Dictionary<int, int>();
			var list = ordered;
			while (toGo > 0 && list.Count > 0)
			{
				var kept = new List<int>();
				foreach (int way in list)
				{
					if (toGo <= 0) break;
					off.TryGetValue(way, out int gone);
					if (wayCount[way] - gone < targets[way] * scale + 0.5f) continue;
					bool sent = false;
					foreach (var lane in Net.WayTracks[way])
					{
						// The car furthest back that is just driving along.
						for (int at = lane.Cars.Count - 1; at >= 0; at--)
						{
							int last = lane.Cars[at];
							if (taken.Contains(last) || CarRide[last] >= 0 || carMove[last] != 0 || carSpot[last] != null || CarLeaving[last] != 0 || CarDecided[last] == 1) continue;
							if (!PullIn(last, lane))
							{
								if (farTooMany) CarLeaving[last] = 1;
								else GiveUp(last, lane);
							}
							else
							{
								CarNext[last] = null;
								CarDecided[last] = 1;
							}
							taken.Add(last);
							sent = true;
							break;
						}
						if (sent) break;
					}
					if (sent)
					{
						toGo--;
						off[way] = gone + 1;
						kept.Add(way);
					}
				}
				list = kept;
			}
		}
	}

	// --- Cars ---------------------------------------------------------------------------

	public void Activate(Lane lane)
	{
		if (lane.Active) return;
		lane.Active = true;
		Active.Add(lane);
	}

	void Grow()
	{
		int size = capacity * 2;
		Array.Resize(ref CarTrack, size);
		Array.Resize(ref CarNext, size);
		Array.Resize(ref CarDecided, size);
		Array.Resize(ref CarS, size);
		Array.Resize(ref CarSpeed, size);
		Array.Resize(ref carPace, size);
		Array.Resize(ref CarSize, size);
		Array.Resize(ref CarLeaving, size);
		Array.Resize(ref CarWait, size);
		Array.Resize(ref CarGo, size);
		Array.Resize(ref CarHalted, size);
		Array.Resize(ref carColor, size);
		Array.Resize(ref CarTail, size);
		Array.Resize(ref carPlan, size);
		Array.Resize(ref CarRide, size);
		Array.Resize(ref carMove, size);
		Array.Resize(ref carAnchor, size);
		Array.Resize(ref carSpan, size);
		Array.Resize(ref carOffset, size);
		Array.Resize(ref carFacing, size);
		Array.Resize(ref carSpot, size);
		Array.Resize(ref carRoute, size);
		Array.Resize(ref carWas, size);
		Array.Resize(ref carDrawn, size);
		Array.Resize(ref carWay, size);
		capacity = size;
	}

	/// An id for a car, bus, tram or cyclist.
	public int TakeId()
	{
		int id;
		if (freeIds.Count > 0) id = freeIds.Pop();
		else
		{
			if (used == capacity) Grow();
			id = used++;
		}
		carDrawn[id] = -1; // no streak from where the last car of this number was
		CarTrack[id] = null;
		CarNext[id] = null;
		CarDecided[id] = 0;
		CarS[id] = 0f;
		CarSpeed[id] = 0f;
		CarWait[id] = 0f;
		CarGo[id] = 0;
		CarHalted[id] = -1f;
		CarRide[id] = -1;
		carMove[id] = 0;
		carSpot[id] = null;
		carRoute[id]?.Clear();
		CarLeaving[id] = 0;
		CarSize[id] = 1f;
		CarTail[id] = 1f;
		carPlan[id] = -1;
		return id;
	}

	public void FreeId(int id)
	{
		CarNext[id] = null;
		CarTrack[id] = null;
		freeIds.Push(id);
	}

	int NewCar(Lane lane, float s, float speed, int at)
	{
		int id = TakeId();
		CarTrack[id] = lane;
		CarS[id] = s;
		CarSpeed[id] = speed;
		carPace[id] = Random.Range(0.92f, 1.08f);
		CarSize[id] = Fresh ? 0f : 1f;
		carColor[id] = Random.Below(Colors);
		CarTail[id] = SpacingM - CloseM;
		lane.Cars.Insert(at, id);
		wayCount[lane.Way]++;
		Count++;
		Activate(lane);
		return id;
	}

	/// A bus or tram: a long car the counts leave out.
	public int AddRide(Lane lane, float s, int at, int number, float tail)
	{
		int id = NewCar(lane, s, 0f, at);
		CarRide[id] = number;
		CarTail[id] = tail;
		carPace[id] = 0.92f;
		wayCount[lane.Way]--;
		Count--;
		return id;
	}

	public void RemoveRide(Lane lane, int id)
	{
		RemoveCar(lane, id);
		wayCount[lane.Way]++;
		Count++;
	}

	/// How far behind a car's place the next one stands.
	public float Room(int id) => CarTail[id] + CloseM;

	public void RemoveCar(Lane lane, int id)
	{
		if (carSpot[id] != null && parking) Host(Calls.Release, carSpot[id]);
		carSpot[id] = null;
		carRoute[id]?.Clear();
		lane.Cars.Remove(id);
		wayCount[lane.Way]--;
		CarTrack[id] = null;
		CarNext[id] = null;
		freeIds.Push(id);
		Count--;
	}

	/// Where among a lane's cars (furthest along first) a car at `s` goes.
	int SlotAt(Lane lane, float s)
	{
		int at = 0;
		while (at < lane.Cars.Count && CarS[lane.Cars[at]] > s) at++;
		return at;
	}

	/// Put a car on a street: at the back of its queue, or anywhere there is room.
	void Place(int way, bool standing)
	{
		if (Count >= MaxCars) return;
		var lanes = Net.WayTracks[way];
		if (lanes.Length == 0) return;
		var lane = lanes[Random.Below(lanes.Length)];
		if (parking && !Fresh && Seen(lane)) return; // no car out of nothing in sight
		if (standing)
		{
			foreach (var other in lanes)
				if (other.Cars.Count < lane.Cars.Count) lane = other;
			float s = lane.Length - Net.WayStop[way];
			int at = 0;
			// Behind the cars standing in line, ahead of any still arriving.
			s -= Fleet.TailOn(lane);
			while (at < lane.Cars.Count && CarS[lane.Cars[at]] > s - SpacingM)
			{
				s = CarS[lane.Cars[at]] - Room(lane.Cars[at]);
				at++;
			}
			if (s >= 0f && !Zoned(lane, s)) PlanEnd(NewCar(lane, s, 0f, at), lane);
			return;
		}
		for (int attempt = 0; attempt < 4; attempt++)
		{
			float s = Random.RandF() * Math.Max(0f, lane.Length - Net.WayStop[way]);
			int at = SlotAt(lane, s);
			if (Zoned(lane, s)) continue;
			if ((at == 0 || CarS[lane.Cars[at - 1]] - s > Room(lane.Cars[at - 1])) && (at == lane.Cars.Count || s - CarS[lane.Cars[at]] > SpacingM))
			{
				PlanEnd(NewCar(lane, s, Net.WaySpeed[way] * 0.9f, at), lane);
				return;
			}
		}
	}

	/// New trips where junctions send out more cars than reach them.
	void StartTrips(float delta)
	{
		// While cars are being sent off (the evening), new ones would only pull
		// out to park again.
		if (startsTotal <= 0f || delta <= 0f || overfull) return;
		int n = Random.Poisson(startsTotal * delta);
		for (int car = 0; car < n; car++)
		{
			if (Count >= MaxCars) return;
			float pick = Random.RandF() * startsTotal;
			for (int node = 0; node < nodeStarts.Length; node++)
			{
				pick -= nodeStarts[node];
				if (pick > 0f || nodeStarts[node] <= 0f) continue;
				int way = PickWay(node, nodeTurns[node].Length - 1);
				if (way >= 0 && parking && PullOut(way)) break;
				if (way >= 0 && Net.WayTracks[way].Length > 0)
				{
					var lanes = Net.WayTracks[way];
					var lane = lanes[Random.Below(lanes.Length)];
					float s = Math.Min(StartM, lane.Length * 0.3f);
					if (parking && Seen(lane)) break; // in sight, trips start only from parked cars
					if ((lane.Cars.Count == 0 || CarS[lane.Cars[^1]] > s + Room(lane.Cars[^1])) && !Zoned(lane, s))
						PlanEnd(NewCar(lane, s, 1f, lane.Cars.Count), lane);
				}
				break;
			}
		}
	}

	/// A way out of a junction by its turn shares; -1 ends the trip.
	public int PickWay(int node, int row)
	{
		var rows = nodeTurns[node];
		int[] leaving = Net.NodeOut[node];
		if (rows == null || row < 0 || row >= rows.Length) return -1;
		var values = rows[row];
		float total = 0f;
		foreach (float v in values) total += v;
		if (total <= 0f)
		{
			// No cars are simulated here any more: carry on along any street with
			// traffic, or end the trip.
			int from = row < Net.NodeIn[node].Length ? Net.NodeIn[node][row] : -2;
			foreach (int way in leaving)
				if (flow[way] > 0f && way / 2 != from / 2) return way;
			return -1;
		}
		float pick = Random.RandF() * total;
		for (int c = 0; c < leaving.Length; c++)
		{
			pick -= values[c];
			if (pick < 0f) return leaving[c];
		}
		return -1;
	}

	public bool TurnsKnown(int node) => nodeTurns[node] != null;

	// --- Sight --------------------------------------------------------------------------

	bool Sees(Vector3 at)
	{
		if (ortho ? orthoSize >= SeenTopViewM : at.DistanceTo(eye) >= SeenWithinM) return false;
		foreach (var plane in planes)
			if (plane.IsPointOver(at)) return false;
		return true;
	}

	/// Whether any of a lane is in view: out of it trips start and end where
	/// they are, and nobody sees them come or go.
	public bool Seen(Lane lane)
	{
		if (!hasCamera) return true;
		var p = lane.Points;
		return Sees(new Vector3(p[0].X, RoadHeight, p[0].Y)) || Sees(new Vector3(p[p.Length / 2].X, RoadHeight, p[p.Length / 2].Y)) || Sees(new Vector3(p[^1].X, RoadHeight, p[^1].Y));
	}

	/// Whether a new car at `s` would stand in a stretch a tram holds.
	public bool Zoned(Lane lane, float s) => lane.ZoneOwner >= 0 && s > lane.Zone.X - ZoneM - 5f && s < lane.Zone.Y + ZoneM + 5f && Fleet.ZoneOf(lane) != null;

	// --- For tests and tools ------------------------------------------------------------

	public float FlowOf(int way) => flow[way];
	public float QueueOf(int way) => queue[way];
	public int WayCount(int way) => wayCount[way];
	public float StorageOf(int way) => Storage(way);
	public int IdsUsed() => used;
	public bool IsCar(int id) => id < used && CarTrack[id] != null;
}
