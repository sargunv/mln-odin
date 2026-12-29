package mln_ffi_runtime

import "core:container/queue"
import "core:sync"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// A host or paced demand and the work that must land before it can draw.
@(private)
Pending_Demand :: struct {
	demand: Prepared_Demand, // Owned.
	// The demand's place among the demands that reached the session.
	serial: u64,
	// A retry follows a pending replacement even if it has to rejoin the
	// command queue. A first attempt keeps the target order at submission.
	retry:  bool,
}

// Ends the demand's guard, which locks the session's `state_mutex`.
@(private)
pending_demand_destroy :: proc(self: ^Pending_Demand) {
	prepared_demand_destroy(&self.demand)
	self^ = {}
}

@(private)
Still_Demand :: struct {
	request: mln_engine.Still_Image_Id,
	serial:  u64,
	// A resource was still loading at this generation. Wait for a newer update.
	tried:   Maybe(u64),
}

// Work that waits for the work sent before it: resizes that haven't
// landed, and demands that wait for the map's commands.
@(private)
Behind :: struct {
	// How many of the session's resizes must land first.
	resizes: u64,
	// How many demands reached the session before the work.
	demands: u64,
	task:    support.Task(Worker_After_Earlier_Work_Task), // Owned: a `Task`.
}

@(private)
behind_destroy :: proc(self: ^Behind) {
	support.task_discard(&self.task)
	self^ = {}
}

// The first command after `applied` that a demand in `queue_` waits for, or
// `max(u64)` for none.
@(private = "file", require_results)
first_awaited :: proc(queue_: ^queue.Queue(Pending_Demand), applied: u64) -> u64 {
	first := max(u64)
	for i in 0 ..< queue.len(queue_^) {
		sequence := queue.get_ptr(queue_, i).demand.sequence
		if sequence > applied {
			first = min(first, sequence)
		}
	}
	return first
}

// A demand supersedes those with the same mode unless it forces a frame. Takes
// ownership of `demand`.
@(private)
worker_demand :: proc(self: ^Worker, demand: Prepared_Demand, turn: ^Outbox) {
	demand := demand
	if self.torn_down {
		result := mln_engine.frame_result_unrendered(demand.origin, .Target_Not_Ready, 0)
		session_shared_publish(self.shared, result, turn)
		prepared_demand_destroy(&demand)
		return
	}
	if demand.mode != .Force {
		latest := worker_latest_generation(self)
		supersede :: proc(self: ^Worker, pending: ^Pending_Demand, latest: u64, turn: ^Outbox) {
			result := mln_engine.frame_result_unrendered(pending.demand.origin, .Superseded, latest)
			session_shared_publish(self.shared, result, turn)
			pending_demand_destroy(pending)
		}
		for demands in ([2]^queue.Queue(Pending_Demand){&self.parked, &self.queue}) {
			came := queue.len(demands^)
			for _ in 0 ..< came {
				pending := queue.pop_front(demands)
				if pending.demand.mode == demand.mode {
					supersede(self, &pending, latest, turn)
				} else {
					queue.push_back(demands, pending)
				}
			}
		}
		kept := 0
		for &waits in self.waiting {
			if waits.pending.demand.mode == demand.mode {
				supersede(self, &waits.pending, latest, turn)
			} else {
				self.waiting[kept] = waits
				kept += 1
			}
		}
		resize(&self.waiting, kept)
	}
	self.demands_received += 1
	queue.push_back(&self.queue, Pending_Demand{demand = demand, serial = self.demands_received})
	worker_pump(self, turn)
}

// Evaluates the demands whose commands ran, then the demand of a still
// image that the map waits for, then the demands whose update came: an
// update that the image's frame showed is no news to them.
@(private)
worker_pump :: proc(self: ^Worker, turn: ^Outbox) {
	if self.torn_down {
		return
	}
	if self.channel == nil {
		if self.unbound {
			worker_end_demands(self, .Failed, turn)
		}
		worker_run_queued(self, turn)
		return
	}
	for !self.yielding {
		pending := queue.pop_front_safe(&self.parked) or_break
		if waits, parks := worker_evaluate(self, pending, turn); parks {
			queue.push_front(&self.parked, waits)
			worker_run_queued(self, turn)
			worker_still_image_changed(self, turn)
			return
		}
	}
	worker_run_queued(self, turn)
	worker_still_image_changed(self, turn)
	if self.yielding || len(self.waiting) == 0 {
		return
	}
	latest, ok := worker_latest(self)
	defer mln_engine.update_destroy(&latest)
	if worker_retargeting(self) {
		return
	}
	generation := latest.generation
	for !self.yielding {
		next, found := 0, false
		for waits, i in self.waiting {
			if generation > waits.generation {
				next, found = i, true
				break
			}
		}
		if !found {
			break
		}
		pending := self.waiting[next].pending
		ordered_remove(&self.waiting, next)
		if waits, parks := worker_evaluate_with(self, pending, &latest if ok else nil, turn); parks {
			queue.push_back(&self.parked, waits)
		}
	}
}

// Sample the update first. Once a ring replacement is queued or the map
// starts resizing, waiting and parked demands hold off for the new target.
@(private = "file", require_results)
worker_retargeting :: proc(self: ^Worker) -> bool {
	sync.guard(&self.shared.state_mutex)
	state := &self.shared.state
	// The counts can diverge for a dropped or abandoned resize only when the session is ending.
	return state.pending_retargets != 0 || state.resizes_started > self.resizes_landed
}

// Runs the demands whose map commands ran and the work that waits
// behind earlier work, in the order they came, until each has to wait.
@(private)
worker_run_queued :: proc(self: ^Worker, turn: ^Outbox) {
	if self.channel == nil && !self.unbound {
		return
	}
	for !self.yielding {
		applied, sampled: u64
		if channel, ok := &self.channel.?; ok {
			applied = published_applied(channel.published)
			sampled = published_sampled(channel.published)
		}
		worker_run_ready(self, applied, sampled, turn)
		channel := (&self.channel.?) or_break
		awaited := first_awaited(&self.queue, applied)
		sync.atomic_store_explicit(&self.shared.awaited_command.awaited_command, awaited, .Seq_Cst)
		// The map may have applied the command before it saw our wait,
		// in which case it sent no wake. Check again after publishing it.
		if awaited == max(u64) || published_applied(channel.published) < awaited {
			return
		}
	}
}

// Runs what `worker_run_queued` runs, with the map's
// commands that the session knows ran.
@(private = "file")
worker_run_ready :: proc(self: ^Worker, applied, sampled: u64, turn: ^Outbox) {
	ran :: proc(self: ^Worker, demand: ^Prepared_Demand, applied, sampled: u64) -> bool {
		return demand.resizes <= self.resizes_landed && demand.sequence <= applied && demand.sample <= sampled
	}
	waits :: proc(self: ^Worker, behind: ^Behind, applied, sampled: u64) -> bool {
		if behind.resizes > self.resizes_landed {
			return true
		}
		for i in 0 ..< queue.len(self.queue) {
			pending := queue.get_ptr(&self.queue, i)
			if pending.serial <= behind.demands && !ran(self, &pending.demand, applied, sampled) {
				return true
			}
		}
		return false
	}
	// Use one snapshot for both the demand and work behind it: a
	// concurrent publication mustn't let the latter overtake the former.
	for !self.yielding {
		front_serial: u64
		front_ready: bool
		has_front := queue.len(self.queue) > 0
		if has_front {
			front := queue.front_ptr(&self.queue)
			front_serial, front_ready = front.serial, ran(self, &front.demand, applied, sampled)
		}
		has_behind := queue.len(self.behind) > 0
		work_first := has_behind && (!has_front || queue.front_ptr(&self.behind).demands < front_serial)
		evaluable := !self.torn_down && self.channel != nil && queue.len(self.parked) == 0
		if !work_first && evaluable && front_ready {
			if parked, parks := worker_evaluate(self, queue.pop_front(&self.queue), turn); parks {
				queue.push_back(&self.parked, parked)
			}
			continue
		}
		if !has_behind || waits(self, queue.front_ptr(&self.behind), applied, sampled) {
			return
		}
		behind := queue.pop_front(&self.behind)
		// Keep later demands on the worker so a failure's recovery can fail them.
		support.task_run(&behind.task, Worker_After_Earlier_Work_Task{self, behind.demands, turn})
		if queue.len(self.queue) > 0 && queue.back_ptr(&self.queue).serial > behind.demands {
			self.yielding = self.shared.driver == .Core_Worker
		}
	}
}

// Returning a slot can move a parked demand back to the command
// queue. Both paths must wait for any replacement already in flight.
//
// Takes ownership of `pending`, and hands it back (`ok`) when it has to wait
// for a slot or a target.
@(private = "file", require_results)
worker_evaluate :: proc(self: ^Worker, pending: Pending_Demand, turn: ^Outbox) -> (parked: Pending_Demand, ok: bool) {
	latest, updated := worker_latest(self)
	defer mln_engine.update_destroy(&latest)
	if pending.retry && self.session != nil && worker_retargeting(self) {
		return pending, true
	}
	return worker_evaluate_with(self, pending, &latest if updated else nil, turn)
}

// `worker_evaluate` with the map's `latest` update, borrowed; nil: none.
@(private = "file", require_results)
worker_evaluate_with :: proc(
	self: ^Worker,
	pending: Pending_Demand,
	latest: ^mln_engine.Update,
	turn: ^Outbox,
) -> (
	parked: Pending_Demand,
	ok: bool,
) {
	pending := pending
	origin := pending.demand.origin
	generation := latest.generation if latest != nil else 0
	session, attached := &self.session.?
	if !attached {
		failed: bool
		if sync.guard(&self.shared.state_mutex) {
			failed = self.shared.state.lifecycle == .Failed
		}
		disposition: mln_engine.Frame_Disposition = .Failed if failed else .Target_Not_Ready
		result := mln_engine.frame_result_unrendered(origin, disposition, generation)
		session_shared_publish(self.shared, result, turn)
		pending_demand_destroy(&pending)
		return
	}
	mode := pending.demand.mode
	pending.retry = true
	self.rendering = pending
	output, block := mln_engine.target_session_render_frame(
		session,
		origin,
		mode,
		latest,
		session_shared_reserve,
		self.shared,
		&self.events,
		self.shared.arc.allocator,
	)
	switch reason in block {
	case mln_engine.Frame_Block_Ring_Full:
		parked, ok = self.rendering.?
		self.rendering = nil
		return parked, ok
	case mln_engine.Frame_Disposition:
		waits, held := self.rendering.?
		self.rendering = nil
		if held {
			append(&self.waiting, Waiting_Demand{waits, generation})
		}
		return
	case mln_engine.Frame_Block_Device_Lost:
		worker_log_and_fail_device_lost(self, mln_style.Error(reason), turn)
		return
	}
	rendered := output.result.disposition == .Rendered
	worker_publish_output(self, output, turn)
	if finished, held := &self.rendering.?; held {
		pending_demand_destroy(finished)
	}
	self.rendering = nil
	// An update arriving while this demand was pending had its wake held back.
	if worker_latest_generation(self) != generation || (rendered && worker_map_animating(self)) {
		worker_wake_for_redraw(self, turn)
	}
	return
}

// The still image that waits for a frame, which the updates that ask
// for it carry, or 0 for none.
@(private, require_results)
worker_pending_still_image :: proc(self: ^Worker) -> mln_engine.Still_Image_Id {
	channel, ok := &self.channel.?
	return mln_engine.update_reader_pending_still_image(&channel.reader) if ok else 0
}

// Reconciles the worker's demand with the map's published request. A host frame
// can discover device loss ahead of the still's own wake.
//
// `pending` is the map's request, and the result the one that still needs a
// frame; 0: none.
@(private)
worker_sync_still :: proc(
	self: ^Worker,
	pending: mln_engine.Still_Image_Id,
	turn: ^Outbox,
) -> mln_engine.Still_Image_Id {
	if still, ok := self.still.?; ok && still.request != pending {
		self.still = nil
		result := mln_engine.frame_result_unrendered(
			mln_engine.Demand_Origin_Still_Image{},
			.No_Update,
			worker_latest_generation(self),
		)
		session_shared_publish(self.shared, result, turn)
	}
	// Requests are numbered from 1, so none (0) is never past the last rendered.
	return pending if pending > self.still_rendered else 0
}

// Registers a demand even if a terminal failure prevents drawing it.
@(private)
worker_begin_still :: proc(self: ^Worker, request: mln_engine.Still_Image_Id) {
	if self.still == nil {
		self.demands_received += 1
		self.still = Still_Demand {
			request = request,
			serial  = self.demands_received,
		}
	}
}

// A still demand ends when its request goes away, renders or fails.
// Loading resources need a newer update to retry, but a busy slot or
// dropped surface frame can retry the same one. Publish the result before
// forwarding events that may complete or fail the request.
@(private)
worker_still_image_changed :: proc(self: ^Worker, turn: ^Outbox) {
	pending := worker_pending_still_image(self)
	if self.yielding {
		if pending != 0 || self.still != nil {
			worker_post(self, worker_still_image_changed)
		}
		return
	}
	pending = worker_sync_still(self, pending, turn)
	if pending == 0 {
		return
	}
	if self.still == nil && !worker_can_render(self) {
		return
	}
	worker_begin_still(self, pending)
	if pending == self.still_failing {
		return
	}
	update, ok := worker_latest(self)
	if !ok {
		return
	}
	defer mln_engine.update_destroy(&update)
	if update.parameters.still_image != pending {
		return
	}
	if still, demanded := self.still.?; demanded && still.tried == update.generation {
		return
	}
	if worker_retargeting(self) {
		return
	}
	session, attached := &self.session.?
	if !attached {
		return
	}
	frame, block := mln_engine.target_session_render_frame(
		session,
		mln_engine.Demand_Origin_Still_Image{},
		.Force,
		&update,
		session_shared_reserve,
		self.shared,
		&self.events,
		self.shared.arc.allocator,
	)
	switch reason in block {
	case mln_engine.Frame_Block_Device_Lost:
		worker_log_and_fail_device_lost(self, mln_style.Error(reason), turn)
		return
	case mln_engine.Frame_Block_Ring_Full, mln_engine.Frame_Disposition:
		return
	}
	switch frame.still {
	case .Finished, .Wait_For_Target:
		self.still = nil
		// A new target can still satisfy a request that lost its ring.
		if frame.still == .Finished {
			self.still_rendered = pending
		}
		worker_publish_output(self, frame, turn)
		return
	case .Wait_For_Update:
		if still, demanded := &self.still.?; demanded {
			still.tried = update.generation
		}
	case .Retry:
	}
	self.yielding = frame.entered_render && self.shared.driver == .Core_Worker
	if sync.guard(&self.shared.state_mutex) {
		mln_engine.frame_output_finish_slot(&frame, &self.shared.state.ring)
	}
	events := frame.events
	frame.events = nil
	worker_forward(self, events)
	mln_engine.frame_output_destroy(&frame)
}

// Whether the session can render a frame for a demand of its own: it
// attached, has a target, and a ring with a texture it may render into.
@(private = "file", require_results)
worker_can_render :: proc(self: ^Worker) -> bool {
	if self.torn_down || self.channel == nil || self.session == nil {
		return false
	}
	sync.guard(&self.shared.state_mutex)
	state := &self.shared.state
	return state.lifecycle == .Attached && state.has_target && !mln_engine.ring_state_all_quarantined(&state.ring)
}

// Publishes a `mln_engine.Frame_Output`: updates graphics-object count,
// publishes the frame result and ring slot atomically, then forwards renderer
// events to the map. Takes ownership of `output`.
@(private = "file")
worker_publish_output :: proc(self: ^Worker, output: mln_engine.Frame_Output, turn: ^Outbox) {
	output := output
	if output.entered_render {
		self.yielding = self.shared.driver == .Core_Worker
		if sync.guard(&self.shared.state_mutex) {
			state := &self.shared.state
			state.graphics_objects = max(state.graphics_objects, mln_engine.TARGET_SESSION_GRAPHICS_OBJECTS)
		}
	}
	events := output.events
	output.events = nil
	// The slot, the result and the session's frame generation change under one
	// lock, so a snapshot shows a frame only once its result can be drained and,
	// in a ring, its slot acquired.
	wake: Wake
	if sync.guard(&self.shared.state_mutex) {
		state := &self.shared.state
		mln_engine.frame_output_finish_slot(&output, &state.ring)
		wake = session_state_queue_result(state, output.result)
		output.result = {}
	}
	if wake != nil {
		outbox_push_wake(turn, wake, self.shared.arc.allocator)
	}
	worker_forward(self, events)
	mln_engine.frame_output_destroy(&output)
}

// Ends host demands in delivery order, then the still image. Each guard
// remains live until its result is visible to the host.
@(private)
worker_end_demands :: proc(self: ^Worker, disposition: mln_engine.Frame_Disposition, turn: ^Outbox) {
	worker_end_demands_through(self, self.demands_received, disposition, turn)
}

// Returns whether it ended a host demand.
@(private)
worker_end_demands_through :: proc(
	self: ^Worker,
	serial: u64,
	disposition: mln_engine.Frame_Disposition,
	turn: ^Outbox,
) -> bool {
	latest := worker_latest_generation(self)
	ended_host := false
	// Later host demands cannot reach parked or waiting before the deferred work runs.
	earlier := 0
	for earlier < queue.len(self.queue) && queue.get_ptr(&self.queue, earlier).serial <= serial {
		earlier += 1
	}
	end :: proc(
		self: ^Worker,
		pending: ^Pending_Demand,
		disposition: mln_engine.Frame_Disposition,
		latest: u64,
		turn: ^Outbox,
	) {
		result := mln_engine.frame_result_unrendered(pending.demand.origin, disposition, latest)
		session_shared_publish(self.shared, result, turn)
		pending_demand_destroy(pending)
	}
	for pending in queue.pop_front_safe(&self.parked) {
		pending := pending
		end(self, &pending, disposition, latest, turn)
		ended_host = true
	}
	for _ in 0 ..< earlier {
		pending := queue.pop_front(&self.queue)
		end(self, &pending, disposition, latest, turn)
		ended_host = true
	}
	for &waits in self.waiting {
		end(self, &waits.pending, disposition, latest, turn)
		ended_host = true
	}
	clear(&self.waiting)
	if still, ok := self.still.?; ok && still.serial <= serial {
		self.still = nil
		result := mln_engine.frame_result_unrendered(mln_engine.Demand_Origin_Still_Image{}, disposition, latest)
		session_shared_publish(self.shared, result, turn)
	}
	return ended_host
}

// Ends demands that preceded the barrier, then demands the
// still image again, if one waits, once the barrier ran.
@(private)
worker_barrier :: proc(self: ^Worker, demands: u64, turn: ^Outbox) {
	if sync.guard(&self.shared.state_mutex) {
		if pacing, ok := &self.shared.state.pacing.?; ok {
			mln_engine.pacing_controller_clear_credit(&pacing.controller)
		}
	}
	ended := worker_end_demands_through(self, demands, .No_Update, turn)
	if ended && self.session != nil && worker_has_unrendered_update(self) {
		worker_wake_for_redraw(self, turn)
	}
	worker_post(self, worker_still_image_changed)
}

// Runs `task` after the work sent before it: once `resizes` of the
// session's resizes have landed, and the demands that came before it
// and wait for the map's commands have rendered or ended. Takes ownership of
// `task`.
@(private)
worker_after_earlier_work :: proc(self: ^Worker, resizes: u64, task: Task, turn: ^Outbox) {
	task := task
	if self.channel != nil &&
	   queue.len(self.behind) == 0 &&
	   queue.len(self.queue) == 0 &&
	   resizes <= self.resizes_landed {
		support.task_run(&task, Worker_After_Earlier_Work_Task{self, self.demands_received, turn})
		return
	}
	queue.push_back(&self.behind, Behind{resizes = resizes, demands = self.demands_received, task = task})
	worker_run_queued(self, turn)
}

@(private)
worker_resize_landed :: proc(self: ^Worker, turn: ^Outbox) {
	self.resizes_landed += 1
	worker_pump(self, turn)
}

// Picks a slot and reads the target generation that the frame will show.
@(private = "file", require_results)
session_shared_reserve :: proc(
	draw: bool,
	self: ^Session_Shared,
) -> (
	pick: mln_engine.Ring_Pick,
	target_generation: u64,
) {
	sync.guard(&self.state_mutex)
	return mln_engine.ring_state_pick_slot(&self.state.ring, draw), self.state.generation
}

// Queues a frame result for the host, and wakes it unless it was woken
// since its last drain. Takes ownership of `result`.
@(private)
session_shared_publish :: proc(self: ^Session_Shared, result: mln_engine.Frame_Result, turn: ^Outbox) {
	wake: Wake
	if sync.guard(&self.state_mutex) {
		wake = session_state_queue_result(&self.state, result)
	}
	if wake != nil {
		outbox_push_wake(turn, wake, self.arc.allocator)
	}
}

// Queues `result` for the host and counts its frame. Returns a strong reference
// to the wake that tells the host, nil when it was told since its last drain.
//
// The caller holds the session's `state_mutex`. Takes ownership of `result`.
@(private = "file", require_results)
session_state_queue_result :: proc(self: ^Session_State, result: mln_engine.Frame_Result) -> (wake: Wake) {
	self.frame_generation = max(self.frame_generation, result.frame_generation)
	append(&self.results, result)
	if !self.frame_woken {
		wake = support.arc_clone(self.frame_wake)
	}
	self.frame_woken = true
	return wake
}
