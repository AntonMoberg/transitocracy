using System;
using Godot;
using GArray = Godot.Collections.Array;

namespace Transitocracy.Sim;

/// The day's figures recorded at midnight (AreaSummaries).
[GlobalClass]
public partial class Summaries : RefCounted
{
	/// Length-weighted peak use of the roads touching each city
	/// (AreaSummaries._road_use_by_city): per link its busiest direction in
	/// the busiest of `hours` against its capacity, at most 2. `linkCity`: the
	/// city of each link (-1: none), `hourlyVolumes`: cars an hour per link and
	/// direction for each hour of the day. Returns per city the weighted sum,
	/// then per city the length.
	public float[] RoadUse(int[] linkCity, float[] capacity, float[] length, GArray hourlyVolumes, int[] hours, int cities)
	{
		var result = new float[2 * cities];
		var volumes = new Vector2[hours.Length][];
		for (int h = 0; h < hours.Length; h++)
		{
			using var value = hourlyVolumes[hours[h]];
			volumes[h] = value.AsVector2Array();
		}
		for (int link = 0; link < linkCity.Length; link++)
		{
			int city = linkCity[link];
			if (city < 0) continue;
			double peak = 0;
			foreach (var row in volumes)
				if (link < row.Length)
					peak = Math.Max(peak, Math.Max((double)row[link].X, row[link].Y) / Math.Max(1.0, capacity[link]));
			// As GDScript did it: in doubles, kept as floats.
			result[city] = (float)(result[city] + length[link] * Math.Min(2.0, peak));
			result[cities + city] = (float)(result[cities + city] + (double)length[link]);
		}
		return result;
	}
}
