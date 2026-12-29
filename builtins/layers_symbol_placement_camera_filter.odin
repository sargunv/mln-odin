package mln_builtins

import "base:runtime"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// The part of a symbol layer's filter that reads the camera
// (`mln_style.filter_camera_expression`), which placement evaluates on the
// features of a bucket's symbols, and on the symbols themselves where it
// reads how far they are from the camera, in the view it places in. Layout
// evaluated the rest when it built the bucket.

// Which of a bucket's symbols pass the part of their layers' filter that
// reads the camera. Free it with `camera_filter_pass_destroy`.
@(private)
Camera_Filter_Pass :: union #no_nil {
	// Every symbol passes, or none does: the filter doesn't read the camera, or
	// reads neither the feature nor the symbol where it does.
	bool,
	// Each symbol passes where its feature, or the symbol itself, does.
	^Symbol_Filter, // Owned.
}

// The part of a filter that reads the camera and the feature or the
// symbol. It must not move once made, as features of `layer` point into it:
// it lives in the box `Camera_Filter_Pass` owns.
@(private)
Symbol_Filter :: struct {
	expression:   ^mln_style.Expr, // Borrowed: valid while the bucket lives.
	// The source layer the symbols' features are in, where the filter
	// reads them.
	layer:        Maybe(mln_engine.Tile_Layer), // Owned.
	// Whether the filter reads the symbol (`mln_style.Dependency.Symbol`), so
	// that the symbols of one feature may differ.
	reads_symbol: bool,
	// What the expression evaluates with apart from the feature and the
	// symbol. What it points at is borrowed: valid while the bucket, its
	// placement data and the view live.
	context_:     mln_style.Evaluation_Context `debug:"context"`,
	// The feature last evaluated and whether it passed, where the filter
	// doesn't read the symbol: the symbols of a feature, such as along a
	// line, come one after another.
	last:         Maybe(Symbol_Filter_Last), // Cell: single-thread
	// The box's.
	allocator:    runtime.Allocator,
}

// A feature's index in its source layer, and whether it passed.
@(private)
Symbol_Filter_Last :: struct {
	feature_index: int,
	passed:        bool,
}

// Leaves the box, which its owner frees.
@(private = "file")
symbol_filter_destroy :: proc(self: ^Symbol_Filter) {
	if layer, ok := &self.layer.?; ok {
		mln_engine.tile_layer_destroy(layer)
	}
	self^ = {}
}

@(private)
camera_filter_pass_destroy :: proc(self: ^Camera_Filter_Pass) {
	if filter, ok := self.(^Symbol_Filter); ok && filter != nil {
		allocator := filter.allocator
		symbol_filter_destroy(filter)
		free(filter, allocator)
	}
	self^ = {}
}

@(private = "file", require_results)
eval_bool_or_false :: proc(expression: ^mln_style.Expr, context_: ^mln_style.Evaluation_Context) -> bool {
	return mln_style.expr_eval_bool(expression, context_) or_else false
}

// The pass of `bucket`'s symbols, of `data`'s tile, seen from `view`.
// As in layout, the filter evaluates at the tile's zoom. Borrows its arguments.
// Returns memory from `allocator`; free it with `camera_filter_pass_destroy`.
@(private, require_results)
camera_filter_pass_make :: proc(
	bucket: ^Symbol_Bucket,
	data: ^Bucket_Placement_Data,
	view: ^mln_engine.View,
	allocator := context.allocator,
) -> Camera_Filter_Pass {
	filter := bucket.camera_filter
	if filter == nil {
		return true
	}
	shared_expression := mln_style.filter_camera_expression(&filter.filter)
	if shared_expression == nil {
		return true
	}
	expression := &shared_expression.expr
	tile_id := &data.tile.overscaled_id
	global_state: ^mln_style.Global_State_Map
	if filter.global_state != nil {
		global_state = &filter.global_state.global_state_map
	}
	context_ := mln_style.Evaluation_Context {
		zoom         = f64(tile_id.overscaled_z),
		canonical    = &tile_id.canonical,
		world        = mln_engine.view_world(view),
		global_state = global_state,
		camera       = mln_engine.view_camera_context(view),
	}
	reads_symbol := mln_style.expr_has(expression, .Symbol)
	layer: Maybe(mln_engine.Tile_Layer)
	if mln_style.expr_has(expression, .Feature) {
		// The layout that built the bucket read the layer from this data.
		if data.feature_index == nil {
			return false
		}
		tile_data := mln_engine.query_feature_index_data(data.feature_index)
		if tile_data == nil {
			return false
		}
		name := support.shared_string_text(filter.source_layer)
		found, ok, err := mln_engine.tile_tile_data_layer(tile_data, name, allocator)
		if err != nil || !ok {
			return false
		}
		layer = found
	} else if !reads_symbol {
		return eval_bool_or_false(expression, &context_)
	}
	return new_clone(
		Symbol_Filter {
			expression = expression,
			layer = layer,
			reads_symbol = reads_symbol,
			context_ = context_,
			allocator = allocator,
		},
		allocator,
	)
}

// Whether `symbol`, of the feature at `index` of the source layer, passes,
// placed in `ctx`. A feature that can't be read doesn't.
@(private, require_results)
camera_filter_pass_passes :: proc(
	self: ^Camera_Filter_Pass,
	index: int,
	ctx: ^Placement_Context,
	symbol: ^Symbol_Instance,
) -> bool {
	filter: ^Symbol_Filter
	switch pass in self {
	case bool:
		return pass
	case ^Symbol_Filter:
		filter = pass
	}
	if !filter.reads_symbol {
		if last, ok := filter.last.?; ok && last.feature_index == index {
			return last.passed
		}
	}
	context_ := filter.context_
	context_.distance_from_camera = nil
	if filter.reads_symbol {
		context_.distance_from_camera = placement_context_distance_from_camera(ctx, symbol)
	}
	passes := false
	if layer, ok := &filter.layer.?; ok {
		feature, err := mln_engine.tile_layer_feature(layer, index, filter.allocator)
		defer mln_engine.tile_data_feature_destroy(&feature)
		if err == nil {
			context_.feature = &feature.geometry_tile_feature
			passes = eval_bool_or_false(filter.expression, &context_)
		}
	} else {
		passes = eval_bool_or_false(filter.expression, &context_)
	}
	if !filter.reads_symbol {
		filter.last = Symbol_Filter_Last{index, passes}
	}
	return passes
}
