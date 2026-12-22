using System;

namespace Transitocracy.Traffic;

/// Fast random numbers for the animated streets (no engine calls).
public sealed class Rng
{
	ulong a, b;

	public Rng(ulong seed = 0x9E3779B97F4A7C15UL)
	{
		Seed(seed);
	}

	public void Seed(ulong seed)
	{
		a = seed ^ 0x9E3779B97F4A7C15UL;
		b = (seed * 0xBF58476D1CE4E5B9UL) ^ 0x94D049BB133111EBUL;
		if (a == 0 && b == 0) b = 1;
		for (int i = 0; i < 8; i++) Next();
	}

	public ulong Next()
	{
		ulong x = a, y = b;
		a = y;
		x ^= x << 23;
		b = x ^ y ^ (x >> 17) ^ (y >> 26);
		return b + y;
	}

	/// In [0, 1).
	public float RandF() => (Next() >> 40) * (1f / (1UL << 24));
	public float Range(float from, float to) => from + (to - from) * RandF();
	/// In [0, n).
	public int Below(int n) => n <= 1 ? 0 : (int)((Next() >> 33) % (ulong)n);
	/// In [from, to], both included.
	public int RangeInt(int from, int to) => from + Below(to - from + 1);

	public float Normal(float mean, float deviation)
	{
		float u = Math.Max(1e-7f, RandF());
		float v = RandF();
		return mean + deviation * MathF.Sqrt(-2f * MathF.Log(u)) * MathF.Cos(2f * MathF.PI * v);
	}

	public int Poisson(float mean)
	{
		if (mean > 30f) return Math.Max(0, (int)MathF.Round(Normal(mean, MathF.Sqrt(mean))));
		float limit = MathF.Exp(-mean);
		float product = RandF();
		int result = 0;
		while (product > limit)
		{
			result++;
			product *= RandF();
		}
		return result;
	}

	public void Shuffle<T>(System.Collections.Generic.IList<T> list)
	{
		for (int i = list.Count - 1; i > 0; i--)
		{
			int j = Below(i + 1);
			(list[i], list[j]) = (list[j], list[i]);
		}
	}
}
