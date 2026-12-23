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

	public static float CarShare(float distance, float parkingFee, float lineMinutes, float byCar) =>
		Shares(distance, parkingFee, lineMinutes, byCar).X;

	// The day's inputs to HourDemand, set once a day (SetDay), and its
	// output buffer, reused hour to hour.
	float[] dayShares, daySpend, hourCars;
	readonly object hourLock = new();

	/// The car share of each pair (CarShares, origin-major) and each
	/// neighbourhood's shopping spend, the same all day.
	public void SetDay(float[] shares, float[] spend)
	{
		dayShares = shares;
		daySpend = spend;
	}

	/// An hour's cars between each pair (MultiScaleTraffic._build_hour_demand):
	/// the hour's trips by purpose in cars, by the day's shares (SetDay), with
	/// vans (`withVans`) on top. Also, per destination, the shopping money
	/// spent there (outbound shopping visits times the visitor's spend) and the
	/// cars arriving to park (outbound trips driven). Returns {detailed: Array
	/// of PackedFloat32Array, spent: PackedFloat32Array, parked:
	/// PackedFloat32Array}.
	public Godot.Collections.Dictionary HourDemand(GArray work, GArray shopping, GArray social, GArray workOut, GArray shoppingOut, GArray socialOut, float withVans, Vector3 perCar)
	{
		var w = Routing.Rows(work);
		var sh = Routing.Rows(shopping);
		var so = Routing.Rows(social);
		var wo = Routing.Rows(workOut);
		var sho = Routing.Rows(shoppingOut);
		var soo = Routing.Rows(socialOut);
		var shares = dayShares;
		var spend = daySpend;
		int count = w.Length;
		lock (hourLock)
		{
			if (hourCars == null || hourCars.Length != count * count) hourCars = new float[count * count];
			var cars = hourCars;
			Parallel.For(0, count, o =>
			{
				var row = new Span<float>(cars, o * count, count);
				row.Clear();
				for (int d = 0; d < count; d++)
				{
					if (o == d) continue;
					float workTrips = w[o][d], shopTrips = sh[o][d], socialTrips = so[o][d];
					if (workTrips + shopTrips + socialTrips < 0.00001f) continue;
					row[d] = shares[o * count + d] * withVans * (workTrips / perCar.X + shopTrips / perCar.Y + socialTrips / perCar.Z);
				}
			});
			// Spent and parked per destination, summed over origins in order so
			// the totals come out the same every run.
			var spent = new float[count];
			var parked = new float[count];
			Parallel.For(0, count, d =>
			{
				float spentSum = 0f, parkedSum = 0f;
				for (int o = 0; o < count; o++)
				{
					if (o != d && w[o][d] + sh[o][d] + so[o][d] < 0.00001f) continue;
					spentSum += sho[o][d] * spend[o];
					if (o != d)
						parkedSum += shares[o * count + d] * (wo[o][d] / perCar.X + sho[o][d] / perCar.Y + soo[o][d] / perCar.Z);
				}
				spent[d] = spentSum;
				parked[d] = parkedSum;
			});
			var rows = new GArray();
			for (int o = 0; o < count; o++)
			{
				using var value = Variant.CreateFrom(new Span<float>(cars, o * count, count));
				rows.Add(value);
			}
			return new Godot.Collections.Dictionary { ["detailed"] = rows, ["spent"] = spent, ["parked"] = parked };
		}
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
		var entries = new Godot.Collections.Dictionary[24];
		Parallel.For(0, 24, hour =>
		{
			float wo = workOut[hour] * workScale, wb = workBack[hour] * workScale, so = shoppingOut[hour], sb = shoppingBack[hour], co = socialOut[hour];
			float today = socialBackToday[hour], yesterday = socialBackYesterday[hour];
			// Each origin's row of the ten tables, built in one buffer and
			// handed to Godot (native memory) at once, so the day's tables
			// leave no C# garbage behind.
			var cells = new float[10 * count];
			var tables = new GArray[10];
			for (int t = 0; t < 10; t++) tables[t] = new GArray();
			double workTotal = 0, shopTotal = 0, socialTotal = 0;
			for (int o = 0; o < count; o++)
			{
				for (int d = 0; d < count; d++)
				{
					Cell(work, shop, soc, prev, o, d, wo, wb, so, sb, co, today, yesterday, cells, d, count);
					workTotal += cells[d];
					shopTotal += cells[count + d];
					socialTotal += cells[2 * count + d];
				}
				for (int t = 0; t < 10; t++)
				{
					// Disposed once copied: no finalizer left for the collector.
					using var value = Variant.CreateFrom(new Span<float>(cells, t * count, count));
					tables[t].Add(value);
				}
			}
			// The most trips one way more than the other (social: either way).
			var pair = new float[20];
			float peakAll = 1f, peakWork = 1f, peakShop = 1f, peakSocial = 1f;
			for (int a = 0; a < count; a++)
				for (int b = a + 1; b < count; b++)
				{
					Cell(work, shop, soc, prev, a, b, wo, wb, so, sb, co, today, yesterday, pair, 0, 1);
					Cell(work, shop, soc, prev, b, a, wo, wb, so, sb, co, today, yesterday, pair, 10, 1);
					peakAll = MathF.Max(peakAll, MathF.Abs(pair[9] - pair[19]));
					peakWork = MathF.Max(peakWork, MathF.Abs(pair[0] - pair[10]));
					peakShop = MathF.Max(peakShop, MathF.Abs(pair[1] - pair[11]));
					peakSocial = MathF.Max(peakSocial, MathF.Max(pair[2], pair[12]));
				}
			var entry = new Godot.Collections.Dictionary();
			for (int t = 0; t < 10; t++) entry[TableNames[t]] = tables[t];
			entry["work_total"] = workTotal;
			entry["shopping_total"] = shopTotal;
			entry["social_total"] = socialTotal;
			entry["peak_all"] = peakAll;
			entry["peak_work"] = peakWork;
			entry["peak_shopping"] = peakShop;
			entry["peak_social"] = peakSocial;
			entries[hour] = entry;
		});
		var result = new GArray();
		foreach (var entry in entries) result.Add(entry);
		return result;
	}

	/// The ten tables' values for trips from o to d in an hour (TableNames'
	/// order), into `into` at `at + t * stride`.
	static void Cell(float[][] work, float[][] shop, float[][] soc, float[][] prev, int o, int d, float wo, float wb, float so, float sb, float co, float today, float yesterday, float[] into, int at, int stride)
	{
		float workOutTrips = work[o][d] * wo;
		float workBackTrips = work[d][o] * wb;
		float shopOutTrips = shop[o][d] * so;
		float shopBackTrips = shop[d][o] * sb;
		float socialOutTrips = soc[o][d] * co;
		float socialBackTrips = soc[d][o] * today + prev[d][o] * yesterday;
		float w = workOutTrips + workBackTrips, sh = shopOutTrips + shopBackTrips, sc = socialOutTrips + socialBackTrips;
		into[at] = w;
		into[at + stride] = sh;
		into[at + 2 * stride] = sc;
		into[at + 3 * stride] = workOutTrips;
		into[at + 4 * stride] = workBackTrips;
		into[at + 5 * stride] = shopOutTrips;
		into[at + 6 * stride] = shopBackTrips;
		into[at + 7 * stride] = socialOutTrips;
		into[at + 8 * stride] = socialBackTrips;
		into[at + 9 * stride] = w + sh + sc;
	}

	/// A day's trips split by mode for each origin (TripChoices.daily): per
	/// pair the shares of car, transit and walking or cycling, by the same
	/// inputs as the road demand but distances at least `sameKm` (trips within
	/// a neighbourhood). `lineIndex` rows: the line of each pair's best ride,
	/// -1 for none. Origins with `origins[o]` 0 are left out. Returns {car,
	/// transit, active, work_trips, work_minutes: per origin; riders: per line}.
	public Godot.Collections.Dictionary Choices(Vector2[] positions, float[] parkingFee, GArray lineMinutes, GArray lineIndex, int lines, GArray travelTimes, GArray work, GArray shopping, GArray social, byte[] origins, float sameKm)
	{
		var lm = Routing.Rows(lineMinutes);
		var li = new int[lineIndex.Count][];
		for (int i = 0; i < li.Length; i++) li[i] = lineIndex[i].AsInt32Array();
		var times = Routing.Rows(travelTimes);
		var w = Routing.Rows(work);
		var sh = Routing.Rows(shopping);
		var so = Routing.Rows(social);
		int count = Math.Min(positions.Length, w.Length);
		var car = new float[positions.Length];
		var transit = new float[positions.Length];
		var active = new float[positions.Length];
		var workTrips = new float[positions.Length];
		var workMinutes = new float[positions.Length];
		var riderRows = new double[count][];
		Parallel.For(0, count, o =>
		{
			if (origins[o] == 0) return;
			var riders = new double[lines];
			double c = 0, t = 0, a = 0, wt = 0, wm = 0;
			int width = Math.Min(positions.Length, w[o].Length);
			for (int d = 0; d < width; d++)
			{
				float workCount = w[o][d];
				float other = (d < sh[o].Length ? sh[o][d] : 0f) + (d < so[o].Length ? so[o][d] : 0f);
				if (workCount + other <= 0f) continue;
				float distance = MathF.Max(sameKm, positions[o].DistanceTo(positions[d]));
				float minutes = o == d || d >= times[o].Length ? -1f : times[o][d];
				float byCar = minutes >= 0f && minutes < 100000f ? minutes + ParkingMinutes : -1f;
				float line = lm[o][d];
				Vector3 split = Shares(distance, parkingFee[d], line, byCar);
				float total = workCount + other;
				c += total * split.X;
				t += total * split.Y;
				a += total * split.Z;
				int index = li[o][d];
				if (index >= 0 && float.IsFinite(line)) riders[index] += total * split.Y;
				if (workCount > 0f)
				{
					float carMinutes = byCar > 0f ? byCar : CarTerminal + distance / CarSpeed * 60f;
					float activeMinutes = MathF.Min(distance / WalkSpeed * 60f, BikeSetup + distance / BikeSpeed * 60f);
					float experienced = split.X * carMinutes + split.Z * activeMinutes + (float.IsFinite(line) ? split.Y * line : 0f);
					wt += workCount;
					wm += workCount * experienced;
				}
			}
			car[o] = (float)c;
			transit[o] = (float)t;
			active[o] = (float)a;
			workTrips[o] = (float)wt;
			workMinutes[o] = (float)wm;
			riderRows[o] = riders;
		});
		var perLine = new float[lines];
		foreach (var row in riderRows)
			if (row != null)
				for (int l = 0; l < lines; l++) perLine[l] += (float)row[l];
		return new Godot.Collections.Dictionary { ["car"] = car, ["transit"] = transit, ["active"] = active, ["work_trips"] = workTrips, ["work_minutes"] = workMinutes, ["riders"] = perLine };
	}

	/// Shares of car, transit and walking or cycling (ModeChoice.shares).
	public static Vector3 Shares(float distance, float parkingFee, float lineMinutes, float byCar)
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
		float total = carWeight + transitWeight + activeWeight;
		return new Vector3(carWeight, transitWeight, activeWeight) / total;
	}
}
