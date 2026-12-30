package mln_engine

import "base:intrinsics"
import "core:fmt"
import "core:sync"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// The id after the last one that a DEM's image got.
@(private = "file")
next_id: u64 = 1 // atomic

@(private = "file")
next_image_id :: proc() -> u64 {
	return sync.atomic_add_explicit(&next_id, 1, .Relaxed)
}

// A raster-dem tile's elevations, a two-pixel border on each side. It reads
// back only as `dem_data_make` can make it (`dem_data_from_parts`).
//
// Copy one with `dem_data_clone`; free it with `dem_data_destroy`. Crosses
// threads.
DEM_Data :: struct {
	dim:               i32,
	stride:            i32,
	encoding:          mln_style.Raster_Encoding,
	// `dem_data_range`, once read: only the terrain reads it, so a map without
	// terrain never decodes its DEM tiles' heights. The first reader sets
	// `range`, under `range_once`; nil until then.
	range_once:        sync.Once,
	range:             Maybe([2]f32),
	// `dem_data_height_limit`, once read. The first reader sets `height_limit`,
	// under `height_limit_once`, which a backfill resets.
	height_limit_once: sync.Once,
	height_limit:      f32,
	// The bordered image. A later backfill copies it first if it is shared.
	image:             ^mln_style.Shared_Premultiplied_Image, // Strong.
	// Monotonic identity of `image`'s contents, bumped on creation and any
	// border backfill that changes pixels.
	image_id:          u64,
}

// Shares the image, and keeps a range and height limit that were read. Free it with
// `dem_data_destroy`.
@(require_results)
dem_data_clone :: proc(self: ^DEM_Data) -> DEM_Data {
	cloned := DEM_Data {
		dim      = self.dim,
		stride   = self.stride,
		encoding = self.encoding,
		image    = support.arc_clone(self.image),
		image_id = self.image_id,
	}
	// What the copy has read is what this one has.
	if sync.atomic_load_explicit(&self.range_once.done, .Acquire) {
		cloned.range = self.range
		cloned.range_once = {
			done = true,
		}
	}
	if sync.atomic_load_explicit(&self.height_limit_once.done, .Acquire) {
		cloned.height_limit = self.height_limit
		cloned.height_limit_once = {
			done = true,
		}
	}
	return cloned
}

// Releases the image.
dem_data_destroy :: proc(self: ^DEM_Data) {
	support.arc_release(self.image)
	self^ = {}
}

// impl(Wire)
dem_data_write :: proc(self: ^DEM_Data, w: ^mln_wire.Writer) {
	mln_wire.i32_write(&self.dim, w)
	mln_wire.i32_write(&self.stride, w)
	mln_style.raster_encoding_write(&self.encoding, w)
	mln_style.bitmap_image_write(&self.image.premultiplied_image, w)
}

// The DEM read, its image from `context.allocator`; it fails (`ok = false`)
// for data that `dem_data_make` can't make.
// impl(Wire)
dem_data_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == DEM_Data {
	dim := mln_wire.i32_read(i32, r) or_return
	stride := mln_wire.i32_read(i32, r) or_return
	encoding := mln_style.raster_encoding_read(mln_style.Raster_Encoding, r) or_return
	image := mln_style.bitmap_image_read(mln_style.Premultiplied_Image, r) or_return
	dem, err := dem_data_from_parts(dim, stride, encoding, image)
	if err != nil {
		mln_wire.reader_fail(r, "DEM data that `new` can't make")
		return
	}
	return dem, true
}

// A 4-byte pixel at pixel index `i`.
@(private = "file")
dem_data_pixel :: proc(data: []u8, i: int) -> [4]u8 {
	return {data[i * 4], data[i * 4 + 1], data[i * 4 + 2], data[i * 4 + 3]}
}

@(private = "file")
set_pixel :: proc(data: []u8, i: int, value: [4]u8) {
	value := value
	copy(data[i * 4:i * 4 + 4], value[:])
}

// Width of the border on each side of the tile's own `dim × dim` pixels.
// Two pixels give hillshade's 3×3 Sobel kernel a one-pixel slope border
// around the tile so linear sampling interpolates seamlessly across tile
// boundaries.
DEM_DATA_BORDER :: i32(2)

// Decodes a DEM image with `encoding`; an error (in temp memory) if the image
// isn't square. Copies `image`. Returns memory from `allocator`; free it with
// `dem_data_destroy`.
@(private)
dem_data_make :: proc(
	image: ^mln_style.Premultiplied_Image,
	encoding: mln_style.Raster_Encoding,
	allocator := context.allocator,
) -> (
	dem: DEM_Data,
	err: Maybe(string),
) {
	dim := i32(image.size.height)
	if image.size.height != image.size.width {
		return {}, "raster-dem tiles must be square."
	}
	border := int(DEM_DATA_BORDER)
	// Extra border pixels per row/column for border backfilling on either edge.
	stride := dim + 2 * DEM_DATA_BORDER
	out := mln_style.bitmap_image_make(mln_style.Premultiplied, {u32(stride), u32(stride)}, allocator)

	row_bytes := int(dim) * 4
	stride_u := int(stride)
	dim_u := int(dim)
	for y in 0 ..< dim_u {
		dest := ((y + border) * stride_u + border) * 4
		source := y * row_bytes
		copy(out.data[dest:dest + row_bytes], image.data[source:source + row_bytes])
	}

	// Initially populate the border around the image with the nearest
	// interior pixel until neighboring tiles load and backfill it.
	if dim_u > 0 {
		data := out.data[:]
		for y in 0 ..< dim_u {
			row_offset := stride_u * (y + border)
			left := dem_data_pixel(data, row_offset + border)
			right := dem_data_pixel(data, row_offset + border + dim_u - 1)
			for b in 0 ..< border {
				set_pixel(data, row_offset + b, left)
				set_pixel(data, row_offset + border + dim_u + b, right)
			}
		}

		row_stride_bytes := stride_u * 4
		top_src := border * row_stride_bytes
		bottom_src := (border + dim_u - 1) * row_stride_bytes
		for b in 0 ..< border {
			// top horizontal border with corners
			copy(data[b * row_stride_bytes:], data[top_src:top_src + row_stride_bytes])
			// bottom horizontal border with corners
			copy(data[(border + dim_u + b) * row_stride_bytes:], data[bottom_src:bottom_src + row_stride_bytes])
		}
	}

	return DEM_Data {
			dim = dim,
			stride = stride,
			encoding = encoding,
			image = mln_style.shared_premultiplied_image_create(out, allocator),
			image_id = next_image_id(),
		},
		nil
}

// A DEM as another `DEM_Data` was (its members), as it reads back.
// Fails (with text in temp memory) unless the image is `stride` by `stride`
// pixels with `stride == dim + 2 * DEM_DATA_BORDER` and `dim >= 0`, as
// `dem_data_make` makes them. The sizes are checked without overflow. Takes
// ownership of `image`, which a failure frees. Returns memory from
// `allocator`; free it with `dem_data_destroy`.
@(private = "file")
dem_data_from_parts :: proc(
	dim: i32,
	stride: i32,
	encoding: mln_style.Raster_Encoding,
	image: mln_style.Premultiplied_Image,
	allocator := context.allocator,
) -> (
	dem: DEM_Data,
	err: Maybe(string),
) {
	image := image
	defer if err != nil {
		mln_style.bitmap_image_destroy(&image)
	}
	side, ok := support.try_int_cast(u32, stride)
	if !ok {
		return {}, fmt.tprintf("a DEM stride of %d", stride)
	}
	area, area_overflow := intrinsics.overflow_mul(u64(side), u64(side))
	bytes_, bytes_overflow := intrinsics.overflow_mul(area, 4)
	padded, padded_overflow := intrinsics.overflow_add(dim, 2 * DEM_DATA_BORDER)
	if dim < 0 ||
	   padded_overflow ||
	   padded != stride ||
	   image.size != {side, side} ||
	   area_overflow ||
	   bytes_overflow ||
	   bytes_ != u64(len(image.data)) {
		text := fmt.tprintf(
			"a %dx%d DEM image of %d bytes for dim %d, stride %d",
			image.size.width,
			image.size.height,
			len(image.data),
			dim,
			stride,
		)
		return {}, text
	}
	return DEM_Data {
			dim = dim,
			stride = stride,
			encoding = encoding,
			image = mln_style.shared_premultiplied_image_create(image, allocator),
			image_id = next_image_id(),
		},
		nil
}

// The lowest and highest elevation of the tile's own pixels, without
// the border, in meters; 0 for a DEM of no pixels. Decoded on the first
// call.
@(private)
dem_data_range :: proc(self: ^DEM_Data) -> (low, high: f32) {
	sync.once_do(&self.range_once, proc(data: rawptr) {
			dem := (^DEM_Data)(data)
			unpack := dem_unpack_of(dem.encoding)
			dim, stride, border := int(dem.dim), int(dem.stride), int(DEM_DATA_BORDER)
			pixels := dem.image.premultiplied_image.data[:]
			range: Maybe([2]f32)
			for y in 0 ..< dim {
				row := (y + border) * stride + border
				for x in 0 ..< dim {
					height := dem_unpack_decode(&unpack, dem_data_pixel(pixels, row + x))
					if so_far, ok := range.?; ok {
						range = [2]f32{support.min_num(so_far[0], height), support.max_num(so_far[1], height)}
					} else {
						range = [2]f32{height, height}
					}
				}
			}
			dem.range = range.? or_else [2]f32{0.0, 0.0}
		}, self)
	range := self.range.? or_else [2]f32{0.0, 0.0}
	return range[0], range[1]
}

// The largest absolute height that a sample can read, in meters, including the
// border even after the neighbor that filled it has left the cover. Decoded on the
// first call.
@(private, require_results)
dem_data_height_limit :: proc(self: ^DEM_Data) -> f32 {
	sync.once_do(
		&self.height_limit_once,
		proc(data: rawptr) {
			dem := (^DEM_Data)(data)
			low, high := dem_data_range(dem)
			limit := support.max_num(abs(low), abs(high))
			unpack := dem_unpack_of(dem.encoding)
			stride, border := int(dem.stride), int(DEM_DATA_BORDER)
			pixels := dem.image.premultiplied_image.data[:]
			for y in 0 ..< stride {
				// The first and last rows are all border.
				right := stride - border if y >= border && y < stride - border else border
				for span in ([2][2]int{{0, border}, {right, stride}}) {
					for x in span[0] ..< span[1] {
						height := dem_unpack_decode(&unpack, dem_data_pixel(pixels, y * stride + x))
						limit = support.max_num(limit, abs(height))
					}
				}
			}
			dem.height_limit = limit
		},
		self,
	)
	return self.height_limit
}

// The index of the pixel at `x`, `y` of the bordered image, each from
// `-DEM_DATA_BORDER` to `dim + DEM_DATA_BORDER - 1`.
@(private = "file")
dem_data_idx :: proc(self: ^DEM_Data, x, y: i32) -> int {
	assert(x >= -DEM_DATA_BORDER)
	assert(x < self.dim + DEM_DATA_BORDER)
	assert(y >= -DEM_DATA_BORDER)
	assert(y < self.dim + DEM_DATA_BORDER)
	return int((y + DEM_DATA_BORDER) * self.stride + (x + DEM_DATA_BORDER))
}

// This proc takes the `DEM_Data` from a neighboring tile and
// backfills the edge/corner data in order to create a two-pixel
// "buffer" of image data around the tile. This lets hillshade compute
// Sobel derivatives at a one-pixel border around the tile so linear
// filtering interpolates seamlessly across tile boundaries.
//
// Returns `true` if any border pixel changed; when the border already
// matches the neighbor, avoids copy-on-write cloning the image.
@(private)
dem_data_backfill_border :: proc(self: ^DEM_Data, border_tile_data: ^DEM_Data, dx, dy: i8) -> bool {
	o := border_tile_data

	// Tiles from the same source should always be of the same
	// dimensions. Where they aren't (tiles of different sizes, or an
	// empty one from a corrupt image), the border stays as it is.
	if self.dim != o.dim || self.dim == 0 {
		return false
	}

	// Determine the pixel range to backfill based on which corner/edge
	// `border_tile_data` represents. For example, dx = -1, dy = -1
	// represents the upper left corner of the base tile, so we backfill
	// the 2×2 block at coordinates (-2..0, -2..0).
	dim := self.dim
	border :: DEM_DATA_BORDER
	span :: proc(d: i8, dim: i32) -> (from, to: i32) {
		switch d {
		case -1:
			return -border, 0
		case 1:
			return dim, dim + border
		}
		return 0, dim
	}
	x_min, x_max := span(dx, dim)
	y_min, y_max := span(dy, dim)

	ox := -i32(dx) * dim
	oy := -i32(dy) * dim
	// Clamp into the neighbor's interior so a 1×1 DEM still fills both
	// border rings from the neighbor's single pixel rather than its border.
	neighbor_pixel :: proc(o: ^DEM_Data, x, y, ox, oy: i32) -> [4]u8 {
		nx := clamp(x + ox, 0, o.dim - 1)
		ny := clamp(y + oy, 0, o.dim - 1)
		return dem_data_pixel(o.image.premultiplied_image.data[:], dem_data_idx(o, nx, ny))
	}

	assert(dem_data_idx(self, x_min, y_min) <= dem_data_idx(self, x_max - 1, y_max - 1))
	stride := self.stride
	changed := false
	scan: for y in y_min ..< y_max {
		for x in x_min ..< x_max {
			dst := int((y + border) * stride + (x + border))
			value := neighbor_pixel(o, x, y, ox, oy)
			if dem_data_pixel(self.image.premultiplied_image.data[:], dst) != value {
				changed = true
				break scan
			}
		}
	}
	if !changed {
		return false
	}
	image := support.arc_make_unique(&self.image, mln_style.shared_premultiplied_image_clone)
	for y in y_min ..< y_max {
		for x in x_min ..< x_max {
			value := neighbor_pixel(o, x, y, ox, oy)
			set_pixel(image.premultiplied_image.data[:], int((y + border) * stride + (x + border)), value)
		}
	}
	self.height_limit_once = {}
	self.image_id = next_image_id()
	return true
}

when ODIN_TEST {
	// The height in meters of the pixel at `x`, `y`, each from
	// `-DEM_DATA_BORDER` to `dim + DEM_DATA_BORDER - 1`, the border's
	// included.
	@(private, require_results)
	dem_data_get :: proc(self: ^DEM_Data, x, y: i32) -> f32 {
		unpack := dem_unpack_of(self.encoding)
		return dem_unpack_decode(
			&unpack,
			dem_data_pixel(self.image.premultiplied_image.data[:], dem_data_idx(self, x, y)),
		)
	}
}
