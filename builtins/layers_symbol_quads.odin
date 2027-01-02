package mln_builtins

import "core:math"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// How a quad samples its atlas.
@(private)
Quad_Paint :: union #no_nil {
	// An icon of its own, distance field or not.
	Quad_Paint_Icon,
	// A glyph, whose paint determines the atlas margin and any additional planes.
	mln_engine.Glyph_Paint,
	// The distance field of an image within a text. It lies in the icons' atlas, but
	// takes the text's fill and halo, and its scale.
	Quad_Paint_Inline_Sdf,
}

@(private)
Quad_Paint_Icon :: struct {}

@(private)
Quad_Paint_Inline_Sdf :: struct {
	scale: f32,
}

// A glyph's or an icon's quad, relative to its symbol's anchor.
@(private)
Symbol_Quad :: struct {
	tl:              [2]f32,
	tr:              [2]f32,
	bl:              [2]f32,
	br:              [2]f32,
	// The quad's image in the atlas.
	tex:             mln_engine.Rect_U16,
	// The offsets, in pixels, of a stretched icon's corners that the
	// shader doesn't scale with its size: its fixed parts at the icon size
	// it was laid out at.
	pixel_offset_tl: [2]f32,
	pixel_offset_br: [2]f32,
	// The glyph's offset along a line it follows.
	glyph_offset:    [2]f32,
	// The glyph's ungrouped along-line center offset. Matches
	// `glyph_offset.x` but for grouped line glyphs, where `glyph_offset.x`
	// is the shared group center.
	glyph_center_x:  f32,
	paint:           Quad_Paint,
	section_index:   int,
	// The smallest scale of a stretched icon, where its fixed parts fill it.
	min_font_scale:  [2]f32,
}

// The quads own nothing: free the list with `delete`.
@(private)
Symbol_Quads :: [dynamic]Symbol_Quad

// The border around an image in the atlas: its padding.
@(private = "file")
BORDER :: mln_engine.IMAGE_POSITION_PADDING

// The buffer around a glyph in its rect that its metrics don't include: the
// glyph SDF's border of 3 and the atlas padding of 1.
@(private = "file")
GLYPH_RECT_BUFFER :: f32(4.0)

// The total length of `stretches` within `min_..max_`.
@(private = "file")
stretch_within :: proc(stretches: []mln_style.Image_Stretch, min_, max_: f32) -> f32 {
	sum := f32(0.0)
	for stretch in stretches {
		sum += support.clamp_nan(stretch.end, min_, max_) - support.clamp_nan(stretch.start, min_, max_)
	}
	return sum
}

// A position along one axis of an icon's image: `stretch` pixels of its
// stretchable parts and `fixed` pixels of the rest.
@(private = "file")
Cut :: struct {
	fixed:   f32,
	stretch: f32,
}

// The position in the image, in pixels.
@(private = "file")
cut_texel :: proc(self: Cut) -> f32 {
	return self.stretch + self.fixed
}

// How one axis of an icon's image maps to its quad: the stretchable parts
// stretch with the icon's size, the rest keeps its size in pixels.
@(private = "file")
Stretch_Axis :: struct {
	stretches:       []mln_style.Image_Stretch, // Borrowed: valid during the `icon_quads` call that builds it.
	// The image's stretchable and fixed pixels.
	stretch_size:    f32,
	fixed_size:      f32,
	// The stretchable and fixed pixels before the icon's content, and
	// within it. Without content, the content is the whole image.
	stretch_offset:  f32,
	stretch_content: f32,
	fixed_offset:    f32,
	fixed_content:   f32,
	// Where the icon starts on this axis, and its size, in ems.
	icon_start:      f32,
	icon_size:       f32,
}

// `content` is where the image's content starts and ends on the axis.
// Borrows `stretches`.
@(private = "file")
stretch_axis_make :: proc(
	stretches: []mln_style.Image_Stretch,
	image_size: f32,
	content: Maybe([2]f32),
	icon_start: f32,
	icon_size: f32,
) -> Stretch_Axis {
	stretch_size := f32(0.0)
	for stretch in stretches {
		stretch_size += stretch.end - stretch.start
	}
	fixed_size := image_size - stretch_size
	stretch_offset, stretch_content := f32(0.0), stretch_size
	fixed_offset, fixed_content := f32(0.0), fixed_size
	if range, ok := content.?; ok {
		start, end := range[0], range[1]
		stretch_offset = stretch_within(stretches, 0.0, start)
		stretch_content = stretch_within(stretches, start, end)
		fixed_offset = start - stretch_offset
		fixed_content = end - start - stretch_content
	}
	return {
		stretches = stretches,
		stretch_size = stretch_size,
		fixed_size = fixed_size,
		stretch_offset = stretch_offset,
		stretch_content = stretch_content,
		fixed_offset = fixed_offset,
		fixed_content = fixed_content,
		icon_start = icon_start,
		icon_size = icon_size,
	}
}

// Where `cut` is in the quad, in ems.
@(private = "file")
stretch_axis_em :: proc(self: ^Stretch_Axis, cut: Cut) -> f32 {
	return self.icon_start + self.icon_size * (cut.stretch - self.stretch_offset) / self.stretch_content
}

// How far `cut` is from where `stretch_axis_em` puts it, in image pixels.
@(private = "file")
stretch_axis_px :: proc(self: ^Stretch_Axis, cut: Cut) -> f32 {
	return cut.fixed - self.fixed_offset - self.fixed_content * cut.stretch / self.stretch_size
}

// The cuts at the image's edges, including its border, and at the
// edges of its stretchable parts. Returns memory from `allocator`; free it
// with `delete`.
@(private = "file")
stretch_axis_cuts :: proc(self: ^Stretch_Axis, allocator := context.allocator) -> []Cut {
	cuts := make([dynamic]Cut, 0, 2 * len(self.stretches) + 2, allocator)
	append(&cuts, Cut{fixed = -f32(BORDER)})
	stretched := f32(0.0)
	for stretch in self.stretches {
		start, end := stretch.start, stretch.end
		append(&cuts, Cut{fixed = start - stretched, stretch = stretched})
		append(&cuts, Cut{fixed = start - stretched, stretch = stretched + (end - start)})
		stretched += end - start
	}
	append(&cuts, Cut{fixed = self.fixed_size + f32(BORDER), stretch = self.stretch_size})
	return cuts[:]
}

// The quads of `shaped_icon`, laid out at `icon_size` and rotated by
// `icon_rotate` degrees. An icon fitted to its text with stretchable parts
// is cut into a quad for each part, so that only the stretchable ones
// stretch and the fixed ones scale with `icon_size`. Other icons scale as a
// whole.
//
// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
icon_quads :: proc(
	shaped_icon: ^mln_engine.Positioned_Icon,
	icon_size: f32,
	icon_rotate: f32,
	has_icon_text_fit: bool,
	allocator := context.allocator,
) -> Symbol_Quads {
	// What `quad` makes an icon's quads with.
	Quad_Env :: struct {
		x:              Stretch_Axis,
		y:              Stretch_Axis,
		rotation:       Maybe([2]f32),
		image_origin:   [2]f32,
		fixed_scale:    f32,
		min_font_scale: [2]f32,
	}
	rotate :: proc(env: ^Quad_Env, p: [2]f32) -> [2]f32 {
		rotation, ok := env.rotation.?
		return glam.vec2_rotate(rotation, p) if ok else p
	}
	quad :: proc(env: ^Quad_Env, left, top, right, bottom: Cut) -> Symbol_Quad {
		x, y := &env.x, &env.y
		x1, y1 := cut_texel(left), cut_texel(top)
		x2, y2 := cut_texel(right), cut_texel(bottom)
		return {
			tl = rotate(env, {stretch_axis_em(x, left), stretch_axis_em(y, top)}),
			tr = rotate(env, {stretch_axis_em(x, right), stretch_axis_em(y, top)}),
			bl = rotate(env, {stretch_axis_em(x, left), stretch_axis_em(y, bottom)}),
			br = rotate(env, {stretch_axis_em(x, right), stretch_axis_em(y, bottom)}),
			tex = {
				x = support.saturating_cast(u16, env.image_origin.x + x1),
				y = support.saturating_cast(u16, env.image_origin.y + y1),
				w = support.saturating_cast(u16, x2 - x1),
				h = support.saturating_cast(u16, y2 - y1),
			},
			pixel_offset_tl = [2]f32{stretch_axis_px(x, left), stretch_axis_px(y, top)} * env.fixed_scale,
			pixel_offset_br = [2]f32{stretch_axis_px(x, right), stretch_axis_px(y, bottom)} * env.fixed_scale,
			paint = Quad_Paint_Icon{},
			min_font_scale = env.min_font_scale,
		}
	}

	image := &shaped_icon.image
	// Image pixels to the pixels that the shader doesn't scale.
	fixed_scale := icon_size / image.pixel_ratio
	image_width := f32(image.padded_rect.w - 2 * BORDER)
	image_height := f32(image.padded_rect.h - 2 * BORDER)
	full_x := [1]mln_style.Image_Stretch{{0.0, image_width}}
	full_y := [1]mln_style.Image_Stretch{{0.0, image_height}}
	// An icon that isn't fitted to text stretches as a whole.
	stretch_x := image.stretch_x[:] if has_icon_text_fit && len(image.stretch_x) > 0 else full_x[:]
	stretch_y := image.stretch_y[:] if has_icon_text_fit && len(image.stretch_y) > 0 else full_y[:]

	content_x, content_y: Maybe([2]f32)
	if content, ok := image.content.?; ok && has_icon_text_fit {
		content_x = [2]f32{content.left, content.right}
		content_y = [2]f32{content.top, content.bottom}
	}
	bounds := mln_engine.positioned_icon_text_fit_bounds(shaped_icon) if has_icon_text_fit else shaped_icon.bounds

	x := stretch_axis_make(stretch_x, image_width, content_x, bounds.left, mln_engine.glyph_bounds_width(&bounds))
	y := stretch_axis_make(stretch_y, image_height, content_y, bounds.top, mln_engine.glyph_bounds_height(&bounds))

	rotation: Maybe([2]f32)
	if icon_rotate != 0.0 {
		rotation = glam.vec2_from_angle(mln_style.deg2radf(icon_rotate))
	}
	env := Quad_Env {
		x              = x,
		y              = y,
		rotation       = rotation,
		image_origin   = {f32(image.padded_rect.x + BORDER), f32(image.padded_rect.y + BORDER)},
		fixed_scale    = fixed_scale,
		min_font_scale = [2]f32{x.fixed_content, y.fixed_content} * fixed_scale / [2]f32{x.icon_size, y.icon_size},
	}

	if !has_icon_text_fit || (len(image.stretch_x) == 0 && len(image.stretch_y) == 0) {
		// The whole image, and the border around it.
		start := Cut {
			stretch = -1.0,
		}
		quads := make(Symbol_Quads, 0, 1, allocator)
		append(&quads, quad(&env, start, start, {stretch = image_width + 1.0}, {stretch = image_height + 1.0}))
		return quads
	}
	x_cuts := stretch_axis_cuts(&x, context.temp_allocator)
	y_cuts := stretch_axis_cuts(&y, context.temp_allocator)
	quads := make(Symbol_Quads, 0, (len(x_cuts) - 1) * (len(y_cuts) - 1), allocator)
	for i in 0 ..< len(x_cuts) - 1 {
		for j in 0 ..< len(y_cuts) - 1 {
			append(&quads, quad(&env, x_cuts[i], y_cuts[j], x_cuts[i + 1], y_cuts[j + 1]))
		}
	}
	return quads
}

// The quads of the glyphs and images in `shaped_text`. A glyph without
// area has none.
//
// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
glyph_quads :: proc(
	shaped_text: ^mln_engine.Shaping,
	text_offset: [2]f32,
	text_rotate: f32,
	text_rotation_alignment: mln_style.Text_Rotation_Alignment_Type,
	placement: mln_style.Symbol_Placement_Type,
	icons: ^mln_engine.Image_Positions,
	allow_vertical_placement: bool,
	allocator := context.allocator,
) -> Symbol_Quads {
	text_rotation: Maybe([2]f32)
	if text_rotate != 0.0 {
		text_rotation = glam.vec2_from_angle(mln_style.deg2radf(text_rotate))
	}
	along_line := text_rotation_alignment != .Viewport && placement != .Point

	quads := make(Symbol_Quads, 0, len(shaped_text.glyphs), allocator)

	for line in shaped_text.lines {
		group_center_x: Maybe(f32)
		line_glyphs := mln_engine.shaping_line_glyphs(shaped_text, line)
		for &glyph, i in line_glyphs {
			if along_line && (i == 0 || glyph.group != line_glyphs[i - 1].group) {
				group_center_x = group_center(line_glyphs[i:])
			}
			rect := glyph.rect
			glyph_paint := glyph.metrics.paint
			if mln_engine.glyph_paint_planes(glyph_paint) > 2 {
				rect.h /= mln_engine.glyph_paint_plane_count(glyph_paint)
			}
			if rect.w == 0 || rect.h == 0 {
				continue
			}

			scale := glyph.metrics.texture_scale
			rect_buffer: [2]f32
			pixel_ratio, image_width: f32
			is_image: bool
			paint: Quad_Paint = glyph_paint
			switch content in glyph.content {
			case string:
				image := (&icons[content]) or_continue
				rect_buffer = f32(mln_engine.IMAGE_POSITION_PADDING) / image.pixel_ratio
				pixel_ratio = image.pixel_ratio
				if image.sdf {
					paint = Quad_Paint_Inline_Sdf{glyph.scale}
				}
				is_image = true
				image_width = f32(support.saturating_cast(u32, mln_engine.image_position_display_size(image)[0]))
			case mln_engine.Glyph_ID:
				pixel_ratio = 1.0
				if mln_engine.glyph_paint_is_color(glyph_paint) {
					rect_buffer = f32(mln_engine.IMAGE_POSITION_PADDING) / scale
				} else {
					rect_buffer = 6.0 if glyph_paint == mln_engine.GLYPH_PAINT_OUTLINE else GLYPH_RECT_BUFFER
				}
			}

			rotate_vertical_glyph := (along_line || allow_vertical_placement) && glyph.vertical
			half_advance := f32(glyph.metrics.advance) * glyph.scale / 2.0

			// Align images and scaled glyphs in the middle of a vertical line.
			line_offset := f32(0.0)
			if allow_vertical_placement && shaped_text.verticalizable {
				line_offset = line.line_offset / 2.0
				if is_image {
					line_offset += (mln_engine.ONE_EM - image_width * glyph.scale) / 2.0
				} else {
					line_offset += (1.0 - glyph.scale) * mln_engine.ONE_EM
				}
			}

			center_x := glyph.x + half_advance
			pivot_x := center_x
			local_x := -half_advance
			glyph_center_x := f32(0.0)
			if along_line {
				if !rotate_vertical_glyph {
					pivot_x = group_center_x.? or_else center_x
					local_x = glyph.x - pivot_x
				}
				glyph_center_x = center_x if glyph.metrics.advance > 0 else pivot_x
			}
			glyph_offset := [2]f32{pivot_x, glyph.y} if along_line else [2]f32{}

			label_offset := [2]f32{}
			if !along_line {
				label_offset = {center_x + text_offset[0], glyph.y + text_offset[1] - line_offset}
			}
			// A vertical glyph is rotated first and moved to its offset after.
			built_in_offset, verticalized_label_offset := label_offset, [2]f32{}
			if rotate_vertical_glyph {
				built_in_offset, verticalized_label_offset = {}, label_offset
			}

			// The rect buffer is in 1x logical units; only rect.w/h carry the
			// texture scale of each axis. Fractional left/top metrics keep
			// scaled glyphs centered.
			x1 := (glyph.metrics.left - rect_buffer.x) * glyph.scale + local_x + built_in_offset.x
			y1 := (-glyph.metrics.top - rect_buffer.y) * glyph.scale + built_in_offset.y
			x2 := x1 + f32(rect.w) / scale.x * glyph.scale / pixel_ratio
			y2 := y1 + f32(rect.h) / scale.y * glyph.scale / pixel_ratio
			corners := [4][2]f32{{x1, y1}, {x2, y1}, {x1, y2}, {x2, y2}}

			if rotate_vertical_glyph {
				// Vertical-supporting glyphs are laid out in 24x24 point boxes
				// (1 square em) In horizontal orientation, the y values for
				// glyphs are below the midline and we use a y offset of -17 to
				// pull them up to the middle. By rotating counter-clockwise
				// around the point at the center of the left edge of a 24x24
				// layout box centered below the midline, we align the center of
				// the glyphs with the horizontal midline, so the y offset is no
				// longer necessary, but we also pull the glyph to the left
				// along the x axis. The y coordinate includes the baseline's
				// y offset, which needs to be accounted for when the glyph is
				// rotated and translated.
				center := [2]f32{-half_advance, half_advance - mln_engine.SHAPING_Y_OFFSET}

				// The x half-width offset correction is the difference
				// between full-width and half-width advance: 0 for full-width
				// glyphs, and it pulls up half-width glyphs.
				x_half_width_offset_correction := mln_engine.ONE_EM / 2.0 - half_advance
				y_image_offset_correction := x_half_width_offset_correction if is_image else 0.0
				offset_correction := [2]f32 {
					5.0 - mln_engine.SHAPING_Y_OFFSET - x_half_width_offset_correction,
					-y_image_offset_correction,
				}

				for &p in corners {
					// A quarter turn counter-clockwise, with y down.
					d := p - center
					p = [2]f32{d.y, -d.x} + center + offset_correction + verticalized_label_offset
				}
			}

			if rotation, ok := text_rotation.?; ok {
				for &p in corners {
					p = glam.vec2_rotate(rotation, p)
				}
			}

			append(
				&quads,
				Symbol_Quad {
					tl = corners[0],
					tr = corners[1],
					bl = corners[2],
					br = corners[3],
					tex = rect,
					glyph_offset = glyph_offset,
					glyph_center_x = glyph_center_x,
					paint = paint,
					section_index = glyph.section_index,
				},
			)
		}
	}

	return quads
}

// The center along the line of the group that starts `glyphs`, which its
// glyphs, such as combining marks with their base or a run of joined Arabic,
// share so that they stand and turn as one; nil for a group of one glyph.
@(private = "file", require_results)
group_center :: proc(glyphs: []mln_engine.Positioned_Glyph) -> Maybe(f32) {
	first := &glyphs[0]
	if len(glyphs) == 1 || glyphs[1].group != first.group {
		return nil
	}
	min_x, max_x := math.INF_F32, math.NEG_INF_F32
	for &glyph in glyphs {
		if glyph.group != first.group {
			break
		}
		if glyph.metrics.advance > 0 {
			min_x = support.min_num(min_x, glyph.x)
			max_x = support.max_num(max_x, glyph.x + f32(glyph.metrics.advance) * glyph.scale)
		}
	}
	if min_x <= max_x {
		return support.midpoint(min_x, max_x)
	}
	return first.x + f32(first.metrics.advance) * first.scale / 2.0
}
