package mln_tools_bench

import "core:fmt"
import "core:time"

import mln_engine "mln:engine"
import "mln:support"

// The queue a thread that owns some state runs its work from
// (`mln_engine.Queue`): the runtime's thread takes an application's commands
// from one, and the online file source's thread keeps the deadlines of its
// requests in flight on one. What a task costs on its way through, apart
// from its own work.

@(private, rodata)
queue_scenarios := [?]Scenario {
	{
		name = "micro/queue/commands/small",
		kind = .Micro,
		question = "What does a command cost through a thread's queue and a turn of it, sent one per turn?",
		run = commands_small,
	},
	{
		name = "micro/queue/commands/large",
		kind = .Micro,
		question = "What does a command cost through a thread's queue and a turn of it, sent 256 per turn?",
		run = commands_large,
	},
	{
		name = "micro/queue/timers/small",
		kind = .Micro,
		question = "What do the deadlines of 64 requests in flight cost a thread's queue?",
		run = timers_small,
	},
	{
		name = "micro/queue/timers/large",
		kind = .Micro,
		question = "What do the deadlines of 4,096 requests in flight cost a thread's queue?",
		run = timers_large,
	},
}

// The commands the scenarios send, in turns of as many as each sends at
// once.
@(private = "file")
COMMANDS :: int(1 << 16)

// What a command carries here: a camera, as a command that moves the map
// does: its center's latitude and longitude, zoom, bearing and pitch.
@(private = "file")
Camera :: [5]f64

// Commands that each carry a camera, sent one at a time, each followed by
// a turn of the queue, as an application that moves the map once a frame
// does to the runtime's thread. The queue runs on the scenario's thread, so
// waking another thread isn't part of it.
@(private = "file")
commands_small :: proc(bench: ^Bench) {
	commands(bench, 1)
}

// `commands_small` with 256 commands sent before each turn, as an
// application that sets up a map in one go does.
@(private = "file")
commands_large :: proc(bench: ^Bench) {
	commands(bench, 256)
}

@(private = "file")
commands :: proc(bench: ^Bench, per_turn: int) {
	Env :: struct {
		queue:    mln_engine.Queue(Camera), // Owned.
		cameras:  [dynamic]Camera, // Owned.
		state:    Camera,
		per_turn: int,
	}
	env := Env {
		queue    = mln_engine.queue_make(Camera),
		per_turn = per_turn,
	}
	defer mln_engine.queue_destroy(&env.queue)
	random := Random(0xc0de)
	env.cameras = make([dynamic]Camera, 0, COMMANDS)
	defer delete(env.cameras)
	for _ in 0 ..< COMMANDS {
		camera: Camera
		camera[0] = random_range(&random, -85.0, 85.0)
		camera[1] = random_range(&random, -180.0, 180.0)
		camera[2] = random_range(&random, 0.0, 22.0)
		camera[3] = random_range(&random, 0.0, 360.0)
		camera[4] = random_range(&random, 0.0, 60.0)
		append(&env.cameras, camera)
	}
	// One measured part for all the turns: measuring a part has a cost of
	// its own, which would be most of a turn's.
	bench_measure(bench, proc(captures: ^Env) {
			rest := captures.cameras[:]
			for len(rest) > 0 {
				turn := rest[:min(captures.per_turn, len(rest))]
				rest = rest[len(turn):]
				for camera in turn {
					mln_engine.queue_post(
						&captures.queue,
						support.task_make(camera, proc(camera: ^Camera, state: ^Camera) {state^ = black_box(camera^)}),
					)
				}
				ensure(mln_engine.queue_run_once(&captures.queue, &captures.state), "the turn runs the commands")
			}
		}, &env)
	ensure(env.state == env.cameras[COMMANDS - 1], "the last command ran last")
	bench_per(bench, "command", u64(COMMANDS))
}

// The deadlines that the scenarios keep, in rounds of as many as are in
// flight at once.
@(private = "file")
TIMERS :: int(1 << 17)

// The deadlines of 64 requests in flight at once, as the online file
// source keeps them while a map loads a view: in each round, a timed task
// posted for each request for when its response expires, from a minute to
// a day ahead; half of them cancelled and posted again for another time, as
// when a revalidation answers; every eighth cancelled and posted again to
// run at once, as when a request is retried; one turn of the queue, which
// runs those; then every deadline left cancelled with its request.
@(private = "file")
timers_small :: proc(bench: ^Bench) {
	timers(bench, 64)
}

// `timers_small` with 4,096 requests in flight at once, as an offline
// download has.
@(private = "file")
timers_large :: proc(bench: ^Bench) {
	timers(bench, 4096)
}

@(private = "file")
timers :: proc(bench: ^Bench, in_flight: int) {
	Env :: struct {
		queue:     mln_engine.Queue(int), // Owned.
		fired:     int,
		expiries:  [dynamic]time.Duration, // Owned.
		in_flight: int,
	}
	env := Env {
		queue     = mln_engine.queue_make(int),
		in_flight = in_flight,
	}
	defer mln_engine.queue_destroy(&env.queue)
	random := Random(0x7173)
	rounds := TIMERS / in_flight
	// Two expiries for each deadline of each round: its first, and a later
	// one.
	env.expiries = make([dynamic]time.Duration, 0, 2 * TIMERS)
	defer delete(env.expiries)
	for _ in 0 ..< 2 * TIMERS {
		seconds := support.saturating_cast(i64, random_range(&random, 60.0, 86_400.0))
		append(&env.expiries, time.Duration(seconds) * time.Second)
	}
	// A task that counts itself. It captures nothing, so that it takes no
	// memory.
	fire :: proc() -> support.Task(^int) {
		return {run = proc(data: rawptr, fired: ^int) {fired^ += 1}}
	}
	// One measured part for all the rounds: measuring a part has a cost of
	// its own, which would be most of a round's.
	bench_measure(bench, proc(captures: ^Env) {
			queue_ := &captures.queue
			in_flight := captures.in_flight
			rest := captures.expiries[:]
			for len(rest) > 0 {
				expiries := rest[:2 * in_flight]
				rest = rest[2 * in_flight:]
				timers := make([dynamic]mln_engine.Timed_Task, 0, in_flight)
				defer delete(timers)
				for expiry in expiries[:in_flight] {
					append(&timers, mln_engine.queue_post_after(queue_, expiry, fire()))
				}
				for i := 0; i < in_flight; i += 2 {
					mln_engine.queue_cancel(queue_, timers[i])
					timers[i] = mln_engine.queue_post_after(queue_, expiries[in_flight + i], fire())
				}
				for i := 0; i < in_flight; i += 8 {
					mln_engine.queue_cancel(queue_, timers[i])
					timers[i] = mln_engine.queue_post_after(queue_, 0, fire())
				}
				mln_engine.queue_run_once(queue_, &captures.fired)
				for timer in timers {
					mln_engine.queue_cancel(queue_, timer)
				}
			}
		}, &env)
	expected := rounds * support.div_ceil(in_flight, 8)
	fmt.ensuref(env.fired == expected, "the retried deadlines pass, and only they: %d, not %d", env.fired, expected)
	_, waits := mln_engine.queue_next_deadline(&env.queue)
	ensure(!waits, "no deadline is left")
	bench_per(bench, "timer", u64(TIMERS))
}
