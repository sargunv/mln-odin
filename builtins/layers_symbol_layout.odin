package mln_builtins

import "base:runtime"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// The layout keeps `Symbol_Feature`s (see layers_symbol_feature.odin), not the
// tile's layer, so it can wait for glyphs and images across worker messages.

// How a cut tile's ancestor's units map to the tile's.
@(private)
Cut_Transform :: struct {
	// The tile's units in one of the ancestor's.
	scale:  f64,
	// Where the ancestor's origin is in the tile's units.
	origin: [2]f64,
}

// `point`, in the ancestor's units, in the tile's.
@(private, require_results)
cut_transform_to_cut :: proc(self: Cut_Transform, point: [2]f32) -> [2]f32 {
	return ([2]f32)(([2]f64)(point) * self.scale + self.origin)
}

// The ancestor's features within a tile of the cut tile, not in it, whose
// first lines connect, end to end, to a first line of one in it (matching
// `include_index`, which gets `data`): those whose lines may merge with its
// features'. In the ancestor's order: `it := joinable(uncut, len,
// include_index, data); for feature in joinable_next(&it)`.
//
// The cursor holds memory from `allocator`, temp memory by default, and has no
// destroy.
@(private, require_results)
joinable :: proc(
	uncut: mln_engine.Uncut,
	len_: int,
	include_index: proc(index: int, data: $D) -> bool,
	data: D,
	allocator := context.temp_allocator,
) -> Joinable_Iter {
	Pending :: struct {
		index: int,
		ends:  [2][2]i16,
	}

	connected := make(map[[2]i16]struct{})
	defer delete(connected)
	for i in 0 ..< len_ {
		if !include_index(i, data) {
			continue
		}
		for end in mln_engine.uncut_first_ring_ends(uncut, i) or_continue {
			connected[end] = {}
		}
	}
	reach :: i64(mln_style.EXTENT)
	pending := make([dynamic]Pending)
	defer delete(pending)
	nearby := mln_engine.uncut_nearby(uncut, reach)
	for i := 0;; i += 1 {
		feature := mln_engine.uncut_nearby_next(&nearby) or_break
		append(&pending, Pending{i, mln_engine.ancestor_feature_first_ring_ends(feature) or_continue})
	}
	joining := make(map[int]struct{}, allocator)
	for {
		found := len(joining)
		kept := 0
		for feature in pending {
			if feature.ends[0] not_in connected && feature.ends[1] not_in connected {
				pending[kept] = feature
				kept += 1
				continue
			}
			connected[feature.ends[0]] = {}
			connected[feature.ends[1]] = {}
			joining[feature.index] = {}
		}
		resize(&pending, kept)
		if len(joining) == found {
			break
		}
	}
	return {nearby = mln_engine.uncut_nearby(uncut, reach), joining = joining}
}

// The cursor that `joinable` returns.
@(private)
Joinable_Iter :: struct {
	nearby:  mln_engine.Uncut_Nearby_Iter,
	// The index of the next feature of `nearby`.
	index:   int,
	// The indexes among `nearby`'s of the features that join.
	joining: map[int]struct{},
}

// The next feature, which borrows the tile's layer.
@(private)
joinable_next :: proc(it: ^Joinable_Iter) -> (feature: mln_engine.Ancestor_Feature, ok: bool) {
	for candidate in mln_engine.uncut_nearby_next(&it.nearby) {
		index := it.index
		it.index += 1
		if index in it.joining {
			return candidate, true
		}
	}
	return {}, false
}

// Whether `text-field` is set: a constant that is not empty, or an
// expression.
@(private = "file", require_results)
has_text_field :: proc(layout: ^mln_style.Symbol_Layout_Properties(.Possibly_Evaluated)) -> bool {
	constant, ok := &layout.text_field.(mln_style.Formatted)
	return !ok || !mln_style.formatted_is_empty(constant)
}

@(private = "file", require_results)
has_text_font :: proc(layout: ^mln_style.Symbol_Layout_Properties(.Possibly_Evaluated)) -> bool {
	constant, ok := layout.text_font.([dynamic]string)
	return !ok || len(constant) != 0
}

@(private = "file", require_results)
has_icon_image :: proc(layout: ^mln_style.Symbol_Layout_Properties(.Possibly_Evaluated)) -> bool {
	constant, ok := &layout.icon_image.(mln_style.Expression_Image)
	return !ok || !mln_style.expression_image_is_empty(constant)
}

// The layout properties of the leader at the tile's zoom, with the text's
// `auto` alignments resolved.
//
// Takes ownership of the reference `global_state`, which may be nil. Returns
// memory from `allocator`; free it with
// `mln_style.symbol_layout_properties_destroy`.
@(private = "file", require_results)
create_layout :: proc(
	unevaluated: ^mln_style.Symbol_Layout_Properties(.Unevaluated),
	zoom: f64,
	canonical: mln_style.Canonical_Tile_ID,
	global_state: ^mln_style.Shared_Global_State_Map,
	allocator := context.allocator,
) -> mln_style.Symbol_Layout_Properties(.Possibly_Evaluated) {
	// The evaluated properties take `context.allocator`.
	context.allocator = allocator
	evaluation_parameters := mln_style.property_evaluation_parameters_make(zoom)
	defer mln_style.property_evaluation_parameters_destroy(&evaluation_parameters)
	evaluation_parameters.global_state = global_state
	evaluation_parameters.canonical = canonical
	layout := mln_style.symbol_layout_properties_evaluate(unevaluated, &evaluation_parameters)

	// Each icon resolves its own `icon-rotation-alignment`, and the
	// `icon-pitch-alignment` that follows it (`label_alignment_icon`).
	placement := mln_style.evaluated_uniform(&layout.symbol_placement)
	if mln_style.evaluated_uniform(&layout.text_rotation_alignment) == .Auto {
		layout.text_rotation_alignment = mln_style.Text_Rotation_Alignment_Type(
			.Viewport if placement == .Point else .Map,
		)
	}

	// If unspecified `text-pitch-alignment` inherits `text-rotation-alignment`,
	// and `viewport-glyph` pitches with the viewport.
	if mln_style.evaluated_uniform(&layout.text_pitch_alignment) == .Auto {
		rotation := mln_style.evaluated_uniform(&layout.text_rotation_alignment)
		layout.text_pitch_alignment = mln_style.Alignment_Type(.Map if rotation == .Map else .Viewport)
	}

	return layout
}

// The context to evaluate `feature`'s layout at `zoom` in, in the tile
// `canonical` of the world square of `world`. Borrows its arguments.
@(private, require_results)
feature_context :: proc(
	zoom: f64,
	feature: ^mln_style.Geometry_Tile_Feature,
	canonical: ^mln_style.Canonical_Tile_ID,
	world: ^mln_style.World_Mapping,
) -> mln_style.Evaluation_Context {
	return {zoom = zoom, feature = feature, canonical = canonical, world = world}
}

@(private, require_results)
evaluate_size :: proc(
	value: ^mln_style.Property_Value(f32),
	context_: ^mln_style.Evaluation_Context,
	default: f32,
) -> f32 {
	switch &v in value {
	case mln_style.Property_Value_Undefined:
	case f32:
		return v
	case mln_style.Property_Expression(f32):
		return mln_style.property_expression_evaluate(&v, context_, default)
	}
	return default
}

// The layout of a symbol layer group's features in one tile.
//
// It lives across worker messages while it waits for glyphs and images. Free
// one that isn't built with `symbol_layout_destroy`. Crosses threads.
@(private)
Symbol_Layout :: struct {
	// Owned, with its ids; each value Strong.
	layer_paint_properties:      mln_style.Sorted_Map(string, ^mln_engine.Evaluated_Layer(mln_style.Symbol)),
	// Shared by the bucket and the query records of its placed symbols.
	bucket_leader_id:            ^support.Shared_String, // Strong.

	// The anchors of the labels added along lines, by their text.
	compare_text:                mln_style.Sorted_Map(string, [dynamic]Anchor), // Owned.

	// The source layer's name, shared like `bucket_leader_id`.
	source_layer_name:           ^support.Shared_String, // Strong.
	// The leader's filter, where it reads the camera: placement evaluates what
	// layout doesn't of it. Else nil.
	camera_filter:               ^Camera_Filter, // Owned.
	overscaling:                 f32,
	zoom:                        f64,
	canonical_id:                mln_style.Canonical_Tile_ID,
	// The mapping of the map's world square, which the tile divides.
	world:                       mln_style.World_Mapping, // Owned.
	mode:                        mln_engine.Map_Mode,
	pixel_ratio:                 f32,
	tile_pixel_ratio:            f32,
	icons_need_linear:           bool,
	sort_features_by_y:          bool,
	sort_features_by_key:        bool,
	allow_vertical_placement:    bool,
	text_images:                 mln_engine.Text_Images,
	placement_modes:             [dynamic]mln_style.Text_Writing_Mode_Type, // Owned.
	text_size:                   mln_style.Property_Value(f32), // Owned.
	icon_size:                   mln_style.Property_Value(f32), // Owned.
	text_radial_offset:          mln_style.Property_Value(f32), // Owned.
	text_variable_anchor_offset: mln_style.Property_Value(mln_style.Variable_Anchor_Offset_Collection), // Owned.
	layout:                      ^Shared_Symbol_Layout_Properties, // Strong.
	features:                    [dynamic]Symbol_Feature, // Owned.

	// For a tile cut from an ancestor, how the ancestor's units map to the
	// tile's: the features it lays labels out along whole are in the
	// ancestor's.
	cut:                         Maybe(Cut_Transform),

	// Whether a feature has text that font files shape, which
	// `symbol_layout_finalize_symbols` takes the shaping of.
	has_font_text:               bool,

	// What the layout, the camera filter's box and the property values are from.
	allocator:                   runtime.Allocator,
}

@(private)
symbol_layout_destroy :: proc(self: ^Symbol_Layout) {
	mln_style.sorted_map_destroy(&self.layer_paint_properties)
	support.arc_release(self.bucket_leader_id)
	mln_style.sorted_map_destroy(&self.compare_text)
	support.arc_release(self.source_layer_name)
	if self.camera_filter != nil {
		camera_filter_destroy(self.camera_filter)
		free(self.camera_filter, self.allocator)
	}
	mln_style.world_mapping_destroy(&self.world)
	delete(self.placement_modes)
	mln_style.property_value_destroy(&self.text_size, self.allocator)
	mln_style.property_value_destroy(&self.icon_size, self.allocator)
	mln_style.property_value_destroy(&self.text_radial_offset, self.allocator)
	mln_style.property_value_destroy(&self.text_variable_anchor_offset, self.allocator)
	support.arc_release(self.layout)
	symbol_features_destroy(&self.features)
	self^ = {}
}

@(private = "file")
symbol_features_destroy :: proc(features: ^[dynamic]Symbol_Feature) {
	support.destroy_all(features[:], symbol_feature_destroy)
	delete(features^)
	features^ = {}
}

// What the loop of `symbol_layout_lay_out` over the features reads and changes.
// Stack-built; never stored.
@(private = "file")
Feature_Loop :: struct {
	self:              ^Symbol_Layout, // Borrowed: valid while the layout is made, as every pointer here is.
	cx:                ^mln_engine.Layout_Cx(mln_style.Symbol), // Borrowed: valid while the layout is made.
	has_text:          bool,
	has_icon:          bool,
	// The coverage of the style's font faces, for the expressions; zero for
	// none.
	font_faces:        mln_style.Font_Coverage, // Borrowed: valid while the layout is made.
	// The text sizes of every feature, or nil where a feature has its own.
	text_sizes:        Maybe([2]f32),
	// The icon sizes, likewise.
	icon_sizes:        Maybe([2]f32),
	glyph_type_tables: ^Glyph_Type_Tables, // Borrowed: valid while the layout is made.
	// The palette entries that the layer or its sections color.
	channels:          [mln_style.MAX_PALETTE_COLORS]Palette_Channel,
	// The features that only join the lines of those in the tile.
	joining:           ^[dynamic]Symbol_Feature, // Borrowed: valid while the layout is made.
}

// A palette entry whose coverage is baked into the atlas. Its evaluated color
// and the transitions stay in the layer's paint rows.
@(private = "file")
Palette_Channel :: struct {
	// As in `mln_engine.Palette_Indices`; 0 for an unused one.
	entry:       u16,
	// The key of the section colors that the entry needs, where the layer has no
	// color of its own for it; else empty.
	section_key: string, // Borrowed: valid while the layout is made.
}

// The channels of the palette entries of `layer`, in the order of its paint's
// keys. Borrows `layer`.
@(private = "file", require_results)
palette_channels_of :: proc(
	layer: ^mln_engine.Evaluated_Layer(mln_style.Symbol),
) -> (
	channels: [mln_style.MAX_PALETTE_COLORS]Palette_Channel,
) {
	layer_colors := &layer.style.paint.text_override_colors.value
	keys := mln_style.sorted_map_keys(&layer.paint.text_override_colors.entries)
	for &channel, i in channels {
		key := slice.get(keys, i) or_break
		if index, ok := strconv.parse_uint(key, 10); ok && index < uint(max(u16)) {
			channel.entry = u16(index) + 1
		}
		if mln_style.property_map_value_get(layer_colors, key) == nil {
			channel.section_key = key
		}
	}
	return channels
}

// The palette entries that `section`'s color glyphs are drawn with the coverage
// of.
@(private = "file", require_results)
palette_of_section :: proc(
	channels: ^[mln_style.MAX_PALETTE_COLORS]Palette_Channel,
	section: ^mln_style.Formatted_Section,
) -> (
	palette: mln_engine.Palette_Indices,
) {
	each: for channel, i in channels {
		if channel.section_key == "" {
			palette.channels[i] = channel.entry
			continue
		}
		for color in section.override_colors {
			if color.key == channel.section_key {
				palette.channels[i] = channel.entry
				continue each
			}
		}
	}
	return palette
}

// The sizes that `property` gives `feature`, or any for nil, at the tile's zoom
// and one zoom higher, or only the latter, twice, without `both_zooms`.
@(private = "file", require_results)
symbol_layout_sizes :: proc(
	self: ^Symbol_Layout,
	property: ^mln_style.Property_Value(f32),
	default: f32,
	both_zooms: bool,
	feature: ^mln_style.Geometry_Tile_Feature,
) -> [2]f32 {
	above := feature_context(self.zoom + 1.0, feature, &self.canonical_id, &self.world)
	next := evaluate_size(property, &above, default)
	expression := mln_style.property_value_as_expression(property)
	if !both_zooms || expression == nil || expression.base.is_zoom_constant {
		return next
	}
	at := feature_context(self.zoom, feature, &self.canonical_id, &self.world)
	return {evaluate_size(property, &at, default), next}
}

@(private = "file", require_results)
symbol_layout_text_sizes :: proc(self: ^Symbol_Layout, feature: ^mln_style.Geometry_Tile_Feature) -> [2]f32 {
	default := mln_style.SYMBOL_LAYOUT_PROPERTIES_DEFAULT_TEXT_SIZE
	return symbol_layout_sizes(self, &self.text_size, default, true, feature)
}

// The icon sizes, of which only a sprite provider's images use that at the tile's
// zoom.
@(private = "file", require_results)
symbol_layout_icon_sizes :: proc(
	self: ^Symbol_Layout,
	has_sprite_providers: bool,
	feature: ^mln_style.Geometry_Tile_Feature,
) -> [2]f32 {
	default := mln_style.SYMBOL_LAYOUT_PROPERTIES_DEFAULT_ICON_SIZE
	return symbol_layout_sizes(self, &self.icon_size, default, has_sprite_providers, feature)
}

// The body of the loop of `symbol_layout_lay_out` over the features: evaluates
// the text and the icon of `ft`, asks for their glyphs and images, and keeps
// `ft` if it has either. Expressions read `feature`. `joins`: `ft` only joins
// the lines of the features in the tile. Takes ownership of `ft`.
@(private = "file")
feature_loop_add :: proc(
	self: ^Feature_Loop,
	ft: Symbol_Feature,
	feature: ^mln_style.Geometry_Tile_Feature,
	joins: bool,
) {
	ft := ft
	this, cx := self.self, self.cx
	layout := &this.layout.symbol_layout_properties
	ft.text_sizes = self.text_sizes.? or_else symbol_layout_text_sizes(this, feature)
	if self.has_text {
		ft.formatted_text = feature_loop_format(self, &ft, feature)
	}

	if joins {
		if ft.formatted_text != nil {
			append(self.joining, ft)
		} else {
			symbol_feature_destroy(&ft)
		}
		return
	}

	if self.has_icon {
		icon_context := feature_context(this.zoom, feature, &this.canonical_id, &this.world)
		icon_context.available_images = cx.parameters.available_images
		icon_context.unavailable_images = cx.parameters.unavailable_images
		icon := mln_style.evaluated_evaluate(&layout.icon_image, &icon_context, ft.allocator)
		// An empty icon name means no icon, so it is not an image
		// dependency.
		if mln_style.expression_image_is_empty(&icon) {
			mln_style.expression_image_destroy(&icon, ft.allocator)
		} else {
			sizes :=
				self.icon_sizes.? or_else symbol_layout_icon_sizes(
					this,
					mln_engine.layout_cx_has_sprite_providers(cx),
					feature,
				)
			scale := support.max_num(sizes[0], sizes[1]) * this.pixel_ratio
			mln_engine.layout_cx_need_placed_icon(cx, icon.image_id, scale)
			ft.icon = Symbol_Icon{icon.image_id, sizes[1], scale}
		}
	}

	if ft.formatted_text == nil && ft.icon == nil {
		symbol_feature_destroy(&ft)
		return
	}
	if this.sort_features_by_key {
		feature_cx := feature_context(this.zoom, feature, &this.canonical_id, &this.world)
		ft.sort_key = mln_style.evaluated_evaluate(&layout.symbol_sort_key, &feature_cx)
	}
	append(&this.features, ft)
}

// Lays out the text of `ft`: evaluates it for `feature`, asks for its glyphs,
// shapings and images, and sets the language and the vertical text of `ft`. Returns memory from
// the allocator of `ft`; free it with `mln_engine.tagged_string_destroy`.
@(private = "file", require_results)
feature_loop_format :: proc(
	self: ^Feature_Loop,
	ft: ^Symbol_Feature,
	feature: ^mln_style.Geometry_Tile_Feature,
) -> mln_engine.Tagged_String {
	this, cx := self.self, self.cx
	layout := &this.layout.symbol_layout_properties
	feature_cx := feature_context(this.zoom, feature, &this.canonical_id, &this.world)
	text_context := feature_cx
	text_context.available_images = cx.parameters.available_images
	text_context.unavailable_images = cx.parameters.unavailable_images
	text_context.font_faces = self.font_faces
	formatted := mln_style.evaluated_evaluate(&layout.text_field, &text_context, context.temp_allocator)
	text_transform := mln_style.evaluated_evaluate(&layout.text_transform, &feature_cx)
	if language := mln_style.evaluated_evaluate(&layout.text_language, &feature_cx, context.temp_allocator);
	   language != "" {
		ft.text_language = strings.clone(language, ft.allocator)
	}
	base_font_stack := mln_style.evaluated_uniform(&layout.text_font)
	if !mln_style.evaluated_is_constant(&layout.text_font) {
		base_font_stack = mln_style.evaluated_evaluate(&layout.text_font, &feature_cx, context.temp_allocator)
	}

	text_size := support.max_num(ft.text_sizes[0], ft.text_sizes[1])

	formatted_text := mln_engine.tagged_string_default(ft.allocator)
	// Vertical layout reads the runs of a label that stands
	// upright in places, such as digits among CJK, a character
	// at a time: where the layer can lay text out vertically,
	// the device's fonts shape only such a label's complex
	// scripts.
	along_line :=
		mln_style.evaluated_uniform(&layout.text_rotation_alignment) != .Viewport &&
		mln_style.evaluated_uniform(&layout.symbol_placement) != .Point
	may_be_vertical := this.allow_vertical_placement || along_line
	upright := may_be_vertical && formatted_stands_upright(&formatted)

	for &section in formatted.sections {
		vertical_align := section.vertical_align.? or_else .Bottom
		if image, ok := &section.image.?; ok {
			// An empty image name means no image, so it is not an image
			// dependency.
			if !mln_style.expression_image_is_empty(image) {
				// An inline image starts at its own size at the tile's zoom. Only the
				// change of the text's size scales it while the map zooms.
				scale := text_size / ft.text_sizes[0] if ft.text_sizes[0] > 0.0 else 1.0
				mln_engine.layout_cx_need_placed_icon(cx, image.image_id, scale * this.pixel_ratio)
			}
			mln_engine.tagged_string_add_image_section(&formatted_text, image.image_id, vertical_align)
			continue
		}
		text := section.text
		switch text_transform {
		case .Uppercase:
			text = support.string_to_uppercase(section.text, context.temp_allocator)
		case .Lowercase:
			text = support.string_to_lowercase(section.text, context.temp_allocator)
		case .None:
		}

		// Only the sections that draw from glyph PBFs take their
		// Arabic presentation forms. A font file needs the
		// letters themselves, to apply its own joining rules.
		chars := utf8.string_to_runes(text, context.temp_allocator)
		section_font_stack, has_font_stack := &section.font_stack.?
		if !has_font_stack {
			section_font_stack = &base_font_stack
		}
		section_scale := section.font_scale.? or_else 1.0
		color_scale := mln_engine.color_scale_bucket(text_size * f32(section_scale) * this.pixel_ratio)
		if self.glyph_type_tables.faces == nil {
			// Without font faces, glyph PBFs draw every character.
			if len(chars) != 0 {
				feature_loop_add_run(
					self,
					&formatted_text,
					&section,
					section_font_stack,
					chars,
					mln_engine.Glyph_Font_Font_PBF,
					ft.text_language,
					color_scale,
					upright,
					true,
				)
			}
			continue
		}
		glyph_types := glyph_type_tables_get(self.glyph_type_tables, section_font_stack[:])
		char_types := glyph_type_table_assign(glyph_types, chars, upright)
		// Where the run of characters of one type starts.
		start := 0
		for char_type, i in char_types {
			if char_type != char_types[start] {
				feature_loop_add_run(
					self,
					&formatted_text,
					&section,
					section_font_stack,
					chars[start:i],
					char_types[start],
					ft.text_language,
					color_scale,
					upright,
					false,
				)
				start = i
			}
		}
		if start < len(chars) {
			feature_loop_add_run(
				self,
				&formatted_text,
				&section,
				section_font_stack,
				chars[start:],
				char_types[start],
				ft.text_language,
				color_scale,
				upright,
				true,
			)
		}
	}

	// A label that font faces shape and that may be laid out
	// vertically also shapes its font sections' runs for that
	// layout: the runs that stand upright top to bottom.
	if upright && mln_engine.tagged_string_has_font_sections(&formatted_text) {
		upright_ := mln_engine.upright_characters(
			formatted_text.styled_text.text[:],
			this.allow_vertical_placement,
			proc(i: int, text: ^mln_engine.Tagged_String) -> bool {
				section := text.styled_text.styles[i]
				_, is_image := text.sections[:][section].(mln_engine.Section_Image)
				return !is_image
			},
			&formatted_text,
			ft.allocator,
		)
		runs := vertical_runs(&formatted_text, upright_[:])
		defer delete(runs, context.allocator)
		for run in runs {
			section := mln_engine.section_options(&formatted_text.sections[:][run.section_index])
			if section != nil && section.font != mln_engine.Glyph_Font_Font_PBF {
				mln_engine.glyph_dependencies_record_shape(
					cx.parameters.glyph_dependencies,
					&section.font_stack,
					{section.font, run.orientation, ft.text_language},
					formatted_text.styled_text.text[:][run.range.start:run.range.end],
					{section.palette, section.color_scale},
				)
			}
		}
		ft.vertical_text = new_clone(Vertical_Text(upright_), ft.allocator)
	}
	return formatted_text
}

// Adds `run`, characters of `section` that `font` draws, to `formatted_text`,
// and asks for their glyphs in `language`, with those that vertical text takes
// if `upright`, or for their shaping if a font face draws them.
@(private = "file")
feature_loop_add_run :: proc(
	self: ^Feature_Loop,
	formatted_text: ^mln_engine.Tagged_String,
	section: ^mln_style.Formatted_Section,
	font_stack: ^mln_engine.Font_Stack,
	run: []rune,
	font: mln_engine.Glyph_Font,
	language: Maybe(string),
	color_scale: u8,
	upright: bool,
	key_section: bool,
) {
	run := run
	if font == mln_engine.Glyph_Font_Font_PBF {
		run = mln_engine.shape_arabic(run)
	}
	options := mln_engine.section_options_make(
		f32(section.font_scale.? or_else 1.0),
		mln_engine.font_stack_clone(font_stack, formatted_text.allocator),
		font,
		section.text_color,
	)
	palette := palette_of_section(&self.channels, section)
	mln_engine.section_options_set_palette(&options, palette, section.override_colors)
	options.key_section = key_section
	options.vertical_align = section.vertical_align.? or_else .Bottom
	options.color_scale = color_scale
	dependencies := self.cx.parameters.glyph_dependencies
	if font == mln_engine.Glyph_Font_Font_PBF {
		// Glyph PBFs have no glyphs beyond the BMP.
		ids := make([dynamic]mln_engine.Glyph_ID, 0, len(run), context.temp_allocator)
		for c in run {
			if id, ok := mln_engine.glyph_id_from_char(c); ok {
				append(&ids, id)
			}
			if upright {
				punctuation := mln_style.verticalize_punctuation(c) or_continue
				if id, ok := mln_engine.glyph_id_from_char(punctuation); ok {
					append(&ids, id)
				}
			}
		}
		mln_engine.glyph_dependencies_record_section_glyphs(dependencies, &options, language, ids[:])
	} else {
		self.self.has_font_text = true
		// Glyph 0 stands for the font file. Device fonts are chosen later for
		// each cluster.
		if font != mln_engine.GLYPH_FONT_SYSTEM {
			file := [1]mln_engine.Glyph_ID{{code = 0, font = font}}
			mln_engine.glyph_dependencies_record_pbf_glyphs(dependencies, font_stack, 0, file[:])
		}
		mln_engine.glyph_dependencies_record_shape(
			dependencies,
			font_stack,
			{font, .Horizontal, language},
			run,
			{palette, color_scale},
		)
	}
	mln_engine.tagged_string_add_text_section(formatted_text, run, options)
}

// Whether a character of `formatted`'s text stands upright in vertical text.
@(private = "file", require_results)
formatted_stands_upright :: proc(formatted: ^mln_style.Formatted) -> bool {
	for section in formatted.sections {
		for c in section.text {
			if mln_style.has_upright_vertical_orientation(c) {
				return true
			}
		}
	}
	return false
}

// Selects the features of `cx`'s group, evaluates their text and
// icons, and asks for their glyphs and images.
//
// The layout's memory is from `context.allocator`; free it with
// `symbol_layout_destroy`. The error lives in temp memory.
@(private = "file")
symbol_layout_lay_out :: proc(
	cx: ^mln_engine.Layout_Cx(mln_style.Symbol),
) -> (
	layout: Symbol_Layout,
	err: mln_style.Error,
) {
	capture :: proc(property_value: ^mln_style.Property_Value($T), global_state: ^mln_style.Shared_Global_State_Map) {
		if expression := mln_style.property_value_as_expression(property_value); expression != nil {
			mln_style.property_expression_base_capture_global_state(&expression.base, support.arc_clone(global_state))
		}
	}

	layers := cx.layers
	tile_id := cx.parameters.bucket_parameters.tile_id
	global_state := cx.parameters.bucket_parameters.global_state
	leader := layers[0].style
	overscaling := f32(mln_engine.overscaled_tile_id_overscale_factor(tile_id))
	zoom := f64(tile_id.overscaled_z)
	tile_size := support.saturating_cast(u32, mln_style.TILE_SIZE_D * f64(overscaling))
	tile_pixel_ratio := f32(mln_style.EXTENT) / f32(tile_size)

	this := Symbol_Layout {
		bucket_leader_id            = support.shared_string_create(leader.id),
		compare_text                = mln_style.sorted_map_make(
			string,
			[dynamic]Anchor,
			proc(text: ^string) {delete(text^)},
			proc(anchors: ^[dynamic]Anchor) {delete(anchors^)},
		),
		source_layer_name           = support.shared_string_create(cx.layers[0].style.source_layer),
		overscaling                 = overscaling,
		zoom                        = zoom,
		canonical_id                = tile_id.canonical,
		world                       = mln_style.world_mapping_clone(&cx.parameters.bucket_parameters.world),
		mode                        = cx.parameters.bucket_parameters.mode,
		pixel_ratio                 = cx.parameters.bucket_parameters.pixel_ratio,
		tile_pixel_ratio            = tile_pixel_ratio,
		placement_modes             = make([dynamic]mln_style.Text_Writing_Mode_Type),
		text_size                   = mln_style.property_value_clone(&leader.layout.text_size),
		icon_size                   = mln_style.property_value_clone(&leader.layout.icon_size),
		text_radial_offset          = mln_style.property_value_clone(&leader.layout.text_radial_offset),
		text_variable_anchor_offset = mln_style.property_value_clone(&leader.layout.text_variable_anchor_offset),
		layout                      = shared_symbol_layout_properties_create(
			create_layout(&leader.layout, zoom, tile_id.canonical, support.arc_clone(global_state)),
		),
		features                    = make([dynamic]Symbol_Feature),
		allocator                   = context.allocator,
	}
	defer if err != nil {
		symbol_layout_destroy(&this)
	}

	// These property values are retained unevaluated; capture the
	// global state so that later evaluations can resolve "global-state"
	// expressions.
	capture(&this.text_size, global_state)
	capture(&this.icon_size, global_state)
	capture(&this.text_radial_offset, global_state)
	capture(&this.text_variable_anchor_offset, global_state)

	if mln_style.filter_reads_camera(&leader.filter) {
		this.camera_filter = new_clone(
			Camera_Filter {
				filter = mln_style.filter_clone(&leader.filter),
				source_layer = support.arc_clone(this.source_layer_name),
				global_state = support.arc_clone(global_state),
			},
		)
	}

	properties := &this.layout.symbol_layout_properties
	has_text := has_text_field(properties) && has_text_font(properties)
	has_icon := has_icon_image(properties)

	if !has_text && !has_icon {
		return this, nil
	}

	has_symbol_sort_key := !mln_style.property_value_is_undefined(&leader.layout.symbol_sort_key)
	symbol_z_order := mln_style.evaluated_uniform(&properties.symbol_z_order)
	this.sort_features_by_key = symbol_z_order != .Viewport_Y && has_symbol_sort_key
	z_order_by_viewport_y := symbol_z_order == .Viewport_Y || (symbol_z_order == .Auto && !this.sort_features_by_key)
	this.sort_features_by_y =
		z_order_by_viewport_y &&
		(text_overlap(properties) != .Never ||
				icon_overlap(properties) != .Never ||
				mln_style.evaluated_uniform(&properties.text_ignore_placement) ||
				mln_style.evaluated_uniform(&properties.icon_ignore_placement))
	placement := mln_style.evaluated_uniform(&properties.symbol_placement)
	if placement == .Point {
		// Remove duplicates and preserve order.
		for placement_mode in mln_style.evaluated_uniform(&properties.text_writing_mode) {
			this.allow_vertical_placement ||= placement_mode == .Vertical
			if !slice.contains(this.placement_modes[:], placement_mode) {
				append(&this.placement_modes, placement_mode)
			}
		}
	}

	geometry_layer := mln_engine.layout_cx_source_layer(cx) or_return
	defer mln_engine.tile_layer_destroy(&geometry_layer)
	font_faces := cx.parameters.font_faces
	font_coverage: mln_style.Font_Coverage
	if font_faces != nil {
		font_coverage = mln_engine.font_faces_font_coverage(&font_faces.font_faces)
	}
	context_ := mln_engine.layout_cx_filter_context(cx)
	context_.font_faces = font_coverage
	selection := mln_engine.layout_cx_select(cx, &geometry_layer, context_)
	defer mln_engine.selection_destroy(&selection)
	glyph_type_tables := glyph_type_tables_make(support.arc_clone(font_faces), cx.parameters.glyph_pbfs)
	defer glyph_type_tables_destroy(&glyph_type_tables)
	uncut, has_uncut := mln_engine.tile_layer_uncut(&geometry_layer)
	if has_uncut {
		this.cut = Cut_Transform {
			scale  = mln_engine.uncut_scale(uncut),
			origin = mln_engine.uncut_to_cut(uncut, {0.0, 0.0}),
		}
	}
	// A feature that only joins the lines of those in the tile: its own
	// lines don't reach it, so it takes none of its symbols.
	joining := make([dynamic]Symbol_Feature)
	defer symbol_features_destroy(&joining)
	text_sizes: Maybe([2]f32)
	text_size := mln_style.property_value_as_expression(&this.text_size)
	if text_size == nil || text_size.base.is_feature_constant {
		text_sizes = symbol_layout_text_sizes(&this, nil)
	}
	icon_sizes: Maybe([2]f32)
	icon_size := mln_style.property_value_as_expression(&this.icon_size)
	if has_icon && (icon_size == nil || icon_size.base.is_feature_constant) {
		icon_sizes = symbol_layout_icon_sizes(&this, mln_engine.layout_cx_has_sprite_providers(cx), nil)
	}
	loop := Feature_Loop {
		self              = &this,
		cx                = cx,
		has_text          = has_text,
		has_icon          = has_icon,
		font_faces        = font_coverage,
		text_sizes        = text_sizes,
		icon_sizes        = icon_sizes,
		glyph_type_tables = &glyph_type_tables,
		channels          = palette_channels_of(layers[0]),
		joining           = &joining,
	}
	candidates := mln_engine.selection_candidates(&selection, mln_engine.tile_layer_len(&geometry_layer))
	for i in mln_engine.candidates_next(&candidates) {
		feature, feature_err := mln_engine.tile_layer_feature(&geometry_layer, i)
		if feature_err != nil {
			return {}, mln_engine.error_from_tile_error(feature_err)
		}
		defer mln_engine.tile_data_feature_destroy(&feature)
		if !mln_engine.selection_selects(&selection, &feature.geometry_tile_feature) {
			continue
		}
		// A feature takes temp memory, as for its text's characters: given back
		// after each, but for an error, which lives there.
		temp: runtime.Arena_Temp
		if context.allocator != context.temp_allocator {
			temp = runtime.default_temp_allocator_temp_begin()
		}
		defer runtime.default_temp_allocator_temp_end(temp)
		feature_type := mln_style.geometry_tile_feature_feature_type(&feature.geometry_tile_feature)
		// A cut tile lays labels out along its unedited lines, and in its
		// unedited polygons, whole: in the ancestor's units. Features
		// edited by a transform stay in the cut tile's units. Expressions
		// still read the tile's feature.
		whole :=
			has_uncut &&
			!mln_engine.tile_layer_is_feature_edited(&geometry_layer, i) &&
			(placement != .Point || feature_type == .Polygon)
		// Lines may merge with others; the bucket reads other geometry when it
		// needs it.
		geometry: mln_style.Tile_Feature_Geometry_Collection
		if placement == .Line {
			if whole {
				geometry = mln_style.tile_feature_geometry_collection_clone(mln_engine.uncut_geometry(uncut, i))
			} else {
				owned, geometry_err := mln_engine.tile_data_feature_owned_geometry(&feature)
				if geometry_err != nil {
					if temp.arena != nil {
						runtime.arena_temp_ignore(temp)
						temp = {}
					}
					return {}, mln_engine.error_from_tile_error(geometry_err)
				}
				geometry = owned
			}
		}
		ft := symbol_feature_make(feature_type, geometry)
		ft.index = i
		ft.in_ancestor_units = whole
		ft.reads_geometry = placement != .Line
		feature_loop_add(&loop, ft, &feature.geometry_tile_feature, false)
	}
	if has_uncut && placement == .Line {
		nearby := joinable(
			uncut,
			mln_engine.tile_layer_len(&geometry_layer),
			proc(index: int, geometry_layer: ^mln_engine.Tile_Layer) -> bool {
				return !mln_engine.tile_layer_is_feature_edited(geometry_layer, index)
			},
			&geometry_layer,
		)
		for feature_ in joinable_next(&nearby) {
			feature := feature_
			if !mln_engine.selection_evaluates(&selection, &feature.geometry_tile_feature) {
				continue
			}
			geometry: mln_style.Tile_Feature_Geometry_Collection
			whole, whole_err := mln_style.geometry_tile_feature_geometries(&feature.geometry_tile_feature)
			if whole_err == nil {
				geometry = mln_style.tile_feature_geometry_collection_clone(whole)
			} else {
				geometry = mln_style.tile_feature_geometry_collection_make()
			}
			ft := symbol_feature_make(
				mln_style.geometry_tile_feature_feature_type(&feature.geometry_tile_feature),
				geometry,
			)
			ft.in_ancestor_units = true
			line := joining_line_make(&feature.geometry_tile_feature)
			feature_loop_add(&loop, ft, &line.geometry_tile_feature, true)
		}
	}

	if len(this.features) != 0 {
		this.layer_paint_properties = mln_engine.layers_by_id(layers)
	}

	if this.sort_features_by_key {
		sort_by_sort_key(this.features[:], proc(f: ^Symbol_Feature) -> f32 {return f.sort_key})
	}

	if placement == .Line {
		joined := joining
		joining = {}
		merge_joined_lines(&this.features, joined)
	}

	return this, nil
}

// The layout of the symbol layer type. Not written after start.
@(private)
symbol_layout_type := mln_engine.Layout_Type(Symbol_Layout, mln_style.Symbol, Symbol_Bucket) {
	style           = &mln_style.symbol_style_layer_type,
	bucket_type     = &symbol_bucket_type,
	needs_resources = symbol_layout_needs_resources,
	new             = symbol_layout_lay_out,
	build           = symbol_layout_build,
	destroy         = symbol_layout_destroy,
}

// A symbol layout always waits for its glyphs and images.
@(private = "file")
symbol_layout_needs_resources :: proc(group: []^mln_engine.Evaluated_Layer(mln_style.Symbol)) -> bool {
	return true
}

// Lays out the symbols with what the glyphs and images resolved to
// (`Build_Cx.resolved`), and the shaping of the text that font faces draw. `ok`
// is false without symbols, or before those are resolved.
//
// Takes ownership of `self` on every path. The bucket's memory is from the
// layout's allocator. The error lives in temp memory.
@(private = "file")
symbol_layout_build :: proc(
	self: Symbol_Layout,
	cx: ^mln_engine.Build_Cx(mln_style.Symbol),
) -> (
	bucket: Symbol_Bucket,
	ok: bool,
	err: mln_style.Error,
) {
	context.allocator = self.allocator
	self := self
	defer symbol_layout_destroy(&self)
	resolved := cx.resolved
	if len(self.features) == 0 || resolved == nil {
		return {}, false, nil
	}
	source_layer := mln_engine.build_cx_source_layer(cx) or_return
	defer mln_engine.tile_layer_destroy(&source_layer)
	if self.has_font_text {
		symbol_layout_finalize_symbols(&self, &resolved.shaping)
	}
	built := symbol_layout_build_bucket(
		&self,
		cx,
		&source_layer,
		&resolved.glyphs,
		&resolved.icons,
	) or_return
	if !symbol_bucket_has_data(&built) {
		symbol_bucket_destroy(&built)
		return {}, false, nil
	}
	return built, true, nil
}
