// Тень туч на дальней земле. Солнце сцены уже приглушено так, как у игрока (time_of_day_manager.gd);
// здесь — поправка для других мест: там светлее (издали видна солнечная долина) или темнее.
// Поправка кладётся в EMISSION как недостающий или лишний свет солнца. Рядом с игроком её нет:
// разница там мала, а тени деревьев поправка не знает.
global uniform sampler2D cloud_shade_tex : filter_linear, repeat_disable;  // доля открытого неба: было, стало
global uniform vec4 cloud_shade_frame;  // xy — угол карты в сцене, z — 1 / размер, w — переход было → стало
global uniform vec4 cloud_shade_ray;    // xy — сдвиг тени на метр высоты, z — высота туч в сцене, w — доля солнца у игрока
global uniform vec3 cloud_sun_light;    // полный свет солнца или луны; 0 — погоды в сцене нет
global uniform vec3 cloud_sun_dir;
const float CLOUD_SUN_LEFT = 0.10;      // = SUN_LEFT в sky_veil.gd

varying float v_cloud_sun;              // насколько солнца здесь больше, чем у игрока

float cloud_sun_diff(vec3 scene_pos, vec3 eye) {
	vec2 at = scene_pos.xz + cloud_shade_ray.xy * max(cloud_shade_ray.z - scene_pos.y, 0.0);
	vec2 uv = (at - cloud_shade_frame.xy) * cloud_shade_frame.z;
	vec2 open = textureLod(cloud_shade_tex, uv.yx, 0.0).rg;  // строки картинки — x мира
	float share = mix(CLOUD_SUN_LEFT, 1.0, mix(open.x, open.y, cloud_shade_frame.w));
	return (share - cloud_shade_ray.w) * smoothstep(60.0, 220.0, distance(scene_pos, eye));
}

vec3 cloud_sun_fix(vec3 albedo, vec3 normal_view, mat4 view) {
	return albedo * cloud_sun_light * (max(dot(normal_view, mat3(view) * cloud_sun_dir), 0.0) * v_cloud_sun);
}
