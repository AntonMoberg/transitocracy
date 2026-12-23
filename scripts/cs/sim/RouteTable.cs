using System;
using Godot;
using GArray = Godot.Collections.Array;

namespace Transitocracy.Sim;

/// The route between every pair of neighbourhoods (Routing.Pairs), as the
/// links it takes: each entry is link << 1 | direction (0 along the link).
/// Read only once made, so day and week forks share it.
[GlobalClass]
public partial class RouteTable : RefCounted
{
	int count;
	int[] start = { 0 }; // per pair (origin * count + destination), into edges
	int[] edges = Array.Empty<int>();

	public int Count => count;

	/// From each origin's routes in one array (`edges`, destinations in
	/// order) and their lengths.
	internal static RouteTable FromRows(int[][] edges, int[][] lengths)
	{
		var table = new RouteTable { count = edges.Length };
		table.start = new int[table.count * table.count + 1];
		int total = 0;
		for (int o = 0; o < table.count; o++)
			for (int d = 0; d < table.count; d++)
			{
				table.start[o * table.count + d] = total;
				total += lengths[o][d];
			}
		table.start[^1] = total;
		table.edges = new int[total];
		for (int o = 0, at = 0; o < table.count; o++)
		{
			edges[o].CopyTo(table.edges, at);
			at += edges[o].Length;
		}
		return table;
	}

	ReadOnlySpan<int> Span(int origin, int destination)
	{
		int pair = origin * count + destination;
		return edges.AsSpan(start[pair], start[pair + 1] - start[pair]);
	}

	/// The route from `origin` to `destination`: link << 1 | direction each.
	public int[] Path(int origin, int destination) =>
		origin < count && destination < count ? Span(origin, destination).ToArray() : Array.Empty<int>();

	/// Whether the route uses `link` (either way).
	public bool Uses(int origin, int destination, int link)
	{
		if (origin >= count || destination >= count) return false;
		foreach (int edge in Span(origin, destination))
			if (edge >> 1 == link) return true;
		return false;
	}

	/// The same routes for `newCount` neighbourhoods: the new ones have none.
	public RouteTable Extended(int newCount)
	{
		var table = new RouteTable { count = newCount, start = new int[newCount * newCount + 1] };
		var copy = new int[edges.Length];
		int at = 0;
		for (int o = 0; o < newCount; o++)
			for (int d = 0; d < newCount; d++)
			{
				table.start[o * newCount + d] = at;
				if (o < count && d < count)
				{
					var span = Span(o, d);
					span.CopyTo(copy.AsSpan(at));
					at += span.Length;
				}
			}
		table.start[^1] = at;
		table.edges = copy;
		return table;
	}

	/// Cars of each group pair (`grouped`: Array of PackedFloat32Array) added
	/// along the route between the groups' gateway neighbourhoods, the groups
	/// from `fromRow` to before `toRow`; the volume per link and direction.
	public Vector2[] Load(int[] gateways, GArray grouped, Vector2[] volume, int fromRow, int toRow)
	{
		int groups = gateways.Length;
		for (int og = fromRow; og < Math.Min(toRow, groups); og++)
		{
			var row = Routing.Row(grouped, og);
			for (int dg = 0; dg < groups; dg++)
			{
				float cars = row[dg];
				if (og == dg || cars < 0.00001f) continue;
				foreach (int edge in Span(gateways[og], gateways[dg]))
				{
					if ((edge & 1) == 0) volume[edge >> 1].X += cars;
					else volume[edge >> 1].Y += cars;
				}
			}
		}
		return volume;
	}

	/// Minutes added on the way between each pair of groups' gateways: the
	/// links' times less their free ones. Row major, groups x groups.
	public float[] Added(int[] gateways, Vector2[] times, Vector2[] free)
	{
		int groups = gateways.Length;
		var result = new float[groups * groups];
		for (int og = 0; og < groups; og++)
			for (int dg = 0; dg < groups; dg++)
			{
				float added = 0f;
				foreach (int edge in Span(gateways[og], gateways[dg]))
				{
					int link = edge >> 1;
					added += (edge & 1) == 0 ? times[link].X - free[link].X : times[link].Y - free[link].Y;
				}
				result[og * groups + dg] = added;
			}
		return result;
	}
}
