shader_type spatial;
// Молния: ломаная лента, всегда повёрнутая к камере. Середина белая с чёткой кромкой, вокруг мягкий ореол.
// Туман сцены в ливень скрыл бы её за километр, поэтому дымка своя. Форму строит scripts/world/lightning.gd.
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, fog_disabled, shadows_disabled;

#include "res://shaders/earth.gdshaderinc"

uniform float power = 0.0;       // яркость сейчас
uniform float grown = 1.0;       // докуда молния дошла: 0 — туча, 1 — земля
uniform vec3 core_color : source_color = vec3(1.0, 0.98, 1.0);
uniform vec3 halo_color : source_color = vec3(0.52, 0.60, 1.0);
uniform float half_width_m = 1.3;
uniform float half_width_min = 0.0011;  // не тоньше этой доли расстояния: видна и вдали
uniform float halo_size = 9.0;          // ореол шире середины во столько раз
uniform float haze_density = 0.00016;

varying float v_side;
varying float v_along;
varying float v_seen;

// NORMAL — направление ленты, UV.x — сторона, UV.y — путь от тучи 0…1, UV2.x — доля ширины.
void vertex() {
	vec3 at = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	at.y -= earth_drop(MODEL_MATRIX[3].xyz, CAMERA_POSITION_WORLD);
	vec3 ray = at - CAMERA_POSITION_WORLD;
	float dist = length(ray);
	vec3 side = normalize(cross(NORMAL, ray / dist) + vec3(1e-5, 0.0, 0.0));
	at += side * (UV.x * UV2.x * halo_size * max(half_width_m, dist * half_width_min));
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(at, 1.0);
	v_side = UV.x;
	v_along = UV.y;
	v_seen = exp(-dist * haze_density);
}

void fragment() {
	if (v_along > grown) {
		discard;
	}
	float a = abs(v_side) * halo_size;
	float core = 1.0 - smoothstep(1.0 - fwidth(a), 1.0 + fwidth(a), a);
	float halo = pow(1.0 - abs(v_side), 3.0) * 0.45;
	ALBEDO = (core_color * core * 1.6 + halo_color * halo) * power * v_seen;
}
