package mln_plugins_particles

import "base:runtime"
import "core:slice"
import "core:strings"
import mln_plugin "mln:plugin_sdk"

// The four corners of a unit particle quad (`[-1, 1]²`), ordered to match
// `mln_plugin.resources_quad_indexes` (`[0, 2, 1, 1, 2, 3]`).
@(private)
QUAD_CORNERS :: [4][2]i16{{-1, -1}, {1, -1}, {-1, 1}, {1, 1}}

// Lazily allocated 4-vertex unit quad shared across draws of a layer instance.
// The zero value allocates on first use. Free with `unit_quad_destroy`.
@(private)
Unit_Quad :: struct {
	vertices: ^mln_plugin.Vertex_Buffer, // Owned.
}

@(private)
unit_quad_destroy :: proc(quad: ^Unit_Quad) {
	mln_plugin.vertex_buffer_destroy(quad.vertices)
	quad^ = {}
}

// Returns the shared unit quad vertex buffer, creating it on first use.
// Borrowed: valid while `self` lives.
@(private)
unit_quad_get_or_init :: proc(
	self: ^Unit_Quad,
	res: ^mln_plugin.Resources,
) -> (
	vertices: ^mln_plugin.Vertex_Buffer,
	err: mln_plugin.Error,
) {
	if self.vertices == nil {
		corners := QUAD_CORNERS
		self.vertices = mln_plugin.resources_create_vertices(
			res,
			slice.to_bytes(corners[:]),
			len(QUAD_CORNERS),
			size_of([2]i16),
		) or_return
	}
	return self.vertices, nil
}

// Resolved sprite texture binding and natural aspect ratio (`width / height`).
// Free with `sprite_binding_destroy`.
@(private)
Sprite_Binding :: struct {
	mode:    Sprite_Mode,
	texture: ^mln_plugin.Texture, // Strong.
	aspect:  f32,
}

@(private)
sprite_binding_destroy :: proc(binding: ^Sprite_Binding) {
	mln_plugin.texture_destroy(binding.texture)
	binding^ = {}
}

// Caches the GPU texture bound at `sprite_tex`: a 1×1 placeholder when no
// image is configured, or the uploaded style image when `particle-image` is
// set and present in the style image store.
//
// Made by `sprite_cache_default`, never by the zero value, which has no
// allocator to keep a name in. Free with `sprite_cache_destroy`.
@(private)
Sprite_Cache :: struct {
	fallback:       ^mln_plugin.Texture, // Strong.
	loaded_name:    string, // Owned.
	loaded_version: u64,
	loaded_mode:    Maybe(Sprite_Mode),
	loaded_aspect:  f32,
	loaded_texture: ^mln_plugin.Texture, // Strong.
	// The allocator of `loaded_name`.
	allocator:      runtime.Allocator,
}

// An empty cache that keeps its name in memory from `allocator`. Free with
// `sprite_cache_destroy`.
@(private, require_results)
sprite_cache_default :: proc(allocator := context.allocator) -> Sprite_Cache {
	return {allocator = allocator}
}

@(private)
sprite_cache_destroy :: proc(cache: ^Sprite_Cache) {
	mln_plugin.texture_destroy(cache.fallback)
	delete(cache.loaded_name, cache.allocator)
	mln_plugin.texture_destroy(cache.loaded_texture)
	cache^ = {}
}

// Keeps a copy of `name`.
@(private = "file")
sprite_cache_set_loaded_name :: proc(cache: ^Sprite_Cache, name: string) {
	delete(cache.loaded_name, cache.allocator)
	cache.loaded_name = strings.clone(name, cache.allocator) if name != "" else ""
}

// Destroys the texture it replaces. Takes ownership of `texture`.
@(private = "file")
sprite_cache_set_loaded_texture :: proc(cache: ^Sprite_Cache, texture: ^mln_plugin.Texture) {
	mln_plugin.texture_destroy(cache.loaded_texture)
	cache.loaded_texture = texture
}

// Resolves the sprite binding for `image_name`.
//
// - Empty `image_name`: returns a `.Procedural` binding with aspect `1.0`.
// - Non-empty `image_name` present in the style image store: resolves on
//   version change and returns an `.Rgba` or `.Sdf` binding with
//   `width / height`.
// - Non-empty `image_name` missing or still loading: `ok` is false, so
//   the layer draws nothing instead of falling back to procedural circles.
//
// The caller frees `binding` with `sprite_binding_destroy`.
@(private)
sprite_cache_resolve :: proc(
	self: ^Sprite_Cache,
	cx: ^mln_plugin.Prepare_Cx($T),
	image_name: string,
) -> (
	binding: Sprite_Binding,
	ok: bool,
	err: mln_plugin.Error,
) {
	if image_name != "" {
		version := mln_plugin.prepare_cx_style_image_version(cx)
		if self.loaded_name == image_name && self.loaded_version == version {
			mode, has_mode := self.loaded_mode.?
			if !has_mode || self.loaded_texture == nil {
				return {}, false, nil
			}
			return {mode = mode, texture = mln_plugin.texture_clone(self.loaded_texture), aspect = self.loaded_aspect},
				true,
				nil
		}
		info, has_info := mln_plugin.prepare_cx_style_image_info(cx, image_name)
		if !has_info {
			sprite_cache_set_loaded_name(self, image_name)
			self.loaded_version = version
			sprite_cache_set_loaded_texture(self, nil)
			self.loaded_mode = nil
			return {}, false, nil
		}
		tex := mln_plugin.prepare_cx_style_image_texture(cx, image_name)
		if tex == nil {
			sprite_cache_set_loaded_name(self, "")
			sprite_cache_set_loaded_texture(self, nil)
			self.loaded_mode = nil
			return {}, false, nil
		}
		aspect := f32(info.width) / f32(info.height)
		mode := Sprite_Mode.Sdf if info.sdf else Sprite_Mode.Rgba
		sprite_cache_set_loaded_name(self, image_name)
		self.loaded_version = version
		self.loaded_mode = mode
		self.loaded_aspect = aspect
		sprite_cache_set_loaded_texture(self, mln_plugin.texture_clone(tex))
		return {mode = mode, texture = tex, aspect = aspect}, true, nil
	}

	if self.fallback == nil {
		res := mln_plugin.prepare_cx_resources(cx)
		sampler := mln_plugin.Sampler_State {
			filter         = .Nearest,
			wrap_u         = .Clamp,
			wrap_v         = .Clamp,
			max_anisotropy = 1,
		}
		tex := mln_plugin.resources_create_texture(res, .Rgba8_Unorm, sampler) or_return
		defer if err != nil {
			mln_plugin.texture_destroy(tex)
		}
		mln_plugin.resources_write_texture(res, tex, {255, 255, 255, 255}, 1, 1) or_return
		self.fallback = tex
	}
	return {mode = .Procedural, texture = mln_plugin.texture_clone(self.fallback), aspect = 1.0}, true, nil
}
