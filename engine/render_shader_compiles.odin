package mln_engine

import "core:sync"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:sys/platform"

// Where the renderer runs the compiles its backend starts ahead of the
// draws: a style's shaders on the renderer's pool (`mln_gfx.gpu_prepare_shader`),
// and a frame's new pipelines at once, before its passes
// (`mln_gfx.gpu_prepare_pipeline`, `run_now`).

// Runs a renderer's shader compiles on its pool, in a lane of their own,
// which shares the workers with the tiles' work, until the renderer goes:
// a compile that hasn't started by then doesn't run, and leaves its shader
// to the draw that makes it, if any.
//
// Free it with `shader_compiles_destroy`. It is a movable value.
@(private)
Shader_Compiles :: struct {
	lane: Task_Group, // Owned.
	live: ^Shader_Compiles_Live, // Strong.
}

// What `Shader_Compiles` and its queued compiles share: whether those may still
// run. Crosses threads.
@(private = "file")
Shader_Compiles_Live :: struct {
	using arc: support.Arc,
	live:      bool, // atomic
}

@(private = "file", require_results)
shader_compiles_live_create :: proc() -> ^Shader_Compiles_Live {
	return support.arc_create(Shader_Compiles_Live{live = true}, support.process_allocator())
}

// The captures of a queued compile.
@(private = "file")
Shader_Compiles_Spawn_Env :: struct {
	live: ^Shader_Compiles_Live, // Strong.
	job:  mln_gfx.Compile_Job, // Owned.
}

// Compiles that run on `pool`. The lane is from `allocator`; the live flag and
// the queued compiles are from `support.process_allocator()`, as a worker can
// drop them after the renderer went. Free it with `shader_compiles_destroy`.
@(private, require_results)
shader_compiles_make :: proc(pool: ^Pool, allocator := context.allocator) -> Shader_Compiles {
	return {lane = task_group_make(pool, allocator), live = shader_compiles_live_create()}
}

// Keeps the compiles that haven't started from running, as when the
// renderer goes: for a renderer whose GPU context went.
@(private)
shader_compiles_cancel_queued :: proc(self: ^Shader_Compiles) {
	sync.atomic_store_explicit(&self.live.live, false, .Release)
	support.arc_release(self.live)
	self.live = shader_compiles_live_create()
}

// Runs `job` on the pool. Takes ownership of `job`, which is discarded where
// it doesn't run.
@(private)
shader_compiles_spawn :: proc(self: ^Shader_Compiles, job: mln_gfx.Compile_Job) {
	run :: proc(c_: ^Shader_Compiles_Spawn_Env) {
		if sync.atomic_load_explicit(&c_.live.live, .Acquire) {
			support.job_run(&c_.job)
		}
	}
	release :: proc(c_: ^Shader_Compiles_Spawn_Env) {
		support.arc_release(c_.live)
		support.job_discard(&c_.job)
	}
	captures := Shader_Compiles_Spawn_Env {
		live = support.arc_clone(self.live),
		job  = job,
	}
	task_group_spawn(&self.lane, support.job_make(captures, run, release, support.process_allocator()))
}

// Keeps the compiles that haven't started from running.
@(private)
shader_compiles_destroy :: proc(self: ^Shader_Compiles) {
	if self.live == nil {
		return
	}
	sync.atomic_store_explicit(&self.live.live, false, .Release)
	task_group_destroy(&self.lane)
	support.arc_release(self.live)
	self^ = {}
}

// The most threads, besides the calling one, that `run_now` runs compiles
// on: more only add contention once the driver's cache is warm.
@(private = "file")
MAX_HELPERS :: 2

@(private = "file")
helpers: struct {
	once: sync.Once, // makes `pool`, from `support.process_allocator()`
	pool: Pool,
}

// The persistent display-priority pool of `run_now`, made at its first use.
@(private = "file")
helpers_pool :: proc() -> ^Pool {
	sync.once_do(
		&helpers.once,
		proc() {
			parallel := platform.processor_count()
			// The render thread waits on these helpers before the frame's
			// passes, so they share its display priority.
			helpers.pool = pool_with_priority(
				clamp(parallel - 1, 0, MAX_HELPERS),
				"mln-compile",
				.Display,
				support.process_allocator(),
			)
		},
	)
	return &helpers.pool
}

// Runs `jobs` and returns once they're done: compiles that a frame needs
// before its passes, such as its new pipelines'. Rather than queue them
// behind the pool's tile work, they run at once on a dedicated persistent
// display-priority pool of up to `MAX_HELPERS` threads plus the calling
// thread. Reusing persistent workers avoids OS thread churn on cold frames
// and avoids drivers that leak per-thread state on thread exit (such as the
// Android emulator's `vulkan.ranchu.so` `QemuPipeStream`). Without threads,
// as in the browser, they run on the calling thread.
//
// Takes ownership of `jobs`, the list included.
@(private)
run_now :: proc(jobs: [dynamic]mln_gfx.Compile_Job) {
	defer delete(jobs)
	if len(jobs) > 1 {
		pool := helpers_pool()
		if pool_threads(pool) > 0 && !pool_is_worker(pool) {
			group := task_group_make(pool, support.process_allocator())
			defer task_group_destroy(&group)
			for job in jobs {
				task_group_spawn(&group, job)
			}
			waited := task_group_wait(&group)
			assert(waited) // This thread is none of the pool's workers.
			return
		}
	}
	for &job in jobs {
		support.job_run(&job)
	}
}
