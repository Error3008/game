#ifndef EARTH_INC
#define EARTH_INC
// Круглая земля (этап 12): мир плоский, гнётся только картинка — далёкая точка рисуется ниже на earth_drop().
// Ближе EARTH_FLAT_M изгиба нет, поэтому ближние шейдеры (чанки, трава, деревья, игрок) о нём не знают.
// Всё далёкое опускается одной этой функцией, иначе на стыках земли, воды и деревьев появятся щели;
// та же формула — в отсечении пластинок (scripts/world/far_ring_trees.gd).
global uniform float earth_curve;   // 1 / (2 · радиус, м); 0 — земля плоская (world_generation.gd, earth_radius_km)

// Точка дальности (отладка, свободная камера F2): если lod_override — расстояния считаются
// от lod_center (игрок), а не от камеры. В обычной игре lod_override = false — всё от камеры.
global uniform bool lod_override;
global uniform vec3 lod_center;
vec3 lod_eye(vec3 cam) { return lod_override ? lod_center : cam; }

const float EARTH_FLAT_M = 200.0;

// На сколько метров ниже рисуется точка p (координаты сцены; высота не важна, поэтому и обратная поправка — та же).
float earth_drop(vec3 p, vec3 cam) {
	float d = max(distance(p.xz, lod_eye(cam).xz) - EARTH_FLAT_M, 0.0);
	return d * d * earth_curve;
}

// Край видимого мира: дальше рельеф не посчитан, и гора на краю была бы срезана стеной. Между rim.x и rim.y (м от
// игрока; 0 — без этого) суша плавно ложится к высоте flat_y — издали гора вырастает из-за горизонта по мере подхода.
float earth_rim(float y, float dist, vec2 rim, float flat_y) {
	return rim.y > 0.0 ? min(y, mix(y, flat_y, smoothstep(rim.x, rim.y, dist))) : y;
}
#endif
