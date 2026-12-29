package mln_third_party_read_fonts

// Color glyph extents computed from what the glyph paints.
//
// Provides a `Paint_Sink` that tracks the transform and clip stacks and
// takes the union of the clips of all fills, as HarfBuzz's
// `hb-paint-extents` does. A fill clipped to an outline is measured by the
// control box of that outline.

import "mln:support"
import font_types "mln:third_party/font_types"

// The area covered by a clip or by the paint inside it.
@(private)
Bounds :: union #no_nil {
	// The whole plane, because no clip has been pushed.
	Bounds_Unbounded,
	// A box with nonzero area.
	font_types.Bounding_Box(f32),
	// No area.
	Bounds_Empty,
}

@(private)
Bounds_Unbounded :: struct {}

@(private)
Bounds_Empty :: struct {}

// Creates bounds from a box, or `Bounds_Empty` if the box has no area.
//
// HarfBuzz treats a box with no width or height as empty.
@(private)
bounds_of :: proc(bounds: font_types.Bounding_Box(f32)) -> Bounds {
	if bounds.x_min < bounds.x_max && bounds.y_min < bounds.y_max {
		return bounds
	}
	return Bounds_Empty{}
}

// Expands to also cover `other`.
@(private)
bounds_union :: proc(self: ^Bounds, other: Bounds) {
	switch b in other {
	case Bounds_Unbounded:
		self^ = Bounds_Unbounded{}
	case font_types.Bounding_Box(f32):
		switch a in self^ {
		case Bounds_Empty:
			self^ = other
		case font_types.Bounding_Box(f32):
			self^ = font_types.Bounding_Box(f32) {
				x_min = support.min_num(a.x_min, b.x_min),
				y_min = support.min_num(a.y_min, b.y_min),
				x_max = support.max_num(a.x_max, b.x_max),
				y_max = support.max_num(a.y_max, b.y_max),
			}
		case Bounds_Unbounded:
		}
	case Bounds_Empty:
	}
}

// Shrinks to the area also covered by `other`.
@(private)
bounds_intersect :: proc(self: ^Bounds, other: Bounds) {
	switch b in other {
	case Bounds_Empty:
		self^ = Bounds_Empty{}
	case font_types.Bounding_Box(f32):
		switch a in self^ {
		case Bounds_Unbounded:
			self^ = other
		case font_types.Bounding_Box(f32):
			self^ = bounds_of(
				{
					x_min = support.max_num(a.x_min, b.x_min),
					y_min = support.max_num(a.y_min, b.y_min),
					x_max = support.min_num(a.x_max, b.x_max),
					y_max = support.min_num(a.y_max, b.y_max),
				},
			)
		case Bounds_Empty:
		}
	case Bounds_Unbounded:
	}
}

// Returns the bounding box of the corners of `bounds` after applying
// `transform`.
@(private)
transform_bounds :: proc(
	transform: ^font_types.Matrix(f32),
	bounds: font_types.Bounding_Box(f32),
) -> font_types.Bounding_Box(f32) {
	corners: [4]font_types.Point(f32)
	corners[0].x, corners[0].y = font_types.matrix_transform(transform, bounds.x_min, bounds.y_min)
	corners[1].x, corners[1].y = font_types.matrix_transform(transform, bounds.x_max, bounds.y_min)
	corners[2].x, corners[2].y = font_types.matrix_transform(transform, bounds.x_min, bounds.y_max)
	corners[3].x, corners[3].y = font_types.matrix_transform(transform, bounds.x_max, bounds.y_max)
	first := corners[0]
	transformed := font_types.Bounding_Box(f32) {
		x_min = first.x,
		y_min = first.y,
		x_max = first.x,
		y_max = first.y,
	}
	for corner in corners[1:] {
		transformed = {
			x_min = support.min_num(transformed.x_min, corner.x),
			y_min = support.min_num(transformed.y_min, corner.y),
			x_max = support.max_num(transformed.x_max, corner.x),
			y_max = support.max_num(transformed.y_max, corner.y),
		}
	}
	return transformed
}

// A sink that paints nothing and measures what would have been painted.
//
// Its stacks live on `context.temp_allocator`, so it has nothing to destroy.
@(private)
Bounds_Sink :: struct {
	paint_sink: Paint_Sink,
	outlines:   Outline_Glyphs,
	// The transformation matrix at each depth. The last one is current.
	transforms: [dynamic]font_types.Matrix(f32),
	// The clip at each depth, in root coordinates. The last one is current.
	clips:      [dynamic]Bounds,
	// The area painted by each open layer. The last one is current.
	groups:     [dynamic]Bounds,
}

// Its stacks come from `context.temp_allocator`.
@(private)
bounds_sink_make :: proc(outlines: Outline_Glyphs) -> Bounds_Sink {
	sink := Bounds_Sink {
		paint_sink = {vtable = &bounds_sink_vtable},
		outlines = outlines,
		transforms = make([dynamic]font_types.Matrix(f32), 0, 8, context.temp_allocator),
		clips = make([dynamic]Bounds, 0, 8, context.temp_allocator),
		groups = make([dynamic]Bounds, 0, 8, context.temp_allocator),
	}
	append(&sink.transforms, font_types.matrix_identity(f32))
	append(&sink.clips, Bounds_Unbounded{})
	append(&sink.groups, Bounds_Empty{})
	return sink
}

// Returns the bounding box of everything painted, or an empty box at
// the origin if nothing was painted.
@(private)
bounds_sink_bounds :: proc(self: ^Bounds_Sink) -> font_types.Bounding_Box(f32) {
	if len(self.groups) == 0 {
		return {}
	}
	return self.groups[len(self.groups) - 1].(font_types.Bounding_Box(f32)) or_else {}
}

@(private = "file")
bounds_sink_current_transform :: proc(self: ^Bounds_Sink) -> font_types.Matrix(f32) {
	if len(self.transforms) == 0 {
		return font_types.matrix_identity(f32)
	}
	return self.transforms[len(self.transforms) - 1]
}

@(private = "file")
bounds_sink_current_clip :: proc(self: ^Bounds_Sink) -> Bounds {
	if len(self.clips) == 0 {
		return Bounds_Unbounded{}
	}
	return self.clips[len(self.clips) - 1]
}

// Clips to `bounds`, given in the current coordinate space.
@(private = "file")
bounds_sink_push_clip :: proc(self: ^Bounds_Sink, bounds: Bounds) {
	clip := bounds_sink_current_clip(self)
	bounds_intersect(&clip, bounds)
	append(&self.clips, clip)
}

// Records a fill of the current clip.
@(private = "file")
bounds_sink_paint :: proc(self: ^Bounds_Sink) {
	clip := bounds_sink_current_clip(self)
	if len(self.groups) > 0 {
		bounds_union(&self.groups[len(self.groups) - 1], clip)
	}
}

// `pop_layer` is left out: only `pop_layer_with_mode` is called.
@(private = "file", rodata)
bounds_sink_vtable := Paint_Sink_VTable {
	push_transform      = bounds_sink_push_transform,
	pop_transform       = bounds_sink_pop_transform,
	push_clip_glyph     = bounds_sink_push_clip_glyph,
	push_clip_box       = bounds_sink_push_clip_box,
	pop_clip            = bounds_sink_pop_clip,
	fill                = bounds_sink_fill,
	push_layer          = bounds_sink_push_layer,
	pop_layer_with_mode = bounds_sink_pop_layer_with_mode,
}

@(private = "file")
bounds_sink_push_transform :: proc(sink: ^Paint_Sink, transform: font_types.Matrix(f32)) {
	self := container_of(sink, Bounds_Sink, "paint_sink")
	append(&self.transforms, font_types.matrix_mul(bounds_sink_current_transform(self), transform))
}

@(private = "file")
bounds_sink_pop_transform :: proc(sink: ^Paint_Sink) {
	self := container_of(sink, Bounds_Sink, "paint_sink")
	if len(self.transforms) > 1 {
		pop(&self.transforms)
	}
}

@(private = "file")
bounds_sink_push_clip_glyph :: proc(sink: ^Paint_Sink, glyph: font_types.Glyph_Id) {
	self := container_of(sink, Bounds_Sink, "paint_sink")
	// The outline's control box, as a drawn glyph is measured.
	bounds: Bounds = Bounds_Empty{}
	if outline, ok := outline_glyphs_get(&self.outlines, glyph); ok {
		if control_box, is_drawn, err := outline_glyph_control_box(&outline); err == .None && is_drawn {
			transform := bounds_sink_current_transform(self)
			bounds = bounds_of(transform_bounds(&transform, control_box))
		}
	}
	bounds_sink_push_clip(self, bounds)
}

@(private = "file")
bounds_sink_push_clip_box :: proc(sink: ^Paint_Sink, clip_box: font_types.Bounding_Box(f32)) {
	self := container_of(sink, Bounds_Sink, "paint_sink")
	transform := bounds_sink_current_transform(self)
	bounds := bounds_of(transform_bounds(&transform, clip_box))
	bounds_sink_push_clip(self, bounds)
}

@(private = "file")
bounds_sink_pop_clip :: proc(sink: ^Paint_Sink) {
	self := container_of(sink, Bounds_Sink, "paint_sink")
	if len(self.clips) > 1 {
		pop(&self.clips)
	}
}

@(private = "file")
bounds_sink_fill :: proc(sink: ^Paint_Sink, brush: Brush) {
	bounds_sink_paint(container_of(sink, Bounds_Sink, "paint_sink"))
}

@(private = "file")
bounds_sink_push_layer :: proc(sink: ^Paint_Sink, composite_mode: Composite_Mode) {
	self := container_of(sink, Bounds_Sink, "paint_sink")
	append(&self.groups, Bounds_Empty{})
}

@(private = "file")
bounds_sink_pop_layer_with_mode :: proc(sink: ^Paint_Sink, composite_mode: Composite_Mode) {
	self := container_of(sink, Bounds_Sink, "paint_sink")
	if len(self.groups) < 2 {
		return
	}
	source := pop(&self.groups)
	backdrop := &self.groups[len(self.groups) - 1]
	#partial switch composite_mode {
	case .Clear:
		backdrop^ = Bounds_Empty{}
	case .Src, .Src_Out:
		backdrop^ = source
	case .Dest, .Dest_Out:
	case .Src_In, .Dest_In:
		bounds_intersect(backdrop, source)
	case:
		bounds_union(backdrop, source)
	}
}
