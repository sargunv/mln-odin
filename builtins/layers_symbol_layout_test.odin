#+test
#+private file
package mln_builtins

// feature: bench
@(require) import "base:runtime"
@(require) import "core:fmt" // feature: bench
@(require) import "core:os" // feature: bench
import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import mln_wire "mln:wire"

@(test)
layers__symbol__layout__tests__a_cut_tile_joins_the_lines_that_connect_to_its_own :: proc(t: ^testing.T) {
	testkit.begin(t)
	half := i16(mln_style.EXTENT / 2)
	line :: proc(id: u64, points: [][2]i16) -> mln_engine.Geo_Json_Feature {
		return {
			geometry = geo_types.Geometry(i16)(geo_types.line_string_from_iter(points)),
			properties = mln_style.shared_property_map_create(mln_style.value_object_make(context.allocator)),
			id = id,
			destroy_p = mln_style.shared_property_map_release,
		}
	}
	// The cut tile is the ancestor's north-west quarter: 0 and 2 reach
	// it, 1 continues 2 away from it, and 3 is near but apart.
	lines := slice.clone_to_dynamic(
		[]mln_engine.Geo_Json_Feature {
			line(0, {{half - 400, 100}, {half - 100, 100}}),
			line(1, {{half + 600, 100}, {half + 900, 100}}),
			line(2, {{half - 100, 100}, {half + 600, 100}}),
			line(3, {{half + 600, 300}, {half + 900, 300}}),
		},
	)
	ancestor := support.arc_create(
		mln_engine.ancestor_make(mln_engine.shared_geo_json_features_create(lines)),
		mln_engine.ancestor_destroy,
	)
	cut, cut_ok := mln_engine.cut_of(mln_style.canonical_tile_id_make(1, 0, 0), 0)
	if !cut_ok {
		testing.fail_now(t, "a cut")
	}
	data := mln_engine.Tile_Tile_Data(
		support.arc_create(mln_engine.cut_data_make(ancestor, cut), mln_engine.cut_data_destroy),
	)
	defer mln_engine.tile_tile_data_destroy(&data)
	layer, ok, err := mln_engine.tile_tile_data_layer(&data, "lines")
	defer mln_engine.tile_layer_destroy(&layer)
	if err != nil || !ok {
		testing.fail_now(t, "no layer")
	}
	uncut, uncut_ok := mln_engine.tile_layer_uncut(&layer)
	if !uncut_ok {
		testing.fail_now(t, "the layer is not cut")
	}
	joining := make([dynamic]mln_style.Identifier, context.temp_allocator)
	it := joinable(
		uncut,
		mln_engine.tile_layer_len(&layer),
		proc(index: int, included: bool) -> bool {return included},
		true,
	)
	for feature_ in joinable_next(&it) {
		feature := feature_
		append(&joining, mln_style.geometry_tile_feature_id(&feature.geometry_tile_feature, context.temp_allocator))
	}
	one := mln_style.Identifier(u64(1))
	testing.expectf(t, len(joining) == 1 && mln_style.identifier_equal(&joining[0], &one), "%v", joining)
}

// testdata/layers_symbol_layouts holds what the oracle lays out of the same
// tiles (README.md there).

// The helpers are outside the `when` below, where Odin rejects a file's
// declaration of a name that another file declares for the package.

// The words of a line of the testdata.
Words :: struct {
	rest: string, // Borrowed: valid while the file's text is.
}

next_word :: proc(words: ^Words) -> string {
	word, ok := support.split_whitespace_next(&words.rest)
	assert(ok, "a word")
	return word
}

next_int :: proc(words: ^Words) -> int {
	value, ok := support.parse_int(int, next_word(words))
	assert(ok, "an integer")
	return value
}

// The value of a feature's property. Returns memory from `allocator`.
next_value :: proc(words: ^Words, allocator := context.allocator) -> mln_style.Feature_Value {
	word := next_word(words)
	value: mln_style.Feature_Value
	ok := true
	switch word[0] {
	case 'u':
		value, ok = support.parse_int(u64, word[1:])
	case 'i':
		value, ok = support.parse_int(i64, word[1:])
	case 'd':
		value, ok = support.parse_f64(word[1:])
	case:
		text, _ := strings.replace_all(word[1:], "_", " ", context.temp_allocator)
		text, _ = strings.replace_all(text, "|", "\n", context.temp_allocator)
		value = strings.clone(text, allocator)
	}
	assert(ok, "a value")
	return value
}

next_line :: proc(words: ^Words) -> [dynamic][2]i16 {
	line := make([dynamic][2]i16)
	count := next_int(words)
	for _ in 0 ..< count {
		x := next_int(words)
		append(&line, [2]i16{i16(x), i16(next_int(words))})
	}
	return line
}

// The feature of a line `feature ..` of layouts.txt.
feature_of :: proc(words: ^Words) -> mln_engine.Geo_Json_Feature {
	id := mln_style.Identifier(mln_style.Identifier_Null{})
	if word := next_word(words); word != "null" {
		value, ok := support.parse_int(u64, word)
		assert(ok, "an id")
		id = value
	}
	properties := mln_style.value_object_make(context.allocator)
	property_count := next_int(words)
	for _ in 0 ..< property_count {
		name := strings.clone(next_word(words), properties.allocator)
		mln_style.sorted_map_insert(&properties, name, next_value(words, properties.allocator))
	}
	kind := next_word(words)
	count := next_int(words)
	geometry: geo_types.Geometry(i16)
	switch kind {
	case "P":
		line := next_line(words)
		if len(line) == 1 {
			geometry = geo_types.point_make(line[0].x, line[0].y)
			delete(line)
		} else {
			points := make([dynamic]geo_types.Point(i16))
			for point in line {
				append(&points, geo_types.point_make(point.x, point.y))
			}
			delete(line)
			geometry = geo_types.Multi_Point(i16){points}
		}
	case "L":
		if count == 1 {
			geometry = geo_types.Line_String(i16){next_line(words)}
		} else {
			lines := make([dynamic]geo_types.Line_String(i16))
			for _ in 0 ..< count {
				append(&lines, geo_types.Line_String(i16){next_line(words)})
			}
			geometry = geo_types.Multi_Line_String(i16){lines}
		}
	case:
		outer := geo_types.Line_String(i16){next_line(words)}
		holes := make([dynamic]geo_types.Line_String(i16))
		for _ in 1 ..< count {
			append(&holes, geo_types.Line_String(i16){next_line(words)})
		}
		geometry = geo_types.polygon_make(outer, holes)
	}
	return {
		geometry = geometry,
		properties = mln_style.shared_property_map_create(properties),
		id = id,
		destroy_p = mln_style.shared_property_map_release,
	}
}

// Gives `style` an image of `size` transparent pixels. `stretch` applies to both
// axes; nil: None.
add_image :: proc(
	t: ^testing.T,
	style: ^mln_style.Style,
	id: string,
	size: [2]u32,
	pixel_ratio: f32,
	sdf: bool,
	stretch: Maybe(mln_style.Image_Stretch) = nil,
	content: Maybe(mln_style.Image_Content) = nil,
	text_fit: Maybe(mln_style.Text_Fit) = nil,
) {
	stretches: [2]mln_style.Image_Stretches
	for &axis in stretches {
		axis = make(mln_style.Image_Stretches)
		if pair, ok := stretch.?; ok {
			append(&axis, pair)
		}
	}
	image, image_err := mln_style.style_image_make(
		strings.clone(id),
		mln_style.bitmap_image_make(mln_style.Premultiplied, {size.x, size.y}),
		pixel_ratio,
		sdf,
		stretches[0],
		stretches[1],
		content,
		text_fit,
		nil,
	)
	if image_err != nil {
		testing.fail_now(t, image_err.message)
	}
	edit := mln_style.Edit(support.arc_create(image, mln_style.style_image_destroy))
	if err := mln_style.style_apply(style, edit); err != nil {
		testing.fail_now(t, err.message)
	}
}

// Gives `faces` the numbers that the oracle gives them: 1000 and up. A face at
// `local://fallback` or `local://system` is what an app adds: a fallback face
// without a name, or the device's fonts.
number_faces :: proc(faces: ^mln_engine.Font_Faces) {
	for &face, i in faces {
		face.font = mln_engine.Glyph_Font_Face(1000 + i)
		system := face.url == "local://system"
		if system {
			face.font = mln_engine.GLYPH_FONT_SYSTEM
		}
		if system || face.url == "local://fallback" {
			delete(face.name, face.allocator)
			face.name = ""
		}
	}
}

next_f32 :: proc(words: ^Words) -> f32 {
	value, ok := support.parse_f32(next_word(words))
	assert(ok, "a number")
	return value
}

// The texts of a line `shape ..` of layouts.txt and how a font face shapes it.
Shape :: struct {
	stack:  mln_engine.Font_Stack, // In temp memory.
	key:    mln_engine.Shape_Requests_Key,
	text:   [dynamic]rune, // In temp memory.
	shaped: ^mln_engine.Shaped_Text, // Strong.
}

// Reads a line `shape ..`, and adds the glyphs it draws to `glyphs`.
shape_of :: proc(words: ^Words, glyphs: ^mln_engine.Glyph_Positions) -> (shape: Shape) {
	unescaped :: proc(word: string) -> string {
		text, _ := strings.replace_all(word, "_", " ", context.temp_allocator)
		text, _ = strings.replace_all(text, "|", "\n", context.temp_allocator)
		return text
	}
	shape.key.font = mln_engine.Glyph_Font(next_int(words))
	shape.key.orientation = .Upright if next_int(words) == 1 else .Horizontal
	name_count := next_int(words)
	shape.stack = make(mln_engine.Font_Stack, context.temp_allocator)
	for _ in 0 ..< name_count {
		append(&shape.stack, unescaped(next_word(words)))
	}
	shape.text = make([dynamic]rune, context.temp_allocator)
	for c_ in unescaped(next_word(words)) {
		append(&shape.text, c_)
	}
	stack_hash := mln_engine.font_stack_hash(&shape.stack)
	if !mln_style.sorted_map_contains_key(&glyphs.glyphs, stack_hash) {
		mln_style.sorted_map_insert(
			&glyphs.glyphs,
			stack_hash,
			mln_engine.glyph_positions_stack_default(glyphs.glyphs.allocator),
		)
	}
	positions, _ := mln_style.sorted_map_get(&glyphs.glyphs, stack_hash)
	// The font file of a face is its glyph 0, which draws nothing here.
	face := shape.key.font
	if face == mln_engine.GLYPH_FONT_SYSTEM {
		face = mln_engine.Glyph_Font_Face(2000) // The device's font that draws them.
	} else {
		mln_style.sorted_map_insert(positions, mln_engine.Glyph_ID{code = 0, font = face}, nil)
	}
	shaped := mln_engine.shaped_text_default()
	glyph_count := next_int(words)
	for i in 0 ..< glyph_count {
		id := mln_engine.Glyph_ID {
			code = u16(next_int(words)),
			font = face,
		}
		x_offset, y_offset := next_f32(words), next_f32(words)
		adjust := mln_engine.Glyph_Adjust {
			x_offset = x_offset,
			y_offset = y_offset,
			advance  = next_f32(words),
		}
		append(
			&shaped.glyphs,
			mln_engine.Shaped_Glyph{id = id, cluster = u16(i * len(shape.text) / glyph_count), adjust = adjust},
		)
		position: Maybe(mln_engine.Glyph_Position)
		if next_word(words) == "+" {
			x, y, w, h := next_int(words), next_int(words), next_int(words), next_int(words)
			_, _ = next_int(words), next_int(words) // The bitmap's size, which the layout doesn't use.
			left, top := next_f32(words), next_f32(words)
			advance := next_int(words)
			position = mln_engine.Glyph_Position {
				rect = {u16(x), u16(y), u16(w), u16(h)},
				metrics = {
					left = left,
					top = top,
					advance = u32(advance),
					texture_scale = 2.0 if next_int(words) == 1 else 1.0,
				},
			}
		}
		mln_style.sorted_map_insert(positions, id, position)
	}
	shape.shaped = support.arc_create(shaped, mln_engine.shaped_text_destroy)
	return shape
}

// The shapings in `results` that `shape`'s goes with. The map is valid until
// `results` changes.
shapings_of :: proc(results: ^mln_engine.Shape_Results, shape: ^Shape) -> ^mln_engine.Shape_Results_Texts {
	if !mln_style.sorted_map_contains_key(results, shape.stack) {
		mln_style.sorted_map_insert(
			results,
			mln_engine.font_stack_clone(&shape.stack),
			mln_engine.shape_results_stack_default(),
		)
	}
	types, _ := mln_style.sorted_map_get(results, shape.stack)
	if !mln_style.sorted_map_contains_key(types, shape.key) {
		mln_style.sorted_map_insert(types, shape.key, mln_engine.shape_results_texts_default())
	}
	texts, _ := mln_style.sorted_map_get(types, shape.key)
	return texts
}

// FNV-1a of `bytes_`.
fnv :: proc(bytes_: []u8) -> u64 {
	hash_ := u64(0xcbf2_9ce4_8422_2325)
	for byte_ in bytes_ {
		hash_ = (hash_ ~ u64(byte_)) * 0x100_0000_01b3
	}
	return hash_
}

// Checks the bucket of the layer `id` against the line `bucket ..` of its case.
// Under `PORT_LAYOUTS_OUT=<dir>` it writes the bucket's bytes there, as the oracle
// does, to find the first that differs.
expect_golden_bucket :: proc(t: ^testing.T, bucket: ^Symbol_Bucket, case_, id: string, words: ^Words) {
	first := next_word(words)
	if first == "none" {
		testing.expectf(t, bucket == nil, "%s, %s: a bucket", case_, id)
		return
	}
	if !testing.expectf(t, bucket != nil, "%s, %s: no bucket", case_, id) {
		return
	}
	w := mln_wire.writer_make()
	defer mln_wire.writer_destroy(&w)
	symbol_bucket_write(bucket, &w)
	if dir := os.get_env("PORT_LAYOUTS_OUT", context.temp_allocator); dir != "" {
		number := Words{case_}
		next_word(&number)
		path := fmt.tprintf("%s/%s-%s.bin", dir, next_word(&number), id)
		testing.expect(t, os.write_entire_file(path, w.bytes[:]) == nil, path)
	}
	hash_, _ := support.parse_int_radix(u64, next_word(words), 16)
	symbols := next_int(words)
	testing.expectf(
		t,
		len(bucket.symbol_instances) == symbols,
		"%s, %s: %d symbols, not %d",
		case_,
		id,
		len(bucket.symbol_instances),
		symbols,
	)
	length := fmt.tprint(len(w.bytes))
	testing.expectf(t, length == first, "%s, %s: %s bytes, not %s", case_, id, length, first)
	testing.expectf(t, testkit.golden_hash(fnv(w.bytes[:]), hash_), "%s, %s: other bytes", case_, id)
}

when mln_engine.FEATURE_BENCH {
	// The glyphs of the render tests' assets that `url` names.
	load_glyphs :: proc(url: string, allocator: runtime.Allocator, _: ^testing.T) -> (pbf: [dynamic]u8, ok: bool) {
		if !strings.has_prefix(url, "local://glyphs/") {
			return {}, false // A style without `glyphs`.
		}
		path, _ := strings.replace_all(strings.trim_prefix(url, "local://glyphs/"), "%20", " ", context.temp_allocator)
		path, _ = strings.replace_all(path, "%2c", ",", context.temp_allocator)
		file := testkit.crate_file("tools/render-test/testdata/style-spec/assets/glyphs", path, context.temp_allocator)
		bytes_, err := os.read_entire_file(file, context.temp_allocator)
		if err != nil {
			return {}, false
		}
		return slice.clone_to_dynamic(bytes_, allocator), true
	}

	// Every generated tile (testdata/layers_symbol_layouts/layouts.txt) lays
	// out the buckets, bit by bit, that the oracle lays out: the shaping of
	// text and icons, their anchors on points, lines and polygons, whole tiles'
	// and those of tiles cut from an ancestor, the quads, collision boxes, sort
	// keys, sizes and paint values, of text from glyph PBFs and from font
	// faces, whose shaping the file has. A layout asks for the shaping of the
	// texts that the oracle's asks for, and no other.
	@(test)
	port__layers__symbol__layout__tiles_lay_out_as_rust :: proc(t: ^testing.T) {
		testkit.begin(t)
		registry_ := registry()
		defer support.arc_release(registry_)
		path := testkit.package_file("testdata/layers_symbol_layouts/layouts.txt")
		text, read_err := os.read_entire_file(path, context.allocator)
		if read_err != nil {
			testing.fail_now(t, path)
		}
		defer delete(text)
		rest := strings.trim_suffix(string(text), "\n")
		lines := strings.split_lines(rest)
		defer delete(lines)
		cases, buckets, shapes := 0, 0, 0
		for at := 0; at < len(lines); {
			case_ := lines[at]
			words := Words{case_}
			next_word(&words)
			next_word(&words)
			next_word(&words)
			overscaled_z, z := u8(next_int(&words)), u8(next_int(&words))
			x, y, up := u32(next_int(&words)), u32(next_int(&words)), u8(next_int(&words))
			style, style_err := mln_style.style_from_json(
				registry_.style,
				strings.trim_prefix(lines[at + 1], "style "),
			)
			if style_err != nil {
				testing.fail_now(t, style_err.message)
			}
			defer mln_style.style_destroy(&style)
			add_image(t, &style, "sdf", {9, 7}, 1.0, true)
			add_image(t, &style, "wide", {24, 10}, 2.0, false)
			add_image(
				t,
				&style,
				"stretched",
				{20, 16},
				1.0,
				false,
				mln_style.Image_Stretch{4.0, 12.0},
				mln_style.Image_Content{left = 3.0, top = 2.0, right = 17.0, bottom = 13.0},
				.Proportional,
			)

			at += 2
			features := make([dynamic]mln_engine.Geo_Json_Feature)
			for ; strings.has_prefix(lines[at], "feature "); at += 1 {
				line := Words{strings.trim_prefix(lines[at], "feature ")}
				append(&features, feature_of(&line))
			}
			data := mln_engine.Tile_Tile_Data(mln_engine.shared_geo_json_features_create(features))
			defer mln_engine.tile_tile_data_destroy(&data)
			if up > 0 {
				cut, cut_ok := mln_engine.cut_of(mln_style.canonical_tile_id_make(z, x, y), z - up)
				assert(cut_ok, "a cut")
				ancestor := support.arc_create(mln_engine.ancestor_make(data), mln_engine.ancestor_destroy)
				data = mln_engine.Tile_Tile_Data(
					support.arc_create(mln_engine.cut_data_make(ancestor, cut), mln_engine.cut_data_destroy),
				)
			}
			layout, layout_err := mln_engine.tile_layout_overscaled(
				registry_,
				&style,
				"source",
				proc(type_name: string) -> bool {return true},
				z,
				x,
				y,
				overscaled_z,
				&data,
				load_glyphs,
				t,
			)
			if layout_err != nil {
				testing.fail_now(t, layout_err.message)
			}
			defer mln_engine.tile_layout_destroy(&layout)
			if layout.style.font_faces != nil {
				number_faces(&layout.style.font_faces.font_faces)
			}
			shaped := make([dynamic]Shape, context.temp_allocator)
			for ; strings.has_prefix(lines[at], "shape "); at += 1 {
				line := Words{strings.trim_prefix(lines[at], "shape ")}
				shape := shape_of(&line, &layout.resolved.glyphs)
				texts := shapings_of(&layout.resolved.shaping, &shape)
				mln_style.sorted_map_insert(texts, slice.clone_to_dynamic(shape.text[:]), shape.shaped)
				append(&shaped, shape)
			}
			// Without one of them, the layout still needs it.
			for &shape in shaped {
				texts := shapings_of(&layout.resolved.shaping, &shape)
				held, held_ok := mln_style.sorted_map_remove(texts, shape.text)
				assert(held_ok, "a shaping")
				short, short_err := mln_engine.tile_layout_run(&layout, mln_engine.tile_tile_data_clone(&data))
				testing.expectf(t, short_err != nil, "%s: no text %v", case_, shape.text)
				if short_err == nil {
					mln_engine.laid_out_destroy(&short)
				}
				mln_style.sorted_map_insert(texts, slice.clone_to_dynamic(shape.text[:]), held)
				shapes += 1
			}
			laid_out, run_err := mln_engine.tile_layout_run(&layout, mln_engine.tile_tile_data_clone(&data))
			if run_err != nil {
				testing.fail_now(t, run_err.message)
			}
			defer mln_engine.laid_out_destroy(&laid_out)
			for ; at < len(lines) && strings.has_prefix(lines[at], "bucket "); at += 1 {
				line := Words{strings.trim_prefix(lines[at], "bucket ")}
				id := next_word(&line)
				expect_golden_bucket(t, mln_engine.laid_out_bucket(&laid_out, Symbol_Bucket, id), case_, id, &line)
				buckets += 1
			}
			cases += 1
			free_all(context.temp_allocator)
		}
		testing.expect_value(t, cases, 168)
		testing.expect_value(t, buckets, 441)
		testing.expect_value(t, shapes, 630)
	}

	// The scales that each glyph of the layer `labels` of `layout`, a JSON
	// object, needs in the tile `z`/0/0 with `data`, which this takes over.
	// Free them with `mln_engine.glyph_dependencies_destroy`.
	discovered_glyphs :: proc(
		t: ^testing.T,
		layout: string,
		z: u8,
		features: [dynamic]mln_engine.Geo_Json_Feature,
		loc := #caller_location,
	) -> mln_engine.Glyph_Dependencies {
		json := strings.concatenate(
			{
				`{"version": 8, "glyphs": "local://{fontstack}/{range}.pbf",`,
				` "sources": {"source": {"type": "vector", "tiles": ["tiles"]}},`,
				` "layers": [{"id": "labels", "type": "symbol", "source": "source", "layout": `,
				layout,
				`}]}`,
			},
			context.temp_allocator,
		)
		registry_ := registry()
		defer support.arc_release(registry_)
		style, err := mln_style.style_from_json(registry_.style, json)
		testing.expect(t, err == nil, "the style", loc = loc)
		defer mln_style.style_destroy(&style)
		data := mln_engine.Tile_Tile_Data(mln_engine.shared_geo_json_features_create(features))
		defer mln_engine.tile_tile_data_destroy(&data)
		every_layer :: proc(_: string) -> bool {return true}
		dependencies, discover_err := mln_engine.tile_layout_discover(
			registry_,
			&style,
			"source",
			every_layer,
			z,
			0,
			0,
			&data,
		)
		testing.expect(t, discover_err == nil, "the discovery", loc = loc)
		return dependencies
	}

	// A label whose characters have no glyph stays when their vertical forms do:
	// the ideographic comma, which the font lacks here, has the form U+FE11.
	@(test)
	port__layers__symbol__layout__a_label_with_only_vertical_glyphs_stays :: proc(t: ^testing.T) {
		testkit.begin(t)
		load_vertical_forms :: proc(
			url: string,
			allocator: runtime.Allocator,
			t: ^testing.T,
		) -> (
			pbf: [dynamic]u8,
			ok: bool,
		) {
			if strings.has_suffix(url, "/12288-12543.pbf") {
				return make([dynamic]u8, allocator), true
			}
			return load_glyphs(url, allocator, t)
		}
		registry_ := registry()
		defer support.arc_release(registry_)
		style, err := mln_style.style_from_json(
			registry_.style,
			`{"version": 8, "glyphs": "local://glyphs/{fontstack}/{range}.pbf",
			 "sources": {"source": {"type": "vector", "tiles": ["tiles"]}},
			 "layers": [{"id": "labels", "type": "symbol", "source": "source", "layout": {
				"text-field": ["get", "label"],
				"text-font": ["NotoCJK"],
				"text-writing-mode": ["horizontal", "vertical"]
			 }}]}`,
		)
		if err != nil {
			testing.fail_now(t, err.message)
		}
		defer mln_style.style_destroy(&style)
		data := mln_engine.Tile_Tile_Data(
			mln_engine.shared_geo_json_features_create(
				slice.clone_to_dynamic([]mln_engine.Geo_Json_Feature{label_feature(1, {100, 100}, "、", 16.0)}),
			),
		)
		defer mln_engine.tile_tile_data_destroy(&data)
		layout, layout_err := mln_engine.tile_layout_make(
			registry_,
			&style,
			"source",
			proc(_: string) -> bool {return true},
			0,
			0,
			0,
			&data,
			load_vertical_forms,
			t,
		)
		if layout_err != nil {
			testing.fail_now(t, layout_err.message)
		}
		defer mln_engine.tile_layout_destroy(&layout)
		laid_out, run_err := mln_engine.tile_layout_run(&layout, mln_engine.tile_tile_data_clone(&data))
		if run_err != nil {
			testing.fail_now(t, run_err.message)
		}
		defer mln_engine.laid_out_destroy(&laid_out)
		bucket := mln_engine.laid_out_bucket(&laid_out, Symbol_Bucket, "labels")
		if testing.expect(t, bucket != nil, "the label's bucket") {
			testing.expect_value(t, len(bucket.symbol_instances), 1)
		}
	}

	// A point with `label` and `size`.
	label_feature :: proc(id: u64, at: [2]i16, label: string, size: f64) -> mln_engine.Geo_Json_Feature {
		properties := mln_style.value_object_make(context.allocator)
		mln_style.sorted_map_insert(&properties, strings.clone("label"), mln_style.Feature_Value(strings.clone(label)))
		mln_style.sorted_map_insert(&properties, strings.clone("size"), mln_style.Feature_Value(size))
		return {
			geometry = geo_types.Point(i16){{at.x, at.y}},
			properties = mln_style.shared_property_map_create(properties),
			id = id,
			destroy_p = mln_style.shared_property_map_release,
		}
	}

	expect_scales :: proc(
		t: ^testing.T,
		dependencies: ^mln_engine.Glyph_Dependencies,
		c_: rune,
		scales: u8,
		loc := #caller_location,
	) {
		stack := slice.clone_to_dynamic([]string{"Test"}, context.temp_allocator)
		id, _ := mln_engine.glyph_id_from_char(c_)
		request, has_stack := mln_style.sorted_map_get(&dependencies.glyphs, mln_engine.font_stack_hash(&stack))
		if !testing.expect(t, has_stack, "the font stack's glyphs", loc = loc) {
			return
		}
		mask, has_glyph := mln_style.sorted_map_get(&request.ids, id)
		testing.expectf(t, has_glyph && mask^ == scales, "%v: %v", c_, mask^ if has_glyph else 0, loc = loc)
	}

	@(test)
	layers__symbol__layout__tests__symbol_layout_scopes_pbf_glyph_scales_per_glyph_including_vertical_punctuation :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		dependencies := discovered_glyphs(
			t,
			`{
				"text-field": ["get", "label"],
				"text-font": ["Test"],
				"text-size": ["get", "size"],
				"text-writing-mode": ["horizontal", "vertical"]
			}`,
			0,
			slice.clone_to_dynamic(
				[]mln_engine.Geo_Json_Feature {
					label_feature(1, {100, 100}, "A", 24.0),
					label_feature(2, {200, 200}, "中（", 48.0),
				},
			),
		)
		defer mln_engine.glyph_dependencies_destroy(&dependencies)
		vertical, has_vertical := mln_style.verticalize_punctuation('（')
		testing.expect(t, has_vertical)
		expect_scales(t, &dependencies, 'A', 1)
		expect_scales(t, &dependencies, '中', 2)
		expect_scales(t, &dependencies, '（', 2)
		expect_scales(t, &dependencies, vertical, 2)
	}

	@(test)
	layers__symbol__layout__tests__decreasing_text_size_picks_scale_from_larger_zoom_endpoint :: proc(t: ^testing.T) {
		testkit.begin(t)
		dependencies := discovered_glyphs(
			t,
			`{
				"text-field": ["get", "label"],
				"text-font": ["Test"],
				"text-size": ["interpolate", ["linear"], ["zoom"], 9, 192, 10, 12]
			}`,
			9,
			slice.clone_to_dynamic([]mln_engine.Geo_Json_Feature{label_feature(1, {100, 100}, "A", 0.0)}),
		)
		defer mln_engine.glyph_dependencies_destroy(&dependencies)
		expect_scales(t, &dependencies, 'A', 8)
	}
}
