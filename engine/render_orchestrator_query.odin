package mln_engine

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// Rendered and source feature queries, symbol queries, and feature extensions.

// Distinct query pass modes for tile-backed layers.
//
// Flat, draped, and standing layers resolve screen coordinates differently
// against terrain, and 3D volume layers query along lines of sight rather
// than at sea level or on the ground surface.
@(private = "file")
Query_Mode :: enum {
	Flat,
	Flat_Volume,
	Draped,
	Draped_Volume,
	Standing,
}

@(private = "file", require_results)
query_mode_for_layer :: proc(layer: ^Render_Layer, has_terrain: bool) -> Query_Mode {
	terrain := render_layer_terrain(layer)
	volume := scene_geometry_uses_scene_depth(render_layer_geometry(layer))
	_, flat := terrain.(On_Terrain_Flat)
	if !has_terrain || flat {
		return .Flat_Volume if volume else .Flat
	} else if volume {
		return .Draped_Volume
	} else if on_terrain_stands(terrain) {
		return .Standing
	}
	return .Draped
}

@(private = "file", require_results)
query_mode_volume :: proc(self: Query_Mode) -> bool {
	return self == .Flat_Volume || self == .Draped_Volume
}

// The ground the mode's layers are queried on: nil for flat layers, and where
// `elevation` is nil. Borrows `elevation`.
@(private = "file", require_results)
query_mode_ground :: proc(self: Query_Mode, elevation: ^Terrain_Elevation) -> Maybe(Query_Ground) {
	if elevation == nil {
		return nil
	}
	switch self {
	case .Flat, .Flat_Volume:
		return nil
	case .Draped, .Draped_Volume:
		return Query_Ground{elevation = elevation}
	case .Standing:
		return Query_Ground{elevation = elevation, standing = true}
	}
	return nil
}

// The layers of one `Query_Mode`. Make it with `query_group_default`; free it
// with `query_group_destroy`. The ids and the layers are borrowed: valid for
// the query.
@(private = "file")
Query_Group :: struct {
	layers:    Query_Layers, // Owned: the map.
	// The layers that draw each source. A source's tiles answer for these
	// only, whatever buckets they still hold of a layer that has left it.
	of_source: mln_style.Sorted_Map(string, Query_Layers), // Owned: the maps.
}

// No layers. Returns memory from `allocator`; free it with
// `query_group_destroy`.
@(private = "file", require_results)
query_group_default :: proc(allocator := context.allocator) -> Query_Group {
	return {
		layers = make(Query_Layers, allocator),
		of_source = mln_style.sorted_map_make(
			string,
			Query_Layers,
			nil,
			proc(layers: ^Query_Layers) {delete(layers^)},
			allocator = allocator,
		),
	}
}

@(private = "file")
query_group_destroy :: proc(self: ^Query_Group) {
	delete(self.layers)
	mln_style.sorted_map_destroy(&self.of_source)
	self^ = {}
}

// The global state that the last update's style expressions read, nil before
// the first update. Borrowed: valid for the query.
@(private = "file", require_results)
global_state_of :: proc(self: ^Render_Orchestrator) -> ^mln_style.Global_State_Map {
	return &self.global_state.global_state_map if self.global_state != nil else nil
}

// Adds `layer`, unless `layers` has one of its id.
@(private = "file")
add_query_layer :: proc(layers: ^Query_Layers, layer: ^Render_Layer) {
	id := render_layer_id(layer)
	if id not_in layers {
		layers[id] = layer
	}
}

// Frees the features of one bucket that the collision index found.
@(private = "file")
symbol_features_destroy :: proc(features: [dynamic]Indexed_Subfeature) {
	support.destroy_all(features[:], indexed_subfeature_destroy)
	delete(features)
}

// The features of `layer_id` in `results`, an empty list at first. Borrowed:
// valid until `results` changes.
@(private = "file", require_results)
results_entry :: proc(results: ^Query_Results, layer_id: string, allocator: runtime.Allocator) -> ^[dynamic]Found {
	if layer_id not_in results {
		results[strings.clone(layer_id, allocator)] = make([dynamic]Found, allocator)
	}
	return &results[layer_id]
}

// Adds each layer's features of `more` after those `results` has of it. Takes
// ownership of what `more` holds, which is from `allocator` as `results`' is,
// and leaves it nil.
@(private = "file")
extend_results :: proc(results: ^Query_Results, more: ^Query_Results, allocator: runtime.Allocator) {
	for layer_id, found in more {
		if known, ok := &results[layer_id]; ok {
			append(known, ..found[:])
			delete(found)
			delete(layer_id, allocator)
		} else {
			results[layer_id] = found
		}
	}
	delete(more^)
	more^ = nil
}

// Takes the features of `layer_id` out of `results`: the caller owns them.
@(private = "file")
remove_results :: proc(
	results: ^Query_Results,
	layer_id: string,
	allocator: runtime.Allocator,
) -> (
	found: [dynamic]Found,
	ok: bool,
) {
	if layer_id not_in results {
		return nil, false
	}
	owned_id, features := delete_key(results, layer_id)
	delete(owned_id, allocator)
	return features, true
}

// Queries the rendered features in `geometry`. An error if the query fails
// (a malformed tile), which lives in temp memory. Returns memory from
// `allocator`: free each feature with `tile_feature_destroy`, then the list.
@(private)
render_orchestrator_query_rendered_features :: proc(
	self: ^Render_Orchestrator,
	geometry: []Screen_Coordinate,
	options: ^Rendered_Query_Options,
	allocator := context.allocator,
) -> (
	features: [dynamic]Tile_Feature,
	err: mln_style.Error,
) {
	context.allocator = self.allocator
	// A query answers from the layouts that arrived since the update.
	render_orchestrator_receive_tiles(self)
	layers := make(Query_Layers, self.allocator)
	defer delete(layers)
	if layer_ids, ok := &options.layer_ids.?; ok {
		if self.style != nil {
			for id in layer_ids {
				style_index := mln_style.style_layer_index(&self.style.style, id) or_continue
				index := render_orchestrator_render_index_of(self, style_index) or_continue
				add_query_layer(&layers, self.layers[index])
			}
		}
	} else {
		for layer in self.layers {
			add_query_layer(&layers, layer)
		}
	}

	return render_orchestrator_query_rendered_features_in(self, geometry, options, &layers, allocator)
}

// Adds the symbols of `symbol_layers` whose placed shapes `geometry` touches to
// `results_by_layer`, but not those that the ground in front of them hides,
// over `ground` (nil for none) where the map has terrain. What it adds is from
// `allocator`, that of `results_by_layer`.
@(private = "file")
render_orchestrator_query_rendered_symbols :: proc(
	self: ^Render_Orchestrator,
	results_by_layer: ^Query_Results,
	geometry: []Screen_Coordinate,
	ground: ^Terrain_Elevation,
	symbol_layers: ^Query_Layers,
	options: ^Rendered_Query_Options,
	allocator := context.allocator,
) -> mln_style.Error {
	if len(symbol_layers) == 0 {
		return nil
	}
	index := &self.placements.controller.placement.collision_index
	Env :: struct {
		view:   ^View,
		ground: ^Terrain_Elevation,
		index:  ^Collision_Index,
	}
	env := Env{&self.view, ground, index}
	rendered_symbols := collision_index_query_rendered(
		index,
		geometry,
		proc(feature: ^Indexed_Subfeature, env: ^Env) -> bool {
			stands_at, stands := feature.stands_at.?
			if env.ground == nil || !stands {
				return true
			}
			data, err := collision_index_query_data(env.index, feature.bucket_instance_id)
			if err != nil {
				return true
			}
			tile_ground := Tile_Ground {
				ground = env.ground,
				tile   = overscaled_tile_id_to_unwrapped(data.tile_id),
			}
			return tile_ground_visibility(&tile_ground, env.view, stands_at.point, stands_at.height) >= 0.5
		},
		&env,
		allocator,
	)
	defer {
		for _, features in rendered_symbols {
			symbol_features_destroy(features)
		}
		delete(rendered_symbols)
	}
	bucket_query_data := make([dynamic]^Retained_Query_Data, 0, len(rendered_symbols), self.allocator)
	defer delete(bucket_query_data)
	for bucket_instance_id in rendered_symbols {
		data, err := collision_index_query_data(index, bucket_instance_id)
		if message, failed := err.?; failed {
			return mln_style.error_failed(message)
		}
		append(&bucket_query_data, data)
	}
	// Symbols sort only within their bucket, so the buckets go in the
	// order of their tiles for a predictable order of all of them.
	mln_style.sort_by(bucket_query_data[:], proc(a, b: ^^Retained_Query_Data) -> slice.Ordering {
		x, y := a^.tile_id, b^.tile_id
		order := slice.cmp(x.canonical.z, y.canonical.z)
		if order == .Equal {
			order = slice.cmp(x.canonical.y, y.canonical.y)
		}
		if order == .Equal {
			order = slice.cmp(x.wrap, y.wrap)
		}
		if order == .Equal {
			order = slice.cmp(x.canonical.x, y.canonical.x)
		}
		return order
	})

	for query_data in bucket_query_data {
		feature_index := query_data.feature_index
		if feature_index == nil {
			continue
		}
		_, symbol_features := delete_key(&rendered_symbols, query_data.bucket_instance_id)
		defer symbol_features_destroy(symbol_features)
		source := &self.tile_store.sources[query_data.source]
		selection := Feature_Selection {
			layers        = symbol_layers,
			options       = options,
			global_state  = global_state_of(self),
			tile_id       = query_data.tile_id,
			feature_state = &source.info.feature_state if source != nil else nil,
			world         = view_world(&self.view),
		}
		sort_order: Maybe([]int)
		if query_data.feature_sort_order != nil {
			sort_order = query_data.feature_sort_order.items
		}
		bucket_symbols := query_feature_index_lookup_symbol_features(
			feature_index,
			symbol_features[:],
			&selection,
			sort_order,
			allocator,
		) or_return

		extend_results(results_by_layer, &bucket_symbols, allocator)
	}
	return nil
}

// Adds what `geometry` hits of what `layers` show other than their tiles'
// features (`hit_frame` of a `Layer_Type`), as of the last update, over
// `ground` (nil for none) where the map has terrain, that the query's filter
// takes, placed in a tile that holds each feature's geometry. What it adds is
// from `allocator`, that of `results_by_layer`.
@(private = "file")
render_orchestrator_query_frame_hits :: proc(
	self: ^Render_Orchestrator,
	results_by_layer: ^Query_Results,
	geometry: []Screen_Coordinate,
	ground: ^Terrain_Elevation,
	layers: ^Query_Layers,
	options: ^Rendered_Query_Options,
	allocator := context.allocator,
) {
	context_ := mln_style.Evaluation_Context {
		zoom         = view_zoom(&self.view),
		global_state = global_state_of(self),
	}
	hits := make([dynamic]Tile_Feature, allocator)
	defer {
		support.destroy_list(&hits, tile_feature_destroy)
	}
	for id, layer in layers {
		render_layer_hit_frame(layer, &self.view, geometry, ground, &hits)
		if filter, ok := &options.filter.?; ok {
			kept := 0
			for &hit in hits {
				feature := tile_feature_to_geojson_feature(&hit, allocator)
				defer mln_style.feature_destroy(&feature, allocator)
				tile: mln_style.Canonical_Tile_ID
				placed := context_
				if feature_geometry, has_geometry := &feature.geometry.?; has_geometry {
					tile = tile_holding(feature_geometry)
					placed.canonical = &tile
				}
				view := mln_style.geo_json_feature_placed(&feature, placed)
				defer mln_style.geo_json_feature_destroy(&view)
				cx := mln_style.evaluation_context_with_geo_json_feature(placed, &view)
				if !mln_style.filter_evaluate(filter, &cx) {
					tile_feature_destroy(&hit)
					continue
				}
				moved := hit
				hit = {}
				hits[kept] = moved
				kept += 1
			}
			resize(&hits, kept)
		}
		if len(hits) == 0 {
			continue
		}
		source := mln_style.erased_layer_style_base(render_layer_base(layer).style).source
		found := results_entry(results_by_layer, id, allocator)
		for &hit in hits {
			delete(hit.source, hit.allocator)
			hit.source = strings.clone(source, hit.allocator)
			append(found, found_from_feature(hit))
		}
		clear(&hits)
	}
}

// The query of `layers` alone. The error lives in temp memory. Returns memory
// from `allocator`, as `render_orchestrator_query_rendered_features` does.
@(private = "file")
render_orchestrator_query_rendered_features_in :: proc(
	self: ^Render_Orchestrator,
	geometry: []Screen_Coordinate,
	options: ^Rendered_Query_Options,
	layers: ^Query_Layers,
	allocator := context.allocator,
) -> (
	features: [dynamic]Tile_Feature,
	err: mln_style.Error,
) {
	elevation := self.terrain.elevation
	groups: [Query_Mode]Query_Group
	for &group in groups {
		group = query_group_default(self.allocator)
	}
	defer for &group in groups {
		query_group_destroy(&group)
	}
	symbol_layers := make(Query_Layers, self.allocator)
	defer delete(symbol_layers)
	for id, layer in layers {
		if !render_layer_needs_rendering(layer) || !render_layer_supports_zoom(layer, self.zoom_history.last_zoom) {
			continue
		}
		base := render_layer_base(layer)
		if erased_layer_type_places(erased_evaluated_layer_entry(base.evaluated_properties)) {
			symbol_layers[id] = layer
		}
		mode := query_mode_for_layer(layer, elevation != nil)
		group := &groups[mode]
		group.layers[id] = layer
		source_id := mln_style.erased_layer_style_base(base.style).source
		if source_id != "" {
			of_source := mln_style.entry_or_insert_with(
				mln_style.sorted_map_entry(&group.of_source, source_id),
				proc(self: ^Render_Orchestrator) -> Query_Layers {
					return make(Query_Layers, self.allocator)
				},
				self,
			)
			of_source[id] = layer
		}
	}

	proj_matrix := view_projection_matrix_with(&self.view, view_near_z(&self.view), false)
	// Traced once for every source. Symbols are found where they were
	// placed, on the screen, so they take the geometry as it is.
	traced := query_screen_geometry(&self.view, geometry, elevation != nil)
	results_by_layer := make(Query_Results, allocator)
	defer query_results_destroy(&results_by_layer, allocator)
	for &group, mode in groups {
		if len(group.layers) == 0 {
			continue
		}
		volume := query_mode_volume(mode)
		ground := query_mode_ground(mode, elevation)
		near_distance := view_near_z(&self.view)
		if volume && !view_is_globe(&self.view) {
			near_distance, _ = view_volume_clip_distances(&self.view, ground != nil)
		}
		of_source := mln_style.sorted_map_iter(&group.of_source)
		for source_id, source_layers in mln_style.sorted_map_iter_next(&of_source) {
			source := render_orchestrator_source_tiles(self, source_id)
			if source == nil {
				continue
			}
			query := Rendered_Feature_Query {
				// A volume tests the projected mesh against the original
				// screen polygon. The ground trace only bounds its candidates.
				screen        = geometry if volume else traced,
				ground        = ground,
				near_distance = near_distance,
				view          = &self.view,
				layers        = source_layers,
				options       = options,
				global_state  = global_state_of(self),
				proj_matrix   = &proj_matrix,
			}
			found := source_tiles_query_rendered_features(source, &query, traced, volume, allocator) or_return
			// A layer draws one source, so no source finds a layer of another.
			extend_results(&results_by_layer, &found, allocator)
		}
	}

	render_orchestrator_query_rendered_symbols(
		self,
		&results_by_layer,
		geometry,
		elevation,
		&symbol_layers,
		options,
		allocator,
	) or_return
	for &group in groups {
		if len(group.layers) != 0 {
			render_orchestrator_query_frame_hits(
				self,
				&results_by_layer,
				geometry,
				elevation,
				&group.layers,
				options,
				allocator,
			)
		}
	}

	features = make([dynamic]Tile_Feature, allocator)
	if len(results_by_layer) == 0 {
		return features, nil
	}

	// The results go from the topmost style layer down, except that the
	// 3D layers' features go nearest the camera first: at each 3D layer's
	// place go those of it and the 3D layers above it, nearest first, until
	// the nearest left is of a 3D layer below it.
	style_layers: []mln_style.Layer
	if self.style != nil {
		style_layers = self.style.style.layers.layers[:]
	}
	is_volume :: proc(groups: ^[Query_Mode]Query_Group, id: string) -> bool {
		return id in groups[.Flat_Volume].layers || id in groups[.Draped_Volume].layers
	}
	is_active :: proc(groups: ^[Query_Mode]Query_Group, id: string) -> bool {
		for &group in groups {
			if id in group.layers {
				return true
			}
		}
		return false
	}
	// A 3D layer's feature, with its layer's place and id.
	Volume :: struct {
		index: int,
		id:    string, // Borrowed: valid for the query.
		found: Found, // Owned.
	}
	// The 3D layers' features, by their layer's place, nearest first;
	// those as near as each other in their layers' order.
	volumes := make([dynamic]Volume, self.allocator)
	next_volume := 0
	defer {
		for &volume in volumes[next_volume:] {
			found_destroy(&volume.found)
		}
		delete(volumes)
	}
	#reverse for &style_layer, index in style_layers {
		id := mln_style.layer_id(&style_layer)
		if !is_volume(&groups, id) {
			continue
		}
		found := remove_results(&results_by_layer, id, allocator) or_continue
		for item in found {
			append(&volumes, Volume{index, id, item})
		}
		delete(found)
	}
	mln_style.sort_by(volumes[:], proc(a, b: ^Volume) -> slice.Ordering {
		distance_a := a.found.distance.? or_else math.INF_F64
		distance_b := b.found.distance.? or_else math.INF_F64
		return support.total_cmp(distance_a, distance_b)
	})
	push :: proc(result: ^[dynamic]Tile_Feature, id: string, found: Found) {
		feature := found.feature
		delete(feature.layer, feature.allocator)
		feature.layer = strings.clone(id, feature.allocator)
		append(result, feature)
	}
	#reverse for &style_layer, index in style_layers {
		id := mln_style.layer_id(&style_layer)
		if !is_active(&groups, id) {
			continue
		}
		if is_volume(&groups, id) {
			for next_volume < len(volumes) && volumes[next_volume].index >= index {
				nearest := volumes[next_volume]
				next_volume += 1
				push(&features, nearest.id, nearest.found)
			}
		} else if found, ok := remove_results(&results_by_layer, id, allocator); ok {
			for item in found {
				push(&features, id, item)
			}
			delete(found)
		}
	}

	return features, nil
}

// A copy of the placed symbols' data (the placement is shared). Returns
// memory from `allocator`: free each item with `placed_symbol_data_destroy`,
// then the list.
@(private, require_results)
render_orchestrator_placed_symbols_data :: proc(
	self: ^Render_Orchestrator,
	allocator := context.allocator,
) -> []Placed_Symbol_Data {
	placed := placements_placed_symbols_data(&self.placements)
	copied := make([dynamic]Placed_Symbol_Data, 0, len(placed), allocator)
	for &data in placed {
		append(&copied, placed_symbol_data_clone(&data, allocator))
	}
	return copied[:]
}

// Queries the features of the source `source_id`. The error and the memory:
// as `render_orchestrator_query_rendered_features`.
@(private)
render_orchestrator_query_source_features :: proc(
	self: ^Render_Orchestrator,
	source_id: string,
	options: ^Source_Query_Options,
	allocator := context.allocator,
) -> (
	features: [dynamic]Tile_Feature,
	err: mln_style.Error,
) {
	context.allocator = self.allocator
	render_orchestrator_receive_tiles(self)
	source := render_orchestrator_source_tiles(self, source_id)
	if source == nil {
		return make([dynamic]Tile_Feature, allocator), nil
	}

	return source_tiles_query_source_features(
		source,
		options,
		global_state_of(self),
		view_world(&self.view),
		allocator,
	)
}

// Queries a feature extension of the source `source_id`; a null value
// for a source the style doesn't have. `args` is nil for none. The error lives
// in temp memory. Returns memory from `allocator`; free it with
// `feature_extension_value_destroy`.
@(private)
render_orchestrator_query_feature_extensions :: proc(
	self: ^Render_Orchestrator,
	source_id: string,
	feature: ^Tile_Feature,
	extension: string,
	extension_field: string,
	args: ^mln_style.Property_Map,
	allocator := context.allocator,
) -> (
	value: Feature_Extension_Value,
	err: mln_style.Error,
) {
	context.allocator = self.allocator
	source := render_orchestrator_render_source(self, source_id)
	if source == nil {
		return {}, nil
	}
	style_source := &render_source_base(source).style_source
	source_type := registry_source_type(self.registry, mln_style.source_info(style_source).name)
	if source_type == nil {
		return {}, nil
	}
	return erased_source_type_query_feature_extension(
		source_type,
		style_source,
		feature,
		extension,
		extension_field,
		args,
		allocator,
	)
}
