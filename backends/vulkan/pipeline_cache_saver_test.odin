#+test
package mln_backends_vulkan

import "core:sync"
import "core:testing"
import "core:time"
import "mln:support"
import "mln:support/testkit"

// A saver's thread is detached, and may free a job after the test that scheduled it
// has ended: these tests allocate from the process's allocator, not from their own.

// Longer than any test runs: a job scheduled this late never runs in one.
@(private = "file")
NEVER :: time.Hour

@(private = "file")
Message :: struct {
	sender: support.Sender(string), // Owned.
	text:   string,
}

@(private = "file")
sender_job :: proc(sender: support.Sender(string), text: string) -> support.Job {
	return support.job_make(Message{support.sender_clone(sender), text}, proc(message: ^Message) {
		support.sender_send(message.sender, message.text)
	}, proc(message: ^Message) {
		support.sender_destroy(&message.sender)
	})
}

@(private = "file")
expect_received :: proc(t: ^testing.T, receiver: support.Receiver(string), want: string, loc := #caller_location) {
	message, ok := support.receiver_recv(receiver)
	testing.expect(t, ok, loc = loc)
	testing.expect_value(t, message, want, loc)
}

@(test)
pipeline_cache__saver__tests__a_job_runs_once_its_delay_passes_without_another_schedule :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	saver, ok := saver_create()
	if !testing.expect(t, ok) do return
	defer saver_destroy(saver)
	sender, receiver := support.channel_make(string)
	defer support.receiver_destroy(&receiver)
	defer support.sender_destroy(&sender)
	saver_schedule(saver, 1, 0, sender_job(sender, "saved"))
	expect_received(t, receiver, "saved")
	// It ran, so nothing is pending.
	testing.expect(t, !saver_cancel(saver, 1))
}

@(test)
pipeline_cache__saver__tests__a_schedule_replaces_the_pending_job_of_its_id :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	saver, ok := saver_create()
	if !testing.expect(t, ok) do return
	sender, receiver := support.channel_make(string)
	defer support.receiver_destroy(&receiver)
	saver_schedule(saver, 1, NEVER, sender_job(sender, "first"))
	saver_schedule(saver, 2, NEVER, sender_job(sender, "other"))
	saver_schedule(saver, 1, 0, sender_job(sender, "second"))
	expect_received(t, receiver, "second")
	testing.expect(t, saver_cancel(saver, 2), "the other ID's job is still pending")
	saver_destroy(saver)
	support.sender_destroy(&sender)
	_, received := support.receiver_recv(receiver)
	testing.expect(t, !received, "no other job ran")
}

@(test)
pipeline_cache__saver__tests__a_cancelled_job_never_runs :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	saver, ok := saver_create()
	if !testing.expect(t, ok) do return
	runs: int
	saver_schedule(saver, 1, NEVER, support.job_make(&runs, proc(runs: ^^int) {sync.atomic_add(runs^, 1)}))
	testing.expect(t, saver_cancel(saver, 1))
	testing.expect(t, !saver_cancel(saver, 1))
	saver_destroy(saver)
	testing.expect_value(t, sync.atomic_load(&runs), 0)
}

@(test)
pipeline_cache__saver__tests__a_cancel_returns_once_the_running_job_finishes :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	saver, ok := saver_create()
	if !testing.expect(t, ok) do return
	defer saver_destroy(saver)
	// Its thread releases the job, while this one waits in the cancel.
	releaser, releaser_ok := saver_create()
	if !testing.expect(t, releaser_ok) do return
	defer saver_destroy(releaser)
	Running :: struct {
		started, released: sync.Sema,
		finished:          int,
	}
	running: Running
	saver_schedule(saver, 1, 0, support.job_make(&running, proc(running: ^^Running) {
			sync.sema_post(&running^.started)
			sync.sema_wait(&running^.released)
			sync.atomic_store(&running^.finished, 1)
		}))
	sync.sema_wait(&running.started)
	saver_schedule(releaser, 1, 0, support.job_make(&running, proc(running: ^^Running) {
			sync.sema_post(&running^.released)
		}))
	testing.expect(t, !saver_cancel(saver, 1), "the job ran rather than staying pending")
	testing.expect_value(t, sync.atomic_load(&running.finished), 1)
	saver_cancel(releaser, 1)
}
