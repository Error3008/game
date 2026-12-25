shader_type spatial;
// Ближний рельеф (чанки), этап 4.5: цвет земли из COLOR, а там, где трава уже не рисуется,
// плавный переход к цвету издали (CUSTOM0) — тому же, что у дальнего рельефа.
// Цвета вершин в sRGB, переводятся в линейные (как vertex_color_is_srgb у прежнего материала).
//
// Граница в пикселе (pixel_edge.gdshaderinc, сейчас снег, скалы и песок) и мокрая полоса у воды (pe_wet): COLOR и CUSTOM0 — цвета БЕЗ этих слоёв,
// слои кладутся в каждой точке экрана; CUSTOM1 — температура без высоты и крутизна в узле.
// Параметры слоёв задаёт chunk_streamer (TerrainSampler.pixel_edge_params).

// Точка дальности (отладка, свободная камера F2): если lod_override — расстояния для дальности считаются
// от lod_center (игрок), а не от камеры. В обычной игре lod_override = false — всё от камеры, как было.
global uniform bool lod_override;
global uniform vec3 lod_center;
vec3 lod_eye(vec3 cam) { return lod_override ? lod_center : cam; }

uniform float fade_start = 50.0;   // м от камеры: начало перехода к цвету издали
uniform float fade_end = 60.0;     // м от камеры: дальше — только цвет издали

#include "res://shaders/pixel_edge.gdshaderinc"
#include "res://shaders/cloud_shade.gdshaderinc"

// Угол чанка в координатах генерации (м); задаёт chunk_streamer — шум края не зависит от переноса нуля сцены.
instance uniform vec2 chunk_origin = vec2(0.0);

varying vec4 v_far;      // цвет издали; a — скала у водопада
varying float v_dist;
varying vec3 v_gen;      // координаты генерации: x, высота, z
varying vec2 v_edge;     // температура без высоты, крутизна °
varying vec3 v_local;    // координаты в чанке (малые числа — для метров в пикселе)

vec3 srgb_to_linear(vec3 c) {
	return mix(pow((c + vec3(0.055)) * (1.0 / 1.055), vec3(2.4)), c * (1.0 / 12.92), lessThan(c, vec3(0.04045)));
}

void vertex() {
	v_far = CUSTOM0;
	v_edge = CUSTOM1.xy;
	v_local = VERTEX;
	v_gen = vec3(VERTEX.x + chunk_origin.x, VERTEX.y, VERTEX.z + chunk_origin.y);
	v_cloud_sun = cloud_sun_diff((MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz, CAMERA_POSITION_WORLD);
	v_dist = distance((MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz, lod_eye(CAMERA_POSITION_WORLD));
}

void fragment() {
	vec3 near_c = COLOR.rgb;
	vec3 far_c = v_far.rgb;
	vec4 px = pixel_edge_layers(v_gen, v_local, v_edge.y, v_edge.x);
	near_c = px.rgb + near_c * px.a;
	far_c = px.rgb + far_c * px.a;
	vec3 c = mix(near_c, far_c, smoothstep(fade_start, fade_end, v_dist));
	float rk = pe_rock(v_far.a, v_gen, v_local);
	vec3 facet = pe_facet(VERTEX);
	if (rk > 0.0) {
		c = mix(c, rock_color, rk);
		NORMAL = normalize(mix(NORMAL, facet, rk));
	}
	ALBEDO = srgb_to_linear(c * pe_wet(v_gen, v_local, v_edge.y));
	EMISSION = cloud_sun_fix(ALBEDO, NORMAL, VIEW_MATRIX);
}
