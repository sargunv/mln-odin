package mln_plugins_space

// Style images uploaded on first use and refreshed on style image changes.

import "base:runtime"
import "core:strings"
import mln_plugin "mln:plugin_sdk"

@(private)
Image :: struct {
	name:      string, // Owned.
	version:   u64,
	texture:   ^mln_plugin.Texture, // Owned.
	aspect:    f32,
	mode:      f32,
	allocator: runtime.Allocator,
}

@(private)
image_sampler :: proc(wrap_u: mln_plugin.Texture_Wrap) -> mln_plugin.Sampler_State {
	sampler := mln_plugin.SAMPLER_STATE_DEFAULT
	sampler.filter = .Linear
	sampler.wrap_u = wrap_u
	sampler.max_anisotropy = 1
	return sampler
}

// Returns the image cached in `cache` for `name`, uploading or reacquiring it
// when the name or the style image version changed; an empty `name` is one
// white texel. nil when the style has no image `name`, which also empties the
// cache. The result is borrowed from `cache`: valid until its next resolve or
// destroy. A new cache entry's name lives in `allocator`.
@(private)
image_resolve :: proc(
	cache: ^Maybe(Image),
	cx: ^mln_plugin.Prepare_Cx(struct {}),
	name: string,
	wrap_u: mln_plugin.Texture_Wrap,
	allocator := context.allocator,
) -> (
	image: ^Image,
	err: mln_plugin.Error,
) {
	version := u64(0) if name == "" else mln_plugin.prepare_cx_style_image_version(cx)
	cached, is_cached := &cache.?
	if !is_cached || cached.name != name || cached.version != version {
		texture: ^mln_plugin.Texture
		width, height: u32
		mode: f32
		if name == "" {
			res := mln_plugin.prepare_cx_resources(cx)
			texture = mln_plugin.resources_create_texture(res, .Rgba8_Unorm, image_sampler(wrap_u)) or_return
			defer if err != nil {
				mln_plugin.texture_destroy(texture)
			}
			mln_plugin.resources_write_texture(res, texture, {255, 255, 255, 255}, 1, 1) or_return
			width, height, mode = 1, 1, 0.0
		} else {
			info, has_info := mln_plugin.prepare_cx_style_image_info(cx, name)
			if !has_info {
				cache_clear(cache)
				return nil, nil
			}
			texture = mln_plugin.prepare_cx_style_image_texture(cx, name)
			if texture == nil {
				cache_clear(cache)
				return nil, nil
			}
			width, height, mode = info.width, info.height, 2.0 if info.sdf else 1.0
		}
		entry := Image {
			name      = strings.clone(name, allocator),
			version   = version,
			texture   = texture,
			aspect    = f32(width) / f32(height),
			mode      = mode,
			allocator = allocator,
		}
		cache_clear(cache)
		cache^ = entry
	}
	resolved, _ := &cache.?
	return resolved, nil
}

// Destroys the cached image, if any.
@(private = "file")
cache_clear :: proc(cache: ^Maybe(Image)) {
	if image, ok := &cache.?; ok {
		image_destroy(image)
	}
	cache^ = nil
}

@(private)
image_destroy :: proc(image: ^Image) {
	delete(image.name, image.allocator)
	mln_plugin.texture_destroy(image.texture)
	image^ = {}
}
