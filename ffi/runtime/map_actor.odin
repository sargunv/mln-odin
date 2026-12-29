package mln_ffi_runtime

import "base:runtime"
import "core:sync"
import "core:time"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// Runtime-thread map actor state, command execution, style loading, and
// flushing.

@(private)
Style_Load :: union #no_nil {
	Style_Load_Url,
	Style_Load_Json,
}

@(private)
Style_Load_Url :: distinct string // Owned.

@(private)
Style_Load_Json :: distinct string // Owned.

// The text came from `allocator`.
@(private)
style_load_destroy :: proc(self: ^Style_Load, allocator := context.allocator) {
	switch text in self {
	case Style_Load_Url:
		delete(string(text), allocator)
	case Style_Load_Json:
		delete(string(text), allocator)
	}
	self^ = {}
}

// A style load that hasn't completed.
@(private)
Pending_Style :: struct {
	resolver:  Resolver(Applied), // Owned.
	// Whether the caller passed the style document, which then is the
	// argument that fails to parse.
	from_json: bool,
}

// Cancels the resolver.
@(private)
pending_style_destroy :: proc(self: ^Pending_Style) {
	resolver_destroy(&self.resolver)
	self^ = {}
}

// The render target slot owned by `Map_Shared`.
@(private)
Target_Slot :: struct {
	session: ^Session_Shared, // Strong.
	// True from `map_shared_claim_and_bind_session` until
	// `map_shared_release_target_claim`.
	claimed: bool,
	// Deferred map removal waiting for the target to finish tearing down.
	removal: Maybe(Resolver(struct {})), // Owned.
}

// Releases the session, then cancels the removal.
@(private)
target_slot_destroy :: proc(self: ^Target_Slot) {
	support.arc_release(self.session)
	if removal, ok := &self.removal.?; ok {
		resolver_destroy(removal)
	}
	self^ = {}
}

// Forgets the session `id` on the runtime's thread, unless the map has
// bound another since, and releases GPU-backed dynamic frames that belonged
// to the outgoing session's device.
@(private)
unbind :: proc(core: ^Runtime_Core, map_id: Map_Id, id: Session_Id) {
	entry, ok := mln_style.sorted_map_get(&core.maps, map_id)
	if !ok {
		return
	}
	link, bound := &entry.session.?
	if !bound || link.id != id {
		return
	}
	session_link_destroy(link)
	entry.session = nil
	mln_engine.map_clear_gpu_image_frames(&entry.map_)
}

// Releases GPU-backed dynamic frames held by `map_id` while `id` is still its
// bound session (e.g. after device or target loss before detach).
@(private)
clear_gpu_frames :: proc(core: ^Runtime_Core, map_id: Map_Id, id: Session_Id) {
	entry, ok := mln_style.sorted_map_get(&core.maps, map_id)
	if !ok {
		return
	}
	if link, bound := &entry.session.?; bound && link.id == id {
		mln_engine.map_clear_gpu_image_frames(&entry.map_)
	}
}

// The render session bound to a map, as the runtime's thread knows it.
// `awaited` is the session's first command that its demands wait for.
@(private)
Session_Link :: struct {
	id:      Session_Id,
	queue:   Session_Queue, // Owned.
	awaited: ^Session_Shared_Awaited_Command, // Strong.
}

@(private)
session_link_destroy :: proc(self: ^Session_Link) {
	session_queue_destroy(&self.queue)
	support.arc_release(self.awaited)
	self^ = {}
}

// A still-image completion reports resource errors as render failures. Borrows
// `error`, which it returns or makes another of in temp memory.
@(private, require_results)
still_image_error :: proc(error: mln_style.Error) -> mln_style.Error {
	if error.kind == .Invalid_State {
		return error
	}
	return mln_style.error_failed(error.message)
}

// When the repaint is due, and its name in the runtime's queue.
@(private)
Scheduled_Repaint :: struct {
	due:  time.Tick,
	task: mln_engine.Timed_Task,
}

// A map on the runtime's thread. Free it with `map_entry_destroy`.
@(private)
Map_Entry :: struct {
	map_:            mln_engine.Map `debug:"map"`, // Owned.
	published:       ^Published, // Strong.
	mask:            Event_Mask,
	// The sequence number of the last command that ran.
	applied:         u64,
	// The last command and frame sample that ran while a burst held the
	// map's updates back, which the session learns of once they show.
	held_applied:    Maybe(u64),
	held_sampled:    Maybe(u64),
	// The style load in progress.
	pending_style:   Maybe(Pending_Style), // Owned.
	pending_still:   Maybe(Resolver(struct {})), // Owned.
	// The render session that draws the map.
	session:         Maybe(Session_Link), // Owned.
	// Set while the map has reported something that no flush has taken.
	flush_pending:   ^Flush_Flag, // Strong.
	// The camera commands whose change hasn't ended.
	camera_commands: map[mln_engine.Camera_Command_Id]Resolver(mln_engine.Transition_End), // Owned.
	// The GeoJSON data that commands set and that is still being built.
	geojson_updates: mln_builtins.Coalesced_Geo_Json(Resolver(Applied)), // Owned.
	// The repaint posted for when the map changes next on its own
	// (`mln_engine.Map.repaint_at`).
	repaint:         Maybe(Scheduled_Repaint),
}

// Cancels the completions that wait.
@(private)
map_entry_destroy :: proc(self: ^Map_Entry) {
	mln_engine.map_destroy(&self.map_)
	support.arc_release(self.published)
	if pending, ok := &self.pending_style.?; ok {
		pending_style_destroy(pending)
	}
	if resolver, ok := &self.pending_still.?; ok {
		resolver_destroy(resolver)
	}
	if link, ok := &self.session.?; ok {
		session_link_destroy(link)
	}
	support.arc_release(self.flush_pending)
	for _, &resolver in self.camera_commands {
		resolver_destroy(&resolver)
	}
	delete(self.camera_commands)
	mln_builtins.coalesced_geo_json_destroy(&self.geojson_updates)
	self^ = {}
}

// Ends a turn that the driver and map shared, which began with a
// `flush_flag_set` of `flush_pending`: that holds the reports wake while the
// driver is serviced, and this rearms it, then returns whether the map has
// reports to flush, so a concurrent push either gets flushed now or schedules
// its own flush.
@(private, require_results)
map_entry_collect_reports :: proc(self: ^Map_Entry) -> bool {
	flush_flag_clear(self.flush_pending)
	return mln_engine.map_has_reports(&self.map_)
}

@(private, require_results)
map_entry_applied :: proc(self: ^Map_Entry) -> Applied {
	return {
		sequence = self.applied,
		generation = self.map_.generation,
		render_update_generation = mln_engine.map_pending_update_generation(&self.map_),
	}
}

// The result of a command that only changes the map: what is applied now.
@(private)
applied_result :: proc(_: struct{}, entry: ^Map_Entry) -> Applied {
	return map_entry_applied(entry)
}

@(private = "file", require_results)
map_entry_clock_is_held :: proc(self: ^Map_Entry) -> bool {
	clock := mln_engine.map_frame_clock(&self.map_)
	defer mln_engine.transform_frame_clock_destroy(&clock)
	_, held := mln_engine.transform_frame_clock_held(&clock)
	return held
}

// Whether a map reported something that no flush has taken: what its
// reports waker sets. Reports that come before the flush they posted runs
// share it.
//
// Always behind a reference, which `support.arc_clone` and
// `support.arc_release` count. Crosses threads.
@(private)
Flush_Flag :: struct {
	using arc: support.Arc,
	is_set:    bool, // atomic
}

// A clear flag, a new strong reference in memory from `allocator`.
@(private, require_results)
flush_flag_create :: proc(allocator := context.allocator) -> ^Flush_Flag {
	return support.arc_create(Flush_Flag{}, allocator)
}

// The map `id`'s reports waker: it sets the flag, and posts a flush to
// `queue` when the flag was clear. The posted flush does nothing once
// another flush took the reports.
//
// A strong reference that `mln_engine.map_set_waker` takes over, in memory from
// `allocator`. It holds `queue` weakly.
@(private, require_results)
flush_flag_waker :: proc(
	self: ^Flush_Flag,
	queue_: ^Core_Queue,
	id: Map_Id,
	allocator := context.allocator,
) -> ^mln_engine.Event_Queue_Waker {
	Env :: struct {
		flag:      ^Flush_Flag, // Strong.
		queue:     mln_engine.Weak_Queue(Core_State), // Owned.
		id:        Map_Id,
		allocator: runtime.Allocator,
	}
	Captures :: struct {
		flag: ^Flush_Flag, // Strong.
		id:   Map_Id,
	}
	env := Env{support.arc_clone(self), mln_engine.queue_downgrade(queue_), id, allocator}
	return support.arc_closure_create(env, proc(env: rawptr) {
			env := (^Env)(env)
			if sync.atomic_exchange_explicit(&env.flag.is_set, true, .Seq_Cst) {
				return
			}
			queue_, ok := mln_engine.weak_queue_upgrade(&env.queue)
			if !ok {
				return
			}
			defer mln_engine.queue_destroy(&queue_)
			captures := Captures{support.arc_clone(env.flag), env.id}
			post(&queue_, support.task_make(captures, proc(c_: ^Captures, task: Run_Task) {
						if flush_flag_is_set(c_.flag) {
							flush(task.core, c_.id, task.outbox)
						}
					}, proc(c_: ^Captures) {
						support.arc_release(c_.flag)
					}, env.allocator))
		}, proc(env: ^Env) {
			support.arc_release(env.flag)
			mln_engine.weak_queue_destroy(&env.queue)
		}, allocator)
}

@(private, require_results)
flush_flag_is_set :: proc(self: ^Flush_Flag) -> bool {
	return sync.atomic_load_explicit(&self.is_set, .Seq_Cst)
}

@(private)
flush_flag_set :: proc(self: ^Flush_Flag) {
	sync.atomic_store_explicit(&self.is_set, true, .Seq_Cst)
}

@(private)
flush_flag_clear :: proc(self: ^Flush_Flag) {
	sync.atomic_store_explicit(&self.is_set, false, .Seq_Cst)
}

// Builds the map `id` on the runtime's thread.
//
// Borrows `options`. Takes ownership of `published`, a strong reference, and of
// `resolver`.
@(private)
create :: proc(
	core: ^Runtime_Core,
	id: Map_Id,
	options: ^Map_Options,
	published: ^Published,
	resolver: Resolver(Applied),
	outbox: ^Outbox,
) {
	map_, err := mln_engine.context_create_map(
		&core.context_,
		mln_engine.map_options_clone(&options.map_, core.allocator),
		core.allocator,
	)
	if err != nil {
		support.arc_release(published)
		outbox_resolve(outbox, resolver, {}, err)
		return
	}
	Handles :: struct {
		map_:      ^mln_engine.Map, // Borrowed: valid for the calls.
		published: ^Published, // Borrowed: valid for the calls.
	}
	handles := Handles{&map_, published}
	sync.once_do(&published.updates_once, proc(data: rawptr) {
			handles := (^Handles)(data)
			handles.published.updates = mln_engine.map_update_reader(handles.map_)
		}, &handles)
	sync.once_do(&published.frame_clock_once, proc(data: rawptr) {
			handles := (^Handles)(data)
			handles.published.frame_clock = mln_engine.map_frame_clock(handles.map_)
		}, &handles)
	flush_pending := flush_flag_create(core.allocator)
	mln_engine.map_set_waker(&map_, flush_flag_waker(flush_pending, &core.queue, id, core.allocator))
	sync.atomic_store_explicit(&published.applied, 1, .Seq_Cst)
	replaced, was_there := mln_style.sorted_map_insert(
		&core.maps,
		id,
		Map_Entry {
			map_ = map_,
			published = published,
			mask = options.event_mask,
			applied = 1,
			flush_pending = flush_pending,
			camera_commands = make(
				map[mln_engine.Camera_Command_Id]Resolver(mln_engine.Transition_End),
				core.allocator,
			),
			geojson_updates = mln_builtins.coalesced_geo_json_default(
				Resolver(Applied),
				proc(callback: ^Resolver(Applied)) {
					resolver_destroy(callback)
				},
				core.allocator,
			),
		},
	)
	if was_there {
		map_entry_destroy(&replaced)
	}
	flush_map(core, id, resolver, outbox)
}

// Runs a command on the map `id`, which must be there: handles what came before
// it, applies it, publishes the map's state, sends its events, and runs
// `after`. Then it tells the map's render session that the command ran, so
// `after` can send the session what the session must see first. While a burst
// holds the map's updates back, it tells the session once they show, so that no
// frame that waits for the command draws the update before it.
//
// `apply` and `after` get `data`. Each runs at most once, `after` only after
// `apply`: the caller destroys what one that didn't run would have used up.
@(private)
apply_command :: proc {
	apply_command_only,
	apply_command_then,
}

@(private)
apply_command_only :: proc(
	core: ^Runtime_Core,
	id: Map_Id,
	sequence: u64,
	outbox: ^Outbox,
	apply: proc(entry: ^Map_Entry, outbox: ^Outbox, data: ^$D),
	data: ^D,
) {
	apply_command_raw(
		core,
		id,
		sequence,
		outbox,
		(proc(entry: ^Map_Entry, outbox: ^Outbox, data: rawptr))(apply),
		nil,
		data,
	)
}

@(private)
apply_command_then :: proc(
	core: ^Runtime_Core,
	id: Map_Id,
	sequence: u64,
	outbox: ^Outbox,
	apply: proc(entry: ^Map_Entry, outbox: ^Outbox, data: ^$D),
	after: proc(entry: ^Map_Entry, applied: Applied, outbox: ^Outbox, data: ^D),
	data: ^D,
) {
	apply_command_raw(
		core,
		id,
		sequence,
		outbox,
		(proc(entry: ^Map_Entry, outbox: ^Outbox, data: rawptr))(apply),
		(proc(entry: ^Map_Entry, applied: Applied, outbox: ^Outbox, data: rawptr))(after),
		data,
	)
}

// `after` may be nil.
@(private = "file")
apply_command_raw :: proc(
	core: ^Runtime_Core,
	id: Map_Id,
	sequence: u64,
	outbox: ^Outbox,
	apply: proc(entry: ^Map_Entry, outbox: ^Outbox, data: rawptr),
	after: proc(entry: ^Map_Entry, applied: Applied, outbox: ^Outbox, data: rawptr),
	data: rawptr,
) {
	context.allocator = core.allocator
	// What the runtime's calls change, a flush in the same task takes. What
	// came since then, the map reported: the report posted a flush, or is
	// queued with its waker still on its way.
	if entry, ok := mln_style.sorted_map_get(&core.maps, id);
	   ok && (flush_flag_is_set(entry.flush_pending) || mln_engine.map_has_reports(&entry.map_)) {
		flush(core, id, outbox)
	}
	entry, ok := mln_style.sorted_map_get(&core.maps, id)
	if !ok {
		return
	}
	apply(entry, outbox, data)
	entry.applied = sequence
	flush(core, id, outbox)
	holding := core.holding
	entry, ok = mln_style.sorted_map_get(&core.maps, id)
	if !ok {
		return
	}
	if after != nil {
		after(entry, map_entry_applied(entry), outbox, data)
	}
	if holding {
		entry.held_applied = sequence
	} else {
		report_applied(entry, sequence)
	}
}

// Has the session's worker pump its work.
@(private = "file")
session_link_pump :: proc(self: ^Session_Link) {
	session_queue_post(&self.queue, support.task_from_proc(proc(task: Worker_Run_Task) {
			worker_pump(task.worker, task.outbox)
		}))
}

// Tells the map's session that the command `sequence` ran, once a frame can
// show it.
@(private = "file")
report_applied :: proc(entry: ^Map_Entry, sequence: u64) {
	sync.atomic_store_explicit(&entry.published.applied, sequence, .Seq_Cst)
	if link, ok := &entry.session.?;
	   ok && sequence >= sync.atomic_load_explicit(&link.awaited.awaited_command, .Seq_Cst) {
		session_link_pump(link)
	}
}

@(private = "file")
report_sampled :: proc(entry: ^Map_Entry, sample: u64) {
	// `sampled` never goes down.
	sampled := sync.atomic_load_explicit(&entry.published.sampled, .Seq_Cst)
	for sample > sampled {
		swapped: bool
		sampled, swapped = sync.atomic_compare_exchange_weak_explicit(
			&entry.published.sampled,
			sampled,
			sample,
			.Seq_Cst,
			.Seq_Cst,
		)
		if swapped {
			break
		}
	}
	if link, ok := &entry.session.?; ok {
		session_link_pump(link)
	}
}

// Tells the map's session what ran while a burst held the map's updates
// back, now that they show.
@(private)
report_held :: proc(entry: ^Map_Entry) {
	if sequence, ok := entry.held_applied.?; ok {
		entry.held_applied = nil
		report_applied(entry, sequence)
	}
	if sample, ok := entry.held_sampled.?; ok {
		entry.held_sampled = nil
		report_sampled(entry, sample)
	}
}

// Has the map `id` sample its animations at its frame clock's time for the
// frame samples that demands asked for.
@(private)
sample_frame :: proc(core: ^Runtime_Core, id: Map_Id, outbox: ^Outbox) {
	entry, ok := mln_style.sorted_map_get(&core.maps, id)
	if !ok {
		return
	}
	// A demand from now on asks for another sample.
	sync.atomic_store_explicit(&entry.published.sample_queued, false, .Seq_Cst)
	sample := sync.atomic_load_explicit(&entry.published.samples_requested, .Seq_Cst)
	if flush_flag_is_set(entry.flush_pending) || mln_engine.map_has_reports(&entry.map_) {
		flush(core, id, outbox)
	}
	entry, ok = mln_style.sorted_map_get(&core.maps, id)
	if !ok {
		return
	}
	mln_engine.map_sample_frame(&entry.map_)
	flush(core, id, outbox)
	holding := core.holding
	entry, ok = mln_style.sorted_map_get(&core.maps, id)
	if !ok {
		return
	}
	if holding {
		entry.held_sampled = sample
	} else {
		report_sampled(entry, sample)
	}
}

// Runs a command on the map `id` and completes with what `finish` makes of its
// result and the map after it.
//
// `apply` gets `data` and runs at most once; its `err` is in temp memory. The
// caller destroys what one that didn't run would have used up. `finish` takes
// ownership of `value`. Takes ownership of `resolver`. `destroy_t` (nil when
// `T` owns nothing) destroys a value that no `finish` takes.
@(private)
run_command :: proc(
	core: ^Runtime_Core,
	id: Map_Id,
	sequence: u64,
	finish: proc(value: $T, entry: ^Map_Entry) -> $R,
	resolver: Resolver(R),
	outbox: ^Outbox,
	destroy_t: proc(value: ^T),
	apply: proc(call: ^Map_Call(T), data: ^$D),
	data: ^D,
) {
	// What the value owns is from the runtime's allocator.
	context.allocator = core.allocator
	Env :: struct {
		apply:         proc(call: ^Map_Call(T), data: ^D),
		data:          ^D, // Borrowed: valid for the call.
		finish:        proc(value: T, entry: ^Map_Entry) -> R,
		resolver:      Resolver(R), // Owned.
		// What `apply` made.
		value:         T, // Owned while `is_unfinished`.
		err:           mln_style.Error, // In temp memory; nil: a success.
		is_unfinished: bool, // Whether `value` waits for `finish`.
	}
	if !mln_style.sorted_map_contains_key(&core.maps, id) {
		outbox_resolve(outbox, resolver, {}, missing_map())
		return
	}
	env := Env {
		apply    = apply,
		data     = data,
		finish   = finish,
		resolver = resolver,
	}
	// Once the resolver is used up, this does nothing.
	defer resolver_destroy(&env.resolver)
	apply_command(core, id, sequence, outbox, proc(entry: ^Map_Entry, outbox: ^Outbox, env: ^Env) {
			call := Map_Call(T) {
				map_   = &entry.map_,
				entry  = entry,
				outbox = outbox,
			}
			env.apply(&call, env.data)
			env.value, env.err, env.is_unfinished = call.value, call.err, call.err == nil
		}, proc(entry: ^Map_Entry, _: Applied, outbox: ^Outbox, env: ^Env) {
			resolver := env.resolver
			env.resolver, env.is_unfinished = {}, false
			if env.err != nil {
				outbox_resolve(outbox, resolver, {}, env.err)
				return
			}
			outbox_resolve(outbox, resolver, env.finish(env.value, entry))
		}, &env)
	if env.is_unfinished && destroy_t != nil {
		destroy_t(&env.value)
	}
}

// Starts a style load on the map `id`. Its completion waits for the load's
// outcome, which a flush finds among the map's events.
//
// Takes ownership of `load`, whose text comes from the runtime's allocator, and
// of `resolver`.
@(private)
load_style :: proc(
	core: ^Runtime_Core,
	id: Map_Id,
	sequence: u64,
	load: Style_Load,
	resolver: Resolver(Applied),
	outbox: ^Outbox,
) {
	Env :: struct {
		load:      Style_Load, // Owned.
		resolver:  Resolver(Applied), // Owned.
		allocator: runtime.Allocator,
	}
	env := Env{load, resolver, core.allocator}
	defer style_load_destroy(&env.load, core.allocator)
	if !mln_style.sorted_map_contains_key(&core.maps, id) {
		outbox_resolve(outbox, resolver, {}, missing_map())
		return
	}
	// Once the resolver is used up, this does nothing.
	defer resolver_destroy(&env.resolver)
	// The flush before the load sends the outcomes of earlier loads to their
	// own completions.
	apply_command(core, id, sequence, outbox, proc(entry: ^Map_Entry, outbox: ^Outbox, env: ^Env) {
			_, from_json := env.load.(Style_Load_Json)
			previous, had_previous := entry.pending_style.?
			entry.pending_style = Pending_Style{env.resolver, from_json}
			env.resolver = {}
			if had_previous {
				outbox_resolve(outbox, previous.resolver, {}, mln_style.error_cancelled("another style load started"))
			}
			switch text in env.load {
			case Style_Load_Url:
				mln_engine.map_set_style_url(&entry.map_, string(text))
			case Style_Load_Json:
				_ = mln_engine.map_set_style_json(&entry.map_, string(text))
			}
			style_load_destroy(&env.load, env.allocator)
		}, &env)
}

// Handles what the map's style and renderer reported, publishes its state
// if it changed, and sends its events. A flush with nothing to handle and no
// change to publish costs little, so callers flush whenever they may need
// to.
@(private)
flush :: proc(core: ^Runtime_Core, id: Map_Id, outbox: ^Outbox) {
	flush_map(core, id, nil, outbox)
}

// Takes ownership of `created` (nil: none), the resolver of the map's creation.
@(private = "file")
flush_map :: proc(core: ^Runtime_Core, id: Map_Id, created: Maybe(Resolver(Applied)), outbox: ^Outbox) {
	context.allocator = core.allocator
	created := created
	entry, found := mln_style.sorted_map_get(&core.maps, id)
	if !found {
		if resolver, ok := &created.?; ok {
			resolver_destroy(resolver)
		}
		return
	}
	// The flush takes what the map reported so far, and what it reports from
	// now on posts another.
	flush_flag_clear(entry.flush_pending)
	events := mln_engine.map_drain_events(&entry.map_, core.allocator)
	// A held clock moves only when its holder moves it, so the system's
	// clock doesn't repaint the map.
	repaint_at := entry.map_.repaint_at
	if repaint_at != nil && map_entry_clock_is_held(entry) {
		repaint_at = nil
	}
	posted_at: Maybe(time.Tick)
	if posted, ok := entry.repaint.?; ok {
		posted_at = posted.due
	}
	if posted_at != repaint_at {
		if posted, ok := entry.repaint.?; ok {
			entry.repaint = nil
			mln_engine.queue_cancel(&core.queue, posted.task)
		}
		if at, ok := repaint_at.?; ok {
			task := support.task_make(id, proc(id: ^Map_Id, task: Run_Task) {
					repaint(task.core, id^, task.outbox)
				}, core.allocator)
			entry.repaint = Scheduled_Repaint{at, post_at(&core.queue, at, task)}
		}
	}
	// The GeoJSON data that waits for sources that left the style, by a
	// command or a style load, is cancelled before anything reports the
	// change.
	reconcile(entry, outbox)
	generation := entry.map_.generation
	// The camera commands that ended report the snapshot that shows them.
	Ended :: struct {
		resolver: Resolver(mln_engine.Transition_End), // Owned.
		end:      mln_engine.Transition_End,
	}
	ends := make([dynamic]Ended, context.temp_allocator)
	for end in mln_engine.map_drain_command_ends(&entry.map_) {
		if _, waits := entry.camera_commands[end.command]; !waits {
			continue
		}
		_, resolver := delete_key(&entry.camera_commands, end.command)
		append(&ends, Ended{resolver, {end.end.outcome, generation}})
	}
	// Each change to the state grows the generation, so a snapshot of the
	// same generation shows the state as it is.
	ground := mln_engine.map_ground(&entry.map_)
	converter := mln_engine.map_view_converter(&entry.map_, core.allocator)
	old_state: Maybe(Published_State)
	ground_epoch: u64
	ground_changed: bool
	if sync.guard(&entry.published.state_mutex) {
		state, is_published := &entry.published.state.?
		snapshot: mln_engine.Map_Snapshot
		zoom_headroom: [2]f64
		if is_published && state.snapshot.generation == generation {
			snapshot = mln_engine.map_snapshot_clone(&state.snapshot, core.allocator)
			zoom_headroom = state.zoom_headroom
		} else {
			snapshot = mln_engine.map_snapshot(&entry.map_, core.allocator)
			zoom_headroom[0], zoom_headroom[1] = mln_engine.gesture_camera_zoom_headroom(&entry.map_.gesture_camera)
		}
		switch {
		case is_published && state.ground == ground:
			ground_epoch, ground_changed = state.ground_epoch, false
		case is_published:
			ground_epoch, ground_changed = state.ground_epoch + 1, true
		case:
			ground_epoch, ground_changed = 1, true
		}
		old_state = entry.published.state
		entry.published.state = Published_State {
			snapshot      = snapshot,
			zoom_headroom = zoom_headroom,
			event_mask    = entry.mask,
			ground        = ground,
			ground_epoch  = ground_epoch,
			converter     = converter,
		}
	}
	if old, ok := &old_state.?; ok {
		published_state_destroy(old)
	}
	if ground_changed {
		evicted: Maybe(Cached_View)
		if sync.guard(&entry.published.cached_view_mutex) {
			cache := &entry.published.cached_view
			cache.ground_epoch = ground_epoch
			evicted = cache.entry
			cache.entry = nil
		}
		if view, ok := &evicted.?; ok {
			cached_view_destroy(view)
		}
	}

	style_ended: bool
	style_err: mln_style.Error
	from_json: bool
	if pending, ok := &entry.pending_style.?; ok {
		from_json = pending.from_json
	}
	for &event in events {
		#partial switch &event_ in event {
		case mln_engine.Map_Event_Style_Loaded:
			style_ended, style_err = true, nil
		case mln_engine.Map_Event_Loading_Failed:
			style_ended = true
			message := mln_style.style_load_error_message(event_.error)
			if _, is_parse := event_.error.(mln_style.Style_Load_Error_Parse); is_parse && from_json {
				style_err = mln_style.error_invalid_argument(message)
			} else {
				style_err = mln_style.error_failed(message)
			}
		}
	}
	pending_style: Maybe(Pending_Style)
	style_applied: Applied
	if style_ended {
		pending_style = entry.pending_style
		entry.pending_style = nil
		style_applied = map_entry_applied(entry)
	}
	still: Maybe(Resolver(struct {}))
	still_err, still_ended := mln_engine.map_take_still_image(&entry.map_)
	if still_ended {
		if still_err != nil {
			still_err = still_image_error(still_err)
		}
		still = entry.pending_still
		entry.pending_still = nil
	}
	// Starting a still publishes an update. Ending it may not.
	if still != nil {
		if link, ok := &entry.session.?; ok {
			session_queue_post(&link.queue, support.task_from_proc(proc(task: Worker_Run_Task) {
					worker_still_image_changed(task.worker, task.outbox)
				}))
		}
	}

	// The creation reply describes the published map and introduces it to
	// the host before its first events.
	if resolver, ok := created.?; ok {
		outbox_resolve(outbox, resolver, map_entry_applied(entry))
	}
	mask := entry.mask
	runtime_events := make([dynamic]Runtime_Event, 0, len(events), core.allocator)
	for event in events {
		kind: Runtime_Event_Kind = event
		if runtime_event_kind_event_type(&kind) in mask {
			append(&runtime_events, Runtime_Event{Event_Source_Map{id, generation}, kind})
		} else {
			runtime_event_kind_destroy(&kind, core.allocator)
		}
	}
	delete(events, core.allocator)
	runtime_core_send_events(core, runtime_events, outbox)
	for ended in ends {
		outbox_resolve(outbox, ended.resolver, ended.end)
	}

	if pending, ok := pending_style.?; ok {
		outbox_resolve(outbox, pending.resolver, style_applied if style_err == nil else Applied{}, style_err)
	}
	if resolver, ok := still.?; ok {
		outbox_resolve(outbox, resolver, still_err)
	}
}

// Draws the map `id` once its last frame's time to change came.
@(private)
repaint :: proc(core: ^Runtime_Core, id: Map_Id, outbox: ^Outbox) {
	entry, ok := mln_style.sorted_map_get(&core.maps, id)
	if !ok {
		return
	}
	entry.repaint = nil
	// A timer set before the clock was held doesn't move the held map.
	if entry.map_.repaint_at != nil && !map_entry_clock_is_held(entry) {
		mln_engine.map_trigger_repaint(&entry.map_)
	}
	flush(core, id, outbox)
}

// Lets go of the map `id`, after sending the events it still had. Takes
// ownership of `done` (nil: none).
@(private)
remove :: proc(core: ^Runtime_Core, id: Map_Id, done: Maybe(Resolver(struct {})), outbox: ^Outbox) {
	context.allocator = core.allocator
	flush(core, id, outbox)
	entry, found := mln_style.sorted_map_remove(&core.maps, id)
	if found {
		if posted, ok := entry.repaint.?; ok {
			entry.repaint = nil
			mln_engine.queue_cancel(&core.queue, posted.task)
		}
		mln_engine.map_set_waker(&entry.map_, nil)
		// The handles, which may outlive the map, keep no ground or
		// registered projection alive.
		old_state: Maybe(Published_State)
		if sync.guard(&entry.published.state_mutex) {
			old_state = entry.published.state
			entry.published.state = nil
		}
		if old, ok := &old_state.?; ok {
			published_state_destroy(old)
		}
		evicted: Maybe(Cached_View)
		if sync.guard(&entry.published.cached_view_mutex) {
			cache := &entry.published.cached_view
			cache.closed = true
			evicted = cache.entry
			cache.entry = nil
		}
		if view, ok := &evicted.?; ok {
			cached_view_destroy(view)
		}
		if pending, ok := entry.pending_style.?; ok {
			entry.pending_style = nil
			outbox_resolve(outbox, pending.resolver, {}, mln_style.error_cancelled("the map was released"))
		}
		if resolver, ok := entry.pending_still.?; ok {
			entry.pending_still = nil
			outbox_resolve(outbox, resolver, mln_style.error_cancelled("the map was released"))
		}
		release(&entry, outbox)
		// The map's camera changes end as closed, with no snapshot to show
		// them.
		mln_engine.map_close_camera(&entry.map_)
		for end in mln_engine.map_drain_command_ends(&entry.map_) {
			if _, waits := entry.camera_commands[end.command]; waits {
				_, resolver := delete_key(&entry.camera_commands, end.command)
				outbox_resolve(outbox, resolver, end.end)
			}
		}
		map_entry_destroy(&entry)
	}
	if resolver, ok := done.?; ok {
		outbox_resolve(outbox, resolver)
	}
}
