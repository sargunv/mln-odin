package mln_builtins

import "base:runtime"
import "core:math"
import "core:math/linalg"
import "core:strings"
import "core:unicode/utf8"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// What the symbols of one feature share: its shapes and quads, and how its
// collision boxes are laid out. Stack-built; never stored.
@(private)
Feature_Symbols :: struct {
	feature:                  ^Symbol_Feature, // Borrowed: valid while the feature's symbols are added, as every pointer here is.
	// The tile's feature, which sizes and paint values are of.
	tile_feature:             ^mln_style.Geometry_Tile_Feature, // Borrowed: valid while the feature's symbols are added.
	shaped:                   ^Shaped_Feature, // Borrowed: valid while the feature's symbols are added.
	icons:                    ^mln_engine.Image_Positions, // Borrowed: valid while the feature's symbols are added.
	// The icon fitted to the vertical text; nil without one.
	vertical_icon:            ^mln_engine.Positioned_Icon, // Borrowed: valid while the feature's symbols are added.
	quads:                    Symbol_Quad_Set,
	text_placement:           mln_style.Symbol_Placement_Type,
	text_rotate:              f32,
	icon_rotate:              f32,
	icon_rotation:            Alignment,
	allow_vertical_placement: bool,
	overscaling:              f32,
	text_box_scale:           f32,
	text_padding:             f32,
	icon_box_scale:           f32,
	icon_padding:             mln_style.Padding,
	height_offset:            f32,
	sort_index:               int,
	key:                      string, // Borrowed: valid while the feature's symbols are added.
}

// The quads of the feature's symbols, in temp memory.
@(private = "file", require_results)
feature_symbols_quads :: proc(
	self: ^Feature_Symbols,
	text_rotation_alignment: mln_style.Text_Rotation_Alignment_Type,
	has_icon_text_fit: bool,
) -> Symbol_Quad_Set {
	glyphs :: proc(
		self: ^Feature_Symbols,
		shaping: ^mln_engine.Shaping,
		text_rotation_alignment: mln_style.Text_Rotation_Alignment_Type,
	) -> Symbol_Quads {
		return glyph_quads(
			shaping,
			self.shaped.text_offset,
			self.text_rotate,
			text_rotation_alignment,
			self.text_placement,
			self.icons,
			self.allow_vertical_placement,
			context.temp_allocator,
		)
	}

	text := &self.shaped.text
	quads := Symbol_Quad_Set {
		single_line = text.single_line,
	}
	if text.single_line {
		if shaping := shaped_text_orientations_any_horizontal(text); shaping != nil {
			quads.horizontal[int(Justification.Right)] = glyphs(self, shaping, text_rotation_alignment)
		}
	} else {
		for justification in JUSTIFICATION_ALL {
			shaping := &text.horizontal[int(justification)]
			if !mln_engine.shaping_is_empty(shaping) {
				quads.horizontal[int(justification)] = glyphs(self, shaping, text_rotation_alignment)
			}
		}
	}
	if !mln_engine.shaping_is_empty(&text.vertical) {
		quads.vertical = glyphs(self, &text.vertical, text_rotation_alignment)
	}
	if icon, ok := &self.shaped.icon.?; ok {
		size, temp := self.shaped.icon_size, context.temp_allocator
		quads.icon = icon_quads(icon, size, self.icon_rotate, has_icon_text_fit, temp)
		if self.vertical_icon != nil {
			quads.vertical_icon = icon_quads(self.vertical_icon, size, self.icon_rotate, has_icon_text_fit, temp)
		}
	}
	return quads
}

// Notes in `pools` which images of the feature's symbol, of index `symbol`, can
// change in place. What `pools` keeps of it is from `allocator`.
@(private)
feature_symbols_record_images :: proc(
	self: ^Feature_Symbols,
	symbol: int,
	pools: ^Symbol_Instance_Pools,
	allocator: runtime.Allocator,
) {
	record :: proc(
		pools: ^Symbol_Instance_Pools,
		symbol: int,
		name: string,
		inline: bool,
		allocator: runtime.Allocator,
	) {
		append(&pools.images, Placed_Image{symbol, strings.clone(name, allocator), inline, allocator})
	}
	if shaped, has_icon := &self.shaped.icon.?; has_icon && shaped.image.dynamic_ {
		if icon, ok := &self.feature.icon.?; ok {
			record(pools, symbol, icon.id, false, allocator)
		}
	}
	if text, has_text := &self.feature.formatted_text.?; has_text {
		for section in text.sections {
			image := section.(mln_engine.Section_Image) or_continue
			if position, ok := &self.icons[image.id]; ok && position.dynamic_ {
				record(pools, symbol, image.id, true, allocator)
			}
		}
	}
}

// The feature's symbol at `anchor` on `line`, whose collision boxes and key go to
// `pools`. Its runs are the caller's to set. Returns memory from
// `allocator`; free it with `symbol_instance_destroy`.
@(private, require_results)
feature_symbols_symbol :: proc(
	self: ^Feature_Symbols,
	anchor: Anchor,
	line: []mln_style.Geometry_Coordinate,
	pools: ^Symbol_Instance_Pools,
	allocator := context.allocator,
) -> Symbol_Instance {
	// Vertical text turns its boxes a quarter.
	VERTICAL_ROTATION :: f32(90.0)
	text_feature :: proc(
		self: ^Feature_Symbols,
		anchor: ^Anchor,
		line: []mln_style.Geometry_Coordinate,
		shaping: ^mln_engine.Shaping,
		rotate: f32,
		boxes: ^[dynamic]Collision_Box,
	) -> Collision_Feature {
		along_line: Maybe(Along_Line)
		if self.text_placement != .Point {
			along_line = Along_Line {
				line        = line,
				overscaling = self.overscaling,
				offset      = self.shaped.text_offset,
			}
		}
		layout := Box_Layout {
			scale   = self.text_box_scale,
			padding = mln_style.padding_uniform(self.text_padding),
			rotate  = rotate,
		}
		return collision_feature_make_text(anchor, shaping, along_line, &layout, boxes)
	}
	icon_feature :: proc(
		self: ^Feature_Symbols,
		anchor: ^Anchor,
		icon: ^mln_engine.Positioned_Icon,
		rotate: f32,
		boxes: ^[dynamic]Collision_Box,
	) -> Collision_Feature {
		layout := Box_Layout {
			scale   = self.icon_box_scale,
			padding = self.icon_padding,
			rotate  = rotate,
		}
		return collision_feature_make_icon(anchor, icon, &layout, boxes)
	}

	anchor := anchor
	boxes := &pools.collision_boxes
	text := &self.shaped.text
	vertical := self.allow_vertical_placement && !mln_engine.shaping_is_empty(&text.vertical)
	text_part: Maybe(Text_Part)
	if symbol_quad_set_has_text(&self.quads) {
		part := Text_Part {
			box_scale = self.text_box_scale,
		}
		part.collision = text_feature(self, &anchor, line, shaped_text_orientations_any(text), self.text_rotate, boxes)
		if vertical {
			part.vertical_collision = text_feature(
				self,
				&anchor,
				line,
				&text.vertical,
				self.text_rotate + VERTICAL_ROTATION,
				boxes,
			)
		}
		if variable_anchors, ok := &self.shaped.variable_anchors.?; ok {
			part.variable_anchors = mln_style.variable_anchor_offset_collection_clone(variable_anchors, allocator)
		}
		text_part = part
	}
	icon_part: Maybe(Icon_Part)
	if icon, ok := &self.shaped.icon.?; ok {
		part := Icon_Part {
			sdf      = icon.image.sdf,
			rotation = self.icon_rotation,
		}
		part.collision = icon_feature(self, &anchor, icon, self.icon_rotate, boxes)
		if self.vertical_icon != nil && vertical {
			part.vertical_collision = icon_feature(
				self,
				&anchor,
				self.vertical_icon,
				self.icon_rotate + VERTICAL_ROTATION,
				boxes,
			)
		}
		icon_part = part
	}
	return {
		anchor = anchor,
		key = pool_range_extend(&pools.keys, transmute([]u8)self.key),
		data_feature_index = self.feature.index,
		sort_index = self.sort_index,
		height_offset = self.height_offset,
		text = text_part,
		icon = icon_part,
	}
}

// Adds the symbols of `feature` at each of its anchors to `writer`. Its geometry is
// `geometry`, and expressions read `tile_feature`. Takes temp memory, as `shaped` is
// in. Raises in the writer's build what is asked for an icon that the text stretches.
@(private)
symbol_layout_add_feature :: proc(
	self: ^Symbol_Layout,
	feature: ^Symbol_Feature,
	tile_feature: ^mln_style.Geometry_Tile_Feature,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	shaped: ^Shaped_Feature,
	icons: ^mln_engine.Image_Positions,
	writer: ^Bucket_Writer,
) {
	GLYPH_SIZE :: f32(24.0)
	layout := &self.layout.symbol_layout_properties
	cx := feature_context(self.zoom, tile_feature, &self.canonical_id, &self.world)

	// A text size from a high zoom level, the same for every zoom, so
	// that labels keep their anchors as the map zooms.
	high_zoom := feature_context(18.0, tile_feature, &self.canonical_id, &self.world)
	text_max_size := evaluate_size(&self.text_size, &high_zoom, mln_style.SYMBOL_LAYOUT_PROPERTIES_DEFAULT_TEXT_SIZE)
	text_max_box_scale := self.tile_pixel_ratio * text_max_size / GLYPH_SIZE
	symbol_spacing := self.tile_pixel_ratio * support.max_num(mln_style.evaluated_uniform(&layout.symbol_spacing), 1.0)
	text_max_angle := math.to_radians(mln_style.evaluated_uniform(&layout.text_max_angle))
	placement := mln_style.evaluated_uniform(&layout.symbol_placement)
	text_rotation_alignment := mln_style.evaluated_uniform(&layout.text_rotation_alignment)
	text_placement := mln_style.Symbol_Placement_Type.Point if text_rotation_alignment == .Viewport else placement

	icon_text_fit := mln_style.evaluated_uniform(&layout.icon_text_fit)
	has_icon_text_fit := icon_text_fit != .None
	font_scale := shaped.text_size / GLYPH_SIZE
	shaped_icon, has_icon := &shaped.icon.?
	vertical_icon: Maybe(mln_engine.Positioned_Icon)
	if has_icon && has_icon_text_fit {
		need_icon :: proc(
			build_cx: ^mln_engine.Build_Cx(mln_style.Symbol),
			feature: ^Symbol_Feature,
			fitted: ^mln_engine.Positioned_Icon,
		) {
			icon, has_image := &feature.icon.?
			if !has_image || !mln_engine.image_position_is_scalable(&fitted.image) {
				return
			}
			size := mln_engine.image_position_display_size(&fitted.image)
			bounds := mln_engine.positioned_icon_text_fit_bounds(fitted)
			stretch := support.max_num(
				mln_engine.glyph_bounds_width(&bounds) / size[0],
				mln_engine.glyph_bounds_height(&bounds) / size[1],
			)
			mln_engine.build_cx_need_placed_icon(build_cx, icon.id, stretch * icon.scale)
		}
		icon_text_fit_padding := mln_style.evaluated_uniform(&layout.icon_text_fit_padding)
		icon_offset, icon_size := shaped.icon_offset, shaped.icon_size
		if self.allow_vertical_placement && !mln_engine.shaping_is_empty(&shaped.text.vertical) {
			vertical := mln_engine.positioned_icon_clone(shaped_icon, context.temp_allocator)
			mln_engine.positioned_icon_fit_to_text(
				&vertical,
				&shaped.text.vertical,
				icon_text_fit,
				icon_text_fit_padding,
				icon_offset,
				font_scale,
				icon_size,
			)
			need_icon(writer.cx, feature, &vertical)
			vertical_icon = vertical
		}
		if text := shaped_text_orientations_any_horizontal(&shaped.text); text != nil {
			mln_engine.positioned_icon_fit_to_text(
				shaped_icon,
				text,
				icon_text_fit,
				icon_text_fit_padding,
				icon_offset,
				font_scale,
				icon_size,
			)
			need_icon(writer.cx, feature, shaped_icon)
		}
	}

	icon_rotate: f32
	icon_rotation_alignment := mln_style.SYMBOL_LAYOUT_PROPERTIES_DEFAULT_ICON_ROTATION_ALIGNMENT
	icon_padding := mln_style.padding_uniform(0.0)
	if has_icon {
		icon_rotate = mln_style.evaluated_evaluate(&layout.icon_rotate, &cx)
		icon_rotation_alignment = mln_style.evaluated_evaluate(&layout.icon_rotation_alignment, &cx)
		icon_padding = mln_style.padding_mul(
			mln_style.evaluated_evaluate(&layout.icon_padding, &cx),
			self.tile_pixel_ratio,
		)
	}
	text_rotate: f32
	if shaped_text_orientations_any_horizontal(&shaped.text) != nil ||
	   !mln_engine.shaping_is_empty(&shaped.text.vertical) {
		text_rotate = mln_style.evaluated_evaluate(&layout.text_rotate, &cx)
	}
	// The spec raises only point-placed symbols.
	height_offset: f32
	if placement == .Point {
		height_offset = mln_style.evaluated_evaluate(&layout.symbol_height_offset, &cx)
	}

	formatted_text, has_text := &feature.formatted_text.?
	key: string
	if has_text {
		key = utf8.runes_to_string(mln_engine.tagged_string_logical_text(formatted_text), context.temp_allocator)
	}
	vertical, _ := &vertical_icon.?
	symbols := Feature_Symbols {
		feature                  = feature,
		tile_feature             = tile_feature,
		shaped                   = shaped,
		icons                    = icons,
		vertical_icon            = vertical,
		text_placement           = text_placement,
		text_rotate              = text_rotate,
		icon_rotate              = icon_rotate,
		icon_rotation            = icon_rotation(icon_rotation_alignment, placement),
		allow_vertical_placement = self.allow_vertical_placement,
		overscaling              = self.overscaling,
		text_box_scale           = self.tile_pixel_ratio * font_scale,
		text_padding             = mln_style.evaluated_uniform(&layout.text_padding) * self.tile_pixel_ratio,
		icon_box_scale           = self.tile_pixel_ratio * shaped.icon_size,
		icon_padding             = icon_padding,
		height_offset            = height_offset,
		sort_index               = len(writer.symbols),
		key                      = key,
	}
	symbols.quads = feature_symbols_quads(&symbols, text_rotation_alignment, has_icon_text_fit)

	text_shaping := &shaped.text.vertical
	if mln_engine.shaping_is_empty(text_shaping) {
		text_shaping = shaped_text_orientations_any_horizontal(&shaped.text)
	}
	line_label := Anchors_Line_Label {
		text_width = mln_engine.glyph_bounds_width(&text_shaping.bounds) if text_shaping != nil else 0.0,
		icon_width = mln_engine.glyph_bounds_width(&shaped_icon.bounds) if has_icon else 0.0,
		glyph_size = GLYPH_SIZE,
		box_scale  = text_max_box_scale,
	}

	if cut, ok := self.cut.?; feature.in_ancestor_units && ok {
		if symbol_layout_add_whole_feature(
			self,
			cut,
			&symbols,
			geometry,
			placement,
			&line_label,
			symbol_spacing,
			text_max_angle,
			writer,
		) {
			return
		}
	}

	EXTENT :: i16(mln_style.EXTENT)
	switch placement {
	case .Line:
		clipped := clip_lines(geometry, 0, 0, EXTENT, EXTENT)
		for line in clipped_lines_next(&clipped) {
			anchors := line_anchors(
				line,
				&line_label,
				symbol_spacing,
				text_max_angle,
				self.overscaling,
				context.temp_allocator,
			)
			for &anchor in anchors {
				too_close := has_text && symbol_layout_anchor_is_too_close(self, key, symbol_spacing / 2.0, &anchor)
				if !too_close {
					bucket_writer_add(writer, &symbols, anchor, line)
				}
			}
		}
	case .Line_Center:
		// Each line takes a label at its center, unclipped; a line of
		// one point takes none.
		for line in geometry.rings {
			if len(line) <= 1 {
				continue
			}
			if anchor, ok := center_anchor(line[:], &line_label, text_max_angle); ok {
				bucket_writer_add(writer, &symbols, anchor, line[:])
			}
		}
	case .Point:
		// Point labels only need their anchors: none follows a line.
		switch feature.feature_type {
		case .Polygon:
			for &polygon in mln_style.classify_rings_borrowed(geometry) {
				poi := polygon_pole(&polygon) or_continue
				bucket_writer_add(writer, &symbols, {point = ([2]f32)(poi)}, nil)
			}
		case .Line_String:
			for line in geometry.rings {
				if len(line) > 0 {
					bucket_writer_add(writer, &symbols, {point = ([2]f32)(line[0])}, nil)
				}
			}
		case .Point:
			for points in geometry.rings {
				for point in points {
					bucket_writer_add(writer, &symbols, {point = ([2]f32)(point)}, nil)
				}
			}
		case .Unknown:
		}
	}
}

// The pole of `polygon`, whose rings are an outer one and its holes, to a pixel, in
// the units of its tile; `ok` is false for an empty one. Takes temp memory.
@(private = "file", require_results)
polygon_pole :: proc(polygon: ^mln_style.Tile_Feature_Geometry_Collection) -> (pole: [2]f64, ok: bool) {
	rings := make([][][2]f64, len(polygon.rings), context.temp_allocator)
	for &points, i in rings {
		points = make([][2]f64, len(polygon.rings[i]), context.temp_allocator)
		for p, j in polygon.rings[i] {
			points[j] = ([2]f64)(p)
		}
	}
	return polylabel(rings, f64(mln_style.EXTENT) / mln_style.TILE_SIZE_D)
}

// What `symbol_layout_add_whole_feature` places a feature's symbols with.
// Stack-built; never stored.
@(private = "file")
Whole_Feature :: struct {
	cut:            Cut_Transform,
	// Where the tile keeps the symbols, on each axis.
	keep:           support.Range(f32),
	// How much of a line a label takes on either side of it.
	reach:          f32,
	symbols:        ^Feature_Symbols, // Borrowed: valid while the feature's symbols are added.
	placement:      mln_style.Symbol_Placement_Type,
	symbol_spacing: f32,
	writer:         ^Bucket_Writer, // Borrowed: valid while the feature's symbols are added.
}

// `point`, in the ancestor's units, in the tile's, rounded.
@(private = "file", require_results)
whole_feature_to_tile :: proc(self: ^Whole_Feature, point: [2]f32) -> [2]f32 {
	return glam.vec2_round(cut_transform_to_cut(self.cut, point))
}

// Whether the tile keeps a symbol at `point`, in the ancestor's units.
@(private = "file", require_results)
whole_feature_kept :: proc(self: ^Whole_Feature, point: [2]f32) -> bool {
	p, keep := whole_feature_to_tile(self, point), self.keep
	return keep.start <= p.x && p.x < keep.end && keep.start <= p.y && p.y < keep.end
}

// Adds the symbol at the anchor `found` on `line`, unless it repeats a label
// too close to it.
@(private = "file")
whole_feature_add_along :: proc(
	self: ^Whole_Feature,
	layout: ^Symbol_Layout,
	line: []mln_style.Geometry_Coordinate,
	found: Line_Anchor,
) {
	around, anchor := line_around(
		line,
		found.distance,
		self.reach,
		self.reach,
		found.anchor.angle,
		proc(point: [2]f32, self: ^Whole_Feature) -> [2]f32 {
			return cut_transform_to_cut(self.cut, point)
		},
		self,
		context.temp_allocator,
	)
	// Labels repeated along a line keep apart from others of the
	// same text; a line's center label doesn't.
	too_close :=
		self.placement == .Line &&
		self.symbols.feature.formatted_text != nil &&
		symbol_layout_anchor_is_too_close(layout, self.symbols.key, self.symbol_spacing / 2.0, &anchor)
	if !too_close {
		bucket_writer_add(self.writer, self.symbols, anchor, around[:])
	}
}

// Adds the symbols of a cut tile's feature, whose geometry, `geometry`, is whole,
// in the ancestor's units, where a layout of the ancestor would place
// them, if they're in the tile: along its lines, at their centers, or
// in its polygons. A label along a line takes the stretch of the line
// around it, in the tile's units. Returns whether the feature was laid
// out so; a feature that keeps its geometry in the tile wasn't.
@(private = "file", require_results)
symbol_layout_add_whole_feature :: proc(
	self: ^Symbol_Layout,
	cut: Cut_Transform,
	symbols: ^Feature_Symbols,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	placement: mln_style.Symbol_Placement_Type,
	line_label: ^Anchors_Line_Label,
	symbol_spacing: f32,
	text_max_angle: f32,
	writer: ^Bucket_Writer,
) -> bool {
	EXTENT :: f32(mln_style.EXTENT)
	scale := f32(cut.scale)
	// In tile mode the tile keeps the symbols that reach into it, which
	// are no further away than a tile.
	margin := EXTENT if self.mode == .Tile else 0.0
	// The ancestor's layout, at this tile's zoom.
	label := line_label^
	label.box_scale = line_label.box_scale / scale
	// The line around a label: twice its length on either side, and its
	// offset along the line, which holds its glyphs and collision circles
	// at any size it draws at nearby, but no more than a tile.
	// The text's size here may be larger than the one that spaces the
	// anchors, which comes from a high zoom.
	text_box_scale := support.max_num(line_label.box_scale, symbols.text_box_scale) / scale
	text_label := line_label^
	text_label.box_scale = text_box_scale
	text_length := anchors_line_label_length(&text_label)
	icon_length := line_label.icon_width * symbols.icon_box_scale / scale
	text_offset := abs(symbols.shaped.text_offset[0]) * text_box_scale
	icon_offset := abs(symbols.shaped.icon_offset[0]) * symbols.icon_box_scale / scale
	reach := support.min_num(
		2.0 * support.max_num(text_length, icon_length) + support.max_num(text_offset, icon_offset),
		EXTENT / scale,
	)
	whole := Whole_Feature {
		cut            = cut,
		keep           = {-margin, EXTENT + margin},
		reach          = reach,
		symbols        = symbols,
		placement      = placement,
		symbol_spacing = symbol_spacing,
		writer         = writer,
	}
	switch placement {
	case .Line:
		clipped := clip_lines(geometry, 0, 0, i16(mln_style.EXTENT), i16(mln_style.EXTENT))
		for line in clipped_lines_next(&clipped) {
			spacing := symbol_spacing / scale
			overscaling := self.overscaling * scale
			anchors := line_anchors_where(
				line,
				&label,
				spacing,
				text_max_angle,
				overscaling,
				proc(point: [2]f32, whole: ^Whole_Feature) -> bool {
					return whole_feature_kept(whole, point)
				},
				&whole,
				context.temp_allocator,
			)
			for found in anchors {
				whole_feature_add_along(&whole, self, line, found)
			}
		}
	case .Line_Center:
		for line in geometry.rings {
			if len(line) <= 1 {
				continue
			}
			anchor := center_anchor(line[:], &label, text_max_angle) or_continue
			distance := anchor_line_length(line[:]) / 2.0
			if point, ok := point_along(line[:], distance); ok && whole_feature_kept(&whole, point) {
				whole_feature_add_along(&whole, self, line[:], {anchor, distance})
			}
		}
	case .Point:
		if symbols.feature.feature_type != .Polygon {
			return false
		}
		for &polygon in mln_style.classify_rings_borrowed(geometry) {
			// To a pixel of the ancestor, in its units, so that the
			// label stays put as the map zooms past it.
			pole := polygon_pole(&polygon) or_continue
			poi := ([2]f32)(pole)
			if whole_feature_kept(&whole, poi) {
				bucket_writer_add(writer, symbols, {point = whole_feature_to_tile(&whole, poi)}, nil)
			}
		}
	}
	return true
}

// Whether a label of `text` was added within `repeat_distance` of
// `anchor`; if not, `anchor` counts from now on.
@(private = "file", require_results)
symbol_layout_anchor_is_too_close :: proc(
	self: ^Symbol_Layout,
	text: string,
	repeat_distance: f32,
	anchor: ^Anchor,
) -> bool {
	anchors := mln_style.sorted_map_get_or_insert_with(
		&self.compare_text,
		text,
		proc(self: ^Symbol_Layout) -> [dynamic]Anchor {return make([dynamic]Anchor, self.allocator)},
		self,
	)
	for other in anchors {
		if linalg.distance(anchor.point, other.point) < repeat_distance {
			return true
		}
	}
	append(anchors, anchor^)
	return false
}
