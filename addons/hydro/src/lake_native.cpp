#include "lake_native.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/error_macros.hpp>
#include <godot_cpp/variant/vector2.hpp>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <limits>

using namespace godot;

// Числа — из lake_spread.gd и lake_near.gd.
static const int TILES = 16;
static const double TILE_M = 4.0;
static const size_t EXT_MAX_TILES = 400;
static const int EXT_MAX_STEPS = 32;
static const double EXT_MAX_DEPTH_M = 12.0;
static const int MARGIN = EXT_MAX_STEPS + 4;
static const double CHANNEL_CUT_M = 0.05;
static const double SAME_M = 0.01;
enum { OPEN, CLOSED, WAIT };
static const int SIDE_X[4] = { -1, 1, 0, 0 };
static const int SIDE_Y[4] = { 0, 0, -1, 1 };

static inline int64_t key_of(int x, int y) {
	return ((int64_t)y << 32) | (uint32_t)x;
}

// ---------- общее поле

void LakeFieldNative::setup(int p_n, const PackedInt32Array &p_own, const PackedByteArray &p_full, const Callable &p_cut_at) {
	n = p_n;
	own = p_own;
	full = p_full;
	cut_at = p_cut_at;
	slot.assign((size_t)n * n, -1);
	ground.clear();
	micro.clear();
	near.clear();
	cuts.clear();
}

void LakeFieldNative::set_lakes(const PackedInt32Array &p_id, const PackedFloat32Array &p_level) {
	id = p_id;
	level = p_level;
}

void LakeFieldNative::add(const PackedInt32Array &p_quads, const PackedFloat32Array &p_ground, const PackedFloat32Array &p_micro, const PackedByteArray &p_near) {
	const int64_t c = p_quads.size();
	ERR_FAIL_COND_MSG(p_ground.size() != c * 256 || p_micro.size() != c * 256 || p_near.size() != c * 256, "LakeFieldNative: размер не совпадает с числом квадратов.");
	const int32_t at = (int32_t)(ground.size() / 256);
	for (int64_t k = 0; k < c; k++) {
		slot[p_quads[k]] = at + (int32_t)k;
	}
	ground.insert(ground.end(), p_ground.ptr(), p_ground.ptr() + c * 256);
	micro.insert(micro.end(), p_micro.ptr(), p_micro.ptr() + c * 256);
	near.insert(near.end(), p_near.ptr(), p_near.ptr() + c * 256);
	cuts.resize(ground.size(), std::numeric_limits<float>::quiet_NaN());
}

// Русла перестроены — врезы считать заново.
void LakeFieldNative::forget_cuts() {
	std::fill(cuts.begin(), cuts.end(), std::numeric_limits<float>::quiet_NaN());
}

PackedFloat32Array LakeFieldNative::noise_grid(const Ref<FastNoiseLite> &p_noise, const PackedInt32Array &p_quads, int p_n) {
	PackedFloat32Array out;
	ERR_FAIL_COND_V(p_noise.is_null(), out);
	out.resize(p_quads.size() * 256);
	float *o = out.ptrw();
	for (int64_t k = 0; k < p_quads.size(); k++) {
		const int q = p_quads[k];
		const double y = (q / p_n * TILES + 8.5) * TILE_M;
		const double x = (q % p_n * TILES + 8.5) * TILE_M;
		for (int r = 0; r < TILES; r++) {
			for (int i = 0; i < TILES; i++) {
				*o++ = p_noise->get_noise_2d(x + i * TILE_M, y + r * TILE_M);
			}
		}
	}
	return out;
}

PackedFloat32Array LakeFieldNative::sum(const PackedFloat32Array &p_a, const PackedFloat32Array &p_b) {
	PackedFloat32Array out = p_a;
	ERR_FAIL_COND_V(p_a.size() < p_b.size(), out);
	float *o = out.ptrw();
	const float *b = p_b.ptr();
	for (int64_t i = 0; i < p_b.size(); i++) {
		o[i] = (float)((double)o[i] + (double)b[i]);
	}
	return out;
}

// Расстояние до воды (lake_near.gd run) для квадратов p_todo: [квадраты, по BYTES байт на каждый].
Array LakeFieldNative::near_quads(int p_n, const Dictionary &p_wet, const Dictionary &p_full, const PackedByteArray &p_flag, const PackedInt32Array &p_todo) {
	const int REACH = 8, SIDE = TILES + 1, BYTES = 292, ROWS = TILES + 2 * REACH;
	const uint32_t all = (1u << SIDE) - 1;
	struct Off {
		int x, y, code;
	};
	std::vector<Off> order;
	for (int a = 0; a < REACH; a++) {
		for (int b = 0; b < REACH; b++) {
			if (a * a + b * b < REACH * REACH) {
				order.push_back({ a, b, std::min((int)std::lround(std::sqrt((double)(a * a + b * b)) * TILE_M * 8.0), 254) });
			}
		}
	}
	std::stable_sort(order.begin(), order.end(), [](const Off &u, const Off &v) { return u.x * u.x + u.y * u.y < v.x * v.x + v.y * v.y; });
	PackedInt32Array key;
	std::vector<uint8_t> dist;
	const uint8_t *flag = p_flag.ptr();
	for (int64_t t = 0; t < p_todo.size(); t++) {
		const int q = p_todo[t];
		if (flag[q] == 2) {
			continue;
		}
		// строки плиток вокруг квадрата с запасом REACH: бит j — плитка j − REACH
		uint64_t rows[ROWS] = {};
		bool any = false;
		for (int dy = -1; dy < 2; dy++) {
			for (int dx = -1; dx < 2; dx++) {
				const int s = q + dy * p_n + dx;
				const bool whole = p_full.has(s);
				PackedInt32Array m;
				if (!whole) {
					const Variant v = p_wet.get(s, Variant());
					if (v.get_type() == Variant::NIL) {
						continue;
					}
					m = v;
				}
				for (int r = 0; r < TILES; r++) {
					const int row = dy * TILES + r + REACH;
					if (row < 0 || row >= ROWS) {
						continue;
					}
					uint64_t bits = whole ? 0xffff : ((uint32_t)m[r >> 1] >> ((r & 1) * 16)) & 0xffff;
					const int sh = dx * TILES + REACH;
					bits = (sh >= 0 ? bits << sh : bits >> -sh) & 0xffffffffu;
					rows[row] |= bits;
					any = any || bits != 0;
				}
			}
		}
		if (!any) {
			continue;
		}
		uint32_t shifted[8][ROWS];
		for (int k = 0; k < REACH; k++) {
			for (int r = 0; r < ROWS; r++) {
				shifted[k][r] = (uint32_t)((rows[r] >> (REACH + k)) | (rows[r] >> (REACH - 1 - k))) & all;
			}
		}
		uint8_t out[BYTES];
		std::memset(out, 255, BYTES);
		any = false;
		for (int y = 0; y < SIDE; y++) {
			uint32_t done = 0;
			for (const Off &o : order) {
				const uint32_t fresh = (shifted[o.x][o.y + y + REACH] | shifted[o.x][y + REACH - 1 - o.y]) & ~done;
				if (fresh == 0) {
					continue;
				}
				done |= fresh;
				for (int x = 0; x < SIDE; x++) {
					if ((fresh >> x) & 1) {
						out[y * SIDE + x] = (uint8_t)o.code;
					}
				}
				if (done == all) {
					break;
				}
			}
			any = any || done != 0;
		}
		if (any) {
			key.push_back(q);
			dist.insert(dist.end(), out, out + BYTES);
		}
	}
	PackedByteArray d;
	d.resize(dist.size());
	if (!dist.empty()) {
		std::memcpy(d.ptrw(), dist.data(), dist.size());
	}
	Array res;
	res.push_back(key);
	res.push_back(d);
	return res;
}

void LakeFieldNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("setup", "n", "own", "full", "cut_at"), &LakeFieldNative::setup);
	ClassDB::bind_method(D_METHOD("set_lakes", "id", "level"), &LakeFieldNative::set_lakes);
	ClassDB::bind_method(D_METHOD("forget_cuts"), &LakeFieldNative::forget_cuts);
	ClassDB::bind_method(D_METHOD("add", "quads", "ground", "micro", "near"), &LakeFieldNative::add);
	ClassDB::bind_static_method("LakeFieldNative", D_METHOD("noise_grid", "noise", "quads", "n"), &LakeFieldNative::noise_grid);
	ClassDB::bind_static_method("LakeFieldNative", D_METHOD("sum", "a", "b"), &LakeFieldNative::sum);
	ClassDB::bind_static_method("LakeFieldNative", D_METHOD("near_quads", "n", "wet", "full", "flag", "todo"), &LakeFieldNative::near_quads);
}

// ---------- разлив одного озера

void LakeSpreadNative::setup(const Ref<LakeFieldNative> &p_field, int p_li, double p_lv, const PackedInt32Array &p_box, const PackedInt32Array &p_quads) {
	f = p_field;
	li = p_li;
	lv = p_lv;
	box = p_box;
	quads = p_quads;
}

void LakeSpreadNative::bind() {
	n = f->n;
	id = f->id.ptr();
	own = f->own.ptr();
	level = f->level.ptr();
	full = f->full.ptr();
}

double LakeSpreadNative::cut(int64_t k, int tx, int ty, double g) {
	if (f->near[k] == 0) {
		return 0.0;
	}
	// память общая для потоков: каждый запишет то же самое число
	std::atomic<float> &memo = reinterpret_cast<std::atomic<float> &>(f->cuts[k]);
	float c = memo.load(std::memory_order_relaxed);
	if (std::isnan(c)) {
		const Vector2 v = f->cut_at.call((tx + 0.5) * TILE_M, (ty + 0.5) * TILE_M, g - (double)f->micro[k]);
		c = v.x;
		memo.store(c, std::memory_order_relaxed);
	}
	return c;
}

bool LakeSpreadNative::wet(int q, int tx, int ty, bool channel) {
	const int64_t k = tile(q, tx, ty);
	const double g = f->ground[k];
	if (f->near[k] == 0) {
		return g < lv;
	}
	if (g < lv && channel) {
		return true;
	}
	if (g >= lv && !channel) {
		return false;
	}
	const double c = cut(k, tx, ty, g);
	return channel ? g - c < lv : c <= CHANNEL_CUT_M;
}

double LakeSpreadNative::lowest(int q) const {
	double out = std::numeric_limits<double>::infinity();
	for (int c : { q, q + 1, q + n, q + n + 1 }) {
		if (id[c] >= 0) {
			out = std::min(out, (double)level[id[c]]);
		}
	}
	return out;
}

bool LakeSpreadNative::in_lower(int q, int tx, int ty) const {
	const int x = (tx - 8) & 15, y = (ty - 8) & 15;
	if ((x != 0 && x != 15) || (y != 0 && y != 15)) {
		return false;
	}
	const int o = id[q + (x == 15 ? 1 : 0) + (y == 15 ? n : 0)];
	return o >= 0 && o != li && (double)level[o] < lv - SAME_M;
}

void LakeSpreadNative::seeds() {
	for (int64_t e = 0; e < quads.size(); e++) {
		const int q = quads[e];
		const int ay = q / n * TILES + 8, ax = q % n * TILES + 8;
		auto put = [&](int tx, int ty) {
			const int32_t i = (ty - y0) * w + tx - x0;
			if (st[i] == 0 && (double)f->ground[tile(q, tx, ty)] < lv) {
				st[i] = 1;
				water.push_back(i);
			}
		};
		for (int k = 0; k < 4; k++) {
			if (id[q + (k & 1) + (k >> 1) * n] == li) {
				put(ax + 15 * (k & 1), ay + 15 * (k >> 1));
			}
		}
		for (int j = 0; j < TILES; j++) {
			if (full[q - 1] == 1 && own[q - 1] == li) {
				put(ax, ay + j);
			}
			if (full[q + 1] == 1 && own[q + 1] == li) {
				put(ax + 15, ay + j);
			}
			if (full[q - n] == 1 && own[q - n] == li) {
				put(ax + j, ay);
			}
			if (full[q + n] == 1 && own[q + n] == li) {
				put(ax + j, ay + 15);
			}
		}
	}
}

void LakeSpreadNative::run() {
	ERR_FAIL_COND(f.is_null());
	bind();
	const std::vector<int32_t> &slot = f->slot;
	if (st.empty()) {
		x0 = (box[0] - 1) * TILES + 8 - MARGIN;
		y0 = (box[1] - 1) * TILES + 8 - MARGIN;
		w = (box[2] - box[0] + 2) * TILES + 2 * MARGIN;
		st.assign((size_t)w * ((box[3] - box[1] + 2) * TILES + 2 * MARGIN), 0);
		seeds();
	}
	while (true) {
		while (next < water.size()) {
			const int32_t i = water[next++];
			const int ty = y0 + i / w, tx = x0 + i % w;
			bool is_shore = false;
			for (int d = 0; d < 4; d++) {
				const int ux = tx + SIDE_X[d], uy = ty + SIDE_Y[d];
				const int32_t j = i + SIDE_Y[d] * w + SIDE_X[d];
				if (st[j] == 1) {
					continue;
				}
				const int q = ((uy - 8) >> 4) * n + ((ux - 8) >> 4);
				const int o = own[q];
				if (o == li || (o == -2 && has(q))) {
					if (full[q] == 1) {
						continue;
					}
					if (wet(q, ux, uy, o != -2)) {
						st[j] = 1;
						water.push_back(j);
						if (o == -2 && in_lower(q, ux, uy)) {
							leak = true;
							return;
						}
					} else {
						is_shore = true;
					}
				} else if (o == -1) {
					if (exits_has.emplace(key_of(ux, uy), true).second) {
						exits.push_back(Vector2i(ux, uy));
					}
					is_shore = true;
				} else {
					// квадрат другого озера: ниже — вода ушла бы в него, выше — там его гладь
					is_shore = true;
					if (full[q] == 1 || wet(q, ux, uy, false)) {
						if (lowest(q) < lv - SAME_M) {
							leak = true;
							return;
						}
					}
				}
			}
			if (is_shore) {
				edge.push_back(i);
			}
		}
		std::vector<Vector2i> again;
		std::unordered_map<int64_t, bool> seen;
		for (const Vector2i &e : exits) {
			if (seen.count(key_of(e.x, e.y)) || st[(e.y - y0) * w + e.x - x0] == 1) {
				continue;
			}
			const int q = ((e.y - 8) >> 4) * n + ((e.x - 8) >> 4);
			if (slot[q] < 0) {
				wait[q] = true;
				again.push_back(e);
				continue;
			}
			if (!wet(q, e.x, e.y, false)) {
				continue;
			}
			std::vector<Vector2i> tiles = { e };
			const int r = bay(tiles);
			if (r == OPEN) {
				leak = true;
				return;
			}
			if (r == WAIT) {
				again.push_back(e);
				continue;
			}
			for (const Vector2i &t : tiles) {
				seen[key_of(t.x, t.y)] = true;
				const int32_t j = (t.y - y0) * w + t.x - x0;
				if (st[j] == 0) {
					st[j] = 1;
					water.push_back(j);
				}
			}
		}
		exits = again;
		exits_has.clear();
		for (const Vector2i &e : exits) {
			exits_has[key_of(e.x, e.y)] = true;
		}
		if (next >= water.size()) {
			break;
		}
	}
	if (wait.is_empty() && !mask_later) {
		make_mask();
	}
}

int LakeSpreadNative::bay(std::vector<Vector2i> &tiles) {
	std::unordered_map<int64_t, bool> seen;
	seen[key_of(tiles[0].x, tiles[0].y)] = true;
	std::vector<int> steps = { 0 };
	bool missing = false;
	for (size_t i = 0; i < tiles.size(); i++) {
		if (steps[i] >= EXT_MAX_STEPS || tiles.size() > EXT_MAX_TILES) {
			return OPEN;
		}
		const Vector2i t = tiles[i];
		for (int d = 0; d < 4; d++) {
			const int ux = t.x + SIDE_X[d], uy = t.y + SIDE_Y[d];
			if (!seen.emplace(key_of(ux, uy), true).second) {
				continue;
			}
			if (ux < 24 || uy < 24 || ux >= (n - 2) * TILES || uy >= (n - 2) * TILES) {
				return OPEN;
			}
			const int q = ((uy - 8) >> 4) * n + ((ux - 8) >> 4);
			if (own[q] != -1) {
				if (own[q] != li && !has(q) && lowest(q) < lv - SAME_M) {
					return OPEN;
				}
				continue;
			}
			if (f->slot[q] < 0) {
				wait[q] = true;
				missing = true;
				continue;
			}
			if ((double)f->ground[tile(q, ux, uy)] < lv - EXT_MAX_DEPTH_M) {
				return OPEN;
			}
			if (wet(q, ux, uy, false)) {
				tiles.push_back(Vector2i(ux, uy));
				steps.push_back(steps[i] + 1);
			}
		}
	}
	return missing ? WAIT : CLOSED;
}

void LakeSpreadNative::make_mask() {
	bind();
	masks.clear();
	for (int64_t e = 0; e < quads.size(); e++) {
		masks[quads[e]] = Mask{};
	}
	int last = -1;
	Mask *m = nullptr;
	for (const int32_t i : water) {
		const int uy = y0 + i / w - 8, ux = x0 + i % w - 8;
		const int q = (uy >> 4) * n + (ux >> 4);
		if (q != last) {
			m = &masks[q];
			last = q;
		}
		const int b = (uy & 15) * TILES + (ux & 15);
		(*m)[b >> 5] |= 1u << (b & 31);
	}
	wet_mask = to_dict(masks);
	for (const int32_t i : edge) {
		const int ty = y0 + i / w, tx = x0 + i % w;
		for (int uy = ty - 1; uy < ty + 2; uy++) {
			for (int ux = tx - 1; ux < tx + 2; ux++) {
				shore(ux, uy);
			}
		}
	}
	for (int64_t e = 0; e < quads.size(); e++) {
		const int q = quads[e];
		const int ay = q / n * TILES + 8, ax = q % n * TILES + 8;
		for (int j = 0; j < TILES; j++) {
			if (full[q - 1] == 1 && own[q - 1] == li) {
				shore(ax, ay + j);
			}
			if (full[q + 1] == 1 && own[q + 1] == li) {
				shore(ax + 15, ay + j);
			}
			if (full[q - n] == 1 && own[q - n] == li) {
				shore(ax + j, ay);
			}
			if (full[q + n] == 1 && own[q + n] == li) {
				shore(ax + j, ay + 15);
			}
		}
		// озерцо уже плитки: вода только у центра клетки
		if (water.empty()) {
			for (int k = 0; k < 4; k++) {
				if (id[q + (k & 1) + (k >> 1) * n] == li) {
					shore(ax + 15 * (k & 1), ay + 15 * (k >> 1));
				}
			}
		}
	}
	mask = to_dict(masks);
}

void LakeSpreadNative::shore(int ux, int uy) {
	uint8_t &s = st[(uy - y0) * w + ux - x0];
	if (s != 0) {
		return;
	}
	s = 2;
	const int q = ((uy - 8) >> 4) * n + ((ux - 8) >> 4);
	if (full[q] == 1) {
		return;
	}
	if (f->slot[q] >= 0) {
		const int64_t k = tile(q, ux, uy);
		const double g = f->ground[k];
		if (g < lv && !(own[q] == -1 && cut(k, ux, uy, g) > CHANNEL_CUT_M)) {
			return;
		}
	}
	const int b = ((uy - 8) & 15) * TILES + ((ux - 8) & 15);
	masks[q][b >> 5] |= 1u << (b & 31);
}

Dictionary LakeSpreadNative::to_dict(const std::unordered_map<int, Mask> &m) {
	Dictionary out;
	for (const auto &e : m) {
		PackedInt32Array a;
		a.resize(8);
		std::memcpy(a.ptrw(), e.second.data(), 32);
		out[e.first] = a;
	}
	return out;
}

void LakeSpreadNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("setup", "field", "li", "lv", "box", "quads"), &LakeSpreadNative::setup);
	ClassDB::bind_method(D_METHOD("run"), &LakeSpreadNative::run);
	ClassDB::bind_method(D_METHOD("make_mask"), &LakeSpreadNative::make_mask);
	ClassDB::bind_method(D_METHOD("is_dry"), &LakeSpreadNative::is_dry);
	ClassDB::bind_method(D_METHOD("get_li"), &LakeSpreadNative::get_li);
	ClassDB::bind_method(D_METHOD("get_leak"), &LakeSpreadNative::get_leak);
	ClassDB::bind_method(D_METHOD("get_wait"), &LakeSpreadNative::get_wait);
	ClassDB::bind_method(D_METHOD("set_wait", "value"), &LakeSpreadNative::set_wait);
	ClassDB::bind_method(D_METHOD("get_mask"), &LakeSpreadNative::get_mask);
	ClassDB::bind_method(D_METHOD("get_wet_mask"), &LakeSpreadNative::get_wet_mask);
	ClassDB::bind_method(D_METHOD("get_mask_later"), &LakeSpreadNative::get_mask_later);
	ClassDB::bind_method(D_METHOD("set_mask_later", "value"), &LakeSpreadNative::set_mask_later);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "li"), "", "get_li");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "leak"), "", "get_leak");
	ADD_PROPERTY(PropertyInfo(Variant::DICTIONARY, "wait"), "set_wait", "get_wait");
	ADD_PROPERTY(PropertyInfo(Variant::DICTIONARY, "mask"), "", "get_mask");
	ADD_PROPERTY(PropertyInfo(Variant::DICTIONARY, "wet_mask"), "", "get_wet_mask");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "mask_later"), "set_mask_later", "get_mask_later");
}
