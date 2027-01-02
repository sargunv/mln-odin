#+test
#+private file
package mln_engine

import "core:slice"
import "core:strings"
import "core:testing"

@(require) import mln_mtl "mln:backends/metal" // feature: metal
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// A strong reference.
glyph :: proc(code: rune) -> ^Glyph {
	id, ok := glyph_id_from_char(code)
	assert(ok, "a glyph's id")
	return support.arc_create(
		Glyph {
			id = id,
			bitmap = mln_style.bitmap_image_make(mln_style.Exclusive, {8, 8}),
			metrics = {width = 8, height = 8},
		},
		glyph_destroy,
	)
}

// Free it with `mln_style.sorted_map_destroy`, or in a `glyph_map`.
font :: proc(glyph_: ^Glyph) -> Glyphs {
	glyphs := glyphs_default()
	mln_style.sorted_map_insert(&glyphs, glyph_.id, support.arc_clone(glyph_))
	return glyphs
}

// Each of `stacks` with the font beside it. Takes ownership of `fonts`; free
// the map with `mln_style.sorted_map_destroy`.
glyph_map :: proc(stacks: []Font_Stack_Hash, fonts: []Glyphs) -> Glyph_Map {
	glyphs := glyph_map_default()
	for stack, i in stacks {
		mln_style.sorted_map_insert(&glyphs, stack, fonts[i])
	}
	return glyphs
}

// The position of the glyph `id` of `stack`, which the test expects.
position :: proc(
	t: ^testing.T,
	positions: ^Glyph_Positions,
	stack: Font_Stack_Hash,
	id: Glyph_ID,
	loc := #caller_location,
) -> (
	glyph: Glyph_Position,
	ok: bool,
) {
	font_positions, has_stack := mln_style.sorted_map_index(&positions.glyphs, stack)
	if !testing.expect(t, has_stack, "the font stack's positions", loc = loc) {
		return
	}
	position_, has_glyph := mln_style.sorted_map_index(font_positions, id)
	if !testing.expect(t, has_glyph, "the glyph's entry", loc = loc) {
		return
	}
	return position_^.?
}

// An image without stretches, whose making the test expects to succeed. Takes
// ownership of `source`.
shared_style_image :: proc(id: string, source: mln_style.Style_Image_Source, sdf: bool) -> ^mln_style.Style_Image {
	image_, err := mln_style.style_image_make(strings.clone(id), source, 1.0, sdf, {}, {}, nil, nil, nil)
	assert(err == nil, "an image")
	return support.arc_create(image_, mln_style.style_image_destroy)
}

// An image named `id`, each of whose revisions is another. A strong reference.
image :: proc(id: string, sdf: bool, size: mln_style.Size) -> ^mln_style.Style_Image {
	return shared_style_image(id, mln_style.bitmap_image_make(mln_style.Premultiplied, size), sdf)
}

image_16 :: proc(id: string) -> ^mln_style.Style_Image {
	return image(id, false, {16, 16})
}

// A 16×16 image named `id` whose pixel (x, y) is `[x, y, 0, 255]`.
gradient :: proc(id: string) -> ^mln_style.Style_Image {
	pixels := mln_style.bitmap_image_make(mln_style.Premultiplied, {16, 16})
	for &pixel_, i in slice.reinterpret([][4]u8, pixels.data[:]) {
		pixel_ = {u8(i % 16), u8(i / 16), 0, 255}
	}
	return shared_style_image(id, pixels, false)
}

// Free it with `mln_style.sorted_map_destroy`.
map_ :: proc(image_: ^mln_style.Style_Image) -> Image_Map {
	images := image_map_make()
	mln_style.sorted_map_insert(&images, strings.clone(image_.id), support.arc_clone(image_))
	return images
}

// `images`, each by its id. Takes ownership of them; free the map with
// `mln_style.sorted_map_destroy`.
image_map_of :: proc(images: ..^mln_style.Style_Image) -> Image_Map {
	by_id := image_map_make()
	for image_ in images {
		mln_style.sorted_map_insert(&by_id, strings.clone(image_.id), image_)
	}
	return by_id
}

// The glyph page of a tile that has `glyphs` alone. Free it with
// `glyph_page_destroy`.
@(private)
atlas_pack_glyphs :: proc(atlas: ^Dynamic_Texture_Atlas, glyphs: ^Glyph_Map) -> Glyph_Page {
	none: Image_Map
	color_glyphs := color_glyph_map_default()
	defer mln_style.sorted_map_destroy(&color_glyphs)
	glyph_page, image_page := dynamic_texture_atlas_pack_tile(atlas, glyphs, &color_glyphs, &none, &none)
	image_page_destroy(&image_page)
	return glyph_page
}

// The glyph `id` of its own colors, `size` pixels of `pixel_` that are
// `texture_scale` to a logical pixel. A strong reference.
color_glyph :: proc(id: Glyph_ID, size: mln_style.Size, texture_scale: f32, pixel_: [4]u8) -> ^Glyph {
	image_ := mln_style.bitmap_image_make(mln_style.Premultiplied, size)
	slice.fill(slice.reinterpret([][4]u8, image_.data[:]), pixel_)
	return support.arc_create(
		Glyph {
			id = id,
			bitmap = image_,
			metrics = {
				width = support.saturating_cast(u32, f32(size.width) / texture_scale),
				height = support.saturating_cast(u32, f32(size.height) / texture_scale),
				texture_scale = texture_scale,
				paint = GLYPH_PAINT_FIXED,
			},
		},
		glyph_destroy,
	)
}

// The font stack 0 with `glyphs`, each for the scale beside it. Takes ownership
// of them; free the map with `mln_style.sorted_map_destroy`.
color_glyph_map :: proc(scales: []u8, glyphs: []^Glyph) -> Color_Glyph_Map {
	font_glyphs := color_glyphs_default()
	for glyph_, i in glyphs {
		mln_style.sorted_map_insert(&font_glyphs, Color_Glyph_Key{glyph_.id, scales[i]}, glyph_)
	}
	by_stack := color_glyph_map_default()
	mln_style.sorted_map_insert(&by_stack, 0, font_glyphs)
	return by_stack
}

// The position of the color glyph `id` of the font stack 0 at `scale`, which
// the test expects an entry of.
color_position :: proc(
	t: ^testing.T,
	positions: ^Glyph_Positions,
	id: Glyph_ID,
	scale: u8,
	loc := #caller_location,
) -> (
	glyph: Glyph_Position,
	ok: bool,
) {
	font_positions, has_stack := mln_style.sorted_map_index(&positions.color, 0)
	if !testing.expect(t, has_stack, "the font stack's color positions", loc = loc) {
		return
	}
	position_, has_glyph := mln_style.sorted_map_index(font_positions, Color_Glyph_Key{id, scale})
	if !testing.expect(t, has_glyph, "the color glyph's entry", loc = loc) {
		return
	}
	return position_^.?
}

// An atlas, and the pages it packed, which keep their bins as the layouts
// that use them would.
Pages :: struct {
	atlas:  Dynamic_Texture_Atlas, // Owned.
	images: [dynamic]Image_Page, // Owned.
	glyphs: [dynamic]Glyph_Page, // Owned.
}

pages_make :: proc() -> Pages {
	return {
		atlas = dynamic_texture_atlas_default(),
		images = make([dynamic]Image_Page),
		glyphs = make([dynamic]Glyph_Page),
	}
}

// The atlas goes first, and the leases outlive it.
pages_destroy :: proc(self: ^Pages) {
	dynamic_texture_atlas_destroy(&self.atlas)
	support.destroy_list(&self.images, image_page_destroy)
	support.destroy_list(&self.glyphs, glyph_page_destroy)
	self^ = {}
}

// Borrowed: valid until the next pack.
pages_glyphs :: proc(self: ^Pages, glyphs: ^Glyph_Map) -> ^Glyph_Page {
	append(&self.glyphs, atlas_pack_glyphs(&self.atlas, glyphs))
	return &self.glyphs[len(self.glyphs) - 1]
}

// Borrowed: valid until the next pack.
pages_images :: proc(self: ^Pages, icons: ^Image_Map, patterns: ^Image_Map) -> ^Image_Page {
	append(&self.images, dynamic_texture_atlas_pack_images(&self.atlas, icons, patterns))
	return &self.images[len(self.images) - 1]
}

// Packs `image_` as `usage` alone; its bin's handle.
pages_image :: proc(self: ^Pages, image_: ^mln_style.Style_Image, usage: Image_Store_Image_Type) -> Texture_Handle {
	used := map_(image_)
	defer mln_style.sorted_map_destroy(&used)
	none: Image_Map
	icons, patterns := &used, &none
	if usage == .Pattern {
		icons, patterns = patterns, icons
	}
	return handle(pages_images(self, icons, patterns))
}

// Packs `image_` as `pages_image` does, and releases it. Takes ownership of
// `image_`.
pages_temporary_image :: proc(
	self: ^Pages,
	image_: ^mln_style.Style_Image,
	usage: Image_Store_Image_Type,
) -> Texture_Handle {
	defer support.arc_release(image_)
	return pages_image(self, image_, usage)
}

handle :: proc(page: ^Image_Page) -> Texture_Handle {
	return page.lease.texture_handles[0]
}

// The pixel (x, y) of `bytes_`, the pixels of a bin of `rect`'s size.
pixel :: proc(rect: Rect_U16, bytes_: []u8, x, y: int) -> [4]u8 {
	i := (y * int(rect.w) + x) * 4
	return {bytes_[i], bytes_[i + 1], bytes_[i + 2], bytes_[i + 3]}
}

// A revision of an image shares its bin wherever it is packed, as an icon
// or as a pattern. Every live revision has a bin of its own, though its
// pixels and size are another's, so that a tile still drawing an older
// layout draws the image it laid out with.
@(test)
draw__dynamic_texture_atlas__tests__each_live_image_revision_has_its_own_bin :: proc(t: ^testing.T) {
	testkit.begin(t)
	for usage in ([]Image_Store_Image_Type{.Icon, .Pattern}) {
		pages := pages_make()
		defer pages_destroy(&pages)
		original := image_16("image")
		defer support.arc_release(original)
		first := pages_image(&pages, original, usage)
		shared := pages_image(&pages, original, usage)
		testing.expectf(t, first.id == shared.id, "%v", usage)
		testing.expectf(t, first.rectangle == shared.rectangle, "%v", usage)

		sdf := pages_temporary_image(&pages, image("image", true, {16, 16}), usage)
		same_again := pages_temporary_image(&pages, image_16("image"), usage)
		testing.expectf(t, first.rectangle != sdf.rectangle, "%v", usage)
		testing.expectf(t, first.rectangle != same_again.rectangle, "%v", usage)
		testing.expectf(t, sdf.rectangle != same_again.rectangle, "%v", usage)

		ids := make(map[Dynamic_Texture_Bin_Id]struct{})
		defer delete(ids)
		for _ in 0 ..< 64 {
			bin := pages_temporary_image(&pages, image_16("image"), usage)
			ids[bin.id] = {}
		}
		testing.expectf(t, len(ids) == 64, "%v: %v", usage, len(ids))
	}
}

@(test)
draw__dynamic_texture_atlas__tests__an_image_used_as_icon_and_pattern_has_two_bins :: proc(t: ^testing.T) {
	testkit.begin(t)
	pages := pages_make()
	defer pages_destroy(&pages)
	image_ := image_16("image")
	defer support.arc_release(image_)
	icons := map_(image_)
	defer mln_style.sorted_map_destroy(&icons)
	patterns := map_(image_)
	defer mln_style.sorted_map_destroy(&patterns)
	handles := pages_images(&pages, &icons, &patterns).lease.texture_handles[:]
	if !testing.expect_value(t, len(handles), 2) {
		return
	}
	testing.expect(t, handles[0].rectangle != handles[1].rectangle)
}

@(test)
draw__dynamic_texture_atlas__tests__a_resized_image_of_the_same_area_gets_its_own_shape :: proc(t: ^testing.T) {
	testkit.begin(t)
	pages := pages_make()
	defer pages_destroy(&pages)
	tall := image("image", false, {10, 20})
	defer support.arc_release(tall)
	wide := image("image", false, {20, 10})
	defer support.arc_release(wide)
	none: Image_Map

	// The tall image's page still holds its bin while the wide one packs.
	tall_icons := map_(tall)
	defer mln_style.sorted_map_destroy(&tall_icons)
	pages_images(&pages, &tall_icons, &none)
	wide_icons := map_(wide)
	defer mln_style.sorted_map_destroy(&wide_icons)
	position_, ok := pages_images(&pages, &wide_icons, &none).icons["image"]
	testing.expect(t, ok, "the image's position")

	padding := 2 * IMAGE_POSITION_PADDING
	size := mln_style.style_image_size(wide)
	testing.expect_value(t, u32(position_.padded_rect.w - padding), size.width)
	testing.expect_value(t, u32(position_.padded_rect.h - padding), size.height)
}

// A pack that fits no page takes a new one, as large as it needs.
@(test)
draw__dynamic_texture_atlas__tests__a_pack_that_fits_no_page_takes_a_new_one_as_large_as_it_needs :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	pages := pages_make()
	defer pages_destroy(&pages)
	size := mln_style.Size{600, 600}
	none: Image_Map
	first_icons := image_map_of(image("first", false, size))
	defer mln_style.sorted_map_destroy(&first_icons)
	first := pages_images(&pages, &first_icons, &none).lease.page
	second_icons := image_map_of(image("second", false, size))
	defer mln_style.sorted_map_destroy(&second_icons)
	page := pages_images(&pages, &second_icons, &none)

	testing.expect(t, page.lease.page != first, "the first page holds the first image")
	padding := 2 * IMAGE_POSITION_PADDING
	position_, ok := page.icons["second"]
	testing.expect(t, ok, "the second image's position")
	rect := position_.padded_rect
	testing.expect_value(t, [2]u32{u32(rect.w - padding), u32(rect.h - padding)}, [2]u32{600, 600})
	testing.expect_value(t, dynamic_texture_atlas_page_count(&pages.atlas), 2)
}

// An image too large for the largest page gets no position, like a missing
// image, and the images packed with it still get theirs.
@(test)
draw__dynamic_texture_atlas__tests__an_image_larger_than_the_largest_page_is_left_out :: proc(t: ^testing.T) {
	testkit.begin(t)
	pages := pages_make()
	defer pages_destroy(&pages)
	padding := 2 * u32(PADDING)
	widest := MAX_SIDE - padding
	icons := image_map_of(
		image("widest", false, {widest, 1}),
		image("too wide", false, {widest + 1, 1}),
		image("far too wide", false, {70_000, 1}),
		image_16("small"),
	)
	defer mln_style.sorted_map_destroy(&icons)
	none: Image_Map
	page := pages_images(&pages, &icons, &none)
	packed := make([dynamic]string, context.temp_allocator)
	for id in page.icons {
		append(&packed, id)
	}
	slice.sort(packed[:])
	testing.expectf(t, slice.equal(packed[:], []string{"small", "widest"}), "%v", packed)
}

an_oversized_icon_leaves_the_rest_on_a_page_the_device_can_make :: proc(t: ^testing.T, limit: u32) {
	atlas := dynamic_texture_atlas_make(limit)
	defer dynamic_texture_atlas_destroy(&atlas)
	icons := image_map_of(
		image("fits", false, {limit - 2 * u32(PADDING), 8}),
		image("too tall with padding", false, {8, limit}),
	)
	defer mln_style.sorted_map_destroy(&icons)
	none: Image_Map
	page := dynamic_texture_atlas_pack_images(&atlas, &icons, &none)
	defer image_page_destroy(&page)
	testing.expect(t, "fits" in page.icons)
	testing.expect(t, "too tall with padding" not_in page.icons)
	expect_page_size(t, &atlas, page.lease.page, {limit, limit})
}

// Expects the page `page` to be of size `expected`.
expect_page_size :: proc(
	t: ^testing.T,
	atlas: ^Dynamic_Texture_Atlas,
	page: Page_Id,
	expected: mln_style.Size,
	loc := #caller_location,
) {
	size, ok := dynamic_texture_atlas_page_size(atlas, page)
	testing.expect(t, ok, "the page's size", loc = loc)
	testing.expect_value(t, size, expected, loc = loc)
}

@(test)
draw__dynamic_texture_atlas__tests__an_oversized_icon_leaves_the_rest_on_a_page_the_device_can_make__case_1_below_start_size :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	an_oversized_icon_leaves_the_rest_on_a_page_the_device_can_make(t, 256)
}

@(test)
draw__dynamic_texture_atlas__tests__an_oversized_icon_leaves_the_rest_on_a_page_the_device_can_make__case_2_between_powers_of_two :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	an_oversized_icon_leaves_the_rest_on_a_page_the_device_can_make(t, 768)
}

@(test)
draw__dynamic_texture_atlas__tests__a_layout_that_exceeds_the_device_limit_leaves_no_oversized_page :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	atlas := dynamic_texture_atlas_make(512)
	defer dynamic_texture_atlas_destroy(&atlas)
	icons := image_map_of(image("a", false, {300, 300}), image("b", false, {300, 300}))
	defer mln_style.sorted_map_destroy(&icons)
	none: Image_Map
	page := dynamic_texture_atlas_pack_images(&atlas, &icons, &none)
	defer image_page_destroy(&page)
	testing.expect_value(t, len(page.icons), 0)
	expect_page_size(t, &atlas, page.lease.page, DUMMY_SIZE)
	testing.expect_value(t, dynamic_texture_atlas_page_count(&atlas), 0)
}

// A revision is forgotten with its last lease, so packing it again packs
// and uploads it under a new bin.
@(test)
draw__dynamic_texture_atlas__tests__a_released_revision_is_packed_again_into_a_new_bin :: proc(t: ^testing.T) {
	testkit.begin(t)
	pages := pages_make()
	defer pages_destroy(&pages)
	// Keeps the page.
	pages_temporary_image(&pages, image_16("other"), .Icon)
	image_ := image_16("pattern")
	defer support.arc_release(image_)
	none: Image_Map
	patterns := map_(image_)
	defer mln_style.sorted_map_destroy(&patterns)
	released := dynamic_texture_atlas_pack_images(&pages.atlas, &none, &patterns)
	released_bin := handle(&released)
	released_id := released_bin.id
	image_page_destroy(&released)

	again := pages_image(&pages, image_, .Pattern)
	testing.expect(t, released_id != again.id)
}

@(test)
draw__dynamic_texture_atlas__tests__a_glyph_that_fits_no_page_resolves_as_missing :: proc(t: ^testing.T) {
	testkit.begin(t)
	atlas := dynamic_texture_atlas_make(8)
	defer dynamic_texture_atlas_destroy(&atlas)
	a := glyph('A')
	defer support.arc_release(a)
	glyphs := glyph_map({0}, {font(a)})
	defer mln_style.sorted_map_destroy(&glyphs)
	page := atlas_pack_glyphs(&atlas, &glyphs)
	defer glyph_page_destroy(&page)
	testing.expect(t, testkit.maybe(position(t, &page.positions, 0, a.id)) == nil)
	expect_page_size(t, &atlas, page.lease.page, DUMMY_SIZE)
}

// Two font stacks' glyphs get bins of their own, whatever their font
// stacks' hashes and code points, and share one for the same glyph.
@(test)
draw__dynamic_texture_atlas__tests__glyphs_share_a_bin_only_when_they_are_the_same_glyph :: proc(t: ^testing.T) {
	testkit.begin(t)
	pages := pages_make()
	defer pages_destroy(&pages)
	b := glyph('B')
	defer support.arc_release(b)
	a := glyph('A')
	defer support.arc_release(a)
	different := glyph_map({0, 4}, {font(b), font(a)})
	defer mln_style.sorted_map_destroy(&different)
	page := pages_glyphs(&pages, &different)
	handles := page.lease.texture_handles[:]
	if !testing.expect_value(t, len(handles), 2) {
		return
	}
	testing.expect(t, handles[0].rectangle != handles[1].rectangle)
	b_position, has_b := position(t, &page.positions, 0, b.id)
	testing.expect(t, has_b)
	a_position, has_a := position(t, &page.positions, 4, a.id)
	testing.expect(t, has_a)
	testing.expect(t, b_position.rect != a_position.rect)

	same := glyph_map({1, 2}, {font(a), font(a)})
	defer mln_style.sorted_map_destroy(&same)
	page = pages_glyphs(&pages, &same)
	handles = page.lease.texture_handles[:]
	if !testing.expect_value(t, len(handles), 2) {
		return
	}
	testing.expect_value(t, handles[0].id, handles[1].id)
}

// A glyph no font has stays missing, and one without a bitmap has its
// metrics and no bin.
@(test)
draw__dynamic_texture_atlas__tests__missing_and_blank_glyphs_take_no_bin :: proc(t: ^testing.T) {
	testkit.begin(t)
	pages := pages_make()
	defer pages_destroy(&pages)
	drawn := glyph('A')
	defer support.arc_release(drawn)
	space, has_space := glyph_id_from_char(' ')
	testing.expect(t, has_space)
	blank := support.arc_create(
		Glyph{id = space, bitmap = mln_style.bitmap_image_default(mln_style.Exclusive), metrics = {advance = 6}},
		glyph_destroy,
	)
	defer support.arc_release(blank)
	b, has_b := glyph_id_from_char('B')
	testing.expect(t, has_b)
	stack := font(drawn)
	mln_style.sorted_map_insert(&stack, blank.id, support.arc_clone(blank))
	mln_style.sorted_map_insert(&stack, b, nil)
	glyphs := glyph_map({1}, {stack})
	defer mln_style.sorted_map_destroy(&glyphs)
	page := pages_glyphs(&pages, &glyphs)

	testing.expect_value(t, len(page.lease.texture_handles), 1)
	testing.expect(t, testkit.maybe(position(t, &page.positions, 1, b)) == nil)
	blank_position, has_blank := position(t, &page.positions, 1, blank.id)
	testing.expect(t, has_blank)
	testing.expect_value(t, blank_position.rect.w, 0)
	testing.expect_value(t, blank_position.metrics.advance, 6)
	drawn_position, has_drawn := position(t, &page.positions, 1, drawn.id)
	testing.expect(t, has_drawn)
	testing.expect(t, drawn_position.rect.w != 0)
}

// Dropping the last lease on a page's bins frees them, and the page with
// them, the next time the atlas packs or uploads.
@(test)
draw__dynamic_texture_atlas__tests__dropped_leases_free_their_bins_and_empty_pages :: proc(t: ^testing.T) {
	testkit.begin(t)
	atlas := dynamic_texture_atlas_default()
	defer dynamic_texture_atlas_destroy(&atlas)
	icons := image_map_of(image_16("icon"))
	defer mln_style.sorted_map_destroy(&icons)
	none: Image_Map
	first := dynamic_texture_atlas_pack_images(&atlas, &icons, &none)
	second := dynamic_texture_atlas_pack_images(&atlas, &icons, &none)
	testing.expect_value(t, first.lease.page, second.lease.page)
	testing.expect_value(t, dynamic_texture_atlas_page_count(&atlas), 1)

	image_page_destroy(&first)
	dynamic_texture_atlas_free_released(&atlas)
	testing.expect(t, dynamic_texture_atlas_page_count(&atlas) == 1, "the second lease still holds the bin")
	image_page_destroy(&second)
	dynamic_texture_atlas_free_released(&atlas)
	testing.expect_value(t, dynamic_texture_atlas_page_count(&atlas), 0)

	// An empty pack takes the bin of a 1×1 page, which isn't packed into,
	// and goes with its last lease.
	empty := dynamic_texture_atlas_pack_images(&atlas, &none, &none)
	testing.expect_value(t, len(empty.lease.texture_handles), 1)
	second = dynamic_texture_atlas_pack_images(&atlas, &none, &none)
	testing.expect_value(t, second.lease.page, empty.lease.page)
	testing.expect_value(t, dynamic_texture_atlas_page_count(&atlas), 0)
	page := empty.lease.page
	image_page_destroy(&empty)
	image_page_destroy(&second)
	dynamic_texture_atlas_free_released(&atlas)
	again := dynamic_texture_atlas_pack_images(&atlas, &none, &none)
	defer image_page_destroy(&again)
	testing.expect(t, again.lease.page != page)
}

// A copy of what the page with id `page` has queued for the bin with id `id`.
// Free its pixels with `queued_pixels_destroy`.
queued_for :: proc(
	t: ^testing.T,
	pages: ^Pages,
	page: Page_Id,
	id: Dynamic_Texture_Bin_Id,
	loc := #caller_location,
) -> Dynamic_Texture_Image_To_Upload {
	uploads := dynamic_texture_atlas_queued_uploads(&pages.atlas, page)
	if !testing.expect(t, uploads != nil, "the page's uploads", loc = loc) {
		return {}
	}
	queued, ok := &uploads[id]
	if !testing.expect(t, ok, "the bin's upload", loc = loc) {
		return {}
	}
	return {queued.rect, queued_pixels_clone(&queued.pixels)}
}

// A same-size image update copies the new pixels into the bins of the
// revisions that layouts hold, with a pattern's wrapped edges; an update of
// another size or another image queues nothing.
@(test)
draw__dynamic_texture_atlas__tests__a_patched_pattern_is_queued_for_its_bin :: proc(t: ^testing.T) {
	testkit.begin(t)
	pages := pages_make()
	defer pages_destroy(&pages)
	tex_handle := pages_temporary_image(&pages, image_16("pattern"), .Pattern)
	page := pages.images[0].lease.page
	original := queued_for(t, &pages, page, tex_handle.id)
	defer queued_pixels_destroy(&original.pixels)

	patch :: proc(pages: ^Pages, image_: ^mln_style.Style_Image) {
		defer support.arc_release(image_)
		dynamic_texture_atlas_patch_image(&pages.atlas, image_)
	}
	patch(&pages, image("pattern", false, {8, 8}))
	patch(&pages, gradient("other"))
	unchanged := queued_for(t, &pages, page, tex_handle.id)
	defer queued_pixels_destroy(&unchanged.pixels)
	testing.expect_value(t, unchanged.rect, original.rect)
	testing.expect(t, queued_pixels_equal(&unchanged.pixels, &original.pixels))

	patch(&pages, gradient("pattern"))
	queued := queued_for(t, &pages, page, tex_handle.id)
	defer queued_pixels_destroy(&queued.pixels)
	rect := queued.rect
	data, is_bytes := queued.pixels.([dynamic]u8)
	if !testing.expect(t, is_bytes, "a patch queues the bin's pixels") {
		return
	}
	testing.expect_value(t, rect, tex_handle.rectangle)

	// The image starts two pixels in: one of padding, one of wrapped edge.
	testing.expect_value(t, pixel(rect, data[:], 2 + 3, 2 + 5), [4]u8{3, 5, 0, 255})
	testing.expect_value(t, pixel(rect, data[:], 1, 2 + 5), [4]u8{15, 5, 0, 255})
	testing.expect_value(t, pixel(rect, data[:], 2 + 3, 2 + 16), [4]u8{3, 0, 0, 255})
}

@(test)
draw__dynamic_texture_atlas__tests__pack_patterns_leases_single_page_and_releases_on_drop :: proc(t: ^testing.T) {
	testkit.begin(t)
	atlas := dynamic_texture_atlas_default()
	defer dynamic_texture_atlas_destroy(&atlas)
	_, packed := dynamic_texture_atlas_pack_patterns(&atlas, {})
	testing.expect(t, !packed)

	a := image_16("a")
	defer support.arc_release(a)
	b := image_16("b")
	defer support.arc_release(b)
	lease, fits := dynamic_texture_atlas_pack_patterns(&atlas, {a, b})
	testing.expect(t, fits, "patterns fit")
	testing.expect_value(t, dynamic_texture_atlas_page_count(&atlas), 1)
	testing.expect_value(t, lease.pixel_size, START_SIZE)
	testing.expect(t, pattern_lease_position(&lease, "a") != nil)
	testing.expect(t, pattern_lease_position(&lease, "b") != nil)

	// Duplicate IDs collapse onto one bin.
	same, duplicate_fits := dynamic_texture_atlas_pack_patterns(&atlas, {a, a})
	testing.expect(t, duplicate_fits, "duplicate fits")
	testing.expect_value(t, same.lease.page, lease.lease.page)
	testing.expect(t, pattern_lease_position(&same, "a") != nil)

	pattern_lease_destroy(&lease)
	pattern_lease_destroy(&same)
	dynamic_texture_atlas_free_released(&atlas)
	testing.expect_value(t, dynamic_texture_atlas_page_count(&atlas), 0)
}

// The frames of one image, `id`: `frame`. Takes ownership of `frame`; release
// it with `support.arc_release`.
frames_of :: proc(id: string, frame: Image_Frame) -> ^Shared_Image_Frames {
	frames := make(Image_Frames)
	frames[strings.clone(id)] = shared_image_frame_create(frame)
	return shared_image_frames_create(frames)
}

@(test)
draw__dynamic_texture_atlas__tests__dynamic_images_seed_new_bins_while_paused_and_only_patterns_invalidate_drapes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	pages := pages_make()
	defer pages_destroy(&pages)
	image_ := shared_style_image("live", {16, 16}, false)
	defer support.arc_release(image_)
	next :: proc() -> ^Shared_Image_Frames {
		live := gradient("live")
		defer support.arc_release(live)
		return frames_of("live", Image_Frame(mln_style.bitmap_image_clone(mln_style.style_image_pixels(live))))
	}
	icon := pages_image(&pages, image_, .Icon)
	frames := next()
	defer support.arc_release(frames)
	testing.expect(t, !dynamic_texture_atlas_set_frames(&pages.atlas, frames))
	pattern := pages_image(&pages, image_, .Pattern)
	page := pages.images[0].lease.page
	queued_pixel :: proc(
		t: ^testing.T,
		pages: ^Pages,
		page: Page_Id,
		handle_: ^Texture_Handle,
		x, y: int,
		loc := #caller_location,
	) -> [4]u8 {
		queued := queued_for(t, pages, page, handle_.id, loc)
		defer queued_pixels_destroy(&queued.pixels)
		bytes_, ok := queued.pixels.([dynamic]u8)
		if !testing.expect(t, ok, "the bin's pixels", loc = loc) {
			return {}
		}
		return pixel(queued.rect, bytes_[:], x, y)
	}
	testing.expect_value(t, queued_pixel(t, &pages, page, &icon, 5, 7), [4]u8{3, 5, 0, 255})
	testing.expect_value(t, queued_pixel(t, &pages, page, &icon, 1, 7), [4]u8{})
	testing.expect_value(t, queued_pixel(t, &pages, page, &pattern, 1, 7), [4]u8{15, 5, 0, 255})
	testing.expect_value(t, queued_pixel(t, &pages, page, &pattern, 5, 18), [4]u8{3, 0, 0, 255})
	testing.expect(t, !dynamic_texture_atlas_set_frames(&pages.atlas, frames))
	newer := next()
	defer support.arc_release(newer)
	testing.expect(t, dynamic_texture_atlas_set_frames(&pages.atlas, newer))
}

// The texel of the source that `copies` put at (x, y) of `rect`, if one does.
copied_from :: proc(copies: []mln_gfx.Texture_Copy, rect: Rect_U16, x, y: u16) -> Maybe([2]u32) {
	x_ := u32(rect.x + x)
	y_ := u32(rect.y + y)
	for copy_ in copies {
		if x_ < copy_.x || y_ < copy_.y {
			continue
		}
		dx := x_ - copy_.x
		dy := y_ - copy_.y
		source := copy_.source
		if dx < source.size.width && dy < source.size.height {
			return [2]u32{source.x + dx, source.y + dy}
		}
	}
	return nil
}

@(test)
draw__dynamic_texture_atlas__tests__a_gpu_region_updates_every_live_page_and_wraps_only_pattern_edges :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	Stub_Image :: struct {}

	atlas := dynamic_texture_atlas_make(512)
	defer dynamic_texture_atlas_destroy(&atlas)
	badge := shared_style_image("badge", {16, 16}, false)
	defer support.arc_release(badge)
	none: Image_Map
	pack :: proc(badge: ^mln_style.Style_Image, other: string) -> Image_Map {
		return image_map_of(support.arc_clone(badge), image(other, false, {490, 320}))
	}
	first := pack(badge, "first")
	defer mln_style.sorted_map_destroy(&first)
	a := dynamic_texture_atlas_pack_images(&atlas, &first, &none)
	defer image_page_destroy(&a)
	second := pack(badge, "second")
	defer mln_style.sorted_map_destroy(&second)
	b := dynamic_texture_atlas_pack_images(&atlas, &second, &none)
	defer image_page_destroy(&b)
	testing.expect(t, a.lease.page != b.lease.page)
	patterns := map_(badge)
	defer mln_style.sorted_map_destroy(&patterns)
	pattern := dynamic_texture_atlas_pack_images(&atlas, &none, &patterns)
	defer image_page_destroy(&pattern)

	publish :: proc() -> ^Shared_Image_Frames {
		region := mln_gfx.Texture_Region {
			x    = 9,
			y    = 13,
			size = {16, 16},
		}
		return frames_of(
			"badge",
			Image_Frame_Texture{source = mln_gfx.gpu_image_create(Stub_Image{}), region = region},
		)
	}
	old := publish()
	testing.expect(t, dynamic_texture_atlas_set_frames(&atlas, old))
	superseded := support.arc_downgrade(old.image_frames["badge"])
	defer support.weak_release(&superseded)
	support.arc_release(old)
	published := publish()
	testing.expect(t, dynamic_texture_atlas_set_frames(&atlas, published))
	support.arc_release(published)
	upgraded := support.weak_upgrade(superseded)
	testing.expect(t, upgraded == nil)
	support.arc_release(upgraded)
	for page in ([]^Image_Page{&a, &b, &pattern}) {
		bin := handle(page)
		copies: []mln_gfx.Texture_Copy
		for &candidate in atlas.pages {
			if candidate.id == page.lease.page {
				copies = dynamic_texture_queued_copies(&candidate.texture, bin.id)
				break
			}
		}
		testing.expect(t, copies != nil, "the bin's copies")
		rect := bin.rectangle
		expect_copied :: proc(
			t: ^testing.T,
			copies: []mln_gfx.Texture_Copy,
			rect: Rect_U16,
			at: [2]u16,
			expected: Maybe([2]u32),
			loc := #caller_location,
		) {
			testing.expect_value(t, copied_from(copies, rect, at.x, at.y), expected, loc = loc)
		}
		expect_copied(t, copies, rect, {2, 2}, [2]u32{9, 13})
		expect_copied(t, copies, rect, {17, 17}, [2]u32{24, 28})
		expect_copied(t, copies, rect, {0, 5}, nil)
		expect_copied(t, copies, rect, {1, 1}, nil)
		wraps := len(page.patterns) != 0
		wrapped :: proc(wraps: bool, texel: [2]u32) -> Maybe([2]u32) {
			if !wraps {
				return nil
			}
			return texel
		}
		expect_copied(t, copies, rect, {1, 5}, wrapped(wraps, {24, 16}))
		expect_copied(t, copies, rect, {18, 5}, wrapped(wraps, {9, 16}))
		expect_copied(t, copies, rect, {5, 1}, wrapped(wraps, {12, 28}))
		expect_copied(t, copies, rect, {5, 18}, wrapped(wraps, {12, 13}))
	}
}

// Color glyphs pack onto the tile's RGBA image page alongside icons while
// monochrome SDF glyphs stay on the alpha page, and a retained lease keeps or
// drops color-glyph bins of the RGBA page.
@(test)
draw__dynamic_texture_atlas__tests__color_glyphs_pack_onto_the_rgba_image_page_and_retain_independently :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	atlas := dynamic_texture_atlas_default()
	defer dynamic_texture_atlas_destroy(&atlas)
	alpha_id, color_id := Glyph_ID {
			code = 'a',
		}, Glyph_ID {
			code = 'b',
		}
	alpha_glyph := glyph('a')
	defer support.arc_release(alpha_glyph)
	glyphs := glyph_map({0}, {font(alpha_glyph)})
	defer mln_style.sorted_map_destroy(&glyphs)
	color_glyphs := color_glyph_map(
		{2, 4},
		{
			color_glyph(color_id, {12, 12}, 2.0, {255, 0, 0, 255}),
			color_glyph(color_id, {24, 24}, 4.0, {0, 0, 255, 255}),
		},
	)
	defer mln_style.sorted_map_destroy(&color_glyphs)
	icon := image("pin", false, {10, 10})
	defer support.arc_release(icon)
	icons := map_(icon)
	defer mln_style.sorted_map_destroy(&icons)
	patterns: Image_Map

	glyph_page, image_page := dynamic_texture_atlas_pack_tile(&atlas, &glyphs, &color_glyphs, &icons, &patterns)
	testing.expect(t, glyph_page.lease.page != image_page.lease.page)
	testing.expect_value(t, len(glyph_page.lease.texture_handles), 1)
	// The icon and both scales share the RGBA page.
	testing.expect_value(t, len(image_page.lease.texture_handles), 3)
	alpha, has_alpha := position(t, &glyph_page.positions, 0, alpha_id)
	testing.expect(t, has_alpha && alpha.rect.w == 10 && !glyph_paint_is_color(alpha.metrics.paint))
	twice, _ := color_position(t, &glyph_page.positions, color_id, 2)
	fourfold, _ := color_position(t, &glyph_page.positions, color_id, 4)
	testing.expect_value(t, twice.rect.w, 14)
	testing.expect_value(t, fourfold.rect.w, 26)
	testing.expect(t, twice.rect != fourfold.rect)

	// Retaining only one color scale drops the icon and the other scale.
	kept := dynamic_texture_atlas_retain(&atlas, &image_page.lease, proc(bin: ^Bin_Use, used: Bin_Use_Glyph) -> bool {
		return bin^ == Bin_Use(used)
	}, Bin_Use_Glyph{0, color_id, 4})
	testing.expect_value(t, len(kept.texture_handles), 1)
	image_page_destroy(&image_page)
	dynamic_texture_atlas_free_released(&atlas)
	testing.expect(t, dynamic_texture_atlas_page_count(&atlas) >= 1)
	atlas_lease_destroy(&kept)
	glyph_page_destroy(&glyph_page)
	dynamic_texture_atlas_free_released(&atlas)
	testing.expect_value(t, dynamic_texture_atlas_page_count(&atlas), 0)
}

@(test)
draw__dynamic_texture_atlas__tests__oversized_color_glyph_records_explicit_missing_position :: proc(t: ^testing.T) {
	testkit.begin(t)
	atlas := dynamic_texture_atlas_default()
	defer dynamic_texture_atlas_destroy(&atlas)
	color_id := Glyph_ID {
		code = 'x',
	}
	color_glyphs := color_glyph_map({2}, {color_glyph(color_id, {atlas.max_side + 1, 4}, 1.0, {255, 0, 0, 255})})
	defer mln_style.sorted_map_destroy(&color_glyphs)
	glyphs := glyph_map_default()
	none: Image_Map

	glyph_page, image_page := dynamic_texture_atlas_pack_tile(&atlas, &glyphs, &color_glyphs, &none, &none)
	defer glyph_page_destroy(&glyph_page)
	defer image_page_destroy(&image_page)
	testing.expect(t, testkit.maybe(color_position(t, &glyph_page.positions, color_id, 2)) == nil)
	stack := glyph_positions_for_stack(&glyph_page.positions, 0)
	testing.expect(t, stack_glyphs_has_glyph(stack, color_id, 2))
	testing.expect(t, testkit.maybe(stack_glyphs_lookup(stack, color_id, 2)) == nil)
	testing.expect(t, !glyph_page.overflowed, "an individually oversized glyph never fits even alone")
}

@(test)
draw__dynamic_texture_atlas__tests__collective_rgba_overflow_sets_overflowed_flag_and_shrunk_set_succeeds :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	atlas := dynamic_texture_atlas_make(16)
	defer dynamic_texture_atlas_destroy(&atlas)
	a, b := Glyph_ID {
			code = 'a',
		}, Glyph_ID {
			code = 'b',
		}
	// With their padding 14×14: one fits a page of 16×16, two don't.
	both := color_glyph_map(
		{1, 1},
		{color_glyph(a, {12, 12}, 1.0, {255, 0, 0, 255}), color_glyph(b, {12, 12}, 1.0, {255, 0, 0, 255})},
	)
	defer mln_style.sorted_map_destroy(&both)
	pin := image("pin", false, {8, 8})
	defer support.arc_release(pin)
	icons := map_(pin)
	defer mln_style.sorted_map_destroy(&icons)
	glyphs := glyph_map_default()
	none: Image_Map

	overflow_page, image_page := dynamic_texture_atlas_pack_tile(&atlas, &glyphs, &both, &icons, &none)
	defer glyph_page_destroy(&overflow_page)
	defer image_page_destroy(&image_page)
	testing.expect(t, "pin" in image_page.icons)
	testing.expect(t, overflow_page.overflowed)
	testing.expect(t, testkit.maybe(color_position(t, &overflow_page.positions, a, 1)) == nil)

	// A set of the first glyph alone fits, without the miss of the overflow.
	single := color_glyph_map({1}, {color_glyph(a, {12, 12}, 1.0, {255, 0, 0, 255})})
	defer mln_style.sorted_map_destroy(&single)
	shrunk_page, shrunk_images := dynamic_texture_atlas_pack_tile(&atlas, &glyphs, &single, &none, &none)
	defer glyph_page_destroy(&shrunk_page)
	defer image_page_destroy(&shrunk_images)
	testing.expect(t, !shrunk_page.overflowed)
	stack := glyph_positions_for_stack(&shrunk_page.positions, 0)
	testing.expect(t, testkit.maybe(stack_glyphs_lookup(stack, a, 1)) != nil)
}

@(test)
draw__dynamic_texture_atlas__tests__legacy_shaper_color_glyph_in_monochrome_map_packs_onto_rgba_page :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	atlas := dynamic_texture_atlas_default()
	defer dynamic_texture_atlas_destroy(&atlas)
	color_id := Glyph_ID {
		code = 'c',
	}
	font_glyphs := glyphs_default()
	mln_style.sorted_map_insert(&font_glyphs, color_id, color_glyph(color_id, {8, 8}, 1.0, {0, 255, 0, 255}))
	glyphs := glyph_map({0}, {font_glyphs})
	defer mln_style.sorted_map_destroy(&glyphs)
	color_glyphs := color_glyph_map_default()
	none: Image_Map

	glyph_page, image_page := dynamic_texture_atlas_pack_tile(&atlas, &glyphs, &color_glyphs, &none, &none)
	defer glyph_page_destroy(&glyph_page)
	defer image_page_destroy(&image_page)
	testing.expect(t, !glyph_page.overflowed)
	testing.expect_value(t, len(image_page.lease.texture_handles), 1)
	stack := glyph_positions_for_stack(&glyph_page.positions, 0)
	position_, placed := stack_glyphs_lookup(stack, color_id, DEFAULT_COLOR_SCALE)
	testing.expect(t, placed && glyph_paint_is_color(position_.metrics.paint))
	testing.expect_value(t, position_.rect.w, 10)
	testing.expect_value(t, position_.rect.h, 10)

	kept := dynamic_texture_atlas_retain(&atlas, &image_page.lease, proc(bin: ^Bin_Use, used: Bin_Use_Glyph) -> bool {
		return bin^ == Bin_Use(used)
	}, Bin_Use_Glyph{0, color_id, 0})
	defer atlas_lease_destroy(&kept)
	testing.expect_value(t, len(kept.texture_handles), 1)
}

// A lease destroyed before the atlas goes, whose handles the atlas never
// receives, and leases of each kind destroyed after it, whose handles nobody
// receives. Nothing leaks, and a second destroy does nothing.
@(test)
port__draw__dynamic_texture_atlas__leases_drop_before_and_after_their_atlas :: proc(t: ^testing.T) {
	testkit.begin(t)
	atlas := dynamic_texture_atlas_default()
	a := glyph('A')
	defer support.arc_release(a)
	glyphs := glyph_map({1}, {font(a)})
	defer mln_style.sorted_map_destroy(&glyphs)
	image_ := image_16("image")
	defer support.arc_release(image_)
	images := map_(image_)
	defer mln_style.sorted_map_destroy(&images)

	never_received := dynamic_texture_atlas_pack_images(&atlas, &images, &images)
	image_page_destroy(&never_received)

	glyph_page := atlas_pack_glyphs(&atlas, &glyphs)
	image_page := dynamic_texture_atlas_pack_images(&atlas, &images, &images)
	pattern_lease, fits := dynamic_texture_atlas_pack_patterns(&atlas, {image_})
	testing.expect(t, fits)
	never_received = dynamic_texture_atlas_pack_images(&atlas, &images, &images)
	image_page_destroy(&never_received)
	dynamic_texture_atlas_destroy(&atlas)
	dynamic_texture_atlas_destroy(&atlas)
	// The atlas gave up its references with its bins.
	testing.expect_value(t, support.arc_strong_count(a), 2)
	testing.expect_value(t, support.arc_strong_count(image_), 2)

	for _ in 0 ..< 2 {
		glyph_page_destroy(&glyph_page)
		image_page_destroy(&image_page)
		pattern_lease_destroy(&pattern_lease)
	}
}

// A lease that `dynamic_texture_atlas_retain` cuts down to some of another's
// bins holds those by itself once the other goes, and frees them with its own
// drop.
@(test)
port__draw__dynamic_texture_atlas__a_retained_lease_holds_the_bins_it_keeps :: proc(t: ^testing.T) {
	testkit.begin(t)
	atlas := dynamic_texture_atlas_default()
	defer dynamic_texture_atlas_destroy(&atlas)
	icons := image_map_of(image_16("kept"), image_16("left"))
	defer mln_style.sorted_map_destroy(&icons)
	none: Image_Map
	page := dynamic_texture_atlas_pack_images(&atlas, &icons, &none)
	testing.expect_value(t, len(page.lease.texture_handles), 2)

	expected := Bin_Use(Bin_Use_Image{"kept", .Icon})
	kept := dynamic_texture_atlas_retain(&atlas, &page.lease, bin_use_equal, &expected)
	testing.expect_value(t, kept.page, page.lease.page)
	handles := kept.texture_handles[:]
	if testing.expect_value(t, len(handles), 1) {
		position_, ok := page.icons["kept"]
		testing.expect(t, ok)
		testing.expect_value(t, handles[0].rectangle.x + 1, position_.padded_rect.x)
	}

	image_page_destroy(&page)
	dynamic_texture_atlas_free_released(&atlas)
	testing.expect(t, dynamic_texture_atlas_page_count(&atlas) == 1, "the retained lease holds the page")
	atlas_lease_destroy(&kept)
	dynamic_texture_atlas_free_released(&atlas)
	testing.expect_value(t, dynamic_texture_atlas_page_count(&atlas), 0)
}

// What a worker hears of the images it asked for as another kind than they
// were packed as, or that don't fit, in the order of their ids.
@(test)
port__draw__dynamic_texture_atlas__images_without_a_position_are_missing :: proc(t: ^testing.T) {
	testkit.begin(t)
	atlas := dynamic_texture_atlas_make(64)
	defer dynamic_texture_atlas_destroy(&atlas)
	icons := image_map_of(image_16("icon"), image("wide", false, {64, 1}))
	defer mln_style.sorted_map_destroy(&icons)
	patterns := image_map_of(image_16("pattern"))
	defer mln_style.sorted_map_destroy(&patterns)
	page := dynamic_texture_atlas_pack_images(&atlas, &icons, &patterns)
	defer image_page_destroy(&page)
	requested := make(Image_Dependencies)
	defer delete(requested)
	requested["wide"] = image_request(.Icon)
	requested["icon"] = image_request(.Icon)
	requested["pattern"] = image_request(.Icon)
	missing := image_page_missing(&page, &requested)
	defer mln_style.sorted_set_destroy(&missing)
	testing.expect(t, slice.equal(mln_style.sorted_set_iter(&missing), []string{"pattern", "wide"}))

	requested["icon"] = image_request(.Pattern)
	requested["pattern"] = image_request(.Pattern)
	other := image_page_missing(&page, &requested)
	defer mln_style.sorted_set_destroy(&other)
	testing.expect(t, slice.equal(mln_style.sorted_set_iter(&other), []string{"icon", "wide"}))
}

// A page that a pack didn't fit on keeps nothing of it: it goes with the lease
// of the pack before.
@(test)
port__draw__dynamic_texture_atlas__a_pack_that_fits_no_page_gives_back_what_it_reserved :: proc(t: ^testing.T) {
	testkit.begin(t)
	atlas := dynamic_texture_atlas_make(512)
	defer dynamic_texture_atlas_destroy(&atlas)
	badge := image_16("badge")
	defer support.arc_release(badge)
	none: Image_Map
	first_icons := image_map_of(support.arc_clone(badge), image("first", false, {490, 320}))
	defer mln_style.sorted_map_destroy(&first_icons)
	second_icons := image_map_of(support.arc_clone(badge), image_16("new"), image("second", false, {490, 320}))
	defer mln_style.sorted_map_destroy(&second_icons)
	first := dynamic_texture_atlas_pack_images(&atlas, &first_icons, &none)
	second := dynamic_texture_atlas_pack_images(&atlas, &second_icons, &none)
	defer image_page_destroy(&second)
	testing.expect(t, first.lease.page != second.lease.page)
	testing.expect_value(t, dynamic_texture_atlas_page_count(&atlas), 2)
	image_page_destroy(&first)
	dynamic_texture_atlas_free_released(&atlas)
	testing.expect_value(t, dynamic_texture_atlas_page_count(&atlas), 1)
	// An atlas forgets a revision with its bin: here, the map and the bin on
	// the second page hold the badge besides the test and the first map.
	testing.expect_value(t, support.arc_strong_count(badge), 4)
}

// A dynamic image without a frame of its size starts clear, and an update of one
// clears its bins; a frame of another size queues nothing.
@(test)
port__draw__dynamic_texture_atlas__dynamic_images_without_a_frame_are_clear :: proc(t: ^testing.T) {
	testkit.begin(t)
	pages := pages_make()
	defer pages_destroy(&pages)
	small := frames_of("live", Image_Frame(mln_style.bitmap_image_make(mln_style.Premultiplied, {8, 8})))
	defer support.arc_release(small)
	testing.expect(t, !dynamic_texture_atlas_set_frames(&pages.atlas, small))
	live := shared_style_image("live", {16, 16}, false)
	defer support.arc_release(live)
	bin := pages_image(&pages, live, .Pattern)
	page := pages.images[0].lease.page
	expect_clear :: proc(
		t: ^testing.T,
		pages: ^Pages,
		page: Page_Id,
		id: Dynamic_Texture_Bin_Id,
		loc := #caller_location,
	) {
		queued := queued_for(t, pages, page, id, loc)
		defer queued_pixels_destroy(&queued.pixels)
		clear_ := Queued_Pixels(Queued_Pixels_Transparent{padding = 2})
		testing.expect(t, queued_pixels_equal(&queued.pixels, &clear_), loc = loc)
	}
	expect_clear(t, &pages, page, bin.id)

	fitting := gradient("live")
	defer support.arc_release(fitting)
	frames := frames_of("live", Image_Frame(mln_style.bitmap_image_clone(mln_style.style_image_pixels(fitting))))
	testing.expect(t, dynamic_texture_atlas_set_frames(&pages.atlas, frames))
	testing.expect_value(t, support.arc_strong_count(frames), 2)
	queued := queued_for(t, &pages, page, bin.id)
	defer queued_pixels_destroy(&queued.pixels)
	_, is_bytes := queued.pixels.([dynamic]u8)
	testing.expect(t, is_bytes)

	testing.expect(t, !dynamic_texture_atlas_set_frames(&pages.atlas, small))
	testing.expect_value(t, support.arc_strong_count(frames), 1)
	support.arc_release(frames)
	dynamic_texture_atlas_patch_image(&pages.atlas, live)
	expect_clear(t, &pages, page, bin.id)
	dynamic_texture_atlas_clear_frames(&pages.atlas)
	testing.expect_value(t, support.arc_strong_count(small), 1)
}

// Every bin's glyph is queued once, inside the padding that the positions leave
// out.
@(test)
port__draw__dynamic_texture_atlas__glyphs_are_queued_inside_their_padding :: proc(t: ^testing.T) {
	testkit.begin(t)
	pages := pages_make()
	defer pages_destroy(&pages)
	a := glyph('A')
	defer support.arc_release(a)
	glyphs := glyph_map({1, 2}, {font(a), font(a)})
	defer mln_style.sorted_map_destroy(&glyphs)
	page := pages_glyphs(&pages, &glyphs)
	uploads := dynamic_texture_atlas_queued_uploads(&pages.atlas, page.lease.page)
	if !testing.expect(t, uploads != nil) || !testing.expect_value(t, len(uploads), 1) {
		return
	}
	bin := page.lease.texture_handles[0]
	queued, ok := &uploads[bin.id]
	testing.expect(t, ok)
	expected := Queued_Pixels(Queued_Pixels_Glyph{glyph = a, padding = 2})
	testing.expect(t, queued_pixels_equal(&queued.pixels, &expected))
	rect := bin.rectangle
	testing.expect_value(t, queued.rect, rect)
	testing.expect_value(t, [2]u16{rect.w, rect.h}, [2]u16{12, 12})
	position_, has_position := position(t, &page.positions, 2, a.id)
	testing.expect(t, has_position)
	testing.expect_value(t, position_.rect, Rect_U16{x = rect.x + 1, y = rect.y + 1, w = 10, h = 10})
	testing.expect_value(t, position_.metrics, glyph_metrics_layout(&a.metrics))
	// The test, the two fonts, the bin and its queued pixels.
	testing.expect_value(t, support.arc_strong_count(a), 5)
}

// A pattern's bin has a texel of the opposite edge on each side, and an icon's
// none; the corners and the border stay clear.
@(test)
port__draw__dynamic_texture_atlas__a_pattern_wraps_its_four_edges :: proc(t: ^testing.T) {
	testkit.begin(t)
	pages := pages_make()
	defer pages_destroy(&pages)
	// 3×2 texels, whose texel (x, y) is 1 + 3y + x.
	pixels := mln_style.bitmap_image_make(mln_style.Premultiplied, {3, 2})
	for &texel, i in slice.reinterpret([][4]u8, pixels.data[:]) {
		texel = u8(i + 1)
	}
	image_ := shared_style_image("image", pixels, false)
	defer support.arc_release(image_)
	expect_texels :: proc(
		t: ^testing.T,
		pages: ^Pages,
		bin: Texture_Handle,
		expected: [6][7]u8,
		loc := #caller_location,
	) {
		page := pages.images[0].lease.page
		queued := queued_for(t, pages, page, bin.id, loc)
		defer queued_pixels_destroy(&queued.pixels)
		testing.expect_value(t, [2]u16{queued.rect.w, queued.rect.h}, [2]u16{7, 6}, loc = loc)
		bytes_, ok := queued.pixels.([dynamic]u8)
		testing.expect(t, ok, loc = loc)
		for row, y in expected {
			for texel, x in row {
				testing.expectf(t, pixel(queued.rect, bytes_[:], x, y) == texel, "(%v, %v)", x, y, loc = loc)
			}
		}
	}
	icon := pages_image(&pages, image_, .Icon)
	expect_texels(t, &pages, icon, {{}, {}, {0, 0, 1, 2, 3, 0, 0}, {0, 0, 4, 5, 6, 0, 0}, {}, {}})
	pattern := pages_image(&pages, image_, .Pattern)
	expect_texels(
		t,
		&pages,
		pattern,
		{{}, {0, 0, 4, 5, 6, 0, 0}, {0, 3, 1, 2, 3, 1, 0}, {0, 6, 4, 5, 6, 4, 0}, {0, 0, 1, 2, 3, 0, 0}, {}},
	)
}

// A new bin of a dynamic image whose frame is a texture starts clear and gets
// the frame's copy, whatever the frame's pixels were before; a frame that another
// snapshot shares isn't queued again.
@(test)
port__draw__dynamic_texture_atlas__a_new_bin_copies_the_frame_of_its_image :: proc(t: ^testing.T) {
	testkit.begin(t)
	Stub_Image :: struct {}
	pages := pages_make()
	defer pages_destroy(&pages)
	region := mln_gfx.Texture_Region {
		x    = 9,
		y    = 13,
		size = {16, 16},
	}
	frames := frames_of("live", Image_Frame_Texture{source = mln_gfx.gpu_image_create(Stub_Image{}), region = region})
	defer support.arc_release(frames)
	testing.expect(t, !dynamic_texture_atlas_set_frames(&pages.atlas, frames))
	live := shared_style_image("live", {16, 16}, false)
	defer support.arc_release(live)
	page_id: Page_Id
	copies_of :: proc(pages: ^Pages, page: Page_Id, id: Dynamic_Texture_Bin_Id) -> int {
		for &page_ in pages.atlas.pages {
			if page_.id == page {
				return len(dynamic_texture_queued_copies(&page_.texture, id))
			}
		}
		return 0
	}
	bins: [2]Dynamic_Texture_Bin_Id
	for usage, i in ([2]Image_Store_Image_Type{.Icon, .Pattern}) {
		bin := pages_image(&pages, live, usage)
		bins[i] = bin.id
		page_id = pages.images[i].lease.page
		queued := queued_for(t, &pages, page_id, bins[i])
		defer queued_pixels_destroy(&queued.pixels)
		clear_ := Queued_Pixels(Queued_Pixels_Transparent{padding = 2})
		testing.expect(t, queued_pixels_equal(&queued.pixels, &clear_))
		testing.expect_value(t, copies_of(&pages, page_id, bins[i]), 1 if usage == .Icon else 5)
	}

	dynamic_texture_atlas_clear_frames(&pages.atlas)
	testing.expect_value(t, copies_of(&pages, page_id, bins[0]), 0)
	testing.expect_value(t, copies_of(&pages, page_id, bins[1]), 0)
	testing.expect_value(t, support.arc_strong_count(frames), 1)
	testing.expect_value(t, support.arc_strong_count(frames.image_frames["live"]), 1)

	testing.expect(t, dynamic_texture_atlas_set_frames(&pages.atlas, frames))
	same := make(Image_Frames)
	same[strings.clone("live")] = support.arc_clone(frames.image_frames["live"])
	snapshot := shared_image_frames_create(same)
	defer support.arc_release(snapshot)
	testing.expect(t, !dynamic_texture_atlas_set_frames(&pages.atlas, snapshot))
}

// The atlas forgets glyphs and images with their last lease, so that they are
// packed and uploaded again, and an update of another size changes no bin.
@(test)
port__draw__dynamic_texture_atlas__released_revisions_are_forgotten :: proc(t: ^testing.T) {
	testkit.begin(t)
	pages := pages_make()
	defer pages_destroy(&pages)
	kept := glyph('K')
	defer support.arc_release(kept)
	a := glyph('A')
	defer support.arc_release(a)
	kept_glyphs := glyph_map({0}, {font(kept)})
	defer mln_style.sorted_map_destroy(&kept_glyphs)
	pages_glyphs(&pages, &kept_glyphs)
	glyphs := glyph_map({0}, {font(a)})
	defer mln_style.sorted_map_destroy(&glyphs)
	released := atlas_pack_glyphs(&pages.atlas, &glyphs)
	id := released.lease.texture_handles[0].id
	glyph_page_destroy(&released)
	dynamic_texture_atlas_free_released(&pages.atlas)
	testing.expect_value(t, support.arc_strong_count(a), 2)
	again := pages_glyphs(&pages, &glyphs)
	testing.expect(t, again.lease.texture_handles[0].id != id)
	// The test, the font, the new bin and its queued pixels.
	testing.expect_value(t, support.arc_strong_count(a), 4)

	pages_temporary_image(&pages, image_16("image"), .Pattern)
	icons := image_map_of(image_16("image"))
	defer mln_style.sorted_map_destroy(&icons)
	none: Image_Map
	icon := dynamic_texture_atlas_pack_images(&pages.atlas, &icons, &none)
	testing.expect_value(t, len(pages.atlas.bins_by_name["image"]), 2)
	image_page_destroy(&icon)
	dynamic_texture_atlas_free_released(&pages.atlas)
	testing.expect_value(t, len(pages.atlas.bins_by_name["image"]), 1)
	testing.expect_value(t, len(pages.atlas.image_allocations), 1)
	testing.expect_value(t, len(pages.atlas.image_allocation_keys), 1)

	pixels := mln_style.bitmap_image_make(mln_style.Premultiplied, {8, 8})
	slice.fill(pixels.data[:], 255)
	smaller := shared_style_image("image", pixels, false)
	defer support.arc_release(smaller)
	dynamic_texture_atlas_patch_image(&pages.atlas, smaller)
	bin := handle(&pages.images[0])
	queued := queued_for(t, &pages, pages.images[0].lease.page, bin.id)
	defer queued_pixels_destroy(&queued.pixels)
	bytes_, ok := queued.pixels.([dynamic]u8)
	testing.expect(t, ok && slice.all_of(bytes_[:], 0))
}

when HAS_METAL {
	// A frame that is a part of a texture on the GPU replaces an icon's texels, and a
	// pattern's with the row or column of the opposite edge around them, and nothing
	// else of their bins.
	@(test)
	draw__dynamic_texture_atlas__tests__gpu_sub_rect_frames_copy_icons_and_wrapped_patterns_into_the_atlas :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		device, device_err := mln_mtl.device_make(nil)
		if !testkit.require_metal(t, device_err == nil || !testkit.device_missing(device_err.message)) do return
		if device_err != nil {
			testing.fail_now(t, device_err.message)
		}
		defer mln_mtl.device_destroy(&device)
		support.autorelease_scope()
		gpu := mln_mtl.metal_gpu_make(&device)
		defer mln_mtl.metal_gpu_destroy(&gpu)
		context_ := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
		defer draw_context_destroy(&context_)
		defer draw_context_tear_down(&context_, &gpu.gpu)

		icon := shared_style_image("badge", mln_style.Size{8, 8}, false)
		defer support.arc_release(icon)
		pattern := shared_style_image("tile", mln_style.Size{8, 8}, false)
		defer support.arc_release(pattern)
		icons, patterns := map_(icon), map_(pattern)
		defer mln_style.sorted_map_destroy(&icons)
		defer mln_style.sorted_map_destroy(&patterns)
		atlas := dynamic_texture_atlas_make(64)
		defer dynamic_texture_atlas_destroy(&atlas)
		page := dynamic_texture_atlas_pack_images(&atlas, &icons, &patterns)
		defer image_page_destroy(&page)
		icon_at := corner(page.lease.texture_handles[0])
		pattern_at := corner(page.lease.texture_handles[1])

		// The icon from the top left of the sheet and the pattern from its bottom right,
		// then from a second sheet in place of the first.
		for quads in ([2][4]u8{{0, 1, 2, 3}, {2, 3, 0, 1}}) {
			sheet := make_sheet(t, &gpu, quads)
			frames := make(Image_Frames)
			frames[strings.clone("badge")] = shared_image_frame_create(
				Image_Frame_Texture{source = support.arc_clone(sheet), region = {x = 0, y = 0, size = {8, 8}}},
			)
			frames[strings.clone("tile")] = shared_image_frame_create(
				Image_Frame_Texture{source = sheet, region = {x = 8, y = 8, size = {8, 8}}},
			)
			published := shared_image_frames_create(frames)
			testing.expect(t, dynamic_texture_atlas_set_frames(&atlas, published))
			support.arc_release(published)
			dynamic_texture_atlas_upload(&atlas, &gpu.gpu, &context_)
			testing.expect(t, !resources_device_failed(&context_.device))
			texture := draw_context_gpu_texture(&context_, dynamic_texture_atlas_page_texture(&atlas, page.lease.page))
			if texture == nil {
				testing.fail_now(t, "the page has no texture")
			}
			pixels, size := read_page(t, &gpu, texture.id)

			expect_texels(t, pixels, size, icon_at, quads[0])
			expect_texel(t, pixels, size, icon_at + {1, 5}, {})
			expect_texel(t, pixels, size, icon_at + {10, 5}, {})

			expect_texels(t, pixels, size, pattern_at, quads[3])
			expect_texel(t, pixels, size, pattern_at + {1, 2}, quad_texel(quads[3], 7, 0))
			expect_texel(t, pixels, size, pattern_at + {10, 2}, quad_texel(quads[3], 0, 0))
			expect_texel(t, pixels, size, pattern_at + {2, 1}, quad_texel(quads[3], 0, 7))
			expect_texel(t, pixels, size, pattern_at + {2, 10}, quad_texel(quads[3], 0, 0))
			expect_texel(t, pixels, size, pattern_at + {1, 1}, {})
			expect_texel(t, pixels, size, pattern_at + {0, 5}, {})
		}
		dynamic_texture_atlas_clear_frames(&atlas)
	}

	corner :: proc(bin: Texture_Handle) -> [2]int {
		return {int(bin.rectangle.x), int(bin.rectangle.y)}
	}

	// The texel (x, y) of an 8 by 8 quadrant: each has its own color.
	quad_texel :: proc(quad: u8, x, y: int) -> [4]u8 {
		return {quad * 50 + 20, u8(x) * 24 + 10, u8(y) * 24 + 10, 255}
	}

	// A texture of 16 by 16 texels: a quadrant for each of `quads`. A strong reference.
	make_sheet :: proc(
		t: ^testing.T,
		gpu: ^mln_mtl.Metal_Gpu,
		quads: [4]u8,
		loc := #caller_location,
	) -> ^mln_gfx.Gpu_Image {
		pixels: [16 * 16][4]u8
		for &texel, i in pixels {
			x, y := i % 16, i / 16
			texel = quad_texel(quads[y / 8 * 2 + x / 8], x % 8, y % 8)
		}
		desc := mln_gfx.Texture_Desc {
			label = "sheet",
			size = {16, 16},
			format = .Rgba8_Unorm,
			usage = {sampled = true, copy_src = true},
			sample_count = 1,
		}
		id, create_err := mln_gfx.gpu_create_texture(&gpu.gpu, &desc)
		testing.expectf(t, create_err == nil, "%v", create_err, loc = loc)
		region := mln_gfx.texture_region_whole(desc.size)
		write_err := mln_gfx.gpu_write_texture(&gpu.gpu, id, region, slice.to_bytes(pixels[:]))
		testing.expectf(t, write_err == nil, "%v", write_err, loc = loc)
		// The image is read by commands that follow those which write it.
		flush_err := mln_gfx.gpu_flush(&gpu.gpu, .Until_Done)
		testing.expectf(t, flush_err == nil, "%v", flush_err, loc = loc)
		image_, image_err := mln_mtl.metal_image_make(mln_gfx.slot_map_get(&gpu.textures, id).texture)
		testing.expectf(t, image_err == nil, "%v", image_err, loc = loc)
		return mln_gfx.gpu_image_create(image_, mln_mtl.metal_image_destroy)
	}

	// The texels of the texture of `id`, row by row, in temp memory.
	read_page :: proc(
		t: ^testing.T,
		gpu: ^mln_mtl.Metal_Gpu,
		id: mln_gfx.Texture_Id,
		loc := #caller_location,
	) -> (
		pixels: [][4]u8,
		size: mln_gfx.Size,
	) {
		texture := mln_gfx.slot_map_get(&gpu.textures, id)
		// The renderer doesn't read an atlas back, so it has no such usage.
		texture.copy_src = true
		size = {u32(texture.texture->width()), u32(texture.texture->height())}
		read, read_err := mln_gfx.gpu_read_texture(&gpu.gpu, id, mln_gfx.texture_region_whole(size))
		testing.expectf(t, read_err == nil, "%v", read_err, loc = loc)
		taken, take_err := mln_gfx.gpu_take_readback(&gpu.gpu, read, .Until_Done, context.temp_allocator)
		testing.expectf(t, take_err == nil, "%v", take_err, loc = loc)
		bytes_, ok := taken.?
		if !ok {
			testing.fail_now(t, "no readback", loc = loc)
		}
		return slice.reinterpret([][4]u8, bytes_[:]), size
	}

	expect_texel :: proc(
		t: ^testing.T,
		pixels: [][4]u8,
		size: mln_gfx.Size,
		at: [2]int,
		expected: [4]u8,
		loc := #caller_location,
	) {
		testing.expectf(t, pixels[at.y * int(size.width) + at.x] == expected, "the texel %v", at, loc = loc)
	}

	// Expects the texels of the bin at `at`, within its padding, to be those of `quad`.
	expect_texels :: proc(
		t: ^testing.T,
		pixels: [][4]u8,
		size: mln_gfx.Size,
		at: [2]int,
		quad: u8,
		loc := #caller_location,
	) {
		for y in 0 ..< 8 {
			for x in 0 ..< 8 {
				expect_texel(t, pixels, size, at + {2 + x, 2 + y}, quad_texel(quad, x, y), loc)
			}
		}
	}
}

// An upload makes the textures of the pages, those of a layout with nothing on
// its page included, but for the pages whose leases dropped since.
@(test)
port__draw__dynamic_texture_atlas__an_upload_makes_every_live_page :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	context_ := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
	defer draw_context_destroy(&context_)
	atlas := dynamic_texture_atlas_make(512)
	defer dynamic_texture_atlas_destroy(&atlas)
	none: Image_Map
	icons := image_map_of(image_16("icon"))
	defer mln_style.sorted_map_destroy(&icons)
	empty := dynamic_texture_atlas_pack_images(&atlas, &none, &none)
	defer image_page_destroy(&empty)
	second := dynamic_texture_atlas_pack_images(&atlas, &none, &none)
	defer image_page_destroy(&second)
	testing.expect_value(t, len(second.lease.texture_handles), 1)
	page := dynamic_texture_atlas_pack_images(&atlas, &icons, &none)
	defer image_page_destroy(&page)
	a := glyph('A')
	defer support.arc_release(a)
	glyphs := glyph_map({0}, {font(a)})
	defer mln_style.sorted_map_destroy(&glyphs)
	dropped := atlas_pack_glyphs(&atlas, &glyphs)
	testing.expect_value(t, dynamic_texture_atlas_page_count(&atlas), 2)
	glyph_page_destroy(&dropped)

	testing.expect(t, dynamic_texture_atlas_page_texture(&atlas, page.lease.page) == nil)
	dynamic_texture_atlas_upload(&atlas, &gpu.gpu, &context_)
	testing.expect(t, !resources_device_failed(&context_.device))
	testing.expect_value(t, dynamic_texture_atlas_page_count(&atlas), 1)
	testing.expect(t, dynamic_texture_atlas_page_texture(&atlas, page.lease.page) != nil)
	testing.expect(t, dynamic_texture_atlas_page_texture(&atlas, empty.lease.page) != nil)
	testing.expect(t, dynamic_texture_atlas_page_texture(&atlas, 0) == nil)
	// The icon's 20×20 texels and the texel of the empty layouts' page.
	testing.expect_value(t, context_.device.stats.texture_update_bytes, 20 * 20 * 4 + 4)
}

// Whether both are the same glyph or image.
@(require_results)
bin_use_equal :: proc(a, b: ^Bin_Use) -> bool {
	return a^ == b^
}
