shader_type spatial;
// Зарево вокруг молнии под тучей: мягкий круг лицом к камере. Небо при вспышке не пересчитывается.
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, fog_disabled, shadows_disabled;

uniform float power = 0.0;
uniform float radius_m = 1500.0;
uniform vec3 color : source_color = vec3(0.52, 0.60, 1.0);

void vertex() {
	vec4 at = VIEW_MATRIX * vec4(MODEL_MATRIX[3].xyz, 1.0);
	at.xy += VERTEX.xy * radius_m;
	POSITION = PROJECTION_MATRIX * at;
}

void fragment() {
	float d = max(1.0 - length(UV * 2.0 - 1.0), 0.0);
	ALBEDO = color * d * d * power;
}
