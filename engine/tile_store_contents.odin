package mln_engine

import "base:runtime"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// What a tile draws and answers queries with: its contents, built from one
// load of its data. A tile keeps showing its contents while newer data or
// work is pending, and the contents keep what they were built from (the
// tile data, the resolved glyphs and images, and the leases on their atlas
// bins), so queries and feature state read what is drawn.

// A layout's buckets, each once, and the bucket of each layer it laid out,
// with the values it laid the layer out with. The layers of a layout group
// share their bucket. A frame finds a layer by its id once
// (`layers`), and then by where it is (`layout_buckets_laid`).
//
// Make one with `layout_buckets_with_capacity`; free it with
// `layout_buckets_destroy`.
@(private)
Layout_Buckets :: struct {
	buckets:   [dynamic]^Erased_Bucket, // Owned, with the buckets.
	laid:      [dynamic]Laid_Layer, // Owned.
	// Where each layer is in `laid`, by its id.
	layers:    map[string]int, // Owned, with the ids.
	allocator: runtime.Allocator,
}

// A layer a layout laid out: the index of its bucket, and its values.
@(private)
Laid_Layer :: struct {
	bucket: int,
	layer:  ^Erased_Evaluated_Layer, // Strong.
	// The layer's id, its key in `Layout_Buckets.layers`.
	id:     string, // Borrowed: valid while the `Layout_Buckets` lives.
}

// Releases the values.
@(private)
laid_layer_destroy :: proc(self: ^Laid_Layer) {
	erased_evaluated_layer_release(self.layer)
	self^ = {}
}

// Destroys the buckets, the layers' values and their ids. It runs on the
// workers (`release`).
@(private)
layout_buckets_destroy :: proc(self: ^Layout_Buckets) {
	for bucket in self.buckets {
		erased_bucket_destroy(bucket)
	}
	delete(self.buckets)
	support.destroy_list(&self.laid, laid_layer_destroy)
	for id in self.layers {
		delete(id, self.allocator)
	}
	delete(self.layers)
	self^ = {}
}

// A layout's buckets with room for `layers` layers' values. Returns memory from
// `allocator`; free it with `layout_buckets_destroy`.
@(private, require_results)
layout_buckets_with_capacity :: proc(layers: int, allocator := context.allocator) -> Layout_Buckets {
	return {
		buckets = make([dynamic]^Erased_Bucket, allocator),
		laid = make([dynamic]Laid_Layer, 0, layers, allocator),
		layers = make(map[string]int, allocator),
		allocator = allocator,
	}
}

// A layer that `layout_buckets_add` adds a bucket for: its id, and the values it
// was laid out with.
@(private)
Layout_Buckets_Add_Layer :: struct {
	id:    string, // Borrowed: valid during the call, which copies it.
	layer: ^Erased_Evaluated_Layer, // Borrowed: valid during the call, which retains it.
}

// Adds `bucket`, the bucket of `layers`, for those of them that have
// none yet. Drops it if they all have one. Takes ownership of `bucket`, but
// copies the ids and retains the values of the layers it adds.
@(private)
layout_buckets_add :: proc(self: ^Layout_Buckets, bucket: ^Erased_Bucket, layers: []Layout_Buckets_Add_Layer) {
	index := len(self.buckets)
	used := false
	for layer in layers {
		if layer.id in self.layers {
			continue
		}
		used = true
		id := strings.clone(layer.id, self.allocator)
		append(&self.laid, Laid_Layer{bucket = index, layer = erased_evaluated_layer_retain(layer.layer), id = id})
		self.layers[id] = len(self.laid) - 1
	}
	if used {
		append(&self.buckets, bucket)
	} else {
		erased_bucket_destroy(bucket)
	}
}

// Widens the known vertex heights of each source layer from its layout, without
// opening other layers of the tile.
@(private)
layout_buckets_observe_heights :: proc(self: ^Layout_Buckets, source: ^Source_Info) {
	for &laid in self.laid {
		range := erased_bucket_height_range(self.buckets[laid.bucket]).? or_continue
		name := mln_style.erased_layer_style_base(erased_evaluated_layer_style(laid.layer)).source_layer
		bounds := source_info_height_range(source, name)
		bounds.min = support.min_num(bounds.min, range.min)
		bounds.max = support.max_num(bounds.max, range.max)
	}
}

// Gives each dynamic bucket the resources of its draw resources, which
// `hold` makes for the bucket's layer type.
@(private)
layout_buckets_hold_resources :: proc(
	self: ^Layout_Buckets,
	hold: proc(layer_type: ^Dynamic_Layer_Type, resources: []Draw_Resource_Ref, data: $D) -> Held_Resources,
	data: D,
) {
	for &laid in self.laid {
		bucket := dynamic_bucket(self.buckets[laid.bucket])
		if bucket == nil {
			continue
		}
		if len(bucket.draw_resources) == 0 || !held_resources_is_empty(&bucket.held) {
			continue
		}
		layer := dynamic_evaluated_layer_recover_ref(laid.layer)
		if layer == nil {
			continue
		}
		held := hold(layer.layer_type, bucket.draw_resources[:], data)
		held_resources_destroy(&bucket.held)
		bucket.held = held
	}
}

// Calls `retry` for each dynamic bucket's held draw resources, which are
// borrowed for the call.
@(private)
layout_buckets_retry_resources :: proc(self: ^Layout_Buckets, retry: proc(held: ^Held_Resources, data: $D), data: D) {
	for erased in self.buckets {
		if bucket := dynamic_bucket(erased); bucket != nil && !held_resources_is_empty(&bucket.held) {
			retry(&bucket.held, data)
		}
	}
}

// Takes every dynamic bucket's held draw resources so that the render thread
// lets go of them before the workers free the buckets. The caller owns the
// strong references. Returns memory from `allocator`.
@(private)
layout_buckets_take_held_resources :: proc(
	self: ^Layout_Buckets,
	allocator := context.allocator,
) -> [dynamic]^Layer_Resource {
	held := make([dynamic]^Layer_Resource, allocator)
	for erased in self.buckets {
		if bucket := dynamic_bucket(erased); bucket != nil {
			append(&held, ..bucket.held[:])
			clear(&bucket.held)
		}
	}
	return held
}

// Whether every file that the dynamic buckets draw with has loaded or
// failed.
@(private)
layout_buckets_resources_settled :: proc(self: ^Layout_Buckets) -> bool {
	for erased in self.buckets {
		if bucket := dynamic_bucket(erased); bucket != nil && !held_resources_are_settled(&bucket.held) {
			return false
		}
	}
	return true
}

// Frees the room for the values of layers that weren't laid out.
@(private)
layout_buckets_shrink_to_fit :: proc(self: ^Layout_Buckets) {
	shrink(&self.laid)
}

// The bucket of the layer `layer_id`. Borrowed: valid while `self` is unchanged.
@(private)
layout_buckets_get :: #force_inline proc(
	self: ^Layout_Buckets,
	layer_id: string,
) -> (
	bucket: Erased_Layer_Bucket,
	ok: bool,
) {
	index := self.layers[layer_id] or_return
	return layout_buckets_laid(self, index)
}

// The bucket of the layer at `index` among those laid out, which
// `layers` gave. Borrowed: valid while `self` is unchanged.
@(private)
layout_buckets_laid :: #force_inline proc(
	self: ^Layout_Buckets,
	index: int,
) -> (
	bucket: Erased_Layer_Bucket,
	ok: bool,
) {
	if index < 0 || index >= len(self.laid) {
		return {}, false
	}
	return layout_buckets_layer_bucket(self, &self.laid[index]), true
}

@(private)
layout_buckets_layer_bucket :: proc(self: ^Layout_Buckets, laid: ^Laid_Layer) -> Erased_Layer_Bucket {
	return {bucket = self.buckets[laid.bucket], bucket_index = laid.bucket, layer = laid.layer}
}

when ODIN_TEST || FEATURE_BENCH {
	// The number of layers laid out.
	@(private, require_results)
	layout_buckets_len :: proc(self: ^Layout_Buckets) -> int {
		return len(self.layers)
	}
}

when ODIN_TEST {
	@(private, require_results)
	layout_buckets_contains_key :: proc(self: ^Layout_Buckets, layer_id: string) -> bool {
		return layer_id in self.layers
	}

}

// The bucket at `index`, as `Erased_Layer_Bucket.bucket_index` gives it; nil
// past the last. Borrowed: valid while `self` lives.
@(private)
layout_buckets_bucket :: proc(self: ^Layout_Buckets, index: int) -> ^Erased_Bucket {
	return self.buckets[index] if index >= 0 && index < len(self.buckets) else nil
}

// A layout: each layer's bucket, and the feature index. Free it with
// `layout_result_destroy`. Crosses threads.
@(private)
Layout_Result :: struct {
	layer_render_data: Layout_Buckets, // Owned.
	feature_index:     ^Query_Feature_Index, // Strong.
}

// Destroys the buckets, then releases the index.
@(private)
layout_result_destroy :: proc(self: ^Layout_Result) {
	layout_buckets_destroy(&self.layer_render_data)
	support.arc_release(self.feature_index)
	self^ = {}
}

// The bucket of `layer_impl`'s layer, if it was laid out as a layer
// of the same type. A tile shows its contents until a relayout for a
// changed layer arrives, so a layer that changed type meanwhile finds
// nothing. Borrowed: valid while `self` is unchanged.
@(private)
layout_result_layer_bucket :: #force_inline proc(
	self: ^Layout_Result,
	layer_impl: ^mln_style.Erased_Layer_Style,
) -> (
	bucket: Erased_Layer_Bucket,
	ok: bool,
) {
	result := layout_buckets_get(&self.layer_render_data, mln_style.erased_layer_style_base(layer_impl).id) or_return
	laid_type := mln_style.erased_layer_style_type_name(erased_evaluated_layer_style(result.layer))
	if laid_type != mln_style.erased_layer_style_type_name(layer_impl) {
		return {}, false
	}
	return result, true
}

// Brings the buckets' feature state to `states`, for the features of
// the data they were built from. Returns the ids of the buckets whose
// vertex data changed, in memory from `allocator`.
@(private)
layout_result_set_feature_state :: proc(
	self: ^Layout_Result,
	states: ^Layer_Feature_States,
	allocator := context.allocator,
) -> []Simple_Identity {
	changed := make([dynamic]Simple_Identity, allocator)
	layers := query_feature_index_data(self.feature_index)
	if layers == nil {
		return changed[:]
	}
	if len(states) == 0 {
		return changed[:]
	}
	for &laid in self.layer_render_data.laid {
		source_layer_id := mln_style.erased_layer_style_base(erased_evaluated_layer_style(laid.layer)).source_layer
		// The worker got the layer from the same data.
		source_layer, ok, err := tile_tile_data_layer(layers, source_layer_id, self.layer_render_data.allocator)
		if err != nil || !ok {
			continue
		}
		defer tile_layer_destroy(&source_layer)
		feature_states := (&states[source_layer_id]) or_continue
		if len(feature_states) == 0 {
			continue
		}
		bucket := self.layer_render_data.buckets[laid.bucket]
		if erased_bucket_set_feature_state(bucket, feature_states, &source_layer, laid.id) {
			append(&changed, erased_bucket_id(bucket))
		}
	}
	return changed[:]
}

// The atlas pages a layout draws its glyphs and images from. Destroying it
// gives their bins back.
//
// A strong reference to one is made by `support.arc_create(atlases,
// tile_atlases_destroy, allocator)`.
@(private)
Tile_Atlases :: struct {
	using arc:          support.Arc,
	glyphs:             Atlas_Lease, // Owned.
	images:             Atlas_Lease, // Owned.
	// Where the layout's patterns are, which drawing them and feature state
	// read. The map and what it holds come from `contents_allocator`.
	pattern_positions:  Image_Positions, // Owned.
	contents_allocator: runtime.Allocator,
}

// Gives the leases' bins back, glyphs first, and frees the positions. Runs on
// the render thread.
@(private)
tile_atlases_destroy :: proc(self: ^Tile_Atlases) {
	atlas_lease_destroy(&self.glyphs)
	atlas_lease_destroy(&self.images)
	image_positions_destroy(&self.pattern_positions)
}

// What a tile's dependencies resolved to, with the leases on the atlas
// bins their positions name. `atlases` is nil for a layout that waited
// for nothing.
//
// Make one with `answer_default`; free it with `answer_destroy`.
@(private)
Answer :: struct {
	resolved:               ^Resolved, // Strong.
	atlases:                ^Tile_Atlases, // Strong. May be nil.
	// The glyph ranges it lacked glyphs of because they failed to load.
	failed_glyphs:          Glyph_Ranges, // Owned.
	// The layout resources it lacked because they failed to load or decode.
	failed_layer_resources: mln_style.Sorted_Set(Layout_Resource_Key), // Owned.
	// Keeps resolved layout resources alive while the tile's layout runs and
	// while the installed tile is shown, so sibling tiles share the cached
	// decode without re-fetching.
	held_layer_resources:   mln_style.Sorted_Map(Layout_Resource_Key, ^Layer_Resource), // Owned; each value Strong.
	// Whether its glyphs and images together fit no atlas page: a later layout
	// with fewer dependencies packs its own instead of taking these as missing.
	atlas_overflowed:       bool,
	// Whether it has a sprite of a plugin at a lower scale than it asked for, or
	// none, because the plugin failed: a later layout tries again.
	failed_sprite:          bool,
}

// An answer that resolved nothing, with a `Resolved` of its own. Returns memory
// from `allocator`; free it with `answer_destroy`.
@(private)
answer_default :: proc(allocator := context.allocator) -> Answer {
	return {
		resolved = support.arc_create(resolved_default(allocator), resolved_destroy, allocator),
		failed_glyphs = glyph_ranges_default(allocator),
		failed_layer_resources = failed_layer_resources_make(allocator),
		held_layer_resources = held_layer_resources_make(allocator),
	}
}

// Shares what was resolved, the atlases and the held resources, and copies the
// rest. Returns memory from `allocator`; free it with `answer_destroy`.
@(private)
answer_clone :: proc(self: ^Answer, allocator := context.allocator) -> Answer {
	return {
		resolved = support.arc_clone(self.resolved),
		atlases = support.arc_clone(self.atlases),
		failed_glyphs = mln_style.sorted_set_clone(&self.failed_glyphs, glyph_ranges_range_clone, allocator),
		failed_layer_resources = mln_style.sorted_set_clone(
			&self.failed_layer_resources,
			layout_resource_key_clone,
			allocator,
		),
		held_layer_resources = mln_style.sorted_map_clone(
			&self.held_layer_resources,
			layout_resource_key_clone,
			proc(resource: ^^Layer_Resource, _: runtime.Allocator) -> ^Layer_Resource {
				return support.arc_clone(resource^)
			},
			allocator,
		),
		atlas_overflowed = self.atlas_overflowed,
		failed_sprite = self.failed_sprite,
	}
}

// Destroys the fields in order.
@(private)
answer_destroy :: proc(self: ^Answer) {
	support.arc_release(self.resolved)
	support.arc_release(self.atlases)
	mln_style.sorted_set_destroy(&self.failed_glyphs)
	mln_style.sorted_set_destroy(&self.failed_layer_resources)
	mln_style.sorted_map_destroy(&self.held_layer_resources)
	self^ = {}
}

// An empty set, which owns its keys. Returns memory from `allocator`.
@(private = "file", require_results)
failed_layer_resources_make :: proc(allocator: runtime.Allocator) -> mln_style.Sorted_Set(Layout_Resource_Key) {
	return mln_style.sorted_set_make(Layout_Resource_Key, proc(key: ^Layout_Resource_Key) {
			layout_resource_key_destroy(key)
		}, layout_resource_key_cmp, allocator)
}

// An empty map, which owns its keys and a strong reference to each value.
// Returns memory from `allocator`.
@(private = "file", require_results)
held_layer_resources_make :: proc(
	allocator: runtime.Allocator,
) -> mln_style.Sorted_Map(Layout_Resource_Key, ^Layer_Resource) {
	return mln_style.sorted_map_make(Layout_Resource_Key, ^Layer_Resource, proc(key: ^Layout_Resource_Key) {
			layout_resource_key_destroy(key)
		}, proc(resource: ^^Layer_Resource) {
			support.arc_release(resource^)
			resource^ = nil
		}, layout_resource_key_cmp, allocator)
}

// The texts of `font_stack` and `key` in `shaping`, which adds empty ones if it
// has none. Borrowed: valid until `shaping` changes.
@(private = "file")
kept_texts :: proc(
	shaping: ^Shape_Results,
	font_stack: ^Font_Stack,
	key: Shape_Requests_Key,
	allocator: runtime.Allocator,
) -> ^Shape_Results_Texts {
	stack, has_stack := mln_style.sorted_map_get(shaping, font_stack^)
	if !has_stack {
		_, _ = mln_style.sorted_map_insert(
			shaping,
			font_stack_clone(font_stack, allocator),
			shape_results_stack_default(allocator),
		)
		stack, _ = mln_style.sorted_map_get(shaping, font_stack^)
	}
	texts, has_texts := mln_style.sorted_map_get(stack, key)
	if !has_texts {
		key_ := key
		_, _ = mln_style.sorted_map_insert(
			stack,
			shape_requests_key_clone(&key_, allocator),
			shape_results_texts_default(allocator),
		)
		texts, _ = mln_style.sorted_map_get(stack, key)
	}
	return texts
}

// Copies where `positions` has the glyph `id` of `font_stack` to `kept`: at each
// scale of `scales` that it has, for a color glyph.
@(private = "file")
keep_glyph :: proc(
	kept, positions: ^Glyph_Positions,
	font_stack: Font_Stack_Hash,
	id: Glyph_ID,
	scales: u8,
	allocator: runtime.Allocator,
) {
	stack := glyph_positions_for_stack(positions, font_stack)
	if stack.glyphs != nil {
		if position, found := mln_style.sorted_map_get(stack.glyphs, id); found {
			kept_stack, has_stack := mln_style.sorted_map_get(&kept.glyphs, font_stack)
			if !has_stack {
				kept_stack = mln_style.entry_or_insert(
					mln_style.sorted_map_entry(&kept.glyphs, font_stack),
					glyph_positions_stack_default(allocator),
				)
			}
			mln_style.sorted_map_insert(kept_stack, id, position^)
			return
		}
	}
	if stack.color == nil {
		return
	}
	it := color_scales(scales)
	for scale in color_scales_next(&it) {
		key := Color_Glyph_Key{id, scale}
		position := mln_style.sorted_map_get(stack.color, key) or_continue
		kept_stack, has_stack := mln_style.sorted_map_get(&kept.color, font_stack)
		if !has_stack {
			kept_stack = mln_style.entry_or_insert(
				mln_style.sorted_map_entry(&kept.color, font_stack),
				color_glyph_positions_stack_default(allocator),
			)
		}
		mln_style.sorted_map_insert(kept_stack, key, position^)
	}
}

// Whether `kept` has what the bin is for.
@(private = "file")
keep_bin :: proc(bin_use: ^Bin_Use, kept: ^Resolved) -> bool {
	switch use in bin_use {
	case Bin_Use_Glyph:
		if use.scale == 0 {
			positions := mln_style.sorted_map_get(&kept.glyphs.glyphs, use.font_stack) or_return
			return mln_style.sorted_map_contains_key(positions, use.glyph_id)
		}
		positions := mln_style.sorted_map_get(&kept.glyphs.color, use.font_stack) or_return
		return mln_style.sorted_map_contains_key(positions, Color_Glyph_Key{use.glyph_id, use.scale})
	case Bin_Use_Image:
		switch use.image_type {
		case .Icon:
			return use.image_id in kept.icons
		case .Pattern:
			return use.image_id in kept.patterns
		}
	case Bin_Use_Dummy:
		return true
	}
	return false
}

// Adds copies of the images of `positions` that `deps` use as `kind` to
// `images`, which is from `allocator`.
@(private = "file")
images_of :: proc(
	images, positions: ^Image_Positions,
	deps: ^Dependencies,
	kind: Image_Store_Image_Type,
	allocator: runtime.Allocator,
) {
	for id, &position in positions {
		want := deps.images[id]
		if want.icon && kind == .Icon || want.pattern && kind == .Pattern {
			images[strings.clone(id, allocator)] = image_position_clone(&position, allocator)
		}
	}
}

@(private = "file")
glyph_count :: proc(positions: ^Glyph_Positions) -> int {
	count := 0
	for &stack in mln_style.sorted_map_values(&positions.glyphs) {
		count += mln_style.sorted_map_len(&stack)
	}
	for &stack in mln_style.sorted_map_values(&positions.color) {
		count += mln_style.sorted_map_len(&stack)
	}
	return count
}

@(private = "file")
shaping_count :: proc(shaping: ^Shape_Results) -> int {
	count := 0
	for &types in mln_style.sorted_map_values(shaping) {
		for &texts in mln_style.sorted_map_values(&types) {
			count += mln_style.sorted_map_len(&texts)
		}
	}
	return count
}

// This answer cut down to what `deps` use: the positions and missing images
// they name, with leases on only those bins of the same pages. `ok` is false if
// it holds nothing else. Returns memory from `allocator`; free it with
// `answer_destroy`.
@(private)
answer_trimmed :: proc(
	self: ^Answer,
	deps: ^Dependencies,
	atlas: ^Dynamic_Texture_Atlas,
	allocator := context.allocator,
) -> (
	answer: Answer,
	ok: bool,
) {
	resolved := self.resolved
	atlases := self.atlases
	if atlases == nil {
		return {}, false
	}

	// What this answer keeps of `resolved`.
	kept := resolved_default(allocator)
	defer resolved_destroy(&kept)
	for stack, i in deps.glyphs.glyphs.keys {
		ids := &deps.glyphs.glyphs.values[i].ids
		for id, k in ids.keys {
			keep_glyph(&kept.glyphs, &resolved.glyphs, stack, id, ids.values[k], allocator)
		}
	}
	stacks := mln_style.sorted_map_iter(&deps.glyphs.shapes)
	for key, types in mln_style.sorted_map_iter_next(&stacks) {
		font_stack := key
		stack := font_stack_hash(&font_stack)
		shaped_stack := mln_style.sorted_map_get(&resolved.shaping, font_stack) or_continue
		faces := mln_style.sorted_map_iter(types)
		for face, texts in mln_style.sorted_map_iter_next(&faces) {
			shaped_texts := mln_style.sorted_map_get(shaped_stack, face) or_continue
			for &text, i in texts.keys {
				result := mln_style.sorted_map_get(shaped_texts, text) or_continue
				_, _ = mln_style.sorted_map_insert(
					kept_texts(&kept.shaping, &font_stack, face, allocator),
					dynamic_rune_clone(&text, allocator),
					support.arc_clone(result^),
				)
				for k := 0;; k += 1 {
					request := raster_demand_request(&texts.values[i], k) or_break
					painted := palette_indices_stack(request.palette, stack)
					for glyph in result^.glyphs {
						keep_glyph(&kept.glyphs, &resolved.glyphs, painted, glyph.id, request.scales, allocator)
					}
				}
			}
		}
	}
	images_of(&kept.icons, &resolved.icons, deps, .Icon, allocator)
	images_of(&kept.patterns, &resolved.patterns, deps, .Pattern, allocator)
	for id in mln_style.sorted_set_iter(&resolved.missing_images) {
		if id in deps.images {
			mln_style.sorted_set_insert(&kept.missing_images, strings.clone(id, allocator))
		}
	}
	resources := mln_style.sorted_map_iter(&resolved.layer_resources)
	for key, resource in mln_style.sorted_map_iter_next(&resources) {
		if mln_style.sorted_set_contains(&deps.layer_resources, key) {
			key := key
			_, _ = mln_style.sorted_map_insert(
				&kept.layer_resources,
				layout_resource_key_clone(&key, allocator),
				support.arc_clone(resource^),
			)
		}
	}
	failed_layer_resources := failed_layer_resources_make(allocator)
	defer mln_style.sorted_set_destroy(&failed_layer_resources)
	for &key in mln_style.sorted_set_iter(&self.failed_layer_resources) {
		if mln_style.sorted_set_contains(&deps.layer_resources, key) {
			mln_style.sorted_set_insert(&failed_layer_resources, layout_resource_key_clone(&key, allocator))
		}
	}
	held_layer_resources := held_layer_resources_make(allocator)
	defer mln_style.sorted_map_destroy(&held_layer_resources)
	held := mln_style.sorted_map_iter(&self.held_layer_resources)
	for key, resource in mln_style.sorted_map_iter_next(&held) {
		if mln_style.sorted_set_contains(&deps.layer_resources, key) {
			key := key
			_, _ = mln_style.sorted_map_insert(
				&held_layer_resources,
				layout_resource_key_clone(&key, allocator),
				support.arc_clone(resource^),
			)
		}
	}

	if glyph_count(&kept.glyphs) == glyph_count(&resolved.glyphs) &&
	   shaping_count(&kept.shaping) == shaping_count(&resolved.shaping) &&
	   len(kept.icons) == len(resolved.icons) &&
	   len(kept.patterns) == len(resolved.patterns) &&
	   mln_style.sorted_set_len(&kept.missing_images) == mln_style.sorted_set_len(&resolved.missing_images) &&
	   mln_style.sorted_map_len(&kept.layer_resources) == mln_style.sorted_map_len(&resolved.layer_resources) {
		return {}, false
	}

	glyph_lease := dynamic_texture_atlas_retain(atlas, &atlases.glyphs, keep_bin, &kept, allocator)
	image_lease := dynamic_texture_atlas_retain(atlas, &atlases.images, keep_bin, &kept, allocator)
	pattern_positions := make(Image_Positions, len(kept.patterns), allocator)
	for id, &position in kept.patterns {
		pattern_positions[strings.clone(id, allocator)] = image_position_clone(&position, allocator)
	}
	answer = {
		resolved               = support.arc_create(kept, resolved_destroy, allocator),
		atlases                = support.arc_create(
			Tile_Atlases {
				glyphs = glyph_lease,
				images = image_lease,
				pattern_positions = pattern_positions,
				contents_allocator = allocator,
			},
			tile_atlases_destroy,
			allocator,
		),
		failed_glyphs          = mln_style.sorted_set_clone(&self.failed_glyphs, glyph_ranges_range_clone, allocator),
		failed_layer_resources = failed_layer_resources,
		held_layer_resources   = held_layer_resources,
		atlas_overflowed       = self.atlas_overflowed,
		failed_sprite          = self.failed_sprite,
	}
	kept = {}
	failed_layer_resources = {}
	held_layer_resources = {}
	return answer, true
}

// What a geometry tile draws: a layout of one load of its data. Free it with
// `geometry_contents_destroy`, or in a `Contents`, which holds it in a box from
// `allocator`, with `contents_destroy` or `release`.
@(private)
Geometry_Contents :: struct {
	// The buckets, and the feature index, which holds the data the layout
	// was built from.
	result:          Layout_Result, // Owned.
	// What its glyphs and images resolved to, with the leases on their bins.
	answer:          Answer, // Owned.
	// What the layout used and asked for.
	deps:            ^Dependencies, // Strong.
	textures:        Tile_Atlas_Textures, // Owned.
	// The geometry the buckets' uploads moved into the context's stores.
	bucket_geometry: Bucket_Geometry, // Owned.
	// Whether a layer's new values asked for a layout, which these contents'
	// buckets couldn't repaint to (`contents_layer_properties_updated`): it asks
	// once.
	relayout_asked:  bool,
	// What the layers' values were last applied to these contents as, while the
	// tile wasn't held for a fade: a frame with the same values doesn't go
	// through every layer of the source again.
	synced_style:    Maybe(Synced_Style),
	// The allocator of `deps`, `textures`, `bucket_geometry` and of the box a
	// `Contents` holds.
	allocator:       runtime.Allocator,
}

// The layers' values that a tile's contents have.
@(private)
Synced_Style :: struct {
	version: u64, // `Source_Tiles.evaluated_version`.
	// Whether any layer draws the tile.
	draws:   bool,
}

// Where a tile's buckets write their values again, when a layer's values change
// (`Paint_Binders_Type.repaint`). Built on the caller's stack.
@(private)
Repaint_Place :: struct {
	tile:       ^Data_Tile_ID, // Borrowed: valid during the call it is passed to.
	world:      ^mln_style.World_Mapping, // Borrowed: valid during the call it is passed to.
	// The source's feature states.
	states:     ^Layer_Feature_States, // Borrowed: valid during the call it is passed to.
	transforms: ^Source_Transforms, // Borrowed: valid during the call it is passed to.
}

// What a layer's new values did to a tile's contents
// (`contents_layer_properties_updated`).
@(private)
Layer_Update :: struct {
	// Whether the tile draws the layer.
	draws:    bool,
	// The bucket whose paint values took the frame of a transition.
	animated: Maybe(Simple_Identity),
	// Whether the tile needs laying out again for them.
	relayout: bool,
}

// Shared camera, layer, ground, and option context for a rendered-feature query.
// Built on the caller's stack.
@(private)
Rendered_Feature_Query :: struct {
	near_distance: f64, // `Query_Region.near_distance`.
	screen:        []Screen_Coordinate, // Borrowed: valid until the query returns.
	ground:        Maybe(Query_Ground),
	view:          ^View, // Borrowed: valid until the query returns.
	layers:        ^Query_Layers, // Borrowed: valid until the query returns.
	options:       ^Rendered_Query_Options, // Borrowed: valid until the query returns.
	global_state:  ^mln_style.Global_State_Map, // Borrowed: valid until the query returns. May be nil.
	proj_matrix:   ^matrix[4, 4]f64, // Borrowed: valid until the query returns.
}

// Takes ownership of `result`, `answer` and `deps`. Returns memory from
// `allocator`, which must be the one of the box that a `Contents` holds the
// result in: `new_clone(geometry_contents_make(.., allocator), allocator)`.
@(private)
geometry_contents_make :: proc(
	result: Layout_Result,
	answer: Answer,
	deps: Dependencies,
	allocator := context.allocator,
) -> Geometry_Contents {
	textures: Tile_Atlas_Textures
	if atlases := answer.atlases; atlases != nil {
		textures = {
			glyph_page = atlases.glyphs.page,
			icon_page  = atlases.images.page,
		}
	}
	return {
		result = result,
		answer = answer,
		deps = support.arc_create(deps, dependencies_destroy, allocator),
		textures = textures,
		bucket_geometry = bucket_geometry_default(allocator),
		allocator = allocator,
	}
}

// Destroys the fields in order, on this thread; its box is the `Contents`' to
// free.
@(private)
geometry_contents_destroy :: proc(self: ^Geometry_Contents) {
	layout_result_destroy(&self.result)
	answer_destroy(&self.answer)
	support.arc_release(self.deps)
	tile_atlas_textures_destroy(&self.textures)
	bucket_geometry_destroy(&self.bucket_geometry)
	self^ = {}
}

// Where the layout's patterns are; nil for a layout that waited for nothing.
// Borrowed: valid while `self` lives.
@(private)
geometry_contents_pattern_positions :: proc(self: ^Geometry_Contents) -> ^Image_Positions {
	return &self.answer.atlases.pattern_positions if self.answer.atlases != nil else nil
}

// Whether a bucket is new or changed since its last upload.
@(private)
geometry_contents_needs_upload :: proc(self: ^Geometry_Contents) -> bool {
	for bucket in self.result.layer_render_data.buckets {
		if erased_bucket_needs_upload(bucket) {
			return true
		}
	}
	return false
}

// Readies the buckets that are new or changed since their last upload
// for the tile's draws (`erased_bucket_upload`), moving their geometry
// into `context_`'s stores.
@(private)
geometry_contents_upload :: proc(self: ^Geometry_Contents, context_: ^Draw_Context) {
	for bucket in self.result.layer_render_data.buckets {
		if erased_bucket_needs_upload(bucket) {
			erased_bucket_upload(bucket, &self.bucket_geometry, context_)
		}
	}
	bucket_geometry_shrink(&self.bucket_geometry)
}

// Brings the buckets' feature state to `states`, for the features of
// the data they were built from, and adds the buckets whose vertex data
// that changed to `changed`.
@(private)
geometry_contents_set_feature_state :: proc(
	self: ^Geometry_Contents,
	states: ^Layer_Feature_States,
	changed: ^Changed_Buckets,
) {
	ids := layout_result_set_feature_state(&self.result, states, context.temp_allocator)
	for id in ids {
		changed_buckets_mark(changed, id, {paint = true})
	}
}

// The largest query radius of `layers`' buckets.
@(private)
geometry_contents_query_padding :: proc(self: ^Geometry_Contents, layers: ^Query_Layers) -> f32 {
	query_padding: f32 = 0.0
	for _, layer in layers {
		evaluated := render_layer_base(layer).evaluated_properties
		query_padding = support.max_num(
			query_padding,
			erased_layer_type_query_radius(erased_evaluated_layer_entry(evaluated), self, evaluated),
		)
	}
	return query_padding
}

// Adds the rendered features of tile `id`, which draws its parts in `mask`, in
// `query_geometry` to `result`. Over `query.ground`, where `query.screen` points meet it,
// the features of layers that stand on it are found where they stand.
// With `whole_tile`, every feature of the tile is a candidate. What it adds to
// `result` comes from `allocator`, which must be the one `result` is from.
@(private)
geometry_contents_query_rendered_features :: proc(
	self: ^Geometry_Contents,
	id: Overscaled_Tile_ID,
	mask: ^Tile_Mask,
	result: ^Query_Results,
	query_geometry: []mln_style.Geometry_Coordinate,
	whole_tile: bool,
	query: ^Rendered_Feature_Query,
	feature_state: ^Source_Feature_State,
	allocator := context.allocator,
) -> (
	err: mln_style.Error,
) {
	if query_feature_index_data(self.result.feature_index) == nil {
		return nil
	}
	query_padding := geometry_contents_query_padding(self, query.layers)
	unwrapped := overscaled_tile_id_to_unwrapped(id)
	projector := Tile_Projector {
		view    = query.view,
		tile_id = unwrapped,
		data    = view_projection_data_with(query.view, unwrapped, query.proj_matrix),
	}
	selection := Feature_Selection {
		layers        = query.layers,
		options       = query.options,
		global_state  = query.global_state,
		tile_id       = id,
		feature_state = feature_state,
		world         = view_world(query.view),
	}
	tile_size := mln_style.TILE_SIZE_D * f64(overscaled_tile_id_overscale_factor(id))
	scale := support.exp2(view_zoom(query.view) - f64(id.overscaled_z))
	region := Query_Region {
		near_distance        = query.near_distance,
		mask                 = mask,
		contents             = self,
		geometry             = query_geometry,
		screen               = query.screen,
		whole_tile           = whole_tile,
		view                 = query.view,
		projector            = &projector,
		tile_id              = id,
		pixels_to_tile_units = f32(f64(mln_style.EXTENT) / tile_size / scale),
		global_state         = query.global_state,
		padding              = query_padding * f32(view_max_pitch_scale_factor(query.view)),
	}
	if ground, ok := query.ground.?; ok {
		region.ground = Tile_Ground {
			ground = ground.elevation,
			tile   = unwrapped,
		}
	}
	return query_feature_index_query(self.result.feature_index, result, &selection, &region, allocator)
}

// Adds the features of tile `id` that `options` select to `result`: those of
// the source layers it names, or for data of one layer, such as GeoJSON's,
// those of that layer whatever it names, in longitude/latitude as `world`, the
// map's mapping, gives them. `global_state` may be nil. The features it adds
// come from `allocator`.
@(private)
geometry_contents_query_source_features :: proc(
	self: ^Geometry_Contents,
	id: Data_Tile_ID,
	result: ^[dynamic]Tile_Feature,
	options: ^Source_Query_Options,
	global_state: ^mln_style.Global_State_Map,
	world: ^mln_style.World_Mapping,
	allocator := context.allocator,
) -> (
	err: mln_style.Error,
) {
	data := query_feature_index_data(self.result.feature_index)
	if data == nil {
		return nil
	}
	#partial switch _ in data {
	case ^Shared_Geo_Json_Features, ^Feature_Parts:
		// Ignore the source layer: there is only one.
		layer, ok, layer_err := tile_tile_data_layer(data, "", allocator)
		error_from_tile_error(layer_err) or_return
		if !ok {
			return nil
		}
		defer tile_layer_destroy(&layer)
		return query_layer_source_features(&layer, result, options, global_state, id, world, allocator)
	}
	// No source layers, specified, nothing to do
	source_layers, ok := options.source_layers.?
	if !ok {
		support.log_event(.Warn, LOG_TARGET_GENERAL, "At least one sourceLayer required")
		return nil
	}
	for source_layer in source_layers {
		// Gather the features of every source layer.
		layer, has_layer, layer_err := tile_tile_data_layer(data, source_layer, allocator)
		error_from_tile_error(layer_err) or_return
		if !has_layer {
			continue
		}
		defer tile_layer_destroy(&layer)
		start := len(result)
		query_layer_source_features(&layer, result, options, global_state, id, world, allocator) or_return
		for &feature in result[start:] {
			delete(feature.source_layer, feature.allocator)
			feature.source_layer = strings.clone(source_layer, feature.allocator)
		}
	}
	return nil
}

// What a tile draws. Every variant is renderable; a non-renderable tile's
// `Tile.shown` is nil. Free it with `contents_destroy`, or on the workers with
// `release`.
@(private)
Contents :: union #no_nil {
	// A box from the contents' `allocator`.
	^Geometry_Contents, // Owned.
	// A raster tile's image.
	Raster_Contents,
	// A raster-dem tile's DEM.
	Dem_Contents,
	// A tile without data (empty geometry, raster, or raster-dem): it draws
	// nothing in its place.
	Contents_Empty,
}

@(private)
Contents_Empty :: struct {}

// Destroys the variant's payload, here on this thread, and frees a geometry
// tile's box.
@(private)
contents_destroy :: proc(self: ^Contents) {
	switch &contents in self {
	case ^Geometry_Contents:
		if contents != nil {
			allocator := contents.allocator
			geometry_contents_destroy(contents)
			free(contents, allocator)
		}
	case Raster_Contents:
		raster_contents_destroy(&contents)
	case Dem_Contents:
		dem_contents_destroy(&contents)
	case Contents_Empty:
	}
	self^ = {}
}

// The bucket or the raster or raster-dem contents that these contents
// show at `place`, with their active mask stamp and DEM border generation.
@(private)
contents_stamp :: proc(self: ^Contents, place: View_Place, mask: ^Tile_Mask) -> Maybe(Made_From) {
	switch &contents in self {
	case ^Geometry_Contents:
		if index, laid := place.(int); laid && contents != nil {
			if found, ok := layout_buckets_laid(&contents.result.layer_render_data, index); ok {
				resources: u64
				if bucket := dynamic_bucket(found.bucket); bucket != nil {
					resources = held_resources_revision(&bucket.held)
				}
				return Made_From{erased_bucket_id(found.bucket), {resources, 0}}
			}
		}
	case Raster_Contents:
		if _, ok := place.(View_Place_Own); ok {
			return raster_contents_stamp(&contents, mask)
		}
	case Dem_Contents:
		if _, ok := place.(View_Place_Own); ok {
			return dem_contents_stamp(&contents, mask)
		}
	case Contents_Empty:
	}
	return nil
}

// A geometry tile's contents; nil for the others. Borrowed: valid while `self`
// lives.
@(private)
contents_geometry :: proc(self: ^Contents) -> ^Geometry_Contents {
	contents, _ := self.(^Geometry_Contents)
	return contents
}

// The bucket of `layer_impl`'s layer in a geometry tile's layout; nil without
// one. Borrowed: valid while `self` lives.
@(private)
contents_bucket :: proc(self: ^Contents, layer_impl: ^mln_style.Erased_Layer_Style) -> ^Erased_Bucket {
	geometry := contents_geometry(self)
	if geometry == nil {
		return nil
	}
	result, _ := layout_result_layer_bucket(&geometry.result, layer_impl)
	return result.bucket
}

// Whether a layer with `layer_properties` draws from these contents: for a
// geometry tile, whether its layout has the layer, whose render data then takes
// the new properties. Where only a transition of their data-driven values went on,
// its bucket mixes them (`erased_bucket_step`); where the values changed, it writes
// them again from the tile's data at `place` (`geometry_contents_repaint`), or the
// tile lays out again. Borrows `layer_properties`, and retains it where it takes
// it.
@(private)
contents_layer_properties_updated :: proc(
	self: ^Contents,
	layer_properties: ^Erased_Evaluated_Layer,
	place: ^Repaint_Place,
) -> Layer_Update {
	if contents, ok := self.(^Geometry_Contents); ok {
		return geometry_contents_layer_properties_updated(contents, layer_properties, place)
	}
	_, empty := self.(Contents_Empty)
	return {draws = !empty}
}

// `contents_layer_properties_updated` of a geometry tile.
@(private = "file")
geometry_contents_layer_properties_updated :: proc(
	self: ^Geometry_Contents,
	layer_properties: ^Erased_Evaluated_Layer,
	place: ^Repaint_Place,
) -> (
	update: Layer_Update,
) {
	style := erased_evaluated_layer_style(layer_properties)
	buckets := &self.result.layer_render_data
	index, found := buckets.layers[mln_style.erased_layer_style_base(style).id]
	if !found || index >= len(buckets.laid) {
		return
	}
	laid := &buckets.laid[index]
	old_style := erased_evaluated_layer_style(laid.layer)
	// A layer that changed type meanwhile isn't laid out (see
	// `layout_result_layer_bucket`).
	if mln_style.erased_layer_style_type_name(old_style) != mln_style.erased_layer_style_type_name(style) {
		return
	}
	update.draws = true
	if laid.layer == layer_properties {
		return
	}
	same_style := old_style == style
	same_constants := erased_evaluated_layer_has_same_constants(laid.layer, layer_properties)
	if !same_style && mln_style.erased_layer_style_relayout_difference(old_style, style) {
		// The source already requested a new layout.
		return
	}
	step := Paint_Step.Unchanged
	switch {
	case !mln_style.erased_layer_style_repaints_rows(old_style):
	case !same_constants || (!same_style && mln_style.erased_layer_style_layout_difference(old_style, style)):
		step = .Rebuild
	case erased_evaluated_layer_has_feature_transition(laid.layer) ||
	     erased_evaluated_layer_has_feature_transition(layer_properties):
		bucket := buckets.buckets[laid.bucket]
		id := mln_style.erased_layer_style_base(style).id
		step = erased_bucket_step(bucket, id, erased_evaluated_layer_paint(layer_properties))
		if step == .Updated {
			update.animated = erased_bucket_id(bucket)
		}
	}
	if step == .Rebuild {
		if self.relayout_asked {
			return
		}
		if !geometry_contents_repaint(self, index, layer_properties, place) {
			self.relayout_asked = true
			update.relayout = true
			return
		}
	} else if !same_constants {
		return
	}
	previous := laid.layer
	laid.layer = erased_evaluated_layer_retain(layer_properties)
	erased_evaluated_layer_release(previous)
	return
}

// Brings the bucket of the laid layer `index` to the paint values of
// `layer_properties`, from the tile's data, at `place` (`erased_bucket_repaint`).
// False: the tile needs a layout for them.
@(private = "file", require_results)
geometry_contents_repaint :: proc(
	self: ^Geometry_Contents,
	index: int,
	layer_properties: ^Erased_Evaluated_Layer,
	place: ^Repaint_Place,
) -> bool {
	data := query_feature_index_data(self.result.feature_index)
	if data == nil {
		return false
	}
	base := mln_style.erased_layer_style_base(erased_evaluated_layer_style(layer_properties))
	// A transform can replace or reorder the source features.
	if source_transforms_for_layer(place.transforms, base.id) != nil {
		return false
	}
	source_layer, ok, err := tile_tile_data_layer(data, base.source_layer, self.allocator)
	if err != nil || !ok {
		return false
	}
	defer tile_layer_destroy(&source_layer)
	tile := Repaint_Tile {
		zoom      = f32(place.tile.overscaled_z),
		canonical = &place.tile.canonical,
		world     = place.world,
		layer     = &source_layer,
		states    = &place.states[base.source_layer],
	}
	buckets := &self.result.layer_render_data
	return erased_bucket_repaint(
		buckets.buckets[buckets.laid[index].bucket],
		base.id,
		erased_evaluated_layer_paint(layer_properties),
		&tile,
		&self.bucket_geometry,
	)
}

// What `release` gives the workers to free. Crosses threads.
@(private = "file")
Release_Value :: struct {
	buckets:         Layout_Buckets, // Owned.
	feature_index:   ^Query_Feature_Index, // Strong.
	layer_resources: [dynamic]Layer_Resource, // Owned, with the resources.
}

// Destroys the fields in order.
@(private = "file")
release_value_destroy :: proc(self: ^Release_Value) {
	layout_buckets_destroy(&self.buckets)
	support.arc_release(self.feature_index)
	support.destroy_list(&self.layer_resources, layer_resource_destroy)
	self^ = {}
}

// Lets go of a tile's contents. A layout's buckets and feature index are freed
// on `pool`, the renderer's workers, since a view that drops many tiles would
// otherwise spend frames freeing them; the atlas leases and the strong
// references to `Layer_Resource`s are released here, on the render thread,
// while any orphaned `Layer_Resource` payloads are freed on `pool`. Takes
// ownership of `contents`.
@(private)
release :: proc(contents: Contents, pool: ^Task_Group) {
	contents := contents
	defer contents_destroy(&contents)
	geometry := contents_geometry(&contents)
	if geometry == nil {
		return
	}
	released := Release_Value {
		buckets       = geometry.result.layer_render_data,
		feature_index = geometry.result.feature_index,
	}
	geometry.result = {}
	held := layout_buckets_take_held_resources(&released.buckets, context.temp_allocator)
	for resource in mln_style.sorted_map_values(&geometry.answer.held_layer_resources) {
		append(&held, support.arc_clone(resource))
	}
	// Here `answer`'s own references go, before the resources are looked at.
	answer_destroy(&geometry.answer)
	released.layer_resources = make([dynamic]Layer_Resource, support.process_allocator())
	for resource in held {
		if orphaned, ok := support.arc_try_take(resource); ok {
			append(&released.layer_resources, orphaned)
		} else {
			support.arc_release(resource)
		}
	}
	destroy_on_workers(pool, released, release_value_destroy)
}

// One turn of `query_layer_source_features`' loop: adds the feature `index` of
// `layer` to `result` if the filter accepts it. The error lives in temp memory.
@(private = "file")
query_layer_source_feature :: proc(
	layer: ^Tile_Layer,
	index: int,
	result: ^[dynamic]Tile_Feature,
	options: ^Source_Query_Options,
	global_state: ^mln_style.Global_State_Map,
	id: Data_Tile_ID,
	world: ^mln_style.World_Mapping,
	allocator: runtime.Allocator,
) -> (
	err: mln_style.Error,
) {
	feature, feature_err := tile_layer_feature(layer, index, allocator)
	error_from_tile_error(feature_err) or_return
	defer tile_data_feature_destroy(&feature)

	// Apply filter, if any
	if filter, ok := &options.filter.?; ok {
		context_ := mln_style.Evaluation_Context {
			zoom         = f64(id.overscaled_z),
			feature      = &feature.geometry_tile_feature,
			global_state = global_state,
		}
		if !mln_style.filter_evaluate(filter, &context_) {
			return nil
		}
	}

	geometry, geometry_err := tile_data_feature_geometry(&feature)
	error_from_tile_error(geometry_err) or_return
	converted, convert_err := convert_feature(&feature.geometry_tile_feature, geometry, id.canonical, world, allocator)
	error_from_tile_error(convert_err) or_return
	append(result, tile_feature_from_feature(converted, allocator))
	return nil
}

// The feature loop of a tile's source query, of tile `id` of a map whose
// mapping is `world`. `global_state` may be nil. The features it adds to
// `result` come from `allocator`.
@(private)
query_layer_source_features :: proc(
	layer: ^Tile_Layer,
	result: ^[dynamic]Tile_Feature,
	options: ^Source_Query_Options,
	global_state: ^mln_style.Global_State_Map,
	id: Data_Tile_ID,
	world: ^mln_style.World_Mapping,
	allocator := context.allocator,
) -> (
	err: mln_style.Error,
) {
	for i in 0 ..< tile_layer_len(layer) {
		// A feature decodes into temp memory: given back after each, but for an
		// error, which lives there. `result` may be there too.
		temp: runtime.Arena_Temp
		if allocator != context.temp_allocator && result.allocator != context.temp_allocator {
			temp = runtime.default_temp_allocator_temp_begin()
		}
		err = query_layer_source_feature(layer, i, result, options, global_state, id, world, allocator)
		if err != nil {
			if temp.arena != nil {
				runtime.arena_temp_ignore(temp)
			}
			return err
		}
		runtime.default_temp_allocator_temp_end(temp)
	}
	return nil
}
