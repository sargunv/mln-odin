#+test
#+private file
package mln_support

import "core:sync"
import "core:testing"
import "core:thread"
import "mln:support/testkit"

Drops :: struct {
	count: int, // atomic
}

@(test)
port__channel__disconnects_and_drops_queued_items :: proc(t: ^testing.T) {
	testkit.begin(t)
	@(static) drops: Drops
	sync.atomic_store(&drops.count, 0)
	count_destroy :: proc(item: ^int) {sync.atomic_add(&drops.count, 1)}
	tx, rx := channel_make(int, count_destroy)
	tx2 := sender_clone(tx)
	testing.expect(t, sender_send(tx, 1))
	testing.expect(t, sender_send(tx2, 2))
	item, ok, disconnected := receiver_try_recv(rx)
	testing.expect(t, ok && item == 1 && !disconnected)
	sender_destroy(&tx)
	sender_destroy(&tx)
	sender_destroy(&tx2)
	item, ok = receiver_recv(rx) // queued items outlive the senders
	testing.expect(t, ok && item == 2)
	_, ok = receiver_recv(rx) // every sender is gone
	testing.expect(t, !ok)
	_, ok, disconnected = receiver_try_recv(rx)
	testing.expect(t, !ok && disconnected)
	receiver_destroy(&rx)
	receiver_destroy(&rx)

	tx3, rx3 := channel_make(int, count_destroy)
	testing.expect(t, sender_send(tx3, 3))
	testing.expect(t, sender_send(tx3, 4))
	receiver_destroy(&rx3) // the queued items are dropped
	testing.expect_value(t, sync.atomic_load(&drops.count), 2)
	testing.expect(t, !sender_send(tx3, 5)) // dropped: no receiver
	testing.expect_value(t, sync.atomic_load(&drops.count), 3)
	sender_destroy(&tx3)
	testing.expect_value(t, sync.atomic_load(&drops.count), 3)
}

@(test)
port__channel__try_recv_tells_empty_from_disconnected :: proc(t: ^testing.T) {
	testkit.begin(t)
	tx, rx := channel_make(string)
	defer receiver_destroy(&rx)
	_, ok, disconnected := receiver_try_recv(rx)
	testing.expect(t, !ok && !disconnected)
	sender_send(tx, "a")
	sender_destroy(&tx)
	item: string
	item, ok, disconnected = receiver_try_recv(rx)
	testing.expect(t, ok && item == "a" && !disconnected)
	_, ok, disconnected = receiver_try_recv(rx)
	testing.expect(t, !ok && disconnected)
}

@(test)
port__channel__recv_wakes_on_a_send_from_another_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	tx, rx := channel_make(int)
	defer receiver_destroy(&rx)
	th := thread.create_and_start_with_poly_data(tx, proc(tx: Sender(int)) {
		tx := tx
		sender_send(tx, 7)
		sender_destroy(&tx)
	})
	item, ok := receiver_recv(rx)
	testing.expect(t, ok && item == 7)
	_, ok = receiver_recv(rx) // wakes when the last sender goes
	testing.expect(t, !ok)
	thread.join(th)
	thread.destroy(th)
}

@(test)
port__channel__keeps_each_senders_order_across_threads :: proc(t: ^testing.T) {
	testkit.begin(t)
	SENDERS :: 4
	ITEMS :: 1000
	Item :: struct {
		sender, seq: int,
	}
	Start :: struct {
		tx:     Sender(Item),
		sender: int,
	}
	tx, rx := channel_make(Item)
	defer receiver_destroy(&rx)
	threads: [SENDERS]^thread.Thread
	for &th, i in threads {
		th = thread.create_and_start_with_poly_data(Start{sender_clone(tx), i}, proc(s: Start) {
			s := s
			for seq in 0 ..< ITEMS {
				sender_send(s.tx, Item{s.sender, seq})
			}
			sender_destroy(&s.tx)
		})
	}
	sender_destroy(&tx)
	next: [SENDERS]int
	received := 0
	for item in receiver_recv(rx) {
		testing.expect_value(t, item.seq, next[item.sender])
		next[item.sender] += 1
		received += 1
	}
	testing.expect_value(t, received, SENDERS * ITEMS)
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
}

Owned_Item :: struct {
	text: string, // Owned.
}

@(test)
port__channel__owned_items_are_freed_on_every_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	destroy_item :: proc(item: ^Owned_Item) {delete(item.text)}
	make_item :: proc(s: string) -> Owned_Item {
		b := make([]u8, len(s))
		copy(b, s)
		return {string(b)}
	}
	tx, rx := channel_make(Owned_Item, destroy_item)
	sender_send(tx, make_item("received"))
	sender_send(tx, make_item("queued"))
	item, ok := receiver_recv(rx)
	testing.expect(t, ok)
	testing.expect_value(t, item.text, "received")
	destroy_item(&item)
	receiver_destroy(&rx)
	testing.expect(t, !sender_send(tx, make_item("rejected")))
	sender_destroy(&tx)
}
