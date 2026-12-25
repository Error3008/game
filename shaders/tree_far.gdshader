shader_type spatial;
// Дальние копии деревьев и валунов (средний пояс, этап 5.5): без ветра (издали не виден) и без теней.
// Ближе fade_in_start объект не рисуется (там та же модель на том же месте в ближних чанках —
// подмена не видна), от fade_out_start до fade_out_end уменьшается до нуля (дальше — полог).
// Без discard: с ним видеокарта не отбрасывает закрытые пиксели заранее, в густом лесу дорого.
// fade_in_end не используется (оставлен для настройки).
render_mode cull_disabled, depth_draw_opaque;

#include "res://shaders/earth.gdshaderinc"

#include "res://shaders/cloud_shade.gdshaderinc"

uniform sampler2D albedo_texture : source_color, filter_nearest;
uniform vec4 albedo_color : source_color = vec4(1.0);
uniform float fade_in_start = 136.0;
uniform float fade_in_end = 156.0;
uniform float fade_out_start = 470.0;
uniform float fade_out_end = 500.0;

void vertex() {
	// Расстояние от камеры до самого объекта (не до вершины): объект виден или свёрнут целиком.
	v_cloud_sun = cloud_sun_diff(MODEL_MATRIX[3].xyz, CAMERA_POSITION_WORLD);
	float d = distance(MODEL_MATRIX[3].xyz, lod_eye(CAMERA_POSITION_WORLD));
	if (d < fade_in_start || d > fade_out_end) {
		VERTEX = vec3(0.0);  // свёрнут в точку — треугольники нулевые, пикселей нет
	} else {
		VERTEX *= 1.0 - smoothstep(fade_out_start, fade_out_end, d);
	}
	MODELVIEW_MATRIX[3].xyz -= VIEW_MATRIX[1].xyz * earth_drop(MODEL_MATRIX[3].xyz, CAMERA_POSITION_WORLD);   // вниз по миру
}

void fragment() {
	ALBEDO = texture(albedo_texture, UV).rgb * albedo_color.rgb;
	if (!FRONT_FACING) {
		NORMAL = -NORMAL;
	}
	EMISSION = cloud_sun_fix(ALBEDO, NORMAL, VIEW_MATRIX);
}
