using System;
using System.Collections.Generic;
using Godot;
using Transitocracy.Traffic;

/// What the tests and tools ask of the core: counts of how the cars behave,
/// measured while it runs.
public partial class TrafficCore
{
	/// Runs `frames` frames of `delta` and counts, at the junctions: cars that
	/// went in, ran a red light, rolled a stop sign; tenths of a second crossing
	/// paths were in use at once; cars that waited over a minute; seconds cars
	/// going straight on stood at a green light with room beyond; and the
	/// frames' times (median and p95, µs).
	public Godot.Collections.Dictionary DriveChecked(int frames, float delta)
	{
		int entered = 0, ran = 0, rolled = 0, met = 0, gaveUp = 0, straight = 0;
		float held = 0f;
		var spent = new List<long>();
		var before = new Dictionary<int, (Lane lane, byte go, float halted, float s)>();
		for (int frame = 0; frame < frames; frame++)
		{
			before.Clear();
			for (int id = 0; id < used; id++)
			{
				var lane = CarTrack[id];
				if (lane == null) continue;
				if (!lane.IsCurve && lane.Length - CarS[id] < 25f) before[id] = (lane, CarGo[id], CarHalted[id], CarS[id]);
				if (CarWait[id] > 60f && CarSize[id] >= 1f) gaveUp++;
			}
			Advance(delta);
			spent.Add(LastStepUsec);
			foreach (var (id, was) in before)
			{
				var from = was.lane;
				if (Net.WayControl[from.Way] == Net.Light && CarTrack[id] == from && CarNext[id] != null)
				{
					float line = from.Length - Net.WayStop[from.Way] + 0.3f;
					int light = Net.LightAt(from.Way, Now);
					bool on = Math.Abs(CarNext[id].Bend) < 0.6f;
					if (was.s <= line && CarS[id] > line)
					{
						if (light == 0)
						{
							ran++;
							GD.Print($"On red: bend {CarNext[id].Bend:F1}, {CarSpeed[id]:F1} m/s, had the go-ahead {was.go}, waited {CarWait[id]:F1} s");
						}
						if (on) straight++;
					}
					else if (on && light == 2 && Net.LightAt(from.Way, Now - 2.5f) == 2 && from.Cars.Count > 0 && from.Cars[0] == id && CarSpeed[id] < 0.2f && line - CarS[id] < 2.3f && MayEnter(id, from, CarNext[id], 0f) != Full)
						held += delta;
				}
				if (was.go == 0 && CarGo[id] == 1 && CarTrack[id] == from)
				{
					entered++;
					int control = Net.WayControl[from.Way];
					if (control == Net.Light && Net.LightAt(from.Way, Now) == 0) ran++;
					if ((control == Net.Halt || control == Net.HaltAll) && was.halted < 0f) rolled++;
				}
			}
			for (int node = 0; node < Net.Nodes; node++)
			{
				var driven = new List<Lane>();
				foreach (var curve in Net.NodeCurves[node])
					if (curve.Cars.Count > 0 && !curve.Ramp) driven.Add(curve);
				for (int a = 0; a < driven.Count; a++)
					for (int b = a + 1; b < driven.Count; b++)
						if (driven[a].Source != driven[b].Source && Controlled(node) && Net.Conflict(driven[a], driven[b])) met++;
			}
		}
		spent.Sort();
		return new Godot.Collections.Dictionary
		{
			["entered"] = entered, ["ran"] = ran, ["rolled"] = rolled, ["met"] = met, ["gave_up"] = gaveUp,
			["straight"] = straight, ["held"] = held,
			["median_usec"] = spent.Count > 0 ? spent[spent.Count / 2] : 0, ["p95_usec"] = spent.Count > 0 ? spent[spent.Count * 19 / 20] : 0,
		};
	}

	/// Whether a junction has signs or lights (not a plain bend or merge).
	bool Controlled(int node)
	{
		foreach (int way in Net.NodeIn[node])
			if (Net.WayControl[way] != Net.Free) return true;
		return false;
	}

	/// Cars listed in lanes, and pairs out of order in a lane.
	public Godot.Collections.Dictionary Spacing()
	{
		int listed = 0, disorder = 0, overlap = 0;
		foreach (var lane in Active)
		{
			listed += lane.Cars.Count;
			for (int i = 1; i < lane.Cars.Count; i++)
			{
				float ahead = CarS[lane.Cars[i - 1]], behind = CarS[lane.Cars[i]];
				if (behind > ahead) disorder++;
				else if (ahead - behind < 2f && CarRide[lane.Cars[i - 1]] < 0) overlap++;
			}
		}
		return new Godot.Collections.Dictionary { ["listed"] = listed, ["count"] = Count, ["disorder"] = disorder, ["overlap"] = overlap };
	}

	/// Cars standing (under 2 m/s) on the lanes of ways with a queue.
	public int StandingInQueues()
	{
		int result = 0;
		foreach (var lane in Active)
		{
			if (lane.IsCurve || queue[lane.Way] < 0.5f) continue;
			foreach (int id in lane.Cars)
				if (CarSpeed[id] < 2f) result++;
		}
		return result;
	}

	public float QueuedTotal()
	{
		float result = 0f;
		foreach (float value in queue) result += value;
		return result;
	}

	public float[] Flows() => (float[])flow.Clone();

	// --- Buses and trams ------------------------------------------------------------

	public int PlanCount() => Fleet.PlanCount;
	public int RideCount() => Fleet.RideTotal;

	/// Each vehicle on the street: its number and where its front is.
	public Godot.Collections.Dictionary RideFronts()
	{
		var result = new Godot.Collections.Dictionary();
		foreach (var ride in Fleet.Rides)
			if (ride.Id >= 0) result[ride.Number] = Fleet.Place(ride, 0f);
		return result;
	}

	/// Runs `frames` frames of `delta` and watches the buses and trams: how
	/// many are on the street, stops halted at, jumps, red lights run, stop
	/// signs rolled, crossing paths in use, cars inside them, cars touching
	/// them (tenths of a second, by kind), the longest stand, those that
	/// hardly moved, and the frames' times.
	public Godot.Collections.Dictionary FleetChecked(int frames, float delta)
	{
		int shown = 0, halts = 0, ran = 0, rolled = 0, met = 0, overlaps = 0;
		float longest = 0f;
		var jumps = new Godot.Collections.Array();
		var last = new Dictionary<int, (Vector2 front, Vector2 rear)>();
		var rounds = new Dictionary<int, int>();
		var standing = new Dictionary<int, float>();
		var touches = new Dictionary<(int, int), int>();
		var kinds = new Godot.Collections.Dictionary();
		var spent = new List<long>();
		var before = new Dictionary<int, (int id, Lane lane, byte go, float halted, int stop, int step, float s)>();
		for (int frame = 0; frame < frames; frame++)
		{
			before.Clear();
			foreach (var ride in Fleet.Rides)
				if (ride.Id >= 0) before[ride.Number] = (ride.Id, CarTrack[ride.Id], CarGo[ride.Id], CarHalted[ride.Id], ride.Stop, ride.Step, CarS[ride.Id]);
			Advance(delta);
			spent.Add(LastStepUsec);
			foreach (var ride in Fleet.Rides)
			{
				if (ride.Id < 0)
				{
					last.Remove(ride.Number);
					continue;
				}
				shown++;
				Vector2 front = Fleet.Place(ride, 0f), rear = Fleet.Place(ride, ride.Plan.Length);
				if (last.TryGetValue(ride.Number, out var was) && before.ContainsKey(ride.Number))
				{
					// A tram that turns back swaps its ends.
					float jump = Math.Min(Math.Max(front.DistanceTo(was.front), rear.DistanceTo(was.rear)), Math.Max(front.DistanceTo(was.rear), rear.DistanceTo(was.front)));
					if (jump > 3f)
					{
						var b = before[ride.Number];
						jumps.Add(new Godot.Collections.Array { ride.Plan.LineId, ride.Plan.Tram, Mathf.Snapped(jump, 0.1f), ride.Step, b.step, Mathf.Snapped(b.s, 0.1f), Mathf.Snapped(CarS[ride.Id], 0.1f), CarTrack[ride.Id].IsCurve });
					}
				}
				last[ride.Number] = (front, rear);
				if (front.DistanceTo(rear) > ride.Plan.Length + 1f) overlaps++;
				standing.TryGetValue(ride.Number, out float stood);
				standing[ride.Number] = CarSpeed[ride.Id] < 0.3f ? stood + delta : 0f;
				longest = Math.Max(longest, standing[ride.Number]);
				if (!before.TryGetValue(ride.Number, out var old)) continue;
				if (ride.Step == old.step && ride.Stop > old.stop) halts++;
				if (ride.Step != old.step) rounds[ride.Number] = rounds.GetValueOrDefault(ride.Number) + 1;
				if (!old.lane.IsCurve && old.go == 0 && CarGo[ride.Id] == 1 && CarTrack[ride.Id] == old.lane)
				{
					int control = Net.WayControl[old.lane.Way];
					if (control == Net.Light && Net.LightAt(old.lane.Way, Now) == 0) ran++;
					if ((control == Net.Halt || control == Net.HaltAll) && old.halted < 0f) rolled++;
				}
			}
			// Nobody inside a vehicle in its lane, and none across its path.
			foreach (var lane in Active)
				for (int i = 1; i < lane.Cars.Count; i++)
				{
					int ahead = lane.Cars[i - 1], behind = lane.Cars[i];
					if (CarRide[ahead] >= 0 && CarSize[ahead] > 0.95f && CarSize[behind] > 0.95f && CarLeaving[behind] == 0 && CarS[ahead] - CarTail[ahead] - 1.5f < CarS[behind]) overlaps++;
				}
			if (frame % 2 == 0) Touching(touches, kinds);
			for (int node = 0; node < Net.Nodes; node++)
			{
				var driven = new List<Lane>();
				foreach (var curve in Net.NodeCurves[node])
					if (curve.Cars.Count > 0 || Fleet.TailOn(curve) > 0.5f) driven.Add(curve);
				for (int a = 0; a < driven.Count; a++)
					for (int b = a + 1; b < driven.Count; b++)
						if (Controlled(node) && !driven[a].Ramp && !driven[b].Ramp && driven[a].Source != driven[b].Source && Net.Conflict(driven[a], driven[b])) met++;
			}
		}
		spent.Sort();
		int touched = 0;
		foreach (int value in touches.Values) touched += value;
		var idle = new Godot.Collections.Array();
		int wanted = 0;
		foreach (var plan in Fleet.Plans) wanted += plan.Count;
		foreach (var ride in Fleet.Rides)
			if (rounds.GetValueOrDefault(ride.Number) < 5) idle.Add(new Godot.Collections.Array { ride.Plan.LineId, ride.Step, ride.Id });
		return new Godot.Collections.Dictionary
		{
			["wanted"] = wanted, ["shown"] = shown, ["halts"] = halts, ["jumps"] = jumps, ["ran"] = ran, ["rolled"] = rolled,
			["met"] = met, ["overlaps"] = overlaps, ["touch_pairs"] = touches.Count, ["touched"] = touched, ["touch_kinds"] = kinds,
			["longest"] = longest, ["idle"] = idle,
			["median_usec"] = spent.Count > 0 ? spent[spent.Count / 2] : 0, ["p95_usec"] = spent.Count > 0 ? spent[spent.Count * 19 / 20] : 0,
		};
	}

	/// Cars whose bodies overlap a bus's or tram's, as drawn, and why.
	void Touching(Dictionary<(int, int), int> touches, Godot.Collections.Dictionary kinds)
	{
		var cars = new List<(int id, Vector2 at, Vector2 along, Lane lane)>();
		foreach (var lane in Active)
			foreach (int id in lane.Cars)
				if (CarRide[id] < 0 && CarSize[id] > 0.95f)
				{
					float s = Math.Clamp(CarS[id], 0f, lane.Length);
					Vector2 at = lane.PointAt(s);
					Vector2 along = (lane.PointAt(Math.Min(lane.Length, s + 0.5f)) - lane.PointAt(Math.Max(0f, s - 0.5f))).Normalized();
					cars.Add((id, at, along, lane));
				}
		foreach (var ride in Fleet.Rides)
		{
			if (ride.Id < 0 || CarSize[ride.Id] < 0.95f) continue;
			int sections = ride.Plan.Tram ? Fleet.TramSections : 1;
			float each = ride.Plan.Length / sections;
			for (int index = 0; index < sections; index++)
			{
				Vector2 front = Fleet.Place(ride, each * index), rear = Fleet.Place(ride, each * (index + 1));
				Vector2 middle = (front + rear) * 0.5f, along = (front - rear).Normalized();
				foreach (var car in cars)
				{
					if (car.at.DistanceTo(middle) > each) continue;
					if (!Overlap(middle, along, new Vector2(each * 0.5f, Fleet.HalfWidth), car.at, car.along, new Vector2(2.05f, 0.8f))) continue;
					var key = (car.id, ride.Number);
					touches[key] = touches.GetValueOrDefault(key) + 1;
					var own = CarTrack[ride.Id];
					string kind = $"{(ride.Plan.Tram ? "tram" : "bus")} {(own.IsCurve ? "turning" : ride.Plan.Steps[ride.Step].Ending != Fleet.GoOn ? "turning back" : "in lane")}, car {(car.lane.IsCurve ? "turning" : "in lane")} {(CarSpeed[car.id] > 0.3f ? "moving" : "standing")}";
					kinds[kind] = (kinds.ContainsKey(kind) ? kinds[kind].AsInt32() : 0) + 1;
				}
			}
		}
	}

	static bool Overlap(Vector2 a, Vector2 aAlong, Vector2 aHalf, Vector2 b, Vector2 bAlong, Vector2 bHalf)
	{
		Span<Vector2> axes = stackalloc Vector2[] { aAlong, new Vector2(-aAlong.Y, aAlong.X), bAlong, new Vector2(-bAlong.Y, bAlong.X) };
		foreach (var axis in axes)
		{
			float reachA = aHalf.X * Math.Abs(aAlong.Dot(axis)) + aHalf.Y * Math.Abs(aAlong.Cross(axis));
			float reachB = bHalf.X * Math.Abs(bAlong.Dot(axis)) + bHalf.Y * Math.Abs(bAlong.Cross(axis));
			if (Math.Abs((b - a).Dot(axis)) > reachA + reachB) return false;
		}
		return true;
	}

	// --- People and cyclists -------------------------------------------------------

	/// Runs `frames` frames of `delta` and watches the people and cyclists:
	/// how many on average (and cars, and the share of them standing),
	/// crossings, those against the light, the longest wait, and anyone under a
	/// car on a crosswalk or a cyclist under a turning car.
	public Godot.Collections.Dictionary PeopleChecked(int frames, float delta)
	{
		double people = 0, bikes = 0, cars = 0, waits = 0;
		int crossed = 0, against = 0;
		float slowest = 0f;
		var hit = new Godot.Collections.Dictionary();
		var bumped = new Godot.Collections.Dictionary();
		var spent = new List<long>();
		var onRoad = new HashSet<int>();
		var onNow = new HashSet<int>();
		for (int frame = 0; frame < frames; frame++)
		{
			Advance(delta);
			spent.Add(LastStepUsec);
			people += People.Count;
			bikes += Bikes.Count;
			cars += Count;
			onNow.Clear();
			for (int id = 0; id < People.Used; id++)
			{
				var walk = People.PlaceOf(id);
				if (walk == null) continue;
				slowest = Math.Max(slowest, People.WaitedOf(id));
				if (walk.Node < 0) continue;
				onNow.Add(id);
				if (onRoad.Contains(id)) continue;
				crossed++;
				foreach (int way in walk.WaysIn)
					if (Net.WayControl[way] == Net.Light && Net.LightAt(way, Now) != 0) against++;
			}
			(onRoad, onNow) = (onNow, onRoad);
			foreach (var lane in Active)
				foreach (int car in lane.Cars)
					if (CarSpeed[car] < 0.3f && CarRide[car] < 0) waits += delta;
			if (frame % 2 == 1 || People.Ways == null) continue;
			// Anyone on a crosswalk under a car, bus or tram?
			foreach (var walk in People.Ways.Walks)
			{
				if (walk.Node < 0 || walk.People.Count == 0) continue;
				var near = new List<Lane>(Net.NodeCurves[walk.Node]);
				foreach (int way in walk.WaysIn) near.AddRange(Net.WayTracks[way]);
				foreach (int way in walk.WaysOut) near.AddRange(Net.WayTracks[way]);
				foreach (var lane in near)
					foreach (int car in lane.Cars)
					{
						if (CarSize[car] < 0.9f) continue;
						float s = Math.Clamp(CarS[car], 0f, lane.Length);
						Vector2 at = lane.PointAt(s);
						Vector2 along = (lane.PointAt(Math.Min(lane.Length, s + 0.5f)) - lane.PointAt(Math.Max(0f, s - 0.5f))).Normalized();
						foreach (int id in walk.People)
						{
							Vector2 away = Geo.Along(walk.Points, walk.Stations, People.SOf(id)) - at;
							if (Math.Abs(away.Dot(along)) < 2.3f && Math.Abs(away.Cross(along)) < 1f)
								hit[$"{car}:{id}"] = new Godot.Collections.Array { Mathf.Snapped(CarSpeed[car], 0.1f), lane.IsCurve ? "curve" : "lane", CarGo[car], Array.IndexOf(walk.WaysIn, lane.Way) >= 0, Mathf.Snapped(CarS[car], 0.1f), Mathf.Snapped(lane.Length, 0.1f), Net.WayControl[walk.WaysIn[0]], CarRide[car] };
						}
					}
			}
			foreach (var (rider, lane) in Bikes.All())
			{
				if (!lane.IsCurve) continue;
				float s = Math.Clamp(CarS[rider], 0f, lane.Length);
				Vector2 on = lane.PointAt(s);
				Vector2 dir = (lane.PointAt(Math.Min(lane.Length, s + 0.5f)) - lane.PointAt(Math.Max(0f, s - 0.5f))).Normalized();
				Vector2 bike = on + new Vector2(-dir.Y, dir.X) * 1.55f;
				foreach (var curve in Net.NodeCurves[Net.WayTo[lane.Source.Way]])
					foreach (int car in curve.Cars)
					{
						float cs = Math.Clamp(CarS[car], 0f, curve.Length);
						Vector2 at = curve.PointAt(cs);
						Vector2 along = (curve.PointAt(Math.Min(curve.Length, cs + 0.5f)) - curve.PointAt(Math.Max(0f, cs - 0.5f))).Normalized();
						Vector2 away = bike - at;
						if (Math.Abs(away.Dot(along)) < 2.5f && Math.Abs(away.Cross(along)) < 1f)
							bumped[$"{car}:{rider}"] = new Godot.Collections.Array { Mathf.Snapped(CarSpeed[car], 0.1f), Mathf.Snapped(CarSpeed[rider], 0.1f), Mathf.Snapped(curve.Bend, 0.1f), Mathf.Snapped(lane.Bend, 0.1f), curve.Source.Way == lane.Source.Way };
					}
			}
		}
		spent.Sort();
		return new Godot.Collections.Dictionary
		{
			["people"] = people / Math.Max(1, frames), ["bikes"] = bikes / Math.Max(1, frames), ["cars"] = cars / Math.Max(1, frames),
			["standing"] = waits / Math.Max(1.0, cars * delta), ["crossed"] = crossed, ["against"] = against, ["slowest"] = slowest,
			["hit"] = hit, ["bumped"] = bumped,
			["median_usec"] = spent.Count > 0 ? spent[spent.Count / 2] : 0, ["p95_usec"] = spent.Count > 0 ? spent[spent.Count * 19 / 20] : 0,
		};
	}
}
