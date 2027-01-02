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

// How a layout or a layer uses an image: `image_request` and
// `image_request_placed_icon` make one.
// derive(Wire)
@(private)
Image_Request :: struct {
	icon:           bool,
	pattern:        bool,
	// Only placement can say whether any of these uses are visible.
	placement_only: bool,
	// The highest physical scale that a tile draws the image at, a bucket of
	// `raster_scale_bucket`. Only a sprite provider's image has more than one.
	scale:          u8,
}

// A use as `kind` at the scale 1.
@(private, require_results)
image_request :: proc(kind: Image_Store_Image_Type) -> Image_Request {
	return {icon = kind == .Icon, pattern = kind == .Pattern, scale = 1}
}

// A use as an icon whose visibility placement reports.
@(private, require_results)
image_request_placed_icon :: proc(scale: u8) -> Image_Request {
	return {icon = true, placement_only = true, scale = scale}
}

// The request for what `a` and `b` ask for.
@(private, require_results)
image_request_merge :: proc(a, b: Image_Request) -> Image_Request {
	return {
		icon = a.icon || b.icon,
		pattern = a.pattern || b.pattern,
		placement_only = a.placement_only && b.placement_only,
		scale = max(a.scale, b.scale),
	}
}

// Whether `request` asks for all that `other` does.
@(private, require_results)
image_request_covers :: proc(request, other: Image_Request) -> bool {
	return image_request_merge(request, other) == request
}

// Adds `image` to the maps of the kinds that `request` uses it as, each with
// a reference of its own.
@(private)
image_request_insert :: proc(request: Image_Request, image: ^mln_style.Style_Image, icons, patterns: ^Image_Map) {
	if request.icon {
		mln_style.sorted_map_insert(icons, strings.clone(image.id, icons.allocator), support.arc_clone(image))
	}
	if request.pattern {
		mln_style.sorted_map_insert(patterns, strings.clone(image.id, patterns.allocator), support.arc_clone(image))
	}
}

// The images that a layout uses, by id. The keys and the map come from one
// allocator; free it with `image_dependencies_destroy`.
@(private)
Image_Dependencies :: map[string]Image_Request

// Asks for the image `id` as `request` says, with what is asked for already.
// Copies `id` into the map's own memory.
@(private)
image_dependencies_need :: proc(self: ^Image_Dependencies, id: string, request: Image_Request) {
	if asked, ok := &self[id]; ok {
		asked^ = image_request_merge(asked^, request)
	} else {
		self[strings.clone(id, map_allocator(self^))] = request
	}
}

// Asks for the image `id` as an icon, unless it is asked for. Copies `id` into
// the map's own memory.
@(private)
image_dependencies_add_icon :: proc(self: ^Image_Dependencies, id: string) {
	if id not_in self {
		self[strings.clone(id, map_allocator(self^))] = image_request(.Icon)
	}
}

// Frees the ids, which came from the map's allocator, and keeps the map.
@(private)
image_dependencies_clear :: proc(self: ^Image_Dependencies) {
	for id in self {
		delete(id, map_allocator(self^))
	}
	clear(self)
}

// Frees the ids and the map, with the map's own allocator.
@(private)
image_dependencies_destroy :: proc(self: ^Image_Dependencies) {
	image_dependencies_clear(self)
	delete(self^)
	self^ = nil
}

// A set of image ids that owns them. Free it with `image_names_destroy`.
Image_Names :: map[string]struct{}

// Copies `name`, unless the set has it.
image_names_add :: proc(self: ^Image_Names, name: string) {
	if name not_in self {
		self[strings.clone(name, map_allocator(self^))] = {}
	}
}

@(private)
image_names_clear :: proc(self: ^Image_Names) {
	for name in self {
		delete(name, map_allocator(self^))
	}
	clear(self)
}

@(private)
image_names_destroy :: proc(self: ^Image_Names) {
	image_names_clear(self)
	delete(self^)
	self^ = nil
}

// One wait for images, across the resolves it takes. Free it with
// `image_wait_destroy`.
@(private)
Image_Wait :: struct {
	// The update in which the wait found images missing and asked for them.
	asked:   Maybe(u64),
	sprites: Sprites_Wait, // Owned.
}

@(private)
image_wait_destroy :: proc(self: ^Image_Wait) {
	sprites_wait_destroy(&self.sprites)
	self^ = {}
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
	// The images of sprite plugins and fonts; nil for a style without their collections.
	// An image of `images` hides one of the same id here.
	sprites:                     ^Sprites, // Owned.
	frames:                      ^Shared_Image_Frames, // Strong, never nil.
	// The sprite plugins' images that changed since the store's owner last took
	// them (`image_store_take_changes`).
	changes:                     Image_Names, // Owned.
	// The ids of the images that there are, sprite plugins' included.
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
		changes = make(Image_Names, allocator),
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
	sprites_destroy(self.sprites)
	image_names_destroy(&self.changes)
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
	if image, ok := mln_style.sorted_map_get(&self.images, id); ok {
		return image^
	}
	if entry := sprites_entry(self.sprites, id); entry != nil {
		return entry.image
	}
	return nil
}

// Whether `id` is of a sprite plugin's collection.
@(require_results)
image_store_owns_sprite :: proc(self: ^Image_Store, id: string) -> bool {
	return sprites_owns(self.sprites, id)
}

// Whether a layer that asks for `id` at `scale` outside the tiles' layouts has
// to wait for a sprite plugin. `new_demand`: the layers didn't ask for it
// before, so that one that was missing is tried again.
@(private, require_results)
image_store_needs_sprite :: proc(self: ^Image_Store, id: string, scale: u8, new_demand: bool) -> bool {
	return(
		sprites_owns(self.sprites, id) &&
		!mln_style.sorted_map_contains_key(&self.images, id) &&
		(new_demand || !mln_style.sorted_set_contains(&self.requested, id)) &&
		sprites_needs(self.sprites, id, scale) \
	)
}

// Whether the sprite `id` failed in a way that another try may mend.
@(private, require_results)
image_store_retryable_sprite :: proc(self: ^Image_Store, id: string) -> bool {
	if mln_style.sorted_map_contains_key(&self.images, id) {
		return false
	}
	entry := sprites_entry(self.sprites, id)
	if entry == nil {
		return false
	}
	failure, failed := entry.failure.?
	return failed && failure.revision != SPRITE_FAILURE_PERMANENT
}

// Gives up the sprite `id`, whose first frame failed to draw: it is missing
// from now on.
@(private)
image_store_reject_sprite :: proc(self: ^Image_Store, id: string) {
	if self.sprites == nil {
		return
	}
	sprites_reject(self.sprites, id)
	available := support.arc_make_unique(&self.available_images, available_images_clone)
	mln_style.sorted_set_remove(&available.sorted_set, id)
	self.images_version += 1
	self.revision += 1
	image_names_add(&self.changes, id)
}

// Takes the sprite plugins' collections of `sprites`, which it borrows, in
// place of the style's before. The ids of the images that the tiles lay out
// again for; free the result with `image_names_destroy`.
@(private, require_results)
image_store_set_sprites :: proc(self: ^Image_Store, sprites: []mln_style.Sprite, registry: ^Registry) -> Image_Names {
	changed := make(Image_Names, self.allocator)
	typed := false
	for sprite in sprites {
		_, is_sheet := sprite.source.(string)
		typed ||= !is_sheet
	}
	if !typed && self.sprites == nil {
		return changed
	}
	if self.sprites != nil {
		available := support.arc_make_unique(&self.available_images, available_images_clone)
		for id in self.sprites.entries {
			if !mln_style.sorted_map_contains_key(&self.images, id) {
				mln_style.sorted_set_remove(&available.sorted_set, id)
				image_names_add(&changed, id)
			}
		}
		sprites_destroy(self.sprites)
		self.sprites = nil
	}
	if typed {
		self.sprites = sprites_create(sprites, registry, self.allocator)
		requested := mln_style.sorted_set_make(string, destroy_id, allocator = self.allocator)
		for id in mln_style.sorted_set_iter(&self.requested) {
			if mln_style.sorted_map_contains_key(&self.images, id) {
				mln_style.sorted_set_insert(&requested, strings.clone(id, self.allocator))
			}
			image_names_add(&changed, id)
		}
		mln_style.sorted_set_destroy(&self.requested)
		self.requested = requested
	}
	self.revision += 1
	self.images_version += 1
	return changed
}

// Drops the preparations that no layout waits for.
@(private)
image_store_sweep_sprites :: proc(self: ^Image_Store) {
	if sprites_sweep(self.sprites) {
		self.revision += 1
	}
}

// Asks the sprite plugins for the images of `wants` that they have yet to make, and
// draws those that are text with the faces of `glyphs`. `settled` is false until each
// is there or failed. `failed` then has the files of font faces that didn't load, so
// that the caller asks again once one does; free it with `mln_style.sorted_set_destroy`.
@(private, require_results)
image_store_request_sprites :: proc(
	self: ^Image_Store,
	wants: ^Image_Dependencies,
	wait: ^Image_Wait,
	resources: ^Layer_Resource_Store,
	cx: ^Load_Cx,
	glyphs: ^Glyph_Store,
	glyph_wait: ^Glyph_Wait,
) -> (
	failed: Glyph_Ranges,
	settled: bool,
) {
	if self.sprites == nil {
		return {}, true
	}
	texts := glyph_image_batch_make(context.temp_allocator)
	waiting := sprites_request(self.sprites, wants, &self.images, &wait.sprites, resources, cx, glyphs, &texts)
	if len(texts.requests) == 0 {
		return {}, !waiting
	}
	resolved := glyph_store_resolve(
		glyphs,
		&texts.dependencies,
		glyph_wait,
		cx.file_source,
		cx.inbox,
		.Sprite,
		self.allocator,
	) or_return
	defer resolved_glyphs_destroy(&resolved)
	for &request in texts.requests {
		output, drawn := glyph_image_request_draw(&request, &resolved, self.allocator)
		if !drawn && glyph_ranges_has_stack(&resolved.failed, &request.stack) {
			continue
		}
		self.revision += 1
		if sprites_publish_text(self.sprites, request.id, request.scale, output if drawn else nil) == nil {
			image_store_sprite_made(self, request.id)
		}
	}
	if waiting {
		return
	}
	failed, resolved.failed = resolved.failed, {}
	return failed, true
}

// Takes note that the sprite `id` has an image, or another.
@(private = "file")
image_store_sprite_made :: proc(self: ^Image_Store, id: string) {
	mln_style.sorted_set_remove(&self.requested, id)
	self.images_version += 1
	available := support.arc_make_unique(&self.available_images, available_images_clone)
	mln_style.sorted_set_insert(&available.sorted_set, strings.clone(id, available.arc.allocator))
	image_names_add(&self.changes, id)
}

// Tells the layouts that use `page` which scales its images satisfy. Whether a
// sprite stays at a lower scale than `wants` has for it, because it failed at
// that one: its old pixels serve this layout only.
@(private, require_results)
image_store_record_scales :: proc(self: ^Image_Store, wants: ^Image_Dependencies, page: ^Image_Page) -> bool {
	if self.sprites == nil {
		return false
	}
	failed := false
	for id, want in wants {
		entry := sprites_entry(self.sprites, id)
		if entry == nil || mln_style.sorted_map_contains_key(&self.images, id) {
			continue
		}
		failed ||= entry.scale < want.scale
		for positions in ([2]^Image_Positions{&page.icons, &page.patterns}) {
			if position, ok := &positions[id]; ok {
				position.max_scale = max(entry.scale, want.scale)
			}
		}
	}
	return failed
}

// The sprites that the renderer draws, or nil for none. Borrowed: valid until
// the store changes.
@(private, require_results)
image_store_producers :: proc(self: ^Image_Store) -> ^map[string]struct{} {
	return &self.sprites.producers if self.sprites != nil && len(self.sprites.producers) > 0 else nil
}

// What draws the sprite `id`, or nil for an image that isn't drawn. Borrowed:
// valid until the store changes.
@(private, require_results)
image_store_recipe :: proc(self: ^Image_Store, id: string) -> ^Sprite_Recipe {
	if mln_style.sorted_map_contains_key(&self.images, id) {
		return nil
	}
	entry := sprites_entry(self.sprites, id)
	if entry == nil {
		return nil
	}
	recipe, _ := &entry.recipe.?
	return recipe
}

// The caller owns the map: free it with `image_names_destroy`.
@(private, require_results)
image_store_take_changes :: proc(self: ^Image_Store) -> Image_Names {
	changes := self.changes
	self.changes = make(Image_Names, self.allocator)
	return changes
}

// Takes in what a sprite plugin made. Takes ownership of `reply`.
@(private)
image_store_receive_sprite :: proc(self: ^Image_Store, reply: Sprite_Reply) {
	reply := reply
	defer sprite_reply_destroy(&reply)
	if self.sprites == nil {
		return
	}
	received, err := sprites_receive(self.sprites, &reply)
	if !received {
		return
	}
	self.revision += 1
	id := reply.input.id
	if err != nil {
		// Optional images use the missing-image event. A resource error would abort a
		// still render.
		error_text := strings.builder_make(context.temp_allocator)
		mln_style.error_format(&error_text, err)
		support.log_event(
			.Warn,
			LOG_TARGET_STYLE,
			"Failed to draw sprite image",
			{"id", support.Str(id)},
			{"error", strings.to_string(error_text)},
		)
		return
	}
	if mln_style.sorted_map_contains_key(&self.images, id) {
		return
	}
	image_store_sprite_made(self, id)
}

// Takes ownership of `image`, a strong reference.
@(private)
image_store_add_image :: proc(self: ^Image_Store, image: ^mln_style.Style_Image) {
	assert(!mln_style.sorted_map_contains_key(&self.images, image.id))
	sprites_cancel(self.sprites, image.id)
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
	known, has_image := mln_style.sorted_map_get(&self.images, image.id)
	assert(has_image, "an update of an image that the store lacks")
	if !has_image {
		support.arc_release(image)
		return false
	}
	old_image := known^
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
	// A sprite of the same id shows again.
	if image_store_image(self, id) == nil {
		available := support.arc_make_unique(&self.available_images, available_images_clone)
		mln_style.sorted_set_remove(&available.sorted_set, id)
	}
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
		if image_store_image(self, id) == nil {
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
	for id, want in wants {
		if image := image_store_image(self, id); image != nil {
			image_request_insert(want, image, &resolved.icons, &resolved.patterns)
		}
	}
	return resolved, true
}

// Drops the sprite plugins' images that no tile or layer uses, and asks the app
// to remove the requested images that it added and that none uses: none of
// `used`, which it borrows.
@(private)
image_store_reduce_memory_use :: proc(self: ^Image_Store, used: ^map[string]struct{}) {
	if self.sprites != nil {
		for id in sprites_unused(self.sprites, used) {
			if !mln_style.sorted_map_contains_key(&self.images, id) {
				mln_style.sorted_map_remove(&self.asked, id)
				mln_style.sorted_set_remove(&self.requested, id)
				if mln_style.sorted_set_contains(&self.available_images.sorted_set, id) {
					available := support.arc_make_unique(&self.available_images, available_images_clone)
					mln_style.sorted_set_remove(&available.sorted_set, id)
					self.revision += 1
					self.images_version += 1
				}
			}
			sprites_remove(self.sprites, id)
		}
	}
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

// Whether the requested images that the app added and the sprite plugins' take
// more than `DEFAULT_ON_DEMAND_IMAGES_CACHE_SIZE` bytes, so that
// `image_store_reduce_memory_use` should run.
@(private, require_results)
image_store_exceeds_cache_size_limit :: proc(self: ^Image_Store) -> bool {
	sprite_bytes := self.sprites.bytes if self.sprites != nil else 0
	return self.requested_images_cache_size + sprite_bytes > DEFAULT_ON_DEMAND_IMAGES_CACHE_SIZE
}

@(private)
image_store_clear :: proc(self: ^Image_Store) {
	mln_style.sorted_map_clear(&self.images)
	sprites_destroy(self.sprites)
	self.sprites = nil
	changed := image_store_take_changes(self)
	image_names_destroy(&changed)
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
