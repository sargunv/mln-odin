package mln_engine

import "core:slice"

import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// Where images and glyphs are in an atlas.

// A rectangle of an atlas, in pixels.
// derive(Wire)
Rect_U16 :: struct {
	x: u16,
	y: u16,
	w: u16,
	h: u16,
}

// An image's place in an atlas. Free it with `image_position_destroy`.
// derive(Wire)
Image_Position :: struct {
	padded_rect:     Rect_U16,
	pixel_ratio:     f32,
	sdf:             bool,
	// Whether the image can change while it stays in place.
	dynamic_:        bool,
	// The highest scale that the image serves: of all but a sprite provider's
	// that it can make denser, the highest there is.
	max_scale:       u8,
	stretch_x:       [dynamic]mln_style.Image_Stretch, // Owned.
	stretch_y:       [dynamic]mln_style.Image_Stretch, // Owned.
	content:         Maybe(mln_style.Image_Content),
	text_fit_width:  Maybe(mln_style.Text_Fit),
	text_fit_height: Maybe(mln_style.Text_Fit),
}

// The texels of padding around an image in its atlas.
IMAGE_POSITION_PADDING :: u16(1)

// The position of `image` at `rect` of its atlas, padding included. Copies the
// image's stretches: returns memory from `allocator`; free it with
// `image_position_destroy`.
@(require_results)
image_position_make :: proc(
	rect: Rect_U16,
	image: ^mln_style.Style_Image,
	allocator := context.allocator,
) -> Image_Position {
	return {
		padded_rect = rect,
		pixel_ratio = image.pixel_ratio,
		sdf = image.sdf,
		dynamic_ = mln_style.style_image_is_dynamic(image),
		max_scale = max(u8),
		stretch_x = slice.clone_to_dynamic(image.stretch_x[:], allocator),
		stretch_y = slice.clone_to_dynamic(image.stretch_y[:], allocator),
		content = image.content,
		text_fit_width = image.text_fit_width,
		text_fit_height = image.text_fit_height,
	}
}

// Returns memory from `allocator`; free it with `image_position_destroy`.
@(require_results)
image_position_clone :: proc(self: ^Image_Position, allocator := context.allocator) -> Image_Position {
	position := self^
	position.stretch_x = slice.clone_to_dynamic(self.stretch_x[:], allocator)
	position.stretch_y = slice.clone_to_dynamic(self.stretch_y[:], allocator)
	return position
}

// Frees the stretches, with their own allocator.
image_position_destroy :: proc(self: ^Image_Position) {
	delete(self.stretch_x)
	delete(self.stretch_y)
	self^ = {}
}

@(require_results)
image_position_equal :: proc(a, b: ^Image_Position) -> bool {
	// Compared as copies: through two pointers to one place, a NaN equals
	// itself.
	a_content, b_content := a.content, b.content
	return(
		a.padded_rect == b.padded_rect &&
		a.pixel_ratio == b.pixel_ratio &&
		a.sdf == b.sdf &&
		a.dynamic_ == b.dynamic_ &&
		a.max_scale == b.max_scale &&
		slice.equal(a.stretch_x[:], b.stretch_x[:]) &&
		slice.equal(a.stretch_y[:], b.stretch_y[:]) &&
		a_content == b_content &&
		a.text_fit_width == b.text_fit_width &&
		a.text_fit_height == b.text_fit_height \
	)
}

// The top-left corner inside the padding.
@(require_results)
image_position_tl :: proc(self: ^Image_Position) -> [2]u16 {
	return {self.padded_rect.x + IMAGE_POSITION_PADDING, self.padded_rect.y + IMAGE_POSITION_PADDING}
}

// The bottom-right corner inside the padding.
@(require_results)
image_position_br :: proc(self: ^Image_Position) -> [2]u16 {
	return {
		self.padded_rect.x + self.padded_rect.w - IMAGE_POSITION_PADDING,
		self.padded_rect.y + self.padded_rect.h - IMAGE_POSITION_PADDING,
	}
}

// The top-left and the bottom-right corners inside the padding.
@(require_results)
image_position_tlbr :: proc(self: ^Image_Position) -> [4]u16 {
	tl := image_position_tl(self)
	br := image_position_br(self)
	return {tl[0], tl[1], br[0], br[1]}
}

// Whether a sprite provider can supply a denser raster of this image.
@(require_results)
image_position_is_scalable :: proc(self: ^Image_Position) -> bool {
	return self.max_scale != max(u8)
}

// The image's size in pixels: its texels inside the padding, over its
// pixel ratio.
@(require_results)
image_position_display_size :: proc(self: ^Image_Position) -> [2]f32 {
	return {
		f32(i32(self.padded_rect.w) - i32(IMAGE_POSITION_PADDING) * 2) / self.pixel_ratio,
		f32(i32(self.padded_rect.h) - i32(IMAGE_POSITION_PADDING) * 2) / self.pixel_ratio,
	}
}

// The places of the images of a layout, by id. An owner of one frees it with
// `image_positions_destroy`: its ids and stretches come from the map's own
// allocator.
Image_Positions :: map[string]Image_Position

// Frees the ids, the positions and the map, all with the map's own allocator.
image_positions_destroy :: proc(self: ^Image_Positions) {
	allocator := map_allocator(self^)
	for id, &position in self {
		delete(id, allocator)
		image_position_destroy(&position)
	}
	delete(self^)
	self^ = nil
}

// Writes the entries in the order of their ids. A field's
// `wire:"with=image_positions"` names this proc and `image_positions_read`:
// mln_wire's `sorted_map` procs can't reach this package's
// `image_position_write`.
image_positions_write :: proc(self: ^Image_Positions, w: ^mln_wire.Writer) {
	Entry :: struct {
		id:       string,
		position: ^Image_Position,
	}
	entries := make([dynamic]Entry, 0, len(self), context.temp_allocator)
	for id, &position in self {
		append(&entries, Entry{id, &position})
	}
	support.sort_unstable_by(entries[:], proc(a, b: Entry) -> bool {return a.id < b.id})
	count := len(entries)
	mln_wire.int_write(&count, w)
	for &entry in entries {
		mln_wire.string_write(&entry.id, w)
		image_position_write(entry.position, w)
	}
}

// Reads what `image_positions_write` wrote, into a map from `context.allocator`.
image_positions_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Image_Positions {
	len_ := mln_wire.reader_length(r) or_return
	positions := make(Image_Positions, len_)
	defer if !ok {
		image_positions_destroy(&positions)
	}
	for _ in 0 ..< len_ {
		id := mln_wire.string_read(string, r) or_return
		position, position_ok := image_position_read(Image_Position, r)
		if !position_ok {
			delete(id)
			return
		}
		if old, found := &positions[id]; found {
			delete(id)
			image_position_destroy(old)
			old^ = position
		} else {
			positions[id] = position
		}
	}
	return positions, true
}
