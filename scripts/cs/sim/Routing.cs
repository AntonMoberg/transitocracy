using System;
using System.Threading.Tasks;
using Godot;
using GArray = Godot.Collections.Array;
using GDict = Godot.Collections.Dictionary;

namespace Transitocracy.Sim;

/// Routes between every pair of neighbourhoods over the main roads
/// (RoadGraph.route_pairs) and the travel times they make.
///
/// The road view (RoadGraph.routing_net) is edges between junctions: a road is
/// one edge, or a chain of them where junctions sit along it. A trip between two
/// neighbourhoods runs from one of up to TripNodes junctions spread over the
/// origin's access junctions to one spread over the destination's, the same in
/// both directions (RoadGraph._trip_node).
[GlobalClass]
public partial class Routing : RefCounted
{
	public const float Unreachable = 1000000f;
	public const float LocalAccessMinutes = 5f;
	const int TripNodes = 4;

	sealed class Net
	{
		public int Nodes;
		public int[] EdgeFrom, EdgeTo, EdgeLink;
		public float[] EdgeFraction;
		public int[] AdjStart, Adj; // per node: (edge << 1 | direction)
		public int[] AccessStart, Access; // per neighbourhood: its access junctions
		public int[] Gateway;
		public byte[] HasLayout;
		public int Count => Gateway.Length;

		public static Net From(GDict d)
		{
			var net = new Net
			{
				Nodes = d["node_count"].AsInt32(),
				EdgeFrom = d["edge_from"].AsInt32Array(),
				EdgeTo = d["edge_to"].AsInt32Array(),
				EdgeLink = d["edge_link"].AsInt32Array(),
				EdgeFraction = d["edge_fraction"].AsFloat32Array(),
				AccessStart = d["access_start"].AsInt32Array(),
				Access = d["access"].AsInt32Array(),
				Gateway = d["gateways"].AsInt32Array(),
				HasLayout = d["has_layout"].AsByteArray(),
			};
			var degree = new int[net.Nodes + 1];
			for (int e = 0; e < net.EdgeFrom.Length; e++)
			{
				degree[net.EdgeFrom[e]]++;
				degree[net.EdgeTo[e]]++;
			}
			net.AdjStart = new int[net.Nodes + 1];
			for (int n = 0; n < net.Nodes; n++) net.AdjStart[n + 1] = net.AdjStart[n] + degree[n];
			net.Adj = new int[net.AdjStart[net.Nodes]];
			var fill = (int[])net.AdjStart.Clone();
			for (int e = 0; e < net.EdgeFrom.Length; e++)
			{
				net.Adj[fill[net.EdgeFrom[e]]++] = e << 1;
				net.Adj[fill[net.EdgeTo[e]]++] = (e << 1) | 1;
			}
			return net;
		}

		public int TripNode(int neighbourhood, int other)
		{
			int start = AccessStart[neighbourhood], size = AccessStart[neighbourhood + 1] - start;
			if (size == 0) return Gateway[neighbourhood];
			return Access[start + (other % TripNodes) * size / TripNodes];
		}
	}

	/// Shortest trees, reusing buffers on each thread.
	sealed class Search
	{
		public float[] Distance;
		public int[] PrevNode, PrevEdge;
		bool[] done;
		int[] heapNode = new int[64];
		float[] heapCost = new float[64];
		int heapSize;

		public Search(int nodes)
		{
			Distance = new float[nodes];
			PrevNode = new int[nodes];
			PrevEdge = new int[nodes];
			done = new bool[nodes];
		}

		public void Run(Net net, float[] costs, ReadOnlySpan<int> sources)
		{
			Array.Fill(Distance, Unreachable);
			Array.Fill(PrevNode, -1);
			Array.Fill(PrevEdge, -1);
			Array.Clear(done);
			heapSize = 0;
			foreach (int s in sources)
			{
				Distance[s] = 0f;
				Push(s, 0f);
			}
			while (heapSize > 0)
			{
				int current = Pop();
				if (done[current]) continue;
				done[current] = true;
				float here = Distance[current];
				for (int a = net.AdjStart[current]; a < net.AdjStart[current + 1]; a++)
				{
					int entry = net.Adj[a];
					int edge = entry >> 1, dir = entry & 1;
					int next = dir == 0 ? net.EdgeTo[edge] : net.EdgeFrom[edge];
					float d = here + costs[net.EdgeLink[edge] * 2 + dir] * net.EdgeFraction[edge];
					if (d >= Distance[next]) continue;
					Distance[next] = d;
					PrevNode[next] = current;
					PrevEdge[next] = edge;
					Push(next, d);
				}
			}
		}

		void Push(int node, float cost)
		{
			if (heapSize == heapNode.Length)
			{
				Array.Resize(ref heapNode, heapSize * 2);
				Array.Resize(ref heapCost, heapSize * 2);
			}
			int i = heapSize++;
			while (i > 0)
			{
				int parent = (i - 1) >> 1;
				if (heapCost[parent] <= cost) break;
				heapNode[i] = heapNode[parent];
				heapCost[i] = heapCost[parent];
				i = parent;
			}
			heapNode[i] = node;
			heapCost[i] = cost;
		}

		int Pop()
		{
			int top = heapNode[0];
			int lastNode = heapNode[--heapSize];
			float lastCost = heapCost[heapSize];
			int i = 0;
			while (true)
			{
				int left = i * 2 + 1;
				if (left >= heapSize) break;
				int right = left + 1;
				int smaller = right < heapSize && heapCost[right] < heapCost[left] ? right : left;
				if (heapCost[smaller] >= lastCost) break;
				heapNode[i] = heapNode[smaller];
				heapCost[i] = heapCost[smaller];
				i = smaller;
			}
			heapNode[i] = lastNode;
			heapCost[i] = lastCost;
			return top;
		}
	}

	/// {times: Array[PackedFloat32Array] (origin -> destination minutes, with the
	/// neighbourhoods' own access minutes), routes: RouteTable or null}.
	/// `costs`: minutes per link and direction.
	public GDict Pairs(GDict netData, Vector2[] costs, float[] accessMinutes, bool withPaths)
	{
		var net = Net.From(netData);
		int count = net.Count;
		var linkCosts = new float[costs.Length * 2];
		for (int i = 0; i < costs.Length; i++)
		{
			linkCosts[i * 2] = costs[i].X;
			linkCosts[i * 2 + 1] = costs[i].Y;
		}
		var times = new float[count][];
		var paths = withPaths ? new int[count][][] : null;
		Parallel.For(0, count, () => new Search(net.Nodes), (origin, _, search) =>
		{
			var row = new float[count];
			var pathRow = withPaths ? new int[count][] : null;
			var trees = new System.Collections.Generic.Dictionary<int, (float[] d, int[] pn, int[] pe)>();
			(float[] d, int[] pn, int[] pe) Tree(int source)
			{
				if (trees.TryGetValue(source, out var tree)) return tree;
				if (source >= 0) search.Run(net, linkCosts, stackalloc int[] { source });
				else
				{
					// From every access junction: for pairs the trip junctions don't join.
					int start = net.AccessStart[origin], end = net.AccessStart[origin + 1];
					var sources = end > start ? net.Access.AsSpan(start, end - start) : new[] { net.Gateway[origin] }.AsSpan();
					search.Run(net, linkCosts, sources);
				}
				tree = ((float[])search.Distance.Clone(), withPaths ? (int[])search.PrevNode.Clone() : null, withPaths ? (int[])search.PrevEdge.Clone() : null);
				trees[source] = tree;
				return tree;
			}
			for (int destination = 0; destination < count; destination++)
			{
				int sourceNode = net.TripNode(origin, destination);
				var tree = Tree(sourceNode);
				int target = origin == destination ? sourceNode : net.TripNode(destination, origin);
				if (tree.d[target] >= Unreachable)
				{
					tree = Tree(-1);
					target = net.Gateway[destination];
					for (int a = net.AccessStart[destination]; a < net.AccessStart[destination + 1]; a++)
						if (tree.d[net.Access[a]] < tree.d[target]) target = net.Access[a];
				}
				float local = net.HasLayout[origin] != 0 ? accessMinutes[origin] + accessMinutes[destination] : LocalAccessMinutes;
				row[destination] = tree.d[target] < Unreachable ? local + tree.d[target] : Unreachable;
				if (withPaths)
				{
					int length = 0;
					for (int cursor = target; tree.pe[cursor] >= 0; cursor = tree.pn[cursor]) length++;
					var path = new int[length];
					int at = length;
					for (int cursor = target; tree.pe[cursor] >= 0; cursor = tree.pn[cursor])
					{
						int edge = tree.pe[cursor];
						int prior = tree.pn[cursor];
						path[--at] = (net.EdgeLink[edge] << 1) | (net.EdgeFrom[edge] == prior ? 0 : 1);
					}
					pathRow[destination] = path;
				}
			}
			times[origin] = row;
			if (withPaths) paths[origin] = pathRow;
			return search;
		}, _ => { });
		var result = new GDict();
		var rows = new GArray();
		foreach (var row in times) rows.Add(row);
		result["times"] = rows;
		result["routes"] = withPaths ? RouteTable.FromPaths(paths) : default(Variant);
		return result;
	}

	/// Minutes between each pair over the day, weighted by the trips of each
	/// hour; where hardly anyone goes, `fallback` (RoadTrafficCalculator.
	/// generalized_travel_times).
	public GArray WeightedTimes(GArray hourlyTrips, GArray hourlyMinutes, GArray fallback, float ownMinutes)
	{
		int hours = hourlyTrips.Count;
		int count = fallback.Count;
		var trips = new float[hours][][];
		var minutes = new float[hours][][];
		for (int h = 0; h < hours; h++)
		{
			trips[h] = Rows(hourlyTrips[h].AsGodotArray());
			minutes[h] = Rows(hourlyMinutes[h].AsGodotArray());
		}
		var free = Rows(fallback);
		var result = new float[count][];
		Parallel.For(0, count, origin =>
		{
			var row = new float[count];
			for (int destination = 0; destination < count; destination++)
			{
				if (origin == destination)
				{
					row[destination] = ownMinutes;
					continue;
				}
				double weighted = 0, total = 0;
				for (int h = 0; h < hours; h++)
				{
					float t = trips[h][origin][destination];
					weighted += t * minutes[h][origin][destination];
					total += t;
				}
				row[destination] = total > 0.01 ? (float)(weighted / total) : free[origin][destination];
			}
			result[origin] = row;
		});
		var rows = new GArray();
		foreach (var row in result) rows.Add(row);
		return rows;
	}

	/// The rows of a table (Array of PackedFloat32Array), copied out.
	internal static float[][] Rows(GArray table)
	{
		var rows = new float[table.Count][];
		for (int i = 0; i < rows.Length; i++) rows[i] = table[i].AsFloat32Array();
		return rows;
	}
}
