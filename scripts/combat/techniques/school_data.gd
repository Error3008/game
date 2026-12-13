class_name SchoolData
extends Resource
## Школа: набор приёмов и родные статы. Дерево приёмов появится в этапе 6, пока плоский список.

@export var id: StringName = &""
@export var display_name: String = ""
## Ключи родных статов (силa, ловкость и т.д.): дают синергии, не ограничения.
@export var native_stats: Array[StringName] = []
@export var techniques: Array[TechniqueData] = []
## Запал школы: максимум и реген в секунду (воин без школы запала не имеет).
@export var focus_max: float = 100.0
@export var focus_regen: float = 8.0
## Поправки школы к базовым статам (источник &"school"): например, Стойка — полное парирование.
@export var stat_modifiers: Array[StatModifier] = []
## Базовые действия школы (4.7): что школа разрешает из общего арсенала. Без школы можно всё.
## Натиск и Уловки не парируют; пинок только у Уловок. Отбив Стойки (пинок в блоке) — приём, флаг его не трогает.
@export var can_parry: bool = true
@export var can_kick: bool = true
## Подсказка ИИ (4.7): защищаться сначала рывком (тяжёлая, Напролом, Серия), блок — если рывка нет; лёгкие — в блок.
## Натиск: блок дорогой, но лёгкий удар в блок дешевле рывка.
@export var dash_first_defense: bool = false
## Подсказка ИИ (4.7): доля рывков назад при уклоне (остальное вбок поровну); −1 — по характеру (dodge_back_bias).
## Натиск 0.2: уходит вбок и остаётся на дистанции удара — давление.
@export_range(-1.0, 1.0, 0.05) var dash_back_share: float = -1.0
