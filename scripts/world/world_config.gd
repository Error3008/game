@tool
class_name WorldConfig
extends Resource
## Общие настройки мира. Один сид мира → все производные сиды (шумы, объекты, трава).
## Сиды шумов = сид мира + SEED_*, объекты и трава = сид мира + 1337.

## Сдвиги сидов шумов относительно сида мира.
## 1…4 занимали шумы старого мира (удалён на этапе 2.6); номера не сдвигаем, чтобы мир не поменялся.
const SEED_MICRO := 0
const SEED_FOREST := 5
const SEED_CONTINENT := 6
const SEED_CONTINENT_WARP := 7
const SEED_MOUNTAIN_MASK := 8
const SEED_MOUNTAIN_RIDGE := 9
const SEED_MOUNTAIN_WARP := 10
const SEED_HILL_AREA := 11
const SEED_HILL := 12
const SEED_SPUR := 13
const SEED_DETAIL := 14
const SEED_TEMPERATURE := 15
const SEED_HUMIDITY := 16
const SEED_WEATHER := 17
## Сдвиг сида объектов и травы.
const SEED_OBJECTS := 1337

## Главный сид: меняешь его — меняется весь мир.
@export var world_seed : int = 0
## Клеток на сторону чанка.
@export var chunk_size : int = 16
## Размер клетки в метрах.
@export var cell_size : float = 1.0
## Сторона мира, м: от неё зависят форма материка и край; хребты и холмы — нет.
@export_range(1000.0, 1000000.0, 1.0, "exp", "suffix:m") var world_size : float = 64000.0
## Уровень воды, м.
@export var water_level : float = 0.0


func noise_seed(offset: int) -> int:
	return world_seed + offset


func objects_seed() -> int:
	return world_seed + SEED_OBJECTS
