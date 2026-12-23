using System;
using System.Collections.Generic;
using Godot;

namespace Transitocracy.Traffic;

/// Cyclists (BikeLayer): as many as the simulation has riding at this hour.
/// They keep to the right edge of the outer lane, where cars pass them, and
/// take junctions by the cars' rules (TrafficCore.MayEnter), which look out
/// for them in turn (`Blocks`). They take car ids.
public sealed class Riders
{
	const int MaxBikes = 600;
	static readonly Vector2 Speed = new(3.6f, 5.2f), Stay = new(150f, 600f);
	const float SpacingM = 2.6f, Acceleration = 1.2f, Braking = 2.2f, FrontM = 0.9f, Height = 0.165f, Pedals = 2.2f;

	sealed class Rider
	{
		public int Id;
		public Lane Lane;
		public float Speed, Stay, Size, Phase, Side;
		public Color Tint;
		public Vector2 At = Vector2.Inf, Heading = Vector2.Right;
	}

	readonly TrafficCore layer;
	public float Target;
	readonly List<(int way, float sum)> starts = new();
	List<Rider> riders = new();
	List<Rider> ridersSpare = new(); // last step's list, reused
	float recount;
	readonly Rng random = new(11);
	public MultiMesh Mesh;
	float[] buffer = Array.Empty<float>();

	public Riders(TrafficCore layer) => this.layer = layer;
	public int Count => riders.Count;
	public IEnumerable<(int id, Lane lane)> All()
	{
		foreach (var rider in riders) yield return (rider.Id, rider.Lane);
	}

	public void SetWays(Footpaths footways)
	{
		starts.Clear();
		if (footways == null || layer.Net == null) return;
		float total = 0f;
		foreach (var walk in footways.Walks)
			if (walk.Weight > 0f && walk.Length > 25f && walk.Way >= 0 && layer.Net.WayNoCars[walk.Way] == 0)
			{
				total += walk.Weight;
				starts.Add((walk.Way, total));
			}
	}

	public void Clear()
	{
		foreach (var rider in riders)
		{
			rider.Lane.Bikes.Remove(rider.Id);
			layer.FreeId(rider.Id);
		}
		riders.Clear();
	}

	public void Step(float delta)
	{
		recount -= delta;
		if (recount <= 0f)
		{
			recount = 1f;
			int wanted = (int)MathF.Round(Math.Min(Target, MaxBikes));
			int add = riders.Count < wanted * 0.5f ? wanted - riders.Count : Math.Min(1, wanted - riders.Count);
			for (int i = 0; i < add; i++) Add();
			if (riders.Count > wanted * 1.15f + 1f) riders[random.Below(riders.Count)].Stay = 0f;
		}
		var kept = ridersSpare;
		kept.Clear();
		foreach (var rider in riders)
			if (Ride(rider, delta)) kept.Add(rider);
		ridersSpare = riders;
		ridersSpare.Clear();
		riders = kept;
	}

	bool Ride(Rider rider, float delta)
	{
		var net = layer.Net;
		int id = rider.Id;
		var lane = rider.Lane;
		bool onCurve = lane.IsCurve;
		rider.Stay -= delta;
		bool leaving = rider.Stay <= 0f && !onCurve;
		rider.Size = Math.Clamp(rider.Size + (leaving ? -delta : delta) / 0.6f, 0f, 1f);
		if (leaving && rider.Size <= 0f)
		{
			lane.Bikes.Remove(id);
			layer.FreeId(id);
			return false;
		}
		float s = layer.CarS[id];
		float speed = layer.CarSpeed[id];
		float ahead = float.PositiveInfinity;
		int place = lane.Bikes.IndexOf(id);
		if (place > 0) ahead = layer.CarS[lane.Bikes[place - 1]] - SpacingM;
		if (!onCurve && place <= 0)
		{
			if (layer.CarDecided[id] == 0)
			{
				layer.CarNext[id] = Choose(lane);
				layer.CarDecided[id] = 1;
			}
			var curve = layer.CarNext[id];
			if (curve == null)
			{
				// Only a highway from here.
				rider.Stay = Math.Min(rider.Stay, 0f);
				ahead = Math.Min(ahead, lane.Length);
			}
			else if (layer.CarGo[id] == 0)
			{
				float stop = lane.Length - net.WayStop[lane.Way] + TrafficCore.CarFront - FrontM;
				if (stop - s < speed * speed / (2f * Braking) + speed * 0.5f + 1f)
				{
					if (!HemmedIn(lane, curve) && layer.MayEnter(id, lane, curve, stop - s) == TrafficCore.Go) layer.CarGo[id] = 1;
					else
					{
						ahead = Math.Min(ahead, Math.Max(s, stop));
						if (speed < 0.5f)
						{
							layer.CarWait[id] += delta;
							if (layer.CarHalted[id] < 0f && stop - s < 1f) layer.CarHalted[id] = layer.Now;
							if (layer.CarWait[id] % 20f < delta) layer.CarDecided[id] = 0; // another way out
						}
					}
				}
			}
		}
		else if (onCurve && lane.Target.Bikes.Count > 0)
			ahead = Math.Min(ahead, lane.Length + layer.CarS[lane.Target.Bikes[^1]] - SpacingM);
		var held = onCurve ? lane.Target : lane;
		if (held.ZoneOwner >= 0 && layer.Fleet.ZoneOf(held) != null && !layer.Fleet.AheadOfOwner(held, s - (onCurve ? lane.Length : 0f)))
		{
			float from = held.Zone.X - 1.6f + (onCurve ? lane.Length : 0f);
			if (s < from + 1f) ahead = Math.Min(ahead, from);
		}
		float wanted = rider.Speed;
		if (ahead < float.PositiveInfinity) wanted = Math.Min(wanted, MathF.Sqrt(2f * Braking * 0.7f * Math.Max(0f, ahead - s)));
		speed = wanted > speed ? Math.Min(wanted, speed + Acceleration * delta) : Math.Max(wanted, speed - Braking * 2f * delta);
		float before = s;
		s += speed * delta;
		if (s > ahead)
		{
			s = Math.Max(before, ahead);
			speed = 0f;
		}
		rider.Phase += (s - before) * Pedals;
		layer.CarS[id] = s;
		layer.CarSpeed[id] = speed;
		if (s >= lane.Length && (onCurve || layer.CarGo[id] == 1))
		{
			var on = onCurve ? lane.Target : layer.CarNext[id];
			lane.Bikes.Remove(id);
			on.Bikes.Add(id);
			rider.Lane = on;
			layer.CarS[id] = s - lane.Length;
			layer.CarGo[id] = 0;
			layer.CarWait[id] = 0f;
			layer.CarHalted[id] = -1f;
			if (onCurve)
			{
				layer.CarDecided[id] = 0;
				layer.CarNext[id] = null;
			}
		}
		return true;
	}

	/// A way on, as the cars go, but no highways; null if there is none.
	Lane Choose(Lane lane)
	{
		var net = layer.Net;
		int node = net.WayTo[lane.Way];
		int way = layer.TurnsKnown(node) ? layer.PickWay(node, net.InRow(node, lane.Way)) : -1;
		if (way < 0 || net.WayHighway[way] == 1 || way == (lane.Way ^ 1) || net.WayTracks[way].Length == 0)
		{
			var options = new List<int>();
			foreach (int other in net.NodeOut[node])
				if (net.WayHighway[other] == 0 && other != (lane.Way ^ 1) && net.WayTracks[other].Length > 0) options.Add(other);
			if (options.Count == 0)
				foreach (int other in net.NodeOut[node])
					if (net.WayHighway[other] == 0 && net.WayTracks[other].Length > 0) options.Add(other);
			if (options.Count == 0) return null;
			way = options[random.Below(options.Count)];
		}
		return net.Curve(lane, net.WayTracks[way][^1]);
	}

	/// A car from their own street about to cross their path, or on it.
	bool HemmedIn(Lane lane, Lane next)
	{
		var net = layer.Net;
		foreach (var other in net.WayTracks[lane.Way])
			if (other.Cars.Count > 0)
			{
				int id = other.Cars[0];
				if (layer.CarGo[id] == 1 && layer.CarNext[id] != null && Swerves(layer.CarNext[id], next)) return true;
			}
		foreach (var curve in net.NodeCurves[net.WayTo[lane.Way]])
			if (curve.Source.Way == lane.Way && (curve.Cars.Count > 0 || layer.Fleet.TailOn(curve) > 0f) && Swerves(curve, next)) return true;
		return false;
	}

	/// Whether a car beside a cyclist cuts across: one turns further right
	/// than the other is going.
	static bool Swerves(Lane car, Lane bike) => car.Bend > bike.Bend + 0.3f;

	/// Whether cyclists are in the way of a car (or cyclist) `id` that wants to
	/// take `next`, or have the right of way and are nearly there.
	public bool Blocks(int id, Lane lane, Lane next, int rank)
	{
		var net = layer.Net;
		int node = net.WayTo[lane.Way];
		foreach (var curve in net.NodeCurves[node])
		{
			if (curve.Bikes.Count == 0 || curve == next || (curve.Bikes.Count == 1 && curve.Bikes[0] == id)) continue;
			if (curve.Source.Way == lane.Way)
			{
				if (Swerves(next, curve) || (Swerves(curve, next) && curve.Source != lane)) return true;
			}
			else if (net.Conflict(curve, next)) return true;
		}
		foreach (int way in net.NodeIn[node])
		{
			int otherRank = -2;
			foreach (var other in net.WayTracks[way])
				foreach (int bike in other.Bikes)
				{
					if (bike == id) continue;
					var path = layer.CarNext[bike];
					if (layer.CarGo[bike] == 1 && path != null && (way == lane.Way ? Swerves(next, path) : net.Conflict(path, next))) return true;
					float away = other.Length - net.WayStop[way] - layer.CarS[bike];
					if (away > 18f || layer.CarSpeed[bike] < 0.5f) continue;
					if (way == lane.Way)
					{
						// Turning right across one riding up alongside.
						if (next.Bend > 0.6f && away < 12f && layer.CarS[bike] < layer.CarS[id] + 3f && (path == null || Swerves(next, path))) return true;
						continue;
					}
					if (otherRank == -2) otherRank = layer.Rank(way);
					if (otherRank > rank && (path == null || net.Conflict(path, next))) return true;
					if (otherRank == rank && rank > 0 && next.Bend < -0.6f && (path == null || (path.Bend > -0.6f && net.Conflict(path, next)))) return true;
				}
		}
		return false;
	}

	void Add()
	{
		if (starts.Count == 0 || layer.Net == null) return;
		float pick = random.RandF() * starts[^1].sum;
		int lo = 0, hi = starts.Count - 1;
		while (lo < hi)
		{
			int mid = (lo + hi) / 2;
			if (starts[mid].sum < pick) lo = mid + 1; else hi = mid;
		}
		int way = starts[lo].way;
		if (way >= layer.Net.Ways || layer.Net.WayTracks[way].Length == 0) return;
		var lane = layer.Net.WayTracks[way][^1];
		float s = random.RandF() * Math.Max(1f, lane.Length - 15f);
		if (layer.Zoned(lane, s)) return;
		int place = 0;
		while (place < lane.Bikes.Count && layer.CarS[lane.Bikes[place]] > s) place++;
		if ((place > 0 && layer.CarS[lane.Bikes[place - 1]] - s < SpacingM) || (place < lane.Bikes.Count && s - layer.CarS[lane.Bikes[place]] < SpacingM)) return;
		int id = layer.TakeId();
		layer.CarS[id] = s;
		layer.CarTail[id] = 1f;
		lane.Bikes.Insert(place, id);
		riders.Add(new Rider
		{
			Id = id,
			Lane = lane,
			Speed = random.Range(Speed.X, Speed.Y),
			Stay = random.Range(Stay.X, Stay.Y),
			Tint = Walkers.Clothes[random.Below(Walkers.Clothes.Length)],
			Phase = random.RandF() * MathF.Tau,
			Side = random.Range(-0.1f, 0.1f),
		});
	}

	public void Draw(float delta)
	{
		if (Mesh == null) return;
		if (Mesh.InstanceCount < riders.Count)
		{
			Mesh.InstanceCount = Math.Max(64, (int)System.Numerics.BitOperations.RoundUpToPowerOf2((uint)riders.Count));
		}
		if (buffer.Length != Mesh.InstanceCount * 16) buffer = new float[Mesh.InstanceCount * 16];
		float ease = 1f - MathF.Exp(-delta * 9f);
		var net = layer.Net;
		for (int index = 0; index < riders.Count; index++)
		{
			var rider = riders[index];
			var lane = rider.Lane;
			float station = Math.Clamp(layer.CarS[rider.Id], 0f, lane.Length);
			Vector2 at = lane.PointAt(station);
			Vector2 along = (lane.PointAt(Math.Min(station + 0.5f, lane.Length)) - lane.PointAt(Math.Max(0f, station - 0.5f))).Normalized();
			float edge = lane.IsCurve ? Mathf.Lerp(net.WayEdge[lane.Source.Way], net.WayEdge[lane.Target.Way], station / Math.Max(0.01f, lane.Length)) : net.WayEdge[lane.Way];
			at += new Vector2(-along.Y, along.X) * (edge + rider.Side);
			if (rider.At != Vector2.Inf && rider.At.DistanceSquaredTo(at) < 64f)
			{
				at = rider.At.Lerp(at, delta > 0f ? Math.Max(ease, 0.2f) : 0f);
				along = rider.Heading.Lerp(along, ease).Normalized();
			}
			rider.At = at;
			rider.Heading = along;
			float size = Math.Max(0.01f, rider.Size);
			along *= size;
			int o = index * 16;
			buffer[o] = along.X; buffer[o + 1] = 0f; buffer[o + 2] = -along.Y; buffer[o + 3] = at.X;
			buffer[o + 4] = 0f; buffer[o + 5] = size; buffer[o + 6] = 0f; buffer[o + 7] = Height;
			buffer[o + 8] = along.Y; buffer[o + 9] = 0f; buffer[o + 10] = along.X; buffer[o + 11] = at.Y;
			buffer[o + 12] = rider.Tint.R; buffer[o + 13] = rider.Tint.G; buffer[o + 14] = rider.Tint.B; buffer[o + 15] = rider.Phase;
		}
		if (riders.Count > 0) Mesh.Buffer = buffer;
		Mesh.VisibleInstanceCount = riders.Count;
	}
}
