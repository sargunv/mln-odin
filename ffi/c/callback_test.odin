#+test
#+private file
package mln_ffi_c

import "core:fmt"
import "core:testing"
import "mln:support"
import "mln:support/testkit"

dispatch :: proc(queue_handle: mln_delivery_queue, loc := #caller_location) {
	status_ := _export_mln_delivery_queue_dispatch(queue_handle, nil)
	fmt.assertf(status_ == .OK, "mln_delivery_queue_dispatch(): %v", status_, loc = loc)
}

// A registration with the user data `h` of `log_`. Free it with
// `registration_destroy`.
handler_registration :: proc(log_: ^Log, queue_handle: mln_delivery_queue, loc := #caller_location) -> Registration {
	callback: struct{}
	_, registration, err := registration_make(
		"handler",
		Maybe(struct {})(callback),
		log_pointer(log_, 'h'),
		log_release,
		queue_handle,
	)
	fmt.assertf(err == nil, "the registration failed", loc = loc)
	return registration
}

// A call that logs `c` with its user data.
recording :: proc() -> support.Task(User_Data) {
	return support.task_from_proc(proc(user_data: User_Data) {
		log_record(user_data, 'c')
	})
}

// A wake that logs, with the user data `token` of `log_`. Free it with
// `wake_destroy`.
logged_wake :: proc(log_: ^Log, token: rune, queue_handle: mln_delivery_queue, loc := #caller_location) -> Wake {
	value, err := wake_make(
		&mln_wake {
			callback = log_wake,
			user_data = log_pointer(log_, token),
			release_user_data = log_release,
			queue = queue_handle,
		},
	)
	fmt.assertf(err == nil, "the wake failed", loc = loc)
	return value
}

@(test)
callback__tests__a_direct_registration_calls_now_and_releases_once_on_drop :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	registration := handler_registration(&log_, NULL)
	registration_accept(&registration)
	testing.expect(t, registration_deliver(&registration, recording()))
	testing.expect_value(t, log_take(&log_), "hc")
	registration_destroy(&registration)
	testing.expect_value(t, log_take(&log_), "hr")
}

@(test)
callback__tests__a_claim_releases_nothing_unless_committed :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	uncommitted := handler_registration(&log_, NULL)
	claim := registration_claim(&uncommitted)
	claim_destroy(&claim)
	registration_destroy(&uncommitted)
	testing.expect_value(t, log_take(&log_), "")
	committed := handler_registration(&log_, NULL)
	claim = registration_claim(&committed)
	claim_commit(&claim)
	registration_destroy(&committed)
	testing.expect_value(t, log_take(&log_), "hr")
}

@(test)
callback__tests__claimed_wakes_release_nothing_unless_committed :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	shared_wake :: proc(log_: ^Log, token: rune) -> ^Wake {
		return support.arc_create(logged_wake(log_, token, NULL), wake_destroy)
	}
	dropped := [2]^Wake{shared_wake(&log_, 'a'), shared_wake(&log_, 'b')}
	claims := [2]Wake_Claim{wake_claim_shared(dropped[0]), wake_claim_shared(dropped[1])}
	for wake in dropped {
		support.arc_release(wake)
	}
	support.destroy_all(claims[:], wake_claim_destroy)
	testing.expect_value(t, log_take(&log_), "")
	committed := [2]^Wake{shared_wake(&log_, 'c'), shared_wake(&log_, 'd')}
	claims = {wake_claim_shared(committed[0]), wake_claim_shared(committed[1])}
	for wake in committed {
		support.arc_release(wake)
	}
	testing.expect_value(t, log_take(&log_), "")
	for &claim in claims {
		wake_claim_commit(&claim)
	}
	testing.expect_value(t, log_take(&log_), "crdr")
}

@(test)
callback__tests__a_rejected_registration_keeps_its_user_data_with_the_caller :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	queue_handle, _ := queue_with_abandon(log_abandon)
	registration := handler_registration(&log_, queue_handle)
	claim := registration_claim(&registration)
	tests_dispose(queue_handle)
	claim_destroy(&claim)
	registration_destroy(&registration)
	testing.expect_value(t, log_take(&log_), "")
}

@(test)
callback__tests__registrations_check_their_callback_and_queue :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, _, missing := registration_make("provider", Maybe(struct {})(nil), nil, nil, NULL)
	if !testing.expect(t, missing != nil) {
		return
	}
	testing.expect_value(t, missing.message, "provider requires a callback")
	stale := queue_()
	tests_dispose(stale)
	callback: struct{}
	_, _, stale_err := registration_make("provider", Maybe(struct {})(callback), nil, nil, stale)
	testing.expect(t, stale_err != nil)
}

@(test)
callback__tests__a_queued_registration_runs_its_calls_then_its_release_in_dispatch :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	queue_handle := queue_()
	registration := handler_registration(&log_, queue_handle)
	registration_accept(&registration)
	testing.expect(t, registration_deliver(&registration, recording()))
	registration_destroy(&registration)
	testing.expect_value(t, log_take(&log_), "")
	dispatch(queue_handle)
	testing.expect_value(t, log_take(&log_), "hchr")
	tests_dispose(queue_handle)
}

@(test)
callback__tests__a_registration_on_a_closed_queue_abandons_its_data_when_retired :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	queue_handle, _ := queue_with_abandon(log_abandon)
	registration := handler_registration(&log_, queue_handle)
	registration_accept(&registration)
	tests_dispose(queue_handle)
	testing.expect(t, !registration_deliver(&registration, recording()))
	registration_destroy(&registration)
	testing.expect_value(t, log_take(&log_), "ha")
}

@(test)
callback__tests__closing_the_queue_from_a_handler_keeps_its_data_alive_until_it_returns :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	queue_handle, _ := queue_with_abandon(log_abandon)
	registration := handler_registration(&log_, queue_handle)
	registration_accept(&registration)
	registration_deliver(
		&registration,
		support.task_make(queue_handle, proc(queue_handle: ^mln_delivery_queue, data: User_Data) {
				tests_dispose(queue_handle^)
				log_record(data, 'c')
			}),
	)
	registration_destroy(&registration)
	dispatch(queue_handle)
	testing.expect_value(t, log_take(&log_), "hcha")
}

@(test)
callback__tests__wakes_check_their_members :: proc(t: ^testing.T) {
	testkit.begin(t)
	off := mln_wake{}
	value, err := wake_make(&off)
	testing.expect(t, err == nil)
	wake_destroy(&value)
	retaining := off
	retaining.release_user_data = log_release
	_, err = wake_make(&retaining)
	if !testing.expect(t, err != nil) {
		return
	}
	testing.expect_value(t, err.message, "a disabled wake must not retain user data")
	queued := off
	queued.queue = queue_()
	_, err = wake_make(&queued)
	if !testing.expect(t, err != nil) {
		return
	}
	testing.expect_value(t, err.message, "a disabled wake must not name a queue")
}

@(test)
callback__tests__a_wake_is_off_until_accepted_and_after_close :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	wake := logged_wake(&log_, 'w', NULL)
	wake_notify(&wake)
	testing.expect_value(t, log_take(&log_), "")
	wake_accept(&wake)
	wake_notify(&wake)
	testing.expect_value(t, log_take(&log_), "ww")
	wake_close(&wake)
	wake_notify(&wake)
	wake_destroy(&wake)
	testing.expect_value(t, log_take(&log_), "wr")

	// An unaccepted wake never releases.
	wake = logged_wake(&log_, 'u', NULL)
	wake_destroy(&wake)
	testing.expect_value(t, log_take(&log_), "")
}

@(test)
callback__tests__a_queued_wake_keeps_one_call_pending_and_releases_in_dispatch :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	queue_handle := queue_()
	wake := logged_wake(&log_, 'w', queue_handle)
	wake_accept(&wake)
	wake_notify(&wake)
	wake_notify(&wake)
	dispatch(queue_handle)
	testing.expect_value(t, log_take(&log_), "ww")
	wake_notify(&wake)
	wake_destroy(&wake)
	testing.expect_value(t, log_take(&log_), "")
	dispatch(queue_handle)
	testing.expect_value(t, log_take(&log_), "wwwr")
	tests_dispose(queue_handle)
}

@(test)
callback__tests__a_withdrawn_queued_wake_runs_only_for_work_after_the_withdraw :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	queue_handle := queue_()
	wake := logged_wake(&log_, 'w', queue_handle)
	wake_accept(&wake)
	testing.expect(t, !wake_withdraw(&wake))
	wake_notify(&wake)
	testing.expect(t, wake_withdraw(&wake))
	dispatch(queue_handle)
	testing.expect_value(t, log_take(&log_), "")
	wake_notify(&wake)
	testing.expect(t, wake_withdraw(&wake))
	wake_notify(&wake)
	dispatch(queue_handle)
	testing.expect_value(t, log_take(&log_), "ww")
	wake_destroy(&wake)
	dispatch(queue_handle)
	testing.expect_value(t, log_take(&log_), "wr")
	tests_dispose(queue_handle)
}
