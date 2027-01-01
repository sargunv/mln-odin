package mln_engine

import "base:runtime"
import "core:container/queue"
import "core:slice"
import "core:strings"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// The store of the files that dynamic layer types load and decode
// (`Layer_Resource`), on the render thread.
//
// A tile that reaches the render thread asks the store for the resources
// its buckets name (`layer_resource_store_hold`). The store keeps one resource
// per layer type, plugin-defined `kind`, and URL, which it holds weakly: the
// tiles (or layers) own them, and a resource no holder keeps is gone. It
// fetches each URL once through the map's `File_Source`, however many layer
// types share it, and decodes it once per `(layer_type, kind, url)` on
// `Tile_Workers` (`Job_Resource`), which runs on worker threads natively and on
// Web Workers in the browser. Raw bytes drop as soon as decoding finishes or
// fails.
//
// A load that fails leaves the resource failed while tiles hold it. A tile
// that asks for it afterwards, after the failure, loads it again if the
// failure is one that a retry may fix. A load whose waiters all dropped is
// cancelled (`layer_resource_store_sweep`).

// The answer to a load: the file's bytes, or why it failed.
//
// It owns what it holds, as it crosses threads. Free it with
// `load_result_destroy`.
@(private)
Load_Result :: struct {
	value: ^mln_wire.Shared_Bytes, // Strong. nil with an `err`.
	err:   Maybe(Load_Failure), // Owned. nil: the file loaded.
}

@(private)
load_result_destroy :: proc(self: ^Load_Result) {
	support.arc_release(self.value)
	if failure, ok := &self.err.?; ok {
		load_failure_destroy(failure)
	}
	self^ = {}
}

// Why a load failed, and whether loading again may work. Free it with
// `load_failure_destroy`.
@(private)
Load_Failure :: struct {
	// A clone from `support.process_allocator()`, as any thread sends it.
	error: mln_style.Error, // Owned.
	retry: bool,
}

@(private)
load_failure_destroy :: proc(self: ^Load_Failure) {
	mln_style.error_destroy(&self.error, support.process_allocator())
	self^ = {}
}

// What a store needs to load files.
@(private)
Load_Cx :: struct {
	file_source: ^File_Source, // Borrowed: valid until the call returns. Nil for none.
	inbox:       ^Inbox_Sender, // Borrowed: valid until the call returns.
}

// Keeps a waiting tile's layout resources alive while they (and any sibling
// glyph or image dependencies) load or decode.
//
// Make it with `layer_resource_wait_default`, as the zero value's map has no
// order, and free it with `layer_resource_wait_destroy`.
@(private)
Layer_Resource_Wait :: struct {
	held:  mln_style.Sorted_Map(Layout_Resource_Key, ^Layer_Resource), // Owned; each value Strong.
	// The revision at which this wait began, so a retryable failure older
	// than `since` retries once while a fresh failure settles the wait.
	since: Maybe(u64),
}

// A wait that holds nothing and hasn't begun. Returns memory from `allocator`;
// free it with `layer_resource_wait_destroy`.
@(private, require_results)
layer_resource_wait_default :: proc(allocator := context.allocator) -> Layer_Resource_Wait {
	return {
		held = mln_style.sorted_map_make(
			Layout_Resource_Key,
			^Layer_Resource,
			proc(key: ^Layout_Resource_Key) {layout_resource_key_destroy(key)},
			proc(resource: ^^Layer_Resource) {support.arc_release(resource^)},
			layout_resource_key_cmp,
			allocator,
		),
	}
}

@(private)
layer_resource_wait_destroy :: proc(self: ^Layer_Resource_Wait) {
	mln_style.sorted_map_destroy(&self.held)
	self^ = {}
}

// Marks this wait so its next `layer_resource_store_resolve` restarts any
// transiently failed resource in place (for a new still-image request).
@(private)
layer_resource_wait_retry :: proc(self: ^Layer_Resource_Wait) {
	self.since = nil
}

// Settled layout resources for one tile's layout resume. Free it with
// `resolved_layer_resources_destroy`; whoever moves a field out zeroes it.
@(private)
Resolved_Layer_Resources :: struct {
	resources: mln_style.Sorted_Map(Layout_Resource_Key, ^Layout_Resource), // Owned; each value Strong, nil for one that failed.
	failed:    mln_style.Sorted_Set(Layout_Resource_Key), // Owned.
}

@(private)
resolved_layer_resources_destroy :: proc(self: ^Resolved_Layer_Resources) {
	mln_style.sorted_map_destroy(&self.resources)
	mln_style.sorted_set_destroy(&self.failed)
	self^ = {}
}

// Make it with `layer_resource_store_default`, and free it with
// `layer_resource_store_destroy`.
//
// `decodes`, `queued_decodes` and `in_flight_jobs` name what waits for a decode,
// a resource or a sprite's preparation, by the address of its block, which
// nothing reads through. A `Decode_State` holds it weakly, which keeps the block, so an address names one resource as
// long as `decodes` has it. One that is only in `queued_decodes` or
// `in_flight_jobs` may name a later resource: a queued one finds the state that
// is queued anyway, and a job applies only to the state that names it.
@(private)
Layer_Resource_Store :: struct {
	// Every live allowed resource, by its layer type's address, format
	// `kind`, and URL. Refused tile-data local URLs never enter this cache.
	resources:        map[Layer_Resource_Store_Resource]support.Weak(Layer_Resource), // Owned; each value Weak.
	// The loads in flight, by resolved URL.
	loads:            map[string]Load, // Owned, keys and values.
	// Active decode pipelines, keyed by the address of what waits for them.
	decodes:          map[rawptr]Decode_State, // Owned.
	// Addresses ready to submit as a job on `Tile_Workers`.
	queued_decodes:   queue.Queue(rawptr), // Owned.
	// In-flight jobs, mapping `job_id` to the address.
	in_flight_jobs:   map[u64]rawptr, // Owned.
	// Layout resources (`(layer_type, kind, url)`) that failed while a tile
	// was waiting for them, weakly tied to the failed resource so
	// `layer_resource_store_sweep` prunes entries once no tile holds them
	// anymore.
	failed_layouts:   map[Layer_Resource_Store_Failed_Layout]support.Weak(Layer_Resource), // Owned; each value Weak.
	// Previously failed layout resources that have loaded since the last
	// `layer_resource_store_take_recovered`.
	recovered:        mln_style.Sorted_Set(Layer_Resource_Store_Failed_Layout), // Owned.
	// Active still-image request epoch (nil in continuous mode), so cached
	// permanent failures are re-reported once per new still request.
	active_still:     Maybe(u64),
	next_still_epoch: u64,
	requests:         u64,
	next_job_id:      u64,
	// The ids of loaded resources (`Resource_State_Loaded`).
	loaded:           u64,
	// Counts the changes of resources' states.
	revision:         u64,
	events:           [dynamic]Renderer_Event, // Owned.
	// How sprites' preparations ended, for the image store to take.
	sprites:          [dynamic]Sprite_Reply, // Owned.
	// The allocator of all of the above but what the events own, and of the
	// resources, their layouts and the requests. Resources outlive the store and
	// drop on any thread.
	allocator:        runtime.Allocator,
}

// Names a resource of the store: the address of its layer type, the format
// `kind` and the URL.
@(private = "file")
Layer_Resource_Store_Resource :: struct {
	layer_type: uintptr,
	kind:       u32,
	url:        string, // Owned.
}

// Names a resource in `failed_layouts` and `recovered`: the layer type's name,
// the format `kind` and the URL.
@(private)
Layer_Resource_Store_Failed_Layout :: struct {
	layer_type: string, // Owned.
	kind:       u32,
	url:        string, // Owned.
}

// The strings came from `allocator`.
@(private = "file")
layer_resource_store_failed_layout_destroy :: proc(
	self: ^Layer_Resource_Store_Failed_Layout,
	allocator := context.allocator,
) {
	delete(self.layer_type, allocator)
	delete(self.url, allocator)
	self^ = {}
}

// By the layer type's name, the kind, then the URL.
@(private = "file", require_results)
layer_resource_store_failed_layout_cmp :: proc(a, b: Layer_Resource_Store_Failed_Layout) -> slice.Ordering {
	if order := slice.cmp(a.layer_type, b.layer_type); order != .Equal {
		return order
	}
	if order := slice.cmp(a.kind, b.kind); order != .Equal {
		return order
	}
	return slice.cmp(a.url, b.url)
}

// An empty `recovered`: a set whose strings come from `allocator`; free it with
// `mln_style.sorted_set_destroy`.
@(private = "file", require_results)
recovered_make :: proc(allocator: runtime.Allocator) -> mln_style.Sorted_Set(Layer_Resource_Store_Failed_Layout) {
	return mln_style.sorted_set_make(
		Layer_Resource_Store_Failed_Layout,
		proc(item: ^Layer_Resource_Store_Failed_Layout) {layer_resource_store_failed_layout_destroy(item)},
		layer_resource_store_failed_layout_cmp,
		allocator,
	)
}

// Whether anything still holds the resource. `resource` isn't empty, as none of
// the store's is.
@(private = "file", require_results)
is_held :: proc(resource: support.Weak(Layer_Resource)) -> bool {
	return support.arc_strong_count(resource.header) > 0
}

// What waits for a file and its decoding: a layer resource or a sprite. Both
// share the fetches, the scheduling and the cancellation. Free it with
// `load_consumer_destroy`.
@(private = "file")
Load_Consumer :: union #no_nil {
	support.Weak(Layer_Resource), // Weak.
	support.Weak(Shared_Sprite_Prepare), // Weak.
}

@(private = "file")
load_consumer_destroy :: proc(self: ^Load_Consumer) {
	switch &consumer in self {
	case support.Weak(Layer_Resource):
		support.weak_release(&consumer)
	case support.Weak(Shared_Sprite_Prepare):
		support.weak_release(&consumer)
	}
	self^ = {}
}

@(private = "file", require_results)
load_consumer_is_held :: proc(self: Load_Consumer) -> bool {
	switch consumer in self {
	case support.Weak(Layer_Resource):
		return is_held(consumer)
	case support.Weak(Shared_Sprite_Prepare):
		return support.arc_strong_count(consumer.header) > 0
	}
	return false
}

// The address that names it in the store.
@(private = "file", require_results)
load_consumer_addr :: proc(self: Load_Consumer) -> rawptr {
	switch consumer in self {
	case support.Weak(Layer_Resource):
		return consumer.ptr
	case support.Weak(Shared_Sprite_Prepare):
		return consumer.ptr
	}
	return nil
}

// The job that decodes `bytes_` for it; not ok when nothing holds it. Returns
// memory from `allocator`; free it with `job_destroy`.
@(private = "file", require_results)
load_consumer_job :: proc(
	self: Load_Consumer,
	bytes_: ^mln_wire.Shared_Bytes,
	allocator: runtime.Allocator,
) -> (
	job: Job,
	ok: bool,
) {
	switch consumer in self {
	case support.Weak(Layer_Resource):
		resource := support.weak_upgrade(consumer)
		if resource == nil {
			return
		}
		defer support.arc_release(resource)
		return Job_Resource {
				layer_type = support.arc_clone(resource.layer_type),
				kind = resource.kind,
				url = strings.clone(resource.url, allocator),
				bytes = support.arc_clone(bytes_),
				allocator = allocator,
			},
			true
	case support.Weak(Shared_Sprite_Prepare):
		input := support.weak_upgrade(consumer)
		if input == nil {
			return
		}
		defer support.arc_release(input)
		return sprite_prepare_with_data(input, bytes_, allocator), true
	}
	return
}

// Free it with `load_destroy`.
@(private = "file")
Load :: struct {
	id:      u64,
	// Destroying it cancels the load.
	request: Request, // Owned.
	// What waits for this URL.
	waiters: [dynamic]Load_Consumer, // Owned.
}

// Cancels a load that isn't answered.
@(private = "file")
load_destroy :: proc(self: ^Load) {
	request_destroy(&self.request)
	for &waiter in self.waiters {
		load_consumer_destroy(&waiter)
	}
	delete(self.waiters)
	self^ = {}
}

// Free it with `decode_state_destroy`.
@(private = "file")
Decode_State :: struct {
	consumer:  Load_Consumer, // Owned.
	bytes:     ^mln_wire.Shared_Bytes, // Strong; nil for a sprite without a file.
	in_flight: Maybe(Decode_State_In_Flight),
}

// A decode's job, and the lane it runs on.
@(private = "file")
Decode_State_In_Flight :: struct {
	job:  u64,
	lane: Tile_Workers_Lane,
}

@(private = "file")
decode_state_destroy :: proc(self: ^Decode_State) {
	load_consumer_destroy(&self.consumer)
	support.arc_release(self.bytes)
	self^ = {}
}

// A store without resources, in continuous mode. Returns memory from
// `allocator`, which the store also allocates from later, which outlives the
// resources it hands out and which any thread may free to; free it with
// `layer_resource_store_destroy`.
@(private, require_results)
layer_resource_store_default :: proc(allocator := context.allocator) -> Layer_Resource_Store {
	store := Layer_Resource_Store {
		resources      = make(map[Layer_Resource_Store_Resource]support.Weak(Layer_Resource), allocator),
		loads          = make(map[string]Load, allocator),
		decodes        = make(map[rawptr]Decode_State, allocator),
		in_flight_jobs = make(map[u64]rawptr, allocator),
		failed_layouts = make(map[Layer_Resource_Store_Failed_Layout]support.Weak(Layer_Resource), allocator),
		recovered      = recovered_make(allocator),
		events         = make([dynamic]Renderer_Event, allocator),
		sprites        = make([dynamic]Sprite_Reply, allocator),
		allocator      = allocator,
	}
	queue.init(&store.queued_decodes, allocator = allocator)
	return store
}

// Cancels the loads in flight.
@(private)
layer_resource_store_destroy :: proc(self: ^Layer_Resource_Store) {
	for key, &resource in self.resources {
		delete(key.url, self.allocator)
		support.weak_release(&resource)
	}
	delete(self.resources)
	for url, &load in self.loads {
		load_destroy(&load)
		delete(url, self.allocator)
	}
	delete(self.loads)
	for _, &state in self.decodes {
		decode_state_destroy(&state)
	}
	delete(self.decodes)
	queue.destroy(&self.queued_decodes)
	delete(self.in_flight_jobs)
	for key, &resource in self.failed_layouts {
		key := key
		layer_resource_store_failed_layout_destroy(&key, self.allocator)
		support.weak_release(&resource)
	}
	delete(self.failed_layouts)
	mln_style.sorted_set_destroy(&self.recovered)
	support.destroy_list(&self.events, renderer_event_destroy)
	support.destroy_list(&self.sprites, sprite_reply_destroy)
	self^ = {}
}

// Updates whether the store is serving a still-image request. Each new
// still request advances the epoch so cached permanent failures are
// reported again once for that request.
@(private)
layer_resource_store_set_still_mode :: proc(self: ^Layer_Resource_Store, still, new_request: bool) {
	if !still {
		self.active_still = nil
	} else if new_request || self.active_still == nil {
		self.next_still_epoch += 1
		self.active_still = self.next_still_epoch
	}
}

// Layout resources (`(layer_type, kind, url)`) that loaded after a prior
// failure. The caller owns the set, which is from the store's allocator
// (`mln_style.sorted_set_destroy`).
@(private, require_results)
layer_resource_store_take_recovered :: proc(
	self: ^Layer_Resource_Store,
) -> mln_style.Sorted_Set(Layer_Resource_Store_Failed_Layout) {
	recovered := self.recovered
	self.recovered = recovered_make(self.allocator)
	return recovered
}

// Resolves `wants`, the layout resources a waiting tile needs, once every one
// has loaded or failed; `ok` is false while any is still loading or decoding.
// `wait` keeps them alive meanwhile, in memory from its own allocator. Returns
// memory from `allocator`; free it with `resolved_layer_resources_destroy`.
@(private, require_results)
layer_resource_store_resolve :: proc(
	self: ^Layer_Resource_Store,
	wants: ^mln_style.Sorted_Set(Layout_Resource_Key),
	wait: ^Layer_Resource_Wait,
	registry_: ^Registry,
	cx: ^Load_Cx,
	allocator := context.allocator,
) -> (
	resolved: Resolved_Layer_Resources,
	ok: bool,
) {
	resolved = {
		resources = mln_style.sorted_map_make(
			Layout_Resource_Key,
			^Layout_Resource,
			proc(key: ^Layout_Resource_Key) {layout_resource_key_destroy(key)},
			proc(resource: ^^Layout_Resource) {support.arc_release(resource^)},
			layout_resource_key_cmp,
			allocator,
		),
		failed    = mln_style.sorted_set_make(
			Layout_Resource_Key,
			proc(key: ^Layout_Resource_Key) {layout_resource_key_destroy(key)},
			layout_resource_key_cmp,
			allocator,
		),
	}
	if mln_style.sorted_set_is_empty(wants) {
		mln_style.sorted_map_clear(&wait.held)
		return resolved, true
	}
	since, begun := wait.since.?
	if !begun {
		since = self.revision + 1
		wait.since = since
	}
	wait_allocator := wait.held.allocator
	held := layer_resource_wait_default(wait_allocator).held
	for &key in mln_style.sorted_set_iter(wants) {
		entry := registry_layer_type(registry_, key.layer_type)
		defer erased_layer_type_release(entry)
		layer_type := erased_layer_type_dynamic(entry) if entry != nil else nil
		if layer_type == nil {
			mln_style.sorted_map_insert(&resolved.resources, layout_resource_key_clone(&key, allocator), nil)
			mln_style.sorted_set_insert(&resolved.failed, layout_resource_key_clone(&key, allocator))
			continue
		}
		refused := key.refused
		resource: ^Layer_Resource
		if existing, holds := mln_style.sorted_map_get(&wait.held, key); refused && holds {
			state := layer_resource_state(existing^, context.temp_allocator)
			defer resource_state_destroy(&state, context.temp_allocator)
			if failed, is_failed := state.(Resource_State_Failed); is_failed && !failed.retry {
				layer_resource_store_report_if_still_unreported(self, existing^, failed.error)
			}
			resource = support.arc_clone(existing^)
		} else {
			ref := layout_resource_key_draw_resource_ref(&key, context.temp_allocator)
			defer draw_resource_ref_destroy(&ref, context.temp_allocator)
			resource = layer_resource_store_resource(self, layer_type, &ref, since, cx)
		}
		state := layer_resource_state(resource, context.temp_allocator)
		defer resource_state_destroy(&state, context.temp_allocator)
		switch &settled in state {
		case Resource_State_Loading:
		case Resource_State_Loaded:
			layout := settled.layout
			settled.layout = nil
			mln_style.sorted_map_insert(&resolved.resources, layout_resource_key_clone(&key, allocator), layout)
		case Resource_State_Failed:
			mln_style.sorted_map_insert(&resolved.resources, layout_resource_key_clone(&key, allocator), nil)
			if !refused {
				mln_style.sorted_set_insert(&resolved.failed, layout_resource_key_clone(&key, allocator))
				failed_layout := Layer_Resource_Store_Failed_Layout{key.layer_type, key.kind, key.url}
				if slot, had := &self.failed_layouts[failed_layout]; had {
					support.weak_release(slot)
					slot^ = support.arc_downgrade(resource)
				} else {
					failed_layout.layer_type = strings.clone(failed_layout.layer_type, self.allocator)
					failed_layout.url = strings.clone(failed_layout.url, self.allocator)
					self.failed_layouts[failed_layout] = support.arc_downgrade(resource)
				}
			}
		}
		mln_style.sorted_map_insert(&held, layout_resource_key_clone(&key, wait_allocator), resource)
	}
	// Keep `wait.held` populated even when resolved so layout resources
	// stay alive while the tile still waits on sibling glyph/image deps.
	mln_style.sorted_map_destroy(&wait.held)
	wait.held = held
	if mln_style.sorted_map_len(&resolved.resources) < mln_style.sorted_set_len(wants) {
		resolved_layer_resources_destroy(&resolved)
		return {}, false
	}
	return resolved, true
}

// The resources of `refs`, which a bucket of `layer_type` names, at the
// same indexes. Loads those not loaded yet. Borrows `refs`. Returns memory from
// `allocator`; free it with `held_resources_destroy`.
@(private, require_results)
layer_resource_store_hold :: proc(
	self: ^Layer_Resource_Store,
	layer_type: ^Dynamic_Layer_Type,
	refs: []Draw_Resource_Ref,
	cx: ^Load_Cx,
	allocator := context.allocator,
) -> Held_Resources {
	now := self.revision + 1
	held := make(Held_Resources, 0, len(refs), allocator)
	for &entry in refs {
		append(&held, layer_resource_store_resource(self, layer_type, &entry, now, cx))
	}
	return held
}

// Restarts any resource in `held` that failed transiently (its `retry` is set)
// and re-reports cached permanent failures for the active still request.
@(private)
layer_resource_store_retry_held :: proc(self: ^Layer_Resource_Store, held: ^Held_Resources, cx: ^Load_Cx) {
	for resource in held^ {
		state := layer_resource_state(resource, context.temp_allocator)
		defer resource_state_destroy(&state, context.temp_allocator)
		switch &failed in state {
		case Resource_State_Failed:
			if failed.retry {
				layer_resource_store_load_primary(self, resource, cx)
			} else {
				layer_resource_store_report_if_still_unreported(self, resource, failed.error)
			}
		case Resource_State_Loading, Resource_State_Loaded:
		}
	}
}

// Re-reports cached permanent failures among `resources` for the active still
// request. Borrows `resources`.
@(private)
layer_resource_store_report_permanent_failures :: proc(self: ^Layer_Resource_Store, resources: []^Layer_Resource) {
	for resource in resources {
		state := layer_resource_state(resource, context.temp_allocator)
		defer resource_state_destroy(&state, context.temp_allocator)
		if failed, ok := state.(Resource_State_Failed); ok && !failed.retry {
			layer_resource_store_report_if_still_unreported(self, resource, failed.error)
		}
	}
}

// The resource of `entry` for `layer_type`, which loads again if it
// failed before revision `since` and a retry may work. A new strong reference:
// release it with `support.arc_release`.
@(private = "file", require_results)
layer_resource_store_resource :: proc(
	self: ^Layer_Resource_Store,
	layer_type: ^Dynamic_Layer_Type,
	entry: ^Draw_Resource_Ref,
	since: u64,
	cx: ^Load_Cx,
) -> ^Layer_Resource {
	if entry.origin == .Tile_Data && reads_local_files(entry.url) {
		resource := layer_resource_store_create_resource(self, layer_type, entry)
		layer_resource_store_fail(
			self,
			resource,
			mln_style.error_failed("a URL from tile data can't name a local file"),
			false,
		)
		return resource
	}
	key := Layer_Resource_Store_Resource{dynamic_layer_type_identity(layer_type), entry.kind, entry.url}
	if weak, known := self.resources[key]; known {
		if resource := support.weak_upgrade(weak); resource != nil {
			state := layer_resource_state(resource, context.temp_allocator)
			defer resource_state_destroy(&state, context.temp_allocator)
			switch &failed in state {
			case Resource_State_Failed:
				if failed.retry {
					if layer_resource_revision(resource) < since {
						layer_resource_store_load_primary(self, resource, cx)
					}
				} else {
					layer_resource_store_report_if_still_unreported(self, resource, failed.error)
				}
			case Resource_State_Loading, Resource_State_Loaded:
			}
			return resource
		}
	}
	resource := layer_resource_store_create_resource(self, layer_type, entry)
	if slot, known := &self.resources[key]; known {
		support.weak_release(slot)
		slot^ = support.arc_downgrade(resource)
	} else {
		key.url = strings.clone(entry.url, self.allocator)
		self.resources[key] = support.arc_downgrade(resource)
	}
	layer_resource_store_load_primary(self, resource, cx)
	return resource
}

// A strong reference to a new resource, which is loading.
@(private = "file", require_results)
layer_resource_store_create_resource :: proc(
	self: ^Layer_Resource_Store,
	layer_type: ^Dynamic_Layer_Type,
	entry: ^Draw_Resource_Ref,
) -> ^Layer_Resource {
	return support.arc_create(
		layer_resource_make(
			support.arc_clone(layer_type),
			entry.kind,
			strings.clone(entry.url, self.allocator),
			self.allocator,
		),
		layer_resource_destroy,
		self.allocator,
	)
}

// Loads `resource`'s file, unless a load of its URL is in flight already,
// which it then waits for. Borrows `resource`.
@(private = "file")
layer_resource_store_load_primary :: proc(self: ^Layer_Resource_Store, resource: ^Layer_Resource, cx: ^Load_Cx) {
	layer_resource_store_remove_decode(self, resource)
	layer_resource_store_set_state(self, resource, Resource_State_Loading{})
	if !layer_resource_store_start_fetch(self, resource.url, support.arc_downgrade(resource), cx) {
		layer_resource_store_fail(self, resource, mln_style.error_failed("the map has no file source"), false)
	}
}

// Has a worker make the sprite of `input`, which the store holds weakly, once the
// file `url` loaded, if there is one and `input` lacks it. `sprites` gets the
// answer. Returns `false` when the map has no file source for it.
@(private, require_results)
layer_resource_store_prepare_sprite :: proc(
	self: ^Layer_Resource_Store,
	input: ^Shared_Sprite_Prepare,
	url: Maybe(string),
	cx: ^Load_Cx,
) -> bool {
	consumer := support.arc_downgrade(input)
	if file, has_file := url.?; has_file && input.data == nil {
		return layer_resource_store_start_fetch(self, file, consumer, cx)
	}
	layer_resource_store_enqueue(self, consumer, input.data)
	return true
}

// Queues the decode of `bytes_`, which may be nil, for `consumer`, in place of an
// earlier one. Takes ownership of `consumer`, and a reference to `bytes_`.
@(private = "file")
layer_resource_store_enqueue :: proc(
	self: ^Layer_Resource_Store,
	consumer: Load_Consumer,
	bytes_: ^mln_wire.Shared_Bytes,
) {
	addr := load_consumer_addr(consumer)
	layer_resource_store_remove_decode(self, addr)
	self.decodes[addr] = Decode_State {
		consumer = consumer,
		bytes    = support.arc_clone(bytes_),
	}
	queue.push_back(&self.queued_decodes, addr)
}

// What the callback of a load's request captures. Crosses threads.
@(private = "file")
Request_Captures :: struct {
	inbox:     Inbox_Sender, // Owned.
	url:       string, // Owned.
	id:        u64,
	// Only the first answer applies. A revalidation's not-modified isn't
	// an answer.
	answered:  bool,
	allocator: runtime.Allocator, // `url`'s.
}

@(private = "file")
request_captures_destroy :: proc(self: ^Request_Captures) {
	inbox_sender_destroy(&self.inbox)
	delete(self.url, self.allocator)
	self^ = {}
}

// The callback of a load's request, on whichever thread answers it: sends what
// the response brought to the inbox.
@(private = "file")
request_answer :: proc(env: rawptr, response: Response) {
	self := (^Request_Captures)(env)
	response := response
	if response_is_not_modified(&response) || self.answered {
		response_destroy(&response)
		return
	}
	self.answered = true
	inbox_sender_send(
		&self.inbox,
		Tile_Event_Layer_Resource {
			url = strings.clone(self.url, support.process_allocator()),
			id = self.id,
			result = load_result(response),
		},
	)
}

// Starts (or joins) a `File_Source` fetch for `url` with `waiter`, of which it
// takes ownership on every path. Returns `false` when the map has no file
// source.
@(private = "file", require_results)
layer_resource_store_start_fetch :: proc(
	self: ^Layer_Resource_Store,
	url: string,
	waiter: Load_Consumer,
	cx: ^Load_Cx,
) -> bool {
	waiter := waiter
	if load, loading := &self.loads[url]; loading {
		append(&load.waiters, waiter)
		return true
	}
	if cx.file_source == nil {
		load_consumer_destroy(&waiter)
		return false
	}
	self.requests += 1
	id := self.requests
	captures := Request_Captures {
		inbox     = inbox_sender_clone(cx.inbox),
		url       = strings.clone(url, self.allocator),
		id        = id,
		allocator = self.allocator,
	}
	request, responder := request_make(
		support.closure_create(captures, request_answer, request_captures_destroy, self.allocator),
		self.allocator,
	)
	waiters := make([dynamic]Load_Consumer, self.allocator)
	append(&waiters, waiter)
	self.loads[strings.clone(url, self.allocator)] = Load {
		id      = id,
		request = request,
		waiters = waiters,
	}
	resource := resource_plugin(url, self.allocator)
	defer resource_destroy(&resource)
	file_source_load(cx.file_source, &resource, responder)
	return true
}

// Takes in the answer to load `id` of `url`. Queues ready resources for
// worker decoding (submitted in `layer_resource_store_drive`). Returns `true` if
// any resource settled (failed) directly here. Takes ownership of `result` on
// every path.
@(private)
layer_resource_store_take_response :: proc(
	self: ^Layer_Resource_Store,
	url: string,
	id: u64,
	result: Load_Result,
) -> bool {
	result := result
	defer load_result_destroy(&result)
	if load, loading := self.loads[url]; !loading || load.id != id {
		return false
	}
	key, load := delete_key(&self.loads, url)
	delete(key, self.allocator)
	defer load_destroy(&load)
	failure, failed := &result.err.?
	settled := false
	for &waiter in load.waiters {
		switch consumer in waiter {
		case support.Weak(Layer_Resource):
			if failed {
				resource := support.weak_upgrade(consumer)
				if resource == nil {
					continue
				}
				defer support.arc_release(resource)
				layer_resource_store_remove_decode(self, resource)
				layer_resource_store_fail(self, resource, failure.error, failure.retry)
				settled = true
				continue
			}
		case support.Weak(Shared_Sprite_Prepare):
			too_large := !failed && len(result.value.bytes) > MAX_SPRITE_INPUT_BYTES
			if failed || too_large {
				input := support.weak_upgrade(consumer)
				if input == nil {
					continue
				}
				error := mln_style.error_invalid_argument("sprite input too large") if too_large else failure.error
				append(
					&self.sprites,
					Sprite_Reply {
						input = input,
						err = mln_style.error_clone(error, self.allocator),
						retry = failed && failure.retry,
						allocator = self.allocator,
					},
				)
				settled = true
				continue
			}
		}
		if load_consumer_is_held(waiter) {
			consumer := waiter
			waiter = {}
			layer_resource_store_enqueue(self, consumer, result.value)
		}
	}
	return settled
}

// Submits queued decodes onto `jobs` while lanes have room.
@(private)
layer_resource_store_drive :: proc(self: ^Layer_Resource_Store, jobs: ^Jobs, inbox: ^Inbox_Sender) {
	for queue.len(self.queued_decodes) > 0 {
		addr := queue.front(&self.queued_decodes)
		state, active := &self.decodes[addr]
		if !active || state.in_flight != nil {
			queue.pop_front(&self.queued_decodes)
			continue
		}
		lane := jobs_lane(jobs) or_break
		queue.pop_front(&self.queued_decodes)
		job, held := load_consumer_job(state.consumer, state.bytes, self.allocator)
		if !held {
			layer_resource_store_remove_decode(self, addr)
			continue
		}
		self.next_job_id += 1
		job_id := self.next_job_id
		state.in_flight = Decode_State_In_Flight{job_id, lane}
		self.in_flight_jobs[job_id] = addr
		run := Job_Run {
			id         = job_id,
			job        = job,
			superseded = support.arc_create(In_Flight_Superseded{}, self.allocator),
		}
		jobs_submit(jobs, lane, run, inbox)
	}
}

// Applies the worker's reply to resource job `job_id` (the `u64` of a
// `Job_Id`). Returns `true` if the resource settled (loaded or failed), so the
// tile store should request a redraw. Takes ownership of `result` on every path.
@(private)
layer_resource_store_take_decoded :: proc(self: ^Layer_Resource_Store, job_id: u64, result: Job_Result) -> bool {
	result := result
	defer job_result_destroy(&result)
	addr := self.in_flight_jobs[job_id] or_return
	delete_key(&self.in_flight_jobs, job_id)
	state := (&self.decodes[addr]) or_return
	if in_flight, ok := state.in_flight.?; !ok || in_flight.job != job_id {
		return false
	}
	state.in_flight = nil
	resource: ^Layer_Resource
	switch consumer in state.consumer {
	case support.Weak(Layer_Resource):
		resource = support.weak_upgrade(consumer)
	case support.Weak(Shared_Sprite_Prepare):
		defer layer_resource_store_remove_decode(self, addr)
		input := support.weak_upgrade(consumer)
		if input == nil {
			return false
		}
		answer := Sprite_Reply {
			input     = input,
			data      = support.arc_clone(state.bytes) if input.file else nil,
			allocator = self.allocator,
		}
		#partial switch &reply in result {
		case Sprite_Output:
			answer.output = reply
			reply = {}
		case Job_Result_Failed:
			answer.err = mln_style.error_clone(reply.error, self.allocator)
		case:
			answer.err = mln_style.error_clone(
				mln_style.error_failed("unexpected sprite worker reply"),
				self.allocator,
			)
		}
		append(&self.sprites, answer)
		return true
	}
	layer_resource_store_remove_decode(self, addr)
	if resource == nil {
		return false
	}
	defer support.arc_release(resource)

	switch &reply in result {
	case Decoded_Resource:
		decoded := reply
		reply = {}
		key := Layer_Resource_Store_Failed_Layout {
			resource.layer_type.config.style.info.name,
			resource.kind,
			resource.url,
		}
		if key in self.failed_layouts {
			owned, weak := delete_key(&self.failed_layouts, key)
			if is_held(weak) {
				mln_style.sorted_set_insert(&self.recovered, owned)
			} else {
				layer_resource_store_failed_layout_destroy(&owned, self.allocator)
			}
			support.weak_release(&weak)
		}
		self.loaded += 1
		id := self.loaded
		layout := support.arc_create(
			Layout_Resource{id = id, bytes = decoded.layout},
			layout_resource_destroy,
			self.allocator,
		)
		decoded.layout = {}
		value := support.arc_create(decoded, decoded_resource_destroy, self.allocator)
		layer_resource_store_set_state(self, resource, Resource_State_Loaded{id = id, value = value, layout = layout})
	case Job_Result_Failed:
		layer_resource_store_fail(self, resource, reply.error, false)
	case Layout_Output, Dependencies, Job_Result_Needs_Data, Raster_Image, DEM_Data, Sprite_Output:
		layer_resource_store_fail(
			self,
			resource,
			mln_style.error_failed("a resource decode job answered as a tile job"),
			false,
		)
	}
	return true
}

// Queues the decode of `addr` again, whose job is lost, if a holder still wants
// it. `addr` only names the resource: it is never read through.
@(private = "file")
layer_resource_store_requeue_decode :: proc(self: ^Layer_Resource_Store, addr: rawptr) {
	if state, active := &self.decodes[addr]; active {
		state.in_flight = nil
		if load_consumer_is_held(state.consumer) {
			queue.push_back(&self.queued_decodes, addr)
		}
	}
}

// Re-queues any in-flight resource decodes that were running on `lane`.
@(private)
layer_resource_store_lane_lost :: proc(self: ^Layer_Resource_Store, lane: Tile_Workers_Lane) {
	lost := make([dynamic]u64, context.temp_allocator)
	for job_id, addr in self.in_flight_jobs {
		state := self.decodes[addr] or_continue
		in_flight := state.in_flight.? or_continue
		if in_flight == {job_id, lane} {
			append(&lost, job_id)
		}
	}
	for job_id in lost {
		_, addr := delete_key(&self.in_flight_jobs, job_id)
		layer_resource_store_requeue_decode(self, addr)
	}
}

// Re-queues every in-flight resource decode (called when `Tile_Workers`
// are replaced).
@(private)
layer_resource_store_workers_replaced :: proc(self: ^Layer_Resource_Store) {
	jobs := self.in_flight_jobs
	self.in_flight_jobs = make(map[u64]rawptr, self.allocator)
	defer delete(jobs)
	for _, addr in jobs {
		layer_resource_store_requeue_decode(self, addr)
	}
}

// `addr` only names the resource: it is never read through.
@(private = "file")
layer_resource_store_remove_decode :: proc(self: ^Layer_Resource_Store, addr: rawptr) {
	if addr not_in self.decodes {
		return
	}
	_, state := delete_key(&self.decodes, addr)
	if in_flight, ok := state.in_flight.?; ok {
		delete_key(&self.in_flight_jobs, in_flight.job)
	}
	decode_state_destroy(&state)
}

// Cancels the loads that no resource waits for anymore, and forgets
// the resources no tile holds.
@(private)
layer_resource_store_sweep :: proc(self: ^Layer_Resource_Store) {
	idle := make([dynamic]string, context.temp_allocator)
	for url, &load in self.loads {
		kept := 0
		for &waiter in load.waiters {
			if load_consumer_is_held(waiter) {
				load.waiters[kept] = waiter
				kept += 1
			} else {
				load_consumer_destroy(&waiter)
			}
		}
		resize(&load.waiters, kept)
		if kept == 0 {
			append(&idle, url)
		}
	}
	for url in idle {
		key, load := delete_key(&self.loads, url)
		load_destroy(&load)
		delete(key, self.allocator)
	}
	dead_decodes := make([dynamic]rawptr, context.temp_allocator)
	for addr, state in self.decodes {
		if !load_consumer_is_held(state.consumer) {
			append(&dead_decodes, addr)
		}
	}
	for addr in dead_decodes {
		layer_resource_store_remove_decode(self, addr)
	}
	queued := queue.len(self.queued_decodes)
	for _ in 0 ..< queued {
		addr := queue.pop_front(&self.queued_decodes)
		if addr in self.decodes {
			queue.push_back(&self.queued_decodes, addr)
		}
	}
	dead_resources := make([dynamic]Layer_Resource_Store_Resource, context.temp_allocator)
	for key, resource in self.resources {
		if !is_held(resource) {
			append(&dead_resources, key)
		}
	}
	for dead in dead_resources {
		key, resource := delete_key(&self.resources, dead)
		delete(key.url, self.allocator)
		support.weak_release(&resource)
	}
	dead_layouts := make([dynamic]Layer_Resource_Store_Failed_Layout, context.temp_allocator)
	for key, resource in self.failed_layouts {
		if !is_held(resource) {
			append(&dead_layouts, key)
		}
	}
	for dead in dead_layouts {
		key, resource := delete_key(&self.failed_layouts, dead)
		layer_resource_store_failed_layout_destroy(&key, self.allocator)
		support.weak_release(&resource)
	}
}

// Borrows `error`.
@(private = "file")
layer_resource_store_report_if_still_unreported :: proc(
	self: ^Layer_Resource_Store,
	resource: ^Layer_Resource,
	error: mln_style.Error,
) {
	epoch, still := self.active_still.?
	if still && layer_resource_reported_still(resource) < epoch {
		layer_resource_set_reported_still(resource, epoch)
		append(&self.events, Renderer_Event_Resource_Error(mln_style.error_clone(error, support.process_allocator())))
	}
}

// Copies `error`, which may live in temp memory.
@(private = "file")
layer_resource_store_fail :: proc(
	self: ^Layer_Resource_Store,
	resource: ^Layer_Resource,
	error: mln_style.Error,
	retry: bool,
) {
	error_text := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&error_text, error)
	support.log_event(
		.Error,
		LOG_TARGET_STYLE,
		"Failed to load a layer resource",
		{"layer_type", support.Str(resource.layer_type.config.style.info.name)},
		{"url", support.Str(resource.url)},
		{"error", strings.to_string(error_text)},
	)
	if epoch, still := self.active_still.?; still {
		layer_resource_set_reported_still(resource, epoch)
	}
	append(&self.events, Renderer_Event_Resource_Error(mln_style.error_clone(error, support.process_allocator())))
	layer_resource_store_set_state(
		self,
		resource,
		Resource_State_Failed{retry = retry, error = mln_style.error_clone(error, resource.contents_allocator)},
	)
}

// Takes ownership of `state`, as `layer_resource_set_state` does.
@(private = "file")
layer_resource_store_set_state :: proc(self: ^Layer_Resource_Store, resource: ^Layer_Resource, state: Resource_State) {
	self.revision += 1
	layer_resource_set_state(resource, state, self.revision)
}

// What `response` brought: its bytes, or why there are none. Takes ownership of
// `response`. An error's memory is from `support.process_allocator()`; free the
// result with `load_result_destroy`.
@(private = "file", require_results)
load_result :: proc(response: Response) -> Load_Result {
	response := response
	defer response_destroy(&response)
	failure :: proc(message: string, retry: bool) -> Load_Result {
		error := mln_style.error_clone(mln_style.error_failed(message), support.process_allocator())
		return {err = Load_Failure{error, retry}}
	}
	switch &body in response.body {
	case Resource_Error:
		return failure(body.message, reason_retries(body.reason))
	case Response_Body_Data:
		bytes := Data(body)
		body = nil
		return {value = bytes}
	case Response_Body_No_Content, Response_Body_Absent_Tile, Response_Body_Not_Modified:
		return failure("the response has no content", false)
	}
	return {}
}
