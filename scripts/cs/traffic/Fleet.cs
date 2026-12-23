using System;
using System.Collections.Generic;
using Godot;

namespace Transitocracy.Traffic;

/// A stretch of one lane on a line's round (TransitFleet.Step). Places on the
/// lane are of the vehicle's CarS.
public sealed class Step
{
	public Lane Lane;
	public float From, To; // where it leaves the lane: its end, or where it turns back
	public float[] Stops;
	public int Ending; // Fleet.GoOn, Turn or Fade
	public int Run;
	public float A, B; // stations of the run
	public float RailFrom, RailTo; // the same places along the drawn rails
	public (Lane lane, Vector2 stretch, float until)[] Zones; // drawn over it until its front is past `until`
}

public sealed class Rail
{
	public Vector2[] Points;
	public float[] Stations;
	public bool Closed;
	public float Length;
}

public sealed class Plan
{
	public int LineId = -1;
	public long Key;
	public int Count;
	public bool Tram;
	public Color Color = Colors.White;
	public float Length = Fleet.BusLength;
	public Step[] Steps = Array.Empty<Step>();
	public Rail[] Rails = Array.Empty<Rail>(); // empty: drawn in the lane
}

public sealed class Ride
{
	public int Number = -1;
	public Plan Plan;
	public int Step;
	public int Id = -1; // in the traffic; -1 while off the street
	public float Place = -1f; // where in the step it sets off; -1 at its start
	public int Stop;
	public float Until = -1f;
	public float Odo;
	public float Waited;
	public readonly List<Lane> Trail = new(); // the lanes and curves it came from, latest first
	public bool Retired;
	public readonly List<Lane> Claimed = new(); // lanes whose zone it holds
}

/// Buses and trams on the streets (TransitFleet's vehicles): long cars of the
/// traffic, in its lanes and queues and at its signs, holding up who is behind
/// them at a stop. They know their way (the plans TransitFleet makes) and halt
/// at every stop of their line.
public sealed class Fleet
{
	public const float CarFront = 2.2f;
	public const float BusLength = 12f, TramLength = 30f;
	public const int TramSections = 3;
	public const float HalfWidth = 1.28f;
	public const float TramClearM = HalfWidth + 0.8f + 0.3f;
	static readonly Vector2 StopSeconds = new(8f, 13f);
	const float LayoverSeconds = 6f, PatienceSeconds = 5f, Height = 0.16f;
	public const int GoOn = 0, Turn = 1, Fade = 2;

	readonly TrafficCore layer;
	readonly Dictionary<int, Plan> plans = new();
	readonly Dictionary<int, Ride> rides = new();
	int nextNumber;
	MultiMesh buses, trams;
	float[] busBuffer = Array.Empty<float>(), tramBuffer = Array.Empty<float>();

	public Fleet(TrafficCore layer) => this.layer = layer;

	public void SetMeshes(MultiMesh busMesh, MultiMesh tramMesh)
	{
		buses = busMesh;
		trams = tramMesh;
	}

	public Ride RideOf(int number) => rides.TryGetValue(number, out var ride) ? ride : null;
	public IEnumerable<Ride> Rides => rides.Values;
	public IEnumerable<Plan> Plans => plans.Values;
	public int PlanCount => plans.Count;
	public int RideTotal => rides.Count;

	// --- Lines ------------------------------------------------------------------------

	Lane LaneRef(Godot.Collections.Array reference)
	{
		var net = layer.Net;
		if (reference.Count == 2) return net.LaneOf(reference[0].AsInt32(), reference[1].AsInt32());
		var from = net.LaneOf(reference[0].AsInt32(), reference[1].AsInt32());
		var to = net.LaneOf(reference[2].AsInt32(), reference[3].AsInt32());
		return from != null && to != null ? net.Curve(from, to) : null;
	}

	Plan MakePlan(Godot.Collections.Dictionary data)
	{
		var plan = new Plan
		{
			LineId = data["line_id"].AsInt32(),
			Key = data["key"].AsInt64(),
			Tram = data["tram"].AsBool(),
			Color = data["color"].AsColor(),
			Length = data["length"].AsSingle(),
		};
		var rails = data["rails"].AsGodotArray();
		plan.Rails = new Rail[rails.Count];
		for (int i = 0; i < rails.Count; i++)
		{
			var rail = rails[i].AsGodotDictionary();
			var points = rail["points"].AsVector2Array();
			plan.Rails[i] = new Rail { Points = points, Stations = Geo.StationsOf(points), Closed = rail["closed"].AsBool(), Length = rail["length"].AsSingle() };
		}
		var steps = data["steps"].AsGodotArray();
		var made = new List<Step>();
		foreach (var item in steps)
		{
			var step = item.AsGodotDictionary();
			var lane = layer.Net.LaneOf(step["way"].AsInt32(), step["lane"].AsInt32());
			if (lane == null) return null;
			var zones = new List<(Lane, Vector2, float)>();
			foreach (var zoneItem in step["zones"].AsGodotArray())
			{
				var zone = zoneItem.AsGodotArray();
				var on = LaneRef(zone[0].AsGodotArray());
				if (on != null) zones.Add((on, zone[1].AsVector2(), zone[2].AsSingle()));
			}
			made.Add(new Step
			{
				Lane = lane,
				From = step["from"].AsSingle(),
				To = step["to"].AsSingle(),
				Stops = step["stops"].AsFloat32Array(),
				Ending = step["ending"].AsInt32(),
				Run = step["run"].AsInt32(),
				A = step["a"].AsSingle(),
				B = step["b"].AsSingle(),
				RailFrom = step["rail_from"].AsSingle(),
				RailTo = step["rail_to"].AsSingle(),
				Zones = zones.ToArray(),
			});
		}
		plan.Steps = made.ToArray();
		return plan.Steps.Length > 0 ? plan : null;
	}

	/// The lines running now (TransitFleet's plans, each with `count`
	/// vehicles); vehicles of a changed line carry on at the same place.
	public void Sync(Godot.Collections.Array lines)
	{
		var kept = new Dictionary<int, Plan>();
		foreach (var item in lines)
		{
			var data = item.AsGodotDictionary();
			int lineId = data["line_id"].AsInt32();
			long key = data["key"].AsInt64();
			plans.TryGetValue(lineId, out var old);
			var plan = old != null && old.Key == key ? old : MakePlan(data);
			if (plan == null) continue;
			plan.Count = data["count"].AsInt32();
			kept[lineId] = plan;
			if (old != null && old != plan) MoveOver(old, plan);
		}
		foreach (int number in new List<int>(rides.Keys))
		{
			var ride = rides[number];
			if (!kept.TryGetValue(ride.Plan.LineId, out var plan) || plan != ride.Plan)
			{
				TakeOff(ride);
				rides.Remove(number);
			}
		}
		plans.Clear();
		foreach (var pair in kept) plans[pair.Key] = pair.Value;
		foreach (var plan in plans.Values) Staff(plan);
		stale = false;
	}

	/// As many vehicles as the line runs: new ones spread over its round, those
	/// too many leave from their next stop.
	void Staff(Plan plan)
	{
		var mine = new List<Ride>();
		foreach (var ride in rides.Values)
			if (ride.Plan == plan && !ride.Retired) mine.Add(ride);
		for (int i = plan.Count; i < mine.Count; i++) mine[i].Retired = true;
		float round = 0f;
		foreach (var step in plan.Steps) round += step.B - step.A;
		for (int i = mine.Count; i < plan.Count; i++)
		{
			var ride = new Ride { Number = nextNumber++, Plan = plan };
			float at = round * (i + 0.3f) / plan.Count;
			for (int s = 0; s < plan.Steps.Length; s++)
			{
				var step = plan.Steps[s];
				if (at <= step.B - step.A || s == plan.Steps.Length - 1)
				{
					Put(ride, s, Math.Clamp(at / Math.Max(0.1f, step.B - step.A), 0f, 1f));
					break;
				}
				at -= step.B - step.A;
			}
			rides[ride.Number] = ride;
		}
	}

	void MoveOver(Plan old, Plan plan)
	{
		foreach (var ride in rides.Values)
		{
			if (ride.Plan != old) continue;
			TakeOff(ride);
			var from = old.Steps[Math.Min(ride.Step, old.Steps.Length - 1)];
			float along = ride.Place < 0f ? 0f : Math.Clamp((ride.Place - from.From) / Math.Max(0.1f, from.To - from.From), 0f, 1f);
			float station = Mathf.Lerp(from.A, from.B, along);
			ride.Plan = plan;
			int best = 0;
			float bestGap = float.PositiveInfinity;
			for (int s = 0; s < plan.Steps.Length; s++)
			{
				var step = plan.Steps[s];
				float gap = step.Run == from.Run ? Math.Max(0f, Math.Max(step.A - station, station - step.B)) : 1e9f;
				if (gap < bestGap)
				{
					best = s;
					bestGap = gap;
				}
			}
			var to = plan.Steps[best];
			Put(ride, best, Math.Clamp((station - to.A) / Math.Max(0.1f, to.B - to.A), 0f, 1f));
		}
	}

	static void Put(Ride ride, int stepId, float along)
	{
		var step = ride.Plan.Steps[stepId];
		ride.Step = stepId;
		ride.Place = Mathf.Lerp(step.From, step.To, along);
		ride.Stop = 0;
		ride.Until = -1f;
		while (ride.Stop < step.Stops.Length && step.Stops[ride.Stop] < ride.Place - 0.5f) ride.Stop++;
	}

	// --- Tram zones -------------------------------------------------------------------

	/// Where on its rails a tram's front is, on a step's lane at `s`.
	static float FrontRail(Plan plan, Step step, float s)
	{
		float at = Mathf.Lerp(step.RailFrom, step.RailTo, Math.Clamp((s - step.From) / Math.Max(0.1f, step.To - step.From), 0f, 1f));
		if (plan.Rails[step.Run].Closed && at < plan.Length) at += plan.Rails[step.Run].Length;
		return at;
	}

	/// The stretches a tram needs on a step: by a turn-back, those on the way
	/// back too.
	static IEnumerable<(Lane lane, Vector2 stretch, float until)> ZonesFor(Plan plan, int stepId)
	{
		var step = plan.Steps[stepId];
		foreach (var zone in step.Zones) yield return zone;
		if (step.Ending == Turn)
			foreach (var zone in plan.Steps[(stepId + 1) % plan.Steps.Length].Zones) yield return zone;
	}

	/// Lets go of the stretches of this step its tail has left.
	void Shed(Ride ride, float s)
	{
		var step = ride.Plan.Steps[ride.Step];
		if (step.Zones.Length == 0 || ride.Claimed.Count == 0) return;
		float at = FrontRail(ride.Plan, step, s);
		var needed = new HashSet<Lane>();
		foreach (var zone in ZonesFor(ride.Plan, ride.Step))
			if (zone.until >= at || Array.IndexOf(step.Zones, zone) < 0) needed.Add(zone.lane);
		for (int i = ride.Claimed.Count - 1; i >= 0; i--)
		{
			var lane = ride.Claimed[i];
			if (needed.Contains(lane)) continue;
			if (lane.ZoneOwner == ride.Number) lane.ZoneOwner = -1;
			ride.Claimed.RemoveAt(i);
		}
	}

	/// Whether a tram may go on into a step: the stretches it will be drawn
	/// across are its own, or are clear and now made so. `insist`: cars
	/// standing there leave.
	public bool Claim(Ride ride, int stepId, bool insist = false)
	{
		bool clear = true;
		foreach (var zone in ZonesFor(ride.Plan, stepId))
		{
			if (ZoneOf(zone.lane) != null && zone.lane.ZoneOwner != ride.Number) return false;
			if (zone.lane.ZoneOwner != ride.Number && !layer.ClearFor(zone.lane, zone.stretch, ride.Id, insist)) clear = false;
		}
		if (!clear) return false;
		foreach (var zone in ZonesFor(ride.Plan, stepId))
		{
			var lane = zone.lane;
			if (lane.ZoneOwner == ride.Number) lane.Zone = new Vector2(Math.Min(lane.Zone.X, zone.stretch.X), Math.Max(lane.Zone.Y, zone.stretch.Y));
			else
			{
				lane.ZoneOwner = ride.Number;
				lane.Zone = zone.stretch;
				ride.Claimed.Add(lane);
			}
		}
		return true;
	}

	/// Lets go of the stretches it no longer needs: all but those of `keepStep`.
	void Release(Ride ride, int keepStep = -1)
	{
		var keep = new Dictionary<Lane, Vector2>();
		if (keepStep >= 0)
			foreach (var zone in ZonesFor(ride.Plan, keepStep))
				keep[zone.lane] = keep.TryGetValue(zone.lane, out var had) ? new Vector2(Math.Min(had.X, zone.stretch.X), Math.Max(had.Y, zone.stretch.Y)) : zone.stretch;
		for (int i = ride.Claimed.Count - 1; i >= 0; i--)
		{
			var lane = ride.Claimed[i];
			if (lane.ZoneOwner != ride.Number) ride.Claimed.RemoveAt(i);
			else if (keep.TryGetValue(lane, out var zone)) lane.Zone = zone;
			else
			{
				lane.ZoneOwner = -1;
				ride.Claimed.RemoveAt(i);
			}
		}
	}

	/// Whether a place on a lane is ahead of the tram that holds a stretch of
	/// it, in that lane: cars there drive on.
	public bool AheadOfOwner(Lane lane, float s)
	{
		var ride = RideOf(lane.ZoneOwner);
		return ride != null && ride.Id >= 0 && layer.CarTrack[ride.Id] == lane && s > layer.CarS[ride.Id];
	}

	/// The stretch of a lane a tram holds; null if none.
	public Vector2? ZoneOf(Lane lane)
	{
		if (lane.ZoneOwner < 0) return null;
		var ride = RideOf(lane.ZoneOwner);
		if (ride == null || ride.Id < 0 || !ride.Claimed.Contains(lane))
		{
			lane.ZoneOwner = -1;
			return null;
		}
		return lane.Zone;
	}

	// --- On the street ------------------------------------------------------------------

	/// Vehicles due on the street set off; on an empty street (`first`) at once.
	public void SetOff(float delta, bool first = false)
	{
		if (stale) return;
		foreach (int number in new List<int>(rides.Keys))
		{
			var ride = rides[number];
			if (ride.Id < 0 && ride.Retired)
			{
				rides.Remove(number);
				continue;
			}
			if (ride.Id >= 0 || (layer.Now < ride.Until && !first)) continue;
			var step = ride.Plan.Steps[ride.Step];
			float s = ride.Place < 0f ? step.From : ride.Place;
			ride.Waited += delta;
			bool clear = Room(ride, step, s, ride.Waited > PatienceSeconds, first);
			while (!clear && s > step.From && (first || ride.Waited > PatienceSeconds * 4f))
			{
				// Another bus stands there: further back.
				s = Math.Max(step.From, s - 15f);
				clear = Room(ride, step, s, true, first);
			}
			if (clear && Claim(ride, ride.Step, ride.Waited > PatienceSeconds)) Enter(ride, step, s);
		}
	}

	/// Whether there is room at a place; `insist`: cars in the way leave,
	/// `first`: at once.
	bool Room(Ride ride, Step step, float s, bool insist, bool first = false)
	{
		float tail = ride.Plan.Length - CarFront;
		bool clear = true;
		foreach (int other in step.Lane.Cars.ToArray())
		{
			if (other == ride.Id) continue;
			float at = layer.CarS[other];
			if (at - layer.Room(other) < s && s - tail - TrafficCore.CloseM < at)
			{
				if (first && layer.CarRide[other] < 0)
				{
					layer.RemoveCar(step.Lane, other);
					continue;
				}
				clear = false;
				if (insist && layer.CarRide[other] < 0) layer.CarLeaving[other] = 1;
			}
		}
		return clear;
	}

	void Enter(Ride ride, Step step, float s)
	{
		int at = 0;
		while (at < step.Lane.Cars.Count && layer.CarS[step.Lane.Cars[at]] > s) at++;
		ride.Id = layer.AddRide(step.Lane, s, at, ride.Number, ride.Plan.Length - CarFront);
		ride.Place = -1f;
		ride.Until = -1f;
		ride.Waited = 0f;
		ride.Trail.Clear();
	}

	/// Off the street, remembering the place.
	void TakeOff(Ride ride)
	{
		if (ride.Id < 0) return;
		var step = ride.Plan.Steps[Math.Min(ride.Step, ride.Plan.Steps.Length - 1)];
		var lane = layer.CarTrack[ride.Id];
		ride.Place = lane == step.Lane ? layer.CarS[ride.Id] : step.To;
		Release(ride);
		if (lane != null) layer.RemoveRide(lane, ride.Id);
		ride.Id = -1;
		ride.Until = -1f;
		ride.Trail.Clear();
	}

	/// New lanes: the plans are on the old ones, so nobody sets off till the
	/// next Sync moves them over (each keeps its place along its line).
	public void LanesChanged()
	{
		Recall();
		stale = true;
	}

	bool stale;

	/// All of them, before the lanes change or the cars are cleared.
	public void Recall()
	{
		foreach (var ride in rides.Values) TakeOff(ride);
	}

	/// The place a vehicle may not pass for now (its next stop, where it turns
	/// back); +inf if none; -inf: it is gone from this lane.
	public float Hold(Ride ride, float s, float speed)
	{
		var step = ride.Plan.Steps[ride.Step];
		Shed(ride, s);
		while (ride.Stop < step.Stops.Length)
		{
			float stop = step.Stops[ride.Stop];
			if (ride.Until < 0f && speed < 0.4f && stop - s < 0.7f) ride.Until = layer.Now + layer.Random.Range(StopSeconds.X, StopSeconds.Y);
			if (ride.Until < 0f || layer.Now < ride.Until) return Math.Max(stop, s);
			ride.Until = -1f;
			if (ride.Retired)
			{
				layer.CarLeaving[ride.Id] = 1;
				return s;
			}
			ride.Stop++;
		}
		if (step.Ending == GoOn) return float.PositiveInfinity;
		if (step.To - s > 0.7f || speed > 0.4f) return Math.Max(step.To, s);
		if (step.Ending == Fade)
		{
			layer.CarLeaving[ride.Id] = 1;
			return s;
		}
		// The other way: what was its tail is its front.
		int nextId = (ride.Step + 1) % ride.Plan.Steps.Length;
		var next = ride.Plan.Steps[nextId];
		ride.Waited += 0.02f;
		if (!Room(ride, next, next.From, ride.Waited > 1f) || !Claim(ride, nextId, ride.Waited > 1f)) return s;
		layer.RemoveRide(step.Lane, ride.Id);
		ride.Step = nextId;
		Release(ride, nextId);
		ride.Stop = 0;
		Enter(ride, next, next.From);
		layer.CarSize[ride.Id] = 1f;
		return float.NegativeInfinity;
	}

	/// The curve into the line's next lane; null where it turns back.
	public Lane WayOn(Ride ride)
	{
		var step = ride.Plan.Steps[ride.Step];
		return step.Ending != GoOn ? null : layer.Net.Curve(step.Lane, ride.Plan.Steps[(ride.Step + 1) % ride.Plan.Steps.Length].Lane);
	}

	/// Drove from one lane or curve into the next.
	public void Moved(Ride ride, Lane from, float over)
	{
		from.Tail = ride.Number;
		from.TailOdo = ride.Odo - over;
		ride.Trail.Insert(0, from);
		if (ride.Trail.Count > 8) ride.Trail.RemoveAt(ride.Trail.Count - 1);
		if (from.IsCurve)
		{
			ride.Step = (ride.Step + 1) % ride.Plan.Steps.Length;
			ride.Stop = 0;
			ride.Until = -1f;
			Release(ride, ride.Step);
		}
	}

	/// Faded out: at the end of the line, or for good.
	public void Gone(Ride ride)
	{
		Release(ride);
		ride.Id = -1;
		ride.Trail.Clear();
		if (ride.Retired)
		{
			rides.Remove(ride.Number);
			return;
		}
		ride.Step = (ride.Step + 1) % ride.Plan.Steps.Length;
		ride.Stop = 0;
		ride.Place = -1f;
		ride.Until = layer.Now + LayoverSeconds;
	}

	/// How far a lane's last long vehicle still sticks out behind its end (m);
	/// 0 when it is clear.
	public float TailOn(Lane lane)
	{
		if (lane.Tail < 0) return 0f;
		var ride = RideOf(lane.Tail);
		if (ride != null && ride.Id >= 0 && ride.Trail.Contains(lane))
		{
			float left = ride.Plan.Length - CarFront - (ride.Odo - lane.TailOdo);
			if (left > 0f) return left;
		}
		lane.Tail = -1;
		return 0f;
	}

	/// Whether any tram's body, where it is drawn now, lies across `curve`.
	public bool TramDrawnOver(Lane curve)
	{
		Vector2 start = curve.Points[0];
		foreach (var ride in rides.Values)
		{
			if (ride.Id < 0 || !ride.Plan.Tram) continue;
			Vector2 front = Place(ride, 0f);
			if (front.DistanceTo(start) > ride.Plan.Length + curve.Length + 10f) continue;
			float each = ride.Plan.Length / TramSections;
			Vector2 p = front;
			for (int section = 0; section < TramSections; section++)
			{
				Vector2 q = Place(ride, each * (section + 1));
				for (int i = 1; i < curve.Points.Length; i++)
					if (Geo.SegmentDistance(p, q, curve.Points[i - 1], curve.Points[i]) < TramClearM) return true;
				p = q;
			}
		}
		return false;
	}

	// --- Drawing ------------------------------------------------------------------------

	public void Draw()
	{
		if (buses == null) return;
		int bus = 0, tram = 0;
		foreach (var ride in rides.Values)
		{
			if (ride.Id < 0) continue;
			int sections = ride.Plan.Tram ? TramSections : 1;
			if (ride.Plan.Tram) EnsureRoom(trams, ref tramBuffer, tram + sections);
			else EnsureRoom(buses, ref busBuffer, bus + sections);
			float each = ride.Plan.Length / sections;
			float size = Math.Max(0.01f, layer.CarSize[ride.Id]);
			for (int index = 0; index < sections; index++)
			{
				Vector2 front = Place(ride, each * index);
				Vector2 rear = Place(ride, each * (index + 1));
				Vector2 along = (front - rear).Normalized() * size;
				Vector2 middle = (front + rear) * 0.5f;
				var into = ride.Plan.Tram ? tramBuffer : busBuffer;
				int o = (ride.Plan.Tram ? tram++ : bus++) * 16;
				into[o] = along.X; into[o + 1] = 0f; into[o + 2] = -along.Y; into[o + 3] = middle.X;
				into[o + 4] = 0f; into[o + 5] = size; into[o + 6] = 0f; into[o + 7] = Height;
				into[o + 8] = along.Y; into[o + 9] = 0f; into[o + 10] = along.X; into[o + 11] = middle.Y;
				into[o + 12] = ride.Plan.Color.R; into[o + 13] = ride.Plan.Color.G; into[o + 14] = ride.Plan.Color.B; into[o + 15] = ride.Plan.Color.A;
			}
		}
		if (bus > 0) buses.Buffer = busBuffer;
		buses.VisibleInstanceCount = bus;
		if (tram > 0) trams.Buffer = tramBuffer;
		trams.VisibleInstanceCount = tram;
	}

	static void EnsureRoom(MultiMesh mesh, ref float[] buffer, int wanted)
	{
		if (mesh.InstanceCount >= wanted && buffer.Length >= mesh.InstanceCount * 16) return;
		int count = Math.Max(16, (int)System.Numerics.BitOperations.RoundUpToPowerOf2((uint)Math.Max(wanted, mesh.InstanceCount)));
		var grown = new float[count * 16];
		Array.Copy(buffer, grown, Math.Min(buffer.Length, grown.Length));
		buffer = grown;
		mesh.InstanceCount = count;
	}

	/// A point of a vehicle's middle line, `behind` metres from its front.
	public Vector2 Place(Ride ride, float behind)
	{
		var lane = layer.CarTrack[ride.Id];
		float s = layer.CarS[ride.Id];
		float back = behind - CarFront;
		if (ride.Plan.Rails.Length > 0)
		{
			var step = ride.Plan.Steps[ride.Step];
			var rail = ride.Plan.Rails[step.Run];
			float at;
			if (!lane.IsCurve) at = Mathf.Lerp(step.RailFrom, step.RailTo, Math.Clamp((s - step.From) / Math.Max(0.1f, step.To - step.From), 0f, 1f));
			else
			{
				var next = ride.Plan.Steps[(ride.Step + 1) % ride.Plan.Steps.Length];
				float entry = next.RailFrom + (next.RailFrom < step.RailTo - 1f && rail.Closed ? rail.Length : 0f);
				at = Mathf.Lerp(step.RailTo, entry, Math.Clamp(s / lane.Length, 0f, 1f));
			}
			if (rail.Closed && at < ride.Plan.Length) at += rail.Length;
			return Geo.Along(rail.Points, rail.Stations, at - back);
		}
		if (back <= s)
		{
			if (s - back > lane.Length && !lane.IsCurve && layer.CarDecided[ride.Id] == 1 && layer.CarNext[ride.Id] != null)
				return layer.CarNext[ride.Id].PointAt(s - back - lane.Length);
			if (s - back > lane.Length && lane.IsCurve) return lane.Target.PointAt(s - back - lane.Length);
			return lane.PointAt(s - back);
		}
		float left = back - s;
		foreach (var earlier in ride.Trail)
		{
			if (left <= earlier.Length) return earlier.PointAt(earlier.Length - left);
			left -= earlier.Length;
		}
		var firstLane = ride.Trail.Count > 0 ? ride.Trail[^1] : lane;
		return ExtendBack(firstLane, left);
	}

	/// A point `left` metres before a lane's start, along its first piece.
	static Vector2 ExtendBack(Lane lane, float left) => lane.Points[0] - lane.HeadingAtStart() * left;
}
