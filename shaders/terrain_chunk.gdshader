shader_type spatial;
// Ближний рельеф (чанки), этап 4.5: цвет земли из COLOR, а там, где трава уже не рисуется,
// плавный переход к цвету издали (CUSTOM0) — тому же, что у дальнего рельефа.
// Цвета вершин в sRGB, переводятся в линейные (как vertex_color_is_srgb у прежнего материала).

// Точка дальности (отладка, свободная камера F2): если lod_override — расстояния для дальности считаются
// от lod_center (игрок), а не от камеры. В обычной игре lod_override = false — всё от камеры, как было.
global uniform bool lod_override;
global uniform vec3 lod_center;
vec3 lod_eye(vec3 cam) { return lod_override ? lod_center : cam; }

uniform float fade_start = 50.0;   // м от камеры: начало перехода к цвету издали
uniform float fade_end = 60.0;     // м от камеры: дальше — только цвет издали

varying vec3 v_far;
varying float v_dist;

vec3 srgb_to_linear(vec3 c) {
	return mix(pow((c + vec3(0.055)) * (1.0 / 1.055), vec3(2.4)), c * (1.0 / 12.92), lessThan(c, vec3(0.04045)));
}

void vertex() {
	v_far = CUSTOM0.rgb;
	v_dist = distance((MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz, lod_eye(CAMERA_POSITION_WORLD));
}

void fragment() {
	vec3 c = mix(COLOR.rgb, v_far, smoothstep(fade_start, fade_end, v_dist));
	ALBEDO = srgb_to_linear(c);
}
