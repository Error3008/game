class_name WorldDebugMap
extends RefCounted
## Отладочная 2D-карта мира (кнопка get_map_image в инспекторе): биомы, высоты, маски леса и холмов,
## поверх — зона генерации. Только чтение выборки рельефа, в основном потоке.

enum Mode {
	BIOMES,
	BIOMES_SHADED,
	HEIGHTMAP,
	FOREST_SPAWN_MASK,
	ROUGHNESS_MAP,
}

var sampler : TerrainSampler
var water_level : float = 0.0
var mode : Mode = Mode.BIOMES_SHADED
var image_size : int = 1024
## Мировые координаты левого верхнего пикселя.
var offset : Vector2 = Vector2.ZERO
## Метров на пиксель.
var zoom : float = 128.0
var draw_zone : bool = true
## Зона генерации: центр (мировые координаты) и радиус (м).
var zone_center : Vector2 = Vector2.ZERO
var zone_radius : float = 0.0


func render() -> Image:
	var map := Image.create(image_size, image_size, false, Image.FORMAT_RGB8)
	var need_shading := (mode == Mode.BIOMES_SHADED)

	for y in range(image_size):
		for x in range(image_size):
			var world_x : float = offset.x + (x * zoom)
			var world_y : float = offset.y + (y * zoom)
			var world_pos := Vector2(world_x, world_y)

			var height := sampler.height(world_pos)
			var pixel_color : Color

			match mode:
				Mode.BIOMES, Mode.BIOMES_SHADED:
					pixel_color = sampler.color(world_pos, height)

					if need_shading and height > water_level:
						# Псевдо-затенение рельефа (свет падает с северо-запада)
						var prev_pos := Vector2(world_x - zoom, world_y - zoom)
						var prev_height := sampler.height(prev_pos)
						var slope := (prev_height - height) * 8.0
						var shade := clampf(1.0 + slope, 0.45, 1.4)
						pixel_color = Color(
							clampf(pixel_color.r * shade, 0.0, 1.0),
							clampf(pixel_color.g * shade, 0.0, 1.0),
							clampf(pixel_color.b * shade, 0.0, 1.0),
							1.0
						)

				Mode.HEIGHTMAP:
					var norm_h := clampf((height + 0.5) / 1.5, 0.0, 1.0)
					if height <= water_level:
						pixel_color = Color(0.0, 0.1, 0.3).lerp(Color(0.1, 0.4, 0.7), norm_h)
					else:
						pixel_color = Color(norm_h, norm_h, norm_h)

				Mode.FOREST_SPAWN_MASK:
					var w_f := sampler.forest_weight(world_pos)
					pixel_color = Color(w_f * 0.1, 0.08 + w_f * 0.7, w_f * 0.15)

				Mode.ROUGHNESS_MAP:
					var w_h := sampler.hills_weight(world_pos)
					pixel_color = Color(w_h * 0.85, w_h * 0.55, w_h * 0.2)

			map.set_pixel(x, y, pixel_color)

	if draw_zone:
		_draw_zone(map)
	return map


## Зона генерации: жёлтый крестик в центре и красная окружность радиуса.
func _draw_zone(map: Image) -> void:
	var center_px_x := int((zone_center.x - offset.x) / zoom)
	var center_px_y := int((zone_center.y - offset.y) / zoom)
	var radius_px := int(zone_radius / zoom)

	if radius_px < 1:
		radius_px = 1

	var border_color := Color(1.0, 0.15, 0.15, 1.0) # Ярко-красный круг зоны
	var center_color := Color(1.0, 1.0, 0.0, 1.0)  # Желтый крестик центра

	# Отрисовка центра (крестик 5x5)
	for dx in range(-2, 3):
		var px := center_px_x + dx
		var py := center_px_y
		if px >= 0 and px < image_size and py >= 0 and py < image_size:
			map.set_pixel(px, py, center_color)
	for dy in range(-2, 3):
		var px := center_px_x
		var py := center_px_y + dy
		if px >= 0 and px < image_size and py >= 0 and py < image_size:
			map.set_pixel(px, py, center_color)

	# Отрисовка окружности радиуса генерации
	var cx := center_px_x
	var cy := center_px_y
	var r := radius_px

	var x := 0
	var y := r
	var d := 1 - r

	var plot_circle_points := func(plot_x: int, plot_y: int):
		var points := [
			Vector2i(cx + plot_x, cy + plot_y),
			Vector2i(cx - plot_x, cy + plot_y),
			Vector2i(cx + plot_x, cy - plot_y),
			Vector2i(cx - plot_x, cy - plot_y),
			Vector2i(cx + plot_y, cy + plot_x),
			Vector2i(cx - plot_y, cy + plot_x),
			Vector2i(cx + plot_y, cy - plot_x),
			Vector2i(cx - plot_y, cy - plot_x),
		]
		for pt in points:
			if pt.x >= 0 and pt.x < image_size and pt.y >= 0 and pt.y < image_size:
				map.set_pixel(pt.x, pt.y, border_color)

	while x <= y:
		plot_circle_points.call(x, y)
		x += 1
		if d < 0:
			d += 2 * x + 1
		else:
			y -= 1
			d += 2 * (x - y) + 1
