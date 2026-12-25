// Круги от дождя на воде (этап 11): общая часть рек, озёр и моря. Вода поделена на клетки, в клетке раз в
// RR_PERIOD_S падает капля в своё место; круг гранёный, расходится и гаснет, за край клетки не выходит.
// Силу дождя у камеры ставит scripts/world/weather_fx.gd; без дождя шейдер сюда не заходит.
global uniform float rain_rings;

const float RR_PERIOD_S = 0.8;
const float RR_FAR_M = 38.0;       // дальше круги мельче пикселя
const float RR_WIDTH_M = 0.022;
const float RR_SIDES = 7.0;
const vec3 RR_COLOR = vec3(0.62, 0.74, 0.76);

vec4 rr_hash(uvec3 q) {
	uint h = (q.x * 1597334673u) ^ (q.y * 3812015801u) ^ (q.z * 2798796415u);
	h = (h ^ (h >> 16u)) * 2246822519u;
	h ^= h >> 13u;
	uvec4 k = uvec4(h, h * 16807u, h * 48271u, h * 69621u);
	k ^= k >> uvec4(15u);
	return vec4(k & uvec4(0xffffu)) / 65535.0;
}

float rr_layer(vec2 p, vec2 px, vec2 py, float cell, uint salt, float time) {
	vec2 c = floor(p / cell);
	uvec2 ic = uvec2(ivec2(c));
	float clock = time / RR_PERIOD_S + rr_hash(uvec3(ic, salt)).x;
	vec4 r = rr_hash(uvec3(ic, salt + 7u + uint(floor(clock)) * 13u));
	if (r.x > rain_rings) return 0.0;
	float t = fract(clock);
	float big = cell * mix(0.16, 0.34, r.w);
	vec2 v = p - (c + 0.5) * cell - (r.yz - 0.5) * (cell - 2.0 * big);
	float len = max(length(v), 1e-4);
	vec2 dir = v / len;
	float side = 6.2831853 / RR_SIDES;
	float a = mod(atan(v.y, v.x) + r.w * 6.2831853, side) - side * 0.5;
	float rim = abs(len * cos(a) - big * 0.95 * (1.0 - (1.0 - t) * (1.0 - t)));
	float m_px = max(length(vec2(dot(dir, px), dot(dir, py))), 1e-4);   // метров в пикселе поперёк обода
	float hw = RR_WIDTH_M * 0.5 * (1.0 - 0.5 * t);
	return clamp((hw - rim) / m_px + 0.5, 0.0, 1.0) * min(2.0 * hw / m_px, 1.0) * (1.0 - t);
}

// Доля круга в точке воды. vertex — точка в пространстве камеры, inv_view — INV_VIEW_MATRIX.
float rain_rings_at(vec3 vertex, mat4 inv_view, float time) {
	vec2 px = (inv_view * vec4(dFdx(vertex), 0.0)).xz;
	vec2 py = (inv_view * vec4(dFdy(vertex), 0.0)).xz;
	float dist = length(vertex);
	if (rain_rings < 0.01 || dist > RR_FAR_M) return 0.0;
	vec2 p = (inv_view * vec4(vertex, 1.0)).xz;
	float k = max(rr_layer(p, px, py, 0.55, 1u, time), rr_layer(p + vec2(0.31, 0.17), px, py, 0.83, 2u, time));
	return k * (1.0 - smoothstep(RR_FAR_M * 0.5, RR_FAR_M, dist));
}
