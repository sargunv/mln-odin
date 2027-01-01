package mln_engine

import "core:strings"
import "core:sync"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// A tile's transitions. `Tile_Update` is the one place that settles a tile,
// submits its jobs, replaces what it shows, and reports its actions: a
// `.Start_Parse` when its pipeline becomes active, an `.End_Parse` when contents
// install (after a `.Start_Parse` if none was reported), and a `.Cancelled` when
// an active tile is reset or let go of.

// A tile, its source and the store, borrowed for a transition. Built on the
// stack by `tile_update_make`; never stored past it.
@(private)
Tile_Update :: struct {
	source:       ^Source_Info, // Borrowed: valid for the transition.
	tile:         ^Tile, // Borrowed: valid for the transition.
	store:        ^Store_Context, // Borrowed: valid for the transition.
	// Whether the tile's pipeline was active when its parse events last said so.
	was_active:   bool,
	// The tile showed new contents.
	installed:    bool,
	// About how much the contents shown during the transition have to upload to the
	// GPU: a geometry tile's buckets, or `RASTER_UPLOAD_UNITS`.
	upload_units: int,
}

// The upload units of one decoded raster or DEM tile.
@(private = "file")
RASTER_UPLOAD_UNITS :: 8

// Begins a transition of `tile`. End it with `tile_update_report`, after which
// `installed` says whether the tile showed new contents.
@(private, require_results)
tile_update_make :: proc(source: ^Source_Info, tile: ^Tile, store: ^Store_Context) -> Tile_Update {
	return {source = source, tile = tile, store = store, was_active = pipeline_is_active(&tile.pipeline)}
}

when ODIN_TEST {
	@(private, require_results)
	tile_update_parts :: proc(self: ^Tile_Update) -> (source: ^Source_Info, tile: ^Tile) {
		return self.source, self.tile
	}
}

@(private, require_results)
tile_update_key :: proc(self: ^Tile_Update) -> Job_Tile_Key {
	return source_info_tile_key(self.source, self.tile)
}

// What a geometry tile shows, or nil. Borrowed: valid until the tile shows
// others.
@(private = "file")
tile_update_shown_geometry :: proc(self: ^Tile_Update) -> ^Geometry_Contents {
	contents := tile_contents(self.tile)
	return contents_geometry(contents) if contents != nil else nil
}

// The answer of the layout that replaces the one shown, in flight or ready to
// resume, or nil. `idle` is true when there is no such layout and none to come,
// so that what the tile shows counts. Borrowed: valid until the work changes.
@(private = "file")
tile_update_replacement_answer :: proc(self: ^Tile_Update) -> (answer: ^Answer, idle: bool) {
	layout := pipeline_layout(&self.tile.pipeline)
	if layout == nil {
		return nil, true
	}
	switch &work in layout.work {
	case Running:
		answer = &work.answer
	case Resume:
		answer = &work.answer
	case Layout_Work_Idle:
		idle = true
	case Layout_Work_Queued, Layout_Work_Superseded, Waiting:
	}
	return answer, idle
}

// Queued work for `next`, or idle for nil. Takes ownership of `next`.
@(private = "file")
decode_work_next :: proc(next: Data) -> Decode_Work {
	if next == nil {
		return Decode_Work_Idle{}
	}
	return Decode_Work_Queued(next)
}

// Whether `needs` names an image that `known`, the dependencies a layout was
// given, lacks.
@(private = "file")
needs_more_images :: proc(needs, known: ^Dependencies) -> bool {
	for id, want in needs.images {
		if asked, ok := known.images[id]; !ok || !image_request_covers(asked, want) {
			return true
		}
	}
	for id in mln_style.sorted_set_iter(&needs.unavailable_images) {
		if !mln_style.sorted_set_contains(&known.unavailable_images, id) {
			return true
		}
	}
	return false
}

// Takes the origin's state out of the tile; `ok` is false for a tile without
// one. Put it back with `self.tile.load.state = state`.
//
// Until then the tile's `load.state` is zero, so a call that comes back here
// does nothing.
@(private, require_results)
tile_update_take_state :: proc(self: ^Tile_Update) -> (state: support.Erased, ok: bool) {
	state = self.tile.load.state
	self.tile.load.state = {}
	return state, state.ptr != nil
}

// Takes the source's origin and its state of the tile out of the source and the
// tile, to call the origin with this transition; `ok` is false while the origin
// is out for its update, and for a tile without a state. Put both back with
// `tile_update_put_origin`.
//
// Until then the source's `origin` is nil, so a call that comes back here does
// nothing.
@(private = "file", require_results)
tile_update_take_origin :: proc(self: ^Tile_Update) -> (origin: ^Erased_Origin, state: support.Erased, ok: bool) {
	if self.source.origin == nil {
		return
	}
	state = tile_update_take_state(self) or_return
	origin = self.source.origin
	self.source.origin = nil
	return origin, state, true
}

@(private = "file")
tile_update_put_origin :: proc(self: ^Tile_Update, origin: ^Erased_Origin, state: support.Erased) {
	self.tile.load.state = state
	self.source.origin = origin
}

// Starts a new tile through its source's origin.
@(private)
tile_update_start :: proc(self: ^Tile_Update) {
	origin := self.source.origin
	if origin == nil {
		return
	}
	self.source.origin = nil
	self.tile.load.source_version = erased_origin_source_version(origin)
	self.tile.load.state = erased_origin_start(origin, self)
	self.source.origin = origin
}

// Starts a new load of the tile, returning its load id. A previously failed
// tile becomes loading again; a ready tile stays ready while a background
// revalidation runs.
@(private)
tile_update_begin_load :: proc(self: ^Tile_Update) -> u64 {
	load := source_info_next(self.source)
	self.tile.load.current = load
	if _, failed := self.tile.load.status.(Load_Status_Failed); failed {
		self.tile.load.status = Load_Status_Loading{}
	}
	return load
}

// Sets how much the cover needs the tile, notifying its origin on first
// assignment and whenever necessity changes.
@(private)
tile_update_set_necessity :: proc(self: ^Tile_Update, necessity: Tile_Necessity) {
	previous := self.tile.load.necessity
	self.tile.load.necessity = necessity
	if previous == necessity {
		return
	}
	if origin, state, ok := tile_update_take_origin(self); ok {
		erased_origin_set_necessity(origin, support.erased_lend(state), previous, self)
		tile_update_put_origin(self, origin, state)
	}
}

// Refreshes the tile if its recorded source version lags behind its
// origin's (`Tile_Origin_Type.source_version`).
@(private)
tile_update_refresh_if_stale :: proc(self: ^Tile_Update) {
	if self.source.origin == nil {
		return
	}
	version := erased_origin_source_version(self.source.origin)
	if self.tile.load.source_version == version {
		return
	}
	if origin, state, ok := tile_update_take_origin(self); ok {
		if erased_origin_refresh(origin, support.erased_lend(state), self) {
			self.tile.load.source_version = version
		}
		tile_update_put_origin(self, origin, state)
	}
}

// Retries a required tile's failed loads.
@(private)
tile_update_retry_failed_load :: proc(self: ^Tile_Update) {
	if tile_store_loading_load_necessity(&self.tile.load) != .Required {
		return
	}
	if origin, state, ok := tile_update_take_origin(self); ok {
		erased_origin_retry(origin, support.erased_lend(state), self)
		tile_update_put_origin(self, origin, state)
	}
}

// Takes in `reply`, which came for the tile's latest load. Takes ownership of
// `reply` on every path.
@(private)
tile_update_receive :: proc(self: ^Tile_Update, reply: support.Erased) {
	origin, state, ok := tile_update_take_origin(self)
	if !ok {
		reply := reply
		support.erased_destroy(&reply)
		return
	}
	erased_origin_receive(origin, support.erased_lend(state), reply, self)
	tile_update_put_origin(self, origin, state)
}

// Takes in a geometry tile's `data`, which a load delivered: nil for an empty
// tile, whose contents show without a worker. Takes ownership of `data` on
// every path.
@(private)
tile_update_take_data :: proc(self: ^Tile_Update, data: Maybe(Tile_Tile_Data)) {
	data := data
	layout := pipeline_layout(&self.tile.pipeline)
	if layout == nil {
		if data, ok := &data.?; ok {
			tile_tile_data_destroy(data)
		}
		return
	}
	self.tile.load.status = Load_Status_Ready{}
	self.tile.load.stand_in = Stand_In_Normal{}
	if previous, ok := &layout.data.?; ok {
		loaded_geometry_destroy(previous)
	}
	layout.data = nil
	loaded, has_data := data.?
	if has_data {
		key := Data_Key {
			source = self.source.key,
			tile   = self.tile.id.canonical,
			load   = source_info_next(self.source),
		}
		layout.data = Loaded_Geometry{key, loaded}
	}
	if !has_data || (layout.style != nil && len(layout.style.layers) == 0) {
		layout_clear_work(layout, source_info_next(self.source))
		tile_update_install(self, Contents(Contents_Empty{}))
		return
	}
	has_ext_aux := layout.style != nil && source_transforms_has_external_aux(layout.style.transforms)
	layout_queue(layout, source_info_next(self.source))
	// A request that follows, such as for the network after the
	// cache's data, comes after the parse it starts.
	tile_update_report(self)
	if self.source.synchronous && !has_ext_aux {
		tile_update_run_inline(self, nil)
	}
}

// Takes in a load's answer that the source has no tile here: a tile of
// another zoom level draws in its place.
@(private)
tile_update_take_missing :: proc(self: ^Tile_Update) {
	tile_update_take_missing_down_to(self, nil)
}

// Takes in a load's answer that the source has no tile here, optionally
// limiting stand-in ancestors to `lowest_zoom` and above. Installed inline
// without hitting workers.
@(private)
tile_update_take_missing_down_to :: proc(self: ^Tile_Update, lowest_zoom: Maybe(u8)) {
	self.tile.load.status = Load_Status_Ready{}
	self.tile.load.stand_in = Stand_In_Missing {
		lowest_zoom = lowest_zoom,
	}
	generation := source_info_next(self.source)
	switch &pipeline in self.tile.pipeline {
	case ^Layout:
		if data, ok := &pipeline.data.?; ok {
			loaded_geometry_destroy(data)
		}
		pipeline.data = nil
		layout_clear_work(pipeline, generation)
	case Decode:
		decode_clear_work(&pipeline, generation)
	}
	tile_update_install(self, nil)
}

// Takes in a raster or raster-dem tile's encoded image, which a load delivered.
// A tile without one, for a nil `data`, shows `Contents_Empty` at once. Takes
// ownership of `data`, a strong reference, on every path.
@(private)
tile_update_take_image :: proc(self: ^Tile_Update, data: Data) {
	generation := source_info_next(self.source)
	decode, is_decode := &self.tile.pipeline.(Decode)
	if !is_decode {
		support.arc_release(data)
		return
	}
	self.tile.load.status = Load_Status_Ready{}
	self.tile.load.stand_in = Stand_In_Normal{}
	if data != nil {
		decode_queue(decode, generation, data)
		tile_update_report(self)
	} else {
		decode_clear_work(decode, generation)
		tile_update_install(self, Contents(Contents_Empty{}))
	}
}

// Waits for a new answer while the previous data remains available for layout.
@(private)
tile_update_reload :: proc(self: ^Tile_Update) {
	self.tile.load.status = Load_Status_Loading{}
}

// A load found the tile's data unchanged.
@(private)
tile_update_keep_data :: proc(self: ^Tile_Update) {
	self.tile.load.status = Load_Status_Ready{}
}

// The tile couldn't load: it keeps what it shows. Copies `error`.
@(private)
tile_update_fail :: proc(self: ^Tile_Update, error: mln_style.Error) {
	tile_update_fail_load(self, error, false)
}

// The tile's load failed and waits to be retried: it keeps what it shows,
// and the cache evicts it if it isn't renderable. Copies `error`.
@(private)
tile_update_fail_retrying :: proc(self: ^Tile_Update, error: mln_style.Error) {
	tile_update_fail_load(self, error, true)
}

// Copies `error`.
@(private = "file")
tile_update_fail_load :: proc(self: ^Tile_Update, error: mln_style.Error, retrying: bool) {
	self.tile.load.status = Load_Status_Failed {
		retrying = retrying,
	}
	tile_update_action(self, .Error)
	store_context_error(self.store, self.source.id, self.tile.id, error)
}

// The tile couldn't lay out or decode what its origin delivered: it
// keeps what it shows, and the origin hears of it. Copies `error`.
@(private = "file")
tile_update_fail_work :: proc(self: ^Tile_Update, error: mln_style.Error) {
	if _, loading := self.tile.load.status.(Load_Status_Loading); !loading {
		self.tile.load.status = Load_Status_Failed{}
	}
	tile_update_action(self, .Error)
	store_context_error(self.store, self.source.id, self.tile.id, error)
	self.was_active = pipeline_is_active(&self.tile.pipeline)
	if origin, state, ok := tile_update_take_origin(self); ok {
		erased_origin_failed(origin, support.erased_lend(state), self)
		tile_update_put_origin(self, origin, state)
	}
}

// Borrows `style`: the tile takes a reference of its own.
@(private)
tile_update_set_style :: proc(
	self: ^Tile_Update,
	style: ^Source_Style,
	pixel_ratio: f32,
	granularity: mln_style.Subdivision_Granularity_Setting,
) {
	layout := pipeline_layout(&self.tile.pipeline)
	if layout == nil {
		return
	}
	// The glyphs in the answer of the layout it shows are another
	// glyphs URL's, or other font faces'.
	if layout.style != nil && !source_style_glyphs_as(layout.style, style) {
		if shown, ok := &self.tile.shown.?; ok {
			shown.answer_outdated = true
		}
	}
	previous := layout.style
	layout.style = support.arc_clone(style)
	support.arc_release(previous)
	layout.params.pixel_ratio = pixel_ratio
	layout.params.subdivision_granularity = granularity
	if layout.data == nil {
		return
	}
	if len(style.layers) == 0 {
		layout_clear_work(layout, source_info_next(self.source))
		tile_update_install(self, Contents(Contents_Empty{}))
		return
	}
	has_ext_aux := source_transforms_has_external_aux(style.transforms)
	layout_queue(layout, source_info_next(self.source))
	if self.source.synchronous && !has_ext_aux {
		tile_update_run_inline(self, nil)
	}
}

// Lays the tile out again if the images in `changed` touch what it shows
// or its work. A first try's reply tells for itself.
@(private)
tile_update_images_changed :: proc(
	self: ^Tile_Update,
	changed: ^map[string]struct{},
	available: ^mln_style.Sorted_Set(string),
) {
	names :: proc(deps: ^Dependencies, changed: ^map[string]struct{}) -> bool {
		for id in deps.images {
			if id in changed {
				return true
			}
		}
		return false
	}
	waits_for :: proc(
		needs: ^Dependencies,
		changed: ^map[string]struct{},
		available: ^mln_style.Sorted_Set(string),
	) -> bool {
		for id in mln_style.sorted_set_iter(&needs.unavailable_images) {
			if id in changed && mln_style.sorted_set_contains(available, id) {
				return true
			}
		}
		for id in needs.images {
			if id in changed && !mln_style.sorted_set_contains(available, id) {
				return true
			}
		}
		return false
	}
	geometry := tile_update_shown_geometry(self)
	shown := geometry != nil && names(geometry.deps, changed)
	work := false
	if layout := pipeline_layout(&self.tile.pipeline); layout != nil {
		switch &layout_work in layout.work {
		case Running:
			if known, ok := &layout_work.known.?; ok {
				work = names(known, changed)
			}
		case Resume:
			work = names(&layout_work.known, changed)
		case Waiting:
			work = waits_for(&layout_work.needs, changed, available)
		case Layout_Work_Idle, Layout_Work_Queued, Layout_Work_Superseded:
		}
	}
	if shown || work {
		tile_update_relayout(self)
	}
}

// Lays the tile out again if it lacked a sprite or glyphs of a range that failed.
@(private)
tile_update_retry_failed_images_and_glyphs :: proc(self: ^Tile_Update) {
	tile_update_relayout_if_lacked(self, proc(answer: ^Answer) -> bool {
		return answer.failed_sprite || !mln_style.sorted_set_is_empty(&answer.failed_glyphs)
	})
}

// Lays the tile out again if it lacked glyphs of a range in
// `recovered`, ranges that loaded after failing.
@(private)
tile_update_glyphs_recovered :: proc(self: ^Tile_Update, recovered: ^Glyph_Ranges) {
	tile_update_relayout_if_lacked(self, proc(answer: ^Answer, recovered: ^Glyph_Ranges) -> bool {
			for range in mln_style.sorted_set_iter(&answer.failed_glyphs) {
				if mln_style.sorted_set_contains(recovered, range) {
					return true
				}
			}
			return false
		}, recovered)
}

// Retries failed layout resources for this tile: in place when the tile is
// waiting on dependencies, or by relaying out when a built/shown answer
// lacked one. Re-reports cached permanent failures for the active still
// request.
@(private)
tile_update_retry_failed_layer_resources :: proc(self: ^Tile_Update) {
	layout := pipeline_layout(&self.tile.pipeline)
	if layout != nil {
		if waiting, ok := &layout.work.(Waiting); ok {
			store_context_report_permanent_layer_resource_failures(
				self.store,
				mln_style.sorted_map_values(&waiting.wait.layer_resources.held),
			)
			layer_resource_wait_retry(&waiting.wait.layer_resources)
			waiting.wait.revisions = nil
			return
		}
	}
	if answer, idle := tile_update_replacement_answer(self); answer != nil {
		store_context_report_permanent_layer_resource_failures(
			self.store,
			mln_style.sorted_map_values(&answer.held_layer_resources),
		)
	} else if idle {
		if geometry := tile_update_shown_geometry(self); geometry != nil {
			store_context_report_permanent_layer_resource_failures(
				self.store,
				mln_style.sorted_map_values(&geometry.answer.held_layer_resources),
			)
		}
	}
	tile_update_relayout_if_lacked(self, proc(answer: ^Answer) -> bool {
		for key in mln_style.sorted_set_iter(&answer.failed_layer_resources) {
			resource, held := mln_style.sorted_map_get(&answer.held_layer_resources, key)
			if !held {
				return true
			}
			state := layer_resource_state(resource^, context.temp_allocator)
			defer resource_state_destroy(&state, context.temp_allocator)
			if failed, ok := state.(Resource_State_Failed); ok && failed.retry {
				return true
			}
		}
		return false
	})
}

// Restarts transiently failed draw resources held by the tile's shown
// buckets, when the tile isn't already replacing its layout.
@(private)
tile_update_retry_failed_draw_resources :: proc(self: ^Tile_Update) {
	layout := pipeline_layout(&self.tile.pipeline)
	if layout == nil {
		return
	}
	if _, idle := layout.work.(Layout_Work_Idle); !idle {
		return
	}
	if geometry := tile_update_shown_geometry(self); geometry != nil {
		store_context_retry_contents_resources(self.store, geometry)
	}
}

// Lays the tile out again if its layout lacked a file in `recovered`,
// files that loaded after failing: each its layer type, its format kind and its
// URL, as `layer_resource_store_take_recovered` gives them.
@(private)
tile_update_layer_resources_recovered :: proc(
	self: ^Tile_Update,
	recovered: ^mln_style.Sorted_Set(Layer_Resource_Store_Failed_Layout),
) {
	tile_update_relayout_if_lacked(
		self,
		proc(answer: ^Answer, recovered: ^mln_style.Sorted_Set(Layer_Resource_Store_Failed_Layout)) -> bool {
			for key in mln_style.sorted_set_iter(&answer.failed_layer_resources) {
				for loaded in mln_style.sorted_set_iter(recovered) {
					if key.layer_type == loaded.layer_type && key.kind == loaded.kind && key.url == loaded.url {
						return true
					}
				}
			}
			return false
		},
		recovered,
	)
}

// Lays the tile out again if `lacked` holds for the tile's active answer:
// its in-flight/ready replacement when one exists, or its shown contents
// when `Layout_Work_Idle`. Always marks a matching shown answer outdated so a
// `Layout_Work_Queued` layout for data/style changes won't reuse its cached
// failure, while letting a `Waiting` layout consume recovery in place.
@(private = "file")
tile_update_relayout_if_lacked :: proc {
	tile_update_relayout_if_lacked_plain,
	tile_update_relayout_if_lacked_data,
}

@(private = "file")
tile_update_relayout_if_lacked_plain :: proc(self: ^Tile_Update, lacked: proc(answer: ^Answer) -> bool) {
	tile_update_relayout_if_lacked_data(
		self,
		proc(answer: ^Answer, lacked: proc(answer: ^Answer) -> bool) -> bool {return lacked(answer)},
		lacked,
	)
}

@(private = "file")
tile_update_relayout_if_lacked_data :: proc(
	self: ^Tile_Update,
	lacked: proc(answer: ^Answer, data: $D) -> bool,
	data: D,
) {
	geometry := tile_update_shown_geometry(self)
	shown_lacked := geometry != nil && lacked(&geometry.answer, data)
	if shown_lacked {
		if shown, ok := &self.tile.shown.?; ok {
			shown.answer_outdated = true
		}
	}
	should_relayout := false
	if answer, idle := tile_update_replacement_answer(self); answer != nil {
		should_relayout = lacked(answer, data)
	} else if idle {
		should_relayout = shown_lacked
	}
	if should_relayout {
		tile_update_relayout(self)
	}
}

// Resolves the dependencies the tile waits for, and starts its next job
// with the resolved external auxiliary tiles (if any), which it borrows.
@(private)
tile_update_drive_with_aux :: proc(self: ^Tile_Update, aux_tiles: []Resolved_Aux_Tile) {
	if layout := pipeline_layout(&self.tile.pipeline); layout != nil {
		if waiting, ok := &layout.work.(Waiting); ok {
			if resume, resolved := store_context_resolve(self.store, waiting); resolved {
				layout_work_destroy(&layout.work)
				layout.work = resume
			}
		}
	}
	if self.source.synchronous {
		tile_update_run_inline(self, aux_tiles)
	} else if lane, run, ok := tile_update_next_job(self, false, aux_tiles); ok {
		jobs_submit(&self.store.jobs, lane, run, &self.store.inbox)
	}
}

// Takes ownership of `body` on every path.
@(private)
tile_update_apply_reply :: proc(self: ^Tile_Update, lane: Tile_Workers_Lane, id: Job_Id, body: Reply_Body) {
	body := body
	tile_id, is_tile := id.(Job_Id_Tile)
	if !is_tile {
		reply_body_destroy(&body)
		return
	}
	if tile_id.generation != pipeline_generation(&self.tile.pipeline) {
		// The superseded job finished: transition to Queued or Idle only
		// when the reply matches the tracked in-flight job id.
		switch &pipeline in self.tile.pipeline {
		case ^Layout:
			if work, superseded := &pipeline.work.(Layout_Work_Superseded); superseded && work.job.id == id {
				requeue := work.requeue
				layout_work_destroy(&pipeline.work)
				if requeue {
					pipeline.work = Layout_Work_Queued{}
				} else {
					pipeline.work = Layout_Work_Idle{}
				}
			}
		case Decode:
			if work, superseded := &pipeline.work.(Decode_Work_Superseded); superseded && work.job.id == id {
				next := work.next
				work.next = nil
				decode_work_destroy(&pipeline.work)
				pipeline.work = decode_work_next(next)
			}
		}
		destroy_on_workers(&self.store.pool, body, reply_body_destroy)
	} else if result, decoded := jobs_decode(&self.store.jobs, lane, body, self.store.allocator); decoded {
		tile_update_apply_result(self, id, result)
	}
	// Else a reply of a worker lost since: the loss, which comes next,
	// runs the job again.
}

// The worker of `lane` is gone: an in-flight job on it is abandoned and
// current work, if any, is queued to run again. Already-resolved
// `Waiting`/`Resume` states are preserved.
@(private)
tile_update_lane_lost :: proc(self: ^Tile_Update, lane: Tile_Workers_Lane) {
	if job := pipeline_in_flight(&self.tile.pipeline); job == nil || job.lane != lane {
		return
	}
	generation := source_info_next(self.source)
	switch &pipeline in self.tile.pipeline {
	case ^Layout:
		pipeline.generation = generation
		requeue := false
		switch &work in pipeline.work {
		case Running:
			requeue = true
		case Layout_Work_Superseded:
			requeue = work.requeue
		case Layout_Work_Idle, Layout_Work_Queued, Waiting, Resume:
			return
		}
		layout_work_destroy(&pipeline.work)
		if requeue {
			pipeline.work = Layout_Work_Queued{}
		} else {
			pipeline.work = Layout_Work_Idle{}
		}
	case Decode:
		pipeline.generation = generation
		next: Data
		switch &work in pipeline.work {
		case Decode_Work_Running:
			next = work.image
			work.image = nil
		case Decode_Work_Superseded:
			next = work.next
			work.next = nil
		case Decode_Work_Idle, Decode_Work_Queued:
			return
		}
		decode_work_destroy(&pipeline.work)
		pipeline.work = decode_work_next(next)
	}
}

@(private)
tile_update_action :: proc(self: ^Tile_Update, op: Tile_Operation) {
	store_context_action(self.store, self.source.id, self.tile.id, op)
}

// Emits `.Start_Parse` if the tile's pipeline became active since it last
// said so.
@(private)
tile_update_report :: proc(self: ^Tile_Update) {
	active := pipeline_is_active(&self.tile.pipeline)
	if active && !self.was_active {
		tile_update_action(self, .Start_Parse)
	}
	self.was_active = active
}

// Shows `contents`, or nothing for nil, with the source's feature state
// applied. Takes ownership of `contents`; what the tile showed is freed on the
// workers (`release`).
@(private = "file")
tile_update_install :: proc(self: ^Tile_Update, contents: Maybe(Contents)) {
	contents := contents
	shown: Maybe(Shown)
	upload_units := 0
	if contents, ok := &contents.?; ok {
		switch data in contents {
		case ^Geometry_Contents:
			upload_units = len(data.result.layer_render_data.buckets)
		case Contents_Empty:
		case Raster_Contents, Dem_Contents:
			upload_units = RASTER_UPLOAD_UNITS
		}
		store_context_hold_contents_resources(self.store, contents)
		version: u64
		if geometry := contents_geometry(contents); geometry != nil {
			// New buckets, which no draws copied yet.
			changed := changed_buckets_default(context.temp_allocator)
			defer changed_buckets_destroy(&changed)
			geometry_contents_set_feature_state(geometry, &self.source.feature_state.current_states, &changed)
			version = self.source.feature_state.version
		}
		shown = shown_make(contents^, version)
	}
	old := self.tile.shown
	self.tile.shown = shown
	if old, ok := old.?; ok {
		release(old.contents, &self.store.pool)
	}
	// A parse nothing reported, such as an empty or missing tile installed
	// inline, starts and ends at once.
	if !self.was_active {
		tile_update_action(self, .Start_Parse)
	}
	tile_update_action(self, .End_Parse)
	self.was_active = pipeline_is_active(&self.tile.pipeline)
	self.installed = true
	self.upload_units += upload_units
	store_context_changed(self.store)
}

// Drops the tile's data and style, and leaves it waiting for new ones.
@(private)
tile_update_reset :: proc(self: ^Tile_Update) {
	if self.was_active {
		tile_update_action(self, .Cancelled)
	}
	self.was_active = false
	self.tile.load.status = Load_Status_Loading{}
	self.tile.load.stand_in = Stand_In_Normal{}
	generation := source_info_next(self.source)
	if layout := pipeline_layout(&self.tile.pipeline); layout != nil {
		if data, ok := &layout.data.?; ok {
			loaded_geometry_destroy(data)
		}
		layout.data = nil
		support.arc_release(layout.style)
		layout.style = nil
		clear(&layout.last_aux)
		layout_clear_work(layout, generation)
	}
}

// Lays the tile out again, without the answer of the layout it shows.
@(private)
tile_update_relayout :: proc(self: ^Tile_Update) {
	if shown, ok := &self.tile.shown.?; ok {
		shown.answer_outdated = true
	}
	layout := pipeline_layout(&self.tile.pipeline)
	if layout == nil || layout.data == nil {
		return
	}
	if layout.style != nil && len(layout.style.layers) == 0 {
		layout_clear_work(layout, source_info_next(self.source))
		tile_update_install(self, Contents(Contents_Empty{}))
		return
	}
	has_ext_aux := layout.style != nil && source_transforms_has_external_aux(layout.style.transforms)
	layout_queue(layout, source_info_next(self.source))
	if self.source.synchronous && !has_ext_aux {
		tile_update_run_inline(self, nil)
	}
}

// Runs the tile's jobs here until it shows contents or waits.
@(private = "file")
tile_update_run_inline :: proc(self: ^Tile_Update, aux_tiles: []Resolved_Aux_Tile) {
	for {
		tile_update_report(self)
		_, run := tile_update_next_job(self, true, aux_tiles) or_break
		reply := inline_workers_run(run, self.store.allocator)
		tile_update_apply_result(self, reply.id, reply.result)
	}
}

// Puts the tile's next job in flight, if it has one and a lane has room; else
// `ok` is false. The caller owns `run`.
@(private = "file", require_results)
tile_update_next_job :: proc(
	self: ^Tile_Update,
	inline: bool,
	aux_tiles: []Resolved_Aux_Tile,
) -> (
	lane: Tile_Workers_Lane,
	run: Job_Run,
	ok: bool,
) {
	allocator := self.store.allocator
	tile := source_info_tile_key(self.source, self.tile)
	id: Job_Id
	job: Job
	superseded: ^In_Flight_Superseded
	switch &pipeline in self.tile.pipeline {
	case ^Layout:
		data, has_data := &pipeline.data.?
		style := pipeline.style
		if !has_data || style == nil {
			return
		}
		resume: Maybe(Resume)
		#partial switch &work in pipeline.work {
		case Layout_Work_Queued:
		case Resume:
			resume = work
		case:
			return
		}
		cached := false
		if !inline {
			lane, cached = jobs_place(&self.store.jobs, data.key, false) or_return
		}
		shown, is_shown := &self.tile.shown.?
		known: Maybe(Dependencies)
		answer: Answer
		images: ^mln_style.Shared_Sorted_Set(string)
		pipeline.work = Layout_Work_Queued{}
		if ready, is_resume := resume.?; is_resume {
			known, answer, images = ready.known, ready.answer, ready.images
		} else {
			// A first try starts with the answer the tile shows,
			// unless it is outdated, lacks a sprite that failed, or its glyphs fit no
			// atlas page.
			geometry: ^Geometry_Contents
			if is_shown && !shown.answer_outdated {
				geometry = contents_geometry(&shown.contents)
			}
			if geometry != nil && (geometry.answer.atlas_overflowed || geometry.answer.failed_sprite) {
				geometry = nil
			}
			answer = answer_clone(&geometry.answer, allocator) if geometry != nil else answer_default(allocator)
			images = support.arc_clone(self.store.images.available_images)
		}
		input: Data_Input = data.key
		if !cached {
			input = Data_Input_Full {
				key  = data.key,
				data = tile_tile_data_clone(&data.data),
			}
		}
		clear(&pipeline.last_aux)
		job_aux_tiles := make([dynamic]Aux_Tile_Input, 0, len(aux_tiles), allocator)
		aux_keys := make([dynamic]Data_Key, 0, len(aux_tiles), allocator)
		for &aux in aux_tiles {
			snapshot := Aux_Snapshot {
				source      = aux.source,
				known_empty = aux.known_empty,
			}
			loaded, is_loaded := &aux.data.?
			if is_loaded {
				snapshot.data_key = loaded.key
			}
			append(&pipeline.last_aux, snapshot)
			if !is_loaded {
				continue
			}
			append(&aux_keys, loaded.key)
			aux_input: Data_Input = loaded.key
			if inline || !jobs_is_cached_on(&self.store.jobs, loaded.key, lane) {
				aux_input = Data_Input_Full{loaded.key, tile_tile_data_clone(&loaded.data)}
			}
			append(&job_aux_tiles, Aux_Tile_Input{aux.source, aux_input})
		}
		params := pipeline.params
		params.first_load = !is_shown
		params.has_sprite_providers = self.store.images.sprites != nil
		job = Layout_Job {
			style            = support.arc_clone(style),
			available_images = support.arc_clone(images),
			data             = input,
			aux_tiles        = job_aux_tiles,
			params           = params,
			resolved         = support.arc_clone(answer.resolved),
		}
		id = Job_Id_Tile {
			tile       = tile,
			generation = pipeline.generation,
		}
		superseded = support.arc_create(In_Flight_Superseded{}, allocator)
		pipeline.work = Running {
			job      = {id, lane, support.arc_clone(superseded)},
			known    = known,
			answer   = answer,
			images   = images,
			aux_keys = aux_keys,
		}
	case Decode:
		queued := pipeline.work.(Decode_Work_Queued) or_return
		if !inline {
			lane = jobs_lane(&self.store.jobs) or_return
		}
		// The reference moves from the queued work to the running one.
		image := Data(queued)
		data := mln_wire.Payload(support.arc_clone(image))
		if encoding, dem := pipeline.dem.?; dem {
			job = Job_Dem {
				data     = data,
				encoding = encoding,
			}
		} else {
			job = Job_Raster {
				data   = data,
				pixels = self.source.raster_pixels,
			}
		}
		id = Job_Id_Tile {
			tile       = tile,
			generation = pipeline.generation,
		}
		superseded = support.arc_create(In_Flight_Superseded{}, allocator)
		pipeline.work = Decode_Work_Running {
			job   = {id, lane, support.arc_clone(superseded)},
			image = image,
		}
	}
	return lane, Job_Run{id = id, job = job, superseded = superseded}, true
}

// Applies `result`, the reply to job `id` of the current generation. Takes
// ownership of `result`.
@(private = "file")
tile_update_apply_result :: proc(self: ^Tile_Update, id: Job_Id, result: Job_Result) {
	// A case that moves something out of `result` leaves zero there.
	result := result
	defer job_result_destroy(&result)
	tile_id, is_tile := id.(Job_Id_Tile)
	if !is_tile {
		return
	}
	assert(tile_id.generation == pipeline_generation(&self.tile.pipeline), "a reply of the current generation")
	layout := pipeline_layout(&self.tile.pipeline)
	if decode, ok := &self.tile.pipeline.(Decode); ok {
		decode_work_destroy(&decode.work)
		switch &variant in result {
		case Raster_Image:
			image := variant
			variant = nil
			tile_update_install(self, Contents(raster_contents_make(image)))
		case DEM_Data:
			dem := variant
			variant = {}
			tile_update_install(self, Contents(dem_contents_make(dem)))
		case Job_Result_Failed:
			tile_update_fail_work(self, variant.error)
		case Layout_Output, Dependencies, Job_Result_Needs_Data, Decoded_Resource, Sprite_Output:
			tile_update_fail_work(self, mln_style.error_failed("a raster tile's decode answered as a layout"))
		}
		return
	}
	running, is_running := layout.work.(Running)
	if !is_running {
		return
	}
	// A case that moves something out of `running` leaves zero there.
	defer running_destroy(&running)
	layout.work = Layout_Work_Queued{}
	available := self.store.images.available_images
	if running.images != available && outdated_by(&result, &running.images.sorted_set, &available.sorted_set) {
		// The reply branched on an image that came or went since: the
		// tile lays out again, without the answer it shows.
		outdated := result
		result = {}
		destroy_on_workers(&self.store.pool, outdated, job_result_destroy)
		layout.generation = source_info_next(self.source)
		if shown, ok := &self.tile.shown.?; ok {
			shown.answer_outdated = true
		}
		return
	}
	allocator := self.store.allocator
	switch &variant in result {
	case Layout_Output:
		output := variant
		variant = {}
		layout.work = Layout_Work_Idle{}
		answer := running.answer
		running.answer = {}
		// A first try's answer may be the layout before's, which can
		// hold more than this one uses.
		if running.known == nil {
			if trimmed, ok := answer_trimmed(&answer, &output.deps, &self.store.atlas, allocator); ok {
				answer_destroy(&answer)
				answer = trimmed
			}
		}
		// The index crossed without its data, or with the tile's.
		if support.arc_is_unique(output.result.feature_index) {
			data: Maybe(Tile_Tile_Data)
			if loaded, ok := &layout.data.?; ok {
				data = tile_tile_data_clone(&loaded.data)
			}
			query_feature_index_set_data(output.result.feature_index, data)
		}
		layout_buckets_observe_heights(&output.result.layer_render_data, self.source)
		contents := geometry_contents_make(output.result, answer, output.deps, allocator)
		tile_update_install(self, Contents(new_clone(contents, allocator)))
	case Dependencies:
		known, is_resume := &running.known.?
		if !is_resume || needs_more_images(&variant, known) {
			needs := variant
			variant = {}
			layout.work = Waiting {
				needs  = needs,
				wait   = dependency_wait_default(allocator),
				images = running.images,
			}
			running.images = nil
			return
		}
		layout.work = Layout_Work_Idle{}
		tile := strings.builder_make(context.temp_allocator)
		data_tile_id_format(&tile, self.tile.id)
		support.log_event(
			.Error,
			LOG_TARGET_GENERAL,
			"A tile asked again for the dependencies it was given",
			{"tile", strings.to_string(tile)},
		)
		tile_update_fail_work(self, mln_style.error_failed("a layout asked again for the dependencies it was given"))
	case Job_Result_Needs_Data:
		// A resume keeps its answer and generation; a first try runs
		// again with the images as they are then.
		if known, ok := running.known.?; ok {
			layout.work = Resume {
				known  = known,
				answer = running.answer,
				images = running.images,
			}
			running.known = nil
			running.answer = {}
			running.images = nil
		} else {
			layout.work = Layout_Work_Queued{}
		}
		if data, ok := &layout.data.?; ok {
			jobs_forget(&self.store.jobs, data.key)
		}
		for key in running.aux_keys {
			jobs_forget(&self.store.jobs, key)
		}
	case Job_Result_Failed:
		layout.work = Layout_Work_Idle{}
		tile_update_fail_work(self, variant.error)
	case Raster_Image, DEM_Data, Decoded_Resource, Sprite_Output:
		layout.work = Layout_Work_Idle{}
		tile_update_fail_work(self, mln_style.error_failed("a geometry tile's layout answered as a decode"))
	}
}

// Lets go of `tile`: its job needn't run, its origin's state of it drops,
// which lets go of what it holds, and its contents are freed. Takes ownership of
// `tile`.
@(private)
retire :: proc(source: ^Source_Info, tile: Tile, store: ^Store_Context) {
	tile := tile
	defer tile_destroy(&tile)
	if pipeline_is_active(&tile.pipeline) {
		store_context_action(store, source.id, tile.id, .Cancelled)
	}
	if job := pipeline_in_flight(&tile.pipeline); job != nil {
		sync.atomic_store_explicit(&job.superseded.superseded, true, .Relaxed)
	}
	support.erased_destroy(&tile.load.state)
	if shown, ok := tile.shown.?; ok {
		tile.shown = nil
		release(shown.contents, &store.pool)
	}
}
