shader_type spatial;
// Неподвижные объекты ближних чанков (камни, брёвна, пни, кактусы, грибы, ветки): тот же вид, что
// у их StandardMaterial3D (текстура без сглаживания, обе стороны), плюс дальность по каждому объекту,
// как в tree.gdshader. ChunkStreamer подставляет его вместо материала модели (texture и цвет — из него).
render_mode cull_disabled;

global uniform bool lod_override;
global uniform vec3 lod_center;

uniform sampler2D albedo_texture : source_color, filter_nearest;
uniform vec4 albedo_color : source_color = vec4(1.0);
instance uniform vec2 near_fade = vec2(1.0e9, 1.0e9);

void vertex() {
	vec3 eye = lod_override ? lod_center : MAIN_CAM_INV_VIEW_MATRIX[3].xyz;
	float d = distance(MODEL_MATRIX[3].xyz, eye);
	if (d >= near_fade.y) {
		VERTEX = vec3(0.0);
	} else if (near_fade.y > near_fade.x) {
		VERTEX *= 1.0 - smoothstep(near_fade.x, near_fade.y, d);
	}
}

void fragment() {
	ALBEDO = texture(albedo_texture, UV).rgb * albedo_color.rgb;
}
