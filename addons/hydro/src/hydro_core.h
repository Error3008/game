// Вода всего мира на грубой сетке — перенос HydroMap (scripts/world/hydro_map.gd) на C++.
// Ядро без Godot: только указатели на массивы. Порядок действий и сравнения — как в скрипте,
// чтобы вывод совпадал бит в бит (числа double, без слияния умножения со сложением).
#pragma once

#include <cmath>
#include <cstdint>
#include <limits>
#include <vector>

namespace hydro {

struct Params {
	double sea_level = 0.0;
	double inland_sea_min_km2 = 10.0;
	double plain_cut_m = 1.0;
	double swamp_mean_m = 1.0;
	double mount_keep_m = 40.0;
	double mount_cut_m = 8.0;
	double mount_depth_k = 0.1;
	double mount_height_m = 500.0;
	int mount_radius_cells = 16;
	double mount_lake_min_m = 100.0;
};

// Выходы (размер n*n каждый, память выделяет вызывающий).
struct Out {
	uint8_t *seed_mask;
	double *surface;
	double *water;
	double *cut;
	double *raised;
	int32_t *receiver;
	double *accum;
};

struct Times {
	double fill = 0.0, lakes = 0.0, cut = 0.0, flow = 0.0;
};

static const int DY[8] = { -1, -1, -1, 0, 0, 1, 1, 1 };
static const int DX[8] = { -1, 0, 1, -1, 1, -1, 0, 1 };

// Как maxf/minf в Godot.
static inline double gmax(double a, double b) { return a > b ? a : b; }
static inline double gmin(double a, double b) { return a < b ? a : b; }

// Заливка по приоритету от моря и края. by_index: при равной высоте раньше меньший номер клетки,
// иначе — кто раньше попал в очередь. Ключ соседа: by_index — его высота, иначе max(его высота, текущий уровень).
// Пара (ключ, второй ключ) у всех разная, поэтому порядок выборки однозначен.
inline void flood(int n, const double *z, const uint8_t *seed_mask, bool by_index, int32_t *parent, int32_t *order) {
	const int64_t nn = (int64_t)n * n;
	std::vector<uint8_t> done(seed_mask, seed_mask + nn);
	std::vector<double> hk(nn);
	std::vector<int64_t> hs(nn);
	std::vector<int32_t> hv(nn);
	for (int64_t i = 0; i < nn; i++) {
		parent[i] = -1;
	}
	int64_t hn = 0;
	int64_t cnt = 0;
	int64_t oi = 0;
	auto push = [&](double key, int64_t sec, int32_t val) {
		int64_t j = hn;
		hn++;
		while (j > 0) {
			int64_t p = (j - 1) >> 1;
			double pk = hk[p];
			if (pk < key || (pk == key && hs[p] < sec)) {
				break;
			}
			hk[j] = pk;
			hs[j] = hs[p];
			hv[j] = hv[p];
			j = p;
		}
		hk[j] = key;
		hs[j] = sec;
		hv[j] = val;
	};
	for (int64_t i = 0; i < nn; i++) {
		if (seed_mask[i] == 1) {
			push(z[i], by_index ? i : cnt, (int32_t)i);
			cnt++;
		}
	}
	const int64_t off[8] = { -n - 1, -n, -n + 1, -1, 1, n - 1, n, n + 1 };
	while (hn > 0) {
		double lvl = hk[0];
		int32_t idx = hv[0];
		hn--;
		if (hn > 0) {
			double key = hk[hn];
			int64_t sec = hs[hn];
			int32_t val = hv[hn];
			int64_t i = 0;
			int64_t half = hn >> 1;
			while (i < half) {
				int64_t c = 2 * i + 1;
				double ck = hk[c];
				int64_t cs = hs[c];
				int64_t r = c + 1;
				if (r < hn) {
					double rk = hk[r];
					if (rk < ck || (rk == ck && hs[r] < cs)) {
						c = r;
						ck = rk;
						cs = hs[r];
					}
				}
				if (key < ck || (key == ck && sec < cs)) {
					break;
				}
				hk[i] = ck;
				hs[i] = cs;
				hv[i] = hv[c];
				i = c;
			}
			hk[i] = key;
			hs[i] = sec;
			hv[i] = val;
		}
		order[oi++] = idx;
		int col = idx % n;
		bool inner = idx >= n && idx < nn - n && col != 0 && col != n - 1;
		for (int d = 0; d < 8; d++) {
			int64_t k = idx + off[d];
			if (!inner) {
				int yy = idx / n + DY[d];
				int xx = col + DX[d];
				if (yy < 0 || yy >= n || xx < 0 || xx >= n) {
					continue;
				}
				k = (int64_t)yy * n + xx;
			}
			if (done[k] == 1) {
				continue;
			}
			done[k] = 1;
			parent[k] = idx;
			double key2 = z[k];
			int64_t sec2 = k;
			if (!by_index) {
				if (key2 < lvl) {
					key2 = lvl;
				}
				sec2 = cnt;
				cnt++;
			}
			push(key2, sec2, (int32_t)k);
		}
	}
}

// Клетки гор: в квадрате ±r клеток есть высота от mount_height_m (с переносом через край, как в пробе).
inline std::vector<uint8_t> mount_zone(int n, const double *h, const Params &pr) {
	const int64_t nn = (int64_t)n * n;
	const int rr = pr.mount_radius_cells;
	const double mh = pr.mount_height_m;
	std::vector<int32_t> col(nn);
	for (int x = 0; x < n; x++) {
		int cnt = 0;
		for (int s = -rr; s <= rr; s++) {
			if (h[(int64_t)((s + n) % n) * n + x] >= mh) {
				cnt++;
			}
		}
		for (int y = 0; y < n; y++) {
			col[(int64_t)y * n + x] = cnt;
			if (h[(int64_t)((y + rr + 1) % n) * n + x] >= mh) {
				cnt++;
			}
			if (h[(int64_t)((y - rr + n) % n) * n + x] >= mh) {
				cnt--;
			}
		}
	}
	std::vector<uint8_t> out(nn);
	for (int y = 0; y < n; y++) {
		int64_t row = (int64_t)y * n;
		int cnt = 0;
		for (int s = -rr; s <= rr; s++) {
			cnt += col[row + (s + n) % n];
		}
		for (int x = 0; x < n; x++) {
			if (cnt > 0) {
				out[row + x] = 1;
			}
			cnt += col[row + (x + rr + 1) % n] - col[row + (x - rr + n) % n];
		}
	}
	return out;
}

// Море (как HydroMap._sea_cells): клетки не выше sea_level, связанные (8 соседей) с краем карты
// или в связной области не меньше inland_sea_min_km2.
inline void sea_cells(int n, double step_m, const double *h, const Params &pr, uint8_t *mask) {
	const int64_t nn = (int64_t)n * n;
	std::vector<uint8_t> seen(nn, 0);
	std::vector<int32_t> queue(nn);
	const double min_cells = pr.inland_sea_min_km2 * 1e6 / (step_m * step_m);
	for (int64_t i = 0; i < nn; i++) {
		mask[i] = 0;
	}
	for (int64_t s = 0; s < nn; s++) {
		if (seen[s] == 1 || h[s] > pr.sea_level) {
			continue;
		}
		seen[s] = 1;
		queue[0] = (int32_t)s;
		int64_t qh = 0;
		int64_t qt = 1;
		bool edge = false;
		while (qh < qt) {
			int64_t idx = queue[qh++];
			int y = (int)(idx / n);
			int x = (int)(idx - (int64_t)y * n);
			if (y == 0 || x == 0 || y == n - 1 || x == n - 1) {
				edge = true;
			}
			for (int d = 0; d < 8; d++) {
				int yy = y + DY[d];
				int xx = x + DX[d];
				if (yy < 0 || yy >= n || xx < 0 || xx >= n) {
					continue;
				}
				int64_t k = (int64_t)yy * n + xx;
				if (seen[k] == 0 && h[k] <= pr.sea_level) {
					seen[k] = 1;
					queue[qt++] = (int32_t)k;
				}
			}
		}
		if (edge || (double)qt >= min_cells) {
			for (int64_t j = 0; j < qt; j++) {
				mask[queue[j]] = 1;
			}
		}
	}
}

// Весь проход. now() — часы в секундах (для замера шагов).
template <typename Clock>
void build(int n, double step_m, const double *h, const Params &pr, const Out &o, Times &t, Clock now) {
	const int64_t nn = (int64_t)n * n;
	const double INF = std::numeric_limits<double>::infinity();
	double t0 = now();
	uint8_t *seed_mask = o.seed_mask;
	sea_cells(n, step_m, h, pr, seed_mask);
	for (int i = 0; i < n; i++) {
		seed_mask[i] = 1;
		seed_mask[(int64_t)(n - 1) * n + i] = 1;
		seed_mask[(int64_t)i * n] = 1;
		seed_mask[(int64_t)i * n + n - 1] = 1;
	}
	// 1) Заливка по сырой высоте: порядок, родитель, уровень заливки.
	std::vector<int32_t> parent(nn), order(nn);
	flood(n, h, seed_mask, true, parent.data(), order.data());
	std::vector<double> fill(h, h + nn);
	for (int64_t j = 0; j < nn; j++) {
		int32_t c = order[j];
		int32_t p = parent[c];
		if (p >= 0 && fill[p] > fill[c]) {
			fill[c] = fill[p];
		}
	}
	double t1 = now();
	t.fill = t1 - t0;
	t0 = t1;
	// 2) Озёра: связные области (8 соседей), уровень, дно, площадь; горы.
	std::vector<int32_t> lab(nn, 0);
	std::vector<double> lk_s{ 0.0 }, lk_min{ 0.0 }, lk_mean{ 0.0 };
	std::vector<int64_t> lk_cells{ 0 };
	std::vector<int32_t> queue(nn);
	auto in_lake = [&](int64_t k) { return fill[k] > h[k] && fill[k] > pr.sea_level; };
	for (int64_t s = 0; s < nn; s++) {
		if (lab[s] != 0 || !in_lake(s)) {
			continue;
		}
		int32_t cur = (int32_t)lk_s.size();
		lab[s] = cur;
		int64_t qh = 0, qt = 1;
		queue[0] = (int32_t)s;
		double smax = -INF, hmin = INF, hsum = 0.0;
		while (qh < qt) {
			int32_t idx = queue[qh++];
			smax = gmax(smax, fill[idx]);
			hmin = gmin(hmin, h[idx]);
			hsum += h[idx];
			int y = idx / n;
			int x = idx - y * n;
			for (int d = 0; d < 8; d++) {
				int yy = y + DY[d], xx = x + DX[d];
				if (yy < 0 || yy >= n || xx < 0 || xx >= n) {
					continue;
				}
				int64_t k = (int64_t)yy * n + xx;
				if (lab[k] == 0 && in_lake(k)) {
					lab[k] = cur;
					queue[qt++] = (int32_t)k;
				}
			}
		}
		lk_s.push_back(smax);
		lk_min.push_back(hmin);
		lk_mean.push_back(smax - hsum / (double)qt);
		lk_cells.push_back(qt);
	}
	const size_t nl = lk_s.size();
	std::vector<uint8_t> mz = mount_zone(n, h, pr);
	std::vector<uint8_t> mount(nl, 0);
	for (int64_t i = 0; i < nn; i++) {
		if (lab[i] > 0 && mz[i] == 1) {
			mount[lab[i]] = 1;
		}
	}
	// Уровень каждого озера и предел глубины воды.
	std::vector<double> level(nl, 0.0), cap(nl, 0.0);
	std::vector<uint8_t> dry(nl, 0); // спущенные равнинные ямы: воды в них нет
	const double cell_m2 = step_m * step_m;
	for (size_t l = 1; l < nl; l++) {
		bool is_mount = mount[l] == 1 && lk_s[l] >= pr.mount_lake_min_m;
		double depth = lk_s[l] - lk_min[l];
		bool keep = is_mount ? depth > pr.mount_keep_m : (depth > pr.plain_cut_m && lk_mean[l] >= pr.swamp_mean_m);
		if (keep) {
			level[l] = lk_s[l];
		} else {
			level[l] = is_mount ? gmax(lk_min[l], lk_s[l] - pr.mount_cut_m) : lk_min[l];
			dry[l] = is_mount ? 0 : 1;
		}
		cap[l] = is_mount ? pr.mount_depth_k * std::sqrt((double)lk_cells[l] * cell_m2) : INF;
	}
	// Вниз по стоку уровни не растут: яма не ниже озёр на своём пути к морю (порядок заливки — от моря вверх,
	// в каждую яму она входит через одну клетку).
	{
		std::vector<double> below(nn);
		std::vector<uint8_t> seen(nl, 0);
		for (int64_t j = 0; j < nn; j++) {
			int32_t c = order[j];
			int32_t p = parent[c];
			double b = p >= 0 ? below[p] : -INF;
			int32_t l = lab[c];
			if (l > 0) {
				if (seen[l] == 0) {
					seen[l] = 1;
					level[l] = gmax(level[l], b);
				}
				b = level[l];
			}
			below[c] = b;
		}
	}
	t1 = now();
	t.lakes = t1 - t0;
	t0 = t1;
	// 3) Поверхность: дно (поднятое), вода, затем прорез выходов вниз по дереву заливки.
	std::vector<double> hb(h, h + nn), g(h, h + nn);
	for (int64_t i = 0; i < nn; i++) {
		int32_t l = lab[i];
		if (l > 0) {
			hb[i] = gmax(h[i], level[l] - cap[l]);
			g[i] = gmax(hb[i], level[l]);
		}
	}
	std::vector<uint8_t> on(nn, 0);
	for (int64_t i = 0; i < nn; i++) {
		if (seed_mask[i] == 1) {
			continue;
		}
		int y = (int)(i / n);
		int x = (int)(i - (int64_t)y * n);
		double lowest = INF;
		for (int d = 0; d < 8; d++) {
			int yy = y + DY[d], xx = x + DX[d];
			if (yy >= 0 && yy < n && xx >= 0 && xx < n) {
				lowest = gmin(lowest, g[(int64_t)yy * n + xx]);
			}
		}
		if (lowest >= g[i]) {
			on[i] = 1;
		}
	}
	double *surface = o.surface;
	for (int64_t i = 0; i < nn; i++) {
		surface[i] = g[i];
	}
	for (int64_t j = nn - 1; j >= 0; j--) {
		int32_t c = order[j];
		if (on[c] == 1) {
			int32_t p = parent[c];
			if (p >= 0) {
				if (surface[c] < surface[p]) {
					surface[p] = surface[c];
				}
				on[p] = 1;
			}
		}
	}
	for (int64_t i = 0; i < nn; i++) {
		o.water[i] = lab[i] > 0 && dry[lab[i]] == 0 ? gmax(g[i] - hb[i], 0.0) : 0.0;
		o.cut[i] = gmax(h[i] - surface[i], 0.0);
		o.raised[i] = hb[i] - h[i];
	}
	t1 = now();
	t.cut = t1 - t0;
	t0 = t1;
	// 4) Сток по поверхности: заливка (порядок и родитель для плоского), самый крутой спуск, водосбор.
	flood(n, surface, seed_mask, false, parent.data(), order.data());
	const double diag = std::sqrt(2.0);
	for (int64_t i = 0; i < nn; i++) {
		if (seed_mask[i] == 1) {
			o.receiver[i] = -1;
			continue;
		}
		if (o.water[i] > 0.0) {
			o.receiver[i] = parent[i];
			continue;
		}
		int y = (int)(i / n);
		int x = (int)(i - (int64_t)y * n);
		double best = 0.0;
		int64_t r = -1;
		for (int d = 0; d < 8; d++) {
			int yy = y + DY[d], xx = x + DX[d];
			if (yy < 0 || yy >= n || xx < 0 || xx >= n) {
				continue;
			}
			int64_t k = (int64_t)yy * n + xx;
			double sl = surface[i] - surface[k];
			if (DY[d] != 0 && DX[d] != 0) {
				sl /= diag;
			}
			if (sl > best) {
				best = sl;
				r = k;
			}
		}
		o.receiver[i] = r >= 0 ? (int32_t)r : parent[i];
	}
	double *accum = o.accum;
	for (int64_t i = 0; i < nn; i++) {
		accum[i] = seed_mask[i] == 1 ? 0.0 : 1.0;
	}
	for (int64_t j = nn - 1; j >= 0; j--) {
		int32_t c = order[j];
		int32_t p = o.receiver[c];
		if (p >= 0) {
			accum[p] += accum[c];
		}
	}
	const double km2 = cell_m2 / 1e6;
	for (int64_t i = 0; i < nn; i++) {
		accum[i] *= km2;
	}
	t.flow = now() - t0;
}

} // namespace hydro
