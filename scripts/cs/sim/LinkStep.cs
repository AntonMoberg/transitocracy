using System;
using Godot;
using GDict = Godot.Collections.Dictionary;

namespace Transitocracy.Sim;

/// A step of the main roads' queues (MultiScaleTraffic._advance_links): each
/// link takes what arrives in the step and lets through what it and the
/// junctions at its ends can, in proportion where a junction is over full.
/// What stays queues; its time costs the free time plus the queue's wait.
///
/// Setup holds what stays the same through an hour; Step is given what
/// changes from step to step and returns the new values.
[GlobalClass]
public partial class LinkStep : RefCounted
{
	// Junction controls (TrafficLanes): waits by control, phase, traffic.
	const int GiveWay = 1, Halt = 2, HaltAll = 3, Light = 4;
	const float Cycle = 36f, MaxWait = 90f, AllStopFlow = 1400f;
	static readonly float[] Green = { 16f, 11f };

	int links, nodes;
	float[] capacity, junctionCapacity, length;
	int[] to, from;
	Vector2[] driving, usual;
	int[] rivals, places;
	float[] fixedTraffic;
	// Revenue per car: tolls to the road's owner, congestion fees to the city
	// entered (only where its fee applies this hour). Area ids, -1 for none.
	float[] tollForward, tollReverse, feeForward, feeReverse;
	int[] tollArea, feeAreaForward, feeAreaReverse;

	public int Hour = -1;

	public void Setup(GDict d)
	{
		capacity = d["capacity"].AsFloat32Array();
		to = d["to"].AsInt32Array();
		from = d["from"].AsInt32Array();
		junctionCapacity = d["junction_capacity"].AsFloat32Array();
		length = d["length"].AsFloat32Array();
		driving = d["driving"].AsVector2Array();
		usual = d["usual"].AsVector2Array();
		rivals = d["rivals"].AsInt32Array();
		places = d["places"].AsInt32Array();
		fixedTraffic = d["fixed"].AsFloat32Array();
		tollForward = d["toll_forward"].AsFloat32Array();
		tollReverse = d["toll_reverse"].AsFloat32Array();
		tollArea = d["toll_area"].AsInt32Array();
		feeForward = d["fee_forward"].AsFloat32Array();
		feeReverse = d["fee_reverse"].AsFloat32Array();
		feeAreaForward = d["fee_area_forward"].AsInt32Array();
		feeAreaReverse = d["fee_area_reverse"].AsInt32Array();
		Hour = d["hour"].AsInt32();
		links = capacity.Length;
		nodes = junctionCapacity.Length;
	}

	// What the steps carry from one to the next, kept here so each step is
	// sent only what GDScript changed (the Set* calls), and buffers reused.
	// Typed arguments and results only: a Godot dictionary or Variant made
	// here would leave a finalizer for the C# collector, and a step runs up to
	// a hundred times a second.
	Vector2[] queues, arriving, lastServed, servedBin, servedHour, timeBin;
	Vector2[] free, provisional, lastArrivals, served, speed;
	float[] nodeLoad, nodeScale;
	readonly System.Collections.Generic.Dictionary<int, double> revenue = new();
	float peak;
	double cars;

	public void SetQueues(Vector2[] value) => queues = value;
	public void SetArriving(Vector2[] value) => arriving = value; // cars an hour
	public void SetLastServed(Vector2[] value) => lastServed = value;
	public void SetServedBin(Vector2[] value) => servedBin = value;
	public void SetServedHour(Vector2[] value) => servedHour = value;
	public void SetTimeBin(Vector2[] value) => timeBin = value;

	public Vector2[] Queues() => queues;
	public Vector2[] ServedBin() => servedBin;
	public Vector2[] ServedHour() => servedHour;
	public Vector2[] TimeBin() => timeBin;
	public Vector2[] Arrivals() => lastArrivals; // cars an hour arriving
	public Vector2[] Served() => lastServed; // cars an hour let through
	public Vector2[] Speed() => speed; // km/h
	/// The most a link was asked for against its capacity in the last step.
	public float Peak() => peak;
	/// Cars let through in all in the last step.
	public double Cars() => cars;
	/// The last step's revenue: area ids, and money for each.
	public int[] RevenueAreas()
	{
		var areas = new int[revenue.Count];
		revenue.Keys.CopyTo(areas, 0);
		return areas;
	}
	public double[] RevenueMoney()
	{
		var money = new double[revenue.Count];
		revenue.Values.CopyTo(money, 0);
		return money;
	}

	/// A step of `fraction` of an hour, from what was set (all of it before
	/// the first step) or the last step left.
	public void Step(float fraction)
	{
		if (free == null || free.Length != links)
		{
			free = new Vector2[links];
			provisional = new Vector2[links];
			lastArrivals = new Vector2[links];
			served = new Vector2[links];
			speed = new Vector2[links];
		}
		if (nodeLoad == null || nodeLoad.Length != nodes)
		{
			nodeLoad = new float[nodes];
			nodeScale = new float[nodes];
		}
		Waits(lastServed, free);
		for (int i = 0; i < links; i++) free[i] += driving[i];
		Array.Clear(nodeLoad);
		for (int i = 0; i < links; i++)
		{
			Vector2 available = queues[i] + arriving[i] * fraction;
			float limit = capacity[i] * fraction;
			var candidate = new Vector2(MathF.Min(available.X, limit), MathF.Min(available.Y, limit));
			provisional[i] = candidate;
			nodeLoad[to[i]] += candidate.X;
			nodeLoad[from[i]] += candidate.Y;
		}
		for (int n = 0; n < nodes; n++)
			nodeScale[n] = MathF.Min(1f, junctionCapacity[n] * fraction / MathF.Max(0.000001f, nodeLoad[n]));
		revenue.Clear();
		peak = 0f;
		cars = 0;
		float perStep = MathF.Max(0.000001f, fraction);
		for (int i = 0; i < links; i++)
		{
			float cap = capacity[i];
			Vector2 arrivals = arriving[i] * fraction;
			Vector2 candidate = provisional[i];
			var through = new Vector2(candidate.X * nodeScale[to[i]], candidate.Y * nodeScale[from[i]]);
			Vector2 remaining = queues[i] + arrivals - through;
			queues[i] = remaining;
			servedBin[i] += through;
			servedHour[i] += through;
			lastArrivals[i] = arrivals / perStep;
			served[i] = through / perStep;
			var minutes = new Vector2(free[i].X + 60f * remaining.X / MathF.Max(1f, cap), free[i].Y + 60f * remaining.Y / MathF.Max(1f, cap));
			timeBin[i] = minutes;
			speed[i] = new Vector2(length[i] * 60f / MathF.Max(0.01f, minutes.X), length[i] * 60f / MathF.Max(0.01f, minutes.Y));
			peak = MathF.Max(peak, MathF.Max(arrivals.X, arrivals.Y) / MathF.Max(1f, cap * fraction));
			if (tollArea[i] >= 0 && (tollForward[i] != 0f || tollReverse[i] != 0f))
				Add(revenue, tollArea[i], through.X * tollForward[i] + through.Y * tollReverse[i]);
			if (feeAreaForward[i] >= 0) Add(revenue, feeAreaForward[i], through.X * feeForward[i]);
			if (feeAreaReverse[i] >= 0) Add(revenue, feeAreaReverse[i], through.Y * feeReverse[i]);
			cars += through.X + through.Y;
		}
		// The served counts become the next step's last_served, which the step
		// keeps (the arrays returned are copies).
		(lastServed, served) = (served, lastServed ?? new Vector2[links]);
		if (served.Length != links) served = new Vector2[links];
	}

	static void Add(System.Collections.Generic.Dictionary<int, double> revenue, int area, float value)
	{
		revenue.TryGetValue(area, out double had);
		revenue[area] = had + value;
	}

	/// Minutes lost at each link's end in the last step's traffic
	/// (JunctionDelays.now).
	void Waits(Vector2[] flows, Vector2[] result)
	{
		if (flows == null || flows.Length != usual.Length)
		{
			Array.Copy(usual, result, Math.Min(usual.Length, result.Length));
			return;
		}
		Array.Clear(result);
		for (int index = 0; index < places.Length / 4; index++)
		{
			int at = index * 4;
			float traffic = fixedTraffic[index];
			for (int rival = places[at + 2]; rival < places[at + 3]; rival++)
			{
				int r = rivals[rival];
				traffic += (r & 1) == 0 ? flows[r >> 1].X : flows[r >> 1].Y;
			}
			int link = places[at] >> 1;
			float wait = WaitSeconds(places[at + 1] >> 1, places[at + 1] & 1, traffic) / 60f;
			if ((places[at] & 1) == 0) result[link].X += wait;
			else result[link].Y += wait;
		}
	}

	/// Seconds a car waits at the end of a way (TrafficLanes.wait_seconds).
	public static float WaitSeconds(int control, int phase, float traffic)
	{
		switch (control)
		{
			case Light:
				float red = Cycle - Green[phase];
				return red * red / (2f * Cycle) + 3f;
			case Halt: return MathF.Min(MaxWait, 5f + GapWait(traffic, 6f));
			case GiveWay: return MathF.Min(MaxWait, 2f + GapWait(traffic, 5f));
			case HaltAll: return MathF.Min(MaxWait, 5f + 2f / MathF.Max(0.02f, 1f - traffic / AllStopFlow));
		}
		return 0f;
	}

	static float GapWait(float traffic, float gap)
	{
		float rate = MathF.Min(traffic, 3600f) / 3600f;
		return rate < 0.0001f ? 0f : (MathF.Exp(rate * gap) - 1f) / rate - gap;
	}
}
