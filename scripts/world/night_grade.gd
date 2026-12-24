extends RefCounted
## Ночная цветокоррекция кадра: зелень и трава уходят в синеву (как видит глаз при луне), снег и пена спокойнее.
## Небо, вода, красное и оранжевое почти не меняются. Синим светом этого не добиться: в краске листвы нет синего.
## Таблицы цвета (куб SIZE³) для ступеней от «дня» до «ночи» считаются один раз в рабочем потоке.

const SIZE := 24
const STEPS := 24  ## ступеней перехода; одна ступень глазу не видна

var _green: float
var _snow: float
var _images: Array[Array] = []  # [ступень] → SIZE слоёв Image; ступень 0 — день, её нет в таблице
var _textures: Array[ImageTexture3D] = []
var _task: int = -1


## [param green] — насколько зелень уходит в синеву, [param snow] — насколько приглушить яркие светлые места.
func _init(green: float, snow: float) -> void:
	_green = green
	_snow = snow
	_images.resize(STEPS)
	_textures.resize(STEPS)
	_task = WorkerThreadPool.add_task(_build)


## Дождаться рабочего потока (перед удалением).
func finish() -> void:
	if _task != -1:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1


## Выставить коррекцию: [param night] 0 — день (выключена, ничего не стоит), 1 — ночь.
func apply(environment: Environment, night: float) -> void:
	var step: int = roundi(clampf(night, 0.0, 1.0) * STEPS)
	if step > 0 and _task != -1:
		finish()
	environment.adjustment_enabled = step > 0
	if step == 0:
		return
	if _textures[step - 1] == null:
		var tex := ImageTexture3D.new()
		var layers: Array[Image] = []
		layers.assign(_images[step - 1])
		tex.create(Image.FORMAT_RGBAH, SIZE, SIZE, SIZE, false, layers)
		_textures[step - 1] = tex
		_images[step - 1] = []
	if environment.adjustment_color_correction != _textures[step - 1]:
		environment.adjustment_color_correction = _textures[step - 1]


## Цвет ночью (значения экрана 0…1).
static func grade(c: Vector3, green: float, snow: float) -> Vector3:
	var lum: float = c.dot(Vector3(0.25, 0.6, 0.15))
	# зелёное и жёлтое — в синеву; рыжее и красное (кора, кровь, огонь) остаётся
	var k: float = green * smoothstep(0.0, 0.25, c.y - c.z) * (1.0 - smoothstep(0.02, 0.15, c.x - c.y))
	var res: Vector3 = c.lerp(Vector3(0.4, 1.02, 1.3) * lum, k)
	# яркое, но не слепящее (снег, пена) темнее; белое (звёзды, луна, блики) не трогаем
	var low: float = minf(c.x, minf(c.y, c.z))
	return res * (1.0 - snow * smoothstep(0.35, 0.65, low) * (1.0 - smoothstep(0.8, 1.0, low)))


func _build() -> void:
	var from := PackedFloat32Array()
	var to := PackedFloat32Array()
	from.resize(SIZE * SIZE * SIZE * 4)
	to.resize(from.size())
	var i: int = 0
	for b: int in SIZE:
		for g: int in SIZE:
			for r: int in SIZE:
				# движок читает таблицу прямо по цвету, поэтому узел стоит в середине своей ячейки
				var c: Vector3 = (Vector3(r, g, b) + Vector3.ONE * 0.5) / float(SIZE)
				var n: Vector3 = grade(c, _green, _snow)
				from[i] = c.x; from[i + 1] = c.y; from[i + 2] = c.z; from[i + 3] = 1.0
				to[i] = n.x; to[i + 1] = n.y; to[i + 2] = n.z; to[i + 3] = 1.0
				i += 4
	var layer: int = SIZE * SIZE * 4
	var mixed := PackedFloat32Array()
	mixed.resize(from.size())
	for s: int in STEPS:
		var t: float = float(s + 1) / STEPS
		for j: int in from.size():
			mixed[j] = lerpf(from[j], to[j], t)
		var layers: Array[Image] = []
		for b: int in SIZE:
			var im := Image.create_from_data(SIZE, SIZE, false, Image.FORMAT_RGBAF,
					mixed.slice(b * layer, (b + 1) * layer).to_byte_array())
			im.convert(Image.FORMAT_RGBAH)
			layers.append(im)
		_images[s] = layers
