#+test
#+private file
package mln_engine

// A layer's worker-side contracts: a `Geometry_List`'s identity and count, the
// erased bucket, a layout's selection and what a tile's contents hold for an
// input.

import "core:slice"
import "core:strings"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

@(test)
port__layer_bucket_geometry__a_moved_vector_keeps_its_count_and_identity :: proc(t: ^testing.T) {
	testkit.begin(t)
	vec := geometry_list_default(u16)
	defer geometry_list_destroy(&vec)
	testing.expect(t, geometry_list_is_empty(&vec))
	append(geometry_list_values(&vec), 7, 8, 9)
	copy_ := geometry_list_clone(&vec)
	defer geometry_list_destroy(&copy_)
	testing.expect_value(t, copy_.key, vec.key)
	other := geometry_list_make(slice.clone_to_dynamic([]u16{7, 8, 9}))
	defer geometry_list_destroy(&other)
	testing.expect(t, other.key != vec.key)
	testing.expect(t, geometry_list_equal(&vec, &other))

	geometry_list_discard(&vec)
	testing.expect(t, geometry_list_is_moved(&vec))
	testing.expect_value(t, geometry_list_len(&vec), 3)
	testing.expect_value(t, len(geometry_list_data(&vec)), 0)
	testing.expect_value(t, vec.key, copy_.key)
	testing.expect(t, !geometry_list_equal(&vec, &other))
	geometry_list_discard(&vec)
	testing.expect_value(t, geometry_list_len(&vec), 3)
}

@(test)
port__layer_bucket_geometry__a_vector_reads_back_with_a_new_identity :: proc(t: ^testing.T) {
	testkit.begin(t)
	vec := geometry_list_make(slice.clone_to_dynamic([][2]i16{{1, -2}, {3, 4}}))
	defer geometry_list_destroy(&vec)
	w := mln_wire.writer_make(context.temp_allocator)
	geometry_list_write(&vec, &w)
	bytes_, err := mln_wire.writer_finish(w)
	testing.expect(t, err == nil)
	r := mln_wire.Reader {
		bytes = bytes_[:],
	}
	read, ok := geometry_list_read(Geometry_List([2]i16), &r)
	testing.expect(t, ok)
	defer geometry_list_destroy(&read)
	testing.expect(t, geometry_list_equal(&vec, &read))
	testing.expect(t, read.key != vec.key)
}

// A bucket that owns memory and holds the binders of one layer.
Owning_Bucket :: struct {
	name:    string, // Owned.
	binders: Layer_Binders(Counting_Binders), // Owned.
}

// Binders that count the feature-state rewrites of their values, and keep what
// they were last populated with.
Counting_Binders :: struct {
	rewrites:  int,
	populated: Populate_Context,
}

@(rodata)
counting_binders_type := Paint_Binders_Type(Counting_Binders, struct {}) {
	depends_on_feature_state = proc(self: ^Counting_Binders) -> bool {return true},
	feature_state = proc(self: ^Counting_Binders, states: ^Feature_States, layer: ^Tile_Layer) {self.rewrites += 1},
	populate = proc(self: ^Counting_Binders, cx: ^Populate_Context) {self.populated = cx^},
}

@(rodata)
owning_bucket_type := Bucket_Type(Owning_Bucket) {
	upload = proc(self: ^Owning_Bucket, up: ^Upload) {
		upload_binders(up, &self.binders, &counting_binders_type)
	},
	max_elevation = proc(self: ^Owning_Bucket) -> f32 {return f32(len(self.name))},
	min_elevation = proc(self: ^Owning_Bucket, layer_id: string) -> f32 {return -2.0 if layer_id == "a" else 0.0},
	clone = proc(self: ^Owning_Bucket) -> Owning_Bucket {
		return {name = strings.clone(self.name), binders = layer_binders_clone(&self.binders, nil)}
	},
	destroy = proc(self: ^Owning_Bucket) {
		delete(self.name)
		layer_binders_destroy(&self.binders)
	},
	write = proc(self: ^Owning_Bucket, w: ^mln_wire.Writer) {mln_wire.string_write(&self.name, w)},
	read = proc(r: ^mln_wire.Reader) -> (value: Owning_Bucket, ok: bool) {
		name := mln_wire.string_read(string, r) or_return
		return {name = name, binders = layer_binders_default(Counting_Binders, nil)}, true
	},
}

owning_bucket :: proc(name: string) -> Owning_Bucket {
	binders := layer_binders_default(Counting_Binders, nil)
	append(&binders.layers, Layer_Binders_Layer(Counting_Binders){strings.clone("a"), {}})
	return {name = strings.clone(name), binders = binders}
}

@(test)
port__layer_bucket__an_erased_bucket_gets_back_to_its_type_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	Other :: struct {
		name: string,
	}
	erased := erase(owning_bucket("roads"), &owning_bucket_type)
	defer erased_bucket_destroy(erased)
	bucket := erased_bucket_downcast_ref(Owning_Bucket, erased)
	if !testing.expect(t, bucket != nil) {
		return
	}
	testing.expect_value(t, bucket.name, "roads")
	testing.expect(t, erased_bucket_downcast_ref(Other, erased) == nil)
	testing.expect(t, dynamic_bucket(erased) == nil)
	testing.expect(t, dynamic_bucket(erased) == nil)
	testing.expect(t, erased_bucket_needs_upload(erased))
	testing.expect_value(t, erased_bucket_max_elevation(erased), 5.0)
	testing.expect_value(t, erased_bucket_min_elevation(erased, "a"), -2.0)
	testing.expect_value(t, erased_bucket_min_elevation(erased, "b"), 0.0)

	w := mln_wire.writer_make(context.temp_allocator)
	erased_bucket_write_wire(erased, &w)
	bytes_, err := mln_wire.writer_finish(w)
	testing.expect(t, err == nil)
	r := mln_wire.Reader {
		bytes = bytes_[:],
	}
	layout := Layout_Type(struct {}, mln_style.Circle, Owning_Bucket) {
		bucket_type = &owning_bucket_type,
	}
	read, ok := input_find_read_bucket(Features(struct {}, mln_style.Circle, Owning_Bucket), &layout, &r)
	if !testing.expect(t, ok) {
		return
	}
	defer erased_bucket_destroy(read)
	testing.expect_value(t, erased_bucket_downcast_ref(Owning_Bucket, read).name, "roads")
	testing.expect(t, erased_bucket_id(read) != erased_bucket_id(erased))
}

@(test)
port__layer_bucket__feature_state_rewrites_the_named_layers_binders :: proc(t: ^testing.T) {
	testkit.begin(t)
	erased := erase(owning_bucket("roads"), &owning_bucket_type)
	defer erased_bucket_destroy(erased)
	states: Feature_States
	layer: Tile_Layer
	testing.expect(t, !erased_bucket_set_feature_state(erased, &states, &layer, "b"))
	testing.expect(t, erased_bucket_set_feature_state(erased, &states, &layer, "a"))
	bucket := erased_bucket_downcast_ref(Owning_Bucket, erased)
	testing.expect_value(t, layer_binders_get(&bucket.binders, "a").rewrites, 1)
}

@(test)
port__layer_bucket__a_stored_copy_keeps_the_identity :: proc(t: ^testing.T) {
	testkit.begin(t)
	stored := bucket_stored_make(owning_bucket("roads"), &owning_bucket_type)
	defer bucket_stored_destroy(&stored)
	copy_ := bucket_stored_clone(&stored)
	defer bucket_stored_destroy(&copy_)
	testing.expect_value(t, copy_.id, stored.id)
	testing.expect_value(t, copy_.bucket.name, "roads")
	testing.expect(t, raw_data(copy_.bucket.name) != raw_data(stored.bucket.name))
	testing.expect(t, erased_bucket_downcast_ref(Owning_Bucket, &copy_.erased_bucket) == &copy_.bucket)
}

@(test)
port__layer_layout__a_selection_skips_the_dropped_features :: proc(t: ^testing.T) {
	testkit.begin(t)
	edits := make([dynamic]Transformed_Features_Edit)
	append(&edits, Transformed_Features_Edit{2, Feature_Edit_Dropped{}})
	matched := make([dynamic]u64)
	append(&matched, 0b10110)
	selection := Selection {
		selected = Selected(matched),
		dropped  = support.arc_create(
			Transformed_Features{edits = edits, has_drops = true},
			transformed_features_destroy,
		),
	}
	defer selection_destroy(&selection)
	found := make([dynamic]int, context.temp_allocator)
	candidates := selection_candidates(&selection, 6)
	for index in candidates_next(&candidates) {
		append(&found, index)
	}
	testing.expect(t, slice.equal(found[:], []int{1, 4}))
	testing.expect(t, !selection_may_select(&selection, 0))
	testing.expect(t, selection_may_select(&selection, 1))
	testing.expect(t, !selection_may_select(&selection, 2))
	// A selection that something answered evaluates no feature again.
	testing.expect(t, selection_selects(&selection, nil))

	selected_destroy(&selection.selected.?)
	selection.selected = nil
	clear(&found)
	candidates = selection_candidates(&selection, 4)
	for index in candidates_next(&candidates) {
		append(&found, index)
	}
	testing.expect(t, slice.equal(found[:], []int{0, 1, 3}))
}

@(test)
port__layer_layout__an_image_is_asked_for_as_all_of_its_uses :: proc(t: ^testing.T) {
	testkit.begin(t)
	images := make(Image_Dependencies)
	defer image_dependencies_destroy(&images)
	cx := Layout_Cx(mln_style.Circle) {
		parameters = {image_dependencies = &images},
	}
	layout_cx_need_image(&cx, "pin", .Icon)
	layout_cx_need_image(&cx, "pin", .Pattern)
	layout_cx_need_image(&cx, "stone", .Pattern)
	testing.expect_value(t, len(images), 2)
	testing.expect_value(t, images["pin"], Image_Request{icon = true, pattern = true, scale = 1})
	testing.expect_value(t, images["stone"], image_request(.Pattern))

	// An icon that placement reports, for a style without sprite providers and with
	// them, at the density of the display.
	layout_cx_need_placed_icon(&cx, "plain", 3.0)
	testing.expect_value(t, images["plain"], image_request(.Icon))
	bucket_parameters := Bucket_Parameters {
		pixel_ratio = 2.0,
	}
	cx.parameters.bucket_parameters = &bucket_parameters
	cx.parameters.has_sprite_providers = true
	layout_cx_need_placed_icon(&cx, "placed", 3.0)
	testing.expect_value(t, images["placed"], image_request_placed_icon(4))
	layout_cx_need_image(&cx, "placed", .Icon)
	testing.expect_value(t, images["placed"], Image_Request{icon = true, scale = 4})
	testing.expect(t, image_request_covers(images["placed"], image_request_placed_icon(2)))
	testing.expect(t, !image_request_covers(images["placed"], image_request(.Pattern)))
}

@(test)
port__layer_tile_input__an_input_finds_its_own_kind_of_contents :: proc(t: ^testing.T) {
	testkit.begin(t)
	raster := Contents(Raster_Contents{id = simple_identity_make()})
	dem := Contents(Dem_Contents{})
	image := Image_Tile {
		id = simple_identity_make(),
		quad = {warp = {1.0, 2.0, 3.0, 0.0}},
	}

	data, place, found := input_find_find(Raster_Tiles, &raster, "a")
	testing.expect(t, found)
	testing.expect_value(t, place, View_Place(View_Place_Own{}))
	testing.expect_value(t, raster_tile_id(data), Image_Id(raster.(Raster_Contents).id))
	testing.expect_value(t, raster_tile_quad(data), IMAGE_QUAD_TILE)
	_, _, found = input_find_find(Raster_Tiles, &dem, "a")
	testing.expect(t, !found)
	data, _, found = input_find_find(Raster_Tiles, &image, "a")
	testing.expect(t, found)
	testing.expect_value(t, raster_tile_id(data), Image_Id(image.id))
	testing.expect_value(t, raster_tile_quad(data), image.quad)
	testing.expect(t, raster_tile_pixels(data) == nil)

	dem_data, _, dem_found := input_find_find(Dem_Tiles, &dem, "a")
	testing.expect(t, dem_found && dem_data == &dem.(Dem_Contents))
	_, _, dem_found = input_find_find(Dem_Tiles, &raster, "a")
	testing.expect(t, !dem_found)
	_, _, dem_found = input_find_find(Dem_Tiles, &image, "a")
	testing.expect(t, !dem_found)

	r := mln_wire.Reader{}
	_, read := input_find_read_bucket(No_Tiles, {}, &r)
	testing.expect(t, !read)
	testing.expect_value(t, string(mln_wire.reader_error(&r)), "a bucket of a layer type that doesn't lay out")
}

@(test)
port__layer_bucket_geometry__an_upload_moves_a_vector_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			geometry := bucket_geometry_default()
			defer bucket_geometry_destroy(&geometry)
			geometry.sparse = true
			resources := Resources {
				gpu      = gpu,
				context_ = context_,
			}
			upload := upload_geometry(&geometry, &resources)
			testing.expect(t, upload_sparse(&upload))
			testing.expect(t, upload_caps(&upload) == &context_.caps)

			later := geometry_list_make(slice.clone_to_dynamic([][2]i16{{5, 6}}))
			defer geometry_list_destroy(&later)
			vec := geometry_list_make(slice.clone_to_dynamic([][2]i16{{1, 2}, {3, 4}}))
			defer geometry_list_destroy(&vec)
			copy_ := geometry_list_clone(&vec)
			defer geometry_list_destroy(&copy_)
			indexes := geometry_list_make(slice.clone_to_dynamic([]u16{0, 1, 0}))
			defer geometry_list_destroy(&indexes)

			halves :: proc(data: [][2]i16) -> [dynamic]i16 {
				made := make([dynamic]i16)
				for v in data {
					append(&made, v.x)
				}
				return made
			}
			upload_derive(&upload, &vec, halves)
			first_derived, first_derived_ok := derived_vertices(&geometry, &vec)
			defer vertex_buffer_destroy(&first_derived)
			upload_derive(&upload, &copy_, halves)
			// The later identity, `vec`'s, goes in first: the entries stay in key order.
			upload_list(&upload, &vec)
			first, first_ok := bucket_vertices(&geometry, &vec)
			defer vertex_buffer_destroy(&first)
			upload_list(&upload, &later)
			upload_list(&upload, &copy_)
			more_indexes := geometry_list_clone(&indexes)
			defer geometry_list_destroy(&more_indexes)
			upload_indexes(&upload, &indexes)
			first_indexes, first_indexes_ok := bucket_indexes(&geometry, &indexes)
			defer store_shared_destroy(&first_indexes)
			upload_indexes(&upload, &more_indexes)
			testing.expect(t, first_ok && first_derived_ok && first_indexes_ok)
			testing.expect(t, geometry_list_is_moved(&more_indexes))
			testing.expect(t, geometry_list_is_moved(&vec) && geometry_list_is_moved(&copy_))
			testing.expect_value(t, geometry_list_len(&copy_), 2)

			clone := bucket_geometry_clone(&geometry)
			bucket_geometry_destroy(&geometry)
			geometry = clone
			reserve(&geometry.vertices.entries, 40)
			bucket_geometry_shrink(&geometry)
			testing.expect_value(t, cap(geometry.vertices.entries), 2)
			of_vec, ok := bucket_vertices(&geometry, &vec)
			defer vertex_buffer_destroy(&of_vec)
			of_copy, of_copy_ok := bucket_vertices(&geometry, &copy_)
			defer vertex_buffer_destroy(&of_copy)
			of_later, of_later_ok := bucket_vertices(&geometry, &later)
			defer vertex_buffer_destroy(&of_later)
			derived, derived_ok := derived_vertices(&geometry, &vec)
			defer vertex_buffer_destroy(&derived)
			of_indexes, of_indexes_ok := bucket_indexes(&geometry, &indexes)
			defer store_shared_destroy(&of_indexes)
			testing.expect(t, ok && of_copy_ok && of_later_ok && derived_ok && of_indexes_ok)
			testing.expect(t, vertex_buffer_equal(&of_vec, &of_copy) && vertex_buffer_equal(&of_vec, &first))
			testing.expect(t, vertex_buffer_equal(&derived, &first_derived))
			testing.expect(t, store_shared_equal(&of_indexes, &first_indexes))
			testing.expect_value(t, of_vec.count, 2)
			testing.expect_value(t, of_later.count, 1)
			testing.expect_value(t, derived.count, 2)
			geometry.sparse = false
			testing.expect(t, !upload_sparse(&upload))
		},
	)
}

// Three points, whose ids are 1, 2 and 3. Free them with
// `tile_tile_data_destroy`.
points :: proc() -> Tile_Tile_Data {
	features := make([dynamic]Geo_Json_Feature)
	for id in u64(1) ..= 3 {
		append(
			&features,
			Geo_Json_Feature {
				geometry = geo_types.Geometry(i16)(geo_types.Point(i16){{i16(id) * 100, 100}}),
				properties = mln_style.shared_property_map_create({}),
				id = id,
				destroy_p = mln_style.shared_property_map_release,
			},
		)
	}
	return shared_geo_json_features_create(features)
}

// A new strong reference; release it with `erased_evaluated_layer_release`.
json_layer :: proc(t: ^testing.T, text: string, loc := #caller_location) -> ^Erased_Evaluated_Layer {
	value, err := serde_json.from_str(text)
	testing.expectf(t, err == nil, "%v in %s", err, text, loc = loc)
	return layer(value)
}

// A tile at 2/1/1, laid out for zoom 3 with the global state `g`: `on`. Free it
// with `bucket_parameters_destroy`.
test_bucket_parameters :: proc() -> Bucket_Parameters {
	state := mln_style.sorted_map_make(string, mln_style.Feature_Value, proc(key: ^string) {
		delete(key^)
	}, proc(value: ^mln_style.Feature_Value) {
		mln_style.feature_value_destroy(value)
	})
	mln_style.sorted_map_insert(&state, strings.clone("g"), mln_style.Feature_Value(strings.clone("on")))
	return {
		tile_id = overscaled_tile_id_with_zxy(3, 0, 2, 1, 1),
		pixel_ratio = 2.0,
		global_state = support.arc_create(
			mln_style.Shared_Global_State_Map{global_state_map = state},
			mln_style.shared_global_state_map_destroy,
		),
	}
}

@(test)
port__layer_layout__a_layout_filters_with_its_tiles_context :: proc(t: ^testing.T) {
	testkit.begin(t)
	parameters := test_bucket_parameters()
	defer bucket_parameters_destroy(&parameters)
	// It reads the feature's id, so no group of features answers it, and the
	// tile, its world and the global state.
	erased := json_layer(
		t,
		`{"id": "dots", "type": "circle", "source-layer": "pts", "filter": ["all",
			[">", ["id"], 1],
			["==", ["global-state", "g"], "on"],
			["==", ["zoom"], 3],
			["within", {"type": "Polygon", "coordinates": [[[-170, -80], [170, -80], [170, 80], [-170, 80], [-170, -80]]]}]
		]}`,
	)
	defer erased_evaluated_layer_release(erased)
	circle, is_circle := as_evaluated_layer(mln_style.Circle, erased)
	if !testing.expect(t, is_circle) {
		return
	}
	data := points()
	defer tile_tile_data_destroy(&data)
	layers := tile_layers_make(&data)
	defer tile_layers_destroy(&layers)
	groups := filter_groups_default()
	defer filter_groups_destroy(&groups)
	cx := Layout_Cx(mln_style.Circle) {
		layers = {circle},
		parameters = {bucket_parameters = &parameters, tile_layers = &layers, filter_groups = &groups},
	}

	evaluation := layout_cx_parameters(&cx)
	defer mln_style.property_evaluation_parameters_destroy(&evaluation)
	testing.expect_value(t, evaluation.z, 3.0)
	testing.expect(t, evaluation.global_state == parameters.global_state)
	testing.expect_value(t, evaluation.canonical, parameters.tile_id.canonical)
	testing.expect_value(t, cx.parameters.bucket_parameters.pixel_ratio, 2.0)
	testing.expect(t, layout_cx_filter_context(&cx).world == &parameters.world)

	source_layer_, err := layout_cx_source_layer(&cx)
	defer tile_layer_destroy(&source_layer_)
	testing.expect(t, err == nil)
	{
		selection := layout_cx_select(&cx, &source_layer_, layout_cx_filter_context(&cx))
		defer selection_destroy(&selection)
		testing.expect(t, selection.selected == nil && selection.dropped == nil)
		indexes, indexes_err := selection_indexes(&selection, &source_layer_)
		defer delete(indexes)
		testing.expect(t, indexes_err == nil && slice.equal(indexes[:], []int{1, 2}))
		// Unanswered, a feature that may be selected is evaluated.
		first, first_err := tile_layer_feature(&source_layer_, 0)
		defer tile_data_feature_destroy(&first)
		testing.expect(t, first_err == nil && selection_may_select(&selection, 0))
		testing.expect(t, !selection_selects(&selection, &first.geometry_tile_feature))
	}

	// A transform's dropped feature is skipped, and one it kept is not.
	edits := make([dynamic]Transformed_Features_Edit)
	append(&edits, Transformed_Features_Edit{2, Feature_Edit_Dropped{}})
	edited := tile_layers_with_edits(
		&layers,
		support.arc_create(Transformed_Features{edits = edits, has_drops = true}, transformed_features_destroy),
	)
	defer tile_layers_destroy(&edited)
	cx.parameters.tile_layers = &edited
	edited_layer, edited_err := layout_cx_source_layer(&cx)
	defer tile_layer_destroy(&edited_layer)
	testing.expect(t, edited_err == nil)
	selection := layout_cx_select(&cx, &edited_layer, layout_cx_filter_context(&cx))
	defer selection_destroy(&selection)
	testing.expect(t, selection.dropped != nil && !selection_may_select(&selection, 2))
	indexes, indexes_err := selection_indexes(&selection, &edited_layer)
	defer delete(indexes)
	testing.expect(t, indexes_err == nil && slice.equal(indexes[:], []int{1}))
}

@(test)
port__layer_layout__a_missing_source_layer_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := Tile_Tile_Data(mvt_tile_create(mln_wire.shared_bytes_create(slice.clone_to_dynamic(mvt_bytes()))))
	defer tile_tile_data_destroy(&data)
	layers := tile_layers_make(&data)
	defer tile_layers_destroy(&layers)
	_, err := source_layer(&layers, "no \"such\" layer")
	b := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&b, err)
	testing.expect_value(t, strings.to_string(b), `the tile data has no layer "no \"such\" layer"`)
}

@(test)
port__layer_layout__a_build_writes_what_its_binders_and_index_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	parameters := test_bucket_parameters()
	defer bucket_parameters_destroy(&parameters)
	texts := [3]string {
		`{"id": "dots", "type": "circle", "source-layer": "pts"}`,
		`{"id": "more", "type": "circle", "source-layer": "pts"}`,
		`{"id": "dots", "type": "circle", "source-layer": "other"}`,
	}
	erased: [3]^Erased_Evaluated_Layer
	defer for layer_ in erased {
		erased_evaluated_layer_release(layer_)
	}
	group: [3]^Evaluated_Layer(mln_style.Circle)
	for text, i in texts {
		erased[i] = json_layer(t, text)
		group[i], _ = as_evaluated_layer(mln_style.Circle, erased[i])
	}
	resolved := resolved_default()
	defer resolved_destroy(&resolved)
	index := feature_index_builder_make(nil)
	cx := Build_Cx(mln_style.Circle) {
		layers        = group[:],
		parameters    = &parameters,
		resolved      = &resolved,
		feature_index = &index,
	}

	by_id := build_cx_layers_by_id(&cx)
	defer mln_style.sorted_map_destroy(&by_id)
	testing.expect(t, slice.equal(mln_style.sorted_map_keys(&by_id), []string{"dots", "more"}))
	first, has_first := mln_style.sorted_map_index(&by_id, "dots")
	testing.expect(t, has_first && first^ == group[0])
	testing.expect_value(t, support.arc_strong_count(group[0]), 2)

	binders := layer_binders_default(Counting_Binders, nil)
	defer layer_binders_destroy(&binders)
	append(&binders.layers, Layer_Binders_Layer(Counting_Binders){strings.clone("dots"), {}})
	populated := &binders.layers[0].binders.populated
	build_cx_populate(&cx, &binders, &counting_binders_type, 4, nil, 8, nil, nil)
	testing.expect_value(t, populated.index, 4)
	testing.expect_value(t, populated.length, 8)
	testing.expect(t, populated.canonical == &parameters.tile_id.canonical && populated.world == &parameters.world)
	testing.expect(t, populated.pattern_positions != &resolved.patterns && populated.pattern_dependencies == nil)
	_, is_null := populated.formatted_section.(mln_style.Expression_Value_Null)
	testing.expect(t, is_null)

	patterns := make(Pattern_Layer_Map)
	defer delete(patterns)
	patterns["dots"] = {
		mid = "stripes",
	}
	section := mln_style.Expression_Value(f64(1.0))
	build_cx_populate(&cx, &binders, &counting_binders_type, 5, nil, 12, &section, &patterns)
	testing.expect(t, populated.pattern_positions == &resolved.patterns)
	testing.expect(t, populated.pattern_dependencies == &patterns["dots"])
	testing.expect(t, populated.formatted_section == &section)
	cx.resolved = nil
	build_cx_populate(&cx, &binders, &counting_binders_type, 5, nil, 12, &section, &patterns)
	testing.expect_value(t, len(populated.pattern_positions), 0)

	point := mln_style.tile_feature_geometry_collection_make()
	defer mln_style.tile_feature_geometry_collection_destroy(&point)
	append(
		&point.rings,
		mln_style.Geometry_Coordinates(slice.clone_to_dynamic([]mln_style.Geometry_Coordinate{{1, 2}})),
	)
	build_cx_index(&cx, 6, &point)
	built := feature_index_feature_index_builder_finish(index)
	defer query_feature_index_destroy(&built)
	if testing.expect(t, len(built.origins) == 1 && len(built.entries) == 1) {
		testing.expect_value(t, built.origins[0].source_layer_name, "pts")
		testing.expect_value(t, built.origins[0].bucket_leader_id, "dots")
		testing.expect_value(t, built.entries[0].index, 6)
	}
}

// What a tile's contents hold for the layers of its layout.
@(test)
port__layer_tile_input__a_layout_holds_the_bucket_of_each_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	dots := json_layer(t, `{"id": "dots", "type": "circle"}`)
	defer erased_evaluated_layer_release(dots)
	fills := json_layer(t, `{"id": "fills", "type": "fill"}`)
	defer erased_evaluated_layer_release(fills)
	buckets := layout_buckets_with_capacity(2)
	layout_buckets_add(&buckets, erase(owning_bucket("fills"), &owning_bucket_type), {{"fills", fills}})
	layout_buckets_add(&buckets, erase(owning_bucket("dots"), &owning_bucket_type), {{"dots", dots}})
	index := support.arc_create(
		feature_index_feature_index_builder_finish(feature_index_builder_make(nil)),
		query_feature_index_destroy,
	)
	contents := Contents(
		new_clone(
			geometry_contents_make(
				Layout_Result{layer_render_data = buckets, feature_index = index},
				answer_default(),
				dependencies_default(),
			),
		),
	)
	defer contents_destroy(&contents)
	geometry := contents_geometry(&contents)

	Input :: Features(struct {}, mln_style.Circle, Owning_Bucket)
	data, place, found := input_find_find(Input, &contents, "dots")
	if !testing.expect(t, found) {
		return
	}
	testing.expect_value(t, place, View_Place(1))
	testing.expect_value(t, data.bucket.name, "dots")
	testing.expect_value(t, data.bucket_index, 1)
	testing.expect_value(t, data.id, erased_bucket_id(geometry.result.layer_render_data.buckets[1]))
	testing.expect(t, &data.layer.erased_evaluated_layer == dots)
	testing.expect(t, &data.contents.bucket_geometry == &geometry.bucket_geometry)
	testing.expect(t, data.contents.result.feature_index == index)
	testing.expect(t, &data.contents.textures == &geometry.textures)
	mask := Tile_Mask(Tile_Mask_Empty{})
	testing.expect_value(t, input_find_made_from(Input, data, &mask), Made_From{data.id, {0, 0}})
	testing.expect(t, input_find_is_for(Input, data, "dots") && !input_find_is_for(Input, data, "fills"))
	testing.expect_value(t, input_find_passes(Input, data), data.layer.render_passes)
	testing.expect(t, input_find_passes(Input, data) != {})

	again, at := input_find_at(Input, &contents, place)
	testing.expect(t, at && again.bucket == data.bucket)
	laid, is_laid := input_find_laid(Input, geometry, "dots")
	testing.expect(t, is_laid && laid.bucket == data.bucket)
	// Of another layer type, of none, and of another bucket type.
	_, _, found = input_find_find(Input, &contents, "fills")
	testing.expect(t, !found)
	_, _, found = input_find_find(Input, &contents, "lines")
	testing.expect(t, !found)
	_, _, found = input_find_find(Features(struct {}, mln_style.Circle, Dynamic_Bucket), &contents, "dots")
	testing.expect(t, !found)

	_, has_pattern := layer_bucket_pattern(data, "stripes")
	testing.expect(t, !has_pattern)
	positions := make(Image_Positions)
	positions[strings.clone("stripes")] = {
		pixel_ratio = 2.0,
	}
	geometry.answer.atlases = support.arc_create(
		Tile_Atlases{pattern_positions = positions, contents_allocator = context.allocator},
		tile_atlases_destroy,
	)
	pattern: Image_Position
	pattern, has_pattern = layer_bucket_pattern(data, "stripes")
	defer image_position_destroy(&pattern)
	testing.expect(t, has_pattern && pattern.pixel_ratio == 2.0)
	_, has_pattern = layer_bucket_pattern(data, "dots")
	testing.expect(t, !has_pattern)
}

@(test)
port__layer_tile_input__a_raster_tile_shares_its_image_and_stamps_its_mask :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := mln_style.shared_premultiplied_image_create(mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 1}))
	raster := Raster_Contents {
		id    = simple_identity_make(),
		image = image,
	}
	defer raster_contents_destroy(&raster)
	data := Raster_Tile(&raster)
	content, ok := raster_tile_content(data)
	testing.expect(t, ok)
	shared, is_image := content.(Raster_Image)
	testing.expect(t, is_image && shared == image)
	testing.expect_value(t, support.arc_strong_count(image), 2)
	raster_tile_content_destroy(&content)
	testing.expect_value(t, support.arc_strong_count(image), 1)
	testing.expect(t, raster_tile_pixels(data) == &image.premultiplied_image)

	mask := Tile_Mask(Tile_Mask_Empty{})
	testing.expect_value(t, input_find_made_from(Raster_Tiles, data, &mask), Made_From{raster.id, {1, 0}})
	dem := Dem_Contents {
		id         = simple_identity_make(),
		generation = 3,
	}
	testing.expect_value(t, input_find_made_from(Dem_Tiles, &dem, &mask), Made_From{dem.id, {1, 3}})
}

// An image source's: its static image, or its texture once there is one.
@(test)
port__layer_tile_input__an_image_tile_draws_its_texture_or_its_image :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := mln_style.shared_premultiplied_image_create(mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 1}))
	defer support.arc_release(image)
	tile := Image_Tile {
		id           = simple_identity_make(),
		static_image = image,
		generation   = 5,
	}
	data := Raster_Tile(&tile)
	content, ok := raster_tile_content(data)
	shared, is_image := content.(Raster_Image)
	testing.expect(t, ok && is_image && shared == image)
	raster_tile_content_destroy(&content)
	testing.expect(t, raster_tile_pixels(data) == &image.premultiplied_image)
	mask: Tile_Mask
	testing.expect_value(t, input_find_made_from(Raster_Tiles, data, &mask), image_tile_stamp(&tile))
	testing.expect_value(t, input_find_made_from(Raster_Tiles, data, &mask).id, tile.id)

	tile.dynamic_texture = Texture{}
	content, ok = raster_tile_content(data)
	texture, is_texture := content.(^Texture)
	testing.expect(t, ok && is_texture && texture == &tile.dynamic_texture.?)
	tile.dynamic_texture = nil
	tile.static_image = nil
	_, ok = raster_tile_content(data)
	testing.expect(t, !ok)
	testing.expect(t, raster_tile_pixels(data) == nil)
}

// A bucket whose binders' values may read feature state: an upload moves those
// that don't, and the draws get a copy of those that do.
Painted_Bucket :: struct {
	binders: Painted, // Owned.
}

// The binders of a `Painted_Bucket`'s layer "a".
Painted :: struct {
	paint:   Interleaved_Vertex_Buffer, // Owned.
	depends: bool,
}

@(rodata)
painted_type := Paint_Binders_Type(Painted, struct {}) {
	depends_on_feature_state = proc(self: ^Painted) -> bool {return self.depends},
	vertices = proc(self: ^Painted) -> ^Interleaved_Vertex_Buffer {return &self.paint},
}

@(rodata)
painted_bucket_type := Bucket_Type(Painted_Bucket) {
	upload = proc(self: ^Painted_Bucket, up: ^Upload) {upload_paint(up, "a", &self.binders, &painted_type)},
	destroy = proc(self: ^Painted_Bucket) {interleaved_vertex_buffer_destroy(&self.binders.paint)},
}

@(test)
port__layer_bucket__an_upload_leaves_the_paint_that_feature_state_rewrites :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			geometry := bucket_geometry_default()
			defer bucket_geometry_destroy(&geometry)
			resources := Resources {
				gpu      = gpu,
				context_ = context_,
			}
			for depends in ([?]bool{false, true}) {
				bucket := Painted_Bucket {
					binders = {paint = interleaved_vertex_buffer_default(), depends = depends},
				}
				append(geometry_list_values(&bucket.binders.paint.shared_vertex_vector), 1, 2, 3, 4)
				erased := erase(bucket, &painted_bucket_type)
				defer erased_bucket_destroy(erased)
				testing.expect(t, erased_bucket_needs_upload(erased))
				erased_bucket_upload(erased, &geometry, context_)
				testing.expect(t, !erased_bucket_needs_upload(erased))
				kept := &erased_bucket_downcast_ref(Painted_Bucket, erased).binders.paint
				testing.expect_value(t, geometry_list_is_moved(&kept.shared_vertex_vector), !depends)
				vertices, ok := paint_vertices(&resources, &geometry, kept, depends)
				defer vertex_buffer_destroy(&vertices)
				testing.expect(t, ok)
				testing.expect_value(t, vertices.count, 4)
				testing.expect_value(t, len(geometry.vertices.entries), 1)

				// Without values that read it, a bucket has no feature state.
				states: Feature_States
				layer_: Tile_Layer
				if !depends {
					testing.expect(t, !erased_bucket_set_feature_state(erased, &states, &layer_, "a"))
				}
			}
		},
	)
}
