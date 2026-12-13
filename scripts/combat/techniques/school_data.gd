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
## Подсказка ИИ (4.7): защищаться сначала рывком (лёгкая, тяжёлая, Серия), блок — если рывка нет. Натиск: блок дорогой.
@export var dash_first_defense: bool = false
