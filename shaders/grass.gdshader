shader_type spatial;

render_mode cull_disabled;

// --- Данные рельефа чанка (R = высота в метрах, G = маска плотности травы 0.0..1.0) ---
uniform sampler2D terrain_data : filter_nearest, repeat_disable;
uniform float chunk_size_world = 16.0;
// Угол чанка относительно точки старта (не меняется при переносе начала координат).
uniform vec2 chunk_world_pos;
// Сдвиг сцены к координатам от старта: позиция в сцене + scene_to_start = позиция от старта.
// Обновляется при переносе начала координат (ChunkStreamer.update_scene_to_start).
uniform vec2 scene_to_start = vec2(0.0);

// --- Цвета травы по биомам (сетка чанка (chunk_size+1)², пиксель = точка сетки) и шум оттенков ---
uniform sampler2D grass_top : source_color, filter_linear, repeat_disable;
uniform sampler2D grass_root : source_color, filter_linear, repeat_disable;
uniform sampler2D color_noise;
uniform float color_noise_scale = 20.0;

// --- Настройки ветра ---
uniform sampler2D wind_noise;
uniform float noise_scale = 0.01;
uniform vec2 wind_wave_vec = vec2(-0.1, 0.0);
uniform vec3 wind_direction = vec3(1.0, -0.5, 0.0);
uniform float wind_strength = 0.75;

varying vec2 world_xz; // координаты от точки старта (не зависят от переносов)
varying float v_grass_mask;
varying vec3 v_color;  // верхушка
varying vec3 v_color2; // корень

void vertex() {
	// 1. Вычисляем координаты инстанса относительно чанка для UV сэмплирования
	vec3 instance_world_pos = MODEL_MATRIX[3].xyz;
	vec2 chunk_uv = clamp((instance_world_pos.xz + scene_to_start - chunk_world_pos) / chunk_size_world, 0.0, 1.0);
	
	// 2. Считываем данные рельефа чанка: R = высота, G = маска препятствий
	vec4 terrain_sample = texture(terrain_data, chunk_uv);
	float terrain_height = terrain_sample.r;
	float grass_mask = terrain_sample.g;
	v_grass_mask = grass_mask;
	// Цвета травы: центры крайних пикселей — на краях чанка.
	vec2 grid_px = vec2(textureSize(grass_top, 0));
	vec2 color_uv = (chunk_uv * (grid_px - 1.0) + 0.5) / grid_px;
	v_color = textureLod(grass_top, color_uv, 0.0).rgb;
	v_color2 = textureLod(grass_root, color_uv, 0.0).rgb;
	
	// 3. Плавное уменьшение высоты травы на границе препятствий (градиент).
	// Жёсткого схлопывания вершин (VERTEX = vec3(0.0)) нет: blade_height_scale
	// уводит куст в ноль плавно, а жёсткий коллапс одной вершины треугольника
	// при живой соседней порождал спайки-искажения.
	float blade_height_scale = clamp(grass_mask * 1.4, 0.0, 1.0);
	VERTEX.y *= blade_height_scale;
	
	// 4. Поднимаем травинку на точную высоту поверхности рельефа
	VERTEX.y += terrain_height;
	
	// 5. Покачивание от ветра (верхушка колышется, корень неподвижен)
	vec3 world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_xz = world_pos.xz + scene_to_start;
	vec2 noise_uv = world_xz * noise_scale + (TIME * wind_wave_vec);
	float noise_value = texture(wind_noise, noise_uv).r;
	
	float sway_mask = 1.0 - UV.y;
	float sway = noise_value * wind_strength;
	vec3 wind_dir = length(wind_direction) > 0.001 ? normalize(wind_direction) : vec3(1.0, 0.0, 0.0);
	vec3 global_sway = wind_dir * sway * sway_mask;
	
	// Перевод мирового смещения ветра в локальные координаты вершины:
	// mat3(inverse(MODEL_MATRIX)) компенсирует случайный масштаб и поворот
	// инстанса, иначе амплитуда ветра зависела от scale_rnd и ориентации куста.
	VERTEX += (mat3(inverse(MODEL_MATRIX)) * global_sway) * blade_height_scale;
}

void fragment() {
	// Не рендерить схлопнутые треугольники
	if (v_grass_mask < 0.05) {
		discard;
	}
	
	vec3 noise_level = texture(color_noise, world_xz / color_noise_scale).rgb;
	ALBEDO = mix(v_color, v_color2, UV.y) * mix(v_color, v_color2, noise_level.r);
	
	if (!FRONT_FACING) {
		NORMAL = -NORMAL;
	}
}
