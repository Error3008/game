shader_type spatial;
// Океан (этап 7.1): основа — shaders/water.gdshader владельца (волны — сдвиг вершин синусами,
// гранёная нормаль из производных). Добавлено:
//  * волны считаются в координатах мира (сетка ходит за игроком, волны стоят на месте);
//  * несколько волн разных направлений и длин — без заметного повтора;
//  * волны гаснут с расстоянием от центра ближней сетки (игрока) до плоской глади — раньше края
//    ближней сетки, так что её край и дальняя плоская гладь (шаг Б) сходятся без щелей;
//  * волны гаснут на мели по высоте дна (текстура высот ближнего уровня дальнего кольца): высота волны
//    не больше половины глубины, над сушей гладь стоит на уровне воды и спрятана под землёй;
//  * маска моря (шаг 7.1 В, world_water.gd): над низинами ниже уровня моря вдали от моря глади нет;
//  * набег у берега (шаг 7.1 В): на мели гладь поднимается (быстро) и откатывает (медленно), фаза
//    меняется вдоль берега по шуму — линия воды ползёт по песку вверх и обратно;
//  * пена считается от спокойной глубины (уровень моря + набег, без волн), не ломается по треугольникам;
//    у кромки (мельче foam_depth_m) при накате гуще, при откате рвётся пятнами; один вал за период набега
//    бежит по мели к берегу и доходит до кромки, когда начинается накат; вал рвёт крупный шум (шаг 7.1 В);
//  * у берега сетка приподнята над песком, край воды — по спокойному уровню в каждой точке экрана;
//  * на мели гранёная нормаль плавно выпрямляется, блик глушится — у берега ровная прозрачная вода;
//  * цвет и прозрачность по глубине из буфера глубины экрана: у берега светлее и прозрачнее, вглубь темнее.
// Тени на воду не падают (shadows_disabled): разницы на глаз нет, экономия ~0,6 мс (решение владельца 2026-12-18).
render_mode blend_mix, cull_back, depth_draw_opaque, specular_schlick_ggx, shadows_disabled;

#include "res://shaders/mist.gdshaderinc"
#include "res://shaders/earth.gdshaderinc"
#include "res://shaders/cloud_shade.gdshaderinc"
#include "res://shaders/rain_rings.gdshaderinc"

// --- как у владельца ---
uniform float wave_size = 0.35;      // высота волны, м (общий множитель)
uniform float wave_speed = 1.0;      // скорость волн (множитель времени)
uniform vec3 color : source_color = vec3(0.05, 0.22, 0.38);   // цвет на глубине
uniform float metalic = 0.0;
uniform float roughness = 0.35;
uniform float alpha = 0.92;          // непрозрачность на глубине

// --- новое ---
uniform vec3 shallow_color : source_color = vec3(0.20, 0.62, 0.66);
uniform float color_depth_m = 6.0;   // за сколько метров цвет уходит от мелкого к глубокому
uniform float shallow_alpha = 0.35;  // непрозрачность у самого берега
uniform float clarity_m = 4.0;       // прозрачность: за сколько метров толщи вода становится непрозрачной
uniform float edge_soft_m = 0.15;    // мягкий край у кромки берега
uniform float choppy = 0.6;          // сдвиг вершин вбок (острые гребни), доля высоты
uniform float wave_fade_start = 120.0;  // м от игрока: волны начинают гаснуть
uniform float wave_fade_end = 240.0;    // м от игрока: гладь (меньше половины ближней сетки, 256 м)
uniform vec3 world_offset = vec3(0.0);  // позиция узла мира: координаты мира = глобальные − world_offset

// Высота дна: ближний уровень дальнего кольца (far_ring.gd), клетка по глобальному номеру, mod tex_size.
uniform sampler2D h_tex : filter_nearest;   // r — высота земли, b — мелкий рельеф
uniform int tex_size = 0;                   // 0 — высот нет, волны везде
uniform float cell_m = 2.0;

// Пена и прибой.
uniform vec3 foam_color : source_color = vec3(0.92, 0.95, 0.96);
uniform float foam_depth_m = 0.25;     // пена у кромки: мельче этого
uniform float foam_width_m = 2.5;      // …и не дальше этого от кромки по горизонтали, м
uniform float surf_depth_m = 1.2;     // вал набега появляется с этой глубины, м
uniform float bore_tail_m = 2.0;      // хвост пены за валом, м по горизонтали
uniform float bore_gap_m = 9.0;       // размер разрывов вала вдоль берега, м
uniform float calm_from_m = 0.5;      // мельче этого вода у берега ровная (без граней), м
uniform float calm_to_m = 3.0;        // глубже этого — полная гранёность, м
uniform float calm_roughness = 0.6;   // шероховатость ровной воды у берега (мягче блик)
uniform float calm_specular = 0.4;    // доля отражения у берега
uniform float foam_hard = 1.0;        // 1 — пена пятнами с краем постоянной ширины, 0 — старая мягкая
uniform float foam_edge_soft_m = 0.25; // ширина мягкого края пятен, м по горизонтали (везде одинаковая)
uniform float foam_holes = 0.35;       // доля дыр в хвосте вала (пятнистость)
uniform float rollback_foam = 1.0;    // 1 — кружево пены на песке после отката волны, 0 — нет
uniform float lace_cell_m = 0.6;      // размер ячеек кружева отката, м
uniform float foam_hard_far_m = 80.0;  // дальше этого пятна переходят в старую мягкую пену (тонкие полосы мерцают)
uniform float foam_far_m = 400.0;     // дальше этого пена гаснет (мельтешит)

// Набег у берега.
uniform float swash_m = 0.15;         // насколько вода набегает выше уровня моря, м
uniform float swash_back_m = 0.06;    // насколько откатывает ниже уровня моря, м
uniform float swash_period_s = 6.5;   // период набега, с
uniform float swash_rise = 0.3;       // доля периода на накат (остальное — откат)
uniform float swash_zone_m = 2.0;     // глубже этого набега нет (гаснет с половины)
uniform float slope_r_m = 3.0;        // уклон дна для ширины пены — по разнице высот на таком плече, м
uniform float foam_body_m = 0.15;      // точка за водой выше дна на столько — это тело, а не мель: пена по настоящему дну
uniform float waterline_noise_m = 0.06; // шум уровня у кромки, м (извилистость линии воды)
uniform float lift_m = 0.3;           // у берега сетка над землёй на столько, м
uniform float lift_sea_m = 0.8;       // поднимать, где дно мельче этого, м
uniform float lift_land_m = 1.5;      // …и где суша ниже этого над морем, м
uniform float swash_patch_m = 35.0;   // размер участков берега с близкой фазой, м

// Маска моря по всему миру (клетка 64 м): меньше 0,5 — глади нет. Пока не готова — белая (гладь везде).
uniform sampler2D sea_mask : hint_default_white, filter_linear, repeat_disable;
uniform float sea_mask_span_m = 64000.0;   // сторона маски, м (мир от 0 до неё)

uniform sampler2D depth_tex : hint_depth_texture, filter_nearest, repeat_disable;

varying vec3 world_pos;

// Волны: направление (угол), длина, доля высоты. Скорость — как у волн на глубокой воде: √(g·L/2π).
const int WAVES = 6;
const float ANG[WAVES] = float[](0.0, 0.9, -0.7, 2.3, 1.6, -2.1);
const float LEN[WAVES] = float[](23.0, 13.7, 9.1, 6.3, 4.1, 2.9);
const float AMP[WAVES] = float[](1.0, 0.55, 0.38, 0.22, 0.13, 0.08);

// Сдвиг точки поверхности: x, z — вбок к гребню, y — вверх.
vec3 wave_offset(vec2 p, float t) {
	vec3 o = vec3(0.0);
	for (int i = 0; i < WAVES; i++) {
		vec2 d = vec2(cos(ANG[i]), sin(ANG[i]));
		float k = 6.2831853 / LEN[i];
		float c = sqrt(9.81 / k);
		float ph = k * (dot(d, p) - c * t) + float(i) * 1.7;
		float a = AMP[i] * wave_size;
		o.y += sin(ph) * a;
		o.xz += d * cos(ph) * a * choppy;
	}
	return o;
}

// Общая высота всех волн, м (при wave_size = 1).
float amp_total() {
	float a = 0.0;
	for (int i = 0; i < WAVES; i++) a += AMP[i];
	return a;
}

// Шум значений 0…1 на сетке 1 м (для рваного края пены).
// Хэш узла по целым числам: прежний sin(dot(...)) на десятках километров терял точность, и один и тот же
// узел в соседних клетках шума давал разные значения — шум (а с ним пена и линия воды) шёл ступеньками.
float hash2(vec2 c) {
	uvec2 q = uvec2(ivec2(c));
	uint h = (q.x * 1597334673u) ^ (q.y * 3812015801u);
	h = (h ^ (h >> 16u)) * 2246822519u;
	h ^= h >> 13u;
	return float(h) * (1.0 / 4294967295.0);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash2(i), hash2(i + vec2(1.0, 0.0)), f.x),
			mix(hash2(i + vec2(0.0, 1.0)), hash2(i + vec2(1.0, 1.0)), f.x), f.y);
}

// Ячеистый шум: расстояние до границы ближайших ячеек (≈ (F2 − F1) / 2), в долях ячейки.
// По границам ячеек ложится сетка пены (кружево отката).
float cell_edge(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	float d1 = 8.0;
	float d2 = 8.0;
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			vec2 o = vec2(float(x), float(y));
			vec2 c = i + o;
			vec2 r = o + vec2(hash2(c), hash2(c + vec2(37.0, 17.0))) * 0.85 + 0.075 - f;
			float d = dot(r, r);
			if (d < d1) { d2 = d1; d1 = d; } else if (d < d2) { d2 = d; }
		}
	}
	return (sqrt(d2) - sqrt(d1)) * 0.5;
}

// Высота земли из текстуры высот с плавным переходом между клетками, p — координаты мира без сдвига.
float ground_h(vec2 p) {
	vec2 c = p / cell_m;
	vec2 i = floor(c);
	vec2 f = c - i;
	ivec2 b = ivec2(i);
	vec4 h00 = texelFetch(h_tex, ((b % tex_size) + tex_size) % tex_size, 0);
	vec4 h10 = texelFetch(h_tex, (((b + ivec2(1, 0)) % tex_size) + tex_size) % tex_size, 0);
	vec4 h01 = texelFetch(h_tex, (((b + ivec2(0, 1)) % tex_size) + tex_size) % tex_size, 0);
	vec4 h11 = texelFetch(h_tex, (((b + ivec2(1, 1)) % tex_size) + tex_size) % tex_size, 0);
	return mix(mix(h00.r + h00.b, h10.r + h10.b, f.x), mix(h01.r + h01.b, h11.r + h11.b, f.x), f.y);
}

// Фаза набега (в периодах) в точке p (координаты мира без сдвига), t — время, с.
float swash_phase(vec2 p, float t) {
	return t / swash_period_s + vnoise(p / swash_patch_m) * 2.0 + vnoise(p / (swash_patch_m * 0.37) + 7.1) * 0.5;
}

// Уровень набега 0…1 по доле периода u: быстрый подъём, медленный откат.
float swash_shape(float u) {
	return u < swash_rise ? smoothstep(0.0, swash_rise, u) : 1.0 - smoothstep(swash_rise, 1.0, u);
}

void vertex() {
	vec3 g = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec2 p = g.xz - world_offset.xz;
	float dist = length(g.xz - MODEL_MATRIX[3].xz);   // центр сетки — у игрока (ближняя и дальняя — один центр)
	// Карта дна — только вокруг игрока; дальше чтение по кругу дало бы чужое дно и ложный подъём глади.
	bool near_map = tex_size > 0 && max(abs(g.x - MODEL_MATRIX[3].x), abs(g.z - MODEL_MATRIX[3].z)) < float(tex_size) * cell_m * 0.5 - 16.0;
	float fade = 1.0 - smoothstep(wave_fade_start, wave_fade_end, dist);
	if (near_map) {
		ivec2 gc = ivec2(round(p / cell_m));
		vec4 hv = texelFetch(h_tex, ((gc % tex_size) + tex_size) % tex_size, 0);
		float depth = g.y - (hv.r + hv.b);
		// smoothstep(0, 2A, d)·A ≤ d/2 при любой глубине d: волна не выше половины глубины.
		float a = amp_total() * wave_size;
		fade *= smoothstep(0.0, 2.0 * a + 0.001, depth);
	}
	vec3 o = wave_offset(p, TIME * wave_speed) * fade;
	if (near_map) {
		ivec2 gc = ivec2(round(p / cell_m));
		vec4 hv = texelFetch(h_tex, ((gc % tex_size) + tex_size) % tex_size, 0);
		float depth = g.y - (hv.r + hv.b);   // над сушей < 0 — там набег целиком
		float zone = 1.0 - smoothstep(swash_zone_m * 0.5, swash_zone_m, depth);
		float lvl = mix(-swash_back_m, swash_m, swash_shape(fract(swash_phase(p, TIME))));
		o.y += lvl * zone;
		// У берега сетка приподнята над землёй: край воды режет не треугольник сетки о песок,
		// а точка за точкой экрана по спокойному уровню (во фрагменте вода над сушей прозрачна).
		float ground = -depth;   // высота земли над уровнем моря, м
		if (ground > -lift_sea_m && ground < lift_land_m) o.y = max(o.y, ground + lift_m);
	}
	VERTEX += o - vec3(0.0, earth_drop(g, CAMERA_POSITION_WORLD), 0.0);   // узел без поворота и масштаба — сдвиг в мировых осях
	world_pos = g + o;   // без изгиба земли
	v_cloud_sun = cloud_sun_diff(world_pos, CAMERA_POSITION_WORLD);
}

void fragment() {
	// За краем мира маски нет: там море везде, где дно ниже его уровня (иначе последняя клетка тянулась бы полосами).
	vec2 mask_uv = (world_pos.xz - world_offset.xz) / sea_mask_span_m;
	if (mask_uv == clamp(mask_uv, 0.0, 1.0) && texture(sea_mask, mask_uv).r < 0.5) discard;
	// Дно за водой: точка из буфера глубины → мир.
	float d = texture(depth_tex, SCREEN_UV).r;
	vec4 v = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, d, 1.0);
	v.xyz /= v.w;
	vec3 floor_w = (INV_VIEW_MATRIX * vec4(v.xyz, 1.0)).xyz;
	floor_w.y += earth_drop(floor_w, CAMERA_POSITION_WORLD);   // высоты дна — без изгиба земли
	float depth_v = max(world_pos.y - floor_w.y, 0.0);      // глубина по вертикали — для цвета
	float thick = max(length(v.xyz - VERTEX), 0.0);          // толща по лучу взгляда — для прозрачности

	// Спокойная глубина: уровень моря плюс набег, без волн — пена и мелководье не ломаются по треугольникам волн.
	// Точка для набега и шумов — где луч взгляда пересекает спокойный уровень моря, а не на гранёной
	// поверхности: точка на гранях прыгает там, где ближняя грань закрывает дальнюю (ступеньки у пены).
	vec3 ray_c = normalize((INV_VIEW_MATRIX * vec4(VERTEX, 0.0)).xyz);
	vec3 cam_w = INV_VIEW_MATRIX[3].xyz;
	vec2 wp = world_pos.xz;
	float level_y = NODE_POSITION_WORLD.y - earth_drop(world_pos, cam_w);
	if (ray_c.y < -0.001 && cam_w.y > level_y) {
		vec2 wp_plane = cam_w.xz + ray_c.xz * ((level_y - cam_w.y) / ray_c.y);
		// При камере у воды луч почти горизонтален и пересечение улетает на сотни метров (на чужую
		// мель — пунктир пены над глубиной). Сдвиг от настоящей точки ограничен двумя метрами.
		vec2 dw = wp_plane - wp;
		wp += dw * min(1.0, 2.0 / max(length(dw), 1e-4));
	}
	wp -= world_offset.xz;
	// Что считать (этап 12, шаг 5.2): пена бывает только ближе foam_far_m и на мели — по буферу глубины или по карте дна;
	// набег и шум уровня нужны ещё у берега (до полной гранёности). Дальше всё это умножалось на ноль.
	// Внутри есть производные экрана, поэтому решает весь квадрат 2×2 точки: соседи по строке, потом по столбцу.
	float m_px = max(length(fwidth(wp)), 1e-4);
	bool shore = NODE_POSITION_WORLD.y - floor_w.y < calm_to_m + swash_back_m + waterline_noise_m;
	float map_depth = 0.0;
	float need = 0.0;
	if (length(VERTEX) < foam_far_m) {
		if (tex_size > 0) map_depth = NODE_POSITION_WORLD.y - ground_h(wp);
		need = shore || map_depth < surf_depth_m + 1.5 ? 1.0 : 0.0;
	}
	need += fwidthFine(need);
	need += fwidthFine(need);
	bool foamy = need > 0.0;
	float u = 0.0;
	float lvl = 0.0;
	float wn = 0.5;
	float depth_c = max(NODE_POSITION_WORLD.y - floor_w.y, 0.0);
	if (shore || foamy) {
		float sph = swash_phase(wp, TIME);
		u = fract(sph);
		lvl = mix(-swash_back_m, swash_m, swash_shape(u));
		// Шум уровня у кромки: на ровном песке линия воды иначе выходит прямой.
		wn = vnoise(wp * 0.3 + 5.0) * 0.7 + vnoise(wp * 1.1 - TIME * 0.05) * 0.3;
		depth_c = max(NODE_POSITION_WORLD.y + lvl + (wn - 0.5) * waterline_noise_m - floor_w.y, 0.0);
	}

	// Гранёная нормаль на глубине; на мели плавно выпрямляется вверх — без пятен бликов у берега.
	vec3 n_flat = normalize(cross(dFdy(VERTEX), dFdx(VERTEX)));
	vec3 n_up = normalize((VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz);
	float facet = smoothstep(calm_from_m, calm_to_m, depth_c);
	NORMAL = normalize(mix(n_up, n_flat, facet));

	float foam = 0.0;
	float lace = 0.0;
	if (foamy) {
		// Глубина для пены: в буфере глубины может быть тело (ноги, меч), а не дно, — тогда берём дно по карте
		// высот там, куда луч взгляда пришёл бы без тела (как у соседних точек), иначе тело сошло бы за мель с прибоем.
		float depth_f = depth_c;
		float body = 0.0;
		if (tex_size > 0) {
			body = smoothstep(foam_body_m, foam_body_m * 2.0, floor_w.y - ground_h(floor_w.xz - world_offset.xz));
			if (body > 0.0) {
				vec2 run = ray_c.xz / max(-ray_c.y, 0.05);   // м вбок на метр вниз
				float g = ground_h(wp);
				for (int i = 0; i < 4; i++) g = ground_h(wp + run * clamp(NODE_POSITION_WORLD.y - g, 0.0, 3.0));
				depth_f = mix(depth_c, max(NODE_POSITION_WORLD.y + lvl + (wn - 0.5) * waterline_noise_m - g, 0.0), body);
			}
		}
		// Уклон дна (для ширины пены в метрах по горизонтали) — по сглаженной карте высот в точке дна:
		// по соседним точкам экрана он скачет на рёбрах треугольников рельефа.
		float slope = 0.05;
		if (tex_size > 0) {
			float r = slope_r_m;
			vec2 fp = floor_w.xz - world_offset.xz;
			vec2 gr = vec2(ground_h(fp + vec2(r, 0.0)) - ground_h(fp - vec2(r, 0.0)),
					ground_h(fp + vec2(0.0, r)) - ground_h(fp - vec2(0.0, r))) / (2.0 * r);
			slope = clamp(length(gr), 0.01, 1.0);
		}

		// Пена: у кромки (при накате гуще, при откате рвётся пятнами) и один вал за период набега —
		// бежит по мели к берегу и доходит до кромки, когда начинается накат; вал рвёт крупный шум вдоль берега.
		float n1 = vnoise(wp * 0.9 + TIME * 0.15);
		float n2 = vnoise(wp * 2.7 - TIME * 0.1);
		float nz = n1 * 0.65 + n2 * 0.35;
		float rush = 1.0 - smoothstep(0.0, swash_rise * 1.5, u);   // 1 в начале наката, дальше гаснет
		float back = smoothstep(swash_rise, 1.0, u);                // откат: 0 → 1
		// На стыке периодов (u 1 → 0) фаза скачет, а стык ползёт вдоль берега: всё, что зависит от фазы,
		// там должно сходиться, иначе по пене бежит прямая линия. Перед стыком полоса у кромки уже
		// снова сплошная (как в начале наката), вал дотаивает дырами.
		float wrap = smoothstep(0.88, 1.0, u);
		float rush_e = max(rush, wrap);
		float back_e = back * (1.0 - wrap);
		float edge_w = min(foam_depth_m, foam_width_m * slope);   // на пологом берегу — не шире foam_width_m
		float front = surf_depth_m * (1.0 - u);                     // глубина, где сейчас вал
		float rel = depth_f - front + (nz - 0.5) * 0.06;            // > 0 — позади вала (мористее)
		float rel_m = rel / slope;                                  // то же в метрах по горизонтали
		float tail = min(bore_tail_m * (0.5 + nz), 0.12 / slope);
		float show = smoothstep(0.0, 0.3, 1.0 - front / surf_depth_m);   // вал проявляется по мере выхода на мель
		// Издали полоса вала уже пикселя — гасим, иначе мерцающий пунктир на воде.
		show *= smoothstep(2.0, 6.0, max(tail, 0.3) / m_px);
		// мягкая пена
		float edge_soft = 1.0 - smoothstep(edge_w * 0.4, edge_w * (0.7 + 0.6 * nz) * (1.0 + 0.6 * rush_e), depth_f);
		edge_soft *= mix(1.0, smoothstep(0.35, 0.55, vnoise(wp * 1.7 + 3.3) * 0.6 + n2 * 0.4), back_e);
		float bore_soft = smoothstep(-0.3, 0.0, rel_m) * (1.0 - smoothstep(0.0, tail, rel_m));
		bore_soft *= smoothstep(0.3, 0.6, vnoise(wp / bore_gap_m + 11.0) * 0.7 + n1 * 0.3) * show * (1.0 - wrap);
		float foam_soft = max(edge_soft, bore_soft);
		// плоские пятна: те же поля, но порогом с краем в пиксель
		float e_in = edge_w * (0.3 + 0.4 * nz) * (1.0 + 0.6 * rush_e) - depth_f;            // м глубины, > 0 — пена
		// Пена исчезает не прозрачностью, а дырами: порог шума растёт, пятна рвутся и тают.
		// Шум делится на его наклон (~2 на метр) — край дыр той же ширины, что и у остальной пены.
		float off_h = foam_holes - 0.35;
		// у кромки: при накате почти сплошная, при откате рвётся всё сильнее
		float e_n = vnoise(wp * 1.7 + 3.3) * 0.6 + n2 * 0.4;
		e_in = min(e_in / max(slope, 0.01), (e_n - mix(0.1, 0.8, back_e) - off_h) / 2.0);    // в метрах по горизонтали
		// полоса вала, м; пока вал не показан (глубоко или тоньше пикселя) — целиком в минусе,
		// иначе запас перед фронтом давал пунктир на глубине при взгляде у самой воды
		float b_in = min(rel_m + 0.15, tail * 1.4 * show - rel_m) - (1.0 - show) * 0.5;
		b_in = min(b_in, (vnoise(wp / bore_gap_m + 11.0) * 0.7 + n1 * 0.3 - 0.45) * bore_gap_m * 0.5);   // разрывы
		// хвост вала «стареет»: у фронта сплошь, к концу хвоста весь в дырах
		float b_age = clamp(rel_m / max(tail, 0.05), 0.0, 1.0);
		float b_n = vnoise(wp * 1.3 + vec2(3.1, -TIME * 0.2)) * 0.6 + n2 * 0.4;
		b_in = min(b_in, (b_n - mix(-0.25, 1.05, b_age) - off_h) / 1.9);
		b_in -= wrap * 0.8;
		float f_in = max(e_in, b_in);
		// Ширина края — не уже foam_edge_soft_m и не шире пары пикселей на воде: на скачках между соседними
		// пикселями (грань закрыла дно) производная огромная, и без потолка любой пиксель давал полпены — пунктир.
		float aa_w = clamp(fwidth(f_in), foam_edge_soft_m, foam_edge_soft_m + 2.0 * m_px);
		float foam_hard_v = clamp(f_in / aa_w + 0.5, 0.0, 1.0);
		// Откат: кружево пены на полосе, которую вода покрыла на пике наката. Лежит на песке (точка дна),
		// появляется после пика и рвётся до нуля, пока вода уходит; гуще у верхней линии наката.
		float r_s = max(slope, 0.01);
		vec2 lp = floor_w.xz - world_offset.xz;
		float d_top = (NODE_POSITION_WORLD.y + swash_m + (wn - 0.5) * waterline_noise_m - floor_w.y) / r_s;
		float r_in = min(d_top, (swash_m + swash_back_m) / r_s - d_top);
		if (rollback_foam > 0.5 && r_in > -0.5) {
			// толщина нитей сетки, м. Кружево проступает следом за уходящей водой (точка за точкой, когда
			// вода опустилась ниже неё), а не сразу по всей полосе; тает к 0.9 отката — к стыку периодов
			// (там фаза скачком начинается заново) нитей уже нет, иначе по пляжу бежала линия исчезновения.
			float dry_h = floor_w.y - (NODE_POSITION_WORLD.y + lvl + (wn - 0.5) * waterline_noise_m);
			float l_on = smoothstep(-0.02, 0.05, dry_h) * smoothstep(swash_rise, swash_rise + 0.05, u);
			// «возраст» кружева — насколько вода уже ушла ниже точки; к концу отката тает везде
			float l_age = max(smoothstep(0.03, 0.16, dry_h), smoothstep(0.6, 0.9, back));
			float l_w = mix(-0.15, mix(0.1, -0.25, l_age), l_on);
			l_w += 0.08 * smoothstep(0.8, 0.0, d_top) + (vnoise(lp * 0.7 + 7.7) - 0.5) * 0.14 - off_h * 0.3;
			// ячейки изогнуты шумом — без прямых граней многоугольников
			vec2 lq = lp / lace_cell_m;
			lq += vec2(vnoise(lq * 0.6 + 1.3), vnoise(lq * 0.6 + 8.1)) * 1.2;
			r_in = min(r_in, l_w - cell_edge(lq) * lace_cell_m);
			float aa_r = clamp(fwidth(r_in), foam_edge_soft_m * 0.3, foam_edge_soft_m + 2.0 * m_px);
			lace = clamp(r_in / aa_r + 0.5, 0.0, 1.0);
		}
		float k_hard = foam_hard * (1.0 - smoothstep(foam_hard_far_m * 0.5, foam_hard_far_m, length(VERTEX)));
		lace *= (1.0 - body) * k_hard * (1.0 - smoothstep(foam_far_m * 0.6, foam_far_m, length(VERTEX)));
		foam = mix(foam_soft, max(foam_hard_v, lace), k_hard);
		// Глубина по карте высот в точке спокойного уровня: издали дно из буфера глубины местами ложное
		// (мелко посреди моря) — без этой проверки там вспыхивал пунктир пены.
		if (tex_size > 0) foam *= 1.0 - smoothstep(surf_depth_m + 0.5, surf_depth_m + 1.5, map_depth);
		foam *= 1.0 - smoothstep(foam_far_m * 0.6, foam_far_m, length(VERTEX));
	}

	float deep = 1.0 - exp(-mix(depth_c, depth_v, facet) / color_depth_m);
	ALBEDO = mix(mix(shallow_color, color, deep), foam_color, foam);
	float ring = rain_rings_at(VERTEX, INV_VIEW_MATRIX, TIME) * 0.6 * (1.0 - foam) * smoothstep(0.0, 0.05, depth_c);
	ALBEDO = mix(ALBEDO, RR_COLOR, ring);
	METALLIC = metalic;
	EMISSION = cloud_sun_fix(ALBEDO, NORMAL, VIEW_MATRIX) * (1.0 - metalic);
	ROUGHNESS = mix(mix(calm_roughness, roughness, facet), 0.9, foam);
	SPECULAR = 0.3 * mix(calm_specular, 1.0, facet);
	// У берега толща — от спокойного уровня, а не от гранёной поверхности (без прямых краёв).
	vec3 ray_w = normalize((INV_VIEW_MATRIX * vec4(VERTEX, 0.0)).xyz);
	thick = mix(depth_c / max(abs(ray_w.y), 0.05), thick, facet);
	float a = mix(shallow_alpha, alpha, 1.0 - exp(-thick / clarity_m));
	a = mix(a, 0.95, foam);
	ALPHA = max(a * smoothstep(0.0, edge_soft_m, thick), lace * 0.95);   // кружево отката лежит и на сухом песке
	vec3 seen_pos = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;   // с изгибом земли
	float mist = mist_cover(CAMERA_POSITION_WORLD, seen_pos, FRAGCOORD.xy);
	if (mist > 0.0) {
		ALBEDO *= 1.0 - mist;
		SPECULAR *= 1.0 - mist;
		METALLIC *= 1.0 - mist;
		EMISSION = EMISSION * (1.0 - mist) + mist_tone(CAMERA_POSITION_WORLD, seen_pos) * mist;
		ALPHA = mix(ALPHA, 1.0, mist);
	}
}
