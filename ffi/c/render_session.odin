package mln_ffi_c

import "base:runtime"
import "core:slice"
import "core:sync"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:sys/platform"

// `render_target.h`: the life of a map's attached render target, its frame
// demands and results, and the work it runs on its driver.

// The queued wakes of the render target attached to a `Map_Object`.
@(private)
Target_Wakes :: struct {
	// Attachment identifier reported by `mln_runtime.map_attach_target_with`
	// to key thread-local driver state independently of re-attachments on the
	// same `mln_map`.
	id:                u64,
	// Attachment IDs are allocated before competing targets claim the map.
	claim_order:       u64,
	// The wakes that a drain, a demand and a service answer.
	frame_wake:        Queued_Wake, // Owned.
	redraw_wake:       Queued_Wake, // Owned.
	driver_work_wake:  Queued_Wake, // Owned.
	// Whether the target's driver work finished, so that a service has none to
	// take.
	driver_work_ended: ^Target_Wakes_Driver_Work_Ended, // Strong.
}

// Whether the target's driver work finished, which the copies of a target's
// wakes share.
@(private)
Target_Wakes_Driver_Work_Ended :: struct {
	using arc:         support.Arc,
	driver_work_ended: bool, // atomic
}

// Shares what the wakes refer to. Free it with `target_wakes_destroy`.
@(private, require_results)
target_wakes_clone :: proc(self: ^Target_Wakes) -> Target_Wakes {
	return {
		id = self.id,
		claim_order = self.claim_order,
		frame_wake = queued_wake_clone(&self.frame_wake),
		redraw_wake = queued_wake_clone(&self.redraw_wake),
		driver_work_wake = queued_wake_clone(&self.driver_work_wake),
		driver_work_ended = support.arc_clone(self.driver_work_ended),
	}
}

@(private)
target_wakes_destroy :: proc(self: ^Target_Wakes) {
	queued_wake_destroy(&self.frame_wake)
	queued_wake_destroy(&self.redraw_wake)
	queued_wake_destroy(&self.driver_work_wake)
	support.arc_release(self.driver_work_ended)
	self^ = {}
}

// A caller's wake that names a delivery queue, which the call that takes the
// work it announces answers. Weak, so that the wake's user data goes when
// the session lets go of the wake, as it would without this.
@(private)
Queued_Wake :: struct {
	wake: Maybe(support.Weak(Wake)), // Weak. Nil: the wake names no queue.
}

// Takes a weak reference of its own to `wake`.
@(private = "file", require_results)
queued_wake_make :: proc(wake: ^Wake) -> Queued_Wake {
	if !wake_is_queued(wake) {
		return {}
	}
	return {support.arc_downgrade(wake)}
}

// Another weak reference. Free it with `queued_wake_destroy`.
@(private = "file", require_results)
queued_wake_clone :: proc(self: ^Queued_Wake) -> Queued_Wake {
	wake, ok := self.wake.?
	if !ok {
		return {}
	}
	return {support.weak_clone(wake)}
}

@(private = "file")
queued_wake_destroy :: proc(self: ^Queued_Wake) {
	if wake, ok := &self.wake.?; ok {
		support.weak_release(wake)
	}
	self^ = {}
}

// A new strong reference, or nil when the wake names no queue or is gone.
@(private = "file", require_results)
queued_wake_upgrade :: proc(self: ^Queued_Wake) -> ^Wake {
	wake, ok := self.wake.?
	return support.weak_upgrade(wake) if ok else nil
}

// Withdraws the queued call of the wake, for a caller that is about to take the work that the wake announces, so that
// the call doesn't wake it for work it already took: work that comes after the withdraw queues the call again. A caller
// that then fails to take the work puts the call back with `queued_wake_restore`.
@(private = "file", require_results)
queued_wake_withdraw :: proc(self: ^Queued_Wake) -> (withdrawn: bool) {
	wake := queued_wake_upgrade(self)
	if wake == nil {
		return false
	}
	defer support.arc_release(wake)
	return wake_withdraw(wake)
}

// Queues the call again that `queued_wake_withdraw` withdrew, if it did.
@(private = "file")
queued_wake_restore :: proc(self: ^Queued_Wake, withdrawn: bool) {
	if !withdrawn {
		return
	}
	if wake := queued_wake_upgrade(self); wake != nil {
		wake_notify(wake)
		support.arc_release(wake)
	}
}

// The results of one drain, which their batch handle owns.
//
// Always behind a reference: the results are plain values, whose views point
// nowhere. Crosses threads.
@(private = "file")
Frame_Batch :: struct {
	using arc:          support.Arc,
	results:            []mln_render_frame_result, // Owned.
	contents_allocator: runtime.Allocator, // the results'
}

@(private = "file")
frame_batch_destroy :: proc(self: ^Frame_Batch) {
	delete(self.results, self.contents_allocator)
}

@(private = "file")
frame_batches := Handle_Table(Frame_Batch) {
	kind = .Render_Frame_Batch,
}

// `MLN_FRAME_DEMAND_TOKEN_STILL_IMAGE`: the token of a still image's frame
// results, which a host's demand can't use.
@(private)
STILL_IMAGE_TOKEN :: max(u64)

// `MLN_FRAME_DEMAND_TOKEN_PACED`: the token of the frame results of a frame
// pacer's demands, which a host's demand can't use.
@(private)
PACED_TOKEN :: max(u64) - 1

// Attach

// A caller's checked `mln_render_attach_options`. Free one that reaches no
// `attach` with `attach_request_destroy`.
@(private)
Attach_Request :: struct {
	driver:              mln_runtime.Driver,
	frame_wake:          ^Wake, // Strong.
	redraw_wake:         ^Wake, // Strong.
	has_redraw_wake:     bool,
	driver_work_wake:    ^Wake, // Strong.
	producer_sync_kinds: mln_gfx.Sync_Kinds,
	keep_depth:          bool,
}

// Lets go of the wakes, which releases no user data unless their attach was
// accepted.
@(private)
attach_request_destroy :: proc(self: ^Attach_Request) {
	support.arc_release(self.frame_wake)
	support.arc_release(self.redraw_wake)
	support.arc_release(self.driver_work_wake)
	self^ = {}
}

// Checks a caller's attach options.
//
// `options` is null or points to a readable struct of the size it declares.
//
// The wakes are memory from `allocator`, which any thread may free to.
@(private)
render_session_attach_options :: proc(
	options: ^mln_render_attach_options,
	allocator := context.allocator,
) -> (
	request: Attach_Request,
	err: Error,
) {
	options := read_sized(options) or_return
	driver: mln_runtime.Driver
	#partial switch options.driver {
	case .CORE_WORKER:
		driver = .Core_Worker
	case .CALLER_GRAPHICS_THREAD:
		driver = .Caller_Thread
	case:
		return {}, error_invalid_argument("render driver kind is invalid")
	}
	if options.producer_sync_kinds &~ KNOWN_GPU_SYNC_KIND_FLAGS != {} {
		return {}, error_invalid_argument("producer synchronization kinds are invalid")
	}
	checked := Attach_Request {
		driver = driver,
	}
	defer attach_request_destroy(&checked)
	checked.frame_wake = support.arc_create(
		wake_make(&options.frame_wake, allocator) or_return,
		wake_destroy,
		allocator,
	)
	checked.redraw_wake = support.arc_create(
		wake_make(&options.redraw_wake, allocator) or_return,
		wake_destroy,
		allocator,
	)
	checked.has_redraw_wake = options.redraw_wake.callback != nil
	checked.driver_work_wake = support.arc_create(
		wake_make(&options.driver_work_wake, allocator) or_return,
		wake_destroy,
		allocator,
	)
	checked.producer_sync_kinds = sync_kinds(options.producer_sync_kinds)
	checked.keep_depth = options.keep_depth
	request = checked
	checked = {}
	return request, nil
}

// Fails with `.UNSUPPORTED` and `message` unless the caller asked for a core
// worker.
@(private, require_results)
attach_request_require_core_worker :: proc(self: ^Attach_Request, message: string) -> Error {
	return nil if self.driver == .Core_Worker else error_make(.Unsupported, message)
}

// Fails with `.UNSUPPORTED` and `message` unless the caller asked to drive the
// target on its own graphics thread.
@(private, require_results)
attach_request_require_caller_thread :: proc(self: ^Attach_Request, message: string) -> Error {
	return nil if self.driver == .Caller_Thread else error_make(.Unsupported, message)
}

// The frame, redraw and driver work wakes. Borrowed: valid while `self` is.
@(private = "file", require_results)
attach_request_wakes :: proc(self: ^Attach_Request) -> [3]^Wake {
	return {self.frame_wake, self.redraw_wake, self.driver_work_wake}
}

// The runtime's form of a caller's wake, a new strong reference that holds one
// to `wake`.
@(private = "file", require_results)
runtime_wake :: proc(wake: ^Wake) -> mln_runtime.Wake {
	return support.arc_closure_create(
		support.arc_clone(wake),
		proc(env: rawptr) {wake_notify((^^Wake)(env)^)},
		proc(self: ^^Wake) {support.arc_release(self^)},
	)
}

// Attaches a target to `map_`, stores its wakes on `map_`, and completes
// `reply` with the attach outcome inside the session's driver call. The
// request's references to the wakes go before the bind task posts, which
// leaves the session's as the last ones.
//
// Takes ownership of `target`, `request` and `reply` on every path.
@(private, require_results)
attach :: proc(
	map_handle: mln_map,
	map_: ^Map_Object,
	target: mln_engine.Map_Target,
	request: Attach_Request,
	reply: mln_runtime.Reply(struct {}),
) -> Error {
	request := request
	defer attach_request_destroy(&request)
	options := mln_runtime.Attach_Options {
		driver           = request.driver,
		frame_wake       = runtime_wake(request.frame_wake),
		redraw_wake      = runtime_wake(request.redraw_wake) if request.has_redraw_wake else nil,
		driver_work_wake = runtime_wake(request.driver_work_wake),
	}
	On_Claim :: struct {
		map_handle:   mln_map,
		map_:         ^Map_Object,
		// The claims, the wakes and the request are owned: the call uses them up,
		// and leaves them zero.
		claims:       [3]Wake_Claim,
		queued_wakes: [3]Queued_Wake,
		request:      ^Attach_Request,
	}
	env := On_Claim {
		map_handle = map_handle,
		map_       = map_,
		request    = &request,
	}
	// Accepted first, so that a wake that the session runs as it starts
	// reaches the caller.
	for wake, i in attach_request_wakes(&request) {
		env.claims[i] = wake_claim_shared(wake)
	}
	for wake, i in attach_request_wakes(&request) {
		env.queued_wakes[i] = queued_wake_make(wake)
	}
	on_claim :: proc(id, claim_order: u64, env: ^On_Claim) {
		map_ := env.map_
		retiring_id: Maybe(u64)
		previous: Maybe(Target_Wakes)
		if sync.guard(&map_.wakes_mutex) {
			current, attached := &map_.wakes.?
			if !attached || current.claim_order < claim_order {
				if attached {
					retiring_id = current.id
				}
				previous = map_.wakes
				map_.wakes = Target_Wakes {
					id                = id,
					claim_order       = claim_order,
					frame_wake        = env.queued_wakes[0],
					redraw_wake       = env.queued_wakes[1],
					driver_work_wake  = env.queued_wakes[2],
					driver_work_ended = support.arc_create(Target_Wakes_Driver_Work_Ended{}, map_.arc.allocator),
				}
				env.queued_wakes = {}
			} else {
				retiring_id = id
			}
		}
		if wakes, ok := &previous.?; ok {
			target_wakes_destroy(wakes)
		}
		// Preserve service access to a previous caller-driven attachment that
		// was abandoned on its servicing thread and not yet drained before
		// reattaching.
		if retiring, ok := retiring_id.?; ok {
			mark_retiring_if_servicing(env.map_handle, retiring)
		}
		for &claim in env.claims {
			wake_claim_commit(&claim)
		}
		attach_request_destroy(env.request)
	}
	sent := mln_runtime.map_attach_target_with(&map_.map_, target, options, reply, on_claim, &env)
	// What the closure didn't use up: with the queued wakes, all of it when the
	// attach failed before the claim.
	support.destroy_all(env.queued_wakes[:], queued_wake_destroy)
	support.destroy_all(env.claims[:], wake_claim_destroy)
	return error_from_error(sent)
}

// State

@(private = "file", require_results)
state :: proc(state_: mln_runtime.Render_Session_State) -> mln_render_state {
	switch state_ {
	case .Attaching:
		return .ATTACHING
	case .Attached:
		return .ATTACHED
	case .Detaching:
		return .DETACHING
	case .Detached:
		return .DETACHED
	case .Failed:
		return .FAILED
	case .Abandoned:
		return .ABANDONED
	}
	return {}
}

// The status that a session's failure reports: `.OK` for nil.
@(private = "file", require_results)
failure_status :: proc(failure: mln_style.Error) -> mln_status {
	if failure == nil {
		return .OK
	}
	return .TARGET_LOST if failure.kind == .Target_Lost else .NATIVE_ERROR
}

@(private)
mln_map_get_render_capabilities :: proc(map_: mln_map, out_capabilities: ^mln_render_capabilities) -> Error {
	require_non_null(out_capabilities, "out_capabilities") or_return
	object := map_resolve(map_) or_return
	defer support.arc_release(object)
	capabilities_, err := mln_runtime.map_render_capabilities(&object.map_)
	error_from_error(err) or_return
	flags: mln_render_capability_flags
	if capabilities_.frame_acquisition {
		flags += {.FRAME_ACQUISITION}
	}
	if capabilities_.readback {
		flags += {.READBACK}
	}
	if capabilities_.presentation {
		flags += {.PRESENTATION}
	}
	// A target whose frames don't leave it has nothing to wait on.
	producer_sync_kind := mln_gpu_sync_kind.CPU_COMPLETE
	if kind, ok := capabilities_.producer_sync_kind.?; ok {
		producer_sync_kind = sync_kind_value(kind)
	}
	export_kind := mln_gpu_export_kind.NONE
	if kind, ok := capabilities_.export_kind.?; ok {
		export_kind = export_kind_value(kind)
	}
	result := mln_render_capabilities {
		size                = size_of(mln_render_capabilities),
		driver              = .CALLER_GRAPHICS_THREAD if capabilities_.driver == .Caller_Thread else .CORE_WORKER,
		texture_ring_depth  = capabilities_.texture_ring_depth,
		flags               = flags,
		producer_sync_kind  = producer_sync_kind,
		consumer_sync_kinds = sync_flags(capabilities_.consumer_sync_kinds),
		export_kind         = export_kind,
	}
	return write_sized(out_capabilities, &result)
}

@(private)
mln_map_get_render_snapshot :: proc(map_: mln_map, out_snapshot: ^mln_render_snapshot) -> Error {
	require_non_null(out_snapshot, "out_snapshot") or_return
	object := map_resolve(map_) or_return
	defer support.arc_release(object)
	snapshot, ok, err := mln_runtime.map_render_snapshot(&object.map_)
	error_from_error(err) or_return
	result: mln_render_snapshot
	if ok {
		result = mln_render_snapshot {
			size = size_of(mln_render_snapshot),
			state = state(snapshot.state),
			extent = {
				width = snapshot.extent.size.width,
				height = snapshot.extent.size.height,
				scale_factor = snapshot.extent.scale_factor,
			},
			generation = snapshot.generation,
			frame_generation = snapshot.frame_generation,
			acquired_frame_count = snapshot.acquired_frames,
			failure_status = failure_status(snapshot.failure),
			has_target = snapshot.has_target,
		}
	} else {
		extent: mln_logical_extent
		snap, snap_err := mln_runtime.map_snapshot(&object.map_)
		defer mln_engine.map_snapshot_destroy(&snap)
		if snap_err == nil {
			extent = {
				width        = snap.view.extent.size.width,
				height       = snap.view.extent.size.height,
				scale_factor = snap.view.extent.scale_factor,
			}
		} else {
			extent.scale_factor = mln_runtime.map_scale_factor(&object.map_)
		}
		result = mln_render_snapshot {
			size           = size_of(mln_render_snapshot),
			state          = .DETACHED,
			extent         = extent,
			failure_status = .OK,
		}
	}
	return write_sized(out_snapshot, &result)
}

@(private)
mln_map_get_render_failure :: proc(
	map_: mln_map,
	out_message: ^u8,
	message_capacity: uint,
	out_message_length: ^uint,
) -> Error {
	object := map_resolve(map_) or_return
	defer support.arc_release(object)
	snapshot, ok, err := mln_runtime.map_render_snapshot(&object.map_)
	error_from_error(err) or_return
	message := snapshot.failure.message if ok && snapshot.failure != nil else ""
	return write_text(message, out_message, message_capacity, out_message_length, "out_message", "out_message_length")
}

// Frames

@(private)
mln_map_demand_frame :: proc(map_: mln_map, demand: ^mln_frame_demand) -> Error {
	demand := read_sized(demand) or_return
	flags := check_fields(demand.flags, KNOWN_FRAME_DEMAND_FLAGS, "mln_frame_demand.flags") or_return
	mode: mln_engine.Demand_Mode
	force, wait := .FORCE in flags, .WAIT_FOR_UPDATE in flags
	switch {
	case !force && !wait:
		mode = .If_Changed
	case force && !wait:
		mode = .Force
	case !force && wait:
		mode = .Wait_For_Update
	case:
		return error_invalid_argument("a frame demand that waits for a map update cannot force")
	}
	switch demand.token {
	case STILL_IMAGE_TOKEN:
		return error_invalid_argument("the token is reserved for still images")
	case PACED_TOKEN:
		return error_invalid_argument("the token is reserved for paced frames")
	}
	object := map_resolve(map_) or_return
	defer support.arc_release(object)
	wakes := map_object_wakes(object) or_return
	defer target_wakes_destroy(&wakes)
	withdrawn := queued_wake_withdraw(&wakes.redraw_wake)
	err := mln_runtime.map_demand_frame(&object.map_, mln_engine.Frame_Demand{mode = mode, token = demand.token})
	if err != nil {
		queued_wake_restore(&wakes.redraw_wake, withdrawn)
	}
	return error_from_error(err)
}

@(private)
mln_map_set_frame_pacing :: proc(map_: mln_map, options: ^mln_frame_pacing_options) -> Error {
	object := map_resolve(map_) or_return
	defer support.arc_release(object)
	pacer: ^mln_engine.Frame_Pacer
	if options != nil {
		options := read_sized(options) or_return
		pacer = frame_pacer(&options) or_return
	}
	return error_from_error(mln_runtime.map_set_frame_pacer(&object.map_, pacer))
}

// A pacer of the display that `options` names, at its frame rate limit: a new
// strong reference.
//
// The header's contract makes `options.view` an NSView or a UIView.
@(private = "file")
frame_pacer :: proc(options: ^mln_frame_pacing_options) -> (pacer: ^mln_engine.Frame_Pacer, err: Error) {
	fields := check_fields(
		options.fields,
		KNOWN_FRAME_PACING_OPTION_FIELDS,
		"mln_frame_pacing_options.fields",
	) or_return
	limit: Maybe(mln_engine.Limit)
	if .MAXIMUM_FRAMES_PER_SECOND in fields {
		limit = mln_engine.limit_make(options.maximum_frames_per_second)
		if limit == nil {
			return nil, error_invalid_argument(
				"mln_frame_pacing_options.maximum_frames_per_second must be greater than zero",
			)
		}
	}
	pacer_err: mln_style.Error
	// Asked apart from the view, as a `Maybe(rawptr)` of a null one is nil.
	if .VIEW not_in fields {
		pacer, pacer_err = mln_engine.frame_pacer_create(limit)
		return pacer, error_from_error(pacer_err)
	}
	if options.view == nil {
		return nil, error_invalid_argument("mln_frame_pacing_options.view must not be null")
	}
	when ODIN_OS == .Darwin {
		pacer, pacer_err = mln_engine.frame_pacer_for_view(options.view, limit)
		return pacer, error_from_error(pacer_err)
	} else {
		return nil, error_make(.Unsupported, "mln_frame_pacing_options.view needs macOS, iOS or tvOS")
	}
}

@(private = "file", require_results)
disposition :: proc(disposition_: mln_engine.Frame_Disposition) -> mln_render_result {
	switch disposition_ {
	case .Rendered:
		return .RENDERED
	case .No_Update:
		return .NO_UPDATE
	case .Target_Not_Ready:
		return .TARGET_NOT_READY
	case .Superseded:
		return .SUPERSEDED
	case .Failed:
		return .FAILED
	}
	return {}
}

// The `mln_render_frame_result.token` of a demand of `origin`.
@(private = "file", require_results)
demand_token :: proc(origin: mln_engine.Demand_Origin) -> u64 {
	switch origin_ in origin {
	case u64:
		return origin_
	case mln_engine.Demand_Origin_Paced:
		return PACED_TOKEN
	case mln_engine.Demand_Origin_Still_Image:
		return STILL_IMAGE_TOKEN
	}
	return 0
}

@(private, require_results)
frame_result :: proc(result: ^mln_engine.Frame_Result) -> mln_render_frame_result {
	// Zeros are a view of no size, and a transform, as a result that rendered
	// nothing has.
	view_: mln_map_view
	if view, ok := &result.view.?; ok {
		view_ = from_map_view(view)
	}
	transform_: mln_frame_transform
	if transform, ok := &result.transform.?; ok {
		transform_ = frame_transform(transform)
	}
	return {
		size = size_of(mln_render_frame_result),
		disposition = disposition(result.disposition),
		token = demand_token(result.origin),
		map_update_generation = result.map_update_generation,
		generation = result.generation,
		frame_generation = result.frame_generation,
		needs_repaint = result.needs_repaint,
		view = view_,
		mode = render_mode(result.mode),
		frame_transform = transform_,
	}
}

// The `mln_frame_transform` of where a frame drew the map, which frame
// results and custom layers report.
@(private, require_results)
frame_transform :: proc(transform: ^mln_engine.Frame_Transform) -> mln_frame_transform {
	column :: proc(transform: ^mln_engine.Frame_Transform, index: int) -> mln_vec4 {
		m := &transform.matrix_
		return {x = m[0, index], y = m[1, index], z = m[2, index], w = m[3, index]}
	}
	return {
		matrix_ = {
			x = column(transform, 0),
			y = column(transform, 1),
			z = column(transform, 2),
			w = column(transform, 3),
		},
		clip_depth_range = .ZERO_TO_ONE if transform.clip_depth_range == .Zero_To_One else .NEGATIVE_ONE_TO_ONE,
		near_distance = transform.near_distance,
		far_distance = transform.far_distance,
		far_depth = transform.far_depth,
		globe = transform.globe,
	}
}

@(private)
mln_map_drain_frame_results :: proc(
	map_: mln_map,
	out_batch: ^mln_render_frame_batch,
	out_view: ^mln_render_frame_batch_view,
) -> Error {
	require_non_null(out_view, "out_view") or_return
	out_handle(out_batch, "out_batch") or_return
	object := map_resolve(map_) or_return
	defer support.arc_release(object)
	batch_view := mln_render_frame_batch_view {
		size        = size_of(mln_render_frame_batch_view),
		result_size = size_of(mln_render_frame_result),
	}
	// A view too small fails before the drain takes the results.
	write_sized(out_view, &batch_view) or_return
	wakes: Target_Wakes
	defer target_wakes_destroy(&wakes)
	if sync.guard(&object.wakes_mutex) {
		current, attached := &object.wakes.?
		if !attached {
			return nil
		}
		wakes = target_wakes_clone(current)
	}
	withdrawn := queued_wake_withdraw(&wakes.frame_wake)
	results, drain_err := mln_runtime.map_drain_frame_results(&object.map_)
	if drain_err != nil {
		queued_wake_restore(&wakes.frame_wake, withdrawn)
		return error_from_error(drain_err)
	}
	defer {
		support.destroy_list(&results, mln_engine.frame_result_destroy)
	}
	if len(results) == 0 {
		return nil
	}
	c_results := make([]mln_render_frame_result, len(results))
	for &result, i in results {
		c_results[i] = frame_result(&result)
	}
	batch := support.arc_create(
		Frame_Batch{results = c_results, contents_allocator = context.allocator},
		frame_batch_destroy,
	)
	batch_view.results = raw_data(c_results)
	batch_view.result_count = uint(len(c_results))
	handle := handle_table_insert(&frame_batches, batch) or_return
	out_batch^ = mln_render_frame_batch(handle)
	return write_sized(out_view, &batch_view)
}

// Disposes of `batch`, as `mln_handle_dispose()` does.
@(private, require_results)
dispose_batch :: proc(batch: mln_render_frame_batch) -> Error {
	retired := handle_table_retire(&frame_batches, u64(batch)) or_return
	support.arc_release(retired)
	return nil
}

// Work

@(private)
mln_map_release_target :: proc(map_: mln_map, completion: ^mln_completion) -> Error {
	object, reply := query_begin(
		Maybe(mln_gfx.Gpu_Sync),
		map_,
		completion,
		proc(sync_: Maybe(mln_gfx.Gpu_Sync)) -> Completion_Value {
			value: Maybe(mln_gpu_sync)
			if held, ok := sync_.?; ok {
				value = c_sync(held)
			}
			return maybe_completion_value(value)
		},
	) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_release_target(&object.map_, reply))
}

@(private)
mln_map_render_barrier :: proc(map_: mln_map, completion: ^mln_completion) -> Error {
	object, reply := query_begin(struct {}, map_, completion, no_value) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_render_barrier(&object.map_, reply))
}

@(private)
mln_map_reduce_memory_use :: proc(map_: mln_map, completion: ^mln_completion) -> Error {
	object, reply := query_begin(struct {}, map_, completion, no_value) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_reduce_memory_use(&object.map_, reply))
}

@(private)
mln_map_clear_data :: proc(map_: mln_map, completion: ^mln_completion) -> Error {
	object, reply := query_begin(struct {}, map_, completion, no_value) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_clear_data(&object.map_, reply))
}

// Driver work

// The driver work of the caller-driven attachments that this thread
// services, from its first service of each until the work finishes.
@(private = "file", thread_local)
thread_drivers: Drivers

// Whether `drivers_destroy` is registered to run as this thread ends.
@(private = "file", thread_local)
drivers_registered: bool

// The calling thread's `Drivers`. The first use on a thread registers
// `drivers_destroy` with `support.thread_destructor_register`.
@(private = "file")
drivers :: proc() -> ^Drivers {
	if !drivers_registered {
		drivers_registered = true
		support.thread_destructor_register({
			run = proc(_: rawptr) {
				drivers_destroy(&thread_drivers)
				drivers_registered = false
			},
		})
	}
	return &thread_drivers
}

// A thread's driver work by attachment ID, which stays on the thread: the
// renderers and graphics objects live there. A thread that ends with work it
// didn't finish leaks it, with the graphics objects, since freeing them needs
// the thread's other locals, which may be gone by then.
//
// Owned, from `support.heap_allocator()`: made by the thread's first insert.
@(private = "file")
Drivers :: distinct map[u64]Driving

// Lets go of each attachment's wake, but leaks its work, then frees the map.
@(private = "file")
drivers_destroy :: proc(self: ^Drivers) {
	for _, &driving in self {
		// Leaks the reference, and the work.
		driving.work = nil
		driving_destroy(&driving)
	}
	delete(self^)
	self^ = {}
}

// A copy of the attachment's driver work on this thread, which the caller frees
// with `driving_destroy`.
@(private = "file", require_results)
drivers_get :: proc(self: ^Drivers, attachment_id: u64) -> (driving: Driving, ok: bool) {
	held := (&self[attachment_id]) or_return
	return driving_clone(held), true
}

// Takes ownership of `driving`.
@(private = "file")
drivers_insert :: proc(self: ^Drivers, attachment_id: u64, driving: Driving) {
	if self^ == nil {
		self^ = make(Drivers, support.heap_allocator())
	}
	if previous, held := &self[attachment_id]; held {
		old := previous^
		previous^ = driving
		driving_destroy(&old)
		return
	}
	self[attachment_id] = driving
}

// Takes the attachment's driver work out of the map, then destroys it.
@(private = "file")
drivers_remove :: proc(self: ^Drivers, attachment_id: u64) {
	_, removed := delete_key(self, attachment_id)
	driving_destroy(&removed)
}

// An attachment's driver work on this thread, and the wake that its services
// answer.
@(private = "file")
Driving :: struct {
	work: ^Shared_Driver_Work, // Strong.
	wake: Queued_Wake, // Owned.
}

// Always behind a reference: the work must not move while a service of it runs,
// and a service may run the host's callbacks, which may service it again.
@(private = "file")
Shared_Driver_Work :: struct {
	using arc:   support.Arc,
	driver_work: mln_runtime.Driver_Work, // Owned.
}

@(private = "file")
shared_driver_work_destroy :: proc(self: ^Shared_Driver_Work) {
	mln_runtime.driver_work_destroy(&self.driver_work)
}

// Shares the work. Free it with `driving_destroy`.
@(private = "file", require_results)
driving_clone :: proc(self: ^Driving) -> Driving {
	return {work = support.arc_clone(self.work), wake = queued_wake_clone(&self.wake)}
}

@(private = "file")
driving_destroy :: proc(self: ^Driving) {
	support.arc_release(self.work)
	queued_wake_destroy(&self.wake)
	self^ = {}
}

// The thread that services each caller-driven attachment, from its first
// service until its driver work finishes, which outlasts a release of the
// map handle.
@(private = "file")
servicing_threads: struct {
	mutex:     sync.Mutex,
	// Each attachment ID's `platform.thread_current_id()`. Owned, from the process
	// allocator: made by the first insert.
	servicing: map[u64]int, // guarded by mutex
}

// Whether a thread services `attachment_id`.
@(private = "file", require_results)
is_servicing :: proc(attachment_id: u64) -> bool {
	servicing := &servicing_threads
	sync.guard(&servicing.mutex)
	return attachment_id in servicing.servicing
}

// Forgets which thread services `attachment_id`, whose driver work finished.
@(private = "file")
end_servicing :: proc(attachment_id: u64) {
	servicing := &servicing_threads
	sync.guard(&servicing.mutex)
	delete_key(&servicing.servicing, attachment_id)
}

// Fails unless this thread, or none yet, services `attachment_id`.
@(private = "file", require_results)
check_servicing :: proc(attachment_id: u64) -> Error {
	servicing := &servicing_threads
	sync.guard(&servicing.mutex)
	return check_servicing_thread(&servicing.servicing, attachment_id)
}

// Caller-driven attachments whose teardown is still being serviced after
// `mln_map_release()`, `mln_handle_dispose()`, or an abandon followed by
// reattaching a replacement target.
@(private = "file")
retiring_maps: struct {
	mutex:         sync.Mutex,
	// Owned, lists included, from the process allocator: made by the first
	// insert.
	retiring_maps: map[mln_map][dynamic]u64, // guarded by mutex
}

@(private)
mark_retiring :: proc(map_: mln_map, attachment_id: u64) {
	retiring := &retiring_maps
	sync.guard(&retiring.mutex)
	allocator := support.process_allocator()
	if retiring.retiring_maps == nil {
		retiring.retiring_maps = make(map[mln_map][dynamic]u64, allocator)
	}
	if map_ not_in retiring.retiring_maps {
		retiring.retiring_maps[map_] = make([dynamic]u64, allocator)
	}
	ids := &retiring.retiring_maps[map_]
	if !slice.contains(ids[:], attachment_id) {
		append(ids, attachment_id)
	}
}

@(private)
mark_retiring_if_servicing :: proc(map_: mln_map, attachment_id: u64) {
	if is_servicing(attachment_id) {
		mark_retiring(map_, attachment_id)
	}
}

@(private)
clear_retiring :: proc(map_: mln_map, attachment_id: u64) {
	// Keep the retired entry serviceable while `Driver_Work` is still active on
	// its servicing thread (for example, when an open `Frame_View` waits for one
	// more service after map removal); `render_session_service` removes both
	// entries once the driver work is `finished`.
	if is_servicing(attachment_id) {
		return
	}
	retiring := &retiring_maps
	sync.guard(&retiring.mutex)
	ids, ok := &retiring.retiring_maps[map_]
	if !ok {
		return
	}
	// An ID is in the list once.
	if at, found := slice.linear_search(ids[:], attachment_id); found {
		ordered_remove(ids, at)
	}
	if len(ids) == 0 {
		_, removed := delete_key(&retiring.retiring_maps, map_)
		delete(removed)
	}
}

// The attachments of `map_` that are still being serviced: a copy in temp memory.
@(private = "file", require_results)
retiring_ids :: proc(map_: mln_map) -> []u64 {
	retiring := &retiring_maps
	sync.guard(&retiring.mutex)
	return slice.clone(retiring.retiring_maps[map_][:], context.temp_allocator)
}

// A service of `driving`, which answers its wake.
//
// The service may run the host's callbacks, which may service maps on this
// thread: `driving` is the caller's copy, not the one in `drivers`.
@(private = "file")
driving_service :: proc(driving: ^Driving) -> (outcome: mln_runtime.Service_Outcome, err: Error) {
	withdrawn := queued_wake_withdraw(&driving.wake)
	serviced, service_err := mln_runtime.driver_work_service(&driving.work.driver_work)
	if service_err != nil {
		queued_wake_restore(&driving.wake, withdrawn)
	}
	return serviced, error_from_error(service_err)
}

// Services any retiring attachments for `map_` owned by this thread, skipping
// `skip` when the caller will service that attachment itself.
@(private = "file")
service_retiring_on_this_thread :: proc(map_: mln_map, skip: Maybe(u64)) {
	for id in retiring_ids(map_) {
		if skip == id {
			continue
		}
		driving := drivers_get(drivers(), id) or_continue
		defer driving_destroy(&driving)
		_, _ = driving_service(&driving)
		if driving.work.driver_work.finished {
			drivers_remove(drivers(), id)
			end_servicing(id)
			clear_retiring(map_, id)
		}
	}
}

// Fails unless `attachment_id`'s driver work is this thread's, or no thread's
// yet. `servicing` is what `servicing_threads` guards, whose lock the caller holds.
@(private = "file", require_results)
check_servicing_thread :: proc(servicing: ^map[u64]int, attachment_id: u64) -> Error {
	if owner, ok := servicing[attachment_id]; ok && owner != platform.thread_current_id() {
		return error_wrong_thread("render driver work belongs to the thread that first serviced it")
	}
	return nil
}

// The state of the map's render target; `ok` is false if it can't be read or no
// target has been attached.
@(private = "file", require_results)
render_session_state :: proc(map_obj: ^Map_Object) -> (state: mln_runtime.Render_Session_State, ok: bool) {
	snapshot, attached, err := mln_runtime.map_render_snapshot(&map_obj.map_)
	if err != nil || !attached {
		return
	}
	return snapshot.state, true
}

// Takes `map_obj`'s driver work for this thread, at its first service, or none
// (`ok` is false) once the work finished. The caller frees `driving` with
// `driving_destroy`.
@(private = "file")
take_driver_work :: proc(map_obj: ^Map_Object, wakes: ^Target_Wakes) -> (driving: Driving, ok: bool, err: Error) {
	attachment_id := wakes.id
	check_servicing(attachment_id) or_return
	capabilities_, capabilities_err := mln_runtime.map_render_capabilities(&map_obj.map_)
	error_from_error(capabilities_err) or_return
	if capabilities_.driver == .Core_Worker {
		return {}, false, error_invalid_state("render target is driven by its own core worker")
	}
	servicing := &servicing_threads
	if sync.guard(&servicing.mutex) {
		// Another thread may have taken it meanwhile.
		check_servicing_thread(&servicing.servicing, attachment_id) or_return
		if sync.atomic_load_explicit(&wakes.driver_work_ended.driver_work_ended, .Acquire) {
			return {}, false, nil
		}
		work, take_err := mln_runtime.map_take_driver_work(&map_obj.map_)
		if take_err != nil {
			session_state, attached := render_session_state(map_obj)
			if attached && (session_state == .Detached || session_state == .Abandoned) {
				sync.atomic_store_explicit(&wakes.driver_work_ended.driver_work_ended, true, .Release)
				return {}, false, nil
			}
			return {}, false, error_from_error(take_err)
		}
		driving = Driving {
			work = support.arc_create(
				Shared_Driver_Work{driver_work = work},
				shared_driver_work_destroy,
				support.heap_allocator(),
			),
			wake = queued_wake_clone(&wakes.driver_work_wake),
		}
		if servicing.servicing == nil {
			servicing.servicing = make(map[u64]int, support.process_allocator())
		}
		servicing.servicing[attachment_id] = platform.thread_current_id()
	}
	drivers_insert(drivers(), attachment_id, driving_clone(&driving))
	return driving, true, nil
}

// The first service on a thread takes the attachment's driver work, and the
// thread keeps it until it finishes, through a release of the map handle.
@(private)
mln_map_service_driver_work :: proc(map_: mln_map) -> Error {
	switch render_session_service(map_) or_return {
	case .Ran:
	case .Ended:
		return ended_service(map_)
	}
	return nil
}

@(private = "file")
render_session_service :: proc(map_: mln_map) -> (outcome: mln_runtime.Service_Outcome, err: Error) {
	STALE :: "mln_map handle is stale; the object it named has been released"
	attachment_id: u64
	object := find(map_) or_return
	defer support.arc_release(object)
	wakes: Target_Wakes
	defer target_wakes_destroy(&wakes)
	if object != nil {
		wakes = map_object_wakes(object) or_return
		service_retiring_on_this_thread(map_, wakes.id)
		attachment_id = wakes.id
	} else {
		ids := retiring_ids(map_)
		if len(ids) == 0 {
			resolved, resolve_err := map_resolve(map_)
			support.arc_release(resolved)
			return {}, resolve_err if resolve_err != nil else error_invalid_state(STALE)
		}
		attachment_id = ids[0]
		for id in ids {
			if id in drivers() {
				attachment_id = id
				break
			}
		}
		service_retiring_on_this_thread(map_, attachment_id)
	}
	driving, held := drivers_get(drivers(), attachment_id)
	defer driving_destroy(&driving)
	if !held {
		check_servicing(attachment_id) or_return
		if object == nil {
			return {}, error_invalid_state(STALE)
		}
		taken: bool
		driving, taken = take_driver_work(object, &wakes) or_return
		if !taken {
			return .Ended, nil
		}
	}
	outcome, err = driving_service(&driving)
	if driving.work.driver_work.finished {
		if object != nil {
			sync.atomic_store_explicit(&wakes.driver_work_ended.driver_work_ended, true, .Release)
		}
		drivers_remove(drivers(), attachment_id)
		end_servicing(attachment_id)
		clear_retiring(map_, attachment_id)
	}
	return outcome, err
}

// What a service of `map_` reports once its driver work ended: nothing to do
// for a detached target, and a lost target for an abandoned one.
@(private = "file", require_results)
ended_service :: proc(map_: mln_map) -> Error {
	object := map_resolve(map_) or_return
	defer support.arc_release(object)
	session_state, attached := render_session_state(object)
	if attached && session_state == .Detached {
		return nil
	}
	if attached && session_state == .Abandoned {
		return error_make(.Target_Lost, "the render target was abandoned")
	}
	return error_invalid_state("the render target ended")
}

// Lifecycle

@(private)
mln_map_detach_target :: proc(map_: mln_map, completion: ^mln_completion) -> Error {
	object := map_resolve(map_) or_return
	defer support.arc_release(object)
	pending := pending_completion_make(completion) or_return
	return error_from_error(mln_runtime.map_detach_target(&object.map_, command_reply(pending)))
}

// Without `keep_graphics`, a target keeps its graphics objects only when it is
// driven by the caller's thread and abandoned on another.
@(private)
mln_map_abandon_target :: proc(map_: mln_map, keep_graphics: bool, out_result: ^mln_render_abandon_result) -> Error {
	require_non_null(out_result, "out_result") or_return
	// Checked before the abandon, which can't be undone.
	result := abandon_result(0)
	write_sized(out_result, &result) or_return
	object := map_resolve(map_) or_return
	defer support.arc_release(object)
	kept: u32
	abandon_err: mln_style.Error
	if keep_graphics {
		kept, abandon_err = mln_runtime.map_abandon_target_keeping_graphics(&object.map_)
	} else {
		kept, abandon_err = mln_runtime.map_abandon_target(&object.map_)
	}
	error_from_error(abandon_err) or_return
	result = abandon_result(kept)
	return write_sized(out_result, &result)
}

// What an abandon reports when it kept `kept` graphics objects until the
// process exits.
@(private, require_results)
abandon_result :: proc(kept: u32) -> mln_render_abandon_result {
	return {
		size = size_of(mln_render_abandon_result),
		disposition = .CLEAN if kept == 0 else .QUARANTINED,
		quarantined_resource_count = kept,
	}
}
