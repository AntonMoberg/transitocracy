extends RefCounted
## Automatic junction types (docs/organic_growth_plan.md G6). A junction's
## control follows from the roads that meet there; the player never sets it.
## - Priority: only local streets and collectors meet; give way to the right.
## - Stop: a minor street meets an arterial; the arterial flows on.
## - Signals: arterials cross inside a town.
## - Roundabout: arterials cross in open country, or five or more roads meet.
## - Interchange: grade separated (built by the player).
## Each type keeps a share of the summed approach capacity in traffic.

const Roads = preload("res://scripts/simulation/road_link_data.gd")

const NONE := ""
const PRIORITY := "Priority"
const STOP := "Stop"
const SIGNALS := "Signals"
const ROUNDABOUT := "Roundabout"
const INTERCHANGE := "Interchange"
const CAPACITY_SHARE := {NONE: 1.0, PRIORITY: 0.8, STOP: 0.85, SIGNALS: 0.7, ROUNDABOUT: 0.8, INTERCHANGE: 1.0}
const DESCRIPTION := {
	PRIORITY: "Give way to the right; quiet streets only.",
	STOP: "The side street stops; the main road flows on.",
	SIGNALS: "Traffic lights share the junction between the main roads.",
	ROUNDABOUT: "Traffic circles; few stops on open roads.",
	INTERCHANGE: "Grade-separated ramps.",
}
const RANK := {Roads.LOCAL: 0, Roads.COLLECTOR: 1, Roads.ARTERIAL: 2, Roads.HIGHWAY: 3}


## Approach classes per node: {node_index: [road_class, ...]}. Interior
## junctions on a link count as two approaches of that link.
static func approaches(region) -> Array:
	var result: Array = []
	result.resize(region.road_nodes.size())
	for index in range(result.size()):
		result[index] = []
	for link in region.road_links:
		for node_id in [link.from_node_id, link.to_node_id]:
			if node_id >= 0 and node_id < result.size():
				result[node_id].append(link.road_class)
		for junction in link.junctions:
			var node_id: int = int(junction["node_id"])
			if node_id >= 0 and node_id < result.size():
				result[node_id].append(link.road_class)
				result[node_id].append(link.road_class)
	return result


## The control at a junction from its approach classes.
static func classify(node, classes: Array) -> String:
	if node.is_interchange:
		return INTERCHANGE
	if classes.size() < 3:
		return NONE
	var majors := 0
	for road_class in classes:
		if int(RANK.get(road_class, 0)) >= 2:
			majors += 1
	if majors == 0:
		return PRIORITY
	if classes.size() >= 5:
		return ROUNDABOUT
	if majors <= 2:
		return STOP
	# Arterials cross.
	return ROUNDABOUT if node.city_id < 0 else SIGNALS


## The type at one node (for the inspector).
static func at(region, node_id: int) -> String:
	var classes: Array = []
	for link in region.road_links:
		if link.from_node_id == node_id or link.to_node_id == node_id:
			classes.append(link.road_class)
		for junction in link.junctions:
			if int(junction["node_id"]) == node_id:
				classes.append(link.road_class)
				classes.append(link.road_class)
	return classify(region.road_nodes[node_id], classes)
