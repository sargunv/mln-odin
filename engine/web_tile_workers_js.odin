package mln_engine// lint: os-token (only a browser has Web Workers)

import "base:runtime"
import "core:strings"

import "mln:support"
import web "mln:sys/web"

// The map side of tile workers in Web Workers: `Worker_Instances` whose other end,
// web_tile_worker_js.odin, is another instance of the module. web_tile_workers.js, whose
// functions a page calls, describes the messages between them.
//
// A module has one pool of Web Workers. The maps' renderers share it, each through a
// session of its own with every Web Worker, so that each has its own shared tables and
// data cache there. A Web Worker whose module panicked is lost, as is one that sends what
// can't be read, or that a request can't be posted to: its jobs run again on the one that
// takes its place, except for the job that the module panicked in, which fails.

foreign import mln_js_tile_workers "mln_web"

@(private = "file", default_calling_convention = "contextless")
foreign mln_js_tile_workers {
	// The browser's logical processors.
	hardware_threads :: proc() -> i32 ---
	// Starts `worker`'s Web Worker, `spawn(instance)`. Returns why it can't, for
	// `support.js_text_take`, or nil.
	tile_worker_start :: proc(worker: ^Worker_Handle, spawn: web.Object, instance: i32) -> cstring ---
	// Terminates it, if it started.
	tile_worker_stop :: proc(worker: ^Worker_Handle) ---
	tile_worker_open :: proc(worker: ^Worker_Handle, session, data_cache_bytes: i32) ---
	tile_worker_close :: proc(worker: ^Worker_Handle, session: i32) ---
	// Posts the frame that `web_frame_add` added. False if it can't.
	tile_requests_post :: proc(worker: ^Worker_Handle, session: i32) -> b32 ---
}

// What a renderer's data caches keep in all of its Web Workers, and at least in each.
@(private = "file")
SHARED_CACHE_BYTES :: 32 << 20
@(private = "file")
MIN_CACHE_BYTES :: 4 << 20

// How the module starts its tile workers' Web Workers.
@(private = "file")
Pool_Config :: struct {
	count:            i32, // Negative for the default.
	// `spawn(instance)` returns a new `Worker`. The zero value for none.
	spawn:            web.Object, // Owned.
	data_cache_bytes: i32, // In each Web Worker, for a renderer. Negative for the default.
}

// Only the module's one thread reads and writes it.
@(private = "file")
pool := struct {
	config:       Pool_Config,
	// The Web Workers that new renderers share, which end with the last renderer that
	// has them.
	current:      support.Weak(Worker_Group),
	last_session: i32,
} {
	config = {count = -1, data_cache_bytes = -1},
}

// The Web Workers that started with one configuration.
@(private = "file")
Worker_Group :: struct {
	using arc:        support.Arc,
	spawn:            web.Object, // Owned.
	data_cache_bytes: i32,
	workers:          []^Worker_Handle, // Owned; each Strong.
}

// A Web Worker, terminated with the last reference. JavaScript knows it by its address.
@(private = "file")
Worker_Handle :: struct {
	using arc: support.Arc,
	group:     support.Weak(Worker_Group),
	instance:  int,
	// Those that are open here. They end before what they borrow does.
	sessions:  map[i32]^Worker_Session, // Owned; the sessions Borrowed.
}

// A renderer's connection to one Web Worker.
@(private = "file")
Worker_Session :: struct {
	id:          i32,
	instance:    int,
	worker:      ^Worker_Handle, // Strong; nil once closed.
	replies:     ^Reply_Sink, // Borrowed from the `Session_Instances`.
	// Whether the instance was reported lost, which happens once.
	lost:        bool,
	// Whether another Web Worker can do better: not where the module didn't start.
	replaceable: bool,
}

// A renderer's connections to the Web Workers of a group.
@(private = "file")
Session_Instances :: struct {
	worker_instances: Worker_Instances,
	group:            ^Worker_Group, // Strong.
	replies:          Reply_Sink, // Owned.
	sessions:         []Worker_Session, // Owned; it stays where it is.
	allocator:        runtime.Allocator,
}

// Tile workers for a renderer in the module's Web Workers, which start if none run. Their
// jobs name `registry`'s registrations. `ok` is false where none start, which leaves the
// tiles' jobs on the context's pool, in the pump's slices.
//
// Borrows `registry`. Returns memory from `allocator`; free it with
// `remote_workers_destroy`.
@(private, require_results)
web_tile_workers :: proc(registry: ^Registry, allocator := context.allocator) -> (workers: Remote_Workers, ok: bool) {
	group := support.weak_upgrade(pool.current)
	if group == nil {
		if pool.config.spawn == {} || pool.config.count == 0 {
			return {}, false
		}
		group = worker_group_start(pool.config)
		if group == nil {
			support.log_event(
				.Warn,
				LOG_TARGET_GENERAL,
				"The tile workers didn't start, so tiles load on the map's thread",
			)
			return {}, false
		}
		support.weak_release(&pool.current)
		pool.current = support.arc_downgrade(group)
	}
	Captures :: struct {
		group:     ^Worker_Group, // Strong; nil once the instances have it.
		allocator: runtime.Allocator,
	}
	start := support.task_make(Captures{group, allocator}, proc(captured: ^Captures, call: ^Start_Call) {
			call.instances = session_instances_create(captured.group, call.replies, captured.allocator)
			captured.group = nil
			call.replies = {}
		}, proc(captured: ^Captures) {
			support.arc_release(captured.group)
		}, allocator)
	return remote_workers_make(support.arc_clone(registry), start, allocator), true
}

// Starts the Web Workers of `config`, which it borrows. Returns nil if one doesn't start,
// and otherwise memory with one strong reference; release it with `support.arc_release`.
@(private = "file", require_results)
worker_group_start :: proc(config: Pool_Config) -> ^Worker_Group {
	allocator := support.process_allocator()
	count := config.count if config.count >= 0 else clamp(hardware_threads() - 1, 1, 4)
	bytes := config.data_cache_bytes
	if bytes < 0 {
		bytes = max(SHARED_CACHE_BYTES / count, MIN_CACHE_BYTES)
	}
	group := support.arc_create(
		Worker_Group {
			spawn = web.object_clone(config.spawn),
			data_cache_bytes = bytes,
			workers = make([]^Worker_Handle, int(count), allocator),
		},
		worker_group_destroy,
		allocator,
	)
	for &worker, instance in group.workers {
		worker = worker_handle_start(group, instance)
		if worker == nil {
			support.arc_release(group)
			return nil
		}
	}
	return group
}

@(private = "file")
worker_group_destroy :: proc(self: ^Worker_Group) {
	for worker in self.workers {
		support.arc_release(worker)
	}
	delete(self.workers, support.process_allocator())
	web.object_destroy(&self.spawn)
}

// Puts a new Web Worker in the place of `lost`, which the renderers that still have it
// are told, unless one has already. Returns a new strong reference to the one that is in
// its place, or nil if none starts.
@(private = "file", require_results)
worker_group_replace :: proc(self: ^Worker_Group, lost: ^Worker_Handle) -> ^Worker_Handle {
	slot := &self.workers[lost.instance]
	if slot^ == lost {
		fresh := worker_handle_start(self, lost.instance)
		if fresh == nil {
			return nil
		}
		slot^ = fresh
		worker_handle_lose_sessions(lost)
		support.arc_release(lost)
	}
	return support.arc_clone(slot^)
}

// Starts a Web Worker, or logs why it can't. Returns nil or a strong reference; release it
// with `support.arc_release`.
@(private = "file", require_results)
worker_handle_start :: proc(group: ^Worker_Group, instance: int) -> ^Worker_Handle {
	allocator := support.process_allocator()
	worker := support.arc_create(
		Worker_Handle {
			group = support.arc_downgrade(group),
			instance = instance,
			sessions = make(map[i32]^Worker_Session, allocator),
		},
		worker_handle_destroy,
		allocator,
	)
	if error, failed := support.js_text_take(tile_worker_start(worker, group.spawn, i32(instance)), allocator);
	   failed {
		defer delete(error, allocator)
		support.log_event(
			.Error,
			LOG_TARGET_GENERAL,
			"A tile worker didn't start",
			{"instance", u64(instance)},
			{"error", error},
		)
		support.arc_release(worker)
		return nil
	}
	return worker
}

@(private = "file")
worker_handle_destroy :: proc(self: ^Worker_Handle) {
	tile_worker_stop(self)
	delete(self.sessions)
	support.weak_release(&self.group)
}

// Reports it lost to each renderer that has it.
@(private = "file")
worker_handle_lose_sessions :: proc(self: ^Worker_Handle) {
	for _, session in self.sessions {
		worker_session_lose(session)
	}
}

// Opens a session with `worker`, a strong reference that it takes ownership of. `self`
// stays where it is until it is closed.
@(private = "file")
worker_session_open :: proc(
	self: ^Worker_Session,
	worker: ^Worker_Handle,
	replies: ^Reply_Sink,
	data_cache_bytes: i32,
) {
	pool.last_session += 1
	self^ = {
		id          = pool.last_session,
		instance    = worker.instance,
		worker      = worker,
		replies     = replies,
		replaceable = true,
	}
	worker.sessions[self.id] = self
	tile_worker_open(worker, self.id, data_cache_bytes)
}

@(private = "file")
worker_session_close :: proc(self: ^Worker_Session) {
	if self.worker == nil {
		return
	}
	delete_key(&self.worker.sessions, self.id)
	tile_worker_close(self.worker, self.id)
	support.arc_release(self.worker)
	self.worker = nil
}

@(private = "file")
worker_session_lose :: proc(self: ^Worker_Session) {
	if !self.lost {
		self.lost = true
		reply_sink_lost(self.replies, self.instance)
	}
}

// Reports the instance lost as it ran `job`, which `error` ended.
@(private = "file")
worker_session_lose_on_job :: proc(self: ^Worker_Session, job: Job_Id, error: string) {
	if !self.lost {
		self.lost = true
		reply_sink_lost_on_job(self.replies, self.instance, job, error)
	}
}

@(private = "file", rodata)
session_instances_vtable := Worker_Instances_VTable {
	count   = session_instances_count,
	post    = session_instances_post,
	replace = session_instances_replace,
	destroy = session_instances_free,
}

// Opens a session with each Web Worker of `group`. Takes ownership of a strong reference
// to `group` and of `replies`. Returns memory from `allocator`; free it with
// `worker_instances_destroy`.
@(private = "file", require_results)
session_instances_create :: proc(
	group: ^Worker_Group,
	replies: Reply_Sink,
	allocator := context.allocator,
) -> ^Worker_Instances {
	self := new_clone(
		Session_Instances {
			worker_instances = {vtable = &session_instances_vtable},
			group = group,
			replies = replies,
			sessions = make([]Worker_Session, len(group.workers), allocator),
			allocator = allocator,
		},
		allocator,
	)
	for worker, i in group.workers {
		worker_session_open(&self.sessions[i], support.arc_clone(worker), &self.replies, group.data_cache_bytes)
	}
	return &self.worker_instances
}

@(private = "file")
session_instances_free :: proc(self: ^Worker_Instances) {
	instances := container_of(self, Session_Instances, "worker_instances")
	for &session in instances.sessions {
		worker_session_close(&session)
	}
	delete(instances.sessions, instances.allocator)
	reply_sink_destroy(&instances.replies)
	support.arc_release(instances.group)
	free(instances, instances.allocator)
}

@(private = "file")
session_instances_count :: proc(self: ^Worker_Instances) -> int {
	return len(container_of(self, Session_Instances, "worker_instances").sessions)
}

@(private = "file")
session_instances_post :: proc(self: ^Worker_Instances, instance: int, request: Encoded) {
	session := &container_of(self, Session_Instances, "worker_instances").sessions[instance]
	if session.worker == nil {
		request := request
		encoded_destroy(&request)
		return
	}
	web_frame_add(request)
	if !tile_requests_post(session.worker, session.id) {
		// Its jobs, which it never gets, go to another.
		worker_session_lose(session)
	}
}

@(private = "file")
session_instances_replace :: proc(self: ^Worker_Instances, instance: int) -> bool {
	instances := container_of(self, Session_Instances, "worker_instances")
	session := &instances.sessions[instance]
	if session.worker == nil || !session.replaceable {
		worker_session_close(session)
		return false
	}
	// This renderer knows already.
	session.lost = true
	worker := worker_group_replace(instances.group, session.worker)
	worker_session_close(session)
	if worker == nil {
		return false
	}
	worker_session_open(session, worker, &instances.replies, instances.group.data_cache_bytes)
	return true
}

// Sets how the Web Workers of the maps to come start. Takes ownership of `spawn`.
@(export, private = "file")
mln_js_tile_workers_configure :: proc "c" (count: i32, spawn: web.Object, data_cache_bytes: i32) {
	context = support.thread_context(support.process_allocator())
	web.object_destroy(&pool.config.spawn)
	pool.config = {count, spawn, data_cache_bytes}
	support.weak_release(&pool.current)
}

// A reply arrived, of `web_frame_take`'s arguments, or a message of another shape, which
// has no bytes.
@(export, private = "file")
mln_js_tile_worker_reply :: proc "c" (
	worker: ^Worker_Handle,
	id: i32,
	bytes_: [^]u8,
	size: i32,
	payloads: [^]Web_Frame_Payload,
	count: i32,
) {
	context = support.thread_context(support.process_allocator())
	reply := web_frame_take(bytes_, size, payloads, count)
	session, is_open := worker.sessions[id]
	if !is_open || session.lost {
		encoded_destroy(&reply)
		return
	}
	if _, _, _, ok := read_reply_header(reply.bytes[:]); !ok {
		encoded_destroy(&reply)
		support.log_event(
			.Error,
			LOG_TARGET_GENERAL,
			"A tile worker sent a malformed reply",
			{"instance", u64(worker.instance)},
		)
		worker_session_lose(session)
		return
	}
	reply_sink_send(session.replies, session.instance, reply)
}

// The Web Worker ended by itself, with `message`: if `at_start`, before its module ran,
// and otherwise as the module panicked. `header` is what `tile_job_began` had for the job of
// `job_session` that it panicked in, and has no bytes if it ran none. Takes ownership of
// `message` and `header`.
@(export, private = "file")
mln_js_tile_worker_failed :: proc "c" (
	worker: ^Worker_Handle,
	message: cstring,
	at_start: b32,
	job_session: i32,
	header: [^]u8,
	header_size: i32,
) {
	context = support.thread_context(support.process_allocator())
	error, _ := support.js_text_take(message)
	defer delete(error)
	header_bytes := support.js_bytes_take(header, header_size)
	defer delete(header_bytes)
	job, rest, has_job := read_job_id(header_bytes[:])
	has_job &&= len(rest) == 0
	detail := error
	if tile, is_tile := job_id_tile(job); has_job && is_tile {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "tile ")
		data_tile_id_format(&b, tile.id)
		strings.write_string(&b, ": ")
		strings.write_string(&b, error)
		detail = strings.to_string(b)
	}
	support.log_event(
		.Error,
		LOG_TARGET_GENERAL,
		"A tile worker failed",
		{"instance", u64(worker.instance)},
		{"error", detail},
	)
	for id, session in worker.sessions {
		session.replaceable = !at_start
		if has_job && id == job_session {
			worker_session_lose_on_job(session, job, detail)
		} else {
			worker_session_lose(session)
		}
	}
	free_all(context.temp_allocator)
}

@(export, private = "file")
mln_js_tile_worker_is_used :: proc "c" (worker: ^Worker_Handle) -> b32 {
	return len(worker.sessions) > 0
}

// The Web Worker, which renderers have, didn't answer a ping.
@(export, private = "file")
mln_js_tile_worker_restart :: proc "c" (worker: ^Worker_Handle) {
	context = support.thread_context(support.process_allocator())
	group := support.weak_upgrade(worker.group)
	if group == nil {
		return
	}
	defer support.arc_release(group)
	support.log_event(
		.Warn,
		LOG_TARGET_GENERAL,
		"A tile worker doesn't answer, so another takes its place",
		{"instance", u64(worker.instance)},
	)
	if fresh := worker_group_replace(group, worker); fresh != nil {
		support.arc_release(fresh)
	} else {
		worker_handle_lose_sessions(worker)
	}
}
