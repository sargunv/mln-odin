package mln_third_party_mlt_core

// Staging: from the features a layer source provides (encoder_source.odin) to the columnar
// `Staged_Layer` the wire encoders write.

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "mln:support"

when ODIN_TEST {
	// Construct a `Staged_Layer` from a row-oriented `Tile_Layer` using
	// pre-computed layer statistics and curve parameters.
	//
	// `curve_params_` is taken as a parameter (rather than recomputed here)
	// so a single `curve_params` scan feeds every sort trial
	// and the encoder's dictionary builders.
	//
	// When `tessellate` is `true`, polygon and multi-polygon geometries have
	// their triangulation stored alongside the geometry.
	//
	// Asserts that the tile has features and that `stage_layer` succeeds.
	//
	// Returns memory from `allocator`; free it with `staged_layer_destroy`.
	@(private, require_results)
	staged_layer_from_tile :: proc(
		source: ^Tile_Layer,
		sort_: Sort_Strategy,
		stats: ^Layer_Stats,
		tessellate: bool,
		curve_params_: Curve_Params,
		allocator := context.allocator,
	) -> Staged_Layer {
		assert(len(source.features) != 0, "empty tile")
		order := sort_order(source, sort_, curve_params_, false)
		defer order_destroy(&order)
		layer, err := stage_layer(source, &order, stats, {tessellate = tessellate}, allocator)
		assert(err == nil, "StagedSharedDict succeed")
		return layer
	}
}

// How `stage_layer` stages a layer.
@(private)
Stage_Options :: struct {
	// Store the triangulation of polygons alongside their geometry.
	tessellate:  bool,
	// Stage 8-bit integer columns as 32-bit ones, for encoders that lack them.
	widen_8bit:  bool,
	// Start each feature's rings, lines and points near where the previous feature ended.
	vertex_sort: bool,
}

// Stage for `cfg`, in the stored vertex order and without triangles.
@(private, require_results)
stage_options_make :: proc(cfg: Encoder_Config) -> Stage_Options {
	return {widen_8bit = !encoder_config_allow_8bit_ints(cfg)}
}

// Empty geometry in the layout `source` stages into.
//
// Returns memory from `allocator`; free it with `geometry_values_destroy`.
@(private, require_results)
empty_geometry :: proc(source: ^$S, tessellate: bool, allocator := context.allocator) -> Geometry_Values {
	return geometry_values_make_tessellated(allocator) if tessellate else {}
}

// Stage the features of `source`, in `order`, using pre-computed layer statistics.
//
// Returns memory from `allocator`; free it with `staged_layer_destroy`.
@(private)
stage_layer :: proc(
	source: ^$S,
	order: ^Order,
	stats: ^Layer_Stats,
	options: Stage_Options,
	allocator := context.allocator,
) -> (
	layer: Staged_Layer,
	err: Mlt_Error,
) {
	geometry := empty_geometry(source, options.tessellate, allocator)
	coords := 0
	it := order_iter(order)
	for f in order_iter_next(&it) {
		coords += layer_source_coord_count(source, f)
	}
	geometry_values_reserve(&geometry, layer_source_feature_count(source), coords, allocator)
	{
		// No column holds values per vertex, so no vertex moves are tracked.
		stager := geometry_stager_tracked(
			geometry_stager_vertex_sorted(geometry_stager_make(&geometry, allocator), options.vertex_sort),
			false,
		)
		defer geometry_stager_destroy(&stager)
		it = order_iter(order)
		for f in order_iter_next(&it) {
			layer_source_push_geometry(source, f, &stager)
			moves := geometry_stager_finish_feature(&stager)
			vertex_moves_destroy(&moves)
		}
	}

	id: Staged_Id
	{
		ids := make([dynamic]Maybe(u64), 0, layer_source_feature_count(source), allocator)
		defer delete(ids)
		it = order_iter(order)
		for f in order_iter_next(&it) {
			append(&ids, layer_source_id(source, f))
		}
		id_stats, _ := &stats.id.?
		id = staged_id_from_optional_with_presence(ids[:], id_stats, allocator)
	}

	property_count := layer_source_property_count(source)
	dict_columns := shared_dict_columns(stats, allocator)
	defer {
		for columns in dict_columns {
			delete(columns)
		}
		delete(dict_columns, allocator)
	}
	properties := make([dynamic]Staged_Property, 0, property_count, allocator)
	// Nothing before this can fail.
	defer if err != nil {
		staged_id_destroy(&id, allocator)
		geometry_values_destroy(&geometry)
		support.destroy_list(&properties, staged_property_destroy, allocator)
	}
	for &prop_analysis, col_idx in stats.properties[:min(len(stats.properties), property_count)] {
		switch role in property_typed_stats_shared_dict(&prop_analysis.stats) {
		case string:
			prop := build_shared_dict(role, dict_columns[col_idx][:], source, order, stats, allocator) or_return
			append(&properties, prop)
		case int:
		case Shared_Dict_Role_None:
			prop, ok := build_scalar_column(
				source,
				order,
				col_idx,
				&prop_analysis,
				options.widen_8bit,
				allocator,
			) or_return
			if ok {
				append(&properties, prop)
			}
		}
	}

	return {
			name = strings.clone(source.name, allocator),
			extent = source.extent,
			id = id,
			geometry = geometry,
			properties = properties,
			allocator = allocator,
		},
		nil
}

// The columns each column's shared dictionary holds, the owner first, and
// none for a column that owns no dictionary.
//
// Returns memory from `allocator`: free each entry, then the slice with
// `delete(list, allocator)`.
@(private = "file", require_results)
shared_dict_columns :: proc(stats: ^Layer_Stats, allocator := context.allocator) -> [][dynamic]int {
	columns := make([][dynamic]int, len(stats.properties), allocator)
	for &c in columns {
		c = make([dynamic]int, allocator)
	}
	for &prop, col_idx in stats.properties {
		switch role in property_typed_stats_shared_dict(&prop.stats) {
		case string:
			append(&columns[col_idx], col_idx)
		case int:
			append(&columns[role], col_idx)
		case Shared_Dict_Role_None:
		}
	}
	return columns
}

// The staged column of `source`'s column `col`, or `ok = false` when no
// feature has a value in it.
//
// Returns memory from `allocator`; free it with `staged_property_destroy`.
@(private = "file")
build_scalar_column :: proc(
	source: ^$S,
	order: ^Order,
	col: int,
	analysis: ^Property_Stats,
	widen_8bit: bool,
	allocator := context.allocator,
) -> (
	prop: Staged_Property,
	ok: bool,
	err: Mlt_Error,
) {
	if _, all_null := analysis.presence.(Presence_All_Null); all_null {
		return
	}
	_, all_present := analysis.presence.(Presence_All_Present)
	name := layer_source_property_name(source, col)

	// Presence is precomputed before sort trials; this pass only gathers values
	// in the selected row order, from `V` widened or narrowed to `D`.
	column :: proc(
		source: ^$S,
		order: ^Order,
		col: int,
		name: string,
		all_present: bool,
		$V, $D: typeid,
		allocator: runtime.Allocator,
	) -> Staged_Property {
		values := make([dynamic]D, 0, layer_source_feature_count(source), allocator)
		presence: [dynamic]bool
		if !all_present {
			presence = make([dynamic]bool, 0, layer_source_feature_count(source), allocator)
		}
		it := order_iter(order)
		for f in order_iter_next(&it) {
			v: V
			present := false
			if value, has_value := layer_source_property(source, f, col); has_value {
				v, present = value.(V)
			}
			if !all_present {
				append(&presence, present)
			} else {
				// The analysis counted this value.
				assert(present, "analysis guarantees present typed values")
			}
			if present {
				when V == D {
					append(&values, v)
				} else {
					append(&values, narrow(D, v))
				}
			}
		}
		if all_present {
			return Staged_Scalar(D){name = strings.clone(name, allocator), values = values}
		}
		return staged_opt_scalar_from_parts(name, presence, values, allocator)
	}

	stats := &analysis.stats
	switch layer_source_property_kinds(source)[col] {
	case .Bool:
		return column(source, order, col, name, all_present, bool, bool, allocator), true, nil
	case .I8:
		if widen_8bit {
			return column(source, order, col, name, all_present, i8, i32, allocator), true, nil
		}
		return column(source, order, col, name, all_present, i8, i8, allocator), true, nil
	case .U8:
		if widen_8bit {
			return column(source, order, col, name, all_present, u8, u32, allocator), true, nil
		}
		return column(source, order, col, name, all_present, u8, u8, allocator), true, nil
	case .I32:
		return column(source, order, col, name, all_present, i32, i32, allocator), true, nil
	case .U32:
		return column(source, order, col, name, all_present, u32, u32, allocator), true, nil
	case .I64:
		// `u32` is tried before `i32` since `values_fit_u32` requires `min >= 0`.
		if property_typed_stats_values_fit_u32(stats) {
			return column(source, order, col, name, all_present, i64, u32, allocator), true, nil
		}
		if property_typed_stats_values_fit_i32(stats) {
			return column(source, order, col, name, all_present, i64, i32, allocator), true, nil
		}
		return column(source, order, col, name, all_present, i64, i64, allocator), true, nil
	case .U64:
		if property_typed_stats_values_fit_u32(stats) {
			return column(source, order, col, name, all_present, u64, u32, allocator), true, nil
		}
		return column(source, order, col, name, all_present, u64, u64, allocator), true, nil
	case .F32:
		return column(source, order, col, name, all_present, f32, f32, allocator), true, nil
	case .F64:
		return column(source, order, col, name, all_present, f64, f64, allocator), true, nil
	case .Str:
		values := make([dynamic]Maybe(string), 0, layer_source_feature_count(source), allocator)
		defer delete(values)
		it := order_iter(order)
		for f in order_iter_next(&it) {
			if s, present := layer_source_text(source, f, col); present {
				append(&values, s)
			} else {
				append(&values, nil)
			}
		}
		if all_present {
			dense := make([]string, len(values), allocator)
			defer delete(dense, allocator)
			for text, i in values {
				s, present := text.?
				// The analysis counted this value.
				assert(present, "analysis guarantees present typed values")
				dense[i] = s
			}
			return staged_property_str(name, dense, allocator) or_return, true, nil
		}
		return staged_property_opt_str(name, values[:], allocator) or_return, true, nil
	}
	return
}

// The string `source` holds at `feature` in column `col`; `ok` is false for a null and for another kind.
// Borrows the source.
@(private = "file")
layer_source_text :: proc(source: ^$S, feature, col: int) -> (text: string, ok: bool) {
	value := layer_source_property(source, feature, col) or_return
	return value.(string)
}

// Narrowing a 64-bit column to 32 bits makes the `FastPFOR` codec (32-bit only) eligible.
//
// Asserts that the value fits `D`, which the analyzed range guarantees.
@(private = "file", require_results)
narrow :: proc($D: typeid, value: $S) -> D where intrinsics.type_is_integer(D) && intrinsics.type_is_integer(S) {
	v, ok := support.try_int_cast(D, value)
	assert(ok, "analyzed range guarantees value fits narrowed type")
	return v
}

// The shared dictionary of the `shared_dict_columns_` columns of `source`,
// whose names all start with `prefix`.
//
// Returns memory from `allocator`; free it with `staged_property_destroy`.
@(private = "file")
build_shared_dict :: proc(
	prefix: string,
	shared_dict_columns_: []int,
	source: ^$S,
	order: ^Order,
	analysis: ^Layer_Stats,
	allocator := context.allocator,
) -> (
	prop: Staged_Property,
	err: Mlt_Error,
) {
	columns := make([]Staged_Shared_Dict_Column, len(shared_dict_columns_), allocator)
	defer {
		for c in columns {
			delete(c.values, allocator)
		}
		delete(columns, allocator)
	}
	for col_idx, i in shared_dict_columns_ {
		name := layer_source_property_name(source, col_idx)
		values := make([]Maybe(string), layer_source_feature_count(source), allocator)
		it := order_iter(order)
		row := 0
		for f in order_iter_next(&it) {
			if s, ok := layer_source_text(source, f, col_idx); ok {
				values[row] = s
			}
			row += 1
		}
		columns[i] = Staged_Shared_Dict_Column {
			suffix   = strings.trim_prefix(name, prefix),
			values   = values,
			presence = analysis.properties[col_idx].presence,
		}
	}
	return staged_shared_dict_make(prefix, columns, allocator)
}
