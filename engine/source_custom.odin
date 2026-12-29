package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "core:sync"
import mln_style "mln:style"
import "mln:support"

// Callback-driven tile sources.

@(private = "file")
MAX_TILE_SIZE :: u32(mln_style.EXTENT)

// Grid and metadata shared by a source's renderers.
//
// Start from `TILE_SOURCE_OPTIONS_DEFAULT`, not from the zero value. The
// options hold no allocator: `tile_source_options_clone` and
// `tile_source_options_destroy` take that of the attribution. Compare two with
// `tile_source_options_equal`.
Tile_Source_Options :: struct {
	// Tile width and height in pixels, a power of two from 1 through 8192.
	tile_size:        u16,
	// Inclusive zoom limits, within 0 through 32.
	zoom_range:       mln_style.Range(u8),
	// Row numbering for both requests and invalidation.
	scheme:           mln_style.Scheme,
	bounds:           Maybe(mln_style.Lat_Lng_Bounds),
	attribution:      Maybe(string), // Owned.
	dem_encoding:     mln_style.Raster_Encoding,
	// Also fetch prefetch and fallback tiles.
	fetches_optional: bool,
}

// Returns memory from `allocator`; free it with `tile_source_options_destroy`.
@(require_results)
tile_source_options_clone :: proc(self: ^Tile_Source_Options, allocator := context.allocator) -> Tile_Source_Options {
	options := self^
	if text, ok := self.attribution.?; ok {
		options.attribution = strings.clone(text, allocator)
	}
	return options
}

// The attribution came from `allocator`.
tile_source_options_destroy :: proc(self: ^Tile_Source_Options, allocator := context.allocator) {
	if text, ok := self.attribution.?; ok {
		delete(text, allocator)
	}
	self^ = {}
}

// A NaN equals nothing.
@(require_results)
tile_source_options_equal :: proc(a, b: ^Tile_Source_Options) -> bool {
	// Copies: `==` of a float behind one address twice is true though it is NaN.
	x, y := a^, b^
	x_bounds, x_bounded := &x.bounds.?
	y_bounds, y_bounded := &y.bounds.?
	return(
		x.tile_size == y.tile_size &&
		x.zoom_range == y.zoom_range &&
		x.scheme == y.scheme &&
		x_bounded == y_bounded &&
		(!x_bounded || mln_style.lat_lng_bounds_equal(x_bounds, y_bounds)) &&
		x.attribution == y.attribution &&
		x.dem_encoding == y.dem_encoding &&
		x.fetches_optional == y.fetches_optional \
	)
}

// Checks a tile width before narrowing it to the grid's storage type. The
// error lives in temp memory.
tile_source_options_tile_size :: proc(size: u32) -> (tile_size: u16, err: mln_style.Error) {
	if intrinsics.count_ones(size) != 1 || size > MAX_TILE_SIZE {
		return 0, mln_style.error_invalid_argumentf("tile_size must be a power of two within [1, %d]", MAX_TILE_SIZE)
	}
	return u16(size), nil
}

// nil is success; the error lives in temp memory.
tile_source_options_validate :: proc(self: ^Tile_Source_Options) -> (err: mln_style.Error) {
	_ = tile_source_options_tile_size(u32(self.tile_size)) or_return
	if self.zoom_range.min > self.zoom_range.max {
		return mln_style.error_invalid_argument("min_zoom must be less than or equal to max_zoom")
	}
	if self.zoom_range.max > 32 {
		return mln_style.error_invalid_argument("max_zoom must be an integer within [0, 32]")
	}
	return nil
}

// Owns no memory.
TILE_SOURCE_OPTIONS_DEFAULT :: Tile_Source_Options {
	tile_size = mln_style.TILE_SIZE_I,
	zoom_range = mln_style.Range(u8){min = 0, max = mln_style.DEFAULT_MAX_ZOOM},
	scheme = .Xyz,
	dem_encoding = mln_style.Raster_Encoding_Mapbox{},
	fetches_optional = false,
}

// A registered type of callback-driven tile source.
//
// Free one with `tile_source_type_destroy`. Crosses threads.
Tile_Source_Type :: struct {
	style: ^mln_style.Custom_Style_Source_Type, // Owned.
}

tile_source_type_destroy :: proc(self: ^Tile_Source_Type) {
	support.arc_release(self.style)
	self^ = {}
}

// Registers a callback-driven source type feeding geometry, raster or
// raster-DEM layers. Its lifetime is tied to the registry built from
// `builder`, whose allocator its memory comes from. Copies `name`. Free the
// result with `tile_source_type_destroy`; the error lives in temp memory.
tile_source_type_register :: proc(
	builder: ^Registry_Builder,
	name: string,
	kind: mln_style.Source_Kind,
) -> (
	type: Tile_Source_Type,
	err: mln_style.Error,
) {
	return tile_source_type_register_type(builder, name, kind, nil)
}

// Registers a type that a style can instantiate. The factory receives
// each source's ID and its full JSON object once, at parse time.
// Reloading an unchanged source keeps its provider and cached tiles.
//
// `create` returns the source's options, whose attribution comes from the
// `allocator` it is given, and its provider, which owns the request it is
// called with (see `tile_source_type_source`); the source owns both. With an
// error, whose text lives in temp memory, it returns neither.
//
// Takes ownership of `create` on every path; it runs on any thread that parses
// a style. Otherwise as `tile_source_type_register`.
tile_source_type_register_json :: proc(
	builder: ^Registry_Builder,
	name: string,
	kind: mln_style.Source_Kind,
	create: support.Closure(
		proc(
			env: rawptr,
			id: string,
			json_: string,
			allocator: runtime.Allocator,
		) -> (
			options: Tile_Source_Options,
			provider: support.Closure(proc(env: rawptr, request: Tile_Request)),
			err: Maybe(string),
		),
	),
) -> (
	type: Tile_Source_Type,
	err: mln_style.Error,
) {
	// What the parser captures. Crosses threads.
	Captures :: struct {
		create:    support.Closure(
			proc(
				env: rawptr,
				id: string,
				json_: string,
				allocator: runtime.Allocator,
			) -> (
				options: Tile_Source_Options,
				provider: support.Closure(proc(env: rawptr, request: Tile_Request)),
				err: Maybe(string),
			),
		), // Owned.
		// That of the descriptions it makes, which any thread may free to.
		allocator: runtime.Allocator,
	}
	parse :: proc(
		env: rawptr,
		id: string,
		options_json: string,
	) -> (
		description: mln_style.Erased_Description,
		err: Maybe(string),
	) {
		captures := (^Captures)(env)
		options, provider := captures.create.call(captures.create.env, id, options_json, captures.allocator) or_return
		inst, instance_err := instance_make(options, provider, captures.allocator)
		if instance_err != nil {
			return nil, instance_err.message
		}
		return instance_erase(inst), nil
	}
	parser_ := support.arc_closure_create(Captures{create, builder.allocator}, parse, proc(env: ^Captures) {
			support.closure_destroy(&env.create)
		}, builder.allocator)
	return tile_source_type_register_type(builder, name, kind, parser_)
}

// Takes ownership of `parser_`, a strong reference or nil, on every path.
@(private = "file")
tile_source_type_register_type :: proc(
	builder: ^Registry_Builder,
	name: string,
	kind: mln_style.Source_Kind,
	parser_: mln_style.Custom_Source_Parser,
) -> (
	type: Tile_Source_Type,
	err: mln_style.Error,
) {
	if name == "" {
		support.arc_release(parser_)
		return {}, mln_style.error_invalid_argument("source type name cannot be empty")
	}
	if registry_builder_has_source_type(builder, name) {
		support.arc_release(parser_)
		return {}, mln_style.error_already_existsf("source type '%s' is already registered", name)
	}
	tile_kind, ok := tile_kind_from_source_kind(kind)
	if !ok {
		support.arc_release(parser_)
		return {}, mln_style.error_invalid_argument("a tile source must feed layers of one source kind")
	}
	info := mln_style.Source_Type_Info {
		name       = name,
		layer_kind = kind,
		from_json  = parser_ != nil,
	}
	style, create_err := mln_style.custom_style_source_type_create(info, parser_, builder.allocator)
	if create_err != .None {
		text := strings.builder_make(context.temp_allocator)
		mln_style.custom_source_error_format(&text, create_err)
		return {}, mln_style.error_invalid_argument(strings.to_string(text))
	}
	custom := support.arc_create(
		Custom_Source_Type{style = support.arc_clone(style), kind = tile_kind},
		custom_source_type_destroy,
		builder.allocator,
	)
	custom.erased_source_type = {
		owner  = &custom.arc,
		vtable = &custom_source_type_vtable,
	}
	if add_err := registry_builder_add_erased_source_type(builder, &custom.erased_source_type); add_err != nil {
		text := strings.builder_make(context.temp_allocator)
		mln_style.register_error_format(&text, add_err)
		support.arc_release(style)
		return {}, mln_style.error_already_exists(strings.to_string(text))
	}
	return {style = style}, nil
}

// Creates a source for `map_add_source` and a handle to refresh its tiles.
// The provider runs on the render thread. Answer inline or hand the
// request to a worker without blocking. World copies and overscaled
// tiles share a fetch for their canonical tile within a renderer.
//
// The provider owns the request it is called with. Takes ownership of
// `options`, whose attribution comes from `allocator`, and of `provider`, on
// every path. The memory that the source and the handle share comes from
// `allocator`, which any thread may free to; free them with
// `mln_style.source_destroy` and `support.arc_release`. The error lives in
// temp memory.
tile_source_type_source :: proc(
	self: ^Tile_Source_Type,
	id: string,
	options: Tile_Source_Options,
	provider: support.Closure(proc(env: rawptr, request: Tile_Request)),
	allocator := context.allocator,
) -> (
	source: mln_style.Source,
	invalidator: ^Tile_Invalidator,
	err: mln_style.Error,
) {
	inst := instance_make(options, provider, allocator) or_return
	invalidator = support.arc_clone(inst.invalidator)
	undescribed := mln_style.custom_style_source_type_create_source(self.style, id, "{}", allocator)
	defer mln_style.source_destroy(&undescribed)
	source = mln_style.source_with_description(&undescribed, instance_erase(inst), allocator)
	return source, invalidator, nil
}

// The registry's entry of a `Tile_Source_Type`. Lives only behind a refcount,
// as the implementation of its `Erased_Source_Type`. Crosses threads.
@(private = "file")
Custom_Source_Type :: struct {
	using arc:          support.Arc,
	erased_source_type: Erased_Source_Type,
	style:              ^mln_style.Custom_Style_Source_Type, // Owned.
	kind:               Tile_Kind,
}

@(private = "file")
custom_source_type_destroy :: proc(self: ^Custom_Source_Type) {
	support.arc_release(self.style)
}

@(private = "file", rodata)
custom_source_type_vtable := Erased_Source_Type_VTable {
	style       = custom_source_type_style,
	supply      = custom_source_type_supply,
	attribution = custom_source_type_attribution,
}

@(private = "file")
custom_source_type_style :: proc(
	source_type: ^Erased_Source_Type,
	allocator: runtime.Allocator,
) -> ^mln_style.Erased_Style_Source_Type {
	self := container_of(source_type, Custom_Source_Type, "erased_source_type")
	return mln_style.erased_style_source_type_retain(&self.style.erased_style_source_type)
}

@(private = "file")
custom_source_type_supply :: proc(
	source_type: ^Erased_Source_Type,
	source: ^mln_style.Source,
	allocator: runtime.Allocator,
) -> Supply {
	self := container_of(source_type, Custom_Source_Type, "erased_source_type")
	return erased_origin_create(
		Origin{kind = self.kind, source = mln_style.source_clone(source), allocator = allocator},
		&origin_type,
		allocator,
	)
}

@(private = "file")
custom_source_type_attribution :: proc(
	source_type: ^Erased_Source_Type,
	source: ^mln_style.Source,
	allocator: runtime.Allocator,
) -> (
	text: string,
	ok: bool,
) {
	inst := instance(source)
	if inst == nil {
		return {}, false
	}
	attribution := inst.options.attribution.? or_return
	return strings.clone(attribution, allocator), true
}

// The tiles to fetch again, in the source's scheme or in geographic coordinates.
Tile_Selection :: union #no_nil {
	// Clear live and cached tiles, including their last rendered data.
	Tile_Selection_All,
	mln_style.Canonical_Tile_ID,
	mln_style.Lat_Lng_Bounds,
}

Tile_Selection_All :: struct {}

// Keep the invalidator live across a restyle, including commands issued
// before any renderer sees the new style.
//
// Changes `style`, the new style, through `support.arc_make_unique`: a shared one
// is replaced by a copy.
@(private)
map_retain_tile_sources :: proc(self: ^Map, style: ^^mln_style.Shared_Style) {
	it := map_sources(self)
	for old in map_sources_next(&it) {
		previous := mln_style.custom_source_data_recover(old)
		if previous == nil {
			continue
		}
		source := mln_style.style_source(&style^.style, mln_style.source_id(old))
		if source == nil {
			continue
		}
		next := mln_style.custom_source_data_recover(source)
		if next == nil {
			continue
		}
		if mln_style.source_info(old) != mln_style.source_info(source) ||
		   mln_style.custom_source_data_options_json(previous) != mln_style.custom_source_data_options_json(next) {
			continue
		}
		a, b := instance(old), instance(source)
		if a == nil || b == nil || !tile_source_options_equal(&a.options, &b.options) {
			continue
		}
		edit := mln_style.Edit_Set_Source_Description {
			// From the style's allocator, which a copy of the style keeps.
			id          = strings.clone(mln_style.source_id(old), style^.style.allocator),
			instance    = source.instance,
			load        = mln_style.erased_source_load(source.data),
			description = support.arc_clone(mln_style.erased_source_description(old.data)),
		}
		_ = mln_style.style_apply(&support.arc_make_unique(style, mln_style.shared_style_clone).style, edit)
	}
}

// Invalidates selected tiles in every renderer drawing this source. The error
// lives in temp memory.
map_invalidate_source_tiles :: proc(self: ^Map, id: string, selection: Tile_Selection) -> (err: mln_style.Error) {
	source := map_source(self, id)
	if source == nil {
		return mln_style.error_not_foundf("source \"%s\" does not exist", id)
	}
	inst := instance(source)
	if inst == nil {
		return mln_style.error_invalid_argumentf("source \"%s\" does not support tile invalidation", id)
	}
	switch selected in selection {
	case Tile_Selection_All:
		tile_invalidator_clear(inst.invalidator)
	case mln_style.Canonical_Tile_ID:
		tile_invalidator_invalidate(inst.invalidator, selected)
	case mln_style.Lat_Lng_Bounds:
		tile_invalidator_invalidate_region(inst.invalidator, selected)
	}
	return nil
}

// A successful answer to a `Tile_Request`.
//
// Copy one with `tile_reply_clone`; free one with `tile_reply_destroy`. Crosses
// threads.
Tile_Reply :: union #no_nil {
	// Tile payload data matching the source's `Tile_Kind`.
	Tile_Payload, // Owned.
	// A tile with nothing to draw.
	Tile_Reply_Empty,
	// A tile the source lacks. A parent may stand in.
	Tile_Reply_Missing,
}

Tile_Reply_Empty :: struct {}

Tile_Reply_Missing :: struct {}

// The copy shares the payload's data.
@(require_results)
tile_reply_clone :: proc(self: ^Tile_Reply) -> Tile_Reply {
	switch &v in self {
	case Tile_Payload:
		return tile_payload_clone(&v)
	case Tile_Reply_Empty, Tile_Reply_Missing:
		return self^
	}
	return {}
}

tile_reply_destroy :: proc(self: ^Tile_Reply) {
	if data, ok := &self.(Tile_Payload); ok {
		tile_payload_destroy(data)
	}
	self^ = {}
}

// What an `Answer` says: `value` is zero with an `err`.
@(private = "file")
Tile_Reply_Result :: struct {
	value: Tile_Reply, // Owned.
	err:   mln_style.Error, // Owned; nil for a reply.
}

// An answer that an `Entry` holds. It crosses threads, so its error is a clone
// from the `Tiles`' allocator, which `answer_clone` and `answer_destroy` take.
@(private = "file")
Answer :: struct {
	result:   Tile_Reply_Result, // Owned.
	times:    Tile_Times,
	retrying: bool,
}

// The copy shares the payload's data. The error's copy comes from `allocator`;
// free the result with `answer_destroy`.
@(private = "file", require_results)
answer_clone :: proc(self: ^Answer, allocator: runtime.Allocator) -> Answer {
	return {
		result = {
			value = tile_reply_clone(&self.result.value),
			err = mln_style.error_clone(self.result.err, allocator),
		},
		times = self.times,
		retrying = self.retrying,
	}
}

// The error came from `allocator`.
@(private = "file")
answer_destroy :: proc(self: ^Answer, allocator: runtime.Allocator) {
	tile_reply_destroy(&self.result.value)
	mln_style.error_destroy(&self.result.err, allocator)
	self^ = {}
}

// A callback of a request; an empty one is none.
@(private = "file")
Cancel :: support.Job

// The fetches of one source in one renderer.
//
// Release the lock before calling or discarding callbacks: a captured
// `Tile_Request` locks it as it is destroyed.
//
// Always reference counted. Crosses threads.
@(private = "file")
Tiles :: struct {
	using arc:          support.Arc,
	mutex:              sync.Mutex,
	entries:            map[mln_style.Canonical_Tile_ID]Entry, // guarded by mutex. Owned, with the entries.
	world:              mln_style.World_Mapping, // Owned.
	scheme:             mln_style.Scheme,
	pool:               Pool, // Owned.
	clear:              bool `debug:"clear"`, // atomic
	version:            u64, // atomic
	// That of `entries` and of what the entries hold. Any thread may use it.
	contents_allocator: runtime.Allocator,
}

// Discards the callbacks unrun.
@(private = "file")
tiles_destroy :: proc(self: ^Tiles) {
	// The last reference: nothing locks `mutex` any more.
	for _, &entry in self.entries {
		entry_destroy(&entry, self.contents_allocator)
	}
	delete(self.entries)
	mln_style.world_mapping_destroy(&self.world)
	pool_destroy(&self.pool)
}

@(private = "file", require_results)
in_scheme :: proc(id: mln_style.Canonical_Tile_ID, scheme: mln_style.Scheme) -> mln_style.Canonical_Tile_ID {
	id := id
	if scheme == .Tms {
		id.y = u32((u64(1) << id.z) - 1) - id.y
	}
	return id
}

// One fetch, shared by the copies of its tile. What it owns comes from the
// `Tiles`' allocator, but for its callbacks, which bring their own.
@(private = "file")
Entry :: struct {
	// The first copy's load identifies the fetch even after that copy leaves.
	fetch:     u64,
	copies:    [dynamic]Replier, // Owned, with the repliers.
	cancel:    Cancel, // Owned; may be empty.
	release:   Cancel, // Owned; may be empty.
	answer:    Maybe(Answer), // Owned.
	// Marked by `Tile_Invalidator`; drained and retired on the render thread
	// in `origin_update` before any replacement fetch can start.
	cancelled: bool,
}

// Discards the callbacks unrun. `allocator` is that of the answer's error.
// Never call it under the `Tiles`' lock.
@(private = "file")
entry_destroy :: proc(self: ^Entry, allocator: runtime.Allocator) {
	support.destroy_list(&self.copies, replier_destroy)
	support.job_discard(&self.cancel)
	support.job_discard(&self.release)
	if answer, ok := &self.answer.?; ok {
		answer_destroy(answer, allocator)
	}
	self^ = {}
}

// A single fetch. Call `tile_request_respond` once, from any thread. Destroying
// an unanswered request (`tile_request_destroy`) fails the tile unless it was
// cancelled.
//
// Whoever is given one owns it. The procs that answer it take it by value and
// use it up: the caller zeroes its copy. Crosses threads.
Tile_Request :: struct {
	// In the source's scheme; `canonical` counts its rows from the north.
	id:        mln_style.Canonical_Tile_ID,
	world:     mln_style.World_Mapping, // Owned.
	canonical: mln_style.Canonical_Tile_ID,
	necessity: Tile_Necessity,
	load:      u64,
	tiles:     support.Weak(Tiles), // Weak; empty once answered.
}

// The renderer's worker pool, if this request is still live: a new handle,
// which the caller frees with `pool_destroy`.
@(require_results)
tile_request_pool :: proc(self: ^Tile_Request) -> (pool: Pool, ok: bool) {
	tiles := support.weak_upgrade(self.tiles)
	if tiles == nil {
		return {}, false
	}
	defer support.arc_release(tiles)
	return pool_clone(&tiles.pool), true
}

// Whether the engine has stopped waiting for this fetch.
@(require_results)
tile_request_is_cancelled :: proc(self: ^Tile_Request) -> bool {
	tiles := support.weak_upgrade(self.tiles)
	if tiles == nil {
		return true
	}
	defer support.arc_release(tiles)
	sync.guard(&tiles.mutex)
	entry, held := &tiles.entries[self.id]
	return !held || entry.fetch != self.load || entry.cancelled
}

// Installs a cancellation callback, replacing any previous one. Runs on the
// cancelling thread, or immediately if already cancelled. Takes ownership of
// `callback`, which is discarded unrun if the fetch is answered or gets another
// first.
tile_request_on_cancel :: proc(self: ^Tile_Request, callback: support.Job) {
	callback := callback
	if tiles := support.weak_upgrade(self.tiles); tiles != nil {
		defer support.arc_release(tiles)
		installed := false
		old: Cancel
		{
			sync.guard(&tiles.mutex)
			entry, held := &tiles.entries[self.id]
			if held && entry.fetch == self.load && !entry.cancelled {
				old = entry.cancel
				entry.cancel = callback
				installed = true
			}
		}
		if installed {
			support.job_discard(&old)
			return
		}
	}
	support.job_run(&callback)
}

// Installs a callback invoked when the renderer no longer holds this tile entry
// (on cancellation, invalidation, eviction, or teardown), even after the
// request has been answered. Runs immediately if the entry is already gone.
// Takes ownership of `callback`, which is discarded unrun if the fetch gets
// another first.
tile_request_on_release :: proc(self: ^Tile_Request, callback: support.Job) {
	callback := callback
	if tiles := support.weak_upgrade(self.tiles); tiles != nil {
		defer support.arc_release(tiles)
		installed := false
		old: Cancel
		{
			sync.guard(&tiles.mutex)
			entry, held := &tiles.entries[self.id]
			if held && entry.fetch == self.load && !entry.cancelled {
				old = entry.release
				entry.release = callback
				installed = true
			}
		}
		if installed {
			support.job_discard(&old)
			return
		}
	}
	support.job_run(&callback)
}

// Answers this fetch. A late answer after cancellation has no effect.
//
// With an `err`, `reply` is destroyed unread, so a failure is
// `tile_request_respond(request, {}, err)`. Takes ownership of `self` and
// `reply`; copies `err`.
tile_request_respond :: proc(self: Tile_Request, reply: Tile_Reply, err: mln_style.Error = nil) {
	request, reply := self, reply
	if err != nil {
		tile_reply_destroy(&reply)
	}
	tile_request_finish(&request, {result = {value = reply, err = err}})
	tile_request_destroy(&request)
}

// Delivers a tile with its cache timestamps. Takes ownership of `self` and
// `reply`.
tile_request_deliver :: proc(self: Tile_Request, reply: Tile_Reply, times: Tile_Times) {
	request := self
	tile_request_finish(&request, {result = {value = reply}, times = times})
	tile_request_destroy(&request)
}

// Reports a failure eligible for retry when connectivity returns. Takes
// ownership of `self`; copies `error`.
tile_request_fail_retrying :: proc(self: Tile_Request, error: mln_style.Error) {
	request := self
	tile_request_finish(&request, {result = {err = error}, retrying = true})
	tile_request_destroy(&request)
}

// The argument and the result of `tile_request_build`'s `make_`.
Tile_Request_Build_Call :: struct {
	request: ^Tile_Request, // Borrowed: valid for the call.
	// The tile, which the task sets and its caller then owns.
	reply:   Tile_Reply,
}

// Computes a tile on the worker pool if the fetch is still live. Takes
// ownership of `self` and of `make_`, which is discarded unrun if it isn't.
tile_request_build :: proc(self: Tile_Request, times: Tile_Times, make_: support.Task(^Tile_Request_Build_Call)) {
	// What the task captures. Crosses threads.
	Captures :: struct {
		request: Tile_Request, // Owned.
		make:    support.Task(^Tile_Request_Build_Call), // Owned.
		times:   Tile_Times,
	}
	captures := Captures{self, make_, times}
	tiles := support.weak_upgrade(self.tiles)
	if tiles == nil {
		support.task_discard(&captures.make)
		tile_request_destroy(&captures.request)
		return
	}
	defer support.arc_release(tiles)
	// The task can outlive the tiles and whatever their allocator belongs to.
	pool_spawn(&tiles.pool, support.job_make(captures, proc(captured: ^Captures) {
				if !tile_request_is_cancelled(&captured.request) {
					call := Tile_Request_Build_Call {
						request = &captured.request,
					}
					support.task_run(&captured.make, &call)
					request := captured.request
					captured.request = {}
					tile_request_deliver(request, call.reply, captured.times)
				}
			}, proc(captured: ^Captures) {
				tile_request_destroy(&captured.request)
				support.task_discard(&captured.make)
			}, support.process_allocator()))
}

// Gives the fetch its answer and tells its copies, once: `self` has no `tiles`
// afterwards. Takes ownership of `answer`'s reply, on every path; copies its
// error, which any allocator may own, into the entry's.
@(private = "file")
tile_request_finish :: proc(self: ^Tile_Request, answer: Answer) {
	answer := answer
	weak := self.tiles
	self.tiles = {}
	tiles := support.weak_upgrade(weak)
	support.weak_release(&weak)
	if tiles == nil {
		tile_reply_destroy(&answer.result.value)
		return
	}
	defer support.arc_release(tiles)
	allocator := tiles.contents_allocator
	cancel: Cancel
	copies: [dynamic]Replier
	answered := false
	{
		sync.guard(&tiles.mutex)
		entry, held := &tiles.entries[self.id]
		if held && entry.fetch == self.load && !entry.cancelled {
			cancel = entry.cancel
			entry.cancel = {}
			answer.result.err = mln_style.error_clone(answer.result.err, allocator)
			// The entry has no answer yet: its fetch has one request, which
			// finishes once.
			entry.answer = answer
			copies = make([dynamic]Replier, 0, len(entry.copies), allocator)
			for &copy_ in entry.copies {
				append(&copies, replier_clone(&copy_))
			}
			answered = true
		}
	}
	if !answered {
		tile_reply_destroy(&answer.result.value)
		return
	}
	support.job_discard(&cancel)
	for &copy_ in copies {
		replier_send(&copy_)
		replier_destroy(&copy_)
	}
	delete(copies)
}

// Answers an unanswered request with the error "tile request dropped without a
// reply".
tile_request_destroy :: proc(self: ^Tile_Request) {
	if self.tiles.header != nil && support.arc_strong_count(self.tiles.header) != 0 {
		tile_request_finish(self, {result = {err = mln_style.error_failed("tile request dropped without a reply")}})
	}
	mln_style.world_mapping_destroy(&self.world)
	support.weak_release(&self.tiles)
	self^ = {}
}

// Refreshes one source in every renderer drawing it, without keeping it alive.
// Invalidation cancels pending fetches and wakes the renderer. Tiles fetch
// again when required, including those returning from the cache.
//
// Its references share the renderers drawing the source. nil refreshes nothing.
// Crosses threads.
Tile_Invalidator :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	renderers: [dynamic]support.Weak(Tiles), // guarded by mutex. Owned, each Weak.
}

// One of a source that no renderer draws. Returns memory from `allocator`,
// which any thread may free to; free it with `support.arc_release`.
@(private = "file", require_results)
tile_invalidator_default :: proc(allocator := context.allocator) -> ^Tile_Invalidator {
	shared := Tile_Invalidator {
		renderers = make([dynamic]support.Weak(Tiles), allocator),
	}
	return support.arc_create(shared, proc(shared: ^Tile_Invalidator) {
			for &renderer in shared.renderers {
				support.weak_release(&renderer)
			}
			delete(shared.renderers)
			shared.renderers = nil
		}, allocator)
}

// Invalidates all copies of `id`, in the same scheme as `Tile_Request.id`.
tile_invalidator_invalidate :: proc(self: ^Tile_Invalidator, id: mln_style.Canonical_Tile_ID) {
	tile_invalidator_mark(self, id, false)
}

// Refreshes all tiles, retaining their last data until a successful reply.
tile_invalidator_invalidate_all :: proc(self: ^Tile_Invalidator) {
	tile_invalidator_mark(self, nil, false)
}

// Discards even the last rendered data at the next cover update.
tile_invalidator_clear :: proc(self: ^Tile_Invalidator) {
	tile_invalidator_mark(self, nil, true)
}

// Invalidates tiles intersecting the region in each renderer's projection.
tile_invalidator_invalidate_region :: proc(self: ^Tile_Invalidator, bounds: mln_style.Lat_Lng_Bounds) {
	Env :: struct {
		tiles:  ^Tiles,
		area:   mln_style.World_Box,
		ranges: map[u8]Tile_Range, // Owned.
	}
	bounds := bounds
	renderers := tile_invalidator_renderers(self)
	defer delete(renderers)
	for tiles in renderers {
		env := Env {
			tiles  = tiles,
			area   = mln_style.world_mapping_lng_lat_box_to_world_box(&tiles.world, &bounds),
			ranges = make(map[u8]Tile_Range, tiles.contents_allocator),
		}
		tile_invalidator_mark_in(tiles, false, proc(id: mln_style.Canonical_Tile_ID, env: ^Env) -> bool {
				range, known := env.ranges[id.z]
				if !known {
					range = tile_range_from_world_box_inclusive_for(&env.tiles.world, &env.area, id.z, id.z)
					env.ranges[id.z] = range
				}
				return tile_range_contains(&range, in_scheme(id, env.tiles.scheme))
			}, &env)
		delete(env.ranges)
		support.arc_release(tiles)
	}
}

// The renderers that still live: strong references, which the caller releases,
// in a list to `delete`.
@(private = "file", require_results)
tile_invalidator_renderers :: proc(self: ^Tile_Invalidator) -> [dynamic]^Tiles {
	if self == nil {
		return nil
	}
	// Not temp memory: see `tile_invalidator_mark_in`.
	renderers := make([dynamic]^Tiles, self.arc.allocator)
	sync.guard(&self.mutex)
	for renderer in self.renderers {
		if tiles := support.weak_upgrade(renderer); tiles != nil {
			append(&renderers, tiles)
		}
	}
	return renderers
}

// Marks the tile `only`, or every tile for nil, in each renderer.
@(private = "file")
tile_invalidator_mark :: proc(self: ^Tile_Invalidator, only: Maybe(mln_style.Canonical_Tile_ID), clear_: bool) {
	renderers := tile_invalidator_renderers(self)
	defer delete(renderers)
	for tiles in renderers {
		tile_invalidator_mark_in(
			tiles,
			clear_,
			proc(id: mln_style.Canonical_Tile_ID, only: Maybe(mln_style.Canonical_Tile_ID)) -> bool {
				picked, ok := only.?
				return !ok || id == picked
			},
			only,
		)
		support.arc_release(tiles)
	}
}

// Cancels the fetches of `tiles` that `predicate` picks, which runs under the
// lock of `tiles`.
@(private = "file")
tile_invalidator_mark_in :: proc(
	tiles: ^Tiles,
	clear_: bool,
	predicate: proc(id: mln_style.Canonical_Tile_ID, data: $D) -> bool,
	data: D,
) {
	// The fetch of a tile.
	Retiring :: struct {
		id:    mln_style.Canonical_Tile_ID,
		fetch: u64,
	}
	// Not temp memory: a host's callback can come back into the library, whose
	// calls free it.
	allocator := tiles.contents_allocator
	callbacks := make([dynamic]Cancel, allocator)
	defer delete(callbacks)
	retiring := make([dynamic]Retiring, allocator)
	defer delete(retiring)
	{
		sync.guard(&tiles.mutex)
		if clear_ {
			sync.atomic_store_explicit(&tiles.clear, true, .Release)
		}
		for id, &entry in tiles.entries {
			if !entry.cancelled && predicate(id, data) {
				entry.cancelled = true
				if answer, ok := &entry.answer.?; ok {
					answer_destroy(answer, allocator)
				}
				entry.answer = nil
				if entry.cancel.run != nil {
					append(&callbacks, entry.cancel)
					entry.cancel = {}
				}
				if entry.release.run != nil {
					append(&callbacks, entry.release)
					entry.release = {}
				}
				append(&retiring, Retiring{id, entry.fetch})
			}
		}
	}
	// Run cancel/release immediately while the cancelled entries stay in
	// `tiles.entries`, preventing a concurrent renderer from starting a
	// replacement fetch before cancellation has been delivered.
	for &callback in callbacks {
		support.job_run(&callback)
	}
	wake := make([dynamic]Entry, allocator)
	defer delete(wake)
	if len(retiring) != 0 {
		sync.guard(&tiles.mutex)
		for retired in retiring {
			if entry, held := tiles.entries[retired.id]; held && entry.fetch == retired.fetch {
				delete_key(&tiles.entries, retired.id)
				append(&wake, entry)
			}
		}
		sync.atomic_add_explicit(&tiles.version, 1, .Release)
	}
	for &entry in wake {
		for &copy_ in entry.copies {
			replier_send(&copy_)
		}
		entry_destroy(&entry, allocator)
	}
}

// Runs the entry's callbacks, which it then lacks. Never call it under the
// `Tiles`' lock.
@(private = "file")
entry_cancel :: proc(self: ^Entry) {
	support.job_run(&self.cancel)
	support.job_run(&self.release)
}

// Runs the entry's callbacks, tells its copies and destroys it. Takes ownership
// of `self`, whose answer's error is from `allocator`.
@(private = "file")
entry_retire :: proc(self: Entry, allocator: runtime.Allocator) {
	entry := self
	entry_cancel(&entry)
	for &copy_ in entry.copies {
		replier_send(&copy_)
	}
	entry_destroy(&entry, allocator)
}

// The description of a callback-driven source, which its versions share
// (`mln_style.Erased_Description`). Free one held by value with
// `instance_destroy`. Crosses threads.
@(private = "file")
Instance :: struct {
	options:     Tile_Source_Options, // Owned.
	provider:    support.Closure(proc(env: rawptr, request: Tile_Request)), // Owned.
	invalidator: ^Tile_Invalidator, // Strong.
	// That of `options`' attribution.
	allocator:   runtime.Allocator,
}

// Takes ownership of `options`, whose attribution comes from `allocator`, and
// of `provider`, on every path. Returns memory from `allocator`; free it with
// `instance_destroy`. The error lives in temp memory.
@(private = "file")
instance_make :: proc(
	options: Tile_Source_Options,
	provider: support.Closure(proc(env: rawptr, request: Tile_Request)),
	allocator := context.allocator,
) -> (
	instance_: Instance,
	err: mln_style.Error,
) {
	options, provider := options, provider
	if err = tile_source_options_validate(&options); err != nil {
		tile_source_options_destroy(&options, allocator)
		support.closure_destroy(&provider)
		return {}, err
	}
	instance_ = {
		options     = options,
		provider    = provider,
		invalidator = tile_invalidator_default(allocator),
		allocator   = allocator,
	}
	return instance_, nil
}

@(private = "file")
instance_destroy :: proc(self: ^Instance) {
	tile_source_options_destroy(&self.options, self.allocator)
	support.closure_destroy(&self.provider)
	support.arc_release(self.invalidator)
	self^ = {}
}

// `inst` as an `Erased_Description`: a new strong reference from the instance's
// allocator. Takes ownership of `inst`.
@(private = "file", require_results)
instance_erase :: proc(inst: Instance) -> mln_style.Erased_Description {
	erased := support.erased_make(inst, instance_destroy, inst.allocator)
	return support.arc_erased_create(erased, inst.allocator)
}

// The instance that `source` holds, or nil for a source of another type or
// without one. Borrowed: valid while `source` lives.
@(private = "file", require_results)
instance :: proc(source: ^mln_style.Source) -> ^Instance {
	inst, _ := support.arc_erased_get(mln_style.erased_source_description(source.data), Instance)
	return inst
}

// The tile origin of a callback-driven source.
@(private = "file")
Origin :: struct {
	kind:      Tile_Kind,
	source:    mln_style.Source, // Owned.
	tiles:     ^Tiles, // Strong; may be nil.
	// That of the `Tiles` it makes, which any thread may free to.
	allocator: runtime.Allocator,
}

@(private = "file")
origin_destroy :: proc(self: ^Origin) {
	mln_style.source_destroy(&self.source)
	tiles := self.tiles
	self^ = {}
	support.arc_release(tiles)
}

// A tile's share of a fetch. Destroying it (`custom_subscription_destroy`) lets
// go of the fetch, which the last one cancels.
@(private = "file")
Subscription :: struct {
	id:    mln_style.Canonical_Tile_ID,
	fetch: u64,
	load:  u64,
	tiles: ^Tiles, // Strong.
}

// Leaves the fetch, and cancels it, running its callbacks, if no copy of the
// tile is left on it. Never call it under the `Tiles`' lock.
@(private = "file")
custom_subscription_destroy :: proc(self: ^Subscription) {
	if self.tiles == nil {
		return
	}
	subscription := self^
	self^ = {}
	tiles := subscription.tiles
	defer support.arc_release(tiles)
	removed: Entry
	{
		sync.guard(&tiles.mutex)
		entry, held := &tiles.entries[subscription.id]
		if !held || entry.fetch != subscription.fetch {
			return
		}
		#reverse for &copy_, i in entry.copies {
			if copy_.load == subscription.load {
				replier_destroy(&copy_)
				ordered_remove(&entry.copies, i)
			}
		}
		if len(entry.copies) != 0 {
			return
		}
		_, removed = delete_key(&tiles.entries, subscription.id)
	}
	entry_cancel(&removed)
	entry_destroy(&removed, tiles.contents_allocator)
}

@(private = "file")
origin_ensure_fetch :: proc(self: ^Origin, subscription: ^Maybe(Subscription), cx: ^Load_Context) {
	inst, tiles := instance(&self.source), self.tiles
	if inst == nil || tiles == nil {
		return
	}
	if load_context_necessity(cx) == .Optional && !inst.options.fetches_optional {
		if sub, ok := &subscription.?; ok {
			unanswered := false
			{
				sync.guard(&tiles.mutex)
				if entry, held := &tiles.entries[sub.id]; held {
					_, answered := entry.answer.?
					unanswered = !answered
				}
			}
			if unanswered {
				origin_type.destroy_tile(subscription)
				load_context_keep_data(cx)
			}
		}
		return
	}
	if sub, ok := &subscription.?; ok {
		joined := false
		{
			sync.guard(&tiles.mutex)
			entry, held := &tiles.entries[sub.id]
			joined = held && entry.fetch == sub.fetch
		}
		if joined {
			return
		}
		origin_type.destroy_tile(subscription)
	}
	canonical := load_context_id(cx).canonical
	id := in_scheme(canonical, tiles.scheme)
	load_context_reload(cx)
	copy_ := load_context_begin_load(cx)
	defer replier_destroy(&copy_)
	load := copy_.load
	fetch: u64
	answered: bool
	{
		sync.guard(&tiles.mutex)
		entry, held := &tiles.entries[id]
		if !held {
			tiles.entries[id] = Entry {
				fetch  = load,
				copies = make([dynamic]Replier, tiles.contents_allocator),
			}
			entry = &tiles.entries[id]
		}
		fetch = entry.fetch
		subscription^ = Subscription {
			id    = id,
			fetch = fetch,
			load  = load,
			tiles = support.arc_clone(tiles),
		}
		append(&entry.copies, replier_clone(&copy_))
		_, answered = entry.answer.?
	}
	if answered {
		replier_send(&copy_)
	} else if fetch == load {
		inst.provider.call(
			inst.provider.env,
			Tile_Request {
				id = id,
				canonical = canonical,
				necessity = load_context_necessity(cx),
				world = mln_style.world_mapping_clone(&tiles.world),
				load = load,
				tiles = support.arc_downgrade(tiles),
			},
		)
	}
}

@(private = "file", rodata)
origin_type := Tile_Origin_Type(Origin, Maybe(Subscription), struct {}) {
	kind = origin_kind,
	source_version = origin_source_version,
	update = origin_update,
	start = origin_start,
	receive = origin_receive,
	set_necessity = origin_set_necessity,
	refresh = origin_refresh,
	retry = origin_retry,
	destroy = origin_destroy,
	destroy_tile = proc(tile: ^Maybe(Subscription)) {
		if subscription, ok := &tile.?; ok {
			custom_subscription_destroy(subscription)
		}
		tile^ = nil
	},
}

@(private = "file")
origin_kind :: proc(self: ^Origin) -> Tile_Kind {
	return self.kind
}

@(private = "file")
origin_source_version :: proc(self: ^Origin) -> u64 {
	if self.tiles == nil {
		return 0
	}
	return sync.atomic_load_explicit(&self.tiles.version, .Acquire)
}

@(private = "file")
origin_update :: proc(self: ^Origin, update: ^Origin_Update) -> Maybe(Cover) {
	source := origin_update_source(update)
	previous := instance(&self.source)
	inst := instance(source)
	if inst == nil {
		return nil
	}
	world := &origin_update_map(update).world
	if previous != inst || self.tiles == nil || !mln_style.world_mapping_equal(self.tiles.world, world^) {
		old_source := self.source
		self.source = mln_style.source_clone(source)
		mln_style.source_destroy(&old_source)
		origin_update_clear_tiles(update)
		tiles := support.arc_create(
			Tiles {
				world = mln_style.world_mapping_clone(world),
				scheme = inst.options.scheme,
				entries = make(map[mln_style.Canonical_Tile_ID]Entry, self.allocator),
				pool = pool_clone(origin_update_pool(update)),
				version = 1,
				contents_allocator = self.allocator,
			},
			tiles_destroy,
			self.allocator,
		)
		{
			shared := inst.invalidator
			sync.guard(&shared.mutex)
			#reverse for &renderer, i in shared.renderers {
				if support.arc_strong_count(renderer.header) == 0 {
					support.weak_release(&renderer)
					ordered_remove(&shared.renderers, i)
				}
			}
			append(&shared.renderers, support.arc_downgrade(tiles))
		}
		old_tiles := self.tiles
		self.tiles = tiles
		support.arc_release(old_tiles)
	} else if sync.atomic_exchange_explicit(&self.tiles.clear, false, .Acquire) {
		origin_update_clear_tiles(update)
	}
	options := &inst.options
	if self.kind == .Dem {
		origin_update_set_encoding(update, options.dem_encoding)
	}
	return Cover {
		tile_size = options.tile_size,
		zoom_range = options.zoom_range,
		bounds = options.bounds,
		round_zoom = self.kind != .Geometry,
		overscale = self.kind == .Geometry,
		prefetch = options.fetches_optional,
	}
}

@(private = "file")
origin_start :: proc(self: ^Origin, cx: ^Load_Context) -> Maybe(Subscription) {
	return nil
}

@(private = "file")
origin_set_necessity :: proc(
	self: ^Origin,
	subscription: ^Maybe(Subscription),
	previous: Maybe(Tile_Necessity),
	cx: ^Load_Context,
) {
	origin_ensure_fetch(self, subscription, cx)
}

@(private = "file")
origin_refresh :: proc(self: ^Origin, subscription: ^Maybe(Subscription), cx: ^Load_Context) -> bool {
	origin_ensure_fetch(self, subscription, cx)
	return true
}

@(private = "file")
origin_retry :: proc(self: ^Origin, subscription: ^Maybe(Subscription), cx: ^Load_Context) {
	sub, ok := &subscription.?
	if !ok {
		return
	}
	failed: Entry
	has_failed := false
	{
		tiles := sub.tiles
		sync.guard(&tiles.mutex)
		entry, held := &tiles.entries[sub.id]
		if !held || entry.cancelled {
			return
		}
		// The first copy retires the failed answer. The others join its
		// replacement, even if the provider answered inline.
		if entry.fetch == sub.fetch {
			answer, answered := &entry.answer.?
			if !answered || !answer.retrying {
				return
			}
			_, failed = delete_key(&tiles.entries, sub.id)
			has_failed = true
		}
	}
	if has_failed {
		entry_retire(failed, sub.tiles.contents_allocator)
	}
	origin_type.destroy_tile(subscription)
	origin_ensure_fetch(self, subscription, cx)
}

@(private = "file")
origin_receive :: proc(self: ^Origin, subscription: ^Maybe(Subscription), _: struct{}, cx: ^Load_Context) {
	sub, ok := &subscription.?
	if !ok {
		return
	}
	allocator := sub.tiles.contents_allocator
	cancelled, answered: bool
	answer: Answer
	{
		sync.guard(&sub.tiles.mutex)
		entry, held := &sub.tiles.entries[sub.id]
		if held && entry.fetch == sub.fetch {
			cancelled = entry.cancelled
			held_answer: ^Answer
			held_answer, answered = &entry.answer.?
			if answered {
				answer = answer_clone(held_answer, allocator)
			}
		}
	}
	defer answer_destroy(&answer, allocator)
	if cancelled {
		load_context_changed(cx)
		return
	}
	if !answered {
		origin_type.destroy_tile(subscription)
		load_context_changed(cx)
		return
	}
	load_context_set_times(cx, answer.times)
	if answer.result.err != nil {
		if answer.retrying {
			load_context_fail_retrying(cx, answer.result.err)
		} else {
			load_context_fail(cx, answer.result.err)
		}
		return
	}
	switch &reply in answer.result.value {
	case Tile_Payload:
		payload := reply
		answer.result.value = {}
		load_context_deliver(cx, payload)
	case Tile_Reply_Empty:
		load_context_deliver(cx, nil)
	case Tile_Reply_Missing:
		load_context_missing(cx)
	}
}
