package mln_engine

@(require) import "base:intrinsics" // feature: font-face-shaper
@(require) import "base:runtime" // feature: font-face-shaper
@(require) import "core:math" // feature: font-face-shaper

@(require) import mln_style "mln:style" // feature: font-face-shaper
@(require) import "mln:support" // feature: font-face-shaper
@(require) import font_types "mln:third_party/font_types" // feature: font-face-shaper
@(require) import kurbo "mln:third_party/kurbo" // feature: font-face-shaper
@(require) import read_fonts "mln:third_party/read_fonts" // feature: font-face-shaper
@(require) import skrifa "mln:third_party/skrifa" // feature: font-face-shaper
@(require) import vello_common "mln:third_party/vello_common" // feature: font-face-shaper

// Color glyphs from a font's outlines (`COLR` with `CPAL` palettes) and its
// embedded bitmaps (`sbix` and `CBDT`). read_fonts visits the paint graph,
// vello_common rasterizes the clips, and the painter blends in premultiplied
// linear RGB.

when FEATURE_FONT_FACE_SHAPER {
	// The `CPAL` index that stands for the text's color.
	@(private = "file")
	FOREGROUND_PALETTE_INDEX :: max(u16)

	// A premultiplied linear-light RGBA pixel in 0..=1.
	@(private = "file")
	Rgba :: [4]f32

	// The buffers that drawing a glyph reuses: a clip's path, the rasterizer and
	// its coverage. Make one with `colr_scratch_default`; free it with
	// `colr_scratch_destroy`.
	@(private = "file")
	Colr_Scratch :: struct {
		path_sink:  read_fonts.Path_Sink,
		path:       kurbo.Bez_Path, // Owned.
		rasterizer: vello_common.Strip_Generator, // Owned.
		coverage:   vello_common.Strip_Storage, // Owned.
	}

	// Empty buffers, which grow in `allocator`. Free them with
	// `colr_scratch_destroy`.
	@(private = "file", require_results)
	colr_scratch_default :: proc(allocator := context.allocator) -> Colr_Scratch {
		return {
			path_sink = {vtable = &colr_scratch_path_sink_vtable},
			path = kurbo.bez_path_make(allocator),
			rasterizer = vello_common.strip_generator_make(0, 0, vello_common.level_detect(), allocator),
			coverage = vello_common.strip_storage_make(allocator),
		}
	}

	// Frees the buffers.
	@(private = "file")
	colr_scratch_destroy :: proc(self: ^Colr_Scratch) {
		kurbo.bez_path_destroy(&self.path)
		vello_common.strip_generator_destroy(&self.rasterizer)
		vello_common.strip_storage_destroy(&self.coverage)
		self^ = {}
	}

	@(private = "file", thread_local)
	thread_scratch: Colr_Scratch

	// The calling thread's scratch buffers. They live on
	// `support.process_allocator()`; the first use on a thread makes them and
	// registers their destructor (`support.thread_destructor_register`).
	@(private = "file")
	colr_scratch :: proc() -> ^Colr_Scratch {
		if thread_scratch.path_sink.vtable == nil {
			thread_scratch = colr_scratch_default(support.process_allocator())
			support.thread_destructor_register({
				run = proc(data: rawptr) {
					colr_scratch_destroy(&thread_scratch)
				},
			})
		}
		return &thread_scratch
	}

	@(private = "file", rodata)
	colr_scratch_path_sink_vtable := read_fonts.Path_Sink_VTable {
		move_to  = colr_scratch_move_to,
		line_to  = colr_scratch_line_to,
		quad_to  = colr_scratch_quad_to,
		curve_to = colr_scratch_curve_to,
		close    = colr_scratch_close,
	}

	@(private = "file")
	colr_scratch_move_to :: proc(sink: ^read_fonts.Path_Sink, x, y: f32) {
		self := container_of(sink, Colr_Scratch, "path_sink")
		kurbo.bez_path_move_to(&self.path, {f64(x), f64(y)})
	}

	@(private = "file")
	colr_scratch_line_to :: proc(sink: ^read_fonts.Path_Sink, x, y: f32) {
		self := container_of(sink, Colr_Scratch, "path_sink")
		kurbo.bez_path_line_to(&self.path, {f64(x), f64(y)})
	}

	@(private = "file")
	colr_scratch_quad_to :: proc(sink: ^read_fonts.Path_Sink, cx, cy, x, y: f32) {
		self := container_of(sink, Colr_Scratch, "path_sink")
		kurbo.bez_path_quad_to(&self.path, {f64(cx), f64(cy)}, {f64(x), f64(y)})
	}

	@(private = "file")
	colr_scratch_curve_to :: proc(sink: ^read_fonts.Path_Sink, cx, cy, dx, dy, x, y: f32) {
		self := container_of(sink, Colr_Scratch, "path_sink")
		kurbo.bez_path_curve_to(&self.path, {f64(cx), f64(cy)}, {f64(dx), f64(dy)}, {f64(x), f64(y)})
	}

	@(private = "file")
	colr_scratch_close :: proc(sink: ^read_fonts.Path_Sink) {
		kurbo.bez_path_close_path(&container_of(sink, Colr_Scratch, "path_sink").path)
	}

	// The coverage of the path, in pixels with y down, on a bitmap of `width` by
	// `height`. Returns memory from `allocator`; free it with `clip_destroy`.
	@(private = "file", require_results)
	colr_scratch_mask :: proc(self: ^Colr_Scratch, width, height: int, allocator: runtime.Allocator) -> Clip {
		SAMPLES :: vello_common.TILE_WIDTH * vello_common.TILE_HEIGHT

		if kurbo.bez_path_is_empty(&self.path) || !kurbo.bez_path_is_finite(&self.path) {
			return {}
		}
		bounds := kurbo.bez_path_control_box(&self.path)
		x0 := clamp(support.saturating_cast(int, support.floor(bounds.x0)), 0, width)
		y0 := clamp(support.saturating_cast(int, support.floor(bounds.y0)), 0, height)
		x1 := clamp(support.saturating_cast(int, support.ceil(bounds.x1)), 0, width)
		y1 := clamp(support.saturating_cast(int, support.ceil(bounds.y1)), 0, height)
		if x0 >= x1 || y0 >= y1 {
			return {}
		}

		// Each pixel is a tile of the rasterizer, whose samples average. That
		// keeps adjacent contours of opposite windings from cancelling at their
		// seam.
		w, h := x1 - x0, y1 - y0
		transform := kurbo.affine_mul(
			kurbo.affine_scale_non_uniform(vello_common.TILE_WIDTH, vello_common.TILE_HEIGHT),
			kurbo.affine_translate({-f64(x0), -f64(y0)}),
		)
		vello_common.strip_generator_reset(
			&self.rasterizer,
			u16(w) * vello_common.TILE_WIDTH,
			u16(h) * vello_common.TILE_HEIGHT,
		)
		vello_common.strip_storage_clear(&self.coverage)
		vello_common.strip_generator_generate_filled_path(
			&self.rasterizer,
			self.path.elements[:],
			.Non_Zero,
			transform,
			&self.coverage,
		)

		alpha := make([]f32, w * h, allocator)
		it := vello_common.strip_fill_segments(self.coverage.strips[:], {0, 0, u16(w), u16(h)})
		for segment in vello_common.strip_fill_segments_next(&it) {
			row := int(segment.tile_y) * w
			pixels := alpha[row + int(segment.tile_x0):row + int(segment.tile_x1)]
			samples, partial := segment.alpha_idx.?
			if !partial {
				for &pixel in pixels {
					pixel = 1.0
				}
				continue
			}
			values := self.coverage.alphas[samples:][:len(pixels) * SAMPLES]
			for &pixel, i in pixels {
				sum := u32(0)
				for value in values[i * SAMPLES:][:SAMPLES] {
					sum += u32(value)
				}
				pixel = f32(sum) / (255 * SAMPLES)
			}
		}
		return {full = false, x0 = x0, y0 = y0, x1 = x1, y1 = y1, alpha = alpha}
	}

	// The kinds of a plane, in a `Glyph_Paint`. The planes of a glyph have one
	// size and share an atlas bin and a quad. An uninterrupted run of fixed paint
	// flattens here. Each fill with the text's color keeps a plane, because
	// overlapping translucent fills compound.
	@(private = "file")
	FIXED :: u32(GLYPH_PAINT_FIXED)
	@(private = "file")
	MASK :: u32(2)
	@(private = "file")
	GRADIENT :: u32(3)

	// The most planes of a glyph: two nonnegative shorts of a text vertex hold
	// their kinds.
	@(private = "file")
	MAX_PLANES :: 15

	// The channel of a mask's texel, which is premultiplied, that weighs the paint
	// of the palette entry `index`: one of the color channels for an entry of
	// `bindings`, or the alpha, which is the sum of all, for the text's color. Not ok
	// for an entry that keeps its own color.
	@(private = "file", require_results)
	paint_channel :: proc(bindings: Palette_Indices, index: u16) -> (channel: int, ok: bool) {
		if index == FOREGROUND_PALETTE_INDEX {
			return 3, true
		}
		for binding, i in bindings.channels {
			if binding == index + 1 {
				return i, true
			}
		}
		return
	}

	// Whether a brush has colors of its own, paints that a mask weighs, or both, and
	// whether one of those is an entry of `bindings`.
	@(private = "file", require_results)
	ink :: proc(bindings: Palette_Indices, brush: read_fonts.Brush) -> (planes: u32, uses_palette: bool) {
		of_index :: proc(bindings: Palette_Indices, index: u16, uses_palette: ^bool) -> u32 {
			channel := paint_channel(bindings, index) or_else -1
			uses_palette^ ||= channel >= 0 && channel < 3
			return MASK if channel >= 0 else FIXED
		}
		stops: []read_fonts.Color_Stop
		switch b in brush {
		case read_fonts.Brush_Solid:
			planes = of_index(bindings, b.palette_index, &uses_palette)
			return
		case read_fonts.Brush_Linear_Gradient:
			stops = b.color_stops
		case read_fonts.Brush_Radial_Gradient:
			stops = b.color_stops
		case read_fonts.Brush_Sweep_Gradient:
			stops = b.color_stops
		}
		bits := u32(0)
		for stop in stops {
			bits |= of_index(bindings, stop.palette_index, &uses_palette)
		}
		return max(bits, FIXED), uses_palette
	}

	// The planes that painting a glyph needs, found by painting into it.
	@(private = "file")
	Paint_Plan :: struct {
		paint_sink:      read_fonts.Paint_Sink,
		bindings:        Palette_Indices,
		planes:          u32,
		count:           u32,
		last_fixed:      bool,
		clip_depth:      int,
		group_depth:     int,
		needs_isolation: bool,
		grouped_mask:    bool,
		uses_palette:    bool,
	}

	@(private = "file")
	paint_plan_push :: proc(self: ^Paint_Plan, kind: u32) {
		if self.count < MAX_PLANES {
			self.planes |= kind << (self.count * 2)
		}
		self.count = intrinsics.saturating_add(self.count, 1)
	}

	@(private = "file", require_results)
	paint_plan_for_glyph :: proc(
		glyph: ^read_fonts.Color_Glyph,
		bindings: Palette_Indices,
	) -> (
		plan: Paint_Plan,
		ok: bool,
	) {
		plan.paint_sink.vtable = &paint_plan_vtable
		plan.bindings = bindings
		if read_fonts.color_glyph_paint(glyph, &plan.paint_sink) != .None {
			return {}, false
		}
		// A clipped group applies its outer clip once to the composite. A stack
		// of source-over planes can't stand for that, or for another blend mode
		// that uses a mask. Such a glyph keeps the font's palette, and black for the
		// text's color.
		if plan.count > MAX_PLANES || (plan.needs_isolation && plan.grouped_mask) || plan.planes <= FIXED {
			return {planes = FIXED, count = 1}, true
		}
		return plan, true
	}

	@(private = "file", rodata)
	paint_plan_vtable := read_fonts.Paint_Sink_VTable {
		push_transform = proc(sink: ^read_fonts.Paint_Sink, transform: font_types.Matrix(f32)) {},
		pop_transform = proc(sink: ^read_fonts.Paint_Sink) {},
		push_clip_glyph = proc(sink: ^read_fonts.Paint_Sink, glyph: font_types.Glyph_Id) {
			container_of(sink, Paint_Plan, "paint_sink").clip_depth += 1
		},
		push_clip_box = proc(sink: ^read_fonts.Paint_Sink, clip_box: font_types.Bounding_Box(f32)) {
			container_of(sink, Paint_Plan, "paint_sink").clip_depth += 1
		},
		pop_clip = proc(sink: ^read_fonts.Paint_Sink) {
			self := container_of(sink, Paint_Plan, "paint_sink")
			self.clip_depth = max(self.clip_depth - 1, 0)
		},
		push_layer = proc(sink: ^read_fonts.Paint_Sink, mode: read_fonts.Composite_Mode) {
			self := container_of(sink, Paint_Plan, "paint_sink")
			self.group_depth += 1
			self.needs_isolation ||= self.clip_depth != 0 || mode != .Src_Over
		},
		pop_layer_with_mode = proc(sink: ^read_fonts.Paint_Sink, mode: read_fonts.Composite_Mode) {
			self := container_of(sink, Paint_Plan, "paint_sink")
			self.group_depth = max(self.group_depth - 1, 0)
		},
		fill = paint_plan_fill,
	}

	@(private = "file")
	paint_plan_fill :: proc(sink: ^read_fonts.Paint_Sink, brush: read_fonts.Brush) {
		self := container_of(sink, Paint_Plan, "paint_sink")
		kind, uses_palette := ink(self.bindings, brush)
		self.uses_palette ||= uses_palette
		self.grouped_mask ||= kind != FIXED && self.group_depth != 0
		if kind != FIXED || !self.last_fixed {
			paint_plan_push(self, kind)
			if kind == GRADIENT {
				paint_plan_push(self, MASK)
			}
		}
		self.last_fixed = kind == FIXED
	}

	// The color bitmap (`BGRA` or PNG) of `glyph` from the strike of `font` that
	// `read_fonts.bitmap_strikes_select` ranks best for `ppem`, nil for the
	// largest, among those that have one: a strike of masks doesn't count.
	// Borrows `font`.
	@(private, require_results)
	select_color_bitmap :: proc(
		font: ^read_fonts.Font,
		glyph: font_types.Glyph_Id,
		ppem: Maybe(f32),
	) -> (
		best: read_fonts.Bitmap_Glyph,
		ok: bool,
	) {
		strikes := read_fonts.font_bitmap_strikes(font)
		source := read_fonts.bitmap_strikes_source(&strikes).? or_return
		if source != .Sbix && source != .Cbdt {
			return
		}
		requested := math.INF_F32
		if ppem, has_ppem := ppem.?; has_ppem && ppem > 0.0 {
			requested = ppem
		}
		it := read_fonts.bitmap_strikes_iter(&strikes)
		for strike in read_fonts.bitmap_strikes_iter_next(&it) {
			strike := strike
			if ok {
				candidate := f32(read_fonts.bitmap_strike_ppem(&strike))
				best_ppem := f32(read_fonts.bitmap_glyph_ppem(&best))
				if !(requested <= candidate && candidate < best_ppem) &&
				   !(requested > best_ppem && candidate > best_ppem) {
					continue
				}
			}
			bitmap := read_fonts.bitmap_strike_get(&strike, glyph) or_continue
			if _, is_mask := bitmap.pixels.(read_fonts.Mask); !is_mask {
				best, ok = bitmap, true
			}
		}
		return best, ok
	}

	// The advance of `glyph` at `SDF_FONT_SIZE`, 0 for a face without a scaler.
	@(private = "file", require_results)
	linear_advance :: proc(face: ^Face, glyph: font_types.Glyph_Id) -> f32 {
		scaler := face_scaler(face)
		if scaler == nil {
			return 0.0
		}
		linear := skrifa.scaler_font_linear_glyph_metrics(scaler)
		return read_fonts.scaled_glyph_metrics_h_advance(&linear, glyph)
	}

	@(private = "file", require_results)
	whole_advance :: proc(advance: f32) -> u32 {
		return support.saturating_cast(u32, support.max_num(support.round(advance), 0.0))
	}

	// The glyph's ink rounded out to whole pixels at one scale.
	@(private = "file")
	Colr_Bounds :: struct {
		// Pixels per font unit.
		font_scale: f64,
		// The left, bottom, right and top edges, with y up.
		edges:      [4]f64,
		width:      f64,
		height:     f64,
	}

	@(private = "file", require_results)
	colr_bounds :: proc(extents: read_fonts.Glyph_Extents(f32), units_per_em: u16, texture_scale: f64) -> Colr_Bounds {
		s := f64(SDF_FONT_SIZE) * texture_scale / f64(units_per_em)
		left := support.floor(f64(extents.x_bearing) * s)
		right := support.ceil(f64(extents.x_bearing + extents.width) * s)
		top := support.ceil(f64(extents.y_bearing) * s)
		bottom := support.floor(f64(extents.y_bearing - extents.height) * s)
		return {font_scale = s, edges = {left, bottom, right, top}, width = right - left, height = top - bottom}
	}

	// Draws `glyph` from its `COLR` definition with the face's palette, at `scale`
	// times `SDF_FONT_SIZE` pixels per em or as large as an atlas page takes, and with
	// coverage instead of colors for the palette entries of `bindings`.
	//
	// `ok` is false when the font has no definition for it, or a broken one such
	// as a paint cycle, so that the caller falls back to a bitmap or an outline.
	// Returns memory from `allocator`; free it with `glyph_destroy`.
	@(private, require_results)
	rasterize_color_glyph :: proc(
		face: ^Face,
		glyph: Glyph_ID,
		scale: u8,
		bindings: Palette_Indices,
		allocator := context.allocator,
	) -> (
		out: Glyph,
		ok: bool,
	) {
		font := face_font(face)
		palette := face_resolved_palette(face)
		if font == nil || len(palette) == 0 {
			return
		}
		id := font_types.Glyph_Id(u32(glyph.code))
		color_glyph := read_fonts.color_glyphs_get(read_fonts.font_color_glyphs(font), id) or_return
		units_per_em := read_fonts.font_units_per_em(font)
		if units_per_em == 0 {
			return
		}
		advance := whole_advance(linear_advance(face, id))

		plan := paint_plan_for_glyph(&color_glyph, bindings) or_return
		extents, extents_err := read_fonts.color_glyph_extents(&color_glyph)
		if extents_err != .None {
			return
		}
		texture_scale := f64(max(scale, 1))
		bounds := colr_bounds(extents, units_per_em, texture_scale)
		if !support.is_finite(bounds.edges) {
			return
		}

		// Every plane and its padding fits on a page of 2048 pixels, with two
		// pixels left for rounding the scaled edges outwards.
		max_width := f64(GLYPH_MAX_COLOR_DIMENSION)
		max_height := f64(min(GLYPH_MAX_COLOR_DIMENSION, 2046 / plan.count - 2))
		if bounds.width > 0.0 && bounds.height > 0.0 && (bounds.width > max_width || bounds.height > max_height) {
			texture_scale *= min((max_width - 2.0) / bounds.width, (max_height - 2.0) / bounds.height)
			bounds = colr_bounds(extents, units_per_em, texture_scale)
		}
		fits := 1.0 <= bounds.width && bounds.width <= max_width && 1.0 <= bounds.height && bounds.height <= max_height
		for edge in bounds.edges {
			fits &&= -32768.0 <= edge && edge <= 32767.0
		}
		if !fits {
			return {id = glyph, metrics = {advance = advance}}, true
		}

		left_px, top_px := bounds.edges[0], bounds.edges[3]
		painter := software_painter_make(
			read_fonts.font_outline_glyphs(font),
			palette,
			&plan,
			f32(bounds.font_scale),
			{f32(left_px), f32(top_px)},
			{support.saturating_cast(int, bounds.width), support.saturating_cast(int, bounds.height)},
			colr_scratch(),
			allocator,
		)
		defer software_painter_destroy(&painter)
		if read_fonts.color_glyph_paint(&color_glyph, &painter.paint_sink) != .None {
			return
		}
		image := software_painter_finish(&painter)

		scale_1x := f32(texture_scale)
		return {
				id = glyph,
				bitmap = image,
				metrics = {
					width = support.saturating_cast(u32, support.ceil(f32(bounds.width) / scale_1x)),
					height = support.saturating_cast(u32, support.ceil(f32(bounds.height) / scale_1x)),
					left = f32(left_px) / scale_1x,
					top = f32(top_px) / scale_1x - (f32(SDF_FONT_SIZE) + f32(GLYPH_BORDER_SIZE)),
					advance = advance,
					texture_scale = {scale_1x, scale_1x},
					paint = Glyph_Paint(plan.planes) | (GLYPH_PAINT_PALETTE if plan.uses_palette else {}),
				},
			},
			true
	}

	// Decodes the `sbix` or `CBDT` bitmap of `glyph` for `scale` times
	// `SDF_FONT_SIZE` pixels per em, in its own resolution unless it is more than
	// twice that or larger than `GLYPH_MAX_COLOR_DIMENSION`. `ok` is false when
	// the font has none it can read. Returns memory from `allocator`; free it with
	// `glyph_destroy`.
	@(private, require_results)
	rasterize_bitmap_glyph :: proc(
		face: ^Face,
		glyph: Glyph_ID,
		scale: u8,
		allocator := context.allocator,
	) -> (
		out: Glyph,
		ok: bool,
	) {
		font := face_font(face)
		if font == nil {
			return
		}
		units_per_em := read_fonts.font_units_per_em(font)
		if units_per_em == 0 {
			return
		}
		id := font_types.Glyph_Id(u32(glyph.code))
		target := f32(SDF_FONT_SIZE) * f32(max(scale, 1))
		bitmap := select_color_bitmap(font, id, target) or_return
		ppem := [2]f32{f32(bitmap.ppem_x), f32(bitmap.ppem_y)}
		if ppem.x <= 0.0 || ppem.y <= 0.0 {
			return
		}

		image: mln_style.Premultiplied_Image
		switch pixels in bitmap.pixels {
		case read_fonts.Bgra:
			if pixels.width == 0 || pixels.height == 0 {
				return
			}
			image = mln_style.bitmap_image_make(mln_style.Premultiplied, {pixels.width, pixels.height}, allocator)
			for i in 0 ..< len(image.data) / 4 {
				b, g, r, a :=
					pixels.data[i * 4], pixels.data[i * 4 + 1], pixels.data[i * 4 + 2], pixels.data[i * 4 + 3]
				// A premultiplied color is no larger than its alpha.
				image.data[i * 4], image.data[i * 4 + 1] = min(r, a), min(g, a)
				image.data[i * 4 + 2], image.data[i * 4 + 3] = min(b, a), a
			}
		case []u8:
			decoded, err := decode_png(pixels, allocator)
			if err != nil {
				return
			}
			image = decoded
		case read_fonts.Mask:
			return
		}
		defer if !ok {
			mln_style.bitmap_image_destroy(&image)
		}
		src := [2]u32{image.size.width, image.size.height}
		if src.x == 0 || src.y == 0 {
			return
		}

		// Each axis scales against its own size, so that a strike of different
		// sizes across and down keeps its proportions.
		effective_ppem := ppem
		max_dimension := f32(GLYPH_MAX_COLOR_DIMENSION)
		oversize := src.x > GLYPH_MAX_COLOR_DIMENSION || src.y > GLYPH_MAX_COLOR_DIMENSION
		if oversize || max(ppem.x, ppem.y) > target * 2.0 {
			dst: [2]u32
			for axis in 0 ..< 2 {
				factor := target / ppem[axis] if ppem[axis] > target * 2.0 else 1.0
				if f32(src[axis]) * factor > max_dimension {
					factor = max_dimension / f32(src[axis])
				}
				dst[axis] = clamp(
					support.saturating_cast(u32, support.round(f32(src[axis]) * factor)),
					1,
					GLYPH_MAX_COLOR_DIMENSION,
				)
			}
			if dst.x < src.x || dst.y < src.y {
				smaller := downsample_premul_rgba(&image, dst, allocator)
				mln_style.bitmap_image_destroy(&image)
				image = smaller
				for axis in 0 ..< 2 {
					effective_ppem[axis] = ppem[axis] * (f32(dst[axis]) / f32(src[axis]))
				}
			}
		}

		advance: f32
		if pixels, has_advance := bitmap.h_advance.?; has_advance {
			advance = f32(pixels) * f32(SDF_FONT_SIZE) / ppem.x
		} else {
			advance = linear_advance(face, id)
		}
		extents := read_fonts.bitmap_glyph_extents(&bitmap)
		per_unit := f32(SDF_FONT_SIZE) / f32(units_per_em)
		left := (f32(bitmap.x_bearing) + extents.x_bearing) * per_unit
		top := (f32(bitmap.y_bearing) + extents.y_bearing) * per_unit
		texture_scale := effective_ppem / f32(SDF_FONT_SIZE)
		if !support.is_finite(texture_scale) || texture_scale.x <= 0.0 || texture_scale.y <= 0.0 {
			return
		}
		return {
				id = glyph,
				bitmap = image,
				metrics = {
					width = support.saturating_cast(u32, support.ceil(f32(image.size.width) / texture_scale.x)),
					height = support.saturating_cast(u32, support.ceil(f32(image.size.height) / texture_scale.y)),
					left = left,
					top = top - (f32(SDF_FONT_SIZE) + f32(GLYPH_BORDER_SIZE)),
					advance = whole_advance(advance),
					texture_scale = texture_scale,
					paint = GLYPH_PAINT_FIXED,
				},
			},
			true
	}

	// The image shrunk to `size` pixels, each the average in linear light of the
	// area it covers. Returns memory from `allocator`; free it with
	// `mln_style.bitmap_image_destroy`.
	@(private = "file", require_results)
	downsample_premul_rgba :: proc(
		src: ^mln_style.Premultiplied_Image,
		size: [2]u32,
		allocator: runtime.Allocator,
	) -> mln_style.Premultiplied_Image {
		sw, sh := int(src.size.width), int(src.size.height)
		dw, dh := int(size.x), int(size.y)
		out := mln_style.bitmap_image_make(mln_style.Premultiplied, {size.x, size.y}, allocator)
		scale_x, scale_y := f32(sw) / f32(dw), f32(sh) / f32(dh)
		// The source pixels that `at` to `at + 1` covers on one axis.
		covered :: proc(at: int, scale: f32, count: int) -> (from, to: f32, first, end: int) {
			from, to = f32(at) * scale, f32(at + 1) * scale
			first = min(support.saturating_cast(int, support.floor(from)), count - 1)
			end = min(support.saturating_cast(int, support.ceil(to)), count)
			return
		}
		overlap :: proc(from, to: f32, at: int) -> f32 {
			return max(min(to, f32(at + 1)) - max(from, f32(at)), 0.0)
		}

		for dy in 0 ..< dh {
			sy0, sy1, iy0, iy1 := covered(dy, scale_y, sh)
			for dx in 0 ..< dw {
				sx0, sx1, ix0, ix1 := covered(dx, scale_x, sw)
				acc: Rgba
				w_sum := f32(0.0)
				for iy in iy0 ..< iy1 {
					wy := overlap(sy0, sy1, iy)
					for ix in ix0 ..< ix1 {
						w := overlap(sx0, sx1, ix) * wy
						w_sum += w
						pixel := src.data[(iy * sw + ix) * 4:][:4]
						if pixel[3] == 0 {
							continue
						}
						alpha := f32(pixel[3]) / 255.0
						for channel in 0 ..< 3 {
							straight := support.clamp_nan(f32(pixel[channel]) / 255.0 / alpha, 0.0, 1.0)
							acc[channel] += srgb_to_linear(straight) * alpha * w
						}
						acc.a += alpha * w
					}
				}
				if w_sum > 0.0 {
					pixel := acc * (1.0 / w_sum)
					alpha := support.clamp_nan(pixel.a, 0.0, 1.0)
					encode_premultiplied(out.data[(dy * dw + dx) * 4:][:4], pixel, alpha, to_u8(alpha))
				}
			}
		}
		return out
	}

	// Writes a premultiplied linear color as premultiplied sRGB with the alpha
	// `alpha_byte`, which no channel exceeds. 0 leaves `dst`.
	@(private = "file")
	encode_premultiplied :: #force_inline proc(dst: []u8, color: Rgba, alpha: f32, alpha_byte: u8) {
		if alpha_byte == 0 {
			return
		}
		linear := unpremul(color)
		for channel, i in linear {
			dst[i] = min(to_u8(linear_to_srgb(channel) * alpha), alpha_byte)
		}
		dst[3] = alpha_byte
	}

	// A clip in the bitmap's pixels: all of it, or the coverage of the pixels from
	// `x0` to `x1` and `y0` to `y1`. The zero value is empty. Free it with
	// `clip_destroy`.
	@(private = "file")
	Clip :: struct {
		full:           bool,
		x0, y0, x1, y1: int,
		// The coverage, in 0..=1, row by row; nil for `full`.
		alpha:          []f32, // Owned.
	}

	@(private = "file")
	clip_destroy :: proc(self: ^Clip, allocator: runtime.Allocator) {
		delete(self.alpha, allocator)
		self^ = {}
	}

	// The coverage of the row `y` from `x0` to `x1`; nil for a full clip.
	@(private = "file", require_results)
	clip_row :: proc(self: ^Clip, y: int) -> []f32 {
		if self.full {
			return nil
		}
		width := self.x1 - self.x0
		return self.alpha[(y - self.y0) * width:][:width]
	}

	// Both clips, multiplied. Takes ownership of `other`. Returns memory from
	// `allocator`, which `other` is from too.
	@(private = "file", require_results)
	clip_intersect :: proc(self: ^Clip, other: Clip, allocator: runtime.Allocator) -> Clip {
		if self.full {
			return other
		}
		other := other
		defer clip_destroy(&other, allocator)
		out := Clip {
			x0 = max(self.x0, other.x0),
			y0 = max(self.y0, other.y0),
			x1 = min(self.x1, other.x1),
			y1 = min(self.y1, other.y1),
		}
		if out.x0 >= out.x1 || out.y0 >= out.y1 {
			return {}
		}
		out.alpha = make([]f32, (out.x1 - out.x0) * (out.y1 - out.y0), allocator)
		for y in out.y0 ..< out.y1 {
			a := clip_row(self, y)[out.x0 - self.x0:]
			b := clip_row(&other, y)[out.x0 - other.x0:]
			for &alpha, i in clip_row(&out, y) {
				alpha = a[i] * b[i]
			}
		}
		return out
	}

	// A color stop with its premultiplied color.
	@(private = "file")
	Premul_Stop :: struct {
		offset: f32,
		color:  Rgba,
	}

	// Paints a color glyph's planes into a bitmap, bottom paint first. Make one
	// with `software_painter_make`, paint into `&painter.paint_sink`, take the
	// image with `software_painter_finish`, and free the rest with
	// `software_painter_destroy`.
	@(private = "file")
	Software_Painter :: struct {
		paint_sink:     read_fonts.Paint_Sink,
		outlines:       read_fonts.Outline_Glyphs,
		palette:        [][4]u8, // Borrowed: valid while the painter is used.
		// The palette entries that each channel of a tinted plane covers.
		bindings:       Palette_Indices,
		// Whether the glyph has planes for the text's color.
		dynamic_color:  bool,
		// Whether a source-over group can paint into its parent.
		flatten_groups: bool,
		// The kind of the plane being painted; 0 before the first.
		plane:          u32,
		output:         [dynamic]u8, // Owned; from the image's allocator.
		scale:          f32,
		left_px:        f32,
		top_px:         f32,
		width:          int,
		height:         int,
		// Never empty.
		transforms:     [dynamic]font_types.Matrix(f32), // Owned.
		// The clips of each layer, never empty. A layer starts unclipped, so
		// that the clips around it apply once, when it merges into its parent,
		// rather than to each of its fills.
		clip_stacks:    [dynamic][dynamic]Clip, // Owned.
		// The bitmap and the layers above it, never empty.
		layers:         [dynamic][]Rgba, // Owned.
		scratch:        ^Colr_Scratch, // Borrowed: valid while the painter is used.
		// What everything but `output` is from.
		allocator:      runtime.Allocator,
	}

	// A painter of a bitmap of `size` pixels, whose left edge is `origin.x` pixels
	// right of the glyph's origin and whose top is `origin.y` above it, at `scale`
	// pixels per font unit. The image comes from `allocator`, and what the painter
	// works with from `context.allocator`.
	@(private = "file", require_results)
	software_painter_make :: proc(
		outlines: read_fonts.Outline_Glyphs,
		palette: [][4]u8,
		plan: ^Paint_Plan,
		scale: f32,
		origin: [2]f32,
		size: [2]int,
		scratch: ^Colr_Scratch,
		allocator: runtime.Allocator,
	) -> Software_Painter {
		painter := Software_Painter {
			paint_sink = {vtable = &software_painter_vtable},
			outlines = outlines,
			palette = palette,
			bindings = plan.bindings,
			dynamic_color = plan.planes != FIXED,
			flatten_groups = plan.planes != FIXED && !plan.needs_isolation,
			output = make([dynamic]u8, 0, size.x * ((size.y + 2) * int(plan.count) - 2) * 4, allocator),
			scale = scale,
			left_px = origin.x,
			top_px = origin.y,
			width = size.x,
			height = size.y,
			transforms = make([dynamic]font_types.Matrix(f32)),
			clip_stacks = make([dynamic][dynamic]Clip),
			layers = make([dynamic][]Rgba),
			scratch = scratch,
			allocator = context.allocator,
		}
		append(&painter.transforms, font_types.matrix_identity(f32))
		software_painter_add_layer(&painter)
		return painter
	}

	@(private = "file")
	software_painter_destroy :: proc(self: ^Software_Painter) {
		delete(self.output)
		delete(self.transforms)
		for len(self.layers) > 0 {
			software_painter_drop_layer(self)
		}
		delete(self.clip_stacks)
		delete(self.layers)
		self^ = {}
	}

	// Adds a transparent layer without a clip.
	@(private = "file")
	software_painter_add_layer :: proc(self: ^Software_Painter) {
		append(&self.layers, make([]Rgba, self.width * self.height, self.allocator))
		clips := make([dynamic]Clip, self.allocator)
		append(&clips, Clip{full = true})
		append(&self.clip_stacks, clips)
	}

	// Removes the top layer and its clips.
	@(private = "file")
	software_painter_drop_layer :: proc(self: ^Software_Painter) {
		delete(pop(&self.layers), self.allocator)
		clips := pop(&self.clip_stacks)
		for &clip in clips {
			clip_destroy(&clip, self.allocator)
		}
		delete(clips)
	}

	// The clip of the top layer. Borrowed: valid until the clips change.
	@(private = "file", require_results)
	software_painter_clip :: proc(self: ^Software_Painter) -> ^Clip {
		clips := &self.clip_stacks[len(self.clip_stacks) - 1]
		return &clips[len(clips) - 1]
	}

	// Clips further by `mask`, which it takes ownership of.
	@(private = "file")
	software_painter_push_clip :: proc(self: ^Software_Painter, mask: Clip) {
		clip := clip_intersect(software_painter_clip(self), mask, self.allocator)
		append(&self.clip_stacks[len(self.clip_stacks) - 1], clip)
	}

	@(private = "file", require_results)
	software_painter_transform :: proc(self: ^Software_Painter) -> font_types.Matrix(f32) {
		return self.transforms[len(self.transforms) - 1]
	}

	// Font coordinates have their origin at the baseline and y pointing up.
	@(private = "file", require_results)
	software_painter_bitmap_transform :: proc(self: ^Software_Painter) -> font_types.Matrix(f32) {
		return font_types.matrix_mul(
			font_types.matrix_from_elements([6]f32{self.scale, 0.0, 0.0, -self.scale, -self.left_px, self.top_px}),
			software_painter_transform(self),
		)
	}

	// The premultiplied linear color of a palette's entry, or of the text's color:
	// in a mask's plane the weight of a paint that a layer colors, which is
	// transparent next to a mask. In a glyph without masks the text's color is
	// black.
	@(private = "file", require_results)
	software_painter_color :: proc(self: ^Software_Painter, palette_index: u16, alpha_multiplier: f32) -> Rgba {
		multiplier := support.clamp_nan(alpha_multiplier, 0.0, 1.0)
		foreground := palette_index == FOREGROUND_PALETTE_INDEX
		if self.dynamic_color {
			channel, painted := paint_channel(self.bindings, palette_index)
			if self.plane == MASK {
				weight: Rgba
				if painted {
					weight[channel] = multiplier
					weight[3] = multiplier
				}
				return weight
			}
			if painted {
				return {}
			}
		}
		color: [4]u8
		switch {
		case foreground:
			color = {0, 0, 0, 255}
		case int(palette_index) < len(self.palette):
			color = self.palette[palette_index]
		case:
			return {}
		}
		alpha := f32(color.a) / 255.0 * multiplier
		out: Rgba
		for channel, i in color.rgb {
			out[i] = srgb_to_linear(f32(channel) / 255.0) * alpha
		}
		out.a = alpha
		return out
	}

	// Returns memory from `self.allocator`; free it with `delete`.
	@(private = "file", require_results)
	software_painter_stops :: proc(self: ^Software_Painter, color_stops: []read_fonts.Color_Stop) -> []Premul_Stop {
		stops := make([]Premul_Stop, len(color_stops), self.allocator)
		for stop, i in color_stops {
			stops[i] = {stop.offset, software_painter_color(self, stop.palette_index, stop.alpha)}
		}
		return stops
	}

	// Composites `sample(p, data)` over each pixel in the clip, where `p` is the
	// pixel's center through `inverse` from font units. A sample that isn't `ok`
	// leaves its pixel.
	@(private = "file")
	software_painter_fill_clipped :: proc(
		self: ^Software_Painter,
		inverse: font_types.Matrix(f32),
		data: ^$D,
		$sample: proc(p: [2]f32, data: ^D) -> (color: Rgba, ok: bool),
	) {
		inverse := inverse
		clip := software_painter_clip(self)
		x0, y0, x1, y1 := 0, 0, self.width, self.height
		if !clip.full {
			x0, y0, x1, y1 = clip.x0, clip.y0, clip.x1, clip.y1
		}
		layer := self.layers[len(self.layers) - 1]
		for y in y0 ..< y1 {
			coverages := clip_row(clip, y)
			root_y := (self.top_px - (f32(y) + 0.5)) / self.scale
			for &dst, i in layer[y * self.width:][x0:x1] {
				coverage := f32(1.0) if clip.full else coverages[i]
				if coverage <= 0.0 {
					continue
				}
				root_x := (f32(x0 + i) + 0.5 + self.left_px) / self.scale
				brush_x, brush_y := font_types.matrix_transform(&inverse, root_x, root_y)
				color := sample({brush_x, brush_y}, data) or_continue
				dst = src_over(color * coverage, dst)
			}
		}
	}

	@(private = "file")
	software_painter_paint_brush :: proc(self: ^Software_Painter, brush: read_fonts.Brush) {
		switch b in brush {
		case read_fonts.Brush_Solid:
			color := software_painter_color(self, b.palette_index, b.alpha)
			if color.a > 0.0 {
				software_painter_fill_clipped(
					self,
					font_types.matrix_identity(f32),
					&color,
					proc(_: [2]f32, color: ^Rgba) -> (Rgba, bool) {return color^, true},
				)
			}
		case read_fonts.Brush_Linear_Gradient:
			Linear :: struct {
				stops:  []Premul_Stop,
				p0, d:  [2]f32,
				len_sq: f32,
				extend: read_fonts.Extend,
			}
			inverse, invertible := invert_matrix(software_painter_transform(self))
			if !invertible || len(b.color_stops) == 0 {
				return
			}
			linear := Linear {
				stops  = software_painter_stops(self, b.color_stops),
				p0     = {b.p0.x, b.p0.y},
				d      = {b.p1.x - b.p0.x, b.p1.y - b.p0.y},
				extend = b.extend,
			}
			defer delete(linear.stops, self.allocator)
			linear.len_sq = linear.d.x * linear.d.x + linear.d.y * linear.d.y
			software_painter_fill_clipped(self, inverse, &linear, proc(p: [2]f32, g: ^Linear) -> (Rgba, bool) {
				if len(g.stops) == 1 {
					return g.stops[0].color, true
				}
				if g.len_sq <= 1e-12 {
					return {}, false
				}
				t := ((p.x - g.p0.x) * g.d.x + (p.y - g.p0.y) * g.d.y) / g.len_sq
				return sample_stops(g.stops, t, g.extend), true
			})
		case read_fonts.Brush_Radial_Gradient:
			Radial :: struct {
				stops:     []Premul_Stop,
				c0, cd:    [2]f32,
				r0, rd, a: f32,
				extend:    read_fonts.Extend,
			}
			inverse, invertible := invert_matrix(software_painter_transform(self))
			if !invertible || len(b.color_stops) == 0 {
				return
			}
			radial := Radial {
				stops  = software_painter_stops(self, b.color_stops),
				c0     = {b.c0.x, b.c0.y},
				cd     = {b.c1.x - b.c0.x, b.c1.y - b.c0.y},
				r0     = b.r0,
				rd     = b.r1 - b.r0,
				extend = b.extend,
			}
			defer delete(radial.stops, self.allocator)
			radial.a = radial.cd.x * radial.cd.x + radial.cd.y * radial.cd.y - radial.rd * radial.rd
			software_painter_fill_clipped(
				self,
				inverse,
				&radial,
				proc(p: [2]f32, g: ^Radial) -> (color: Rgba, ok: bool) {
					t := solve_radial(p - g.c0, g.cd, g.r0, g.rd, g.a) or_return
					return sample_stops(g.stops, t, g.extend), true
				},
			)
		case read_fonts.Brush_Sweep_Gradient:
			Sweep :: struct {
				stops:        []Premul_Stop,
				c0:           [2]f32,
				start_, span: f32,
				extend:       read_fonts.Extend,
			}
			inverse, invertible := invert_matrix(software_painter_transform(self))
			if !invertible || len(b.color_stops) == 0 {
				return
			}
			sweep := Sweep {
				stops  = software_painter_stops(self, b.color_stops),
				c0     = {b.c0.x, b.c0.y},
				start_ = b.start_angle,
				span   = b.end_angle - b.start_angle,
				extend = b.extend,
			}
			defer delete(sweep.stops, self.allocator)
			software_painter_fill_clipped(
				self,
				inverse,
				&sweep,
				proc(p: [2]f32, g: ^Sweep) -> (Rgba, bool) {
					// The brush's angles are clockwise, in font units with y up.
					angle := support.rem_euclid(math.to_degrees(support.atan2(-(p.y - g.c0.y), p.x - g.c0.x)), 360.0)
					t: f32
					switch {
					case abs(g.span) > 1e-6:
						t = (angle - g.start_) / g.span
					case g.extend != .Pad:
						return {}, false
					case:
						t = 0.0 if angle < g.start_ else 1.0
					}
					return sample_stops(g.stops, t, g.extend), true
				},
			)
		}
	}

	// Appends the bitmap to the output as the plane it holds, and clears it.
	@(private = "file")
	software_painter_flush :: proc(self: ^Software_Painter) {
		// The atlas pads the glyph. Two transparent rows between planes keep
		// linear filtering inside each.
		if len(self.output) != 0 {
			resize(&self.output, len(self.output) + 8 * self.width)
		}
		start := len(self.output)
		resize(&self.output, start + self.width * self.height * 4)
		for &src, i in self.layers[0] {
			dst := self.output[start + i * 4:][:4]
			color := src
			src = {}
			if self.plane == MASK {
				dst[0], dst[1], dst[2], dst[3] = to_u8(color.r), to_u8(color.g), to_u8(color.b), to_u8(color.a)
				continue
			}
			alpha := support.clamp_nan(color.a, 0.0, 1.0)
			// The own part of a mixed gradient rounds down at ties and its mask
			// rounds up, so that two halves sum to 255.
			alpha_byte := 255 - to_u8(1.0 - alpha) if self.plane == GRADIENT else to_u8(alpha)
			encode_premultiplied(dst, color, alpha, alpha_byte)
		}
	}

	// The image, plane under plane, which the caller frees with
	// `mln_style.bitmap_image_destroy`.
	@(private = "file", require_results)
	software_painter_finish :: proc(self: ^Software_Painter) -> mln_style.Premultiplied_Image {
		software_painter_flush(self)
		output := self.output
		self.output = nil
		rows := len(output) / (4 * self.width)
		return {size = {u32(self.width), u32(rows)}, data = output}
	}

	@(private = "file", rodata)
	software_painter_vtable := read_fonts.Paint_Sink_VTable {
		push_transform      = software_painter_push_transform,
		pop_transform       = software_painter_pop_transform,
		push_clip_glyph     = software_painter_push_clip_glyph,
		push_clip_box       = software_painter_push_clip_box,
		pop_clip            = software_painter_pop_clip,
		fill                = software_painter_fill,
		push_layer          = software_painter_push_layer,
		pop_layer_with_mode = software_painter_pop_layer_with_mode,
	}

	@(private = "file")
	software_painter_push_transform :: proc(sink: ^read_fonts.Paint_Sink, transform: font_types.Matrix(f32)) {
		self := container_of(sink, Software_Painter, "paint_sink")
		append(&self.transforms, font_types.matrix_mul(software_painter_transform(self), transform))
	}

	@(private = "file")
	software_painter_pop_transform :: proc(sink: ^read_fonts.Paint_Sink) {
		self := container_of(sink, Software_Painter, "paint_sink")
		if len(self.transforms) > 1 {
			pop(&self.transforms)
		}
	}

	@(private = "file")
	software_painter_push_clip_glyph :: proc(sink: ^read_fonts.Paint_Sink, glyph: font_types.Glyph_Id) {
		self := container_of(sink, Software_Painter, "paint_sink")
		scratch := self.scratch
		kurbo.bez_path_clear(&scratch.path)
		transformed := read_fonts.path_transform_sink_make(&scratch.path_sink, software_painter_bitmap_transform(self))
		mask: Clip
		if outline, found := read_fonts.outline_glyphs_get(&self.outlines, glyph); found {
			options := read_fonts.Draw_Options{}
			_, err := read_fonts.outline_glyph_draw(
				&outline,
				&options,
				read_fonts.Draw_Memory_Scratch{},
				&transformed.path_sink,
			)
			if err == .None {
				mask = colr_scratch_mask(scratch, self.width, self.height, self.allocator)
			}
		}
		software_painter_push_clip(self, mask)
	}

	@(private = "file")
	software_painter_push_clip_box :: proc(sink: ^read_fonts.Paint_Sink, clip_box: font_types.Bounding_Box(f32)) {
		self := container_of(sink, Software_Painter, "paint_sink")
		transform := software_painter_bitmap_transform(self)
		path := &self.scratch.path
		kurbo.bez_path_clear(path)
		corners := [4][2]f32 {
			{clip_box.x_min, clip_box.y_min},
			{clip_box.x_max, clip_box.y_min},
			{clip_box.x_max, clip_box.y_max},
			{clip_box.x_min, clip_box.y_max},
		}
		for corner, i in corners {
			x, y := font_types.matrix_transform(&transform, corner.x, corner.y)
			if i == 0 {
				kurbo.bez_path_move_to(path, {f64(x), f64(y)})
			} else {
				kurbo.bez_path_line_to(path, {f64(x), f64(y)})
			}
		}
		kurbo.bez_path_close_path(path)
		software_painter_push_clip(self, colr_scratch_mask(self.scratch, self.width, self.height, self.allocator))
	}

	@(private = "file")
	software_painter_pop_clip :: proc(sink: ^read_fonts.Paint_Sink) {
		self := container_of(sink, Software_Painter, "paint_sink")
		clips := &self.clip_stacks[len(self.clip_stacks) - 1]
		if len(clips) > 1 {
			clip := pop(clips)
			clip_destroy(&clip, self.allocator)
		}
	}

	@(private = "file")
	software_painter_fill :: proc(sink: ^read_fonts.Paint_Sink, brush: read_fonts.Brush) {
		self := container_of(sink, Software_Painter, "paint_sink")
		if self.dynamic_color {
			kind, _ := ink(self.bindings, brush)
			if self.plane != 0 && (kind != FIXED || self.plane != FIXED) {
				software_painter_flush(self)
			}
			self.plane = kind
			if kind == GRADIENT {
				// Gradient stops interpolate in premultiplied linear RGB, so the
				// brush splits into its own colors and the weights of the paints.
				software_painter_paint_brush(self, brush)
				software_painter_flush(self)
				self.plane = MASK
			}
		}
		software_painter_paint_brush(self, brush)
	}

	@(private = "file")
	software_painter_push_layer :: proc(sink: ^read_fonts.Paint_Sink, _: read_fonts.Composite_Mode) {
		self := container_of(sink, Software_Painter, "paint_sink")
		// Source-over is associative when the group has no clip.
		if !self.flatten_groups {
			software_painter_add_layer(self)
		}
	}

	@(private = "file")
	software_painter_pop_layer_with_mode :: proc(sink: ^read_fonts.Paint_Sink, mode: read_fonts.Composite_Mode) {
		self := container_of(sink, Software_Painter, "paint_sink")
		if len(self.layers) <= 1 {
			return
		}
		top := len(self.layers) - 1
		src_layer, dst_layer := self.layers[top], self.layers[top - 1]
		clips := self.clip_stacks[top - 1]
		clip := &clips[len(clips) - 1]
		if clip.full {
			for &dst, i in dst_layer {
				dst = composite(src_layer[i], dst, mode)
			}
		} else {
			for y in clip.y0 ..< clip.y1 {
				row := y * self.width + clip.x0
				for coverage, i in clip_row(clip, y) {
					if coverage <= 0.0 {
						continue
					}
					dst := &dst_layer[row + i]
					blended := composite(src_layer[row + i], dst^, mode)
					dst^ = blended if coverage >= 1.0 else dst^ * (1.0 - coverage) + blended * coverage
				}
			}
		}
		software_painter_drop_layer(self)
	}

	@(private = "file", require_results)
	srgb_to_linear :: proc(c_: f32) -> f32 {
		return c_ / 12.92 if c_ <= 0.04045 else math.pow((c_ + 0.055) / 1.055, 2.4)
	}

	@(private = "file", require_results)
	linear_to_srgb :: proc(c_: f32) -> f32 {
		in_range := support.clamp_nan(c_, 0.0, 1.0)
		return in_range * 12.92 if in_range <= 0.003_130_8 else 1.055 * math.pow(in_range, f32(1.0 / 2.4)) - 0.055
	}

	@(private = "file", require_results)
	to_u8 :: proc(v: f32) -> u8 {
		return support.saturating_cast(u8, support.clamp_nan(v, 0.0, 1.0) * 255.0 + 0.5)
	}

	@(private = "file", require_results)
	src_over :: proc(src, dst: Rgba) -> Rgba {
		return src + dst * (1.0 - src.a)
	}

	@(private = "file", require_results)
	invert_matrix :: proc(m: font_types.Matrix(f32)) -> (inverse: font_types.Matrix(f32), ok: bool) {
		det := m.xx * m.yy - m.xy * m.yx
		if abs(det) < 1e-12 || !support.is_finite(det) {
			return
		}
		inv := 1.0 / det
		xx, xy := m.yy * inv, -m.xy * inv
		yx, yy := -m.yx * inv, m.xx * inv
		return {xx = xx, yx = yx, xy = xy, yy = yy, dx = -(xx * m.dx + xy * m.dy), dy = -(yx * m.dx + yy * m.dy)}, true
	}

	// The largest `t` where the point `pd` from the first center is on the circle
	// that is `t` of the way between the two, `|pd - t * cd|^2 = (r0 + t * rd)^2`,
	// with a radius that isn't negative. `a` is `cd . cd - rd * rd`.
	@(private = "file", require_results)
	solve_radial :: proc(pd, cd: [2]f32, r0, rd, a: f32) -> (t: f32, ok: bool) {
		half_b := -(pd.x * cd.x + pd.y * cd.y + r0 * rd)
		c := pd.x * pd.x + pd.y * pd.y - r0 * r0
		if abs(a) < 1e-6 {
			if abs(half_b) < 1e-6 {
				return
			}
			t = -c / (2.0 * half_b)
			return t, r0 + t * rd >= 0.0
		}
		discriminant := half_b * half_b - a * c
		if discriminant < 0.0 {
			return
		}
		root := math.sqrt(discriminant)
		t1, t2 := (-half_b + root) / a, (-half_b - root) / a
		high, low := t1, t2
		if !(t1 >= t2) {
			high, low = t2, t1
		}
		if r0 + high * rd >= 0.0 {
			return high, true
		}
		return low, r0 + low * rd >= 0.0
	}

	// The color of the gradient at `t`. `stops` isn't empty.
	@(private = "file", require_results)
	sample_stops :: proc(stops: []Premul_Stop, t: f32, extend: read_fonts.Extend) -> Rgba {
		first, last := stops[0], stops[len(stops) - 1]
		if len(stops) == 1 || !support.is_finite(t) {
			return first.color
		}
		u: f32
		switch extend {
		case .Repeat:
			u = support.rem_euclid(t, 1.0)
		case .Reflect:
			u = support.rem_euclid(t, 2.0)
			u = 2.0 - u if u > 1.0 else u
		case .Pad, .Unknown:
			u = clamp(t, 0.0, 1.0)
		}
		if u <= first.offset {
			return first.color
		}
		if u >= last.offset {
			return last.color
		}
		for i in 1 ..< len(stops) {
			a, b := stops[i - 1], stops[i]
			if u <= b.offset {
				span := b.offset - a.offset
				if span <= 1e-6 {
					return a.color
				}
				f := support.clamp_nan((u - a.offset) / span, 0.0, 1.0)
				return a.color * (1.0 - f) + b.color * f
			}
		}
		return last.color
	}

	// Composites premultiplied `src` over premultiplied `dst`, as W3C Compositing
	// and Blending Level 1 and OpenType's composite modes define it.
	@(private = "file", require_results)
	composite :: proc(src, dst: Rgba, mode: read_fonts.Composite_Mode) -> Rgba {
		sa, da := src.a, dst.a
		blended: [3]f32
		// The straight colors that the blend modes take.
		cs, cb: [3]f32
		#partial switch mode {
		case .Clear:
			return {}
		case .Src:
			return src
		case .Dest:
			return dst
		case .Src_Over, .Unknown:
			return src_over(src, dst)
		case .Dest_Over:
			return src_over(dst, src)
		case .Src_In:
			return src * da
		case .Dest_In:
			return dst * sa
		case .Src_Out:
			return src * (1.0 - da)
		case .Dest_Out:
			return dst * (1.0 - sa)
		case .Src_Atop:
			out := src * da + dst * (1.0 - sa)
			out.a = da
			return out
		case .Dest_Atop:
			out := dst * sa + src * (1.0 - da)
			out.a = sa
			return out
		case .Xor:
			return src * (1.0 - da) + dst * (1.0 - sa)
		case .Plus:
			out := src + dst
			for &channel in out {
				channel = support.min_num(channel, 1.0)
			}
			return out
		case:
			cs, cb = unpremul(src), unpremul(dst)
		}

		#partial switch mode {
		case .Multiply:
			blended = cb * cs
		case .Screen:
			blended = cb + cs - cb * cs
		case .Overlay:
			for &channel, i in blended {
				channel = hard_light(cs[i], cb[i])
			}
		case .Darken:
			for &channel, i in blended {
				channel = min(cb[i], cs[i])
			}
		case .Lighten:
			for &channel, i in blended {
				channel = max(cb[i], cs[i])
			}
		case .Color_Dodge:
			for &channel, i in blended {
				channel = color_dodge(cb[i], cs[i])
			}
		case .Color_Burn:
			for &channel, i in blended {
				channel = color_burn(cb[i], cs[i])
			}
		case .Hard_Light:
			for &channel, i in blended {
				channel = hard_light(cb[i], cs[i])
			}
		case .Soft_Light:
			for &channel, i in blended {
				channel = soft_light(cb[i], cs[i])
			}
		case .Difference:
			for &channel, i in blended {
				channel = abs(cb[i] - cs[i])
			}
		case .Exclusion:
			blended = cb + cs - 2.0 * cb * cs
		case .Hsl_Hue:
			blended = set_luminance(set_saturation(cs, saturation(cb)), luminance(cb))
		case .Hsl_Saturation:
			blended = set_luminance(set_saturation(cb, saturation(cs)), luminance(cb))
		case .Hsl_Color:
			blended = set_luminance(cs, luminance(cb))
		case .Hsl_Luminosity:
			blended = set_luminance(cb, luminance(cs))
		case:
			blended = cs
		}
		alpha := sa + da - sa * da
		out: Rgba
		for channel, i in blended {
			mixed := (1.0 - da) * src[i] + (1.0 - sa) * dst[i] + sa * da * channel
			out[i] = support.clamp_nan(mixed, 0.0, alpha)
		}
		out.a = support.clamp_nan(alpha, 0.0, 1.0)
		return out
	}

	@(private = "file", require_results)
	unpremul :: proc(c_: Rgba) -> (out: [3]f32) {
		if c_.a > 1e-6 {
			for &channel, i in out {
				channel = support.clamp_nan(c_[i] / c_.a, 0.0, 1.0)
			}
		}
		return out
	}

	@(private = "file", require_results)
	hard_light :: proc(cb, cs: f32) -> f32 {
		if cs <= 0.5 {
			return cb * (2.0 * cs)
		}
		s := 2.0 * cs - 1.0
		return cb + s - cb * s
	}

	@(private = "file", require_results)
	color_dodge :: proc(cb, cs: f32) -> f32 {
		switch {
		case cb <= 0.0:
			return 0.0
		case cs >= 1.0:
			return 1.0
		}
		return min(cb / (1.0 - cs), 1.0)
	}

	@(private = "file", require_results)
	color_burn :: proc(cb, cs: f32) -> f32 {
		switch {
		case cb >= 1.0:
			return 1.0
		case cs <= 0.0:
			return 0.0
		}
		return 1.0 - min((1.0 - cb) / cs, 1.0)
	}

	@(private = "file", require_results)
	soft_light :: proc(cb, cs: f32) -> f32 {
		if cs <= 0.5 {
			return cb - (1.0 - 2.0 * cs) * cb * (1.0 - cb)
		}
		d := ((16.0 * cb - 12.0) * cb + 4.0) * cb if cb <= 0.25 else math.sqrt(cb)
		return cb + (2.0 * cs - 1.0) * (d - cb)
	}

	@(private = "file", require_results)
	luminance :: proc(c_: [3]f32) -> f32 {
		return 0.3 * c_.r + 0.59 * c_.g + 0.11 * c_.b
	}

	@(private = "file", require_results)
	saturation :: proc(c_: [3]f32) -> f32 {
		return max(c_.r, c_.g, c_.b) - min(c_.r, c_.g, c_.b)
	}

	// The color brought into 0..=1 at its luminance.
	@(private = "file", require_results)
	clip_color :: proc(c_: [3]f32) -> [3]f32 {
		c_ := c_
		l := luminance(c_)
		n, x := min(c_.r, c_.g, c_.b), max(c_.r, c_.g, c_.b)
		if n < 0.0 && abs(l - n) > 1e-6 {
			c_ = l + (c_ - l) * (l / (l - n))
		}
		if x > 1.0 && abs(x - l) > 1e-6 {
			c_ = l + (c_ - l) * ((1.0 - l) / (x - l))
		}
		return c_
	}

	@(private = "file", require_results)
	set_luminance :: proc(c_: [3]f32, l: f32) -> [3]f32 {
		return clip_color(c_ + (l - luminance(c_)))
	}

	// The color with its smallest channel at 0, its largest at `s`, and the middle
	// one in proportion.
	@(private = "file", require_results)
	set_saturation :: proc(c_: [3]f32, s: f32) -> [3]f32 {
		low := min(c_.r, c_.g, c_.b)
		span := max(c_.r, c_.g, c_.b) - low
		if span <= 1e-6 {
			return {}
		}
		return (c_ - low) * s / span
	}
}
