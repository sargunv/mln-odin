#+test
package mln_backends_vulkan

import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
import vk "vendor:vulkan"

@(private = "file")
Counting_Lock :: struct {
	using arc:  support.Arc,
	queue_lock: Queue_Lock,
	refuses:    bool,
	held:       bool,
	taken:      int,
	destroyed:  ^bool,
}

@(private = "file")
counting_lock_vtable := Queue_Lock_VTable {
	lock = proc(self: ^Queue_Lock) -> bool {
		lock := container_of(self, Counting_Lock, "queue_lock")
		if lock.refuses {
			return false
		}
		lock.held = true
		lock.taken += 1
		return true
	},
	unlock = proc(self: ^Queue_Lock) {
		container_of(self, Counting_Lock, "queue_lock").held = false
	},
}

@(private = "file")
counting_lock_create :: proc(destroyed: ^bool) -> ^Counting_Lock {
	lock := support.arc_create(Counting_Lock{destroyed = destroyed}, proc(self: ^Counting_Lock) {
		self.destroyed^ = true
	})
	lock.queue_lock = {&lock.arc, &counting_lock_vtable}
	return lock
}

@(test)
port__a_submission_holds_the_hosts_lock_and_fails_when_it_refuses :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	destroyed: bool
	lock := counting_lock_create(&destroyed)
	testing.expect_value(t, device_set_queue_lock(&device, &lock.queue_lock), nil)

	queue, result := device_begin_queue(&device)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	testing.expect_value(t, queue, device_raw(&device).queue)
	testing.expect(t, lock.held)
	testing.expect_value(t, device_end_queue(&device, .SUCCESS), vk.Result.SUCCESS)
	testing.expect(t, !lock.held)
	device_wait_idle(&device, "a test")
	testing.expect_value(t, lock.taken, 2)

	lock.refuses = true
	_, result = device_begin_queue(&device)
	testing.expect_value(t, result, vk.Result.ERROR_DEVICE_LOST)
	testing.expect_value(t, device_lost(&device), nil)
	lock.refuses = false
	_, result = device_begin_queue(&device)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	_ = device_end_queue(&device, .SUCCESS)

	clone := device_clone(&device)
	err := device_set_queue_lock(&device, &lock.queue_lock)
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.kind, mln_gfx.Error_Kind.Invalid_State)
	}
	device_destroy(&clone)
	testing.expect_value(t, device_set_queue_lock(&device, &lock.queue_lock), nil)
	support.arc_release(lock)
	testing.expect(t, !destroyed)
}

@(test)
port__a_revoked_lease_lets_go_of_the_hosts_lock :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	destroyed: bool
	lock := counting_lock_create(&destroyed)
	testing.expect_value(t, device_set_queue_lock(&device, &lock.queue_lock), nil)
	support.arc_release(lock)

	leased, lease := device_lease(&device)
	defer {
		queue_lease_destroy(&lease)
		device_destroy(&leased)
	}
	clone := device_clone(&leased)
	defer device_destroy(&clone)
	_, result := device_begin_queue(&clone)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	_ = device_end_queue(&clone, .SUCCESS)

	queue_lease_revoke(&lease)
	for revoked in ([]^Device{&leased, &clone}) {
		_, result = device_begin_queue(revoked)
		testing.expect_value(t, result, vk.Result.ERROR_DEVICE_LOST)
	}
	// A lease of a revoked one is revoked too, and the device keeps its lock.
	again, again_lease := device_lease(&leased)
	_, result = device_begin_queue(&again)
	testing.expect_value(t, result, vk.Result.ERROR_DEVICE_LOST)
	queue_lease_destroy(&again_lease)
	device_destroy(&again)
	_, result = device_begin_queue(&device)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	_ = device_end_queue(&device, .SUCCESS)
	testing.expect(t, !destroyed)
}

@(test)
port__a_lease_without_a_host_lock_has_nothing_to_revoke :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	leased, lease := device_lease(&device)
	defer device_destroy(&leased)
	queue_lease_revoke(&lease)
	queue_lease_destroy(&lease)
	_, result := device_begin_queue(&leased)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	_ = device_end_queue(&leased, .SUCCESS)
}
