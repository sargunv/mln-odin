#+test
#+private file
package mln_support

import "base:runtime"
import "core:sync"
import "core:testing"
import "core:thread"
import "mln:support/testkit"

@(test)
port__task__runs_or_discards_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	count := 0
	run := job_make(&count, proc(c_: ^^int) {c_^^ += 1}, proc(c_: ^^int) {c_^^ += 10})
	job_run(&run)
	job_run(&run) // zero after running
	job_discard(&run)
	dropped := job_make(&count, proc(c_: ^^int) {c_^^ += 1}, proc(c_: ^^int) {c_^^ += 10})
	job_discard(&dropped)
	job_discard(&dropped)
	job_run(&dropped)
	testing.expect_value(t, count, 21)
	empty: Task(int)
	task_run(&empty, 1)
	task_discard(&empty)
}

Log :: struct {
	order: [dynamic]string, // Owned.
}

Captures :: struct {
	log:   ^Log,
	label: string, // Owned; the body may take it
}

@(test)
port__task__release_runs_after_the_body_and_skips_what_it_took :: proc(t: ^testing.T) {
	testkit.begin(t)
	log := Log{}
	defer delete(log.order)
	label := make([]u8, 1)
	label[0] = 'x'
	task := task_make(
	Captures{&log, string(label)},
	proc(c_: ^Captures, arg: int) {
		append(&c_.log.order, "run")
		delete(c_.label) // moved out and dropped in the body
		c_.label = ""
	},
	proc(c_: ^Captures) {
		append(&c_.log.order, "release")
		delete(c_.label)
	},
	)
	task_run(&task, 3)
	testing.expect_value(t, len(log.order), 2)
	testing.expect_value(t, log.order[0], "run")
	testing.expect_value(t, log.order[1], "release")
}

Slot :: struct {
	next:  ^Task(int),
	count: ^int,
}

@(test)
port__task__body_may_replace_its_own_slot :: proc(t: ^testing.T) {
	testkit.begin(t)
	count := 0
	slot: Task(int)
	slot = task_make(
	Slot{&slot, &count},
	proc(s: ^Slot, n: int) {
		s.count^ += n
		// The slot is already empty, so a re-armed task survives the run.
		s.next^ = task_make(s.count, proc(c_: ^^int, n: int) {c_^^ += n * 100})
	},
	)
	task_run(&slot, 1)
	testing.expect(t, slot.run != nil)
	task_run(&slot, 2)
	testing.expect_value(t, count, 201)
}

@(test)
port__task__runs_on_another_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	sum := 0
	task := task_make(&sum, proc(s: ^^int, n: int) {sync.atomic_add(s^, n)})
	th := thread.create_and_start_with_poly_data(&task, proc(task: ^Task(int)) {
		task_run(task, 5)
	})
	thread.join(th)
	thread.destroy(th)
	testing.expect_value(t, sync.atomic_load(&sum), 5)
}

@(test)
port__task__a_proc_without_captures_allocates_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	Call :: struct {
		count: ^int,
		n:     int,
	}
	@(static) jobs: int
	context.allocator = runtime.panic_allocator()
	count := 0
	task := task_from_proc(proc(call: Call) {call.count^ += call.n})
	task_run(&task, Call{&count, 5})
	task_run(&task, Call{&count, 5}) // zero after running
	testing.expect_value(t, count, 5)
	task = task_from_proc(proc(call: Call) {call.count^ += call.n})
	task_discard(&task)
	testing.expect(t, task.run == nil)
	job := job_from_proc(proc() {jobs += 1})
	job_run(&job)
	job_run(&job)
	testing.expect_value(t, jobs, 1)
}
