extends RefCounted
## Info views: one map colouring at a time (Traffic, Transit, Commute, Land use),
## the same set at every level and aggregated to that level's grain: regions in the
## State view, cities in a Region, neighborhoods in a City.
##
## Figures come from AreaSummaries (the last recorded day), so the colours agree
## with inspectors and hover cards. Land use comes from zoning shares.

const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const RegionData = preload("res://scripts/simulation/region_data.gd")

const NONE = ""
const TRAFFIC = "Traffic"
const TRANSIT = "Transit"
const COMMUTE = "Commute"
const LAND_USE = "Land use"
const VIEWS = [TRAFFIC, TRANSIT, COMMUTE, LAND_USE]
## Keys 4-7 (1-3 are game speeds).
const KEYS = [KEY_4, KEY_5, KEY_6, KEY_7]
const TIPS = {
	TRAFFIC: "Traffic: how full the roads get at rush hour",
	TRANSIT: "Transit: share of trips by transit, and where stops are in walking reach",
	COMMUTE: "Commute: average door-to-door time to work",
	LAND_USE: "Land use: what each area is zoned for",
}

## [value, colour] stops for each numeric view (low is good except transit).
const SCALES = {
	TRAFFIC: {"key": "peak_road_use", "stops": [[0.3, Color("4fa36b")], [0.7, Color("e3c14a")], [1.1, Color("d9573f")]], "format": "%d%% full", "percent": true},
	TRANSIT: {"key": "transit_share", "stops": [[0.0, Color("e6e9e4")], [0.15, Color("8cc5d6")], [0.4, Color("2b6fa8")]], "format": "%d%% by transit", "percent": true},
	COMMUTE: {"key": "commute_minutes", "stops": [[15.0, Color("4fa36b")], [28.0, Color("e3c14a")], [45.0, Color("d9573f")]], "format": "%d min", "percent": false},
}
const ZONE_COLORS = {
	"Residential": Color("e9b949"), "Commercial": Color("4d8fd6"), "Office": Color("7a6fd0"),
	"Mixed": Color("d070a8"), "Industry": Color("8f8571"),
}
const FILL_ALPHA = 0.5


## {fills: [{polygon, color, area_id, text}], rings: [[center, radius_km, color]],
##  legend: {title, entries: [[colour, label]]}} for the view, or {} for none.
## area_ids are the parts of the current area (LevelStack.children).
static func build(view: String, region, summaries, area_id: int, area_ids: Array) -> Dictionary:
	if view == NONE or region == null:
		return {}
	var fills: Array = []
	for id in area_ids:
		var area = region.jurisdictions[id]
		if area.polygon_km.size() < 3:
			continue
		var entry: Dictionary = value_of(view, region, summaries, area)
		if entry.is_empty():
			continue
		fills.append({"polygon": area.polygon_km, "color": entry.color, "area_id": id, "text": entry.text})
	var result := {"view": view, "fills": fills, "rings": [], "legend": legend(view)}
	if fills.is_empty() and view != LAND_USE:
		result.legend.note = "Figures appear after the first day."
	if view == TRANSIT and region.jurisdictions[area_id].kind == "City":
		# Walking reach of each stop, so gaps in coverage show at a glance.
		for line in region.transit_lines:
			if not TransitNetwork.line_cities(line).has(_city_of(region, area_id)):
				continue
			var cover: float = TransitNetwork.MODES[line.mode].cover_km
			for stop in line.stop_points:
				result.rings.append([stop, cover, Color(String(line.color))])
	return result


static func _city_of(region, area_id: int) -> int:
	var area = region.jurisdictions[area_id]
	if area.kind != "City":
		return -1
	return region.city_jurisdiction_ids.find(area_id)


## {color, text} for one area, or {} when there is nothing to show yet.
static func value_of(view: String, region, summaries, area) -> Dictionary:
	if view == LAND_USE:
		return _land_use(region, area)
	var scale: Dictionary = SCALES[view]
	var figures: Dictionary = summaries.figures_for(area.id) if summaries != null else {}
	if figures.is_empty() or float(figures.get("population", 0.0)) <= 0.0 and float(figures.get("jobs", 0.0)) <= 0.0:
		return {}
	var value: float = float(figures.get(scale.key, 0.0))
	if view == COMMUTE and value <= 0.0:
		return {}
	var color: Color = ramp(scale.stops, value)
	color.a = FILL_ALPHA
	var shown: float = value * 100.0 if scale.percent else value
	return {"color": color, "text": scale.format % roundi(shown)}


## Blend of zone colours by zoned share, or {} for unzoned land.
static func _land_use(region, area) -> Dictionary:
	var totals: Dictionary = {}
	var sum := 0.0
	for neighborhood_id in area.neighborhood_ids:
		var neighborhood = region.neighborhoods[neighborhood_id]
		if neighborhood.street_layout == null:
			continue
		for zone in neighborhood.zone_shares:
			var share: float = float(neighborhood.zone_shares[zone]) * maxf(1.0, neighborhood.developable_area_ha)
			totals[zone] = float(totals.get(zone, 0.0)) + share
			sum += share
	if sum <= 0.0:
		return {}
	var color := Color(0, 0, 0, 0)
	var top_zone := ""
	for zone in totals:
		var weight: float = totals[zone] / sum
		var zone_color: Color = ZONE_COLORS.get(zone, Color("999999"))
		color.r += zone_color.r * weight
		color.g += zone_color.g * weight
		color.b += zone_color.b * weight
		if top_zone.is_empty() or totals[zone] > totals[top_zone]:
			top_zone = zone
	color.a = FILL_ALPHA
	return {"color": color, "text": "Mostly %s (%d%%)" % [top_zone.to_lower(), roundi(totals[top_zone] / sum * 100.0)]}


static func ramp(stops: Array, value: float) -> Color:
	if value <= stops[0][0]:
		return stops[0][1]
	for index in range(1, stops.size()):
		if value <= stops[index][0]:
			var low: Array = stops[index - 1]
			var high: Array = stops[index]
			return Color(low[1]).lerp(high[1], (value - low[0]) / maxf(0.0001, high[0] - low[0]))
	return stops[stops.size() - 1][1]


static func legend(view: String) -> Dictionary:
	var entries: Array = []
	if view == LAND_USE:
		for zone in RegionData.ZONE_TYPES:
			entries.append([ZONE_COLORS[zone], zone])
		return {"title": "Land use", "entries": entries}
	var scale: Dictionary = SCALES[view]
	for stop in scale.stops:
		var shown: float = stop[0] * 100.0 if scale.percent else stop[0]
		entries.append([stop[1], scale.format % roundi(shown)])
	var titles := {TRAFFIC: "Peak road use", TRANSIT: "Trips by transit", COMMUTE: "Average commute"}
	return {"title": titles[view], "entries": entries}
