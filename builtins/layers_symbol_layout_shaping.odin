package mln_builtins

import "base:runtime"
import "core:math"
import "core:math/linalg"
import "core:slice"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// The radial offset is to the edge of the text box. In the horizontal
// direction, the edge of the text box is where glyphs start. But in the
// vertical direction, the glyphs appear to "start" at the baseline. We don't
// actually load baseline data, but we assume an offset of ONE_EM - 17, as
// the shaping does.
@(private = "file")
BASELINE_OFFSET :: f32(7.0)

@(private = "file", require_results)
evaluate_radial_offset :: proc(anchor: mln_style.Symbol_Anchor_Type, radial_offset: f32) -> [2]f32 {
	result: [2]f32
	radial_offset := radial_offset
	radial_offset = mln_style.fmaxf(radial_offset, 0.0) // Ignore negative offset.
	// Solve for r where r^2 + r^2 = radial_offset^2.
	hypotenuse := radial_offset / f32(math.SQRT_TWO)

	#partial switch anchor {
	case .Top_Right, .Top_Left:
		result[1] = hypotenuse - BASELINE_OFFSET
	case .Bottom_Right, .Bottom_Left:
		result[1] = -hypotenuse + BASELINE_OFFSET
	case .Bottom:
		result[1] = -radial_offset + BASELINE_OFFSET
	case .Top:
		result[1] = radial_offset - BASELINE_OFFSET
	}

	#partial switch anchor {
	case .Top_Right, .Bottom_Right:
		result[0] = -hypotenuse
	case .Top_Left, .Bottom_Left:
		result[0] = hypotenuse
	case .Left:
		result[0] = radial_offset
	case .Right:
		result[0] = -radial_offset
	}

	return result
}

@(private = "file", require_results)
evaluate_variable_offset :: proc(
	anchor: mln_style.Symbol_Anchor_Type,
	offset: Maybe([2]f32),
	radial_offset: f32,
) -> [2]f32 {
	offset, ok := offset.?
	if !ok {
		return evaluate_radial_offset(anchor, radial_offset)
	}
	result: [2]f32
	offset = linalg.abs(offset)

	switch anchor {
	case .Top_Right, .Top_Left, .Top:
		result[1] = offset[1] - BASELINE_OFFSET
	case .Bottom_Right, .Bottom_Left, .Bottom:
		result[1] = -offset[1] + BASELINE_OFFSET
	case .Center, .Left, .Right:
	}

	switch anchor {
	case .Top_Right, .Bottom_Right, .Right:
		result[0] = -offset[0]
	case .Top_Left, .Bottom_Left, .Left:
		result[0] = offset[0]
	case .Center, .Top, .Bottom:
	}

	return result
}

// What `symbol_layout_prepare_symbols` made of a feature: its text shaped and
// its icon placed in the image atlas. Free it with `shaped_feature_destroy`.
@(private)
Shaped_Feature :: struct {
	text:             Shaped_Text_Orientations, // Owned.
	icon:             Maybe(mln_engine.Positioned_Icon), // Owned.
	text_offset:      [2]f32,
	icon_offset:      [2]f32,
	variable_anchors: Maybe(mln_style.Variable_Anchor_Offset_Collection), // Owned.
	// `text-size` and `icon-size` a zoom level up, which size the symbols'
	// collision boxes.
	text_size:        f32,
	icon_size:        f32,
}

@(private)
shaped_feature_destroy :: proc(self: ^Shaped_Feature) {
	shaped_text_orientations_destroy(&self.text)
	if icon, ok := &self.icon.?; ok {
		mln_engine.positioned_icon_destroy(icon)
	}
	if variable_anchors, ok := &self.variable_anchors.?; ok {
		mln_style.variable_anchor_offset_collection_destroy(variable_anchors)
	}
	self^ = {}
}

// The feature's variable anchors and offsets, from either
// `text-variable-anchor` or `text-variable-anchor-offset`, with the
// offsets converted from ems to pixels.
//
// Returns memory from `allocator`; free it with
// `mln_style.variable_anchor_offset_collection_destroy`.
@(private = "file", require_results)
symbol_layout_text_variable_anchor_offset :: proc(
	self: ^Symbol_Layout,
	feature: ^mln_style.Geometry_Tile_Feature,
	allocator := context.allocator,
) -> Maybe(mln_style.Variable_Anchor_Offset_Collection) {
	ONE_EM :: mln_engine.ONE_EM
	layout := &self.layout.symbol_layout_properties
	cx := feature_context(self.zoom, feature, &self.canonical_id, &self.world)
	// If style specifies text-variable-anchor-offset, just return it
	if !mln_style.property_value_is_undefined(&self.text_variable_anchor_offset) {
		variable_anchor_offset := mln_style.evaluated_evaluate(&layout.text_variable_anchor_offset, &cx)
		defer mln_style.variable_anchor_offset_collection_destroy(&variable_anchor_offset)
		if mln_style.variable_anchor_offset_collection_is_empty(&variable_anchor_offset) {
			return nil
		}
		anchor_offsets := make(
			[dynamic]mln_style.Anchor_Offset_Pair,
			0,
			mln_style.variable_anchor_offset_collection_len(&variable_anchor_offset),
			allocator,
		)
		// Convert offsets from EM to PX, and apply baseline shift
		for anchor_offset in mln_style.variable_anchor_offset_collection_into_iter(&variable_anchor_offset) {
			variable_text_offset := anchor_offset.offset * ONE_EM
			switch anchor_offset.anchor_type {
			case .Top_Right, .Top_Left, .Top:
				variable_text_offset[1] -= BASELINE_OFFSET
			case .Bottom_Right, .Bottom_Left, .Bottom:
				variable_text_offset[1] += BASELINE_OFFSET
			case .Center, .Left, .Right:
			}
			append(
				&anchor_offsets,
				mln_style.Anchor_Offset_Pair{anchor_type = anchor_offset.anchor_type, offset = variable_text_offset},
			)
		}
		return mln_style.Variable_Anchor_Offset_Collection{anchor_offsets = anchor_offsets}
	}

	variable_text_anchor := mln_style.evaluated_evaluate(&layout.text_variable_anchor, &cx)
	defer delete(variable_text_anchor)
	if len(variable_text_anchor) == 0 {
		return nil
	}
	variable_text_offset: Maybe([2]f32)
	radial_offset: f32
	if mln_style.property_value_is_undefined(&self.text_radial_offset) {
		variable_text_offset = mln_style.evaluated_evaluate(&layout.text_offset, &cx) * ONE_EM
	} else {
		radial_offset = mln_style.evaluated_evaluate(&layout.text_radial_offset, &cx) * ONE_EM
	}

	anchor_offset_pairs := make([dynamic]mln_style.Anchor_Offset_Pair, 0, len(variable_text_anchor), allocator)
	for anchor in variable_text_anchor {
		append(
			&anchor_offset_pairs,
			mln_style.Anchor_Offset_Pair {
				anchor_type = anchor,
				offset = evaluate_variable_offset(anchor, variable_text_offset, radial_offset),
			},
		)
	}
	return mln_style.Variable_Anchor_Offset_Collection{anchor_offsets = anchor_offset_pairs}
}

// Applies the shaping of the text that font files draw,
// before `symbol_layout_prepare_symbols`: to each label, and to its vertical
// layout where it has one.
@(private)
symbol_layout_finalize_symbols :: proc(self: ^Symbol_Layout, results: ^mln_engine.Shape_Results) {
	unshaped := support.arc_create(
		mln_engine.shaped_text_default(self.allocator),
		mln_engine.shaped_text_destroy,
		self.allocator,
	)
	defer support.arc_release(unshaped)
	for &feature in self.features {
		if len(feature.geometry.rings) == 0 {
			continue
		}

		formatted_text := (&feature.formatted_text.?) or_continue
		if !mln_engine.tagged_string_has_font_sections(formatted_text) ||
		   mln_engine.tagged_string_is_shaped(formatted_text) {
			continue
		}

		horizontal := make([dynamic]Vertical_Runs_Result)
		defer delete(horizontal)
		it := section_runs(formatted_text)
		for range, section in section_runs_next(&it) {
			append(&horizontal, Vertical_Runs_Result{range, section, .Horizontal})
		}
		language := feature.text_language
		shaped := with_shaping(formatted_text, horizontal[:], language, results, unshaped, feature.allocator)
		if feature.vertical_text != nil {
			if upright, ok := feature.vertical_text.([dynamic]bool); ok {
				runs := vertical_runs(formatted_text, upright[:])
				defer delete(runs, context.allocator)
				shaped_vertical := with_shaping(formatted_text, runs, language, results, unshaped, feature.allocator)
				vertical_text_destroy(feature.vertical_text)
				feature.vertical_text^ = shaped_vertical
			}
		}
		mln_engine.tagged_string_destroy(formatted_text)
		feature.formatted_text = shaped
	}

	self.has_font_text = false
}

// Prepares the symbols once their glyphs and images are available. Expressions
// read the features of `source_layer`, the tile's. The error lives in temp
// memory.
@(private)
symbol_layout_prepare_symbols :: proc(
	self: ^Symbol_Layout,
	source_layer: ^mln_engine.Tile_Layer,
	glyphs: ^mln_engine.Glyph_Positions,
	icons: ^mln_engine.Image_Positions,
) -> mln_style.Error {
	ONE_EM :: mln_engine.ONE_EM
	// `text` shaped with `options` for one writing mode, anchor and
	// justification.
	apply_shaping :: proc(
		text: ^mln_engine.Tagged_String,
		options: mln_engine.Shaping_Options,
		writing_mode: mln_style.Text_Writing_Mode_Type,
		anchor: mln_style.Symbol_Anchor_Type,
		justify: mln_style.Text_Justify_Type,
		glyphs: ^mln_engine.Glyph_Positions,
		icons: ^mln_engine.Image_Positions,
	) -> mln_engine.Shaping {
		options := options
		options.writing_mode = writing_mode
		options.anchor = anchor
		options.justify = justify
		return mln_engine.shape_text(text, &options, glyphs, icons)
	}
	// The text that a vertical layout of `feature` shapes: its own once font
	// faces shaped it, else `formatted_text`.
	text_to_verticalize :: proc(
		feature: ^Symbol_Feature,
		formatted_text: ^mln_engine.Tagged_String,
	) -> ^mln_engine.Tagged_String {
		if feature.vertical_text != nil {
			if vertical_text, ok := &feature.vertical_text.(mln_engine.Tagged_String); ok {
				return vertical_text
			}
		}
		return formatted_text
	}

	layout := &self.layout.symbol_layout_properties
	is_point_placement := mln_style.evaluated_uniform(&layout.symbol_placement) == .Point
	text_along_line := mln_style.evaluated_uniform(&layout.text_rotation_alignment) != .Viewport && !is_point_placement

	for &layout_feature, feature_index in self.features {
		if len(layout_feature.geometry.rings) == 0 {
			continue
		}
		// Reading a feature takes temp memory: given back after each, but for
		// an error, which lives there.
		temp: runtime.Arena_Temp
		if self.allocator != context.temp_allocator {
			temp = runtime.default_temp_allocator_temp_begin()
		}
		tile_feature, feature_err := mln_engine.tile_layer_feature(source_layer, layout_feature.index)
		if feature_err != nil {
			if temp.arena != nil {
				runtime.arena_temp_ignore(temp)
			}
			return mln_engine.error_from_tile_error(feature_err)
		}
		defer runtime.default_temp_allocator_temp_end(temp)
		defer mln_engine.tile_data_feature_destroy(&tile_feature)
		feature := &tile_feature.geometry_tile_feature

		shaped_text_orientations: Shaped_Text_Orientations
		shaped_icon: Maybe(mln_engine.Positioned_Icon)
		text_offset: [2]f32
		icon_offset: [2]f32
		variable_anchors: Maybe(mln_style.Variable_Anchor_Offset_Collection)
		// The contexts a zoom level up, which sizes evaluate in, and at the
		// layout's zoom.
		next_zoom := feature_context(self.zoom + 1.0, feature, &self.canonical_id, &self.world)
		cx := feature_context(self.zoom, feature, &self.canonical_id, &self.world)
		bucket_size, layout_size := layout_feature.text_sizes[0], layout_feature.text_sizes[1]
		layout_icon_size := evaluate_size(
			&self.icon_size,
			&next_zoom,
			mln_style.SYMBOL_LAYOUT_PROPERTIES_DEFAULT_ICON_SIZE,
		)
		shaping_text_size := layout_size if layout_size > 0.0 else bucket_size
		shaping_bucket_text_size := bucket_size if bucket_size > 0.0 else shaping_text_size

		if formatted_text, ok := &layout_feature.formatted_text.?; ok && shaping_text_size > 0.0 {
			line_height := mln_style.evaluated_uniform(&layout.text_line_height) * ONE_EM
			spacing: f32
			if mln_style.allows_letter_spacing(mln_engine.tagged_string_logical_text(formatted_text)) {
				spacing = mln_style.evaluated_evaluate(&layout.text_letter_spacing, &cx) * ONE_EM
			}
			// A label along a line stays on one line.
			max_width := math.INF_F32
			if is_point_placement {
				max_width = mln_style.evaluated_evaluate(&layout.text_max_width, &cx) * ONE_EM
			}

			variable_anchors = symbol_layout_text_variable_anchor_offset(self, feature)
			text_anchor := mln_style.evaluated_evaluate(&layout.text_anchor, &cx)
			variable_anchor_offsets, has_variable_anchors := &variable_anchors.?
			has_variable_anchors &&= !mln_style.variable_anchor_offset_collection_is_empty(variable_anchor_offsets)
			if !has_variable_anchors {
				// Layers with variable anchors use the
				// `text-radial-offset` property and the [x, y] offset
				// vector is calculated at placement time instead of
				// layout time
				radial_offset := mln_style.evaluated_evaluate(&layout.text_radial_offset, &cx)
				if radial_offset > 0.0 {
					// The style spec says don't use `text-offset` and
					// `text-radial-offset` together but doesn't actually
					// specify what happens if you use both. We go with
					// the radial offset.
					text_offset = evaluate_radial_offset(text_anchor, radial_offset * ONE_EM)
				} else {
					text_offset = mln_style.evaluated_evaluate(&layout.text_offset, &cx) * ONE_EM
				}
			}
			text_justify := mln_style.Text_Justify_Type.Center
			if !text_along_line {
				text_justify = mln_style.evaluated_evaluate(&layout.text_justify, &cx)
			}

			options := mln_engine.Shaping_Options {
				max_width                = max_width,
				line_height              = line_height,
				spacing                  = spacing,
				offset                   = text_offset,
				allow_vertical_placement = self.allow_vertical_placement,
				text_size                = shaping_text_size,
				text_size_at_bucket_zoom = shaping_bucket_text_size,
			}

			// If this layer uses text-variable-anchor, generate shapings
			// for all justification possibilities.
			if !text_along_line && has_variable_anchors {
				justifications := make([dynamic]mln_style.Text_Justify_Type)
				defer delete(justifications)
				if text_justify == .Auto {
					for anchor_offset in mln_style.variable_anchor_offset_collection_into_iter(variable_anchor_offsets) {
						append(&justifications, mln_engine.anchor_justification(anchor_offset.anchor_type))
					}
				} else {
					append(&justifications, text_justify)
				}
				for justify in justifications {
					justification := justification_of(justify) or_continue
					if !mln_engine.shaping_is_empty(&shaped_text_orientations.horizontal[int(justification)]) {
						continue
					}
					// If using text-variable-anchor for the layer, we use
					// a center anchor for all shapings and apply the
					// offsets for the anchor in the placement step.
					shaping := apply_shaping(
						formatted_text,
						options,
						.Horizontal,
						.Center,
						text_justify_type_from_justification(justification),
						glyphs,
						icons,
					)
					if mln_engine.shaping_is_empty(&shaping) {
						mln_engine.shaping_destroy(&shaping)
						continue
					}
					single := len(shaping.lines) == 1
					held := &shaped_text_orientations.horizontal[int(justification)]
					mln_engine.shaping_destroy(held)
					held^ = shaping
					if single {
						shaped_text_orientations.single_line = true
						break
					}
				}
			} else {
				if text_justify == .Auto {
					text_justify = mln_engine.anchor_justification(text_anchor)
				}

				// Horizontal point or line label.
				shaping := apply_shaping(
					formatted_text,
					options,
					.Horizontal,
					text_anchor,
					text_justify,
					glyphs,
					icons,
				)
				if mln_engine.shaping_is_empty(&shaping) {
					mln_engine.shaping_destroy(&shaping)
				} else {
					shaped_text_orientations.horizontal[int(Justification.Right)] = shaping
				}

				// Verticalized line label.
				if text_along_line && mln_engine.tagged_string_allows_vertical_writing_mode(formatted_text) {
					vertical_text := text_to_verticalize(&layout_feature, formatted_text)
					mln_engine.tagged_string_verticalize_punctuation(vertical_text)
					shaped_text_orientations.vertical = apply_shaping(
						vertical_text,
						options,
						.Vertical,
						text_anchor,
						text_justify,
						glyphs,
						icons,
					)
				}
			}

			// Vertical point label shaping where the layer allows vertical
			// placement. Vertical POI label placement targets vertical
			// scripts, so Left justification is used.
			if self.allow_vertical_placement && mln_engine.tagged_string_allows_vertical_writing_mode(formatted_text) {
				vertical_text := text_to_verticalize(&layout_feature, formatted_text)
				mln_engine.tagged_string_verticalize_punctuation(vertical_text)
				mln_engine.shaping_destroy(&shaped_text_orientations.vertical)
				shaped_text_orientations.vertical = apply_shaping(
					vertical_text,
					options,
					.Vertical,
					text_anchor,
					.Left,
					glyphs,
					icons,
				)
			}
		}

		if icon, ok := &layout_feature.icon.?; ok {
			if image, found := &icons[icon.image_id]; found {
				icon_offset = mln_style.evaluated_evaluate(&layout.icon_offset, &cx)
				shaped_icon = mln_engine.positioned_icon_make(
					image,
					icon_offset,
					mln_style.evaluated_evaluate(&layout.icon_anchor, &cx),
				)
				if image.pixel_ratio != self.pixel_ratio ||
				   mln_style.evaluated_constant_or(&layout.icon_rotate, 1.0) != 0.0 {
					self.icons_need_linear = true
				}
			}
		}

		shaped := Shaped_Feature {
			text             = shaped_text_orientations,
			icon             = shaped_icon,
			text_offset      = text_offset,
			icon_offset      = icon_offset,
			variable_anchors = variable_anchors,
			text_size        = shaping_text_size,
			icon_size        = layout_icon_size,
		}
		text := shaped_text_orientations_any_horizontal(&shaped.text)
		self.text_images = max(self.text_images, shaped.text.vertical.images)
		if text != nil {
			self.text_images = max(self.text_images, text.images)
		}
		if text != nil || shaped.icon != nil {
			symbol_layout_add_feature(self, feature_index, &layout_feature, feature, shaped, icons)
		} else {
			shaped_feature_destroy(&shaped)
		}
	}

	mln_style.sorted_map_clear(&self.compare_text)
	return nil
}

// The runs of `text` in one section each, by character range:
// `it := section_runs(text); for range, section in section_runs_next(&it)`.
@(private = "file", require_results)
section_runs :: proc(text: ^mln_engine.Tagged_String) -> Section_Runs_Iter {
	return {styles = text.styled_text.styles[:]}
}

// The cursor that `section_runs` returns.
@(private = "file")
Section_Runs_Iter :: struct {
	styles: []mln_engine.Section_Index, // Borrowed: valid until the text changes.
	// The character that starts the next run.
	start:  int,
}

@(private = "file")
section_runs_next :: proc(
	it: ^Section_Runs_Iter,
) -> (
	range: support.Range(int),
	section: mln_engine.Section_Index,
	ok: bool,
) {
	start := it.start
	if start >= len(it.styles) {
		return
	}
	section = it.styles[start]
	end := start + 1
	for end < len(it.styles) && it.styles[end] == section {
		end += 1
	}
	it.start = end
	return {start, end}, section, true
}

// The runs of `text`, before font faces or device fonts shape it, laid out
// vertically: its sections, with shaped sections split where `upright`, which
// says which characters stand upright, changes.
//
// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
vertical_runs :: proc(
	text: ^mln_engine.Tagged_String,
	upright: []bool,
	allocator := context.allocator,
) -> []Vertical_Runs_Result {
	runs := make([dynamic]Vertical_Runs_Result, allocator)
	it := section_runs(text)
	for range, section_index in section_runs_next(&it) {
		options := mln_engine.section_options(&text.sections[:][section_index])
		splits := options != nil && options.font != mln_engine.Glyph_Font_Font_PBF
		for i in range.start ..< range.end {
			orientation := mln_engine.Text_Orientation.Horizontal
			if splits && i < len(upright) && upright[i] {
				orientation = .Upright
			}
			if n := len(runs);
			   n > 0 &&
			   runs[n - 1].section_index == section_index &&
			   runs[n - 1].orientation == orientation &&
			   runs[n - 1].range.end == i {
				runs[n - 1].range.end = i + 1
			} else {
				append(&runs, Vertical_Runs_Result{{i, i + 1}, section_index, orientation})
			}
		}
	}
	return runs[:]
}

// A run that `vertical_runs` returns and `with_shaping` takes: a range of
// characters of one section, and the orientation they are laid out in.
@(private)
Vertical_Runs_Result :: struct {
	range:         support.Range(int),
	section_index: mln_engine.Section_Index,
	orientation:   mln_engine.Text_Orientation,
}

// `text` with its font sections' runs replaced by their shaping in
// `results`: each of `runs`, a range of characters of one section, shaped
// in its orientation and in `language`, nil for the map's. A run that `results` lacks takes `unshaped`, which is
// borrowed: a section takes a reference of its own.
//
// Returns memory from `allocator`; free it with
// `mln_engine.tagged_string_destroy`.
@(private = "file", require_results)
with_shaping :: proc(
	text: ^mln_engine.Tagged_String,
	runs: []Vertical_Runs_Result,
	language: Maybe(string),
	results: ^mln_engine.Shape_Results,
	unshaped: ^mln_engine.Shaped_Text,
	allocator := context.allocator,
) -> mln_engine.Tagged_String {
	shaped_string := mln_engine.tagged_string_default(allocator)
	for run in runs {
		range, section_index, orientation := run.range, run.section_index, run.orientation
		sub_string := text.styled_text.text[:][range.start:range.end]
		section: ^mln_engine.Section_Options
		switch &s in text.sections[:][section_index] {
		case mln_engine.Section_Image:
			mln_engine.tagged_string_add_image_section(&shaped_string, s.id, s.vertical_align)
			continue
		case mln_engine.Section_Options:
			section = &s
		case mln_engine.Section_Shaped:
			section = &s.options
		}
		options := mln_engine.section_options_clone(section, allocator)
		if section.font == mln_engine.Glyph_Font_Font_PBF {
			mln_engine.tagged_string_add_text_section(&shaped_string, sub_string, options)
			continue
		}
		shaped := shaping_of(results, section, orientation, language, sub_string) or_else unshaped
		switch orientation {
		case .Horizontal:
			mln_engine.tagged_string_add_shaped_section(
				&shaped_string,
				shaped,
				mln_engine.starts_right_to_left(sub_string),
				range,
				options,
			)
		case .Upright:
			mln_engine.tagged_string_add_upright_section(&shaped_string, shaped, range, options)
		}
	}
	mln_engine.tagged_string_set_unshaped_text(
		&shaped_string,
		slice.clone_to_dynamic(text.styled_text.text[:], allocator),
	)
	return shaped_string
}

// The shaping of `text`, of a section `section`, in `orientation` and
// `language`; `ok` is false for none. Borrowed: valid while `results` lives.
@(private = "file", require_results)
shaping_of :: proc(
	results: ^mln_engine.Shape_Results,
	section: ^mln_engine.Section_Options,
	orientation: mln_engine.Text_Orientation,
	language: Maybe(string),
	text: []rune,
) -> (
	shaped: ^mln_engine.Shaped_Text,
	ok: bool,
) {
	types := mln_style.sorted_map_get(results, section.font_stack) or_return
	texts := mln_style.sorted_map_get(
		types,
		mln_engine.Shape_Requests_Key{section.font, orientation, language},
	) or_return
	key := slice.clone_to_dynamic(text)
	defer delete(key)
	held := mln_style.sorted_map_get(texts, key) or_return
	return held^, true
}
