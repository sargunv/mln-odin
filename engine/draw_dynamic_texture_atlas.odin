package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:strings"

import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// The atlas of the glyphs and images the tiles' layouts draw, owned by the
// render thread. A tile's dependencies are packed into one glyph page and one
// image page; the tile holds `Atlas_Lease`s on the bins it was given until
// its layout goes, and dropping a lease queues its bins for the atlas to free
// the next time it packs or uploads.

@(private = "file")
EXTRA_PADDING :: u16(1)
@(private)
PADDING :: IMAGE_POSITION_PADDING + EXTRA_PADDING
@(private)
START_SIZE :: mln_style.Size {
	width  = 512,
	height = 512,
}
// The largest power of two that a bin's 16-bit coordinates can cover.
@(private)
MAX_SIDE :: u32(32_768)
@(private)
DUMMY_SIZE :: mln_style.Size {
	width  = 1,
	height = 1,
}
// The bin of a 1×1 page: the first of its page (`DYNAMIC_TEXTURE_BIN_ID_FIRST`).
@(private = "file")
DUMMY_BIN :: Dynamic_Texture_Bin_Id(1)

// The size of `image`'s bin, with the padding around it.
@(private = "file")
padded_size :: proc(image: ^mln_style.Style_Image) -> mln_style.Size {
	padding := 2 * u32(PADDING)
	size := mln_style.style_image_size(image)
	return {intrinsics.saturating_add(size.width, padding), intrinsics.saturating_add(size.height, padding)}
}

// The size of `glyph`'s bin, with the padding around it.
@(private = "file")
glyph_padded_size :: proc(glyph: ^Glyph) -> mln_style.Size {
	padding := 2 * u32(PADDING)
	size := glyph_bitmap_size(&glyph.bitmap)
	return {intrinsics.saturating_add(size.width, padding), intrinsics.saturating_add(size.height, padding)}
}

@(private = "file")
rect_without_extra_padding :: proc(rect: Rect_U16) -> Rect_U16 {
	return {
		x = rect.x + EXTRA_PADDING,
		y = rect.y + EXTRA_PADDING,
		w = rect.w - 2 * EXTRA_PADDING,
		h = rect.h - 2 * EXTRA_PADDING,
	}
}

// `image` placed in a bin of `bin`'s size. A pattern also gets a pixel of
// its opposite edge on each side, so that it tiles without seams. Returns
// memory from `allocator`; free it with `mln_style.bitmap_image_destroy`.
@(private = "file")
padded_image :: proc(
	image: ^mln_style.Premultiplied_Image,
	bin: Rect_U16,
	kind: Image_Store_Image_Type,
	allocator := context.allocator,
) -> mln_style.Premultiplied_Image {
	// Its pixels start as zeros.
	padded := mln_style.bitmap_image_make(mln_style.Premultiplied, {u32(bin.w), u32(bin.h)}, allocator)
	x := u32(PADDING)
	y := u32(PADDING)
	_ = mln_style.bitmap_image_copy(image, &padded, {0, 0}, {x, y}, image.size)

	if kind == .Pattern {
		w := image.size.width
		h := image.size.height
		_ = mln_style.bitmap_image_copy(image, &padded, {0, h - 1}, {x, y - 1}, {w, 1}) // T
		_ = mln_style.bitmap_image_copy(image, &padded, {0, 0}, {x, y + h}, {w, 1}) // B
		_ = mln_style.bitmap_image_copy(image, &padded, {w - 1, 0}, {x - 1, y}, {1, h}) // L
		_ = mln_style.bitmap_image_copy(image, &padded, {0, 0}, {x + w, y}, {1, h}) // R
	}
	return padded
}

// Queues `frame` for the bin with id `id`: its pixels, or a GPU copy, for which
// the queue takes a reference of its own.
@(private = "file")
queue_frame :: proc(
	texture: ^Dynamic_Texture,
	id: Dynamic_Texture_Bin_Id,
	bin: Rect_U16,
	kind: Image_Store_Image_Type,
	frame: ^Shared_Image_Frame,
) {
	switch &image in frame.image_frame {
	case mln_style.Premultiplied_Image:
		dynamic_texture_queue_upload(
			texture,
			id,
			bin,
			padded_image(&image, bin, kind, texture.contents_allocator).data,
		)
	case Image_Frame_Texture:
		dynamic_texture_queue_frame(texture, id, bin, frame, PADDING, kind == .Pattern)
	}
}

// The picture that the renderer has of a sprite, for its bins in the atlas and its
// standalone texture. Free it with `sprite_frame_destroy`.
@(private)
Sprite_Frame :: union #no_nil {
	mln_style.Premultiplied_Image, // Owned.
	Target, // Owned.
}

@(private)
sprite_frame_destroy :: proc(self: ^Sprite_Frame) {
	switch &picture in self {
	case mln_style.Premultiplied_Image:
		mln_style.bitmap_image_destroy(&picture)
	case Target:
		target_destroy(&picture)
	}
	self^ = {}
}

// A bin of a page, and what its image is used as.
@(private = "file")
Sprite_Bin :: struct {
	rect: Rect_U16,
	kind: Image_Store_Image_Type,
}

// Writes the picture to the whole of `texture`, outside a pass.
@(private)
sprite_frame_write_texture :: proc(
	self: ^Sprite_Frame,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	texture: ^Texture,
) -> mln_gfx.Gpu_Error {
	switch &picture in self {
	case mln_style.Premultiplied_Image:
		return draw_context_upload_texture_data(context_, gpu, texture, picture.data[:], texture_size(picture.size))
	case Target:
		source, region := target_region(&picture, context_) or_return
		return copy_target(context_, gpu, texture, source, {{source = region}})
	}
	return nil
}

// Writes the picture to `bins` of a page's `texture`, outside a pass.
@(private = "file")
sprite_frame_write_bins :: proc(
	self: ^Sprite_Frame,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	texture: ^Texture,
	bins: []Sprite_Bin,
) -> mln_gfx.Gpu_Error {
	switch &picture in self {
	case mln_style.Premultiplied_Image:
		for bin in bins {
			padded := padded_image(&picture, bin.rect, bin.kind, context.temp_allocator)
			draw_context_upload_texture_region(
				context_,
				gpu,
				texture,
				padded.data[:],
				texture_size(padded.size),
				u32(bin.rect.x),
				u32(bin.rect.y),
			) or_return
		}
	case Target:
		source, region := target_region(&picture, context_) or_return
		copies := make([dynamic]mln_gfx.Texture_Copy, context.temp_allocator)
		for bin in bins {
			append_copies(&copies, bin.rect, region, PADDING, bin.kind == .Pattern)
		}
		return copy_target(context_, gpu, texture, source, copies[:])
	}
	return nil
}

// The backend's texture of `target` and the whole of it.
@(private = "file")
target_region :: proc(
	target: ^Target,
	context_: ^Draw_Context,
) -> (
	source: mln_gfx.Texture_Id,
	region: mln_gfx.Texture_Region,
	err: mln_gfx.Gpu_Error,
) {
	texture := draw_context_texture(context_, &target.texture)
	if texture == nil || texture.texture == nil {
		return {}, {}, mln_gfx.Gpu_Error_Unknown_Id("sprite target")
	}
	return texture.texture.id, mln_gfx.texture_region_whole(texture.size), nil
}

@(private = "file")
copy_target :: proc(
	context_: ^Draw_Context,
	gpu: ^mln_gfx.Gpu,
	texture: ^Texture,
	source: mln_gfx.Texture_Id,
	copies: []mln_gfx.Texture_Copy,
) -> mln_gfx.Gpu_Error {
	destination := draw_context_gpu_texture(context_, texture)
	if destination == nil {
		return mln_gfx.Gpu_Error_Unknown_Id("sprite destination")
	}
	return mln_gfx.gpu_copy_texture(gpu, destination.id, source, copies)
}

// A page of the atlas, as the atlas numbers it. Never reused within an
// atlas.
@(private)
Page_Id :: u64

// Bins a lease gives back: the page's id and the handles.
@(private = "file")
Release :: struct {
	page_id: Page_Id,
	handles: [dynamic]Texture_Handle, // Owned.
}

@(private = "file")
release_destroy :: proc(self: ^Release) {
	delete(self.handles)
	self^ = {}
}

// What a lease's bin is for, so that a lease can be cut down to some of
// its bins.
//
// Free one with `bin_use_destroy`.
@(private)
Bin_Use :: union #no_nil {
	Bin_Use_Glyph,
	Bin_Use_Image,
	Bin_Use_Dummy,
}

// A glyph of a font stack. Alpha and RGBA pages can both hold one, at any
// scale.
@(private)
Bin_Use_Glyph :: struct {
	// The font stack's hash.
	font_stack: Font_Stack_Hash,
	glyph_id:   Glyph_ID,
	// 0 for a glyph that isn't asked for at a scale.
	scale:      u8,
}

// An image, as an icon or a pattern.
@(private)
Bin_Use_Image :: struct {
	image_id:   string, // Owned.
	image_type: Image_Store_Image_Type,
}

// The bin of a 1×1 page, for a layout with nothing on its page.
@(private)
Bin_Use_Dummy :: struct {}

// Copies an image's id. Returns memory from `allocator`; free it with
// `bin_use_destroy`.
@(private, require_results)
bin_use_clone :: proc(self: ^Bin_Use, allocator := context.allocator) -> Bin_Use {
	switch use in self {
	case Bin_Use_Glyph:
		return use
	case Bin_Use_Image:
		return Bin_Use_Image{strings.clone(use.image_id, allocator), use.image_type}
	case Bin_Use_Dummy:
		return use
	}
	return {}
}

// Frees an image's id, which came from `allocator`.
@(private)
bin_use_destroy :: proc(self: ^Bin_Use, allocator := context.allocator) {
	if image, ok := self.(Bin_Use_Image); ok {
		delete(image.image_id, allocator)
	}
	self^ = {}
}

// A hold on bins of one atlas page, for a layout that draws from them.
// Destroying it (`atlas_lease_destroy`) gives the bins back; the atlas frees
// them the next time it packs or uploads. It may outlive its atlas.
@(private)
Atlas_Lease :: struct {
	page:            Page_Id,
	texture_handles: [dynamic]Texture_Handle, // Owned.
	// What each of `texture_handles` is for. The image ids come from the
	// list's allocator.
	uses:            [dynamic]Bin_Use, // Owned.
	releases:        support.Sender(Release), // Owned.
}

// Gives the lease's bins, if any, back to the atlas, and frees the rest.
@(private)
atlas_lease_destroy :: proc(self: ^Atlas_Lease) {
	if len(self.texture_handles) != 0 {
		texture_handles := self.texture_handles
		self.texture_handles = {}
		// The atlas may be gone, and its bins with it.
		support.sender_send(self.releases, Release{self.page, texture_handles})
	}
	delete(self.texture_handles)
	support.destroy_list(&self.uses, bin_use_destroy, self.uses.allocator)
	support.sender_destroy(&self.releases)
	self^ = {}
}

// Where a tile's glyphs are, on one page. Free it with `glyph_page_destroy`.
@(private)
Glyph_Page :: struct {
	positions:  Glyph_Positions, // Owned.
	lease:      Atlas_Lease, // Owned.
	// Whether the tile's alpha or RGBA glyphs and images together fit no page.
	// The glyphs then answered as missing may fit for a layout that needs fewer.
	overflowed: bool,
}

// Frees the positions and gives the lease's bins back.
@(private)
glyph_page_destroy :: proc(self: ^Glyph_Page) {
	glyph_positions_destroy(&self.positions)
	atlas_lease_destroy(&self.lease)
}

// Where a tile's icons and patterns are, on one page. Free it with
// `image_page_destroy`.
@(private)
Image_Page :: struct {
	icons:    Image_Positions, // Owned.
	patterns: Image_Positions, // Owned.
	lease:    Atlas_Lease, // Owned.
}

// Frees the positions and gives the lease's bins back.
@(private)
image_page_destroy :: proc(self: ^Image_Page) {
	image_positions_destroy(&self.icons)
	image_positions_destroy(&self.patterns)
	atlas_lease_destroy(&self.lease)
}

// The images of `requested` without a position. The worker needs an answer
// even for images that exist but don't fit.
//
// Returns memory from `allocator`; free it with `mln_style.sorted_set_destroy`,
// which frees the ids too: the set owns them, from its own allocator.
@(private, require_results)
image_page_missing :: proc(
	self: ^Image_Page,
	requested: ^Image_Dependencies,
	allocator := context.allocator,
) -> mln_style.Sorted_Set(string) {
	missing := mln_style.sorted_set_make(string, proc(id: ^string) {delete(id^)}, nil, allocator)
	for id, want in requested {
		if want.icon && id not_in self.icons || want.pattern && id not_in self.patterns {
			mln_style.sorted_set_insert(&missing, strings.clone(id, allocator))
		}
	}
	return missing
}

// A hold on pattern images packed onto a single RGBA atlas page.
//
// Destroying the lease (`pattern_lease_destroy`) returns its bins to the atlas
// on the next pack or upload.
Pattern_Lease :: struct {
	positions:  Image_Positions, // Owned.
	pixel_size: mln_style.Size,
	lease:      Atlas_Lease, // Owned.
}

// Frees the positions and gives the lease's bins back.
pattern_lease_destroy :: proc(self: ^Pattern_Lease) {
	image_positions_destroy(&self.positions)
	atlas_lease_destroy(&self.lease)
	self^ = {}
}

// The packed position of pattern `id`, or nil if it wasn't packed onto this
// page. Borrowed: valid while the lease is.
@(require_results)
pattern_lease_position :: proc(self: ^Pattern_Lease, id: string) -> ^Image_Position {
	position, ok := &self.positions[id]
	return position if ok else nil
}

// Identifies an image's allocation: (page, image revision, usage).
@(private = "file")
Image_Allocation_Key :: struct {
	page:  Page_Id,
	// The revision's address, an identity that is only compared: no other
	// image can take it, as the key's `Image_Allocation` keeps the image alive.
	image: ^mln_style.Style_Image, // Borrowed: valid while the key's allocation is.
	kind:  Image_Store_Image_Type,
}

@(private = "file")
Image_Allocation :: struct {
	// Keeps the revision alive so its address can't be reused by another
	// image while the bin exists, and gives a same-size update its id and
	// size.
	image:  ^mln_style.Style_Image, // Strong.
	// Whether the bin has a frame of the sprite that `image` is.
	seeded: bool,
	bin_id: Dynamic_Texture_Bin_Id,
}

@(private = "file")
image_allocation_destroy :: proc(self: ^Image_Allocation) {
	support.arc_release(self.image)
	self^ = {}
}

// Identifies a glyph's allocation: (page, glyph). The font stacks that hold
// the same immutable glyph, which has the same pixels, share its allocation.
@(private = "file")
Glyph_Allocation_Key :: struct {
	page:  Page_Id,
	// The glyph's address, an identity that is only compared: no other glyph
	// can take it, as the key's `Glyph_Allocation` keeps the glyph alive.
	glyph: ^Glyph, // Borrowed: valid while the key's allocation is.
}

@(private = "file")
Glyph_Allocation :: struct {
	// Keeps the glyph alive so its address can't be reused by another glyph
	// while the bin exists.
	_glyph: ^Glyph, // Strong.
	bin_id: Dynamic_Texture_Bin_Id,
}

@(private = "file")
glyph_allocation_destroy :: proc(self: ^Glyph_Allocation) {
	support.arc_release(self._glyph)
	self^ = {}
}

@(private = "file")
Bin_Key :: struct {
	page:   Page_Id,
	bin_id: Dynamic_Texture_Bin_Id,
}

@(private = "file")
Page :: struct {
	id:      Page_Id,
	texture: Dynamic_Texture, // Owned.
}

@(private = "file")
page_destroy :: proc(self: ^Page) {
	dynamic_texture_destroy(&self.texture)
	self^ = {}
}

// The page with id `id`, or nil. Borrowed: valid until the list changes.
@(private = "file")
page_by_id :: proc(pages: []Page, id: Page_Id) -> ^Page {
	index, found := page_index(pages, id)
	return &pages[index] if found else nil
}

@(private = "file", require_results)
page_index :: proc(pages: []Page, id: Page_Id) -> (index: int, found: bool) {
	for &page, i in pages {
		if page.id == id {
			return i, true
		}
	}
	return 0, false
}

// Destroys the pages without bins, and keeps the order of the others.
@(private = "file")
destroy_empty_pages :: proc(pages: ^[dynamic]Page) {
	kept := 0
	for &page in pages {
		if dynamic_texture_is_empty(&page.texture) {
			page_destroy(&page)
			continue
		}
		pages[kept] = page
		kept += 1
	}
	resize(pages, kept)
}

// The pages of the glyphs and images that layouts draw, with their bins
// shared and refcounted by glyph or image revision. Make it with
// `dynamic_texture_atlas_make`; free it with `dynamic_texture_atlas_destroy`.
@(private)
Dynamic_Texture_Atlas :: struct {
	max_side:              u32,
	pages:                 [dynamic]Page, // Owned.
	// A 1×1 page for each pixel type, for layouts with nothing on a page,
	// while one of them holds it.
	dummies:               [dynamic]Page, // Owned.
	next_page:             Page_Id,
	frames:                ^Shared_Image_Frames, // Strong, never nil.
	image_allocations:     map[Image_Allocation_Key]Image_Allocation, // Owned.
	// The bins of an image on all pages. Frame updates need only visit
	// the images that changed, even in a style with a large sprite.
	bins_by_name:          map[string][dynamic]Image_Allocation_Key, // Owned, with its keys.
	image_allocation_keys: map[Bin_Key]Image_Allocation_Key, // Owned.
	glyph_allocations:     map[Glyph_Allocation_Key]Glyph_Allocation, // Owned.
	glyph_allocation_keys: map[Bin_Key]Glyph_Allocation_Key, // Owned.
	releases:              support.Sender(Release), // Owned.
	released:              support.Receiver(Release), // Owned.
	// What the pages, the maps and the channel are from.
	allocator:             runtime.Allocator,
}

// An atlas whose pages are as large as a bin's coordinates can cover. Returns
// memory from `allocator`; free it with `dynamic_texture_atlas_destroy`.
@(private, require_results)
dynamic_texture_atlas_default :: proc(allocator := context.allocator) -> Dynamic_Texture_Atlas {
	return dynamic_texture_atlas_make(MAX_SIDE, allocator)
}

// An atlas without pages, on a device whose textures' sides are at most
// `max_texture_size`. Returns memory from `allocator`; free it with
// `dynamic_texture_atlas_destroy`.
@(private, require_results)
dynamic_texture_atlas_make :: proc(max_texture_size: u32, allocator := context.allocator) -> Dynamic_Texture_Atlas {
	releases, released := support.channel_make(Release, release_destroy, allocator)
	return {
		max_side = clamp(max_texture_size, 1, MAX_SIDE),
		pages = make([dynamic]Page, allocator),
		dummies = make([dynamic]Page, allocator),
		frames = shared_image_frames_create(make(Image_Frames, allocator), allocator),
		image_allocations = make(map[Image_Allocation_Key]Image_Allocation, allocator),
		bins_by_name = make(map[string][dynamic]Image_Allocation_Key, allocator),
		image_allocation_keys = make(map[Bin_Key]Image_Allocation_Key, allocator),
		glyph_allocations = make(map[Glyph_Allocation_Key]Glyph_Allocation, allocator),
		glyph_allocation_keys = make(map[Bin_Key]Glyph_Allocation_Key, allocator),
		releases = releases,
		released = released,
		allocator = allocator,
	}
}

// Frees the pages, whatever leases still hold their bins. A lease destroyed
// later sends its handles to nobody.
@(private)
dynamic_texture_atlas_destroy :: proc(self: ^Dynamic_Texture_Atlas) {
	support.destroy_list(&self.pages, page_destroy)
	support.destroy_list(&self.dummies, page_destroy)
	support.arc_release(self.frames)
	for _, &allocation in self.image_allocations {
		image_allocation_destroy(&allocation)
	}
	delete(self.image_allocations)
	for id, bins in self.bins_by_name {
		delete(id, self.allocator)
		delete(bins)
	}
	delete(self.bins_by_name)
	delete(self.image_allocation_keys)
	for _, &allocation in self.glyph_allocations {
		glyph_allocation_destroy(&allocation)
	}
	delete(self.glyph_allocations)
	delete(self.glyph_allocation_keys)
	support.sender_destroy(&self.releases)
	support.receiver_destroy(&self.released)
	self^ = {}
}

// The page with id `id`, one of the 1×1 pages included, or nil. Borrowed: valid
// until the atlas changes.
@(private = "file")
dynamic_texture_atlas_any_page :: proc(self: ^Dynamic_Texture_Atlas, id: Page_Id) -> ^Page {
	if page := page_by_id(self.pages[:], id); page != nil {
		return page
	}
	return page_by_id(self.dummies[:], id)
}

// A lease on `texture_handles` of `page`, each for the use beside it in `uses`.
// Takes ownership of both lists.
@(private = "file")
dynamic_texture_atlas_lease :: proc(
	self: ^Dynamic_Texture_Atlas,
	page: ^Page,
	texture_handles: [dynamic]Texture_Handle,
	uses: [dynamic]Bin_Use,
) -> Atlas_Lease {
	assert(len(texture_handles) == len(uses))
	return {
		page = page.id,
		texture_handles = texture_handles,
		uses = uses,
		releases = support.sender_clone(self.releases),
	}
}

// A lease on the bins of `lease` that `keep` keeps, on the same page.
// `lease` keeps its own. Returns memory from `allocator`; free it with
// `atlas_lease_destroy`.
@(private, require_results)
dynamic_texture_atlas_retain :: proc(
	self: ^Dynamic_Texture_Atlas,
	lease: ^Atlas_Lease,
	keep: proc(bin_use: ^Bin_Use, data: $D) -> bool,
	data: D,
	allocator := context.allocator,
) -> Atlas_Lease {
	texture_handles := make([dynamic]Texture_Handle, allocator)
	uses := make([dynamic]Bin_Use, allocator)
	if page := dynamic_texture_atlas_any_page(self, lease.page); page != nil {
		for &held, i in lease.texture_handles {
			bin_use := &lease.uses[i]
			if !keep(bin_use, data) {
				continue
			}
			// `lease` holds the bin, so its id still names it.
			rect := &held.rectangle
			size := mln_style.Size{u32(rect.w), u32(rect.h)}
			if handle, ok := dynamic_texture_reserve_size(&page.texture, size, held.id); ok {
				append(&texture_handles, handle)
				append(&uses, bin_use_clone(bin_use, allocator))
			}
		}
	}
	return {
		page = lease.page,
		texture_handles = texture_handles,
		uses = uses,
		releases = support.sender_clone(self.releases),
	}
}

// A lease on the bin of the 1×1 page of `pixel_type`. Returns memory from
// `allocator`; free it with `atlas_lease_destroy`.
@(private = "file")
dynamic_texture_atlas_dummy_lease :: proc(
	self: ^Dynamic_Texture_Atlas,
	pixel_type: mln_gfx.Texture_Pixel_Type,
	allocator := context.allocator,
) -> Atlas_Lease {
	index := len(self.dummies)
	for &page, i in self.dummies {
		if page.texture.pixel_format == pixel_type {
			index = i
			break
		}
	}
	if index == len(self.dummies) {
		id := dynamic_texture_atlas_new_page_id(self)
		append(&self.dummies, Page{id = id, texture = dynamic_texture_make(DUMMY_SIZE, pixel_type, self.allocator)})
	}
	page := &self.dummies[index]
	reserved: Texture_Handle
	ok: bool
	if dynamic_texture_is_empty(&page.texture) {
		bytes_ := int(DUMMY_SIZE.width) * (1 if pixel_type == .Alpha else 4)
		reserved, ok = dynamic_texture_add_image(
			&page.texture,
			make([dynamic]u8, bytes_, self.allocator),
			DUMMY_SIZE,
			0,
		)
	} else {
		reserved, ok = dynamic_texture_reserve_size(&page.texture, DUMMY_SIZE, DUMMY_BIN)
	}
	texture_handles := make([dynamic]Texture_Handle, allocator)
	uses := make([dynamic]Bin_Use, allocator)
	if ok {
		append(&texture_handles, reserved)
		append(&uses, Bin_Use_Dummy{})
	}
	return dynamic_texture_atlas_lease(self, page, texture_handles, uses)
}

@(private = "file")
dynamic_texture_atlas_new_page_id :: proc(self: ^Dynamic_Texture_Atlas) -> Page_Id {
	self.next_page += 1
	return self.next_page
}

// A glyph of a layout, and what it is asked for as.
@(private = "file")
Tile_Glyph :: struct {
	stack: Font_Stack_Hash,
	id:    Glyph_ID,
	// 0 for a glyph that isn't asked for at a scale.
	scale: u8,
	glyph: ^Glyph, // Borrowed: valid while the packed `Glyph_Map` or `Color_Glyph_Map` is.
}

@(private = "file", require_results)
tile_glyph_bin :: proc(self: Tile_Glyph) -> Bin_Use {
	return Bin_Use_Glyph{self.stack, self.id, self.scale}
}

// Answers the glyph in `positions`: at `rect`, or as missing for nil.
@(private = "file")
tile_glyph_place :: proc(self: Tile_Glyph, positions: ^Glyph_Positions, rect: Maybe(Rect_U16)) {
	position: Maybe(Glyph_Position)
	if placed, ok := rect.?; ok {
		position = Glyph_Position {
			rect    = placed,
			metrics = glyph_metrics_layout(&self.glyph.metrics),
		}
	}
	if self.scale == 0 {
		monochrome_glyph_positions_insert(&positions.glyphs, self.stack, self.id, position)
		return
	}
	stack, held := mln_style.sorted_map_get(&positions.color, self.stack)
	if !held {
		stack = mln_style.entry_or_insert(
			mln_style.sorted_map_entry(&positions.color, self.stack),
			color_glyph_positions_stack_default(positions.color.allocator),
		)
	}
	mln_style.sorted_map_insert(stack, Color_Glyph_Key{self.id, self.scale}, position)
}

@(private = "file")
monochrome_glyph_positions_insert :: proc(
	self: ^Monochrome_Glyph_Positions,
	font_stack: Font_Stack_Hash,
	id: Glyph_ID,
	position: Maybe(Glyph_Position),
) {
	stack, held := mln_style.sorted_map_get(self, font_stack)
	if !held {
		stack = mln_style.entry_or_insert(
			mln_style.sorted_map_entry(self, font_stack),
			glyph_positions_stack_default(self.allocator),
		)
	}
	mln_style.sorted_map_insert(stack, id, position)
}

// Packs monochrome `glyphs`, RGBA `color_glyphs`, `icons` and `patterns` for a
// tile: monochrome glyphs go onto one alpha page, while icons, patterns and
// color glyphs share one RGBA page. A glyph that is nil has no position either,
// and one without a bitmap has an empty rectangle. Returns memory from
// `allocator`; free the pages with `glyph_page_destroy` and
// `image_page_destroy`.
@(private, require_results)
dynamic_texture_atlas_pack_tile :: proc(
	self: ^Dynamic_Texture_Atlas,
	glyphs: ^Glyph_Map,
	color_glyphs: ^Color_Glyph_Map,
	icons: ^Image_Map,
	patterns: ^Image_Map,
	allocator := context.allocator,
) -> (
	glyph_page: Glyph_Page,
	image_page: Image_Page,
) {
	dynamic_texture_atlas_free_released(self)
	positions := glyph_positions_default(allocator)
	alpha_drawn := make([dynamic]Tile_Glyph, context.temp_allocator)
	color_drawn := make([dynamic]Tile_Glyph, context.temp_allocator)
	for stack, i in glyphs.keys {
		font_glyphs := &glyphs.values[i]
		for id, k in font_glyphs.keys {
			glyph := font_glyphs.values[k]
			if glyph == nil {
				monochrome_glyph_positions_insert(&positions.glyphs, stack, id, nil)
			} else {
				dynamic_texture_atlas_sort_glyph(self, {stack, id, 0, glyph}, &positions, &alpha_drawn, &color_drawn)
			}
		}
	}
	for stack, i in color_glyphs.keys {
		font_glyphs := &color_glyphs.values[i]
		for key, k in font_glyphs.keys {
			dynamic_texture_atlas_sort_glyph(
				self,
				{stack, key.id, key.scale, font_glyphs.values[k]},
				&positions,
				&alpha_drawn,
				&color_drawn,
			)
		}
	}

	alpha_failed := false
	if len(alpha_drawn) == 0 {
		glyph_page.lease = dynamic_texture_atlas_dummy_lease(self, .Alpha, allocator)
	} else if index, texture_handles, placed := dynamic_texture_atlas_place(
		self,
		.Alpha,
		dynamic_texture_atlas_reserve_glyphs,
		alpha_drawn[:],
		allocator,
	); placed {
		texture := &self.pages[index].texture
		uses := make([dynamic]Bin_Use, 0, len(alpha_drawn), allocator)
		for &tex_handle, i in texture_handles {
			item := alpha_drawn[i]
			tile_glyph_place(item, &positions, rect_without_extra_padding(tex_handle.rectangle))
			if tex_handle.needs_upload {
				dynamic_texture_upload_glyph(texture, support.arc_clone(item.glyph), PADDING, &tex_handle)
			}
			append(&uses, tile_glyph_bin(item))
		}
		glyph_page.lease = dynamic_texture_atlas_lease(self, &self.pages[index], texture_handles, uses)
	} else {
		for item in alpha_drawn {
			tile_glyph_place(item, &positions, nil)
		}
		support.log_event(
			.Warn,
			LOG_TARGET_RENDER,
			"A layout's glyphs fit no atlas page",
			{"glyphs", u64(len(alpha_drawn))},
		)
		glyph_page.lease = dynamic_texture_atlas_dummy_lease(self, .Alpha, allocator)
		alpha_failed = true
	}

	rgba_failed: bool
	image_page, rgba_failed = dynamic_texture_atlas_pack_rgba_page(
		self,
		icons,
		patterns,
		color_drawn[:],
		&positions,
		allocator,
	)
	glyph_page.positions = positions
	glyph_page.overflowed = alpha_failed || rgba_failed
	return glyph_page, image_page
}

// Adds a glyph with pixels to the ones for its page, and answers any other one.
@(private = "file")
dynamic_texture_atlas_sort_glyph :: proc(
	self: ^Dynamic_Texture_Atlas,
	item: Tile_Glyph,
	positions: ^Glyph_Positions,
	alpha_drawn, color_drawn: ^[dynamic]Tile_Glyph,
) {
	bitmap := &item.glyph.bitmap
	if !glyph_bitmap_valid(bitmap) {
		tile_glyph_place(item, positions, Rect_U16{})
		return
	}
	if !glyph_bitmap_is_color(bitmap) {
		append(alpha_drawn, item)
		return
	}
	padded := glyph_padded_size(item.glyph)
	if padded.width <= self.max_side && padded.height <= self.max_side {
		append(color_drawn, item)
		return
	}
	tile_glyph_place(item, positions, nil)
	support.log_event(
		.Warn,
		LOG_TARGET_RENDER,
		"A color glyph is too large for the atlas and isn't drawn",
		{"glyph", u64(item.id.code)},
		{"width", u64(glyph_bitmap_size(bitmap).width)},
		{"height", u64(glyph_bitmap_size(bitmap).height)},
	)
}

// The `reserve` of a layout's `glyphs`, for `dynamic_texture_atlas_place`.
@(private = "file")
dynamic_texture_atlas_reserve_glyphs :: proc(
	self: ^Dynamic_Texture_Atlas,
	page: int,
	handles: ^[dynamic]Texture_Handle,
	glyphs: []Tile_Glyph,
) -> bool {
	for item in glyphs {
		append(handles, dynamic_texture_atlas_reserve_glyph(self, page, item.glyph) or_return)
	}
	return true
}

// An image that `dynamic_texture_atlas_pack_rgba_page` gives a bin, and its use.
@(private = "file")
Pack_Images_Image :: struct {
	image:      ^mln_style.Style_Image, // Borrowed: valid while the packed `Image_Map` is.
	image_type: Image_Store_Image_Type,
}

// Packs `icons` and `patterns` into one page. Returns memory from `allocator`;
// free it with `image_page_destroy`.
@(private, require_results)
dynamic_texture_atlas_pack_images :: proc(
	self: ^Dynamic_Texture_Atlas,
	icons: ^Image_Map,
	patterns: ^Image_Map,
	allocator := context.allocator,
) -> Image_Page {
	dynamic_texture_atlas_free_released(self)
	page, _ := dynamic_texture_atlas_pack_rgba_page(self, icons, patterns, nil, nil, allocator)
	return page
}

// Packs `icons`, `patterns` and `color_glyphs` into one page, and answers the
// glyphs in `glyph_positions`, which may be nil without any. `overflowed` is
// true where they don't fit together; the glyphs are then left out. Returns
// memory from `allocator`; free it with `image_page_destroy`.
@(private = "file", require_results)
dynamic_texture_atlas_pack_rgba_page :: proc(
	self: ^Dynamic_Texture_Atlas,
	icons: ^Image_Map,
	patterns: ^Image_Map,
	color_glyphs: []Tile_Glyph,
	glyph_positions: ^Glyph_Positions,
	allocator := context.allocator,
) -> (
	page: Image_Page,
	overflowed: bool,
) {
	page.icons = make(Image_Positions, mln_style.sorted_map_len(icons), allocator)
	page.patterns = make(Image_Positions, mln_style.sorted_map_len(patterns), allocator)
	// An image larger than the largest page gets no position, like a
	// missing image.
	images := make([dynamic]Pack_Images_Image, context.temp_allocator)
	for icon in mln_style.sorted_map_values(icons) {
		append(&images, Pack_Images_Image{icon, .Icon})
	}
	for pattern in mln_style.sorted_map_values(patterns) {
		append(&images, Pack_Images_Image{pattern, .Pattern})
	}
	fitting := 0
	for entry in images {
		image := entry.image
		size := padded_size(image)
		if size.width > self.max_side || size.height > self.max_side {
			support.log_event(
				.Warn,
				LOG_TARGET_RENDER,
				"An image is too large for the atlas and isn't drawn",
				{"image", image.id},
				{"width", u64(mln_style.style_image_size(image).width)},
				{"height", u64(mln_style.style_image_size(image).height)},
			)
			continue
		}
		images[fitting] = entry
		fitting += 1
	}
	resize(&images, fitting)
	if len(images) == 0 && len(color_glyphs) == 0 {
		page.lease = dynamic_texture_atlas_dummy_lease(self, .Rgba, allocator)
		return page, false
	}
	Assets :: struct {
		images:       []Pack_Images_Image,
		color_glyphs: []Tile_Glyph,
	}
	place :: proc(
		self: ^Dynamic_Texture_Atlas,
		assets: Assets,
		allocator: runtime.Allocator,
	) -> (
		index: int,
		texture_handles: [dynamic]Texture_Handle,
		placed: bool,
	) {
		return dynamic_texture_atlas_place(
			self,
			.Rgba,
			proc(atlas: ^Dynamic_Texture_Atlas, page: int, handles: ^[dynamic]Texture_Handle, assets: Assets) -> bool {
				for entry in assets.images {
					handle := dynamic_texture_atlas_reserve_image(atlas, page, entry.image, entry.image_type) or_return
					append(handles, handle)
				}
				return dynamic_texture_atlas_reserve_glyphs(atlas, page, handles, assets.color_glyphs)
			},
			assets,
			allocator,
		)
	}
	color_glyphs := color_glyphs
	index, texture_handles, placed := place(self, {images[:], color_glyphs}, allocator)
	if !placed {
		overflowed = true
		for item in color_glyphs {
			tile_glyph_place(item, glyph_positions, nil)
		}
		// A large set of color glyphs must not displace the tile's icons and
		// patterns.
		if len(images) != 0 && len(color_glyphs) != 0 {
			color_glyphs = nil
			index, texture_handles, placed = place(self, {images[:], nil}, allocator)
		}
	}
	if !placed {
		support.log_event(
			.Warn,
			LOG_TARGET_RENDER,
			"A layout's images fit no atlas page",
			{"images", u64(len(images))},
			{"color_glyphs", u64(len(color_glyphs))},
		)
		page.lease = dynamic_texture_atlas_dummy_lease(self, .Rgba, allocator)
		return page, overflowed
	}

	texture := &self.pages[index].texture
	for &tex_handle, i in texture_handles[:len(images)] {
		image, kind := images[i].image, images[i].image_type
		rect := tex_handle.rectangle
		if tex_handle.needs_upload {
			switch &source in image.source {
			case mln_style.Size:
				frame := self.frames.image_frames[image.id]
				if frame != nil && image_frame_size(&frame.image_frame) == mln_style.style_image_size(image) {
					switch &pixels in frame.image_frame {
					case mln_style.Premultiplied_Image:
						dynamic_texture_upload_image(
							texture,
							padded_image(&pixels, rect, kind, self.allocator).data,
							&tex_handle,
						)
					case Image_Frame_Texture:
						dynamic_texture_upload_clear(texture, PADDING, &tex_handle)
						dynamic_texture_queue_frame(texture, tex_handle.id, rect, frame, PADDING, kind == .Pattern)
					}
				} else {
					dynamic_texture_upload_clear(texture, PADDING, &tex_handle)
				}
			case mln_style.Premultiplied_Image:
				dynamic_texture_upload_image(
					texture,
					padded_image(&source, rect, kind, self.allocator).data,
					&tex_handle,
				)
			}
		}
		positions := &page.icons if kind == .Icon else &page.patterns
		if image.id not_in positions {
			positions[strings.clone(image.id, allocator)] = image_position_make(
				rect_without_extra_padding(rect),
				image,
				allocator,
			)
		}
	}
	uses := make([dynamic]Bin_Use, 0, len(texture_handles), allocator)
	for entry in images {
		append(&uses, Bin_Use_Image{strings.clone(entry.image.id, allocator), entry.image_type})
	}
	for &tex_handle, i in texture_handles[len(images):] {
		item := color_glyphs[i]
		if tex_handle.needs_upload {
			dynamic_texture_upload_glyph(texture, support.arc_clone(item.glyph), PADDING, &tex_handle)
		}
		tile_glyph_place(item, glyph_positions, rect_without_extra_padding(tex_handle.rectangle))
		append(&uses, tile_glyph_bin(item))
	}
	page.lease = dynamic_texture_atlas_lease(self, &self.pages[index], texture_handles, uses)
	return page, overflowed
}

// The index of the first page of `pixel_type` that `reserve` fits on, in a new
// page if none does, and the handles it reserved there; `ok` is false if it
// fits on no page the device can make. A page that `reserve` doesn't fit on
// gets back what it reserved. `reserve` takes the page's index and appends to
// `handles`. Returns memory from `allocator`; free it with `delete`.
@(private = "file")
dynamic_texture_atlas_place :: proc(
	self: ^Dynamic_Texture_Atlas,
	pixel_type: mln_gfx.Texture_Pixel_Type,
	reserve: proc(atlas: ^Dynamic_Texture_Atlas, page: int, handles: ^[dynamic]Texture_Handle, data: $D) -> bool,
	data: D,
	allocator := context.allocator,
) -> (
	index: int,
	handles: [dynamic]Texture_Handle,
	ok: bool,
) {
	handles = make([dynamic]Texture_Handle, allocator)
	for i in 0 ..< len(self.pages) {
		if self.pages[i].texture.pixel_format != pixel_type {
			continue
		}
		if reserve(self, i, &handles, data) {
			return i, handles, true
		}
		dynamic_texture_atlas_release_handles(self, i, handles[:])
		clear(&handles)
	}
	side := min(START_SIZE.width, self.max_side)
	for {
		size := mln_style.Size{side, side}
		id := dynamic_texture_atlas_new_page_id(self)
		append(&self.pages, Page{id = id, texture = dynamic_texture_make(size, pixel_type, self.allocator)})
		last := len(self.pages) - 1
		if reserve(self, last, &handles, data) {
			return last, handles, true
		}
		dynamic_texture_atlas_release_handles(self, last, handles[:])
		clear(&handles)
		page := pop(&self.pages)
		page_destroy(&page)
		if side == self.max_side {
			delete(handles)
			return 0, nil, false
		}
		side = min(side * 2, self.max_side)
	}
}

// A handle of `image`'s bin on the page at `index`; `ok` is false where it
// doesn't fit.
// A new allocation takes a reference of its own to `image`.
@(private = "file")
dynamic_texture_atlas_reserve_image :: proc(
	self: ^Dynamic_Texture_Atlas,
	index: int,
	image: ^mln_style.Style_Image,
	kind: Image_Store_Image_Type,
) -> (
	handle: Texture_Handle,
	ok: bool,
) {
	page := &self.pages[index]
	size := padded_size(image)
	key := Image_Allocation_Key {
		page  = page.id,
		image = image,
		kind  = kind,
	}

	// Reuse the bin of this exact revision; otherwise let the shelf pack
	// assign a fresh id.
	existing := self.image_allocations[key].bin_id
	handle = dynamic_texture_reserve_size(&page.texture, size, existing) or_return
	if existing == 0 {
		bins, named := &self.bins_by_name[image.id]
		if !named {
			bins = map_insert(
				&self.bins_by_name,
				strings.clone(image.id, self.allocator),
				make([dynamic]Image_Allocation_Key, self.allocator),
			)
		}
		append(bins, key)
		self.image_allocations[key] = {
			image  = support.arc_clone(image),
			bin_id = handle.id,
		}
		self.image_allocation_keys[Bin_Key{page = page.id, bin_id = handle.id}] = key
	}
	return handle, true
}

// A handle of `glyph`'s bin on the page at `index`; `ok` is false where it
// doesn't fit.
// A new allocation takes a reference of its own to `glyph`.
@(private = "file")
dynamic_texture_atlas_reserve_glyph :: proc(
	self: ^Dynamic_Texture_Atlas,
	index: int,
	glyph: ^Glyph,
) -> (
	handle: Texture_Handle,
	ok: bool,
) {
	page := &self.pages[index]
	size := glyph_padded_size(glyph)
	key := Glyph_Allocation_Key {
		page  = page.id,
		glyph = glyph,
	}

	// Reuse the bin of this exact glyph; otherwise let the shelf pack
	// assign a fresh id.
	existing := self.glyph_allocations[key].bin_id
	handle = dynamic_texture_reserve_size(&page.texture, size, existing) or_return
	if existing == 0 {
		self.glyph_allocations[key] = {
			_glyph = support.arc_clone(glyph),
			bin_id = handle.id,
		}
		self.glyph_allocation_keys[Bin_Key{page = page.id, bin_id = handle.id}] = key
	}
	return handle, true
}

// Gives `texture_handles` back to the page at `index`, and forgets the images
// and glyphs of the bins that no handle is left of.
@(private = "file")
dynamic_texture_atlas_release_handles :: proc(
	self: ^Dynamic_Texture_Atlas,
	index: int,
	texture_handles: []Texture_Handle,
) {
	page := &self.pages[index]
	for &tex_handle in texture_handles {
		if !dynamic_texture_remove_texture(&page.texture, &tex_handle) {
			continue
		}
		// The last handle was released, so forget the image revision or
		// glyph; its bin may now be reused.
		bin_key := Bin_Key {
			page   = page.id,
			bin_id = tex_handle.id,
		}
		if bin_key in self.image_allocation_keys {
			_, key := delete_key(&self.image_allocation_keys, bin_key)
			_, allocation := delete_key(&self.image_allocations, key)
			if allocation.image != nil {
				if bins, named := &self.bins_by_name[allocation.image.id]; named {
					kept := 0
					for bin in bins {
						if bin != key {
							bins[kept] = bin
							kept += 1
						}
					}
					resize(bins, kept)
					if kept == 0 {
						name, emptied := delete_key(&self.bins_by_name, allocation.image.id)
						delete(name, self.allocator)
						delete(emptied)
					}
				}
				image_allocation_destroy(&allocation)
			}
		}
		if bin_key in self.glyph_allocation_keys {
			_, key := delete_key(&self.glyph_allocation_keys, bin_key)
			_, allocation := delete_key(&self.glyph_allocations, key)
			glyph_allocation_destroy(&allocation)
		}
	}
}

// Frees the bins of the leases dropped since, and the pages left
// without bins.
@(private)
dynamic_texture_atlas_free_released :: proc(self: ^Dynamic_Texture_Atlas) {
	freed := false
	for {
		release, received, _ := support.receiver_try_recv(self.released)
		if !received {
			break
		}
		if index, found := page_index(self.pages[:], release.page_id); found {
			dynamic_texture_atlas_release_handles(self, index, release.handles[:])
		} else if dummy := page_by_id(self.dummies[:], release.page_id); dummy != nil {
			for &tex_handle in release.handles {
				dynamic_texture_remove_texture(&dummy.texture, &tex_handle)
			}
		}
		release_destroy(&release)
		freed = true
	}
	if freed {
		destroy_empty_pages(&self.pages)
		destroy_empty_pages(&self.dummies)
	}
}

// Copies `image` into the bins of every revision of it of the same size,
// so the layouts that draw them show it without laying out again.
@(private)
dynamic_texture_atlas_patch_image :: proc(self: ^Dynamic_Texture_Atlas, image: ^mln_style.Style_Image) {
	for key in self.bins_by_name[image.id] {
		allocation := self.image_allocations[key] or_continue
		if mln_style.style_image_size(allocation.image) != mln_style.style_image_size(image) {
			continue
		}
		page := page_by_id(self.pages[:], key.page)
		if page == nil {
			continue
		}
		if bin, ok := dynamic_texture_bin(&page.texture, allocation.bin_id); ok {
			switch &source in image.source {
			case mln_style.Size:
				dynamic_texture_clear_image(&page.texture, allocation.bin_id, bin, PADDING)
			case mln_style.Premultiplied_Image:
				dynamic_texture_queue_upload(
					&page.texture,
					allocation.bin_id,
					bin,
					padded_image(&source, bin, key.kind, self.allocator).data,
				)
			}
		}
	}
}

// Pins one frame per image for both existing and newly packed bins.
// Only updated patterns can change a cached terrain drape: true when one did.
// The atlas takes a reference of its own to `frames`.
@(private)
dynamic_texture_atlas_set_frames :: proc(self: ^Dynamic_Texture_Atlas, frames: ^Shared_Image_Frames) -> bool {
	if frames == self.frames {
		return false
	}
	pattern := false
	for id, frame in frames.image_frames {
		if old, ok := self.frames.image_frames[id]; ok && old == frame {
			continue
		}
		for key in self.bins_by_name[id] {
			allocation := self.image_allocations[key] or_continue
			if image_frame_size(&frame.image_frame) != mln_style.style_image_size(allocation.image) {
				continue
			}
			page := page_by_id(self.pages[:], key.page)
			if page == nil {
				continue
			}
			if bin, ok := dynamic_texture_bin(&page.texture, allocation.bin_id); ok {
				queue_frame(&page.texture, allocation.bin_id, bin, key.kind, frame)
				pattern |= key.kind == .Pattern
			}
		}
	}
	old := self.frames
	self.frames = support.arc_clone(frames)
	support.arc_release(old)
	return pattern
}

// Writes `frame`, the picture of the sprite `image`, to its bins: to all of them
// if the picture `changed`, and else to the new ones, as a paused sprite fills
// those too. A bin of an earlier registration may still be in use while the tiles
// lay out with this one, and stays as it is.
@(private)
dynamic_texture_atlas_publish_sprite :: proc(
	self: ^Dynamic_Texture_Atlas,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	image: ^mln_style.Style_Image,
	frame: ^Sprite_Frame,
	changed: bool,
) -> mln_gfx.Gpu_Error {
	keys, packed := self.bins_by_name[image.id]
	if !packed {
		return nil
	}
	// A page can hold both an icon and a repeating pattern of one name.
	for &page in self.pages {
		texture := dynamic_texture_texture(&page.texture)
		if texture == nil {
			continue
		}
		bins := make([dynamic]Sprite_Bin, context.temp_allocator)
		for key in keys {
			allocation := &self.image_allocations[key]
			if key.page != page.id || allocation == nil || allocation.image != image || !changed && allocation.seeded {
				continue
			}
			if rect, ok := dynamic_texture_bin(&page.texture, allocation.bin_id); ok {
				append(&bins, Sprite_Bin{rect, key.kind})
				allocation.seeded = true
			}
		}
		if len(bins) > 0 {
			sprite_frame_write_bins(frame, gpu, context_, texture, bins[:]) or_return
		}
	}
	return nil
}

// Releases every retained dynamic image frame and queued GPU copy.
@(private)
dynamic_texture_atlas_clear_frames :: proc(self: ^Dynamic_Texture_Atlas) {
	frames := self.frames
	self.frames = shared_image_frames_create(make(Image_Frames, self.allocator), self.allocator)
	support.arc_release(frames)
	for &page in self.pages {
		dynamic_texture_clear_copies(&page.texture)
	}
	for &page in self.dummies {
		dynamic_texture_clear_copies(&page.texture)
	}
}

// Makes the pages' GPU textures and uploads what was queued for them.
@(private)
dynamic_texture_atlas_upload :: proc(self: ^Dynamic_Texture_Atlas, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
	dynamic_texture_atlas_free_released(self)
	for &page in self.pages {
		dynamic_texture_upload(&page.texture, gpu, context_)
	}
	for &page in self.dummies {
		dynamic_texture_upload(&page.texture, gpu, context_)
	}
}

// Packs `patterns` onto one RGBA atlas page and returns a `Pattern_Lease`
// holding their bins and positions; `ok` is false if no patterns fit. Returns
// memory from `allocator`; free it with `pattern_lease_destroy`.
@(private, require_results)
dynamic_texture_atlas_pack_patterns :: proc(
	self: ^Dynamic_Texture_Atlas,
	patterns: []^mln_style.Style_Image,
	allocator := context.allocator,
) -> (
	lease: Pattern_Lease,
	ok: bool,
) {
	if len(patterns) == 0 {
		return {}, false
	}
	by_id := image_map_make()
	defer mln_style.sorted_map_destroy(&by_id)
	for image in patterns {
		if !mln_style.sorted_map_contains_key(&by_id, image.id) {
			mln_style.sorted_map_insert(&by_id, strings.clone(image.id), support.arc_clone(image))
		}
	}
	icons := image_map_make()
	defer mln_style.sorted_map_destroy(&icons)
	page := dynamic_texture_atlas_pack_images(self, &icons, &by_id, allocator)
	defer image_page_destroy(&page)
	if len(page.patterns) == 0 {
		return {}, false
	}
	pixel_size := dynamic_texture_atlas_page_size(self, page.lease.page) or_return
	lease = {
		positions  = page.patterns,
		pixel_size = pixel_size,
		lease      = page.lease,
	}
	page.patterns, page.lease = nil, {}
	return lease, true
}

// The GPU texture of the page `page`, once the atlas uploaded it, else nil.
// Borrowed: valid until the atlas changes.
@(private, require_results)
dynamic_texture_atlas_page_texture :: proc(self: ^Dynamic_Texture_Atlas, page: Page_Id) -> ^Texture {
	found := dynamic_texture_atlas_any_page(self, page)
	return dynamic_texture_texture(&found.texture) if found != nil else nil
}

// The pixel dimensions of `page`.
@(private, require_results)
dynamic_texture_atlas_page_size :: proc(
	self: ^Dynamic_Texture_Atlas,
	page: Page_Id,
) -> (
	size: mln_style.Size,
	ok: bool,
) {
	found := dynamic_texture_atlas_any_page(self, page)
	if found == nil {
		return
	}
	return found.texture.size, true
}

when ODIN_TEST {
	// The number of pages.
	@(private, require_results)
	dynamic_texture_atlas_page_count :: proc(self: ^Dynamic_Texture_Atlas) -> int {
		return len(self.pages)
	}

	// The pixels queued for the page with id `page`; nil without the page.
	// Borrowed: valid until the atlas changes.
	@(private, require_results)
	dynamic_texture_atlas_queued_uploads :: proc(
		self: ^Dynamic_Texture_Atlas,
		page: Page_Id,
	) -> ^map[Dynamic_Texture_Bin_Id]Dynamic_Texture_Image_To_Upload {
		found := page_by_id(self.pages[:], page)
		return dynamic_texture_queued_uploads(&found.texture) if found != nil else nil
	}
}
