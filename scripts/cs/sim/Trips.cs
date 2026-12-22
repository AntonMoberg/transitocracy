using System;
using System.Threading.Tasks;
using Godot;
using GArray = Godot.Collections.Array;

namespace Transitocracy.Sim;

/// The day's trip tables between neighbourhoods (TripFlowCalculator.build).
[GlobalClass]
public partial class Trips : RefCounted
{
	/// Commuters from each home to each workplace: a gravity model by travel
	/// time (`decay` minutes), balanced so homes send `rowTargets` and jobs take
	/// `columnTargets`, within `passes` passes or half a percent.
	public GArray Commutes(GArray travelTimes, float[] rowTargets, float[] columnTargets, float decay, int passes, float unreachable)
	{
		var times = Routing.Rows(travelTimes);
		int count = times.Length;
		var table = new double[count][];
		for (int o = 0; o < count; o++)
		{
			var row = new double[count];
			for (int d = 0; d < count; d++)
			{
				float minutes = times[o][d];
				row[d] = minutes < unreachable ? Math.Max(Math.Exp(-minutes / decay), 0.000001) : 0.0;
			}
			table[o] = row;
		}
		double totalRows = 0;
		foreach (float target in rowTargets) totalRows += target;
		if (totalRows > 0)
		{
			var columnSum = new double[count];
			for (int pass = 0; pass < passes; pass++)
			{
				Parallel.For(0, count, o =>
				{
					var row = table[o];
					double sum = 0;
					for (int d = 0; d < count; d++) sum += row[d];
					double scale = rowTargets[o] / Math.Max(sum, 0.000001);
					for (int d = 0; d < count; d++) row[d] *= scale;
				});
				Array.Clear(columnSum);
				for (int o = 0; o < count; o++)
				{
					var row = table[o];
					for (int d = 0; d < count; d++) columnSum[d] += row[d];
				}
				var columnScale = new double[count];
				for (int d = 0; d < count; d++) columnScale[d] = columnTargets[d] / Math.Max(columnSum[d], 0.000001);
				Parallel.For(0, count, o =>
				{
					var row = table[o];
					for (int d = 0; d < count; d++) row[d] *= columnScale[d];
				});
				if (pass % 10 == 9)
				{
					double largest = 0;
					for (int o = 0; o < count; o++)
					{
						double actual = 0;
						foreach (double v in table[o]) actual += v;
						largest = Math.Max(largest, Math.Abs(actual - rowTargets[o]) / Math.Max(1.0, rowTargets[o]));
					}
					if (largest < 0.005) break;
				}
			}
		}
		else
			foreach (var row in table) Array.Clear(row);
		var rows = new GArray();
		foreach (var row in table)
		{
			var floats = new float[count];
			for (int d = 0; d < count; d++) floats[d] = (float)row[d];
			rows.Add(floats);
		}
		return rows;
	}

	/// Visits from each neighbourhood, `visits[o]` in all, spread over
	/// destinations by `weight[d]` and travel time: weight * exp(-(minutes +
	/// (spend[o] * rate[d] + fee[d]) / 0.40) / decay), times `ownWeight` for
	/// visits within the neighbourhood itself.
	public GArray Gravity(GArray travelTimes, float[] weight, float[] spend, float[] rate, float[] fee, float[] visits, float ownWeight, float decay)
	{
		var times = Routing.Rows(travelTimes);
		int count = times.Length;
		var result = new float[count][];
		Parallel.For(0, count, o =>
		{
			var row = new float[count];
			double sum = 0;
			for (int d = 0; d < count; d++)
			{
				float extra = spend[o] * rate[d] + fee[d];
				float value = weight[d] * MathF.Exp(-(times[o][d] + extra / 0.40f) / decay) * (o == d ? ownWeight : 1f);
				row[d] = value;
				sum += value;
			}
			if (sum > 0)
			{
				float scale = (float)(visits[o] / sum);
				for (int d = 0; d < count; d++) row[d] *= scale;
			}
			result[o] = row;
		});
		var rows = new GArray();
		foreach (var row in result) rows.Add(row);
		return rows;
	}

	// Mode choice (ModeChoice.shares): a logit over generalized minutes.
	const float ValueOfTime = 0.30f, Sensitivity = 0.035f, TransitConstant = -0.3f, ActiveConstant = -1.6f;
	const float CarSpeed = 30f, CarTerminal = 4f, CarCostPerKm = 0.15f, TransitFare = 2.5f;
	const float WalkSpeed = 4.8f, BikeSpeed = 15f, BikeSetup = 3f, ActiveFatigue = 15.7f;
	const float ParkingMinutes = 3f;

	/// The share of trips driven between each pair (ModeChoice.car_share): by
	/// straight-line distance, the destination's parking fee, the best drawn
	/// line's minutes (`lineMinutes` rows, +inf for none) and the drive over the
	/// roads (`travelTimes`). Row major, count x count.
	public float[] CarShares(Vector2[] positions, float[] parkingFee, GArray lineMinutes, GArray travelTimes)
	{
		int count = positions.Length;
		var lines = Routing.Rows(lineMinutes);
		var times = Routing.Rows(travelTimes);
		var shares = new float[count * count];
		Parallel.For(0, count, o =>
		{
			for (int d = 0; d < count; d++)
			{
				float distance = positions[o].DistanceTo(positions[d]);
				float minutes = o == d || d >= times[o].Length ? -1f : times[o][d];
				float byCar = minutes >= 0f && minutes < 100000f ? minutes + ParkingMinutes : -1f;
				shares[o * count + d] = CarShare(distance, parkingFee[d], lines[o][d], byCar);
			}
		});
		return shares;
	}

	public static float CarShare(float distance, float parkingFee, float lineMinutes, float byCar)
	{
		float car = byCar > 0f ? byCar : CarTerminal + distance / CarSpeed * 60f;
		float active = MathF.Min(distance / WalkSpeed * 60f, BikeSetup + distance / BikeSpeed * 60f);
		float carCost = car + (CarCostPerKm * distance + MathF.Max(0f, parkingFee)) / ValueOfTime;
		float activeCost = active * (1f + distance / ActiveFatigue);
		float carUtility = -Sensitivity * carCost;
		float activeUtility = ActiveConstant - Sensitivity * activeCost;
		bool transit = float.IsFinite(lineMinutes);
		float transitUtility = transit ? TransitConstant - Sensitivity * (lineMinutes + TransitFare / ValueOfTime) : float.NegativeInfinity;
		float top = MathF.Max(carUtility, MathF.Max(transitUtility, activeUtility));
		float carWeight = MathF.Exp(carUtility - top);
		float transitWeight = transit ? MathF.Exp(transitUtility - top) : 0f;
		float activeWeight = MathF.Exp(activeUtility - top);
		return carWeight / (carWeight + transitWeight + activeWeight);
	}

	/// An hour's cars between each pair (MultiScaleTraffic._build_hour_demand):
	/// the hour's trips by purpose in cars, by `shares` (CarShares), with vans
	/// (`withVans`) on top. Also, per destination, the shopping money spent
	/// there (outbound shopping visits times the visitor's `spend`) and the cars
	/// arriving to park (outbound trips driven). Returns {detailed: Array of
	/// PackedFloat32Array, spent: PackedFloat32Array, parked: PackedFloat32Array}.
	public Godot.Collections.Dictionary HourDemand(float[] shares, GArray work, GArray shopping, GArray social, GArray workOut, GArray shoppingOut, GArray socialOut, float[] spend, float withVans, Vector3 perCar)
	{
		var w = Routing.Rows(work);
		var sh = Routing.Rows(shopping);
		var so = Routing.Rows(social);
		var wo = Routing.Rows(workOut);
		var sho = Routing.Rows(shoppingOut);
		var soo = Routing.Rows(socialOut);
		int count = w.Length;
		var detailed = new float[count][];
		var spentRows = new double[count][];
		var parkedRows = new double[count][];
		Parallel.For(0, count, o =>
		{
			var row = new float[count];
			var spent = new double[count];
			var parked = new double[count];
			for (int d = 0; d < count; d++)
			{
				if (o == d)
				{
					spent[d] += sho[o][d] * spend[o];
					continue;
				}
				float workTrips = w[o][d], shopTrips = sh[o][d], socialTrips = so[o][d];
				if (workTrips + shopTrips + socialTrips < 0.00001f) continue;
				float share = shares[o * count + d];
				row[d] = share * withVans * (workTrips / perCar.X + shopTrips / perCar.Y + socialTrips / perCar.Z);
				spent[d] += sho[o][d] * spend[o];
				parked[d] += share * (wo[o][d] / perCar.X + sho[o][d] / perCar.Y + soo[o][d] / perCar.Z);
			}
			detailed[o] = row;
			spentRows[o] = spent;
			parkedRows[o] = parked;
		});
		var spentBy = new float[count];
		var parkedBy = new float[count];
		for (int o = 0; o < count; o++)
			for (int d = 0; d < count; d++)
			{
				spentBy[d] += (float)spentRows[o][d];
				parkedBy[d] += (float)parkedRows[o][d];
			}
		var rows = new GArray();
		foreach (var row in detailed) rows.Add(row);
		return new Godot.Collections.Dictionary { ["detailed"] = rows, ["spent"] = spentBy, ["parked"] = parkedBy };
	}

	static readonly string[] TableNames = { "work_matrix", "shopping_matrix", "social_matrix", "work_out_matrix", "work_return_matrix", "shopping_out_matrix", "shopping_return_matrix", "social_out_matrix", "social_return_matrix", "all_matrix" };

	/// Each hour's trip tables from the day's (TripFlowCalculator._build_hour):
	/// out and back by purpose, by the share of each purpose's trips leaving or
	/// returning in the hour (`hourShares`: rows of 24 for work out, work back,
	/// shopping out, shopping back, social out; then per hour the social
	/// returns from today and from yesterday). Returns 24 dictionaries of the
	/// tables (TableNames), totals and peaks.
	public GArray DayTables(GArray dailyWork, GArray shopping, GArray social, GArray previousSocial, float[] workOut, float[] workBack, float[] shoppingOut, float[] shoppingBack, float[] socialOut, float[] socialBackToday, float[] socialBackYesterday, float workScale)
	{
		var work = Routing.Rows(dailyWork);
		var shop = Routing.Rows(shopping);
		var soc = Routing.Rows(social);
		var prev = Routing.Rows(previousSocial);
		int count = work.Length;
		var hours = new float[24][][][];
		var totals = new double[24, 3];
		var peaks = new float[24, 4];
		Parallel.For(0, 24, hour =>
		{
			var tables = new float[10][][];
			for (int t = 0; t < 10; t++)
			{
				tables[t] = new float[count][];
				for (int o = 0; o < count; o++) tables[t][o] = new float[count];
			}
			double workTotal = 0, shopTotal = 0, socialTotal = 0;
			float wo = workOut[hour] * workScale, wb = workBack[hour] * workScale, so = shoppingOut[hour], sb = shoppingBack[hour], co = socialOut[hour];
			float today = socialBackToday[hour], yesterday = socialBackYesterday[hour];
			for (int o = 0; o < count; o++)
				for (int d = 0; d < count; d++)
				{
					float workOutTrips = work[o][d] * wo;
					float workBackTrips = work[d][o] * wb;
					float shopOutTrips = shop[o][d] * so;
					float shopBackTrips = shop[d][o] * sb;
					float socialOutTrips = soc[o][d] * co;
					float socialBackTrips = soc[d][o] * today + prev[d][o] * yesterday;
					float w = workOutTrips + workBackTrips, sh = shopOutTrips + shopBackTrips, sc = socialOutTrips + socialBackTrips;
					tables[0][o][d] = w;
					tables[1][o][d] = sh;
					tables[2][o][d] = sc;
					tables[3][o][d] = workOutTrips;
					tables[4][o][d] = workBackTrips;
					tables[5][o][d] = shopOutTrips;
					tables[6][o][d] = shopBackTrips;
					tables[7][o][d] = socialOutTrips;
					tables[8][o][d] = socialBackTrips;
					tables[9][o][d] = w + sh + sc;
					workTotal += w;
					shopTotal += sh;
					socialTotal += sc;
				}
			float peakAll = 1f, peakWork = 1f, peakShop = 1f, peakSocial = 1f;
			for (int a = 0; a < count; a++)
				for (int b = a + 1; b < count; b++)
				{
					peakAll = MathF.Max(peakAll, MathF.Abs(tables[9][a][b] - tables[9][b][a]));
					peakWork = MathF.Max(peakWork, MathF.Abs(tables[0][a][b] - tables[0][b][a]));
					peakShop = MathF.Max(peakShop, MathF.Abs(tables[1][a][b] - tables[1][b][a]));
					peakSocial = MathF.Max(peakSocial, MathF.Max(tables[2][a][b], tables[2][b][a]));
				}
			hours[hour] = tables;
			totals[hour, 0] = workTotal;
			totals[hour, 1] = shopTotal;
			totals[hour, 2] = socialTotal;
			peaks[hour, 0] = peakAll;
			peaks[hour, 1] = peakWork;
			peaks[hour, 2] = peakShop;
			peaks[hour, 3] = peakSocial;
		});
		var result = new GArray();
		for (int hour = 0; hour < 24; hour++)
		{
			var entry = new Godot.Collections.Dictionary();
			for (int t = 0; t < 10; t++)
			{
				var rows = new GArray();
				foreach (var row in hours[hour][t]) rows.Add(row);
				entry[TableNames[t]] = rows;
			}
			entry["work_total"] = totals[hour, 0];
			entry["shopping_total"] = totals[hour, 1];
			entry["social_total"] = totals[hour, 2];
			entry["peak_all"] = peaks[hour, 0];
			entry["peak_work"] = peaks[hour, 1];
			entry["peak_shopping"] = peaks[hour, 2];
			entry["peak_social"] = peaks[hour, 3];
			result.Add(entry);
		}
		return result;
	}
}
