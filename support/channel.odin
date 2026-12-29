package mln_support

// Used only in generic bodies, which a library check without tests does not
// type-check; `@(require)` keeps it from reading as unused there.
@(require) import "core:container/queue"
@(require) import "core:sync"

// The state that both ends of a channel share: an unbounded queue, first in
// first out, with any number of senders and one receiver. A send fails, and
// destroys its item, once the receiver is gone; a receive fails once the queue
// is empty and every sender is gone. Crosses threads.
Channel :: struct($T: typeid) {
	using arc:    Arc,
	mutex:        sync.Mutex,
	cond:         sync.Cond, // signalled on a send and when the last sender goes
	items:        queue.Queue(T), // guarded by mutex
	senders:      int, // guarded by mutex
	receiver:     bool, // guarded by mutex; the receiver is alive
	destroy_item: proc(item: ^T), // nil when T owns nothing
}

// The sending end. Crosses threads. Copy it with `sender_clone` and destroy
// each copy with `sender_destroy`.
Sender :: struct($T: typeid) {
	channel: ^Channel(T), // Strong.
}

// The receiving end, for one thread at a time. Destroy it with
// `receiver_destroy`.
Receiver :: struct($T: typeid) {
	channel: ^Channel(T), // Strong.
}

// A connected sender and receiver, to be destroyed both. `destroy_item`, nil
// when `T` owns nothing, destroys an item that the receiver never takes: one
// sent after the receiver is gone, or still queued when it goes. The queue is
// from `allocator`.
@(require_results)
channel_make :: proc(
	$T: typeid,
	destroy_item: proc(item: ^T) = nil,
	allocator := context.allocator,
) -> (
	Sender(T),
	Receiver(T),
) {
	destroy :: proc(self: ^Channel(T)) {
		// Both ends are gone, and the receiver drained the queue as it went.
		for queue.len(self.items) > 0 {
			item := queue.pop_front(&self.items)
			if self.destroy_item != nil {
				self.destroy_item(&item)
			}
		}
		queue.destroy(&self.items)
	}
	c := arc_create(Channel(T){senders = 1, receiver = true, destroy_item = destroy_item}, destroy, allocator)
	_ = queue.init(&c.items, allocator = allocator)
	return {arc_clone(c)}, {c}
}

// Another sender of the same channel.
@(require_results)
sender_clone :: proc(s: Sender($T)) -> Sender(T) {
	sync.guard(&s.channel.mutex)
	s.channel.senders += 1
	return {arc_clone(s.channel)}
}

// Takes ownership of `item`. True when it is queued for the receiver; false
// when the receiver is gone and `destroy_item` destroyed it, outside the lock.
sender_send :: proc {
	sender_send_item,
	sender_send_signal,
}

sender_send_item :: proc(s: Sender($T), item: T) -> (sent: bool) {
	item := item
	c := s.channel
	if sync.guard(&c.mutex) {
		sent = c.receiver
		if sent {
			_, _ = queue.push_back(&c.items, item)
		}
	}
	if sent {
		sync.cond_signal(&c.cond)
	} else if c.destroy_item != nil {
		c.destroy_item(&item)
	}
	return
}

// Sends the item of a channel whose items say only that they arrived.
sender_send_signal :: proc(s: Sender(struct {})) -> (sent: bool) {
	return sender_send_item(s, {})
}

// The last sender to go wakes a blocked receiver, whose receive then fails once
// the queue is empty.
sender_destroy :: proc(s: ^Sender($T)) {
	c := s.channel
	if c == nil {
		return
	}
	s.channel = nil
	last: bool
	if sync.guard(&c.mutex) {
		c.senders -= 1
		last = c.senders == 0
	}
	if last {
		sync.cond_broadcast(&c.cond)
	}
	arc_release(c)
}

// The oldest queued item, without blocking. When the queue is empty, `ok` is
// false and `disconnected` says whether every sender is gone.
@(require_results)
receiver_try_recv :: proc(r: Receiver($T)) -> (item: T, ok: bool, disconnected: bool) {
	c := r.channel
	sync.guard(&c.mutex)
	if queue.len(c.items) > 0 {
		return queue.pop_front(&c.items), true, false
	}
	return {}, false, c.senders == 0
}

// Blocks until an item arrives. Not ok once the queue is empty and every sender
// is gone.
receiver_recv :: proc(r: Receiver($T)) -> (item: T, ok: bool) {
	c := r.channel
	sync.guard(&c.mutex)
	for queue.len(c.items) == 0 {
		if c.senders == 0 {
			return {}, false
		}
		sync.cond_wait(&c.cond, &c.mutex)
	}
	return queue.pop_front(&c.items), true
}

// Later sends fail, and `destroy_item` destroys the items still queued, in
// order and outside the lock.
receiver_destroy :: proc(r: ^Receiver($T)) {
	c := r.channel
	if c == nil {
		return
	}
	r.channel = nil
	queued: queue.Queue(T)
	if sync.guard(&c.mutex) {
		c.receiver = false
		queued, c.items = c.items, {}
	}
	if c.destroy_item != nil {
		for queue.len(queued) > 0 {
			item := queue.pop_front(&queued)
			c.destroy_item(&item)
		}
	}
	queue.destroy(&queued)
	arc_release(c)
}
