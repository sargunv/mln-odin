package mln_engine

@(require) import "base:runtime" // feature: font-face-shaper

@(require) import mln_style "mln:style" // feature: font-face-shaper
@(require) import "mln:support" // feature: font-face-shaper
@(require) import ab_glyph_rasterizer "mln:third_party/ab_glyph_rasterizer" // feature: font-face-shaper
@(require) import font_types "mln:third_party/font_types" // feature: font-face-shaper
@(require) import read_fonts "mln:third_party/read_fonts" // feature: font-face-shaper
@(require) import skrifa "mln:third_party/skrifa" // feature: font-face-shaper

// A font face's glyph bitmaps: the glyph's hinted outline at
// `SDF_FONT_SIZE` from skrifa, or its outline from CoreText for a system
// font whose outlines skrifa doesn't read, filled by `ab_glyph_rasterizer`.
//
// The bitmap covers the outline's control box, points and control points
// alike, rounded out to whole pixels. A glyph whose outline flags
// overlapping contours is drawn at four times the size in both directions
// and averaged down, since adding up the contours' coverage would darken
// the pixels on the edges where they overlap.
//
// A glyph with colors draws from the font's color tables instead
// (text_colr.odin). One without colors or an outline gives an empty glyph.

when FEATURE_FONT_FACE_SHAPER {
	// One piece of an outline, in pixels with y up.
	@(private)
	Segment :: union #no_nil {
		Segment_Line,
		Segment_Quad,
		Segment_Cubic,
	}

	@(private)
	Segment_Line :: struct {
		from: ab_glyph_rasterizer.Point,
		to:   ab_glyph_rasterizer.Point,
	}

	@(private)
	Segment_Quad :: struct {
		from:    ab_glyph_rasterizer.Point,
		control: ab_glyph_rasterizer.Point,
		to:      ab_glyph_rasterizer.Point,
	}

	@(private)
	Segment_Cubic :: struct {
		from:      ab_glyph_rasterizer.Point,
		control_a: ab_glyph_rasterizer.Point,
		control_b: ab_glyph_rasterizer.Point,
		to:        ab_glyph_rasterizer.Point,
	}

	// The closed contours of a drawn outline and their control box.
	//
	// Make one with `outline_default`; free it with `outline_destroy`. An
	// outline is drawn into `&outline.path_sink`.
	@(private)
	Outline :: struct {
		path_sink: read_fonts.Path_Sink,
		segments:  [dynamic]Segment, // Owned.
		start:     Maybe(ab_glyph_rasterizer.Point),
		current:   ab_glyph_rasterizer.Point,
		// The control box: `[x_min, y_min, x_max, y_max]`.
		bounds:    Maybe([4]f32),
	}

	// No contours, in a list that grows in `allocator`. Free it with
	// `outline_destroy`.
	@(private, require_results)
	outline_default :: proc(allocator := context.allocator) -> Outline {
		return {path_sink = {vtable = &outline_path_sink_vtable}, segments = make([dynamic]Segment, allocator)}
	}

	// Frees the segments.
	@(private)
	outline_destroy :: proc(self: ^Outline) {
		delete(self.segments)
		self^ = {}
	}

	@(private = "file")
	outline_clear :: proc(self: ^Outline) {
		clear(&self.segments)
		self.start = nil
		self.current = {}
		self.bounds = nil
	}

	@(private = "file")
	outline_add_point :: proc(self: ^Outline, x, y: f32) -> ab_glyph_rasterizer.Point {
		if bounds, ok := self.bounds.?; ok {
			x_min, y_min, x_max, y_max := bounds[0], bounds[1], bounds[2], bounds[3]
			self.bounds = [4]f32 {
				support.min_num(x_min, x),
				support.min_num(y_min, y),
				support.max_num(x_max, x),
				support.max_num(y_max, y),
			}
		} else {
			self.bounds = [4]f32{x, y, x, y}
		}
		return {x, y}
	}

	// Left, top, width and height rounded out to whole pixels. An
	// oversized glyph keeps its advance but has an empty bitmap.
	@(private, require_results)
	outline_bitmap_box :: proc(self: ^Outline) -> (left: i32, top: i32, width: u32, height: u32) {
		bounds := self.bounds.? or_else {}
		x_min, y_min, x_max, y_max := f64(bounds[0]), f64(bounds[1]), f64(bounds[2]), f64(bounds[3])
		left_, bottom_ := support.floor(x_min), support.floor(y_min)
		right_, top_ := support.ceil(x_max), support.ceil(y_max)
		width_, height_ := right_ - left_, top_ - bottom_
		// Overlapping contours need a raster four times as large on each axis.
		if width_ > f64(GLYPH_MAX_DIMENSION) || height_ > f64(GLYPH_MAX_DIMENSION) {
			return 0, 0, 0, 0
		}
		for v in ([4]f64{left_, bottom_, right_, top_}) {
			if !(-32768.0 <= v && v <= 32767.0) {
				return 0, 0, 0, 0
			}
		}
		left, top = support.saturating_cast(i32, left_), support.saturating_cast(i32, top_)
		width, height = support.saturating_cast(u32, width_), support.saturating_cast(u32, height_)
		return left, top, width, height
	}

	@(private = "file")
	outline_close_contour :: proc(self: ^Outline) {
		start, ok := self.start.?
		self.start = nil
		if ok && start != self.current {
			append(&self.segments, Segment_Line{self.current, start})
		}
	}

	@(private = "file", rodata)
	outline_path_sink_vtable := read_fonts.Path_Sink_VTable {
		move_to  = outline_move_to,
		line_to  = outline_line_to,
		quad_to  = outline_quad_to,
		curve_to = outline_curve_to,
		close    = outline_close,
	}

	@(private = "file")
	outline_move_to :: proc(sink: ^read_fonts.Path_Sink, x, y: f32) {
		self := container_of(sink, Outline, "path_sink")
		outline_close_contour(self)
		self.current = outline_add_point(self, x, y)
		self.start = self.current
	}

	@(private = "file")
	outline_line_to :: proc(sink: ^read_fonts.Path_Sink, x, y: f32) {
		self := container_of(sink, Outline, "path_sink")
		to := outline_add_point(self, x, y)
		append(&self.segments, Segment_Line{self.current, to})
		self.current = to
	}

	@(private = "file")
	outline_quad_to :: proc(sink: ^read_fonts.Path_Sink, cx0, cy0, x, y: f32) {
		self := container_of(sink, Outline, "path_sink")
		c := outline_add_point(self, cx0, cy0)
		to := outline_add_point(self, x, y)
		append(&self.segments, Segment_Quad{self.current, c, to})
		self.current = to
	}

	@(private = "file")
	outline_curve_to :: proc(sink: ^read_fonts.Path_Sink, cx0, cy0, cx1, cy1, x, y: f32) {
		self := container_of(sink, Outline, "path_sink")
		c0 := outline_add_point(self, cx0, cy0)
		c1 := outline_add_point(self, cx1, cy1)
		to := outline_add_point(self, x, y)
		append(&self.segments, Segment_Cubic{self.current, c0, c1, to})
		self.current = to
	}

	@(private = "file")
	outline_close :: proc(sink: ^read_fonts.Path_Sink) {
		outline_close_contour(container_of(sink, Outline, "path_sink"))
	}

	// Adds a quadratic Bézier curve to `rasterizer` as lines: 2^k pieces of
	// equal parameter steps, the fewest that keep the curve's second difference
	// within a quarter pixel on each axis (a sixteenth of a pixel off the
	// curve at most).
	@(private = "file")
	draw_quad :: proc(rasterizer: ^ab_glyph_rasterizer.Rasterizer, p0, p1, p2: ab_glyph_rasterizer.Point) {
		a := p0 - p1 * 2.0 + p2
		deviation := support.max_num(abs(a.x), abs(a.y))
		pieces := u32(1)
		for deviation > 0.25 && pieces < 1 << 16 {
			deviation /= 4.0
			pieces *= 2
		}
		from := p0
		for i in 1 ..= pieces {
			t := f32(i) / f32(pieces)
			u := 1.0 - t
			to := p2 if i == pieces else p0 * (u * u) + p1 * (2.0 * u * t) + p2 * (t * t)
			ab_glyph_rasterizer.rasterizer_draw_line(rasterizer, from, to)
			from = to
		}
	}

	// Adds a cubic Bézier curve to `rasterizer` as lines, halving it until
	// both control points lie within half a pixel, on each axis, of where a
	// straight line would put them.
	@(private = "file")
	draw_cubic :: proc(
		rasterizer: ^ab_glyph_rasterizer.Rasterizer,
		p0, p1, p2, p3: ab_glyph_rasterizer.Point,
		depth: u32,
	) {
		off :: proc(v: ab_glyph_rasterizer.Point) -> bool {
			return abs(v.x) > 0.5 || abs(v.y) > 0.5
		}
		if depth < 16 && (off(p3 * 2.0 - p2 * 3.0 + p0) || off(p3 - p1 * 3.0 + p0 * 2.0)) {
			half :: proc(a, b: ab_glyph_rasterizer.Point) -> ab_glyph_rasterizer.Point {
				return (a + b) * 0.5
			}
			p01, p12, p23 := half(p0, p1), half(p1, p2), half(p2, p3)
			p012, p123 := half(p01, p12), half(p12, p23)
			mid := half(p012, p123)
			draw_cubic(rasterizer, p0, p01, p012, mid, depth + 1)
			draw_cubic(rasterizer, mid, p123, p23, p3, depth + 1)
		} else {
			ab_glyph_rasterizer.rasterizer_draw_line(rasterizer, p0, p3)
		}
	}

	// The buffers that drawing a glyph reuses: its outline, the rasterizer, and
	// the coverage of the pixels of a bitmap, top row first, each of which
	// averages a 4 x 4 grid of samples.
	//
	// The curves' flattening and the coverage values follow FreeType's smooth
	// rasterizer, which drew the render tests' expected images: a pixel's
	// coverage in 256ths, rounded down and kept to 255, and an oversampled
	// pixel's average rounded to nearest.
	//
	// Make one with `raster_scratch_default`; free it with
	// `raster_scratch_destroy`.
	@(private = "file")
	Raster_Scratch :: struct {
		outline:    Outline, // Owned.
		rasterizer: ab_glyph_rasterizer.Rasterizer, // Owned.
		coverage:   [dynamic]f32, // Owned.
	}

	// Empty buffers, which grow in `allocator`. Free them with
	// `raster_scratch_destroy`.
	@(private = "file", require_results)
	raster_scratch_default :: proc(allocator := context.allocator) -> Raster_Scratch {
		return {
			outline = outline_default(allocator),
			rasterizer = ab_glyph_rasterizer.rasterizer_make(0, 0, allocator),
			coverage = make([dynamic]f32, allocator),
		}
	}

	// Frees the buffers.
	@(private = "file")
	raster_scratch_destroy :: proc(self: ^Raster_Scratch) {
		outline_destroy(&self.outline)
		ab_glyph_rasterizer.rasterizer_destroy(&self.rasterizer)
		delete(self.coverage)
		self^ = {}
	}

	@(private = "file", thread_local)
	thread_scratch: Raster_Scratch

	// The calling thread's scratch buffers. They live on
	// `support.process_allocator()`; the first use on a thread makes them and
	// registers their destructor (`support.thread_destructor_register`).
	@(private = "file")
	raster_scratch :: proc() -> ^Raster_Scratch {
		if thread_scratch.rasterizer.allocator.procedure == nil {
			thread_scratch = raster_scratch_default(support.process_allocator())
			support.thread_destructor_register({
				run = proc(data: rawptr) {
					raster_scratch_destroy(&thread_scratch)
				},
			})
		}
		return &thread_scratch
	}

	// Feeds `segments` into `rasterizer` sized to `width * scale` x `rows * scale`.
	@(private)
	draw_outline :: proc(
		rasterizer: ^ab_glyph_rasterizer.Rasterizer,
		segments: []Segment,
		left: f32,
		top: f32,
		width: int,
		rows: int,
		scale: int,
	) {
		To_Bitmap :: struct {
			left:  f32,
			top:   f32,
			scale: f32,
		}
		to_bitmap :: proc(b: To_Bitmap, p: ab_glyph_rasterizer.Point) -> ab_glyph_rasterizer.Point {
			return {(p.x - b.left) * b.scale, (b.top - p.y) * b.scale}
		}
		bitmap := To_Bitmap{left, top, f32(scale)}
		ab_glyph_rasterizer.rasterizer_reset(rasterizer, width * scale, rows * scale)
		for segment in segments {
			switch s in segment {
			case Segment_Line:
				ab_glyph_rasterizer.rasterizer_draw_line(
					rasterizer,
					to_bitmap(bitmap, s.from),
					to_bitmap(bitmap, s.to),
				)
			case Segment_Quad:
				draw_quad(rasterizer, to_bitmap(bitmap, s.from), to_bitmap(bitmap, s.control), to_bitmap(bitmap, s.to))
			case Segment_Cubic:
				draw_cubic(
					rasterizer,
					to_bitmap(bitmap, s.from),
					to_bitmap(bitmap, s.control_a),
					to_bitmap(bitmap, s.control_b),
					to_bitmap(bitmap, s.to),
					0,
				)
			}
		}
	}

	// Draws `glyph`'s outline into `outline`, and returns its advance and
	// whether its contours can overlap; `ok` is false when the face can't draw it.
	@(private = "file", require_results)
	draw :: proc(face: ^Face, glyph: u16, outline: ^Outline) -> (advance: f32, overlap: bool, ok: bool) {
		id := font_types.Glyph_Id(u32(glyph))
		when FEATURE_SYSTEM_FONTS && ODIN_OS == .Darwin {
			if outlines := face_core_text_outlines(face); outlines != nil {
				outlines_draw(outlines, glyph, &outline.path_sink) or_return
				// The font's own advance, which shaping uses too, rather than
				// CoreText's, which can differ. An `hvgl` glyph is built of parts,
				// whose contours can overlap.
				scaler := face_scaler(face)
				if scaler == nil {
					return 0.0, false, false
				}
				linear := skrifa.scaler_font_linear_glyph_metrics(scaler)
				return read_fonts.scaled_glyph_metrics_h_advance(&linear, id), true, true
			}
		}
		scaler := face_scaler(face)
		if scaler == nil {
			return 0.0, false, false
		}
		scaled := skrifa.scaler_font_outline(scaler, id) or_return
		metrics, err := skrifa.scaler_outline_draw(&scaled, read_fonts.Draw_Memory_Scratch{}, &outline.path_sink)
		if err != nil {
			return 0.0, false, false
		}
		return metrics.h_advance.? or_else 0.0, metrics.has_overlaps, true
	}

	// Draws `glyph`: in color from the font's `COLR` table or its embedded bitmaps,
	// at `scale` of `COLOR_SCALE_BUCKETS`, or else its outline's coverage at
	// `SDF_FONT_SIZE`, before the SDF transform. Returns memory from `allocator`;
	// free it with `glyph_destroy`.
	@(private, require_results)
	rasterize_glyph_at_scale :: proc(
		face: ^Face,
		glyph: Glyph_ID,
		scale: u8,
		allocator := context.allocator,
	) -> Glyph {
		if color, ok := rasterize_color_glyph(face, glyph, scale, allocator); ok {
			return color
		}
		if color, ok := rasterize_bitmap_glyph(face, glyph, scale, allocator); ok {
			return color
		}
		return rasterize_outline(face, glyph, allocator)
	}

	// Draws `glyph`'s outline, before the SDF transform. Returns memory from
	// `allocator`; free it with `glyph_destroy`.
	@(private = "file", require_results)
	rasterize_outline :: proc(face: ^Face, glyph: Glyph_ID, allocator: runtime.Allocator) -> Glyph {
		scratch := raster_scratch()
		border := u32(GLYPH_BORDER_SIZE)

		outline_clear(&scratch.outline)
		advance, overlap, drawn := draw(face, glyph.code, &scratch.outline)
		if drawn {
			outline_close_contour(&scratch.outline)
			advance = support.round(advance)
		} else {
			outline_clear(&scratch.outline)
			advance, overlap = 0.0, false
		}

		left, top, width, rows := outline_bitmap_box(&scratch.outline)
		size := mln_style.Size{width + border * 2, rows + border * 2}
		bitmap := mln_style.bitmap_image_make(mln_style.Exclusive, size, allocator)
		if len(scratch.outline.segments) != 0 && width > 0 && rows > 0 {
			w, r := int(width), int(rows)
			border_ := int(border)
			stride := int(size.width)
			if overlap {
				draw_outline(&scratch.rasterizer, scratch.outline.segments[:], f32(left), f32(top), w, r, 4)
				clear(&scratch.coverage)
				resize(&scratch.coverage, w * r)
				Coverage_Env :: struct {
					coverage: []f32,
					w:        int,
				}
				env := Coverage_Env{scratch.coverage[:], w}
				ab_glyph_rasterizer.rasterizer_for_each_pixel_2d(
					&scratch.rasterizer,
					proc(x, y: u32, alpha: f32, env: ^Coverage_Env) {
						env.coverage[int(y) / 4 * env.w + int(x) / 4] += support.min_num(alpha, 1.0)
					},
					&env,
				)
				scale := f32(256.0 / 16.0)
				for h in 0 ..< r {
					dst := stride * (h + border_) + border_
					src := w * h
					coverage := scratch.coverage[src:src + w]
					for &pixel, i in bitmap.data[dst:dst + w] {
						pixel = support.saturating_cast(u8, support.min_num(coverage[i] * scale + 0.5, 255.0))
					}
				}
			} else {
				draw_outline(&scratch.rasterizer, scratch.outline.segments[:], f32(left), f32(top), w, r, 1)
				// The float sums can fall a little short of a whole 256th.
				Pixels_Env :: struct {
					data:   []u8,
					stride: int,
					border: int,
				}
				env := Pixels_Env{bitmap.data[:], stride, border_}
				ab_glyph_rasterizer.rasterizer_for_each_pixel_2d(
					&scratch.rasterizer,
					proc(x, y: u32, alpha: f32, env: ^Pixels_Env) {
						dst := env.stride * (int(y) + env.border) + env.border + int(x)
						value := support.min_num(alpha, 1.0) * 256.0 + 1.0 / 64.0
						env.data[dst] = support.saturating_cast(u8, support.min_num(value, 255.0))
					},
					&env,
				)
			}
		}
		return {
			id = glyph,
			bitmap = bitmap,
			metrics = {
				width = size.width,
				height = size.height,
				left = f32(left),
				top = f32(top - SDF_FONT_SIZE - i32(border)),
				advance = support.saturating_cast(u32, advance),
			},
		}
	}
}
