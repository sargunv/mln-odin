package mln_backends_vulkan

import "core:sync"
import "mln:support"
import vk "vendor:vulkan"

// Who may submit to a queue, which needs external synchronization: every
// submission and present to one holds a mutex of that queue's, which every
// device on the queue shares, then the host's lock where the host gave one.

// A host's lock on a queue that it submits to too. A device holds it around each
// submission and present to the queue, never across a wait.
//
// An implementation embeds this interface and finds itself with `container_of`.
// Crosses threads.
Queue_Lock :: struct {
	owner:  ^support.Arc, // the implementation's header
	vtable: ^Queue_Lock_VTable,
}

// The methods of `Queue_Lock`.
Queue_Lock_VTable :: struct {
	// Takes the lock, and returns whether it did. A lock that refuses leaves the
	// queue alone: the call that wanted it fails.
	lock:   proc(self: ^Queue_Lock) -> bool,
	// Gives back the lock that `lock` took.
	unlock: proc(self: ^Queue_Lock),
}

// Another strong reference to `self`. Nil is allowed.
queue_lock_retain :: proc(self: ^Queue_Lock) -> ^Queue_Lock {
	return support.arc_clone(self)
}

// Releases a strong reference. Nil is allowed.
queue_lock_release :: proc(self: ^Queue_Lock) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// A device's hold on the host's queue lock: each `device_lease` makes one, which
// the device's clones share, and `queue_lease_revoke` ends.
@(private)
Lock_Hold :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex, // also held while the lock is
	lock:      ^Queue_Lock, // Strong; nil once revoked. guarded by mutex
}

// A hold on `lock`, nil for one that was revoked. Takes ownership of the
// reference.
@(private)
@(require_results)
lock_hold_create :: proc(lock: ^Queue_Lock, allocator := context.allocator) -> ^Lock_Hold {
	return support.arc_create(Lock_Hold{lock = lock}, proc(self: ^Lock_Hold) {
			queue_lock_release(self.lock)
		}, allocator)
}

// The end of a `device_lease`'s hold on the host's queue lock. Free it with
// `queue_lease_destroy`, which doesn't end the hold.
Queue_Lease :: struct {
	hold: ^Lock_Hold, // Strong; nil for a device without a lock.
}

// Ends the lease's hold on the host's queue lock: once this returns, the leased
// device and its clones call the lock no more, and their submissions and presents
// fail with `.ERROR_DEVICE_LOST`. It waits for one in progress, and releases its
// reference to the lock.
queue_lease_revoke :: proc(self: ^Queue_Lease) {
	if self.hold == nil {
		return
	}
	sync.mutex_lock(&self.hold.mutex)
	lock := self.hold.lock
	self.hold.lock = nil
	sync.mutex_unlock(&self.hold.mutex)
	// After the mutex, so that what a last release runs doesn't run inside it.
	queue_lock_release(lock)
}

queue_lease_destroy :: proc(self: ^Queue_Lease) {
	support.arc_release(self.hold)
	self^ = {}
}

// The mutex of a queue, which every device on the queue shares.
@(private)
Queue_Mutex :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
}

@(private = "file")
Queue_Mutex_Entry :: struct {
	queue: vk.Queue,
	mutex: support.Weak(Queue_Mutex),
}

// The mutexes of the queues that devices submit to.
@(private = "file")
queue_mutexes: struct {
	mutex:   sync.Mutex,
	entries: [dynamic]Queue_Mutex_Entry, // guarded by mutex
}

// The mutex of `queue_`. Release it with `support.arc_release`.
@(private)
@(require_results)
queue_mutex :: proc(queue_: vk.Queue) -> ^Queue_Mutex {
	sync.mutex_guard(&queue_mutexes.mutex)
	entries := &queue_mutexes.entries
	if entries.allocator.procedure == nil {
		entries.allocator = support.process_allocator()
	}
	found: ^Queue_Mutex
	#reverse for &entry, i in entries {
		live := support.weak_upgrade(entry.mutex)
		if live == nil {
			support.weak_release(&entry.mutex)
			unordered_remove(entries, i)
		} else if entry.queue == queue_ {
			found = live
		} else {
			support.arc_release(live)
		}
	}
	if found == nil {
		found = support.arc_create(Queue_Mutex{}, support.process_allocator())
		append(entries, Queue_Mutex_Entry{queue_, support.arc_downgrade(found)})
	}
	return found
}
