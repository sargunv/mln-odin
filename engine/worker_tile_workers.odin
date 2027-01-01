package mln_engine

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// Where tiles' jobs run: the map side of the tile workers, behind one
// interface, `Tile_Workers`, with three transports. `Pool_Workers` runs jobs
// on the renderer's thread pool, `Inline_Workers` runs each inside
// `tile_workers_submit` (tests), and `Remote_Workers` (`worker_codec`) in other
// wasm instances, through bytes. Every transport sends its replies to the tile
// store's inbox. `Jobs` is the store's side of them: it bounds the jobs
// in flight on each lane, and remembers which lane last got each tile's
// data.

// One worker the jobs go to: one Web Worker, or the whole thread pool.
@(private)
Tile_Workers_Lane :: distinct int

// A reply's result, or its bytes, which only a reply its tile takes is
// decoded from. Free it with `reply_body_destroy`.
@(private)
Reply_Body :: union #no_nil {
	// From `support.process_allocator()`, as any thread sends a reply
	// (`Tile_Event`).
	^Job_Result, // Owned.
	Reply_Body_Encoded,
}

// A reply of a lane's worker instance, the `instance`th that lane had,
// whose body starts at `body` of its bytes.
@(private)
Reply_Body_Encoded :: struct {
	reply:    Encoded, // Owned.
	body:     int,
	instance: u64,
}

// Takes ownership of `result`.
@(private)
reply_body_result :: proc(result: Job_Result) -> Reply_Body {
	return new_clone(result, support.process_allocator())
}

@(private)
reply_body_destroy :: proc(self: ^Reply_Body) {
	switch &body in self {
	case ^Job_Result:
		job_result_destroy(body)
		free(body, support.process_allocator())
	case Reply_Body_Encoded:
		encoded_destroy(&body.reply)
	}
	self^ = {}
}

// The map side of the tile workers.
//
// Embedded in its implementation; free it with `tile_workers_destroy`.
@(private)
Tile_Workers :: struct {
	vtable: ^Tile_Workers_VTable,
}

@(private)
Tile_Workers_VTable :: struct {
	// Called once, before anything else, with the inbox of the store that takes
	// the workers, which it borrows. nil does nothing.
	connect:     proc(self: ^Tile_Workers, inbox: ^Inbox_Sender),
	lanes:       proc(self: ^Tile_Workers) -> int,
	// The most jobs `lane` takes at once: none for a lane that is gone.
	capacity:    proc(self: ^Tile_Workers, lane: Tile_Workers_Lane) -> int,
	// Whether the workers keep tile data, which a job can name instead of
	// carrying (the `Data_Key` of a `Data_Input`). nil means false.
	caches_data: proc(self: ^Tile_Workers) -> bool,
	// Starts `run` on `lane`; its reply, or the loss of the lane, goes to
	// `inbox`. Takes ownership of `run`; borrows `inbox`.
	submit:      proc(self: ^Tile_Workers, lane: Tile_Workers_Lane, run: Job_Run, inbox: ^Inbox_Sender),
	// Reads what a remote worker instance sent: the reply or lost lane it
	// makes, if any, which the caller owns. Events of other workers make none.
	// Takes ownership of `event`. nil: destroys it and makes none.
	receive:     proc(self: ^Tile_Workers, event: Remote_Event) -> (made: Tile_Event, ok: bool),
	// The result of a reply of `lane`, which the caller owns; `ok` is false for
	// one whose worker instance was lost since, which can't be read any more.
	// Takes ownership of `body`. nil: the result of a `^Job_Result`; an encoded
	// reply fails.
	decode:      proc(
		self: ^Tile_Workers,
		lane: Tile_Workers_Lane,
		body: Reply_Body,
		allocator: runtime.Allocator,
	) -> (
		result: Job_Result,
		ok: bool,
	),
	// The bytes sent to the workers and received from them so far. nil: none.
	bytes:       proc(self: ^Tile_Workers) -> (sent, received: u64),
	// Destroys the workers and frees them.
	destroy:     proc(self: ^Tile_Workers),
}

// Nil is allowed.
@(private)
tile_workers_destroy :: proc(self: ^Tile_Workers) {
	if self != nil {
		self.vtable.destroy(self)
	}
}

// Called once, before anything else, with the inbox of the store that
// takes the workers, which it borrows.
@(private)
tile_workers_connect :: proc(self: ^Tile_Workers, inbox: ^Inbox_Sender) {
	if self.vtable.connect != nil {
		self.vtable.connect(self, inbox)
	}
}

@(private)
tile_workers_lanes :: proc(self: ^Tile_Workers) -> int {
	return self.vtable.lanes(self)
}

// The most jobs `lane` takes at once: none for a lane that is gone.
@(private)
tile_workers_capacity :: proc(self: ^Tile_Workers, lane: Tile_Workers_Lane) -> int {
	return self.vtable.capacity(self, lane)
}

// Whether the workers keep tile data, which a job can name instead of
// carrying (the `Data_Key` of a `Data_Input`).
@(private)
tile_workers_caches_data :: proc(self: ^Tile_Workers) -> bool {
	return self.vtable.caches_data != nil && self.vtable.caches_data(self)
}

// Starts `run` on `lane`; its reply, or the loss of the lane, goes to
// `inbox`. Takes ownership of `run`; borrows `inbox`.
@(private)
tile_workers_submit :: proc(self: ^Tile_Workers, lane: Tile_Workers_Lane, run: Job_Run, inbox: ^Inbox_Sender) {
	self.vtable.submit(self, lane, run, inbox)
}

// Reads what a remote worker instance sent: the reply or lost lane it
// makes, if any, which the caller owns. Events of other workers make none.
// Takes ownership of `event`.
@(private)
tile_workers_receive :: proc(self: ^Tile_Workers, event: Remote_Event) -> (made: Tile_Event, ok: bool) {
	if self.vtable.receive == nil {
		event := event
		remote_event_destroy(&event)
		return {}, false
	}
	return self.vtable.receive(self, event)
}

// The result of a reply of `lane`, which the caller owns; `ok` is false for one
// whose worker instance was lost since, which can't be read any more. Takes
// ownership of `body`. What decoding makes comes from `allocator`.
@(private)
tile_workers_decode :: proc(
	self: ^Tile_Workers,
	lane: Tile_Workers_Lane,
	body: Reply_Body,
	allocator := context.allocator,
) -> (
	result: Job_Result,
	ok: bool,
) {
	if self.vtable.decode != nil {
		return self.vtable.decode(self, lane, body, allocator)
	}
	body := body
	switch &reply in body {
	case ^Job_Result:
		result = reply^
		free(reply, support.process_allocator())
	case Reply_Body_Encoded:
		reply_body_destroy(&body)
		result = job_result_failed(mln_style.error_failed("an encoded reply"), allocator)
	}
	return result, true
}

// The bytes sent to the workers and received from them so far.
@(private)
tile_workers_bytes :: proc(self: ^Tile_Workers) -> (sent, received: u64) {
	if self.vtable.bytes == nil {
		return 0, 0
	}
	return self.vtable.bytes(self)
}

// The `done` of a job on `lane`: sends its reply to `inbox`, which it takes
// ownership of. Returns a task from `allocator`.
@(private = "file", require_results)
send_reply :: proc(
	lane: Tile_Workers_Lane,
	inbox: Inbox_Sender,
	allocator: runtime.Allocator,
) -> support.Task(Run_Job_Done) {
	Captures :: struct {
		lane:  Tile_Workers_Lane,
		inbox: Inbox_Sender, // Owned.
	}
	return support.task_make(Captures{lane, inbox}, proc(captured: ^Captures, done: Run_Job_Done) {
			inbox_sender_send(
				&captured.inbox,
				Tile_Event_Reply {
					lane = captured.lane,
					id = done.reply.id,
					body = reply_body_result(done.reply.result),
					times = done.times,
				},
			)
		}, proc(captured: ^Captures) {inbox_sender_destroy(&captured.inbox)}, allocator)
}

// The jobs whose discovery `Pool_Workers` keep for their resume.
@(private = "file")
MEMO_JOBS :: 64

// The renderer's thread pool, as one lane with one queue.
//
// Free one held by value with `pool_workers_destroy`.
@(private)
Pool_Workers :: struct {
	tile_workers: Tile_Workers,
	pool:         Task_Group, // Owned.
	memo:         ^Discovery_Memo, // Strong.
	capacity:     int,
	// The jobs' and their replies', and that of `pool_workers_create`.
	allocator:    runtime.Allocator,
}

// Workers on `pool` that take `capacity` jobs at once. Takes ownership of
// `pool`. Returns memory from `allocator`, which the jobs on the pool's threads
// and their replies also allocate from: it must outlive them. Free with
// `pool_workers_destroy`.
@(private, require_results)
pool_workers_make :: proc(pool: Task_Group, capacity: int, allocator := context.allocator) -> Pool_Workers {
	// Enough for the labelled tiles of a view that wait for glyphs.
	memo := support.arc_create(discovery_memo_make(MEMO_JOBS, allocator), discovery_memo_destroy, allocator)
	return {
		tile_workers = {vtable = &pool_workers_vtable},
		pool = pool,
		memo = memo,
		capacity = capacity,
		allocator = allocator,
	}
}

// Moves `workers`, which it takes ownership of, to memory from their
// `allocator`. Free it with `tile_workers_destroy`.
@(private, require_results)
pool_workers_create :: proc(workers: Pool_Workers) -> ^Tile_Workers {
	return &new_clone(workers, workers.allocator).tile_workers
}

// The jobs that are queued still run.
@(private)
pool_workers_destroy :: proc(self: ^Pool_Workers) {
	task_group_destroy(&self.pool)
	support.arc_release(self.memo)
	self^ = {}
}

@(private = "file", rodata)
pool_workers_vtable := Tile_Workers_VTable {
	lanes    = pool_workers_lanes,
	capacity = pool_workers_capacity,
	submit   = pool_workers_submit,
	destroy  = pool_workers_free,
}

@(private = "file")
pool_workers_lanes :: proc(self: ^Tile_Workers) -> int {
	return 1
}

@(private = "file")
pool_workers_capacity :: proc(self: ^Tile_Workers, _: Tile_Workers_Lane) -> int {
	return container_of(self, Pool_Workers, "tile_workers").capacity
}

@(private = "file")
pool_workers_submit :: proc(self: ^Tile_Workers, lane: Tile_Workers_Lane, run: Job_Run, inbox: ^Inbox_Sender) {
	Captures :: struct {
		run:       Job_Run, // Owned; zero once it runs.
		memo:      ^Discovery_Memo, // Strong.
		lane:      Tile_Workers_Lane,
		inbox:     Inbox_Sender, // Owned; zero once the job runs.
		allocator: runtime.Allocator,
	}
	workers := container_of(self, Pool_Workers, "tile_workers")
	captures := Captures {
		run       = run,
		memo      = support.arc_clone(workers.memo),
		lane      = lane,
		inbox     = inbox_sender_clone(inbox),
		allocator = workers.allocator,
	}
	task_group_spawn(&workers.pool, support.job_make(captures, proc(captured: ^Captures) {
				allocator := captured.allocator
				done := send_reply(captured.lane, captured.inbox, allocator)
				captured.inbox = {}
				if sync.atomic_load_explicit(&captured.run.superseded.superseded, .Relaxed) {
					result := job_result_failed(mln_style.error_failed("superseded"), allocator)
					support.task_run(&done, Run_Job_Done{{id = captured.run.id, result = result}, {}})
					return
				}
				run := captured.run
				captured.run = {}
				run_job(run, nil, captured.memo, done, allocator)
			}, proc(captured: ^Captures) {
				job_run_destroy(&captured.run)
				support.arc_release(captured.memo)
				inbox_sender_destroy(&captured.inbox)
			}, workers.allocator))
}

@(private = "file")
pool_workers_free :: proc(self: ^Tile_Workers) {
	workers := container_of(self, Pool_Workers, "tile_workers")
	allocator := workers.allocator
	pool_workers_destroy(workers)
	free(workers, allocator)
}

// Runs each job inside `tile_workers_submit`, on the calling thread. Natively
// every job replies before that returns; on the web, an image decode replies
// later.
@(private)
Inline_Workers :: struct {
	tile_workers: Tile_Workers,
	allocator:    runtime.Allocator, // The workers', and the replies'.
}

// Returns memory from `allocator`, which its jobs' replies also come from. Free
// it with `tile_workers_destroy`.
@(private, require_results)
inline_workers_create :: proc(allocator := context.allocator) -> ^Tile_Workers {
	workers := new(Inline_Workers, allocator)
	workers^ = {
		tile_workers = {vtable = &inline_workers_vtable},
		allocator = allocator,
	}
	return &workers.tile_workers
}

// Runs `run` now and returns its reply. On the web, an image decode
// answers later: its reply here is `Job_Result_Failed`. Takes ownership of `run`.
// Returns memory from `allocator`; free the reply with `job_reply_destroy`.
@(private, require_results)
inline_workers_run :: proc(run: Job_Run, allocator := context.allocator) -> Job_Reply {
	id := run.id
	sender, receiver := support.channel_make(Job_Reply, job_reply_destroy, allocator)
	defer support.receiver_destroy(&receiver)
	run_job(run, nil, nil, support.task_make(sender, proc(sender: ^support.Sender(Job_Reply), done: Run_Job_Done) {
				_ = support.sender_send(sender^, done.reply)
			}, proc(sender: ^support.Sender(Job_Reply)) {support.sender_destroy(sender)}, allocator), allocator)
	reply, ok, _ := support.receiver_try_recv(receiver)
	if !ok {
		reply = {
			id     = id,
			result = job_result_failed(mln_style.error_failed("no reply"), allocator),
		}
	}
	return reply
}

@(private = "file", rodata)
inline_workers_vtable := Tile_Workers_VTable {
	lanes    = inline_workers_lanes,
	capacity = inline_workers_capacity,
	submit   = inline_workers_submit,
	destroy  = inline_workers_free,
}

@(private = "file")
inline_workers_lanes :: proc(self: ^Tile_Workers) -> int {
	return 1
}

@(private = "file")
inline_workers_capacity :: proc(self: ^Tile_Workers, _: Tile_Workers_Lane) -> int {
	return max(int)
}

@(private = "file")
inline_workers_submit :: proc(self: ^Tile_Workers, lane: Tile_Workers_Lane, run: Job_Run, inbox: ^Inbox_Sender) {
	allocator := container_of(self, Inline_Workers, "tile_workers").allocator
	run_job(run, nil, nil, send_reply(lane, inbox_sender_clone(inbox), allocator), allocator)
}

@(private = "file")
inline_workers_free :: proc(self: ^Tile_Workers) {
	workers := container_of(self, Inline_Workers, "tile_workers")
	free(workers, workers.allocator)
}

// The most data keys whose lane `Jobs` remembers; past it, it forgets
// them all, which costs only the data crossing again.
@(private = "file")
MAX_HINTS :: 4096

// The tile store's side of its workers: the jobs in flight, by the lane
// they went to, and where each tile's data last went. Free it with
// `jobs_destroy`.
@(private)
Jobs :: struct {
	workers:   ^Tile_Workers, // Owned.
	in_flight: map[Job_Id]Tile_Workers_Lane, // Owned.
	hints:     map[Data_Key]Tile_Workers_Lane, // Owned.
	stats:     Job_Stats,
}

// What the jobs did, for the debug log.
@(private = "file")
Job_Stats :: struct {
	submitted:  u64,
	received:   u64,
	needs_deps: u64,
	needs_data: u64,
	discover:   time.Duration,
	build:      time.Duration,
}

// The jobs of `workers`, whose replies go to `inbox`, which it borrows. Takes
// ownership of `workers`. Returns memory from `allocator`; free it with
// `jobs_destroy`.
@(private, require_results)
jobs_make :: proc(workers: ^Tile_Workers, inbox: ^Inbox_Sender, allocator := context.allocator) -> Jobs {
	tile_workers_connect(workers, inbox)
	return {
		workers = workers,
		in_flight = make(map[Job_Id]Tile_Workers_Lane, allocator),
		hints = make(map[Data_Key]Tile_Workers_Lane, allocator),
	}
}

@(private)
jobs_destroy :: proc(self: ^Jobs) {
	tile_workers_destroy(self.workers)
	delete(self.in_flight)
	delete(self.hints)
	self^ = {}
}

// Replaces the workers. The jobs in flight on the previous ones are
// lost: their replies, if they come, find no job of these workers. Takes
// ownership of `workers`; borrows `inbox`.
@(private)
jobs_set_workers :: proc(self: ^Jobs, workers: ^Tile_Workers, inbox: ^Inbox_Sender) {
	tile_workers_connect(workers, inbox)
	tile_workers_destroy(self.workers)
	self.workers = workers
	clear(&self.in_flight)
	clear(&self.hints)
}

when ODIN_TEST {
	// Whether no job is in flight.
	@(private)
	jobs_is_idle :: proc(self: ^Jobs) -> bool {
		return len(self.in_flight) == 0
	}
}

// Takes note of the reply to job `id`; returns whether the job was in
// flight on these workers.
@(private)
jobs_replied :: proc(self: ^Jobs, id: ^Job_Id, times: Job_Times) -> bool {
	if id^ not_in self.in_flight {
		return false
	}
	delete_key(&self.in_flight, id^)
	self.stats.received += 1
	self.stats.discover += times.discover
	self.stats.build += times.build
	return true
}

// Hands the workers what a remote worker instance sent; returns the
// reply or lost lane it makes, if any, which the caller owns. Takes ownership of
// `event`.
@(private)
jobs_receive :: proc(self: ^Jobs, event: Remote_Event) -> (made: Tile_Event, ok: bool) {
	return tile_workers_receive(self.workers, event)
}

// Forgets `lane`'s jobs and the data it had: its worker is gone.
@(private)
jobs_lost :: proc(self: ^Jobs, lane: Tile_Workers_Lane) {
	// A map can't lose entries while it is iterated.
	remove_lane :: proc(lanes: ^map[$K]Tile_Workers_Lane, lane: Tile_Workers_Lane) {
		lost := make([dynamic]K, context.temp_allocator)
		for key, on in lanes {
			if on == lane {
				append(&lost, key)
			}
		}
		for key in lost {
			delete_key(lanes, key)
		}
	}
	remove_lane(&self.in_flight, lane)
	remove_lane(&self.hints, lane)
}

// The result of a reply of `lane`, which the caller owns; `ok` is false if it
// can't be read since its worker was lost. Takes ownership of `body`. What
// decoding makes comes from `allocator`.
@(private)
jobs_decode :: proc(
	self: ^Jobs,
	lane: Tile_Workers_Lane,
	body: Reply_Body,
	allocator := context.allocator,
) -> (
	result: Job_Result,
	ok: bool,
) {
	result = tile_workers_decode(self.workers, lane, body, allocator) or_return
	switch _ in result {
	case Dependencies:
		self.stats.needs_deps += 1
	case Job_Result_Needs_Data:
		self.stats.needs_data += 1
	case Layout_Output, Raster_Image, DEM_Data, Decoded_Resource, Sprite_Output, Job_Result_Failed:
	}
	return result, true
}

@(private = "file")
jobs_in_flight :: proc(self: ^Jobs, lane: Tile_Workers_Lane) -> int {
	count := 0
	for _, in_flight in self.in_flight {
		if in_flight == lane {
			count += 1
		}
	}
	return count
}

@(private = "file")
jobs_has_room :: proc(self: ^Jobs, lane: Tile_Workers_Lane) -> bool {
	return jobs_in_flight(self, lane) < tile_workers_capacity(self.workers, lane)
}

// The lane for a job on data `key`, and whether the job can name the data
// rather than carry it: the lane that last got the data while it has room, or
// else the least loaded lane with room, which then becomes the data's lane.
// `ok` is false if no lane has room. `full` asks for a lane that gets the data.
@(private)
jobs_place :: proc(self: ^Jobs, key: Data_Key, full: bool) -> (lane: Tile_Workers_Lane, cached: bool, ok: bool) {
	if tile_workers_caches_data(self.workers) && !full {
		if hint, found := self.hints[key]; found && jobs_has_room(self, hint) {
			return hint, true, true
		}
	}
	lane = jobs_lane(self) or_return
	if !tile_workers_caches_data(self.workers) {
		return lane, false, true
	}
	if len(self.hints) >= MAX_HINTS {
		clear(&self.hints)
	}
	self.hints[key] = lane
	return lane, false, true
}

// Forgets which lane got data `key`, which a worker there lacked.
@(private)
jobs_forget :: proc(self: ^Jobs, key: Data_Key) {
	delete_key(&self.hints, key)
}

// Whether `lane` already caches `key`; records `(key, lane)` if not.
@(private)
jobs_is_cached_on :: proc(self: ^Jobs, key: Data_Key, lane: Tile_Workers_Lane) -> bool {
	if !tile_workers_caches_data(self.workers) {
		return false
	}
	if hint, found := self.hints[key]; found && hint == lane {
		return true
	}
	if len(self.hints) >= MAX_HINTS {
		clear(&self.hints)
	}
	self.hints[key] = lane
	return false
}

// The least loaded lane with room, for a job that carries all it
// reads; not ok if no lane has room.
@(private)
jobs_lane :: proc(self: ^Jobs) -> (least: Tile_Workers_Lane, ok: bool) {
	least_in_flight := 0
	lanes := tile_workers_lanes(self.workers)
	for index in 0 ..< lanes {
		lane := Tile_Workers_Lane(index)
		if !jobs_has_room(self, lane) {
			continue
		}
		in_flight := jobs_in_flight(self, lane)
		if !ok || in_flight < least_in_flight {
			least, least_in_flight, ok = lane, in_flight, true
		}
	}
	return
}

// Starts `run` on `lane`; its reply goes to `inbox`. Takes ownership of `run`;
// borrows `inbox`.
@(private)
jobs_submit :: proc(self: ^Jobs, lane: Tile_Workers_Lane, run: Job_Run, inbox: ^Inbox_Sender) {
	self.stats.submitted += 1
	self.in_flight[run.id] = lane
	tile_workers_submit(self.workers, lane, run, inbox)
}

// Logs what the jobs did, for `dump_debug_logs`.
@(private)
jobs_log_stats :: proc(self: ^Jobs) {
	share :: proc(part, whole: u64) -> f64 {
		return 0.0 if whole == 0 else f64(part) * 100.0 / f64(whole)
	}
	stats := self.stats
	if stats.submitted == 0 {
		return
	}
	sent, got := tile_workers_bytes(self.workers)
	layout := stats.discover + stats.build
	discover_share :=
		0.0 if layout == 0 else time.duration_seconds(stats.discover) * 100.0 / time.duration_seconds(layout)
	line := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(
		&line,
		"tile jobs: %d submitted, %d replied, %.1f%% NeedsDeps, %.1f%% NeedsData, discovery %.1f%% of %.1f ms layout", // lint: fmt-verb (finite values)
		stats.submitted,
		stats.received,
		share(stats.needs_deps, stats.received),
		share(stats.needs_data, stats.received),
		discover_share,
		time.duration_seconds(layout) * 1000.0,
	)
	if sent > 0 || got > 0 {
		fmt.sbprintf(
			&line,
			", %d B sent and %d B received per job",
			sent / stats.submitted,
			got / max(stats.received, 1),
		)
	}
	support.log_event(.Info, LOG_TARGET_TIMING, "Tile job timing", {"summary", support.Str(strings.to_string(line))})
}
