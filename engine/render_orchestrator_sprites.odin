package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "core:time"
import mln_gfx "mln:gfx"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"

// The images that sprite plugins draw: the renderer owns the plugins' instances
// and the last complete picture of each. They draw after the layers' draws are
// prepared, which may happen twice where a multisampled target can't be made.

// The sprites that the renderer draws. Free it with `sprite_producers_destroy`.
@(private)
Sprite_Producers :: struct {
	entries:   map[string]Sprite_Producer, // Owned, keys and values.
	// The images that the frame shows.
	active:    Image_Names, // Owned.
	// What the frame's layers ask for outside their tiles' layouts.
	wants:     Image_Dependencies, // Owned.
	allocator: runtime.Allocator,
}

// What the renderer has of one sprite. Free it with `sprite_producer_destroy`.
@(private)
Sprite_Producer :: struct {
	registration: ^mln_style.Style_Image, // Strong.
	renderer:     ^Sprite_Renderer, // Owned. nil until the first frame.
	group:        Group, // Owned.
	picture:      Maybe(Sprite_Frame), // Owned.
	// The standalone texture that was last filled.
	sample:       Maybe(Texture_Key),
	// When the next frame is due.
	next:         Repaint,
}

// Returns memory from `allocator`; free it with `sprite_producers_destroy`.
@(private, require_results)
sprite_producers_make :: proc(allocator := context.allocator) -> Sprite_Producers {
	return {
		entries = make(map[string]Sprite_Producer, allocator),
		active = make(Image_Names, allocator),
		wants = make(Image_Dependencies, allocator),
		allocator = allocator,
	}
}

@(private)
sprite_producers_destroy :: proc(self: ^Sprite_Producers) {
	sprite_producers_clear(self)
	delete(self.entries)
	image_names_destroy(&self.active)
	image_dependencies_destroy(&self.wants)
	self^ = {}
}

@(private)
sprite_producers_clear :: proc(self: ^Sprite_Producers) {
	for name, &producer in self.entries {
		sprite_producer_destroy(&producer)
		delete(name, self.allocator)
	}
	clear(&self.entries)
	image_names_clear(&self.active)
	image_dependencies_clear(&self.wants)
}

@(private = "file")
sprite_producer_destroy :: proc(self: ^Sprite_Producer) {
	support.arc_release(self.registration)
	if self.renderer != nil {
		self.renderer->destroy()
	}
	group_destroy(&self.group)
	if picture, ok := &self.picture.?; ok {
		sprite_frame_destroy(picture)
	}
	self^ = {}
}

// Whether the sprite `name` is to draw at `now`, nil without a clock.
@(private = "file", require_results)
sprite_producers_due :: proc(self: ^Sprite_Producers, name: string, now: Maybe(time.Tick)) -> bool {
	producer := &self.entries[name]
	return producer == nil || sprite_producer_due(producer, now)
}

@(private = "file", require_results)
sprite_producer_due :: proc(self: ^Sprite_Producer, now: Maybe(time.Tick)) -> bool {
	switch next in self.next {
	case Repaint_Idle:
		return false
	case Repaint_Now:
		return true
	case Repaint_At:
		at, clocked := now.?
		return !clocked || at._nsec >= next._nsec
	}
	return false
}

// Draws the sprite at `now` with `recipe`. An error, which lives in temp memory,
// leaves the last picture.
@(private = "file")
sprite_producer_render :: proc(
	self: ^Sprite_Producer,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	recipe: ^Sprite_Recipe,
	now: Maybe(time.Tick),
	allocator: runtime.Allocator,
) -> mln_style.Error {
	from_plugin :: proc(err: mln_plugin.Error) -> mln_style.Error {
		return mln_style.error_failed(err.message) if err != nil else nil
	}
	size := mln_style.style_image_size(self.registration)
	group_clear(&self.group)
	if self.renderer == nil {
		info := mln_plugin.Style_Image_Info {
			width       = size.width,
			height      = size.height,
			pixel_ratio = self.registration.pixel_ratio,
			sdf         = self.registration.sdf,
		}
		renderer, create_err := recipe.provider->create(info, recipe.bytes[:], allocator)
		from_plugin(create_err) or_return
		self.renderer = renderer
	}
	res := Resources {
		gpu      = gpu,
		context_ = parameters.context_,
	}
	time_point_ns: Maybe(i64)
	if at, clocked := now.?; clocked {
		time_point_ns = mln_style.instant_to_ns(at)
	}
	result, render_err := self.renderer->render(time_point_ns, &res, &self.group, allocator)
	from_plugin(render_err) or_return
	group_finish(&self.group, gpu, parameters.context_, nil, nil)
	pixels, has_pixels := result.pixels.?
	if has_pixels == group_draws(&self.group) {
		delete(pixels, allocator)
		return mln_style.error_failed("expected either sprite pixels or draws")
	}
	if has_pixels {
		if len(pixels) != int(size.width) * int(size.height) * 4 {
			delete(pixels, allocator)
			return mln_style.error_failed("invalid sprite frame length")
		}
		if old, ok := &self.picture.?; ok {
			sprite_frame_destroy(old)
		}
		self.picture = Sprite_Frame(
			mln_style.Premultiplied_Image{size = size, data = dynamic_from_bytes(pixels, allocator)},
		)
	} else {
		group_upload(&self.group, gpu, parameters.context_, nil)
		target: Target
		if old, ok := &self.picture.?; ok {
			if kept, is_target := old.(Target); is_target {
				target = kept
			} else {
				sprite_frame_destroy(old)
			}
		}
		if target.key.holder == nil {
			target = target_make_with_format(
				parameters.context_,
				texture_size(size),
				.Rgba8_Unorm,
				mln_gfx.RGBA_TRANSPARENT,
			)
		}
		target_render(
			&target,
			gpu,
			parameters,
			proc(gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters, group: ^Group) -> bool {
				return group_render(group, gpu, parameters)
			},
			&self.group,
		)
		self.picture = Sprite_Frame(target)
	}
	self.next = Repaint_Idle{}
	if delay_ns, wakes := result.delay_ns.?; wakes {
		self.next = Repaint_Now{}
		if at, clocked := now.?; clocked && delay_ns > 0 {
			self.next = Repaint_At{intrinsics.saturating_add(at._nsec, i64(min(delay_ns, u64(max(i64)))))}
		}
	}
	return nil
}

// Whether the frame draws the layer.
@(private = "file", require_results)
layer_is_active :: proc(layer: ^Render_Layer) -> bool {
	if !render_layer_is_renderable(layer) || render_layer_base(layer).passes == {} {
		return false
	}
	found, has_tiles := render_layer_found(layer).?
	return !has_tiles || found.end > found.start
}

// Notes which sprites the frame's layers and tiles show, before the frame's draws
// are made, and has the terrain draw the drapes again that show one that changes.
// The placements noted theirs.
@(private)
render_orchestrator_begin_sprites :: proc(self: ^Render_Orchestrator, context_: ^Draw_Context, now: Maybe(time.Tick)) {
	render_orchestrator_prune_sprites(self)
	images := &self.tile_store.ctx.images
	sprites := &self.sprites
	producers := image_store_producers(images)
	if producers == nil {
		sprite_producers_clear(sprites)
		return
	}
	redraw := false
	for layer in self.layers {
		if !layer_is_active(layer) {
			continue
		}
		for name, want in render_layer_base(layer).image_dependencies {
			if want.pattern && name in producers {
				redraw ||= sprite_producers_due(sprites, name, now)
				image_names_add(&sprites.active, name)
			}
		}
	}
	// A cached drape may skip its layers' `prepare`: what it binds must be up to date
	// before the frame decides to reuse it.
	for name in draw_context_live_style_textures(context_) {
		if name not_in producers || !sprite_producers_due(sprites, name, now) {
			continue
		}
		texture := draw_context_sprite_sample(context_, image_store_image(images, name)) or_continue
		defer store_shared_destroy(&texture)
		redraw ||= drapes_use_texture(&self.terrain.drapes, context_, &texture)
	}
	for &slot in self.render_sources {
		source := (&slot.?) or_continue
		if !render_source_is_enabled(source) {
			continue
		}
		key := render_source_tiles(source) or_continue
		tiles := (&self.tile_store.sources[key]) or_continue
		rendered := source_tiles_rendered(tiles)
		for tile in source_tiles_rendered_next(&rendered) {
			contents := tile_contents(tile.tile)
			geometry := contents_geometry(contents) if contents != nil else nil
			if geometry == nil {
				continue
			}
			for name, want in geometry.deps.images {
				if want.placement_only || name not_in producers {
					continue
				}
				image_names_add(&sprites.active, name)
				redraw ||= want.pattern && sprite_producers_due(sprites, name, now)
			}
		}
	}
	if redraw {
		render_terrain_redraw_drapes(&self.terrain)
	}
}

// Draws the sprites that the frame shows and that are due, outside a pass, into
// the atlas and the textures that plugins hold, and asks for the images that the
// layers want outside their tiles. When the next is due, and whether the map needs
// another update, for an image that is asked for first or that is given up.
@(private, require_results)
render_orchestrator_draw_sprites :: proc(
	self: ^Render_Orchestrator,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	now: Maybe(time.Tick),
) -> (
	repaint: Repaint,
	invalidate: bool,
) {
	images := &self.tile_store.ctx.images
	if images.sprites == nil {
		return Repaint_Idle{}, false
	}
	context_ := parameters.context_
	sprites := &self.sprites
	image_dependencies_clear(&sprites.wants)
	for layer in self.layers {
		if layer_is_active(layer) {
			for name, want in render_layer_base(layer).image_dependencies {
				image_dependencies_need(&sprites.wants, name, want)
			}
		}
	}
	scale := raster_scale_bucket(parameters.pixel_ratio)
	invalidate = tile_store_request_layer_images(&self.tile_store, &sprites.wants, scale)
	producers := image_store_producers(images)
	if producers == nil {
		return Repaint_Idle{}, invalidate
	}
	for name in draw_context_live_style_textures(context_) {
		if name not_in producers || name in sprites.active {
			continue
		}
		texture := draw_context_sprite_sample(context_, image_store_image(images, name)) or_continue
		defer store_shared_destroy(&texture)
		used := drapes_use_texture(&self.terrain.drapes, context_, &texture)
		for layer in self.layers {
			if used {
				break
			}
			draws := render_layer_frame_draws(layer)
			used = draws != nil && draws_use_texture(draws, context_, &texture)
		}
		if used {
			image_names_add(&sprites.active, name)
		}
	}
	names := make([dynamic]string, 0, len(sprites.active), context.temp_allocator)
	for name in sprites.active {
		append(&names, name)
	}
	// The order that they draw in is the same in every run.
	support.sort_unstable(names[:])
	for name in names {
		repaint = repaint_merge(
			repaint,
			render_orchestrator_draw_sprite(self, gpu, parameters, name, now, &invalidate),
		)
	}
	image_names_clear(&sprites.active)
	return repaint, invalidate
}

// Draws the sprite `name` if it is due, and writes its picture where it is new.
// When it is due next. Sets `invalidate` where the sprite is given up.
@(private = "file", require_results)
render_orchestrator_draw_sprite :: proc(
	self: ^Render_Orchestrator,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	name: string,
	now: Maybe(time.Tick),
	invalidate: ^bool,
) -> Repaint {
	images := &self.tile_store.ctx.images
	sprites := &self.sprites
	context_ := parameters.context_
	image, recipe := image_store_image(images, name), image_store_recipe(images, name)
	if image == nil || recipe == nil {
		return Repaint_Idle{}
	}
	sample, sampled := draw_context_sprite_sample(context_, image)
	defer store_shared_destroy(&sample)
	if name not_in sprites.entries {
		sprites.entries[strings.clone(name, sprites.allocator)] = {
			registration = support.arc_clone(image),
			group        = group_default(sprites.allocator),
			next         = Repaint_Now{},
		}
	}
	producer := &sprites.entries[name]
	changed := sprite_producer_due(producer, now)
	if changed {
		if err := sprite_producer_render(producer, gpu, parameters, recipe, now, sprites.allocator); err != nil {
			error_text := strings.builder_make(context.temp_allocator)
			mln_style.error_format(&error_text, err)
			support.log_event(
				.Warn,
				LOG_TARGET_RENDER,
				"Sprite render failed",
				{"id", support.Str(name)},
				{"error", strings.to_string(error_text)},
			)
			producer.next = Repaint_Idle{}
			changed = false
			if producer.picture == nil {
				image_store_reject_sprite(images, name)
				invalidate^ = true
				return Repaint_Idle{}
			}
		}
	}
	picture, drawn := &producer.picture.?
	if !drawn {
		return producer.next
	}
	if err := dynamic_texture_atlas_publish_sprite(&self.tile_store.ctx.atlas, gpu, context_, image, picture, changed);
	   err != nil {
		draw_context_fail(context_, draw_error_message("Publishing a sprite failed", err))
	}
	if sampled && (changed || producer.sample != sample.holder.key) {
		if err := sprite_frame_write_texture(picture, gpu, context_, &sample); err != nil {
			draw_context_fail(context_, draw_error_message("Updating a sprite failed", err))
		}
		producer.sample = sample.holder.key
	}
	return producer.next
}

// Drops what drew the images that are gone or made anew.
@(private)
render_orchestrator_prune_sprites :: proc(self: ^Render_Orchestrator) {
	gone := make([dynamic]string, context.temp_allocator)
	for name, producer in self.sprites.entries {
		if image_store_image(&self.tile_store.ctx.images, name) != producer.registration {
			append(&gone, name)
		}
	}
	for name in gone {
		key, producer := delete_key(&self.sprites.entries, name)
		sprite_producer_destroy(&producer)
		delete(key, self.sprites.allocator)
	}
}

// Has every sprite draw again, as what the last frame drew is lost.
@(private)
render_orchestrator_invalidate_sprites :: proc(self: ^Render_Orchestrator) {
	for _, &producer in self.sprites.entries {
		producer.next = Repaint_Now{}
	}
}
