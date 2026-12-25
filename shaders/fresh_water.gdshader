shader_type spatial;
// Гладь рек и озёр у игрока (этап 7.3, шаг Б2): сетка лежит ровно на уровне воды. Цвет, прозрачность и рябь —
// общие с дальней водой (fresh_water.gdshaderinc). Течение в вершинах плавно смешивается, так что
// на слиянии направления переходят одно в другое.
// Сетка — по чанкам (scripts/world/fresh_water_mesh.gd): CUSTOM0 — течение x, z (единичное), уклон глади
// (падение на метр), вид и доля озера (fw_kind); CUSTOM1.x — высота земли, .y — пена 0…1.
// Тени на воду не падают (решение владельца, как у моря). Туман — обычный, как у всего мира.
render_mode blend_mix, cull_back, depth_draw_opaque, specular_schlick_ggx, shadows_disabled;

#include "res://shaders/fresh_water.gdshaderinc"
#include "res://shaders/rain_rings.gdshaderinc"
#include "res://shaders/mist.gdshaderinc"

// Угол чанка в координатах генерации (тот же параметр, что у рельефа чанка).
instance uniform vec2 chunk_origin;

varying vec2 gen_xz;
varying float water_y;
varying vec3 flow;   // x, z — течение, z — уклон
varying vec2 look;   // доли: струи, озеро
varying float foam;

void vertex() {
	gen_xz = chunk_origin + VERTEX.xz;
	water_y = VERTEX.y;
	flow = CUSTOM0.xyz;
	look = fw_kind(CUSTOM0.w, CUSTOM0.z);
	foam = CUSTOM1.y;
}

void fragment() {
	if (fw_is_sea(gen_xz, water_y)) discard;
	vec3 col;
	vec3 n;
	float a;
	float fk;
	fw_shade(gen_xz, flow, look, foam, VERTEX, SCREEN_UV, INV_PROJECTION_MATRIX, INV_VIEW_MATRIX, VIEW_MATRIX, TIME, 0.0,
			col, a, n, fk);
	float ring = rain_rings_at(VERTEX, INV_VIEW_MATRIX, TIME) * 0.6 * (1.0 - fk);
	ALBEDO = mix(col, RR_COLOR, ring);
	NORMAL = n;
	ROUGHNESS = mix(roughness, foam_roughness, fk);
	SPECULAR = mix(specular, foam_specular, fk);
	ALPHA = mix(a, max(a, 0.85), ring);
	float mist = mist_cover(CAMERA_POSITION_WORLD, (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz, FRAGCOORD.xy);
	if (mist > 0.0) {
		ALBEDO *= 1.0 - mist;
		SPECULAR *= 1.0 - mist;
		EMISSION = EMISSION * (1.0 - mist) + mist_tone(CAMERA_POSITION_WORLD, (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz) * mist;
		ALPHA = mix(ALPHA, 1.0, mist);
	}
}
