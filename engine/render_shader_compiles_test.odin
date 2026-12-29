#+test
#+private file
package mln_engine

import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"

// What a caller's jobs do. Its pointers borrow the test's stack: every job is
// done before its caller's `run_now` returns, and the test joins the callers.
Job :: struct {
	caller:    int,
	index:     int,
	completed: ^int, // atomic
	// Whether the simulated compile failure panics.
	panics:    bool,
}

Caller :: struct {
	caller:    int,
	completed: ^int, // atomic
	start:     ^sync.Barrier,
	panics:    bool,
}

// Two concurrent callers of `run_now` with four jobs each, of which one, the
// first caller's second job, fails. Returns how many completed.
run_concurrent_callers :: proc(panics: bool) -> int {
	completed := 0
	start: sync.Barrier
	sync.barrier_init(&start, 2)
	callers: [2]Caller
	threads: [2]^thread.Thread
	// Not the test's context, whose panic message the runner may lose: it ends
	// the child before it writes what it queued.
	for &running, caller in threads {
		callers[caller] = {
			caller    = caller,
			completed = &completed,
			start     = &start,
			panics    = panics,
		}
		running = thread.create_and_start_with_poly_data(&callers[caller], proc(caller: ^Caller) {
				sync.barrier_wait(caller.start)
				jobs := make([dynamic]mln_gfx.Compile_Job)
				for index in 0 ..< 4 {
					job := Job {
						caller    = caller.caller,
						index     = index,
						completed = caller.completed,
						panics    = caller.panics,
					}
					append(&jobs, support.job_make(job, proc(job: ^Job) {
							if job.caller == 0 && job.index == 1 {
								if job.panics {
									panic("simulated compile failure")
								}
								return
							}
							sync.atomic_add_explicit(job.completed, 1, .Relaxed)
						}))
				}
				run_now(jobs)
			}, init_context = support.thread_context(context.allocator))
	}
	for running in threads {
		thread.join(running)
		thread.destroy(running)
	}
	return sync.atomic_load_explicit(&completed, .Relaxed)
}

@(test)
render__shader_compiles__tests__run_now_completes_when_a_job_panics_and_under_concurrent_callers :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	if testkit.in_child_run() {
		// The panic ends the process here.
		testing.expect_value(t, run_concurrent_callers(panics = true), 7)
		return
	}
	// `run_now` completes the other jobs when one fails without a panic. A
	// panic ends the process, a child's here.
	testing.expect_value(t, run_concurrent_callers(panics = false), 7)

	run, ok := testkit.child_run(t, {#procedure})
	if !ok {
		return
	}
	testing.expectf(t, !run.exited || run.exit_code != 0, "the child passed:\n%s", run.output)
	testing.expectf(t, strings.contains(run.output, "simulated compile failure"), "the child printed:\n%s", run.output)
}

// What the compiles of the test below count: those that ran, and those whose
// captures were released, run or not.
Compile_Counts :: struct {
	ran:      int,
	released: int,
}

// A compile that adds itself to `counts`, which it borrows.
counted_compile :: proc(counts: ^Compile_Counts) -> mln_gfx.Compile_Job {
	return support.job_make(
		counts,
		proc(counts: ^^Compile_Counts) {counts^.ran += 1},
		proc(counts: ^^Compile_Counts) {counts^.released += 1},
	)
}

// A compile that hasn't started when the renderer goes, or when its GPU context
// went, doesn't run, and its captures are released once either way. The pool
// has no threads, so the compiles stay queued until `pool_run_all`.
@(test)
port__render__shader_compiles__queued_compiles_drop_unrun_with_the_renderer_or_its_context :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	counts: Compile_Counts
	compiles := shader_compiles_make(&pool_)

	shader_compiles_spawn(&compiles, counted_compile(&counts))
	pool_run_all(&pool_)
	testing.expect_value(t, counts, Compile_Counts{ran = 1, released = 1})

	// The context goes: what is queued doesn't run, what comes after does.
	shader_compiles_spawn(&compiles, counted_compile(&counts))
	shader_compiles_cancel_queued(&compiles)
	shader_compiles_spawn(&compiles, counted_compile(&counts))
	pool_run_all(&pool_)
	testing.expect_value(t, counts, Compile_Counts{ran = 2, released = 3})

	// The renderer goes, which leaves its lane's tasks queued.
	shader_compiles_spawn(&compiles, counted_compile(&counts))
	shader_compiles_destroy(&compiles)
	pool_run_all(&pool_)
	testing.expect_value(t, counts, Compile_Counts{ran = 2, released = 4})
}
