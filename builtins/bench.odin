package mln_builtins

// feature: bench
@(require) import mln_engine "mln:engine"
// feature: bench
@(require) import mln_style "mln:style"
// feature: bench
@(require) import "mln:support"

// Entry points to the built-in layer types' stages, as procs over data, for the
// benchmarks (tools/bench) to measure, beside the engine's (engine/bench.odin).
// Built only with the `bench` feature; they aren't API.

when FEATURE_BENCH {
	// The symbols of laid-out tiles in a view, as a renderer finds which to
	// show: the buckets its symbol layers place and draw, each tile's matrices
	// for the view, and the view's update.
	//
	// Make one with `symbol_view_make`; free it with `symbol_view_destroy`, on
	// the thread that made it, which holds its buckets.
	Symbol_View :: struct {
		update:    ^mln_engine.Update_Parameters, // Strong.
		// Those that lead a bucket, as placement gets them.
		placing:   mln_engine.Placing_Layers, // Owned.
		// The participant that places them.
		placement: Symbol_Placement, // Owned.
		// The keys of the buckets `mln_engine.Held_Buckets` holds for the view.
		held:      [dynamic]mln_engine.Bucket_Key, // Owned.
	}

	// Lets go of the buckets held for the view too.
	symbol_view_destroy :: proc(self: ^Symbol_View) {
		for &key in self.held {
			mln_engine.held_buckets_release(&key)
		}
		support.arc_release(self.update)
		mln_engine.placing_layers_destroy(&self.placing)
		symbol_placement_destroy(&self.placement)
		delete(self.held)
		self^ = {}
	}

	// The view that `update` shows of `tiles`, laid out by the visible symbol
	// layers on `source` in `update`'s style. Fails for a layer the renderer
	// has no type for.
	//
	// The harness makes the update, since its fields are what a renderer
	// takes from a map: a comparison builds this module against libraries
	// whose updates have other fields.
	//
	// Takes ownership of `update` on every path; `tiles` are borrowed for the
	// call. Returns memory from `allocator`; free it with
	// `symbol_view_destroy`. The error lives in temp memory.
	symbol_view_make :: proc(
		source: string,
		tiles: []^mln_engine.Laid_Out,
		update: mln_engine.Update_Parameters,
		allocator := context.allocator,
	) -> (
		view: Symbol_View,
		err: mln_style.Error,
	) {
		update := update
		ids := make([dynamic]mln_engine.Overscaled_Tile_ID, 0, len(tiles), context.temp_allocator)
		for laid_out in tiles {
			append(&ids, laid_out.id)
		}
		render_tiles := mln_engine.render_tiles(ids[:], &update.view, allocator)
		defer {
			support.destroy_all(render_tiles[:], mln_engine.render_tile_destroy)
			delete(render_tiles, allocator)
		}

		parameters := mln_style.property_evaluation_parameters_make(mln_engine.view_zoom(&update.view))
		defer mln_style.property_evaluation_parameters_destroy(&parameters)
		layers := make([dynamic]Symbol_Layer, allocator)
		held := make([dynamic]mln_engine.Bucket_Key, allocator)
		style_layers := mln_style.style_layers(&update.style.style)
		for layer in mln_style.style_layers_next(&style_layers) {
			layer_style := layer.style
			base := mln_style.erased_layer_style_base(layer_style)
			if base.source != source ||
			   base.visibility == .None ||
			   mln_style.erased_layer_style_type_name(layer_style) != "symbol" {
				continue
			}
			style := mln_style.layer_style_recover(mln_style.Symbol, layer_style)
			if style == nil {
				err = mln_style.error_invalid_argumentf("no render layer for %s", mln_style.layer_id(layer))
				// The buckets that `held` names stay the thread's, which frees
				// them when it ends.
				delete(held)
				support.destroy_list(&layers, symbol_layer_destroy)
				mln_engine.update_parameters_destroy(&update)
				return {}, err
			}
			// As the participant collects the layer's tiles' buckets.
			values := mln_engine.bench_evaluate(&render_symbol_layer_type, style, &parameters, allocator)
			defer support.arc_release(values)
			text_translate, icon_translate := symbol_translates(values)
			symbol_layer := symbol_layer_make(len(layers), support.arc_clone(values.style), allocator)
			buckets := mln_engine.held_buckets_take()
			for laid_out, i in tiles {
				tile := &render_tiles[i]
				key := mln_engine.held_buckets_hold(
					&buckets,
					Symbol_Bucket,
					laid_out,
					mln_style.layer_id(layer),
					tile,
				) or_continue
				append(&held, key)
				bucket := mln_engine.laid_buckets_get(&buckets.laid_buckets, Symbol_Bucket, &key)
				if bucket == nil {
					continue
				}
				placed_tile := mln_engine.placed_tile_make(tile)
				symbol_layer_add_bucket(
					&symbol_layer,
					values,
					&placed_tile,
					key,
					bucket,
					laid_out.result.feature_index,
					text_translate,
					icon_translate,
				)
			}
			mln_engine.held_buckets_restore(buckets)
			if !symbol_layer_is_empty(&symbol_layer) {
				append(&layers, symbol_layer)
			} else {
				symbol_layer_destroy(&symbol_layer)
			}
		}

		placing := make([dynamic]mln_engine.Bench_Placing_Layers_Layer, 0, len(layers), context.temp_allocator)
		defer for layer in placing {
			mln_style.erased_layer_style_release(layer.style)
		}
		for &layer in layers {
			if symbol_layer_places(&layer) {
				key, style := symbol_layer_placing(&layer)
				append(&placing, mln_engine.Bench_Placing_Layers_Layer{key = key, style = style})
			}
		}
		placing_layers := mln_engine.bench_placing_layers(placing[:], &update, allocator)
		placement := symbol_placement_with_layers(layers, allocator)
		view = {
			update    = support.arc_create(update, mln_engine.update_parameters_destroy, allocator),
			placing   = placing_layers,
			placement = placement,
			held      = held,
		}
		return view, nil
	}

	// Adds the view's symbol buckets to `index`, as a renderer does before it
	// places them: each symbol takes the id of the same symbol in a tile of
	// another zoom that `index` holds, or a new one, and `index` drops the
	// buckets of each layer that the view no longer has. Returns how many
	// layers added a bucket.
	symbol_view_index :: proc(self: ^Symbol_View, index: ^Symbol_Index) -> int {
		buckets := mln_engine.held_buckets_take()
		added := symbol_placement_index_with(
			&self.placement,
			&index.cross_tile_index,
			&self.update.view,
			&buckets.laid_buckets,
		)
		mln_engine.held_buckets_restore(buckets)
		return added
	}

	// Places the view's symbols, topmost layer first, each where it collides
	// with none placed before it, after a placement that showed none: what a
	// renderer does when the view changes. Returns how many symbols it shows.
	// Their ids come from `symbol_view_index`: a symbol without one shows
	// nowhere.
	@(require_results)
	symbol_view_place :: proc(self: ^Symbol_View) -> int {
		buckets := mln_engine.held_buckets_take()
		placement := &self.placement
		symbol_placement_prepare_alone(placement, self.placing.layers[:], &buckets.laid_buckets)
		mln_engine.bench_place_alone(&symbol_placement_type, placement, &self.placing, self.update, &buckets)
		mln_engine.held_buckets_restore(buckets)
		return symbol_placement_shown(placement)
	}

	// The renderer's cross-tile symbol index: the symbols of the tiles that it
	// shows, by layer, with the ids that keep a symbol the same across tiles of
	// different zooms.
	//
	// Make one with `symbol_index_default`; free it with
	// `symbol_index_destroy`.
	Symbol_Index :: struct {
		cross_tile_index: Cross_Tile_Symbol_Index, // Owned.
	}

	// An index of no layer. Returns memory from `allocator`; free it with
	// `symbol_index_destroy`.
	@(require_results)
	symbol_index_default :: proc(allocator := context.allocator) -> Symbol_Index {
		return {cross_tile_index = cross_tile_symbol_index_default(allocator)}
	}

	symbol_index_destroy :: proc(self: ^Symbol_Index) {
		cross_tile_symbol_index_destroy(&self.cross_tile_index)
	}
}
