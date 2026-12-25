shader_type spatial;
// Дождь и снег вокруг камеры (этап 11, scripts/world/weather_fx.gd). Каждая капля — ромб из двух треугольников;
// место считает вершинный шейдер: капли заполняют короб у камеры и заворачиваются через его края, поэтому на
// процессоре ничего не движется. Каждая третья капля — в коробе вдвое больше: это глубина дождя.
// Капля вытянута по скорости (наклон от ветра), снежинка кружится. Тоньше пикселя — бледнее, а не пунктиром.
render_mode blend_mix, cull_disabled, depth_draw_never, shadows_disabled, specular_disabled, vertex_lighting;

uniform vec3 box_m = vec3(20.0, 14.0, 20.0);
uniform vec3 rain_shift;      // путь капель, м: копится, поэтому смена ветра не дёргает
uniform vec3 snow_shift;
uniform vec3 grid_shift;      // переносы начала координат
uniform vec3 rain_velocity = vec3(0.0, -9.5, 0.0);
uniform float snow = 0.0;     // доля снежинок
uniform float strength = 1.0;
uniform vec3 rain_color : source_color = vec3(0.80, 0.87, 0.93);
uniform vec3 snow_color : source_color = vec3(0.96, 0.98, 1.0);
uniform float rain_alpha = 0.42;
uniform float snow_alpha = 0.92;
uniform float rain_length_m = 0.42;
uniform float rain_width_m = 0.007;   // половина ширины
uniform float snow_size_m = 0.030;

varying flat vec4 tint;

vec4 hash4(uint n) {
	uvec4 k = uvec4(n, n + 7919u, n + 15887u, n + 27109u) * 2654435761u;
	k = (k ^ (k >> uvec4(16u))) * 2246822519u;
	k = (k ^ (k >> uvec4(13u))) * 3266489917u;
	k ^= k >> uvec4(16u);
	return vec4(k & uvec4(0xffffffu)) / 16777215.0;
}

void vertex() {
	uint id = uint(INSTANCE_ID);
	vec4 r = hash4(id * 2u + 1u);
	vec4 q = hash4(id * 2u + 2u);
	float far = id % 3u == 0u ? 2.0 : 1.0;
	bool flake = q.x < snow;
	vec3 box = box_m * far;
	// Своя скорость кратна 1/20: накопленный путь заворачивается на 20 больших коробов без скачка.
	float own = 0.85 + 0.05 * floor(q.y * 6.0);
	vec3 eye = CAMERA_POSITION_WORLD;
	vec3 look = -INV_VIEW_MATRIX[2].xyz;
	vec3 mid = eye + vec3(look.x, look.y * 0.5, look.z) * box * 0.36;
	vec3 e = fract((r.xyz * box + (flake ? snow_shift : rain_shift) * own + grid_shift - mid) / box) - 0.5;
	vec3 p = mid + e * box;
	if (flake) {
		p.xz += vec2(sin(TIME * (0.9 + q.z) + r.w * 40.0), cos(TIME * (0.7 + q.w) + r.w * 23.0)) * 0.22;
	}
	vec3 to = p - eye;
	float dist = length(to);
	float px = dist * 2.0 / (abs(PROJECTION_MATRIX[1][1]) * VIEWPORT_SIZE.y);
	vec3 m = abs(e) * 2.0;
	float a = (1.0 - smoothstep(0.75, 1.0, max(m.x, max(m.y, m.z)))) * smoothstep(1.2, 3.0, dist) * strength;
	vec3 along;
	vec3 side;
	float w;
	if (flake) {
		float s = snow_size_m * (0.7 + 0.8 * r.w) * mix(1.0, far, 0.4);
		w = max(s, px * 0.7);
		a *= snow_alpha * (s * s) / (w * w);
		float turn = TIME * (q.z - 0.5) * 3.0 + q.w * 6.2831853;
		vec3 vx = INV_VIEW_MATRIX[0].xyz;
		vec3 vy = INV_VIEW_MATRIX[1].xyz;
		along = (vy * cos(turn) + vx * sin(turn)) * w;
		side = (vx * cos(turn) - vy * sin(turn)) * w * 0.8;
		tint = vec4(snow_color, a);
	} else {
		w = max(rain_width_m, px * 0.6);
		a *= rain_alpha * rain_width_m / w;
		vec3 dir = normalize(rain_velocity);
		along = -dir * rain_length_m * 0.5 * (0.7 + 0.6 * r.w) * far;
		side = normalize(cross(dir, to) + vec3(1e-5)) * w;
		tint = vec4(rain_color, a);
	}
	if (a < 0.004) {
		along = vec3(0.0);
		side = vec3(0.0);
	}
	VERTEX = p + side * VERTEX.x + along * VERTEX.y;   // узел в нуле сцены, без поворота
	NORMAL = vec3(0.0, 1.0, 0.0);
}

void fragment() {
	ALBEDO = tint.rgb;
	ALPHA = tint.a;
	ROUGHNESS = 1.0;
}
