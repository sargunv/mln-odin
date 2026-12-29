package mln_engine

import "base:runtime"
import "core:fmt"
import "core:strings"
import mln_style "mln:style"
import "mln:support"
import "mln:sys/platform"
import mln_wire "mln:wire"

// Tile workers in other worker instances, reached only through
// bytes (worker_worker_codec.odin).
//
// `Remote_Workers` is the map side. Each instance is a lane of `Tile_Workers`:
// a job crosses as its frame through the lane's `Map_Codec`, whose shared
// tables mirror the instance's, and each lane takes two jobs at a time.
// Each instance runs a `Tile_Worker_Host` (worker_worker_codec_host.odin).
//
// An instance is lost when it reports its own death (a Web Worker's `error`
// event) or sends a frame whose header can't be read. Its lane's tables then
// start afresh on both sides, with a new instance in its place if the
// `Worker_Instances` can make one, and its tiles submit their jobs again. The
// job that it died of, if that is known, fails instead, as it would be the end
// of the next instance too.
//
// In the browser each instance is a Web Worker with its own wasm instance
// and memory. `Thread_Worker_Instances` runs the instances on threads of this
// process instead, each host on its thread and nothing shared with the map
// but the bytes; the render-test runner uses it
// (`--tile-worker-codec`) to run the suites through the codec.

// The jobs a lane takes at once.
@(private = "file")
JOBS_PER_LANE :: 2

// The worker instances a `Remote_Workers` sends its frames to. Their
// replies come back through the `Reply_Sink` the transport gave whoever
// created them.
//
// Embedded in its implementation; free it with `worker_instances_destroy`.
Worker_Instances :: struct {
	vtable: ^Worker_Instances_VTable,
}

Worker_Instances_VTable :: struct {
	// How many there are; frames go to `0..<count`.
	count:   proc(self: ^Worker_Instances) -> int,
	// Sends a frame to the host of instance `instance`. Takes ownership of
	// `request`.
	post:    proc(self: ^Worker_Instances, instance: int, request: Encoded),
	// Puts a new instance, with a new host, in the place of `instance`, which
	// was lost; its replies no longer arrive. Returns whether it could. nil
	// means false.
	replace: proc(self: ^Worker_Instances, instance: int) -> bool,
	// Destroys the instances and frees them.
	destroy: proc(self: ^Worker_Instances),
}

// Nil is allowed.
@(private)
worker_instances_destroy :: proc(self: ^Worker_Instances) {
	if self != nil {
		self.vtable.destroy(self)
	}
}

// How many there are; frames go to `0..<worker_instances_count(self)`.
worker_instances_count :: proc(self: ^Worker_Instances) -> int {
	return self.vtable.count(self)
}

// Sends a frame to the host of instance `instance`. Takes ownership of
// `request`.
worker_instances_post :: proc(self: ^Worker_Instances, instance: int, request: Encoded) {
	self.vtable.post(self, instance, request)
}

// Puts a new instance, with a new host, in the place of `instance`,
// which was lost; its replies no longer arrive. Returns whether it
// could.
worker_instances_replace :: proc(self: ^Worker_Instances, instance: int) -> bool {
	return self.vtable.replace != nil && self.vtable.replace(self, instance)
}

// Delivers worker instances' replies, from any thread, to the inbox of the
// tile store whose `Remote_Workers` started them, in the order they were
// sent. The store hands them to its workers when it takes in what arrived.
//
// Free it with `reply_sink_destroy`. Crosses threads.
Reply_Sink :: struct {
	inbox:  Inbox_Sender, // Owned.
	origin: ^Origin, // Strong.
}

// Another sink to the same inbox.
@(require_results)
reply_sink_clone :: proc(self: ^Reply_Sink) -> Reply_Sink {
	return {inbox = inbox_sender_clone(&self.inbox), origin = support.arc_clone(self.origin)}
}

reply_sink_destroy :: proc(self: ^Reply_Sink) {
	inbox_sender_destroy(&self.inbox)
	support.arc_release(self.origin)
	self^ = {}
}

// Delivers a reply of instance `instance`. Takes ownership of `reply`.
reply_sink_send :: proc(self: ^Reply_Sink, instance: int, reply: Encoded) {
	reply_sink_deliver(self, instance, reply)
}

// Reports that instance `instance` is gone, with every job it had.
reply_sink_lost :: proc(self: ^Reply_Sink, instance: int) {
	reply_sink_deliver(self, instance, Remote_Lost{})
}

// Reports that instance `instance` died of `error` while it ran `job`. That job
// fails, unless a newer one took its place, and every other job of the instance
// runs again on the one that takes its place.
@(private)
reply_sink_lost_on_job :: proc(self: ^Reply_Sink, instance: int, job: Job_Id, error: string) {
	result := job_result_failed(mln_style.error_failed(error), support.process_allocator())
	reply_sink_deliver(self, instance, Remote_Failure{job = job, body = reply_body_result(result)})
	reply_sink_lost(self, instance)
}

// Takes ownership of `payload`.
@(private = "file")
reply_sink_deliver :: proc(self: ^Reply_Sink, instance: int, payload: Remote_Payload) {
	event := Remote_Event {
		origin  = support.arc_clone(self.origin),
		lane    = Tile_Workers_Lane(instance),
		payload = payload,
	}
	inbox_sender_send(&self.inbox, event)
}

// Which `Remote_Workers` a `Remote_Event` is for: a store's inbox may still
// hold events of the workers it replaced.
//
// Its address is the identity. Crosses threads.
@(private = "file")
Origin :: struct {
	using arc: support.Arc,
}

// What a worker instance sent its `Remote_Workers`. Free it with
// `remote_event_destroy`. Crosses threads.
@(private)
Remote_Event :: struct {
	origin:  ^Origin, // Strong.
	lane:    Tile_Workers_Lane,
	payload: Remote_Payload, // Owned.
}

@(private)
Remote_Payload :: union #no_nil {
	Encoded, // A reply.
	Remote_Failure,
	Remote_Lost,
}

// The job that the instance died of.
@(private)
Remote_Failure :: struct {
	job:  Job_Id,
	body: Reply_Body, // Owned. A `Job_Result_Failed`.
}

// The instance is gone, with every job it had.
@(private)
Remote_Lost :: struct {}

@(private)
remote_event_destroy :: proc(self: ^Remote_Event) {
	support.arc_release(self.origin)
	switch &payload in self.payload {
	case Encoded:
		encoded_destroy(&payload)
	case Remote_Failure:
		reply_body_destroy(&payload.body)
	case Remote_Lost:
	}
	self^ = {}
}

// Makes the worker instances, given the sink for their replies.
@(private = "file")
Start :: support.Task(^Start_Call)

// The argument and the result of the task that makes a `Remote_Workers`'
// instances:
//
//	call := Start_Call{replies = sink}
//	support.task_run(&start, &call) // `call.instances` is the result.
@(private)
Start_Call :: struct {
	// The sink for the instances' replies. Owned: a task that keeps it moves it
	// out and leaves it zero; whoever ran the task destroys what is left.
	replies:   Reply_Sink,
	// The instances the task made, for whoever ran it to own.
	instances: ^Worker_Instances,
}

// The map side of tile workers in other worker instances. The renderer
// given it owns it (`renderer_set_tile_workers`), and its instances start
// then.
//
// Free one held by value with `remote_workers_destroy`.
Remote_Workers :: struct {
	tile_workers: Tile_Workers,
	registry:     ^Registry, // Strong.
	origin:       ^Origin, // Strong.
	// What makes the instances, until they start; then the zero value.
	start:        Start, // Owned.
	// The instances, once started; nil before.
	instances:    ^Worker_Instances, // Owned.
	// Each instance's jobs; none until the instances start.
	lanes:        [dynamic]Remote_Lane, // Owned.
	// The bytes sent and received for jobs.
	bytes:        [2]u64,
	allocator:    runtime.Allocator, // The lanes', and that of `remote_workers_create`.
}

// One instance's jobs. Free it with `remote_lane_destroy`.
@(private = "file")
Remote_Lane :: struct {
	codec:     Map_Codec, // Owned.
	in_flight: map[Job_Id]struct{}, // Owned.
	// Counts the instances the lane had: a reply of an earlier one can't be
	// read with this one's tables.
	instance:  u64,
	// Whether the lane's instance takes jobs: not once lost without a
	// replacement.
	live:      bool,
}

// The lane of its `instance`th instance, with tables of its own. Borrows
// `registry`, which the lane takes a reference of its own to. Returns memory
// from `allocator`; free it with `remote_lane_destroy`.
@(private = "file", require_results)
remote_lane_make :: proc(
	registry: ^Registry,
	instance: u64,
	live: bool,
	allocator := context.allocator,
) -> Remote_Lane {
	return {
		codec = map_codec_make(support.arc_clone(registry), allocator),
		in_flight = make(map[Job_Id]struct{}, allocator),
		instance = instance,
		live = live,
	}
}

@(private = "file")
remote_lane_destroy :: proc(self: ^Remote_Lane) {
	map_codec_destroy(&self.codec)
	delete(self.in_flight)
	self^ = {}
}

// Workers in the instances that `instances` makes, given the sink for
// their replies, once a renderer's tiles take the workers. It must make
// at least one. The jobs name `registry`'s registrations, so each
// instance's host needs a registry filled by the same calls.
//
// Takes ownership of a strong reference to `registry` and of `instances`, which
// leaves the instances it makes in its call:
// 	proc(c: ^Captures, call: ^Start_Call) {
// 		instances := thread_worker_instances_make(c.count, support.arc_clone(c.registry), &call.replies)
// 		call.instances = thread_worker_instances_create(instances)
// 	}
//
// Returns memory from `allocator`; free it with `remote_workers_destroy`.
@(require_results)
remote_workers_make :: proc(registry: ^Registry, instances: Start, allocator := context.allocator) -> Remote_Workers {
	return {
		tile_workers = {vtable = &remote_workers_vtable},
		registry = registry,
		origin = support.arc_create(Origin{}, allocator),
		start = instances,
		lanes = make([dynamic]Remote_Lane, allocator),
		allocator = allocator,
	}
}

// Moves `workers`, which it takes ownership of, to memory from their
// `allocator`. Free it with `tile_workers_destroy`.
@(private, require_results)
remote_workers_create :: proc(workers: Remote_Workers) -> ^Tile_Workers {
	return &new_clone(workers, workers.allocator).tile_workers
}

// Waits for instances that run on threads. What would have made instances that
// never started is discarded.
remote_workers_destroy :: proc(self: ^Remote_Workers) {
	support.arc_release(self.registry)
	support.arc_release(self.origin)
	support.task_discard(&self.start)
	worker_instances_destroy(self.instances)
	support.destroy_list(&self.lanes, remote_lane_destroy)
	self^ = {}
}

// nil for a lane these workers don't have. Borrowed: valid while `lanes` is
// unchanged.
@(private = "file")
remote_workers_lane :: proc(self: ^Remote_Workers, lane: Tile_Workers_Lane) -> ^Remote_Lane {
	return &self.lanes[lane] if lane >= 0 && int(lane) < len(self.lanes) else nil
}

// The event of `reply`, a reply to job `id`, whose body starts at `body` of its
// bytes; `ok` is false for one of an instance lost since. Takes ownership of
// `reply`. The caller owns the event.
@(private = "file")
remote_workers_job_reply :: proc(
	self: ^Remote_Workers,
	lane: Tile_Workers_Lane,
	id: Job_Id,
	times: Job_Times,
	reply: Encoded,
	body: int,
) -> (
	event: Tile_Event,
	ok: bool,
) {
	reply := reply
	// A reply of an instance lost since isn't in flight any more.
	remote := remote_workers_lane(self, lane)
	if remote == nil || id not_in remote.in_flight {
		encoded_destroy(&reply)
		return {}, false
	}
	delete_key(&remote.in_flight, id)
	self.bytes[1] += u64(encoded_len(&reply))
	reply_body := Reply_Body_Encoded {
		reply    = reply,
		body     = body,
		instance = remote.instance,
	}
	return Tile_Event_Reply{lane = lane, id = id, body = reply_body, times = times}, true
}

// Gives up on the instance of `lane`: its jobs, the replies not yet read, and
// its shared tables, on both sides. `ok` is false for a lane these workers
// don't have.
@(private = "file")
remote_workers_lose :: proc(self: ^Remote_Workers, lane: Tile_Workers_Lane) -> (event: Tile_Event, ok: bool) {
	remote := remote_workers_lane(self, lane)
	if remote == nil {
		return {}, false
	}
	support.log_event(.Error, LOG_TARGET_GENERAL, "A tile worker was lost", {"lane", u64(lane)})
	live := self.instances != nil && worker_instances_replace(self.instances, int(lane))
	fresh := remote_lane_make(self.registry, remote.instance + 1, live, self.allocator)
	remote_lane_destroy(remote)
	remote^ = fresh
	return lane, true
}

@(private = "file", rodata)
remote_workers_vtable := Tile_Workers_VTable {
	connect     = remote_workers_connect,
	lanes       = remote_workers_lanes,
	capacity    = remote_workers_capacity,
	caches_data = remote_workers_caches_data,
	submit      = remote_workers_submit,
	receive     = remote_workers_receive,
	decode      = remote_workers_decode,
	bytes       = remote_workers_bytes,
	destroy     = remote_workers_free,
}

@(private = "file")
remote_workers_connect :: proc(self: ^Tile_Workers, inbox: ^Inbox_Sender) {
	workers := container_of(self, Remote_Workers, "tile_workers")
	if workers.start.run == nil {
		return
	}
	call := Start_Call {
		replies = {inbox = inbox_sender_clone(inbox), origin = support.arc_clone(workers.origin)},
	}
	support.task_run(&workers.start, &call)
	reply_sink_destroy(&call.replies)
	instances := call.instances
	count := worker_instances_count(instances) if instances != nil else 0
	if count == 0 {
		support.log_event(.Error, LOG_TARGET_GENERAL, "RemoteWorkers started with zero worker instances")
		worker_instances_destroy(instances)
		return
	}
	reserve(&workers.lanes, count)
	for _ in 0 ..< count {
		append(&workers.lanes, remote_lane_make(workers.registry, 0, true, workers.allocator))
	}
	workers.instances = instances
}

@(private = "file")
remote_workers_lanes :: proc(self: ^Tile_Workers) -> int {
	return len(container_of(self, Remote_Workers, "tile_workers").lanes)
}

@(private = "file")
remote_workers_capacity :: proc(self: ^Tile_Workers, lane: Tile_Workers_Lane) -> int {
	remote := remote_workers_lane(container_of(self, Remote_Workers, "tile_workers"), lane)
	return JOBS_PER_LANE if remote != nil && remote.live else 0
}

@(private = "file")
remote_workers_caches_data :: proc(self: ^Tile_Workers) -> bool {
	return true
}

@(private = "file")
remote_workers_submit :: proc(self: ^Tile_Workers, lane: Tile_Workers_Lane, run: Job_Run, inbox: ^Inbox_Sender) {
	workers := container_of(self, Remote_Workers, "tile_workers")
	run := run
	defer job_run_destroy(&run)
	remote := remote_workers_lane(workers, lane)
	if remote == nil || workers.instances == nil {
		return
	}
	request, err := map_codec_encode_run(&remote.codec, &run, workers.allocator)
	if error, failed := err.?; failed {
		// As a worker reports a job it can't decode.
		body := reply_body_result(job_result_failed(mln_style.error_failed(error), workers.allocator))
		inbox_sender_send(inbox, Tile_Event_Reply{lane = lane, id = run.id, body = body})
		return
	}
	remote.in_flight[run.id] = {}
	workers.bytes[0] += u64(encoded_len(&request))
	worker_instances_post(workers.instances, int(lane), request)
}

@(private = "file")
remote_workers_receive :: proc(self: ^Tile_Workers, event: Remote_Event) -> (made: Tile_Event, ok: bool) {
	workers := container_of(self, Remote_Workers, "tile_workers")
	event := event
	defer remote_event_destroy(&event)
	if event.origin != workers.origin {
		return {}, false
	}
	lane := event.lane
	switch &payload in event.payload {
	case Encoded:
		id, times, body, read := read_reply_header(payload.bytes[:])
		if !read {
			return remote_workers_lose(workers, lane)
		}
		reply := payload
		payload = {}
		return remote_workers_job_reply(workers, lane, id, times, reply, len(reply.bytes) - len(body))
	case Remote_Failure:
		remote := remote_workers_lane(workers, lane)
		if remote == nil || payload.job not_in remote.in_flight {
			return {}, false
		}
		delete_key(&remote.in_flight, payload.job)
		body := payload.body
		payload.body = {}
		return Tile_Event_Reply{lane = lane, id = payload.job, body = body}, true
	case Remote_Lost:
		return remote_workers_lose(workers, lane)
	}
	return {}, false
}

@(private = "file")
remote_workers_decode :: proc(
	self: ^Tile_Workers,
	lane: Tile_Workers_Lane,
	body: Reply_Body,
	allocator: runtime.Allocator,
) -> (
	result: Job_Result,
	ok: bool,
) {
	workers := container_of(self, Remote_Workers, "tile_workers")
	body := body
	switch &encoded in body {
	case ^Job_Result:
		result, ok = encoded^, true
		free(encoded, support.process_allocator())
	case Reply_Body_Encoded:
		defer encoded_destroy(&encoded.reply)
		remote := remote_workers_lane(workers, lane)
		if remote == nil || remote.instance != encoded.instance {
			return {}, false
		}
		bytes_ := encoded.reply.bytes[:]
		start := encoded.body
		payloads := encoded.reply.payloads
		encoded.reply.payloads = nil
		result = map_codec_decode_result(
			&remote.codec,
			bytes_[start:] if start >= 0 && start <= len(bytes_) else nil,
			payloads,
			allocator,
		)
		ok = true
	}
	return result, ok
}

@(private = "file")
remote_workers_bytes :: proc(self: ^Tile_Workers) -> (sent, received: u64) {
	workers := container_of(self, Remote_Workers, "tile_workers")
	return workers.bytes[0], workers.bytes[1]
}

@(private = "file")
remote_workers_free :: proc(self: ^Tile_Workers) {
	workers := container_of(self, Remote_Workers, "tile_workers")
	allocator := workers.allocator
	remote_workers_destroy(workers)
	free(workers, allocator)
}

// The bytes of a frame and its payloads.
@(private = "file")
encoded_len :: proc(encoded: ^Encoded) -> int {
	length := len(encoded.bytes)
	for &payload in encoded.payloads {
		length += mln_wire.payload_len(&payload)
	}
	return length
}

// Worker instances on threads of this process: a `Tile_Worker_Host` on each
// thread.
//
// Free one held by value with `thread_worker_instances_destroy`.
Thread_Worker_Instances :: struct {
	worker_instances: Worker_Instances,
	// Each instance's thread, or nil for one that couldn't start, whose lane is
	// lost.
	threads:          [dynamic]Maybe(Worker_Thread), // Owned.
	registry:         ^Registry, // Strong.
	replies:          Reply_Sink, // Owned.
	// The threads', with the frames and jobs on them, and that of
	// `thread_worker_instances_create`.
	allocator:        runtime.Allocator,
}

// A thread that builds a `Tile_Worker_Host` and hands it the requests sent
// to it, in order. Destroying it lets the thread end once it handled the
// requests sent before, and waits for it.
@(private = "file")
Worker_Thread :: struct {
	requests: support.Sender(Encoded), // Owned.
	thread:   Joined, // Owned.
}

// The thread ends once it handled what was sent; this waits for it.
@(private = "file")
worker_thread_destroy :: proc(self: ^Worker_Thread) {
	support.sender_destroy(&self.requests)
	joined_destroy(&self.thread)
	self^ = {}
}

// `count` instances, whose hosts resolve their jobs' registrations
// against `registry` and send their replies to `replies`.
//
// Takes ownership of a strong reference to `registry`; borrows `replies`, which
// the instances clone. Returns memory from `allocator`, which their threads also
// allocate from; free it with `thread_worker_instances_destroy`.
@(require_results)
thread_worker_instances_make :: proc(
	count: int,
	registry: ^Registry,
	replies: ^Reply_Sink,
	allocator := context.allocator,
) -> Thread_Worker_Instances {
	threads := make([dynamic]Maybe(Worker_Thread), 0, count, allocator)
	for instance in 0 ..< count {
		thread := thread_worker_instances_start(instance, registry, replies, allocator)
		if thread == nil {
			reply_sink_lost(replies, instance)
		}
		append(&threads, thread)
	}
	return {
		worker_instances = {vtable = &thread_worker_instances_vtable},
		threads = threads,
		registry = registry,
		replies = reply_sink_clone(replies),
		allocator = allocator,
	}
}

// Moves `instances`, which it takes ownership of, to memory from their
// `allocator`. Free it with `worker_instances_destroy`.
@(private, require_results)
thread_worker_instances_create :: proc(instances: Thread_Worker_Instances) -> ^Worker_Instances {
	return &new_clone(instances, instances.allocator).worker_instances
}

// Waits for each thread.
thread_worker_instances_destroy :: proc(self: ^Thread_Worker_Instances) {
	for &slot in self.threads {
		if thread, ok := &slot.?; ok {
			worker_thread_destroy(thread)
		}
	}
	delete(self.threads)
	support.arc_release(self.registry)
	reply_sink_destroy(&self.replies)
	self^ = {}
}

// Starts the thread of instance `instance`; nil if it couldn't start. Borrows
// `registry` and `replies`, which the thread takes references of its own to.
// The thread allocates from `allocator`.
@(private = "file")
thread_worker_instances_start :: proc(
	instance: int,
	registry: ^Registry,
	replies: ^Reply_Sink,
	allocator := context.allocator,
) -> Maybe(Worker_Thread) {
	Env :: struct {
		replies:  Reply_Sink, // Owned.
		instance: int,
	}
	Captures :: struct {
		instance:  int,
		registry:  ^Registry, // Strong; nil once the host has it.
		replies:   Reply_Sink, // Owned; zero once the host has it.
		received:  support.Receiver(Encoded), // Owned.
		allocator: runtime.Allocator,
	}
	requests, received := support.channel_make(Encoded, encoded_destroy, allocator)
	captures := Captures{instance, support.arc_clone(registry), reply_sink_clone(replies), received, allocator}
	thread, err := spawn(fmt.tprintf("TileWorker %d", instance), support.job_make(captures, proc(captured: ^Captures) {
				replies := support.arc_closure_create(
					Env{captured.replies, captured.instance},
					proc(env: rawptr, reply: Encoded) {
						env := (^Env)(env)
						reply_sink_send(&env.replies, env.instance, reply)
					},
					proc(env: ^Env) {reply_sink_destroy(&env.replies)},
					captured.allocator,
				)
				captured.replies = {}
				host := tile_worker_host_make(captured.registry, replies, captured.allocator)
				captured.registry = nil
				defer tile_worker_host_destroy(&host)
				for {
					request := support.receiver_recv(captured.received) or_break
					tile_worker_host_handle(&host, request)
					free_all(context.temp_allocator)
				}
			}, proc(captured: ^Captures) {
				support.arc_release(captured.registry)
				reply_sink_destroy(&captured.replies)
				support.receiver_destroy(&captured.received)
			}, allocator), allocator)
	if err != platform.NO_ERROR {
		error := strings.builder_make(context.temp_allocator)
		support.write_rust_os_error(&error, i32(err))
		support.log_event(
			.Error,
			LOG_TARGET_GENERAL,
			"A tile worker's thread didn't start",
			{"instance", u64(instance)},
			{"error", strings.to_string(error)},
		)
		support.sender_destroy(&requests)
		return nil
	}
	return Worker_Thread{requests = requests, thread = joined_make(thread)}
}

@(private = "file", rodata)
thread_worker_instances_vtable := Worker_Instances_VTable {
	count   = thread_worker_instances_count,
	post    = thread_worker_instances_post,
	replace = thread_worker_instances_replace,
	destroy = thread_worker_instances_free,
}

@(private = "file")
thread_worker_instances_count :: proc(self: ^Worker_Instances) -> int {
	return len(container_of(self, Thread_Worker_Instances, "worker_instances").threads)
}

@(private = "file")
thread_worker_instances_post :: proc(self: ^Worker_Instances, instance: int, request: Encoded) {
	instances := container_of(self, Thread_Worker_Instances, "worker_instances")
	if thread, ok := &instances.threads[instance].?; ok {
		_ = support.sender_send(thread.requests, request)
	} else {
		request := request
		encoded_destroy(&request)
	}
}

@(private = "file")
thread_worker_instances_replace :: proc(self: ^Worker_Instances, instance: int) -> bool {
	instances := container_of(self, Thread_Worker_Instances, "worker_instances")
	fresh := thread_worker_instances_start(instance, instances.registry, &instances.replies, instances.allocator)
	slot := &instances.threads[instance]
	if previous, ok := &slot.?; ok {
		worker_thread_destroy(previous)
	}
	slot^ = fresh
	return fresh != nil
}

@(private = "file")
thread_worker_instances_free :: proc(self: ^Worker_Instances) {
	instances := container_of(self, Thread_Worker_Instances, "worker_instances")
	allocator := instances.allocator
	thread_worker_instances_destroy(instances)
	free(instances, allocator)
}
