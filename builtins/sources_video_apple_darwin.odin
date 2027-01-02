package mln_builtins

@(require) import "base:intrinsics" // feature: video
@(require) import "base:runtime" // feature: video
@(require) import "core:fmt" // feature: video
@(require) import "core:slice" // feature: video
@(require) import "core:strings" // feature: video
@(require) import "core:sync" // feature: video
@(require) import CF "core:sys/darwin/CoreFoundation" // feature: video
@(require) import NS "core:sys/darwin/Foundation" // feature: video
@(require) import "core:time" // feature: video
@(require) import mln_engine "mln:engine" // feature: video
@(require) import mln_gfx "mln:gfx" // feature: video
@(require) import mln_style "mln:style" // feature: video
@(require) import "mln:support" // feature: video
@(require) import "mln:sys/darwin"
@(require) import "mln:sys/platform" // feature: video
@(require) import AV "vendor:darwin/AVFoundation" // feature: video
@(require) import CM "vendor:darwin/CoreMedia" // feature: video

// The AVFoundation player of Apple platforms.
//
// Each video plays in an `AVPlayer`, which AVFoundation steps on the main
// thread: the player, its items and their status live on the main queue,
// which applies the `mln_engine.Video_Player`'s commands and loops the video at
// its end. A thread of the video's own polls the current item's
// `AVPlayerItemVideoOutput`, which any thread may read, for new frames. An
// `AVAssetResourceLoader` delegate serves the video's bytes from a
// `mln_engine.Byte_Source` on a serial queue, so they go through the map's
// storage.
//
// A process whose main thread doesn't run its run loop, such as a test or a
// command-line render, never plays a video: the player reports that
// through the source's `mln_engine.Frame_Sink` once the main queue has been
// idle for `MAIN_QUEUE_TIMEOUT`.
//
// What the player's handle, its frame thread and the queues share, and the work
// it queues, are from `support.process_allocator()`: the main queue and a
// loader's queue let go of them on their own threads, after the handle has
// gone.

when FEATURE_VIDEO {
	// The scheme of the URLs that the resource loader serves: AVFoundation
	// asks the delegate for the bytes of URLs of schemes it doesn't load.
	@(private = "file")
	SCHEME :: "mln-video"
	// How often the frame thread polls before it knows the video's frame
	// rate, and how often it steps the player on the main queue.
	@(private = "file")
	DEFAULT_POLL :: 16 * time.Millisecond
	// The bounds of the poll interval, half a frame of the video.
	@(private = "file")
	MIN_POLL :: 4 * time.Millisecond
	@(private = "file")
	MAX_POLL :: 50 * time.Millisecond
	// How long the main queue may take to open the video before the player
	// gives up on it.
	@(private = "file")
	MAIN_QUEUE_TIMEOUT :: 5 * time.Second
	// The most bytes that one response to a data request holds.
	@(private = "file")
	RESPONSE_BYTES :: 256 * 1024

	// The players of Apple platforms, on AVFoundation.
	//
	// `av_foundation_players_create` makes one and hands out its
	// `video_players`, which shares its count.
	@(private)
	Av_Foundation_Players :: struct {
		using arc:     support.Arc,
		video_players: mln_engine.Video_Players,
	}

	@(private = "file", rodata)
	av_foundation_players_vtable := mln_engine.Video_Players_VTable {
		open = av_foundation_players_open,
	}

	// A strong reference to memory from `allocator`; release it with
	// `mln_engine.video_players_release`.
	@(private, require_results)
	av_foundation_players_create :: proc(allocator := context.allocator) -> ^mln_engine.Video_Players {
		self := support.arc_create(Av_Foundation_Players{}, allocator)
		self.video_players = {
			owner  = &self.arc,
			vtable = &av_foundation_players_vtable,
		}
		return &self.video_players
	}

	// `mln_engine.Video_Players_VTable.open` of an `Av_Foundation_Players`. Takes
	// ownership of `request`; `err` lives in temp memory. The player is an owned
	// box from `allocator`, which its `destroy` slot frees.
	@(private = "file")
	av_foundation_players_open :: proc(
		self: ^mln_engine.Video_Players,
		request: mln_engine.Open_Request,
		allocator: runtime.Allocator,
	) -> (
		player: ^mln_engine.Video_Player,
		err: Maybe(string),
	) {
		request := request
		defer mln_engine.open_request_destroy(&request)
		if len(request.urls) == 0 {
			return nil, "a video source without URLs"
		}
		if request.file_source == nil {
			return nil, "AVFoundation video playback requires a file source"
		}
		process_allocator := support.process_allocator()
		shared := support.arc_create(
			Shared {
				frames = request.frames,
				phase = .Opening,
				thread = support.arc_create(Shared_Parker{}, process_allocator),
			},
			shared_destroy,
			process_allocator,
		)
		request.frames = {}
		thread, spawn_err := mln_engine.builder_spawn(
			mln_engine.builder("mln-video"),
			support.job_make(support.arc_clone(shared), proc(shared: ^^Shared) {
					poll_frames(shared^)
					shared_cancel_source(shared^)
					on_main(support.job_make(shared^, proc(shared: ^^Shared) {
								video := shared_take_video(shared^)
								if confined, ok := &video.?; ok {
									video_detach_item(&confined.owned, shared^)
									confined_destroy(confined, video_destroy)
								}
							}, proc(shared: ^^Shared) {
								support.arc_release(shared^)
							}, support.process_allocator()))
					shared^ = nil
				}, proc(shared: ^^Shared) {
					support.arc_release(shared^)
				}, process_allocator),
			process_allocator,
		)
		if spawn_err != platform.NO_ERROR {
			support.arc_release(shared)
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, "no thread for the video player: ")
			support.write_rust_os_error(&b, i32(spawn_err))
			return nil, strings.to_string(b)
		}
		Opening :: struct {
			opening:     ^Shared, // Strong.
			urls:        [dynamic]string, // Owned, as is each URL.
			file_source: ^mln_engine.File_Source, // Strong.
			worker:      ^Shared_Parker, // Strong.
		}
		opening := Opening {
			opening     = support.arc_clone(shared),
			urls        = request.urls,
			file_source = request.file_source,
			worker      = support.arc_clone(shared.thread),
		}
		request.urls = {}
		request.file_source = nil
		on_main(support.job_make(opening, proc(captured: ^Opening) {
					opening := captured.opening
					{
						sync.guard(&opening.phase_mutex)
						if opening.phase != .Opening {
							return
						}
						opening.phase = .Playing
					}
					video := video_make(captured.urls, captured.file_source, captured.worker)
					captured.urls = {}
					captured.file_source = nil
					captured.worker = nil
					video_open_next(&video, opening)
					sync.guard(&opening.video_mutex)
					opening.video = Confined(Video){video}
				}, proc(captured: ^Opening) {
					support.arc_release(captured.opening)
					for url in captured.urls {
						delete(url, captured.urls.allocator)
					}
					delete(captured.urls)
					mln_engine.file_source_release(captured.file_source)
					support.arc_release(captured.worker)
				}, process_allocator))
		mln_engine.frame_sink_on_gpu_frames_refused(
			&shared.frames,
			support.task_make(
				support.arc_clone(shared.thread),
				proc(wake: ^^Shared_Parker, frames: mln_engine.Frame_Sink) {
					frames := frames
					sync.unpark(&wake^.parker)
					mln_engine.frame_sink_destroy(&frames)
				},
				proc(wake: ^^Shared_Parker) {
					support.arc_release(wake^)
				},
				process_allocator,
			),
		)
		self_ := new(Av_Foundation_Player, allocator)
		self_^ = {
			video_player = {vtable = &av_foundation_player_vtable},
			shared = shared,
			thread = thread,
			allocator = allocator,
		}
		return &self_.video_player, nil
	}

	// Runs `work` on the main queue, after the work queued there before. Takes
	// ownership of `work`.
	@(private = "file")
	on_main :: proc(work: support.Job) {
		allocator := support.process_allocator()
		boxed := new(support.Job, allocator)
		boxed^ = work
		CF.dispatch_async_f(darwin.dispatch_get_main_queue(), boxed, proc "c" (data: rawptr) {
			context = support.thread_context(support.process_allocator())
			temp := callback_arena()
			defer runtime.arena_destroy(&temp)
			context.temp_allocator = runtime.arena_allocator(&temp)
			boxed := (^support.Job)(data)
			work := boxed^
			free(boxed)
			callback(proc(work: ^support.Job) {
					support.autorelease_scope()
					support.job_run(work)
				}, &work)
		})
	}

	// The temp memory of one callback of a dispatch queue, which allocates nothing
	// until it is used. A queue's threads aren't the library's, so nothing would
	// free their own, and the main thread's may be in a host's use. Free it with
	// `runtime.arena_destroy`.
	@(private = "file", require_results)
	callback_arena :: proc() -> runtime.Arena {
		return {backing_allocator = support.process_allocator(), minimum_block_size = 4096}
	}

	// A copy of `text`. Autoreleased.
	@(private = "file", require_results)
	ns_string :: proc(text: string) -> ^NS.String {
		string_ := NS.String.alloc()->initWithBytes(raw_data(text), NS.UInteger(len(text)), NS.UTF8StringEncoding)
		string_->autorelease()
		return string_
	}

	// The text of a read's error, a constant; nil without one.
	@(private = "file", require_results)
	io_error_text :: proc(err: Maybe(mln_engine.Io_Error)) -> Maybe(string) {
		if error, failed := err.?; failed {
			return error.message
		}
		return nil
	}

	// A value that blocks of one serial queue alone touch and drop: the main
	// queue for the player (`Shared.video`), a loader's queue for the loader
	// that a closed item lets go of. Crosses threads: one queue's blocks reach
	// the value, one at a time.
	@(private = "file")
	Confined :: struct($T: typeid) {
		owned: T, // Owned.
	}

	// `destroy_t` is nil when `T` owns nothing.
	@(private = "file")
	confined_destroy :: proc(self: ^Confined($T), destroy_t: proc(value: ^T)) {
		if destroy_t != nil {
			destroy_t(&self.owned)
		}
		self^ = {}
	}

	@(private = "file")
	Phase :: enum {
		Opening,
		Playing,
		Paused,
		Closed,
	}

	// What a thread parks on, shared with whoever wakes it:
	// `sync.unpark(&thread.parker)` wakes the thread, and only the thread
	// itself parks. Share it with `support.arc_clone` and
	// `support.arc_release`. Crosses threads.
	@(private = "file")
	Shared_Parker :: struct {
		using arc: support.Arc,
		parker:    sync.Parker,
	}

	// Blocks the thread that `parker` is of until it is unparked, or for
	// `timeout`, and takes the token.
	//
	// `sync.park_with_timeout` of this compiler leaves the parker parked when the
	// time runs out, which is at once for a `timeout` of 0, and each later park
	// then spins.
	@(private = "file")
	park_timeout :: proc "contextless" (parker: ^sync.Parker, timeout: time.Duration) {
		EMPTY :: sync.Futex(0)
		NOTIFIED :: sync.Futex(1)
		PARKED :: max(u32)
		if sync.atomic_sub_explicit(&parker.state, 1, .Acquire) == NOTIFIED {
			return
		}
		if timeout > 0 {
			_ = sync.futex_wait_with_timeout(&parker.state, PARKED, timeout)
		}
		_ = sync.atomic_exchange_explicit(&parker.state, EMPTY, .Acquire)
	}

	// What the player's handle, its frame thread and the main queue share.
	//
	// Lives only behind its refcount. Crosses threads.
	@(private = "file")
	Shared :: struct {
		using arc:           support.Arc,
		frames:              mln_engine.Frame_Sink, // Owned.
		phase_mutex:         sync.Mutex,
		phase:               Phase, // guarded by phase_mutex
		// Whether a step of the player waits on the main queue.
		stepping:            bool, // atomic
		// After the first frame, a failure ends playback instead of trying another URL.
		published_any_frame: bool, // atomic
		// Whether the current item is ready to play, which a step finds out. Its
		// first frame can come before.
		ready:               bool, // atomic
		source_mutex:        sync.Mutex,
		// The active URL attempt's byte source, cancelled when replaced or closed.
		source:              ^mln_engine.Byte_Source, // guarded by source_mutex. Strong; may be nil.
		output_mutex:        sync.Mutex,
		// The current item's output, which the frame thread polls.
		output:              Maybe(Output), // guarded by output_mutex. Owned.
		video_mutex:         sync.Mutex,
		// The player, on the main queue.
		video:               Maybe(Confined(Video)), // guarded by video_mutex. Owned.
		// What the frame thread parks on.
		thread:              ^Shared_Parker, // Strong.
	}

	@(private = "file")
	shared_destroy :: proc(self: ^Shared) {
		mln_engine.frame_sink_destroy(&self.frames)
		support.arc_release(self.source)
		if output, ok := &self.output.?; ok {
			output_destroy(output)
		}
		if video, ok := &self.video.?; ok {
			confined_destroy(video, video_destroy)
		}
		support.arc_release(self.thread)
	}

	// An item's video output, which any thread may poll for frames.
	//
	// Crosses threads: AVPlayerItemVideoOutput's frame methods are for any
	// thread, such as a display link's; the frame thread calls nothing else.
	@(private = "file")
	Output :: struct {
		video_output: ^AV.PlayerItemVideoOutput, // Strong (+1).
	}

	// Nil is allowed.
	@(private = "file")
	output_destroy :: proc(self: ^Output) {
		if self == nil {
			return
		}
		self.video_output->release()
		self^ = {}
	}

	@(private = "file", require_results)
	shared_phase :: proc(self: ^Shared) -> Phase {
		sync.guard(&self.phase_mutex)
		return self.phase
	}

	// Takes the video out. The caller owns the result.
	@(private = "file", require_results)
	shared_take_video :: proc(self: ^Shared) -> Maybe(Confined(Video)) {
		sync.guard(&self.video_mutex)
		video := self.video
		self.video = nil
		return video
	}

	// Takes ownership of `output`.
	@(private = "file")
	shared_set_output :: proc(self: ^Shared, output: Maybe(Output)) {
		previous: Maybe(Output)
		if sync.guard(&self.output_mutex) {
			previous, self.output = self.output, output
		}
		replaced, _ := &previous.?
		output_destroy(replaced)
	}

	@(private = "file")
	shared_cancel_source :: proc(self: ^Shared) {
		source: ^mln_engine.Byte_Source
		if sync.guard(&self.source_mutex) {
			source, self.source = self.source, nil
		}
		if source != nil {
			mln_engine.byte_source_cancel(source)
			support.arc_release(source)
		}
	}

	@(private = "file", require_results)
	shared_closed :: proc(self: ^Shared) -> bool {
		return shared_phase(self) == .Closed
	}

	// Borrows `message`.
	@(private = "file")
	shared_fail :: proc(self: ^Shared, message: string) {
		{
			sync.guard(&self.phase_mutex)
			self.phase = .Closed
		}
		mln_engine.frame_sink_fail(&self.frames, message)
	}

	// The argument of a step of `shared_on_video`.
	@(private = "file")
	Shared_On_Video_Step :: struct {
		video:  ^Video, // Borrowed: valid until the step returns.
		shared: ^Shared, // Borrowed: valid until the step returns; a step that keeps it retains it.
	}

	// Runs `step` on the video on the main queue, unless it closed. The queued
	// work holds a strong reference to `self`. Takes ownership of `step`.
	@(private = "file")
	shared_on_video :: proc(self: ^Shared, step: support.Task(Shared_On_Video_Step)) {
		On_Video :: struct {
			shared: ^Shared, // Strong.
			step:   support.Task(Shared_On_Video_Step), // Owned.
		}
		on_main(support.job_make(On_Video{support.arc_clone(self), step}, proc(captured: ^On_Video) {
					shared := captured.shared
					if shared_closed(shared) {
						return
					}
					video := shared_take_video(shared)
					if confined, ok := &video.?; ok {
						support.task_run(&captured.step, {&confined.owned, shared})
					}
					sync.guard(&shared.video_mutex)
					shared.video = video
				}, proc(captured: ^On_Video) {
					support.arc_release(captured.shared)
					support.task_discard(&captured.step)
				}, support.process_allocator()))
	}

	// A playing video, until the handle drops.
	//
	// Boxed: the `destroy` slot of its `video_player` frees the box.
	@(private = "file")
	Av_Foundation_Player :: struct {
		video_player: mln_engine.Video_Player,
		shared:       ^Shared, // Strong.
		thread:       Maybe(mln_engine.Join_Handle(struct {})), // Owned.
		// The box's.
		allocator:    runtime.Allocator,
	}

	@(private = "file", rodata)
	av_foundation_player_vtable := mln_engine.Video_Player_VTable {
		play    = av_foundation_player_play,
		pause   = av_foundation_player_pause,
		seek    = av_foundation_player_seek,
		destroy = av_foundation_player_destroy,
	}

	@(private = "file")
	av_foundation_player_play :: proc(self: ^mln_engine.Video_Player) {
		player := container_of(self, Av_Foundation_Player, "video_player")
		shared_on_video(player.shared, support.task_from_proc(proc(step: Shared_On_Video_Step) {
				video_play(step.video, step.shared, true)
			}))
	}

	@(private = "file")
	av_foundation_player_pause :: proc(self: ^mln_engine.Video_Player) {
		player := container_of(self, Av_Foundation_Player, "video_player")
		shared_on_video(player.shared, support.task_from_proc(proc(step: Shared_On_Video_Step) {
				video_play(step.video, step.shared, false)
			}))
	}

	@(private = "file")
	av_foundation_player_seek :: proc(self: ^mln_engine.Video_Player, position: time.Duration) {
		player := container_of(self, Av_Foundation_Player, "video_player")
		shared_on_video(
			player.shared,
			support.task_make(position, proc(position: ^time.Duration, step: Shared_On_Video_Step) {
					video_seek_to(step.video, step.shared, position^)
				}, support.process_allocator()),
		)
	}

	// Stops the video: ends its reads, joins its frame thread, and has the
	// main queue let go of the player, without waiting for it.
	//
	// Closes the player and frees the box.
	@(private = "file")
	av_foundation_player_destroy :: proc(self: ^mln_engine.Video_Player) {
		player := container_of(self, Av_Foundation_Player, "video_player")
		{
			sync.guard(&player.shared.phase_mutex)
			player.shared.phase = .Closed
		}
		if thread, ok := player.thread.?; ok {
			player.thread = nil
			sync.unpark(&player.shared.thread.parker)
			_ = mln_engine.join_handle_join(thread)
		}
		support.arc_release(player.shared)
		free(player, player.allocator)
	}

	// The frame thread: steps the player on the main queue and sends each new
	// frame of its output, until the player closes. `shared` is a strong
	// reference that the thread holds.
	@(private = "file")
	poll_frames :: proc(shared: ^Shared) {
		started := mln_style.clock_now(nil)
		for {
			elapsed: time.Duration
			if sync.guard(&shared.phase_mutex) {
				if shared.phase != .Opening {
					break
				}
				elapsed = time.tick_diff(started, mln_style.clock_now(nil))
				if elapsed > MAIN_QUEUE_TIMEOUT {
					shared.phase = .Closed
				}
			}
			if elapsed > MAIN_QUEUE_TIMEOUT {
				mln_engine.frame_sink_fail(
					&shared.frames,
					"AVFoundation needs a running main thread run loop to open a video",
				)
				return
			}
			park_timeout(&shared.thread.parker, MAIN_QUEUE_TIMEOUT - elapsed)
		}
		last_time: Maybe(f64)
		// The last frame sent on the GPU, and its time; nil without one.
		last_gpu: darwin.CVPixelBufferRef // Strong (+1).
		last_gpu_time: Maybe(f64)
		defer if last_gpu != nil {
			CF.Release(last_gpu)
		}
		poll: time.Duration = DEFAULT_POLL
		for !shared_closed(shared) {
			if !sync.atomic_exchange_explicit(&shared.stepping, true, .Relaxed) {
				shared_on_video(shared, support.task_from_proc(proc(step: Shared_On_Video_Step) {
						video_step(step.video, step.shared)
						sync.atomic_store_explicit(&step.shared.stepping, false, .Relaxed)
					}))
			}
			read: {
				support.autorelease_scope()
				// A renderer that refused the last frame sent on the GPU gets
				// it again in memory, as a paused video sends no other.
				refused := mln_engine.frame_sink_gpu_frames_refused(&shared.frames)
				resent: darwin.CVPixelBufferRef
				resent_time: Maybe(f64)
				if refused {
					resent, resent_time = last_gpu, last_gpu_time
					last_gpu, last_gpu_time = nil, nil
				}
				buffer, time_, ok := new_buffer(shared)
				if ok {
					if resent != nil {
						CF.Release(resent)
					}
				} else if resent != nil {
					buffer, time_ = resent, resent_time
				} else {
					break read
				}
				if now, timed := time_.?; timed {
					if last, before := last_time.?; before && now > last {
						interval, _ := support.duration_try_from_secs_f64((now - last) / 2.0)
						poll = clamp(interval, MIN_POLL, MAX_POLL)
					}
				}
				last_time = time_
				if last_gpu != nil {
					CF.Release(last_gpu)
				}
				last_gpu, last_gpu_time = nil, nil
				if !refused {
					last_gpu, last_gpu_time = darwin.CVPixelBufferRef(CF.Retain(buffer)), time_
				}
				frame_, err := frame(buffer, time_, !refused)
				if message, failed := err.?; failed {
					shared_fail(shared, message)
				} else if !shared_closed(shared) {
					sync.atomic_store_explicit(&shared.published_any_frame, true, .Release)
					mln_engine.frame_sink_push(&shared.frames, frame_)
				} else {
					mln_engine.video_frame_destroy(&frame_)
				}
			}
			free_all(context.temp_allocator)
			// A paused player needs its first frame and the steps until its item
			// is ready, which seek where asked before. Then only seek completion,
			// resume, GPU refusal or shutdown can require another read.
			phase := shared_phase(shared)
			if phase == .Closed {
				return
			}
			if phase == .Paused &&
			   sync.atomic_load_explicit(&shared.published_any_frame, .Acquire) &&
			   sync.atomic_load_explicit(&shared.ready, .Acquire) {
				sync.park(&shared.thread.parker)
			} else {
				park_timeout(&shared.thread.parker, poll)
			}
		}
	}

	// The output's image for now and its time, if it's one not sent yet. The
	// caller releases `buffer` (+1).
	@(private = "file", require_results)
	new_buffer :: proc(shared: ^Shared) -> (buffer: darwin.CVPixelBufferRef, time_: Maybe(f64), ok: bool) {
		sync.guard(&shared.output_mutex)
		output := (&shared.output.?) or_return
		// The output's frame methods, for any thread, with a valid pointer for
		// the time of the image.
		now := output.video_output->itemTimeForMachAbsoluteTime(i64(darwin.mach_absolute_time()))
		if !output.video_output->hasNewPixelBufferForItemTime(now) {
			return nil, nil, false
		}
		shown := now
		buffer = darwin.player_item_video_output_copy_pixel_buffer_for_item_time(output.video_output, now, &shown)
		if buffer == nil {
			return nil, nil, false
		}
		shown_seconds, is_number := video_time_seconds(shown)
		return buffer, shown_seconds if is_number else nil, true
	}

	// The URL being opened or played.
	@(private = "file")
	Item :: struct {
		item:   ^AV.PlayerItem, // Strong (+1).
		// The loader of a URL read through the map's storage, and its queue.
		loader: Item_Loader, // Owned.
	}

	// An item's loader, and the queue that calls it.
	@(private = "file")
	Item_Loader :: struct {
		loader: ^Loader, // Strong (+1).
		queue:  CF.dispatch_queue_t, // Strong (+1).
	}

	@(private = "file")
	item_destroy :: proc(self: ^Item) {
		self.item->release()
		self.loader.loader->release()
		if self.loader.queue != nil {
			CF.dispatch_release(CF.dispatch_object_t{_dq = self.loader.queue})
		}
		self^ = {}
	}

	// Lets go of the item. Its loader goes once its queue finishes what
	// it serves. Takes ownership of `self`.
	@(private = "file")
	item_close :: proc(self: Item) {
		item := self
		loader, queue := item.loader.loader, item.loader.queue
		item.loader.loader = nil
		CF.dispatch_async_f(queue, loader, proc "c" (data: rawptr) {
			context = support.thread_context(support.process_allocator())
			loader := Confined(^Loader){(^Loader)(data)}
			callback(proc(loader: ^Confined(^Loader)) {
					confined_destroy(loader, proc(loader: ^^Loader) {loader^->release()})
				}, &loader)
		})
		item_destroy(&item)
	}

	// A video's player and its state, on the main queue.
	@(private = "file")
	Video :: struct {
		player:       ^AV.Player, // Strong (+1).
		// The URLs, of which those from `next_url` are left to try. The strings
		// are from the list's allocator.
		urls:         [dynamic]string, // Owned, as is each URL from `next_url`.
		next_url:     int,
		file_source:  ^mln_engine.File_Source, // Strong.
		item:         Maybe(Item), // Owned.
		worker:       ^Shared_Parker, // Strong: what the frame thread parks on.
		// A seek asked for before the item was ready.
		pending_seek: Maybe(time.Duration),
	}

	// Runs on the main queue.
	@(private = "file")
	video_destroy :: proc(self: ^Video) {
		self.player->release()
		if self.next_url < len(self.urls) {
			for url in self.urls[self.next_url:] {
				delete(url, self.urls.allocator)
			}
		}
		delete(self.urls)
		mln_engine.file_source_release(self.file_source)
		if item, ok := &self.item.?; ok {
			item_destroy(item)
		}
		support.arc_release(self.worker)
		self^ = {}
	}

	// Takes ownership of `urls`, with its strings, and of `file_source` and
	// `worker`, a strong reference each. Runs on the main queue.
	@(private = "file", require_results)
	video_make :: proc(urls: [dynamic]string, file_source: ^mln_engine.File_Source, worker: ^Shared_Parker) -> Video {
		// An empty player, which plays nothing yet.
		player := AV.Player.playerWithPlayerItem(nil)->retain()
		player->setMuted(true)
		// A map's video is no reason to keep the display awake.
		if player->respondsToSelector(intrinsics.objc_find_selector("setPreventsDisplaySleepDuringVideoPlayback:")) {
			player->setPreventsDisplaySleepDuringVideoPlayback(false)
		}
		return {player = player, urls = urls, file_source = file_source, worker = worker}
	}

	@(private = "file")
	video_detach_item :: proc(self: ^Video, shared: ^Shared) {
		shared_cancel_source(shared)
		sync.atomic_store_explicit(&shared.ready, false, .Release)
		if item, ok := self.item.?; ok {
			self.item = nil
			item_close(item)
		}
		shared_set_output(shared, nil)
		// The player drops its item.
		self.player->replaceCurrentItemWithPlayerItem(nil)
	}

	// Opens the next URL, or reports that none plays.
	@(private = "file")
	video_open_next :: proc(self: ^Video, shared: ^Shared) {
		video_detach_item(self, shared)
		for self.next_url < len(self.urls) {
			url := self.urls[self.next_url]
			self.next_url += 1
			defer delete(url, self.urls.allocator)
			allocator := support.process_allocator()
			source := support.arc_create(
				mln_engine.byte_source_make(mln_engine.file_source_retain(self.file_source), url, allocator),
				mln_engine.byte_source_destroy,
				allocator,
			)
			item, output, ok := video_open(url, source)
			if !ok {
				support.arc_release(source)
				continue
			}
			previous: ^mln_engine.Byte_Source
			if sync.guard(&shared.source_mutex) {
				previous, shared.source = shared.source, source
			}
			support.arc_release(previous)
			phase := shared_phase(shared)
			if phase == .Closed {
				shared_cancel_source(shared)
				item_close(item)
				output->release()
				return
			}
			// The player takes the item on the main queue.
			self.player->replaceCurrentItemWithPlayerItem(item.item)
			if phase == .Playing {
				self.player->play()
			}
			shared_set_output(shared, Output{output})
			self.item = item // nil since `video_detach_item`
			sync.unpark(&self.worker.parker)
			return
		}
		shared_fail(shared, "no URL of the video plays")
		sync.unpark(&self.worker.parker)
	}

	// The item's loader holds a strong reference to `source`. The caller owns
	// `item` and releases `output` (+1). Runs on the main queue.
	@(private = "file", require_results)
	video_open :: proc(
		url: string,
		source: ^mln_engine.Byte_Source,
	) -> (
		item: Item,
		output: ^AV.PlayerItemVideoOutput,
		ok: bool,
	) {
		extension_ := video_url_extension(url)
		dot := "" if extension_ == "" else "."
		loader_url := fmt.tprintf("%s://video/video%s%s", SCHEME, dot, extension_)
		ns_url := NS.URL.URLWithString(ns_string(loader_url))
		if ns_url == nil {
			return {}, nil, false
		}
		// A URL asset of a valid URL, without options.
		asset := AV.URLAsset.URLAssetWithURL(ns_url, nil)
		loader := loader_create(support.arc_clone(source), video_content_type(extension_))
		queue := CF.dispatch_queue_create("mln-video-loader", nil)
		// The item keeps the delegate, which the loader holds weakly, and the
		// queue, alive.
		asset->resourceLoader()->setDelegate(loader, queue)
		ns_item := AV.PlayerItem.playerItemWithAsset(asset)->retain()
		output = video_output()
		ns_item->addOutput(output)
		return {item = ns_item, loader = {loader, queue}}, output, true
	}

	@(private = "file")
	video_play :: proc(self: ^Video, shared: ^Shared, playing: bool) {
		{
			sync.guard(&shared.phase_mutex)
			if shared.phase == .Closed {
				return
			}
			shared.phase = .Playing if playing else .Paused
		}
		sync.unpark(&self.worker.parker)
		// Plays or pauses the current item, or the next one once ready.
		if playing {
			self.player->play()
		} else {
			self.player->pause()
		}
	}

	@(private = "file")
	video_seek_to :: proc(self: ^Video, shared: ^Shared, position: time.Duration) {
		if sync.atomic_load_explicit(&shared.ready, .Acquire) {
			video_seek(self, position)
		} else {
			self.pending_seek = position
			sync.unpark(&self.worker.parker)
		}
	}

	// Seeks to the frame at `position`, exactly, so that a paused video
	// shows that frame.
	@(private = "file")
	video_seek :: proc(self: ^Video, position: time.Duration) {
		// The block's reference to the thread's handle. AVFoundation calls the block
		// once, also for a seek that another one, a new item or the player's end cuts
		// short, and that call releases the reference.
		worker := support.arc_clone(self.worker)
		completed := intrinsics.objc_block(worker, proc "c" (finished: bool, worker: ^Shared_Parker) {
			context = support.thread_context(support.process_allocator())
			callback(proc(worker: ^Shared_Parker) {
					sync.unpark(&worker.parker)
				}, worker)
			support.arc_release(worker)
		})
		time_ := CM.TimeMakeWithSeconds(time.duration_seconds(position), 600)
		self.player->seekToTime(time_, CM.kTimeZero, CM.kTimeZero, completed)
	}

	// Follows the item's status: tries the next URL once it fails, seeks
	// where asked once it's ready, and loops it at its end.
	@(private = "file")
	video_step :: proc(self: ^Video, shared: ^Shared) {
		item, ok := &self.item.?
		if !ok {
			return
		}
		status := item.item->status()
		if status == .Failed {
			if sync.atomic_load_explicit(&shared.published_any_frame, .Acquire) {
				// Native descriptions and the source URL can contain credentials.
				message := "AVFoundation video playback failed"
				if error := item.item->error(); error != nil {
					message = fmt.tprintf("AVFoundation video playback failed (error %d)", error->code())
				}
				shared_fail(shared, message)
				sync.unpark(&self.worker.parker)
			} else {
				video_open_next(self, shared)
			}
			return
		}
		if status != .ReadyToPlay {
			return
		}
		if !sync.atomic_load_explicit(&shared.ready, .Acquire) {
			if !has_video_track(item.item) {
				video_open_next(self, shared)
				return
			}
			if position, asked := self.pending_seek.?; asked {
				self.pending_seek = nil
				video_seek(self, position)
			}
			sync.atomic_store_explicit(&shared.ready, true, .Release)
		}
		now, duration, rate := item.item->currentTime(), item.item->duration(), self.player->rate()
		end, has_end := video_time_seconds(duration)
		at, has_at := video_time_seconds(now)
		ended := has_end && has_at && at >= end
		if rate == 0.0 && ended && shared_phase(shared) == .Playing {
			video_seek(self, 0)
			// Plays the item again from its start.
			self.player->play()
		}
	}

	// Whether `item` has at least one enabled video track.
	@(private = "file", require_results)
	has_video_track :: proc(item: ^AV.PlayerItem) -> bool {
		// Read on the main thread once the item is ready to play.
		video_type := AV.MediaTypeVideo
		if video_type == nil {
			return false
		}
		tracks := item->tracks()
		for i in 0 ..< tracks->count() {
			track := tracks->objectAs(i, ^AV.PlayerItemTrack)
			if !track->isEnabled() {
				continue
			}
			asset_track := track->assetTrack()
			if asset_track != nil &&
			   asset_track->isEnabled() &&
			   asset_track->mediaType()->isEqualToString(video_type) {
				return true
			}
		}
		return false
	}

	// An output of IOSurface-backed, Metal-compatible NV12 frames. The caller
	// releases it (+1).
	@(private = "file", require_results)
	video_output :: proc() -> ^AV.PlayerItemVideoOutput {
		// CoreVideo's constant keys, which are NSStrings too.
		keys := [3]^NS.Copying {
			(^NS.Copying)(cf_as_ns(darwin.kCVPixelBufferPixelFormatTypeKey)),
			(^NS.Copying)(cf_as_ns(darwin.kCVPixelBufferIOSurfacePropertiesKey)),
			(^NS.Copying)(cf_as_ns(darwin.kCVPixelBufferMetalCompatibilityKey)),
		}
		format := NS.Number.numberWithUnsignedInt(darwin.kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
		surface := NS.Dictionary.dictionary()
		metal := NS.Number.numberWithBool(true)
		values := [3]NS.id{format, surface, metal}
		attributes := NS.Dictionary.dictionaryWithObjects(&values[0], &keys[0], len(keys))
		return AV.PlayerItemVideoOutput.alloc()->initWithPixelBufferAttributes(attributes)
	}

	// `string_`, a CoreFoundation string, as the `NSString` it bridges to:
	// CFString and NSString are toll-free bridged.
	@(private = "file", require_results)
	cf_as_ns :: proc(string_: CF.StringRef) -> ^NS.String {
		return (^NS.String)(string_)
	}

	// The time in seconds, if it's a number.
	@(private, require_results)
	video_time_seconds :: proc(time_: CM.Time) -> (value: f64, ok: bool) {
		valid := .Valid in time_.flags && time_.flags & {.PositiveInfinity, .NegativeInfinity, .Indefinite} == {}
		if !valid || time_.timescale <= 0 {
			return 0, false
		}
		return CM.TimeGetSeconds(time_), true
	}

	// The frame of `buffer`: the buffer itself, `gpu`, or its NV12 planes copied.
	//
	// Takes ownership of `buffer` (+1) on every path. The planes are from
	// `allocator`; free the frame with `mln_engine.video_frame_destroy`. `err`
	// lives in temp memory.
	@(private, require_results)
	frame :: proc(
		buffer: darwin.CVPixelBufferRef,
		time_: Maybe(f64),
		gpu: bool,
		allocator := context.allocator,
	) -> (
		frame_: mln_engine.Video_Frame,
		err: Maybe(string),
	) {
		// The buffer's retain, until a GPU frame takes it over.
		owned := buffer
		defer if owned != nil {
			CF.Release(owned)
		}
		width, width_ok := support.try_int_cast(u32, darwin.CVPixelBufferGetWidth(buffer))
		if !width_ok {
			return {}, "pixel buffer width overflow"
		}
		height, height_ok := support.try_int_cast(u32, darwin.CVPixelBufferGetHeight(buffer))
		if !height_ok {
			return {}, "pixel buffer height overflow"
		}
		if width == 0 || height == 0 {
			return {}, fmt.tprintf("empty pixel buffer (%dx%d)", width, height)
		}
		size := mln_gfx.Size{width, height}
		format := darwin.CVPixelBufferGetPixelFormatType(buffer)
		range: mln_gfx.Yuv_Range
		if format == darwin.kCVPixelFormatType_420YpCbCr8BiPlanarFullRange {
			range = .Full
		} else if format == darwin.kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange {
			range = .Limited
		} else {
			bytes := transmute([4]u8)u32be(format)
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, "frames of pixel format ")
			support.write_rust_debug_str(&b, support.string_from_utf8_lossy(bytes[:]))
			return {}, strings.to_string(b)
		}
		color := mln_gfx.Yuv_Color {
			matrix_ = yuv_matrix(buffer, height),
			range   = range,
		}
		pixels: mln_engine.Video_Pixels
		if gpu {
			// The frame owns the buffer's retain, which its drop releases.
			if buffer == nil {
				return {}, "missing pixel buffer"
			}
			native := mln_gfx.Native_Buffer(buffer)
			owned = nil
			pixels = mln_gfx.gpu_image_create(
				mln_gfx.Gpu_Frame(mln_gfx.Gpu_Frame_Cv_Pixel_Buffer{buffer = native, color = color}),
				mln_gfx.gpu_frame_destroy,
				allocator,
			)
		} else {
			locked := locked_make(buffer) or_return
			defer locked_destroy(&locked)
			w := int(width)
			h := int(height)
			y := locked_plane(&locked, 0, w, h, allocator) or_return
			uv, uv_err := locked_plane(&locked, 1, support.div_ceil(w, 2) * 2, support.div_ceil(h, 2), allocator)
			if uv_err != nil {
				mln_gfx.cpu_plane_destroy(&y)
				return {}, uv_err
			}
			pixels = mln_engine.Video_Pixels_Nv12 {
				y     = y,
				uv    = uv,
				color = color,
			}
		}
		return {size = size, pixels = pixels, time = time_}, nil
	}

	// The matrix that `buffer`'s attachment names, defaulting by height.
	@(private = "file", require_results)
	yuv_matrix :: proc(buffer: darwin.CVPixelBufferRef, height: u32) -> mln_gfx.Yuv_Matrix {
		// `CVBufferGetAttachment`, which Apple deprecated, works on older
		// deployment targets.
		value := darwin.CVBufferGetAttachment(buffer, darwin.kCVImageBufferYCbCrMatrixKey, nil)
		if value == nil || CF.GetTypeID(value) != CF.StringGetTypeID() {
			return mln_gfx.yuv_color_default_for_height(height).matrix_
		}
		if CF.Equal(value, CF.TypeRef(darwin.kCVImageBufferYCbCrMatrix_ITU_R_601_4)) {
			return .Bt601
		}
		if CF.Equal(value, CF.TypeRef(darwin.kCVImageBufferYCbCrMatrix_ITU_R_2020)) {
			return .Bt2020
		}
		return .Bt709
	}

	// A pixel buffer locked for reading, which unlocks as it drops.
	@(private = "file")
	Locked :: struct {
		buffer: darwin.CVPixelBufferRef, // Borrowed: valid until the buffer's owner releases it, after the unlock.
	}

	// Unlock the result with `locked_destroy`. `err` lives in temp memory.
	@(private = "file", require_results)
	locked_make :: proc(buffer: darwin.CVPixelBufferRef) -> (locked: Locked, err: Maybe(string)) {
		status := darwin.CVPixelBufferLockBaseAddress(buffer, {.ReadOnly})
		if status != darwin.kCVReturnSuccess {
			return {}, fmt.tprintf("locking a frame failed (%d)", status)
		}
		return {buffer}, nil
	}

	// A tightly packed copy of plane `index`'s rows from a planar buffer. Returns
	// memory from `allocator`; free it with `mln_gfx.cpu_plane_destroy`. `err`
	// lives in temp memory.
	@(private = "file", require_results)
	locked_plane :: proc(
		self: ^Locked,
		index: int,
		row_bytes: int,
		height: int,
		allocator := context.allocator,
	) -> (
		plane: mln_gfx.Cpu_Plane,
		err: Maybe(string),
	) {
		if !bool(darwin.CVPixelBufferIsPlanar(self.buffer)) ||
		   uint(index) >= darwin.CVPixelBufferGetPlaneCount(self.buffer) {
			return {}, fmt.tprintf("pixel buffer missing plane %d", index)
		}
		stride := int(darwin.CVPixelBufferGetBytesPerRowOfPlane(self.buffer, uint(index)))
		rows := int(darwin.CVPixelBufferGetHeightOfPlane(self.buffer, uint(index)))
		base := ([^]u8)(darwin.CVPixelBufferGetBaseAddressOfPlane(self.buffer, uint(index)))
		return copy_plane(base, stride, rows, row_bytes, height, allocator)
	}

	// Copies a locked plane's rows tightly after checking its pointer and bounds,
	// so the render thread uploads without a second strip-padding pass.
	//
	// `base` must have at least `rows` rows of `stride` bytes, or be nil. Returns
	// memory from `allocator`; free it with `mln_gfx.cpu_plane_destroy`. `err`
	// lives in temp memory.
	@(private, require_results)
	copy_plane :: proc(
		base: [^]u8,
		stride: int,
		rows: int,
		row_bytes: int,
		height: int,
		allocator := context.allocator,
	) -> (
		plane: mln_gfx.Cpu_Plane,
		err: Maybe(string),
	) {
		if base == nil {
			return {}, "pixel buffer has a null base address"
		}
		if stride == 0 || stride < row_bytes || rows < height {
			return {}, fmt.tprintf("pixel buffer plane too small (%dx%d, need at least %dx%d)", stride, rows, row_bytes, height)
		}
		byte_len, overflow := intrinsics.overflow_mul(stride, height)
		if overflow {
			return {}, "pixel buffer plane byte size overflow"
		}
		// The locked plane has at least `height` rows of `stride` bytes.
		src := base[:byte_len]
		data: [dynamic]u8
		if stride == row_bytes {
			data = slice.clone_to_dynamic(src, allocator)
		} else {
			data = make([dynamic]u8, 0, row_bytes * height, allocator)
			for row in 0 ..< height {
				append(&data, ..src[row * stride:][:row_bytes])
			}
		}
		return {data = data, stride = row_bytes}, nil
	}

	// Unlocks the buffer.
	@(private = "file")
	locked_destroy :: proc(self: ^Locked) {
		if self.buffer == nil {
			return
		}
		// Locked in `locked_make` with the same flags.
		darwin.CVPixelBufferUnlockBaseAddress(self.buffer, {.ReadOnly})
		self^ = {}
	}

	// The extension of `url`'s path, in the case it has there. Borrows from `url`.
	@(private, require_results)
	video_url_extension :: proc(url: string) -> string {
		path := url
		if end := strings.index_any(url, "?#"); end >= 0 {
			path = url[:end]
		}
		name := path[strings.last_index_byte(path, '/') + 1:]
		stem, extension_, found := support.rsplit_once(name, ".")
		if !found || stem == "" {
			return ""
		}
		for c in extension_ {
			if !support.is_ascii_alphanumeric(c) {
				return ""
			}
		}
		return extension_
	}

	// The uniform type identifier of a video of `extension_`, MPEG-4 when it's
	// none AVFoundation knows by name here. A constant.
	@(private, require_results)
	video_content_type :: proc(extension_: string) -> string {
		switch support.to_ascii_lowercase(extension_, context.temp_allocator) {
		case "mov", "qt":
			return "com.apple.quicktime-movie"
		case "m4v":
			return "com.apple.m4v-video"
		case "3gp", "3gpp":
			return "public.3gpp"
		case "3g2":
			return "public.3gpp2"
		case "webm":
			return "org.webmproject.webm"
		case "ts", "mts", "m2ts":
			return "public.mpeg-2-transport-stream"
		}
		return "public.mpeg-4"
	}

	// What the loader serves: the video's bytes and its type.
	@(private = "file")
	Loader_Ivars :: struct {
		source:       ^mln_engine.Byte_Source, // Strong.
		content_type: string, // Borrowed: a constant.
	}

	@(private = "file")
	loader_ivars_destroy :: proc(self: ^Loader_Ivars) {
		support.arc_release(self.source)
		self^ = {}
	}

	// Serves an asset's loading requests from a `mln_engine.Byte_Source`, each in
	// full, on the loader's serial queue.
	@(private = "file", objc_class = "MlnOdinVideoResourceLoader", objc_superclass = NS.Object, objc_implement, objc_ivar = Loader_Ivars, objc_context_provider = loader_context_provider)
	Loader :: struct {
		using _: NS.Object,
		using _: AV.AssetResourceLoaderDelegate,
	}

	// The loader's methods run on its serial queue, whose threads aren't the
	// library's, or on whichever thread releases it last, so each gives back the
	// temp memory it used before it returns.
	@(private = "file")
	loader_context_provider :: proc "c" (self: ^Loader) -> runtime.Context {
		return support.thread_context(support.process_allocator())
	}

	@(private = "file", objc_type = Loader, objc_name = "resourceLoader_shouldWaitForLoadingOfRequestedResource", objc_selector = "resourceLoader:shouldWaitForLoadingOfRequestedResource:", objc_implement)
	loader_should_wait :: proc(
		self: ^Loader,
		loader: ^AV.AssetResourceLoader,
		request: ^AV.AssetResourceLoadingRequest,
	) -> bool {
		temp := callback_arena()
		defer runtime.arena_destroy(&temp)
		context.temp_allocator = runtime.arena_allocator(&temp)
		Call :: struct {
			self:    ^Loader,
			request: ^AV.AssetResourceLoadingRequest,
		}
		call := Call{self, request}
		return callback(
			false,
			proc(call: ^Call) -> bool {
				support.autorelease_scope()
				request := call.request
				err, panicked := mln_engine.catch(proc(call: ^Call) -> Maybe(string) {
						return loader_serve(call.self, call.request)
					}, call)
				if message, failed := panicked.?; failed {
					support.log_event(
						.Error,
						LOG_TARGET_RENDER,
						"A video player's callback panicked",
						{"error", message},
					)
					err = fmt.tprintf("the video loader panicked: %s", message)
				}
				// `isCancelled` is a thread-safe read; skip completing cancelled
				// requests so `finishLoading` never runs with unset content
				// information.
				if request->isCancelled() {
					return true
				}
				// The request's own completion, once.
				if message, failed := err.?; failed {
					request->finishLoadingWithError(loading_error(message))
				} else {
					request->finishLoading()
				}
				return true
			},
			&call,
		)
	}

	// Destroys the ivars, then calls the superclass' `dealloc`.
	@(private = "file", objc_type = Loader, objc_name = "dealloc", objc_selector = "dealloc", objc_implement)
	loader_dealloc :: proc(self: ^Loader) {
		temp := callback_arena()
		defer runtime.arena_destroy(&temp)
		context.temp_allocator = runtime.arena_allocator(&temp)
		loader_ivars_destroy(intrinsics.objc_ivar_get(self))
		intrinsics.objc_super(self)->dealloc()
	}

	// Takes ownership of `source`, a strong reference; `content_type_` must be a
	// constant. Returns a +1 loader: the caller releases it.
	@(private = "file", require_results)
	loader_create :: proc(source: ^mln_engine.Byte_Source, content_type_: string) -> ^Loader {
		self := Loader.alloc()->init()
		intrinsics.objc_ivar_get(self)^ = {
			source       = source,
			content_type = content_type_,
		}
		return self
	}

	// Answers `request`'s content information and data requests. `err` lives in
	// temp memory.
	@(private = "file", require_results)
	loader_serve :: proc(self: ^Loader, request: ^AV.AssetResourceLoadingRequest) -> (err: Maybe(string)) {
		ivars := intrinsics.objc_ivar_get(self)
		source, content_type_ := ivars.source, ivars.content_type
		// Property reads and writes of the request, on the queue its loader calls
		// the delegate on.
		is_cancelled :: proc(request: ^AV.AssetResourceLoadingRequest) -> bool {return request->isCancelled()}
		if info := request->contentInformationRequest(); info != nil {
			uti := ns_string(content_type_)
			if info->respondsToSelector(intrinsics.objc_find_selector("allowedContentTypes")) {
				allowed := info->allowedContentTypes()
				if allowed != nil && allowed->count() != 0 && !allowed->containsObject(uti) {
					return fmt.tprintf("AVFoundation does not accept content type %s", content_type_)
				}
			}
			size, ok, size_err := mln_engine.byte_source_resolve_size(source, is_cancelled, request)
			io_error_text(size_err) or_return
			if !ok {
				return nil
			}
			info->setContentType(uti)
			length, fits := support.try_int_cast(i64, size)
			if !fits {
				return "a video too large"
			}
			info->setContentLength(length)
			info->setByteRangeAccessSupported(true)
		}
		data := request->dataRequest()
		if data == nil {
			return nil
		}
		offset := support.try_int_cast(u64, data->currentOffset()) or_else 0
		end: u64
		if data->requestsAllDataToEndOfResource() {
			size, ok, size_err := mln_engine.byte_source_resolve_size(source, is_cancelled, request)
			io_error_text(size_err) or_return
			if !ok {
				return nil
			}
			end = size
		} else {
			requested := support.try_int_cast(u64, data->requestedOffset()) or_else 0
			length := support.try_int_cast(u64, data->requestedLength()) or_else 0
			end = intrinsics.saturating_add(requested, length)
		}
		buffer := make([]u8, RESPONSE_BYTES)
		defer delete(buffer)
		for offset < end {
			if request->isCancelled() {
				return nil
			}
			want := int(min(end - offset, u64(len(buffer))))
			read, read_err := mln_engine.byte_source_read_at(source, offset, buffer[:want])
			io_error_text(read_err) or_return
			if read == 0 {
				break
			}
			bytes := NS.Data.alloc()->initWithBytes(raw_data(buffer), NS.UInteger(read))
			data->respondWithData(bytes)
			bytes->release()
			offset += u64(read)
		}
		return nil
	}

	// An error of a loading request, which AVFoundation shows as the item's.
	// Autoreleased.
	@(private = "file", require_results)
	loading_error :: proc(message: string) -> ^NS.Error {
		description := ns_string(message)
		info := NS.Dictionary.dictionaryWithObject(description, (^NS.Copying)(NS.LocalizedDescriptionKey))
		// An error of a domain, a code and a user info of strings.
		return NS.Error.errorWithDomain(NS.AT("MlnRsVideo"), -1, info)
	}
}
