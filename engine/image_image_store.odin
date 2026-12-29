package mln_engine

import "base:runtime"
import "core:slice"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// The style's images, on the render thread, owned by the orchestrator. Tiles
// don't register with it: a tile waiting for images asks it to `resolve`
// them again after it changes (`revision`). An image missing once the sprite
// loaded is asked for with `styleimagemissing`, and resolves as missing in
// the next update, once the app has had its frame to add it.

// How many bytes of the images an app adds for the missing-image event of
// `Renderer_Event` the store holds before it asks for unused ones to go. An
// average sprite image is about 2 kB at pixel ratio 1, and 8 kB at 2.
@(private)
DEFAULT_ON_DEMAND_IMAGES_CACHE_SIZE: int : 100 * 8192

// What a layout uses an image as.
// derive(Wire)
Image_Store_Image_Type :: enum u8 {
	Icon,
	Pattern,
}

// Images by id: owned keys and strong references. Make one with
// `image_map_make`; free it with `mln_style.sorted_map_destroy`.
//
// A `Sorted_Map` rather than a `map`:
// `dynamic_texture_atlas_upload_icons_and_patterns` reserves atlas space in
// iteration order, and a `map`'s order changes from process to process, which
// would move icons in the atlas and change rendered pixels between runs.
@(private)
Image_Map :: mln_style.Sorted_Map(string, ^mln_style.Style_Image)

// An empty map, whose hooks free a key and release an image. A `Sorted_Map`
// runs them with `context.allocator` set to its own, so the keys must come from
// `allocator`.
@(private, require_results)
image_map_make :: proc(allocator := context.allocator) -> Image_Map {
	return mln_style.sorted_map_make(
		string,
		^mln_style.Style_Image,
		destroy_id,
		proc(image: ^^mln_style.Style_Image) {support.arc_release(image^)},
		allocator = allocator,
	)
}

// Drops an id that a container of this file owns, with the container's
// allocator as `context.allocator`.
@(private = "file")
destroy_id :: proc(id: ^string) {
	delete(id^)
}

// Takes ownership of `ids`, which came from `allocator`, as the block does.
@(private = "file", require_results)
available_images_create :: proc(
	ids: mln_style.Sorted_Set(string),
	allocator: runtime.Allocator,
) -> ^mln_style.Shared_Sorted_Set(string) {
	return support.arc_create(
		mln_style.Shared_Sorted_Set(string){sorted_set = ids},
		mln_style.shared_sorted_set_destroy,
		allocator,
	)
}

// The copy `support.arc_make_unique` makes of ids that a layout still shares,
// from the allocator of `src`'s block.
@(private = "file", require_results)
available_images_clone :: proc(src: ^mln_style.Shared_Sorted_Set(string)) -> ^mln_style.Shared_Sorted_Set(string) {
	clone_id :: proc(id: ^string, allocator: runtime.Allocator) -> string {
		return strings.clone(id^, allocator)
	}
	allocator := src.arc.allocator
	return available_images_create(mln_style.sorted_set_clone(&src.sorted_set, clone_id, allocator), allocator)
}

// The bytes of the image's static pixels, 0 for a dynamic image.
@(private = "file", require_results)
pixel_bytes :: proc(image: ^mln_style.Style_Image) -> int {
	pixels := mln_style.style_image_pixels(image)
	return mln_style.bitmap_image_bytes(pixels) if pixels != nil else 0
}

// The images that a layout uses, by id. The keys and the map come from one
// allocator; free it with `image_dependencies_destroy`.
@(private)
Image_Dependencies :: map[string]Image_Store_Image_Type

// Asks for the image `id`, as `kind`, unless it is asked for. Copies `id` into
// the map's own memory.
@(private)
image_dependencies_need :: proc(self: ^Image_Dependencies, id: string, kind: Image_Store_Image_Type) {
	if id not_in self {
		self[strings.clone(id, map_allocator(self^))] = kind
	}
}

// Frees the ids and the map, which came from `allocator`.
@(private)
image_dependencies_destroy :: proc(self: ^Image_Dependencies, allocator := context.allocator) {
	for id in self {
		delete(id, allocator)
	}
	delete(self^)
	self^ = nil
}

// One wait for images, across the resolves it takes.
@(private)
Image_Wait :: struct {
	// The update in which the wait found images missing and asked for them.
	asked: Maybe(u64),
}

// What a tile's image dependencies resolved to. A requested image absent
// from both is missing. Free it with `resolved_images_destroy`.
@(private)
Resolved_Images :: struct {
	icons:    Image_Map, // Owned.
	patterns: Image_Map, // Owned.
}

@(private)
resolved_images_destroy :: proc(self: ^Resolved_Images) {
	mln_style.sorted_map_destroy(&self.icons)
	mln_style.sorted_map_destroy(&self.patterns)
}

// The style's images. Make one with `image_store_default`; free it with
// `image_store_destroy`.
Image_Store :: struct {
	// Whether the sprite loaded: before, a missing image may still come
	// with it.
	loaded:                      bool,
	images:                      Image_Map, // Owned.
	frames:                      ^Shared_Image_Frames, // Strong, never nil.
	// The keys of `images`.
	available_images:            ^mln_style.Shared_Sorted_Set(string), // Strong, never nil.
	// The images asked for with `styleimagemissing`, which the app may add
	// and the store asks it to remove once no tile uses them.
	requested:                   mln_style.Sorted_Set(string), // Owned.
	// The bytes of the requested images the app added.
	requested_images_cache_size: int,
	// The update each image was last asked for in.
	asked:                       mln_style.Sorted_Map(string, u64), // Owned.
	// The orchestrator's updates, counted.
	update:                      u64,
	// Whether this update asked for an image.
	asked_this_update:           bool,
	revision:                    u64,
	// Monotonic version incremented only when images are added, updated,
	// removed, or cleared (used by plugins to detect CPU image changes).
	images_version:              u64,
	// What the store reported since its owner last took it: the images it
	// asked the app for and the ones it asks the app to remove. What an event
	// owns comes from `support.process_allocator()`, as `Renderer_Event` says.
	events:                      [dynamic]Renderer_Event, // Owned.
	// What the containers and their strings are from.
	allocator:                   runtime.Allocator,
}

// A store without images, whose sprite hasn't loaded. Its memory comes from
// `allocator`; free it with `image_store_destroy`.
@(require_results)
image_store_default :: proc(allocator := context.allocator) -> Image_Store {
	return {
		images = image_map_make(allocator),
		frames = shared_image_frames_create(make(Image_Frames, allocator), allocator),
		available_images = available_images_create(
			mln_style.sorted_set_make(string, destroy_id, allocator = allocator),
			allocator,
		),
		requested = mln_style.sorted_set_make(string, destroy_id, allocator = allocator),
		asked = mln_style.sorted_map_make(string, u64, destroy_id, nil, allocator = allocator),
		events = make([dynamic]Renderer_Event, allocator),
		allocator = allocator,
	}
}

image_store_destroy :: proc(self: ^Image_Store) {
	mln_style.sorted_map_destroy(&self.images)
	support.arc_release(self.frames)
	support.arc_release(self.available_images)
	mln_style.sorted_set_destroy(&self.requested)
	mln_style.sorted_map_destroy(&self.asked)
	support.destroy_list(&self.events, renderer_event_destroy)
	self^ = {}
}

// Starts an update: the images asked for in the last one now resolve as
// missing if the app didn't add them.
@(private)
image_store_begin_update :: proc(self: ^Image_Store) {
	self.update += 1
	asked := self.asked_this_update
	self.asked_this_update = false
	if asked {
		self.revision += 1
	}
}

// Takes a new strong reference to `frames`.
@(private)
image_store_set_frames :: proc(self: ^Image_Store, frames: ^Shared_Image_Frames) {
	old := self.frames
	self.frames = support.arc_clone(frames)
	support.arc_release(old)
}

@(private)
image_store_clear_frames :: proc(self: ^Image_Store) {
	old := self.frames
	self.frames = shared_image_frames_create(make(Image_Frames, self.allocator), self.allocator)
	support.arc_release(old)
}

@(private)
image_store_set_loaded :: proc(self: ^Image_Store, loaded: bool) {
	if self.loaded != loaded {
		self.loaded = loaded
		self.revision += 1
	}
}

@(private)
image_store_dump_debug_logs :: proc(self: ^Image_Store) {
	support.log_event(.Info, LOG_TARGET_GENERAL, "Images", {"loaded", self.loaded})
}

// The image `id`, or nil. Borrowed: valid until the store changes; a keeper
// takes a reference with `support.arc_clone`.
@(require_results)
image_store_image :: proc(self: ^Image_Store, id: string) -> ^mln_style.Style_Image {
	image, ok := mln_style.sorted_map_get(&self.images, id)
	return image^ if ok else nil
}

// Takes ownership of `image`, a strong reference.
@(private)
image_store_add_image :: proc(self: ^Image_Store, image: ^mln_style.Style_Image) {
	assert(!mln_style.sorted_map_contains_key(&self.images, image.id))
	if mln_style.sorted_set_contains(&self.requested, image.id) {
		self.requested_images_cache_size += pixel_bytes(image)
	}
	available := support.arc_make_unique(&self.available_images, available_images_clone)
	mln_style.sorted_set_insert(&available.sorted_set, strings.clone(image.id, available.arc.allocator))
	mln_style.entry_or_insert(mln_style.sorted_map_entry(&self.images, strings.clone(image.id, self.allocator)), image)
	self.revision += 1
	self.images_version += 1
}

// Replaces an image; true when the tiles that use it need a relayout:
// the update changed something a layout keeps of the image besides its
// pixels. Otherwise the atlas patches its bins. Takes ownership of `image`, a
// strong reference.
@(private)
image_store_update_image :: proc(self: ^Image_Store, image: ^mln_style.Style_Image) -> bool {
	old_image := image_store_image(self, image.id)
	assert(old_image != nil, "an update of an image that the store lacks")
	if old_image == nil {
		support.arc_release(image)
		return false
	}
	size_changed := mln_style.style_image_size(old_image) != mln_style.style_image_size(image)
	layout_changed :=
		size_changed ||
		old_image.sdf != image.sdf ||
		old_image.pixel_ratio != image.pixel_ratio ||
		!slice.equal(old_image.stretch_x[:], image.stretch_x[:]) ||
		!slice.equal(old_image.stretch_y[:], image.stretch_y[:]) ||
		old_image.content != image.content ||
		old_image.text_fit_width != image.text_fit_width ||
		old_image.text_fit_height != image.text_fit_height
	if mln_style.sorted_set_contains(&self.requested, image.id) {
		old_bytes := pixel_bytes(old_image)
		new_bytes := pixel_bytes(image)
		self.requested_images_cache_size = self.requested_images_cache_size - old_bytes + new_bytes
	}
	old, _ := mln_style.sorted_map_insert(&self.images, strings.clone(image.id, self.allocator), image)
	support.arc_release(old)
	self.revision += 1
	self.images_version += 1
	return layout_changed
}

@(private)
image_store_remove_image :: proc(self: ^Image_Store, id: string) {
	image, ok := mln_style.sorted_map_remove(&self.images, id)
	assert(ok, "a removal of an image that the store lacks")
	if !ok {
		return
	}
	defer support.arc_release(image)
	if mln_style.sorted_set_remove(&self.requested, id) {
		self.requested_images_cache_size -= pixel_bytes(image)
	}
	available := support.arc_make_unique(&self.available_images, available_images_clone)
	mln_style.sorted_set_remove(&available.sorted_set, id)
	self.revision += 1
	self.images_version += 1
}

// The images of `wants`, once each is there or known missing. Until
// then `ok` is false: before the sprite loads, a missing image may still come
// with it; after, the store asks for it and waits an update for the app
// to add it. Returns memory from `allocator`; free it with
// `resolved_images_destroy`.
@(private, require_results)
image_store_resolve :: proc(
	self: ^Image_Store,
	wants: ^Image_Dependencies,
	wait: ^Image_Wait,
	allocator := context.allocator,
) -> (
	resolved: Resolved_Images,
	ok: bool,
) {
	missing := make([dynamic]string, context.temp_allocator)
	for id in wants {
		if !mln_style.sorted_map_contains_key(&self.images, id) {
			append(&missing, id)
		}
	}
	if len(missing) != 0 {
		if !self.loaded {
			return
		}
		if asked, waiting := wait.asked.?; waiting {
			// The app had its update to add them.
			if asked >= self.update {
				return
			}
		} else {
			support.sort_unstable(missing[:])
			for id in missing {
				mln_style.sorted_set_insert(&self.requested, strings.clone(id, self.allocator))
				// Once per update, however many tiles miss it.
				last, was_asked := mln_style.sorted_map_insert(
					&self.asked,
					strings.clone(id, self.allocator),
					self.update,
				)
				if !was_asked || last != self.update {
					append(&self.events, Renderer_Event(strings.clone(id, support.process_allocator())))
				}
			}
			wait.asked = self.update
			self.asked_this_update = true
			return
		}
	}

	resolved = {
		icons    = image_map_make(allocator),
		patterns = image_map_make(allocator),
	}
	for id, kind in wants {
		if image := image_store_image(self, id); image != nil {
			images := &resolved.icons if kind == .Icon else &resolved.patterns
			mln_style.sorted_map_insert(images, strings.clone(id, allocator), support.arc_clone(image))
		}
	}
	return resolved, true
}

// Asks the app to remove the requested images that it added and that
// no tile uses: none of `used`, which it borrows.
@(private)
image_store_reduce_memory_use :: proc(self: ^Image_Store, used: ^map[string]struct{}) {
	allocator := support.process_allocator()
	unused := make([dynamic]string, allocator)
	for id in mln_style.sorted_set_iter(&self.requested) {
		if mln_style.sorted_map_contains_key(&self.images, id) && id not_in used {
			append(&unused, strings.clone(id, allocator))
		}
	}
	if len(unused) != 0 {
		append(&self.events, Renderer_Event(unused))
	}
}

// Whether the requested images the app added take more than
// `DEFAULT_ON_DEMAND_IMAGES_CACHE_SIZE` bytes, so that
// `image_store_reduce_memory_use` should run.
@(private, require_results)
image_store_exceeds_cache_size_limit :: proc(self: ^Image_Store) -> bool {
	return self.requested_images_cache_size > DEFAULT_ON_DEMAND_IMAGES_CACHE_SIZE
}

@(private)
image_store_clear :: proc(self: ^Image_Store) {
	mln_style.sorted_map_clear(&self.images)
	image_store_clear_frames(self)
	old := self.available_images
	self.available_images = available_images_create(
		mln_style.sorted_set_make(string, destroy_id, allocator = self.allocator),
		self.allocator,
	)
	support.arc_release(old)
	mln_style.sorted_set_clear(&self.requested)
	self.requested_images_cache_size = 0
	mln_style.sorted_map_clear(&self.asked)
	self.loaded = false
	self.revision += 1
	self.images_version += 1
}
