package mln_engine

import "core:math"
import "core:slice"
import "core:unicode/utf8"
import mln_style "mln:style"
import "mln:support"

// The images of a style's `font` sprites: a text, shaped as a label's line is and
// drawn with the same glyphs, in one image.

// The images that a resolve asks for and the glyphs that they need, in the memory of
// one allocator. Make one with `glyph_image_batch_make`.
@(private)
Glyph_Image_Batch :: struct {
	dependencies: Glyph_Dependencies, // Owned.
	requests:     [dynamic]Glyph_Image_Request, // Owned, with what they hold.
}

@(private)
Glyph_Image_Request :: struct {
	id:    string, // Borrowed: valid while the image's dependencies are.
	scale: u8,
	stack: Font_Stack,
	// The text in visual order, each run in a direction and a face; none for a text
	// with a character that the face lacks.
	runs:  []Glyph_Image_Run,
}

@(private)
Glyph_Image_Run :: struct {
	font:        Glyph_Font,
	orientation: Text_Orientation,
	text:        []rune,
}

// An empty batch. It and what is added live in `allocator`, such as an arena, which
// frees them together.
@(private, require_results)
glyph_image_batch_make :: proc(allocator := context.allocator) -> Glyph_Image_Batch {
	return {
		dependencies = glyph_dependencies_default(allocator),
		requests = make([dynamic]Glyph_Image_Request, allocator),
	}
}

// Asks for the image `id`, which shows `text` in the style's font face `family`, at
// `scale`. Borrows `id`.
@(private)
glyph_image_batch_add :: proc(
	self: ^Glyph_Image_Batch,
	id: string,
	family: string,
	text: string,
	scale: u8,
	store: ^Glyph_Store,
) {
	allocator := self.requests.allocator
	stack := font_stack_make(family, allocator)
	runs := glyph_image_runs(text, family, store, allocator)
	for run in runs {
		// The face must load before shaping can name the glyphs.
		glyph_dependencies_record_pbf_glyphs(&self.dependencies, &stack, 0, {{font = run.font}})
		glyph_dependencies_record_shape(
			&self.dependencies,
			&stack,
			{font = run.font, orientation = run.orientation},
			run.text,
			{scales = scale},
		)
	}
	append(&self.requests, Glyph_Image_Request{id = id, scale = scale, stack = stack, runs = runs})
}

// The runs of `text` in the style's faces called `family`, in visual order: none
// where they lack a character. Returns memory from `allocator`.
@(private = "file", require_results)
glyph_image_runs :: proc(
	text: string,
	family: string,
	store: ^Glyph_Store,
	allocator := context.allocator,
) -> []Glyph_Image_Run {
	runs := make([dynamic]Glyph_Image_Run, allocator)
	// The directions are those of the whole line. The characters of a run stay in
	// logical order for shaping, so its parts of one face are turned around instead.
	for run in visual_runs(utf8.string_to_runes(text, allocator), allocator) {
		characters := run.text[:]
		orientation: Text_Orientation = .Right_To_Left if run.rtl else .Left_To_Right
		first := len(runs)
		start := 0
		font := Glyph_Font_Font_PBF
		for c_, i in characters {
			if mln_style.is_variation_selector(c_) && i > start {
				continue
			}
			face, covered := glyph_store_named_face(store, family, c_)
			if !covered {
				return nil
			}
			if i > start && face != font {
				append(&runs, Glyph_Image_Run{font, orientation, characters[start:i]})
				start = i
			}
			font = face
		}
		append(&runs, Glyph_Image_Run{font, orientation, characters[start:]})
		if run.rtl {
			slice.reverse(runs[first:])
		}
	}
	return runs[:]
}

// A glyph of an image, from `part_make`.
@(private)
Glyph_Image_Part :: struct {
	// Where the shaping puts the glyph's origin, in units of 24 per em, as is the
	// corner of its bitmap relative to that.
	origin:    [2]f32,
	left, top: f32,
	// The bitmap's texels for each unit.
	ratio:     [2]f32,
	bitmap:    Glyph_Bitmap, // Borrowed: valid as long as `glyph_flatten_bitmap` says.
}

@(private = "file", require_results)
part_make :: proc(glyph: ^Glyph, origin: [2]f32) -> (part: Glyph_Image_Part, ok: bool) {
	bitmap := glyph_flatten_bitmap(glyph) or_return
	padding := glyph_metrics_bitmap_padding(&glyph.metrics)
	return {
			origin = origin,
			left = glyph.metrics.left - padding.x,
			top = -glyph.metrics.top - padding.y,
			ratio = glyph_metrics_texture_scale(&glyph.metrics),
			bitmap = bitmap,
		},
		true
}

// The most bytes that the glyphs of an image take as RGBA.
@(private = "file")
MAX_PARTS_BYTES :: 64 * 1024 * 1024

// The request's image, drawn with the glyphs of `resolved`: a distance field if all
// of its glyphs are, else a color image at the request's scale. Not ok where a glyph
// is missing, or none has pixels. Returns memory from `allocator`; free it with
// `sprite_output_destroy`.
@(private, require_results)
glyph_image_request_draw :: proc(
	self: ^Glyph_Image_Request,
	resolved: ^Resolved_Glyphs,
	allocator := context.allocator,
) -> (
	output: Sprite_Output,
	ok: bool,
) {
	if len(self.runs) == 0 {
		return
	}
	hash := font_stack_hash(&self.stack)
	shaping := mln_style.sorted_map_get(&resolved.shaping, self.stack) or_return
	glyphs := mln_style.sorted_map_get(&resolved.glyphs, hash) or_return
	color_glyphs, _ := mln_style.sorted_map_get(&resolved.color_glyphs, hash)
	parts := make([dynamic]Glyph_Image_Part, context.temp_allocator)
	pen: f32
	budget := MAX_PARTS_BYTES
	for run in self.runs {
		texts := mln_style.sorted_map_get(
			shaping,
			Shape_Requests_Key{font = run.font, orientation = run.orientation},
		) or_return
		text := slice.clone_to_dynamic(run.text, context.temp_allocator)
		shaped := mln_style.sorted_map_get(texts, text) or_return
		if len(shaped^.glyphs) == 0 || shaped_text_has_missing_glyph(shaped^) {
			return
		}
		for item in shaped^.glyphs {
			glyph: ^^Glyph
			found := false
			if color_glyphs != nil {
				glyph, found = mln_style.sorted_map_get(color_glyphs, Color_Glyph_Key{item.id, self.scale})
			}
			if !found {
				glyph = mln_style.sorted_map_get(glyphs, item.id) or_return
			}
			if glyph^ == nil {
				return
			}
			size := glyph_bitmap_size(&glyph^.bitmap)
			if !mln_style.size_is_empty(size) {
				budget -= int(size.width) * int(size.height) * 4
				if budget < 0 {
					return
				}
				origin := [2]f32{pen + item.adjust.x_offset, item.adjust.y_offset}
				append(&parts, part_make(glyph^, origin) or_return)
			}
			pen += item.adjust.advance
		}
	}
	if len(parts) == 1 && parts[0].ratio.x == parts[0].ratio.y {
		// The field itself, with its margin.
		if field, is_field := parts[0].bitmap.(mln_style.Alpha_Image); is_field {
			pixels := make([dynamic]u8, 0, 4 * len(field.data), allocator)
			for a in field.data {
				append(&pixels, a, a, a, a)
			}
			return {
					info = {
						width = field.size.width,
						height = field.size.height,
						pixel_ratio = parts[0].ratio.x,
						sdf = true,
					},
					bytes = pixels,
				},
				true
		}
	}
	return glyph_image_combine(parts[:], self.scale, allocator)
}

// The pixels of an image that the glyphs are drawn to.
@(private)
Glyph_Image_Canvas :: struct {
	// Its corner, in the glyphs' units.
	origin:        [2]f32,
	width, height: int,
	// The pixels for each unit.
	density:       f32,
}

// The image of `parts`, as `glyph_image_request_draw` says. Not ok for one without
// parts or larger than 4096 pixels a side.
@(private, require_results)
glyph_image_combine :: proc(
	parts: []Glyph_Image_Part,
	scale: u8,
	allocator := context.allocator,
) -> (
	output: Sprite_Output,
	ok: bool,
) {
	sdf := true
	low, high: [2]f32 = math.INF_F32, math.NEG_INF_F32
	for &part in parts {
		size := glyph_bitmap_size(&part.bitmap)
		start := [2]f32{part.left, part.top}
		end := start + [2]f32{f32(size.width), f32(size.height)} / part.ratio
		if glyph_bitmap_is_color(&part.bitmap) {
			sdf = false
			// A color glyph's bitmap is rounded out to whole texels. Whole units are the
			// same at every scale, and with them the size of the image.
			start = {support.floor(start.x), support.floor(start.y)}
			end = {support.ceil(end.x), support.ceil(end.y)}
		}
		for axis in 0 ..< 2 {
			low[axis] = support.min_num(low[axis], part.origin[axis] + start[axis])
			high[axis] = support.max_num(high[axis], part.origin[axis] + end[axis])
		}
	}
	canvas := Glyph_Image_Canvas {
		origin  = {support.floor(low.x), support.floor(low.y)},
		density = 2.0 if sdf else f32(scale),
	}
	canvas.width = support.saturating_cast(int, (support.ceil(high.x) - canvas.origin.x) * canvas.density)
	canvas.height = support.saturating_cast(int, (support.ceil(high.y) - canvas.origin.y) * canvas.density)
	if len(parts) == 0 || canvas.width < 1 || canvas.width > 4096 || canvas.height < 1 || canvas.height > 4096 {
		return
	}
	return {
			info = {width = u32(canvas.width), height = u32(canvas.height), pixel_ratio = canvas.density, sdf = sdf},
			bytes = glyph_image_combine_sdf(parts, &canvas, allocator) if sdf else glyph_image_combine_rgba(parts, &canvas, allocator),
		},
		true
}

// The pixels of a canvas that a part covers, with the half texel that bilinear
// sampling reaches past its edges.
@(private = "file")
Part_Pixels :: struct {
	columns, rows: support.Range(int),
	// Where the part's corner is on the canvas, in pixels, and its texels for each.
	corner, step:  [2]f32,
	// The part's size, in texels.
	size:          [2]f32,
}

@(private = "file", require_results)
part_pixels :: proc(self: ^Glyph_Image_Part, canvas: ^Glyph_Image_Canvas) -> Part_Pixels {
	bitmap_size := glyph_bitmap_size(&self.bitmap)
	size := [2]f32{f32(bitmap_size.width), f32(bitmap_size.height)}
	corner := (self.origin + {self.left, self.top} - canvas.origin) * canvas.density
	margin := 0.5 * canvas.density / self.ratio
	start := corner - margin
	end := corner + size * canvas.density / self.ratio + margin
	pixel :: proc(v: f32) -> int {
		return support.saturating_cast(int, support.max_num(v, 0.0))
	}
	return {
		columns = {pixel(support.floor(start.x)), min(pixel(support.ceil(end.x)), canvas.width)},
		rows = {pixel(support.floor(start.y)), min(pixel(support.ceil(end.y)), canvas.height)},
		corner = corner,
		step = self.ratio / canvas.density,
		size = size,
	}
}

// The texel at the middle of the pixel `at` along `axis`; not ok where sampling
// there reaches none of the part's.
@(private = "file", require_results)
part_pixels_texel :: proc(self: ^Part_Pixels, axis: int, at: int) -> (texel: f32, ok: bool) {
	texel = (f32(at) + 0.5 - self.corner[axis]) * self.step[axis] - 0.5
	return texel, texel > -1.0 && texel < self.size[axis]
}

// Joins the distance fields: the largest value at each point, which is that of the
// nearest edge everywhere outside them, and inside where they don't overlap. Returns
// memory from `allocator`.
@(private, require_results)
glyph_image_combine_sdf :: proc(
	parts: []Glyph_Image_Part,
	canvas: ^Glyph_Image_Canvas,
	allocator := context.allocator,
) -> [dynamic]u8 {
	distances := make([]f32, canvas.width * canvas.height, context.temp_allocator)
	for &part in parts {
		field := part.bitmap.(mln_style.Alpha_Image) or_continue
		pixels := part_pixels(&part, canvas)
		for y in pixels.rows.start ..< pixels.rows.end {
			v := part_pixels_texel(&pixels, 1, y) or_continue
			for x in pixels.columns.start ..< pixels.columns.end {
				u := part_pixels_texel(&pixels, 0, x) or_continue
				nearest := &distances[y * canvas.width + x]
				nearest^ = support.max_num(nearest^, sample_alpha(&field, u, v))
			}
		}
	}
	rgba := make([dynamic]u8, 0, 4 * len(distances), allocator)
	for distance in distances {
		a := to_u8(distance)
		append(&rgba, a, a, a, a)
	}
	return rgba
}

// Draws the glyphs over one another as premultiplied sRGB, distance fields in the
// text's default color, black. Returns memory from `allocator`.
@(private, require_results)
glyph_image_combine_rgba :: proc(
	parts: []Glyph_Image_Part,
	canvas: ^Glyph_Image_Canvas,
	allocator := context.allocator,
) -> [dynamic]u8 {
	rgba := make([dynamic]u8, 4 * canvas.width * canvas.height, allocator)
	for &part in parts {
		pixels := part_pixels(&part, canvas)
		for y in pixels.rows.start ..< pixels.rows.end {
			v := part_pixels_texel(&pixels, 1, y) or_continue
			for x in pixels.columns.start ..< pixels.columns.end {
				u := part_pixels_texel(&pixels, 0, x) or_continue
				src: [4]f32
				switch &image in part.bitmap {
				case mln_style.Alpha_Image:
					d := sample_alpha(&image, u, v)
					src.a = support.clamp_nan((d - 0.75) * 8.0 * canvas.density + 0.5, 0.0, 1.0)
				case mln_style.Premultiplied_Image:
					src = sample_rgba(&image, u, v)
				}
				if src.a > 0.0 {
					blend_over(rgba[4 * (y * canvas.width + x):][:4], src)
				}
			}
		}
	}
	return rgba
}

// The whole part of a coordinate and the rest.
@(private = "file", require_results)
split :: proc(v: f32) -> (whole: int, rest: f32) {
	whole = support.saturating_cast(int, support.floor(v))
	return whole, v - f32(whole)
}

// The bytes of the texel (`x`, `y`), `channels` of them, or nil outside the image.
@(private = "file", require_results)
texel_at :: #force_inline proc(data: []u8, size: mln_style.Size, channels: int, x, y: int) -> []u8 {
	if x < 0 || y < 0 || x >= int(size.width) || y >= int(size.height) {
		return nil
	}
	return data[channels * (y * int(size.width) + x):][:channels]
}

// The value between four texels, with zero around the image.
@(private = "file", require_results)
sample_alpha :: proc(image: ^mln_style.Alpha_Image, u, v: f32) -> f32 {
	x, fx := split(u)
	y, fy := split(v)
	at :: #force_inline proc(image: ^mln_style.Alpha_Image, x, y: int) -> f32 {
		texel := texel_at(image.data[:], image.size, 1, x, y)
		return f32(texel[0]) / 255.0 if texel != nil else 0.0
	}
	top := at(image, x, y) * (1.0 - fx) + at(image, x + 1, y) * fx
	bottom := at(image, x, y + 1) * (1.0 - fx) + at(image, x + 1, y + 1) * fx
	return top * (1.0 - fy) + bottom * fy
}

// `sample_alpha` for a premultiplied color.
@(private = "file", require_results)
sample_rgba :: proc(image: ^mln_style.Premultiplied_Image, u, v: f32) -> [4]f32 {
	x, fx := split(u)
	y, fy := split(v)
	at :: #force_inline proc(image: ^mln_style.Premultiplied_Image, x, y: int) -> [4]f32 {
		texel := texel_at(image.data[:], image.size, 4, x, y)
		if texel == nil {
			return 0.0
		}
		return [4]f32{f32(texel[0]), f32(texel[1]), f32(texel[2]), f32(texel[3])} / 255.0
	}
	return(
		at(image, x, y) * ((1.0 - fx) * (1.0 - fy)) +
		at(image, x + 1, y) * (fx * (1.0 - fy)) +
		at(image, x, y + 1) * ((1.0 - fx) * fy) +
		at(image, x + 1, y + 1) * (fx * fy) \
	)
}

// Draws `src` over the pixel `dst`, both premultiplied.
@(private = "file")
blend_over :: proc(dst: []u8, src: [4]f32) {
	rest := 1.0 - src.a
	a := to_u8(src.a + f32(dst[3]) / 255.0 * rest)
	for channel in 0 ..< 3 {
		dst[channel] = min(to_u8(src[channel] + f32(dst[channel]) / 255.0 * rest), a)
	}
	dst[3] = a
}
