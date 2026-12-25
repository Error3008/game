shader_type spatial;
// Утренний туман поверх земли, деревьев и неба: прямоугольник на весь экран, даль берётся из буфера глубины.
// Воду он не кроет — она рисуется позже и добавляет туман сама тем же расчётом (mist.gdshaderinc).
render_mode unshaded, blend_mix, depth_draw_never, depth_test_disabled, cull_disabled, fog_disabled, shadows_disabled;

#include "res://shaders/mist.gdshaderinc"

uniform sampler2D depth_tex : hint_depth_texture, filter_nearest, repeat_disable;

void vertex() {
	POSITION = vec4(VERTEX.xy, 1.0, 1.0);
}

void fragment() {
	float d = max(texture(depth_tex, SCREEN_UV).r, 1e-6);  // небо — просто очень далеко
	vec4 v = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, d, 1.0);
	vec3 pos = (INV_VIEW_MATRIX * vec4(v.xyz / v.w, 1.0)).xyz;
	ALBEDO = mist_tone(CAMERA_POSITION_WORLD, pos);
	ALPHA = mist_cover(CAMERA_POSITION_WORLD, pos, FRAGCOORD.xy);
}
