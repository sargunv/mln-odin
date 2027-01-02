#+test
#+private file
package mln_builtins

// The placement of the buckets of testdata/symbol_placement, frame by frame,
// against what the oracle shows (its README).

import "core:encoding/endian"
import "core:fmt"
import "core:hash"
import "core:math"
import "core:os"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import mln_wire "mln:wire"

// The buckets of a frame's tiles, by the `bucket` of their keys.
Store :: struct {
	laid_buckets: mln_engine.Laid_Buckets,
	buckets:      [dynamic]^mln_engine.Erased_Bucket, // Owned.
}

@(rodata)
store_vtable := mln_engine.Laid_Buckets_VTable {
	id = proc(
		self: ^mln_engine.Laid_Buckets,
		key: ^mln_engine.Bucket_Key,
	) -> (
		id: mln_engine.Simple_Identity,
		ok: bool,
	) {
		store := container_of(self, Store, "laid_buckets")
		return mln_engine.erased_bucket_id(store.buckets[key.bucket]), true
	},
	bucket = proc(self: ^mln_engine.Laid_Buckets, key: ^mln_engine.Bucket_Key) -> ^mln_engine.Erased_Bucket {
		return container_of(self, Store, "laid_buckets").buckets[key.bucket]
	},
}

// One of a frame's tiles of a layer: its bucket, its tile, and whether it
// fades out.
Frame_Bucket :: struct {
	layer:  int,
	bucket: int,
	tile:   mln_engine.Overscaled_Tile_ID,
	hold:   bool,
}

// Free the view with `mln_engine.view_destroy`.
view_at :: proc(size: [2]u32, globe: bool, latitude, longitude, zoom, pitch, bearing: f64) -> mln_engine.View {
	state := mln_engine.transform_state_default()
	defer mln_engine.transform_state_destroy(&state)
	mln_engine.transform_state_set_size(&state, {width = size.x, height = size.y})
	if globe {
		mln_engine.transform_state_set_projection(&state, mln_engine.view_projection_vertical_perspective())
	}
	center, err := mln_style.unwrapped_lat_lng_make(latitude, longitude)
	fmt.assertf(err == nil, "%v, %v is no valid location", latitude, longitude)
	mln_engine.transform_state_set_lat_lng_zoom(&state, &center, zoom)
	mln_engine.transform_state_set_pitch(&state, math.to_radians(pitch))
	mln_engine.transform_state_set_bearing_rad(&state, math.to_radians(bearing))
	return mln_engine.view_clone(&state.view)
}

// The bits of a float, every NaN alike.
float_bits :: proc(v: f32) -> u32 {
	return 0x7fc0_0000 if v != v else transmute(u32)v
}

write_shape :: proc(text: ^strings.Builder, shape: mln_engine.Shape) {
	switch s in shape {
	case mln_engine.Grid_Aabb:
		fmt.sbprintf(
			text,
			"box %08x %08x %08x %08x",
			float_bits(s.min.x),
			float_bits(s.min.y),
			float_bits(s.max.x),
			float_bits(s.max.y),
		)
	case mln_engine.Shape_Circle:
		fmt.sbprintf(
			text,
			"circle %08x %08x %08x",
			float_bits(s.center.x),
			float_bits(s.center.y),
			float_bits(s.radius),
		)
	}
}

// Free it with `harness_destroy`.
Harness :: struct {
	t:         ^testing.T,
	placement: Symbol_Placement, // Owned.
	store:     Store, // Owned.
	// The bottom layer's, and the top one's.
	values:    [2]mln_engine.Evaluated_Layer(mln_style.Symbol),
	index:     ^mln_engine.Query_Feature_Index, // Borrowed: valid while the test runs.
	mode:      mln_engine.Map_Mode,
	golden:    ^string, // The lines of the frames to come.
	text:      strings.Builder, // What the frame shows, in temp memory.
}

harness_destroy :: proc(self: ^Harness) {
	symbol_placement_type.destroy(&self.placement)
	for bucket in self.store.buckets {
		mln_engine.erased_bucket_destroy(bucket)
	}
	delete(self.store.buckets)
	self^ = {}
}

// Collects the layers of `buckets`, and returns what the engine gives to
// place, bottom to top, under `above` layers of other types, in temp memory.
collect :: proc(
	self: ^Harness,
	buckets: []Frame_Bucket,
	view: ^mln_engine.View,
	shift: f32,
	above: int,
) -> []mln_engine.Placing_Layer {
	table := &symbol_placement_type
	table.begin_frame(&self.placement)
	layers := make([dynamic]mln_engine.Placing_Layer, context.temp_allocator)
	for &values, layer in self.values {
		if !has_layer(buckets, layer) {
			continue
		}
		key := 10 * layer + 3
		cx := mln_engine.Collect_Cx(mln_style.Symbol) {
			key    = key,
			values = &values,
			source = mln_engine.Source_Key(0),
		}
		testing.expect(self.t, !table.collect(&self.placement, &cx, {}))
		symbol_layer := &self.placement.layers[self.placement.active - 1]
		for bucket in buckets {
			if bucket.layer != layer {
				continue
			}
			id := mln_engine.overscaled_tile_id_to_unwrapped(bucket.tile)
			projection := mln_engine.view_projection_data(view, id)
			tile := mln_engine.Placed_Tile {
				id            = id,
				overscaled_id = bucket.tile,
				hold_for_fade = bucket.hold,
				projection    = projection,
				matrix_       = projection.main_matrix,
			}
			bucket_key := mln_engine.Bucket_Key {
				tile   = mln_engine.data_tile_id_make(bucket.tile.overscaled_z, bucket.tile.canonical),
				bucket = bucket.bucket,
			}
			symbol_layer_add_bucket(
				symbol_layer,
				&values,
				&tile,
				bucket_key,
				mln_engine.laid_buckets_get(&self.store.laid_buckets, Symbol_Bucket, &bucket_key),
				self.index,
				{offset = {math.mod(shift, 10.0) + 2.0 * f32(layer), 0.0}, anchor = .Map},
				{offset = {0.0, -math.trunc(shift / 10.0)}, anchor = .Viewport},
			)
		}
		if len(symbol_layer.placement_data) != 0 {
			append(&layers, mln_engine.Placing_Layer{key = key, group = mln_engine.COLLISION_GROUP_ALL})
		}
	}
	for &layer, i in layers {
		layer.position = above + len(layers) - 1 - i
	}
	return layers[:]
}

has_layer :: proc(buckets: []Frame_Bucket, layer: int) -> bool {
	for bucket in buckets {
		if bucket.layer == layer {
			return true
		}
	}
	return false
}

// Runs a frame, which places where `fade` is there, under `above` layers of
// other types, and expects the next golden line.
frame :: proc(
	self: ^Harness,
	name: string,
	buckets: []Frame_Bucket,
	view: ^mln_engine.View,
	shift: f32,
	fade: Maybe(f32),
	above := 0,
	loc := #caller_location,
) {
	table := &symbol_placement_type
	self.text = strings.builder_make(context.temp_allocator)
	layers := collect(self, buckets, view, shift, above)
	prepared := table.prepare(
		&self.placement,
		layers,
		&{view = view, mode = self.mode, buckets = &self.store.laid_buckets},
	)
	fmt.sbprintfln(&self.text, "prepared %v %v", prepared.added, prepared.changed)
	index := mln_engine.collision_index_make(view, self.mode)
	defer mln_engine.collision_index_destroy(&index)
	records: [dynamic]mln_engine.Placed_Symbol_Data
	defer {
		support.destroy_list(&records, mln_engine.placed_symbol_data_destroy)
	}
	tested: [dynamic]mln_engine.Tested_Shape
	defer delete(tested)
	fade_, places := fade.?
	if places {
		cx := mln_engine.Place_Cx {
			index   = &index,
			view    = view,
			mode    = self.mode,
			buckets = &self.store.laid_buckets,
			records = &records if self.mode == .Tile else nil,
			tested  = &tested,
		}
		table.begin(&self.placement, &cx)
		if self.mode == .Tile {
			table.place_crossing(&self.placement, layers, &cx)
		}
		#reverse for &layer in layers {
			table.place(&self.placement, &layer, &cx)
		}
		placed := table.commit(&self.placement, &{mode = self.mode, fade = fade_, buckets = &self.store.laid_buckets})
		fmt.sbprintfln(&self.text, "placed %v %v", placed.changed, placed.settled)
	}
	changed := mln_engine.changed_buckets_default()
	defer mln_engine.changed_buckets_destroy(&changed)
	table.update(
		&self.placement,
		&{
			view = view,
			mode = self.mode,
			placed = places,
			index = &index,
			buckets = &self.store.laid_buckets,
			changed = &changed,
		},
	)
	write_tested(self, records[:], tested[:])
	write_layers(self)
	write_states(self, &changed, &index)
	write_symbols(self)
	texts, icons := 0, 0
	for _, placement in self.placement.current.placements {
		texts += int(placement.text)
		icons += int(placement.icon)
	}
	line := fmt.tprintf(
		"%s %d %d %d %d %d %d %d %d %d %016x",
		name,
		int(prepared.added),
		int(prepared.changed),
		len(tested),
		len(records),
		len(self.placement.current.placements),
		texts,
		icons,
		len(self.placement.current.variable_offsets),
		len(self.placement.current.placed_orientations),
		hash.fnv64a(self.text.buf[:]),
	)
	golden, _ := support.lines_next(self.golden)
	testing.expectf(self.t, testkit.golden_text(line, golden, hashes = true), "%s\nnot %s", line, golden, loc = loc)
	if directory := os.get_env("PORT_PLACEMENT_TEXT", context.temp_allocator); directory != "" {
		file, _ := strings.replace_all(name, " ", "_", context.temp_allocator)
		_ = os.write_entire_file(fmt.tprintf("%s/%s.txt", directory, file), self.text.buf[:])
	}
}

write_tested :: proc(self: ^Harness, records: []mln_engine.Placed_Symbol_Data, tested: []mln_engine.Tested_Shape) {
	text := &self.text
	for t in tested {
		strings.write_string(text, "tested ")
		write_shape(text, t.shape)
		fmt.sbprintfln(text, " %v", t.placed)
	}
	for r in records {
		fmt.sbprintf(text, "record %s ", r.key)
		for part in ([2]Maybe(mln_engine.Grid_Aabb){r.text_collision_box, r.icon_collision_box}) {
			if aabb, ok := part.?; ok {
				write_shape(text, aabb)
			} else {
				strings.write_string(text, "-")
			}
			strings.write_string(text, " ")
		}
		fmt.sbprintfln(
			text,
			"%v %v %v %08x %s",
			r.text_placed,
			r.icon_placed,
			r.intersects_tile_border,
			float_bits(r.viewport_padding),
			r.layer,
		)
	}
}

write_layers :: proc(self: ^Harness) {
	text := &self.text
	run := &self.placement.run
	fmt.sbprintfln(text, "run %08x %08x", float_bits(run.placement_zoom), float_bits(run.pitch_factor))
	inputs := &self.placement.positions_inputs
	fmt.sbprintfln(text, "inputs %d %d", inputs.placement, inputs.view)
	for &layer in self.placement.layers {
		fmt.sbprintfln(text, "layer %d %s %v", layer.key, layer.style.id, layer.reindexed)
		write_list :: proc(text: ^strings.Builder, kind: string, list: []Bucket_Placement_Data) {
			for data in list {
				fmt.sbprintf(text, "%s %d %v", kind, data.bucket.bucket, data.feature_index != nil)
				if range, ok := data.sort_key_range.?; ok {
					fmt.sbprintf(text, " %08x %d %d", float_bits(range.sort_key), range.start, range.end)
				}
				strings.write_byte(text, '\n')
			}
		}
		write_list(text, "places", layer.placement_data[:])
		write_list(text, "follows", layer.follower_data[:])
	}
}

write_states :: proc(self: ^Harness, changed: ^mln_engine.Changed_Buckets, index: ^mln_engine.Collision_Index) {
	text := &self.text
	for bucket, i in self.store.buckets {
		id := mln_engine.erased_bucket_id(bucket)
		for wrap in i16(-2) ..= 2 {
			state := symbol_placement_bucket_state(&self.placement, id, wrap)
			if state == nil {
				continue
			}
			fmt.sbprintfln(
				text,
				"state %d %d %d %d %08x %v %v",
				i,
				wrap,
				state.bucket_instance_id,
				state.cross_tile_ids_revision,
				float_bits(state.sorted_angle),
				state.has_uninitialized_symbols,
				state.has_variable_placement,
			)
			if changes, ok := changed.wrapped[mln_engine.Changed_Buckets_Wrapped{bucket = id, wrap = wrap}]; ok {
				fmt.sbprintfln(
					text,
					"changed %v %v %v %v",
					changes.paint,
					changes.opacity,
					changes.dynamic_,
					changes.sort,
				)
			}
			strings.write_string(text, "ids")
			for cross_tile_id in state.cross_tile_ids {
				fmt.sbprintf(text, " %d", cross_tile_id)
			}
			strings.write_string(text, "\norder")
			for feature in support.shared_slice_items(state.feature_sort_order) {
				fmt.sbprintf(text, " %d", feature)
			}
			strings.write_byte(text, '\n')
			if data, ok := index.retained_query_data[state.bucket_instance_id]; ok {
				fmt.sbprintfln(
					text,
					"retained %d %v %d %d %d %d",
					data.bucket_instance_id,
					data.feature_index != nil,
					data.tile_id.overscaled_z,
					data.tile_id.canonical.x,
					data.tile_id.canonical.y,
					len(support.shared_slice_items(data.feature_sort_order)),
				)
			}
			for buffer in ([3]^Buffer_Placement_State{&state.text, &state.icon, &state.sdf_icon}) {
				write_buffer(text, buffer)
			}
		}
	}
}

write_buffer :: proc(text: ^strings.Builder, buffer: ^Buffer_Placement_State) {
	fmt.sbprintf(text, "buffer %v hidden", buffer.all_hidden)
	for hidden in buffer.hidden {
		fmt.sbprintf(text, " %d", int(hidden))
	}
	strings.write_string(text, " opacity")
	for i := 0; i < len(buffer.opacity_attribute_data); i += 4 {
		fmt.sbprintf(text, " %08x", float_bits(buffer.opacity_attribute_data[i].a1[0]))
	}
	for sorted in ([2]Maybe([dynamic]u16){buffer.sorted_indexes, buffer.sorted_map_indexes}) {
		if indexes, ok := sorted.?; ok {
			strings.write_string(text, " sorted")
			for index in indexes {
				fmt.sbprintf(text, " %d", index)
			}
		}
	}
	write_positions :: proc(text: ^strings.Builder, id: string, data: []Symbol_Dynamic_Layout_Vertex) {
		fmt.sbprintf(text, " dynamic %s", id)
		for i := 0; i < len(data); i += 4 {
			for v in data[i].a1 {
				fmt.sbprintf(text, " %08x", float_bits(v))
			}
		}
	}
	write_positions(text, "", buffer.dynamic_attribute_data[:])
	own := &buffer.layer_dynamic_attribute_data
	for id, i in own.keys {
		write_positions(text, id, own.values[i][:])
	}
	strings.write_byte(text, '\n')
}

write_symbols :: proc(self: ^Harness) {
	text := &self.text
	symbols := &self.placement.current
	most := u32(0)
	for id in symbols.placements {
		most = max(most, id)
	}
	for id in symbols.opacities {
		most = max(most, id)
	}
	for id in symbols.variable_offsets {
		most = max(most, id)
	}
	for id in symbols.placed_orientations {
		most = max(most, id)
	}
	for id in 1 ..= most {
		if p, ok := symbols.placements[id]; ok {
			fmt.sbprintfln(text, "placement %d %v %v %v", id, p.text, p.icon, p.skip_fade)
		}
		if o, ok := symbols.opacities[id]; ok {
			fmt.sbprintfln(
				text,
				"opacity %d %08x %v %08x %v",
				id,
				float_bits(o.text.opacity),
				o.text.placed,
				float_bits(o.icon.opacity),
				o.icon.placed,
			)
		}
		if o, ok := &symbols.variable_offsets[id]; ok {
			shift := variable_offset_render_shift(o, 16.0)
			fmt.sbprintfln(
				text,
				"offset %d %d %08x %08x %08x %08x %08x %08x %08x",
				id,
				int(o.anchor),
				float_bits(o.offset[0]),
				float_bits(o.offset[1]),
				float_bits(o.width),
				float_bits(o.height),
				float_bits(o.text_box_scale),
				float_bits(shift.x),
				float_bits(shift.y),
			)
		}
		if o, ok := symbols.placed_orientations[id]; ok {
			fmt.sbprintfln(text, "orientation %d %v", id, o == .Vertical)
		}
	}
}

// The features of the tiles, whose properties the filters of the buckets read.
// Release it with `support.arc_release`.
feature_index_create :: proc() -> ^mln_engine.Query_Feature_Index {
	features := make([dynamic]mln_engine.Geo_Json_Feature, 0, 64)
	for i in 0 ..< 64 {
		properties := mln_style.value_object_make(context.allocator)
		insert :: proc(properties: ^mln_style.Property_Map, name: string, value: mln_style.Feature_Value) {
			mln_style.sorted_map_insert(properties, strings.clone(name), value)
		}
		insert(&properties, "kind", strings.clone("star" if i % 2 == 0 else "moon"))
		insert(&properties, "max-distance", 0.9 + 0.2 * f64(i % 3))
		insert(&properties, "min-pitch", 10.0 * f64(i % 3))
		append(
			&features,
			mln_engine.Geo_Json_Feature {
				geometry = geo_types.point_make(i16(0), 0),
				properties = mln_style.shared_property_map_create(properties),
				id = u64(i),
				destroy_p = mln_style.shared_property_map_release,
			},
		)
	}
	return support.arc_create(
		mln_engine.Query_Feature_Index {
			tile_data = mln_engine.Tile_Tile_Data(mln_engine.shared_geo_json_features_create(features)),
			contents_allocator = context.allocator,
		},
		mln_engine.query_feature_index_destroy,
	)
}

// The buckets of testdata/symbol_placement/buckets.bin, each led by the layer
// `l<index>`. Free each with `symbol_bucket_destroy`, then the list.
read_buckets :: proc(t: ^testing.T) -> (buckets: [dynamic]Symbol_Bucket) {
	functions := mln_style.functions_make()
	defer mln_style.functions_destroy(&functions)
	testing.expect(t, mln_style.register_builtin_functions(&functions) == nil)
	path := testkit.package_file("testdata/symbol_placement/buckets.bin")
	file, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.fail_now(t, path)
	}
	for rest := file; len(rest) != 0; {
		length, _ := endian.get_u32(rest, .Little)
		parts := [?]any{functions}
		r := mln_wire.Reader {
			bytes    = rest[4:4 + length],
			context_ = parts[:],
		}
		bucket, ok := symbol_bucket_read(Symbol_Bucket, &r)
		if !testing.expectf(t, ok && len(r.bytes) == 0, "bucket %d: %s", len(buckets), r.error) {
			symbol_bucket_destroy(&bucket)
			break
		}
		support.arc_release(bucket.bucket_leader_id)
		bucket.bucket_leader_id = support.shared_string_create(fmt.tprintf("l%d", len(buckets)))
		append(&buckets, bucket)
		rest = rest[4 + length:]
	}
	return buckets
}

// Each bucket in a map of each mode, flat, tilted or a globe: in the tiles of a
// layer, some of which may fade out, under a layer that places another bucket
// and draws one of these. The frames move the camera, wrap the tiles around the
// world, take layers away and drop the placement and the index.
@(test)
port__layers__symbol__placement__shows_what_rust_shows :: proc(t: ^testing.T) {
	testkit.begin(t)
	buckets := read_buckets(t)
	defer {
		support.destroy_list(&buckets, symbol_bucket_destroy)
	}
	count := len(buckets)
	index := feature_index_create()
	defer support.arc_release(index)
	path := testkit.package_file("testdata/symbol_placement/placement.txt")
	file, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.fail_now(t, path)
	}
	defer delete(file)
	golden := string(file)

	Scenario :: struct {
		name:    string,
		mode:    mln_engine.Map_Mode,
		globe:   bool,
		pitch:   f64,
		bearing: f64,
		zoom:    f64,
	}
	scenarios := [?]Scenario {
		{"flat", .Continuous, false, 0.0, 0.0, 2.0},
		{"tilted", .Continuous, false, 45.0, 30.0, 2.3},
		{"globe", .Continuous, true, 20.0, 0.0, 2.1},
		{"static", .Static, false, 50.0, -70.0, 2.4},
		{"tile", .Tile, false, 0.0, 0.0, 2.0},
	}
	for scenario in scenarios {
		for i in 0 ..< count {
			run_scenario(
				t,
				buckets[:],
				i,
				index,
				scenario.name,
				scenario.mode,
				scenario.globe,
				{scenario.pitch, scenario.bearing, scenario.zoom},
				&golden,
			)
			free_all(context.temp_allocator)
		}
	}
	testing.expect_value(t, golden, "")
}

run_scenario :: proc(
	t: ^testing.T,
	buckets: []Symbol_Bucket,
	i: int,
	index: ^mln_engine.Query_Feature_Index,
	scenario: string,
	mode: mln_engine.Map_Mode,
	globe: bool,
	camera: [3]f64,
	golden: ^string,
) {
	pitch, bearing, zoom := camera[0], camera[1], camera[2]
	j := (i + 1) % len(buckets)
	styles: [2]^mln_style.Layer_Style(mln_style.Symbol)
	for &style, layer in styles {
		of := j if layer == 1 else i
		style = support.arc_create(mln_style.Layer_Style(mln_style.Symbol){})
		style.id = fmt.tprintf("l%d", of)
		style.source = fmt.tprintf("s%d", of % 2)
	}
	defer for style in styles {
		testing.expect_value(t, support.arc_strong_count(style), 1)
		support.arc_release(style)
	}
	harness := Harness {
		t = t,
		placement = symbol_placement_type.default(context.allocator),
		store = {laid_buckets = {vtable = &store_vtable}, buckets = make([dynamic]^mln_engine.Erased_Bucket)},
		values = {{style = styles[0]}, {style = styles[1]}},
		index = index,
		mode = mode,
		golden = golden,
	}
	defer harness_destroy(&harness)
	for of, copy in ([6]int{i, i, i, j, i, i}) {
		bucket := symbol_bucket_clone(&buckets[of])
		if copy == 5 {
			// It lacks the texts of every second symbol, which makes them new
			// where the first replaces it.
			for k := 1; k < len(bucket.symbol_instances); k += 2 {
				bucket.symbol_instances[k].key = {}
			}
		}
		bucket.just_reloaded = just_reloaded_make((copy + i) % 3 == 0)
		append(&harness.store.buckets, mln_engine.erase(bucket, &symbol_bucket_type))
	}

	// The bottom layer: a tile over itself at the next zoom, which may fade
	// out, one beside it that may, and a finer one. The top one: another
	// bucket's tile, and a bucket of the bottom's, which it draws.
	tiles :: proc(wrap: i16, i: int) -> [6]Frame_Bucket {
		tile :: mln_engine.overscaled_tile_id_with_zxy
		return {
			{layer = 0, bucket = 1, tile = tile(3, wrap, 2, 1, 1), hold = i % 2 == 0},
			{layer = 0, bucket = 0, tile = tile(2, wrap, 2, 1, 1), hold = false},
			{layer = 0, bucket = 2, tile = tile(2, wrap, 2, 2, 1), hold = i % 3 == 0},
			{layer = 0, bucket = 4, tile = tile(3, wrap, 3, 3, 3), hold = false},
			{layer = 1, bucket = 3, tile = tile(4, wrap, 2, 1, 1), hold = false},
			{layer = 1, bucket = 0, tile = tile(2, wrap, 2, 1, 1), hold = false},
		}
	}
	size := [2]u32{512, 512} if mode == .Tile else {600, 500}
	view := view_at(size, globe, 40.979_898_069_620_13, -45.0, zoom, pitch, bearing)
	defer mln_engine.view_destroy(&view)
	turned := view_at(size, globe, 38.0, -40.0, zoom + 0.25, 30.0 - pitch / 2.0, bearing + 20.0)
	defer mln_engine.view_destroy(&turned)
	all := tiles(0, i)
	name :: proc(scenario: string, i: int, frame: string) -> string {
		return fmt.tprintf("%s %d %s", scenario, i, frame)
	}
	frame(&harness, name(scenario, i, "loaded"), all[:], &view, 0.0, nil)
	frame(&harness, name(scenario, i, "first"), all[1:], &view, 0.0, 0.0)
	frame(&harness, name(scenario, i, "joined"), all[:], &view, 0.0, nil)
	frame(&harness, name(scenario, i, "still"), all[:], &view, 0.0, nil)
	if mode == .Tile {
		frame(&harness, name(scenario, i, "again"), all[:], &view, 57.0, 1.0)
		return
	}
	table := &symbol_placement_type
	frame(&harness, name(scenario, i, "fewer"), all[4:5], &view, 0.0, nil)
	frame(&harness, name(scenario, i, "regained"), all[:], &view, 0.0, nil)
	frame(&harness, name(scenario, i, "moved"), all[:], &turned, 45.0, 0.4)
	frame(&harness, name(scenario, i, "panned"), all[:], &view, 45.0, nil)
	table.handle_wrap_jump(&harness.placement, 1)
	// Another bucket's symbols take the ids of those it replaces.
	wrapped := tiles(1, i)
	wrapped[2].bucket = 0
	frame(&harness, name(scenario, i, "wrapped"), wrapped[2:4], &view, 45.0, 0.5)
	table.handle_wrap_jump(&harness.placement, -1)
	frame(&harness, name(scenario, i, "back"), all[:], &view, 0.0, 0.5)
	frame(&harness, name(scenario, i, "faded"), all[:], &view, 0.0, 1.0)
	frame(&harness, name(scenario, i, "text"), all[:], &view, 3.0, nil)
	frame(&harness, name(scenario, i, "icon"), all[:], &view, 10.0, nil)
	frame(&harness, name(scenario, i, "under"), all[:], &view, 0.0, nil, above = 1)
	table.forget_buckets(&harness.placement)
	frame(&harness, name(scenario, i, "afresh"), all[:], &view, 0.0, nil)
	drawn := [5]Frame_Bucket{all[0], all[1], all[2], all[3], all[5]}
	frame(&harness, name(scenario, i, "drawn"), drawn[:], &view, 0.0, 0.5)
	// On the globe, a tile's state follows it to its new wrap.
	other := all
	other[1].tile = mln_engine.overscaled_tile_id_unwrap_to(other[1].tile, -1)
	other[5].tile = other[1].tile
	frame(&harness, name(scenario, i, "elsewhere"), other[:], &view, 0.0, nil)
	table.forget_buckets(&harness.placement)
	frame(&harness, name(scenario, i, "reindexed"), all[:5], &turned, 0.0, 0.25)
	table.forget_placement(&harness.placement)
	frame(&harness, name(scenario, i, "forgotten"), all[:], &turned, 0.0, nil)
	frame(&harness, name(scenario, i, "last"), all[:], &turned, 0.0, 1.0)
	table.forget_buckets(&harness.placement)
	some := [2]Frame_Bucket{all[1], all[4]}
	some[0].bucket = 5
	frame(&harness, name(scenario, i, "some"), some[:], &turned, 0.0, 0.5)
	some[0].bucket = 0
	frame(&harness, name(scenario, i, "whole"), some[:], &turned, 0.0, 0.5)
	// The other bucket leaves and returns, with a new state each time.
	frame(&harness, name(scenario, i, "alone"), some[:1], &turned, 0.0, nil)
	frame(&harness, name(scenario, i, "returned"), some[:], &turned, 0.0, 0.5)
	frame(&harness, name(scenario, i, "alone again"), some[:1], &turned, 0.0, nil)
	frame(&harness, name(scenario, i, "returned again"), some[:], &turned, 0.0, nil)
}
