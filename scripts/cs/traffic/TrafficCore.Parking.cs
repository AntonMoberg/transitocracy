using System;
using System.Collections.Generic;
using Godot;
using Transitocracy.Traffic;
using Spot = Godot.Collections.Dictionary;

/// A car driving in a parking lot, off the lanes: along its path into its
/// stall, or out to the lane (`Lane` at `Anchor`), where it waits for a gap.
sealed class Yard
{
	public Vector2[] Path;
	public float[] Stations;
	public float S, Speed, Back, WaitTime, Size = 1f;
	public int Color;
	public Spot Spot;
	public bool Out;
	public Lane Lane;
	public float Anchor;
	public Vector2? Hold; // the lane it swings across, held (from s, to s)
	public Vector2? HeadIn, HeadOut;
}

public partial class TrafficCore
{
	// The parking bridge to the layer (TrafficLayer's p_* methods) runs many
	// times a frame at speed. Its method names and keys are made once, and
	// what each call makes is disposed at once: a StringName, a string key or
	// a Variant holding a dictionary or array otherwise waits for a finalizer,
	// which the C# collector pays for in a stop of every thread.
	static class Keys
	{
		public static readonly Variant Arrive = "arrive";
		public static readonly Variant At = "at";
		public static readonly Variant Dir = "dir";
		public static readonly Variant Kind = "kind";
		public static readonly Variant Leave = "leave";
		public static readonly Variant Mouth = "mouth";
		public static readonly Variant Route = "route";
		public static readonly Variant S = "s";
	}

	static class Calls
	{
		public static readonly StringName FindNear = "p_find_near";
		public static readonly StringName IsDrive = "p_is_drive";
		public static readonly StringName MouthOn = "p_mouth_on";
		public static readonly StringName MouthReach = "p_mouth_reach";
		public static readonly StringName Need = "p_need";
		public static readonly StringName PathIn = "p_path_in";
		public static readonly StringName Put = "p_put";
		public static readonly StringName Release = "p_release";
		public static readonly StringName ReleaseAll = "p_release_all";
		public static readonly StringName Take = "p_take";
		public static readonly StringName Unreachable = "p_unreachable";
	}

	/// Calls the layer, then disposes `args`: pass values made for the call,
	/// never a Variant kept for later.
	Variant Host(StringName method, params Variant[] args)
	{
		var result = host.Call(method, args);
		foreach (var arg in args) arg.Dispose();
		return result;
	}

	Spot HostSpot(StringName method, params Variant[] args)
	{
		using var result = Host(method, args);
		return result.AsGodotDictionary();
	}

	Vector2[] HostVectors(StringName method, params Variant[] args)
	{
		using var result = Host(method, args);
		return result.AsVector2Array();
	}

	static Spot SpotOf(Variant value)
	{
		using (value) return value.AsGodotDictionary();
	}

	/// Mostly white, greys and black, as on real streets (TrafficLayer.COLORS).
	static readonly Color[] Palette13 =
	{
		new("f4f4f1"), new("f4f4f1"), new("d5d9dc"), new("d5d9dc"), new("8d969c"), new("8d969c"),
		new("3f474d"), new("3f474d"), new("3f474d"), new("b5483f"), new("3f6f9e"), new("5d7f63"), new("d8b25a"),
	};

	static Color Palette(int index) => Palette13[index];

	static int PaletteIndex(Color color)
	{
		for (int i = 0; i < Palette13.Length; i++)
			if (Palette13[i].IsEqualApprox(color)) return i;
		return -1;
	}

	Dictionary<Vector2I, List<int>> laneCells;
	float mouthReach = -1f;

	Spot FindNear(Lane lane, float from, float to, bool free) =>
		HostSpot(Calls.FindNear, lane.Way, lane.Index, from, to, free);

	/// Whether a car's trip ends along this lane, settled as it starts down it:
	/// if so it looks for a place from there, and with none in reach drives on.
	void PlanEnd(int id, Lane lane)
	{
		if (!parking || lane.IsCurve) return;
		if (carSpot[id] != null && carMove[id] == 0)
		{
			// Sent to park: beside its place now, or still on its way.
			if (carRoute[id] == null || carRoute[id].Count == 0) Arrive(id, lane);
			return;
		}
		int endNode = Net.WayTo[lane.Way];
		int row = Net.InRow(endNode, lane.Way);
		if (carPlan[id] == -1)
		{
			int wayOut = PickWay(endNode, row);
			carPlan[id] = wayOut >= 0 ? wayOut : -2;
		}
		if (carPlan[id] != -2) return;
		if (PullIn(id, lane))
		{
			CarDecided[id] = 1;
			return;
		}
		// Nowhere to park along here: drive on and look on the next street; in
		// sight it must (back the way it came, if nothing else).
		bool seen = Seen(lane);
		for (int attempt = 0; attempt < (seen ? 12 : 4); attempt++)
		{
			int wayOut = PickWay(endNode, row);
			if (wayOut >= 0 && (wayOut / 2 != lane.Way / 2 || attempt >= 8))
			{
				carPlan[id] = wayOut;
				return;
			}
		}
	}

	/// A car whose trip ends without a place: out of sight it fades away; in
	/// sight it drives on, to park further on or leave the view.
	void GiveUp(int id, Lane lane)
	{
		if (!parking || CarRide[id] >= 0 || !Seen(lane))
		{
			CarLeaving[id] = 1;
			return;
		}
		CarDecided[id] = 0;
		carPlan[id] = -1;
		CarGo[id] = 0;
	}

	/// Send a car to park where parked cars in sight are short of one, or take
	/// one away where there are too many.
	void ServeParking(float delta)
	{
		if (!parking) return;
		serveWait -= delta;
		if (serveWait > 0f) return;
		serveWait = ServeSeconds;
		var wanted = HostSpot(Calls.Need);
		if (wanted.ContainsKey(Keys.Arrive)) Deliver(SpotOf(wanted[Keys.Arrive]));
		// A car leaves its bay only while the streets want more cars: else it
		// would pull out only to be sent to park again (CorrectCounts).
		else if (wanted.ContainsKey(Keys.Leave) && !overfull)
		{
			var spot = SpotOf(wanted[Keys.Leave]);
			var lane = LaneFor(spot);
			if (lane.X >= 0f)
			{
				spot[Keys.S] = lane.Y;
				PullOutAt(Net.WayTracks[(int)lane.X][^1], spot);
			}
			else Host(Calls.Unreachable, spot);
		}
	}

	/// A trip that starts from a parked car by the kerbside lane of `way`.
	bool PullOut(int way)
	{
		if (Net.WayTracks[way].Length == 0) return false;
		var lane = Net.WayTracks[way][^1];
		if (!Seen(lane)) return false;
		var spot = FindNear(lane, PullClearM, lane.Length - Net.WayStop[way] - PullClearM, false);
		return spot.Count > 0 && PullOutAt(lane, spot);
	}

	/// A car pulls out of `spot` (at spot.s beside `lane`); false if there is
	/// no room on the lane there.
	bool PullOutAt(Lane lane, Spot spot)
	{
		float spotS = spot[Keys.S].AsSingle();
		int kind = spot[Keys.Kind].AsInt32();
		if (spot.ContainsKey(Keys.Route))
		{
			// Backing out of a stall, out by the lot's mouth; it joins the lane
			// there when there is a gap.
			bool drive = Host(Calls.IsDrive, spot[Keys.Route]).AsBool();
			if (drive && (spotS < DriveSwingM + HoldRearM || spotS + TurnM + DriveJunctionM > lane.Length - Net.WayStop[lane.Way] || !GapAt(lane, spotS - DriveSwingM)))
				return false; // a car is coming, or the junction is near: it waits
			var colour = Host(Calls.Take, spot).AsColor();
			var path = new List<Vector2>(HostVectors(Calls.PathIn, spot[Keys.Route], spot[Keys.Mouth], spot[Keys.At]));
			path.Reverse();
			float join = Math.Min(spotS + TurnM, lane.Length - Net.WayStop[lane.Way] - 1f);
			float back = path[0].DistanceTo(path[1]);
			if (drive)
			{
				// Off a house's drive: backed down it and round into the lane.
				path = BackedOut(spot[Keys.At].AsVector2(), path[1], lane.PointAt(spotS), lane.PointAt(spotS - DriveSwingM));
				back = 0f;
				for (int i = 1; i < path.Count; i++) back += path[i - 1].DistanceTo(path[i]);
			}
			path.Add(lane.PointAt(join));
			var points = drive ? path.ToArray() : KeepRight(path.ToArray());
			var yard = AddYard(points, 0f, Math.Max(0, PaletteIndex(colour)), null, true, back);
			yard.Lane = lane;
			yard.Anchor = join;
			if (drive)
			{
				// The lane it swings across is its own till it is on its way.
				yard.Hold = new Vector2(spotS - DriveSwingM - HoldRearM, join + 3f);
				AddHold(lane, yard.Hold.Value);
			}
			yard.HeadOut = (lane.PointAt(join + 1f) - lane.PointAt(join - 1f)).Normalized();
			TripsOut[kind]++;
			return true;
		}
		int at = SlotAt(lane, spotS);
		if (at > 0 && CarS[lane.Cars[at - 1]] - spotS < Room(lane.Cars[at - 1]) + 2f) return false;
		if (at < lane.Cars.Count)
		{
			int behind = lane.Cars[at];
			if (spotS - CarS[behind] < SpacingM + 4f + CarSpeed[behind] * 1.5f) return false;
		}
		if (Zoned(lane, spotS)) return false;
		var color = Host(Calls.Take, spot).AsColor();
		TripsOut[kind]++;
		int id = NewCar(lane, spotS, 0f, at);
		CarSize[id] = 1f;
		int index = PaletteIndex(color);
		if (index >= 0) carColor[id] = index;
		SetPull(id, lane, 1, spot);
		return true;
	}

	void AddHold(Lane lane, Vector2 hold)
	{
		if (!laneHolds.TryGetValue(lane, out var list)) laneHolds[lane] = list = new List<Vector2>();
		list.Add(hold);
	}

	/// A lot path with its inner points moved to the right of the way they are
	/// driven (its ends, on the lane and in the stall, stay).
	static Vector2[] KeepRight(Vector2[] path)
	{
		var result = (Vector2[])path.Clone();
		for (int i = 1; i < path.Length - 1; i++)
		{
			Vector2 before = (path[i] - path[i - 1]).Normalized();
			Vector2 after = (path[i + 1] - path[i]).Normalized();
			if (before == Vector2.Zero) before = after;
			if (after == Vector2.Zero || i == path.Length - 2) after = before; // the last leg turns into the stall
			var rightBefore = new Vector2(-before.Y, before.X);
			var rightAfter = new Vector2(-after.Y, after.X);
			Vector2 corner = rightBefore + rightAfter;
			float scale = 1f / Math.Max(0.5f, corner.Length() * 0.5f);
			result[i] = corner.Length() > 0.01f ? path[i] + corner.Normalized() * LotLaneM * scale : path[i] + rightBefore * LotLaneM;
		}
		return result;
	}

	/// Backing off a drive: from `at` down to its mouth, then round to `to` on
	/// the lane, whose line `kerb` is where the drive meets it.
	static List<Vector2> BackedOut(Vector2 at, Vector2 mouth, Vector2 kerb, Vector2 to)
	{
		var path = new List<Vector2> { at };
		const int steps = 40;
		for (int step = 0; step <= steps; step++)
		{
			float t = (float)step / steps;
			path.Add(mouth.Lerp(kerb, t).Lerp(kerb.Lerp(to, t), t));
		}
		return path;
	}

	/// Whether a car may come onto the lane at `s`: none just ahead, nor
	/// coming up behind.
	bool GapAt(Lane lane, float s)
	{
		int at = SlotAt(lane, s);
		if (at > 0 && CarS[lane.Cars[at - 1]] - s < Room(lane.Cars[at - 1]) + 2f) return false;
		if (at < lane.Cars.Count && s - CarS[lane.Cars[at]] < SpacingM + 12f + CarSpeed[lane.Cars[at]] * 2.5f) return false;
		return !Zoned(lane, s);
	}

	Yard AddYard(Vector2[] path, float speed, int colour, Spot spot, bool isOut, float back)
	{
		var points = Rounded(path, back);
		var yard = new Yard { Path = points, Stations = Geo.StationsOf(points), Speed = speed, Color = colour, Spot = spot, Out = isOut, Back = back };
		yards.Add(yard);
		return yard;
	}

	/// A lot path with its corners rounded (up to YardTurnM before and after
	/// each), but not while backing (the first `back` m).
	static Vector2[] Rounded(Vector2[] path, float back)
	{
		var result = new List<Vector2> { path[0] };
		float along = 0f;
		for (int i = 1; i < path.Length - 1; i++)
		{
			along += path[i - 1].DistanceTo(path[i]);
			Vector2 before = path[i] - path[i - 1];
			Vector2 after = path[i + 1] - path[i];
			float bend = Math.Abs(before.AngleTo(after));
			if ((back > 0f && along < back + 0.01f) || bend < 0.05f || bend > 2.9f)
			{
				result.Add(path[i]);
				continue;
			}
			float reach = Math.Min(YardTurnM, Math.Min(before.Length(), after.Length()) * 0.5f);
			Vector2 from = path[i] - before.Normalized() * reach;
			Vector2 to = path[i] + after.Normalized() * reach;
			int steps = Math.Max(2, (int)MathF.Ceiling(bend / 0.15f));
			for (int step = 0; step <= steps; step++)
			{
				float t = (float)step / steps;
				result.Add(from.Lerp(path[i], t).Lerp(path[i].Lerp(to, t), t));
			}
		}
		result.Add(path[^1]);
		return result.ToArray();
	}

	/// Cars in parking lots: along their paths, into their stalls or out to
	/// the lane, where they wait for a gap.
	void DriveYards(float delta)
	{
		laneHolds.Clear();
		foreach (var yard in yards)
			if (yard.Hold.HasValue && yard.Size >= 1f) AddHold(yard.Lane, yard.Hold.Value);
		for (int index = yards.Count - 1; index >= 0; index--)
		{
			var yard = yards[index];
			float length = yard.Stations[^1];
			if (yard.Size < 1f)
			{
				yard.Size -= delta / FadeSeconds;
				if (yard.Size <= 0f) yards.RemoveAt(index);
				continue;
			}
			float wanted = yard.S < yard.Back ? BackSpeed : YardSpeed;
			wanted = Math.Min(wanted, MathF.Sqrt(2f * ComfortBraking * Math.Max(0f, length - yard.S)) + 0.3f);
			yard.Speed = wanted > yard.Speed ? Math.Min(wanted, yard.Speed + Acceleration * delta) : Math.Max(wanted, yard.Speed - Braking * delta);
			yard.S = Math.Min(length, yard.S + yard.Speed * delta);
			if (yard.S < length - 0.05f) continue;
			if (!yard.Out)
			{
				// In its stall: parked.
				if (parking && Host(Calls.Put, yard.Spot, Palette(yard.Color)).AsBool())
				{
					TripsIn[yard.Spot[Keys.Kind].AsInt32()]++;
					yards.RemoveAt(index);
					continue;
				}
				if (parking) Host(Calls.Release, yard.Spot);
				yard.Size = 0.99f; // taken meanwhile: it fades
				continue;
			}
			// At the mouth: onto the lane when there is a gap.
			var lane = yard.Lane;
			float s = yard.Anchor;
			int at = SlotAt(lane, s);
			bool clear = !Zoned(lane, s) && (at == 0 || CarS[lane.Cars[at - 1]] - s > Room(lane.Cars[at - 1]) + 2f) && (at == lane.Cars.Count || s - CarS[lane.Cars[at]] > SpacingM + 4f + CarSpeed[lane.Cars[at]] * 1.5f);
			if (clear && Count < MaxCars)
			{
				int id = NewCar(lane, s, 1.5f, at);
				CarSize[id] = 1f;
				carColor[id] = yard.Color;
				PlanEnd(id, lane);
				yards.RemoveAt(index);
				continue;
			}
			yard.WaitTime += delta;
			if (yard.WaitTime > YardPatience) yard.Size = 0.99f;
		}
	}

	/// Where a car in a lot is (m) and which way it faces.
	static (Vector2 at, Vector2 heading) YardPose(Yard yard)
	{
		var path = yard.Path;
		var stations = yard.Stations;
		float s = yard.S;
		int index = 1;
		while (index < path.Length - 1 && stations[index] < s) index++;
		float span = Math.Max(0.001f, stations[index] - stations[index - 1]);
		Vector2 direction = (path[index] - path[index - 1]) / span;
		Vector2 at = path[index - 1] + direction * (s - stations[index - 1]);
		Vector2 heading = s < yard.Back ? -direction : direction;
		// Off the lane and onto it: turning from and to its heading.
		if (yard.HeadIn.HasValue && s < TurnM) heading = yard.HeadIn.Value.Slerp(heading.Normalized(), s / TurnM);
		float length = stations[^1];
		if (yard.HeadOut.HasValue && s > length - TurnM) heading = heading.Normalized().Slerp(yard.HeadOut.Value, (s - length + TurnM) / TurnM);
		if (s < yard.Back + 3f && s >= yard.Back && index > 1)
		{
			// Just backed out: still turning.
			Vector2 before = -(path[index - 1] - path[index - 2]).Normalized();
			if (before.Dot(heading) > -0.99f) heading = before.Slerp(heading, (s - yard.Back) / 3f);
		}
		return (at, heading.Normalized());
	}

	/// At the lot's mouth: off the lane, into the lot. Always takes the car off
	/// the lane.
	bool EnterLot(int id, Lane lane, float s, float speed)
	{
		var spot = carSpot[id];
		var path = new List<Vector2> { lane.PointAt(s) };
		path.AddRange(HostVectors(Calls.PathIn, spot[Keys.Route], spot[Keys.Mouth], spot[Keys.At]));
		bool drive = Host(Calls.IsDrive, spot[Keys.Route]).AsBool();
		var points = drive ? path.ToArray() : KeepRight(path.ToArray());
		carSpot[id] = null; // it keeps its place, in the lot
		var yard = AddYard(points, Math.Min(speed, YardSpeed), carColor[id], spot, false, 0f);
		yard.HeadIn = (lane.PointAt(s + 1f) - lane.PointAt(s - 1f)).Normalized();
		RemoveCar(lane, id);
		return true;
	}

	/// A car from out of sight, sent to park in `spot` (reserved for it).
	void Deliver(Spot spot)
	{
		var lane = LaneFor(spot);
		List<int> route = null;
		if (lane.X >= 0f) route = RouteTo((int)lane.X);
		if (route == null || route.Count == 0)
		{
			Host(Calls.Unreachable, spot); // nobody can bring it unseen: it waits
			NoWay++;
			return;
		}
		if (Count >= MaxCars)
		{
			Host(Calls.Release, spot);
			return;
		}
		var start = Net.WayTracks[route[0]][^1];
		float s = Random.RandF() * Math.Max(0f, start.Length - Net.WayStop[route[0]] - 10f);
		int at = SlotAt(start, s);
		if (Zoned(start, s) || (at > 0 && CarS[start.Cars[at - 1]] - s < Room(start.Cars[at - 1])) || (at < start.Cars.Count && s - CarS[start.Cars[at]] < SpacingM))
		{
			Host(Calls.Release, spot); // no room there now; asked again soon
			return;
		}
		int id = NewCar(start, s, Net.WaySpeed[route[0]] * 0.8f, at);
		CarSize[id] = 1f;
		route.RemoveAt(0);
		carRoute[id] = route;
		carSpot[id] = spot;
		Sent++;
		if (route.Count == 0) Arrive(id, start);
	}

	/// A sent car on the lane beside its place: pull in there.
	void Arrive(int id, Lane lane)
	{
		var spot = carSpot[id];
		float hit = Geo.Project(lane.Points, lane.Stations, spot[Keys.At].AsVector2()).X;
		if (spot.ContainsKey(Keys.Route))
		{
			var mouth = Host(Calls.MouthOn, lane.Way, lane.Index, spot[Keys.Route]).AsVector3();
			if (mouth.Z < 0f)
			{
				// No way in from this lane after all.
				carSpot[id] = null;
				Host(Calls.Unreachable, spot);
				GiveUp(id, lane);
				return;
			}
			hit = mouth.X;
			spot[Keys.Mouth] = (int)mouth.Z;
		}
		spot[Keys.S] = Math.Clamp(hit, CarS[id] + 3f, Math.Max(CarS[id] + 3f, lane.Length - Net.WayStop[lane.Way] - 1f));
		SetPull(id, lane, 2, spot);
		CarNext[id] = null;
		CarDecided[id] = 1;
	}

	/// The way whose kerbside lane a place is beside (to its right, within
	/// reach) and how far along: (way, s), or (-1, 0).
	Vector2 LaneFor(Spot spot)
	{
		if (laneCells == null)
		{
			laneCells = new Dictionary<Vector2I, List<int>>();
			for (int way = 0; way < Net.Ways; way++)
			{
				if (Net.WayTracks[way].Length == 0) continue;
				var lane = Net.WayTracks[way][^1];
				int steps = Math.Max(1, (int)MathF.Ceiling(lane.Length / (LaneCellM * 0.5f)));
				for (int step = 0; step <= steps; step++)
				{
					var cell = (Vector2I)(lane.PointAt(lane.Length * step / steps) / LaneCellM).Floor();
					if (!laneCells.TryGetValue(cell, out var ways)) laneCells[cell] = ways = new List<int>();
					if (!ways.Contains(way)) ways.Add(way);
				}
			}
		}
		if (mouthReach < 0f) mouthReach = Host(Calls.MouthReach).AsSingle();
		int kind = spot[Keys.Kind].AsInt32();
		float reach = kind == 0 ? 4.6f : kind == 1 ? 40f : 30f;
		bool lot = spot.ContainsKey(Keys.Route);
		var best = new Vector2(-1f, 0f);
		float nearest = float.PositiveInfinity;
		Vector2 placeAt = spot[Keys.At].AsVector2();
		var middle = (Vector2I)(placeAt / LaneCellM).Floor();
		for (int dx = -1; dx <= 1; dx++)
			for (int dy = -1; dy <= 1; dy++)
			{
				if (!laneCells.TryGetValue(middle + new Vector2I(dx, dy), out var ways)) continue;
				foreach (int way in ways)
				{
					var lane = Net.WayTracks[way][^1];
					Vector3 hit = Geo.Project(lane.Points, lane.Stations, placeAt);
					if (lot)
					{
						var mouth = Host(Calls.MouthOn, lane.Way, lane.Index, spot[Keys.Route]).AsVector3();
						if (mouth.Z < 0f || mouth.Y > mouthReach) continue;
						hit = new Vector3(mouth.X, 1f, mouth.Y);
						reach = float.PositiveInfinity;
					}
					if (hit.Y < 0.5f || hit.Y > reach || hit.Z >= nearest || hit.X < 3f || hit.X > lane.Length - Net.WayStop[way] - 3f) continue;
					nearest = hit.Z;
					best = new Vector2(way, hit.X);
					if (lot) spot[Keys.Mouth] = (int)Host(Calls.MouthOn, lane.Way, lane.Index, spot[Keys.Route]).AsVector3().Z;
				}
			}
		return best;
	}

	/// Ways from a lane out of sight to `target`, nearest first; null if none.
	List<int> RouteTo(int target)
	{
		var came = new Dictionary<int, int> { [target] = -1 };
		var queue = new List<int> { target };
		int head = 0;
		while (head < queue.Count && head < RouteSearch)
		{
			int way = queue[head++];
			if (way != target && !Seen(Net.WayTracks[way][^1]))
			{
				var route = new List<int>();
				for (int step = way; step >= 0; step = came[step]) route.Add(step);
				return route;
			}
			foreach (int before in Net.NodeIn[Net.WayFrom[way]])
			{
				if (came.ContainsKey(before) || before / 2 == way / 2 || Net.WayTracks[before].Length == 0 || Net.WayNoCars[before] == 1) continue;
				came[before] = way;
				queue.Add(before);
			}
		}
		return null;
	}

	/// End a car's trip in a free place ahead on its lane; false if none.
	bool PullIn(int id, Lane lane)
	{
		if (!parking || CarRide[id] >= 0 || carMove[id] != 0 || !Seen(lane)) return false;
		float last = lane.Length - Net.WayStop[lane.Way] - PullClearM;
		var spot = FindNear(lane, Math.Max(PullClearM, CarS[id] + 6f + CarSpeed[id] * 2f), last, true);
		if (spot.Count == 0) return false;
		SetPull(id, lane, 2, spot);
		return true;
	}

	void SetPull(int id, Lane lane, byte move, Spot spot)
	{
		float spotS = spot[Keys.S].AsSingle();
		if (move == 2 && spot.ContainsKey(Keys.Route))
		{
			// Into a lot: to its mouth along the lane, then off it (yards).
			carMove[id] = 3;
			carAnchor[id] = Math.Max(CarS[id], spotS - TurnM);
			carSpan[id] = PullMinM;
			carSpot[id] = spot;
			return;
		}
		Vector2 laneAt = lane.PointAt(spotS);
		Vector2 offset = spot[Keys.At].AsVector2() - laneAt;
		Vector2 facing = spot[Keys.Dir].AsVector2();
		Vector2 laneDir = (lane.PointAt(Math.Min(lane.Length, spotS + 1f)) - lane.PointAt(Math.Max(0f, spotS - 1f))).Normalized();
		Vector2 toward = move == 1 ? -offset : offset;
		if (facing == Vector2.Zero) facing = toward.Normalized();
		else if (spot[Keys.Kind].AsInt32() == 0) facing = facing.Dot(laneDir) >= 0f ? facing : -facing; // along the kerb
		else if (facing.Dot(toward) < 0f) facing = -facing; // nose out to leave, in to park
		float span = Math.Clamp(offset.Length() * PullStretch, PullMinM, PullMaxM);
		if (move == 2) span = Math.Clamp(spotS - CarS[id], 3f, Math.Max(3f, span));
		carMove[id] = move;
		carAnchor[id] = spotS;
		carSpan[id] = span;
		carOffset[id] = offset;
		carFacing[id] = facing;
		carSpot[id] = move == 2 ? spot : null;
	}
}
