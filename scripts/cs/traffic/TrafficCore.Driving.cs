using System;
using System.Collections.Generic;
using Godot;
using Transitocracy.Traffic;

public partial class TrafficCore
{
	readonly List<int> carsCopy = new();
	List<Lane> activeSpare = new(); // last step's list of lanes, reused

	void Drive(float delta)
	{
		var lanes = Active;
		Active = activeSpare;
		Active.Clear();
		foreach (var lane in lanes)
		{
			float speedLimit = Net.WaySpeed[lane.Way];
			bool onCurve = lane.IsCurve;
			if (onCurve) speedLimit = Math.Min(speedLimit, lane.TurnSpeed);
			float ahead = float.PositiveInfinity; // the place this car may not pass
			bool first = true;
			// Cars moving on add themselves to another lane: go through a copy.
			carsCopy.Clear();
			carsCopy.AddRange(lane.Cars);
			laneHolds.TryGetValue(lane, out var holds);
			foreach (int id in carsCopy)
			{
				float s = CarS[id];
				float speed = CarSpeed[id];
				float wanted = speedLimit * carPace[id];
				Lane next = null;
				bool blocked = false, gated = false, full = false;
				Ride ride = CarRide[id] >= 0 ? Fleet.RideOf(CarRide[id]) : null;
				float hold = float.PositiveInfinity; // a bus or tram: its next stop
				if (ride != null && !onCurve && CarLeaving[id] == 0)
				{
					hold = Fleet.Hold(ride, s, speed);
					if (hold == float.NegativeInfinity)
					{
						first = false;
						ahead = s; // turned back; those behind move up next time
						continue;
					}
				}
				if (first)
				{
					float tail = Fleet.TailOn(lane);
					if (tail > 0f) ahead = lane.Length - tail - CloseM;
					if (onCurve)
					{
						next = lane.Target;
						if (next.Cars.Count > 0) ahead = Math.Min(ahead, lane.Length + CarS[next.Cars[^1]] - Room(next.Cars[^1]));
					}
					else if (hold == float.PositiveInfinity && (ride == null || CarLeaving[id] == 0))
					{
						if (CarDecided[id] == 0) Decide(id, lane);
						next = CarNext[id];
						float stop = Math.Max(0f, lane.Length - Net.WayStop[lane.Way]);
						if (CarGo[id] == 1 && s < stop + 0.3f && Net.WayControl[lane.Way] == Net.Light && stop + 0.3f - s >= speed * speed / (2f * Braking) && Net.LightAt(lane.Way, Now) == 0)
							CarGo[id] = 0; // held up, and now it is red
						if (CarGo[id] == 0)
						{
							gated = queue[lane.Way] >= 0.5f && Now < nextRelease[lane.Way];
							blocked = gated;
							float braking = speed * speed / (2f * ComfortBraking);
							if (next != null && !gated && stop - s < braking + speed * 0.5f + 3f)
							{
								int answer = MayEnter(id, lane, next, stop - s);
								blocked = answer != Go;
								gated = answer == Red;
								full = answer == Full;
								if (answer == Go && stop - s <= braking + 0.5f) CarGo[id] = 1;
							}
							if (Net.WayControl[lane.Way] == Net.GiveWay && stop - s < 25f)
								wanted = Math.Min(wanted, 5f + Math.Max(0f, stop - s) * 0.3f);
						}
						if (next != null)
						{
							if (next.Cars.Count > 0) ahead = Math.Min(ahead, lane.Length + CarS[next.Cars[^1]] - Room(next.Cars[^1]));
							foreach (var curve in Net.NodeCurves[Net.WayTo[lane.Way]])
							{
								// The one before it, turning off another way.
								if (curve.Source == lane && curve != next && curve.Cars.Count > 0)
								{
									int last = curve.Cars[^1];
									ahead = Math.Min(ahead, lane.Length + CarS[last] - Room(last) - Math.Max(0f, speed - CarSpeed[last]) * 0.8f);
								}
							}
							if (next.TurnSpeed < wanted)
								wanted = Math.Min(wanted, MathF.Sqrt(next.TurnSpeed * next.TurnSpeed + 2f * Braking * 0.6f * Math.Max(0f, lane.Length - s)));
						}
						if (blocked)
						{
							ahead = Math.Min(ahead, Math.Max(s, stop));
							if (speed < 0.5f && stop - s < 1.5f && CarHalted[id] < 0f) CarHalted[id] = Now;
						}
					}
				}
				else
				{
					CarGo[id] = 0; // a car that pulled out in front goes first; look again
					if (!onCurve && Net.WayControl[lane.Way] == Net.Light)
					{
						// The one ahead may make the light and this one not.
						float line = Math.Max(0f, lane.Length - Net.WayStop[lane.Way]);
						if (s < line + 0.3f && line + 0.3f - s >= speed * speed / (2f * Braking) && Net.LightAt(lane.Way, Now) < 2)
							ahead = Math.Min(ahead, Math.Max(s, line));
					}
					if (!onCurve && People.Before(lane.Way))
					{
						float line = Math.Max(0f, lane.Length - Net.WayStop[lane.Way]);
						if (s < line + 0.3f && line - s < 40f && line + 0.3f - s >= speed * speed / (2f * Braking))
							ahead = Math.Min(ahead, Math.Max(s, line));
					}
				}
				if (CarRide[id] != lane.ZoneOwner && lane.ZoneOwner >= 0 && s < lane.Zone.X && Fleet.ZoneOf(lane) != null && !Fleet.AheadOfOwner(lane, s))
					ahead = Math.Min(ahead, lane.Zone.X - ZoneM);
				else if (onCurve && lane.Target.ZoneOwner >= 0 && CarRide[id] != lane.Target.ZoneOwner && Fleet.ZoneOf(lane.Target) != null)
					ahead = Math.Min(ahead, lane.Length + lane.Target.Zone.X - ZoneM);
				if (holds != null)
					foreach (var held in holds)
						if (s < held.X) ahead = Math.Min(ahead, held.X - HoldRearM); // a car backing out
				if (carMove[id] == 1) wanted = Math.Min(wanted, PullSpeed);
				else if (carMove[id] == 3)
				{
					ahead = Math.Min(ahead, carAnchor[id]);
					wanted = Math.Min(wanted, MathF.Sqrt(YardSpeed * YardSpeed + 2f * ComfortBraking * Math.Max(0f, carAnchor[id] - s)));
				}
				else if (carMove[id] == 2)
				{
					// Rolls into its place without stopping on the lane.
					wanted = Math.Min(wanted, MathF.Sqrt(PullSpeed * PullSpeed + 2f * ComfortBraking * Math.Max(0f, carAnchor[id] - carSpan[id] - s)));
					if (CarLeaving[id] == 1) ahead = Math.Min(ahead, carAnchor[id]);
				}
				ahead = Math.Min(ahead, hold);
				if (ride != null && CarLeaving[id] == 1) ahead = Math.Min(ahead, s);
				if (ahead < float.PositiveInfinity) wanted = Math.Min(wanted, MathF.Sqrt(2f * Braking * 0.7f * Math.Max(0f, ahead - s)));
				speed = wanted > speed ? Math.Min(wanted, speed + (ride == null ? Acceleration : HeavyAcceleration) * delta) : Math.Max(wanted, speed - Braking * 2f * delta);
				s += speed * delta;
				if (s > ahead)
				{
					s = Math.Max(CarS[id], ahead);
					speed = 0f;
				}
				if (blocked && !gated && speed < 0.2f)
				{
					CarWait[id] += delta;
					if (ride != null && CarWait[id] > LetInSeconds)
					{
						int node = Net.WayTo[lane.Way];
						if (!LetsIn(node, id))
						{
							letIn[node] = id;
							letInFull[node] = full;
						}
					}
					if (CarWait[id] > 60f && ride == null) CarLeaving[id] = 1; // gridlock: give up
					else if (CarWait[id] % 15f < delta)
					{
						CarDecided[id] = 0; // try another way out
						carPlan[id] = -1;
						CarGo[id] = 0;
					}
				}
				CarSize[id] = Math.Clamp(CarSize[id] + (CarLeaving[id] == 1 ? -delta : delta) / FadeSeconds, 0f, 1f);
				if (ride != null) ride.Odo += s - CarS[id];
				CarS[id] = s;
				CarSpeed[id] = speed;
				if (CarLeaving[id] == 1 && CarSize[id] <= 0f)
				{
					if (parking && ride == null && Seen(lane))
					{
						Faded++; // faded away in sight (gridlock)
						Stuck++;
					}
					if (ride != null)
					{
						RemoveRide(lane, id);
						Fleet.Gone(ride);
					}
					else RemoveCar(lane, id);
					continue;
				}
				if (carMove[id] == 1 && s >= carAnchor[id] + carSpan[id]) carMove[id] = 0; // out on its lane
				else if (carMove[id] == 3 && s >= carAnchor[id] - 0.5f)
				{
					if (EnterLot(id, lane, s, speed)) continue;
				}
				else if (carMove[id] == 2 && CarLeaving[id] == 0 && s >= carAnchor[id] - 0.5f)
				{
					// In its place: parked, unless another car took it first.
					if (parking && Host(Calls.Put, carSpot[id], Palette(carColor[id])).AsBool())
					{
						TripsIn[carSpot[id][Keys.Kind].AsInt32()]++;
						carSpot[id] = null; // parked: nothing to give back
						RemoveCar(lane, id);
						continue;
					}
					carSpot[id] = null;
					carMove[id] = 0;
					GiveUp(id, lane);
				}
				// A trip that ends here ends before the line and the crosswalk.
				float lastM = onCurve || next != null || !first || ride != null || CarDecided[id] == 0 ? lane.Length : Math.Max(lane.Length * 0.5f, lane.Length - Net.WayStop[lane.Way]);
				if (s >= lastM && !blocked && (ride == null || next != null))
				{
					if (!onCurve) Release(lane.Way);
					if (next == null)
					{
						if (parking && ride == null && Seen(lane)) Faded++; // (it should have driven on)
						RemoveCar(lane, id);
						continue;
					}
					lane.Cars.Remove(id);
					if (ride == null)
					{
						wayCount[lane.Way]--;
						wayCount[next.Way]++;
					}
					else Fleet.Moved(ride, lane, s - lane.Length);
					var route = carRoute[id];
					if (!onCurve && route != null && route.Count > 0 && next.Target.Way == route[0]) route.RemoveAt(0);
					CarS[id] = s - lane.Length;
					CarTrack[id] = next;
					CarWait[id] = 0f;
					CarGo[id] = 0;
					CarHalted[id] = -1f;
					if (onCurve)
					{
						CarDecided[id] = 0;
						CarNext[id] = null;
						if (ride == null) PlanEnd(id, next);
					}
					next.Cars.Add(id);
					if (!onCurve) next.Target.CurveId = next.CurveId;
					Activate(next);
					continue;
				}
				// A trip that ends at the lane's end shrinks away there (only out
				// of sight: in sight it drives on or parks).
				if (next == null && first && !onCurve && ride == null && carMove[id] < 2 && lastM - s < speed * FadeSeconds && (!parking || (CarDecided[id] == 1 && !Seen(lane))))
					CarSize[id] = Math.Min(CarSize[id], (lastM - s) / Math.Max(0.1f, speed * FadeSeconds));
				ahead = s - Room(id);
				first = false;
			}
			if (lane.Cars.Count == 0) lane.Active = false;
			else Active.Add(lane);
		}
		lanes.Clear();
		activeSpare = lanes;
	}

	void Decide(int id, Lane lane)
	{
		CarDecided[id] = 1;
		if (CarRide[id] >= 0)
		{
			CarNext[id] = Fleet.WayOn(Fleet.RideOf(CarRide[id]));
			return;
		}
		int node = Net.WayTo[lane.Way];
		int way = carPlan[id];
		var route = carRoute[id];
		bool routed = route != null && route.Count > 0;
		int row = Net.InRow(node, lane.Way);
		if (routed) way = route[0];
		else if (way == -1) way = PickWay(node, row);
		carPlan[id] = -1;
		if (way < 0 && parking && Seen(lane) && !PullIn(id, lane))
		{
			// Its trip would end here, in sight, with no place: it drives on.
			for (int attempt = 0; attempt < 12; attempt++)
			{
				int wayOut = PickWay(node, row);
				if (wayOut >= 0 && (wayOut / 2 != lane.Way / 2 || attempt >= 8))
				{
					way = wayOut;
					break;
				}
			}
			if (way < 0)
			{
				CarNext[id] = null;
				return;
			}
		}
		if (way < 0 || Net.WayTracks[way].Length == 0)
		{
			CarNext[id] = null;
			PullIn(id, lane);
			return;
		}
		// The lane for its turn after this one: left turns from the inner lane,
		// right turns from the outer; otherwise it keeps its lane, unless that is
		// a good deal fuller.
		var lanes = Net.WayTracks[way];
		var best = lanes[Math.Min(lane.Index, lanes.Length - 1)];
		bool turningLeft = false, turningRight = false;
		if (routed && route.Count == 1) best = lanes[^1]; // into the kerbside lane, beside its place
		else if (routed && lanes.Length > 1)
		{
			float bendTo = lanes[0].HeadingAtEnd().AngleTo(Net.WayTracks[route[1]][0].HeadingAtStart());
			turningLeft = bendTo < -0.6f;
			turningRight = bendTo > 0.6f;
			if (Math.Abs(bendTo) > 0.6f) best = bendTo < 0f ? lanes[0] : lanes[^1];
		}
		else if (lanes.Length > 1)
		{
			int beyond = Net.WayTo[way];
			int after = PickWay(beyond, Net.InRow(beyond, way));
			carPlan[id] = after >= 0 ? after : -2;
			float bend = after >= 0 && Net.WayTracks[after].Length > 0 ? lanes[0].HeadingAtEnd().AngleTo(Net.WayTracks[after][0].HeadingAtStart()) : 0f;
			turningLeft = bend < -0.6f;
			turningRight = bend > 0.6f;
			if (Math.Abs(bend) > 0.6f) best = bend < 0f ? lanes[0] : lanes[^1];
			else
				foreach (var other in lanes)
					if (other.Cars.Count + 2 < best.Cars.Count) best = other;
		}
		// One lane fewer straight on, past an island: the inner lane for left
		// turns alone, or with no left turn there the outer for right turns alone.
		int use = lanes.Length > 1 && Net.WayPocket.Length > way ? Net.WayPocket[way] : 0;
		if (use == Net.LeftOnly)
		{
			if (turningLeft) best = lanes[0];
			else if (best == lanes[0]) best = lanes[1];
		}
		else if (use == Net.RightOnly && !(routed && route.Count == 1))
		{
			if (turningRight) best = lanes[^1];
			else if (best == lanes[^1]) best = lanes[^2];
		}
		CarNext[id] = Net.Curve(lane, best);
	}

	/// Whether the first car (or cyclist) of a lane, `left` metres before the
	/// line, may drive into the junction now.
	public int MayEnter(int id, Lane lane, Lane next, float left)
	{
		// No room beyond: keep the junction clear.
		if (next.Cars.Count > 0 && CarS[next.Cars[^1]] < Room(next.Cars[^1])) return Full;
		var target = next.Target;
		if (target.CurveId >= 0 && target.CurveId != next.CurveId && Net.Curves[target.CurveId].Cars.Count > 0)
		{
			// Another car is turning into that lane: wait, unless the last of
			// them will be in it well ahead, to follow there.
			var merging = Net.Curves[target.CurveId];
			int last = merging.Cars[^1];
			if (merging.Length - CarS[last] + Room(id) + MergeGapM > next.Length + left) return Wait;
		}
		if (target.Cars.Count > 0)
		{
			int last = target.Cars[^1];
			// A long one also wants room for its own length, if the street has it.
			float wanted = Room(last) + (CarRide[id] >= 0 ? Math.Min(CarTail[id] - OverhangM, target.Length - Net.WayStop[target.Way] - Room(last)) : 0f);
			if (CarS[last] < wanted && (CarSpeed[last] < 1f || CarRide[last] >= 0 || CarRide[id] >= 0)) return Full;
		}
		int node = Net.WayTo[lane.Way];
		int control = Net.WayControl[lane.Way];
		if (next.Ramp || (control == Net.Free && Net.NodeIn[node].Length < 3)) return Go;
		float halted = CarHalted[id];
		int rank = Rank(lane.Way);
		switch (control)
		{
			case Net.Light:
				if (rank < 0 && left < -0.3f && CarSpeed[id] > 1f) rank = 1; // over the line before it turned red
				if (rank < 0) return Red;
				// On yellow only who cannot stop any more, and who waited at the
				// line to turn left, once oncoming cars stop.
				if (rank == 1 && left > CarSpeed[id] * CarSpeed[id] / (2f * Braking) - 0.5f)
				{
					if (halted < 0f || next.Bend > -0.6f || Net.LightAt(lane.Way, Now + 1.8f) == 0) return Red;
					rank = 0;
				}
				break;
			case Net.Halt:
			case Net.HaltAll:
				if (halted < 0f || Now - halted < 0.7f) return Wait;
				break;
		}
		if (LetsIn(node, id))
		{
			int waiting = letIn[node];
			if (CarTrack[waiting] != lane)
			{
				// Waiting for room beyond: nobody else takes it, the rest may cross.
				letInFull.TryGetValue(node, out bool fullBeyond);
				if (fullBeyond)
				{
					if (CarNext[waiting].Target == next.Target) return Wait;
				}
				else if (Rank(CarTrack[waiting].Way) >= 0 && Net.Conflict(CarNext[waiting], next)) return Wait;
			}
		}
		if (target.ZoneOwner >= 0 && CarRide[id] != target.ZoneOwner && Fleet.ZoneOf(target) != null && target.Zone.X < ZoneM + Room(id))
			return Wait; // a tram is drawn across the start of that lane
		if (next.ZoneOwner >= 0 && CarRide[id] != next.ZoneOwner && Fleet.ZoneOf(next) != null)
			return Wait; // ... or across the junction
		if (People.Visible && (People.Blocks(next, left < CarSpeed[id] * CarSpeed[id] / (2f * Braking) - 0.5f) || Bikes.Blocks(id, lane, next, rank)))
			return Wait;
		foreach (var curve in Net.NodeCurves[node])
		{
			if (curve.Source == lane && curve.Tail < 0) continue; // it follows that one at a distance
			if (curve != next && (curve.Cars.Count > 0 || (curve.Tail >= 0 && Fleet.TailOn(curve) > 0f)) && Net.Conflict(curve, next)) return Wait;
			// A tram's long body swings wide of its lane in a turn: cars keep
			// out of where it sweeps.
			if (curve != next && curve.Source != lane && TramOn(curve) && Swept(curve, next)) return Wait;
		}
		if (CarRide[id] < 0 && Fleet.TramDrawnOver(next)) return Wait; // a tram's body lies across the way
		float gap = Mathf.Lerp(GapSeconds, ShortGapSeconds, Math.Clamp(CarWait[id] / 30f, 0f, 1f));
		foreach (int way in Net.NodeIn[node])
		{
			int otherRank = Rank(way);
			foreach (var other in Net.WayTracks[way])
			{
				if (other == lane) continue;
				foreach (int car in other.Cars)
				{
					var path = CarDecided[car] == 1 ? CarNext[car] : null;
					bool swept = path != null && IsTram(car) && Swept(path, next);
					if (CarDecided[car] == 1 && (path == null || (!Net.Conflict(path, next) && !swept))) continue; // ends here, or goes clear
					if (CarGo[car] == 1) return Wait;
					if (way == lane.Way) break;
					if (control == Net.HaltAll)
					{
						if (CarHalted[car] >= 0f && (CarHalted[car] < halted || (CarHalted[car] == halted && car < id))) return Wait;
						break;
					}
					// Who gives way: the lower rank; between equals, who turns left.
					if (otherRank < rank || (otherRank == rank && (next.Bend > -0.6f || (path != null && path.Bend < -0.6f)))) break;
					float speed = CarSpeed[car];
					if (speed < 0.5f)
					{
						// Oncoming cars starting off at a green light go first.
						if (otherRank == 2 && Net.WayControl[way] == Net.Light && CarHalted[car] >= 0f && CarWait[car] < 1f) return Wait;
						break;
					}
					float away = other.Length - CarS[car];
					if (otherRank == 1 && away - Net.WayStop[way] > speed * speed / (2f * ComfortBraking)) break; // stopping for the yellow
					if (away / Math.Max(speed, 4f) < gap) return Wait;
					break;
				}
			}
		}
		if (CarRide[id] >= 0)
		{
			var ride = Fleet.RideOf(CarRide[id]);
			if (!Fleet.Claim(ride, (ride.Step + 1) % ride.Plan.Steps.Length, CarWait[id] > LetInSeconds)) return Wait;
		}
		return Go;
	}

	bool IsTram(int id) => CarRide[id] >= 0 && Fleet.RideOf(CarRide[id]) is Ride ride && ride.Plan.Tram;

	/// Whether a tram is on a curve, or its tail still is.
	bool TramOn(Lane curve)
	{
		if (curve.Tail >= 0 && Fleet.TailOn(curve) > 0f && Fleet.RideOf(curve.Tail) is Ride ride && ride.Plan.Tram) return true;
		foreach (int car in curve.Cars)
			if (IsTram(car)) return true;
		return false;
	}

	/// Whether a tram taking curve `a` reaches, with its body's sections cutting
	/// inside the turn, a car taking `b` (or standing at its lane's end).
	bool Swept(Lane a, Lane b)
	{
		if (sweeps.TryGetValue((a, b), out bool known)) return known;
		float reach = Fleet.TramLength;
		var path = new List<Vector2>(Stretch(a.Source, a.Source.Length - reach, a.Source.Length));
		path.AddRange(a.Points);
		path.AddRange(Stretch(a.Target, 0f, Math.Min(reach, a.Target.Length)));
		var points = path.ToArray();
		var lengths = Geo.StationsOf(points);
		var other = new List<Vector2>(Stretch(b.Source, b.Source.Length - 6f, b.Source.Length));
		other.AddRange(b.Points);
		float each = reach / Fleet.TramSections;
		float front = Math.Min(reach, a.Source.Length);
		bool result = false;
		while (front <= lengths[^1] && !result)
		{
			for (int section = 0; section < Fleet.TramSections && !result; section++)
			{
				Vector2 p = Geo.Along(points, lengths, front - Fleet.CarFront - each * section);
				Vector2 q = Geo.Along(points, lengths, front - Fleet.CarFront - each * (section + 1));
				for (int i = 1; i < other.Count; i++)
					if (Geo.SegmentDistance(p, q, other[i - 1], other[i]) < Fleet.TramClearM)
					{
						result = true;
						break;
					}
			}
			front += 1.5f;
		}
		sweeps[(a, b)] = result;
		return result;
	}

	/// The points of a lane from `from` to `to` (m along it), every 2 m.
	static List<Vector2> Stretch(Lane lane, float from, float to)
	{
		var result = new List<Vector2>();
		for (float at = Math.Max(0f, from); at < to; at += 2f) result.Add(lane.PointAt(at));
		return result;
	}

	/// Whether no car, bus or cyclist but `except` is on a stretch of a lane or
	/// curve, or comes onto it before it can stop. `insist`: cars standing on it
	/// leave (they fade out).
	public bool ClearFor(Lane lane, Vector2 zone, int except, bool insist)
	{
		var feeding = new List<(Lane lane, float back)> { (lane, 0f) };
		if (lane.IsCurve)
		{
			// A curve: nobody on it, nor told to take it.
			if (lane.Source.Cars.Count > 0)
			{
				int id = lane.Source.Cars[0];
				if (CarGo[id] == 1 && CarNext[id] == lane && id != except) return false;
			}
		}
		else
		{
			foreach (var curve in Net.NodeCurves[Net.WayFrom[lane.Way]])
			{
				if (curve.Target != lane) continue;
				feeding.Add((curve, curve.Length));
				// Near the start: none may be left standing in the junction.
				if (zone.X < ZoneM + 12f)
				{
					if (curve.Cars.Count > 0) return false;
					if (curve.Source.Cars.Count > 0)
					{
						int id = curve.Source.Cars[0];
						if (CarGo[id] == 1 && CarNext[id] == curve) return false;
					}
				}
			}
		}
		bool clear = true;
		foreach (var (on, back) in feeding)
		{
			for (int pass = 0; pass < 2; pass++)
				foreach (int id in pass == 0 ? on.Cars : on.Bikes)
				{
					if (id == except) continue;
					bool car = CarTrack[id] != null;
					float s = CarS[id] - back;
					float front = s + (car ? 2.2f : 1f);
					float rear = s - (CarRide[id] >= 0 ? CarTail[id] : (car ? 2.2f : 1f));
					if (front > zone.X - 0.5f && rear < zone.Y + 0.5f)
					{
						if (insist && CarRide[id] < 0 && car && CarSpeed[id] < 0.5f) CarLeaving[id] = 1;
						clear = false;
						continue;
					}
					float speed = CarSpeed[id];
					if (s < zone.X && zone.X - ZoneM - s < speed * speed / (2f * ComfortBraking) + speed * 0.3f) clear = false;
				}
		}
		return clear;
	}

	/// Whether the others at a junction let in a bus or tram that is not `id`.
	bool LetsIn(int node, int id)
	{
		if (!letIn.TryGetValue(node, out int waiting) || waiting == id) return false;
		var lane = CarTrack[waiting];
		if (CarRide[waiting] >= 0 && lane != null && !lane.IsCurve && Net.WayTo[lane.Way] == node && CarWait[waiting] > LetInSeconds && CarNext[waiting] != null) return true;
		letIn.Remove(node);
		return false;
	}

	/// A way's standing at its junction: 2 goes first, 1 yellow light, 0 gives
	/// way, -1 red light.
	public int Rank(int way)
	{
		switch (Net.WayControl[way])
		{
			case Net.Free: return 2;
			case Net.Light:
				int light = Net.LightAt(way, Now);
				return light == 0 ? -1 : light == 1 ? 1 : 2;
		}
		return 0;
	}

	/// Count a car over the line; a queued street's next one waits its turn.
	void Release(int way)
	{
		if (queue[way] < 0.5f) return;
		float interval = 3600f / Math.Max(30f, flow[way]);
		if (wayCount[way] > Expected(way) * 1.15f + 1f) interval *= 0.5f; // the simulated queue is shorter already
		if (Net.WayControl[way] == Net.Light)
		{
			// A green light makes up for the red before it.
			nextRelease[way] = Math.Max(nextRelease[way] + interval, Now - Net.Cycle);
			return;
		}
		nextRelease[way] = Now - nextRelease[way] < interval ? Math.Max(Now, nextRelease[way] + interval) : Now + interval;
	}

	/// Notes each moving car's place after a step, for its streak.
	void TraceCars()
	{
		foreach (var lane in Active)
			foreach (int id in lane.Cars)
			{
				if (CarRide[id] >= 0 || carMove[id] != 0 || CarSpeed[id] < 0.5f) continue;
				(carWay[id] ??= new List<Vector2>()).Add(lane.PointAt(Math.Clamp(CarS[id], 0f, lane.Length)));
			}
	}
}
