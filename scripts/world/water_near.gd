extends RefCounted
## Близость к пресной воде (этап 7.4): «сырость» точки 0…1 — близко ли гладь реки или озера и низко ли над ней земля.
## 1 — у самой воды и в ней, 0 — дальше полосы или выше HIGH_M над гладью (край ущелья). Моря не касается.
## Только чтение готовых карт — можно звать из рабочих потоков.

const RiverWater := preload("res://scripts/world/river_water.gd")
const LakeMap := preload("res://scripts/world/lake_map.gd")
## Полоса у реки — шириной с неё саму, но в этих пределах, м; у озера — LAKE_M (решение владельца).
const RIVER_MIN_M := 8.0
const RIVER_MAX_M := 30.0
const LAKE_M := 30.0
## Высота земли над гладью: до LOW_M сырость полная, к HIGH_M сходит к нулю, м.
const LOW_M := 1.0
const HIGH_M := 2.0
## Река на уровне моря (устье) — уже море: сырости нет, полная — когда гладь выше моря на столько, м.
const SEA_FADE_M := 0.5

var river_water : RiverWater = null
var lakes : LakeMap = null
var sea_level : float = 0.0


## Сырость в точке (x, z) при высоте земли h (с прорезом русел), 0…1.
func wetness(x: float, z: float, h: float) -> float:
	var out := 0.0
	if river_water != null:
		var r := river_water.water_at(x, z, RIVER_MAX_M)
		if not r.is_empty():
			out = share(maxf(-r[1], 0.0), clampf(2.0 * r[10], RIVER_MIN_M, RIVER_MAX_M), h - r[0]) \
					* clampf((r[0] - sea_level) / SEA_FADE_M, 0.0, 1.0)
	if lakes != null and out < 1.0:
		var s := lakes.shore_at(Vector2(x, z))
		for i in range(0, s.size(), 2):
			out = maxf(out, share(s[i + 1], LAKE_M, h - s[i]))
	return out


## Сырость на расстоянии dist м от глади при полосе strip м и высоте above м над гладью.
static func share(dist: float, strip: float, above: float) -> float:
	return clampf(1.0 - dist / strip, 0.0, 1.0) * clampf((HIGH_M - above) / (HIGH_M - LOW_M), 0.0, 1.0)
