package mln_engine

import "base:intrinsics"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// The renderer's textures. Each is a `Texture2_D` in the context's store,
// which its owner and the draws that bind it hold as a `Texture`.

// The image a texture's next upload writes. Free it with
// `texture_image_destroy`.
@(private)
Texture_Image :: union #no_nil {
	^mln_style.Shared_Premultiplied_Image, // Strong.
	Texture_Image_Raster,
	Texture_Image_Texels,
}

// A raster image, which the texture shares with its tile. Owned.
@(private)
Texture_Image_Raster :: distinct Raster_Image

// Texels of the texture's format, of the size.
@(private)
Texture_Image_Texels :: struct {
	texels: [dynamic]u8, // Owned.
	size:   mln_gfx.Size,
}

@(private = "file")
texture_image_size :: proc(self: ^Texture_Image) -> mln_gfx.Size {
	switch &image in self {
	case ^mln_style.Shared_Premultiplied_Image:
		return texture_size(image.premultiplied_image.size)
	case Texture_Image_Raster:
		return texture_size(raster_image_size((^Raster_Image)(&image)))
	case Texture_Image_Texels:
		return image.size
	}
	return {}
}

@(private)
texture_image_destroy :: proc(self: ^Texture_Image) {
	switch &image in self {
	case ^mln_style.Shared_Premultiplied_Image:
		support.arc_release(image)
	case Texture_Image_Raster:
		raster_image_destroy((^Raster_Image)(&image))
	case Texture_Image_Texels:
		delete(image.texels)
	}
	self^ = {}
}

// A texture of the renderer: its size, format and sampler state, the image it
// waits to upload, and once made, a texture of the backend's `Gpu`, which the
// texture lets go of when it replaces it or is destroyed, and which bindings
// made of it hold until they go. The context changes it.
//
// Free it with `texture2_d_destroy`.
@(private)
Texture2_D :: struct {
	read_only:     bool,
	texture:       Shared_Gpu_Texture, // Strong. nil until made.
	size:          mln_gfx.Size,
	format:        mln_gfx.Texture_Format,
	render_target: bool,
	// Whether it is made with a full chain of mip levels.
	mipmapped:     bool,
	sampler:       mln_gfx.Sampler_State,
	// The context's sampler of `sampler`, once a draw bound it.
	sampler_id:    Maybe(mln_gfx.Sampler_Id),
	// The image the next upload writes.
	image:         Maybe(Texture_Image), // Owned.
}

// An RGBA texture without a size.
@(private)
TEXTURE2_D_DEFAULT :: Texture2_D {
	format  = .Rgba8_Unorm,
	sampler = mln_gfx.SAMPLER_STATE_DEFAULT,
}

// Gives up the backend's texture, then the image.
@(private)
texture2_d_destroy :: proc(self: ^Texture2_D) {
	texture2_d_release(self)
	if image, ok := &self.image.?; ok {
		texture_image_destroy(image)
	}
	self^ = {}
}

// The backend's texture, nil until it is made.
@(private, require_results)
texture2_d_id :: proc(self: ^Texture2_D) -> Maybe(mln_gfx.Texture_Id) {
	return self.texture.id if self.texture != nil else nil
}

// Sets the size the texture is made with. A texture made with another
// size goes. That of one that draws bind is set through the context
// (`draw_context_set_texture_size`), as are its format and its sampler.
@(private)
texture2_d_set_size :: proc(self: ^Texture2_D, size: mln_gfx.Size) {
	if size != self.size {
		texture2_d_release(self)
		self.size = size
	}
}

// Sets the format the texture is made with. A texture made with
// another format goes.
@(private)
texture2_d_set_format :: proc(self: ^Texture2_D, format: mln_gfx.Texture_Format) {
	if format != self.format {
		texture2_d_release(self)
		self.format = format
	}
}

@(private)
texture2_d_set_sampler_id :: proc(self: ^Texture2_D, sampler: mln_gfx.Sampler_Id) {
	self.sampler_id = sampler
}

// Whether the texture has an image to upload.
@(private)
texture2_d_has_image :: proc(self: ^Texture2_D) -> bool {
	return self.image != nil
}

// Makes the backend's texture of the size and format set through `gpu`
// and `device`, unless it is made. Fails for an empty size.
@(private)
texture2_d_create :: proc(
	self: ^Texture2_D,
	gpu: ^mln_gfx.Gpu,
	device: ^Resources_Device,
) -> (
	texture: mln_gfx.Texture_Id,
	err: mln_gfx.Gpu_Error,
) {
	if self.texture != nil {
		return self.texture.id, nil
	}
	desc := mln_gfx.Texture_Desc {
		label = "render target" if self.render_target else "texture",
		size = self.size,
		format = self.format,
		usage = {sampled = true, render_target = self.render_target, copy_src = self.render_target},
		mipmapped = self.mipmapped,
		sample_count = 1,
	}
	made := resources_device_texture(device, gpu, &desc, texture2_d_bytes(self)) or_return
	id := made.id
	self.texture = support.arc_create(made, gpu_texture_destroy, device.allocator)
	return id, nil
}

// Writes `data`, the texels of a texture of `size` in rows from the top,
// to the whole texture, first making it of that size, and then its mips
// from them if it has any. Empty `data` leaves the texels unspecified,
// and an empty size makes no texture. Fails while a pass is open for a
// texture with mips, as making them does.
@(private)
texture2_d_upload_data :: proc(
	self: ^Texture2_D,
	gpu: ^mln_gfx.Gpu,
	device: ^Resources_Device,
	data: []u8,
	size: mln_gfx.Size,
) -> mln_gfx.Gpu_Error {
	texture2_d_set_size(self, size)
	if mln_gfx.size_is_empty(size) {
		return nil
	}
	texture := texture2_d_create(self, gpu, device) or_return
	if len(data) == 0 {
		return nil
	}
	write(gpu, &device.stats, texture, data, {x = 0, y = 0, size = size}) or_return
	return mln_gfx.gpu_generate_mipmaps(gpu, texture) if self.mipmapped else nil
}

// Writes `data`, the texels of a region of `size` in rows from the top,
// at `x`, `y` of the texture, first making it.
@(private)
texture2_d_upload_sub_region :: proc(
	self: ^Texture2_D,
	gpu: ^mln_gfx.Gpu,
	device: ^Resources_Device,
	data: []u8,
	size: mln_gfx.Size,
	x, y: u32,
) -> mln_gfx.Gpu_Error {
	if mln_gfx.size_is_empty(size) {
		return nil
	}
	texture := texture2_d_create(self, gpu, device) or_return
	region := mln_gfx.Texture_Region {
		x    = x,
		y    = y,
		size = size,
	}
	return write(gpu, &device.stats, texture, data, region)
}

// Writes the image `texture2_d_set_image` set, if any.
@(private)
texture2_d_upload :: proc(self: ^Texture2_D, gpu: ^mln_gfx.Gpu, device: ^Resources_Device) -> mln_gfx.Gpu_Error {
	image, ok := self.image.?
	if !ok {
		return nil
	}
	if texels, is_texels := image.(Texture_Image_Texels); is_texels {
		// The texels may be the only copy of what they hold, so a write that
		// fails keeps them for the next.
		texture2_d_upload_data(self, gpu, device, texels.texels[:], texels.size) or_return
		self.image = nil
		texture_image_destroy(&image)
		return nil
	}
	self.image = nil
	defer texture_image_destroy(&image)
	pixels: ^mln_style.Shared_Premultiplied_Image
	#partial switch taken in image {
	case ^mln_style.Shared_Premultiplied_Image:
		pixels = taken
	case Texture_Image_Raster:
		switch image in Raster_Image(taken) {
		case ^mln_style.Shared_Premultiplied_Image:
			pixels = image
		case ^mln_wire.Host_Bitmap:
			return texture2_d_upload_bitmap(self, gpu, device, image)
		}
	}
	if pixels == nil {
		return nil
	}
	return texture2_d_upload_pixels(self, gpu, device, &pixels.premultiplied_image)
}

// Writes `image` to the whole texture as `texture2_d_upload_data` does, unless
// it has no pixels. Fails for pixels that don't fill the image.
@(private = "file")
texture2_d_upload_pixels :: proc(
	self: ^Texture2_D,
	gpu: ^mln_gfx.Gpu,
	device: ^Resources_Device,
	image: ^mln_style.Premultiplied_Image,
) -> mln_gfx.Gpu_Error {
	if mln_style.size_is_empty(image.size) || len(image.data) == 0 {
		return nil
	}
	return texture2_d_upload_data(self, gpu, device, image.data[:], texture_size(image.size))
}

// Writes `bitmap` to the whole texture, first making it of its size, and then its
// mips from it if it has any. Fails for a bitmap that was transferred away.
@(private = "file")
texture2_d_upload_bitmap :: proc(
	self: ^Texture2_D,
	gpu: ^mln_gfx.Gpu,
	device: ^Resources_Device,
	bitmap: ^mln_wire.Host_Bitmap,
) -> mln_gfx.Gpu_Error {
	size := mln_gfx.Size{bitmap.width, bitmap.height}
	texture2_d_set_size(self, size)
	if mln_gfx.size_is_empty(size) {
		return nil
	}
	texture := texture2_d_create(self, gpu, device) or_return
	if bitmap.bitmap == {} {
		return mln_gfx.Gpu_Error_Invalid("an image bitmap that is gone")
	}
	mln_gfx.gpu_write_texture_from_bitmap(gpu, texture, 0, 0, bitmap.bitmap) or_return
	device.stats.num_texture_updates += 1
	device.stats.texture_update_bytes += u64(size.width) * u64(size.height) * 4
	return mln_gfx.gpu_generate_mipmaps(gpu, texture) if self.mipmapped else nil
}

// The texture a draw binds, made through `gpu` and holding its image.
@(private)
texture2_d_bind :: proc(
	self: ^Texture2_D,
	gpu: ^mln_gfx.Gpu,
	device: ^Resources_Device,
) -> (
	texture: mln_gfx.Texture_Id,
	err: mln_gfx.Gpu_Error,
) {
	texture2_d_upload(self, gpu, device) or_return
	return texture2_d_create(self, gpu, device)
}

// The bytes the texture takes, its mip levels' included, saturating.
@(private)
texture2_d_bytes :: proc(self: ^Texture2_D) -> int {
	bytes_ := texture_level_bytes(self.size, self.format)
	// The levels below the first add up to a third of it.
	return intrinsics.saturating_add(bytes_, bytes_ / 3) if self.mipmapped else bytes_
}

// The bytes of one level of `size` texels of `format`, saturating.
@(private, require_results)
texture_level_bytes :: proc(size: mln_gfx.Size, format: mln_gfx.Texture_Format) -> int {
	texel := mln_gfx.texture_format_bytes_per_texel(format) or_else 4
	return int(min(u128(size.width) * u128(size.height) * u128(texel), u128(max(int))))
}

// Lets go of the backend's texture, which goes once the bindings made
// of it do.
@(private = "file")
texture2_d_release :: proc(self: ^Texture2_D) {
	texture := self.texture
	self.texture = nil
	support.arc_release(texture)
}

// Makes the texture with a full chain of mip levels, or with one. A
// texture made otherwise goes.
@(private)
texture2_d_set_mipmapped :: proc(self: ^Texture2_D, mipmapped: bool) {
	if mipmapped != self.mipmapped {
		texture2_d_release(self)
		self.mipmapped = mipmapped
	}
}

// Sets how shaders sample the texture, with an anisotropy of at least 1.
@(private)
texture2_d_set_sampler :: proc(self: ^Texture2_D, sampler: mln_gfx.Sampler_State) {
	sampler := sampler
	sampler.max_anisotropy = max(sampler.max_anisotropy, 1)
	if sampler != self.sampler {
		self.sampler = sampler
		self.sampler_id = nil
	}
}

// Sets the RGBA image the next upload writes, and the texture's size to
// the image's, of a texture that no draw binds yet: that of one that draws bind is
// set through the context (`draw_context_set_texture_image`). Takes ownership of
// `image`.
@(private)
texture2_d_set_image :: proc(self: ^Texture2_D, image: Maybe(Texture_Image)) {
	image := image
	if new_image, ok := &image.?; ok {
		texture2_d_set_size(self, texture_image_size(new_image))
		texture2_d_set_format(self, .Rgba8_Unorm)
	}
	replaced := self.image
	self.image = image
	if old_image, ok := &replaced.?; ok {
		texture_image_destroy(old_image)
	}
}

// Sets the texels, of the texture's format, that the next upload writes, and the
// texture's size to `size`, of a texture that no draw binds yet. Takes ownership
// of `texels`.
@(private)
texture2_d_set_texels :: proc(self: ^Texture2_D, texels: [dynamic]u8, size: mln_gfx.Size) {
	texture2_d_set_size(self, size)
	replaced := self.image
	self.image = Texture_Image_Texels{texels, size}
	if old_image, ok := &replaced.?; ok {
		texture_image_destroy(old_image)
	}
}

// Writes `data` to `region` of `texture` through `gpu`, and counts the
// write in `stats`.
@(private = "file")
write :: proc(
	gpu: ^mln_gfx.Gpu,
	stats: ^mln_gfx.Rendering_Stats,
	texture: mln_gfx.Texture_Id,
	data: []u8,
	region: mln_gfx.Texture_Region,
) -> mln_gfx.Gpu_Error {
	mln_gfx.gpu_write_texture(gpu, texture, region, data) or_return
	stats.num_texture_updates += 1
	stats.texture_update_bytes += u64(len(data))
	return nil
}

// The size of a texture of an image of `size`.
@(private, require_results)
texture_size :: proc(size: mln_style.Size) -> mln_gfx.Size {
	return {size.width, size.height}
}
