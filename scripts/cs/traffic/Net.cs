using System;
using System.Collections.Generic;
using Godot;

namespace Transitocracy.Traffic;

/// A line cars follow: a lane of a way, or a curve through a junction
/// (TrafficLanes.Track).
public sealed class Lane
{
	public Vector2[] Points;
	public float[] Stations;
	public float Length;
	public int Way = -1;
	public int Index; // the lane's place in its way; transit lanes from Net.TransitLane
	public string Key = "";
	public byte Kind; // Net.Car, Bus or Tram
	public float Offset; // from the street's centre line (m)
	/// Curves: the lane it leads to and comes from, the speed its turn
	/// allows (m/s), its bend (radians, right positive), whether cars fade
	/// through (highway ramps).
	public Lane Target;
	public Lane Source;
	public float TurnSpeed = float.PositiveInfinity;
	public float Bend;
	public bool Ramp;
	/// Curves: their place in Net.Curves; lanes: the curve last taken into them.
	public int CurveId = -1;
	/// Ids, furthest along first.
	public readonly List<int> Cars = new();
	public readonly List<int> Bikes = new();
	public bool Active;
	/// The last bus or tram to leave it (its ride number, and its odometer then).
	public int Tail = -1;
	public float TailOdo;
	/// A stretch a tram is drawn across though it is not its lane.
	public int ZoneOwner = -1;
	public Vector2 Zone;

	public bool IsCurve => Target != null;

	public void SetPoints(Vector2[] points)
	{
		Points = points;
		Stations = new float[points.Length];
		float length = 0f;
		for (int i = 1; i < points.Length; i++)
		{
			length += points[i - 1].DistanceTo(points[i]);
			Stations[i] = length;
		}
		Length = length;
	}

	public Vector2 HeadingAtStart() => (Points[1] - Points[0]).Normalized();
	public Vector2 HeadingAtEnd() => (Points[^1] - Points[^2]).Normalized();

	/// The point `s` metres along it, clamped to its ends.
	public Vector2 PointAt(float s) => Geo.Along(Points, Stations, s);
}

/// Polylines with cumulative stations.
public static class Geo
{
	public static Vector2 Along(Vector2[] points, float[] stations, float s)
	{
		if (points.Length == 1) return points[0];
		int index = Array.BinarySearch(stations, s);
		if (index < 0) index = ~index;
		index = Math.Clamp(index, 1, points.Length - 1);
		float span = Math.Max(0.001f, stations[index] - stations[index - 1]);
		return points[index - 1].Lerp(points[index], Math.Clamp((s - stations[index - 1]) / span, 0f, 1f));
	}

	public static float[] StationsOf(Vector2[] points)
	{
		var result = new float[points.Length];
		for (int i = 1; i < points.Length; i++) result[i] = result[i - 1] + points[i - 1].DistanceTo(points[i]);
		return result;
	}

	/// Where a point lies by a polyline: (s along it, how far to its right,
	/// how far from it) (ParkedCarsSpots.project).
	public static Vector3 Project(Vector2[] points, float[] stations, Vector2 at)
	{
		var best = new Vector3(0f, 0f, float.PositiveInfinity);
		for (int i = 1; i < points.Length; i++)
		{
			Vector2 a = points[i - 1];
			Vector2 segment = points[i] - a;
			float length = segment.Length();
			if (length < 0.001f) continue;
			Vector2 along = segment / length;
			float t = Math.Clamp((at - a).Dot(along), 0f, length);
			float distance = at.DistanceTo(a + along * t);
			if (distance < best.Z) best = new Vector3(stations[i - 1] + t, along.Cross(at - a), distance);
		}
		return best;
	}

	/// The nearest distance between two segments.
	public static float SegmentDistance(Vector2 p1, Vector2 q1, Vector2 p2, Vector2 q2)
	{
		var near = Geometry2D.GetClosestPointsBetweenSegments(p1, q1, p2, q2);
		return near[0].DistanceTo(near[1]);
	}
}

/// The lanes the animated traffic drives on (TrafficLanes), with signs and
/// lights.
public sealed class Net
{
	public const byte Car = 0, Bus = 1, Tram = 2;
	public const int TransitLane = 100;
	public const byte Free = 0, GiveWay = 1, Halt = 2, HaltAll = 3, Light = 4;
	public const byte LeftOnly = 1, RightOnly = 2;
	public static readonly float[] Green = { 16f, 11f };
	public const float Yellow = 3f, AllRed = 1.5f, Cycle = 36f, MaxWait = 90f, AllStopFlow = 1400f;
	public const float Clearance = 2.3f;

	public Vector2[] NodePoints;
	public int[][] NodeIn, NodeOut;
	public float[] NodeOffset;
	public List<Lane>[] NodeCurves;

	public int[] WayFrom, WayTo, WaySource;
	public float[] WaySpeed, WayLength, WayStop, WayEdge;
	public byte[] WayControl, WayPhase, WayPocket, WayNoCars, WayHighway;
	public Lane[][] WayTracks; // car lanes, from the centre line out
	public Lane[][] WayTransit;
	public readonly List<Lane> Curves = new();
	readonly Dictionary<(int, int, int, int), Lane> curveLookup = new();
	readonly Dictionary<long, bool> conflicts = new();
	int[][] rivals;

	public int Ways => WayFrom.Length;
	public int Nodes => NodePoints.Length;

	/// From the arrays TrafficLayer exports from a TrafficLanes.
	public static Net From(Godot.Collections.Dictionary data)
	{
		var net = new Net();
		net.NodePoints = data["node_points"].AsVector2Array();
		var nodeIn = data["node_in"].AsGodotArray();
		var nodeOut = data["node_out"].AsGodotArray();
		int nodes = net.NodePoints.Length;
		net.NodeIn = new int[nodes][];
		net.NodeOut = new int[nodes][];
		net.NodeCurves = new List<Lane>[nodes];
		for (int n = 0; n < nodes; n++)
		{
			net.NodeIn[n] = nodeIn[n].AsInt32Array();
			net.NodeOut[n] = nodeOut[n].AsInt32Array();
			net.NodeCurves[n] = new List<Lane>();
		}
		net.WayFrom = data["way_from"].AsInt32Array();
		net.WayTo = data["way_to"].AsInt32Array();
		net.WaySource = data["way_source"].AsInt32Array();
		net.WaySpeed = data["way_speed"].AsFloat32Array();
		net.WayLength = data["way_length"].AsFloat32Array();
		net.WayEdge = data["way_edge"].AsFloat32Array();
		net.WayPocket = data["way_pocket"].AsByteArray();
		net.WayNoCars = data["way_no_cars"].AsByteArray();
		net.WayHighway = data["way_highway"].AsByteArray();
		net.SetControls(data);
		int ways = net.WayFrom.Length;
		var points = data["track_points"].AsVector2Array();
		var starts = data["track_start"].AsInt32Array();
		var trackWay = data["track_way"].AsInt32Array();
		var trackLane = data["track_lane"].AsInt32Array();
		var trackOffset = data["track_offset"].AsFloat32Array();
		var trackKind = data["track_kind"].AsByteArray();
		var trackKey = data["track_key"].AsStringArray();
		var carLanes = new List<Lane>[ways];
		var transitLanes = new List<Lane>[ways];
		for (int w = 0; w < ways; w++)
		{
			carLanes[w] = new List<Lane>();
			transitLanes[w] = new List<Lane>();
		}
		for (int t = 0; t < trackWay.Length; t++)
		{
			var lane = new Lane
			{
				Way = trackWay[t],
				Index = trackLane[t],
				Offset = trackOffset[t],
				Kind = trackKind[t],
				Key = trackKey[t],
			};
			lane.SetPoints(points[starts[t]..starts[t + 1]]);
			(lane.Index >= TransitLane ? transitLanes : carLanes)[lane.Way].Add(lane);
		}
		net.WayTracks = new Lane[ways][];
		net.WayTransit = new Lane[ways][];
		for (int w = 0; w < ways; w++)
		{
			carLanes[w].Sort((a, b) => a.Index.CompareTo(b.Index));
			transitLanes[w].Sort((a, b) => a.Index.CompareTo(b.Index));
			net.WayTracks[w] = carLanes[w].ToArray();
			net.WayTransit[w] = transitLanes[w].ToArray();
		}
		return net;
	}

	/// Signs, lights and stop lines, which change without new lanes (the
	/// player's choices, the painted lines placed). True if any changed.
	public bool SetControls(Godot.Collections.Dictionary data)
	{
		var control = data["way_control"].AsByteArray();
		var phase = data["way_phase"].AsByteArray();
		var offset = data["node_offset"].AsFloat32Array();
		var stop = data["way_stop"].AsFloat32Array();
		bool changed = WayControl == null || !control.AsSpan().SequenceEqual(WayControl) || !phase.AsSpan().SequenceEqual(WayPhase) || !offset.AsSpan().SequenceEqual(NodeOffset) || !stop.AsSpan().SequenceEqual(WayStop);
		if (!changed) return false;
		WayControl = control;
		WayPhase = phase;
		NodeOffset = offset;
		WayStop = stop;
		rivals = null;
		return true;
	}

	/// The lane of a way by its index (transit lanes from TransitLane); null if none.
	public Lane LaneOf(int way, int index)
	{
		if (way < 0 || way >= Ways) return null;
		foreach (var lane in index >= TransitLane ? WayTransit[way] : WayTracks[way])
			if (lane.Index == index) return lane;
		return null;
	}

	/// The light a way sees at `time`: 2 green, 1 yellow, 0 red.
	public int LightAt(int way, float time)
	{
		float at = Mathf.PosMod(time + NodeOffset[WayTo[way]], Cycle);
		int phase = WayPhase[way];
		if (phase == 1) at -= Green[0] + Yellow + AllRed;
		if (at < 0f) return 0;
		if (at < Green[phase]) return 2;
		return at < Green[phase] + Yellow ? 1 : 0;
	}

	/// Seconds an average car loses at the end of a way with `traffic` cars an
	/// hour on the ways it lets by.
	public static float WaitSeconds(int control, int phase, float traffic)
	{
		switch (control)
		{
			case Light:
				float red = Cycle - Green[phase];
				return red * red / (2f * Cycle) + 3f;
			case Halt: return Math.Min(MaxWait, 5f + GapWait(traffic, 6f));
			case GiveWay: return Math.Min(MaxWait, 2f + GapWait(traffic, 5f));
			case HaltAll: return Math.Min(MaxWait, 5f + 2f / Math.Max(0.02f, 1f - traffic / AllStopFlow));
		}
		return 0f;
	}

	static float GapWait(float traffic, float gap)
	{
		float rate = Math.Min(traffic, 3600f) / 3600f;
		return rate < 0.0001f ? 0f : (MathF.Exp(rate * gap) - 1f) / rate - gap;
	}

	/// The ways whose cars a way lets by at its end.
	public int[] Rivals(int way)
	{
		if (rivals == null)
		{
			var found = new int[Ways][];
			for (int w = 0; w < Ways; w++)
			{
				var list = new List<int>();
				if (WayControl[w] != Free && WayControl[w] != Light)
					foreach (int other in NodeIn[WayTo[w]])
						if (other != w && (WayControl[w] == HaltAll || WayControl[other] == Free)) list.Add(other);
				found[w] = list.ToArray();
			}
			rivals = found;
		}
		return rivals[way];
	}

	/// Whether cars on two curves through a junction would meet.
	public bool Conflict(Lane a, Lane b)
	{
		long key = ((long)Math.Min(a.CurveId, b.CurveId) << 32) | (uint)Math.Max(a.CurveId, b.CurveId);
		if (conflicts.TryGetValue(key, out bool known)) return known;
		bool result = false;
		for (int i = 1; i < a.Points.Length && !result; i++)
			for (int j = 1; j < b.Points.Length && !result; j++)
				result = Geo.SegmentDistance(a.Points[i - 1], a.Points[i], b.Points[j - 1], b.Points[j]) < Clearance;
		conflicts[key] = result;
		return result;
	}

	/// The curve from a lane into a lane of another way, made when first
	/// driven (TrafficLanes.curve: the same shape).
	public Lane Curve(Lane from, Lane to)
	{
		var key = (from.Way, from.Index, to.Way, to.Index);
		if (curveLookup.TryGetValue(key, out var known)) return known;
		Vector2 a = from.Points[^1];
		Vector2 b = to.Points[0];
		Vector2 leaving = from.HeadingAtEnd();
		Vector2 entering = to.HeadingAtStart();
		float handle = Math.Max(a.DistanceTo(b) * 0.39f, 1f);
		var line = new Vector2[9];
		for (int step = 0; step < 9; step++)
			line[step] = a.BezierInterpolate(a + leaving * handle, b - entering * handle, b, step / 8f);
		var result = new Lane { Way = to.Way, Index = to.Index, Target = to, Source = from, Kind = to.Kind };
		result.SetPoints(line);
		result.Bend = leaving.AngleTo(entering);
		float bend = Math.Abs(result.Bend);
		if (bend > 0.2f) result.TurnSpeed = Math.Clamp(MathF.Sqrt(2.5f * result.Length / bend), 2.5f, 25f);
		result.Ramp = (WayHighway[from.Way] == 1) != (WayHighway[to.Way] == 1);
		result.CurveId = Curves.Count;
		Curves.Add(result);
		NodeCurves[WayTo[from.Way]].Add(result);
		curveLookup[key] = result;
		return result;
	}

	/// Turn shares at a junction (TrafficLanes.turns): for each way in, cars an
	/// hour by each way out and, last, those ending there; the final row is
	/// the trips starting there.
	/// `into`: the node's last rows, filled again when they have its shape (the
	/// street readings come every few seconds for every junction in view).
	public float[][] Turns(int node, float[] flow, float[][] into = null)
	{
		int[] entering = NodeIn[node];
		int[] leaving = NodeOut[node];
		float totalIn = 0f, totalOut = 0f;
		foreach (int way in entering) totalIn += flow[way];
		foreach (int way in leaving) totalOut += flow[way];
		bool reuse = into != null && into.Length == entering.Length + 1 && into[0].Length == leaving.Length + 1;
		var rows = reuse ? into : new float[entering.Length + 1][];
		for (int row = 0; row < rows.Length; row++)
		{
			bool starting = row == entering.Length;
			var values = reuse ? rows[row] : new float[leaving.Length + 1];
			for (int c = 0; c < leaving.Length; c++)
				values[c] = flow[leaving[c]] * (!starting && leaving[c] / 2 == entering[row] / 2 ? 0.0001f : 1f);
			values[leaving.Length] = starting ? 0f : Math.Max(0f, totalIn - totalOut);
			rows[row] = values;
		}
		for (int pass = 0; pass < 12; pass++)
		{
			for (int row = 0; row < rows.Length; row++)
			{
				float wanted = row < entering.Length ? flow[entering[row]] : Math.Max(0f, totalOut - totalIn);
				float sum = 0f;
				foreach (float v in rows[row]) sum += v;
				float scale = sum > 0f ? wanted / sum : 0f;
				for (int c = 0; c <= leaving.Length; c++) rows[row][c] *= scale;
			}
			for (int c = 0; c <= leaving.Length; c++)
			{
				float wanted = c < leaving.Length ? flow[leaving[c]] : Math.Max(0f, totalIn - totalOut);
				float sum = 0f;
				foreach (var row in rows) sum += row[c];
				if (sum > 0f)
					foreach (var row in rows) row[c] *= wanted / sum;
			}
		}
		return rows;
	}

	public int InRow(int node, int way) => Array.IndexOf(NodeIn[node], way);
}
