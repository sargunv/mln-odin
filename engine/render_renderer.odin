package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

@(private = "file")
Render_State :: enum {
	Never,
	Partial,
	Fully,
}

// What the last frame that `renderer_render` drew spent on
// each of its steps, on the CPU, from its update (`renderer_update`) on.
// They follow each other, and together take nearly all of `renderer_update` and
// `renderer_render`.
Render_Timings :: struct {
	// The update up to symbol placement: the style's changes, the layers'
	// values, the sources' tiles and the layers' choice of them.
	sources: time.Duration,
	// The rest of the update: placing symbols across tiles and updating
	// their buckets.
	symbols: time.Duration,
	// Making the layers' draws from the tiles, with their uniforms.
	layers:  time.Duration,
	// Making the shaders when there are none, and uploading buffers and
	// textures.
	upload:  time.Duration,
	// Encoding the render passes and submitting them.
	draw:    time.Duration,
}

// Draws a map's updates into the frames of one backend's `mln_gfx.Gpu`: it
// keeps the map's sources, tiles and layers between frames, and the GPU objects
// they draw with.
//
// The renderer holds no `Gpu`. Each call that makes, draws or frees its GPU
// objects takes the one it was made for, which its host lends it, as it
// does to the target that the renderer draws into. A frame runs in the
// host, with one `Gpu` lent to all of it:
//
// ```odin
// frame, ok := renderer_update(&renderer, gpu, update)
// image, begun := mln_gfx.frame_target_begin_frame(target, gpu).?
// drawn := renderer_render(&renderer, gpu, &image, frame)
// renderer_finish_frame(&renderer, gpu, drawn, mln_gfx.frame_target_end_frame(target, gpu))
// ```
//
// `renderer_tear_down` frees the renderer's GPU objects. A
// renderer dropped without it (`renderer_destroy`) leaves them to the `Gpu`,
// which frees them when it drops, and runs the work after the GPU that its
// layers queued as lost (`Gpu_End.Lost`).
//
// It is a movable value: a host moves the one that its constructor returns
// into place.
Renderer :: struct {
	// Where the shaders the layers are likely to draw with compile ahead.
	// First, so that the compiles that haven't started stop before the
	// rest of the renderer goes.
	compiles:       Shader_Compiles, // Owned.
	orchestrator:   Render_Orchestrator, // Owned.
	encoder:        Encoder, // Owned.
	// Where the renderer reports its events, once the host gives it one.
	events:         Maybe(Renderer_Events), // Owned.
	// Buffered events collected when event buffering is enabled without a
	// `Renderer_Events` queue, drained via `renderer_take_events`.
	pending_events: Maybe([dynamic]Renderer_Event), // Owned.
	allocator:      runtime.Allocator, // `pending_events`'s
}

// A frame that `renderer_update` brought the renderer's state to, for
// `renderer_render` to draw, which uses it up. Free one that isn't drawn with
// `updated_frame_destroy`.
Updated_Frame :: struct {
	frame:      Render_Frame, // Owned.
	parameters: ^Update_Parameters, // Strong.
	updated:    time.Tick,
}

updated_frame_destroy :: proc(self: ^Updated_Frame) {
	render_frame_destroy(&self.frame)
	support.arc_release(self.parameters)
	self^ = {}
}

// A frame that `renderer_render` drew, for
// `renderer_finish_frame` once the target handed it off, which uses it up.
Drawn_Frame :: struct {
	// Why the frame failed on the GPU, if it did; nil otherwise. From
	// `support.process_allocator()`, as the event that reports it owns it.
	error:             mln_style.Error, // Owned.
	// Whether the frame's pass ended cleanly, so the target can submit it.
	pass_ended:        bool,
	mode:              Render_Mode,
	// What the frame's transitions and placement ask for next.
	repaint:           Repaint,
	placement_changed: bool,
	// The still image request of a still image's frame, or 0.
	still_image:       Still_Image_Id,
	// The `update_id` of the update the frame drew.
	update_id:         Update_Id,
	started:           time.Tick,
	symbols_started:   time.Tick,
	updated:           time.Tick,
	layers_uploaded:   time.Tick,
	start_rendering:   time.Tick,
}

// The multisampled attachments of the frame's pass, between frames. Free them
// with `msaa_target_destroy`.
@(private = "file")
Msaa_Target :: struct {
	size:          mln_gfx.Size,
	formats:       mln_gfx.Target_Formats,
	transient:     bool,
	color:         Maybe(Gpu_Texture), // Owned.
	depth_stencil: Maybe(Gpu_Texture), // Owned.
}

@(private = "file")
Msaa_Attachments :: struct {
	color:         mln_gfx.Texture_Id,
	depth_stencil: Maybe(mln_gfx.Texture_Id),
}

@(private = "file")
msaa_target_destroy :: proc(self: ^Msaa_Target) {
	if color, ok := &self.color.?; ok {
		gpu_texture_destroy(color)
	}
	if depth_stencil, ok := &self.depth_stencil.?; ok {
		gpu_texture_destroy(depth_stencil)
	}
	self^ = {}
}

// The attachments of `size` and `formats`, which it makes where the last
// frame's were others. Where that fails, `ok` is false and it holds none.
@(private = "file", require_results)
msaa_target_prepare :: proc(
	self: ^Msaa_Target,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	size: mln_gfx.Size,
	formats: mln_gfx.Target_Formats,
	transient: bool,
) -> (
	attachments: Msaa_Attachments,
	ok: bool,
) {
	color_format := formats.color.? or_return
	if mln_gfx.size_is_empty(size) {
		msaa_target_destroy(self)
		return {}, false
	}
	if self.color == nil || self.size != size || self.formats != formats || self.transient != transient {
		msaa_target_destroy(self)
		made := Msaa_Target {
			size      = size,
			formats   = formats,
			transient = transient,
		}
		defer msaa_target_destroy(&made)
		device := &context_.device
		samples := formats.sample_count
		color, color_err := resources_device_multisampled_attachment(
			device,
			gpu,
			"main msaa color",
			size,
			color_format,
			samples,
			transient,
		)
		if color_err != nil {
			support.log_event(
				.Warn,
				LOG_TARGET_RENDER,
				"Creating multisampled color target failed; falling back to single-sampled rendering",
				{"sample_count", u64(samples)},
				{"error", gpu_error_text(color_err)},
			)
			return {}, false
		}
		made.color = color
		if format, has_depth := formats.depth_stencil.?; has_depth {
			depth_stencil, depth_err := resources_device_multisampled_attachment(
				device,
				gpu,
				"main msaa depth and stencil",
				size,
				format,
				samples,
				transient,
			)
			if depth_err != nil {
				support.log_event(
					.Warn,
					LOG_TARGET_RENDER,
					"Creating multisampled depth-stencil target failed; falling back to single-sampled rendering",
					{"sample_count", u64(samples)},
					{"error", gpu_error_text(depth_err)},
				)
				return {}, false
			}
			made.depth_stencil = depth_stencil
		}
		self^, made = made, {}
	}
	color := (&self.color.?) or_return
	attachments.color = color.id
	if depth_stencil, has_depth := &self.depth_stencil.?; has_depth {
		attachments.depth_stencil = depth_stencil.id
	}
	return attachments, true
}

// What the renderer keeps for its frames' encodes: its GPU state, the
// shaders, the passes' masks and composite, and what the last frame drew.
@(private = "file")
Encoder :: struct {
	// What the renderer keeps over the backend's `Gpu`, which the
	// tear-down destroys after what the other fields hold.
	context_:        Draw_Context `debug:"context"`, // Owned.
	pixel_ratio:     f32,
	// Kept across frames; dropped in the tear-down.
	clip_masks:      Clip_Masks, // Owned.
	// What layers drawn as a whole draw into and composite with, between
	// frames.
	layer_composite: Layer_Composite, // Owned.
	// The frame's pass's, while the map antialiases with several samples.
	msaa_target:     Msaa_Target, // Owned.
	// The keys of the shaders the layers are likely to draw with, kept
	// for their storage.
	likely_shaders:  [dynamic]mln_gfx.Shader_Key, // Owned.
	render_state:    Render_State,
	// Where the last frame drew the map.
	frame_transform: Maybe(Frame_Transform),
	timings:         Render_Timings,
}

@(private = "file")
encoder_destroy :: proc(self: ^Encoder) {
	draw_context_destroy(&self.context_)
	clip_masks_destroy(&self.clip_masks)
	layer_composite_destroy(&self.layer_composite)
	msaa_target_destroy(&self.msaa_target)
	support.destroy_list(&self.likely_shaders, mln_gfx.shader_key_destroy)
	self^ = {}
}

when ODIN_TEST {
	// A renderer with a glyph cache of its own, as
	// `renderer_with_glyph_cache` makes: the arguments and the result are its.
	@(private, require_results)
	renderer_make :: proc(
		gpu: ^mln_gfx.Gpu,
		pixel_ratio: f32,
		local_glyphs: Local_Glyphs,
		registry: ^Registry,
		waker: ^Event_Queue_Waker,
		pool: ^Pool,
		allocator := context.allocator,
	) -> Renderer {
		glyph_cache := support.arc_create(glyph_cache_default(allocator), glyph_cache_destroy, allocator)
		return renderer_with_glyph_cache(gpu, pixel_ratio, local_glyphs, glyph_cache, registry, waker, pool, allocator)
	}
}

// A renderer that uses `glyph_cache`, which draws the layer and
// source types of `registry`, runs its background work on `pool` and
// draws `local_glyphs`. Its chooser of the device's
// fonts runs there too, one choice at a time, never on the thread that
// calls the renderer.
//
// `waker` runs, on any thread, when something the renderer waits for
// arrives, such as a tile's data or a font engine that got ready: the
// host asks the renderer's map for an update for it, as by pushing
// `Renderer_Event_Invalidate` to the queue the renderer reports to
// (`renderer_set_event_queue`). It must not call the
// renderer.
//
// The renderer draws with `gpu` and only with it: every later call
// that takes a `Gpu` takes this one.
//
// The map that the renderer draws must have a registry filled by the
// same calls as `registry`: a layer whose type `registry` lacks isn't
// drawn. Renderers given the same `Glyph_Cache` share the glyphs they
// parse from glyph PBFs.
//
// Takes ownership of `local_glyphs` and of a strong reference to
// `glyph_cache`, `registry` and `waker` each; `gpu` and `pool` are borrowed
// (the renderer keeps a handle of its own to the pool). Returns memory from
// `allocator`; free it with `renderer_tear_down` or `renderer_destroy`.
@(require_results)
renderer_with_glyph_cache :: proc(
	gpu: ^mln_gfx.Gpu,
	pixel_ratio: f32,
	local_glyphs: Local_Glyphs,
	glyph_cache: ^Glyph_Cache,
	registry: ^Registry,
	waker: ^Event_Queue_Waker,
	pool: ^Pool,
	allocator := context.allocator,
) -> Renderer {
	engine := default_engine(allocator)
	return renderer_with_fonts(gpu, pixel_ratio, local_glyphs, glyph_cache, engine, registry, waker, pool, allocator)
}

// A renderer that uses `glyph_cache`, loads the font files of a style's
// font faces with `font_face_engine` instead of
// `default_engine()`.
//
// The arguments and the result are as `renderer_with_glyph_cache`'s, with
// ownership of a strong reference to `font_face_engine` too.
@(require_results)
renderer_with_fonts :: proc(
	gpu: ^mln_gfx.Gpu,
	pixel_ratio: f32,
	local_glyphs: Local_Glyphs,
	glyph_cache: ^Glyph_Cache,
	font_face_engine: ^Font_Face_Engine,
	registry: ^Registry,
	waker: ^Event_Queue_Waker,
	pool: ^Pool,
	allocator := context.allocator,
) -> Renderer {
	context.allocator = allocator
	return {
		compiles = shader_compiles_make(pool, allocator),
		orchestrator = render_orchestrator_make(
			true,
			mln_gfx.gpu_caps(gpu).max_texture_size,
			local_glyphs,
			glyph_cache,
			font_face_engine,
			registry,
			waker,
			pool,
			allocator,
		),
		encoder = {
			context_ = draw_context_make(mln_gfx.gpu_caps(gpu)^, allocator),
			pixel_ratio = pixel_ratio,
			clip_masks = clip_masks_default(allocator),
			layer_composite = layer_composite_default(allocator),
			likely_shaders = make([dynamic]mln_gfx.Shader_Key, allocator),
			render_state = .Never,
		},
		allocator = allocator,
	}
}

// Frees a renderer that `renderer_tear_down` didn't use up. It waits for what
// `renderer_destroy_on_workers` was given.
renderer_destroy :: proc(self: ^Renderer) {
	if self.allocator.procedure == nil {
		return
	}
	// The layers' hooks take no allocator.
	support.destroy_with(self, renderer_destroy_parts, self.allocator)
	self^ = {}
}

@(private = "file")
renderer_destroy_parts :: proc(self: ^Renderer) {
	shader_compiles_destroy(&self.compiles)
	render_orchestrator_destroy(&self.orchestrator)
	encoder_destroy(&self.encoder)
	if events := renderer_events(self); events != nil {
		event_queue_destroy(events)
	}
	pending_events_destroy(&self.pending_events)
}

// Where the renderer reports its events, nil without a queue. Borrowed: valid
// until `renderer_set_event_queue`.
@(private = "file", require_results)
renderer_events :: proc(self: ^Renderer) -> ^Renderer_Events {
	events, _ := &self.events.?
	return events
}

// Frees the events and the list, and leaves nil.
@(private = "file")
pending_events_destroy :: proc(pending: ^Maybe([dynamic]Renderer_Event)) {
	if events, ok := &pending.?; ok {
		support.destroy_all(events[:], renderer_event_destroy)
		delete(events^)
	}
	pending^ = nil
}

// Draws at `pixel_ratio` device pixels per logical pixel from the next
// frame on, which should be the map's (`map_set_pixel_ratio`). The
// shaders read the ratio from the frame's paint parameters, so the
// renderer keeps its shaders, pipelines and tiles. The host sizes the
// backend's framebuffer for the new ratio.
renderer_set_pixel_ratio :: proc(self: ^Renderer, pixel_ratio: f32) {
	self.encoder.pixel_ratio = pixel_ratio
}

// Runs the tiles' jobs, and the raster tiles' workers, in
// `workers` (by default on the renderer's pool). Set it before the
// first render so that every tile uses it. Takes ownership of `workers`.
renderer_set_tile_workers :: proc(self: ^Renderer, workers: Remote_Workers) {
	context.allocator = self.allocator
	render_orchestrator_set_tile_workers(&self.orchestrator, workers)
}

// Takes in what arrived for the tiles since the last frame (their data,
// their jobs' replies, glyphs) and starts the jobs it makes ready. Each
// frame does this first; a host that draws frames on a clock calls it
// as soon as the renderer asks for an update, so that the tiles' work
// doesn't wait for the next frame to start.
renderer_receive_tiles :: proc(self: ^Renderer) {
	context.allocator = self.allocator
	render_orchestrator_receive_tiles(&self.orchestrator)
	report(&self.orchestrator, renderer_events(self), &self.pending_events)
}

// Sets the queue the renderer pushes its events to: the map's, which the map's
// frontend passes on. Takes ownership of `events` (nil for none), a handle of
// the renderer's own (`event_queue_clone`).
renderer_set_event_queue :: proc(self: ^Renderer, events: Maybe(Renderer_Events)) {
	events := events
	if queue, ok := &events.?; ok {
		if pending, buffers := &self.pending_events.?; buffers {
			for event in pending {
				event_queue_push(queue, event)
			}
			clear(pending)
		}
	}
	if previous := renderer_events(self); previous != nil {
		event_queue_destroy(previous)
	}
	self.events = events
}

// Enables or disables internal event buffering when no `Renderer_Events`
// queue is attached. Off by default so standalone renderers that never
// drain events do not retain reports.
@(private)
renderer_set_event_buffering :: proc(self: ^Renderer, enabled: bool) {
	pending_events_destroy(&self.pending_events)
	if enabled {
		self.pending_events = make([dynamic]Renderer_Event, self.allocator)
	}
}

// Drains the events buffered while no `Renderer_Events` queue is attached.
// The caller owns the list and its events (`renderer_event_destroy`).
@(private, require_results)
renderer_take_events :: proc(self: ^Renderer) -> [dynamic]Renderer_Event {
	taken := make([dynamic]Renderer_Event, self.allocator)
	if pending, ok := &self.pending_events.?; ok {
		taken, pending^ = pending^, taken
	}
	return taken
}

// Brings the renderer's state to `update_parameters`: its style,
// sources, tiles, layers and placement. Returns the frame to draw,
// which the host renders (`renderer_render`) into a frame of its target,
// or `ok = false` when there is nothing to draw: a still image that hasn't
// loaded yet. The work after the GPU that layers queued
// (`After_Gpu`) runs once `gpu` finished.
//
// Borrows `update_parameters`: the frame takes a reference of its own.
@(require_results)
renderer_update :: proc(
	self: ^Renderer,
	gpu: ^mln_gfx.Gpu,
	update_parameters: ^Update_Parameters,
) -> (
	frame: Updated_Frame,
	ok: bool,
) {
	context.allocator = self.allocator
	orchestrator := &self.orchestrator
	// Before this update: the first complete frame doesn't wait for the
	// shaders of layers that it doesn't draw.
	loaded_before := orchestrator.initial_load_complete
	// Whether terrain draws depends on whether the backend has its shader.
	render_terrain_make_shader(&orchestrator.terrain, gpu, &self.encoder.context_, update_parameters)
	updated, drawable := render_orchestrator_update(orchestrator, update_parameters)
	report(orchestrator, renderer_events(self), &self.pending_events)
	encoder := &self.encoder
	after_gpu_queue_finish(&encoder.context_.after_gpu, gpu)
	// The cover that decides whether frames stand on terrain, which an
	// update of a still image that isn't drawn yet makes too.
	terrain := render_terrain_cover(&orchestrator.terrain) != nil
	if mln_gfx.gpu_prepares_shaders(gpu) {
		encoder_prepare_shaders(
			encoder,
			gpu,
			orchestrator,
			&self.compiles,
			view_is_globe(&update_parameters.view),
			terrain,
			allow_shadows = update_parameters.mode != .Tile,
			deferred = update_parameters.mode == .Continuous &&
			update_parameters.still_image == 0 &&
			(loaded_before || update_parameters.camera_moving),
		)
	}
	if !drawable {
		return {}, false
	}
	return {frame = updated, parameters = support.arc_clone(update_parameters), updated = mln_style.clock_now(nil)},
		true
}

// Encodes `frame`, which the last `renderer_update` returned, into
// `image`, textures of `gpu` that the host's target began a frame with,
// without flushing `gpu`. Returns the frame, which the host ends on its
// target to submit and hand off, whether or not encoding failed
// (`Drawn_Frame.error`), and then finishes (`renderer_finish_frame`). Takes
// ownership of `frame`.
@(require_results)
renderer_render :: proc(
	self: ^Renderer,
	gpu: ^mln_gfx.Gpu,
	image: ^mln_gfx.Frame_Image,
	frame: Updated_Frame,
) -> Drawn_Frame {
	context.allocator = self.allocator
	return encoder_encode(
		&self.encoder,
		gpu,
		&self.orchestrator,
		renderer_events(self),
		&self.pending_events,
		image,
		frame,
	)
}

// Ends `frame`, which `renderer_render` encoded, once the host's
// target submitted and handed it off as `handoff`: invalidates state that
// a failed submission dropped, destroys what the frame replaced, and
// reports the frame with its rendering stats, and with its error if
// encoding or handing off failed. For a still image, waits for deferred
// drops queued on the renderer's workers before reporting completion.
//
// Takes ownership of `frame`. `handoff` and `handoff_err` are the results of
// `mln_gfx.frame_target_end_frame`, which a call may pass on as they are; a
// non-nil `handoff_err` is borrowed.
renderer_finish_frame :: proc(
	self: ^Renderer,
	gpu: ^mln_gfx.Gpu,
	frame: Drawn_Frame,
	handoff: mln_gfx.Handoff,
	handoff_err: mln_gfx.Error,
) {
	context.allocator = self.allocator
	if frame.still_image != 0 {
		render_orchestrator_wait_for_destroys(&self.orchestrator)
	}
	ingest_budget_reset(&self.orchestrator.tile_store.ingest_budget)
	encoder_finish(
		&self.encoder,
		gpu,
		&self.orchestrator,
		renderer_events(self),
		&self.pending_events,
		frame,
		handoff,
		handoff_err,
	)
}

when ODIN_TEST {
	// The buffer of the paint parameters that the frames' draws read.
	@(private, require_results)
	renderer_paint_params_buffer :: proc(self: ^Renderer) -> (id: mln_gfx.Buffer_Id, ok: bool) {
		buffers := &self.encoder.context_.global_uniform_buffers
		buffer := uniform_buffer_array_get(buffers, mln_gfx.PAINT_PARAMS_ID)
		if buffer != nil {
			return buffer.id, true
		}
		return
	}

	// The evaluated values of the layer `id`, nil for a layer that isn't there.
	// Borrowed: valid until the renderer's next update.
	@(private, require_results)
	renderer_layer_evaluated :: proc(self: ^Renderer, id: string) -> ^Erased_Evaluated_Layer {
		return render_orchestrator_layer_evaluated(&self.orchestrator, id)
	}
}

// Drops `value` on the renderer's workers instead of this thread, for data that
// would take a frame long to free, such as the sources of an earlier update.
// `renderer_destroy` waits for it.
//
// Takes ownership of `value`, which crosses threads; `destroy_t` destroys it.
renderer_destroy_on_workers :: proc(self: ^Renderer, value: $T, destroy_t: proc(value: ^T)) {
	render_orchestrator_destroy_on_workers(&self.orchestrator, value, destroy_t)
}

// The features drawn in `geometry`, a point or a polygon in screen
// coordinates. An error, which lives in temp memory, for a malformed tile.
// Returns memory from `allocator`: free each feature with
// `tile_feature_destroy`, then the list.
renderer_query_rendered_features :: proc(
	self: ^Renderer,
	geometry: []Screen_Coordinate,
	options: ^Rendered_Query_Options,
	allocator := context.allocator,
) -> (
	features: [dynamic]Tile_Feature,
	err: mln_style.Error,
) {
	features, err = render_orchestrator_query_rendered_features(&self.orchestrator, geometry, options, allocator)
	report(&self.orchestrator, renderer_events(self), &self.pending_events)
	return features, err
}

// `renderer_query_rendered_features` at one point.
renderer_query_rendered_features_at_point :: proc(
	self: ^Renderer,
	point: ^Screen_Coordinate,
	options: ^Rendered_Query_Options,
	allocator := context.allocator,
) -> (
	features: [dynamic]Tile_Feature,
	err: mln_style.Error,
) {
	return renderer_query_rendered_features(self, {point^}, options, allocator)
}

// `renderer_query_rendered_features` in the box from `min_` to `max_`.
renderer_query_rendered_features_in_box :: proc(
	self: ^Renderer,
	min_: ^Screen_Coordinate,
	max_: ^Screen_Coordinate,
	options: ^Rendered_Query_Options,
	allocator := context.allocator,
) -> (
	features: [dynamic]Tile_Feature,
	err: mln_style.Error,
) {
	return renderer_query_rendered_features(
		self,
		{min_^, {max_.x, min_.y}, max_^, {min_.x, max_.y}, min_^},
		options,
		allocator,
	)
}

// The features of the source `source_id`, with the error and the memory of
// `renderer_query_rendered_features`.
renderer_query_source_features :: proc(
	self: ^Renderer,
	source_id: string,
	options: ^Source_Query_Options,
	allocator := context.allocator,
) -> (
	features: [dynamic]Tile_Feature,
	err: mln_style.Error,
) {
	features, err = render_orchestrator_query_source_features(&self.orchestrator, source_id, options, allocator)
	report(&self.orchestrator, renderer_events(self), &self.pending_events)
	return features, err
}

// Queries a feature extension: for a GeoJSON source with `cluster` on,
// the "supercluster" extension's "children", "leaves" or
// "expansion-zoom" of a cluster feature (one with a `cluster_id`
// property). Anything else is a null value. An error, which lives in temp
// memory, for a cluster ID the source doesn't have. `args` is nil for none.
// Returns memory from `allocator`; free it with
// `feature_extension_value_destroy`.
renderer_query_feature_extensions :: proc(
	self: ^Renderer,
	source_id: string,
	feature: ^Tile_Feature,
	extension: string,
	extension_field: string,
	args: ^mln_style.Property_Map,
	allocator := context.allocator,
) -> (
	value: Feature_Extension_Value,
	err: mln_style.Error,
) {
	return render_orchestrator_query_feature_extensions(
		&self.orchestrator,
		source_id,
		feature,
		extension,
		extension_field,
		args,
		allocator,
	)
}

// The data of the symbols the last placement placed, when
// `renderer_collect_placed_symbol_data` turned their collection on. Returns
// memory from `allocator`: free each item with `placed_symbol_data_destroy`,
// then the list.
@(require_results)
renderer_placed_symbols_data :: proc(self: ^Renderer, allocator := context.allocator) -> []Placed_Symbol_Data {
	return render_orchestrator_placed_symbols_data(&self.orchestrator, allocator)
}

// Logs every render source's tiles and the image manager's state.
renderer_dump_debug_logs :: proc(self: ^Renderer) {
	context.allocator = self.allocator
	render_orchestrator_dump_debug_logs(&self.orchestrator)
}

// Merges `state` into a feature's state. Copies what it keeps.
// `source_layer_id` is nil for a source without layers.
//
// An update whose feature state for the source differs from the last
// update's replaces the source's state with the update's, undoing what
// this and `renderer_remove_feature_state` did. A
// renderer that a map drives takes its state from the map's
// `map_set_feature_state`.
renderer_set_feature_state :: proc(
	self: ^Renderer,
	source_id: string,
	source_layer_id: Maybe(string),
	feature_id: string,
	state: ^mln_style.Feature_State,
) {
	context.allocator = self.allocator
	render_orchestrator_set_feature_state(&self.orchestrator, source_id, source_layer_id, feature_id, state)
}

// The state of a feature: a copy from `allocator`, freed with
// `mln_style.sorted_map_destroy`.
@(require_results)
renderer_feature_state :: proc(
	self: ^Renderer,
	source_id: string,
	source_layer_id: Maybe(string),
	feature_id: string,
	allocator := context.allocator,
) -> mln_style.Feature_State {
	return render_orchestrator_feature_state(&self.orchestrator, source_id, source_layer_id, feature_id, allocator)
}

// Removes a key of a feature's state, a feature's whole state, or a
// source layer's. An update replaces the source's state as it does for
// `renderer_set_feature_state`.
renderer_remove_feature_state :: proc(
	self: ^Renderer,
	source_id: string,
	source_layer_id: Maybe(string),
	feature_id: Maybe(string),
	state_key: Maybe(string),
) {
	context.allocator = self.allocator
	render_orchestrator_remove_feature_state(&self.orchestrator, source_id, source_layer_id, feature_id, state_key)
}

// Turns the collection that `renderer_placed_symbols_data` reads on or off.
renderer_collect_placed_symbol_data :: proc(self: ^Renderer, enable: bool) {
	context.allocator = self.allocator
	render_orchestrator_collect_placed_symbol_data(&self.orchestrator, enable)
}

// Turns what `Renderer.orchestrator.tile_cache_enabled` tells on or off.
renderer_set_tile_cache_enabled :: proc(self: ^Renderer, enable: bool) {
	context.allocator = self.allocator
	render_orchestrator_set_tile_cache_enabled(&self.orchestrator, enable)
}

// Shapes the text it draws from font files (a style's font faces, the
// fallback faces and the device's fonts) in `language`, a BCP 47 tag
// such as "sr" or "zh-Hant": each font draws the forms it has for that
// language, such as Serbian Cyrillic's. nil, the default, draws the
// fonts' default forms. Glyph PBFs' text doesn't change. Copies `language`.
//
// Tiles laid out before the call keep their text's shapes until they
// lay out again, so set it before the first frame.
renderer_set_text_language :: proc(self: ^Renderer, language: Maybe(string)) {
	context.allocator = self.allocator
	render_orchestrator_set_text_language(&self.orchestrator, language)
}

// Drops every layer, and runs the work after the GPU as lost
// (`Gpu_End.Lost`). Call it only before
// the renderer goes, when its device or target went first: the
// renderer's other GPU objects stay those of the lost device.
renderer_lose_context :: proc(self: ^Renderer) {
	context.allocator = self.allocator
	shader_compiles_cancel_queued(&self.compiles)
	render_orchestrator_leave_layers(&self.orchestrator)
	render_orchestrator_clear_gpu_frames(&self.orchestrator)
	after_gpu_queue_lose(&self.encoder.context_.after_gpu)
}

// Lets go of what the orchestrator caches, destroys what it and the
// renderer released, and waits for `gpu`, so that its work finishes
// before the app goes to the background. The shaders and pipelines
// that failed to build are built again at their next use, which the
// memory freed may let succeed.
renderer_reduce_memory_use :: proc(self: ^Renderer, gpu: ^mln_gfx.Gpu) {
	context.allocator = self.allocator
	render_orchestrator_reduce_memory_use(&self.orchestrator)
	draw_context_destroy_released(&self.encoder.context_, gpu)
	render_terrain_count(&self.orchestrator.terrain, &self.encoder.context_)
	draw_context_forget_failed_builds(&self.encoder.context_)
	if err := mln_gfx.gpu_flush(gpu, .Until_Done); err != nil {
		support.log_event(.Error, LOG_TARGET_RENDER, "Waiting for the GPU failed", {"error", gpu_error_text(err)})
	}
	report(&self.orchestrator, renderer_events(self), &self.pending_events)
}

// The rendering stats, which count the renderer's resources until it
// destroys them: a buffer or texture counts until the end of the frame
// that follows its release, or until
// `renderer_reduce_memory_use`.
@(require_results)
renderer_rendering_stats :: proc(self: ^Renderer) -> mln_gfx.Rendering_Stats {
	return self.encoder.context_.device.stats
}

// Lets go of the map's data: its sources, tiles and layers, which the
// next update loads again. The work after the GPU runs once `gpu`
// finished.
renderer_clear_data :: proc(self: ^Renderer, gpu: ^mln_gfx.Gpu) {
	context.allocator = self.allocator
	render_orchestrator_clear_data(&self.orchestrator)
	after_gpu_queue_finish(&self.encoder.context_.after_gpu, gpu)
	report(&self.orchestrator, renderer_events(self), &self.pending_events)
}

// Destroys the renderer's GPU objects on `gpu`, and runs the work after
// the GPU once `gpu` finished. Returns its rendering stats as it leaves
// them, with all its resources released. Takes ownership of `self`: the caller
// zeroes its own copy.
renderer_tear_down :: proc(self: Renderer, gpu: ^mln_gfx.Gpu) -> mln_gfx.Rendering_Stats {
	context.allocator = self.allocator // the layers'
	self := self
	defer renderer_destroy(&self)
	shader_compiles_destroy(&self.compiles)
	// The layers' GPU objects go to the context's queue, and their work
	// after the GPU to its queue.
	render_orchestrator_leave_layers(&self.orchestrator)
	render_orchestrator_destroy(&self.orchestrator)
	encoder := &self.encoder
	clip_masks_destroy(&encoder.clip_masks)
	encoder.clip_masks = clip_masks_default(self.allocator)
	layer_composite_destroy(&encoder.layer_composite)
	encoder.layer_composite = layer_composite_default(self.allocator)
	msaa_target_destroy(&encoder.msaa_target)
	draw_context_tear_down(&encoder.context_, gpu)
	after_gpu_queue_finish(&encoder.context_.after_gpu, gpu)
	return encoder.context_.device.stats
}

// Starts compiling, on `compiles`, the shaders that the layers the
// update draws are likely to draw with in frames on the globe if
// `globe`, over terrain if `terrain`, with shadows if `allow_shadows`, and
// then those of the other visible layers if `deferred`
// (`render_orchestrator_add_shaders`), before their tiles arrive.
@(private = "file")
encoder_prepare_shaders :: proc(
	self: ^Encoder,
	gpu: ^mln_gfx.Gpu,
	orchestrator: ^Render_Orchestrator,
	compiles: ^Shader_Compiles,
	globe: bool,
	terrain: bool,
	allow_shadows: bool,
	deferred: bool,
) {
	keys := &self.likely_shaders
	render_orchestrator_add_shaders(orchestrator, gpu, &self.context_, globe, terrain, allow_shadows, deferred, keys)
	jobs := make([dynamic]mln_gfx.Compile_Job, context.temp_allocator)
	draw_context_prepare_shaders(&self.context_, gpu, keys[:], &jobs)
	for job in jobs {
		shader_compiles_spawn(compiles, job)
	}
	// The context took the keys.
	clear(keys)
}

// The second phase of a frame: builds and refreshes the GPU objects of
// the layers' draws of `frame` on `gpu`, and encodes their passes into
// `image` for the target's `end_frame` to submit. It reads the style,
// the sources, the tiles each layer draws and the placement as the update
// left them, and changes only what draws them on the GPU: the atlases'
// textures, the tiles' buckets, which it uploads and binds to the
// atlases' textures, the layers' drawing and the renderer's GPU state.
//
// It uploads the atlases and the tiles' buckets; then the draw update
// makes the layers' draws of the frame, the draw upload uploads what
// they bind, and the draw section encodes the passes.
//
// Takes ownership of `frame`. `events` is nil for none.
@(private = "file", require_results)
encoder_encode :: proc(
	self: ^Encoder,
	gpu: ^mln_gfx.Gpu,
	orchestrator: ^Render_Orchestrator,
	events: ^Renderer_Events,
	pending: ^Maybe([dynamic]Renderer_Event),
	image: ^mln_gfx.Frame_Image,
	frame: Updated_Frame,
) -> Drawn_Frame {
	frame_ := frame
	frame, update_parameters, updated := &frame_.frame, frame_.parameters, frame_.updated
	defer support.arc_release(update_parameters)
	start := mln_style.clock_now(nil)
	stats := &self.context_.device.stats
	stats.num_draw_calls = 0
	stats.terrain = {}
	stats.num_frames += 1

	if self.render_state == .Never {
		emit(events, pending, Renderer_Event_Render_Map_Started{})
	}
	emit(events, pending, Renderer_Event_Render_Frame_Started{})

	state := &frame.transform.view
	renderable_size := image.size
	frustum_offset := view_frustum_offset(state)
	pixel_ratio := f64(self.pixel_ratio)
	scissor_rect := mln_gfx.Scissor {
		x      = support.saturating_cast(u32, frustum_offset.left * pixel_ratio),
		y      = support.saturating_cast(u32, frustum_offset.top * pixel_ratio),
		width  = intrinsics.saturating_sub(
			renderable_size.width,
			support.saturating_cast(u32, (frustum_offset.left + frustum_offset.right) * pixel_ratio),
		),
		height = intrinsics.saturating_sub(
			renderable_size.height,
			support.saturating_cast(u32, (frustum_offset.top + frustum_offset.bottom) * pixel_ratio),
		),
	}

	sample_count := mln_gfx.sample_counts_resolve(
		mln_gfx.gpu_caps(gpu).sample_counts,
		update_parameters.antialiasing_sample_count,
	)
	// The host reads no depth out of a multisampled attachment.
	wants_msaa := sample_count > 1 && !image.keeps_depth && image.targets.color != nil
	frame_depth_attachable := image.depth_stencil != nil && image.depth_attachable_to_any_color
	composites_with_frame_depth := frame_depth_attachable || (wants_msaa && image.targets.depth_stencil != nil)
	parameters := paint_parameters_make(
		&self.context_,
		&self.clip_masks,
		&self.layer_composite,
		frame,
		{
			pixel_ratio = self.pixel_ratio,
			renderable_size = renderable_size,
			scissor_rect = scissor_rect,
			composites_with_frame_depth = composites_with_frame_depth,
		},
	)
	defer paint_parameters_destroy(&parameters)

	// - UPLOAD --------------------------------------------------------
	// The tiles' atlas first, whose textures the tiles bind, then the
	// tiles' buckets.
	render_orchestrator_begin_sprites(orchestrator, parameters.context_, frame.time_point)
	render_orchestrator_upload_atlas(orchestrator, gpu, parameters.context_)
	sources_ready := render_orchestrator_upload_sources(
		orchestrator,
		gpu,
		parameters.context_,
		update_parameters.still_image != 0,
	)

	// - DRAW UPDATE ---------------------------------------------------
	// The layers' draws of the frame.
	uploaded := mln_style.clock_now(nil)
	prepare_repaint := render_orchestrator_update_layer_draws(orchestrator, gpu, update_parameters, &parameters, frame)
	layers_updated := mln_style.clock_now(nil)

	// What the frame's update and draw update replaced goes before the
	// uploads make what replaces it.
	draw_context_destroy_released(parameters.context_, gpu)

	// - DRAW UPLOAD ---------------------------------------------------
	main_restarts, frame_depth_composite_restarts := render_orchestrator_main_pass_restarts(
		orchestrator,
		image.targets.depth_stencil != nil,
		parameters.context_.caps.stencil_clear,
	)
	main_targets := image.targets
	main_targets.sample_count = 1
	msaa: Maybe(Msaa_Attachments)
	if wants_msaa {
		msaa_targets := main_targets
		msaa_targets.sample_count = sample_count
		if attachments, ok := msaa_target_prepare(
			&self.msaa_target,
			gpu,
			parameters.context_,
			image.size,
			msaa_targets,
			!main_restarts,
		); ok {
			msaa = attachments
			main_targets = msaa_targets
		}
	} else {
		msaa_target_destroy(&self.msaa_target)
	}
	if attachments, ok := msaa.?; !ok || attachments.depth_stencil == nil {
		// Without the multisampled attachments, a target whose own depth
		// attaches to no other color composites no group with it: the layers
		// make their draws again.
		if parameters.composites_with_frame_depth != frame_depth_attachable {
			composites_with_frame_depth = frame_depth_attachable
			parameters.composites_with_frame_depth = frame_depth_attachable
			prepare_repaint = repaint_merge(
				prepare_repaint,
				render_orchestrator_update_layer_draws(orchestrator, gpu, update_parameters, &parameters, frame),
			)
			draw_context_destroy_released(parameters.context_, gpu)
		}
	}
	draw_groups := draw_groups_make()
	defer draw_groups_destroy(&draw_groups)
	preserves_alpha := mln_gfx.gpu_preserves_alpha(gpu, image.color)
	// Whether the frame draws into a texture with alpha, as a group reads what
	// its target doesn't keep.
	copy_for_alpha := false
	for layer in orchestrator.layers {
		groups := render_layer_draw_groups(layer)
		if !preserves_alpha {
			for &group in groups {
				copy_for_alpha ||= group_needs_frame_alpha(&group, parameters.context_)
			}
		}
		draw_groups_add(&draw_groups, groups)
	}
	draw_groups_finish(&draw_groups)
	cutoffs := render_orchestrator_pass_cutoffs(orchestrator)
	clip_layer_depth := !view_is_globe(state) && !view_shows_horizon(state) && !frame.terrain
	render_orchestrator_upload_draws(
		orchestrator,
		gpu,
		parameters.context_,
		draw_groups.count,
		cutoffs,
		clip_layer_depth,
	)
	projections := make([]mln_gfx.Projection_UBO, len(draw_groups.clip_tiles), context.temp_allocator)
	for tile, i in draw_groups.clip_tiles {
		projections[i] = tile_projection_ubo_for_transform(tile, parameters.transform_params, TILE_TRANSFORM_NONE)
	}
	clip_masks_update(
		parameters.clip_masks,
		gpu,
		parameters.context_,
		view_is_globe(&parameters.transform_params.view),
		draw_groups.clip_tiles[:],
		projections,
	)
	render_terrain_upload_drapes(&orchestrator.terrain, gpu, &parameters)
	// A frame whose depth and stencil draw only with its target's color
	// draws with the layer composite's own where it draws into the
	// composite's texture, unless the host reads them after the frame:
	// its layers that blend in the shader then blend as `normal`.
	frame_copy: Maybe(Frame_Copy_Formats)
	if color, ok := image.targets.color.?; ok {
		if image.depth_stencil != nil && !composites_with_frame_depth {
			if !image.keeps_depth {
				frame_copy = Frame_Copy_Formats {
					color         = color,
					depth_stencil = image.targets.depth_stencil,
				}
			}
		} else {
			frame_copy = Frame_Copy_Formats {
				color = color,
			}
		}
	}
	if layer_composite := parameters.layer_composite; layer_composite != nil {
		layer_composite_update(
			layer_composite,
			gpu,
			parameters.context_,
			{
				size = image.size,
				formats = frame_copy,
				copy_for_alpha = copy_for_alpha,
				sample_count = main_targets.sample_count,
				transient_msaa = !frame_depth_composite_restarts,
				allow_frame_depth = composites_with_frame_depth,
			},
			draw_groups.composited[:],
		)
		// The pipelines of the draws, whose vertex layouts the uploads made,
		// and of the layer composite, which made its texture, compile
		// together before the passes need them, on a backend that compiles
		// pipelines off the thread that draws.
		if mln_gfx.gpu_prepares_pipelines(gpu) {
			layers_test_depth := !view_is_globe(state) && !frame.terrain
			jobs := make([dynamic]mln_gfx.Compile_Job)
			passes := Map_Passes {
				targets           = main_targets,
				draw_groups_count = draw_groups.count,
				depth_test_cutoff = cutoffs.depth_test,
				layers_test_depth = layers_test_depth,
			}
			context_ := parameters.context_

			render_orchestrator_prepare_pipelines(
				orchestrator,
				gpu,
				context_,
				layer_composite,
				parameters.clip_masks,
				passes,
				&jobs,
			)
			layer_composite_prepare_copy_pipeline(layer_composite, gpu, context_, &jobs)
			run_now(jobs)
		}
	}
	global_paint_params_ubo_ := paint_parameters_global_paint_params(&parameters)
	draw_context_write_global_uniform_buffer(
		parameters.context_,
		gpu,
		mln_gfx.PAINT_PARAMS_ID,
		&global_paint_params_ubo_,
	)
	// What the uploads replaced goes before the passes make what
	// replaces it, such as a draw's geometry.
	draw_context_destroy_released(parameters.context_, gpu)
	layers_uploaded := mln_style.clock_now(nil)

	// - DRAW ----------------------------------------------------------
	sprite_repaint, sprites_changed := render_orchestrator_draw_sprites(
		orchestrator,
		gpu,
		&parameters,
		frame.time_point,
	)
	if update_parameters.mode == .Continuous && update_parameters.still_image == 0 {
		prepare_repaint = repaint_merge(prepare_repaint, sprite_repaint)
	}
	// The 3D layers draw into depth from 0 to the passes' depth range
	// size, which the draw groups' count sets, and the layers that the
	// frame lends its commands draw with the projection that the frame's
	// result reports.
	depth_layout := layer_depth_layout_for_groups(
		draw_groups.count,
		paint_parameters_needs_horizon_depth_span(&parameters),
	)
	clip_depth := parameters.context_.caps.clip_depth
	frame_transform := compute(&frame.transform, depth_layout.range_size, clip_depth, frame.terrain)
	parameters.lent_transform = frame_transform
	ended := draw(
		orchestrator,
		gpu,
		&parameters,
		frame,
		image,
		msaa,
		main_targets,
		draw_groups.count,
		cutoffs,
		depth_layout,
	)
	render_terrain_count(&orchestrator.terrain, parameters.context_)
	start_rendering := mln_style.clock_now(nil)
	if ended != nil {
		draw_context_fail(parameters.context_, draw_error_message("Ending the frame's pass failed", ended))
	}
	error: mln_style.Error
	if message, failed := resources_device_take_failure(&parameters.context_.device).?; failed {
		error = mln_style.error_clone(mln_style.error_failed(message), support.process_allocator())
	}
	paint_parameters_destroy(&parameters)

	self.timings.layers = time.tick_diff(uploaded, layers_updated)
	self.timings.upload = time.tick_diff(start, uploaded) + time.tick_diff(layers_updated, layers_uploaded)
	self.frame_transform = frame_transform
	repaint := repaint_merge(repaint_merge(frame.repaint, orchestrator.terrain.drapes.repaint), prepare_repaint)
	if sprites_changed {
		emit(events, pending, Renderer_Event_Invalidate{})
	}
	sprites_ready := !sprites_changed && !tile_store_waits_for_layer_images(&orchestrator.tile_store)
	mode: Render_Mode = .Full if frame.loaded && sources_ready && sprites_ready else .Partial
	placement_changed, started, symbols_started := frame.placement_changed, frame.started, frame.symbols_started
	render_orchestrator_recycle_tile_projections(orchestrator, frame_.frame)
	return {
		mode = mode,
		error = error,
		pass_ended = ended == nil,
		repaint = repaint,
		placement_changed = placement_changed,
		still_image = update_parameters.still_image,
		update_id = update_parameters.update_id,
		started = started,
		symbols_started = symbols_started,
		updated = updated,
		layers_uploaded = layers_uploaded,
		start_rendering = start_rendering,
	}
}

// The end of a frame that `encoder_encode` encoded, once its
// target submitted and handed it off as `handoff`: invalidates state if
// submission or drawing failed, destroys what the uploads and the passes
// replaced, and reports the frame with the rendering stats.
//
// Takes ownership of `frame`; `events` is nil for none, and a non-nil
// `handoff_err` stands for `handoff` (`renderer_finish_frame`).
@(private = "file")
encoder_finish :: proc(
	self: ^Encoder,
	gpu: ^mln_gfx.Gpu,
	orchestrator: ^Render_Orchestrator,
	events: ^Renderer_Events,
	pending: ^Maybe([dynamic]Renderer_Event),
	frame: Drawn_Frame,
	handoff: mln_gfx.Handoff,
	handoff_err: mln_gfx.Error,
) {
	_, read_back := handoff.(mln_gfx.Handoff_Read_Back)
	read_back = read_back && handoff_err == nil
	submitted_ok := frame.pass_ended && handoff_err == nil
	error := frame.error
	if error == nil && handoff_err != nil {
		error = mln_style.error_clone(mln_style.error_failed(handoff_err.message), support.process_allocator())
	}
	submitted := mln_style.clock_now(nil)
	context_ := &self.context_
	if !submitted_ok {
		// The writes a failed submission dropped, of dynamic vertices too,
		// which the next updates write only where they change.
		draw_context_write_dynamic_vertices_again(context_)
	}
	// A target that a frame that failed to submit drew may hold nothing.
	draw_context_end_targets(context_, submitted_ok)
	// A drape or retained layer draw of a frame that failed may lack what
	// failed: redraw every drape and rebuild layer draws in the next frame.
	if error != nil {
		render_terrain_redraw_drapes(&orchestrator.terrain)
		render_orchestrator_invalidate_layer_draws(orchestrator)
	}
	if !submitted_ok || error != nil {
		render_orchestrator_invalidate_sprites(orchestrator)
		render_orchestrator_invalidate_cached_passes(orchestrator)
	}
	counters := &context_.device.stats
	// The frame read back counts as a framebuffer, as an offscreen
	// texture does.
	counters.num_frame_buffers = i32(read_back)
	counters.rendering_time = time.duration_seconds(time.tick_diff(frame.start_rendering, submitted))
	// What the uploads and the passes replaced.
	draw_context_destroy_released(context_, gpu)
	elapsed := time.tick_diff(frame.started, mln_style.clock_now(nil))
	counters.encoding_time = time.duration_seconds(elapsed) - counters.rendering_time
	stats := mln_gfx.shared_rendering_stats_create(context_.device.stats, support.process_allocator())

	self.timings.sources = time.tick_diff(frame.started, frame.symbols_started)
	self.timings.symbols = time.tick_diff(frame.symbols_started, frame.updated)
	self.timings.draw = time.tick_diff(frame.layers_uploaded, submitted)

	emit(
		events,
		pending,
		Renderer_Event_Render_Frame_Finished {
			mode = frame.mode,
			repaint = frame.repaint,
			placement_changed = frame.placement_changed,
			still_image = frame.still_image,
			update_id = frame.update_id,
			stats = stats,
			error = error,
		},
	)

	if frame.mode == .Partial {
		self.render_state = .Partial
	} else if self.render_state != .Fully {
		self.render_state = .Fully
		emit(events, pending, Renderer_Event_Render_Map_Finished{})
	}
}

// What `draw` draws inside the frame's pass.
@(private = "file")
draw_main_pass :: proc(
	orchestrator: ^Render_Orchestrator,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	image: ^mln_gfx.Frame_Image,
	num_draw_groups: u32,
	globe: bool,
) {
	// The sky.
	sky_pass_render_sky(&orchestrator.sky_pass, gpu, parameters, num_draw_groups + 1)

	// The opaque pass: front to back with the depth buffer, except on the
	// globe, where 2D layers carry no depth and are painted bottom to top.
	parameters.pass_state.pass = .Opaque
	if globe {
		parameters.pass_state.current_layer = num_draw_groups - 1
		render_orchestrator_render_draw_groups(orchestrator, gpu, parameters, .Bottom_Up)
	} else {
		parameters.pass_state.current_layer = 0
		render_orchestrator_render_draw_groups(orchestrator, gpu, parameters, .Top_Down)
	}

	// The translucent pass. The planet goes into the depth buffer first, so
	// 3D geometry behind the horizon stays hidden. Over terrain, each stack
	// of draped layers draws its surface where its first layer draws, and
	// the surface's depth goes first where a 3D layer draws before that.
	parameters.pass_state.pass = .Translucent
	globe_depth_pass_render(&orchestrator.globe_depth_pass, gpu, parameters)
	render_terrain_render_depth(&orchestrator.terrain, gpu, parameters)
	parameters.pass_state.current_layer = num_draw_groups - 1
	render_orchestrator_render_draw_groups(orchestrator, gpu, parameters, .Bottom_Up)

	// The atmosphere.
	sky_pass_render_atmosphere(&orchestrator.sky_pass, gpu, parameters, num_draw_groups + 1)

	// The frame, where it drew into the layer composite's texture, copied
	// into the target.
	present := Open_Pass {
		label = "main buffer",
		color = mln_gfx.Color_Attachment{texture = image.color, load = {0.0, 0.0, 0.0, 0.0}},
		size = image.size,
		targets = {color = image.targets.color, sample_count = 1},
	}
	if err := paint_parameters_present_frame(parameters, gpu, present); err != nil {
		draw_context_fail(parameters.context_, draw_error_message("Copying the frame into its target failed", err))
	}
}

// The draw section of a frame's encode: encodes the passes of `frame` into
// `image` through `gpu`, which holds the frame's work until it is
// submitted, each pass drawing the `num_draw_groups` draw groups at depths
// below the range size of `depth_layout`. The frame's pass draws into `msaa`,
// where it is given, which resolve into `image`; `main_targets` are its formats.
@(private = "file")
draw :: proc(
	orchestrator: ^Render_Orchestrator,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	frame: ^Render_Frame,
	image: ^mln_gfx.Frame_Image,
	msaa: Maybe(Msaa_Attachments),
	main_targets: mln_gfx.Target_Formats,
	num_draw_groups: int,
	cutoffs: Pass_Cutoffs,
	depth_layout: Layer_Depth_Layout,
) -> mln_gfx.Gpu_Error {
	// The ground's depth, which the layers that stand on terrain hide
	// behind, in a pass of its own.
	render_terrain_render_ground(&orchestrator.terrain, gpu, parameters)

	// The layers' targets and the shared targets, which the passes sample,
	// and what the layers do with the frame's commands before its passes;
	// then the terrain's drapes, each after its layers' targets.
	render_orchestrator_before_passes(orchestrator, gpu, parameters)
	render_terrain_render_drapes(&orchestrator.terrain, gpu, parameters)
	render_orchestrator_render_shadows(orchestrator, gpu, parameters)

	// The frame's pass, cleared to the backdrop, which shows where there are
	// no tiles. Its depth and stencil go once the frame is done, unless the
	// host reads them.
	background := mln_style.color_to_premultiplied(frame.background_color)
	color := mln_gfx.Rgba{background.r, background.g, background.b, background.a}
	store: mln_gfx.Store_Op = .Store if image.keeps_depth else .Discard
	layer_composite := parameters.layer_composite
	frame_texture: Maybe(mln_gfx.Texture_Id)
	frame_depth_stencil: Maybe(mln_gfx.Texture_Id)
	if layer_composite != nil {
		frame_texture = layer_composite_frame_texture(layer_composite)
		frame_depth_stencil = layer_composite_frame_depth_stencil(layer_composite)
	}
	if frame_depth_stencil == nil {
		frame_depth_stencil = image.depth_stencil
	}
	pass := Open_Pass {
		label = "main buffer",
		color = mln_gfx.Color_Attachment{texture = frame_texture.? or_else image.color, load = color},
		size = image.size,
		targets = main_targets,
	}
	if attachments, multisampled := msaa.?; multisampled {
		pass.color = mln_gfx.Color_Attachment {
			texture        = attachments.color,
			load           = color,
			store          = .Discard,
			resolve_target = frame_texture.? or_else image.color,
		}
		frame_depth_stencil = attachments.depth_stencil
	}
	if texture, ok := frame_depth_stencil.?; ok {
		pass.depth_stencil = mln_gfx.depth_stencil_attachment_cleared(texture, store)
	}
	state := pass_state_make(.Opaque, depth_layout, parameters.frame_scissor)
	state.depth_test_cutoff = cutoffs.depth_test
	state.opaque_pass_cutoff = cutoffs.opaque_pass
	render_orchestrator_account_main_pass_groups(orchestrator, parameters, pass.targets.depth_stencil != nil, &state)
	outer := paint_parameters_enter_pass(parameters, gpu, pass, state) or_return
	globe := view_is_globe(&frame.transform.view)
	draw_main_pass(orchestrator, gpu, parameters, image, u32(num_draw_groups), globe)
	return paint_parameters_leave_pass(parameters, gpu, outer)
}

// Pushes what `orchestrator` reported since the last call to `events`, the
// renderer's event queue (nil for none), or buffers it in `pending` when
// enabled.
@(private = "file")
report :: proc(
	orchestrator: ^Render_Orchestrator,
	events: ^Renderer_Events,
	pending: ^Maybe([dynamic]Renderer_Event),
) {
	taken := take_all(&orchestrator.events)
	defer delete(taken)
	for event in taken {
		emit(events, pending, event)
	}
}

// Pushes `event` to `events`, the renderer's event queue (nil for none), or
// appends it to `pending` when buffering is enabled without a queue. Takes
// ownership of `event`, which it destroys where neither takes it.
@(private = "file")
emit :: proc(events: ^Renderer_Events, pending: ^Maybe([dynamic]Renderer_Event), event: Renderer_Event) {
	event := event
	if events != nil {
		event_queue_push(events, event)
	} else if buffer, ok := &pending.?; ok {
		if cap(buffer) == 0 {
			reserve(buffer, 4) // The events of a frame.
		}
		append(buffer, event)
	} else {
		renderer_event_destroy(&event)
	}
}
