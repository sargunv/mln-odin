package mln_engine

import "base:runtime"
import "core:slice"

import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import etagere "mln:third_party/etagere"

// A page of the dynamic texture atlas (draw_dynamic_texture_atlas.odin), which
// owns it on the render thread. The page's texture in the context's store is
// made in its first `dynamic_texture_upload`; the tiles whose layouts are on the
// page find it by the page's id once it is (`tile_atlas_textures_resolve`).

// Identifies a bin within a dynamic texture. An id is never 0: 0 stands for
// none.
@(private)
Dynamic_Texture_Bin_Id :: distinct u32

// The id of a page's first bin.
@(private)
DYNAMIC_TEXTURE_BIN_ID_FIRST :: Dynamic_Texture_Bin_Id(1)

// The id after `self`, or 0 (none) after the last one.
@(private, require_results)
dynamic_texture_bin_id_next :: proc(self: Dynamic_Texture_Bin_Id) -> Dynamic_Texture_Bin_Id {
	// Wraps: the last id's successor is 0, none.
	return Dynamic_Texture_Bin_Id(u32(self) + 1)
}

// A bin of a dynamic texture. A plain value; handles compare by id
// (`texture_handle_equal`), not with `==`.
@(private)
Texture_Handle :: struct {
	id:           Dynamic_Texture_Bin_Id,
	rectangle:    Rect_U16,
	needs_upload: bool,
}

// An allocated bin and the handles that share it.
@(private = "file")
Bin :: struct {
	alloc_id:  etagere.Alloc_Id,
	rectangle: Rect_U16,
	refcount:  u32,
}

// The pixels queued for a bin.
//
// Free one with `queued_pixels_destroy`.
@(private)
Queued_Pixels :: union #no_nil {
	Queued_Pixels_Transparent,
	// The bin's pixels, row by row.
	[dynamic]u8, // Owned.
	Queued_Pixels_Glyph,
}

// Clear a new or recycled bin. A pending native copy fills the center.
@(private)
Queued_Pixels_Transparent :: struct {
	padding: u16,
}

// A glyph's bitmap, `padding` pixels in from the bin's corner, with the
// rest of the bin clear. The upload pads it, so that the queue holds no
// copy of a glyph the atlas keeps alive anyway.
@(private)
Queued_Pixels_Glyph :: struct {
	glyph:   ^Glyph, // Strong.
	padding: u16,
}

// Copies the bytes, or shares the glyph again. Returns memory from `allocator`;
// free it with `queued_pixels_destroy`.
@(private, require_results)
queued_pixels_clone :: proc(self: ^Queued_Pixels, allocator := context.allocator) -> Queued_Pixels {
	switch &pixels in self {
	case Queued_Pixels_Transparent:
		return pixels
	case [dynamic]u8:
		return slice.clone_to_dynamic(pixels[:], allocator)
	case Queued_Pixels_Glyph:
		return Queued_Pixels_Glyph{glyph = support.arc_clone(pixels.glyph), padding = pixels.padding}
	}
	return {}
}

// Frees the bytes, with their own allocator, or releases the glyph.
@(private)
queued_pixels_destroy :: proc(self: ^Queued_Pixels) {
	switch pixels in self {
	case Queued_Pixels_Transparent:
	case [dynamic]u8:
		delete(pixels)
	case Queued_Pixels_Glyph:
		support.arc_release(pixels.glyph)
	}
	self^ = {}
}

// Whether both are of the same variant, with the same padding and pixels;
// glyphs compare by value (`glyph_equal`).
@(private, require_results)
queued_pixels_equal :: proc(a, b: ^Queued_Pixels) -> bool {
	switch &pixels in a {
	case Queued_Pixels_Transparent:
		return pixels == (b.(Queued_Pixels_Transparent) or_return)
	case [dynamic]u8:
		other := b.([dynamic]u8) or_return
		return slice.equal(pixels[:], other[:])
	case Queued_Pixels_Glyph:
		other := b.(Queued_Pixels_Glyph) or_return
		return glyph_equal(pixels.glyph, other.glyph) && pixels.padding == other.padding
	}
	return false
}

// What `Dynamic_Texture.images_to_upload` holds of a bin: its rectangle and the
// pixels queued for it.
@(private)
Dynamic_Texture_Image_To_Upload :: struct {
	rect:   Rect_U16,
	pixels: Queued_Pixels, // Owned.
}

// What `Dynamic_Texture.copies` holds of a bin: the frame that the GPU copies
// from, and the copies.
@(private = "file")
Dynamic_Texture_Copy :: struct {
	frame:  ^Shared_Image_Frame, // Strong.
	copies: [dynamic]mln_gfx.Texture_Copy, // Owned.
}

@(private = "file")
dynamic_texture_copy_destroy :: proc(self: ^Dynamic_Texture_Copy) {
	support.arc_release(self.frame)
	delete(self.copies)
	self^ = {}
}

// A texture atlas page of images or glyphs: its bins, and the pixels queued
// for the frame's next upload. Make it with `dynamic_texture_make`; free it with
// `dynamic_texture_destroy`.
@(private)
Dynamic_Texture :: struct {
	size:               mln_style.Size,
	pixel_format:       mln_gfx.Texture_Pixel_Type,
	allocator:          etagere.Atlas_Allocator, // Owned.
	// The allocated bins, by handle id.
	bins:               map[Dynamic_Texture_Bin_Id]Bin, // Owned.
	// The highest handle id given out or asked for; a new bin without an id
	// takes the next one. 0 before the first.
	max_id:             Dynamic_Texture_Bin_Id,
	// The images queued for the frame's next upload, keyed by handle id.
	images_to_upload:   map[Dynamic_Texture_Bin_Id]Dynamic_Texture_Image_To_Upload, // Owned.
	// GPU copies follow initial clears, so a newly leased bin never
	// samples an old occupant's padding.
	copies:             map[Dynamic_Texture_Bin_Id]Dynamic_Texture_Copy, // Owned.
	// The GPU texture, from the first upload.
	texture:            Maybe(Texture), // Owned.
	// What the maps, and the lists of `copies`, are from.
	contents_allocator: runtime.Allocator,
}

@(private = "file")
pixel_stride :: proc(pixel_type: mln_gfx.Texture_Pixel_Type) -> int {
	switch pixel_type {
	case .Alpha, .Luminance:
		return 1
	case .Rgba, .Stencil, .Depth:
		return 4
	}
	return 0
}

// Writes into `padded` the pixels of a bin of `rect`'s size that holds
// `bitmap` `padding` pixels in from its corner, the rest clear.
@(private = "file")
pad_glyph :: proc(bitmap: ^Glyph_Bitmap, rect: Rect_U16, padding: u16, padded: ^[dynamic]u8) {
	stride := 4 if glyph_bitmap_is_color(bitmap) else 1
	row_bytes := int(rect.w) * stride
	padding_bytes := int(padding) * stride
	source_bytes := int(glyph_bitmap_size(bitmap).width) * stride
	clear(padded)
	resize(padded, row_bytes * int(rect.h))
	if row_bytes == 0 || source_bytes == 0 {
		return
	}
	if padding_bytes + source_bytes > row_bytes {
		// No row has room for one of the bitmap's.
		return
	}
	data := glyph_bitmap_data(bitmap)
	rows := min(int(rect.h) - int(padding), len(data) / source_bytes)
	for row in 0 ..< rows {
		target := (int(padding) + row) * row_bytes + padding_bytes
		copy(padded[target:][:source_bytes], data[row * source_bytes:][:source_bytes])
	}
}

@(private = "file")
clear_rect :: proc(
	context_: ^Draw_Context,
	gpu: ^mln_gfx.Gpu,
	texture: ^Texture,
	zeros: ^[dynamic]u8,
	rect: Rect_U16,
) -> mln_gfx.Gpu_Error {
	resize(zeros, int(rect.w) * int(rect.h) * 4)
	return draw_context_upload_texture_region(
		context_,
		gpu,
		texture,
		zeros[:],
		{u32(rect.w), u32(rect.h)},
		u32(rect.x),
		u32(rect.y),
	)
}

@(private = "file")
clear_bin :: proc(
	context_: ^Draw_Context,
	gpu: ^mln_gfx.Gpu,
	texture: ^Texture,
	zeros: ^[dynamic]u8,
	rect: Rect_U16,
	padding: u16,
	border_only: bool,
) -> mln_gfx.Gpu_Error {
	x, y, w, h := rect.x, rect.y, rect.w, rect.h
	if border_only {
		clear_rect(context_, gpu, texture, zeros, {x = x, y = y, w = w, h = padding}) or_return
		clear_rect(context_, gpu, texture, zeros, {x = x, y = y + h - padding, w = w, h = padding}) or_return
		clear_rect(context_, gpu, texture, zeros, {x = x, y = y + padding, w = padding, h = h - 2 * padding}) or_return
		return clear_rect(
			context_,
			gpu,
			texture,
			zeros,
			{x = x + w - padding, y = y + padding, w = padding, h = h - 2 * padding},
		)
	}
	for row := 0; row < int(h); row += 64 {
		clear_rect(
			context_,
			gpu,
			texture,
			zeros,
			{x = x, y = y + u16(row), w = w, h = min(h - u16(row), 64)},
		) or_return
	}
	return nil
}

// An empty page of `size`, whose sides are 1 to 65535. Returns memory from
// `allocator`; free it with `dynamic_texture_destroy`.
@(private, require_results)
dynamic_texture_make :: proc(
	size: mln_style.Size,
	pixel_type: mln_gfx.Texture_Pixel_Type,
	allocator := context.allocator,
) -> Dynamic_Texture {
	atlas, err := etagere.atlas_allocator_make({i32(size.width), i32(size.height)}, allocator)
	assert(err == "", "an atlas page's sides are 1 to 65535")
	return {
		size = size,
		pixel_format = pixel_type,
		allocator = atlas,
		bins = make(map[Dynamic_Texture_Bin_Id]Bin, allocator),
		images_to_upload = make(map[Dynamic_Texture_Bin_Id]Dynamic_Texture_Image_To_Upload, allocator),
		copies = make(map[Dynamic_Texture_Bin_Id]Dynamic_Texture_Copy, allocator),
		contents_allocator = allocator,
	}
}

@(private)
dynamic_texture_destroy :: proc(self: ^Dynamic_Texture) {
	etagere.atlas_allocator_destroy(&self.allocator)
	delete(self.bins)
	for _, &queued in self.images_to_upload {
		queued_pixels_destroy(&queued.pixels)
	}
	delete(self.images_to_upload)
	for _, &queued in self.copies {
		dynamic_texture_copy_destroy(&queued)
	}
	delete(self.copies)
	if texture, ok := &self.texture.?; ok {
		store_shared_destroy(texture)
	}
	self^ = {}
}

// The page's texture in the context's store, from the first upload; nil
// before. Borrowed: valid while the page is.
@(private, require_results)
dynamic_texture_texture :: proc(self: ^Dynamic_Texture) -> ^Texture {
	texture, ok := &self.texture.?
	return texture if ok else nil
}

@(private, require_results)
dynamic_texture_is_empty :: proc(self: ^Dynamic_Texture) -> bool {
	return len(self.bins) == 0
}

// The rectangle of the bin with id `id`, if it has one.
@(private, require_results)
dynamic_texture_bin :: proc(self: ^Dynamic_Texture, id: Dynamic_Texture_Bin_Id) -> (rectangle: Rect_U16, ok: bool) {
	bin := self.bins[id] or_return
	return bin.rectangle, true
}

// Reserves a bin of `size`, or another reference to the bin with `id` if it has
// one. `id` 0 asks for a new bin with a fresh id. The handle needs an upload
// when its bin is new. `ok` is false where the bin doesn't fit.
@(private, require_results)
dynamic_texture_reserve_size :: proc(
	self: ^Dynamic_Texture,
	size: mln_style.Size,
	id: Dynamic_Texture_Bin_Id,
) -> (
	handle: Texture_Handle,
	ok: bool,
) {
	if id != 0 {
		if bin, found := &self.bins[id]; found {
			bin.refcount += 1
			return {id = id, rectangle = bin.rectangle}, true
		}
	}
	bin_id := id
	if bin_id == 0 {
		bin_id = dynamic_texture_bin_id_next(self.max_id) if self.max_id != 0 else DYNAMIC_TEXTURE_BIN_ID_FIRST
		if bin_id == 0 {
			return
		}
	}
	width := support.try_int_cast(u16, size.width) or_return
	height := support.try_int_cast(u16, size.height) or_return
	allocation := etagere.atlas_allocator_allocate(&self.allocator, {i32(width), i32(height)}) or_return
	self.max_id = max(self.max_id, bin_id)
	// The allocation can be taller than asked for; the bin is the size
	// asked for, at its corner.
	corner := allocation.rectangle.min
	rectangle := Rect_U16 {
		x = u16(corner.x),
		y = u16(corner.y),
		w = width,
		h = height,
	}
	self.bins[bin_id] = Bin {
		alloc_id  = allocation.id,
		rectangle = rectangle,
		refcount  = 1,
	}
	return {id = bin_id, rectangle = rectangle, needs_upload = true}, true
}

// `dynamic_texture_reserve_size` of `image_size`, queueing `pixel_data` for a new
// bin. Takes ownership of `pixel_data` on every path.
@(private, require_results)
dynamic_texture_add_image :: proc(
	self: ^Dynamic_Texture,
	pixel_data: [dynamic]u8,
	image_size: mln_style.Size,
	id: Dynamic_Texture_Bin_Id,
) -> (
	handle: Texture_Handle,
	ok: bool,
) {
	tex_handle, found := dynamic_texture_reserve_size(self, image_size, id)
	if !found {
		delete(pixel_data)
		return
	}
	if tex_handle.needs_upload {
		dynamic_texture_upload_image(self, pixel_data, &tex_handle)
	} else {
		delete(pixel_data)
	}
	return tex_handle, true
}

// Queues `pixel_data`, the pixels of the handle's rectangle, for the
// frame's next upload. Takes ownership of `pixel_data`.
@(private)
dynamic_texture_upload_image :: proc(self: ^Dynamic_Texture, pixel_data: [dynamic]u8, tex_handle: ^Texture_Handle) {
	rect := tex_handle.rectangle
	assert(len(pixel_data) == int(rect.w) * int(rect.h) * pixel_stride(self.pixel_format))
	dynamic_texture_queue(self, tex_handle, pixel_data)
}

// Queues `glyph`'s bitmap, `padding` pixels in from the corner of the handle's
// rectangle, for the frame's next upload. Takes ownership of the reference
// `glyph`.
@(private)
dynamic_texture_upload_glyph :: proc(
	self: ^Dynamic_Texture,
	glyph: ^Glyph,
	padding: u16,
	tex_handle: ^Texture_Handle,
) {
	dynamic_texture_queue(self, tex_handle, Queued_Pixels_Glyph{glyph = glyph, padding = padding})
}

// Queues a transparent clear for a newly allocated bin.
@(private)
dynamic_texture_upload_clear :: proc(self: ^Dynamic_Texture, padding: u16, tex_handle: ^Texture_Handle) {
	dynamic_texture_queue(self, tex_handle, Queued_Pixels_Transparent{padding = padding})
}

// Queues `pixels`, whose ownership it takes, unless the bin has some queued:
// those stay, and `pixels` goes.
@(private = "file")
dynamic_texture_queue :: proc(self: ^Dynamic_Texture, tex_handle: ^Texture_Handle, pixels: Queued_Pixels) {
	if tex_handle.id in self.images_to_upload {
		pixels := pixels
		queued_pixels_destroy(&pixels)
	} else {
		self.images_to_upload[tex_handle.id] = {tex_handle.rectangle, pixels}
	}
	tex_handle.needs_upload = false
}

// Drops the copies queued for `id`, if any.
@(private = "file")
dynamic_texture_remove_copies :: proc(self: ^Dynamic_Texture, id: Dynamic_Texture_Bin_Id) {
	if id in self.copies {
		_, queued := delete_key(&self.copies, id)
		dynamic_texture_copy_destroy(&queued)
	}
}

// Drops the pixels queued for `id`, if any.
@(private = "file")
dynamic_texture_remove_upload :: proc(self: ^Dynamic_Texture, id: Dynamic_Texture_Bin_Id) {
	if id in self.images_to_upload {
		_, queued := delete_key(&self.images_to_upload, id)
		queued_pixels_destroy(&queued.pixels)
	}
}

// Queues new pixels for the bin with id `id`, replacing any still
// queued for it: a same-size image update. Takes ownership of `data`.
@(private)
dynamic_texture_queue_upload :: proc(
	self: ^Dynamic_Texture,
	id: Dynamic_Texture_Bin_Id,
	rect: Rect_U16,
	data: [dynamic]u8,
) {
	dynamic_texture_remove_copies(self, id)
	dynamic_texture_remove_upload(self, id)
	self.images_to_upload[id] = {rect, data}
}

// Queues a transparent clear for an existing bin, replacing any pending
// upload or GPU copy.
@(private)
dynamic_texture_clear_image :: proc(self: ^Dynamic_Texture, id: Dynamic_Texture_Bin_Id, rect: Rect_U16, padding: u16) {
	dynamic_texture_remove_copies(self, id)
	dynamic_texture_remove_upload(self, id)
	self.images_to_upload[id] = {rect, Queued_Pixels_Transparent{padding = padding}}
}

// Queues a GPU copy for `id`, discarding any superseded CPU pixel upload
// while preserving a pending padding clear. The queue takes a reference of its
// own to `frame`; a frame of pixels queues nothing.
@(private)
dynamic_texture_queue_frame :: proc(
	self: ^Dynamic_Texture,
	id: Dynamic_Texture_Bin_Id,
	rect: Rect_U16,
	frame: ^Shared_Image_Frame,
	padding: u16,
	pattern: bool,
) {
	texture, is_texture := &frame.image_frame.(Image_Frame_Texture)
	if !is_texture {
		return
	}
	region := texture.region
	if queued, ok := &self.images_to_upload[id]; ok {
		if _, is_bytes := queued.pixels.([dynamic]u8); is_bytes {
			dynamic_texture_remove_upload(self, id)
		}
	}
	x, y := u32(rect.x + padding), u32(rect.y + padding)
	copies := make([dynamic]mln_gfx.Texture_Copy, 0, 5 if pattern else 1, self.contents_allocator)
	append(&copies, mln_gfx.Texture_Copy{source = region, x = x, y = y})
	if pattern {
		w, h := region.size.width, region.size.height
		edge :: proc(
			copies: ^[dynamic]mln_gfx.Texture_Copy,
			region: mln_gfx.Texture_Region,
			sx, sy: u32,
			width, height, x, y: u32,
		) {
			append(
				copies,
				mln_gfx.Texture_Copy {
					source = {x = region.x + sx, y = region.y + sy, size = {width, height}},
					x = x,
					y = y,
				},
			)
		}
		edge(&copies, region, 0, h - 1, w, 1, x, y - 1)
		edge(&copies, region, 0, 0, w, 1, x, y + h)
		edge(&copies, region, w - 1, 0, 1, h, x - 1, y)
		edge(&copies, region, 0, 0, 1, h, x + w, y)
	}
	dynamic_texture_remove_copies(self, id)
	self.copies[id] = {support.arc_clone(frame), copies}
}

when ODIN_TEST {
	// The copies queued for the bin with id `id`; nil without any. Borrowed:
	// valid until the queue changes.
	@(private, require_results)
	dynamic_texture_queued_copies :: proc(
		self: ^Dynamic_Texture,
		id: Dynamic_Texture_Bin_Id,
	) -> []mln_gfx.Texture_Copy {
		queued, ok := &self.copies[id]
		return queued.copies[:] if ok else nil
	}

	// The pixels queued for the frame's next upload, by handle id. Borrowed:
	// valid while the page is.
	@(private, require_results)
	dynamic_texture_queued_uploads :: proc(
		self: ^Dynamic_Texture,
	) -> ^map[Dynamic_Texture_Bin_Id]Dynamic_Texture_Image_To_Upload {
		return &self.images_to_upload
	}
}

// What `dynamic_texture_upload` copies from one source texture.
@(private = "file")
Copy_Batch :: struct {
	source:  ^mln_gfx.Gpu_Image, // Strong.
	regions: [dynamic]mln_gfx.Texture_Copy, // Owned.
	entries: [dynamic]Copy_Entry, // Owned.
}

// An entry of `Dynamic_Texture.copies` taken out of the map, with its key.
@(private = "file")
Copy_Entry :: struct {
	bin:  Dynamic_Texture_Bin_Id,
	copy: Dynamic_Texture_Copy, // Owned.
}

// Makes the GPU texture on first use and uploads the queued images.
@(private)
dynamic_texture_upload :: proc(self: ^Dynamic_Texture, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
	if self.texture == nil {
		page := TEXTURE2_D_DEFAULT
		page.size = texture_size(self.size)
		page.format = mln_gfx.texture_format(self.pixel_format, .Unsigned_Byte)
		page.sampler.filter = .Linear
		texture := draw_context_add_texture(context_, page)
		if _, err := draw_context_create_texture(context_, gpu, &texture); err != nil {
			draw_context_fail(context_, draw_error_message("Making an atlas texture failed", err))
			store_shared_destroy(&texture)
			return
		}
		self.texture = texture
	}
	texture := dynamic_texture_texture(self)
	if texture == nil {
		return
	}
	if len(self.images_to_upload) == 0 && len(self.copies) == 0 {
		return
	}
	// The padded pixels of the glyph being uploaded, reused across bins.
	padded := make([dynamic]u8, self.contents_allocator)
	defer delete(padded)
	// Other tiles can still share a failed bin on the next frame.
	zeros := make([dynamic]u8, self.contents_allocator)
	defer delete(zeros)
	uploaded := make([dynamic]Dynamic_Texture_Bin_Id, 0, len(self.images_to_upload), context.temp_allocator)
	for id, &queued in self.images_to_upload {
		rect := queued.rect
		data: []u8
		switch &pixels in queued.pixels {
		case Queued_Pixels_Transparent:
			border_only := id in self.copies
			if err := clear_bin(context_, gpu, texture, &zeros, rect, pixels.padding, border_only); err != nil {
				draw_context_fail(context_, draw_error_message("Clearing an atlas bin failed", err))
				continue
			}
			append(&uploaded, id)
			continue
		case [dynamic]u8:
			data = pixels[:]
		case Queued_Pixels_Glyph:
			pad_glyph(&pixels.glyph.bitmap, rect, pixels.padding, &padded)
			data = padded[:]
		}
		size := mln_style.Size{u32(rect.w), u32(rect.h)}
		if err := draw_context_upload_texture_region(
			context_,
			gpu,
			texture,
			data,
			texture_size(size),
			u32(rect.x),
			u32(rect.y),
		); err != nil {
			draw_context_fail(context_, draw_error_message("Uploading to an atlas texture failed", err))
			continue
		}
		append(&uploaded, id)
	}
	for id in uploaded {
		dynamic_texture_remove_upload(self, id)
	}
	if shared := draw_context_gpu_texture(context_, texture); shared != nil {
		dest := shared.id
		// Group ready copies by source texture so each producer texture
		// takes one GPU copy call (one wait, barrier/encoder, and lease).
		deferred := make(map[Dynamic_Texture_Bin_Id]Dynamic_Texture_Copy, self.contents_allocator)
		batches := make([dynamic]Copy_Batch, context.temp_allocator)
		next_copy: for id, &queued in self.copies {
			if id in self.images_to_upload {
				deferred[id] = queued
				continue
			}
			frame, ok := &queued.frame.image_frame.(Image_Frame_Texture)
			if !ok {
				dynamic_texture_copy_destroy(&queued)
				continue
			}
			for &batch in batches {
				if batch.source == frame.source {
					append(&batch.regions, ..queued.copies[:])
					append(&batch.entries, Copy_Entry{id, queued})
					continue next_copy
				}
			}
			batch := Copy_Batch {
				source  = support.arc_clone(frame.source),
				regions = slice.clone_to_dynamic(queued.copies[:], context.temp_allocator),
				entries = make([dynamic]Copy_Entry, context.temp_allocator),
			}
			append(&batch.entries, Copy_Entry{id, queued})
			append(&batches, batch)
		}
		delete(self.copies)
		self.copies = deferred
		for &batch in batches {
			if err := mln_gfx.gpu_write_texture_from_gpu(gpu, dest, batch.source, batch.regions[:]); err != nil {
				draw_context_fail(context_, draw_error_message("Copying a dynamic image failed", err))
				// Retain transient failures for retry on the next frame;
				// permanent invalid/unsupported frames would fail every frame.
				#partial switch _ in err {
				case mln_gfx.Gpu_Error_Invalid, mln_gfx.Gpu_Error_Unsupported:
				case:
					for &entry in batch.entries {
						self.copies[entry.bin] = entry.copy
						entry.copy = {}
					}
				}
			}
			for &entry in batch.entries {
				dynamic_texture_copy_destroy(&entry.copy)
			}
			support.arc_release(batch.source)
		}
	}
}

// Releases `tex_handle`'s bin; true when that was its last reference.
@(private)
dynamic_texture_remove_texture :: proc(self: ^Dynamic_Texture, tex_handle: ^Texture_Handle) -> bool {
	bin := (&self.bins[tex_handle.id]) or_return
	bin.refcount -= 1
	if bin.refcount > 0 {
		return false
	}
	alloc_id := bin.alloc_id
	delete_key(&self.bins, tex_handle.id)
	err := etagere.atlas_allocator_deallocate(&self.allocator, alloc_id)
	assert(err == "", "a bin's allocation is live") // It holds its allocation until here.
	dynamic_texture_remove_upload(self, tex_handle.id)
	dynamic_texture_remove_copies(self, tex_handle.id)
	return true
}

// Drops any queued GPU-to-GPU copies so their source textures release
// immediately on context loss.
@(private)
dynamic_texture_clear_copies :: proc(self: ^Dynamic_Texture) {
	for _, &queued in self.copies {
		dynamic_texture_copy_destroy(&queued)
	}
	clear(&self.copies)
}
