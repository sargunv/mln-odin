package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:sync"

import mln_style "mln:style"
import "mln:support"
import read_fonts "mln:third_party/read_fonts"
import mln_wire "mln:wire"

// Where a glyph comes from: glyph PBFs, or a font file that shapes text,
// numbered at runtime.
//
// It is a number, not a union, to stay two bytes: layouts compare and hash
// glyph IDs by the million. 0 is `Glyph_Font_Font_PBF`, which the zero value
// is; any other is the number of a font file's face.
Glyph_Font :: distinct u16

// The glyphs of glyph PBFs.
Glyph_Font_Font_PBF :: Glyph_Font(0)

// The font file's face numbered `id`, which isn't 0: `Glyph_Font_Face(id)`.
Glyph_Font_Face :: Glyph_Font

// Text whose fonts the device chooses per character (`font_face_system`): the
// glyph store has the renderer's `Font_Chooser` choose a face for each piece,
// and its glyphs take those faces' fonts. No glyph has this font, and no face
// its number. A constant rather than a variant, so that a font stays a `u16`.
GLYPH_FONT_SYSTEM :: Glyph_Font(max(u16))

// Writes a tag, 0 for `Glyph_Font_Font_PBF` or 1 for a face, then the face's
// number.
// impl(Wire)
@(private)
glyph_font_write :: proc(self: ^Glyph_Font, w: ^mln_wire.Writer) {
	if self^ == Glyph_Font_Font_PBF {
		mln_wire.write_tag(w, 0)
		return
	}
	mln_wire.write_tag(w, 1)
	id := u16(self^)
	mln_wire.non_zero_write(&id, w)
}

// Reads what `glyph_font_write` wrote; another tag, or a face numbered 0, fails.
// impl(Wire)
@(private)
glyph_font_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Glyph_Font {
	switch mln_wire.reader_tag(r) or_return {
	case 0:
		return Glyph_Font_Font_PBF, true
	case 1:
		id := mln_wire.non_zero_read(u16, r) or_return
		return Glyph_Font_Face(id), true
	}
	mln_wire.reader_fail_tag(r)
	return
}

// The glyphs in a glyph PBF range, and the ranges of a font stack: all of
// them, and those that aren't entirely ideographs, which are drawn locally.
when ODIN_TEST || HAS_CACHE_DATABASE {
	@(private)
	GLYPHS_PER_GLYPH_RANGE :: u32(256)
	@(private)
	GLYPH_RANGES_PER_FONT_STACK :: u32(256)
	@(private)
	NON_IDEOGRAPH_GLYPH_RANGES_PER_FONT_STACK :: u32(97)
}

Glyph_Range :: struct {
	first:  u16,
	second: u16,
	font:   Glyph_Font,
}

// Orders by first, then second, then type.
@(require_results)
glyph_range_cmp :: proc(a, b: Glyph_Range) -> slice.Ordering {
	if ordering := slice.cmp(a.first, b.first); ordering != .Equal {
		return ordering
	}
	if ordering := slice.cmp(a.second, b.second); ordering != .Equal {
		return ordering
	}
	return slice.cmp(a.font, b.font)
}

// A glyph: `code` (a BMP character in glyph PBFs, or a font's glyph index)
// and `type`. Glyphs order by `glyph_id_hash`, the two as one `u32`.
// derive(Wire)
Glyph_ID :: struct {
	code: u16,
	font: Glyph_Font,
}

// The glyph PBF glyph of `c_`. Glyph PBFs only cover the BMP, so a
// character beyond it has none.
@(require_results)
glyph_id_from_char :: proc(c_: rune) -> (id: Glyph_ID, ok: bool) {
	code := pbf_code(c_) or_return
	return {code = code}, true
}

// The character that a glyph PBF glyph stands for; `ok` is false
// for a surrogate code.
@(private, require_results)
glyph_id_char :: proc(self: Glyph_ID) -> (char: rune, ok: bool) {
	return support.rune_from_u32(u32(self.code))
}

// The type in the high 16 bits and the code in the low ones.
@(private, require_results)
glyph_id_hash :: proc(self: Glyph_ID) -> u32 {
	return (u32(u16(self.font)) << 16) | u32(self.code)
}

// Compares `glyph_id_hash`.
@(require_results)
glyph_id_cmp :: proc(a, b: Glyph_ID) -> slice.Ordering {
	return slice.cmp(glyph_id_hash(a), glyph_id_hash(b))
}

// The code of `c_`'s glyph in glyph PBFs, which only cover the BMP.
@(private, require_results)
pbf_code :: proc(c_: rune) -> (code: u16, ok: bool) {
	return support.try_int_cast(u16, u32(c_))
}

// Glyph IDs, in the order of `glyph_id_cmp`, each with the scales a color glyph
// is needed at: a mask of `COLOR_SCALE_BUCKETS`. Make one with
// `glyph_i_ds_default`, which sets that order.
Glyph_I_Ds :: mln_style.Sorted_Map(Glyph_ID, u8)

// Returns memory from `allocator`; free it with `mln_style.sorted_map_destroy`.
@(require_results)
glyph_i_ds_default :: proc(allocator := context.allocator) -> Glyph_I_Ds {
	return mln_style.sorted_map_make(Glyph_ID, u8, nil, nil, glyph_id_cmp, allocator)
}

// The 256-glyph range that contains `glyph`. Only works for the BMP.
@(require_results)
glyph_range :: proc(glyph: Glyph_ID) -> Glyph_Range {
	start := glyph.code & 0xff00
	return {first = start, second = start | 0xff, font = glyph.font}
}

// The scale a color glyph is drawn at when no label's size is known: 48 pixels
// per em.
DEFAULT_COLOR_SCALE :: u8(2)

// The scales a color glyph is drawn at, in multiples of `ONE_EM` pixels per em.
// Each is a power of two, so a `u8` is a mask of any of them.
@(rodata)
COLOR_SCALE_BUCKETS := [4]u8{1, 2, 4, 8}

// The scale of `COLOR_SCALE_BUCKETS` for text `physical_em_px` screen pixels per
// em: the smallest that has as many, else the largest.
@(require_results)
color_scale_bucket :: proc(physical_em_px: f32) -> u8 {
	return raster_scale_bucket(physical_em_px / ONE_EM)
}

// The smallest scale of `COLOR_SCALE_BUCKETS` that is at least `ratio`, else the
// largest.
@(require_results)
raster_scale_bucket :: proc(ratio: f32) -> u8 {
	switch {
	case ratio <= 1.0:
		return 1
	case ratio <= 2.0:
		return 2
	case ratio <= 4.0:
		return 4
	}
	return 8
}

// The scales left in a mask of `COLOR_SCALE_BUCKETS`, for `color_scales_next`.
@(private)
Color_Scales :: distinct u8

// The scales in `mask`, from the smallest, or `DEFAULT_COLOR_SCALE` for a mask
// without any. Loop with `for scale in color_scales_next(&it)`.
@(private, require_results)
color_scales :: proc(mask: u8) -> Color_Scales {
	return Color_Scales(mask & 0b1111) if mask != 0 else Color_Scales(DEFAULT_COLOR_SCALE)
}

@(private)
color_scales_next :: proc(it: ^Color_Scales) -> (scale: u8, ok: bool) {
	if it^ == 0 {
		return
	}
	scale = u8(it^ & -it^)
	it^ &~= Color_Scales(scale)
	return scale, true
}

// What a glyph's bitmap holds: `GLYPH_PAINT_SDF`, `GLYPH_PAINT_OUTLINE`, or a stack
// of color planes of equal size (`glyph_paint_planes`).
Glyph_Paint :: distinct u32

// A signed distance field in the alpha atlas.
GLYPH_PAINT_SDF :: Glyph_Paint(0)

// A signed distance field of an outline, at 32 pixels per em, with a margin of six
// units that counts the atlas's padding. Stacks of planes use at most 30 bits.
GLYPH_PAINT_OUTLINE :: Glyph_Paint(1 << 30)

// One RGBA image with its own colors.
GLYPH_PAINT_FIXED :: Glyph_Paint(1)

// Set with the planes where one has the coverage of a palette entry that the
// layer or its text's sections color (`Palette_Indices`). Such a plane can be
// visible even with transparent text, just as one with its own colors.
@(private)
GLYPH_PAINT_PALETTE :: Glyph_Paint(1 << 31)

// The kinds of a plane (`glyph_paint_planes`): one with its own colors, the
// coverage of paints, and the own colors of a gradient that also has such paints,
// whose weights are the next plane.
@(private)
GLYPH_PLANE_FIXED :: u32(1)
@(private)
GLYPH_PLANE_MASK :: u32(2)
@(private)
GLYPH_PLANE_GRADIENT :: u32(3)

// The transparent rows between the planes of a color glyph.
@(private)
GLYPH_PLANE_GAP :: 2

// The margin around the field of a `GLYPH_PAINT_OUTLINE` glyph, in units of 24 per
// em, with the texel that the atlas adds.
@(private = "file")
OUTLINE_MARGIN :: f32(6.0)

// The color planes, the bottom one first, with the kind of each in two bits, or 0
// for a distance field.
@(require_results)
glyph_paint_planes :: proc(self: Glyph_Paint) -> u32 {
	return 0 if self & GLYPH_PAINT_OUTLINE != 0 else u32(self &~ GLYPH_PAINT_PALETTE)
}

// Whether the glyph draws from the RGBA atlas.
@(require_results)
glyph_paint_is_color :: proc(self: Glyph_Paint) -> bool {
	return glyph_paint_planes(self) != 0
}

// The number of planes in the glyph's atlas rectangle: 1 for a distance field.
@(require_results)
glyph_paint_plane_count :: proc(self: Glyph_Paint) -> u16 {
	bits := 32 - intrinsics.count_leading_zeros(max(glyph_paint_planes(self), 1))
	return u16((bits + 1) / 2)
}

// Whether any plane can draw even with a transparent text color, with its own
// colors or those of palette entries.
@(require_results)
glyph_paint_has_fixed_color :: proc(self: Glyph_Paint) -> bool {
	return glyph_paint_is_color(self) && self & (GLYPH_PAINT_PALETTE | 0x1555_5555) != 0
}

// impl(Wire)
@(private)
glyph_paint_write :: proc(self: ^Glyph_Paint, w: ^mln_wire.Writer) {
	mln_wire.u32_write((^u32)(self), w)
}

// impl(Wire)
@(private)
glyph_paint_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Glyph_Paint {
	planes := mln_wire.u32_read(u32, r) or_return
	return Glyph_Paint(planes), true
}

// derive(Wire)
Glyph_Metrics :: struct {
	width:         u32,
	height:        u32,
	left:          f32,
	top:           f32,
	advance:       u32,
	// The texels of the bitmap per logical pixel at `ONE_EM` pixels per em,
	// across and down: 4/3 for an outline's field of 32 pixels per em. An axis that
	// isn't positive and finite, as in the zero value, has 1
	// (`glyph_metrics_texture_scale`).
	texture_scale: [2]f32,
	paint:         Glyph_Paint,
}

// `texture_scale`, with 1 for an axis that is unset or invalid.
@(require_results)
glyph_metrics_texture_scale :: proc(self: ^Glyph_Metrics) -> [2]f32 {
	scale := self.texture_scale
	for &axis in scale {
		if !support.is_finite(axis) || axis <= 0.0 {
			axis = 1.0
		}
	}
	return scale
}

// The margin of the glyph's bitmap on each side, in units of 24 per em, without the
// texel that the atlas adds.
@(private, require_results)
glyph_metrics_bitmap_padding :: proc(self: ^Glyph_Metrics) -> [2]f32 {
	switch {
	case self.paint == GLYPH_PAINT_OUTLINE:
		return OUTLINE_MARGIN - 1.0 / glyph_metrics_texture_scale(self)
	case !glyph_paint_is_color(self.paint):
		return f32(GLYPH_BORDER_SIZE)
	}
	return 0.0
}

// Takes a color channel in 0..=1 from sRGB to linear light.
@(private, require_results)
srgb_to_linear :: proc(c_: f32) -> f32 {
	return c_ / 12.92 if c_ <= 0.04045 else math.pow((c_ + 0.055) / 1.055, 2.4)
}

// Takes a color channel, held to 0..=1, from linear light to sRGB.
@(private, require_results)
linear_to_srgb :: proc(c_: f32) -> f32 {
	in_range := support.clamp_nan(c_, 0.0, 1.0)
	return in_range * 12.92 if in_range <= 0.003_130_8 else 1.055 * math.pow(in_range, f32(1.0 / 2.4)) - 0.055
}

// The byte nearest to `v`, held to 0..=1.
@(private, require_results)
to_u8 :: proc(v: f32) -> u8 {
	return support.saturating_cast(u8, support.clamp_nan(v, 0.0, 1.0) * 255.0 + 0.5)
}

// A glyph's pixels. The zero value is an empty alpha image.
Glyph_Bitmap :: union #no_nil {
	// Coverage before the SDF transform, or a signed distance field. An outline's
	// field has a wider border than the three pixels (`GLYPH_BORDER_SIZE`) of a
	// glyph PBF's.
	mln_style.Alpha_Image, // Owned.
	// The premultiplied RGBA pixels of a color glyph, plane under plane.
	mln_style.Premultiplied_Image, // Owned.
}

// Writes a tag, 0 for alpha and 1 for color, then the image.
@(private)
glyph_bitmap_write :: proc(self: ^Glyph_Bitmap, w: ^mln_wire.Writer) {
	switch &image in self {
	case mln_style.Alpha_Image:
		mln_wire.write_tag(w, 0)
		mln_style.bitmap_image_write(&image, w)
	case mln_style.Premultiplied_Image:
		mln_wire.write_tag(w, 1)
		mln_style.bitmap_image_write(&image, w)
	}
}

// Reads what `glyph_bitmap_write` wrote, from `context.allocator`.
@(private)
glyph_bitmap_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Glyph_Bitmap {
	switch mln_wire.reader_tag(r) or_return {
	case 0:
		return mln_style.bitmap_image_read(mln_style.Alpha_Image, r)
	case 1:
		return mln_style.bitmap_image_read(mln_style.Premultiplied_Image, r)
	}
	mln_wire.reader_fail_tag(r)
	return
}

// Returns memory from `allocator`; free it with `glyph_bitmap_destroy`.
@(require_results)
glyph_bitmap_clone :: proc(self: ^Glyph_Bitmap, allocator := context.allocator) -> Glyph_Bitmap {
	switch &image in self {
	case mln_style.Alpha_Image:
		return mln_style.bitmap_image_clone(&image, allocator)
	case mln_style.Premultiplied_Image:
		return mln_style.bitmap_image_clone(&image, allocator)
	}
	return {}
}

// Frees the pixels, with their own allocator.
glyph_bitmap_destroy :: proc(self: ^Glyph_Bitmap) {
	switch &image in self {
	case mln_style.Alpha_Image:
		mln_style.bitmap_image_destroy(&image)
	case mln_style.Premultiplied_Image:
		mln_style.bitmap_image_destroy(&image)
	}
	self^ = {}
}

// Whether both are of one kind, size and pixels.
@(require_results)
glyph_bitmap_equal :: proc(a, b: ^Glyph_Bitmap) -> bool {
	return(
		glyph_bitmap_is_color(a) == glyph_bitmap_is_color(b) &&
		glyph_bitmap_size(a) == glyph_bitmap_size(b) &&
		slice.equal(glyph_bitmap_data(a), glyph_bitmap_data(b)) \
	)
}

// Whether the image has pixels.
@(require_results)
glyph_bitmap_valid :: proc(self: ^Glyph_Bitmap) -> bool {
	switch &image in self {
	case mln_style.Alpha_Image:
		return mln_style.bitmap_image_valid(&image)
	case mln_style.Premultiplied_Image:
		return mln_style.bitmap_image_valid(&image)
	}
	return false
}

@(require_results)
glyph_bitmap_size :: proc(self: ^Glyph_Bitmap) -> mln_style.Size {
	switch image in self {
	case mln_style.Alpha_Image:
		return image.size
	case mln_style.Premultiplied_Image:
		return image.size
	}
	return {}
}

// The pixels, of one or four bytes. Borrowed: valid while `self` doesn't change.
@(require_results)
glyph_bitmap_data :: proc(self: ^Glyph_Bitmap) -> []u8 {
	switch image in self {
	case mln_style.Alpha_Image:
		return image.data[:]
	case mln_style.Premultiplied_Image:
		return image.data[:]
	}
	return nil
}

@(require_results)
glyph_bitmap_is_color :: proc(self: ^Glyph_Bitmap) -> bool {
	_, is_color := self.(mln_style.Premultiplied_Image)
	return is_color
}

// A glyph's bitmap and metrics.
//
// Shared, it is a strong `^Glyph`, made by `support.arc_create(glyph,
// glyph_destroy, allocator)`; held by value, its `arc` is zero, and
// `glyph_destroy` frees it. Crosses threads.
// derive(Wire)
Glyph :: struct {
	using arc: support.Arc `wire:"skip"`,
	id:        Glyph_ID,
	// A signed distance field of the glyph with a border
	// (`GLYPH_BORDER_SIZE`), or the RGBA pixels of a color glyph.
	bitmap:    Glyph_Bitmap `wire:"with=glyph_bitmap"`, // Owned.
	metrics:   Glyph_Metrics,
}

// Largest width or height of a monochrome glyph in pixels, excluding the SDF
// border.
@(private)
GLYPH_MAX_DIMENSION :: u32(255)

// Largest width or height of a plane of a color glyph in pixels.
@(private)
GLYPH_MAX_COLOR_DIMENSION :: u32(512)

// The SDF border around each glyph bitmap. We're using this value
// throughout the Mapbox GL ecosystem. If this is different, the glyphs
// also need to be reencoded.
@(private)
GLYPH_BORDER_SIZE :: u8(3)

// The glyph's pixels as one image: a distance field, or sRGB with the planes of a
// color glyph drawn over one another and the text's color opaque black, its default
// in OpenType. Not ok for a glyph without pixels or with too few for its planes.
//
// Borrowed from `self`, or in temp memory.
@(private, require_results)
glyph_flatten_bitmap :: proc(self: ^Glyph) -> (flat: Glyph_Bitmap, ok: bool) {
	if mln_style.size_is_empty(glyph_bitmap_size(&self.bitmap)) || !glyph_bitmap_valid(&self.bitmap) {
		return
	}
	paint := self.metrics.paint
	image, is_color := self.bitmap.(mln_style.Premultiplied_Image)
	if is_color != glyph_paint_is_color(paint) {
		return
	}
	if !is_color || paint == GLYPH_PAINT_FIXED {
		return self.bitmap, true
	}

	count := u32(glyph_paint_plane_count(paint))
	rows := (image.size.height + GLYPH_PLANE_GAP) / count
	if rows * count != image.size.height + GLYPH_PLANE_GAP || rows <= GLYPH_PLANE_GAP {
		return
	}
	size := mln_style.Size{image.size.width, rows - GLYPH_PLANE_GAP}
	flattened := mln_style.bitmap_image_make(mln_style.Premultiplied, size, context.temp_allocator)
	step := int(rows) * int(size.width) * 4
	for i := 0; i < len(flattened.data); i += 4 {
		pixel := compose_planes(image.data[i:], step, glyph_paint_planes(paint)) or_return
		copy(flattened.data[i:], pixel[:])
	}
	return flattened, true
}

// Draws the pixels at the start of `data` and at each `step` bytes after it over one
// another, one of each plane of `planes`, in linear light. The mask of a paint adds
// its coverage alone, as the text's color is black. The two halves of a gradient add
// up before they are drawn.
@(private = "file", require_results)
compose_planes :: proc(data: []u8, step: int, planes: u32) -> (pixel: [4]u8, ok: bool) {
	color, gradient: [3]f32
	alpha, gradient_alpha: f32
	offset := 0
	for rest := planes; rest != 0; rest >>= 2 {
		if offset + 4 > len(data) {
			return
		}
		texel := data[offset:][:4]
		a := f32(texel[3]) / 255.0
		kind := rest & 3
		rgb: [3]f32
		switch kind {
		case GLYPH_PLANE_FIXED, GLYPH_PLANE_GRADIENT:
			if a > 0.0 {
				for &channel, i in rgb {
					channel = srgb_to_linear(support.clamp_nan(f32(texel[i]) / 255.0 / a, 0.0, 1.0)) * a
				}
			}
		case GLYPH_PLANE_MASK:
		case:
			return
		}
		if kind == GLYPH_PLANE_GRADIENT {
			gradient, gradient_alpha = rgb, a
		} else {
			a = min(a + gradient_alpha, 1.0)
			color = rgb + gradient + color * (1.0 - a)
			alpha = a + alpha * (1.0 - a)
			gradient, gradient_alpha = {}, 0.0
		}
		offset += step
	}
	a := to_u8(alpha)
	if a == 0 {
		return {}, true
	}
	for channel, i in color {
		pixel[i] = min(to_u8(linear_to_srgb(channel / alpha) * alpha), a)
	}
	pixel[3] = a
	return pixel, true
}

// A glyph held by value (its `arc` is zero) with a copy of the bitmap. Returns
// memory from `allocator`; free it with `glyph_destroy`.
@(require_results)
glyph_clone :: proc(self: ^Glyph, allocator := context.allocator) -> Glyph {
	return {id = self.id, bitmap = glyph_bitmap_clone(&self.bitmap, allocator), metrics = self.metrics}
}

// Frees the bitmap, with its own allocator. Leaves the zero value but for
// `arc`.
glyph_destroy :: proc(self: ^Glyph) {
	glyph_bitmap_destroy(&self.bitmap)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// Whether the IDs, bitmaps and metrics are equal.
@(require_results)
glyph_equal :: proc(a, b: ^Glyph) -> bool {
	// Compared as copies: through two pointers to one place, a NaN equals
	// itself.
	a_metrics, b_metrics := a.metrics, b.metrics
	return a.id == b.id && glyph_bitmap_equal(&a.bitmap, &b.bitmap) && a_metrics == b_metrics
}

// Glyphs by ID, in the order of `glyph_id_cmp`: each a strong reference, or nil
// for one that no font has or whose range failed. Make one with
// `glyphs_default`, which sets the order and what releases them.
@(private)
Glyphs :: mln_style.Sorted_Map(Glyph_ID, ^Glyph)

// Returns memory from `allocator`; free it with `mln_style.sorted_map_destroy`,
// which releases the glyphs.
@(private, require_results)
glyphs_default :: proc(allocator := context.allocator) -> Glyphs {
	return mln_style.sorted_map_make(Glyph_ID, ^Glyph, nil, proc(glyph: ^^Glyph) {
			support.arc_release(glyph^)
		}, glyph_id_cmp, allocator)
}

// The glyphs of each font stack. Make one with `glyph_map_default`.
Glyph_Map :: mln_style.Sorted_Map(Font_Stack_Hash, Glyphs)

// Returns memory from `allocator`; free it with `mln_style.sorted_map_destroy`,
// which releases each stack's glyphs.
@(require_results)
glyph_map_default :: proc(allocator := context.allocator) -> Glyph_Map {
	return mln_style.sorted_map_make(Font_Stack_Hash, Glyphs, nil, proc(glyphs: ^Glyphs) {
			mln_style.sorted_map_destroy(glyphs)
		}, nil, allocator)
}

// A color glyph at one of `COLOR_SCALE_BUCKETS`.
Color_Glyph_Key :: struct {
	id:    Glyph_ID,
	scale: u8,
}

// Orders by the ID, then the scale.
@(require_results)
color_glyph_key_cmp :: proc(a, b: Color_Glyph_Key) -> slice.Ordering {
	return slice.cmp(color_glyph_key_hash(a), color_glyph_key_hash(b))
}

// The key as one number, in the order of `color_glyph_key_cmp`.
@(private, require_results)
color_glyph_key_hash :: proc(self: Color_Glyph_Key) -> u64 {
	return u64(glyph_id_hash(self.id)) << 8 | u64(self.scale)
}

// Color glyphs in the order of `color_glyph_key_cmp`, each a strong reference.
// Make one with `color_glyphs_default`, which sets the order and what releases
// them.
@(private)
Color_Glyphs :: mln_style.Sorted_Map(Color_Glyph_Key, ^Glyph)

// Returns memory from `allocator`; free it with `mln_style.sorted_map_destroy`,
// which releases the glyphs.
@(private, require_results)
color_glyphs_default :: proc(allocator := context.allocator) -> Color_Glyphs {
	return mln_style.sorted_map_make(Color_Glyph_Key, ^Glyph, nil, proc(glyph: ^^Glyph) {
			support.arc_release(glyph^)
		}, color_glyph_key_cmp, allocator)
}

// The color glyphs of each font stack. Make one with `color_glyph_map_default`.
Color_Glyph_Map :: mln_style.Sorted_Map(Font_Stack_Hash, Color_Glyphs)

// Returns memory from `allocator`; free it with `mln_style.sorted_map_destroy`,
// which releases each stack's glyphs.
@(require_results)
color_glyph_map_default :: proc(allocator := context.allocator) -> Color_Glyph_Map {
	return mln_style.sorted_map_make(Font_Stack_Hash, Color_Glyphs, nil, proc(glyphs: ^Color_Glyphs) {
			mln_style.sorted_map_destroy(glyphs)
		}, nil, allocator)
}

// What layout keeps of a `Glyph_Metrics`: the atlas rectangle has the size.
// Make one with `glyph_metrics_layout`.
// derive(Wire)
Glyph_Layout :: struct {
	left:          f32,
	top:           f32,
	advance:       u32,
	// Positive and finite.
	texture_scale: [2]f32,
	paint:         Glyph_Paint,
}

@(require_results)
glyph_metrics_layout :: proc(self: ^Glyph_Metrics) -> Glyph_Layout {
	return {
		left = self.left,
		top = self.top,
		advance = self.advance,
		texture_scale = glyph_metrics_texture_scale(self),
		paint = self.paint,
	}
}

// What a `Positioned_Glyph` draws.
Positioned_Content :: union #no_nil {
	Glyph_ID,
	// An inline image, by its ID.
	string, // Owned.
}

// Returns memory from `allocator`; free it with `positioned_content_destroy`.
@(require_results)
positioned_content_clone :: proc(self: ^Positioned_Content, allocator := context.allocator) -> Positioned_Content {
	switch content in self {
	case Glyph_ID:
		return content
	case string:
		return strings.clone(content, allocator)
	}
	return {}
}

// Frees an image's ID, made in `allocator`.
positioned_content_destroy :: proc(self: ^Positioned_Content, allocator := context.allocator) {
	switch content in self {
	case Glyph_ID:
	case string:
		delete(content, allocator)
	}
	self^ = {}
}

@(require_results)
positioned_content_equal :: proc(a, b: ^Positioned_Content) -> bool {
	return a^ == b^
}

// A glyph or an inline image of a shaped label, placed relative to the
// label's anchor, in pixels at a font size of `ONE_EM`.
Positioned_Glyph :: struct {
	content:       Positioned_Content, // Owned.
	x:             f32,
	y:             f32,
	// Whether the glyph stands upright in a vertical line rather than
	// turning with it.
	vertical:      bool,
	scale:         f32,
	// Where the glyph or image is in its atlas.
	rect:          Rect_U16,
	metrics:       Glyph_Layout,
	// The index of the glyph's section in its `Tagged_String`.
	section_index: int,
	// Placement group along a curved line: glyphs on the same line that share a
	// `group` share one curve anchor and rotation angle, so that combining marks
	// stay attached to their bases and joined cursive letters stay connected.
	group:         u32,
}

// Returns memory from `allocator`; free it with `positioned_glyph_destroy`.
@(require_results)
positioned_glyph_clone :: proc(self: ^Positioned_Glyph, allocator := context.allocator) -> Positioned_Glyph {
	glyph := self^
	glyph.content = positioned_content_clone(&self.content, allocator)
	return glyph
}

// Frees `content`, made in `allocator`.
positioned_glyph_destroy :: proc(self: ^Positioned_Glyph, allocator := context.allocator) {
	positioned_content_destroy(&self.content, allocator)
	self^ = {}
}

@(require_results)
positioned_glyph_equal :: proc(a, b: ^Positioned_Glyph) -> bool {
	// Compared as copies: through two pointers to one place, a NaN equals
	// itself.
	a_metrics, b_metrics := a.metrics, b.metrics
	return(
		positioned_content_equal(&a.content, &b.content) &&
		a.x == b.x &&
		a.y == b.y &&
		a.vertical == b.vertical &&
		a.scale == b.scale &&
		a.rect == b.rect &&
		a_metrics == b_metrics &&
		a.section_index == b.section_index &&
		a.group == b.group \
	)
}

// A line of a shaped label: a part of `Shaping.glyphs`, `shaping_line_glyphs`.
Positioned_Line :: struct {
	// The index of the line's first glyph, and how many it has.
	start:       u32,
	len:         u32,
	// How far the line's content reaches below a line of `ONE_EM` glyphs:
	// its largest section's growth beyond one em, or an inline image's.
	line_offset: f32,
}

// A box around a label's anchor: its edges' offsets from the anchor, with y
// down.
Glyph_Bounds :: struct {
	left:   f32,
	top:    f32,
	right:  f32,
	bottom: f32,
}

@(require_results)
glyph_bounds_width :: proc(self: ^Glyph_Bounds) -> f32 {
	return self.right - self.left
}

@(require_results)
glyph_bounds_height :: proc(self: ^Glyph_Bounds) -> f32 {
	return self.bottom - self.top
}

// What text needs of the image atlas. Each variant needs what those before it
// do, so the largest covers a group of labels.
// derive(Wire)
Text_Images :: enum u8 {
	None,
	// Inline images draw from the image atlas, next to the glyph atlas.
	Inline,
	// Distance fields of inline images and color glyphs also need linear filtering
	// at a constant text size.
	Foreground,
	// A glyph with its own colors can draw with a transparent `text-color`.
	Fixed_Color,
}

// A label's text, broken into lines and placed glyph by glyph. Make one without
// lines with `shaping_default`. The image IDs of the glyphs come from the
// allocator of `glyphs`.
Shaping :: struct {
	// The glyphs of every line, line by line.
	glyphs:         [dynamic]Positioned_Glyph, // Owned.
	lines:          [dynamic]Positioned_Line, // Owned.
	// The box the text takes, moved by the layout's offset.
	bounds:         Glyph_Bounds,
	// Whether a glyph stands upright, as in vertical text.
	verticalizable: bool,
	images:         Text_Images,
}

// The y of a label's first line before alignment moves it, which suits
// glyph PBFs' metrics. It belongs in the font's metadata.
SHAPING_Y_OFFSET :: f32(-17.0)

// Returns memory from `allocator`; free it with `shaping_destroy`.
@(require_results)
shaping_clone :: proc(self: ^Shaping, allocator := context.allocator) -> Shaping {
	glyphs := make([dynamic]Positioned_Glyph, 0, len(self.glyphs), allocator)
	for &glyph in self.glyphs {
		append(&glyphs, positioned_glyph_clone(&glyph, allocator))
	}
	return {
		glyphs = glyphs,
		lines = slice.clone_to_dynamic(self.lines[:], allocator),
		bounds = self.bounds,
		verticalizable = self.verticalizable,
		images = self.images,
	}
}

// Frees the glyphs, their image IDs with the allocator of `glyphs`, and the
// lines.
shaping_destroy :: proc(self: ^Shaping) {
	support.destroy_list(&self.glyphs, positioned_glyph_destroy, self.glyphs.allocator)
	delete(self.lines)
	self^ = {}
}

// Empties the shaping, whose lists keep their memory for the next one.
shaping_clear :: proc(self: ^Shaping) {
	for &glyph in self.glyphs {
		positioned_glyph_destroy(&glyph, self.glyphs.allocator)
	}
	clear(&self.glyphs)
	clear(&self.lines)
	self.bounds = {}
	self.verticalizable = false
	self.images = .None
}

@(require_results)
shaping_equal :: proc(a, b: ^Shaping) -> bool {
	if len(a.glyphs) != len(b.glyphs) || !slice.equal(a.lines[:], b.lines[:]) {
		return false
	}
	for &glyph, i in a.glyphs {
		positioned_glyph_equal(&glyph, &b.glyphs[i]) or_return
	}
	// Compared as copies: through two pointers to one place, a NaN equals
	// itself.
	a_bounds, b_bounds := a.bounds, b.bounds
	return a_bounds == b_bounds && a.verticalizable == b.verticalizable && a.images == b.images
}

// No lines. The lists grow in memory from `allocator`; free it with
// `shaping_destroy`.
@(require_results)
shaping_default :: proc(allocator := context.allocator) -> Shaping {
	return {glyphs = make([dynamic]Positioned_Glyph, allocator), lines = make([dynamic]Positioned_Line, allocator)}
}

// Whether no line has a glyph.
@(require_results)
shaping_is_empty :: proc(self: ^Shaping) -> bool {
	return len(self.glyphs) == 0
}

// The glyphs of `line`, one of the shaping's. Borrowed: valid while `self`
// doesn't change.
@(require_results)
shaping_line_glyphs :: proc(self: ^Shaping, line: Positioned_Line) -> []Positioned_Glyph {
	return slice_or_empty(self.glyphs[:], {line.start, line.start + line.len})
}

when FEATURE_FONT_FACE_SHAPER {
	@(private = "file")
	Font_Data_Variations :: [dynamic]mln_style.Font_Variation
} else {
	@(private = "file")
	Font_Data_Variations :: struct {}
}

when FEATURE_SYSTEM_FONTS && ODIN_OS == .Darwin {
	@(private = "file")
	Font_Data_Core_Text_Outlines :: Maybe(Font)
} else {
	@(private = "file")
	Font_Data_Core_Text_Outlines :: struct {}
}

// The bytes of a font file that an app already holds, such as a
// memory-mapped file, shared without a copy, and which of its faces to use.
// A font face's file can be TrueType or OpenType, a collection of them, WOFF
// or WOFF2. Free it with `font_data_destroy`. Crosses threads.
Font_Data :: struct {
	// Fonts opened on them read them too.
	bytes:              ^read_fonts.Blob_Owner, // Strong.
	face_index:         u32,
	// Explicit variation coordinates for this font instance, applied instead of clamping a CSS weight onto `wght` when they set
	// `wght`. feature: font-face-shaper
	variations:         Font_Data_Variations, // Owned.
	// The CoreText font that draws the glyph outlines, for a system font
	// whose outlines are in a format the map doesn't read. feature:
	// system-fonts, on Apple's platforms
	core_text_outlines: Font_Data_Core_Text_Outlines, // Owned.
}

// The file's first face. Takes ownership of `bytes_`, a strong reference.
@(private, require_results)
font_data_make :: proc(bytes_: ^read_fonts.Blob_Owner) -> Font_Data {
	// The variations stay a zero list: whoever has some hands over its own
	// (`font_data_with_variations`), and nothing appends to this one.
	return {bytes = bytes_}
}

when FEATURE_FONT_FACE_SHAPER {
	// The font, with explicit variation coordinates. Takes
	// ownership of `self` and `variations`.
	@(private, require_results)
	font_data_with_variations :: proc(self: Font_Data, variations: [dynamic]mln_style.Font_Variation) -> Font_Data {
		self := self
		delete(self.variations)
		self.variations = variations
		return self
	}

}

when FEATURE_SYSTEM_FONTS && ODIN_OS == .Darwin {
	// The font, with its glyph outlines drawn by CoreText's `font` rather
	// than read from its bytes. Takes ownership of `self` and `font`.
	@(private, require_results)
	font_data_with_core_text_outlines :: proc(self: Font_Data, font: Font) -> Font_Data {
		self := self
		if previous, ok := &self.core_text_outlines.?; ok {
			font_destroy(previous)
		}
		self.core_text_outlines = font
		return self
	}

	// The CoreText font that draws the glyph outlines, if not the bytes; nil
	// for none. Borrowed: valid while `self` lives.
	@(private, require_results)
	font_data_core_text_outlines :: proc(self: ^Font_Data) -> ^Font {
		font, _ := &self.core_text_outlines.?
		return font
	}
}

// Face `index` of a collection, rather than its first. Takes ownership of
// `self`.
@(require_results)
font_data_with_face_index :: proc(self: Font_Data, index: u32) -> Font_Data {
	self := self
	self.face_index = index
	return self
}

// The font file. Borrowed: valid while `self`, or a clone of it, lives.
@(require_results)
font_data_as_bytes :: proc(self: ^Font_Data) -> []u8 {
	return read_fonts.blob_owner_bytes(self.bytes)
}

when FEATURE_FONT_FACE_SHAPER {
	// The same bytes, for readers that take any shared bytes: a strong reference;
	// release it with `read_fonts.blob_owner_release`.
	@(private, require_results)
	font_data_shared :: proc(self: ^Font_Data) -> ^read_fonts.Blob_Owner {
		return read_fonts.blob_owner_retain(self.bytes)
	}
}

// Shares the bytes. The rest comes from `allocator`; free the copy with
// `font_data_destroy`.
@(require_results)
font_data_clone :: proc(self: ^Font_Data, allocator := context.allocator) -> Font_Data {
	data := Font_Data {
		bytes      = read_fonts.blob_owner_retain(self.bytes),
		face_index = self.face_index,
	}
	when FEATURE_FONT_FACE_SHAPER {
		data.variations = slice.clone_to_dynamic(self.variations[:], allocator)
	}
	when FEATURE_SYSTEM_FONTS && ODIN_OS == .Darwin {
		if font, ok := &self.core_text_outlines.?; ok {
			data.core_text_outlines = font_clone(font, allocator)
		}
	}
	return data
}

// Releases the bytes and frees the rest.
font_data_destroy :: proc(self: ^Font_Data) {
	read_fonts.blob_owner_release(self.bytes)
	when FEATURE_FONT_FACE_SHAPER {
		delete(self.variations)
	}
	when FEATURE_SYSTEM_FONTS && ODIN_OS == .Darwin {
		if font, ok := &self.core_text_outlines.?; ok {
			font_destroy(font)
		}
	}
	self^ = {}
}

// No bytes. It is equal only to its clones. Returns memory from `allocator`;
// free it with `font_data_destroy`.
@(require_results)
font_data_default :: proc(allocator := context.allocator) -> Font_Data {
	return font_data_from_dynamic(make([dynamic]u8, allocator), allocator)
}

// A file in memory. Takes ownership of `bytes_`; the reference count comes from
// `allocator`. Free it with `font_data_destroy`.
@(require_results)
font_data_from_dynamic :: proc(bytes_: [dynamic]u8, allocator := context.allocator) -> Font_Data {
	blob := read_fonts.blob_from_dynamic(bytes_, allocator)
	shared, _ := blob.(^read_fonts.Blob_Owner)
	return font_data_make(shared)
}

// A `Shared_Bytes` as a `Blob_Owner`, in a block of its own.
@(private = "file")
Shared_Bytes_Owner :: struct {
	using arc:  support.Arc,
	blob_owner: read_fonts.Blob_Owner,
	bytes:      ^mln_wire.Shared_Bytes, // Strong.
}

@(private = "file", rodata)
shared_bytes_owner_vtable := read_fonts.Blob_Owner_VTable {
	bytes = shared_bytes_owner_bytes,
}

@(private = "file")
shared_bytes_owner_bytes :: proc(self: ^read_fonts.Blob_Owner) -> []u8 {
	return container_of(self, Shared_Bytes_Owner, "blob_owner").bytes.bytes[:]
}

// The `destroy` of `support.arc_create` for a `Shared_Bytes_Owner`.
@(private = "file")
shared_bytes_owner_destroy :: proc(shared: ^Shared_Bytes_Owner) {
	support.arc_release(shared.bytes)
}

// Whether `a` and `b` are the same `Blob_Owner`, or two made of one
// `Shared_Bytes`.
@(private = "file", require_results)
same_bytes :: proc(a, b: ^read_fonts.Blob_Owner) -> bool {
	if a == nil || b == nil || a.vtable != &shared_bytes_owner_vtable || b.vtable != &shared_bytes_owner_vtable {
		return a == b
	}
	return(
		container_of(a, Shared_Bytes_Owner, "blob_owner").bytes ==
		container_of(b, Shared_Bytes_Owner, "blob_owner").bytes \
	)
}

// A file shared with other holders, such as a response's `Data`. Takes
// ownership of `bytes_`, a strong reference; the block that holds it as a
// `Blob_Owner` comes from `allocator`. Two made of the same `bytes_` share
// their bytes (`font_data_equal`). Free it with `font_data_destroy`.
@(private, require_results)
font_data_from_shared_bytes :: proc(bytes_: ^mln_wire.Shared_Bytes, allocator := context.allocator) -> Font_Data {
	shared := support.arc_create(
		Shared_Bytes_Owner{blob_owner = {vtable = &shared_bytes_owner_vtable}, bytes = bytes_},
		shared_bytes_owner_destroy,
		allocator,
	)
	shared.blob_owner.owner = &shared.arc
	return font_data_make(&shared.blob_owner)
}

// Writes `FontData { face_index: 2, .. }`.
font_data_debug_format :: proc(b: ^strings.Builder, self: ^Font_Data) {
	// Not the bytes: they may load on first access.
	fmt.sbprintf(b, "FontData {{ face_index: %d, .. }}", self.face_index)
}

// Equal when both share the same bytes and use the same face and variations.
// The same bytes are the same `Blob_Owner`, or two made of one `Shared_Bytes`.
@(require_results)
font_data_equal :: proc(a, b: ^Font_Data) -> bool {
	same_bytes(a.bytes, b.bytes) or_return
	(a.face_index == b.face_index) or_return
	when FEATURE_FONT_FACE_SHAPER {
		return slice.equal(a.variations[:], b.variations[:])
	} else {
		return true
	}
}

// A font file that draws a font's characters in `ranges`, from a style's
// `font-faces` or an app's fallback faces. A face without a name is a
// fallback, which every font stack uses after the faces that name one of
// its fonts: in a style with glyph PBFs, for the text they can't shape; or
// one of the device's fonts (`font_face_device`), which has no ranges.
//
// Free it with `font_face_destroy`. Crosses threads.
// derive(Wire)
Font_Face :: struct {
	// The font of the face's glyphs.
	font:      Glyph_Font,
	// The `text-font` name it draws, or "" for a fallback.
	name:      string, // Owned.
	url:       string, // Owned.
	// The code points it draws, first and last.
	ranges:    [dynamic]mln_style.Font_Face_Range, // Owned.
	// The font file itself, which the map then uses instead of fetching
	// `url`. Left out of the faces that workers get, which don't read
	// font files.
	data:      Maybe(Font_Data) `wire:"skip"`, // Owned.
	// The settings to open the file with. Only the shaper opens it: tile
	// workers use the resulting glyph type.
	options:   Font_Face_Load_Options `wire:"skip,default=font_face_load_options_default"`, // Owned.
	// What `name` and `url` are from; a read face's is `context.allocator`.
	allocator: runtime.Allocator,
}

// Returns memory from `allocator`; free it with `font_face_destroy`.
@(require_results)
font_face_clone :: proc(self: ^Font_Face, allocator := context.allocator) -> Font_Face {
	face := Font_Face {
		font      = self.font,
		name      = strings.clone(self.name, allocator),
		url       = strings.clone(self.url, allocator),
		ranges    = slice.clone_to_dynamic(self.ranges[:], allocator),
		options   = font_face_load_options_clone(&self.options, allocator),
		allocator = allocator,
	}
	if data, ok := &self.data.?; ok {
		face.data = font_data_clone(data, allocator)
	}
	return face
}

// Frees what the face owns.
font_face_destroy :: proc(self: ^Font_Face) {
	// A face whose read fails has no allocator yet: what it read is from
	// `context.allocator`.
	allocator := self.allocator if self.allocator.procedure != nil else context.allocator
	delete(self.name, allocator)
	delete(self.url, allocator)
	delete(self.ranges)
	font_face_load_options_destroy(&self.options)
	if data, ok := &self.data.?; ok {
		font_data_destroy(data)
	}
	self^ = {}
}

// Compares all of the fields, the data with `font_data_equal`.
@(require_results)
font_face_equal :: proc(a, b: ^Font_Face) -> bool {
	(a.font == b.font && a.name == b.name && a.url == b.url && slice.equal(a.ranges[:], b.ranges[:])) or_return
	a_data, a_some := &a.data.?
	b_data, b_some := &b.data.?
	(a_some == b_some && (!a_some || font_data_equal(a_data, b_data))) or_return
	return font_face_load_options_equal(&a.options, &b.options)
}

// Uses the font file at `url` for the characters in `ranges`. Only applies to
// labels whose `text-font` includes `name`.
//
// Copies `name` and `url` into `allocator` and takes ownership of `ranges`. Free
// it with `font_face_destroy`.
@(require_results)
font_face_make :: proc(
	name: string,
	url: string,
	ranges: [dynamic]mln_style.Font_Face_Range,
	allocator := context.allocator,
) -> Font_Face {
	return font_face_with_options(name, url, ranges, font_face_load_options_default(), allocator)
}

// Like `font_face_make`, but works as a fallback for any `text-font`.
@(require_results)
font_face_fallback :: proc(
	url: string,
	ranges: [dynamic]mln_style.Font_Face_Range,
	allocator := context.allocator,
) -> Font_Face {
	return font_face_make("", url, ranges, allocator)
}

// The face, which draws its color glyphs with `palette`, and its glyphs' font.
// Takes ownership of `self`.
@(require_results)
font_face_with_palette :: proc(self: Font_Face, palette: mln_style.Font_Palette) -> Font_Face {
	self := self
	self.options.palette = palette
	font_face_refresh_font(&self)
	return self
}

// The face, which draws `colors` in place of its palette's, and its glyphs'
// font. The index of the text's color, `max(u16)`, is ignored. Takes ownership
// of `self`.
@(require_results)
font_face_with_palette_overrides :: proc(self: Font_Face, colors: []mln_style.Palette_Color) -> Font_Face {
	self := self
	delete(self.options.palette_overrides)
	self.options.palette_overrides = mln_style.palette_overrides(colors, self.allocator)
	font_face_refresh_font(&self)
	return self
}

// Gives the face the font of its fields, unless the device chooses its fonts.
@(private = "file")
font_face_refresh_font :: proc(self: ^Font_Face) {
	if self.font != Glyph_Font_Font_PBF && self.font != GLYPH_FONT_SYSTEM {
		self.font = face_type_with_options(self.url, self.name, self.ranges[:], &self.options, font_face_index(self))
	}
}

// The index of the face in its font file, 0 without one.
@(private = "file", require_results)
font_face_index :: proc(self: ^Font_Face) -> u32 {
	data, ok := &self.data.?
	return data.face_index if ok else 0
}

// `font_face_make` with `options`, which it takes ownership of.
@(private = "file", require_results)
font_face_with_options :: proc(
	name: string,
	url: string,
	ranges: [dynamic]mln_style.Font_Face_Range,
	options: Font_Face_Load_Options,
	allocator: runtime.Allocator,
) -> Font_Face {
	options := options
	return {
		font = face_type_with_options(url, name, ranges[:], &options, 0),
		name = strings.clone(name, allocator),
		url = strings.clone(url, allocator),
		ranges = ranges,
		options = options,
		allocator = allocator,
	}
}

// The device's fonts, as a fallback face: in a style with glyph PBFs,
// for the text in `ranges` that PBFs can't shape; in a style without, for
// all the text the style's own faces don't draw. For each character, the
// glyph store has the renderer's `Font_Chooser` choose the face that draws it.
//
// Takes ownership of `ranges`. Free it with `font_face_destroy`.
@(require_results)
font_face_system :: proc(ranges: [dynamic]mln_style.Font_Face_Range, allocator := context.allocator) -> Font_Face {
	return {
		font = GLYPH_FONT_SYSTEM,
		ranges = ranges,
		options = font_face_load_options_default(),
		allocator = allocator,
	}
}

// One of the device's fonts, which a `Font_Chooser` chose, at the
// OpenType `weight` and `italic` style its label's font name asks for. It
// has no name and no ranges, holds its font file, and `url` only names it
// (`file:///path#index`, or `font://PostScriptName` for a CoreText
// font). The same url, weight and style get the same type for the life of
// the process.
//
// Copies `url` into `allocator` and takes ownership of `data`. Free it with
// `font_face_destroy`.
@(require_results)
font_face_device :: proc(
	url: string,
	weight: u16,
	italic: bool,
	data: Font_Data,
	allocator := context.allocator,
) -> Font_Face {
	options := Font_Face_Load_Options {
		weight = weight,
		italic = italic,
	}
	ranges := make([dynamic]mln_style.Font_Face_Range, allocator)
	return font_face_with_data(font_face_with_options("", url, ranges, options, allocator), data)
}

// Uses `data` as the font file instead of downloading it. The URL is still used
// to tell fonts apart, so give each font its own.
//
// Takes ownership of `self` and `data`.
@(require_results)
font_face_with_data :: proc(self: Font_Face, data: Font_Data) -> Font_Face {
	self := self
	changed := font_face_index(&self) != data.face_index
	if previous, ok := &self.data.?; ok {
		font_data_destroy(previous)
	}
	self.data = data
	if changed {
		font_face_refresh_font(&self)
	}
	return self
}

// A style's face, or an app's fallback face without a name, with its glyph
// type. Returns memory from `allocator`; free it with `font_face_destroy`.
@(require_results)
font_face_from_font_face :: proc(face: ^mln_style.Font_Face, allocator := context.allocator) -> Font_Face {
	options := font_face_load_options_default()
	options.features = slice.clone_to_dynamic(face.features[:], allocator)
	options.variations = slice.clone_to_dynamic(face.variations[:], allocator)
	options.palette = face.palette
	options.palette_overrides = slice.clone_to_dynamic(face.palette_overrides[:], allocator)
	ranges := slice.clone_to_dynamic(face.ranges[:], allocator)
	return font_face_with_options(face.name, face.url, ranges, options, allocator)
}

// `Font_Coverage_VTable.covers` for a `^Font_Face`.
@(private = "file")
font_face_covers :: proc(fc: ^mln_style.Font_Coverage, c_: rune) -> bool {
	face := (^Font_Face)(fc.data)
	return mln_style.ranges_cover(face.ranges[:], c_)
}

// `Font_Coverage_VTable.covers` for a `^Font_Faces`: a list covers what any of
// its faces does.
@(private = "file")
font_faces_covers :: proc(fc: ^mln_style.Font_Coverage, c_: rune) -> bool {
	faces := (^Font_Faces)(fc.data)
	for face in faces {
		if mln_style.ranges_cover(face.ranges[:], c_) {
			return true
		}
	}
	return false
}

@(private = "file", rodata)
font_face_font_coverage_vtable := mln_style.Font_Coverage_VTable {
	covers = font_face_covers,
}

@(private = "file", rodata)
font_faces_font_coverage_vtable := mln_style.Font_Coverage_VTable {
	covers = font_faces_covers,
}

// What `face`, which it borrows, covers.
@(require_results)
font_face_font_coverage :: proc(face: ^Font_Face) -> mln_style.Font_Coverage {
	return {vtable = &font_face_font_coverage_vtable, data = face}
}

// What `faces`, which it borrows, cover, as `mln_style.Evaluation_Context`
// takes it.
@(require_results)
font_faces_font_coverage :: proc(faces: ^Font_Faces) -> mln_style.Font_Coverage {
	return {vtable = &font_faces_font_coverage_vtable, data = faces}
}

Font_Faces :: [dynamic]Font_Face

font_faces_destroy :: proc(self: ^Font_Faces) {
	support.destroy_all(self[:], font_face_destroy)
	delete(self^)
	self^ = {}
}

// A counted list of faces, nil for none. Make one with
// `shared_font_faces_create`, share it with `support.arc_clone` and
// `support.arc_release`. Crosses threads.
Shared_Font_Faces :: struct {
	using arc:  support.Arc,
	font_faces: Font_Faces, // Owned.
}

// One strong reference to `faces`, which it takes ownership of. Returns memory
// from `allocator`; release it with `support.arc_release`.
@(require_results)
shared_font_faces_create :: proc(faces: Font_Faces, allocator := context.allocator) -> ^Shared_Font_Faces {
	return support.arc_create(Shared_Font_Faces{font_faces = faces}, proc(self: ^Shared_Font_Faces) {
			font_faces_destroy(&self.font_faces)
		}, allocator)
}

@(private = "file", require_results)
font_faces_equal :: proc(a, b: ^Font_Faces) -> bool {
	if len(a) != len(b) {
		return false
	}
	for &face, i in a {
		font_face_equal(&face, &b[i]) or_return
	}
	return true
}

// Whether `a` and `b` are equal faces: the same list, or one that has the same
// faces, as a style that loads again makes. Nil equals only nil.
@(private, require_results)
same_font_faces :: proc(a, b: ^Shared_Font_Faces) -> bool {
	if a == nil || b == nil {
		return a == b
	}
	return a == b || font_faces_equal(&a.font_faces, &b.font_faces)
}

// The faces that a map draws a style's text with: the style's own
// `font-faces`, then `fallback`, the app's. nil when the style has no
// `font-faces` and the app no fallback faces.
//
// `style` and `fallback` may be nil. A strong reference from `allocator`;
// release it with `support.arc_release`.
@(private, require_results)
style_font_faces :: proc(
	style: ^mln_style.Font_Faces,
	fallback: ^Font_Faces,
	allocator := context.allocator,
) -> ^Shared_Font_Faces {
	styles := style[:] if style != nil else nil
	fallbacks := fallback[:] if fallback != nil else nil
	if style == nil && len(fallbacks) == 0 {
		return nil
	}
	faces := make(Font_Faces, 0, len(styles) + len(fallbacks), allocator)
	for &face in styles {
		append(&faces, font_face_from_font_face(&face, allocator))
	}
	for &face in fallbacks {
		append(&faces, font_face_clone(&face, allocator))
	}
	return shared_font_faces_create(faces, allocator)
}

// How a font face shapes a text.
// derive(Wire)
Text_Orientation :: enum u8 {
	// Along a horizontal line, in the directions its characters run.
	Horizontal,
	// Along a horizontal line in this direction, which was found before the text was
	// split by face.
	Left_To_Right,
	Right_To_Left,
	// Upright down a vertical line, with the font's vertical forms.
	Upright,
}

// The direction that the whole text shapes in; `ok` is false for one whose runs
// have directions of their own.
@(private, require_results)
text_orientation_direction :: proc(self: Text_Orientation) -> (direction: Shape_Direction, ok: bool) {
	switch self {
	case .Horizontal:
		return
	case .Left_To_Right:
		return .Left_To_Right, true
	case .Right_To_Left:
		return .Right_To_Left, true
	case .Upright:
		return .Top_To_Bottom, true
	}
	return
}

// The key of `Shape_Requests` and `Shape_Results`: the font face that shapes a
// text, and how. Texts of the same key shape together.
// derive(Wire)
Shape_Requests_Key :: struct {
	font:        Glyph_Font,
	orientation: Text_Orientation,
	// The language the text shapes in, a BCP 47 tag; nil for the map's.
	language:    Maybe(string), // Owned.
}

// Returns memory from `allocator`; free it with `shape_requests_key_destroy`.
@(require_results)
shape_requests_key_clone :: proc(self: ^Shape_Requests_Key, allocator := context.allocator) -> Shape_Requests_Key {
	return {self.font, self.orientation, maybe_string_clone(self.language, allocator)}
}

// Frees the language, which `context.allocator` allocated.
@(private)
shape_requests_key_destroy :: proc(self: ^Shape_Requests_Key) {
	maybe_string_destroy(self.language, context.allocator)
	self^ = {}
}

// Orders by the font, then the orientation, then the language, the map's
// before any other.
@(require_results)
shape_requests_key_cmp :: proc(a, b: Shape_Requests_Key) -> slice.Ordering {
	if ordering := slice.cmp(a.font, b.font); ordering != .Equal {
		return ordering
	}
	if ordering := slice.cmp(a.orientation, b.orientation); ordering != .Equal {
		return ordering
	}
	return language_cmp(a.language, b.language)
}

// Orders languages, BCP 47 tags: nil, for the map's, before any other.
@(private, require_results)
language_cmp :: proc(a, b: Maybe(string)) -> slice.Ordering {
	a_language, a_has := a.?
	b_language, b_has := b.?
	if a_has != b_has {
		return .Less if b_has else .Greater
	}
	return slice.cmp(a_language, b_language)
}

// Copies `text`, as style's containers take a key's clone. Returns memory from
// `allocator`; free it with `delete`.
@(require_results)
dynamic_rune_clone :: proc(text: ^[dynamic]rune, allocator := context.allocator) -> [dynamic]rune {
	return slice.clone_to_dynamic(text[:], allocator)
}

// Frees `text`, as style's containers take a key's destroy.
@(private)
dynamic_rune_destroy :: proc(text: ^[dynamic]rune) {
	delete(text^)
	text^ = {}
}

// Orders by the first character that differs, else the shorter text first.
@(private, require_results)
dynamic_rune_cmp :: proc(a, b: [dynamic]rune) -> slice.Ordering {
	for c_, i in a[:min(len(a), len(b))] {
		if ordering := slice.cmp(c_, b[i]); ordering != .Equal {
			return ordering
		}
	}
	return slice.cmp(len(a), len(b))
}

// The CPAL entries whose coverage the three color channels of a color glyph's
// planes hold, each one more than its index. 0, which the text's own color
// (0xFFFF) comes to, marks an unused channel, as does an override that only other
// sections have.
// derive(Wire)
Palette_Indices :: struct {
	channels: [3]u16,
}

// `stack`, the key of a font stack's glyphs, for those drawn with these entries:
// `stack` itself without any.
@(private, require_results)
palette_indices_stack :: proc(self: Palette_Indices, stack: Font_Stack_Hash) -> Font_Stack_Hash {
	if self == {} {
		return stack
	}
	hasher := support.hasher_make()
	support.hasher_write_u64(&hasher, stack)
	support.hasher_write_u64(
		&hasher,
		u64(self.channels[0]) | u64(self.channels[1]) << 16 | u64(self.channels[2]) << 32,
	)
	return support.hasher_finish(&hasher)
}

// The scales, a mask of `COLOR_SCALE_BUCKETS`, at which a text's color glyphs are
// needed with the coverage of palette entries.
// derive(Wire)
Raster_Request :: struct {
	palette: Palette_Indices,
	scales:  u8,
}

// How the color glyphs of a text are needed. Shaping depends on the text, never on
// its paint, so the uses of a text share one shaping; even across many features
// they usually need one request.
// derive(Wire)
Raster_Demand :: struct {
	first: Raster_Request,
	// Those of other palettes.
	more:  []Raster_Request, // Owned.
}

// The request at `i`; not ok past the last.
@(require_results)
raster_demand_request :: proc(self: ^Raster_Demand, i: int) -> (request: Raster_Request, ok: bool) {
	if i == 0 {
		return self.first, true
	}
	return slice.get(self.more, i - 1)
}

// Returns memory from `allocator`; free it with `raster_demand_destroy`.
@(private, require_results)
raster_demand_clone :: proc(self: ^Raster_Demand, allocator := context.allocator) -> Raster_Demand {
	return {self.first, slice.clone(self.more, allocator)}
}

// Frees the requests, which `context.allocator` allocated.
@(private)
raster_demand_destroy :: proc(self: ^Raster_Demand) {
	delete(self.more)
	self^ = {}
}

@(private, require_results)
raster_demand_equal :: proc(a, b: ^Raster_Demand) -> bool {
	return a.first == b.first && slice.equal(a.more, b.more)
}

// Adds `request`, in memory from `allocator`.
@(private = "file")
raster_demand_add :: proc(self: ^Raster_Demand, request: Raster_Request, allocator: runtime.Allocator) {
	if self.first.palette == request.palette {
		self.first.scales |= request.scales
		return
	}
	for &other in self.more {
		if other.palette == request.palette {
			other.scales |= request.scales
			return
		}
	}
	more := make([]Raster_Request, len(self.more) + 1, allocator)
	copy(more, self.more)
	more[len(self.more)] = request
	delete(self.more, allocator)
	self.more = more
}

// The texts of one entry of `Shape_Requests`, in the order of
// `dynamic_rune_cmp`, each with how its color glyphs are needed.
Shape_Requests_Texts :: mln_style.Sorted_Map([dynamic]rune, Raster_Demand)

// The entries of one font stack of `Shape_Requests`.
Shape_Requests_Stack :: mln_style.Sorted_Map(Shape_Requests_Key, Shape_Requests_Texts)

// The texts that each font face of each font stack shapes, in each orientation
// and language.
// Make one, and what it holds, with the `_default` procs, which set the orders
// and what frees the entries.
Shape_Requests :: mln_style.Sorted_Map(Font_Stack, Shape_Requests_Stack)

// Returns memory from `allocator`; free it with `mln_style.sorted_map_destroy`.
@(require_results)
shape_requests_texts_default :: proc(allocator := context.allocator) -> Shape_Requests_Texts {
	return mln_style.sorted_map_make(
		[dynamic]rune,
		Raster_Demand,
		dynamic_rune_destroy,
		raster_demand_destroy,
		dynamic_rune_cmp,
		allocator,
	)
}

// No entries. Returns memory from `allocator`; free it with
// `mln_style.sorted_map_destroy`.
@(require_results)
shape_requests_stack_default :: proc(allocator := context.allocator) -> Shape_Requests_Stack {
	return mln_style.sorted_map_make(
		Shape_Requests_Key,
		Shape_Requests_Texts,
		shape_requests_key_destroy,
		proc(texts: ^Shape_Requests_Texts) {
			mln_style.sorted_map_destroy(texts)
		},
		shape_requests_key_cmp,
		allocator,
	)
}

// Returns memory from `allocator`; free it with `mln_style.sorted_map_destroy`.
@(private, require_results)
shape_requests_default :: proc(allocator := context.allocator) -> Shape_Requests {
	return mln_style.sorted_map_make(
		Font_Stack,
		Shape_Requests_Stack,
		font_stack_destroy,
		proc(stack: ^Shape_Requests_Stack) {mln_style.sorted_map_destroy(stack)},
		font_stack_cmp,
		allocator,
	)
}

// Writes the length, then each key and its value in order, with `write_k` and
// `write_v`. Style's `sorted_map_write` finds only the procs of style's own
// types.
@(private = "file")
entries_write :: proc(
	entries: ^mln_style.Sorted_Map($K, $V),
	w: ^mln_wire.Writer,
	write_k: proc(key: ^K, w: ^mln_wire.Writer),
	write_v: proc(value: ^V, w: ^mln_wire.Writer),
) {
	len_ := mln_style.sorted_map_len(entries)
	mln_wire.int_write(&len_, w)
	it := mln_style.sorted_map_iter(entries)
	for key, value in mln_style.sorted_map_iter_next(&it) {
		key := key
		write_k(&key, w)
		write_v(value, w)
	}
}

// Reads what `entries_write` wrote into `entries`, an empty map from
// `context.allocator`. When it fails, `entries` holds what it read, which the
// caller destroys.
@(private = "file")
entries_read :: proc(
	entries: ^mln_style.Sorted_Map($K, $V),
	r: ^mln_wire.Reader,
	read_k: proc(r: ^mln_wire.Reader) -> (key: K, ok: bool),
	read_v: proc(r: ^mln_wire.Reader) -> (value: V, ok: bool),
) -> (
	ok: bool,
) {
	len_ := mln_wire.reader_length(r) or_return
	for _ in 0 ..< len_ {
		key := read_k(r) or_return
		value, value_ok := read_v(r)
		if !value_ok {
			if entries.destroy_k != nil {
				entries.destroy_k(&key)
			}
			return false
		}
		if old, replaced := mln_style.sorted_map_insert(entries, key, value); replaced && entries.destroy_v != nil {
			entries.destroy_v(&old)
		}
	}
	return true
}

@(private = "file")
font_stack_names_write :: proc(font_stack: ^Font_Stack, w: ^mln_wire.Writer) {
	mln_wire.write_seq(w, font_stack[:])
}

// Reads what `font_stack_names_write` wrote. Unlike `mln_wire.read_seq`, it
// frees the names it read when it fails.
@(private = "file")
font_stack_names_read :: proc(r: ^mln_wire.Reader) -> (font_stack: Font_Stack, ok: bool) {
	len_ := mln_wire.reader_length(r) or_return
	names := make(Font_Stack, 0, len_)
	defer if !ok {
		font_stack_destroy(&names)
	}
	for _ in 0 ..< len_ {
		append(&names, mln_wire.string_read(string, r) or_return)
	}
	return names, true
}

@(private = "file")
shape_requests_stack_write :: proc(stack: ^Shape_Requests_Stack, w: ^mln_wire.Writer) {
	entries_write(stack, w, shape_requests_key_write, shape_requests_texts_write)
}

@(private = "file")
shape_requests_stack_read :: proc(r: ^mln_wire.Reader) -> (value: Shape_Requests_Stack, ok: bool) {
	stack := shape_requests_stack_default()
	if !entries_read(&stack, r, shape_requests_key_read_value, shape_requests_texts_read) {
		mln_style.sorted_map_destroy(&stack)
		return
	}
	return stack, true
}

@(private = "file")
shape_requests_key_read_value :: proc(r: ^mln_wire.Reader) -> (key: Shape_Requests_Key, ok: bool) {
	return shape_requests_key_read(Shape_Requests_Key, r)
}

@(private = "file")
shape_requests_texts_write :: proc(texts: ^Shape_Requests_Texts, w: ^mln_wire.Writer) {
	entries_write(texts, w, shape_results_text_write, raster_demand_write)
}

@(private = "file")
scales_read :: proc(r: ^mln_wire.Reader) -> (scales: u8, ok: bool) {
	return mln_wire.u8_read(u8, r)
}

@(private = "file")
shape_requests_texts_read :: proc(r: ^mln_wire.Reader) -> (value: Shape_Requests_Texts, ok: bool) {
	texts := shape_requests_texts_default()
	demand_read :: proc(r: ^mln_wire.Reader) -> (demand: Raster_Demand, ok: bool) {
		return raster_demand_read(Raster_Demand, r)
	}
	if !entries_read(&texts, r, shape_results_text_read, demand_read) {
		mln_style.sorted_map_destroy(&texts)
		return
	}
	return texts, true
}

@(private = "file", require_results)
shape_requests_stack_clone :: proc(
	stack: ^Shape_Requests_Stack,
	allocator: runtime.Allocator,
) -> Shape_Requests_Stack {
	return mln_style.sorted_map_clone(stack, shape_requests_key_clone, shape_requests_texts_clone, allocator)
}

@(private = "file", require_results)
shape_requests_texts_clone :: proc(
	texts: ^Shape_Requests_Texts,
	allocator: runtime.Allocator,
) -> Shape_Requests_Texts {
	return mln_style.sorted_map_clone(texts, dynamic_rune_clone, raster_demand_clone, allocator)
}

@(private = "file", require_results)
shape_requests_stack_equal :: proc(a, b: ^Shape_Requests_Stack) -> bool {
	return mln_style.sorted_map_equal(a, b, shape_requests_texts_equal)
}

@(private = "file", require_results)
shape_requests_texts_equal :: proc(a, b: ^Shape_Requests_Texts) -> bool {
	return mln_style.sorted_map_equal(a, b, raster_demand_equal)
}

// The writer of a field tagged `wire:"with=shape_requests"`.
@(private)
shape_requests_write :: proc(self: ^Shape_Requests, w: ^mln_wire.Writer) {
	entries_write(self, w, font_stack_names_write, shape_requests_stack_write)
}

// Reads what `shape_requests_write` wrote into maps from `context.allocator`.
@(private)
shape_requests_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Shape_Requests {
	requests := shape_requests_default()
	if !entries_read(&requests, r, font_stack_names_read, shape_requests_stack_read) {
		mln_style.sorted_map_destroy(&requests)
		return
	}
	return requests, true
}

// The shaped texts of one entry of `Shape_Results`, in the order of
// `dynamic_rune_cmp`, each shaping a strong reference.
Shape_Results_Texts :: mln_style.Sorted_Map([dynamic]rune, ^Shaped_Text)

// The entries of one font stack of `Shape_Results`.
Shape_Results_Stack :: mln_style.Sorted_Map(Shape_Requests_Key, Shape_Results_Texts)

// Each font-face text of each font stack, shaped by its face in its
// orientation and language: what `Shape_Requests` resolve to. Make one, and what it holds,
// with the `_default` procs, which set the orders and what frees the entries.
Shape_Results :: mln_style.Sorted_Map(Font_Stack, Shape_Results_Stack)

// Returns memory from `allocator`; free it with `mln_style.sorted_map_destroy`,
// which releases the shapings.
@(require_results)
shape_results_texts_default :: proc(allocator := context.allocator) -> Shape_Results_Texts {
	return mln_style.sorted_map_make([dynamic]rune, ^Shaped_Text, dynamic_rune_destroy, proc(shaped: ^^Shaped_Text) {
			support.arc_release(shaped^)
		}, dynamic_rune_cmp, allocator)
}

// No entries. Returns memory from `allocator`; free it with
// `mln_style.sorted_map_destroy`.
@(require_results)
shape_results_stack_default :: proc(allocator := context.allocator) -> Shape_Results_Stack {
	return mln_style.sorted_map_make(
		Shape_Requests_Key,
		Shape_Results_Texts,
		shape_requests_key_destroy,
		proc(texts: ^Shape_Results_Texts) {mln_style.sorted_map_destroy(texts)},
		shape_requests_key_cmp,
		allocator,
	)
}

// Returns memory from `allocator`; free it with `mln_style.sorted_map_destroy`.
@(require_results)
shape_results_default :: proc(allocator := context.allocator) -> Shape_Results {
	return mln_style.sorted_map_make(
		Font_Stack,
		Shape_Results_Stack,
		font_stack_destroy,
		proc(stack: ^Shape_Results_Stack) {mln_style.sorted_map_destroy(stack)},
		font_stack_cmp,
		allocator,
	)
}

@(private = "file")
shape_results_stack_write :: proc(stack: ^Shape_Results_Stack, w: ^mln_wire.Writer) {
	entries_write(stack, w, shape_requests_key_write, shape_results_texts_write)
}

@(private = "file")
shape_results_stack_read :: proc(r: ^mln_wire.Reader) -> (value: Shape_Results_Stack, ok: bool) {
	stack := shape_results_stack_default()
	if !entries_read(&stack, r, shape_requests_key_read_value, shape_results_texts_read) {
		mln_style.sorted_map_destroy(&stack)
		return
	}
	return stack, true
}

@(private = "file")
shape_results_texts_write :: proc(texts: ^Shape_Results_Texts, w: ^mln_wire.Writer) {
	entries_write(texts, w, shape_results_text_write, shape_results_shaped_write)
}

@(private = "file")
shape_results_texts_read :: proc(r: ^mln_wire.Reader) -> (value: Shape_Results_Texts, ok: bool) {
	texts := shape_results_texts_default()
	if !entries_read(&texts, r, shape_results_text_read, shape_results_shaped_read) {
		mln_style.sorted_map_destroy(&texts)
		return
	}
	return texts, true
}

@(private = "file")
shape_results_text_write :: proc(text: ^[dynamic]rune, w: ^mln_wire.Writer) {
	mln_wire.write_seq(w, text[:])
}

@(private = "file")
shape_results_text_read :: proc(r: ^mln_wire.Reader) -> (text: [dynamic]rune, ok: bool) {
	return mln_wire.read_seq(rune, r)
}

@(private = "file")
shape_results_shaped_write :: proc(shaped: ^^Shaped_Text, w: ^mln_wire.Writer) {
	shaped_text_write(shaped^, w)
}

@(private = "file")
shape_results_shaped_read :: proc(r: ^mln_wire.Reader) -> (shaped: ^Shaped_Text, ok: bool) {
	text := shaped_text_read(Shaped_Text, r) or_return
	return support.arc_create(text, shaped_text_destroy), true
}

// The writer of a field tagged `wire:"with=shape_results"`. Each shaping is
// written in full, however many share it.
shape_results_write :: proc(self: ^Shape_Results, w: ^mln_wire.Writer) {
	entries_write(self, w, font_stack_names_write, shape_results_stack_write)
}

// Reads what `shape_results_write` wrote into maps from `context.allocator`.
shape_results_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Shape_Results {
	results := shape_results_default()
	if !entries_read(&results, r, font_stack_names_read, shape_results_stack_read) {
		mln_style.sorted_map_destroy(&results)
		return
	}
	return results, true
}

// The glyphs that a layout asks for, one by one, of a font stack in a language.
// Free it with `glyph_request_destroy`.
// derive(Wire)
Glyph_Request :: struct {
	palette:  Palette_Indices,
	fonts:    Font_Stack `wire:"with=font_stack"`, // Owned.
	// A BCP 47 tag; nil for the map's language.
	language: Maybe(string), // Owned.
	// Each with the scales it is needed at, if it is a color glyph.
	ids:      Glyph_I_Ds `wire:"with=glyph_i_ds"`, // Owned.
}

// No glyphs, of no fonts. Returns memory from `allocator`; free it with
// `glyph_request_destroy`.
@(private, require_results)
glyph_request_default :: proc(allocator := context.allocator) -> Glyph_Request {
	return {fonts = make(Font_Stack, allocator), ids = glyph_i_ds_default(allocator)}
}

// Returns memory from `allocator`; free it with `glyph_request_destroy`.
@(private, require_results)
glyph_request_clone :: proc(self: ^Glyph_Request, allocator := context.allocator) -> Glyph_Request {
	return {
		palette = self.palette,
		fonts = font_stack_clone(&self.fonts, allocator),
		language = maybe_string_clone(self.language, allocator),
		ids = mln_style.sorted_map_clone(&self.ids, nil, nil, allocator),
	}
}

// Frees the fonts, the language, which `context.allocator` allocated, and the
// ids.
@(private)
glyph_request_destroy :: proc(self: ^Glyph_Request) {
	font_stack_destroy(&self.fonts)
	maybe_string_destroy(self.language, context.allocator)
	mln_style.sorted_map_destroy(&self.ids)
	self^ = {}
}

@(private, require_results)
glyph_request_equal :: proc(a, b: ^Glyph_Request) -> bool {
	(a.palette == b.palette) or_return
	font_stack_equal(&a.fonts, &b.fonts) or_return
	(a.language == b.language) or_return
	return mln_style.sorted_map_equal(&a.ids, &b.ids)
}

// The glyphs that a layout asks for, by the `glyph_stack_hash` of their fonts
// and language.
Glyph_Requests :: mln_style.Sorted_Map(Font_Stack_Hash, Glyph_Request)

// The glyphs and the shapings of text that a layout asks for: the glyphs that
// are drawn one by one, and the texts each font face of each font stack shapes,
// each with the scales it needs color glyphs at.
//
// Make one with `glyph_dependencies_default`; free it with
// `glyph_dependencies_destroy`.
// derive(Wire)
Glyph_Dependencies :: struct {
	glyphs: Glyph_Requests `wire:"with=glyph_requests"`, // Owned.
	shapes: Shape_Requests `wire:"with=shape_requests"`, // Owned.
}

// Two empty maps that own what they hold. Returns memory from `allocator`; free
// it with `glyph_dependencies_destroy`.
@(require_results)
glyph_dependencies_default :: proc(allocator := context.allocator) -> Glyph_Dependencies {
	return {glyphs = glyph_requests_default(allocator), shapes = shape_requests_default(allocator)}
}

@(private = "file", require_results)
glyph_requests_default :: proc(allocator := context.allocator) -> Glyph_Requests {
	return mln_style.sorted_map_make(Font_Stack_Hash, Glyph_Request, nil, glyph_request_destroy, nil, allocator)
}

// Returns memory from `allocator`; free it with `glyph_dependencies_destroy`.
@(require_results)
glyph_dependencies_clone :: proc(self: ^Glyph_Dependencies, allocator := context.allocator) -> Glyph_Dependencies {
	return {
		glyphs = mln_style.sorted_map_clone(&self.glyphs, nil, glyph_request_clone, allocator),
		shapes = mln_style.sorted_map_clone(&self.shapes, font_stack_clone, shape_requests_stack_clone, allocator),
	}
}

// Frees both maps, with their own allocators.
glyph_dependencies_destroy :: proc(self: ^Glyph_Dependencies) {
	mln_style.sorted_map_destroy(&self.glyphs)
	mln_style.sorted_map_destroy(&self.shapes)
}

@(require_results)
glyph_dependencies_equal :: proc(a, b: ^Glyph_Dependencies) -> bool {
	mln_style.sorted_map_equal(&a.glyphs, &b.glyphs, glyph_request_equal) or_return
	return mln_style.sorted_map_equal(&a.shapes, &b.shapes, shape_requests_stack_equal)
}

// Asks for the shaping of `text` in `face` of `font_stack`, which it copies where
// it adds them, with the color glyphs that `request` says.
glyph_dependencies_record_shape :: proc(
	self: ^Glyph_Dependencies,
	font_stack: ^Font_Stack,
	face: Shape_Requests_Key,
	text: []rune,
	request: Raster_Request,
) {
	face := face
	allocator := self.shapes.allocator
	stack, has_stack := mln_style.sorted_map_get(&self.shapes, font_stack^)
	if !has_stack {
		stack = mln_style.entry_or_insert(
			mln_style.sorted_map_entry(&self.shapes, font_stack_clone(font_stack, allocator)),
			shape_requests_stack_default(allocator),
		)
	}
	texts, has_texts := mln_style.sorted_map_get(stack, face)
	if !has_texts {
		texts = mln_style.entry_or_insert(
			mln_style.sorted_map_entry(stack, shape_requests_key_clone(&face, allocator)),
			shape_requests_texts_default(allocator),
		)
	}
	characters := slice.clone_to_dynamic(text, allocator)
	if demand, asked := mln_style.sorted_map_get(texts, characters); asked {
		raster_demand_add(demand, request, allocator)
		delete(characters)
	} else {
		mln_style.sorted_map_insert(texts, characters, Raster_Demand{first = request})
	}
}

// Asks for the glyphs `ids` of `section`, and keys the section by the glyphs
// asked for. `language` is nil for the map's; only glyphs that are drawn one by
// one need it, as shaping gives each localized form an id of its own. Copies
// what it keeps, into the map's allocator.
glyph_dependencies_record_section_glyphs :: proc(
	self: ^Glyph_Dependencies,
	section: ^Section_Options,
	language: Maybe(string),
	ids: []Glyph_ID,
) {
	if section.font != Glyph_Font_Font_PBF {
		record_glyphs(self, section.font_stack_hash, &section.font_stack, nil, section.palette, 0, ids)
		return
	}
	if language != nil {
		section.font_stack_hash = palette_indices_stack(
			section.palette,
			glyph_stack_hash(&section.font_stack, language),
		)
	}
	record_glyphs(
		self,
		section.font_stack_hash,
		&section.font_stack,
		language,
		section.palette,
		section.color_scale,
		ids,
	)
}

// Asks for the glyphs `ids` of `font_stack` in the map's language at `scale`,
// next to the scales already asked for. Copies what it keeps, into the map's
// allocator.
glyph_dependencies_record_pbf_glyphs :: proc(
	self: ^Glyph_Dependencies,
	font_stack: ^Font_Stack,
	scale: u8,
	ids: []Glyph_ID,
) {
	record_glyphs(self, font_stack_hash(font_stack), font_stack, nil, {}, scale, ids)
}

@(private = "file")
record_glyphs :: proc(
	self: ^Glyph_Dependencies,
	key: Font_Stack_Hash,
	font_stack: ^Font_Stack,
	language: Maybe(string),
	palette: Palette_Indices,
	scale: u8,
	ids: []Glyph_ID,
) {
	request, found := mln_style.sorted_map_get(&self.glyphs, key)
	if !found {
		allocator := self.glyphs.allocator
		request = mln_style.entry_or_insert(
			mln_style.sorted_map_entry(&self.glyphs, key),
			Glyph_Request {
				palette = palette,
				fonts = font_stack_clone(font_stack, allocator),
				language = maybe_string_clone(language, allocator),
				ids = glyph_i_ds_default(allocator),
			},
		)
	}
	for id in ids {
		mln_style.entry_or_insert(mln_style.sorted_map_entry(&request.ids, id), 0)^ |= scale
	}
}

// The writer of a field tagged `wire:"with=font_stack"`.
@(private)
font_stack_write :: proc(self: ^Font_Stack, w: ^mln_wire.Writer) {
	font_stack_names_write(self, w)
}

// Reads what `font_stack_write` wrote into memory from `context.allocator`.
@(private)
font_stack_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Font_Stack {
	return font_stack_names_read(r)
}

// The writer of a field tagged `wire:"with=glyph_i_ds"`.
@(private)
glyph_i_ds_write :: proc(self: ^Glyph_I_Ds, w: ^mln_wire.Writer) {
	entries_write(self, w, glyph_id_write, mln_wire.u8_write)
}

// Reads what `glyph_i_ds_write` wrote into a map from `context.allocator`.
@(private)
glyph_i_ds_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Glyph_I_Ds {
	ids := glyph_i_ds_default()
	if !entries_read(&ids, r, glyph_positions_id_read, scales_read) {
		mln_style.sorted_map_destroy(&ids)
		return
	}
	return ids, true
}

// The writer of a field tagged `wire:"with=glyph_requests"`.
@(private)
glyph_requests_write :: proc(self: ^Glyph_Requests, w: ^mln_wire.Writer) {
	entries_write(self, w, mln_wire.u64_write, glyph_request_write)
}

// Reads what `glyph_requests_write` wrote into a map from `context.allocator`.
@(private)
glyph_requests_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Glyph_Requests {
	requests := glyph_requests_default()
	if !entries_read(&requests, r, font_stack_hash_read, glyph_request_read_value) {
		mln_style.sorted_map_destroy(&requests)
		return
	}
	return requests, true
}

@(private = "file")
glyph_request_read_value :: proc(r: ^mln_wire.Reader) -> (request: Glyph_Request, ok: bool) {
	return glyph_request_read(Glyph_Request, r)
}

// Where a glyph is in an atlas, and its metrics. A glyph without a bitmap
// (a space, say) has an empty `rect`.
// derive(Wire)
Glyph_Position :: struct {
	rect:    Rect_U16,
	metrics: Glyph_Layout,
}

// The monochrome glyphs of one font stack, in the order of `glyph_id_cmp`.
Glyph_Positions_Stack :: mln_style.Sorted_Map(Glyph_ID, Maybe(Glyph_Position))

// The monochrome glyphs of a layout's font stacks: nil for one that no font has,
// or whose range failed to load.
Monochrome_Glyph_Positions :: mln_style.Sorted_Map(Font_Stack_Hash, Glyph_Positions_Stack)

// The color glyphs of one font stack, in the order of `color_glyph_key_cmp`.
Color_Glyph_Positions_Stack :: mln_style.Sorted_Map(Color_Glyph_Key, Maybe(Glyph_Position))

// The color glyphs of a layout's font stacks, each at the scales it is drawn at:
// nil for one that doesn't fit in the atlas.
Color_Glyph_Positions :: mln_style.Sorted_Map(Font_Stack_Hash, Color_Glyph_Positions_Stack)

// Where a layout's glyphs are: the monochrome ones on the alpha atlas's page,
// and the color ones on the RGBA page. Make one, and what it holds, with the
// `_default` procs, which set the orders and what frees the entries; free it
// with `glyph_positions_destroy`.
// derive(Wire)
Glyph_Positions :: struct {
	glyphs: Monochrome_Glyph_Positions `wire:"with=monochrome_glyph_positions"`, // Owned.
	color:  Color_Glyph_Positions `wire:"with=color_glyph_positions"`, // Owned.
}

// Returns memory from `allocator`; free it with `mln_style.sorted_map_destroy`.
@(require_results)
glyph_positions_stack_default :: proc(allocator := context.allocator) -> Glyph_Positions_Stack {
	return mln_style.sorted_map_make(Glyph_ID, Maybe(Glyph_Position), nil, nil, glyph_id_cmp, allocator)
}

// Returns memory from `allocator`; free it with `mln_style.sorted_map_destroy`.
@(require_results)
color_glyph_positions_stack_default :: proc(allocator := context.allocator) -> Color_Glyph_Positions_Stack {
	return mln_style.sorted_map_make(Color_Glyph_Key, Maybe(Glyph_Position), nil, nil, color_glyph_key_cmp, allocator)
}

@(private = "file", require_results)
monochrome_glyph_positions_default :: proc(allocator := context.allocator) -> Monochrome_Glyph_Positions {
	return mln_style.sorted_map_make(Font_Stack_Hash, Glyph_Positions_Stack, nil, proc(stack: ^Glyph_Positions_Stack) {
			mln_style.sorted_map_destroy(stack)
		}, nil, allocator)
}

@(private = "file", require_results)
color_glyph_positions_default :: proc(allocator := context.allocator) -> Color_Glyph_Positions {
	return mln_style.sorted_map_make(
		Font_Stack_Hash,
		Color_Glyph_Positions_Stack,
		nil,
		proc(stack: ^Color_Glyph_Positions_Stack) {mln_style.sorted_map_destroy(stack)},
		nil,
		allocator,
	)
}

// No glyphs. Returns memory from `allocator`; free it with
// `glyph_positions_destroy`.
@(require_results)
glyph_positions_default :: proc(allocator := context.allocator) -> Glyph_Positions {
	return {glyphs = monochrome_glyph_positions_default(allocator), color = color_glyph_positions_default(allocator)}
}

// Frees both maps, with their own allocators.
glyph_positions_destroy :: proc(self: ^Glyph_Positions) {
	mln_style.sorted_map_destroy(&self.glyphs)
	mln_style.sorted_map_destroy(&self.color)
}

// Removes every glyph.
glyph_positions_clear :: proc(self: ^Glyph_Positions) {
	mln_style.sorted_map_clear(&self.glyphs)
	mln_style.sorted_map_clear(&self.color)
}

@(require_results)
glyph_positions_is_empty :: proc(self: ^Glyph_Positions) -> bool {
	return mln_style.sorted_map_is_empty(&self.glyphs) && mln_style.sorted_map_is_empty(&self.color)
}

@(require_results)
glyph_positions_equal :: proc(a, b: ^Glyph_Positions) -> bool {
	mln_style.sorted_map_equal(&a.glyphs, &b.glyphs, proc(a, b: ^Glyph_Positions_Stack) -> bool {
		return mln_style.sorted_map_equal(a, b, maybe_glyph_position_equal)
	}) or_return
	return mln_style.sorted_map_equal(&a.color, &b.color, proc(a, b: ^Color_Glyph_Positions_Stack) -> bool {
		return mln_style.sorted_map_equal(a, b, maybe_glyph_position_equal)
	})
}

@(private = "file", require_results)
maybe_glyph_position_equal :: proc(a, b: ^Maybe(Glyph_Position)) -> bool {
	// Compared as copies: through two pointers to one place, a NaN equals
	// itself.
	a_position, a_some := a.?
	b_position, b_some := b.?
	return a_some == b_some && (!a_some || a_position == b_position)
}

// The glyphs of one font stack of a `Glyph_Positions`, for the lookups of all
// its characters. The zero value has none.
@(private)
Stack_Glyphs :: struct {
	glyphs: ^Glyph_Positions_Stack, // Borrowed: valid while the positions don't change; may be nil.
	color:  ^Color_Glyph_Positions_Stack, // Borrowed: as `glyphs`.
}

@(private, require_results)
glyph_positions_for_stack :: proc(self: ^Glyph_Positions, stack: Font_Stack_Hash) -> (glyphs: Stack_Glyphs) {
	glyphs.glyphs, _ = mln_style.sorted_map_get(&self.glyphs, stack)
	glyphs.color, _ = mln_style.sorted_map_get(&self.color, stack)
	return glyphs
}

// Whether `glyph` was answered at each of `scales`, a mask of
// `COLOR_SCALE_BUCKETS`. A monochrome glyph answers every scale. An entry that
// is nil answers too: no font has the glyph, or it doesn't fit.
@(private, require_results)
stack_glyphs_has_glyph :: proc(self: Stack_Glyphs, glyph: Glyph_ID, scales: u8) -> bool {
	if self.glyphs != nil && mln_style.sorted_map_contains_key(self.glyphs, glyph) {
		return true
	}
	if self.color == nil {
		return false
	}
	it := color_scales(scales)
	for scale in color_scales_next(&it) {
		mln_style.sorted_map_contains_key(self.color, Color_Glyph_Key{glyph, scale}) or_return
	}
	return true
}

// The place and metrics of `glyph`, in color at `scale` or else monochrome.
@(private, require_results)
stack_glyphs_lookup :: proc(self: Stack_Glyphs, glyph: Glyph_ID, scale: u8) -> (position: Glyph_Position, ok: bool) {
	if self.color != nil {
		if color, found := mln_style.sorted_map_get(self.color, Color_Glyph_Key{glyph, scale}); found {
			return color.?
		}
	}
	if self.glyphs == nil {
		return
	}
	// `sorted_map_get`, with the order of `glyph_id_cmp` in place of a call for
	// each step: this runs for every glyph of every line.
	ids, id := self.glyphs.keys[:], glyph_id_hash(glyph)
	if len(ids) == 0 {
		return
	}
	at := 0
	for size := len(ids); size > 1; {
		half := size / 2
		at = at if glyph_id_hash(ids[at + half]) > id else at + half
		size -= half
	}
	if ids[at] == glyph {
		return self.glyphs.values[at].?
	}
	return
}

@(private = "file")
font_stack_hash_read :: proc(r: ^mln_wire.Reader) -> (hash_: Font_Stack_Hash, ok: bool) {
	return mln_wire.u64_read(Font_Stack_Hash, r)
}

@(private = "file")
glyph_positions_stack_write :: proc(stack: ^Glyph_Positions_Stack, w: ^mln_wire.Writer) {
	entries_write(stack, w, glyph_id_write, glyph_positions_position_write)
}

@(private = "file")
glyph_positions_stack_read :: proc(r: ^mln_wire.Reader) -> (value: Glyph_Positions_Stack, ok: bool) {
	stack := glyph_positions_stack_default()
	if !entries_read(&stack, r, glyph_positions_id_read, glyph_positions_position_read) {
		mln_style.sorted_map_destroy(&stack)
		return
	}
	return stack, true
}

@(private = "file")
glyph_positions_id_read :: proc(r: ^mln_wire.Reader) -> (id: Glyph_ID, ok: bool) {
	return glyph_id_read(Glyph_ID, r)
}

@(private = "file")
glyph_positions_position_write :: proc(position: ^Maybe(Glyph_Position), w: ^mln_wire.Writer) {
	if value, ok := &position.?; ok {
		mln_wire.writer_push(w, 1)
		glyph_position_write(value, w)
	} else {
		mln_wire.writer_push(w, 0)
	}
}

@(private = "file")
glyph_positions_position_read :: proc(r: ^mln_wire.Reader) -> (position: Maybe(Glyph_Position), ok: bool) {
	switch mln_wire.reader_byte(r) or_return {
	case 0:
		return nil, true
	case 1:
		return glyph_position_read(Glyph_Position, r)
	}
	mln_wire.reader_fail(r, "invalid option")
	return
}

// The writer of a field tagged `wire:"with=monochrome_glyph_positions"`.
@(private)
monochrome_glyph_positions_write :: proc(self: ^Monochrome_Glyph_Positions, w: ^mln_wire.Writer) {
	entries_write(self, w, mln_wire.u64_write, glyph_positions_stack_write)
}

// Reads what `monochrome_glyph_positions_write` wrote into maps from
// `context.allocator`.
@(private)
monochrome_glyph_positions_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	Monochrome_Glyph_Positions {
	positions := monochrome_glyph_positions_default()
	if !entries_read(&positions, r, font_stack_hash_read, glyph_positions_stack_read) {
		mln_style.sorted_map_destroy(&positions)
		return
	}
	return positions, true
}

@(private = "file")
color_glyph_key_write :: proc(key: ^Color_Glyph_Key, w: ^mln_wire.Writer) {
	glyph_id_write(&key.id, w)
	mln_wire.u8_write(&key.scale, w)
}

@(private = "file")
color_glyph_key_read :: proc(r: ^mln_wire.Reader) -> (key: Color_Glyph_Key, ok: bool) {
	key.id = glyph_id_read(Glyph_ID, r) or_return
	key.scale = mln_wire.u8_read(u8, r) or_return
	return key, true
}

@(private = "file")
color_glyph_positions_stack_write :: proc(stack: ^Color_Glyph_Positions_Stack, w: ^mln_wire.Writer) {
	entries_write(stack, w, color_glyph_key_write, glyph_positions_position_write)
}

@(private = "file")
color_glyph_positions_stack_read :: proc(r: ^mln_wire.Reader) -> (value: Color_Glyph_Positions_Stack, ok: bool) {
	stack := color_glyph_positions_stack_default()
	if !entries_read(&stack, r, color_glyph_key_read, glyph_positions_position_read) {
		mln_style.sorted_map_destroy(&stack)
		return
	}
	return stack, true
}

// The writer of a field tagged `wire:"with=color_glyph_positions"`.
@(private)
color_glyph_positions_write :: proc(self: ^Color_Glyph_Positions, w: ^mln_wire.Writer) {
	entries_write(self, w, mln_wire.u64_write, color_glyph_positions_stack_write)
}

// Reads what `color_glyph_positions_write` wrote into maps from
// `context.allocator`.
@(private)
color_glyph_positions_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	Color_Glyph_Positions {
	positions := color_glyph_positions_default()
	if !entries_read(&positions, r, font_stack_hash_read, color_glyph_positions_stack_read) {
		mln_style.sorted_map_destroy(&positions)
		return
	}
	return positions, true
}

// What a glyph type was handed out for: what makes one face's cached glyphs
// differ from another's. Faces of other names of one font share their shaper and
// their places in the atlas; a fallback can have another place in a font stack than
// a face with a name.
@(private = "file")
Face_Key :: struct {
	url:        string, // Owned.
	face_index: u32,
	fallback:   bool,
	ranges:     [dynamic]mln_style.Font_Face_Range, // Owned.
	options:    Font_Face_Load_Options, // Owned.
}

// The glyph types handed out, a few for each style: by what they were for,
// and the last one.
@(private = "file")
Face_Types :: struct {
	last:  u16,
	types: [dynamic]Face_Types_Type, // Owned.
}

@(private = "file")
Face_Types_Type :: struct {
	key: Face_Key, // Owned.
	id:  u16, // not 0
}

// The process's glyph types and the mutex that guards them. Their memory is
// `support.process_allocator()`'s.
@(private = "file")
face_types: struct {
	mutex:      sync.Mutex,
	face_types: Face_Types, // guarded by mutex
}

// The glyph type of the face of the font file at `url` that draws `font`'s
// `ranges`, at the regular weight with the font's first palette.
@(private, require_results)
face_type :: proc(url: string, font: string, ranges: []mln_style.Font_Face_Range) -> Glyph_Font {
	options := font_face_load_options_default()
	return face_type_with_options(url, font, ranges, &options, 0)
}

// The glyph type of the face `face_index` of the font file at `url` that draws
// `ranges` with `options`, for a font's name or, with "", as a fallback: the same for
// the same arguments, whatever the name, for the life of the process, and a new one
// otherwise, which after `max(u16) - 1` types repeats the first.
@(private = "file", require_results)
face_type_with_options :: proc(
	url: string,
	font: string,
	ranges: []mln_style.Font_Face_Range,
	options: ^Font_Face_Load_Options,
	face_index: u32,
) -> Glyph_Font {
	fallback := font == ""
	sync.guard(&face_types.mutex)
	types := &face_types.face_types
	for &type in types.types {
		key := &type.key
		if key.url == url &&
		   key.face_index == face_index &&
		   key.fallback == fallback &&
		   slice.equal(key.ranges[:], ranges) &&
		   font_face_load_options_equal(&key.options, options) {
			return Glyph_Font_Face(type.id)
		}
	}
	// Neither 0 (`Glyph_Font_Font_PBF`) nor `max(u16)` (`GLYPH_FONT_SYSTEM`).
	types.last = 1 if types.last >= max(u16) - 1 else types.last + 1
	id := types.last
	allocator := support.process_allocator()
	if types.types.allocator.procedure == nil {
		types.types.allocator = allocator
	}
	key := Face_Key {
		url        = strings.clone(url, allocator),
		face_index = face_index,
		fallback   = fallback,
		ranges     = slice.clone_to_dynamic(ranges, allocator),
		options    = font_face_load_options_clone(options, allocator),
	}
	append(&types.types, Face_Types_Type{key = key, id = id})
	return Glyph_Font_Face(id)
}
