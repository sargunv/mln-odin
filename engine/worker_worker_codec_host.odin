package mln_engine

import "base:runtime"
import "core:sync"
import mln_style "mln:style"
import "mln:support"

// What one worker instance runs, behind bytes (worker_worker_codec.odin).
//
// A `Tile_Worker_Host` decodes the map side's frames. It runs each job as its
// frame arrives, one job per frame, and sends the reply back once the job
// answers: a layout before `tile_worker_host_handle` returns, an image decode
// when the platform's decoder answers, which in the browser is later. It keeps
// the tile data of the jobs in a cache of its own, which a later job can name
// instead of carrying the data. A job whose body it can't decode gets a
// `Job_Result_Failed` reply with the header's id, and a frame whose header it
// can't read an empty reply, which the map side takes as the instance lost.

// Where a host's replies go, encoded: back to the map side of its
// instance. Their payloads (pixels, vertices, indices) can be transferred
// there rather than copied.
//
// A strong reference, made by `support.arc_closure_create`. Each call owns its
// `reply`. Crosses threads.
@(private)
Replies :: ^support.Arc_Closure(proc(env: rawptr, reply: Encoded))

// What one worker instance runs. It holds a mutex, so it must not move once it
// handled a frame. Free it with `tile_worker_host_destroy`. Crosses threads.
Tile_Worker_Host :: struct {
	jobs_mutex: sync.Mutex,
	jobs:       Jobs, // guarded by jobs_mutex. Owned.
	// Shared with the replies of image decodes, which encode with it when
	// the decoder answers.
	codec:      ^Tile_Worker_Host_Codec, // Strong.
	replies:    Replies, // Strong.
	allocator:  runtime.Allocator, // The jobs' and their replies'.
}

// The codec that a host shares with the replies of its jobs. Crosses threads.
@(private = "file")
Tile_Worker_Host_Codec :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	codec:     Worker_Codec, // guarded by mutex. Owned.
}

@(private = "file")
tile_worker_host_codec_destroy :: proc(self: ^Tile_Worker_Host_Codec) {
	worker_codec_destroy(&self.codec)
}

// The jobs' side of an instance. Free it with `jobs_destroy`.
@(private = "file")
Jobs :: struct {
	cache: Data_Cache, // Owned.
	memo:  Discovery_Memo, // Owned.
}

@(private = "file")
jobs_destroy :: proc(self: ^Jobs) {
	data_cache_destroy(&self.cache)
	discovery_memo_destroy(&self.memo)
	self^ = {}
}

// A host that resolves the registrations its jobs name against
// `registry` and sends its replies to `replies`. `registry` must be
// filled by the same calls as the map side's. Its data cache keeps
// 32 MiB.
//
// Takes ownership of a strong reference to `registry` and of `replies`. The
// host's memory, that of its jobs and that of their replies come from
// `allocator`, on whichever thread it handles frames; free it with
// `tile_worker_host_destroy`.
@(require_results)
tile_worker_host_make :: proc(
	registry: ^Registry,
	replies: Replies,
	allocator := context.allocator,
) -> Tile_Worker_Host {
	return tile_worker_host_with_cache_bytes(registry, DEFAULT_DATA_CACHE_BYTES, replies, allocator)
}

// Like `tile_worker_host_make`, with a cache budget in estimated bytes.
// A tile larger than the budget stays until another tile takes its place.
@(require_results)
tile_worker_host_with_cache_bytes :: proc(
	registry: ^Registry,
	data_cache_bytes: int,
	replies: Replies,
	allocator := context.allocator,
) -> Tile_Worker_Host {
	return {
		jobs = {
			cache = data_cache_make(data_cache_bytes, allocator),
			// The labelled tiles of a view that resume here, about.
			memo  = discovery_memo_make(16, allocator),
		},
		codec = support.arc_create(
			Tile_Worker_Host_Codec{codec = worker_codec_make(registry, allocator)},
			tile_worker_host_codec_destroy,
			allocator,
		),
		replies = replies,
		allocator = allocator,
	}
}

tile_worker_host_destroy :: proc(self: ^Tile_Worker_Host) {
	jobs_destroy(&self.jobs)
	support.arc_release(self.codec)
	support.arc_release(self.replies)
	self^ = {}
}

// Runs the job in a frame from the map side, with the payloads it came
// with, and sends its reply. Takes ownership of `request`.
tile_worker_host_handle :: proc(self: ^Tile_Worker_Host, request: Encoded) {
	context.allocator = self.allocator // the job's
	Send :: struct {
		codec:     ^Tile_Worker_Host_Codec, // Strong.
		replies:   Replies, // Strong.
		allocator: runtime.Allocator,
	}
	request := request
	defer encoded_destroy(&request)
	id, body, ok := read_job_id(request.bytes[:])
	if !ok {
		tile_worker_host_lost(self, "a tile worker request without a job id")
		return
	}
	payloads := request.payloads
	request.payloads = nil
	sync.mutex_lock(&self.codec.mutex)
	job, err := worker_codec_decode_job(&self.codec.codec, body, payloads)
	sync.mutex_unlock(&self.codec.mutex)
	send := support.task_make(
	Send{support.arc_clone(self.codec), support.arc_clone(self.replies), self.allocator},
	proc(captured: ^Send, done: Run_Job_Done) {
		done := done
		defer job_reply_destroy(&done.reply)
		// Held until the reply is out: the replies go out in the order they are
		// encoded.
		sync.guard(&captured.codec.mutex)
		reply := worker_codec_encode_reply(&captured.codec.codec, &done.reply, &done.times, captured.allocator)
		closure := &captured.replies.closure
		closure.call(closure.env, reply)
	},
	proc(captured: ^Send) {
		support.arc_release(captured.codec)
		support.arc_release(captured.replies)
	},
	)
	if error, failed := err.?; failed {
		result := job_result_failed(mln_style.error_failedf("a tile worker request: %s", error))
		support.task_run(&send, Run_Job_Done{reply = {id = id, result = result}})
		return
	}
	sync.guard(&self.jobs_mutex)
	run := Job_Run {
		id         = id,
		job        = job,
		superseded = support.arc_create(In_Flight_Superseded{}),
	}
	run_job(run, &self.jobs.cache, &self.jobs.memo, send)
}

// Tells the map side that this instance can't go on: a frame it can't
// read leaves it out of step with the map side's tables.
@(private = "file")
tile_worker_host_lost :: proc(self: ^Tile_Worker_Host, error: string) {
	support.log_event(.Error, LOG_TARGET_GENERAL, "Not a tile worker request", {"error", error})
	self.replies.closure.call(self.replies.closure.env, Encoded{})
}
