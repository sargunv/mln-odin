package mln_engine

import "mln:support"

// The one channel through which what arrives for the tiles reaches the
// render thread: the replies to the tiles' loads, the workers' replies and
// lost lanes, glyph responses, the device fonts chosen for clusters, and
// the files of layer resources. Senders on any thread push events and wake
// the renderer; the tile store takes them in when the renderer updates
// (`tile_store_receive`).

// Asks the renderer for an update, from any thread. Shared as a `^Inbox_Waker`.
@(private)
Inbox_Waker :: support.Arc_Closure(proc(env: rawptr))

// Something that arrived for the tiles. Crosses threads.
//
// An event owns what it holds. Its own memory (the URL, the font stacks with
// their names, the lists of clusters) comes from `support.process_allocator()`,
// as the thread that sends it is any; its payloads know theirs. Free it with
// `tile_event_destroy`.
@(private)
Tile_Event :: union #no_nil {
	Tile_Event_Load,
	Tile_Event_Reply,
	// The worker of the lane is gone, with every job it had.
	Tile_Workers_Lane,
	// What a remote worker instance sent, for the store's workers to read.
	Remote_Event,
	Tile_Event_Glyphs,
	Tile_Event_Device_Fonts,
	Tile_Event_Layer_Resource,
}

// A reply to tile load `load`, of its origin's reply type. It applies
// only while that load is the tile's latest.
@(private)
Tile_Event_Load :: struct {
	tile:  Job_Tile_Key,
	load:  u64,
	reply: support.Erased, // Owned.
}

// The reply to job `id`, which ran on `lane`.
@(private)
Tile_Event_Reply :: struct {
	lane:  Tile_Workers_Lane,
	id:    Job_Id,
	body:  Reply_Body, // Owned.
	times: Job_Times,
}

// The answer to the glyph store's request `id`, for a glyph range. It
// applies only while the range still waits for that request.
@(private)
Tile_Event_Glyphs :: struct {
	font_stack: Font_Stack, // Owned, with its names.
	range:      Glyph_Range,
	id:         u64,
	result:     Glyph_Result, // Owned.
}

// The device's fonts for clusters of `font_stack` that the glyph store
// asked its chooser about. Each applies only while its cluster still
// waits for a choice.
@(private)
Tile_Event_Device_Fonts :: struct {
	font_stack: Font_Stack, // Owned, with its names.
	faces:      [dynamic]Tile_Event_Device_Fonts_Face, // Owned.
}

// A cluster's characters, and the font face chosen for it, if any.
@(private)
Tile_Event_Device_Fonts_Face :: struct {
	characters: [dynamic]rune, // Owned.
	font_face:  Maybe(Font_Face), // Owned.
}

// The answer to the layer resource store's load `id` of `url`. It
// applies only while that load is the URL's latest.
@(private)
Tile_Event_Layer_Resource :: struct {
	url:    string, // Owned.
	id:     u64,
	result: Load_Result, // Owned.
}

@(private)
tile_event_destroy :: proc(self: ^Tile_Event) {
	switch &event in self {
	case Tile_Event_Load:
		support.erased_destroy(&event.reply)
	case Tile_Event_Reply:
		reply_body_destroy(&event.body)
	case Tile_Workers_Lane:
	case Remote_Event:
		remote_event_destroy(&event)
	case Tile_Event_Glyphs:
		font_stack_destroy(&event.font_stack)
		glyph_result_destroy(&event.result)
	case Tile_Event_Device_Fonts:
		font_stack_destroy(&event.font_stack)
		for &face in event.faces {
			delete(face.characters)
			if font_face, ok := &face.font_face.?; ok {
				font_face_destroy(font_face)
			}
		}
		delete(event.faces)
	case Tile_Event_Layer_Resource:
		delete(event.url, support.process_allocator())
		load_result_destroy(&event.result)
	}
	self^ = {}
}

// The receiving end, which the tile store owns. Free it with `inbox_destroy`.
@(private)
Inbox :: struct {
	sender:   Inbox_Sender, // Owned.
	receiver: support.Receiver(Tile_Event), // Owned.
}

// An inbox whose senders call `wake` after each event. Takes ownership of
// `wake`, a strong reference. Returns memory from `allocator`, which a sender on
// any thread can free; free it with `inbox_destroy`.
@(private)
inbox_make :: proc(wake: ^Inbox_Waker, allocator := context.allocator) -> Inbox {
	sender, receiver := support.channel_make(Tile_Event, tile_event_destroy, allocator)
	return {sender = {sender = sender, wake = wake}, receiver = receiver}
}

// Frees the events not taken yet. From then on a sender frees what it is given
// and wakes no one.
@(private)
inbox_destroy :: proc(self: ^Inbox) {
	inbox_sender_destroy(&self.sender)
	support.receiver_destroy(&self.receiver)
}

// The oldest event not taken yet, which the caller owns.
@(private)
inbox_next :: proc(self: ^Inbox) -> (event: Tile_Event, ok: bool) {
	event, ok, _ = support.receiver_try_recv(self.receiver)
	return event, ok
}

// Sends events to an `Inbox`, from any thread. Free it with
// `inbox_sender_destroy`. Crosses threads.
@(private)
Inbox_Sender :: struct {
	sender: support.Sender(Tile_Event), // Owned.
	wake:   ^Inbox_Waker, // Strong.
}

// Another sender to the same inbox.
@(private)
inbox_sender_clone :: proc(self: ^Inbox_Sender) -> Inbox_Sender {
	return {sender = support.sender_clone(self.sender), wake = support.arc_clone(self.wake)}
}

@(private)
inbox_sender_destroy :: proc(self: ^Inbox_Sender) {
	support.sender_destroy(&self.sender)
	support.arc_release(self.wake)
	self^ = {}
}

// Sends `event` and wakes the renderer, unless the inbox is gone. Takes
// ownership of `event` on every path.
@(private)
inbox_sender_send :: proc(self: ^Inbox_Sender, event: Tile_Event) {
	if support.sender_send(self.sender, event) {
		self.wake.closure.call(self.wake.closure.env)
	}
}
