shader_type spatial;
// Объёмные облака (этап 11): гранёные непрозрачные формы, расстановка — scripts/world/clouds.gd.
// Туман сцены для них слишком густ (на 3 км видно 40 %), поэтому дымка своя: вдали облако
// растворяется в цвете неба за ним (sky_color.gdshaderinc).
render_mode world_vertex_coords, fog_disabled, shadows_disabled, specular_disabled;

#include "res://shaders/sky_color.gdshaderinc"
#include "res://shaders/earth.gdshaderinc"

uniform float blend : hint_range(0.0, 1.0) = 1.0;  // переход от прошлого расчёта облаков к новому
uniform vec3 light_color : source_color = vec3(1.0, 1.0, 1.0);
uniform vec3 belly_color : source_color = vec3(0.86, 0.85, 0.86);       // низ светлого облака
uniform vec3 storm_color : source_color = vec3(0.50, 0.49, 0.52);       // верх грозовой тучи
uniform vec3 storm_belly_color : source_color = vec3(0.33, 0.31, 0.32); // низ грозовой тучи
uniform float haze_density = 0.00011;                    // в ясную погоду; в дождь гуще (time_of_day_manager.gd)
uniform float sun_here = 1.0;                            // насколько солнце сцены приглушено тучей над игроком
uniform float fade_from = 6500.0;  // дальше облако постепенно исчезает совсем
uniform float fade_to = 9000.0;

uniform vec3 flash_at = vec3(0.0);  // молния: откуда светит (сцена) и как ярко — scripts/world/lightning.gd
uniform float flash = 0.0;
uniform vec3 flash_color : source_color = vec3(0.72, 0.78, 1.0);
uniform float flash_reach = 1000.0;

varying float v_height;
varying float v_dark;
varying vec3 v_world;

// INSTANCE_CUSTOM: рост было/стало, высота низа было/стало (м). COLOR: темнота было/стало, вытянутость вверх было/стало.
void vertex() {
	float grow = mix(INSTANCE_CUSTOM.x, INSTANCE_CUSTOM.y, blend);
	float tall = 1.0 + mix(COLOR.b, COLOR.a, blend);
	v_dark = mix(COLOR.r, COLOR.g, blend) * mix(1.0, 0.55, smoothstep(0.05, -0.15, sun_dir.y));  // ночью тучи светлее, иначе чёрные
	vec3 origin = MODEL_MATRIX[3].xyz;
	VERTEX -= origin;
	v_height = VERTEX.y / length(MODEL_MATRIX[1].xyz);
	VERTEX *= vec3(grow, grow * tall, grow);
	NORMAL = normalize(NORMAL / vec3(1.0, tall, 1.0));
	origin.y += mix(INSTANCE_CUSTOM.z, INSTANCE_CUSTOM.w, blend);
	origin.y -= earth_drop(origin, CAMERA_POSITION_WORLD);
	VERTEX += origin;
	v_world = VERTEX;
}

void fragment() {
	vec3 ray = v_world - CAMERA_POSITION_WORLD;
	float dist = length(ray);
	float lift = smoothstep(-0.02, 0.4, v_height);
	vec3 col = mix(mix(belly_color, light_color, lift), mix(storm_belly_color, storm_color, lift), v_dark);
	float seen = exp(-dist * haze_density) * (1.0 - smoothstep(fade_from, fade_to, dist));
	// Свет от неба синий, а под сплошными тучами он серый: чем темнее туча, тем меньше в ней синевы.
	ALBEDO = col * mix(vec3(1.0), vec3(1.2, 1.0, 0.84), min(v_dark * 1.5, 1.0)) * seen;
	vec3 d = ray / dist;
	EMISSION = sky_covered(sky_base(d), d) * (1.0 - seen);
	if (flash > 0.0) {
		vec3 to = (flash_at - v_world) / flash_reach;
		vec3 facet = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
		EMISSION += flash_color * (flash * exp(-dot(to, to)) * seen * (0.65 + 0.35 * dot(facet, normalize(to + vec3(0.0, 1e-4, 0.0)))));
	}
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;
}

void light() {
	// Облако рассеивает свет: теневая сторона не чёрная, а против солнца край светится.
	float wrap = clamp(dot(NORMAL, LIGHT) * 0.65 + 0.35, 0.0, 1.0);
	float through = pow(clamp(dot(-VIEW, LIGHT), 0.0, 1.0), 6.0) * 0.35 * (1.0 - v_dark);
	// Внутри сплошной пелены солнце загораживают соседние тучи — иначе между ними белые осколки.
	float open_sky = mix(1.0, 0.3, min(v_dark * 2.5, 1.0));
	DIFFUSE_LIGHT += (wrap + through) * open_sky * ATTENUATION * LIGHT_COLOR / (PI * max(sun_here, 0.05));  // облака освещены сами по себе, а не как земля у игрока
}
