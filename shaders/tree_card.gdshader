shader_type spatial;
// Дальние деревья-пластинки (этап 5.5 шаг 4, scripts/world/far_trees.gd): силуэты на 0,5 км — trees_far_m.
// Меш — три формы в долях (UV: x −0,5…0,5, y 0…1; UV2.x: 1 — ель, 0 — лиственное, 2 — картинка).
// Альфа цвета экземпляра: (порода + 0,5 + 16 у прореживаемых) / 32. Масштаб: x — ширина фигуры, y — высота.
// Два вида (use_images):
//   фигуры — форма по породе (conifer_mask), без прозрачности (ранняя проверка глубины);
//   картинки — прямоугольник с кадром породы из атласа (tree_impostor_baker.gd): ракурс из 8 по
//   направлению взгляда, вырезание по альфе, свет по снятым нормалям.
// Лишние формы сворачиваются в точку. Пластинка повёрнута к камере вокруг вертикали.
// У ближнего края (near_*) вырастает, у дальнего (far_*) уменьшается до нуля — вокруг точки
// на поверхности полога (доля высоты sink от низа), чтобы не «вылезать из земли».
// Прореживание: прореживаемые от thin_start до thin_end уходят, остальные раздаются
// (thin_grow_w, thin_grow_h), чтобы лес не редел на вид.
render_mode world_vertex_coords, cull_disabled, depth_draw_opaque;

// Точка дальности (отладка, свободная камера F2): если lod_override — расстояния для дальности считаются
// от lod_center (игрок), а не от камеры. В обычной игре lod_override = false — всё от камеры, как было.
global uniform bool lod_override;
global uniform vec3 lod_center;
vec3 lod_eye(vec3 cam) { return lod_override ? lod_center : cam; }

#include "res://shaders/cloud_shade.gdshaderinc"

uniform float near_start = 470.0;
uniform float near_end = 500.0;
uniform float far_start = 1350.0;
uniform float far_end = 1500.0;
uniform float sink = 0.25;
uniform float thin_start = 2000.0;
uniform float thin_end = 2200.0;
uniform float thin_grow_w = 1.4;
uniform float thin_grow_h = 1.2;
uniform bool use_images = false;
// Полог вблизи опускается (far_ring.gdshader, canopy_fade_*, от игрока) — дерево опускается с ним
// на ту же долю высоты полога в своей точке (INSTANCE_CUSTOM.x), чтобы не висеть в воздухе.
uniform float canopy_fade_start = 0.0;
uniform float canopy_fade_end = 0.0;
const float GROUND_SINK = 0.1;   // доля высоты в земле, где полога нет (дальняя земля ближе всего опущена на 1 м)
uniform vec3 hole_center;
uniform int species_count = 1;
uniform int conifer_mask = 0;
// Ячейка атласа породы в долях высоты дерева: x — ширина, y — высота, z — низ (от основания).
uniform vec3 sp_frame[16];
uniform sampler2D atlas_albedo : source_color, filter_linear_mipmap, repeat_disable;
uniform sampler2D atlas_normal : filter_linear_mipmap, repeat_disable;

varying vec3 col;
varying float yl;
varying vec2 auv;
varying vec3 v_right;
varying vec3 v_fwd;
varying float v_tone;

vec3 to_linear(vec3 c) {
	return mix(pow((c + vec3(0.055)) * (1.0 / 1.055), vec3(2.4)), c * (1.0 / 12.92), lessThan(c, vec3(0.04045)));
}

void vertex() {
	vec3 o = MODEL_MATRIX[3].xyz;
	float w = length(MODEL_MATRIX[0].xyz);
	float h = length(MODEL_MATRIX[1].xyz);
	if (canopy_fade_end > 0.0) {
		// Без полога дерево стоит на земле целиком (в пологе утоплено на sink), в земле — только запас на неровности.
		float up = 1.0 - smoothstep(canopy_fade_start, canopy_fade_end, distance(o.xz, hole_center.xz));
		o.y += (h * max(sink - GROUND_SINK, 0.0) - INSTANCE_CUSTOM.x) * up;
	}
	int code = int(COLOR.a * 32.0);
	bool thin = code >= 16;
	int sp = code % 16;
	bool conifer = ((conifer_mask >> sp) & 1) == 1;
	int shape = int(UV2.x + 0.5);
	bool mine = use_images ? shape == 2 : (shape != 2 && (shape == 1) == conifer);
	vec3 to_cam = CAMERA_POSITION_WORLD - o;          // поворот пластинки — к камере
	float d = length((lod_eye(CAMERA_POSITION_WORLD) - o).xz);   // дальность — от точки дальности
	float s = smoothstep(near_start, near_end, d) * (1.0 - smoothstep(far_start, far_end, d));
	vec3 anchor = o + vec3(0.0, h * sink, 0.0);   // точка на поверхности полога — до раздачи
	float t = smoothstep(thin_start, thin_end, d);
	float grow_t = thin ? 0.0 : t;
	if (thin) {
		s *= 1.0 - t;
	}
	w *= mix(1.0, thin_grow_w, grow_t);
	h *= mix(1.0, thin_grow_h, grow_t);
	vec2 f = normalize(to_cam.xz + vec2(0.0001, 0.0));
	vec3 fwd = vec3(f.x, 0.0, f.y);
	vec3 right = vec3(f.y, 0.0, -f.x);
	auv = vec2(0.0);
	if (!mine || s <= 0.0) {
		VERTEX = anchor;   // свёрнута в точку — треугольники нулевые
		NORMAL = vec3(0.0, 1.0, 0.0);
	} else if (use_images) {
		vec3 fr = sp_frame[sp];
		float wi = h * fr.x * mix(1.0, thin_grow_w / thin_grow_h, grow_t);
		VERTEX = anchor + (right * UV.x * wi + vec3(0.0, (fr.z + UV.y * fr.y - sink) * h, 0.0)) * s;
		NORMAL = fwd;
		// Ракурс: кадр a снят с направления (−sin, cos) угла a·45° в осях модели; дерево повёрнуто
		// на yaw (столбец x матрицы = (cos, 0, −sin)·w), в осях модели угол взгляда больше на yaw.
		float yaw = atan(-MODEL_MATRIX[0].z, MODEL_MATRIX[0].x);
		float r = atan(-f.x, f.y) + yaw;
		float a = mod(round(r / (TAU / 8.0)), 8.0);
		auv = vec2((a + UV.x + 0.5) / 8.0, (float(sp) + 1.0 - UV.y) / float(species_count));
	} else {
		VERTEX = anchor + (right * UV.x * w + vec3(0.0, (UV.y - sink) * h, 0.0)) * s;
		NORMAL = normalize(fwd * 0.8 + right * UV.x * 1.6 + vec3(0.0, 0.6 + (UV.y - 0.6) * 0.8, 0.0));
	}
	col = COLOR.rgb;
	v_cloud_sun = cloud_sun_diff(o, CAMERA_POSITION_WORLD);
	yl = UV.y;
	v_right = right;
	v_fwd = fwd;
	v_tone = 0.85 + 0.3 * fract(sin(o.x * 0.0123 + o.z * 0.0371) * 43758.5);
}

void fragment() {
	if (use_images) {
		vec4 c = texture(atlas_albedo, auv);
		// Мелкие мипы размывают альфу — поднимаем её с уровнем, чтобы далёкие деревья не таяли.
		float lod = textureQueryLod(atlas_albedo, auv).y;
		ALPHA = c.a * (1.0 + max(lod, 0.0) * 0.25);
		ALPHA_SCISSOR_THRESHOLD = 0.5;
		ALBEDO = c.rgb * v_tone;
		vec3 n = texture(atlas_normal, auv).rgb * 2.0 - 1.0;
		vec3 nw = normalize(v_right * n.x + vec3(0.0, n.y, 0.0) + v_fwd * n.z);
		NORMAL = normalize((VIEW_MATRIX * vec4(nw, 0.0)).xyz);
	} else {
		ALBEDO = to_linear(col * mix(0.55, 0.95, yl));   // верх светлее, в целом темнее полога (тень внутри кроны)
	}
	SPECULAR = 0.2;
	EMISSION = cloud_sun_fix(ALBEDO, NORMAL, VIEW_MATRIX);
}
