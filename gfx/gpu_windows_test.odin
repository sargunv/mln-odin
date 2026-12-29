#+test
#+private file
package mln_gfx

import "core:slice"
import "core:testing"
import "mln:support/testkit"

// A buffer's GPU memory and its windows.
Mirrored :: struct {
	memory:  [dynamic]u8, // Owned.
	windows: Buffer_Windows, // Owned.
}

mirrored_destroy :: proc(value: ^Mirrored) {
	delete(value.memory)
	buffer_windows_destroy(&value.windows)
	value^ = {}
}

// A buffer of 16 bytes in `buffers`, with GPU memory for every window of
// `ring`.
make_buffer :: proc(ring: ^Window_Ring, buffers: ^Slot_Map(Buffer_Id, Mirrored)) -> Buffer_Id {
	win := window_ring_make_buffer(ring, 16, 256)
	gpu := make([dynamic]u8, int(win.stride) * ring.count)
	return slot_map_insert(buffers, Mirrored{gpu, win})
}

copy_to_gpu :: proc(gpu: ^[dynamic]u8, at: int, bytes_: []u8) {
	copy(gpu[at:at + len(bytes_)], bytes_)
}

visit_none :: proc(id: Buffer_Id, sync_: ^Window_Sync) {}

// A sync the test saw.
Synced :: struct {
	id:  Buffer_Id,
	at:  int,
	len: int,
}

// What the second batch's callback reads and records.
Visit_Env :: struct {
	buffers: ^Slot_Map(Buffer_Id, Mirrored),
	synced:  ^[dynamic]Synced,
}

@(test)
gpu__windows__tests__two_window_ring_catches_up_and_prunes_stale_buffers :: proc(t: ^testing.T) {
	testkit.begin(t)
	ring := window_ring_make(2)
	defer window_ring_destroy(&ring)
	buffers := slot_map_make(Buffer_Id, Mirrored, mirrored_destroy)
	defer slot_map_destroy(&buffers)
	a := make_buffer(&ring, &buffers)
	b := make_buffer(&ring, &buffers)

	_, waits := window_ring_wait_serial(&ring, 1)
	testing.expect(t, !waits)
	_, waits = window_ring_wait_serial(&ring, 2)
	testing.expect(t, !waits)
	earlier: u64
	earlier, waits = window_ring_wait_serial(&ring, 3)
	testing.expect(t, waits)
	testing.expect_value(t, earlier, 1)

	// Batch 1 opens window 1 and writes a[4..8].
	w1 := window_ring_activate(&ring, 1, visit_none)
	testing.expect_value(t, w1, 1)
	window, opened := window_ring_opened(&ring, 1)
	testing.expect(t, opened)
	testing.expect_value(t, window, 1)
	{
		entry := slot_map_get(&buffers, a)
		if !testing.expect(t, entry != nil) {
			return
		}
		gpu, win := &entry.memory, &entry.windows
		testing.expect(t, !buffer_windows_matches(win, 4, {1, 2, 3, 4}))
		at, bytes_ := window_ring_write(&ring, a, win, w1, 4, {1, 2, 3, 4})
		copy_to_gpu(gpu, at, bytes_)
		testing.expectf(
			t,
			at == 256 + 4 && slice.equal(bytes_, []u8{1, 2, 3, 4}),
			"%v %v: current window writes only delta",
			at,
			bytes_,
		)
		testing.expect(t, buffer_windows_matches(win, 4, {1, 2, 3, 4}))
	}
	// Write b in batch 1, then destroy b before batch 2.
	{
		entry := slot_map_get(&buffers, b)
		if !testing.expect(t, entry != nil) {
			return
		}
		gpu, win := &entry.memory, &entry.windows
		copy_to_gpu(gpu, window_ring_write(&ring, b, win, w1, 0, {9, 9, 9, 9}))
	}
	removed, _ := slot_map_remove(&buffers, b)
	mirrored_destroy(&removed)

	// Batch 2 opens window 0: copies all of `a` into window 0 and prunes `b`.
	synced := make([dynamic]Synced)
	defer delete(synced)
	visit_env := Visit_Env {
		buffers = &buffers,
		synced  = &synced,
	}
	w2 := window_ring_activate(&ring, 2, proc(id: Buffer_Id, sync_: ^Window_Sync, env: ^Visit_Env) {
			if entry := slot_map_get(env.buffers, id); entry != nil {
				if at, bytes_, stale := window_sync_sync(sync_, &entry.windows); stale {
					append(env.synced, Synced{id = id, at = at, len = len(bytes_)})
					copy_to_gpu(&entry.memory, at, bytes_)
				}
			}
		}, &visit_env)
	testing.expect_value(t, w2, 0)
	testing.expectf(t, slice.equal(synced[:], []Synced{{id = a, at = 0, len = 16}}), "%v", synced)
	entry := slot_map_get(&buffers, a)
	if !testing.expect(t, entry != nil) {
		return
	}
	gpu := entry.memory[:]
	testing.expect(t, slice.equal(gpu[0:16], gpu[256:272]))

	// Batch 3 opens window 1: `a` is clean across all windows, nothing to sync.
	synced_again := false
	window_ring_activate(&ring, 3, proc(id: Buffer_Id, sync_: ^Window_Sync, synced_again: ^bool) {
			synced_again^ = true
		}, &synced_again)
	testing.expect(t, !synced_again)
}

@(test)
gpu__windows__tests__writing_into_stale_window_uploads_full_mirror :: proc(t: ^testing.T) {
	testkit.begin(t)
	ring := window_ring_make(3)
	defer window_ring_destroy(&ring)
	buffers := slot_map_make(Buffer_Id, Buffer_Windows, buffer_windows_destroy)
	defer slot_map_destroy(&buffers)
	id := slot_map_insert(&buffers, window_ring_make_buffer(&ring, 12, 64))

	// Batch 1 writes window 1 -> windows 0 and 2 become stale.
	w1 := window_ring_activate(&ring, 1, visit_none)
	win := slot_map_get(&buffers, id)
	if !testing.expect(t, win != nil) {
		return
	}
	_, _ = window_ring_write(&ring, id, win, w1, 0, {1, 2, 3, 4})

	// Without activating window 2 (simulating a direct write into a stale window):
	at, bytes_ := window_ring_write(&ring, id, win, 2, 8, {5, 6, 7, 8})
	testing.expectf(t, at == 128 && slice.equal(bytes_, []u8{1, 2, 3, 4, 0, 0, 0, 0, 5, 6, 7, 8}), "%v %v", at, bytes_)
}
