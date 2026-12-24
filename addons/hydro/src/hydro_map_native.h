// Обёртка ядра hydro_core.h для Godot: класс HydroMapNative с тем же видом снаружи, что у HydroMap (скрипт).
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>

#include "hydro_core.h"

namespace godot {

class HydroMapNative : public RefCounted {
	GDCLASS(HydroMapNative, RefCounted)

	hydro::Params pr;
	int n = 0;
	double step_m = 64.0;
	PackedFloat64Array h;
	PackedByteArray seed_mask;
	PackedFloat64Array surface, water, cut, raised, accum;
	PackedInt32Array receiver;
	Dictionary times;

protected:
	static void _bind_methods();

public:
	void build(const PackedFloat64Array &p_heights, int p_size, double p_step);

#define HYDRO_PARAM(T, name) \
	void set_##name(T v) { pr.name = v; } \
	T get_##name() const { return pr.name; }
	HYDRO_PARAM(double, sea_level)
	HYDRO_PARAM(double, inland_sea_min_km2)
	HYDRO_PARAM(double, plain_cut_m)
	HYDRO_PARAM(double, swamp_mean_m)
	HYDRO_PARAM(double, mount_keep_m)
	HYDRO_PARAM(double, mount_cut_m)
	HYDRO_PARAM(double, mount_depth_k)
	HYDRO_PARAM(double, mount_height_m)
	HYDRO_PARAM(int, mount_radius_cells)
	HYDRO_PARAM(double, mount_lake_min_m)
#undef HYDRO_PARAM

	int get_n() const { return n; }
	double get_step_m() const { return step_m; }
	PackedFloat64Array get_h() const { return h; }
	PackedByteArray get_seed_mask() const { return seed_mask; }
	PackedFloat64Array get_surface() const { return surface; }
	PackedFloat64Array get_water() const { return water; }
	PackedFloat64Array get_cut() const { return cut; }
	PackedFloat64Array get_raised() const { return raised; }
	PackedInt32Array get_receiver() const { return receiver; }
	PackedFloat64Array get_accum() const { return accum; }
	Dictionary get_times() const { return times; }
};

} // namespace godot
