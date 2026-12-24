extends RefCounted
## Гладь рек и озёр чанка (этап 7.3, шаг Б1): сетка по точкам рельефа чанка (клетка 1 м), только клетки у воды.
## Строится в рабочем потоке вместе с чанком (river_water.gd, lake_map.gd, маска моря — только чтение).
## Уровень в точке: река — свой (с уклоном), где точка внутри глади реки; озеро — ровный, куда оно достаёт
## (LakeMap.level_at); где оба — выше, а на быстрине у озера (RiverWater.KIND_OUTLET) — река. Точка «в воде», если уровень выше земли.
## Клетка берётся, если хоть один угол в воде, а у всех углов уровень известен (рядом есть река или озеро).
## Угол не в воде: уровень ниже земли — остаётся (гладь уходит под рельеф, линия берега — по пересечению);
## уровень выше земли (край глади реки над обрывом, борт ниже уровня) — опускается под землю: юбка от края воды вниз.
## У моря: где по маске моря гладь океана рисуется и уровень не выше моря + SEA_CLIP_M, воду рисует океан —
## клетки, у которых так все углы, не берутся (остаток режет шейдер по пикселю).
## У истока реки гладь озера сходит к ней воронкой (RiverWater.funnel). Вид «река ↔ озеро» меняется плавно — доля озера.
## Вершины: CUSTOM0 (RGBA float) — течение x, z (единичное), уклон глади (падение на метр), вид
## (RiverNet.KIND_*, RiverWater.KIND_TAIL, KIND_LAKE) + 8 · доля озера в SHARE_STEPS-х (pack_kind; шейдер разбирает в вершине); CUSTOM1 (RG float) — высота земли, м; пена 0…1 (шаг Г1).
## Невидимый край (шаг Б3, решение владельца): где воды больше edge_depth_m, игрок и враги не заходят — полосы вдоль
## линии «глубина = edge_depth_m» (как у моря, deep_water_edge.gd), низ и верх — от уровня в точке (у реки он
## наклонный). Где воду рисует океан, края нет — там край моря. У рек глубина для края — без ямок мелкого шума рельефа
## (решение владельца 2026-12-23): вода в чашах водопадов налита почти до предела, и каждая ямка ставила бы стену.

const RiverWater := preload("res://scripts/world/river_water.gd")
const DeepWaterEdge := preload("res://scripts/world/deep_water_edge.gd")
const LakeMap := preload("res://scripts/world/lake_map.gd")
const RiverCarve := preload("res://scripts/world/river_carve.gd")

## Вид «озеро» в CUSTOM0.a.
const KIND_LAKE := 4
## Юбка: угол над обрывом опускается на столько под землю, м.
const SKIRT_M := 0.05
## Озеро вместо реки — только если выше неё больше чем на столько, м (у устья уровни равны: без порога
## видеокарта и процессор расходились бы в выборе из-за округления).
const LAKE_OVER_M := 0.001
## Ступеней доли озера в CUSTOM0.a (и в дальней текстуре воды).
const SHARE_STEPS := 15
## Вода у моря на уровне моря и ниже + столько — её рисует океан, м.
const SEA_CLIP_M := 0.05

var river_water : RiverWater = null
var lakes : LakeMap = null
var sea_mask : Image = null
var sea_step : float = 64.0
var sea_level : float = 0.0
## Край глубины: глубже — не зайти; полоса от уровня − глубина − EDGE_BELOW_M до уровня + высота.
var edge_depth_m : float = 1.2
var edge_height_m : float = 3.0
const EDGE_BELOW_M := 0.5
## Струя каскада (гладь круче этого) — не глубина: края там нет, иначе из чаши не выйти вниз.
const EDGE_MAX_SLOPE := 1.5
## «Глубина» точки без уровня (рядом нет ни реки, ни озера), м.
const DRY_DEPTH_M := -10.0


func enabled() -> bool:
	return river_water != null or lakes != null


## Гладь чанка: heights — сетка рельефа (chunk_size+1)², индекс xi * gs + zi; raw_h — она же без мелкого шума; origin — угол чанка в координатах
## генерации, м. {"mesh": ArrayMesh или null, "cells": клеток, "points": точек с водой,
## "edge": треугольники края глубины в координатах чанка, "depth": на точку сетки уровень глади минус земля, м
## (как рисуется гладь: у юбки −SKIRT_M; уровня нет — DRY_DEPTH_M; пусто — воды в чанке нет; для травы, шаг Б5)}.
func build(heights: Array[float], raw_h: Array[float], chunk_size: int, cell_size: float, origin: Vector2) -> Dictionary:
	var gs := chunk_size + 1
	var nn := gs * gs
	var lv := PackedFloat32Array()     # уровень (NAN — неизвестен)
	var wet := PackedByteArray()
	var sea := PackedByteArray()       # 1 — воду здесь рисует океан
	var attr := PackedFloat32Array()   # течение x, z, уклон, вид, пена, доля озера
	lv.resize(nn)
	wet.resize(nn)
	sea.resize(nn)
	var steep := PackedByteArray()     # 1 — струя каскада
	steep.resize(nn)
	attr.resize(nn * 6)
	var points := 0
	var shore := false                 # есть точки, где проступает дно (RiverCarve.wet_mix)
	for xi in gs:
		for zi in gs:
			var i := xi * gs + zi
			var p := origin + Vector2(xi, zi) * cell_size
			var g := heights[i]
			var pl := point_level(p, g)
			var level := pl[0]
			if is_nan(level):
				lv[i] = NAN
				continue
			for k in 6:
				attr[i * 6 + k] = pl[1 + k]
			if level > g:
				wet[i] = 1
				points += 1
			shore = shore or level - g > RiverCarve.BED_WET_FROM_M
			lv[i] = level
			if pl[3] > EDGE_MAX_SLOPE:
				steep[i] = 1
			if sea_mask != null and level <= sea_level + SEA_CLIP_M and _is_sea(p):
				sea[i] = 1
	var depth := PackedFloat32Array()
	var share := PackedFloat32Array()   # доля озера на точку (для цвета дна)
	if shore:
		depth.resize(nn)
		share.resize(nn)
		for i in nn:
			share[i] = attr[i * 6 + 5]
			depth[i] = DRY_DEPTH_M if is_nan(lv[i]) else lv[i] - heights[i]
	if points == 0:
		return {"mesh": null, "cells": 0, "points": 0, "edge": PackedVector3Array(), "depth": depth, "share": share}
	# у рек ямка мелкого шума глубины края не добавляет, бугорок — убавляет
	var bed := PackedFloat32Array()
	bed.resize(nn)
	for i in nn:
		bed[i] = heights[i] if int(attr[i * 6 + 3]) == KIND_LAKE else maxf(heights[i], raw_h[i])
	var edge := _edge(bed, lv, wet, sea, steep, chunk_size, cell_size)
	# клетки: хоть один угол в воде, все углы с уровнем, не все углы — море
	var remap := PackedInt32Array()
	remap.resize(nn)
	remap.fill(-1)
	var verts := PackedVector3Array()
	var custom0 := PackedFloat32Array()
	var custom1 := PackedFloat32Array()
	var idx := PackedInt32Array()
	var cells := 0
	for x in chunk_size:
		for z in chunk_size:
			var c4 := PackedInt32Array([x * gs + z, (x + 1) * gs + z, (x + 1) * gs + z + 1, x * gs + z + 1])
			var any_wet := false
			var all_sea := true
			var ok := true
			for i in c4:
				if is_nan(lv[i]):
					ok = false
					break
				any_wet = any_wet or wet[i] == 1
				all_sea = all_sea and sea[i] == 1
			if not ok or not any_wet or all_sea:
				continue
			cells += 1
			for i in c4:
				if remap[i] < 0:
					remap[i] = verts.size()
					@warning_ignore("integer_division")
					var xi := i / gs
					var zi := i - xi * gs
					verts.append(Vector3(xi * cell_size, lv[i], zi * cell_size))
					custom0.append_array([attr[i * 6], attr[i * 6 + 1], attr[i * 6 + 2], pack_kind(attr[i * 6 + 3], attr[i * 6 + 5])])
					custom1.append_array([heights[i], attr[i * 6 + 4]])
			# как у рельефа: (x,z) → (x+1,z) → (x,z+1) и (x+1,z) → (x+1,z+1) → (x,z+1)
			idx.append_array([remap[c4[0]], remap[c4[1]], remap[c4[3]], remap[c4[1]], remap[c4[2]], remap[c4[3]]])
	if cells == 0:
		return {"mesh": null, "cells": 0, "points": points, "edge": edge, "depth": depth, "share": share}
	var normals := PackedVector3Array()
	normals.resize(verts.size())
	normals.fill(Vector3.UP)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_CUSTOM0] = custom0
	arrays[Mesh.ARRAY_CUSTOM1] = custom1
	arrays[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {},
			Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT
			| Mesh.ARRAY_CUSTOM_RG_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT)
	return {"mesh": mesh, "cells": cells, "points": points, "edge": edge, "depth": depth, "share": share}


## Уровень глади в точке p при высоте земли g (как рисуется: юбка уже опущена): [уровень, м (NAN — рядом нет
## ни реки, ни озера); течение x, z; уклон; вид; пена; доля озера 0…1]. Точка в воде ⇔ уровень > g. Эту же логику повторяет
## видеокарта для дальней воды (gpu_terrain.gd fresh_level, этап 7.3 В).
func point_level(p: Vector2, g: float) -> PackedFloat32Array:
	var out := PackedFloat32Array([NAN, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0])
	var is_wet := false
	var off := 1.0       # 0 у края реки … 1 дальше LAKE_FADE_M (или реки нет)
	var near := PackedFloat32Array()
	if river_water != null:
		var r := river_water.water_at(p.x, p.y, RiverWater.FUNNEL_REACH_M)
		if not r.is_empty():
			near = r
			off = smoothstep(0.0, RiverWater.LAKE_FADE_M, -r[1])
		if not r.is_empty() and r[1] >= -RiverWater.MARGIN_M:
			out[0] = RiverWater.RiverCascade.shallow(r[0], r[7], g)
			is_wet = r[1] > 0.0 and out[0] > g
			out[1] = r[2]
			out[2] = r[3]
			out[3] = r[4]
			out[4] = r[5]
			out[5] = r[6]
			out[6] = r[8]
	# на быстрине у озера вода — всегда река: озеро обрывалось бы на ней стеной
	var outlet := is_wet and int(out[4]) == RiverWater.KIND_OUTLET
	if not is_nan(out[0]) and int(out[4]) == RiverWater.KIND_OUTLET:
		out[4] = RiverWater.RiverNet.KIND_RAPIDS
	if lakes != null and not outlet:
		var ll := lakes.level_at(p)
		if ll > LakeMap.NO_LAKE:
			# воронка у истока: где она опустила озеро, в самой реке вода — река
			var lf := RiverWater.funnel(near, ll)
			var lowered := lf < ll - LAKE_OVER_M
			ll = lf
			var l_wet := ll > g
			# озеро — если реки нет, или вода выше реки, или река здесь не в воде
			if is_nan(out[0]) or (l_wet and not (lowered and is_wet) and (not is_wet or ll > out[0] + LAKE_OVER_M)):
				out[0] = ll
				is_wet = l_wet
				# у края реки — её течение, пена и цвет, к LAKE_FADE_M сходят к озёрным
				var riv := off < 1.0
				out[1] = near[2] if riv else 0.0
				out[2] = near[3] if riv else 0.0
				out[3] = near[4] * (1.0 - off) if riv else 0.0
				out[4] = KIND_LAKE
				out[5] = near[6] * (1.0 - off) if riv else 0.0
				out[6] = lerpf(near[8], 1.0, off) if riv else 1.0
	if not is_nan(out[0]) and not is_wet and out[0] > g:
		out[0] = g - SKIRT_M
	return out


## Вид и доля озера одним числом (вид 0…7 + 8 · доля в SHARE_STEPS-х); разбирает шейдер (fw_kind).
static func pack_kind(kind: float, share: float) -> float:
	return kind + 8.0 * roundf(clampf(share, 0.0, 1.0) * SHARE_STEPS)


## Край глубины: bed — земля, от которой меряется глубина (см. build); f < 0 — в воде глубже edge_depth_m и не океан; низ и верх полосы — только у точек в воде
## (у остальных NAN: на пересечении берётся уровень глубокой точки).
func _edge(bed: PackedFloat32Array, lv: PackedFloat32Array, wet: PackedByteArray, sea: PackedByteArray, steep: PackedByteArray,
		chunk_size: int, cell_size: float) -> PackedVector3Array:
	var nn := lv.size()
	var f := PackedFloat32Array()
	f.resize(nn)
	var ylo := PackedFloat32Array()
	ylo.resize(nn)
	var yhi := PackedFloat32Array()
	yhi.resize(nn)
	var any := false
	for i in nn:
		if wet[i] == 0:
			f[i] = 0.05
			ylo[i] = NAN
			yhi[i] = NAN
			continue
		var s := bed[i] - (lv[i] - edge_depth_m)
		if s < 0.0 and sea[i] == 0 and steep[i] == 0:
			f[i] = s
			any = true
		else:
			f[i] = maxf(s, 0.05)
		ylo[i] = lv[i] - edge_depth_m - EDGE_BELOW_M
		yhi[i] = lv[i] + edge_height_m
	if not any:
		return PackedVector3Array()
	return DeepWaterEdge.contour(f, ylo, yhi, chunk_size, cell_size)


## Рисует ли океан гладь в точке p (маска с линейной выборкой, как в ocean.gdshader и deep_water_edge.gd).
func _is_sea(p: Vector2) -> bool:
	var w := sea_mask.get_width()
	var u := p / sea_step - Vector2(0.5, 0.5)
	var x0 := clampi(floori(u.x), 0, w - 1)
	var z0 := clampi(floori(u.y), 0, w - 1)
	var x1 := clampi(x0 + 1, 0, w - 1)
	var z1 := clampi(z0 + 1, 0, w - 1)
	var fx := clampf(u.x - floorf(u.x), 0.0, 1.0)
	var fz := clampf(u.y - floorf(u.y), 0.0, 1.0)
	var a := lerpf(sea_mask.get_pixel(x0, z0).r, sea_mask.get_pixel(x1, z0).r, fx)
	var b := lerpf(sea_mask.get_pixel(x0, z1).r, sea_mask.get_pixel(x1, z1).r, fx)
	return lerpf(a, b, fz) >= 0.5
