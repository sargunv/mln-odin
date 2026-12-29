// Package mln_builtins_tests_avfoundation tests the AVFoundation player
// (`platform_players` on Apple platforms), playing
// testdata/video/quarters-apple.mp4 through a `File_Source`.
//
// AVFoundation steps players on the main thread, which core:testing's runner
// would keep, so the package is a program with a harness of its own, without
// procs marked `test`: each test runs on a thread while the main thread runs
// its run loop. A failed expectation's message goes to standard error; a crash
// ends the process.
package mln_builtins_tests_avfoundation

@(require) import "base:runtime" // feature: video
@(require) import "core:fmt" // feature: video
@(require) import "core:log" // feature: video
@(require) import "core:math" // feature: video
@(require) import "core:mem" // feature: video
@(require) import "core:os" // feature: video
@(require) import "core:slice" // feature: video
@(require) import "core:strings" // feature: video
@(require) import "core:sync" // feature: video
@(require) import "core:testing" // feature: video
@(require) import "core:thread" // feature: video
@(require) import "core:time" // feature: video

import mln_builtins "mln:builtins"
@(require) import mln_engine "mln:engine" // feature: video
@(require) import mln_gfx "mln:gfx" // feature: video
@(require) import mln_style "mln:style" // feature: video
@(require) import "mln:support" // feature: video
@(require) import "mln:support/testkit" // feature: video
@(require) import "mln:sys/darwin" // feature: video
@(require) import mln_wire "mln:wire" // feature: video

// Runs no test in a build without the `video` feature.
@(private)
main :: proc() {
	when ODIN_OS == .Darwin && mln_builtins.FEATURE_VIDEO {
		apple_main()
	}
}

when ODIN_OS == .Darwin && mln_builtins.FEATURE_VIDEO {
	@(private = "file")
	quarters_file: struct {
		once:  sync.Once,
		bytes: []u8, // written once, under once
	}

	// A two-second, 10 fps, 128x96 H.264 video whose quarters are four
	// colors for its first second, and the same colors in other places for
	// its second.
	@(private = "file")
	quarters :: proc() -> []u8 {
		sync.once_do(&quarters_file.once, proc() {
			path := testkit.crate_file("crates/core/builtins", "testdata/video/quarters-apple.mp4")
			bytes, err := os.read_entire_file(path, support.process_allocator())
			fmt.assertf(err == nil, "%s: %s", path, os.error_string(err))
			quarters_file.bytes = bytes
		})
		return quarters_file.bytes
	}

	@(private = "file")
	SIZE :: mln_gfx.Size {
		width  = 128,
		height = 96,
	}
	@(private = "file")
	FIRST :: [4][3]u8{{255, 0, 0}, {0, 255, 0}, {0, 0, 255}, {64, 128, 192}}
	@(private = "file")
	SECOND :: [4][3]u8{FIRST[2], FIRST[0], FIRST[3], FIRST[1]}

	@(private = "file")
	Tests_Entry :: struct {
		name: string,
		test: proc(t: ^testing.T),
	}

	@(private = "file", rodata)
	tests := [?]Tests_Entry {
		{
			"frames_in_memory_arrive_with_the_videos_size_and_colors",
			frames_in_memory_arrive_with_the_videos_size_and_colors,
		},
		{"frames_on_the_gpu_are_iosurface_backed_pixel_buffers", frames_on_the_gpu_are_iosurface_backed_pixel_buffers},
		{"a_paused_video_sends_the_frame_it_seeks_to", a_paused_video_sends_the_frame_it_seeks_to},
		{"a_refused_gpu_frame_comes_again_in_memory", a_refused_gpu_frame_comes_again_in_memory},
		{"the_video_loops", the_video_loops},
		{"a_file_that_isnt_a_video_fails", a_file_that_isnt_a_video_fails},
		{"the_first_url_that_plays_plays", the_first_url_that_plays_plays},
		{
			"dropping_a_player_releases_storage_and_cancels_pending_reads",
			dropping_a_player_releases_storage_and_cancels_pending_reads,
		},
	}

	foreign import core_foundation "system:CoreFoundation.framework"

	@(private = "file", default_calling_convention = "c")
	foreign core_foundation {
		kCFRunLoopDefaultMode: rawptr
		CFRunLoopRunInMode :: proc(mode: rawptr, seconds: f64, return_after_source_handled: u8) -> i32 ---
	}

	// The test that needs the main thread to run no run loop.
	@(private = "file")
	WITHOUT_RUN_LOOP :: "a_main_thread_without_a_run_loop_fails_the_video"

	// The command line of this harness, which takes the arguments that test
	// runners pass. Free it with `args_destroy`.
	@(private = "file")
	Args :: struct {
		list:        bool,
		ignored:     bool,
		exact:       bool,
		json:        bool,
		report_time: bool,
		filters:     [dynamic]string, // Owned; each string Borrowed: valid for the process, as `os.args` is.
		skips:       [dynamic]string, // Owned; each string likewise.
	}

	@(private = "file")
	args_destroy :: proc(self: ^Args) {
		delete(self.filters)
		delete(self.skips)
		self^ = {}
	}

	// Takes the first of `args`; `ok` is false when none is left. An argument
	// that is not UTF-8 ends the process with status 1.
	@(private = "file")
	next_arg :: proc(args: ^[]string) -> (arg: string, ok: bool) {
		if len(args) == 0 {
			return "", false
		}
		arg = args[0]
		args^ = args[1:]
		if _, valid := support.utf8_validate(transmute([]u8)arg); !valid {
			fmt.eprintfln(
				"avfoundation: an argument is not valid UTF-8: %s",
				support.string_from_utf8_lossy(transmute([]u8)arg),
			)
			os.exit(1)
		}
		return arg, true
	}

	@(private = "file")
	args_parse :: proc(allocator := context.allocator) -> Args {
		parsed := Args {
			filters = make([dynamic]string, allocator),
			skips   = make([dynamic]string, allocator),
		}
		args := os.args[1:]
		positional_only := false
		for arg in next_arg(&args) {
			if positional_only {
				append(&parsed.filters, arg)
				continue
			}
			switch arg {
			case "--":
				positional_only = true
			case "--list":
				parsed.list = true
			case "--ignored":
				parsed.ignored = true
			case "--exact":
				parsed.exact = true
			case "--report-time":
				parsed.report_time = true
			case "--format":
				if format, ok := next_arg(&args); ok {
					parsed.json = format == "json"
				}
			case "--skip":
				if skip, ok := next_arg(&args); ok {
					append(&parsed.skips, skip)
				}
			case "--color", "--test-threads", "--logfile", "--shuffle-seed", "-Z":
				next_arg(&args)
			case:
				if strings.has_prefix(arg, "--format=") {
					parsed.json = strings.trim_prefix(arg, "--format=") == "json"
				} else if strings.has_prefix(arg, "--skip=") {
					append(&parsed.skips, strings.trim_prefix(arg, "--skip="))
				} else if !strings.has_prefix(arg, "-") {
					append(&parsed.filters, arg)
				}
			}
		}
		return parsed
	}

	@(private = "file")
	args_matches :: proc(self: ^Args, name: string) -> bool {
		if self.ignored {
			// None of the tests is ignored.
			return false
		}
		any_matches :: proc(patterns: []string, name: string, exact: bool) -> bool {
			for pattern in patterns {
				if name == pattern if exact else strings.contains(name, pattern) {
					return true
				}
			}
			return false
		}
		if len(self.filters) != 0 && !any_matches(self.filters[:], name, self.exact) {
			return false
		}
		return !any_matches(self.skips[:], name, self.exact)
	}

	@(private = "file")
	emit_json :: proc(line: string) {
		fmt.println(line, flush = true)
	}

	// A test, and whether the main thread runs its run loop meanwhile.
	@(private = "file")
	Apple_Main_Available :: struct {
		name:           string,
		test:           proc(t: ^testing.T),
		on_main_thread: bool,
	}

	// What a test's thread runs, and what it finds.
	@(private = "file")
	Apple_Main_Run :: struct {
		test: proc(t: ^testing.T),
		t:    testing.T, // the test thread's until it is joined
	}

	// The body of a test's thread.
	@(private = "file")
	apple_main_run :: proc(run: ^Apple_Main_Run) {
		// core:thread leaves the temp memory of a thread given a context to it.
		defer runtime.default_temp_allocator_destroy(&runtime.global_default_temp_allocator_data)
		defer support.run_thread_destructors()
		support.autorelease_scope()
		run.test(&run.t)
	}

	// Lists the tests for `--list`. Otherwise runs each matching test on a
	// thread while the main thread runs its run loop (when this harness owns
	// the process's main thread); then the one test that needs the main thread
	// to run none.
	//
	// Each test's `context.allocator` is a tracking allocator of its own, and a
	// test that leaks fails.
	@(private = "file")
	apple_main :: proc() {
		context.allocator = support.process_allocator()
		context.logger = log.create_console_logger()
		defer log.destroy_console_logger(context.logger)
		args := args_parse()
		defer args_destroy(&args)
		// Under the iOS test host, UIKit owns the process's main thread and
		// already pumps its run loop while the test binary's `main` runs on a
		// worker thread. Only list and run `WITHOUT_RUN_LOOP` (and pump the
		// main run loop ourselves) when this harness controls the main thread.
		on_main_thread := darwin.pthread_main_np() != 0
		available := make([dynamic]Apple_Main_Available)
		defer delete(available)
		for test in tests {
			append(&available, Apple_Main_Available{test.name, test.test, on_main_thread})
		}
		if on_main_thread {
			append(
				&available,
				Apple_Main_Available{WITHOUT_RUN_LOOP, a_main_thread_without_a_run_loop_fails_the_video, false},
			)
		}
		total := len(available)
		selected := make([dynamic]Apple_Main_Available)
		defer delete(selected)
		for test in available {
			if args_matches(&args, test.name) {
				append(&selected, test)
			}
		}
		filtered_out := total - len(selected)

		if args.list {
			if args.json {
				emit_json(`{"type":"suite","event":"discovery"}`)
				for test in selected {
					emit_json(
						fmt.tprintf(`{{"type":"test","event":"discovered","name":"%s","ignore":false}}`, test.name),
					)
				}
				emit_json(
					fmt.tprintf(
						`{{"type":"suite","event":"completed","tests":%d,"benchmarks":0,"total":%d,"ignored":0}}`,
						len(selected),
						len(selected),
					),
				)
			} else {
				for test in selected {
					fmt.printfln("%s: test", test.name)
				}
			}
			return
		}

		if args.json {
			emit_json(fmt.tprintf(`{{"type":"suite","event":"started","test_count":%d}}`, len(selected)))
		}
		suite_start := mln_style.clock_now(nil)
		failed := make([dynamic]string)
		defer delete(failed)
		for test in selected {
			name := test.name
			if args.json {
				emit_json(fmt.tprintf(`{{"type":"test","event":"started","name":"%s"}}`, name))
			}
			start := mln_style.clock_now(nil)
			run := Apple_Main_Run {
				test = test.test,
			}
			// Lives for the process: what the test leaves to other threads may
			// still use it.
			tracked := new(mem.Tracking_Allocator)
			mem.tracking_allocator_init(tracked, support.heap_allocator())
			test_context := context
			test_context.allocator = mem.tracking_allocator(tracked)
			test_thread := thread.create_and_start_with_poly_data(&run, apple_main_run, test_context, name = name)
			assert(test_thread != nil, "a test thread")
			for test.on_main_thread && !thread.is_done(test_thread) {
				_ = CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, 0)
			}
			thread.destroy(test_thread)
			passed := run.t.error_count == 0
			elapsed := time.duration_seconds(time.tick_diff(start, mln_style.clock_now(nil)))
			if passed {
				passed = expect_no_leaks(name, tracked)
			}
			if args.json {
				event := "ok" if passed else "failed"
				if args.report_time {
					emit_json(
						fmt.tprintf(
							`{{"type":"test","event":"%s","name":"%s","exec_time":%s}}`,
							event,
							name,
							rust_display(elapsed),
						),
					)
				} else {
					emit_json(fmt.tprintf(`{{"type":"test","event":"%s","name":"%s"}}`, event, name))
				}
			} else {
				fmt.printfln("test %s ... %s", name, "ok" if passed else "FAILED")
			}
			if !passed {
				append(&failed, name)
			}
		}
		suite_elapsed := time.duration_seconds(time.tick_diff(suite_start, mln_style.clock_now(nil)))
		passed := len(selected) - len(failed)
		if args.json {
			event := "ok" if len(failed) == 0 else "failed"
			if args.report_time {
				emit_json(
					fmt.tprintf(
						`{{"type":"suite","event":"%s","passed":%d,"failed":%d,"ignored":0,"measured":0,"filtered_out":%d,"exec_time":%s}}`,
						event,
						passed,
						len(failed),
						filtered_out,
						rust_display(suite_elapsed),
					),
				)
			} else {
				emit_json(
					fmt.tprintf(
						`{{"type":"suite","event":"%s","passed":%d,"failed":%d,"ignored":0,"measured":0,"filtered_out":%d}}`,
						event,
						passed,
						len(failed),
						filtered_out,
					),
				)
			}
		} else {
			fmt.printfln("\n%d passed, %d failed", passed, len(failed))
			if len(failed) != 0 {
				b := strings.builder_make(context.temp_allocator)
				for name, i in failed {
					if i != 0 {
						strings.write_string(&b, ", ")
					}
					support.write_rust_debug_str(&b, name)
				}
				fmt.printfln("failures: [%s]", strings.to_string(b))
			}
		}
		if len(failed) != 0 {
			os.exit(1)
		}
	}

	// `x` in the shortest digits that read back as it, in temp memory.
	@(private = "file")
	rust_display :: proc(x: f64) -> string {
		b := strings.builder_make(context.temp_allocator)
		support.write_rust_display_f64(&b, x)
		return strings.to_string(b)
	}

	// How long what a test shared with the main queue, a resource loader's
	// queue and the threads that answer reads may outlive the test.
	@(private = "file")
	LEAK_TIMEOUT :: 10 * time.Second

	// Whether everything the ended test `name` allocated is freed. Other
	// threads and the main queue let go of the last of it, so this runs the
	// main thread's run loop until they have, or `LEAK_TIMEOUT` passed, and
	// then logs each leak.
	@(private = "file")
	expect_no_leaks :: proc(name: string, tracked: ^mem.Tracking_Allocator) -> bool {
		leaks :: proc(tracked: ^mem.Tracking_Allocator) -> int {
			sync.mutex_guard(&tracked.mutex)
			return len(tracked.allocation_map)
		}
		start := mln_style.clock_now(nil)
		for leaks(tracked) != 0 && time.tick_diff(start, mln_style.clock_now(nil)) < LEAK_TIMEOUT {
			_ = CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, 0)
		}
		sync.mutex_guard(&tracked.mutex)
		for _, leak in tracked.allocation_map {
			log.errorf("Memory failure in `%s`: %d bytes leaked", name, leak.size, location = leak.location)
		}
		return len(tracked.allocation_map) == 0
	}

	// A file source of the video and of a file that is none. Other URLs stay
	// pending until the player cancels them.
	@(private = "file")
	Files :: struct {
		using arc:   support.Arc,
		file_source: mln_engine.File_Source,
		requests:    support.Sender(mln_engine.Responder), // Owned.
	}

	@(private = "file", rodata)
	files_vtable := mln_engine.File_Source_VTable {
		load        = files_load,
		can_request = files_can_request,
	}

	// Takes ownership of `files`. Returns a strong reference to memory from
	// `allocator`, which other threads use.
	@(private = "file")
	files_create :: proc(
		files: support.Sender(mln_engine.Responder),
		allocator := context.allocator,
	) -> ^mln_engine.File_Source {
		self := support.arc_create(Files{requests = files}, files_destroy, allocator)
		self.file_source = {
			owner  = &self.arc,
			vtable = &files_vtable,
		}
		return &self.file_source
	}

	@(private = "file")
	files_destroy :: proc(self: ^Files) {
		support.sender_destroy(&self.requests)
	}

	@(private = "file")
	INVALID :: "https://example.com/bogus.mp4?token=private"

	@(private = "file", rodata)
	invalid_bytes: [2048]u8

	// What the thread that answers a request owns.
	@(private = "file")
	Files_Load_Answer :: struct {
		responder: mln_engine.Responder,
		response:  mln_engine.Response,
	}

	@(private = "file")
	files_load :: proc(
		file_source: ^mln_engine.File_Source,
		resource: ^mln_engine.Resource,
		responder: mln_engine.Responder,
	) {
		self := container_of(file_source, Files, "file_source")
		// The library's threads call this.
		context.allocator = self.arc.allocator
		bytes: []u8
		switch resource.url {
		case "https://example.com/quarters.mp4":
			bytes = quarters()
		case INVALID:
			bytes = invalid_bytes[:]
		case:
			_ = support.sender_send(self.requests, responder)
			return
		}
		range := resource.data_range.? or_else {0, max(u64) - 1}
		first, last := range[0], range[1]
		rest := bytes[min(first, u64(len(bytes))):]
		data := slice.clone_to_dynamic(rest[:min(last - first + 1, u64(len(rest)))])
		response := mln_engine.Response {
			body       = mln_engine.Response_Body_Data(mln_wire.shared_bytes_create(data)),
			total_size = u64(len(bytes)),
			allocator  = context.allocator,
		}
		answer := new_clone(Files_Load_Answer{responder = responder, response = response})
		// The detached thread frees itself.
		thread.run_with_poly_data(answer, proc(answer: ^Files_Load_Answer) {
				defer runtime.default_temp_allocator_destroy(&runtime.global_default_temp_allocator_data)
				defer support.run_thread_destructors()
				support.autorelease_scope()
				defer free(answer)
				defer mln_engine.responder_destroy(&answer.responder)
				mln_engine.responder_send(&answer.responder, answer.response)
			}, support.thread_context(context.allocator))
	}

	@(private = "file")
	files_can_request :: proc(file_source: ^mln_engine.File_Source, _resource: ^mln_engine.Resource) -> bool {
		return true
	}

	// A slot's frames and failures, as they arrive.
	@(private = "file")
	Arrivals :: struct {
		using arc: support.Arc,
		mutex:     sync.Mutex,
		count:     u64, // guarded by mutex
		arrived:   sync.Cond,
	}

	// Opens `urls` on the platform's player, with the frames going to a new
	// slot, which refuses GPU frames first if `cpu`.
	//
	// The caller destroys `player` (`player_destroy`) and `watched`
	// (`watched_destroy`). If no player opens, it fails the test and returns
	// `ok = false` and zero values.
	@(private = "file")
	open :: proc(
		t: ^testing.T,
		urls: []string,
		cpu: bool,
		loc := #caller_location,
	) -> (
		player: ^mln_engine.Video_Player,
		watched: Watched,
		ok: bool,
	) {
		slot := mln_engine.frame_slot_create()
		if cpu {
			mln_engine.frame_slot_refuse_gpu_frames(slot)
		}
		arrivals := support.arc_create(Arrivals{})
		woken := support.arc_clone(arrivals)
		mln_engine.frame_slot_set_waker(slot, support.arc_closure_create(woken, proc(env: rawptr) {
				woken := (^^Arrivals)(env)^
				sync.mutex_lock(&woken.mutex)
				woken.count += 1
				sync.mutex_unlock(&woken.mutex)
				sync.cond_broadcast(&woken.arrived)
			}, proc(env: ^^Arrivals) {
				support.arc_release(env^)
			}))
		files, pending := support.channel_make(mln_engine.Responder, mln_engine.responder_destroy)
		watched = Watched {
			slot     = slot,
			arrivals = arrivals,
			pending  = pending,
		}
		players := mln_builtins.platform_players()
		defer mln_engine.video_players_release(players)
		request_urls := make([dynamic]string, 0, len(urls))
		for url in urls {
			append(&request_urls, strings.clone(url))
		}
		err: Maybe(string)
		player, err = mln_engine.video_players_open(
			players,
			{
				urls = request_urls,
				file_source = files_create(files),
				frames = mln_engine.Frame_Sink{slot = support.arc_clone(slot)},
				url_transform = nil,
			},
		)
		if message, failed := err.?; failed {
			watched_destroy(&watched)
			testing.expectf(t, false, "a player: %s", message, loc = loc)
			return nil, {}, false
		}
		return player, watched, true
	}

	// Destroys the player and sets it to nil.
	@(private = "file")
	player_destroy :: proc(player: ^^mln_engine.Video_Player) {
		if player^ == nil {
			return
		}
		player^.vtable.destroy(player^)
		player^ = nil
	}

	// A slot, and what wakes the tests that wait on it.
	@(private = "file")
	Watched :: struct {
		using slot: ^mln_engine.Frame_Slot, // Strong.
		arrivals:   ^Arrivals, // Strong.
		pending:    support.Receiver(mln_engine.Responder), // Owned.
	}

	@(private = "file")
	watched_destroy :: proc(self: ^Watched) {
		support.arc_release(self.slot)
		support.arc_release(self.arrivals)
		support.receiver_destroy(&self.pending)
		self^ = {}
	}

	// Waits, waking with each frame and failure, for `until`, which gets `data`,
	// to return something, which the caller owns.
	@(private = "file")
	watched_wait :: proc(
		self: ^Watched,
		_what: string,
		until: proc(slot: ^mln_engine.Frame_Slot, data: $D) -> Maybe($T),
		data: D,
	) -> T {
		sync.mutex_lock(&self.arrivals.mutex)
		defer sync.mutex_unlock(&self.arrivals.mutex)
		for {
			if value, ok := until(self.slot, data).?; ok {
				return value
			}
			sync.cond_wait(&self.arrivals.arrived, &self.arrivals.mutex)
		}
	}

	// Waits for a frame newer than generation `seen` that `accept`, which gets
	// `data` if there is any, takes, or without `accept`, for any newer one. The
	// caller frees it with `mln_engine.newest_destroy`.
	@(private = "file")
	watched_frame_after :: proc {
		watched_frame_after_plain,
		watched_frame_after_data,
	}

	@(private = "file")
	watched_frame_after_plain :: proc(
		self: ^Watched,
		seen: u64,
		accept: proc(frame: ^mln_engine.Video_Frame) -> bool = nil,
	) -> mln_engine.Newest {
		return watched_frame_after_data(
			self,
			seen,
			proc(frame: ^mln_engine.Video_Frame, accept: proc(frame: ^mln_engine.Video_Frame) -> bool) -> bool {
				return accept == nil || accept(frame)
			},
			accept,
		)
	}

	@(private = "file")
	watched_frame_after_data :: proc(
		self: ^Watched,
		seen: u64,
		accept: proc(frame: ^mln_engine.Video_Frame, data: $D) -> bool,
		data: D,
	) -> mln_engine.Newest {
		Captures :: struct {
			seen:   u64,
			accept: proc(frame: ^mln_engine.Video_Frame, data: D) -> bool,
			data:   D,
		}
		until :: proc(slot: ^mln_engine.Frame_Slot, captures: Captures) -> Maybe(mln_engine.Newest) {
			newest, ok := mln_engine.frame_slot_newer_than(slot, captures.seen)
			if !ok {
				return nil
			}
			if newest.generation > captures.seen && captures.accept(newest.frame, captures.data) {
				return newest
			}
			mln_engine.newest_destroy(&newest)
			return nil
		}
		return watched_wait(self, "a frame", until, Captures{seen, accept, data})
	}

	@(private = "file")
	watched_generation :: proc(self: ^Watched) -> u64 {
		newest, ok := mln_engine.frame_slot_newest(self.slot)
		if !ok {
			return 0
		}
		defer mln_engine.newest_destroy(&newest)
		return newest.generation
	}

	// Waits for the player to fail, and returns why. The caller frees it with
	// `delete`.
	@(private = "file")
	wait_failure :: proc(self: ^Watched) -> string {
		return watched_wait(
			self,
			"a failure",
			proc(slot: ^mln_engine.Frame_Slot, allocator: runtime.Allocator) -> Maybe(string) {
				return mln_engine.frame_slot_failure(slot, allocator)
			},
			context.allocator,
		)
	}

	// The RGB color at `(x, y)` of NV12 planes.
	@(private = "file")
	nv12_rgb :: proc(luma: ^mln_gfx.Cpu_Plane, uv: ^mln_gfx.Cpu_Plane, color: mln_gfx.Yuv_Color, x, y: int) -> [3]u8 {
		sample := [4]f32 {
			f32(luma.data[y * luma.stride + x]) / 255.0,
			f32(uv.data[y / 2 * uv.stride + x / 2 * 2]) / 255.0,
			f32(uv.data[y / 2 * uv.stride + x / 2 * 2 + 1]) / 255.0,
			1.0,
		}
		rgb: [3]u8
		for row, i in mln_gfx.yuv_color_to_rgb_rows(color) {
			value: f32
			for weight, j in row {
				value += weight * sample[j]
			}
			rgb[i] = support.saturating_cast(u8, support.clamp_nan(math.round(value * 255.0), 0.0, 255.0))
		}
		return rgb
	}

	// The NV12 planes that `assert_quarters` reads.
	@(private = "file")
	Nv12 :: struct {
		y:     ^mln_gfx.Cpu_Plane, // Borrowed: valid during the call.
		uv:    ^mln_gfx.Cpu_Plane, // Borrowed: valid during the call.
		color: mln_gfx.Yuv_Color,
	}

	// Checks the center of each quarter of a `SIZE` frame, whose planes are
	// `planes`, against `colors`, within what H.264 changes. False, with
	// the test failed, at the first that differs.
	@(private = "file")
	assert_quarters :: proc(
		t: ^testing.T,
		time_: Maybe(f64),
		colors: [4][3]u8,
		planes: Nv12,
		loc := #caller_location,
	) -> (
		ok: bool,
	) {
		width, height := int(SIZE.width), int(SIZE.height)
		for corner, index in ([4][2]int{{1, 1}, {3, 1}, {1, 3}, {3, 3}}) {
			expected := colors
			actual := nv12_rgb(planes.y, planes.uv, planes.color, width * corner.x / 4, height * corner.y / 4)
			close := true
			for a, channel in actual {
				close &&= abs(int(a) - int(expected[index][channel])) <= 24
			}
			b := strings.builder_make(context.temp_allocator)
			support.write_rust_debug_maybe(&b, time_, support.write_rust_debug_f64)
			testing.expectf(
				t,
				close,
				"quarter %d at %ss: %v, expected %v",
				index,
				strings.to_string(b),
				actual,
				expected[index],
				loc = loc,
			) or_return
		}
		return true
	}

	// Checks a frame in memory's size and quarters. False, with the test failed,
	// when they differ.
	@(private = "file")
	assert_frame :: proc(
		t: ^testing.T,
		frame: ^mln_engine.Video_Frame,
		colors: [4][3]u8,
		loc := #caller_location,
	) -> (
		ok: bool,
	) {
		testing.expect_value(t, frame.size, SIZE, loc = loc) or_return
		nv12, in_memory := &frame.pixels.(mln_engine.Video_Pixels_Nv12)
		testing.expectf(t, in_memory, "an NV12 frame in memory, not %v", frame.pixels, loc = loc) or_return
		planes := Nv12{&nv12.y, &nv12.uv, nv12.color}
		return assert_quarters(t, frame.time, colors, planes, loc = loc)
	}

	// The colors of the frame at `time_`.
	@(private = "file")
	colors_at :: proc(time_: f64) -> [4][3]u8 {
		return FIRST if time_ < 1.0 else SECOND
	}

	@(private = "file")
	frames_in_memory_arrive_with_the_videos_size_and_colors :: proc(t: ^testing.T) {
		player, slot, ok := open(t, {"https://example.com/quarters.mp4"}, true)
		defer player_destroy(&player)
		defer watched_destroy(&slot)
		if !ok do return
		newest := watched_frame_after(&slot, 0)
		defer mln_engine.newest_destroy(&newest)
		time_, timed := newest.frame.time.?
		if !testing.expect(t, timed, "a frame time") do return
		assert_frame(t, newest.frame, colors_at(time_))
	}

	@(private = "file")
	frames_on_the_gpu_are_iosurface_backed_pixel_buffers :: proc(t: ^testing.T) {
		player, slot, ok := open(t, {"https://example.com/quarters.mp4"}, false)
		defer player_destroy(&player)
		defer watched_destroy(&slot)
		if !ok do return
		newest := watched_frame_after(&slot, 0)
		defer mln_engine.newest_destroy(&newest)
		if !testing.expect_value(t, newest.frame.size, SIZE) do return
		native, on_gpu := newest.frame.pixels.(^mln_gfx.Gpu_Image)
		if !testing.expect(t, on_gpu, "expected a GPU frame") do return
		frame, is_frame := mln_gfx.as_gpu_frame(native)
		is_pixel_buffer := false
		cv_pixel_buffer: ^mln_gfx.Gpu_Frame_Cv_Pixel_Buffer
		if is_frame {
			cv_pixel_buffer, is_pixel_buffer = &frame.(mln_gfx.Gpu_Frame_Cv_Pixel_Buffer)
		}
		if !testing.expectf(t, is_pixel_buffer, "a CVPixelBuffer frame, not %v", newest.frame.pixels) do return
		// The frame holds the buffer.
		buffer := darwin.CVPixelBufferRef(rawptr(cv_pixel_buffer.buffer))
		color := cv_pixel_buffer.color
		if !testing.expect(t, darwin.CVPixelBufferGetIOSurface(buffer) != nil, "an IOSurface-backed buffer") do return
		if !testing.expect_value(t, color.range, mln_gfx.Yuv_Range.Limited) do return
		locked := darwin.CVPixelBufferLockBaseAddress(buffer, {.ReadOnly})
		if !testing.expect_value(t, locked, darwin.kCVReturnSuccess) do return
		// A copy of a plane of the locked buffer, which has `rows` rows of `stride`
		// bytes.
		plane :: proc(buffer: darwin.CVPixelBufferRef, index: uint) -> mln_gfx.Cpu_Plane {
			stride := int(darwin.CVPixelBufferGetBytesPerRowOfPlane(buffer, index))
			rows := int(darwin.CVPixelBufferGetHeightOfPlane(buffer, index))
			base := (^u8)(darwin.CVPixelBufferGetBaseAddressOfPlane(buffer, index))
			return {data = slice.clone_to_dynamic(slice.from_ptr(base, stride * rows)), stride = stride}
		}
		y, uv := plane(buffer, 0), plane(buffer, 1)
		defer mln_gfx.cpu_plane_destroy(&y)
		defer mln_gfx.cpu_plane_destroy(&uv)
		darwin.CVPixelBufferUnlockBaseAddress(buffer, {.ReadOnly})
		time_ := newest.frame.time.? or_else 0.0
		planes := Nv12{&y, &uv, color}
		assert_quarters(t, newest.frame.time, colors_at(time_), planes)
	}

	// Whether the frame's time is within 0.15 s of `target`.
	@(private = "file")
	near :: proc(frame: ^mln_engine.Video_Frame, target: f64) -> bool {
		time_, timed := frame.time.?
		return timed && abs(time_ - target) < 0.15
	}

	@(private = "file")
	a_paused_video_sends_the_frame_it_seeks_to :: proc(t: ^testing.T) {
		player, slot, ok := open(t, {"https://example.com/quarters.mp4"}, true)
		defer player_destroy(&player)
		defer watched_destroy(&slot)
		if !ok do return
		mln_engine.video_player_pause(player)
		for target in ([2]time.Duration{1500 * time.Millisecond, 250 * time.Millisecond}) {
			seen := watched_generation(&slot)
			mln_engine.video_player_seek(player, target)
			target_ := time.duration_seconds(target)
			newest := watched_frame_after(&slot, seen, near, target_)
			defer mln_engine.newest_destroy(&newest)
			if !assert_frame(t, newest.frame, colors_at(target_)) do return
		}
		seen := watched_generation(&slot)
		mln_engine.video_player_play(player)
		played := watched_frame_after(&slot, seen, proc(frame: ^mln_engine.Video_Frame) -> bool {
			time_, timed := frame.time.?
			return timed && time_ > 0.5
		})
		mln_engine.newest_destroy(&played)
	}

	// A paused video whose renderer refuses its GPU frame sends that frame
	// again in memory, as no other comes.
	@(private = "file")
	a_refused_gpu_frame_comes_again_in_memory :: proc(t: ^testing.T) {
		player, slot, ok := open(t, {"https://example.com/quarters.mp4"}, false)
		defer player_destroy(&player)
		defer watched_destroy(&slot)
		if !ok do return
		first := watched_frame_after(&slot, 0)
		mln_engine.newest_destroy(&first)
		mln_engine.video_player_pause(player)
		mln_engine.video_player_seek(player, 1500 * time.Millisecond)
		target := 1.5
		paused := watched_frame_after(&slot, 0, near, target)
		defer mln_engine.newest_destroy(&paused)
		_, on_gpu := paused.frame.pixels.(^mln_gfx.Gpu_Image)
		if !testing.expectf(t, on_gpu, "%v", paused.frame.pixels) do return
		mln_engine.frame_slot_refuse_gpu_frames(slot.slot)
		again := watched_frame_after(&slot, paused.generation)
		defer mln_engine.newest_destroy(&again)
		if !testing.expect_value(t, again.frame.time, paused.frame.time) do return
		assert_frame(t, again.frame, SECOND)
	}

	@(private = "file")
	the_video_loops :: proc(t: ^testing.T) {
		player, slot, ok := open(t, {"https://example.com/quarters.mp4"}, true)
		defer player_destroy(&player)
		defer watched_destroy(&slot)
		if !ok do return
		first := watched_frame_after(&slot, 0)
		defer mln_engine.newest_destroy(&first)
		late := watched_frame_after(&slot, first.generation, proc(frame: ^mln_engine.Video_Frame) -> bool {
			time_, timed := frame.time.?
			return timed && time_ > 1.5
		})
		defer mln_engine.newest_destroy(&late)
		late_time := late.frame.time.? or_else 0.0
		looped := watched_frame_after(
			&slot,
			late.generation,
			proc(frame: ^mln_engine.Video_Frame, late_time: f64) -> bool {
				time_, timed := frame.time.?
				return timed && time_ < late_time - 1.0
			},
			late_time,
		)
		mln_engine.newest_destroy(&looped)
	}

	@(private = "file")
	a_file_that_isnt_a_video_fails :: proc(t: ^testing.T) {
		player, slot, ok := open(t, {INVALID}, true)
		defer player_destroy(&player)
		defer watched_destroy(&slot)
		if !ok do return
		failure := wait_failure(&slot)
		defer delete(failure)
		if !testing.expect(
			t,
			!strings.contains(failure, "private") && !strings.contains(failure, "example.com"),
			failure,
		) {
			return
		}
		// The failed player releases storage even while its handle is alive.
		pending, received := support.receiver_recv(slot.pending)
		defer mln_engine.responder_destroy(&pending)
		if !testing.expect(t, !received) do return
		newest, has_frame := mln_engine.frame_slot_newest(slot.slot)
		defer mln_engine.newest_destroy(&newest)
		testing.expect(t, !has_frame)
	}

	@(private = "file")
	the_first_url_that_plays_plays :: proc(t: ^testing.T) {
		player, slot, ok := open(t, {INVALID, "https://example.com/quarters.mp4"}, true)
		defer player_destroy(&player)
		defer watched_destroy(&slot)
		if !ok do return
		newest := watched_frame_after(&slot, 0)
		defer mln_engine.newest_destroy(&newest)
		if !testing.expect_value(t, newest.frame.size, SIZE) do return
		testing.expect_value(t, mln_engine.frame_slot_failure(slot.slot, context.temp_allocator), nil)
	}

	@(private = "file")
	dropping_a_player_releases_storage_and_cancels_pending_reads :: proc(t: ^testing.T) {
		player, slot, ok := open(t, {"https://example.com/quarters.mp4"}, true)
		defer watched_destroy(&slot)
		defer player_destroy(&player)
		if !ok do return
		first := watched_frame_after(&slot, 0)
		mln_engine.newest_destroy(&first)
		player_destroy(&player)
		unexpected, received := support.receiver_recv(slot.pending)
		defer mln_engine.responder_destroy(&unexpected)
		if !testing.expect(t, !received) do return

		never_player, never_slot, never_ok := open(t, {"https://example.com/never.mp4"}, true)
		defer watched_destroy(&never_slot)
		defer player_destroy(&never_player)
		if !never_ok do return
		pending, requested := support.receiver_recv(never_slot.pending)
		defer mln_engine.responder_destroy(&pending)
		if !testing.expect(t, requested, "a pending read") do return
		cancel, cancelled := support.channel_make(struct {})
		defer support.receiver_destroy(&cancelled)
		mln_engine.responder_on_cancel(&pending, support.job_make(cancel, proc(cancel: ^support.Sender(struct {})) {
				sent := support.sender_send(cancel^)
				assert(sent, "the test waits for the cancel")
			}, proc(cancel: ^support.Sender(struct {})) {
				support.sender_destroy(cancel)
			}))
		player_destroy(&never_player)
		_, ran := support.receiver_recv(cancelled)
		if !testing.expect(t, ran, "the player cancels its read") do return
		testing.expect(t, mln_engine.responder_is_cancelled(&pending))
	}

	// Run without the main thread's run loop, as a command-line render
	// would: the video fails rather than keep a still render waiting.
	@(private = "file")
	a_main_thread_without_a_run_loop_fails_the_video :: proc(t: ^testing.T) {
		player, slot, ok := open(t, {"https://example.com/quarters.mp4"}, true)
		defer player_destroy(&player)
		defer watched_destroy(&slot)
		if !ok do return
		failure := wait_failure(&slot)
		defer delete(failure)
		testing.expect(t, strings.contains(failure, "run loop"), failure)
	}
}
