@tool
class_name BiomeData
extends Resource
## Биом мира: как выглядит и где лежит. Где лежит — условия «от … до» с плавным краем
## (вес условия 1 внутри, 0 снаружи, переход шириной «край» по обе стороны границы).
## Биомы ложатся слоями по приоритету (больший — раньше): каждый берёт свою долю из того,
## что осталось от слоёв выше; самый нижний биом суши забирает остаток.
## Новый биом — новый ресурс в списке «Биомы» генератора, код не трогаем.

@export var name: String = "Biome"
@export var ground_color: Color = Color(0.44, 0.73, 0.26, 1.0)

@export_group("Где лежит")
## Водный биом: занимает всё, что ниже уровня воды (условия ниже для него не важны). Нужен ровно один.
@export var water: bool = false
## Порядок слоёв: больший приоритет ложится раньше (выше).
@export var priority: int = 0
## Высота над уровнем воды, м.
@export var height_range: Vector2 = Vector2(-100000.0, 100000.0)
@export_range(0.0, 1000.0, 0.1, "suffix:m") var height_blend: float = 0.0
## Крутизна склона, °.
@export var slope_range: Vector2 = Vector2(-1.0, 91.0)
@export_range(0.0, 45.0, 0.1, "suffix:°") var slope_blend: float = 0.0
## Температура 0…1 (холодно — тепло; с высотой падает).
@export var temperature_range: Vector2 = Vector2(-10.0, 10.0)
@export_range(0.0, 1.0, 0.01) var temperature_blend: float = 0.0
## Влажность 0…1 (сухо — влажно).
@export var humidity_range: Vector2 = Vector2(-10.0, 10.0)
@export_range(0.0, 1.0, 0.01) var humidity_blend: float = 0.0
## Холмистость 0…1 (0 — равнина, 1 — холмистая область).
@export var hilliness_range: Vector2 = Vector2(-10.0, 10.0)
@export_range(0.0, 1.0, 0.01) var hilliness_blend: float = 0.0
## Сырость 0…1: близость к реке или озеру (water_near.gd): 1 — у воды, 0 — дальше полосы или высоко над гладью.
@export var wetness_range: Vector2 = Vector2(-10.0, 10.0)
@export_range(0.0, 1.0, 0.01) var wetness_blend: float = 0.0

@export_group("Покров")
## Голый биом (камень, снег): без объектов, даже соседних биомов на краю (траву убирает плотность травы 0).
@export var bare: bool = false
## Граница в пикселе: край этого слоя рисует видеокарта в каждой точке экрана — узкий (~30 см) и с лёгким
## шумом, по высоте, крутизне и температуре точки, а не по узлам сетки (иначе зубцы по треугольникам и мыло).
## Только для самых верхних по приоритету слоёв (не больше трёх подряд) без условий влажности, холмистости и сырости,
## без травы. Веса для объектов и травы по-прежнему считает процессор — граница на месте, где вес 0,5.
@export var pixel_edge: bool = false

@export_group("Объекты")
## Объекты биома (деревья, камни, кусты…). Один и тот же ресурс можно класть в несколько биомов —
## на их границе объект редеет плавно.
@export var objects: Array[SpawnableItem] = []
## Плотность объектов 0…1: множитель вероятности для всех объектов биома.
@export_range(0.0, 1.0, 0.01) var object_density: float = 1.0
## Плотность отдельных объектов в этом биоме: объект → множитель (нет записи — 1).
## Например, сосна в лесу 0.5, а в тайге как есть.
@export var object_multipliers: Dictionary[SpawnableItem, float] = {}

@export_group("Полог леса (издали)")
## Как биом выглядит издали, где отдельные деревья уже не рисуются: дальний рельеф
## поднимается на высоту полога и окрашивается в цвет крон. 0 — полога нет (луг, степь).
## Доля покрытия 0…1: насколько земля издали закрыта кронами (цвет и высота × доля).
@export_range(0.0, 1.0, 0.01) var canopy_cover: float = 0.0
## Средняя высота крон над землёй, м.
@export_range(0.0, 60.0, 0.1, "suffix:m") var canopy_height: float = 0.0
## Цвет крон издали.
@export var canopy_color: Color = Color(0.2, 0.35, 0.15, 1.0)

@export_group("Трава")
## Плотность травы 0…1: доля травинок, которые остаются (0 — травы нет).
@export_range(0.0, 1.0, 0.01) var grass_density: float = 1.0
## Цвет верхушки травинки.
@export var grass_color: Color = Color(0.0, 0.8627451, 0.0, 1.0)
## Цвет травинки у корня.
@export var grass_color_root: Color = Color(0.0, 0.3647059, 0.0, 1.0)


## Вес условий биома в точке, 0…1: произведение плавных окон по всем условиям.
func climate_window(height_above_m: float, slope_deg: float, temperature: float,
		humidity: float, hilliness: float, wetness: float = 0.0) -> float:
	var w := window(height_above_m, height_range, height_blend)
	if w <= 0.0:
		return 0.0
	w *= window(slope_deg, slope_range, slope_blend)
	if w <= 0.0:
		return 0.0
	w *= window(temperature, temperature_range, temperature_blend)
	if w <= 0.0:
		return 0.0
	w *= window(humidity, humidity_range, humidity_blend)
	if w <= 0.0:
		return 0.0
	w *= window(hilliness, hilliness_range, hilliness_blend)
	if w <= 0.0:
		return 0.0
	return w * window(wetness, wetness_range, wetness_blend)


## Плавное окно: 1 внутри range (x — от, y — до), 0 снаружи, край ±blend вокруг каждой границы.
static func window(v: float, r: Vector2, blend: float) -> float:
	return _step_up(v, r.x, blend) * (1.0 - _step_up(v, r.y, blend))


## 0 ниже edge − blend, 1 выше edge + blend, плавно между; при blend = 0 — ступенька.
static func _step_up(v: float, edge: float, blend: float) -> float:
	if blend <= 0.0:
		return 1.0 if v >= edge else 0.0
	return smoothstep(edge - blend, edge + blend, v)
