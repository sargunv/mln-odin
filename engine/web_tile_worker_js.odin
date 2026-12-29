package mln_engine// lint: os-token (only a browser has Web Workers)

import "core:time"

import "mln:support"

// The side of a Web Worker that runs tile workers: an instance of the module of its own,
// with a `Tile_Worker_Host` for each session that the map side opened
// (web_tile_workers_js.odin). web_tile_workers.js describes the messages between them, and
// has the script that runs such a Web Worker.
//
// A host runs a tile's job as its message arrives, one job per message, so the browser's
// event loop runs between jobs. The images of raster and raster-dem tiles decode in the
// browser's decoder, whose answer the job replies with later. A raster tile's reply has
// the decoded `ImageBitmap` itself, transferred. The replies go out from the pump's
// slices, in batches.

foreign import mln_js_tile_worker "mln_web"

@(private = "file", default_calling_convention = "contextless")
foreign mln_js_tile_worker {
	// Posts the frames that `web_frame_add` added. False if it can't, which it has told
	// the map side.
	tile_replies_post :: proc(session: i32) -> b32 ---
	tile_worker_pong :: proc(token: i32) ---
	// The job whose header (`job_header`) this is runs until `tile_job_ended`. If the module
	// panics meanwhile, it is the job that the map side is told of.
	tile_job_began :: proc(session: i32, header: [^]u8, size: i32) ---
	tile_job_ended :: proc() ---
}

// The tile workers of one session. It holds a `Tile_Worker_Host`, so it must not move.
@(private = "file")
Host_Session :: struct {
	host:    Tile_Worker_Host, // Owned.
	replies: ^Reply_Queue, // Strong.
	step:    Pump_Step, // Owned. It sends the replies.
}

// The replies since the last batch.
@(private = "file")
Reply_Queue :: struct {
	using arc: support.Arc,
	session:   i32,
	frames:    [dynamic]Encoded, // Owned.
}

// By their number. Only the module's one thread reads and writes it.
@(private = "file")
host_sessions: map[i32]^Host_Session

// Runs tile workers for the map side's session `session` until it closes, with caches of
// `data_cache_bytes`, which web_tile_workers.js's `serveTileWorkers` passes with it. An
// app's module exports a procedure that calls this. `registry` must be filled by the same
// calls as the map side's: a job that names a registration it lacks fails. Takes ownership
// of a strong reference to `registry`.
web_tile_worker_serve :: proc(session: i32, registry: ^Registry, data_cache_bytes: i32) {
	context.allocator = support.process_allocator()
	queue := support.arc_create(Reply_Queue{session = session}, proc(self: ^Reply_Queue) {
		support.destroy_list(&self.frames, encoded_destroy)
	})
	// The browser answers a decode outside a slice.
	send := support.arc_closure_create(support.arc_clone(queue), proc(env: rawptr, reply: Encoded) {
		append(&(^^Reply_Queue)(env)^.frames, reply)
		pump_wake()
	}, proc(env: ^^Reply_Queue) {
		support.arc_release(env^)
	})
	self := new_clone(
		Host_Session {
			host = tile_worker_host_with_cache_bytes(registry, int(data_cache_bytes), send),
			replies = queue,
			step = pump_add(support.closure_create(queue, proc(env: rawptr, deadline: time.Tick) -> bool {
						reply_queue_send((^^Reply_Queue)(env)^)
						return true
					})),
		},
	)
	if previous, is_open := host_sessions[session]; is_open {
		host_session_destroy(previous)
	}
	host_sessions[session] = self
}

@(private = "file")
host_session_destroy :: proc(self: ^Host_Session) {
	pump_step_destroy(&self.step)
	tile_worker_host_destroy(&self.host)
	support.arc_release(self.replies)
	free(self, support.process_allocator())
}

// Sends the replies since the last batch.
@(private = "file")
reply_queue_send :: proc(self: ^Reply_Queue) {
	if len(self.frames) == 0 {
		return
	}
	for reply in self.frames {
		web_frame_add(reply)
	}
	clear(&self.frames)
	if !tile_replies_post(self.session) {
		support.log_event(
			.Error,
			LOG_TARGET_GENERAL,
			"A tile worker's replies can't be posted",
			{"session", u64(self.session)},
		)
	}
}

// A request arrived, of `web_frame_take`'s arguments.
@(export, private = "file")
mln_js_tile_worker_request :: proc "c" (
	session: i32,
	bytes_: [^]u8,
	size: i32,
	payloads: [^]Web_Frame_Payload,
	count: i32,
) {
	context = support.thread_context(support.process_allocator())
	request := web_frame_take(bytes_, size, payloads, count)
	if self, is_open := host_sessions[session]; is_open {
		_, header, is_job := job_header(request.bytes[:])
		if is_job {
			tile_job_began(session, raw_data(header), i32(len(header)))
		}
		tile_worker_host_handle(&self.host, request)
		if is_job {
			tile_job_ended()
		}
	} else {
		encoded_destroy(&request)
	}
	free_all(context.temp_allocator)
}

// The map side is done with the session.
@(export, private = "file")
mln_js_tile_worker_close :: proc "c" (session: i32) {
	context = support.thread_context(support.process_allocator())
	if self, is_open := host_sessions[session]; is_open {
		delete_key(&host_sessions, session)
		host_session_destroy(self)
	}
}

// Answers from the pump's next slice, so that a pump that is stuck doesn't.
@(export, private = "file")
mln_js_tile_worker_ping :: proc "c" (token: i32) {
	context = support.thread_context(support.process_allocator())
	step := pump_add(support.closure_create(token, proc(env: rawptr, deadline: time.Tick) -> bool {
			tile_worker_pong((^i32)(env)^)
			return false
		}))
	pump_step_detach(&step)
}
