using System;
using System.Collections.Generic;
using Godot;
using Transitocracy.Traffic;

public partial class TrafficCore
{
	/// Motion blur: a car that moved further than this since the last frame
	/// (m) leaves a see-through streak along the way it went, fading towards
	/// where it was, fully drawn at TrailFullM and beyond (TrailAlpha).
	const float TrailFromM = 2f, TrailFullM = 9f, TrailAlpha = 0.5f;

	MultiMesh carMesh, trailMesh;
	float[] buffer = Array.Empty<float>();
	float[] trailBuffer = Array.Empty<float>();
	int drawing;
	readonly List<Vector2> streak = new();

	/// Where to draw: cars and their streaks, buses, trams, people, cyclists.
	public void SetMeshes(MultiMesh cars, MultiMesh trails, MultiMesh buses, MultiMesh trams, MultiMesh people, MultiMesh bikes)
	{
		carMesh = cars;
		trailMesh = trails;
		Fleet.SetMeshes(buses, trams);
		People.Mesh = people;
		Bikes.Mesh = bikes;
	}

	/// This frame's picture; `delta`: real seconds since the last.
	public void Draw(float delta)
	{
		if (Net == null) return;
		DrawCars();
		Fleet.Draw();
		if (People.Visible)
		{
			People.Draw(delta * Pace);
			Bikes.Draw(delta * Pace);
		}
	}

	static void Put(float[] into, int o, Vector2 along, float size, Vector2 at, float height, Color color, float alpha, float width)
	{
		into[o] = along.X;
		into[o + 1] = 0f;
		into[o + 2] = -along.Y * width;
		into[o + 3] = at.X;
		into[o + 4] = 0f;
		into[o + 5] = size;
		into[o + 6] = 0f;
		into[o + 7] = height;
		into[o + 8] = along.Y;
		into[o + 9] = 0f;
		into[o + 10] = along.X * width;
		into[o + 11] = at.Y;
		into[o + 12] = color.R;
		into[o + 13] = color.G;
		into[o + 14] = color.B;
		into[o + 15] = alpha;
	}

	void DrawCars()
	{
		if (carMesh == null) return;
		int wanted = Count + yards.Count;
		if (carMesh.InstanceCount < wanted)
		{
			carMesh.InstanceCount = Math.Max(256, (int)BitOperations.RoundUpToPowerOf2((uint)wanted));
		}
		if (buffer.Length != carMesh.InstanceCount * 16) buffer = new float[carMesh.InstanceCount * 16];
		if (trailMesh.InstanceCount < Count * MaxStepsAFrame)
		{
			trailMesh.InstanceCount = Math.Max(256, (int)BitOperations.RoundUpToPowerOf2((uint)(Count * MaxStepsAFrame)));
		}
		if (trailBuffer.Length != trailMesh.InstanceCount * 16) trailBuffer = new float[trailMesh.InstanceCount * 16];
		drawing++;
		int o = 0, t = 0;
		foreach (var yard in yards)
		{
			var (at, heading) = YardPose(yard);
			float size = Math.Clamp(yard.Size, 0f, 1f);
			Put(buffer, o, heading * size, size, at, RoadHeight, Palette(yard.Color), 1f, 1f);
			o += 16;
		}
		foreach (var lane in Active)
		{
			var points = lane.Points;
			var stations = lane.Stations;
			int index = points.Length - 1;
			foreach (int id in lane.Cars)
			{
				if (CarRide[id] >= 0) continue; // the fleet draws it
				if (o + 16 > buffer.Length) break;
				float s = Math.Clamp(CarS[id], 0f, lane.Length);
				// Cars come furthest along first, so the search only goes back.
				while (index > 1 && stations[index - 1] > s) index--;
				Vector2 a = points[index - 1];
				Vector2 along = (points[index] - a) / Math.Max(0.001f, stations[index] - stations[index - 1]);
				Vector2 at = a + along * (s - stations[index - 1]);
				along = along.Normalized();
				if (carMove[id] == 1 || carMove[id] == 2)
				{
					// Between its place and the lane: an S off the lane's line.
					float span = carSpan[id];
					float x, share, slope, turned;
					if (carMove[id] == 1)
					{
						x = Math.Clamp((s - carAnchor[id]) / span, 0f, 1f);
						share = 1f - x * x * (3f - 2f * x);
						slope = -6f * x * (1f - x) / span;
						turned = 1f - Mathf.SmoothStep(0f, 0.35f, x);
					}
					else
					{
						x = Math.Clamp((s - carAnchor[id] + span) / span, 0f, 1f);
						share = x * x * (3f - 2f * x);
						slope = 6f * x * (1f - x) / span;
						turned = Mathf.SmoothStep(0.65f, 1f, x);
					}
					at += carOffset[id] * share;
					Vector2 heading = (along + carOffset[id] * slope).Normalized();
					along = heading.Dot(carFacing[id]) > -0.99f ? heading.Slerp(carFacing[id], turned) : carFacing[id];
				}
				float size = CarSize[id];
				if (lane.Ramp) size *= Math.Abs(1f - 2f * s / lane.Length);
				var color = Palette(carColor[id]);
				Put(buffer, o, along * size, size, at, RoadHeight, color, 1f, 1f);
				o += 16;
				// Motion blur: a streak along the way it went since the last
				// drawing, fading towards where it was.
				if (carDrawn[id] == drawing - 1)
				{
					streak.Clear();
					streak.Add(carWas[id]);
					if (carWay[id] != null) streak.AddRange(carWay[id]);
					streak.Add(at);
					float total = 0f;
					for (int k = 1; k < streak.Count; k++) total += streak[k].DistanceTo(streak[k - 1]);
					if (total > TrailFromM && total < TrailFullM * 30f)
					{
						float strength = TrailAlpha * Math.Clamp((total - TrailFromM) / (TrailFullM - TrailFromM), 0f, 1f);
						float walked = 0f;
						for (int k = 1; k < streak.Count; k++)
						{
							Vector2 moved = streak[k] - streak[k - 1];
							float length = moved.Length();
							walked += length;
							if (length < 0.2f || t + 16 > trailBuffer.Length) continue;
							Vector2 forward = moved / length;
							Vector2 middle = streak[k] - moved * 0.5f;
							// The newest stretch takes in the car's own length.
							float stretch = (length + (k == streak.Count - 1 ? 4.4f : 0.6f)) / 4.4f * size;
							float alpha = strength * (0.25f + 0.75f * walked / total);
							// The streak's x is stretched, its width (z) the car's.
							Put(trailBuffer, t, forward * stretch, size, middle, RoadHeight, color, alpha, size / Math.Max(0.0001f, stretch));
							t += 16;
						}
					}
				}
				carWas[id] = at;
				carDrawn[id] = drawing;
				carWay[id]?.Clear();
			}
		}
		if (o > 0) carMesh.Buffer = buffer;
		carMesh.VisibleInstanceCount = o / 16;
		if (t > 0) trailMesh.Buffer = trailBuffer;
		trailMesh.VisibleInstanceCount = t / 16;
	}
}

static class BitOperations
{
	public static uint RoundUpToPowerOf2(uint value) => System.Numerics.BitOperations.RoundUpToPowerOf2(value);
}
