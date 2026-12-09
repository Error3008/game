class_name EnemyArchetype
extends Resource
## Архетип врага (4.4): готовый «вкус» — билд, школа, характер и умение одним полем.
## Ресурс общий: в рантайме не менять; разброс делает Enemy при спавне (archetype_variation).

@export var display_name: String = ""
## Билд (броня/ловкость). null = stats по умолчанию у Enemy.
@export var stats: CharacterStats = null
## Школа приёмов. null = воин без школы.
@export var school: SchoolData = null
## Характер (стиль). null = базовые параметры контроллера.
@export var personality: AIPersonality = null
## Профессионализм (умение), 0–1.
@export_range(0.0, 1.0, 0.05) var professionalism: float = 0.75
