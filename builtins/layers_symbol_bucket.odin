package mln_builtins

import "base:intrinsics"
import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// The bucket is built on a worker and then owned immutably by its tile's
// contents on the render thread; per-world-copy placement, cross-tile indexing
// and sorting state lives in `Symbol_Placement`.

// derive(PaintPropertyBinders(mln_style.Symbol_Paint_Properties(.Possibly_Evaluated), rows))
@(private)
Symbol_Icon_Binders :: struct {
	features:                  mln_engine.Row_Features,
	interleaved_vertex_buffer: mln_engine.Interleaved_Vertex_Buffer,
	icon_color:                mln_engine.Paint_Property_Binder(mln_style.Color) `attributes:"fill_color"`,
	icon_halo_color:           mln_engine.Paint_Property_Binder(mln_style.Color) `attributes:"halo_color"`,
	icon_opacity:              mln_engine.Paint_Property_Binder(f32) `attributes:"opacity"`,
	icon_halo_width:           mln_engine.Paint_Property_Binder(f32) `attributes:"halo_width"`,
	icon_halo_blur:            mln_engine.Paint_Property_Binder(f32) `attributes:"halo_blur"`,
}

// `rows_layout` of the fields as the shaders name them.
@(private, require_results)
symbol_icon_binders_row_layout :: proc(self: ^Symbol_Icon_Binders) -> u32 {
	return rows_layout(
		&self.interleaved_vertex_buffer,
		symbol_icon_binders_source_rows(self),
		[?]Row_Field {
			{&self.icon_color.paint_property_binder_base, 0},
			{&self.icon_halo_color.paint_property_binder_base, 0},
			{&self.icon_opacity.paint_property_binder_base, 0},
			{&self.icon_halo_width.paint_property_binder_base, 0},
			{&self.icon_halo_blur.paint_property_binder_base, 0},
		},
	)
}

// derive(PaintPropertyBinders(mln_style.Symbol_Paint_Properties(.Possibly_Evaluated), rows))
@(private)
Symbol_Text_Binders :: struct {
	features:                  mln_engine.Row_Features,
	interleaved_vertex_buffer: mln_engine.Interleaved_Vertex_Buffer,
	palette_1:                 mln_engine.Paint_Property_Binder(
		mln_style.Color,
	) `attributes:"palette_1" value:"palette_color(0)"`,
	palette_2:                 mln_engine.Paint_Property_Binder(
		mln_style.Color,
	) `attributes:"palette_2" value:"palette_color(1)"`,
	palette_3:                 mln_engine.Paint_Property_Binder(
		mln_style.Color,
	) `attributes:"palette_3" value:"palette_color(2)"`,
	text_color:                mln_engine.Paint_Property_Binder(mln_style.Color) `attributes:"fill_color"`,
	text_halo_color:           mln_engine.Paint_Property_Binder(mln_style.Color) `attributes:"halo_color"`,
	text_opacity:              mln_engine.Paint_Property_Binder(f32) `attributes:"opacity"`,
	text_halo_width:           mln_engine.Paint_Property_Binder(f32) `attributes:"halo_width"`,
	text_halo_blur:            mln_engine.Paint_Property_Binder(f32) `attributes:"halo_blur"`,
}

// `uniforms` with the one that stands for all three palette colors. The mixed
// shader has one variant with them in rows, in which a bit for each of them
// (see `symbol_text_binders_palette_layout`) says whether its is, as variants
// for each combination would be eight.
@(private, require_results)
symbol_text_binders_palette_uniforms :: proc(uniforms: mln_engine.Uniforms) -> mln_engine.Uniforms {
	out := uniforms
	if mln_engine.uniforms_contains(&out, "palette_1") &&
	   mln_engine.uniforms_contains(&out, "palette_2") &&
	   mln_engine.uniforms_contains(&out, "palette_3") {
		mln_engine.uniforms_insert(&out, "palette")
	}
	return out
}

// `rows_layout` of the palette colors, and from bit 16 on whether each is in
// the rows rather than in `uniforms`.
@(private, require_results)
symbol_text_binders_palette_layout :: proc(self: ^Symbol_Text_Binders, uniforms: ^mln_engine.Uniforms) -> u32 {
	if mln_engine.uniforms_contains(uniforms, "palette") {
		return 0
	}
	layout := rows_layout(
		&self.interleaved_vertex_buffer,
		symbol_text_binders_source_rows(self),
		[?]Row_Field {
			{&self.palette_1.paint_property_binder_base, 0},
			{&self.palette_2.paint_property_binder_base, 0},
			{&self.palette_3.paint_property_binder_base, 0},
		},
	)
	return(
		layout |
		u32(!mln_engine.uniforms_contains(uniforms, "palette_1")) << 16 |
		u32(!mln_engine.uniforms_contains(uniforms, "palette_2")) << 17 |
		u32(!mln_engine.uniforms_contains(uniforms, "palette_3")) << 18 \
	)
}

// `rows_layout` of the fields as the shaders name them.
@(private, require_results)
symbol_text_binders_row_layout :: proc(self: ^Symbol_Text_Binders) -> u32 {
	return rows_layout(
		&self.interleaved_vertex_buffer,
		symbol_text_binders_source_rows(self),
		[?]Row_Field {
			{&self.text_color.paint_property_binder_base, 0},
			{&self.text_halo_color.paint_property_binder_base, 0},
			{&self.text_opacity.paint_property_binder_base, 0},
			{&self.text_halo_width.paint_property_binder_base, 0},
			{&self.text_halo_blur.paint_property_binder_base, 0},
		},
	)
}

// The layout attributes of a symbol quad's vertex, and the quad's atlas
// origin.
@(private)
Symbol_Layout_Vertex :: struct {
	a1: [4]i16,
	a2: [4]u16,
	a3: [4]i16,
	// The top-left of the quad's atlas rectangle, the same on all four of its
	// vertices. The shaders interpolate the texture coordinate relative to it
	// and add it back per fragment, as interpolating the absolute coordinate
	// rounds differently at different atlas positions, and which tile reserves
	// an image first, and so its position, varies from run to run.
	a4: [2]u16,
	// The symbol's `symbol-height-offset`, in meters.
	a5: f32,
}
#assert(size_of(Symbol_Layout_Vertex) == 32)
#assert(offset_of(Symbol_Layout_Vertex, a1) == 0)
#assert(offset_of(Symbol_Layout_Vertex, a2) == 8)
#assert(offset_of(Symbol_Layout_Vertex, a3) == 16)
#assert(offset_of(Symbol_Layout_Vertex, a4) == 24)
#assert(offset_of(Symbol_Layout_Vertex, a5) == 28)
#assert(!intrinsics.type_struct_has_implicit_padding(Symbol_Layout_Vertex))

@(private)
Symbol_Dynamic_Layout_Vertex :: struct {
	// Where the glyph draws, its angle, and, for a label along a line
	// pitched with the map, the height above sea level, in meters, that
	// the shaders raise the glyph to.
	a1: [4]f32,
}
#assert(size_of(Symbol_Dynamic_Layout_Vertex) == 16)
#assert(offset_of(Symbol_Dynamic_Layout_Vertex, a1) == 0)
#assert(!intrinsics.type_struct_has_implicit_padding(Symbol_Dynamic_Layout_Vertex))

@(private)
Symbol_Opacity_Vertex :: struct {
	a1: [1]f32,
}
#assert(size_of(Symbol_Opacity_Vertex) == 4)
#assert(offset_of(Symbol_Opacity_Vertex, a1) == 0)
#assert(!intrinsics.type_struct_has_implicit_padding(Symbol_Opacity_Vertex))

// Zero is an unplaced symbol at zero opacity. A placed symbol whose fade-in
// starts at zero, and one still fading out, are not zero.
@(private, require_results)
symbol_opacity_vertex_visible :: proc(self: Symbol_Opacity_Vertex) -> bool {
	return self.a1[0] != 0.0
}

// A corner of a quad: its offset from the anchor, its texture coordinate
// and its pixel offset.
@(private)
Quad_Corner :: struct {
	offset:       [2]f32,
	tex:          [2]u16,
	pixel_offset: [2]f32,
}

@(private)
MAX_GLYPH_ICON_SIZE :: u16(255)
@(private)
SIZE_PACK_FACTOR :: u16(128)
@(private)
MAX_PACKED_SIZE :: MAX_GLYPH_ICON_SIZE * SIZE_PACK_FACTOR

// derive(Wire)
@(private)
Sort_Key_Range :: struct {
	sort_key: f32,
	start:    int,
	end:      int,
}

// What a symbol's size depends on. The default is `.Constant`, the zero
// value.
@(private)
Size_Kind :: enum {
	// Neither the zoom nor the feature.
	Constant,
	// The zoom: a camera expression.
	Camera,
	// The feature: a source function.
	Source,
	// Both: a composite function.
	Composite,
}

@(private)
size_kind_is_zoom_constant :: proc(self: Size_Kind) -> bool {
	return self == .Constant || self == .Source
}

@(private)
size_kind_is_feature_constant :: proc(self: Size_Kind) -> bool {
	return self == .Constant || self == .Camera
}

@(private)
Zoom_Evaluated_Size :: struct {
	kind:   Size_Kind,
	size_t: f32,
	size:   f32,
}

// Evaluates a symbol's `text-size` or `icon-size`: a constant, a source
// function or a composite function.
//
// Its expressions' memory comes from the allocator that made it, which its
// owner keeps. Free it with `symbol_size_binder_destroy`.
// derive(Wire)
@(private)
Symbol_Size_Binder :: union #no_nil {
	Symbol_Size_Binder_Constant,
	Symbol_Size_Binder_Source_Function,
	Symbol_Size_Binder_Composite_Function,
}

@(private)
Symbol_Size_Binder_Constant :: struct {
	layout_size:     f32,
	covering_ranges: Maybe(Symbol_Size_Binder_Constant_Covering_Ranges),
	expression:      Maybe(mln_style.Property_Expression(f32)), // Owned.
	default_value:   f32,
	canonical:       Maybe(mln_style.Canonical_Tile_ID),
}

// Zoom levels, and the sizes at them.
// derive(Wire)
@(private)
Symbol_Size_Binder_Constant_Covering_Ranges :: struct {
	zoom_levels: mln_style.Range(f64),
	sizes:       mln_style.Range(f32),
}

// A size that each symbol's own vertices have.
@(private)
Symbol_Size_Binder_Source_Function :: struct {}

@(private)
Symbol_Size_Binder_Composite_Function :: struct {
	expression:          mln_style.Property_Expression(f32), // Owned.
	default_value:       f32,
	layout_zoom:         f64,
	covering_zoom_stops: mln_style.Range(f64),
}

// Returns memory from `allocator`; free it with `symbol_size_binder_destroy`.
@(private, require_results)
symbol_size_binder_clone :: proc(self: ^Symbol_Size_Binder, allocator := context.allocator) -> Symbol_Size_Binder {
	switch &v in self {
	case Symbol_Size_Binder_Constant:
		copied := v
		if expression, ok := &v.expression.?; ok {
			copied.expression = mln_style.property_expression_clone(expression, allocator)
		}
		return copied
	case Symbol_Size_Binder_Source_Function:
		return v
	case Symbol_Size_Binder_Composite_Function:
		copied := v
		copied.expression = mln_style.property_expression_clone(&v.expression, allocator)
		return copied
	}
	return {}
}

// Destroys the expression, whose memory came from `allocator`.
@(private)
symbol_size_binder_destroy :: proc(self: ^Symbol_Size_Binder, allocator := context.allocator) {
	switch &v in self {
	case Symbol_Size_Binder_Constant:
		if expression, ok := &v.expression.?; ok {
			mln_style.property_expression_destroy(expression, allocator)
		}
	case Symbol_Size_Binder_Source_Function:
	case Symbol_Size_Binder_Composite_Function:
		mln_style.property_expression_destroy(&v.expression, allocator)
	}
	self^ = {}
}

// Borrows `size_property`. Returns memory from `allocator`; free it with
// `symbol_size_binder_destroy`.
@(private, require_results)
symbol_size_binder_make :: proc(
	tile_zoom: f64,
	canonical: mln_style.Canonical_Tile_ID,
	size_property: ^mln_style.Property_Value(f32),
	default_value: f32,
	allocator := context.allocator,
) -> Symbol_Size_Binder {
	canonical := canonical
	// The size of a feature-constant `expression` at `zoom`.
	size_at :: proc(
		expression: ^mln_style.Property_Expression(f32),
		zoom: f64,
		canonical: ^mln_style.Canonical_Tile_ID,
		default_value: f32,
	) -> f32 {
		cx := mln_style.Evaluation_Context {
			zoom      = zoom,
			canonical = canonical,
		}
		return mln_style.property_expression_evaluate(expression, &cx, default_value)
	}

	expression: ^mln_style.Property_Expression(f32)
	switch &value in size_property {
	case mln_style.Property_Value_Undefined:
		return Symbol_Size_Binder_Constant{layout_size = default_value, default_value = default_value}
	case f32:
		return Symbol_Size_Binder_Constant{layout_size = value, default_value = default_value}
	case mln_style.Property_Expression(f32):
		expression = &value
	}
	if expression.base.is_feature_constant {
		layout_size := size_at(expression, tile_zoom + 1.0, &canonical, default_value)
		// A feature-constant expression without a zoom dependency (e.g.
		// one that only depends on the global state) has no zoom curve.
		covering_ranges: Maybe(Symbol_Size_Binder_Constant_Covering_Ranges)
		if !expression.base.is_zoom_constant {
			zoom_levels := mln_style.property_expression_base_covering_stops(
				&expression.base,
				tile_zoom,
				tile_zoom + 1.0,
			)
			covering_ranges = Symbol_Size_Binder_Constant_Covering_Ranges {
				zoom_levels = zoom_levels,
				sizes = {
					min = size_at(expression, zoom_levels.min, &canonical, default_value),
					max = size_at(expression, zoom_levels.max, &canonical, default_value),
				},
			}
		}
		return Symbol_Size_Binder_Constant {
			layout_size = layout_size,
			covering_ranges = covering_ranges,
			expression = mln_style.property_expression_clone(expression, allocator),
			default_value = default_value,
			canonical = canonical,
		}
	}
	if expression.base.is_zoom_constant {
		return Symbol_Size_Binder_Source_Function{}
	}
	return Symbol_Size_Binder_Composite_Function {
		expression = mln_style.property_expression_clone(expression, allocator),
		default_value = default_value,
		layout_zoom = tile_zoom + 1.0,
		covering_zoom_stops = mln_style.property_expression_base_covering_stops(
			&expression.base,
			tile_zoom,
			tile_zoom + 1.0,
		),
	}
}

// What the vertices of a symbol of `feature` hold of its size, which is
// `layout_size` one zoom above the tile's.
@(private)
symbol_size_binder_vertex_size_data :: proc(
	self: ^Symbol_Size_Binder,
	feature: ^mln_style.Geometry_Tile_Feature,
	canonical: ^mln_style.Canonical_Tile_ID,
	layout_size: f32,
) -> mln_style.Range(f32) {
	size_at :: proc(
		binder: ^Symbol_Size_Binder_Composite_Function,
		zoom: f64,
		feature: ^mln_style.Geometry_Tile_Feature,
		canonical: ^mln_style.Canonical_Tile_ID,
		layout_size: f32,
	) -> f32 {
		if zoom == binder.layout_zoom {
			return layout_size
		}
		cx := mln_style.Evaluation_Context {
			zoom      = zoom,
			feature   = feature,
			canonical = canonical,
		}
		return mln_style.property_expression_evaluate(&binder.expression, &cx, binder.default_value)
	}

	switch &v in self {
	case Symbol_Size_Binder_Constant:
	case Symbol_Size_Binder_Source_Function:
		return {min = layout_size, max = layout_size}
	case Symbol_Size_Binder_Composite_Function:
		stops := v.covering_zoom_stops
		return {
			min = size_at(&v, stops.min, feature, canonical, layout_size),
			max = size_at(&v, stops.max, feature, canonical, layout_size),
		}
	}
	return {}
}

@(private, require_results)
symbol_size_binder_evaluate_for_zoom :: proc(self: ^Symbol_Size_Binder, current_zoom: f64) -> Zoom_Evaluated_Size {
	switch &v in self {
	case Symbol_Size_Binder_Constant:
		size := v.layout_size
		covering_ranges, has_ranges := v.covering_ranges.?
		expression, has_expression := &v.expression.?
		kind := Size_Kind.Camera if has_ranges || has_expression else Size_Kind.Constant
		if has_ranges && has_expression {
			zoom_levels, size_levels := covering_ranges.zoom_levels, covering_ranges.sizes
			// Even though we could get the exact value of the camera
			// function at the current zoom, we intentionally do not:
			// instead, we interpolate between the camera function
			// values at a pair of zoom stops covering [tile zoom,
			// tile zoom + 1] in order to be consistent with this
			// restriction on composite functions.
			t := mln_style.clamp_f32(
				mln_style.property_expression_base_interpolation_factor(&expression.base, zoom_levels, current_zoom),
				0.0,
				1.0,
			)
			size = size_levels.min + t * (size_levels.max - size_levels.min)
		} else if has_expression {
			canonical, _ := &v.canonical.?
			cx := mln_style.Evaluation_Context {
				zoom      = current_zoom,
				canonical = canonical,
			}
			size = mln_style.property_expression_evaluate(expression, &cx, v.default_value)
		}
		return {kind = kind, size = size}
	case Symbol_Size_Binder_Source_Function:
		return {kind = .Source}
	case Symbol_Size_Binder_Composite_Function:
		size_interpolation_t := mln_style.clamp_f32(
			mln_style.property_expression_base_interpolation_factor(
				&v.expression.base,
				v.covering_zoom_stops,
				current_zoom,
			),
			0.0,
			1.0,
		)
		return {kind = .Composite, size_t = size_interpolation_t}
	}
	return {}
}

// A run of a buffer's quads that shows together: the glyphs of a symbol's text
// at one justification or orientation, or its icon. It owns nothing.
// derive(Wire)
@(private)
Placed_Symbol :: struct {
	anchor_point:      [2]f32,
	segment:           int,
	lower_size:        f32,
	upper_size:        f32,
	line_offset:       [2]f32,
	writing_modes:     Writing_Mode,
	// The line the symbol is placed along, in its buffer's `pools.lines`.
	line:              Pool_Range,
	// The distance along `line` from the anchor to each vertex, in its
	// buffer's `pools.tile_distances`. Empty for icons.
	tile_distances:    Pool_Range,
	// The x offset of each glyph, or of the icon, in its buffer's
	// `pools.glyph_offsets`. There are four vertices for each.
	glyph_offsets:     Pool_Range,
	// Along-line extent `[left, right]` of the run's glyph quads relative to
	// its anchor, in `ONE_EM` units.
	glyph_span:        [2]f32,
	// Along-line extent `[first, last]` of the run's ungrouped glyph centers
	// relative to its anchor, in `ONE_EM` units. Matches the ends of
	// `glyph_offsets` for ungrouped runs, and preserves collision reach beyond
	// shared group anchors for grouped runs.
	glyph_center_span: [2]f32,
	// The index of the run's first vertex.
	start_index:       int,
	angle:             f32,
	// The symbol's `symbol-height-offset`, in meters above the ground.
	height_offset:     f32,
}

// The quads of a bucket's text, icons or SDF icons.
//
// Make it with `buffer_default`: the `attribute_data` of the zero value has no
// identity. Free it with `buffer_destroy`.
// derive(Wire)
@(private)
Buffer :: struct {
	attribute_data: mln_engine.Geometry_List(Symbol_Layout_Vertex), // Owned.
	// The row of each vertex's paint, empty where no layer's paint differs by
	// feature.
	features:       mln_engine.Geometry_List(mln_engine.Feature_Row_Vertex), // Owned.
	// The triangles of the quads, but those of icons that rotate with the
	// map.
	triangles:      Triangles, // Owned.
	// The triangles of the icons that rotate with the map, which draw apart
	// from the others, with their own alignment. Empty for text.
	map_triangles:  Triangles, // Owned.
	placed_symbols: [dynamic]Placed_Symbol, // Owned.
	pools:          Placed_Symbol_Pools, // Owned.
}

// An empty buffer. Returns memory from `allocator`; free it with
// `buffer_destroy`.
@(private, require_results)
buffer_default :: proc(allocator := context.allocator) -> Buffer {
	return {
		attribute_data = mln_engine.geometry_list_default(Symbol_Layout_Vertex, allocator),
		features = mln_engine.geometry_list_default(mln_engine.Feature_Row_Vertex, allocator),
		triangles = {indexes = make([dynamic]u16, allocator), segments = make([dynamic]Segment_Base, allocator)},
		map_triangles = {indexes = make([dynamic]u16, allocator), segments = make([dynamic]Segment_Base, allocator)},
		placed_symbols = make([dynamic]Placed_Symbol, allocator),
		pools = {
			lines = make([dynamic][2]i16, allocator),
			tile_distances = make([dynamic]f32, allocator),
			glyph_offsets = make([dynamic]f32, allocator),
		},
	}
}

// Returns memory from `allocator`; free it with `buffer_destroy`.
@(private, require_results)
buffer_clone :: proc(self: ^Buffer, allocator := context.allocator) -> Buffer {
	return {
		attribute_data = mln_engine.geometry_list_clone(&self.attribute_data, allocator),
		features = mln_engine.geometry_list_clone(&self.features, allocator),
		triangles = triangles_clone(&self.triangles, allocator),
		map_triangles = triangles_clone(&self.map_triangles, allocator),
		placed_symbols = slice.clone_to_dynamic(self.placed_symbols[:], allocator),
		pools = placed_symbol_pools_clone(&self.pools, allocator),
	}
}

@(private)
buffer_destroy :: proc(self: ^Buffer) {
	mln_engine.geometry_list_destroy(&self.attribute_data)
	mln_engine.geometry_list_destroy(&self.features)
	triangles_destroy(&self.triangles)
	triangles_destroy(&self.map_triangles)
	delete(self.placed_symbols)
	placed_symbol_pools_destroy(&self.pools)
	self^ = {}
}

// Triangles over a buffer's vertices, and the segments that draw them.
//
// Free them with `triangles_destroy`.
// derive(Wire)
@(private)
Triangles :: struct {
	// Three indices per triangle.
	indexes:  [dynamic]u16 `wire:"with=mln_wire.pod"`, // Owned.
	segments: [dynamic]Segment_Base, // Owned.
}

// Returns memory from `allocator`; free it with `triangles_destroy`.
@(private, require_results)
triangles_clone :: proc(self: ^Triangles, allocator := context.allocator) -> Triangles {
	return {
		indexes = slice.clone_to_dynamic(self.indexes[:], allocator),
		segments = slice.clone_to_dynamic(self.segments[:], allocator),
	}
}

@(private)
triangles_destroy :: proc(self: ^Triangles) {
	delete(self.indexes)
	delete(self.segments)
	self^ = {}
}

// The quads of `indexes`, the triangles in the order that placement chose, that
// `opacity` shows, or may show where it doesn't reach, with a range for each
// segment, even an empty one, so that a draw can still select its segment by
// number. Returns memory from `allocator`; free both with `delete`.
@(private, require_results)
triangles_visible_indexes :: proc(
	self: ^Triangles,
	indexes: []u16,
	opacity: []Symbol_Opacity_Vertex,
	allocator := context.allocator,
) -> (
	visible: [dynamic]u16,
	ranges: [dynamic]mln_engine.Draw_Range,
) {
	visible = make([dynamic]u16, 0, len(indexes), allocator)
	ranges = make([dynamic]mln_engine.Draw_Range, 0, len(self.segments), allocator)
	for &segment in self.segments {
		first := len(visible)
		start := min(segment.index_offset, len(indexes))
		count := min(segment.index_length, len(indexes) - start)
		quads := indexes[start:][:count]
		for len(quads) >= 6 {
			// All four vertices of a quad share the same fade.
			vertex := segment.vertex_offset + int(quads[0])
			if vertex >= len(opacity) || symbol_opacity_vertex_visible(opacity[vertex]) {
				append(&visible, ..quads[:6])
			}
			quads = quads[6:]
		}
		range := segment_base_range(&segment)
		range.first_index = u32(first)
		range.index_count = u32(len(visible) - first)
		append(&ranges, range)
	}
	return visible, ranges
}

// The geometry of a buffer's placed symbols, which they hold ranges of.
//
// Free them with `placed_symbol_pools_destroy`.
// derive(Wire)
@(private)
Placed_Symbol_Pools :: struct {
	// A `mln_style.Geometry_Coordinates`, spelled out as derive_gen reads no
	// alias of another package.
	lines:          [dynamic][2]i16, // Owned.
	tile_distances: [dynamic]f32 `wire:"with=mln_wire.pod"`, // Owned.
	glyph_offsets:  [dynamic]f32 `wire:"with=mln_wire.pod"`, // Owned.
}

// Returns memory from `allocator`; free it with `placed_symbol_pools_destroy`.
@(private, require_results)
placed_symbol_pools_clone :: proc(self: ^Placed_Symbol_Pools, allocator := context.allocator) -> Placed_Symbol_Pools {
	return {
		lines = slice.clone_to_dynamic(self.lines[:], allocator),
		tile_distances = slice.clone_to_dynamic(self.tile_distances[:], allocator),
		glyph_offsets = slice.clone_to_dynamic(self.glyph_offsets[:], allocator),
	}
}

@(private)
placed_symbol_pools_destroy :: proc(self: ^Placed_Symbol_Pools) {
	delete(self.lines)
	delete(self.tile_distances)
	delete(self.glyph_offsets)
	self^ = {}
}

// Borrowed: valid until the pools change, as the next two are.
@(private)
placed_symbol_pools_line :: proc(
	self: ^Placed_Symbol_Pools,
	symbol: ^Placed_Symbol,
) -> []mln_style.Geometry_Coordinate {
	return pool_range_of(symbol.line, self.lines[:])
}

@(private)
placed_symbol_pools_tile_distances :: proc(self: ^Placed_Symbol_Pools, symbol: ^Placed_Symbol) -> []f32 {
	return pool_range_of(symbol.tile_distances, self.tile_distances[:])
}

@(private)
placed_symbol_pools_glyph_offsets :: proc(self: ^Placed_Symbol_Pools, symbol: ^Placed_Symbol) -> []f32 {
	return pool_range_of(symbol.glyph_offsets, self.glyph_offsets[:])
}

// Whether any of the `count` opacity vertices from `offset` can draw. A
// range that placement hasn't filled yet counts as visible.
@(private)
has_visible_vertices :: proc(opacities: []Symbol_Opacity_Vertex, offset, count: int) -> bool {
	end, overflow := intrinsics.overflow_add(offset, count)
	if overflow || end > len(opacities) {
		return true
	}
	for vertex in opacities[offset:end] {
		if symbol_opacity_vertex_visible(vertex) {
			return true
		}
	}
	return false
}

// Whether the draw of `segment` of the triangles of icons that rotate
// with the map or not (`map_aligned`), one segment or nil for all of
// them, has any vertex in `opacities` that can draw.
@(private)
buffer_segment_has_visible_vertices :: proc(
	self: ^Buffer,
	opacities: []Symbol_Opacity_Vertex,
	map_aligned: bool,
	segment: Maybe(int),
) -> bool {
	visible :: proc(opacities: []Symbol_Opacity_Vertex, segment: Segment_Base) -> bool {
		return has_visible_vertices(opacities, segment.vertex_offset, segment.vertex_length)
	}
	segments_ := buffer_triangles(self, map_aligned).segments[:]
	if i, ok := segment.?; ok {
		return i >= len(segments_) || visible(opacities, segments_[i])
	}
	for base in segments_ {
		if visible(opacities, base) {
			return true
		}
	}
	return false
}

// The triangles of the icons that rotate with the map, or of the rest
// of the quads. Borrowed: valid while `self` lives.
@(private)
buffer_triangles :: proc(self: ^Buffer, map_aligned: bool) -> ^Triangles {
	return &self.map_triangles if map_aligned else &self.triangles
}

// Whether the buffer has icons that turn with the map and icons that
// don't, which draw segment by segment in the features' order.
@(private)
buffer_mixes_alignments :: proc(self: ^Buffer) -> bool {
	return len(self.triangles.segments) > 0 && len(self.map_triangles.segments) > 0
}

// Whether the buffer draws any triangles.
@(private)
buffer_has_triangles :: proc(self: ^Buffer) -> bool {
	return len(self.triangles.segments) > 0 || len(self.map_triangles.segments) > 0
}

// Synthesizes initial dynamic layout vertices at each symbol's anchor for
// static point labels or pre-placement uploads, avoiding storing a second
// copy on the bucket. Returns memory from `allocator`; free it with `delete`.
@(private)
buffer_default_dynamic_attributes :: proc(
	self: ^Buffer,
	allocator := context.allocator,
) -> []Symbol_Dynamic_Layout_Vertex {
	out := make(
		[dynamic]Symbol_Dynamic_Layout_Vertex,
		0,
		mln_engine.geometry_list_len(&self.attribute_data),
		allocator,
	)
	for placed in self.placed_symbols {
		vertex := symbol_bucket_dynamic_layout_attributes(placed.anchor_point, 0.0, 0.0)
		for _ in 0 ..< pool_range_len(placed.glyph_offsets) * 4 {
			append(&out, vertex)
		}
	}
	return out[:]
}

// The paint property binders of one layer. Free them with
// `paint_properties_destroy`.
// derive(Wire)
@(private)
Paint_Properties :: struct {
	icon_binders: Symbol_Icon_Binders, // Owned.
	text_binders: Symbol_Text_Binders, // Owned.
}

// Returns memory from `allocator`; free it with `paint_properties_destroy`.
@(private, require_results)
paint_properties_clone :: proc(self: ^Paint_Properties, allocator := context.allocator) -> Paint_Properties {
	return {
		icon_binders = symbol_icon_binders_clone(&self.icon_binders, allocator),
		text_binders = symbol_text_binders_clone(&self.text_binders, allocator),
	}
}

@(private)
paint_properties_destroy :: proc(self: ^Paint_Properties) {
	symbol_icon_binders_destroy(&self.icon_binders)
	symbol_text_binders_destroy(&self.text_binders)
	self^ = {}
}

// The filter of a bucket's layers that reads the camera, which placement
// evaluates the rest of (`mln_style.filter_camera_expression`) on the features
// of the bucket's symbols, as layout evaluated its tile part.
//
// Free what it holds with `camera_filter_destroy`. The holder of an owned
// `^Camera_Filter` frees the box after that.
// derive(Wire)
@(private)
Camera_Filter :: struct {
	filter:       mln_style.Filter, // Owned.
	// The source layer the symbols' features are in.
	source_layer: ^support.Shared_String `wire:"with=shared_string"`, // Strong.
	// The style's global state the layout read; nil without one.
	global_state: ^mln_style.Shared_Global_State_Map `wire:"with=optional_shared_global_state_map"`, // Strong.
}

// Shares the source layer and the global state. Returns memory from
// `allocator`; free it with `camera_filter_destroy`.
@(private, require_results)
camera_filter_clone :: proc(self: ^Camera_Filter, allocator := context.allocator) -> Camera_Filter {
	return {
		filter = mln_style.filter_clone(&self.filter, allocator),
		source_layer = support.arc_clone(self.source_layer),
		global_state = support.arc_clone(self.global_state),
	}
}

@(private)
camera_filter_destroy :: proc(self: ^Camera_Filter) {
	mln_style.filter_destroy(&self.filter)
	support.arc_release(self.source_layer)
	support.arc_release(self.global_state)
	self^ = {}
}

// The evaluated layout that a `Symbol_Layout` and its bucket share. Make one
// with `shared_symbol_layout_properties_create`; the last `support.arc_release`
// destroys the properties. Crosses threads.
@(private)
Shared_Symbol_Layout_Properties :: struct {
	using arc:                support.Arc,
	symbol_layout_properties: mln_style.Symbol_Layout_Properties(.Possibly_Evaluated), // Owned.
}

// One strong reference to `properties`, which it takes ownership of and whose
// memory came from `allocator`. Returns memory from `allocator`; release it
// with `support.arc_release`.
@(private, require_results)
shared_symbol_layout_properties_create :: proc(
	properties: mln_style.Symbol_Layout_Properties(.Possibly_Evaluated),
	allocator := context.allocator,
) -> ^Shared_Symbol_Layout_Properties {
	return support.arc_create(
		Shared_Symbol_Layout_Properties{symbol_layout_properties = properties},
		proc(self: ^Shared_Symbol_Layout_Properties) {
			mln_style.symbol_layout_properties_destroy(&self.symbol_layout_properties, self.allocator)
		},
		allocator,
	)
}

// The style of a bucket's symbol layers at its tile's zoom. Stack-built;
// `symbol_bucket_make` uses it up.
@(private)
Symbol_Bucket_Style :: struct {
	layout:            ^Shared_Symbol_Layout_Properties, // Strong.
	// Borrowed: valid until the bucket is made, as the two sizes are.
	paint_properties:  ^mln_style.Sorted_Map(string, ^mln_engine.Evaluated_Layer(mln_style.Symbol)),
	text_size:         ^mln_style.Property_Value(f32), // Borrowed: valid until the bucket is made.
	icon_size:         ^mln_style.Property_Value(f32), // Borrowed: valid until the bucket is made.
	zoom:              f32,
	canonical:         mln_style.Canonical_Tile_ID,
	tile_pixel_ratio:  f32,
	leader_id:         ^support.Shared_String, // Strong.
	source_layer_name: ^support.Shared_String, // Strong.
	// nil without one. The box is from the bucket's allocator.
	camera_filter:     ^Camera_Filter, // Owned.
}

// What layout found of a bucket's symbols that drawing and placement read.
@(private)
Symbol_Layout_Flags :: struct {
	icons_need_linear:        bool,
	sort_features_by_y:       bool,
	text_images:              mln_engine.Text_Images,
	allow_vertical_placement: bool,
	placement_modes:          [dynamic]mln_style.Text_Writing_Mode_Type, // Owned.
}

// One-shot flag set when a `Symbol_Bucket` comes from a tile reload rather
// than its first load, cleared on its first committed placement so it skips
// fade-in only once for its lifetime.
@(private)
Just_Reloaded :: struct {
	reloaded: bool, // atomic
}

@(private, require_results)
just_reloaded_make :: proc(reloaded: bool) -> Just_Reloaded {
	return {reloaded = reloaded}
}

@(private, require_results)
just_reloaded_get :: proc(self: ^Just_Reloaded) -> bool {
	return sync.atomic_load_explicit(&self.reloaded, .Relaxed)
}

@(private)
just_reloaded_clear :: proc(self: ^Just_Reloaded) {
	sync.atomic_store_explicit(&self.reloaded, false, .Relaxed)
}

@(private, require_results)
just_reloaded_clone :: proc(self: ^Just_Reloaded) -> Just_Reloaded {
	return just_reloaded_make(just_reloaded_get(self))
}

@(private)
just_reloaded_write :: proc(self: ^Just_Reloaded, w: ^mln_wire.Writer) {
	reloaded := just_reloaded_get(self)
	mln_wire.bool_write(&reloaded, w)
}

@(private)
just_reloaded_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Just_Reloaded {
	return just_reloaded_make(mln_wire.bool_read(bool, r) or_return), true
}

// The proc pair behind `wire:"with=shared_string"`: the text, as a string
// crosses. The tag names it, as `mln_wire`'s groups have no proc for a pointer
// type.
@(private)
shared_string_write :: proc(self: ^^support.Shared_String, w: ^mln_wire.Writer) {
	text := support.shared_string_text(self^)
	mln_wire.string_write(&text, w)
}

// Reads what `shared_string_write` wrote: a new strong reference, from
// `context.allocator`.
@(private)
shared_string_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == ^support.Shared_String {
	text := mln_wire.string_read(string, r) or_return
	defer delete(text)
	return support.shared_string_create(text), true
}

// The proc pair behind `wire:"with=optional_shared_global_state_map"`: whether
// there is one, then the map in full.
@(private)
optional_shared_global_state_map_write :: proc(self: ^^mln_style.Shared_Global_State_Map, w: ^mln_wire.Writer) {
	if self^ == nil {
		mln_wire.writer_push(w, 0)
		return
	}
	mln_wire.writer_push(w, 1)
	mln_style.sorted_map_write(&self^.global_state_map, w)
}

// Reads what `optional_shared_global_state_map_write` wrote: a new strong
// reference, from `context.allocator`, or nil.
@(private)
optional_shared_global_state_map_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	^mln_style.Shared_Global_State_Map {
	switch mln_wire.reader_byte(r) or_return {
	case 0:
		return nil, true
	case 1:
		global_state_map := mln_style.sorted_map_read(mln_style.Global_State_Map, r) or_return
		// The wire's map drops nothing, as `mln_style.value_object_make`'s does.
		global_state_map.destroy_k = mln_style.value_object_destroy_key
		global_state_map.destroy_v = mln_style.value_object_destroy_value
		return support.arc_create(
				mln_style.Shared_Global_State_Map{global_state_map = global_state_map},
				mln_style.shared_global_state_map_destroy,
			),
			true
	case:
		mln_wire.reader_fail(r, "invalid option")
	}
	return
}

// The proc pair behind `wire:"with=shared_symbol_layout_properties"`: the
// properties in full.
@(private)
shared_symbol_layout_properties_write :: proc(self: ^^Shared_Symbol_Layout_Properties, w: ^mln_wire.Writer) {
	mln_style.symbol_layout_properties_write(&self^.symbol_layout_properties, w)
}

// Reads what `shared_symbol_layout_properties_write` wrote: a new strong
// reference, from `context.allocator`.
@(private)
shared_symbol_layout_properties_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	^Shared_Symbol_Layout_Properties {
	properties := mln_style.symbol_layout_properties_read(
		mln_style.Symbol_Layout_Properties(.Possibly_Evaluated),
		r,
	) or_return
	return shared_symbol_layout_properties_create(properties), true
}

// An empty map for a bucket's `paint_properties`, which owns its ids and
// binders. Returns memory from `allocator`; free it with
// `mln_style.sorted_map_destroy`.
@(private = "file", require_results)
symbol_bucket_paint_properties_make :: proc(
	allocator := context.allocator,
) -> mln_style.Sorted_Map(string, Paint_Properties) {
	return mln_style.sorted_map_make(
		string,
		Paint_Properties,
		proc(id: ^string) {delete(id^)},
		paint_properties_destroy,
		allocator = allocator,
	)
}

// The proc pair behind `wire:"with=symbol_bucket_paint_properties"`: the map's
// length, then each id and its binders. style's `sorted_map_write` doesn't know
// this package's `Paint_Properties`.
@(private)
symbol_bucket_paint_properties_write :: proc(
	self: ^mln_style.Sorted_Map(string, Paint_Properties),
	w: ^mln_wire.Writer,
) {
	mln_wire.write_varint(w, u64(mln_style.sorted_map_len(self)))
	it := mln_style.sorted_map_iter(self)
	for id, paint in mln_style.sorted_map_iter_next(&it) {
		id := id
		mln_wire.string_write(&id, w)
		paint_properties_write(paint, w)
	}
}

// Reads what `symbol_bucket_paint_properties_write` wrote, into a map from
// `context.allocator` that owns its ids and binders. Free it with
// `mln_style.sorted_map_destroy`.
@(private)
symbol_bucket_paint_properties_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	mln_style.Sorted_Map(string, Paint_Properties) {
	count := mln_wire.reader_length(r) or_return
	paint_properties := symbol_bucket_paint_properties_make()
	defer if !ok {
		mln_style.sorted_map_destroy(&paint_properties)
	}
	for _ in 0 ..< count {
		id := mln_wire.string_read(string, r) or_return
		paint, paint_ok := paint_properties_read(Paint_Properties, r)
		if !paint_ok {
			delete(id)
			return
		}
		if old, replaced := mln_style.sorted_map_insert(&paint_properties, id, paint); replaced {
			paint_properties_destroy(&old)
		}
	}
	return paint_properties, true
}

// The proc pair behind `wire:"with=optional_camera_filter"`: whether there is
// one, then the filter.
@(private)
optional_camera_filter_write :: proc(self: ^^Camera_Filter, w: ^mln_wire.Writer) {
	if self^ == nil {
		mln_wire.writer_push(w, 0)
		return
	}
	mln_wire.writer_push(w, 1)
	camera_filter_write(self^, w)
}

// Reads what `optional_camera_filter_write` wrote, into a box from
// `context.allocator`, or nil.
@(private)
optional_camera_filter_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	^Camera_Filter {
	switch mln_wire.reader_byte(r) or_return {
	case 0:
		return nil, true
	case 1:
		return new_clone(camera_filter_read(Camera_Filter, r) or_return), true
	case:
		mln_wire.reader_fail(r, "invalid option")
	}
	return
}

// The symbols of a tile for a group of layers, and the buffers that draw them.
// Free it with `symbol_bucket_destroy`.
// derive(Wire)
@(private)
Symbol_Bucket :: struct {
	// What the size binders' expressions and the camera filter's box are from.
	allocator:                runtime.Allocator,
	layout:                   ^Shared_Symbol_Layout_Properties `wire:"with=shared_symbol_layout_properties"`, // Strong.
	bucket_leader_id:         ^support.Shared_String `wire:"with=shared_string"`, // Strong.
	source_layer_name:        ^support.Shared_String `wire:"with=shared_string"`, // Strong.

	// Flags
	icons_need_linear:        bool,
	sort_features_by_y:       bool,
	text_images:              mln_engine.Text_Images,
	sort_key_ranges:          [dynamic]Sort_Key_Range, // Owned.
	// Owned, with its ids.
	paint_properties:         mln_style.Sorted_Map(
		string,
		Paint_Properties,
	) `wire:"with=symbol_bucket_paint_properties"`,
	text_size_binder:         Symbol_Size_Binder, // Owned.
	icon_size_binder:         Symbol_Size_Binder, // Owned.
	tile_pixel_ratio:         f32,
	// The highest `symbol-height-offset` of the bucket's symbols, in meters.
	max_height_offset:        f32,
	allow_vertical_placement: bool,
	placement_modes:          [dynamic]mln_style.Text_Writing_Mode_Type, // Owned.
	// The filter of the bucket's layers, where it reads the camera; else nil.
	camera_filter:            ^Camera_Filter `wire:"with=optional_camera_filter"`, // Owned.
	// One-shot reload flag; true when this bucket came from a tile reload and
	// cleared on its first committed placement.
	just_reloaded:            Just_Reloaded,
	symbol_instances:         [dynamic]Symbol_Instance, // Owned.
	symbol_instance_pools:    Symbol_Instance_Pools, // Owned.
	text:                     Buffer, // Owned.
	icon:                     Buffer, // Owned.
	sdf_icon:                 Buffer, // Owned.
}

// Shares the layout, the leader's id and the source layer's name. Returns memory from `allocator`; free
// it with `symbol_bucket_destroy`.
@(private, require_results)
symbol_bucket_clone :: proc(self: ^Symbol_Bucket, allocator := context.allocator) -> Symbol_Bucket {
	symbol_instances := make([dynamic]Symbol_Instance, 0, len(self.symbol_instances), allocator)
	for &symbol in self.symbol_instances {
		append(&symbol_instances, symbol_instance_clone(&symbol, allocator))
	}
	return {
		allocator = allocator,
		layout = support.arc_clone(self.layout),
		bucket_leader_id = support.arc_clone(self.bucket_leader_id),
		source_layer_name = support.arc_clone(self.source_layer_name),
		icons_need_linear = self.icons_need_linear,
		sort_features_by_y = self.sort_features_by_y,
		text_images = self.text_images,
		sort_key_ranges = slice.clone_to_dynamic(self.sort_key_ranges[:], allocator),
		paint_properties = mln_style.sorted_map_clone(
			&self.paint_properties,
			proc(id: ^string, allocator: runtime.Allocator) -> string {return strings.clone(id^, allocator)},
			proc(paint: ^Paint_Properties, allocator: runtime.Allocator) -> Paint_Properties {
				return paint_properties_clone(paint, allocator)
			},
			allocator,
		),
		text_size_binder = symbol_size_binder_clone(&self.text_size_binder, allocator),
		icon_size_binder = symbol_size_binder_clone(&self.icon_size_binder, allocator),
		tile_pixel_ratio = self.tile_pixel_ratio,
		max_height_offset = self.max_height_offset,
		allow_vertical_placement = self.allow_vertical_placement,
		placement_modes = slice.clone_to_dynamic(self.placement_modes[:], allocator),
		camera_filter = new_clone(camera_filter_clone(self.camera_filter, allocator), allocator) if self.camera_filter != nil else nil,
		just_reloaded = just_reloaded_clone(&self.just_reloaded),
		symbol_instances = symbol_instances,
		symbol_instance_pools = symbol_instance_pools_clone(&self.symbol_instance_pools, allocator),
		text = buffer_clone(&self.text, allocator),
		icon = buffer_clone(&self.icon, allocator),
		sdf_icon = buffer_clone(&self.sdf_icon, allocator),
	}
}

@(private)
symbol_bucket_destroy :: proc(self: ^Symbol_Bucket) {
	// The zero value has no allocator, nor anything to free to it.
	allocator := self.allocator if self.allocator.procedure != nil else context.allocator
	support.arc_release(self.layout)
	support.arc_release(self.bucket_leader_id)
	support.arc_release(self.source_layer_name)
	delete(self.sort_key_ranges)
	mln_style.sorted_map_destroy(&self.paint_properties)
	symbol_size_binder_destroy(&self.text_size_binder, allocator)
	symbol_size_binder_destroy(&self.icon_size_binder, allocator)
	delete(self.placement_modes)
	if self.camera_filter != nil {
		camera_filter_destroy(self.camera_filter)
		free(self.camera_filter, allocator)
	}
	support.destroy_list(&self.symbol_instances, symbol_instance_destroy)
	symbol_instance_pools_destroy(&self.symbol_instance_pools)
	buffer_destroy(&self.text)
	buffer_destroy(&self.icon)
	buffer_destroy(&self.sdf_icon)
	self^ = {}
}

// Takes ownership of every argument, `style`'s references and camera filter
// included. Returns memory from `allocator`, which the camera filter's box
// must come from; free it with `symbol_bucket_destroy`.
@(private, require_results)
symbol_bucket_make :: proc(
	style: Symbol_Bucket_Style,
	flags: Symbol_Layout_Flags,
	symbol_instances: [dynamic]Symbol_Instance,
	symbol_instance_pools: Symbol_Instance_Pools,
	sort_key_ranges: [dynamic]Sort_Key_Range,
	allocator := context.allocator,
) -> Symbol_Bucket {
	// The binders take `context.allocator`.
	context.allocator = allocator
	icon_size := mln_style.property_value_as_expression(style.icon_size)
	icon_size_data_driven_or_zoom :=
		icon_size != nil && (!icon_size.base.is_feature_constant || !icon_size.base.is_zoom_constant)
	binders := symbol_bucket_paint_properties_make()
	it := mln_style.sorted_map_iter(style.paint_properties)
	for id, properties in mln_style.sorted_map_iter_next(&it) {
		evaluated := &properties^.paint
		if !mln_style.sorted_map_contains_key(&binders, id) {
			mln_style.sorted_map_insert(
				&binders,
				strings.clone(id),
				Paint_Properties {
					icon_binders = symbol_icon_binders_make(evaluated, style.zoom),
					text_binders = symbol_text_binders_make(evaluated, style.zoom),
				},
			)
		}
	}
	return {
		allocator = allocator,
		layout = style.layout,
		bucket_leader_id = style.leader_id,
		source_layer_name = style.source_layer_name,
		icons_need_linear = flags.icons_need_linear || icon_size_data_driven_or_zoom,
		sort_features_by_y = flags.sort_features_by_y,
		text_images = flags.text_images,
		sort_key_ranges = sort_key_ranges,
		paint_properties = binders,
		text_size_binder = symbol_size_binder_make(
			f64(style.zoom),
			style.canonical,
			style.text_size,
			mln_style.SYMBOL_LAYOUT_PROPERTIES_DEFAULT_TEXT_SIZE,
		),
		icon_size_binder = symbol_size_binder_make(
			f64(style.zoom),
			style.canonical,
			style.icon_size,
			mln_style.SYMBOL_LAYOUT_PROPERTIES_DEFAULT_ICON_SIZE,
		),
		tile_pixel_ratio = style.tile_pixel_ratio,
		max_height_offset = max_height_offset(symbol_instances[:]),
		allow_vertical_placement = flags.allow_vertical_placement,
		placement_modes = flags.placement_modes,
		camera_filter = style.camera_filter,
		symbol_instances = symbol_instances,
		symbol_instance_pools = symbol_instance_pools,
		text = buffer_default(),
		icon = buffer_default(),
		sdf_icon = buffer_default(),
	}
}

// Whether the bucket has any text or icons to draw.
@(private, require_results)
symbol_bucket_has_data :: proc(self: ^Symbol_Bucket) -> bool {
	return(
		symbol_bucket_has_text_data(self) ||
		symbol_bucket_has_icon_data(self) ||
		symbol_bucket_has_sdf_icon_data(self) \
	)
}

@(private)
symbol_bucket_has_text_data :: proc(self: ^Symbol_Bucket) -> bool {
	return buffer_has_triangles(&self.text)
}

@(private)
symbol_bucket_has_icon_data :: proc(self: ^Symbol_Bucket) -> bool {
	return buffer_has_triangles(&self.icon)
}

@(private)
symbol_bucket_has_sdf_icon_data :: proc(self: ^Symbol_Bucket) -> bool {
	return buffer_has_triangles(&self.sdf_icon)
}

@(private)
symbol_bucket_has_format_section_overrides :: proc(self: ^Symbol_Bucket) -> bool {
	text_field := &self.layout.symbol_layout_properties.text_field
	return mln_style.symbol_layer_paint_property_overrides_has_overrides(
		mln_style.evaluated_as_formatted_value(text_field),
	)
}

@(private)
symbol_bucket_has_variable_text_anchors :: proc(self: ^Symbol_Bucket) -> bool {
	layout := &self.layout.symbol_layout_properties
	// A value that differs by feature may have offsets for some. The variant is
	// the lent value that `mln_style.evaluated_constant` copies.
	offsets, constant := &layout.text_variable_anchor_offset.(mln_style.Variable_Anchor_Offset_Collection)
	has_text_variable_anchor_offset := !constant || !mln_style.variable_anchor_offset_collection_is_empty(offsets)
	return has_text_variable_anchor_offset || len(mln_style.evaluated_uniform(&layout.text_variable_anchor)) > 0
}

// The indices into `symbol_instances` of a sort key range, or all
// `count` of them if `range` is nil or invalid. The bucket's view of its sort
// key ranges, though it reads nothing of `self`.
@(private)
symbol_bucket_symbols_in :: proc(self: ^Symbol_Bucket, range: ^Sort_Key_Range, count: int) -> support.Range(int) {
	if range != nil && range.start < range.end && range.end <= count {
		return {range.start, range.end}
	}
	return {0, count}
}

// The layout vertex of `corner` of `quad`, of a symbol at `anchor`
// whose size is `size`, `height_offset` meters up.
@(private, require_results)
symbol_bucket_layout_vertex :: proc(
	anchor: [2]f32,
	quad: ^Symbol_Quad,
	corner: Quad_Corner,
	size: mln_style.Range(f32),
	height_offset: f32,
) -> Symbol_Layout_Vertex {
	pack :: proc(size: f32) -> u16 {
		return min(MAX_PACKED_SIZE, support.saturating_cast(u16, size * f32(SIZE_PACK_FACTOR)))
	}
	offset, tex, pixel_offset := corner.offset, corner.tex, corner.pixel_offset
	// Whether the quad samples the atlas of glyphs, as opposed to that of icons, where
	// color glyphs and the images within a text are too.
	glyph_atlas := false
	a3: [4]i16
	switch paint in quad.paint {
	case Quad_Paint_Icon:
		a3 = {
			support.saturating_cast(i16, pixel_offset.x * 16.0),
			support.saturating_cast(i16, pixel_offset.y * 16.0),
			support.saturating_cast(i16, quad.min_font_scale.x * 256.0),
			support.saturating_cast(i16, quad.min_font_scale.y * 256.0),
		}
	case Quad_Paint_Inline_Sdf:
		// Zero planes mean a distance field. The third number has the image's scale
		// in text units; the field already counts the pixel density.
		a3[2] = support.saturating_cast(i16, max(support.round(paint.scale * 256.0), 1.0))
	case mln_engine.Glyph_Paint:
		glyph_atlas = !mln_engine.glyph_paint_is_color(paint)
		if paint != mln_engine.GLYPH_PAINT_OUTLINE {
			// The plane types and the padded height of one plane.
			planes := mln_engine.glyph_paint_planes(paint)
			a3 = {i16(planes & 0x7fff), i16(planes >> 15), i16(quad.tex.h), 0}
			break
		}
		// The inward diagonal in both rotated label and atlas space. The shader can
		// trim 5.25 of the six layout units for each fill and halo, leaving one texel
		// for filtering at 32 px/em.
		x: i16 = 1 if tex[0] == quad.tex.x else -1
		y: i16 = 1 if tex[1] == quad.tex.y else -1
		dx := (quad.tr - quad.tl) * (f32(x) / f32(quad.tex.w))
		dy := (quad.bl - quad.tl) * (f32(y) / f32(quad.tex.h))
		inset := (dx + dy) * 2048.0
		a3 = {
			support.saturating_cast(i16, support.round(inset.x)),
			support.saturating_cast(i16, support.round(inset.y)),
			x,
			y,
		}
	}
	return {
		// The position and the offset share an attribute, as some
		// devices take only eight.
		a1 = {
			support.saturating_cast(i16, anchor.x),
			support.saturating_cast(i16, anchor.y),
			// In 1/32 pixels.
			support.saturating_cast(i16, support.round(offset.x * 32.0)),
			support.saturating_cast(i16, support.round((offset.y + quad.glyph_offset.y) * 32.0)),
		},
		a2 = {tex[0], tex[1], (pack(size.min) << 1) + u16(glyph_atlas), pack(size.max)},
		a3 = a3,
		a4 = {quad.tex.x, quad.tex.y},
		a5 = height_offset,
	}
}

@(private, require_results)
symbol_bucket_dynamic_layout_attributes :: proc(
	anchor_point: [2]f32,
	label_angle: f32,
	height: f32,
) -> Symbol_Dynamic_Layout_Vertex {
	return {a1 = {anchor_point.x, anchor_point.y, label_angle, height}}
}

@(private, require_results)
symbol_bucket_opacity_attributes :: proc(placed: bool, opacity: f32) -> Symbol_Opacity_Vertex {
	return {a1 = {f32((u32(support.saturating_cast(u8, opacity * 127.0)) << 1) | u32(placed))}}
}

// The highest `symbol-height-offset` of `symbol_instances`, and 0 for none.
@(private, require_results)
max_height_offset :: proc(symbol_instances: []Symbol_Instance) -> f32 {
	highest := f32(0.0)
	for &symbol in symbol_instances {
		highest = support.max_num(highest, symbol.height_offset)
	}
	return highest
}

// Adds the two triangles of each quad of `placed_symbol`.
@(private)
add_placed_symbol :: proc(triangles: ^[dynamic]u16, placed_symbol: ^Placed_Symbol) {
	start := placed_symbol.start_index
	end := start + pool_range_len(placed_symbol.glyph_offsets) * 4
	for quad := start; quad < end; quad += 4 {
		a, b, c_, d := u16(quad), u16(quad + 1), u16(quad + 2), u16(quad + 3)
		append(triangles, a, b, c_, b, c_, d)
	}
}

// Returns the indices of `symbol_instances`, sorted by viewport Y at
// `angle`, then by descending data feature index. Equal keys keep their
// index order.
//
// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
symbols_by_viewport_y :: proc(
	symbol_instances: []Symbol_Instance,
	angle: f32,
	allocator := context.allocator,
) -> []int {
	result := make([dynamic]int, allocator)
	symbols_by_viewport_y_into(symbol_instances, angle, &result)
	return result[:]
}

// `symbols_by_viewport_y`, into `result`, which it clears first.
@(private)
symbols_by_viewport_y_into :: proc(symbol_instances: []Symbol_Instance, angle: f32, result: ^[dynamic]int) {
	clear(result)
	reserve(result, len(symbol_instances))
	for i in 0 ..< len(symbol_instances) {
		append(result, i)
	}
	Order :: struct {
		symbol_instances: []Symbol_Instance,
		sin:              f32,
		cos:              f32,
	}
	viewport_y :: proc(order: ^Order, symbol: ^Symbol_Instance) -> i64 {
		p := symbol.anchor.point
		return support.saturating_cast(i64, support.round(order.sin * p.x + order.cos * p.y))
	}
	order := Order {
		symbol_instances = symbol_instances,
	}
	order.sin, order.cos = support.sin_cos(angle)
	// Ties keep the symbols' order, as a stable sort would, without its
	// buffer.
	support.sort_unstable_by_with_data(result[:], proc(i, j: int, data: rawptr) -> bool {
			order := (^Order)(data)
			a, b := &order.symbol_instances[i], &order.symbol_instances[j]
			a_y, b_y := viewport_y(order, a), viewport_y(order, b)
			if a_y != b_y {
				return a_y < b_y
			}
			if a.data_feature_index != b.data_feature_index {
				return a.data_feature_index > b.data_feature_index
			}
			return i < j
		}, &order)
}

// The bucket type that `symbol_layout_type` builds. `min_elevation` is nil,
// which stands for 0.
@(private, rodata)
symbol_bucket_type := mln_engine.Bucket_Type(Symbol_Bucket) {
	upload = symbol_bucket_upload,
	max_elevation = symbol_bucket_max_elevation,
	render_passes = symbol_bucket_render_passes,
	clone = proc(self: ^Symbol_Bucket) -> Symbol_Bucket {return symbol_bucket_clone(self)},
	destroy = symbol_bucket_destroy,
	write = symbol_bucket_write,
	read = proc(r: ^mln_wire.Reader) -> (value: Symbol_Bucket, ok: bool) {return symbol_bucket_read(Symbol_Bucket, r)},
}

@(private = "file")
symbol_bucket_upload :: proc(self: ^Symbol_Bucket, up: ^mln_engine.Upload) {
	for buffer in ([3]^Buffer{&self.text, &self.icon, &self.sdf_icon}) {
		mln_engine.upload_list(up, &buffer.attribute_data)
		if !mln_engine.geometry_list_is_empty(&buffer.features) {
			mln_engine.upload_list(up, &buffer.features)
		}
	}
	it := mln_style.sorted_map_iter(&self.paint_properties)
	for layer_id, paint in mln_style.sorted_map_iter_next(&it) {
		mln_engine.upload_paint_rows(up, layer_id, &paint.icon_binders, &symbol_icon_binders_type)
		mln_engine.upload_paint_rows(up, layer_id, &paint.text_binders, &symbol_text_binders_type)
	}
}

@(private = "file")
symbol_bucket_render_passes :: proc(
	self: ^Symbol_Bucket,
	erased: ^mln_engine.Erased_Evaluated_Layer,
) -> mln_engine.Passes {
	layer, ok := mln_engine.as_evaluated_layer(mln_style.Symbol, erased)
	if !ok {
		return {}
	}
	// A font's own colors remain visible even with a transparent `text-color`.
	if self.text_images == .Fixed_Color && mln_style.evaluated_constant_or(&layer.paint.text_opacity, 1.0) > 0.0 {
		return layer.render_passes + {.Translucent}
	}
	return layer.render_passes
}

@(private = "file")
symbol_bucket_max_elevation :: proc(self: ^Symbol_Bucket) -> f32 {
	return self.max_height_offset
}
