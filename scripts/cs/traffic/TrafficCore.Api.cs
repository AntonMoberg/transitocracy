using System;
using Godot;
using Transitocracy.Traffic;

/// What the TrafficLayer and the tests ask of the animated streets.
public partial class TrafficCore
{
	/// Where people walk and cycle (TrafficLayer's export of a Footways).
	public void SetFootways(Godot.Collections.Dictionary data, int districts)
	{
		var paths = data == null || data.Count == 0 ? null : Footpaths.From(data);
		People.SetWays(paths, districts);
		Bikes.SetWays(paths);
	}

	public void SetPeopleTargets(float[] targets) => People.Targets = targets;
	public void SetBikeTarget(float target) => Bikes.Target = target;
	public bool PeopleReady() => People.ReadyToWalk;
	public int PeopleCount() => People.Count;
	public int BikeCount() => Bikes.Count;

	/// People and cyclists come and go with the camera's height.
	public void ShowPeople(bool on)
	{
		if (People.Visible == on) return;
		People.Visible = on;
		if (!on)
		{
			People.Clear();
			Bikes.Clear();
		}
	}

	public void SetPace(float pace) => Pace = pace;
	public float GetNow() => Now;
	public bool IsFresh() => Fresh;
	public int CarCount() => Count;
	public int ActiveLanes() => Active.Count;
	public long StepUsec() => LastStepUsec;

	/// How trips started and ended: from and into parked cars by kind, and
	/// those that came and went on the street.
	public Godot.Collections.Dictionary TripEnds() => new()
	{
		["out"] = new Godot.Collections.Array { TripsOut[0], TripsOut[1], TripsOut[2] },
		["in"] = new Godot.Collections.Array { TripsIn[0], TripsIn[1], TripsIn[2] },
		["appeared"] = Appeared,
		["faded"] = Faded,
		["stuck"] = Stuck,
		["sent"] = Sent,
		["no_way"] = NoWay,
	};

	/// The lines running now: TransitFleet's plans.
	public void SyncFleet(Godot.Collections.Array plans)
	{
		if (Net != null) Fleet.Sync(plans);
	}
}
