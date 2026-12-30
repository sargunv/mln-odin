#+test
#+private file
package mln_engine

// A tile's layout in two stages, and the job that runs them.

import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// Two squares. Free them with `tile_tile_data_destroy`.
data :: proc() -> Tile_Tile_Data {
	square :: proc(x: i16) -> Geo_Json_Feature {
		return Geo_Json_Feature {
			geometry = geo_types.Geometry(i16)(
				geo_types.polygon_make(
					geo_types.line_string_from_iter(
						[][2]i16{{x, 100}, {x + 100, 100}, {x + 100, 200}, {x, 200}, {x, 100}},
					),
					nil,
				),
			),
			properties = mln_style.shared_property_map_create({}),
			id = mln_style.Identifier_Null{},
			destroy_p = mln_style.shared_property_map_release,
		}
	}
	return shared_geo_json_features_create(slice.clone_to_dynamic([]Geo_Json_Feature{square(100), square(1000)}))
}

params :: proc() -> Layout_Params {
	return Layout_Params {
		mode = .Static,
		pixel_ratio = 1.0,
		subdivision_granularity = mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE,
		first_load = true,
	}
}

// The world mapping of the inputs: Web Mercator's, the zero value.
@(rodata)
mercator := mln_style.World_Mapping{}

empty_transforms_made: struct {
	once:              sync.Once,
	source_transforms: Source_Transforms,
}

// The empty transforms of `input`, made once from
// `support.process_allocator()`.
empty_transforms :: proc() -> ^Source_Transforms {
	sync.once_do(&empty_transforms_made.once, proc() {
		empty_transforms_made.source_transforms = source_transforms_default(support.process_allocator())
	})
	return &empty_transforms_made.source_transforms
}

// Free it with `layout_input_destroy`.
input :: proc(
	data_: ^Tile_Tile_Data,
	groups: []Layer_Group,
	available: ^mln_style.Sorted_Set(string),
) -> Layout_Input {
	return Layout_Input {
		id = overscaled_tile_id_from_zxy(0, 0, 0),
		primary_source = Source_Key(1),
		layers = tile_layers_make(data_),
		groups = groups,
		transforms = empty_transforms(),
		aux_tiles = {},
		global_state = nil,
		font_faces = nil,
		glyph_pbfs = true,
		world = &mercator,
		available_images = available,
		params = params(),
	}
}

// A set of copies of `items`. Free it with `mln_style.sorted_set_destroy`.
string_set :: proc(items: []string) -> mln_style.Sorted_Set(string) {
	set := mln_style.sorted_set_make(string, proc(item: ^string) {delete(item^)})
	for item in items {
		mln_style.sorted_set_insert(&set, strings.clone(item))
	}
	return set
}

// The layer of the style JSON: a new strong reference; release it with
// `erased_evaluated_layer_release`.
json_layer :: proc(t: ^testing.T, text: string, loc := #caller_location) -> ^Erased_Evaluated_Layer {
	value, err := serde_json.from_str(text)
	testing.expectf(t, err == nil, "%v in %s", err, text, loc = loc)
	return layer(value)
}

release_layers :: proc(layers: []^Erased_Evaluated_Layer) {
	for l in layers {
		erased_evaluated_layer_release(l)
	}
}

// The error's text, in temp memory.
error_text :: proc(err: mln_style.Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&b, err)
	return strings.to_string(b)
}

@(test)
layer__tile_layout__tests__discover_records_what_the_layouts_need :: proc(t: ^testing.T) {
	testkit.begin(t)
	layers := [?]^Erased_Evaluated_Layer {
		json_layer(t, `{"id": "outline", "type": "line"}`),
		json_layer(t, `{"id": "dots", "type": "circle"}`),
		json_layer(t, `{"id": "patterned", "type": "fill", "paint": {"fill-pattern": "stripes"}}`),
		json_layer(
			t,
			`{"id": "labels", "type": "symbol", "layout": {
			"text-field": "ab",
			"text-font": ["Test"],
			"icon-image": ["coalesce", ["image", "missing"], ["image", "marker"]]
		}}`,
		),
	}
	defer release_layers(layers[:])
	data_ := data()
	defer tile_tile_data_destroy(&data_)
	available := string_set({"marker"})
	defer mln_style.sorted_set_destroy(&available)
	style_ := style(layers[:])
	defer support.arc_release(style_)
	input_ := input(&data_, source_style_layer_groups(style_), &available)
	defer layout_input_destroy(&input_)
	discovered, err := discover(&input_)
	defer discovered_destroy(&discovered)
	if !testing.expectf(t, err == nil, "discover: %s", error_text(err)) {
		return
	}

	glyphs := &discovered.dependencies.glyphs.glyphs
	stack := slice.clone_to_dynamic([]string{"Test"}, context.temp_allocator)
	stacks := mln_style.sorted_map_keys(glyphs)
	testing.expect(t, len(stacks) == 1 && font_stack_equal(&stacks[0], &stack))
	glyph_ids, has_ids := mln_style.sorted_map_index(glyphs, stack)
	if testing.expect(t, has_ids) {
		testing.expect(
			t,
			slice.equal(mln_style.sorted_map_keys(glyph_ids), []Glyph_ID{{code = u16('a')}, {code = u16('b')}}),
		)
	}
	Image :: struct {
		id:   string,
		type: Image_Store_Image_Type,
	}
	images := make([dynamic]Image, context.temp_allocator)
	for id, kind in discovered.dependencies.images {
		append(&images, Image{id, kind})
	}
	slice.sort_by_key(images[:], proc(image: Image) -> string {return image.id})
	expected := [?]Image{{"marker", .Icon}, {"missing", .Icon}, {"stripes", .Pattern}}
	testing.expectf(t, slice.equal(images[:], expected[:]), "%v != %v", images, expected)
}

@(test)
layer__tile_layout__tests__build_indexes_the_layouts_that_waited_last :: proc(t: ^testing.T) {
	testkit.begin(t)
	layers := [?]^Erased_Evaluated_Layer {
		json_layer(t, `{"id": "patterned", "type": "fill", "paint": {"fill-pattern": "stripes"}}`),
		json_layer(t, `{"id": "outline", "type": "line"}`),
	}
	defer release_layers(layers[:])
	data_ := data()
	defer tile_tile_data_destroy(&data_)
	available := string_set({})
	defer mln_style.sorted_set_destroy(&available)
	style_ := style(layers[:])
	defer support.arc_release(style_)
	input_ := input(&data_, source_style_layer_groups(style_), &available)
	defer layout_input_destroy(&input_)
	discovered, discover_err := discover(&input_)
	if !testing.expectf(t, discover_err == nil, "discover: %s", error_text(discover_err)) {
		discovered_destroy(&discovered)
		return
	}
	resolved := resolved_default()
	defer resolved_destroy(&resolved)
	built, build_err := tile_layout_build(discovered, &input_, &resolved)
	defer built_destroy(&built)
	if !testing.expectf(t, build_err == nil, "build: %s", error_text(build_err)) {
		return
	}

	index := feature_index_feature_index_builder_finish(built.feature_index)
	built.feature_index = {}
	defer query_feature_index_destroy(&index)
	leaders := query_feature_index_leaders(&index)
	defer delete(leaders, context.allocator)
	testing.expectf(t, slice.equal(leaders, []string{"outline", "outline", "patterned", "patterned"}), "%v", leaders)
	testing.expect(t, layout_buckets_contains_key(&built.buckets, "outline"))
}

// The result of a job that lays tile 0/0/0 out with `layers`, `data`, the
// `available` images and `resolved`, which it takes ownership of. Free it with
// `job_result_destroy`.
run :: proc(layers: []^Erased_Evaluated_Layer, available: []string, resolved: Resolved) -> Job_Result {
	tile := Job_Tile_Key {
		source = Source_Key(1),
		id     = data_tile_id_from_zxy(0, 0, 0),
	}
	key := Data_Key {
		source = Source_Key(1),
		tile   = mln_style.canonical_tile_id_make(0, 0, 0),
		load   = 1,
	}
	job := Layout_Job {
		style = style(layers),
		available_images = support.arc_create(
			mln_style.Shared_Sorted_Set(string){sorted_set = string_set(available)},
			mln_style.shared_sorted_set_destroy,
		),
		data = Data_Input_Full{key = key, data = data()},
		aux_tiles = make([dynamic]Aux_Tile_Input),
		params = params(),
		resolved = support.arc_create(resolved, resolved_destroy),
	}
	run_ := Job_Run {
		id = Job_Id_Tile{tile = tile, generation = 1},
		job = job,
		superseded = support.arc_create(In_Flight_Superseded{}),
	}
	return inline_workers_run(run_).result
}

// The keys of `images`, in temp memory, borrowed from the map.
image_ids :: proc(images: Image_Dependencies) -> []string {
	keys := make([dynamic]string, 0, len(images), context.temp_allocator)
	for id in images {
		append(&keys, id)
	}
	return keys[:]
}

// A symbol layer whose only feature has no icon, but whose `icon-image`
// asked for an unavailable image on the way: its first job needs that
// image and nothing else, and a job that knows it missing lays out.
@(test)
layer__tile_layout__tests__a_layout_waiting_only_for_unavailable_images_finishes :: proc(t: ^testing.T) {
	testkit.begin(t)
	layers := [?]^Erased_Evaluated_Layer {
		json_layer(
			t,
			`{"id": "icons", "type": "symbol", "layout": {"icon-image": [
			"case",
			["==", ["to-string", ["coalesce", ["image", "missing"], ["image", "marker"]]], "marker"],
			"",
			"marker"
		]}}`,
		),
	}
	defer release_layers(layers[:])
	first := run(layers[:], {"marker"}, resolved_default())
	defer job_result_destroy(&first)
	needs, needs_deps := &first.(Dependencies)
	if !testing.expect(t, needs_deps, "expected the dependencies") {
		return
	}
	testing.expect(t, mln_style.sorted_map_is_empty(&needs.glyphs.glyphs))
	testing.expect(t, slice.equal(image_ids(needs.images), []string{"missing"}))
	resolved := resolved_default()
	for id in needs.images {
		mln_style.sorted_set_insert(&resolved.missing_images, strings.clone(id))
	}
	second := run(layers[:], {"marker"}, resolved)
	defer job_result_destroy(&second)
	_, laid := second.(Layout_Output)
	testing.expect(t, laid)
}

// A layout that uses no glyphs or images lays out in its first job, and
// reports that it needs none. It lays out only its tile's zoom's layers.
@(test)
layer__tile_layout__tests__a_layout_without_dependencies_takes_one_job :: proc(t: ^testing.T) {
	testkit.begin(t)
	layers := [?]^Erased_Evaluated_Layer {
		json_layer(t, `{"id": "outline", "type": "line"}`),
		json_layer(t, `{"id": "near", "type": "line", "minzoom": 4}`),
	}
	defer release_layers(layers[:])
	result := run(layers[:], {}, resolved_default())
	defer job_result_destroy(&result)
	output, laid := &result.(Layout_Output)
	if !testing.expect(t, laid, "expected the layout") {
		return
	}
	testing.expect(t, mln_style.sorted_map_is_empty(&output.deps.glyphs.glyphs) && len(output.deps.images) == 0)
	testing.expect(t, layout_buckets_contains_key(&output.result.layer_render_data, "outline"))
	testing.expect(t, !layout_buckets_contains_key(&output.result.layer_render_data, "near"))
}

// A change to a resolve's answer.
Change :: proc(resolved: ^Resolved)

// A layout's dependencies are satisfied once a resolve answers each: a
// glyph with its position or as missing, a text with its shaping, and an
// image with a position of its type or as missing.
@(test)
layer__tile_layout__tests__dependencies_are_satisfied_once_each_is_answered :: proc(t: ^testing.T) {
	testkit.begin(t)
	stack := slice.clone_to_dynamic([]string{"Test"}, context.temp_allocator)
	a := Glyph_ID {
		code = u16('a'),
	}
	text := slice.clone_to_dynamic([]rune{'a'}, context.temp_allocator)
	shape_key := Shape_Requests_Key{GLYPH_FONT_SYSTEM, .Horizontal, nil}
	style_key := layout_resource_key_make("test:models", 0, "file:///a.bin", .Style)
	defer layout_resource_key_destroy(&style_key)
	// Remote URLs share one key regardless of `Url_Origin` so URL-only lookup works.
	{
		from_style := layout_resource_key_make("test:models", 0, "https://example.com/a.glb", .Style)
		defer layout_resource_key_destroy(&from_style)
		from_tile_data := layout_resource_key_make("test:models", 0, "https://example.com/a.glb", .Tile_Data)
		defer layout_resource_key_destroy(&from_tile_data)
		testing.expect(t, layout_resource_key_equal(&from_style, &from_tile_data))
	}
	dependencies := dependencies_default()
	defer dependencies_destroy(&dependencies)
	{
		glyph_ids := glyph_i_ds_default()
		mln_style.sorted_map_insert(&glyph_ids, a, 0)
		mln_style.sorted_map_insert(&dependencies.glyphs.glyphs, font_stack_clone(&stack), glyph_ids)
		texts := shape_requests_texts_default()
		mln_style.sorted_map_insert(&texts, dynamic_rune_clone(&text), 0)
		requests := shape_requests_stack_default()
		mln_style.sorted_map_insert(&requests, shape_key, texts)
		mln_style.sorted_map_insert(&dependencies.glyphs.shapes, font_stack_clone(&stack), requests)
		dependencies.images[strings.clone("icon")] = .Icon
		dependencies.images[strings.clone("pattern")] = .Pattern
		mln_style.sorted_set_insert(&dependencies.layer_resources, layout_resource_key_clone(&style_key))
	}
	image, image_err := mln_style.style_image_make(
		strings.clone("image"),
		mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 2}),
		1.0,
		false,
		make(mln_style.Image_Stretches),
		make(mln_style.Image_Stretches),
		nil,
		nil,
		nil,
	)
	defer mln_style.style_image_destroy(&image)
	if !testing.expectf(t, image_err == nil, "the image: %s", error_text(image_err)) {
		return
	}
	position := image_position_make(Rect_U16{}, &image)
	defer image_position_destroy(&position)

	Answer :: struct {
		stack:     ^Font_Stack,
		a:         Glyph_ID,
		text:      ^[dynamic]rune,
		shape_key: Shape_Requests_Key,
		style_key: ^Layout_Resource_Key,
		position:  ^Image_Position,
	}
	answer := Answer{&stack, a, &text, shape_key, &style_key, &position}
	// The caller frees the result with `resolved_destroy`.
	answered :: proc(answer: ^Answer) -> Resolved {
		resolved := resolved_default()
		glyphs := glyph_positions_stack_default()
		mln_style.sorted_map_insert(&glyphs, answer.a, nil)
		mln_style.sorted_map_insert(&resolved.glyphs.glyphs, font_stack_hash(answer.stack), glyphs)
		shaped := shape_results_texts_default()
		mln_style.sorted_map_insert(
			&shaped,
			dynamic_rune_clone(answer.text),
			support.arc_create(Shaped_Text{}, shaped_text_destroy),
		)
		results := shape_results_stack_default()
		mln_style.sorted_map_insert(&results, answer.shape_key, shaped)
		mln_style.sorted_map_insert(&resolved.shaping, font_stack_clone(answer.stack), results)
		resolved.icons[strings.clone("icon")] = image_position_clone(answer.position)
		resolved.patterns[strings.clone("pattern")] = image_position_clone(answer.position)
		mln_style.sorted_map_insert(&resolved.layer_resources, layout_resource_key_clone(answer.style_key), nil)
		return resolved
	}

	Case :: struct {
		name:      string,
		change:    Change,
		satisfied: bool,
	}
	cases := [6]Case {
		{"everything answered", proc(_: ^Resolved) {}, true},
		{"the pattern missing", proc(resolved: ^Resolved) {
				image_positions_destroy(&resolved.patterns)
				resolved.patterns = make(Image_Positions)
				mln_style.sorted_set_insert(&resolved.missing_images, strings.clone("pattern"))
			}, true},
		{"a glyph unanswered", proc(resolved: ^Resolved) {glyph_positions_clear(&resolved.glyphs)}, false},
		{"a text unshaped", proc(resolved: ^Resolved) {mln_style.sorted_map_clear(&resolved.shaping)}, false},
		{"the pattern placed as an icon", proc(resolved: ^Resolved) {
				id, pattern := delete_key(&resolved.patterns, "pattern")
				resolved.icons[id] = pattern
			}, false},
		{"layout resource answered with opposite trust", proc(resolved: ^Resolved) {
				key := layout_resource_key_clone(&mln_style.sorted_map_keys(&resolved.layer_resources)[0])
				mln_style.sorted_map_clear(&resolved.layer_resources)
				key.refused = true
				mln_style.sorted_map_insert(&resolved.layer_resources, key, nil)
			}, false},
	}
	for c in cases {
		resolved := answered(&answer)
		defer resolved_destroy(&resolved)
		c.change(&resolved)
		testing.expectf(t, dependencies_satisfied_by(&dependencies, &resolved) == c.satisfied, "%s", c.name)
	}
}

@(test)
layer__tile_layout__tests__satisfied_by_checks_per_glyph_pbf_color_scales_and_missing_color_entries :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	stack := slice.clone_to_dynamic([]string{"Test"}, context.temp_allocator)
	a, b, c := Glyph_ID {
			code = 'A',
		}, Glyph_ID {
			code = 'B',
		}, Glyph_ID {
			code = 'C',
		}
	dependencies := dependencies_default()
	defer dependencies_destroy(&dependencies)
	glyph_dependencies_record_pbf_glyphs(&dependencies.glyphs, &stack, 1, {a})
	glyph_dependencies_record_pbf_glyphs(&dependencies.glyphs, &stack, 2, {b})

	// Only A at 1 is resolved, and B at 2 is known missing: B doesn't need A's
	// scale, and the known miss answers it.
	resolved := resolved_default()
	defer resolved_destroy(&resolved)
	{
		colors := color_glyph_positions_stack_default()
		mln_style.sorted_map_insert(&colors, Color_Glyph_Key{a, 1}, Glyph_Position{})
		mln_style.sorted_map_insert(&colors, Color_Glyph_Key{b, 2}, nil)
		mln_style.sorted_map_insert(&resolved.glyphs.color, font_stack_hash(&stack), colors)
	}
	colors := mln_style.sorted_map_get(&resolved.glyphs.color, font_stack_hash(&stack)) or_else nil
	testing.expect(t, dependencies_satisfied_by(&dependencies, &resolved))

	// A at 2 too, which another glyph of that scale can't answer.
	glyph_dependencies_record_pbf_glyphs(&dependencies.glyphs, &stack, 2, {a})
	testing.expect(t, !dependencies_satisfied_by(&dependencies, &resolved))
	mln_style.sorted_map_insert(colors, Color_Glyph_Key{a, 2}, nil)
	testing.expect(t, dependencies_satisfied_by(&dependencies, &resolved))

	// A monochrome glyph answers every scale.
	glyph_dependencies_record_pbf_glyphs(&dependencies.glyphs, &stack, 1, {c})
	glyph_dependencies_record_pbf_glyphs(&dependencies.glyphs, &stack, 4, {c})
	monochrome := glyph_positions_stack_default()
	mln_style.sorted_map_insert(&monochrome, c, Glyph_Position{})
	mln_style.sorted_map_insert(&resolved.glyphs.glyphs, font_stack_hash(&stack), monochrome)
	testing.expect(t, dependencies_satisfied_by(&dependencies, &resolved))

	mln_style.sorted_map_remove(colors, Color_Glyph_Key{b, 2})
	testing.expect(t, !dependencies_satisfied_by(&dependencies, &resolved))
}

// Dependencies and what they resolved to cross the wire, as does a clone, and a
// message cut short frees what it read.
@(test)
port__layer__tile_layout__dependencies_and_resolved_cross_the_wire :: proc(t: ^testing.T) {
	testkit.begin(t)
	// What `write` gives of `value`, in memory from `context.allocator`.
	written :: proc(value: ^$T, write: proc(value: ^T, w: ^mln_wire.Writer)) -> []u8 {
		w := mln_wire.writer_make()
		write(value, &w)
		bytes_, _ := mln_wire.writer_finish(w)
		return bytes_[:]
	}
	stack := slice.clone_to_dynamic([]string{"Test"}, context.temp_allocator)
	dependencies := dependencies_default()
	defer dependencies_destroy(&dependencies)
	glyph_ids := glyph_i_ds_default()
	mln_style.sorted_map_insert(&glyph_ids, Glyph_ID{code = u16('a')}, 0)
	mln_style.sorted_map_insert(&dependencies.glyphs.glyphs, font_stack_clone(&stack), glyph_ids)
	for id in ([3]string{"stripes", "dots", "marker"}) {
		dependencies.images[strings.clone(id)] = .Pattern if id == "stripes" else .Icon
		mln_style.sorted_set_insert(&dependencies.unavailable_images, strings.clone(id))
	}
	mln_style.sorted_set_insert(
		&dependencies.layer_resources,
		layout_resource_key_make("test:models", 1, "file:///b.bin", .Style),
	)
	mln_style.sorted_set_insert(
		&dependencies.layer_resources,
		layout_resource_key_make("test:models", 0, "file:///a.bin", .Style),
	)
	resolved := resolved_default()
	defer resolved_destroy(&resolved)
	mln_style.sorted_set_insert(&resolved.missing_images, strings.clone("missing"))
	mln_style.sorted_set_insert(&resolved.missing_images, strings.clone("absent"))
	mln_style.sorted_map_insert(
		&resolved.layer_resources,
		layout_resource_key_make("test:models", 0, "file:///a.bin", .Style),
		nil,
	)

	bytes_ := written(&dependencies, dependencies_write)
	defer delete(bytes_, context.allocator)
	{
		r := mln_wire.Reader {
			bytes = bytes_,
		}
		read, ok := dependencies_read(Dependencies, &r)
		defer dependencies_destroy(&read)
		testing.expect(t, ok && len(r.bytes) == 0)
		copy_ := dependencies_clone(&read)
		defer dependencies_destroy(&copy_)
		for value in ([2]^Dependencies{&read, &copy_}) {
			again := written(value, dependencies_write)
			defer delete(again, context.allocator)
			testing.expect(t, slice.equal(again, bytes_))
		}
		testing.expect(t, len(read.images) == 3 && read.images["stripes"] == .Pattern)
		testing.expect_value(t, mln_style.sorted_set_len(&read.layer_resources), 2)
	}
	for length in 0 ..< len(bytes_) {
		r := mln_wire.Reader {
			bytes = bytes_[:length],
		}
		_, ok := dependencies_read(Dependencies, &r)
		testing.expectf(t, !ok, "%d bytes of the dependencies", length)
	}

	resolved_bytes := written(&resolved, resolved_write)
	defer delete(resolved_bytes, context.allocator)
	{
		r := mln_wire.Reader {
			bytes = resolved_bytes,
		}
		read, ok := resolved_read(Resolved, &r)
		defer resolved_destroy(&read)
		testing.expect(t, ok && len(r.bytes) == 0)
		again := written(&read, resolved_write)
		defer delete(again, context.allocator)
		testing.expect(t, slice.equal(again, resolved_bytes))
	}
	for length in 0 ..< len(resolved_bytes) {
		r := mln_wire.Reader {
			bytes = resolved_bytes[:length],
		}
		_, ok := resolved_read(Resolved, &r)
		testing.expectf(t, !ok, "%d bytes of what resolved", length)
	}
}

// The groups of `layers` by their layouts, as a `Source_Style` keeps them. Free them
// with `layer_groups_destroy`.
layer_groups_of :: proc(layers: []^Erased_Evaluated_Layer, transforms: ^Source_Transforms) -> []Layer_Group {
	groups := group_layers_with_transforms(layers, transforms)
	defer group_map_destroy(&groups)
	result := make([dynamic]Layer_Group)
	for &group in groups {
		shared := support.shared_slice_from_dynamic(group.layers, proc(l: ^^Erased_Evaluated_Layer) {
			erased_evaluated_layer_release(l^)
		})
		group.layers = nil
		append(&result, shared)
	}
	return result[:]
}

layer_groups_destroy :: proc(groups: []Layer_Group) {
	for group in groups {
		support.arc_release(group)
	}
	delete(groups, context.allocator)
}

// The id of a group's first layer.
leader_of :: proc(group: Layer_Group) -> string {
	return mln_style.erased_layer_style_base(erased_evaluated_layer_style(group.items[0])).id
}

// The features' leaders in the index that `built` made, which it takes from it.
// Free the list; its strings live until `index` is destroyed.
built_leaders :: proc(built: ^Built) -> (index: Query_Feature_Index, leaders: []string) {
	index = feature_index_feature_index_builder_finish(built.feature_index)
	built.feature_index = {}
	leaders = query_feature_index_leaders(&index)
	return index, leaders
}

// Counts its runs. By its configuration, it drops the first feature (1), edits nothing
// (2), fails (3), or gives the second feature two rings (4).
Counting_Transform :: struct {
	using arc:           support.Arc,
	feature_transformer: Feature_Transformer,
	runs:                int,
}

@(rodata)
counting_transform_vtable := Feature_Transformer_VTable {
	name = proc(self: ^Feature_Transformer) -> string {return "test.counting"},
	plan = proc(self: ^Feature_Transformer, style: ^mln_style.Style, plan: ^Transform_Planner) {},
	transform = proc(self: ^Feature_Transformer, cx: ^Transform_Context, out: ^Transform_Edits) -> mln_style.Error {
		container_of(self, Counting_Transform, "feature_transformer").runs += 1
		switch cx.config[0] {
		case 1:
			return transform_edits_drop_feature(out, 0)
		case 2:
		// No edit.
		case 3:
			return mln_style.error_invalid_argument("the transform failed")
		case 4:
			rings := make([dynamic]mln_style.Geometry_Coordinates)
			for x in ([2]i16{0, 200}) {
				append(
					&rings,
					slice.clone_to_dynamic(
						[]mln_style.Geometry_Coordinate{{x, 0}, {x + 100, 0}, {x + 100, 100}, {x, 0}},
					),
				)
			}
			return transform_edits_replace_geometry(
				out,
				1,
				.Polygon,
				mln_style.Tile_Feature_Geometry_Collection{rings = rings},
			)
		}
		return nil
	},
}

// Attaches `transform` with the configuration `config` to the layer `id`.
attach :: proc(transforms: ^Source_Transforms, id: string, transform: ^Counting_Transform, config: u8) {
	chain := slice.clone_to_dynamic(
		[]Attached_Transform {
			{
				transformer = feature_transformer_retain(&transform.feature_transformer),
				config = support.shared_slice_create([]u8{config}),
				empty_aux = .Run,
			},
		},
	)
	mln_style.sorted_map_insert(
		&transforms.by_layer,
		strings.clone(id),
		support.shared_slice_from_dynamic(chain, attached_transform_destroy),
	)
}

counting_transform_create :: proc() -> ^Counting_Transform {
	transform := support.arc_create(Counting_Transform{})
	transform.feature_transformer = {
		owner  = &transform.arc,
		vtable = &counting_transform_vtable,
	}
	return transform
}

// A chain of transforms runs once for each source layer, whatever the groups that
// share it, those whose layouts wait included; its edits reach the layouts and the
// feature index, and a chain that edits nothing leaves an empty overlay.
@(test)
port__layer__tile_layout__a_chain_of_transforms_runs_once_per_source_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	layers := [?]^Erased_Evaluated_Layer {
		json_layer(t, `{"id": "patterned", "type": "fill", "paint": {"fill-pattern": "stripes"}}`),
		json_layer(t, `{"id": "outline", "type": "line"}`),
		json_layer(t, `{"id": "dots", "type": "circle"}`),
		json_layer(t, `{"id": "elsewhere", "type": "line", "source-layer": "other"}`),
		json_layer(t, `{"id": "plain", "type": "heatmap"}`),
	}
	defer release_layers(layers[:])
	transform := counting_transform_create()
	defer support.arc_release(transform)
	transforms := source_transforms_default()
	defer source_transforms_destroy(&transforms)
	for id in ([3]string{"patterned", "outline", "elsewhere"}) {
		attach(&transforms, id, transform, 1)
	}
	attach(&transforms, "dots", transform, 2)

	data_ := data()
	defer tile_tile_data_destroy(&data_)
	available := string_set({})
	defer mln_style.sorted_set_destroy(&available)
	groups := layer_groups_of(layers[:], &transforms)
	defer layer_groups_destroy(groups)
	input_ := input(&data_, groups, &available)
	defer layout_input_destroy(&input_)
	input_.transforms = &transforms
	discovered, discover_err := discover(&input_)
	if !testing.expectf(t, discover_err == nil, "discover: %s", error_text(discover_err)) {
		discovered_destroy(&discovered)
		return
	}
	testing.expect_value(t, transform.runs, 3)
	if testing.expect_value(t, len(discovered.groups), 5) {
		for group, i in ([5]string{"patterned", "outline", "dots", "elsewhere", "plain"}) {
			testing.expect_value(t, leader_of(discovered.groups[i].layers), group)
			testing.expect_value(t, discovered.groups[i].transformed != nil, group != "plain")
			testing.expect_value(t, discovered.groups[i].layout != nil, group == "patterned")
		}
		testing.expect(t, discovered.groups[0].transformed == discovered.groups[1].transformed)
		overlay := discovered.groups[2].transformed
		testing.expect(t, overlay != nil && transformed_features_is_empty(overlay))
	}

	resolved := resolved_default()
	defer resolved_destroy(&resolved)
	built, build_err := tile_layout_build(discovered, &input_, &resolved)
	defer built_destroy(&built)
	if !testing.expectf(t, build_err == nil, "build: %s", error_text(build_err)) {
		return
	}
	testing.expect_value(t, transform.runs, 3)
	testing.expect_value(t, len(built.feature_index.bucket_layer_ids), 5)
	testing.expect_value(t, len(built.feature_index.transformed_layers), 4)
	for id in ([3]string{"patterned", "outline", "elsewhere"}) {
		edits := built.feature_index.transformed_layers[id]
		testing.expect(t, edits != nil && transformed_features_is_dropped(edits, 0), id)
	}
	index, leaders := built_leaders(&built)
	defer query_feature_index_destroy(&index)
	defer delete(leaders, context.allocator)
	expected := [?]string{"outline", "dots", "dots", "elsewhere", "plain", "plain", "patterned"}
	testing.expectf(t, slice.equal(leaders[:], expected[:]), "%v", leaders)
}

// Layers that share a layout are one group's, whose bucket and place in the index
// all of them read.
@(test)
port__layer__tile_layout__the_layers_of_a_group_share_a_bucket :: proc(t: ^testing.T) {
	testkit.begin(t)
	layers := [?]^Erased_Evaluated_Layer {
		json_layer(t, `{"id": "a", "type": "line"}`),
		json_layer(t, `{"id": "b", "type": "line"}`),
	}
	defer release_layers(layers[:])
	transforms := source_transforms_default()
	defer source_transforms_destroy(&transforms)
	data_ := data()
	defer tile_tile_data_destroy(&data_)
	available := string_set({})
	defer mln_style.sorted_set_destroy(&available)
	groups := layer_groups_of(layers[:], &transforms)
	defer layer_groups_destroy(groups)
	testing.expect_value(t, len(groups), 1)
	input_ := input(&data_, groups, &available)
	defer layout_input_destroy(&input_)
	discovered, discover_err := discover(&input_)
	testing.expectf(t, discover_err == nil, "discover: %s", error_text(discover_err))
	resolved := resolved_default()
	defer resolved_destroy(&resolved)
	built, build_err := tile_layout_build(discovered, &input_, &resolved)
	defer built_destroy(&built)
	testing.expectf(t, build_err == nil, "build: %s", error_text(build_err))
	ids := built.feature_index.bucket_layer_ids["a"]
	testing.expectf(t, slice.equal(ids[:], []string{"a", "b"}), "%v", ids)
	testing.expect(t, layout_buckets_contains_key(&built.buckets, "a"))
	testing.expect(t, layout_buckets_contains_key(&built.buckets, "b"))
}

// The source layer `name` of a tile: one line with the key "class", the value "a" and,
// where `malformed`, a value that the layer lacks. In temp memory.
mvt_layer_bytes :: proc(name: string, malformed := false) -> []u8 {
	temp := context.temp_allocator
	tags := make([dynamic]u8, temp)
	varint(&tags, 0)
	varint(&tags, 7 if malformed else 0)
	feature := make([dynamic]u8, temp)
	bytes_field(&feature, 2, tags[:])
	varint_field(&feature, 3, 2)
	bytes_field(&feature, 4, {9, 0, 0, 10, 2, 2})
	value := make([dynamic]u8, temp)
	bytes_field(&value, 1, transmute([]u8)string("a"))
	layer_ := make([dynamic]u8, temp)
	varint_field(&layer_, 15, 2)
	bytes_field(&layer_, 1, transmute([]u8)name)
	bytes_field(&layer_, 2, feature[:])
	bytes_field(&layer_, 3, transmute([]u8)string("class"))
	bytes_field(&layer_, 4, value[:])
	varint_field(&layer_, 5, 4096)
	tile := make([dynamic]u8, temp)
	bytes_field(&tile, 3, layer_[:])
	return tile[:]
}

// The data of a vector tile whose bytes are `parts` one after another.
mvt_data :: proc(layers: ..[]u8) -> Tile_Tile_Data {
	tile := make([dynamic]u8)
	for bytes_ in layers {
		append(&tile, ..bytes_)
	}
	return mvt_tile_create(mln_wire.shared_bytes_create(tile))
}

// `discover` plans the keys of a source layer whose filters read several sets of
// them, each once, and of no other source layer; it leaves out the groups whose
// source layer the tile lacks.
@(test)
port__layer__tile_layout__discover_plans_the_keys_of_several_filters :: proc(t: ^testing.T) {
	testkit.begin(t)
	layers := [?]^Erased_Evaluated_Layer {
		json_layer(
			t,
			`{"id": "name", "type": "line", "source-layer": "roads", "filter": ["==", ["get", "name"], "x"]}`,
		),
		json_layer(t, `{"id": "all", "type": "line", "source-layer": "roads"}`),
		json_layer(
			t,
			`{"id": "either", "type": "line", "source-layer": "roads",
			"filter": ["any", ["has", "class"], ["has", "name"], ["has", "ramp"]]}`,
		),
		json_layer(
			t,
			`{"id": "class", "type": "line", "source-layer": "roads", "filter": ["==", ["get", "class"], "a"]}`,
		),
		json_layer(
			t,
			`{"id": "water", "type": "line", "source-layer": "water", "filter": ["==", ["get", "class"], "a"]}`,
		),
		json_layer(
			t,
			`{"id": "water too", "type": "line", "source-layer": "water", "filter": ["==", ["get", "class"], "b"]}`,
		),
		json_layer(t, `{"id": "absent", "type": "line", "source-layer": "absent"}`),
	}
	defer release_layers(layers[:])
	transforms := source_transforms_default()
	defer source_transforms_destroy(&transforms)
	available := string_set({})
	defer mln_style.sorted_set_destroy(&available)
	groups := layer_groups_of(layers[:], &transforms)
	defer layer_groups_destroy(groups)
	testing.expect_value(t, len(groups), 7)
	// All the groups, and the water's and the absent one alone, which plan nothing.
	for first in ([2]int{0, 4}) {
		data_ := mvt_data(mvt_layer_bytes("roads"), mvt_layer_bytes("water"))
		defer tile_tile_data_destroy(&data_)
		input_ := input(&data_, groups[first:], &available)
		defer layout_input_destroy(&input_)
		discovered, discover_err := discover(&input_)
		if !testing.expectf(t, discover_err == nil, "discover: %s", error_text(discover_err)) {
			discovered_destroy(&discovered)
			continue
		}
		planned := discovered.filter_groups.planned_keys
		if first == 0 {
			testing.expect_value(t, len(planned), 1)
			keys := slice.clone(planned["roads"][:], context.temp_allocator)
			testing.expectf(t, len(keys) == 3 && keys[0] == "name", "%v", keys)
			slice.sort(keys)
			testing.expectf(t, slice.equal(keys, []string{"class", "name", "ramp"}), "%v", keys)
		} else {
			testing.expect_value(t, len(planned), 0)
		}
		testing.expect_value(t, len(discovered.groups), 6 - first)

		resolved := resolved_default()
		defer resolved_destroy(&resolved)
		built, build_err := tile_layout_build(discovered, &input_, &resolved)
		defer built_destroy(&built)
		if !testing.expectf(t, build_err == nil, "build: %s", error_text(build_err)) {
			continue
		}
		index, leaders := built_leaders(&built)
		defer query_feature_index_destroy(&index)
		defer delete(leaders, context.allocator)
		expected := []string{"all", "either", "class", "water"}
		testing.expectf(t, slice.equal(leaders[:], expected[3 if first != 0 else 0:]), "%v", leaders)
	}
}

// A layout lays out the layers of its tile's zoom, whose range a layer's zooms
// widen to whole levels.
@(test)
port__layer__tile_layout__a_layout_takes_the_layers_of_its_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	layers := [?]^Erased_Evaluated_Layer {
		json_layer(t, `{"id": "from 4", "type": "line", "minzoom": 4}`),
		json_layer(t, `{"id": "from 4.5", "type": "line", "minzoom": 4.5}`),
		json_layer(t, `{"id": "from 5", "type": "line", "minzoom": 5}`),
		json_layer(t, `{"id": "to 4", "type": "line", "maxzoom": 4}`),
		json_layer(t, `{"id": "to 4.5", "type": "line", "maxzoom": 4.5}`),
		json_layer(t, `{"id": "to 5", "type": "line", "maxzoom": 5}`),
	}
	defer release_layers(layers[:])
	transforms := source_transforms_default()
	defer source_transforms_destroy(&transforms)
	data_ := data()
	defer tile_tile_data_destroy(&data_)
	available := string_set({})
	defer mln_style.sorted_set_destroy(&available)
	groups := layer_groups_of(layers[:], &transforms)
	defer layer_groups_destroy(groups)
	input_ := input(&data_, groups, &available)
	defer layout_input_destroy(&input_)
	input_.id = overscaled_tile_id_from_zxy(4, 0, 0)
	discovered, err := discover(&input_)
	defer discovered_destroy(&discovered)
	testing.expectf(t, err == nil, "discover: %s", error_text(err))
	taken := make([dynamic]string, context.temp_allocator)
	for &group in discovered.groups {
		append(&taken, leader_of(group.layers))
	}
	testing.expectf(t, slice.equal(taken[:], []string{"from 4", "from 4.5", "to 4.5", "to 5"}), "%v", taken)
}

// A malformed tile or feature, and a transform that fails, fail the stage that reads
// it, and what the stage had made is freed.
@(test)
port__layer__tile_layout__a_malformed_tile_fails_the_stage_that_reads_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		what:           string,
		layer:          string,
		malformed:      bool, // the feature; else the tile
		config:         u8, // of the transform; 0: none
		discover_fails: bool,
	}
	cases := [?]Case {
		{"a tile", `{"id": "a", "type": "line", "source-layer": "roads"}`, false, 0, true},
		{
			"a feature of a layout that waits",
			`{"id": "a", "type": "fill", "source-layer": "roads", "paint": {"fill-pattern": "stripes"}}`,
			true,
			0,
			true,
		},
		{"a feature of one that doesn't", `{"id": "a", "type": "line", "source-layer": "roads"}`, true, 0, false},
		{"a transform", `{"id": "a", "type": "line", "source-layer": "good"}`, true, 3, true},
	}
	for c in cases {
		layers := [?]^Erased_Evaluated_Layer {
			json_layer(
				t,
				`{"id": "first", "type": "fill", "source-layer": "good", "paint": {"fill-pattern": "stripes"}}`,
			),
			json_layer(t, `{"id": "second", "type": "line", "source-layer": "good"}`),
			json_layer(t, c.layer),
			json_layer(t, `{"id": "last", "type": "circle", "source-layer": "good"}`),
		}
		defer release_layers(layers[:])
		transform := counting_transform_create()
		defer support.arc_release(transform)
		transforms := source_transforms_default()
		defer source_transforms_destroy(&transforms)
		if c.config != 0 {
			attach(&transforms, "a", transform, c.config)
		}
		roads := mvt_layer_bytes("roads", malformed = true) if c.malformed else transmute([]u8)string("CORRUPTED")
		data_ := mvt_data(mvt_layer_bytes("good"), roads)
		defer tile_tile_data_destroy(&data_)
		available := string_set({})
		defer mln_style.sorted_set_destroy(&available)
		groups := layer_groups_of(layers[:], &transforms)
		defer layer_groups_destroy(groups)
		input_ := input(&data_, groups, &available)
		defer layout_input_destroy(&input_)
		input_.transforms = &transforms
		discovered, discover_err := discover(&input_)
		testing.expectf(t, (discover_err != nil) == c.discover_fails, "%s: %s", c.what, error_text(discover_err))
		if discover_err != nil {
			testing.expect(t, discovered.groups == nil)
			continue
		}
		resolved := resolved_default()
		defer resolved_destroy(&resolved)
		built, build_err := tile_layout_build(discovered, &input_, &resolved)
		defer built_destroy(&built)
		testing.expectf(t, build_err != nil, "%s fails the build", c.what)
	}
}

// The images that `image` expressions find unavailable are dependencies of their
// own, and icons where nothing else asks for them.
@(test)
port__layer__tile_layout__unavailable_images_are_icons_unless_patterns :: proc(t: ^testing.T) {
	testkit.begin(t)
	layers := [?]^Erased_Evaluated_Layer {
		json_layer(t, `{"id": "patterned", "type": "fill", "paint": {"fill-pattern": "stripes"}}`),
		json_layer(
			t,
			`{"id": "icons", "type": "symbol", "layout": {
			"icon-image": ["coalesce", ["image", "stripes"], ["image", "missing"], ["image", "marker"]]
		}}`,
		),
	}
	defer release_layers(layers[:])
	transforms := source_transforms_default()
	defer source_transforms_destroy(&transforms)
	data_ := data()
	defer tile_tile_data_destroy(&data_)
	available := string_set({"marker"})
	defer mln_style.sorted_set_destroy(&available)
	groups := layer_groups_of(layers[:], &transforms)
	defer layer_groups_destroy(groups)
	input_ := input(&data_, groups, &available)
	defer layout_input_destroy(&input_)
	discovered, err := discover(&input_)
	defer discovered_destroy(&discovered)
	testing.expectf(t, err == nil, "discover: %s", error_text(err))
	images := &discovered.dependencies.images
	testing.expect_value(t, len(images), 3)
	testing.expect_value(t, images["stripes"], Image_Store_Image_Type.Pattern)
	testing.expect(t, "missing" in images && images["missing"] == .Icon)
	testing.expect(t, "marker" in images && images["marker"] == .Icon)
	unavailable := mln_style.sorted_set_iter(&discovered.dependencies.unavailable_images)
	testing.expectf(t, slice.equal(unavailable, []string{"missing", "stripes"}), "%v", unavailable)
}

// A layout that waits reads the transformed features in both stages: `discover` asks for
// nothing that a dropped one needs, and the build lays the replaced geometry out.
@(test)
port__layer__tile_layout__a_waiting_layout_reads_the_transformed_features :: proc(t: ^testing.T) {
	testkit.begin(t)
	layers := [?]^Erased_Evaluated_Layer {
		json_layer(t, `{"id": "icons", "type": "symbol", "layout": {"icon-image": ["to-string", ["id"]]}}`),
		json_layer(t, `{"id": "patterned", "type": "fill", "paint": {"fill-pattern": "stripes"}}`),
	}
	defer release_layers(layers[:])
	transform := counting_transform_create()
	defer support.arc_release(transform)
	transforms := source_transforms_default()
	defer source_transforms_destroy(&transforms)
	attach(&transforms, "icons", transform, 1)
	attach(&transforms, "patterned", transform, 4)
	data_ := data()
	defer tile_tile_data_destroy(&data_)
	features := &data_.(^Shared_Geo_Json_Features)
	for &feature, i in features^.geo_json_features {
		feature.id = u64(i + 1)
	}
	available := string_set({})
	defer mln_style.sorted_set_destroy(&available)
	groups := layer_groups_of(layers[:], &transforms)
	defer layer_groups_destroy(groups)
	input_ := input(&data_, groups, &available)
	defer layout_input_destroy(&input_)
	input_.transforms = &transforms
	discovered, discover_err := discover(&input_)
	if !testing.expectf(t, discover_err == nil, "discover: %s", error_text(discover_err)) {
		discovered_destroy(&discovered)
		return
	}
	images := image_ids(discovered.dependencies.images)
	slice.sort(images)
	testing.expectf(t, slice.equal(images, []string{"2", "stripes"}), "%v", images)

	resolved := resolved_default()
	defer resolved_destroy(&resolved)
	built, build_err := tile_layout_build(discovered, &input_, &resolved)
	defer built_destroy(&built)
	if !testing.expectf(t, build_err == nil, "build: %s", error_text(build_err)) {
		return
	}
	index, leaders := built_leaders(&built)
	defer query_feature_index_destroy(&index)
	defer delete(leaders, context.allocator)
	testing.expectf(
		t,
		slice.equal(leaders[:], []string{"icons", "patterned", "patterned", "patterned"}),
		"%v",
		leaders,
	)
}

// Layers whose keys hash alike but lay out apart keep groups of their own, in the
// order of their first layers: a fill that rounds its corners, by one distance or
// another, and one that doesn't.
@(test)
port__layer__tile_layout__layers_whose_keys_hash_alike_group_by_their_layouts :: proc(t: ^testing.T) {
	testkit.begin(t)
	layers := [?]^Erased_Evaluated_Layer {
		json_layer(t, `{"id": "a", "type": "fill"}`),
		json_layer(t, `{"id": "b", "type": "fill", "paint": {"fill-rounded-corner-distance": 4}}`),
		json_layer(t, `{"id": "c", "type": "fill", "paint": {"fill-antialias": false}}`),
		json_layer(t, `{"id": "d", "type": "fill"}`),
		json_layer(t, `{"id": "e", "type": "fill", "paint": {"fill-antialias": false}}`),
		json_layer(t, `{"id": "f", "type": "fill", "paint": {"fill-rounded-corner-distance": 8}}`),
	}
	defer release_layers(layers[:])
	transforms := source_transforms_default()
	defer source_transforms_destroy(&transforms)
	groups := layer_groups_of(layers[:], &transforms)
	defer layer_groups_destroy(groups)
	ids := make([dynamic]string, context.temp_allocator)
	for group in groups {
		names := make([dynamic]string, context.temp_allocator)
		for l in group.items {
			append(&names, mln_style.erased_layer_style_base(erased_evaluated_layer_style(l)).id)
		}
		append(&ids, strings.concatenate(names[:], context.temp_allocator))
	}
	testing.expectf(t, slice.equal(ids[:], []string{"ad", "bf", "ce"}), "%v", ids)
}
