class_name WorldConfig
extends Resource
## Общие настройки мира. Один сид мира → все производные сиды (шумы, объекты, трава).
## world_seed = 0 даёт тот мир, что был до этапа 1 (сиды шумов 0…5, объекты 1337).

## Сдвиги сидов шумов относительно сида мира.
const SEED_MICRO := 0
const SEED_BASE := 1
const SEED_PLAINS := 2
const SEED_HILLS_SPAWN := 3
const SEED_HILLS_GEN := 4
const SEED_FOREST := 5
## Сдвиг сида объектов и травы.
const SEED_OBJECTS := 1337

## Главный сид: меняешь его — меняется весь мир.
@export var world_seed : int = 0
## Клеток на сторону чанка.
@export var chunk_size : int = 16
## Размер клетки в метрах.
@export var cell_size : float = 1.0
## Множитель нормированной высоты рельефа, м.
@export var height_scale : float = 100.0
## Уровень воды в нормированной высоте (до height_scale).
@export var water_level : float = 0.0


func noise_seed(offset: int) -> int:
	return world_seed + offset


func objects_seed() -> int:
	return world_seed + SEED_OBJECTS
