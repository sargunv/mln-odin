#+test
#+private file
package mln_builtins

// The symbol layer's data types against the oracle (testdata/symbol_leaves).

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// What the oracle and the test draw their inputs from: splitmix64.
Rng :: struct {
	state: u64,
}

rng_next :: proc(r: ^Rng) -> u64 {
	r.state += 0x9e37_79b9_7f4a_7c15
	z := r.state
	z = (z ~ (z >> 30)) * 0xbf58_476d_1ce4_e5b9
	z = (z ~ (z >> 27)) * 0x94d0_49bb_1331_11eb
	return z ~ (z >> 31)
}

// From `lo` to `hi`, both included.
rng_int :: proc(r: ^Rng, lo, hi: int) -> int {
	return lo + int(rng_next(r) % u64(hi - lo + 1))
}

rng_float :: proc(r: ^Rng, lo, hi: f32) -> f32 {
	return lo + (hi - lo) * (f32(rng_next(r) >> 40) / 16_777_216.0)
}

// True one time in `n`.
rng_one_in :: proc(r: ^Rng, n: int) -> bool {
	return rng_int(r, 1, n) == 1
}

// A float that is now and then one at the edge of a conversion.
rng_odd :: proc(r: ^Rng, lo, hi: f32) -> f32 {
	x := rng_float(r, lo, hi)
	switch rng_int(r, 0, 39) {
	case 0:
		return math.nan_f32()
	case 1:
		return math.INF_F32
	case 2:
		return math.NEG_INF_F32
	case 3:
		return 0.5
	case 4:
		return -0.5
	}
	return x
}

rng_odd_vec2 :: proc(r: ^Rng, lo, hi: f32) -> [2]f32 {
	x := rng_odd(r, lo, hi)
	y := rng_odd(r, lo, hi)
	return {x, y}
}

// The rest of the golden file, and where in it the test is.
Golden :: struct {
	t:          ^testing.T,
	rest:       string,
	number:     int,
	mismatches: int,
}

// Compares the next line with the text of the arguments.
golden_line :: proc(g: ^Golden, format: string, args: ..any) {
	g.number += 1
	expected, ok := support.lines_next(&g.rest)
	found := fmt.tprintf(format, ..args)
	if (!ok || !testkit.golden_text(found, expected, hashes = true)) && g.mismatches < 10 {
		g.mismatches += 1
		testing.expectf(g.t, false, "line %d: expected %q, found %q", g.number, expected, found)
	}
}

// The bits of a float, every NaN alike. In temp memory, as the texts below.
h :: proc(x: f32) -> string {
	return "nan" if math.is_nan(x) else fmt.tprintf("%x", transmute(u32)x)
}

hv :: proc(v: [2]f32) -> string {
	return fmt.tprintf("%s %s", h(v.x), h(v.y))
}

anchor_text :: proc(a: Anchor) -> string {
	return fmt.tprintf("%s %s %d", hv(a.point), h(a.angle), a.segment.? or_else -1)
}

ints_text :: proc(list: []$T) -> string {
	b := strings.builder_make(context.temp_allocator)
	for value, i in list {
		fmt.sbprintf(&b, "%s%d", " " if i > 0 else "", value)
	}
	return strings.to_string(b)
}

// The name of an enum's member as the oracle writes it: without the `_` between
// its words.
enum_text :: proc(value: $E) -> string {
	text, _ := strings.remove_all(fmt.tprintf("%v", value), "_", context.temp_allocator)
	return text
}

maybe_enum_text :: proc(value: $E, ok: bool) -> string {
	return fmt.tprintf("Some(%s)", enum_text(value)) if ok else "None"
}

maybe_int_text :: proc(value: int, ok: bool) -> string {
	return fmt.tprintf("Some(%d)", value) if ok else "None"
}

// FNV-1a over the bytes of `list`.
fnv :: proc(list: []$T) -> u64 {
	hash := u64(0xcbf2_9ce4_8422_2325)
	for byte_ in slice.to_bytes(list) {
		hash = (hash ~ u64(byte_)) * 0x0100_0000_01b3
	}
	return hash
}

// In temp memory.
drawn_line :: proc(r: ^Rng) -> []mln_style.Geometry_Coordinate {
	n := rng_int(r, 1, 12)
	steps := [3]int{3, 40, 600}
	step := steps[rng_int(r, 0, 2)]
	x: int
	if rng_one_in(r, 4) {
		x = 0 if rng_int(r, 0, 1) == 0 else 8192
	} else {
		x = rng_int(r, -200, 8400)
	}
	y := rng_int(r, -200, 8400)
	line := make([dynamic]mln_style.Geometry_Coordinate, context.temp_allocator)
	append(&line, [2]i16{i16(x), i16(y)})
	for _ in 1 ..< n {
		if !rng_one_in(r, 6) {
			x += rng_int(r, -step, step)
			y += rng_int(r, -(step / 3), step / 3)
		}
		append(&line, [2]i16{i16(x), i16(y)})
	}
	return line[:]
}

check_lines :: proc(g: ^Golden, r: ^Rng) {
	for case_ in 0 ..< 400 {
		free_all(context.temp_allocator)
		line := drawn_line(r)
		label: Anchors_Line_Label
		label.text_width = rng_float(r, 0.0, 60.0)
		if rng_one_in(r, 5) {
			label.text_width = 0.0
		}
		label.icon_width = rng_float(r, 0.0, 60.0)
		label.glyph_size = rng_float(r, 8.0, 32.0)
		label.box_scale = rng_float(r, 0.25, 8.0)
		spacing := rng_float(r, 1.0, 1500.0)
		max_angle := rng_float(r, 0.05, 3.2)
		overscaling := f32(int(1) << uint(rng_int(r, 0, 3)))
		from := f32(line[0].x) + rng_float(r, -400.0, 400.0)
		length := anchor_line_length(line)
		golden_line(g, "line %d %s", case_, h(length))
		anchors := line_anchors(line, &label, spacing, max_angle, overscaling)
		defer delete(anchors, context.allocator)
		for anchor in anchors {
			golden_line(g, "anchor %s", anchor_text(anchor))
		}
		kept := line_anchors_where(
			line,
			&label,
			spacing,
			max_angle,
			overscaling,
			proc(p: [2]f32, from: ^f32) -> bool {return p.x > from^},
			&from,
		)
		defer delete(kept, context.allocator)
		for anchor in kept {
			golden_line(g, "kept %s %s", anchor_text(anchor.anchor), h(anchor.distance))
		}
		center, centered := center_anchor(line, &label, max_angle)
		golden_line(g, "center %s", anchor_text(center) if centered else "none")

		distance := length * rng_float(r, -0.1, 1.2)
		along, is_along := point_along(line, distance)
		golden_line(g, "along %s", hv(along) if is_along else "none")
		before := rng_float(r, 0.0, 300.0)
		after := rng_float(r, 0.0, 300.0)
		angle := rng_float(r, -3.0, 3.0)
		scale := rng_float(r, 0.5, 6.0)
		around, at := line_around(
			line,
			distance,
			before,
			after,
			angle,
			proc(p: [2]f32, scale: ^f32) -> [2]f32 {return p * scale^ + [2]f32{0.25, -7.5}},
			&scale,
		)
		defer delete(around)
		points := make([dynamic]string, context.temp_allocator)
		for p in around {
			append(&points, fmt.tprintf("%d,%d", p.x, p.y))
		}
		golden_line(g, "around %s [%s]", anchor_text(at), strings.join(points[:], " ", context.temp_allocator))

		segment := rng_int(r, 0, len(line) - 1)
		dx := rng_float(r, -20.0, 20.0)
		dy := rng_float(r, -20.0, 20.0)
		point := ([2]f32)(line[segment]) + [2]f32{dx, dy}
		back := rng_float(r, 0.0, 1000.0)
		vertex, behind := vertex_behind(line, point, segment, back)
		golden_line(g, "behind %d %s", vertex, h(behind))
		on_segment := !rng_one_in(r, 8)
		label_length := rng_float(r, 0.0, 400.0)
		window := rng_float(r, 0.0, 200.0)
		anchor := Anchor {
			point   = {point.x, point.y},
			angle   = 0.0,
			segment = nil,
		}
		if on_segment {
			anchor.segment = segment
		}
		golden_line(g, "angle %d", int(check_max_angle(line, &anchor, label_length, window, max_angle)))
	}
}

check_collision :: proc(g: ^Golden, name: string, feature: ^Collision_Feature, pool: []Collision_Box) {
	shape: string
	switch v in feature.line_collision {
	case Line_Collision_None:
		shape = "none"
	case Line_Collision_Prebuilt:
		shape = "prebuilt"
	case Line_Collision_Along_Path:
		shape = fmt.tprintf("path %s", h(v.radius))
	}
	golden_line(
		g,
		"%s %s %d %d %d",
		name,
		shape,
		int(collision_feature_along_line(feature)),
		pool_range_len(feature.boxes),
		len(pool),
	)
	for b in pool_range_of(feature.boxes, pool) {
		golden_line(
			g,
			"box %s %s %s %s %s %s",
			hv(b.anchor),
			h(b.x1),
			h(b.y1),
			h(b.x2),
			h(b.y2),
			h(b.signed_distance_from_anchor),
		)
	}
}

check_collisions :: proc(g: ^Golden, r: ^Rng) {
	for _ in 0 ..< 400 {
		free_all(context.temp_allocator)
		line := drawn_line(r)
		segment := rng_int(r, 0, max(len(line) - 2, 0))
		next := min(segment + 1, len(line) - 1)
		along := rng_float(r, 0.0, 1.0)
		a, b := ([2]f32)(line[segment]), ([2]f32)(line[next])
		point := a + (b - a) * along
		anchor := Anchor {
			point   = {point.x, point.y},
			angle   = 0.0,
			segment = segment,
		}
		bounds: mln_engine.Glyph_Bounds
		bounds.left = rng_float(r, -60.0, 10.0)
		bounds.top = rng_float(r, -20.0, 5.0)
		bounds.right = rng_float(r, -10.0, 60.0)
		bounds.bottom = rng_float(r, -5.0, 20.0)
		switch rng_int(r, 0, 7) {
		case 0:
			bounds = {}
		case 1 ..= 3:
			bounds.right = -bounds.left
		}
		shaping := mln_engine.Shaping {
			bounds = bounds,
		}
		follows_line := rng_one_in(r, 2)
		offset: [2]f32
		if rng_one_in(r, 3) {
			offset[0] = rng_float(r, -20.0, 20.0)
		}
		overscaling := f32(int(1) << uint(rng_int(r, 0, 3)))
		layout: Box_Layout
		layout.scale = rng_float(r, 0.2, 9.0)
		padding_top := rng_float(r, 0.0, 10.0)
		padding_right := rng_float(r, -2.0, 10.0)
		padding_bottom := rng_float(r, 0.0, 10.0)
		padding_left := padding_right
		if !follows_line {
			padding_left = rng_float(r, 0.0, 10.0)
		}
		layout.padding = mln_style.Padding {
			top    = padding_top,
			right  = padding_right,
			bottom = padding_bottom,
			left   = padding_left,
		}
		layout.rotate = rng_float(r, -360.0, 360.0)
		if rng_one_in(r, 3) {
			layout.rotate = 0.0
		}
		// A box of another symbol, before this one's.
		pool := make([dynamic]Collision_Box, 1)
		defer delete(pool)
		along_line: Maybe(Along_Line)
		if follows_line {
			along_line = Along_Line {
				line        = line,
				overscaling = overscaling,
				offset      = offset,
			}
		}
		text := collision_feature_make_text(&anchor, &shaping, along_line, &layout, &pool)
		check_collision(g, "text", &text, pool[:])

		fits := [4]Maybe(mln_style.Text_Fit){nil, .Stretch_Only, .Stretch_Or_Shrink, .Proportional}
		fit_width := fits[rng_int(r, 0, 3)]
		fit_height := fits[rng_int(r, 0, 3)]
		inset_top := rng_float(r, 0.0, 3.0)
		inset_right := rng_float(r, 0.0, 3.0)
		inset_bottom := rng_float(r, 0.0, 3.0)
		inset_left := rng_float(r, 0.0, 3.0)
		shaped_icon := mln_engine.Positioned_Icon {
			image = {
				padded_rect = {x = 5, y = 6, w = 18, h = 18},
				pixel_ratio = 2.0,
				content = mln_style.Image_Content{left = 2.0, top = 3.0, right = 12.0, bottom = 11.0},
				text_fit_width = fit_width,
				text_fit_height = fit_height,
			},
			bounds = bounds,
			collision_padding = mln_style.Padding {
				top = inset_top,
				right = inset_right,
				bottom = inset_bottom,
				left = inset_left,
			},
		}
		has_icon := !rng_one_in(r, 8)
		icon := collision_feature_make_icon(&anchor, &shaped_icon if has_icon else nil, &layout, &pool)
		check_collision(g, "icon", &icon, pool[:])
	}
}

check_vertices :: proc(g: ^Golden, r: ^Rng) {
	for _ in 0 ..< 500 {
		free_all(context.temp_allocator)
		anchor := rng_odd_vec2(r, -40000.0, 40000.0)
		quad: Symbol_Quad
		quad.glyph_offset = rng_odd_vec2(r, -100.0, 100.0)
		quad.min_font_scale = rng_odd_vec2(r, 0.0, 200.0)
		corner: Quad_Corner
		corner.offset = rng_odd_vec2(r, -1200.0, 1200.0)
		corner.pixel_offset = rng_odd_vec2(r, -2500.0, 2500.0)
		size: mln_style.Range(f32)
		size.min = rng_odd(r, -10.0, 300.0)
		size.max = rng_odd(r, -10.0, 300.0)
		// The quad of an icon, or of a glyph with one distance field.
		quad.paint = Quad_Paint_Icon{}
		if rng_one_in(r, 2) {
			quad.paint = mln_engine.GLYPH_PAINT_SDF
		}
		corner.tex[0] = u16(rng_int(r, 0, 65535))
		corner.tex[1] = u16(rng_int(r, 0, 65535))
		quad.tex.x = u16(rng_int(r, 0, 65535))
		quad.tex.y = u16(rng_int(r, 0, 65535))
		height_offset := rng_float(r, -5.0, 50.0)
		v := symbol_bucket_layout_vertex(anchor, &quad, corner, size, height_offset)
		golden_line(
			g,
			"vertex %s %s %s %s %s",
			ints_text(v.a1[:]),
			ints_text(v.a2[:]),
			ints_text(v.a3[:]),
			ints_text(v.a4[:]),
			h(v.a5),
		)
		placed := rng_one_in(r, 2)
		opacity := rng_odd(r, -0.5, 2.5)
		golden_line(g, "opacity %s", h(symbol_bucket_opacity_attributes(placed, opacity).a1[0]))
	}
}

check_sorts :: proc(g: ^Golden, r: ^Rng) {
	for _ in 0 ..< 200 {
		free_all(context.temp_allocator)
		n := rng_int(r, 0, 80)
		spans := [3]int{3, 20, 8192}
		span := spans[rng_int(r, 0, 2)]
		symbols := make([]Symbol_Instance, n, context.temp_allocator)
		for &symbol in symbols {
			x := f32(rng_int(r, 0, span))
			y := f32(rng_int(r, 0, span))
			symbol.anchor.point = {x, y}
			symbol.data_feature_index = rng_int(r, 0, 4)
			symbol.height_offset = rng_odd(r, -10.0, 40.0)
		}
		angle := rng_float(r, -7.0, 7.0)
		indexes := symbols_by_viewport_y(symbols, angle)
		defer delete(indexes, context.allocator)
		golden_line(g, "sorted %s [%s]", h(max_height_offset(symbols)), ints_text(indexes))
	}
}

check_runs :: proc(g: ^Golden, r: ^Rng) {
	run :: proc(r: ^Rng) -> Maybe(u32) {
		if rng_one_in(r, 3) {
			return nil
		}
		return u32(rng_int(r, 0, 3))
	}
	for _ in 0 ..< 200 {
		free_all(context.temp_allocator)
		runs: Text_Runs
		for &horizontal in runs.horizontal {
			horizontal = run(r)
		}
		runs.vertical = run(r)
		all := make([dynamic]string, context.temp_allocator)
		it := text_runs_all(&runs)
		for index, mode in text_runs_all_next(&it) {
			append(&all, fmt.tprintf("%d%s", index, enum_text(mode)))
		}
		horizontals := make([dynamic]int, context.temp_allocator)
		horizontal_it := text_runs_horizontal(&runs)
		for index in text_runs_horizontal_next(&horizontal_it) {
			append(&horizontals, index)
		}
		gets := make([dynamic]string, context.temp_allocator)
		for justification in JUSTIFICATION_ALL {
			append(&gets, maybe_int_text(text_runs_get(&runs, justification)))
		}
		golden_line(
			g,
			"runs %s [%s] %s %s %s %d",
			strings.join(all[:], " ", context.temp_allocator),
			ints_text(horizontals[:]),
			strings.join(gets[:], " ", context.temp_allocator),
			maybe_int_text(text_runs_default_horizontal(&runs)),
			enum_text(text_runs_writing_modes(&runs)),
			int(writing_mode_has_vertical(text_runs_writing_modes(&runs))),
		)
	}
}

check_enums :: proc(g: ^Golden) {
	for anchor in mln_style.Symbol_Anchor_Type {
		golden_line(g, "justify %s %s", enum_text(anchor), enum_text(justification_of_anchor(anchor)))
	}
	for justify in ([]mln_style.Text_Justify_Type{.Auto, .Center, .Left, .Right}) {
		golden_line(g, "justify %s %s", enum_text(justify), maybe_enum_text(justification_of(justify)))
	}
	for justification in JUSTIFICATION_ALL {
		justify := text_justify_type_from_justification(justification)
		golden_line(g, "justify %s %s", enum_text(justification), enum_text(justify))
	}
	for alignment in ([]mln_style.Alignment_Type{.Map, .Viewport, .Auto}) {
		for placement in ([]mln_style.Symbol_Placement_Type{.Point, .Line, .Line_Center}) {
			rotation := icon_rotation(alignment, placement)
			golden_line(g, "rotation %s %s %s", enum_text(alignment), enum_text(placement), enum_text(rotation))
		}
	}
}

// `value` is the style's value that made `binder`, with `default_value`.
check_size_binder :: proc(
	g: ^Golden,
	name: string,
	binder: ^Symbol_Size_Binder,
	value: ^mln_style.Property_Value(f32),
	default_value: f32,
) {
	canonical := mln_style.Canonical_Tile_ID {
		z = 3,
		x = 5,
		y = 2,
	}
	w := mln_wire.writer_make()
	defer mln_wire.writer_destroy(&w)
	symbol_size_binder_write(binder, &w)
	golden_line(g, "%s %x", name, fnv(w.bytes[:]))
	for zoom in ([]f64{0.0, 0.25, 0.5, 1.0, 3.7, 4.0, 22.0}) {
		e := symbol_size_binder_evaluate_for_zoom(binder, zoom)
		golden_line(g, "zoom %s %s %s", enum_text(e.kind), h(e.size_t), h(e.size))
	}
	for x in ([]f64{0.0, 2.5, 5.0}) {
		geometry: mln_style.Tile_Feature_Geometry_Collection
		feature := test_feature_make(.Point, &geometry)
		defer test_feature_destroy(&feature)
		mln_style.sorted_map_insert(
			&feature.properties,
			strings.clone("x", feature.properties.allocator),
			mln_style.Feature_Value(x),
		)
		cx := mln_style.Evaluation_Context {
			feature   = &feature.geometry_tile_feature,
			canonical = &canonical,
		}
		if composite, ok := binder.(Symbol_Size_Binder_Composite_Function); ok {
			cx.zoom = composite.layout_zoom
		}
		layout_size := evaluate_size(value, &cx, default_value)
		sizes := symbol_size_binder_vertex_size_data(binder, cx.feature, &canonical, layout_size)
		golden_line(g, "sizes %s %s", h(sizes.min), h(sizes.max))
	}
}

// The style's value that made `binder`, which doesn't keep `source_function`, that of
// a size that only a feature decides. Borrows the expression.
value_of :: proc(
	binder: ^Symbol_Size_Binder,
	source_function: ^mln_style.Property_Value(f32),
) -> mln_style.Property_Value(f32) {
	value: mln_style.Property_Value(f32)
	switch &v in binder {
	case Symbol_Size_Binder_Constant:
		if expression, ok := v.expression.?; ok {
			value = expression
		} else {
			value = v.layout_size
		}
	case Symbol_Size_Binder_Source_Function:
		value = source_function^
	case Symbol_Size_Binder_Composite_Function:
		value = v.expression
	}
	return value
}

// The size `expression`. Free it with `mln_style.property_value_destroy`.
source_function :: proc(t: ^testing.T, expression: string) -> mln_style.Property_Value(f32) {
	registry_ := registry()
	defer support.arc_release(registry_)
	json_ := fmt.tprintf(
		`{{"version": 8, "sources": {{"s": {{"type": "vector", "url": "s"}}}}, "layers": [{{"id": "l", "type": "symbol",
		"source": "s", "layout": {{"icon-size": %s}}}}]}}`,
		expression,
	)
	style, err := mln_style.style_from_json(registry_.style, json_)
	defer mln_style.style_destroy(&style)
	if err != nil || len(style.layers.layers) != 1 {
		testing.fail_now(t, "the style of a size")
	}
	layer := mln_style.layer_style_recover(mln_style.Symbol, style.layers.layers[0].style)
	defer support.arc_release(layer)
	return mln_style.property_value_clone(&layer.layout.icon_size)
}

// The bucket of testdata/symbol_bucket/<file>.bin. Free it with
// `symbol_bucket_destroy`.
read_bucket :: proc(t: ^testing.T, file: int, functions: ^mln_style.Functions) -> Symbol_Bucket {
	path := testkit.package_file(fmt.tprintf("testdata/symbol_bucket/%d.bin", file))
	bytes_, read_err := os.read_entire_file(path, context.temp_allocator)
	parts := [?]any{functions^}
	r := mln_wire.Reader {
		bytes    = bytes_,
		context_ = parts[:],
	}
	bucket, ok := symbol_bucket_read(Symbol_Bucket, &r)
	if read_err != nil || !ok {
		testing.fail_now(t, path)
	}
	return bucket
}

check_bucket :: proc(
	g: ^Golden,
	file: int,
	functions: ^mln_style.Functions,
	source_function: ^mln_style.Property_Value(f32),
) {
	bucket := read_bucket(g.t, file, functions)
	defer symbol_bucket_destroy(&bucket)
	b := strings.builder_make(context.temp_allocator)
	symbol_bucket_debug_format(&b, &bucket)
	golden_line(g, "bucket %d %s", file, strings.to_string(b))
	golden_line(
		g,
		"has %d %d %d %d %d %d",
		int(symbol_bucket_has_data(&bucket)),
		int(symbol_bucket_has_text_data(&bucket)),
		int(symbol_bucket_has_icon_data(&bucket)),
		int(symbol_bucket_has_sdf_icon_data(&bucket)),
		int(symbol_bucket_has_format_section_overrides(&bucket)),
		int(symbol_bucket_has_variable_text_anchors(&bucket)),
	)
	layout := &bucket.layout.symbol_layout_properties
	alignments := [3]Label_Alignment {
		label_alignment_text(layout),
		label_alignment_icon(layout, .Map),
		label_alignment_icon(layout, .Viewport),
	}
	for alignment in alignments {
		pitch, rotation := enum_text(alignment.pitch), enum_text(alignment.rotation)
		golden_line(g, "alignment LabelAlignment {{ pitch: %s, rotation: %s }}", pitch, rotation)
	}
	names := [2]string{"text_size", "icon_size"}
	defaults := [2]f32{16.0, 1.0}
	for binder, i in ([2]^Symbol_Size_Binder{&bucket.text_size_binder, &bucket.icon_size_binder}) {
		value := value_of(binder, source_function)
		check_size_binder(g, names[i], binder, &value, defaults[i])
		for tile_zoom in ([]f64{0.0, 3.0, 7.5}) {
			made := symbol_size_binder_make(tile_zoom, {z = 3, x = 5, y = 2}, &value, 16.0)
			defer symbol_size_binder_destroy(&made)
			check_size_binder(g, "made", &made, &value, 16.0)
		}
	}
	for buffer in ([3]^Buffer{&bucket.text, &bucket.icon, &bucket.sdf_icon}) {
		triangles := make([dynamic]u16)
		defer delete(triangles)
		for &placed in buffer.placed_symbols {
			add_placed_symbol(&triangles, &placed)
			golden_line(
				g,
				"placed %d %x %x",
				len(placed_symbol_pools_line(&buffer.pools, &placed)),
				fnv(placed_symbol_pools_tile_distances(&buffer.pools, &placed)),
				fnv(placed_symbol_pools_glyph_offsets(&buffer.pools, &placed)),
			)
		}
		attributes := buffer_default_dynamic_attributes(buffer)
		defer delete(attributes, context.allocator)
		golden_line(
			g,
			"buffer %x %x %d %d",
			fnv(triangles[:]),
			fnv(attributes),
			int(buffer_has_triangles(buffer)),
			int(buffer_mixes_alignments(buffer)),
		)
	}
	pools := &bucket.symbol_instance_pools
	for &symbol in bucket.symbol_instances {
		key := strings.builder_make(context.temp_allocator)
		support.write_rust_debug_str(&key, string(symbol_instance_pools_key(pools, &symbol)))
		has_text, has_icon := symbol_instance_has_text(&symbol), symbol_instance_has_icon(&symbol)
		golden_line(g, "symbol %s %d %d", strings.to_string(key), int(has_text), int(has_icon))
		if text, ok := &symbol.text.?; ok {
			anchors := make([dynamic]string, context.temp_allocator)
			for anchor in text_part_anchors(text) {
				append(&anchors, enum_text(anchor))
			}
			golden_line(
				g,
				"text [%d, %d] [%s]",
				len(symbol_instance_pools_boxes(pools, text_part_collision(text, false))),
				len(symbol_instance_pools_boxes(pools, text_part_collision(text, true))),
				strings.join(anchors[:], ", ", context.temp_allocator),
			)
		}
		if icon, ok := &symbol.icon.?; ok {
			runs := make([dynamic]string, context.temp_allocator)
			it := icon_part_runs(icon)
			for run, orientation in icon_part_runs_next(&it) {
				append(&runs, fmt.tprintf("(%d, %s)", run, enum_text(orientation)))
			}
			golden_line(
				g,
				"icon [%d, %d] [%s]",
				len(symbol_instance_pools_boxes(pools, icon_part_collision(icon, false))),
				len(symbol_instance_pools_boxes(pools, icon_part_collision(icon, true))),
				strings.join(runs[:], ", ", context.temp_allocator),
			)
		}
	}
}

// What the oracle answers over drawn inputs and its own buckets
// (testdata/symbol_leaves), bit for bit.
@(test)
port__layers__symbol__leaves__match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes_, read_err := os.read_entire_file(
		testkit.package_file("testdata/symbol_leaves/cases.txt"),
		context.allocator,
	)
	if !testing.expectf(t, read_err == nil, "no golden file: %v", read_err) {
		return
	}
	defer delete(bytes_)
	functions := mln_style.functions_make()
	defer mln_style.functions_destroy(&functions)
	if err := mln_style.register_builtin_functions(&functions); err != nil {
		testing.fail_now(t, "register_builtin_functions failed")
	}
	g := Golden {
		t    = t,
		rest = string(bytes_),
	}
	r := Rng{1}
	check_lines(&g, &r)
	check_collisions(&g, &r)
	check_vertices(&g, &r)
	check_sorts(&g, &r)
	check_runs(&g, &r)
	check_enums(&g)
	size_a := source_function(t, `["get", "sizeA"]`)
	defer mln_style.property_value_destroy(&size_a)
	match := source_function(t, `["match", ["number", ["get", "x"]], 5, 24, 12]`)
	defer mln_style.property_value_destroy(&match)
	for file in 0 ..< 15 {
		free_all(context.temp_allocator)
		// What `icon-size` is in the style of 2.bin, and `text-size` in that of 10.bin.
		check_bucket(&g, file, &functions, &size_a if file == 2 else &match)
	}
	testing.expect_value(t, g.number, 7191)
	testing.expect_value(t, g.rest, "")
}

// A bucket takes over what it is made of, with binders for each layer, and
// needs linear icons where the style's size varies. Its upload moves every
// vector that its draws read.
@(test)
port__layers__symbol__leaves__a_bucket_is_made_and_uploaded :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := mln_style.functions_make()
	defer mln_style.functions_destroy(&functions)
	if err := mln_style.register_builtin_functions(&functions); err != nil {
		testing.fail_now(t, "register_builtin_functions failed")
	}
	laid_out := read_bucket(t, 7, &functions)
	defer symbol_bucket_destroy(&laid_out)
	// A composite function of the zoom and the feature.
	varying := value_of(&laid_out.icon_size_binder, nil)
	undefined := mln_style.Property_Value(f32)(mln_style.Property_Value_Undefined{})
	constant := mln_style.Property_Value(f32)(f32(3.0))
	values: mln_engine.Evaluated_Layer(mln_style.Symbol)
	values.paint.text_opacity = f32(1.0)
	layers := mln_style.sorted_map_make(string, ^mln_engine.Evaluated_Layer(mln_style.Symbol), nil, nil)
	defer mln_style.sorted_map_destroy(&layers)
	mln_style.sorted_map_insert(&layers, "b", &values)
	mln_style.sorted_map_insert(&layers, "a", &values)

	Case :: struct {
		icon_size: ^mln_style.Property_Value(f32),
		linear:    bool,
		expected:  bool,
	}
	cases := []Case {
		{&undefined, false, false},
		{&constant, false, false},
		{&constant, true, true},
		{&varying, false, true},
	}
	for c in cases {
		instances := make([dynamic]Symbol_Instance, 2)
		instances[1].height_offset = 4.0
		modes := make([dynamic]mln_style.Text_Writing_Mode_Type)
		append(&modes, mln_style.Text_Writing_Mode_Type.Vertical)
		ranges := make([dynamic]Sort_Key_Range)
		append(&ranges, Sort_Key_Range{1.0, 0, 1}, Sort_Key_Range{2.0, 1, 2})
		bucket := symbol_bucket_make(
			{
				layout = support.arc_clone(laid_out.layout),
				paint_properties = &layers,
				text_size = &undefined,
				icon_size = c.icon_size,
				zoom = 5.0,
				canonical = {z = 5, x = 1, y = 2},
				tile_pixel_ratio = 0.5,
				leader_id = support.shared_string_create("a"),
				source_layer_name = support.shared_string_create("b"),
			},
			{
				icons_need_linear = c.linear,
				sort_features_by_y = true,
				allow_vertical_placement = true,
				placement_modes = modes,
			},
			instances,
			symbol_instance_pools_default(),
			ranges,
		)
		defer symbol_bucket_destroy(&bucket)
		testing.expect_value(t, bucket.icons_need_linear, c.expected)
		testing.expect(t, bucket.sort_features_by_y && bucket.text_images == .None && bucket.allow_vertical_placement)
		testing.expect_value(t, bucket.max_height_offset, 4.0)
		testing.expect_value(t, bucket.tile_pixel_ratio, 0.5)
		testing.expect_value(t, len(bucket.placement_modes), 1)
		testing.expect(t, bucket.camera_filter == nil && !just_reloaded_get(&bucket.just_reloaded))
		testing.expect(t, slice.equal(bucket.paint_properties.keys[:], []string{"a", "b"}))
		// The defaults of the two properties.
		testing.expect_value(t, symbol_size_binder_evaluate_for_zoom(&bucket.text_size_binder, 5.0).size, 16.0)
		icon_size := symbol_size_binder_evaluate_for_zoom(&bucket.icon_size_binder, 5.0)
		if c.icon_size == &undefined {
			testing.expect_value(t, icon_size, Zoom_Evaluated_Size{.Constant, 0.0, 1.0})
		} else if c.icon_size == &constant {
			testing.expect_value(t, icon_size, Zoom_Evaluated_Size{.Constant, 0.0, 3.0})
		} else {
			testing.expect_value(t, icon_size.kind, Size_Kind.Composite)
		}
		testing.expect(t, !symbol_bucket_has_data(&bucket))

		// A range that isn't of the symbols is all of them.
		for range, i in ([]Sort_Key_Range{{0.0, 1, 2}, {0.0, 1, 1}, {0.0, 1, 3}}) {
			range := range
			found := symbol_bucket_symbols_in(&bucket, &range, 2)
			testing.expect_value(t, found, support.Range(int){1, 2} if i == 0 else support.Range(int){0, 2})
		}
		testing.expect_value(t, symbol_bucket_symbols_in(&bucket, nil, 2), support.Range(int){0, 2})
	}

	with_resources(t, proc(t: ^testing.T, res: ^mln_engine.Resources, bucket: ^Symbol_Bucket) {
			vertices := mln_engine.geometry_list_len(&bucket.sdf_icon.attribute_data)
			testing.expect(t, vertices > 0)
			geometry := mln_engine.bucket_geometry_default()
			defer mln_engine.bucket_geometry_destroy(&geometry)
			up := mln_engine.upload_geometry(&geometry, res)
			symbol_bucket_type.upload(bucket, &up)
			testing.expect(t, mln_engine.geometry_list_is_moved(&bucket.sdf_icon.attribute_data))
			testing.expect_value(t, mln_engine.geometry_list_len(&bucket.sdf_icon.attribute_data), vertices)
			testing.expect(t, symbol_bucket_type.min_elevation == nil)
		}, &laid_out)
}

// A bucket from a reload skips the fade of its first placement only.
@(test)
port__layers__symbol__leaves__a_reload_shows_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	first := Just_Reloaded{}
	testing.expect(t, !just_reloaded_get(&first))
	reloaded := just_reloaded_make(true)
	clone := just_reloaded_clone(&reloaded)
	just_reloaded_clear(&reloaded)
	testing.expect(t, !just_reloaded_get(&reloaded))
	testing.expect(t, just_reloaded_get(&clone))
}

// A line that joins a tile's shows its attributes to expressions, and no
// geometry, which isn't in the tile's units.
@(test)
port__layers__symbol__leaves__a_joining_line_has_no_geometry :: proc(t: ^testing.T) {
	testkit.begin(t)
	geometry := collection({{{1, 1}, {2, 2}}})
	defer mln_style.tile_feature_geometry_collection_destroy(&geometry)
	source := test_feature_make(.Line_String, &geometry)
	defer test_feature_destroy(&source)
	mln_style.sorted_map_insert(
		&source.properties,
		strings.clone("name", source.properties.allocator),
		mln_style.Feature_Value(strings.clone("a", source.properties.allocator)),
	)
	line := joining_line_make(&source.geometry_tile_feature)
	feature := &line.geometry_tile_feature
	testing.expect_value(t, mln_style.geometry_tile_feature_feature_type(feature), mln_style.Feature_Type.Line_String)
	value, found := mln_style.geometry_tile_feature_value_ref(feature, "name")
	name, is_string := value.(string)
	testing.expect(t, found && is_string && name == "a")
	_, found = mln_style.geometry_tile_feature_value_ref(feature, "none")
	testing.expect(t, !found)
	geometries, err := mln_style.geometry_tile_feature_geometries(feature)
	testing.expect(t, err == nil && len(geometries.rings) == 0)
}

// A symbol's feature and its clone change and free apart.
@(test)
port__layers__symbol__leaves__a_symbols_feature_clones_apart :: proc(t: ^testing.T) {
	testkit.begin(t)
	feature := symbol_feature_make(.Line_String, collection({{{7, 7}, {4, 4}}}))
	defer symbol_feature_destroy(&feature)
	upright := make([dynamic]bool)
	append(&upright, true, false)
	feature.vertical_text = new_clone(Vertical_Text(upright))
	feature.sort_key = 2.0
	feature.index = 9
	feature.in_ancestor_units = true
	clone := symbol_feature_clone(&feature)
	defer symbol_feature_destroy(&clone)
	feature.geometry.rings[0][0].x = 8
	testing.expect_value(t, clone.geometry.rings[0][0].x, 7)
	testing.expect_value(t, clone.feature_type, mln_style.Feature_Type.Line_String)
	testing.expect(t, clone.sort_key == 2.0 && clone.index == 9 && clone.in_ancestor_units)
	upright_clone, is_upright := &clone.vertical_text.([dynamic]bool)
	testing.expect(t, is_upright && slice.equal(upright_clone[:], []bool{true, false}))
}

// The bucket as the oracle writes it: `SymbolBucket { bucket_leader_id: "..",
// .. }`.
symbol_bucket_debug_format :: proc(b: ^strings.Builder, self: ^Symbol_Bucket) {
	strings.write_string(b, "SymbolBucket { bucket_leader_id: ")
	support.write_rust_debug_str(b, support.shared_string_text(self.bucket_leader_id))
	strings.write_string(b, ", .. }")
}
