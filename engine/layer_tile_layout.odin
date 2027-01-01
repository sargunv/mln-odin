package mln_engine

import "base:runtime"
import "core:slice"
import "core:strings"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// A tile's layout, in two stages. `discover` evaluates what the tile's
// layers need from glyphs and images; `tile_layout_build`, given those, makes
// every bucket and the feature index. Both read only their arguments, so a
// layout can stop after `discover` to fetch what it needs and run
// `discover` again later instead of keeping its result.

// How a tile is laid out, apart from its style and data.
// derive(Wire)
@(private)
Layout_Params :: struct {
	mode:                    Map_Mode,
	pixel_ratio:             f32,
	subdivision_granularity: mln_style.Subdivision_Granularity_Setting,
	// Whether the style has sprite plugins' collections, whose images have a
	// rendition for each scale.
	has_sprite_providers:    bool,
	// Whether the tile has had no layout yet.
	first_load:              bool,
}

// What a tile's layout reads, apart from its dependencies.
//
// Stack-built, and in one place while its layers are read: a layer of `layers`
// borrows them. Free it with `layout_input_destroy`.
@(private)
Layout_Input :: struct {
	id:               Overscaled_Tile_ID,
	// The source that owns this tile.
	primary_source:   Source_Key,
	// The tile's data, whose layers `discover` and `tile_layout_build` share, so
	// that each is decoded once; nil when the tile has no data.
	layers:           Maybe(Tile_Layers), // Owned.
	// The groups of the source's layers in group order, for every zoom: a
	// layout lays out those of its tile's zoom.
	groups:           []Layer_Group, // Borrowed: valid until the layout ends.
	// Feature transforms attached to this source's layers.
	transforms:       ^Source_Transforms, // Borrowed: valid until the layout ends.
	// Auxiliary tiles loaded from other sources for feature transforms.
	aux_tiles:        []Transform_Chain_Input_Aux_Tile, // Borrowed: valid until the layout ends.
	global_state:     ^mln_style.Shared_Global_State_Map, // Borrowed: valid until the layout ends. May be nil.
	font_faces:       ^Shared_Font_Faces, // Borrowed: valid until the layout ends. May be nil.
	// Whether the style has a `glyphs` URL.
	glyph_pbfs:       bool,
	// The mapping of the map's world square, which the tile divides.
	world:            ^mln_style.World_Mapping, // Borrowed: valid until the layout ends.
	// The images that exist, which `image` expressions branch on.
	available_images: ^mln_style.Sorted_Set(string), // Borrowed: valid until the layout ends.
	params:           Layout_Params,
}

// Frees `layers`; the rest is borrowed.
@(private)
layout_input_destroy :: proc(self: ^Layout_Input) {
	if layers, ok := &self.layers.?; ok {
		tile_layers_destroy(layers)
	}
	self^ = {}
}

// Free it with `bucket_parameters_destroy`.
@(private = "file", require_results)
layout_input_bucket_parameters :: proc(self: ^Layout_Input) -> Bucket_Parameters {
	return {
		tile_id = self.id,
		mode = self.params.mode,
		pixel_ratio = self.params.pixel_ratio,
		global_state = support.arc_clone(self.global_state),
		subdivision_granularity = self.params.subdivision_granularity,
		world = mln_style.world_mapping_clone(self.world),
	}
}

// What a tile's layout needs from glyphs and images.
//
// Start from `dependencies_default`. One held by value has a zero `arc`: free
// it with `dependencies_destroy`. A shared one is made by
// `support.arc_create(dependencies, dependencies_destroy, allocator)`. Crosses
// threads.
//
// The two sets own their ids and keys, each from the set's own allocator: what
// is inserted must come from there.
// derive(Wire)
@(private)
Dependencies :: struct {
	using arc:          support.Arc `wire:"skip"`, // zero when held by value
	// The glyph ids per font stack, and the text that font faces shape.
	glyphs:             Glyph_Dependencies, // Owned.
	// The icons and patterns. The images that `image` expressions found
	// unavailable are icons here too, so that adding one lays the tile out
	// again. The ids come from the map's own allocator.
	images:             Image_Dependencies `wire:"with=dependencies_images"`, // Owned.
	// The images that `image` expressions found unavailable, which the
	// layout branched on.
	unavailable_images: mln_style.Sorted_Set(string) `wire:"with=image_ids"`, // Owned, with its ids.
	// The files the layout reads, each carrying whether its URL came from
	// tile data.
	layer_resources:    mln_style.Sorted_Set(Layout_Resource_Key) `wire:"with=dependencies_layer_resources"`, // Owned, with its keys.
}

// An empty set of image ids, which it owns. Returns memory from `allocator`;
// free it with `mln_style.sorted_set_destroy`.
@(private = "file", require_results)
image_ids_make :: proc(allocator: runtime.Allocator) -> mln_style.Sorted_Set(string) {
	return mln_style.sorted_set_make(string, mln_style.value_object_destroy_key, allocator = allocator)
}

// An empty set, which owns its keys. Returns memory from `allocator`; free it
// with `mln_style.sorted_set_destroy`.
@(private = "file", require_results)
layout_resource_keys_make :: proc(allocator: runtime.Allocator) -> mln_style.Sorted_Set(Layout_Resource_Key) {
	return mln_style.sorted_set_make(
		Layout_Resource_Key,
		proc(key: ^Layout_Resource_Key) {layout_resource_key_destroy(key)},
		layout_resource_key_cmp,
		allocator,
	)
}

// Nothing needed, in containers that free their ids and keys. Returns memory
// from `allocator`; free it with `dependencies_destroy`.
@(private, require_results)
dependencies_default :: proc(allocator := context.allocator) -> Dependencies {
	return {
		glyphs = glyph_dependencies_default(allocator),
		images = make(Image_Dependencies, allocator),
		unavailable_images = image_ids_make(allocator),
		layer_resources = layout_resource_keys_make(allocator),
	}
}

// A copy held by value. Returns memory from `allocator`; free it with
// `dependencies_destroy`.
@(private, require_results)
dependencies_clone :: proc(self: ^Dependencies, allocator := context.allocator) -> Dependencies {
	images := make(Image_Dependencies, len(self.images), allocator)
	for id, kind in self.images {
		images[strings.clone(id, allocator)] = kind
	}
	return {
		glyphs = glyph_dependencies_clone(&self.glyphs, allocator),
		images = images,
		unavailable_images = mln_style.sorted_set_clone(
			&self.unavailable_images,
			mln_style.value_object_clone_key,
			allocator,
		),
		layer_resources = mln_style.sorted_set_clone(&self.layer_resources, layout_resource_key_clone, allocator),
	}
}

// Frees each field with its container's own allocator, and leaves `arc` as it
// is.
@(private)
dependencies_destroy :: proc(self: ^Dependencies) {
	glyph_dependencies_destroy(&self.glyphs)
	image_dependencies_destroy(&self.images)
	mln_style.sorted_set_destroy(&self.unavailable_images)
	mln_style.sorted_set_destroy(&self.layer_resources)
}

// Writes `Dependencies.images` (`wire:"with=dependencies_images"`), its entries
// in the order of their ids. mln_wire's `sorted_map` procs can't reach this
// package's `Image_Request`.
@(private)
dependencies_images_write :: proc(self: ^Image_Dependencies, w: ^mln_wire.Writer) {
	Entry :: struct {
		id:   string,
		want: Image_Request,
	}
	entries := make([dynamic]Entry, 0, len(self), context.temp_allocator)
	for id, want in self {
		append(&entries, Entry{id, want})
	}
	support.sort_unstable_by(entries[:], proc(a, b: Entry) -> bool {return a.id < b.id})
	count := len(entries)
	mln_wire.int_write(&count, w)
	for &entry in entries {
		mln_wire.string_write(&entry.id, w)
		image_request_write(&entry.want, w)
	}
}

// Reads what `dependencies_images_write` wrote, into a map from
// `context.allocator`.
@(private)
dependencies_images_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	Image_Dependencies {
	len_ := mln_wire.reader_length(r) or_return
	images := make(Image_Dependencies, len_)
	defer if !ok {image_dependencies_destroy(&images)}
	for _ in 0 ..< len_ {
		id := mln_wire.string_read(string, r) or_return
		want, want_ok := image_request_read(Image_Request, r)
		if !want_ok {
			delete(id)
			return
		}
		if old, found := &images[id]; found {
			delete(id)
			old^ = want
		} else {
			images[id] = want
		}
	}
	return images, true
}

// Writes a set of image ids that owns them (`wire:"with=image_ids"`), which a
// set that `mln_style.sorted_set_read` returns doesn't.
@(private)
image_ids_write :: proc(self: ^mln_style.Sorted_Set(string), w: ^mln_wire.Writer) {
	mln_style.sorted_set_write(self, w)
}

// Reads what `image_ids_write` wrote, into a set from `context.allocator` that
// owns its ids.
@(private)
image_ids_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	mln_style.Sorted_Set(string) {
	ids := mln_style.sorted_set_read(T, r) or_return
	ids.destroy_t = mln_style.value_object_destroy_key
	return ids, true
}

// Writes `Dependencies.layer_resources`
// (`wire:"with=dependencies_layer_resources"`): style's `sorted_set_write`
// can't reach this package's `Layout_Resource_Key`.
@(private)
dependencies_layer_resources_write :: proc(self: ^mln_style.Sorted_Set(Layout_Resource_Key), w: ^mln_wire.Writer) {
	len_ := mln_style.sorted_set_len(self)
	mln_wire.int_write(&len_, w)
	for &key in self.items {
		layout_resource_key_write(&key, w)
	}
}

// Reads what `dependencies_layer_resources_write` wrote, into a set from
// `context.allocator`, ordered by `layout_resource_key_cmp`, that owns its keys.
@(private)
dependencies_layer_resources_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	mln_style.Sorted_Set(Layout_Resource_Key) {
	len_ := mln_wire.reader_length(r) or_return
	keys := layout_resource_keys_make(context.allocator)
	defer if !ok {mln_style.sorted_set_destroy(&keys)}
	for _ in 0 ..< len_ {
		key := layout_resource_key_read(Layout_Resource_Key, r) or_return
		mln_style.sorted_set_insert(&keys, key)
	}
	return keys, true
}

// Whether each glyph has a position or is known missing.
@(private = "file", require_results)
glyphs_satisfied :: proc(self: ^Glyph_Dependencies, resolved: ^Resolved) -> bool {
	for stack, i in self.glyphs.keys {
		positions := glyph_positions_for_stack(&resolved.glyphs, stack)
		ids := &self.glyphs.values[i].ids
		for id, k in ids.keys {
			stack_glyphs_has_glyph(positions, id, ids.values[k]) or_return
		}
	}
	return true
}

// Whether each text has its shaping, and the glyphs it shaped to have positions
// or are known missing.
@(private = "file", require_results)
shapes_satisfied :: proc(self: ^Glyph_Dependencies, resolved: ^Resolved) -> bool {
	stacks := mln_style.sorted_map_iter(&self.shapes)
	for key, types in mln_style.sorted_map_iter_next(&stacks) {
		font_stack := key
		hash := font_stack_hash(&font_stack)
		// nil for a font stack without shaping, which only an empty list of
		// texts passes.
		shaped_stack, _ := mln_style.sorted_map_get(&resolved.shaping, font_stack)
		entries := mln_style.sorted_map_iter(types)
		for key, texts in mln_style.sorted_map_iter_next(&entries) {
			shaped: ^Shape_Results_Texts
			if shaped_stack != nil {
				shaped, _ = mln_style.sorted_map_get(shaped_stack, key)
			}
			for text, i in texts.keys {
				if shaped == nil {
					return false
				}
				result := mln_style.sorted_map_get(shaped, text) or_return
				for k := 0;; k += 1 {
					request := raster_demand_request(&texts.values[i], k) or_break
					positions := glyph_positions_for_stack(
						&resolved.glyphs,
						palette_indices_stack(request.palette, hash),
					)
					for glyph in result^.glyphs {
						id := glyph.id
						// A font face's glyph 0 is never drawn.
						if id.code == 0 && id.font != Glyph_Font_Font_PBF {
							continue
						}
						stack_glyphs_has_glyph(positions, id, request.scales) or_return
					}
				}
			}
		}
	}
	return true
}

// Whether each image has a position of its types, for its scale, or is known
// missing.
@(private = "file", require_results)
images_satisfied :: proc(self: ^Image_Dependencies, resolved: ^Resolved) -> bool {
	serves :: proc(positions: ^Image_Positions, id: string, scale: u8) -> bool {
		position := &positions[id]
		return position != nil && position.max_scale >= scale
	}
	for id, want in self {
		if want.icon && !serves(&resolved.icons, id, want.scale) ||
		   want.pattern && !serves(&resolved.patterns, id, want.scale) {
			if !mln_style.sorted_set_contains(&resolved.missing_images, id) {
				return false
			}
		}
	}
	return true
}

// Whether each layout resource has settled.
@(private = "file", require_results)
layer_resources_satisfied :: proc(self: ^mln_style.Sorted_Set(Layout_Resource_Key), resolved: ^Resolved) -> bool {
	for key in self.items {
		if !mln_style.sorted_map_contains_key(&resolved.layer_resources, key) {
			return false
		}
	}
	return true
}

// Whether `resolved` answers every one of these: each glyph has a
// position or is known missing, each text its shaping, each image a
// position of its type or is known missing, and each layout resource has
// settled.
@(private, require_results)
dependencies_satisfied_by :: proc(self: ^Dependencies, resolved: ^Resolved) -> bool {
	return(
		glyphs_satisfied(&self.glyphs, resolved) &&
		shapes_satisfied(&self.glyphs, resolved) &&
		images_satisfied(&self.images, resolved) &&
		layer_resources_satisfied(&self.layer_resources, resolved) \
	)
}

// What a layout's dependencies resolved to: where its glyphs and images are
// in the atlas pages the render thread packed them into, the shaping of
// the text that font faces draw, and any decoded layout resource data.
//
// Start from `resolved_default`. One held by value has a zero `arc`: free it
// with `resolved_destroy`. A shared one is made by
// `support.arc_create(resolved, resolved_destroy, allocator)`. Crosses threads.
//
// `missing_images` and `layer_resources` own their ids and keys, each from the
// container's own allocator: what is inserted must come from there.
// derive(Wire)
Resolved :: struct {
	using arc:       support.Arc `wire:"skip"`, // zero when held by value
	// nil for a glyph that no font has, or whose range failed.
	glyphs:          Glyph_Positions, // Owned.
	shaping:         Shape_Results `wire:"with=shape_results"`, // Owned.
	icons:           Image_Positions `wire:"with=image_positions"`, // Owned.
	patterns:        Image_Positions `wire:"with=image_positions"`, // Owned.
	// The requested images that are missing, which a layout lays out
	// without.
	missing_images:  mln_style.Sorted_Set(string) `wire:"with=image_ids"`, // Owned, with its ids.
	// Compact layout data for the files the layout reads; nil for one
	// that failed, which it lays out without. Owned keys; each value Strong.
	layer_resources: mln_style.Sorted_Map(Layout_Resource_Key, ^Layout_Resource) `wire:"with=resolved_wire"`,
}

// Nothing resolved, in containers that free what they own. Returns memory from
// `allocator`; free it with `resolved_destroy`.
@(require_results)
resolved_default :: proc(allocator := context.allocator) -> Resolved {
	return {
		glyphs = glyph_positions_default(allocator),
		shaping = shape_results_default(allocator),
		icons = make(Image_Positions, allocator),
		patterns = make(Image_Positions, allocator),
		missing_images = image_ids_make(allocator),
		layer_resources = mln_style.sorted_map_make(
			Layout_Resource_Key,
			^Layout_Resource,
			proc(key: ^Layout_Resource_Key) {layout_resource_key_destroy(key)},
			proc(resource: ^^Layout_Resource) {
				support.arc_release(resource^)
				resource^ = nil
			},
			layout_resource_key_cmp,
			allocator,
		),
	}
}

// Frees each field with its container's own allocator, and leaves `arc` as it
// is.
resolved_destroy :: proc(self: ^Resolved) {
	glyph_positions_destroy(&self.glyphs)
	mln_style.sorted_map_destroy(&self.shaping)
	image_positions_destroy(&self.icons)
	image_positions_destroy(&self.patterns)
	mln_style.sorted_set_destroy(&self.missing_images)
	mln_style.sorted_map_destroy(&self.layer_resources)
}

// A tile's layer groups, as `discover` left them for `tile_layout_build`. Free it
// with `discovered_destroy`. Crosses threads.
@(private)
Discovered :: struct {
	// The groups whose source layer the data has, in group order.
	groups:        [dynamic]Discovered_Group, // Owned.
	// The filter selections the layouts made, which `tile_layout_build` reuses.
	filter_groups: Filter_Groups, // Owned.
	dependencies:  Dependencies, // Owned.
}

@(private)
discovered_destroy :: proc(self: ^Discovered) {
	support.destroy_list(&self.groups, discovered_group_destroy)
	filter_groups_destroy(&self.filter_groups)
	dependencies_destroy(&self.dependencies)
	self^ = {}
}

@(private = "file")
Discovered_Group :: struct {
	layers:      Layer_Group, // Strong.
	// The layout of a group that can need glyphs or images, with its
	// features selected and evaluated; nil for a group that
	// `tile_layout_build` lays out.
	layout:      ^Erased_Layout, // Owned. May be nil.
	// Sparse feature-transform edits applied to this group's source layer, if
	// any transform modified or dropped at least one feature.
	transformed: ^Transformed_Features, // Strong. May be nil.
}

@(private = "file")
discovered_group_destroy :: proc(self: ^Discovered_Group) {
	support.arc_release(self.layers)
	erased_layout_destroy(self.layout)
	support.arc_release(self.transformed)
	self^ = {}
}

@(private = "file")
Cached_Transform :: struct {
	source_layer: string, // Owned.
	chain:        ^support.Shared_Slice(Attached_Transform), // Strong.
	edits:        ^Transformed_Features, // Strong. May be nil.
}

// `allocator` is the one that the source layer's name came from.
@(private = "file")
cached_transform_destroy :: proc(self: ^Cached_Transform, allocator := context.allocator) {
	delete(self.source_layer, allocator)
	support.arc_release(self.chain)
	support.arc_release(self.edits)
	self^ = {}
}

@(private = "file")
Waiting_Layout :: struct {
	layout:      ^Erased_Layout, // Owned.
	transformed: ^Transformed_Features, // Strong. May be nil.
}

@(private = "file")
waiting_layout_destroy :: proc(self: ^Waiting_Layout) {
	erased_layout_destroy(self.layout)
	support.arc_release(self.transformed)
	self^ = {}
}

// A tile's buckets and feature index. Free it with `built_destroy`.
Built :: struct {
	// The buckets, and each layer's.
	buckets:            Layout_Buckets, // Owned.
	feature_index:      Feature_Index_Builder, // Owned.
	// Style images depended on during build (e.g. plugin `depend_on_image`). The
	// ids come from the map's own allocator.
	image_dependencies: Image_Dependencies, // Owned.
	// Missing images observed by `["image", ...]` expressions during build.
	unavailable_images: mln_style.Unavailable_Images, // Owned.
}

built_destroy :: proc(self: ^Built) {
	layout_buckets_destroy(&self.buckets)
	feature_index_builder_destroy(&self.feature_index)
	image_dependencies_destroy(&self.image_dependencies)
	mln_style.unavailable_images_destroy(&self.unavailable_images)
	self^ = {}
}

// The property keys a filter's features are told apart by, which borrow the
// filter: valid while `discover` runs. Compare two with `filter_keys_equal`.
@(private = "file")
Filter_Keys :: union #no_nil {
	// The key of an equality's operand.
	string,
	// The keys of the filter's feature groups.
	[]string,
}

// Whether both are the same variant with equal keys.
@(private = "file", require_results)
filter_keys_equal :: proc(a, b: Filter_Keys) -> bool {
	switch x in a {
	case string:
		y := b.(string) or_return
		return x == y
	case []string:
		y := b.([]string) or_return
		return slice.equal(x, y)
	}
	return false
}

// The first filter's key set of a source layer, and whether at least two distinct
// key sets appear on it.
@(private = "file")
Seen_Keys :: struct {
	source_layer: string, // Borrowed: valid until `discover` returns.
	first:        Filter_Keys,
	multi:        bool,
}

@(private = "file", require_results)
seen_keys_find :: proc(seen: []Seen_Keys, source_layer: string) -> ^Seen_Keys {
	for &entry in seen {
		if entry.source_layer == source_layer {
			return &entry
		}
	}
	return nil
}

// The keys planned for `source_layer`, an empty list where there were none. The
// key and the list come from `allocator`. Borrowed: valid until `planned`
// changes.
@(private = "file", require_results)
planned_keys_entry :: proc(
	planned: ^map[string][dynamic]string,
	source_layer: string,
	allocator: runtime.Allocator,
) -> ^[dynamic]string {
	if source_layer not_in planned {
		planned[strings.clone(source_layer, allocator)] = make([dynamic]string, allocator)
	}
	return &planned[source_layer]
}

// The union of the keys that the filters of each source layer with several
// distinct key sets (`seen`) read. Returns memory from `allocator`; free it with
// `planned_keys_destroy`.
@(private = "file", require_results)
plan_keys :: proc(
	active_groups: []Layer_Group,
	seen: []Seen_Keys,
	allocator: runtime.Allocator,
) -> map[string][dynamic]string {
	planned := make(map[string][dynamic]string, allocator)
	for layers in active_groups {
		base := mln_style.erased_layer_style_base(erased_evaluated_layer_style(layers.items[0]))
		if entry := seen_keys_find(seen, base.source_layer); entry == nil || !entry.multi {
			continue
		}
		tile_filter := mln_style.filter_tile_filter(&base.filter)
		if equality, ok := mln_style.filter_equality(tile_filter); ok {
			if key, has_key := mln_style.expr_as_property_get(equality.operand); has_key {
				entry := planned_keys_entry(&planned, base.source_layer, allocator)
				if !slice.contains(entry[:], key) {
					append(entry, strings.clone(key, allocator))
				}
			}
		} else if keys, has_keys := mln_style.filter_property_keys(tile_filter); has_keys {
			entry := planned_keys_entry(&planned, base.source_layer, allocator)
			for key in keys {
				if !slice.contains(entry[:], key) {
					append(entry, strings.clone(key, allocator))
				}
			}
		}
	}
	return planned
}

// The edits of `chain` on the source layer `source_layer`, a new strong
// reference. `transform_cache` keeps them, so that each chain runs once per
// source layer. What it caches comes from `allocator`. The error lives in temp
// memory.
@(private = "file")
transform_cache_edits :: proc(
	transform_cache: ^[dynamic]Cached_Transform,
	source_layer: string,
	chain: ^support.Shared_Slice(Attached_Transform),
	tile_layers: ^Tile_Layers,
	chain_input: ^Transform_Chain_Input,
	allocator: runtime.Allocator,
) -> (
	edits: ^Transformed_Features,
	err: mln_style.Error,
) {
	for &entry in transform_cache {
		if entry.source_layer == source_layer && attached_transforms_equal(entry.chain, chain) {
			return support.arc_clone(entry.edits), nil
		}
	}
	layer, has_layer, layer_err := tile_layers_layer(tile_layers, source_layer, allocator)
	if layer_err != nil {
		return nil, error_from_tile_error(layer_err)
	}
	if has_layer {
		defer tile_layer_destroy(&layer)
		edits = run_transform_chain(chain.items, &layer, chain_input, allocator) or_return
	}
	// Even when a transform produced no edits on this tile, keep an
	// empty overlay so `Tile_Layer_Transformed` suppresses
	// `whole_polygons` consistently across tile seams.
	if edits == nil {
		edits = support.arc_create(Transformed_Features{}, transformed_features_destroy, allocator)
	}
	append(
		transform_cache,
		Cached_Transform {
			source_layer = strings.clone(source_layer, allocator),
			chain = support.arc_clone(chain),
			edits = support.arc_clone(edits),
		},
	)
	return edits, nil
}

// The body of `discover`, which destroys `discovered` where it fails.
@(private = "file")
discover_into :: proc(
	discovered: ^Discovered,
	input: ^Layout_Input,
	allocator: runtime.Allocator,
) -> (
	err: mln_style.Error,
) {
	tile_layers, has_layers := &input.layers.?
	if !has_layers {
		return nil
	}
	data := tile_layers_data(tile_layers)
	unavailable_images := mln_style.unavailable_images_make(allocator)
	defer mln_style.unavailable_images_destroy(&unavailable_images)
	bucket_parameters := layout_input_bucket_parameters(input)
	defer bucket_parameters_destroy(&bucket_parameters)

	zoom := f64(input.id.overscaled_z)
	active_groups := make([dynamic]Layer_Group, 0, len(input.groups), allocator) // Each Borrowed.
	defer delete(active_groups)
	// Per source layer: (first filter's key set, whether >= 2 distinct key sets
	// appear on this source layer). Only source layers with multiple distinct
	// key sets benefit from extracting a shared MVT key-code table once.
	seen := make([dynamic]Seen_Keys, allocator)
	defer delete(seen)
	collect_planned := tile_tile_data_supports_planned_filter_keys(data)
	any_multi := false
	for layers in input.groups {
		base := mln_style.erased_layer_style_base(erased_evaluated_layer_style(layers.items[0]))
		in_zoom := zoom >= support.floor(base.min_zoom) && zoom < support.ceil(base.max_zoom)
		if !in_zoom {
			continue
		}
		has_layer, layer_err := tile_tile_data_has_layer(data, base.source_layer)
		if layer_err != nil {
			return error_from_tile_error(layer_err)
		}
		if !has_layer {
			continue
		}
		if collect_planned {
			fk: Maybe(Filter_Keys)
			tile_filter := mln_style.filter_tile_filter(&base.filter)
			if equality, ok := mln_style.filter_equality(tile_filter); ok {
				if key, has_key := mln_style.expr_as_property_get(equality.operand); has_key {
					fk = Filter_Keys(key)
				}
			} else if keys, has_keys := mln_style.filter_property_keys(tile_filter); has_keys {
				fk = Filter_Keys(keys)
			}
			if own, ok := fk.?; ok {
				if entry := seen_keys_find(seen[:], base.source_layer); entry != nil {
					if !filter_keys_equal(entry.first, own) {
						entry.multi = true
						any_multi = true
					}
				} else {
					append(&seen, Seen_Keys{source_layer = base.source_layer, first = own})
				}
			}
		}
		append(&active_groups, layers)
	}
	if any_multi {
		planned := plan_keys(active_groups[:], seen[:], allocator)
		if len(planned) != 0 {
			filter_groups_destroy(&discovered.filter_groups)
			discovered.filter_groups = filter_groups_with_planned_keys(planned, allocator)
		} else {
			planned_keys_destroy(&planned, allocator)
		}
	}

	// Cache transform results per `(source_layer, transform_chain)` so groups
	// sharing the same source layer and transforms only run them once per tile.
	chain_input := Transform_Chain_Input {
		tile_id        = input.id,
		primary_source = input.primary_source,
		primary_data   = data,
		aux_tiles      = input.aux_tiles,
		global_state   = &input.global_state.global_state_map if input.global_state != nil else nil,
		world          = input.world,
	}
	transform_cache := make([dynamic]Cached_Transform, allocator)
	defer {
		support.destroy_list(&transform_cache, cached_transform_destroy, allocator)
	}
	for layers in active_groups {
		// What a failed layout leaves; the group moves out at the end.
		group: Discovered_Group
		defer discovered_group_destroy(&group)
		base := mln_style.erased_layer_style_base(erased_evaluated_layer_style(layers.items[0]))
		if chain := source_transforms_for_layer(input.transforms, base.id); chain != nil {
			group.transformed = transform_cache_edits(
				&transform_cache,
				base.source_layer,
				chain,
				tile_layers,
				&chain_input,
				allocator,
			) or_return
		}

		layer_type := erased_evaluated_layer_entry(layers.items[0])
		if erased_layer_type_needs_resources(layer_type, layers.items) {
			overridden: Tile_Layers
			defer tile_layers_destroy(&overridden)
			source := tile_layers
			if group.transformed != nil {
				overridden = tile_layers_with_edits(tile_layers, support.arc_clone(group.transformed))
				source = &overridden
			}
			group.layout = erased_layer_type_create_layout(
				layer_type,
				layers.items,
				Layout_Parameters {
					bucket_parameters = &bucket_parameters,
					tile_layers = source,
					font_faces = input.font_faces,
					glyph_pbfs = input.glyph_pbfs,
					has_sprite_providers = input.params.has_sprite_providers,
					glyph_dependencies = &discovered.dependencies.glyphs,
					image_dependencies = &discovered.dependencies.images,
					layer_resource_dependencies = &discovered.dependencies.layer_resources,
					available_images = input.available_images,
					unavailable_images = &unavailable_images,
					filter_groups = &discovered.filter_groups,
				},
				allocator,
			) or_return
			// A type that needs resources lays out.
			assert(group.layout != nil, "a type that needs resources without a layout")
		}
		group.layers = support.arc_clone(layers)
		append(&discovered.groups, group)
		group = {}
	}

	ids := unavailable_images.ids.items
	unavailable_images = {}
	defer delete(ids)
	for id in ids {
		if id not_in discovered.dependencies.images {
			discovered.dependencies.images[strings.clone(id, allocator)] = image_request(.Icon)
		}
		mln_style.sorted_set_insert(&discovered.dependencies.unavailable_images, id)
	}
	return nil
}

// Builds the layouts of the groups that can need glyphs
// or images (`Layout_Type.needs_resources`),
// and records what they need. It builds no bucket. Returns memory from
// `allocator`; free it with `discovered_destroy`. The error lives in temp
// memory.
//
// The filter groups key what they keep by the addresses of the global state, the
// font faces and the available images of `input`, which must stay in place until
// `tile_layout_build` used the result up.
@(private)
discover :: proc(
	input: ^Layout_Input,
	allocator := context.allocator,
) -> (
	discovered: Discovered,
	err: mln_style.Error,
) {
	discovered = Discovered {
		groups        = make([dynamic]Discovered_Group, allocator),
		filter_groups = filter_groups_default(allocator),
		dependencies  = dependencies_default(allocator),
	}
	if err = discover_into(&discovered, input, allocator); err != nil {
		discovered_destroy(&discovered)
		return {}, err
	}
	return discovered, nil
}

// The body of `tile_layout_build` for a tile with data, `tile_layers`. The caller
// destroys what is left of `discovered`, and `built` where it fails.
@(private = "file")
build_into :: proc(
	built: ^Built,
	discovered: ^Discovered,
	input: ^Layout_Input,
	tile_layers: ^Tile_Layers,
	resolved: ^Resolved,
	allocator: runtime.Allocator,
) -> (
	err: mln_style.Error,
) {
	// Room for every layer of the groups, of which those with data keep it.
	layer_count := 0
	for &group in discovered.groups {
		layer_count += len(group.layers.items)
	}
	layout_buckets_destroy(&built.buckets)
	built.buckets = layout_buckets_with_capacity(layer_count, allocator)
	first_load := input.params.first_load
	bucket_parameters := layout_input_bucket_parameters(input)
	defer bucket_parameters_destroy(&bucket_parameters)

	waiting := make([dynamic]Waiting_Layout, allocator)
	defer {
		support.destroy_list(&waiting, waiting_layout_destroy)
	}
	for &slot in discovered.groups {
		group := slot
		slot = {}
		defer discovered_group_destroy(&group)
		layers := group.layers.items
		leader := mln_style.erased_layer_style_base(erased_evaluated_layer_style(layers[0]))
		layer_ids := make([]string, len(layers), allocator) // Each Borrowed: the index copies them.
		defer delete(layer_ids, allocator)
		for layer, i in layers {
			layer_ids[i] = mln_style.erased_layer_style_base(erased_evaluated_layer_style(layer)).id
		}
		feature_index_builder_set_bucket_layer_ids(&built.feature_index, leader.id, layer_ids)
		overridden: Tile_Layers
		defer tile_layers_destroy(&overridden)
		source := tile_layers
		if group.transformed != nil {
			feature_index_builder_set_transformed_layer(
				&built.feature_index,
				leader.id,
				support.arc_clone(group.transformed),
			)
			overridden = tile_layers_with_edits(tile_layers, support.arc_clone(group.transformed))
			source = &overridden
		}

		if group.layout == nil {
			// Layouts of groups that need no glyphs or images record nothing.
			glyph_dependencies := glyph_dependencies_default(allocator)
			defer glyph_dependencies_destroy(&glyph_dependencies)
			image_dependencies := make(Image_Dependencies, allocator)
			defer image_dependencies_destroy(&image_dependencies)
			layer_resource_dependencies := layout_resource_keys_make(allocator)
			defer mln_style.sorted_set_destroy(&layer_resource_dependencies)
			unavailable_images := mln_style.unavailable_images_make(allocator)
			defer mln_style.unavailable_images_destroy(&unavailable_images)
			group.layout = erased_layer_type_create_layout(
				erased_evaluated_layer_entry(layers[0]),
				layers,
				Layout_Parameters {
					bucket_parameters = &bucket_parameters,
					tile_layers = source,
					font_faces = input.font_faces,
					glyph_pbfs = input.glyph_pbfs,
					has_sprite_providers = input.params.has_sprite_providers,
					glyph_dependencies = &glyph_dependencies,
					image_dependencies = &image_dependencies,
					layer_resource_dependencies = &layer_resource_dependencies,
					available_images = input.available_images,
					unavailable_images = &unavailable_images,
					filter_groups = &discovered.filter_groups,
				},
				allocator,
			) or_return
		}
		// A group of a type that doesn't lay out has no bucket.
		if group.layout == nil {
			continue
		}
		layout := group.layout
		group.layout = nil
		if erased_layout_needs_resources(layout) {
			append(&waiting, Waiting_Layout{layout = layout, transformed = group.transformed})
			group.transformed = nil
		} else {
			erased_layout_build(
				layout,
				nil,
				source,
				built,
				&bucket_parameters,
				input.available_images,
				first_load,
			) or_return
		}
	}

	for &slot in waiting {
		layout := slot.layout
		slot.layout = nil
		overridden: Tile_Layers
		defer tile_layers_destroy(&overridden)
		source := tile_layers
		if slot.transformed != nil {
			overridden = tile_layers_with_edits(tile_layers, slot.transformed)
			slot.transformed = nil
			source = &overridden
		}
		erased_layout_build(
			layout,
			resolved,
			source,
			built,
			&bucket_parameters,
			input.available_images,
			first_load,
		) or_return
	}
	layout_buckets_shrink_to_fit(&built.buckets)
	return nil
}

// Builds every bucket and the feature index, from what `discover` made of
// the same `input` and what its dependencies resolved to. The feature index
// gets the groups that use no glyphs or images first, then the others,
// each in group order. Takes ownership of `discovered`, which must come from
// `allocator`, on every path. Returns memory from `allocator`; free it with
// `built_destroy`. The error lives in temp memory.
@(private)
tile_layout_build :: proc(
	discovered: Discovered,
	input: ^Layout_Input,
	resolved: ^Resolved,
	allocator := context.allocator,
) -> (
	built: Built,
	err: mln_style.Error,
) {
	discovered := discovered
	tile_layers, has_layers := &input.layers.?
	tile_data: Maybe(Tile_Tile_Data)
	if has_layers {
		tile_data = tile_tile_data_clone(tile_layers_data(tile_layers))
	}
	built = Built {
		buckets            = layout_buckets_with_capacity(0, allocator),
		feature_index      = feature_index_builder_make(tile_data, allocator),
		image_dependencies = make(Image_Dependencies, allocator),
		unavailable_images = mln_style.unavailable_images_make(allocator),
	}
	if has_layers {
		err = build_into(&built, &discovered, input, tile_layers, resolved, allocator)
	}
	discovered_destroy(&discovered)
	if err != nil {
		built_destroy(&built)
		return {}, err
	}
	return built, nil
}
