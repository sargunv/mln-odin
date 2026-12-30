package mln_builtins

import "base:runtime"
import "core:math"
import "core:math/linalg"
import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// Returns memory from `allocator`; free it with `mln_style.sorted_map_destroy`.
@(private = "file", require_results)
section_options_to_object :: proc(
	section: ^mln_engine.Section,
	allocator := context.allocator,
) -> mln_style.Object_Type {
	result := mln_style.object_type_make(allocator)
	// TODO: Data driven properties that can be overridden on per section
	// basis. TextOpacity TextHaloColor TextHaloWidth TextHaloBlur
	if options := mln_engine.section_options(section); options != nil {
		if text_color, ok := options.text_color.?; ok {
			mln_style.sorted_map_insert(
				&result,
				strings.clone(mln_style.K_FORMATTED_SECTION_TEXT_COLOR, allocator),
				mln_style.Expression_Value(text_color),
			)
		}
	}
	return result
}

// The distance along `line` from `anchor` to each of its vertices, on
// either side of the anchor's segment; zeros for an anchor without one.
//
// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
tile_distances :: proc(
	line: []mln_style.Geometry_Coordinate,
	anchor: ^Anchor,
	allocator := context.allocator,
) -> []f32 {
	distances := make([]f32, len(line), allocator)
	segment, ok := anchor.segment.?
	if !ok || segment >= len(line) {
		return distances
	}
	sum, previous := f32(0.0), anchor.point
	for i in segment + 1 ..< len(line) {
		point := ([2]f32)(line[i])
		sum += linalg.distance(previous, point)
		distances[i] = sum
		previous = point
	}
	sum, previous = 0.0, anchor.point
	#reverse for vertex, i in line[:segment + 1] {
		point := ([2]f32)(vertex)
		sum += linalg.distance(previous, point)
		distances[i] = sum
		previous = point
	}
	return distances
}

// Different sections of a feature can share paint if their overrides agree. The
// straight color bits keep even out-of-gamut colors distinct.
@(private = "file")
Text_Paint_Key :: struct {
	feature:   int,
	has_color: bool,
	color:     [4]u32,
}

// Adds laid-out symbols' quads to a bucket's buffers, as runs. Stack-built;
// never stored.
@(private = "file")
Bucket_Writer :: struct {
	text:                     ^Buffer, // Borrowed: valid while the bucket is built, as every pointer here is.
	icon:                     ^Buffer, // Borrowed: valid while the bucket is built.
	sdf_icon:                 ^Buffer, // Borrowed: valid while the bucket is built.
	paint_properties:         ^mln_style.Sorted_Map(string, Paint_Properties), // Borrowed: valid while the bucket is built.
	text_size:                ^Symbol_Size_Binder, // Borrowed: valid while the bucket is built.
	icon_size:                ^Symbol_Size_Binder, // Borrowed: valid while the bucket is built.
	// The text's paint varies by section, so binders take each section's.
	section_overrides:        bool,
	// Repeated anchors and alternative placements share the same paint. RGBA and
	// SDF icons share one set of rows across both vertex buffers. nil where no
	// layer's paint differs by feature. The caller frees both.
	icon_rows:                Maybe(map[int]u32),
	text_rows:                Maybe(map[Text_Paint_Key]u32),
	allow_vertical_placement: bool,
	canonical:                ^mln_style.Canonical_Tile_ID, // Borrowed: valid while the bucket is built.
	world:                    ^mln_style.World_Mapping, // Borrowed: valid while the bucket is built.
}

// What the quads of a run share.
@(private = "file")
Run_Info :: struct {
	anchor:         Anchor,
	height_offset:  f32,
	size:           mln_style.Range(f32),
	offset:         [2]f32,
	writing_modes:  Writing_Mode,
	angle:          f32,
	line:           Pool_Range,
	tile_distances: Pool_Range,
	sort_key:       f32,
	// Whether the run is of an icon that turns with the map.
	map_aligned:    bool,
}

// `base`, what the runs of one symbol's text or icon share, in
// `writing_modes`.
@(private = "file", require_results)
run_info_in :: proc(base: ^Run_Info, allow_vertical_placement: bool, writing_modes: Writing_Mode) -> Run_Info {
	info := base^
	info.writing_modes = writing_modes
	info.angle = f32(math.PI / 2.0) if allow_vertical_placement && writing_modes == .Vertical else 0.0
	return info
}

// Adds a text's runs. Stack-built; never stored.
@(private = "file")
Text_Writer :: struct {
	writer:       ^Bucket_Writer, // Borrowed: valid while the text is added, as every pointer here is.
	// The tile's feature, which the paint values are of.
	tile_feature: ^mln_style.Geometry_Tile_Feature, // Borrowed: valid while the text is added.
	// The index of the feature in the tile's layer.
	index:        int,
	base:         Run_Info,
	// The sections of the run being added.
	sections:     []mln_engine.Section, // Borrowed: valid while the text is added.
	// The index of the section that the run's last quad was added for, nil
	// without one, and its row; not `has_last` before the first.
	has_last:     bool,
	last:         Maybe(int),
	last_row:     u32,
}

// Writes the text's paint values as the last of `length` rows, in `section`, or
// without one (nil).
@(private = "file")
text_writer_populate_section :: proc(self: ^Text_Writer, section: ^mln_engine.Section, length: int) {
	object := section_options_to_object(section) if section != nil else mln_style.object_type_make()
	defer mln_style.sorted_map_destroy(&object)
	value := mln_style.Expression_Value(&object)
	positions: mln_engine.Image_Positions
	cx := mln_engine.Populate_Context {
		feature           = self.tile_feature,
		length            = length,
		index             = self.index,
		pattern_positions = &positions,
		canonical         = self.writer.canonical,
		world             = self.writer.world,
		formatted_section = &value,
	}
	for &binders in mln_style.sorted_map_values(self.writer.paint_properties) {
		symbol_text_binders_populate(&binders.text_binders, &cx)
	}
}

// Adds `quads`, whose sections are among `sections`, as one run, and returns
// its index.
@(private = "file", require_results)
text_writer_add :: proc(
	self: ^Text_Writer,
	quads: []Symbol_Quad,
	sections: []mln_engine.Section,
	writing_modes: Writing_Mode,
) -> u32 {
	self.sections = sections
	self.has_last = false
	info := run_info_in(&self.base, self.writer.allow_vertical_placement, writing_modes)
	return add_run(self.writer.text, &info, quads, self)
}

// The row of the text's paint for the next quad, of the section of index
// `section_index`, whose values it writes where no quad had them before. Not ok
// where no layer's paint differs by feature.
@(private = "file", require_results)
text_writer_row :: proc(self: ^Text_Writer, section_index: int) -> (row: u32, ok: bool) {
	rows := (&self.writer.text_rows.?) or_return
	index: Maybe(int)
	if self.writer.section_overrides {
		index = section_index
	}
	if self.has_last && self.last == index {
		return self.last_row, true
	}
	section: ^mln_engine.Section
	if self.writer.section_overrides && section_index < len(self.sections) {
		section = &self.sections[section_index]
	}
	key := Text_Paint_Key {
		feature = self.index,
	}
	if section != nil {
		if options := mln_engine.section_options(section); options != nil {
			if color, has_color := options.text_color.?; has_color {
				key.has_color = true
				key.color = transmute([4]u32)mln_style.color_straight_rgba(color)
			}
		}
	}
	seen: bool
	row, seen = rows[key]
	if !seen {
		row = u32(len(rows))
		rows[key] = row
		text_writer_populate_section(self, section, int(row) + 1)
	}
	self.has_last, self.last, self.last_row = true, index, row
	return row, true
}

// Adds the runs of `laid_out`, a symbol of `feature`, whose sizes and paint
// values are of `tile_feature`, and returns its symbol with them set. Takes
// ownership of `laid_out`; free the symbol with `symbol_instance_destroy`.
@(private = "file", require_results)
bucket_writer_add :: proc(
	self: ^Bucket_Writer,
	laid_out: Laid_Out_Symbol,
	feature: ^Symbol_Feature,
	tile_feature: ^mln_style.Geometry_Tile_Feature,
) -> Symbol_Instance {
	symbol, quads := laid_out.symbol, laid_out.quads
	defer support.arc_release(quads)
	base := Run_Info {
		anchor        = symbol.anchor,
		height_offset = symbol.height_offset,
		sort_key      = feature.sort_key,
	}

	// Icons go first, so that a text's runs follow its icon's.
	if icon, ok := &symbol.icon.?; ok {
		add :: proc(
			self: ^Bucket_Writer,
			buffer: ^Buffer,
			quads: ^Symbol_Quad_Set,
			base: ^Run_Info,
			run_quads: []Symbol_Quad,
			writing_modes: Writing_Mode,
		) -> u32 {
			info := run_info_in(base, self.allow_vertical_placement, writing_modes)
			info.line = pool_range_extend(&buffer.pools.lines, quads.line[:])
			return add_run(buffer, &info, run_quads)
		}

		icon_base := base
		icon_base.size = symbol_size_binder_vertex_size_data(self.icon_size, tile_feature, self.canonical)
		icon_base.offset = laid_out.icon_offset
		icon_base.map_aligned = icon.rotation == .Map
		buffer := self.sdf_icon if icon.sdf else self.icon
		icon_quads_, _ := quads.icon.?
		icon.run = add(self, buffer, quads, &icon_base, icon_quads_[:], .None)
		if vertical_quads, has_vertical := quads.vertical_icon.?; has_vertical {
			icon.vertical_run = add(self, buffer, quads, &icon_base, vertical_quads[:], .Vertical)
		} else {
			icon.vertical_run = nil
		}
		vertices := mln_engine.geometry_list_len(&buffer.attribute_data)
		if rows, has_rows := &self.icon_rows.?; has_rows && vertices > mln_engine.geometry_list_len(&buffer.features) {
			row, seen := rows[symbol.data_feature_index]
			if !seen {
				row = u32(len(rows))
				rows[symbol.data_feature_index] = row
				positions: mln_engine.Image_Positions
				null: mln_style.Expression_Value
				cx := mln_engine.Populate_Context {
					feature           = tile_feature,
					length            = int(row) + 1,
					index             = symbol.data_feature_index,
					pattern_positions = &positions,
					canonical         = self.canonical,
					world             = self.world,
					formatted_section = &null,
				}
				for &binders in mln_style.sorted_map_values(self.paint_properties) {
					symbol_icon_binders_populate(&binders.icon_binders, &cx)
				}
			}
			features := mln_engine.geometry_list_values(&buffer.features)
			for _ in len(features) ..< vertices {
				append(features, mln_engine.Feature_Row_Vertex{row})
			}
		}
	}

	text, has_text := &symbol.text.?
	formatted_text, has_formatted_text := &feature.formatted_text.?
	if has_text && has_formatted_text {
		buffer := self.text
		writer := Text_Writer {
			writer       = self,
			tile_feature = tile_feature,
			index        = feature.index,
			base         = base,
		}
		writer.base.size = symbol_size_binder_vertex_size_data(self.text_size, tile_feature, self.canonical)
		writer.base.offset = laid_out.text_offset
		// The text's runs share its line and the distances along it.
		distances := tile_distances(quads.line[:], &symbol.anchor)
		defer delete(distances, context.allocator)
		writer.base.tile_distances = pool_range_extend(&buffer.pools.tile_distances, distances)
		writer.base.line = pool_range_extend(&buffer.pools.lines, quads.line[:])

		// A label laid out vertically can have sections of its own:
		// font faces shape its upright and sideways runs apart.
		sections := formatted_text.sections[:]
		vertical_sections := sections
		if feature.vertical_text != nil {
			if vertical, ok := &feature.vertical_text.(mln_engine.Tagged_String); ok {
				vertical_sections = vertical.sections[:]
			}
		}
		writing_modes := symbol_quad_set_text_writing_modes(quads)
		horizontal_sections := vertical_sections if writing_modes == .Vertical else sections
		if quads.single_line {
			run := text_writer_add(
				&writer,
				quads.horizontal[int(Justification.Right)][:],
				horizontal_sections,
				writing_modes,
			)
			text.runs.horizontal = {run, run, run}
		} else {
			for justification in JUSTIFICATION_ALL {
				run_quads := quads.horizontal[int(justification)][:]
				if len(run_quads) != 0 {
					text.runs.horizontal[int(justification)] = text_writer_add(
						&writer,
						run_quads,
						horizontal_sections,
						writing_modes,
					)
				}
			}
		}
		if len(quads.vertical) != 0 {
			text.runs.vertical = text_writer_add(&writer, quads.vertical[:], vertical_sections, .Vertical)
		}
	}
	return symbol
}

// Adds `quads` to `buffer` as one run, and returns the run's index.
// `text` is the writer of a text's quads, nil for an icon's.
@(private = "file")
add_run :: proc(buffer: ^Buffer, run: ^Run_Info, quads: []Symbol_Quad, text: ^Text_Writer = nil) -> u32 {
	glyph_offsets := pool_range_at_end(buffer.pools.glyph_offsets[:])
	start_index: Maybe(int)
	min_x, max_x := math.INF_F32, math.NEG_INF_F32
	min_center, max_center := math.INF_F32, math.NEG_INF_F32
	for &quad in quads {
		if text != nil {
			if row, ok := text_writer_row(text, quad.section_index); ok {
				features := mln_engine.geometry_list_values(&buffer.features)
				for _ in 0 ..< 4 {
					append(features, mln_engine.Feature_Row_Vertex{row})
				}
			}
		}
		index := add_quad(buffer, run, &quad)
		if start_index == nil {
			start_index = index
		}
		x := quad.glyph_offset.x
		left := support.min_num(support.min_num(support.min_num(quad.tl.x, quad.tr.x), quad.bl.x), quad.br.x)
		right := support.max_num(support.max_num(support.max_num(quad.tl.x, quad.tr.x), quad.bl.x), quad.br.x)
		min_x = support.min_num(min_x, x + left)
		max_x = support.max_num(max_x, x + right)
		min_center = support.min_num(min_center, quad.glyph_center_x)
		max_center = support.max_num(max_center, quad.glyph_center_x)
		pool_range_push(&glyph_offsets, &buffer.pools.glyph_offsets, x)
	}
	glyph_span, glyph_center_span: [2]f32
	if min_x <= max_x {
		glyph_span = {min_x, max_x}
	}
	if min_center <= max_center {
		glyph_center_span = {min_center, max_center}
	}
	append(
		&buffer.placed_symbols,
		Placed_Symbol {
			anchor_point = run.anchor.point,
			segment = run.anchor.segment.? or_else 0,
			lower_size = run.size.min,
			upper_size = run.size.max,
			line_offset = run.offset,
			writing_modes = run.writing_modes,
			line = run.line,
			tile_distances = run.tile_distances,
			glyph_offsets = glyph_offsets,
			glyph_span = glyph_span,
			glyph_center_span = glyph_center_span,
			start_index = start_index.? or_else 0,
			angle = run.angle,
			height_offset = run.height_offset,
		},
	)
	return u32(len(buffer.placed_symbols) - 1)
}

// Adds the vertices and triangles of `quad`, and returns the index of its
// first vertex in its segment.
@(private = "file")
add_quad :: proc(buffer: ^Buffer, run: ^Run_Info, quad: ^Symbol_Quad) -> int {
	tex := quad.tex
	tl, br := quad.pixel_offset_tl, quad.pixel_offset_br
	corners := [4]Quad_Corner {
		{quad.tl, {tex.x, tex.y}, tl},
		{quad.tr, {tex.x + tex.w, tex.y}, {br.x, tl.y}},
		{quad.bl, {tex.x, tex.y + tex.h}, {tl.x, br.y}},
		{quad.br, {tex.x + tex.w, tex.y + tex.h}, br},
	}
	vertices := mln_engine.geometry_list_values(&buffer.attribute_data)
	first := len(vertices)
	for corner in corners {
		non_zero_append(
			vertices,
			symbol_bucket_layout_vertex(run.anchor.point, quad, corner, run.size, run.height_offset),
		)
	}
	// The icons that turn with the map and the rest draw the same vertices
	// with triangles of their own. A segment ends where the other's quads
	// come between, so that drawing the segments of both in the order of
	// their vertices keeps the quads' order.
	triangles := buffer_triangles(buffer, run.map_aligned)
	indexed := Indexed {
		indexes  = &triangles.indexes,
		segments = &triangles.segments,
	}
	return indexed_add_keyed(&indexed, vertices, first, run.sort_key, [][3]u32{{0, 1, 2}, {1, 2, 3}})
}

// The bucket of the layout's symbols, which it moves there with their pools,
// sort key ranges, placement modes and camera filter: the bucket's memory is
// from the layout's own allocator, as the filter's box is. Free it with
// `symbol_bucket_destroy`. Sizes and paint values are of the features of
// `source_layer`, the tile's. The error lives in temp memory.
@(private, require_results)
symbol_layout_build_bucket :: proc(
	self: ^Symbol_Layout,
	source_layer: ^mln_engine.Tile_Layer,
	first_load: bool,
	canonical: ^mln_style.Canonical_Tile_ID,
	world: ^mln_style.World_Mapping,
) -> (
	bucket: Symbol_Bucket,
	err: mln_style.Error,
) {
	// The binders take `context.allocator`.
	context.allocator = self.allocator
	style := Symbol_Bucket_Style {
		layout            = support.arc_clone(self.layout),
		paint_properties  = &self.layer_paint_properties,
		text_size         = &self.text_size,
		icon_size         = &self.icon_size,
		zoom              = f32(self.zoom),
		canonical         = canonical^,
		tile_pixel_ratio  = self.tile_pixel_ratio,
		leader_id         = support.arc_clone(self.bucket_leader_id),
		source_layer_name = support.arc_clone(self.source_layer_name),
		camera_filter     = self.camera_filter,
	}
	self.camera_filter = nil
	flags := Symbol_Layout_Flags {
		icons_need_linear        = self.icons_need_linear,
		sort_features_by_y       = self.sort_features_by_y,
		text_images              = self.text_images,
		allow_vertical_placement = self.allow_vertical_placement,
		placement_modes          = self.placement_modes,
	}
	self.placement_modes = make([dynamic]mln_style.Text_Writing_Mode_Type)
	pools := self.symbol_instance_pools
	self.symbol_instance_pools = symbol_instance_pools_default()
	sort_key_ranges := self.sort_key_ranges
	self.sort_key_ranges = make([dynamic]Sort_Key_Range)
	bucket = symbol_bucket_make(style, flags, make([dynamic]Symbol_Instance), pools, sort_key_ranges)
	icon_rows: Maybe(map[int]u32)
	text_rows: Maybe(map[Text_Paint_Key]u32)
	for &paint in mln_style.sorted_map_values(&bucket.paint_properties) {
		if icon_rows == nil && paint.icon_binders.interleaved_vertex_buffer.stride != 0 {
			icon_rows = make(map[int]u32)
		}
		if text_rows == nil && paint.text_binders.interleaved_vertex_buffer.stride != 0 {
			text_rows = make(map[Text_Paint_Key]u32)
		}
	}
	writer := Bucket_Writer {
		icon_rows                = icon_rows,
		text_rows                = text_rows,
		text                     = &bucket.text,
		icon                     = &bucket.icon,
		sdf_icon                 = &bucket.sdf_icon,
		paint_properties         = &bucket.paint_properties,
		text_size                = &bucket.text_size_binder,
		icon_size                = &bucket.icon_size_binder,
		section_overrides        = symbol_bucket_has_format_section_overrides(&bucket),
		allow_vertical_placement = self.allow_vertical_placement,
		canonical                = canonical,
		world                    = world,
	}
	defer {
		if rows, ok := writer.icon_rows.?; ok {
			delete(rows)
		}
		if rows, ok := writer.text_rows.?; ok {
			delete(rows)
		}
	}
	symbols := &bucket.symbol_instances
	reserve(symbols, len(self.symbols))
	for laid_out, i in self.symbols {
		feature := &self.features[laid_out.feature]
		// Reading a feature takes temp memory: given back after each, but for
		// an error, which lives there.
		temp: runtime.Arena_Temp
		if self.allocator != context.temp_allocator {
			temp = runtime.default_temp_allocator_temp_begin()
		}
		tile_feature, feature_err := mln_engine.tile_layer_feature(source_layer, feature.index)
		if feature_err != nil {
			if temp.arena != nil {
				runtime.arena_temp_ignore(temp)
			}
			// The writer took the symbols before this one.
			remove_range(&self.symbols, 0, i)
			symbol_bucket_destroy(&bucket)
			return {}, mln_engine.error_from_tile_error(feature_err)
		}
		defer runtime.default_temp_allocator_temp_end(temp)
		defer mln_engine.tile_data_feature_destroy(&tile_feature)
		append(symbols, bucket_writer_add(&writer, laid_out, feature, &tile_feature.geometry_tile_feature))
	}
	// The writer took their symbols.
	clear(&self.symbols)
	bucket.max_height_offset = max_height_offset(symbols[:])
	bucket.just_reloaded = just_reloaded_make(!first_load)
	return bucket, nil
}
