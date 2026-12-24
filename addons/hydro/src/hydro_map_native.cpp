#include "hydro_map_native.h"

#include <godot_cpp/classes/time.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/error_macros.hpp>

using namespace godot;

void HydroMapNative::build(const PackedFloat64Array &p_heights, int p_size, double p_step) {
	ERR_FAIL_COND_MSG(p_size <= 0 || p_heights.size() != (int64_t)p_size * p_size, "HydroMapNative: размер сетки не совпадает с числом высот.");
	n = p_size;
	step_m = p_step;
	h = p_heights;
	const int64_t nn = (int64_t)n * n;
	seed_mask.resize(nn);
	surface.resize(nn);
	water.resize(nn);
	cut.resize(nn);
	raised.resize(nn);
	receiver.resize(nn);
	accum.resize(nn);
	hydro::Out o{ seed_mask.ptrw(), surface.ptrw(), water.ptrw(), cut.ptrw(), raised.ptrw(), receiver.ptrw(), accum.ptrw() };
	hydro::Times t;
	Time *clock = Time::get_singleton();
	hydro::build(n, step_m, h.ptr(), pr, o, t, [clock]() { return clock->get_ticks_usec() / 1e6; });
	times.clear();
	times[String::utf8("заливка")] = t.fill;
	times[String::utf8("озёра")] = t.lakes;
	times[String::utf8("прорез")] = t.cut;
	times[String::utf8("сток")] = t.flow;
}

#define HYDRO_BIND_PARAM(type, name)                                                         \
	ClassDB::bind_method(D_METHOD("set_" #name, "value"), &HydroMapNative::set_##name);     \
	ClassDB::bind_method(D_METHOD("get_" #name), &HydroMapNative::get_##name);              \
	ADD_PROPERTY(PropertyInfo(Variant::type, #name), "set_" #name, "get_" #name);

#define HYDRO_BIND_OUT(type, name)                                              \
	ClassDB::bind_method(D_METHOD("get_" #name), &HydroMapNative::get_##name); \
	ADD_PROPERTY(PropertyInfo(Variant::type, #name), "", "get_" #name);

void HydroMapNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("build", "heights", "size", "step"), &HydroMapNative::build);
	HYDRO_BIND_PARAM(FLOAT, sea_level)
	HYDRO_BIND_PARAM(FLOAT, inland_sea_min_km2)
	HYDRO_BIND_PARAM(FLOAT, plain_cut_m)
	HYDRO_BIND_PARAM(FLOAT, swamp_mean_m)
	HYDRO_BIND_PARAM(FLOAT, mount_keep_m)
	HYDRO_BIND_PARAM(FLOAT, mount_cut_m)
	HYDRO_BIND_PARAM(FLOAT, mount_depth_k)
	HYDRO_BIND_PARAM(FLOAT, mount_height_m)
	HYDRO_BIND_PARAM(INT, mount_radius_cells)
	HYDRO_BIND_PARAM(FLOAT, mount_lake_min_m)
	HYDRO_BIND_OUT(INT, n)
	HYDRO_BIND_OUT(FLOAT, step_m)
	HYDRO_BIND_OUT(PACKED_FLOAT64_ARRAY, h)
	HYDRO_BIND_OUT(PACKED_BYTE_ARRAY, seed_mask)
	HYDRO_BIND_OUT(PACKED_FLOAT64_ARRAY, surface)
	HYDRO_BIND_OUT(PACKED_FLOAT64_ARRAY, water)
	HYDRO_BIND_OUT(PACKED_FLOAT64_ARRAY, cut)
	HYDRO_BIND_OUT(PACKED_FLOAT64_ARRAY, raised)
	HYDRO_BIND_OUT(PACKED_INT32_ARRAY, receiver)
	HYDRO_BIND_OUT(PACKED_FLOAT64_ARRAY, accum)
	HYDRO_BIND_OUT(DICTIONARY, times)
}
