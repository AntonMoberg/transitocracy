extends RefCounted
## Immutable bank index shared by workers, layouts, parcels and map fills.
const Geography=preload("res://scripts/simulation/state_geography.gd")
const River=preload("res://scripts/simulation/river_geometry.gd")
const SETBACK_KM=.010
const CELL_KM=4.0
# Boolean output uses float32 world coordinates (about 12 cm at 1,000 km).
# A small extra cut margin keeps rounding slivers outside the reserved bank.
const PRECISION_MARGIN_KM=.0005
## Land this far past the setback from a river or lake, in a block the water
## cuts, is a riverside green: the buildings keep the street side of the
## block and the bank stays one continuous strip of park.
const BANK_GREEN_KM=.030
## A buildable piece left beside the green smaller than this (km²), or
## narrower than BANK_MIN_WIDTH_KM, joins the green.
const BANK_MIN_AREA_KM2=.0015
const BANK_MIN_WIDTH_KM=.018
var masks:Array[PackedVector2Array]=[]
var bounds:Array[Rect2]=[]
var cutters:Array=[]
var greens:Array=[]
var cells:Dictionary={}
var land:=PackedVector2Array()
var shore
var land_query

func _init(terrain=null) -> void:
	if terrain==null: return
	land=terrain.land_polygon
	land_query=terrain.land_query
	shore=terrain.shore_query
	for lake in terrain.lakes: _add(lake.polygon)
	for river in terrain.rivers:
		var feature:Dictionary={"points":river.points,"widths":river.widths_km}
		River.prepare(feature)
		var extent:=Geography._bounds(feature.points).grow(River.coverage_margin(feature))
		var pieces:=River.segments(feature,extent,2000.0)
		var left:=PackedVector2Array()
		var right:=PackedVector2Array()
		for segment in pieces:
			left.append(segment.a+segment.na*segment.wa*.5)
			right.append(segment.a-segment.na*segment.wa*.5)
		if not pieces.is_empty():
			var last:Dictionary=pieces[-1]
			left.append(last.b+last.nb*last.wb*.5)
			right.append(last.b-last.nb*last.wb*.5)
			_add_banks(left,right)
		# Also reserve the physical channel used by bridge and hydrology queries.
		var raw_left:=PackedVector2Array()
		var raw_right:=PackedVector2Array()
		for i in range(feature.points.size()):
			var normal:Vector2=(feature.points[mini(i+1,feature.points.size()-1)]-feature.points[maxi(0,i-1)]).normalized().orthogonal()
			raw_left.append(feature.points[i]+normal*feature.widths[i]*.5)
			raw_right.append(feature.points[i]-normal*feature.widths[i]*.5)
		_add_banks(raw_left,raw_right)

func _add_banks(left:PackedVector2Array,right:PackedVector2Array) -> void:
	var start:=0
	var distance:=0.0
	for i in range(1,left.size()):
		distance+=left[i-1].distance_to(left[i])
		if distance<2.0 and i<left.size()-1: continue
		var polygon:=left.slice(start,i+1)
		var opposite:=right.slice(start,i+1)
		opposite.reverse(); polygon.append_array(opposite)
		_add(polygon)
		start=i; distance=0.0

func _add(polygon:PackedVector2Array) -> void:
	if polygon.size()<3: return
	for expanded in Geometry2D.offset_polygon(polygon,SETBACK_KM,Geometry2D.JOIN_ROUND):
		var id:=masks.size()
		masks.append(expanded)
		cutters.append(Geometry2D.offset_polygon(expanded,PRECISION_MARGIN_KM,Geometry2D.JOIN_ROUND))
		greens.append(Geometry2D.offset_polygon(expanded,BANK_GREEN_KM,Geometry2D.JOIN_ROUND))
		var rect:=Geography._bounds(expanded).grow(BANK_GREEN_KM)
		bounds.append(rect)
		var first:=Vector2i((rect.position/CELL_KM).floor())
		var last:=Vector2i((rect.end/CELL_KM).floor())
		for y in range(first.y,last.y+1):
			for x in range(first.x,last.x+1):
				var key:=Vector2i(x,y)
				if not cells.has(key): cells[key]=[]
				cells[key].append(id)

func _nearby_ids(rect:Rect2) -> Array:
	var found:Dictionary={}
	var result:Array=[]
	var first:=Vector2i((rect.position/CELL_KM).floor())
	var last:=Vector2i((rect.end/CELL_KM).floor())
	for y in range(first.y,last.y+1):
		for x in range(first.x,last.x+1):
			for id in cells.get(Vector2i(x,y),[]):
				if not found.has(id) and rect.intersects(bounds[id]):
					found[id]=true
					result.append(id)
	return result

func nearby(rect:Rect2) -> Array:
	var result:Array=[]
	for id in _nearby_ids(rect): result.append(masks[id])
	return result

func clip(polygon:PackedVector2Array) -> Array[PackedVector2Array]:
	var result:Array[PackedVector2Array]=[polygon]
	var rect:=Geography._bounds(polygon)
	if not land.is_empty() and (not (land_query.contains(rect.get_center()) if land_query!=null else Geometry2D.is_point_in_polygon(rect.get_center(),land)) or shore==null or shore.closest(rect.get_center()).distance_to(rect.get_center())<rect.size.length()):
		result=Geometry2D.intersect_polygons(polygon,land)
		# Reserve a 10 m strip on the sea shore, not on inland state borders.
		if shore!=null:
			var coast_masks:Array=[]
			for part in result:
				for i in range(part.size()):
					var a:Vector2=part[i]
					var b:Vector2=part[(i+1)%part.size()]
					if shore.closest((a+b)*.5).distance_to((a+b)*.5)<.001:
						coast_masks.append_array(Geometry2D.offset_polyline(PackedVector2Array([a,b]),SETBACK_KM,Geometry2D.JOIN_ROUND,Geometry2D.END_ROUND))
			for mask in coast_masks: result=_subtract_all(result,mask)
	for id in _nearby_ids(rect):
		for cutter in cutters[id]: result=_subtract_all(result,cutter)
		if result.is_empty(): break
	return result

static func _subtract_all(polygons:Array[PackedVector2Array],mask:PackedVector2Array) -> Array[PackedVector2Array]:
	var result:Array[PackedVector2Array]=[]
	for polygon in polygons: result.append_array(subtract(polygon,mask))
	return result

static func subtract(polygon:PackedVector2Array,mask:PackedVector2Array,depth:int=0) -> Array[PackedVector2Array]:
	var contours:=Geometry2D.clip_polygons(polygon,mask)
	for contour in contours:
		if not Geometry2D.is_polygon_clockwise(contour): continue
		# Godot returns holes as separate clockwise rings. Split the subject
		# through the hole before clipping, so no caller can accidentally fill it.
		if depth>=16: return []
		var indices:=Geometry2D.triangulate_polygon(contour)
		if indices.is_empty(): return []
		var center:Vector2=(contour[indices[0]]+contour[indices[1]]+contour[indices[2]])/3.0
		var rect:=Geography._bounds(polygon).grow(.001)
		var result:Array[PackedVector2Array]=[]
		for half in [Rect2(rect.position,Vector2(rect.size.x,center.y-rect.position.y)),Rect2(Vector2(rect.position.x,center.y),Vector2(rect.size.x,rect.end.y-center.y))]:
			for piece in Geometry2D.intersect_polygons(polygon,rectangle(half)):
				result.append_array(subtract(piece,mask,depth+1))
		return result
	var dry:Array[PackedVector2Array]=[]
	for contour in contours:
		if Geography.polygon_area(contour)>.000025: dry.append(contour)
	return dry

static func rectangle(rect:Rect2) -> PackedVector2Array:
	return PackedVector2Array([rect.position,Vector2(rect.end.x,rect.position.y),rect.end,Vector2(rect.position.x,rect.end.y)])

func clip_layout(layout) -> void:
	var blocks:Array=[]
	for block in layout.blocks:
		var part_id:=0
		var parts:=clip(block.polygon)
		var cut:bool=parts.size()!=1 or parts[0].size()!=block.polygon.size() or absf(Geography.polygon_area(parts[0])-Geography.polygon_area(block.polygon))>.000001
		for polygon in parts:
			var pieces:Array=[[polygon,false]]
			if cut and not block.get("park",false): pieces=bank_pieces(polygon)
			for piece in pieces:
				var part:Dictionary=block.duplicate(true)
				part.polygon=piece[0]
				part.area_ha=Geography.polygon_area(piece[0])*100
				part["water_part"]=part_id
				part["water_cut"]=cut
				if piece[1]:
					part.park=true
					part["park_kind"]="Riverside"
				blocks.append(part); part_id+=1
	layout.blocks=blocks

## A dry piece of a block the water cut, split into [polygon, green]: the
## part near the bank is green, the rest is built on unless it is too small
## or thin to hold a row of lots.
func bank_pieces(polygon:PackedVector2Array) -> Array:
	var built:Array[PackedVector2Array]=[polygon]
	for id in _nearby_ids(Geography._bounds(polygon)):
		for green in greens[id]: built=_subtract_all(built,green)
		if built.is_empty(): break
	var kept:Array[PackedVector2Array]=[]
	for piece in built:
		var area:=Geography.polygon_area(piece)
		var perimeter:=0.0
		for i in range(piece.size()): perimeter+=piece[i].distance_to(piece[(i+1)%piece.size()])
		if area>=BANK_MIN_AREA_KM2 and area*2.0/maxf(perimeter,.001)>=BANK_MIN_WIDTH_KM: kept.append(piece)
	var green:Array[PackedVector2Array]=[polygon]
	for piece in kept: green=_subtract_all(green,piece)
	var result:Array=[]
	for piece in kept: result.append([piece,false])
	for piece in green: result.append([piece,true])
	return result
