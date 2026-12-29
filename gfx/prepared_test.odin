#+test
#+private file
package mln_gfx

import "core:sync"
import "core:testing"
import "core:thread"
import "mln:support"
import "mln:support/testkit"

// Work that tells `ran_tx` it ran.
send_ran :: proc(ran_tx: support.Sender(struct {})) -> support.Task(^bool) {
	return support.task_make(ran_tx, proc(ran_tx: ^support.Sender(struct {}), out: ^bool) {
		out^ = support.sender_send(ran_tx^)
	}, proc(ran_tx: ^support.Sender(struct {})) {
		support.sender_destroy(ran_tx)
	})
}

@(test)
prepared__tests__a_take_after_the_job_returns_its_result :: proc(t: ^testing.T) {
	testkit.begin(t)
	prepared, job := prepared_make(support.task_from_proc(proc(out: ^int) {
			out^ = 7
		}), nil)
	support.job_run(&job)
	value, ok := prepared_take(prepared)
	testing.expect(t, ok && value == 7)
}

@(test)
prepared__tests__a_take_before_the_job_starts_claims_the_work :: proc(t: ^testing.T) {
	testkit.begin(t)
	ran_tx, ran_rx := support.channel_make(struct {})
	defer support.receiver_destroy(&ran_rx)
	prepared, job := prepared_make(send_ran(ran_tx), nil)
	_, ok := prepared_take(prepared)
	testing.expect_value(t, ok, false)
	support.job_run(&job)
	_, received, _ := support.receiver_try_recv(ran_rx)
	testing.expect(t, !received, "the job ran claimed work")
}

// The captures of the running job's work.
Running_Work :: struct {
	started_tx: support.Sender(struct {}),
	finish_rx:  support.Receiver(struct {}),
}

// What the taker thread takes, and its result.
Taker :: struct {
	prepared: Prepared(int),
	value:    int,
	ok:       bool,
}

@(test)
prepared__tests__a_take_waits_for_a_running_job :: proc(t: ^testing.T) {
	testkit.begin(t)
	started_tx, started_rx := support.channel_make(struct {})
	defer support.receiver_destroy(&started_rx)
	finish_tx, finish_rx := support.channel_make(struct {})
	defer support.sender_destroy(&finish_tx)
	work := support.task_make(Running_Work{started_tx, finish_rx}, proc(work: ^Running_Work, out: ^int) {
		support.sender_send(work.started_tx)
		support.receiver_recv(work.finish_rx)
		out^ = 3
	}, proc(work: ^Running_Work) {
		support.sender_destroy(&work.started_tx)
		support.receiver_destroy(&work.finish_rx)
	})
	prepared, job := prepared_make(work, nil)
	worker := thread.create_and_start_with_poly_data(&job, proc(job: ^Compile_Job) {
			support.job_run(job)
		}, init_context = context)
	_, started := support.receiver_recv(started_rx)
	testing.expect(t, started)
	taker := Taker {
		prepared = prepared,
	}
	taker_thread := thread.create_and_start_with_poly_data(&taker, proc(taker: ^Taker) {
			taker.value, taker.ok = prepared_take(taker.prepared)
		}, init_context = context)
	testing.expect(t, support.sender_send(finish_tx))
	thread.join(taker_thread)
	thread.destroy(taker_thread)
	testing.expect(t, taker.ok && taker.value == 3)
	thread.join(worker)
	thread.destroy(worker)
}

@(test)
prepared__tests__a_dropped_result_skips_its_job :: proc(t: ^testing.T) {
	testkit.begin(t)
	ran_tx, ran_rx := support.channel_make(struct {})
	defer support.receiver_destroy(&ran_rx)
	prepared, job := prepared_make(send_ran(ran_tx), nil)
	prepared_destroy(&prepared)
	support.job_run(&job)
	_, received, _ := support.receiver_try_recv(ran_rx)
	testing.expect(t, !received, "the job ran work no one takes")
}

// Counts the results `destroy_t` destroys and the works whose captures go.
Destroy_Counts :: struct {
	mutex:    sync.Mutex,
	results:  int, // guarded by mutex
	captures: int, // guarded by mutex
}

// Work that makes `Owned_Result{counts}` and counts the destruction of its captures.
counted_work :: proc(counts: ^Destroy_Counts) -> support.Task(^Owned_Result) {
	return support.task_make(counts, proc(counts: ^^Destroy_Counts, out: ^Owned_Result) {
		out^ = Owned_Result {
			counts = counts^,
			text   = make([]u8, 8),
		}
	}, proc(counts: ^^Destroy_Counts) {
		sync.mutex_lock(&counts^.mutex)
		counts^.captures += 1
		sync.mutex_unlock(&counts^.mutex)
	})
}

// A result that owns memory, which `destroy_owned_result` frees and counts.
Owned_Result :: struct {
	counts: ^Destroy_Counts,
	text:   []u8, // Owned.
}

destroy_owned_result :: proc(value: ^Owned_Result) {
	delete(value.text)
	sync.mutex_lock(&value.counts.mutex)
	value.counts.results += 1
	sync.mutex_unlock(&value.counts.mutex)
	value^ = {}
}

@(test)
port__prepared__drops_the_work_and_its_result_on_every_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	counts: Destroy_Counts

	// Done, then destroyed untaken: `destroy_t` drops the result.
	prepared, job := prepared_make(counted_work(&counts), destroy_owned_result)
	support.job_run(&job)
	prepared_destroy(&prepared)
	testing.expect_value(t, counts.results, 1)
	testing.expect_value(t, counts.captures, 1)

	// Done, then taken: the caller owns the result.
	prepared, job = prepared_make(counted_work(&counts), destroy_owned_result)
	support.job_run(&job)
	value, ok := prepared_take(prepared)
	testing.expect(t, ok)
	destroy_owned_result(&value)
	testing.expect_value(t, counts.results, 2)
	testing.expect_value(t, counts.captures, 2)

	// Destroyed while queued: the job skips the work and drops its captures.
	prepared, job = prepared_make(counted_work(&counts), destroy_owned_result)
	prepared_destroy(&prepared)
	support.job_run(&job)
	testing.expect_value(t, counts.results, 2)
	testing.expect_value(t, counts.captures, 3)

	// Taken while queued, then the job discarded unrun: the captures go.
	prepared, job = prepared_make(counted_work(&counts), destroy_owned_result)
	_, ok = prepared_take(prepared)
	testing.expect_value(t, ok, false)
	support.job_discard(&job)
	testing.expect_value(t, counts.results, 2)
	testing.expect_value(t, counts.captures, 4)

	// The job discarded unrun, then the result destroyed: the captures go.
	prepared, job = prepared_make(counted_work(&counts), destroy_owned_result)
	support.job_discard(&job)
	prepared_destroy(&prepared)
	testing.expect_value(t, counts.results, 2)
	testing.expect_value(t, counts.captures, 5)
}
