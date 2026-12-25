// Утренний туман: слой над дном низин, густота падает с высотой. Значения выставляет scripts/world/mist.gd.
#include "res://shaders/earth.gdshaderinc"

global uniform sampler2D mist_tex : filter_linear, repeat_disable;       // r — дно низины, м; g — сколько тумана (mist_map.gd)
global uniform sampler2D mist_noise_tex : filter_linear, repeat_enable;  // клочья
global uniform vec4 mist_frame;   // xy — нуль мира в сцене, z — 1 / размер мира, w — высота нуля
global uniform vec4 mist_shape;   // x — густота на метр (0 — тумана нет), y — высота слоя, zw — снос клочьев, м
global uniform vec3 mist_color;
global uniform vec3 mist_glow;    // подсветка в сторону солнца
global uniform vec3 mist_sun_dir;

const int MIST_STEPS = 8;
const float MIST_FAR_M = 7000.0;
const float MIST_WISP_M = 700.0;  // размер картинки клочьев на земле

const float MIST_LOW_K = 0.2;     // тонкий слой у самой воды: во столько раз ниже…
const float MIST_LOW = 1.2;       // …и такой густоты сверх основного
const float MIST_HIGH = 0.7;

// Густота на высоте a над дном (у дна — наибольшая) и сколько её накопилось от дна до a.
float mist_at(float a, float h) {
	a = max(a, 0.0) / h;
	return MIST_HIGH * exp(-a) + MIST_LOW * exp(-a / MIST_LOW_K);
}

float mist_sum(float a, float h) {
	if (a < 0.0) return a * (MIST_HIGH + MIST_LOW);
	return h * (MIST_HIGH * (1.0 - exp(-a / h)) + MIST_LOW * MIST_LOW_K * (1.0 - exp(-a / (h * MIST_LOW_K))));
}

// Доля света, которую туман закрывает между глазом и точкой, 0…1. pos — место точки на экране, то есть с изгибом
// земли; слой тумана гнётся вместе с землёй: высота на луче — над опущенной землёй.
float mist_cover(vec3 eye, vec3 pos, vec2 pixel) {
	if (mist_shape.x <= 0.0) return 0.0;
	vec3 ray = pos - eye;
	float len = length(ray);
	ray /= len;
	len = min(len, MIST_FAR_M);
	float h = mist_shape.y;
	float jitter = fract(52.9829189 * fract(dot(pixel, vec2(0.06711056, 0.00583715))));
	float sum = 0.0;
	float t0 = 0.0;
	float y0 = eye.y + earth_drop(eye, eye);
	for (int i = 0; i < MIST_STEPS; i++) {
		float k = float(i + 1) / float(MIST_STEPS);
		float t1 = len * k * k * mix(k, 1.0, 0.1);
		float dt = t1 - t0;
		vec3 p1 = eye + ray * t1;
		float y1 = p1.y + earth_drop(p1, eye);
		vec2 at = eye.xz + ray.xz * (t0 + dt * jitter) - mist_frame.xy;
		vec2 m = textureLod(mist_tex, at * mist_frame.z, 0.0).rg;
		if (m.g > 0.004) {
			float a0 = y0 - mist_frame.w - m.r;
			float a1 = y1 - mist_frame.w - m.r;
			// средняя густота на отрезке — точно, даже если он пробивает слой насквозь
			float d = abs(a1 - a0) > 0.05 ? (mist_sum(a1, h) - mist_sum(a0, h)) / (a1 - a0) : mist_at(a0, h);
			d *= m.g;
			if (d > 0.004) sum += dt * d * mix(0.35, 1.65, smoothstep(0.25, 0.75, textureLod(mist_noise_tex, (at - mist_shape.zw) / MIST_WISP_M, 0.0).r));
		}
		t0 = t1;
		y0 = y1;
	}
	return 1.0 - exp(-sum * mist_shape.x);
}

vec3 mist_tone(vec3 eye, vec3 pos) {
	float side = max(dot(normalize(pos - eye), mist_sun_dir), 0.0);
	return mist_color + mist_glow * (0.35 * pow(side, 3.0) + 0.65 * pow(side, 16.0));
}
