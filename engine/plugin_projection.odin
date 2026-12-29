package mln_engine

// Direct in-process `mln_plugin.Projection_Plugin_Type` host adapter.

import "base:runtime"
import "core:slice"
import "core:strings"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"

@(private = "file")
BATCH_CHUNK :: 64

// Adapts the projection plugin `table` describes into an engine
// `mln_style.Crs`. Takes ownership of `plugin`, which the CRS's converter
// keeps. Returns memory from `allocator`; free it with
// `mln_style.crs_destroy`.
@(private, require_results)
build_crs :: proc(
	plugin: support.Erased,
	table: ^mln_plugin.Projection_Plugin_Type(struct {}),
	allocator := context.allocator,
) -> mln_style.Crs {
	desc := table.desc((^struct{})(plugin.ptr))
	converter := new_clone(
		Plugin_Converter {
			crs_converter = {vtable = &plugin_converter_vtable},
			plugin = plugin,
			table = table,
			allocator = allocator,
		},
		allocator,
	)
	return {
		name = strings.clone(desc.name, allocator),
		converter = &converter.crs_converter,
		tile_matrix_set = convert_tms(desc.tile_matrix_set),
		valid_bounds = convert_bounds(desc.valid_bounds),
		latitude_range = desc.latitude_range,
		meters_per_unit = desc.meters_per_unit,
		wraps = desc.wraps,
		distance_metric = convert_metric(desc.distance_metric),
		name_allocator = allocator,
	}
}

// Maps a projection `mln_style.Register_Error` into a typed `mln_plugin.Error`;
// nil for nil. The error lives in temp memory.
@(private = "file", require_results)
map_register_error :: proc(err: mln_style.Register_Error) -> mln_plugin.Error {
	if err == nil {
		return nil
	}
	if name, ok := err.(mln_style.Register_Error_Duplicate); ok {
		return mln_plugin.error_already_existsf("projection '%s' is already registered", string(name))
	}
	b := strings.builder_make(context.temp_allocator)
	mln_style.register_error_format(&b, err)
	return mln_plugin.error_invalid_argument(strings.to_string(b))
}

@(private = "file", require_results)
convert_point :: proc(p: mln_plugin.Crs_Point) -> mln_style.Crs_Point {
	return {p.x, p.y}
}

@(private = "file", require_results)
convert_bounds :: proc(b: mln_plugin.Crs_Bounds) -> mln_style.Crs_Bounds {
	return {convert_point(b.min), convert_point(b.max)}
}

@(private = "file", require_results)
convert_tms :: proc(tms: mln_plugin.Tile_Matrix_Set) -> mln_style.Tile_Matrix_Set {
	return {convert_point(tms.origin), tms.extent_at_zoom0}
}

@(private = "file", require_results)
convert_metric :: proc(metric: mln_plugin.Distance_Metric) -> mln_style.Distance_Metric {
	switch m in metric {
	case mln_plugin.Distance_Metric_Spherical:
		return mln_style.Distance_Metric_Spherical{radius_m = m.radius_m}
	case mln_plugin.Distance_Metric_Planar:
		return mln_style.Distance_Metric_Planar{}
	}
	return {}
}

// A projection plugin as the converter of its CRS, which holds it through its
// `crs_converter`. Crosses threads.
@(private = "file")
Plugin_Converter :: struct {
	crs_converter: mln_style.Crs_Converter,
	plugin:        support.Erased, // Owned: the plugin.
	// The plugin's procs, called with `plugin.ptr`. Borrowed: valid while
	// `plugin` lives.
	table:         ^mln_plugin.Projection_Plugin_Type(struct {}),
	allocator:     runtime.Allocator, // the box's
}

@(private = "file", rodata)
plugin_converter_vtable := mln_style.Crs_Converter_VTable {
	forward = plugin_converter_forward,
	inverse = plugin_converter_inverse,
	destroy = plugin_converter_destroy,
}

// Destroys the plugin and frees the box.
@(private = "file")
plugin_converter_destroy :: proc(converter: ^mln_style.Crs_Converter) {
	self := container_of(converter, Plugin_Converter, "crs_converter")
	support.erased_destroy(&self.plugin)
	free(self, self.allocator)
}

@(private = "file")
plugin_converter_forward :: proc(
	converter: ^mln_style.Crs_Converter,
	coords: []mln_style.Crs_Lat_Lng,
	out: []mln_style.Crs_Point,
) {
	self := container_of(converter, Plugin_Converter, "crs_converter")
	plugin := (^struct{})(self.plugin.ptr)
	len_ := min(len(coords), len(out))
	in_buf: [BATCH_CHUNK]mln_plugin.Lat_Lng = mln_plugin.LAT_LNG_INVALID
	out_buf: [BATCH_CHUNK]mln_plugin.Crs_Point = mln_plugin.CRS_POINT_INVALID
	for start := 0; start < len_; start += BATCH_CHUNK {
		n := min(len_ - start, BATCH_CHUNK)
		for src, i in coords[start:][:n] {
			in_buf[i] = {src.latitude, src.longitude}
		}
		slice.fill(out_buf[:n], mln_plugin.CRS_POINT_INVALID)
		if self.table.forward_batch != nil {
			self.table.forward_batch(plugin, in_buf[:n], out_buf[:n])
		} else {
			// A plugin without a batch proc: one position at a time.
			for coord, i in in_buf[:n] {
				out_buf[i] = self.table.forward(plugin, coord) or_else mln_plugin.CRS_POINT_INVALID
			}
		}
		for src, i in out_buf[:n] {
			out[start + i] = convert_point(src)
		}
	}
}

@(private = "file")
plugin_converter_inverse :: proc(
	converter: ^mln_style.Crs_Converter,
	points: []mln_style.Crs_Point,
	out: []mln_style.Crs_Lat_Lng,
) {
	self := container_of(converter, Plugin_Converter, "crs_converter")
	plugin := (^struct{})(self.plugin.ptr)
	len_ := min(len(points), len(out))
	in_buf: [BATCH_CHUNK]mln_plugin.Crs_Point = mln_plugin.CRS_POINT_INVALID
	out_buf: [BATCH_CHUNK]mln_plugin.Lat_Lng = mln_plugin.LAT_LNG_INVALID
	for start := 0; start < len_; start += BATCH_CHUNK {
		n := min(len_ - start, BATCH_CHUNK)
		for src, i in points[start:][:n] {
			in_buf[i] = {src.x, src.y}
		}
		slice.fill(out_buf[:n], mln_plugin.LAT_LNG_INVALID)
		if self.table.inverse_batch != nil {
			self.table.inverse_batch(plugin, in_buf[:n], out_buf[:n])
		} else {
			// A plugin without a batch proc: one point at a time.
			for point, i in in_buf[:n] {
				out_buf[i] = self.table.inverse(plugin, point) or_else mln_plugin.LAT_LNG_INVALID
			}
		}
		for src, i in out_buf[:n] {
			out[start + i] = {src.latitude, src.longitude}
		}
	}
}

// Registers the projection plugin `table` describes directly into `builder`,
// from its allocator. Takes ownership of `plugin` on every path. The error
// lives in temp memory.
@(private)
register_projection_plugin :: proc(
	builder: ^Registry_Builder,
	plugin: support.Erased,
	table: ^mln_plugin.Projection_Plugin_Type(struct {}),
) -> (
	err: mln_plugin.Error,
) {
	crs := build_crs(plugin, table, builder.allocator)
	return map_register_error(registry_builder_add_projection(builder, crs))
}
