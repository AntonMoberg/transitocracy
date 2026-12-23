using System;
using System.Collections.Generic;
using Godot;

namespace Transitocracy.Traffic;

/// A stretch people walk along, between two corners (Footways.Walk).
public sealed class Walk
{
	public Vector2[] Points;
	public float[] Stations;
	public float Length;
	public int CornerA = -1, CornerB = -1; // at its first and last point
	public string Key = "";
	public int Way = -1; // a sidewalk: the way it is on the right of; a crosswalk: -1
	public int District = -1;
	public float Weight;
	/// Crosswalks: the junction, and the ways into and out of it they lie across.
	public int Node = -1;
	public int[] WaysIn = Array.Empty<int>();
	public int[] WaysOut = Array.Empty<int>();
	public float[] Exits = Array.Empty<float>(); // by way out: how far along its lanes
	public readonly List<int> People = new();
	public float Claimed = -100f; // when someone last waited for cars to let them cross
	public float Emptied = -100f;
}

/// The sidewalks and crosswalks (Footways).
public sealed class Footpaths
{
	public Walk[] Walks = Array.Empty<Walk>();
	public List<Walk>[] CornerWalks = Array.Empty<List<Walk>>();
	public readonly Dictionary<int, Walk> Crossings = new(); // way -> crosswalk at its end; -1 - way -> at its start

	public static Footpaths From(Godot.Collections.Dictionary data)
	{
		var result = new Footpaths();
		var points = data["walk_points"].AsVector2Array();
		var starts = data["walk_start"].AsInt32Array();
		var corners = data["walk_corners"].AsInt32Array();
		var ways = data["walk_way"].AsInt32Array();
		var districts = data["walk_district"].AsInt32Array();
		var nodes = data["walk_node"].AsInt32Array();
		var weights = data["walk_weight"].AsFloat32Array();
		var keys = data["walk_key"].AsStringArray();
		var waysIn = data["walk_ways_in"].AsGodotArray();
		var waysOut = data["walk_ways_out"].AsGodotArray();
		var exits = data["walk_exits"].AsGodotArray();
		int count = ways.Length;
		result.Walks = new Walk[count];
		for (int i = 0; i < count; i++)
		{
			var line = points[starts[i]..starts[i + 1]];
			var stations = Geo.StationsOf(line);
			result.Walks[i] = new Walk
			{
				Points = line,
				Stations = stations,
				Length = stations[^1],
				CornerA = corners[i * 2],
				CornerB = corners[i * 2 + 1],
				Key = keys[i],
				Way = ways[i],
				District = districts[i],
				Node = nodes[i],
				Weight = weights[i],
				WaysIn = waysIn[i].AsInt32Array(),
				WaysOut = waysOut[i].AsInt32Array(),
				Exits = exits[i].AsFloat32Array(),
			};
		}
		var cornerWalks = data["corner_walks"].AsGodotArray();
		result.CornerWalks = new List<Walk>[cornerWalks.Count];
		for (int c = 0; c < cornerWalks.Count; c++)
		{
			var list = new List<Walk>();
			foreach (int index in cornerWalks[c].AsInt32Array()) list.Add(result.Walks[index]);
			result.CornerWalks[c] = list;
		}
		var crossings = data["crossings"].AsGodotDictionary();
		foreach (var pair in crossings) result.Crossings[pair.Key.AsInt32()] = result.Walks[pair.Value.AsInt32()];
		return result;
	}
}

/// People walking (PeopleLayer): as many as the simulation has out at this
/// hour, on the traffic's clock. They step out of a door, wander along the
/// sidewalks, mostly straight on, and go in again; each district keeps the
/// number it should have. They cross with the light, or once no car is
/// coming; where cars need not stop for them they wait for a gap, and after
/// a while cars let them over. Cars never drive at anyone on a crosswalk.
public sealed class Walkers
{
	const int MaxPeople = 3000;
	static readonly Vector2 Speed = new(1.15f, 1.6f), Stay = new(90f, 420f);
	const float CrossingPace = 1.75f, LongWaitSeconds = 45f, FadeSeconds = 0.6f, PatienceSeconds = 5f, CrossPauseSeconds = 6f;
	const float Height = 0.18f, Size = 1.12f, Stride = 4.2f;
	public static readonly Color[] Clothes =
	{
		new("3b4a5e"), new("7c8b99"), new("b4463c"), new("e0d8c8"), new("4f7358"),
		new("d39a3c"), new("26292e"), new("8f5f7f"), new("5d8fb8"), new("f1efe9"),
	};

	readonly TrafficCore layer;
	public Footpaths Ways;
	public bool ReadyToWalk;
	public bool Visible;
	public float[] Targets = Array.Empty<float>(); // by district
	int[] counts = Array.Empty<int>();
	(List<Walk> walks, List<float> sums)[] byDistrict = Array.Empty<(List<Walk>, List<float>)>();
	Walk[] place = new Walk[64];
	float[] s = new float[64];
	bool[] forward = new bool[64];
	float[] speed = new float[64], stay = new float[64], waited = new float[64], phase = new float[64], size = new float[64];
	Walk[] next = new Walk[64];
	Vector2[] offset = new Vector2[64], shownAt = new Vector2[64], heading = new Vector2[64];
	int[] clothes = new int[64];
	int used;
	readonly Stack<int> freeIds = new();
	public int Count;
	float recount;
	readonly Rng random = new(7);
	public MultiMesh Mesh;
	float[] buffer = Array.Empty<float>();

	public Walkers(TrafficCore layer) => this.layer = layer;

	/// Other streets; people whose sidewalk is still there walk on.
	public void SetWays(Footpaths ways, int districts)
	{
		var known = new Dictionary<string, Walk>();
		if (ways != null)
			foreach (var walk in ways.Walks)
				if (walk.Way >= 0) known[walk.Key] = walk;
		for (int id = 0; id < used; id++)
		{
			if (place[id] == null) continue;
			Walk walk = null;
			if (place[id].Way >= 0) known.TryGetValue(place[id].Key, out walk);
			if (walk == null || Math.Abs(walk.Length - place[id].Length) > 2f)
			{
				Drop(id);
				continue;
			}
			place[id] = walk;
			next[id] = null;
			walk.People.Add(id);
		}
		Ways = ways;
		ReadyToWalk = ways != null;
		counts = new int[districts];
		byDistrict = new (List<Walk>, List<float>)[districts];
		for (int d = 0; d < districts; d++) byDistrict[d] = (new List<Walk>(), new List<float>());
		if (ways == null) return;
		foreach (var walk in ways.Walks)
		{
			if (walk.Weight > 0f && walk.District >= 0 && walk.District < districts)
			{
				var entry = byDistrict[walk.District];
				entry.walks.Add(walk);
				entry.sums.Add(walk.Weight + (entry.sums.Count > 0 ? entry.sums[^1] : 0f));
			}
			if (walk.District >= 0 && walk.District < districts) counts[walk.District] += walk.People.Count;
		}
	}

	public void Clear()
	{
		for (int id = 0; id < used; id++)
		{
			if (place[id] == null) continue;
			place[id].People.Clear();
			place[id] = null;
			next[id] = null;
			freeIds.Push(id);
		}
		if (Ways != null)
			foreach (var walk in Ways.Walks) walk.Claimed = -100f;
		Array.Clear(counts);
		Count = 0;
	}

	/// `delta` seconds on the streets.
	public void Step(float delta)
	{
		if (!ReadyToWalk) return;
		recount -= delta;
		if (recount <= 0f)
		{
			recount = 1f;
			Correct();
		}
		for (int id = 0; id < used; id++)
		{
			var walk = place[id];
			if (walk == null) continue;
			stay[id] -= delta;
			bool leaving = stay[id] <= 0f && walk.Way >= 0;
			size[id] = Math.Clamp(size[id] + (leaving ? -delta : delta) / FadeSeconds, 0f, 1f);
			if (leaving)
			{
				if (size[id] <= 0f)
				{
					walk.People.Remove(id);
					Drop(id);
				}
				continue;
			}
			float left = forward[id] ? walk.Length - s[id] : s[id];
			float going = (walk.Node < 0 ? speed[id] : Math.Max(speed[id], CrossingPace)) * delta;
			if (going >= left)
			{
				next[id] ??= Choose(walk, id);
				var on = next[id];
				if (on.Way < 0 && !MayCross(on, id, delta))
				{
					s[id] = forward[id] ? walk.Length : 0f;
					phase[id] = 0f; // feet together
					if (waited[id] > LongWaitSeconds)
					{
						waited[id] = 0f;
						next[id] = null;
					}
					continue;
				}
				int corner = forward[id] ? walk.CornerB : walk.CornerA;
				walk.People.Remove(id);
				if (walk.Node >= 0 && walk.People.Count == 0) walk.Emptied = layer.Now;
				on.People.Add(id);
				if (walk.District != on.District)
				{
					if (walk.District >= 0 && walk.District < counts.Length) counts[walk.District]--;
					if (on.District >= 0 && on.District < counts.Length) counts[on.District]++;
				}
				place[id] = on;
				next[id] = null;
				waited[id] = 0f;
				forward[id] = on.CornerA == corner && (walk != on || !forward[id]);
				s[id] = forward[id] ? going - left : on.Length - (going - left);
			}
			else s[id] += forward[id] ? going : -going;
			phase[id] += going * Stride;
		}
	}

	/// Where someone goes at a corner: mostly straight on, along streets with
	/// buildings, back only where there is nothing else.
	Walk Choose(Walk walk, int id)
	{
		int corner = forward[id] ? walk.CornerB : walk.CornerA;
		var points = walk.Points;
		Vector2 wayIn = forward[id] ? (points[^1] - points[^2]).Normalized() : (points[0] - points[1]).Normalized();
		float total = 0f;
		var options = new List<(Walk, float)>();
		if (corner < 0 || corner >= Ways.CornerWalks.Length) return walk;
		foreach (var other in Ways.CornerWalks[corner])
		{
			if (other == walk) continue;
			Vector2 outward = other.CornerA == corner ? (other.Points[^1] - other.Points[0]).Normalized() : (other.Points[0] - other.Points[^1]).Normalized();
			float value;
			if (other.Way >= 0 && other.Weight > 0f) value = 1f;
			else if (other.Way < 0) value = walk.Way >= 0 ? 0.8f : 0.1f; // not all the way round
			else value = 0.02f;
			value *= 0.35f + 1.65f * Math.Max(0f, wayIn.Dot(outward));
			total += value;
			options.Add((other, value));
		}
		float pick = random.RandF() * total;
		foreach (var (option, value) in options)
		{
			pick -= value;
			if (pick <= 0f) return option;
		}
		return walk;
	}

	// --- Crossing -----------------------------------------------------------------------

	/// Whether someone waiting at a crosswalk can walk now.
	bool MayCross(Walk walk, int id, float delta)
	{
		waited[id] += delta;
		var net = layer.Net;
		float now = layer.Now;
		float time = (walk.Length - 1.5f) / Math.Max(speed[id], CrossingPace);
		bool free = false; // cars there need not stop by themselves
		bool mayClaim = walk.People.Count == 0 && now - walk.Emptied > CrossPauseSeconds;
		foreach (int way in walk.WaysIn)
		{
			switch (net.WayControl[way])
			{
				case Net.Light:
					if (net.LightAt(way, now) != 0 || net.LightAt(way, now + time) != 0) return false;
					// Cars turning into the street let those go who are there as the
					// light changes; after that people wait for a gap.
					mayClaim = net.LightAt(way, now - 6f) != 0;
					break;
				case Net.Free:
				case Net.GiveWay:
					free = true;
					break;
			}
		}
		if (free) mayClaim = mayClaim && waited[id] > PatienceSeconds;
		if (mayClaim || (now - walk.Claimed < 1f && !free)) walk.Claimed = now;
		return Clear(walk, time, now - walk.Claimed < 1f);
	}

	/// No car on the crosswalk or about to be. `claimed`: cars that can stop will.
	bool Clear(Walk walk, float time, bool claimed)
	{
		var net = layer.Net;
		var fleet = layer.Fleet;
		foreach (int way in walk.WaysIn)
		{
			foreach (var lane in net.WayTracks[way])
			{
				if (fleet.TailOn(lane) > 0f) return false;
				float stop = lane.Length - net.WayStop[way];
				foreach (int car in lane.Cars)
				{
					float left = stop - layer.CarS[car];
					if (layer.CarGo[car] == 1 || left < -0.5f) return false;
					float pace = layer.CarSpeed[car];
					if ((net.WayControl[way] == Net.Free || net.WayControl[way] == Net.GiveWay) && pace > 1f && left < pace * time)
						if (!claimed || left < pace * pace / (2f * TrafficCore.ComfortBraking) + pace * 0.5f + 1f) return false;
				}
				foreach (int bike in lane.Bikes)
					if (layer.CarGo[bike] == 1) return false;
			}
		}
		if (walk.Node >= 0)
			foreach (var curve in net.NodeCurves[walk.Node])
				if (Array.IndexOf(walk.WaysIn, curve.Source.Way) >= 0 || Array.IndexOf(walk.WaysOut, curve.Target.Way) >= 0)
					if (curve.Cars.Count > 0 || curve.Bikes.Count > 0 || fleet.TailOn(curve) > 0f) return false;
		for (int index = 0; index < walk.WaysOut.Length; index++)
			foreach (var lane in net.WayTracks[walk.WaysOut[index]])
				if (lane.Cars.Count > 0 && layer.CarS[lane.Cars[^1]] - layer.CarTail[lane.Cars[^1]] < walk.Exits[index] + 2f) return false;
		// Whoever was told to go but is still on the far side of the junction.
		if (walk.Node >= 0)
			foreach (int way in net.NodeIn[walk.Node])
			{
				if (Array.IndexOf(walk.WaysIn, way) >= 0) continue;
				foreach (var lane in net.WayTracks[way])
				{
					if (lane.Cars.Count > 0 && GoingOut(lane.Cars[0], walk)) return false;
					foreach (int bike in lane.Bikes)
						if (GoingOut(bike, walk)) return false;
				}
			}
		return true;
	}

	bool GoingOut(int car, Walk walk) => layer.CarGo[car] == 1 && layer.CarNext[car] != null && Array.IndexOf(walk.WaysOut, layer.CarNext[car].Target.Way) >= 0;

	/// Whether people on a crosswalk, or just stepping onto it, are in the way of
	/// a car taking `curve`. `tooLate`: it cannot stop any more for those who
	/// only want to cross.
	public bool Blocks(Lane curve, bool tooLate = false)
	{
		if (!ReadyToWalk || !Visible) return false;
		// A car from standing takes a while to reach the far one.
		for (int end = 0; end < 2; end++)
		{
			int key = end == 0 ? curve.Source.Way : -1 - curve.Target.Way;
			Vector2 point = end == 0 ? curve.Source.Points[^1] : curve.Target.Points[0];
			float seconds = end == 0 ? 3f : 3f + (curve.Length + 6f) / 5f;
			if (!Ways.Crossings.TryGetValue(key, out var walk)) continue;
			if (layer.Now - walk.Claimed < 0.5f && !(end == 0 && tooLate)) return true;
			if (walk.People.Count == 0 || walk.Points.Length < 3) continue;
			Vector2 along = (walk.Points[2] - walk.Points[1]).Normalized();
			float lane = walk.Points[0].DistanceTo(walk.Points[1]) + (point - walk.Points[1]).Dot(along);
			foreach (int id in walk.People)
			{
				// From a step behind them to where they are when it gets there.
				float ahead = Math.Max(speed[id], CrossingPace) * seconds + 1.2f;
				float from = s[id] - (forward[id] ? 1.2f : ahead);
				float to = s[id] + (forward[id] ? ahead : 1.2f);
				if (lane + 1.4f > from && lane - 1.4f < to) return true;
			}
		}
		return false;
	}

	/// Whether people are on the crosswalk a way ends at, or about to be.
	public bool Before(int way)
	{
		if (!ReadyToWalk || !Visible) return false;
		return Ways.Crossings.TryGetValue(way, out var walk) && (walk.People.Count > 0 || layer.Now - walk.Claimed < 0.5f);
	}

	// --- Numbers ------------------------------------------------------------------------

	void Correct()
	{
		float total = 0f;
		foreach (float value in Targets) total += value;
		float share = Math.Min(1f, MaxPeople / Math.Max(1f, total));
		for (int district = 0; district < Math.Min(Targets.Length, byDistrict.Length); district++)
		{
			float missing = Targets[district] * share - counts[district];
			var entry = byDistrict[district];
			if (missing >= 0.5f && entry.walks.Count > 0)
			{
				// All at once in an empty town, else a few at a time.
				int many = (int)MathF.Round(missing);
				if (Count > total * share * 0.5f) many = Math.Min(many, 1 + (int)MathF.Round(missing * 0.1f));
				for (int person = 0; person < many; person++) Add(district);
			}
			else if (missing < -1f - Targets[district] * share * 0.1f)
			{
				int surplus = (int)MathF.Ceiling(-missing * 0.1f);
				for (int id = 0; id < used && surplus > 0; id++)
					if (place[id] != null && place[id].District == district && stay[id] > 1f && random.RandF() < 0.15f)
					{
						stay[id] = 0f;
						surplus--;
					}
			}
		}
	}

	void Grow()
	{
		int size2 = place.Length * 2;
		Array.Resize(ref place, size2);
		Array.Resize(ref s, size2);
		Array.Resize(ref forward, size2);
		Array.Resize(ref speed, size2);
		Array.Resize(ref stay, size2);
		Array.Resize(ref waited, size2);
		Array.Resize(ref phase, size2);
		Array.Resize(ref size, size2);
		Array.Resize(ref next, size2);
		Array.Resize(ref offset, size2);
		Array.Resize(ref shownAt, size2);
		Array.Resize(ref heading, size2);
		Array.Resize(ref clothes, size2);
	}

	void Add(int district)
	{
		var entry = byDistrict[district];
		float pick = random.RandF() * entry.sums[^1];
		int index = entry.sums.BinarySearch(pick);
		if (index < 0) index = ~index;
		var walk = entry.walks[Math.Min(entry.walks.Count - 1, index)];
		int id;
		if (freeIds.Count > 0) id = freeIds.Pop();
		else
		{
			if (used == place.Length) Grow();
			id = used++;
		}
		place[id] = walk;
		next[id] = null;
		s[id] = random.RandF() * walk.Length;
		forward[id] = random.Below(2) == 1;
		speed[id] = random.Range(Speed.X, Speed.Y);
		stay[id] = random.Range(Stay.X, Stay.Y);
		waited[id] = 0f;
		phase[id] = random.RandF() * MathF.Tau;
		size[id] = 0f;
		clothes[id] = random.Below(Clothes.Length);
		offset[id] = Vector2.FromAngle(random.RandF() * MathF.Tau) * random.Range(0.1f, 0.65f);
		shownAt[id] = Vector2.Inf;
		walk.People.Add(id);
		counts[district]++;
		Count++;
	}

	void Drop(int id)
	{
		int district = place[id].District;
		if (district >= 0 && district < counts.Length) counts[district]--;
		place[id] = null;
		next[id] = null;
		freeIds.Push(id);
		Count--;
	}

	// --- Drawing ------------------------------------------------------------------------

	public void Draw(float delta)
	{
		if (Mesh == null) return;
		if (Mesh.InstanceCount < Count)
		{
			Mesh.InstanceCount = Math.Max(256, (int)System.Numerics.BitOperations.RoundUpToPowerOf2((uint)Count));
		}
		if (buffer.Length != Mesh.InstanceCount * 16) buffer = new float[Mesh.InstanceCount * 16];
		float ease = 1f - MathF.Exp(-delta * 5f);
		int o = 0;
		for (int id = 0; id < used; id++)
		{
			var walk = place[id];
			if (walk == null || o + 16 > buffer.Length) continue;
			Vector2 at = Geo.Along(walk.Points, walk.Stations, s[id]) + offset[id];
			Vector2 before = shownAt[id];
			if (before == Vector2.Inf || before.DistanceSquaredTo(at) > 64f)
				heading[id] = (walk.Points[^1] - walk.Points[0]).Normalized() * (forward[id] ? 1f : -1f);
			else
			{
				// Round the corners smoothly.
				at = before.Lerp(at, ease);
				Vector2 moved = at - before;
				if (moved.LengthSquared() > 0.000004f) heading[id] = heading[id].Lerp(moved.Normalized(), Math.Min(1f, ease * 1.5f)).Normalized();
			}
			shownAt[id] = at;
			Vector2 along = heading[id] * size[id] * Size;
			var tint = Clothes[clothes[id]];
			buffer[o] = along.X; buffer[o + 1] = 0f; buffer[o + 2] = -along.Y; buffer[o + 3] = at.X;
			buffer[o + 4] = 0f; buffer[o + 5] = size[id] * Size; buffer[o + 6] = 0f; buffer[o + 7] = Height;
			buffer[o + 8] = along.Y; buffer[o + 9] = 0f; buffer[o + 10] = along.X; buffer[o + 11] = at.Y;
			buffer[o + 12] = tint.R; buffer[o + 13] = tint.G; buffer[o + 14] = tint.B; buffer[o + 15] = phase[id];
			o += 16;
		}
		if (o > 0) Mesh.Buffer = buffer;
		Mesh.VisibleInstanceCount = o / 16;
	}

	// For tests: someone's walk, place on it and direction.
	public int Used => used;
	public Walk PlaceOf(int id) => place[id];
	public float SOf(int id) => s[id];
	public bool ForwardOf(int id) => forward[id];
	public float WaitedOf(int id) => waited[id];
}
