package mln_plugins_location_puck

import "base:runtime"
import "core:strings"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// Which image-bearing part of the puck a cached slot belongs to.
@(private)
Image_Slot :: enum u8 {
	Puck,
	Bearing,
}

// Intrinsic size and format metadata of a resolved style image.
@(private)
Image_Meta :: struct {
	width:       u32,
	height:      u32,
	pixel_ratio: f32,
	sdf:         bool,
}

@(private = "file", require_results)
image_meta_from_info :: proc(info: mln_plugin.Style_Image_Info) -> Image_Meta {
	return {width = info.width, height = info.height, pixel_ratio = info.pixel_ratio, sdf = info.sdf}
}

// Half-extents of the image in logical pixels when scaled by `scale`.
@(private, require_results)
image_meta_logical_half_size :: proc(self: Image_Meta, scale: f32) -> [2]f32 {
	factor := 0.5 * f64(support.max_num(scale, 0.0)) / f64(self.pixel_ratio)
	return {f32(f64(self.width) * factor), f32(f64(self.height) * factor)}
}

// A resolved style image's metadata and GPU texture handle. Free with
// `resolved_image_destroy`.
@(private)
Resolved_Image :: struct {
	meta:    Image_Meta,
	texture: ^mln_plugin.Texture, // Strong.
}

// Shares the texture. Free with `resolved_image_destroy`.
@(private, require_results)
resolved_image_clone :: proc(image: ^Resolved_Image) -> Resolved_Image {
	return {meta = image.meta, texture = mln_plugin.texture_clone(image.texture)}
}

@(private)
resolved_image_destroy :: proc(image: ^Resolved_Image) {
	mln_plugin.texture_destroy(image.texture)
	image^ = {}
}

// What one image slot holds: the image last looked up by `name`, or that the
// style had none. Empty is the zero value with `allocator` set, as
// `sprite_cache_default` makes it. Free with `slot_entry_destroy`.
@(private = "file")
Slot_Entry :: struct {
	name:      string, // Owned.
	version:   u64,
	resolved:  Maybe(Resolved_Image), // Owned.
	// The allocator of `name`.
	allocator: runtime.Allocator,
}

@(private = "file")
slot_entry_destroy :: proc(entry: ^Slot_Entry) {
	delete(entry.name, entry.allocator)
	slot_entry_set_resolved(entry, nil)
	entry^ = {}
}

// Keeps a copy of `name`.
@(private = "file")
slot_entry_set_name :: proc(self: ^Slot_Entry, name: string) {
	if self.name != name {
		delete(self.name, self.allocator)
		self.name = strings.clone(name, self.allocator)
	}
}

// Releases the image and keeps `resolved`, which it takes ownership of.
@(private = "file")
slot_entry_set_resolved :: proc(self: ^Slot_Entry, resolved: Maybe(Resolved_Image)) {
	if old, ok := &self.resolved.?; ok {
		resolved_image_destroy(old)
	}
	self.resolved = resolved
}

// The caller frees the result with `resolved_image_destroy`.
@(private = "file", require_results)
slot_entry_resolve :: proc(
	self: ^Slot_Entry,
	cx: ^mln_plugin.Prepare_Cx($T),
	name: string,
) -> (
	image: Resolved_Image,
	ok: bool,
) {
	if name == "" {
		if self.name != "" {
			slot_entry_clear(self)
		}
		return {}, false
	}
	version := mln_plugin.prepare_cx_style_image_version(cx)
	if self.name == name && self.version == version {
		held := (&self.resolved.?) or_return
		return resolved_image_clone(held), true
	}
	slot_entry_set_name(self, name)
	self.version = version
	info, has_info := mln_plugin.prepare_cx_style_image_info(cx, name)
	if !has_info {
		slot_entry_set_resolved(self, nil)
		return {}, false
	}
	texture := mln_plugin.prepare_cx_style_image_texture(cx, name)
	if texture == nil {
		slot_entry_set_name(self, "")
		slot_entry_set_resolved(self, nil)
		return {}, false
	}
	resolved := Resolved_Image {
		meta    = image_meta_from_info(info),
		texture = texture,
	}
	slot_entry_set_resolved(self, resolved_image_clone(&resolved))
	return resolved, true
}

// Leaves the entry as `sprite_cache_default` makes it: `allocator` stays.
@(private = "file")
slot_entry_clear :: proc(self: ^Slot_Entry) {
	slot_entry_set_name(self, "")
	self.version = 0
	slot_entry_set_resolved(self, nil)
}

@(private = "file", require_results)
slot_entry_cached_meta :: proc(self: ^Slot_Entry, name: string) -> Maybe(Image_Meta) {
	if name != "" && self.name == name {
		if resolved, ok := self.resolved.?; ok {
			return resolved.meta
		}
	}
	return nil
}

// Caches the 1×1 placeholder texture for procedural draws and the resolved
// style images for the puck and bearing slots.
//
// Made by `sprite_cache_default`, never by the zero value, whose entries have
// no allocator to keep a name in. Free with `sprite_cache_destroy`.
@(private)
Sprite_Cache :: struct {
	fallback: ^mln_plugin.Texture, // Strong.
	puck:     Slot_Entry, // Owned.
	bearing:  Slot_Entry, // Owned.
}

// An empty cache whose entries keep their names in memory from `allocator`.
// Free with `sprite_cache_destroy`.
@(private, require_results)
sprite_cache_default :: proc(allocator := context.allocator) -> Sprite_Cache {
	return {puck = {allocator = allocator}, bearing = {allocator = allocator}}
}

@(private)
sprite_cache_destroy :: proc(cache: ^Sprite_Cache) {
	mln_plugin.texture_destroy(cache.fallback)
	slot_entry_destroy(&cache.puck)
	slot_entry_destroy(&cache.bearing)
	cache^ = {}
}

// The caller frees the result with `resolved_image_destroy`.
@(private, require_results)
sprite_cache_resolve :: proc(
	self: ^Sprite_Cache,
	cx: ^mln_plugin.Prepare_Cx($T),
	slot: Image_Slot,
	name: string,
) -> (
	image: Resolved_Image,
	ok: bool,
) {
	switch slot {
	case .Puck:
		return slot_entry_resolve(&self.puck, cx, name)
	case .Bearing:
		return slot_entry_resolve(&self.bearing, cx, name)
	}
	return {}, false
}

// Releases cached style-image handles while keeping the 1×1 fallback texture.
@(private)
sprite_cache_clear_images :: proc(self: ^Sprite_Cache) {
	slot_entry_clear(&self.puck)
	slot_entry_clear(&self.bearing)
}

// Metadata cached during the last `prepare` for `slot` if `name` matches.
@(private, require_results)
sprite_cache_cached_meta :: proc(self: ^Sprite_Cache, slot: Image_Slot, name: string) -> Maybe(Image_Meta) {
	switch slot {
	case .Puck:
		return slot_entry_cached_meta(&self.puck, name)
	case .Bearing:
		return slot_entry_cached_meta(&self.bearing, name)
	}
	return nil
}

// Returns a 1×1 opaque white texture bound on procedural draws so slot 0
// always has a valid texture binding. The caller frees it with
// `mln_plugin.texture_destroy`.
@(private)
sprite_cache_fallback :: proc(
	self: ^Sprite_Cache,
	cx: ^mln_plugin.Prepare_Cx($T),
) -> (
	texture: ^mln_plugin.Texture,
	err: mln_plugin.Error,
) {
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
	return mln_plugin.texture_clone(self.fallback), nil
}
