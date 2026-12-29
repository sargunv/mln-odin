#+test
#+private file
package mln_tools_bench

// feature: sqlite-cache
@(require) import "base:runtime"
// feature: sqlite-cache
@(require) import "core:fmt"
// feature: sqlite-cache
@(require) import "core:os"
// feature: sqlite-cache
@(require) import "core:strings"
// feature: sqlite-cache
@(require) import "core:sync"
// feature: sqlite-cache
@(require) import "core:testing"
// feature: sqlite-cache
@(require) import "core:time"

import mln_engine "mln:engine"
// feature: sqlite-cache
@(require) import "mln:support"
// feature: sqlite-cache
@(require) import "mln:support/testkit"
// feature: sqlite-cache
@(require) import mln_bench_workload "mln:tools/bench/workload"

when mln_engine.HAS_CACHE_DATABASE {
	// Answers `https://t/<n>` with a body of `n` bytes.
	Sized :: struct {
		using arc:      support.Arc,
		network_origin: Network_Origin,
	}

	@(rodata)
	sized_vtable := Network_Origin_VTable {
		answer = sized_answer,
	}

	// Returns a strong reference.
	sized_create :: proc() -> ^Network_Origin {
		self := support.arc_create(Sized{})
		self.network_origin = {
			owner  = &self.arc,
			vtable = &sized_vtable,
		}
		return &self.network_origin
	}

	sized_answer :: proc(
		network_origin: ^Network_Origin,
		resource: ^mln_engine.Resource,
		allocator: runtime.Allocator,
	) -> Answer {
		size, ok := support.parse_int(uint, resource.url[strings.last_index_byte(resource.url, '/') + 1:])
		fmt.assertf(ok, "a size: %s", resource.url)
		return {
			status = 200,
			headers = make([dynamic]Answer_Header, allocator),
			body = make([dynamic]u8, size, allocator),
			wire = HEADER_BYTES + u64(size),
		}
	}

	// 100 ms to the first byte, then 13,000 bytes a second: a body of 1,000
	// bytes and its headers take another 100 ms alone.
	LINK :: Profile {
		rtt       = 100 * time.Millisecond,
		bandwidth = u64(13_000),
	}

	Answers_Responses :: struct {
		using arc: support.Arc,
		mutex:     sync.Mutex,
		responses: [dynamic]mln_engine.Response, // guarded by mutex. Owned.
	}

	// The answers to a request: a strong reference.
	Answers :: ^Answers_Responses

	answers_default :: proc() -> Answers {
		return support.arc_create(
			Answers_Responses{responses = make([dynamic]mln_engine.Response)},
			proc(self: Answers) {
				support.destroy_list(&self.responses, mln_engine.response_destroy)
			},
		)
	}

	answers_len :: proc(answers: Answers) -> int {
		sync.guard(&answers.mutex)
		return len(answers.responses)
	}

	// The caller owns the request and the reference to its answers.
	request :: proc(network: ^Network, url: string) -> (request_: mln_engine.Request, answers: Answers) {
		answers = answers_default()
		saved := support.arc_clone(answers)
		responder: mln_engine.Responder
		request_, responder = mln_engine.request_make(
			support.closure_create(saved, proc(env: rawptr, response: mln_engine.Response) {
					saved := (^Answers)(env)^
					sync.guard(&saved.mutex)
					append(&saved.responses, response)
				}, proc(env: ^Answers) {
					support.arc_release(env^)
				}),
		)
		resource := mln_engine.resource_source(url)
		defer mln_engine.resource_destroy(&resource)
		mln_engine.file_source_load(network.source, &resource, responder)
		return request_, answers
	}

	// Runs frames until `answers` has `n` answers, and returns at which.
	frames_until :: proc(t: ^testing.T, network: ^Network, answers: Answers, n: int, loc := #caller_location) -> u64 {
		for frame in u64(0) ..< 1000 {
			network_pump(network)
			if answers_len(answers) >= n {
				return frame
			}
			network_advance(network)
		}
		testing.fail_now(t, "no answer", loc)
	}

	// Expects the answer `i` to have `expected` bytes of data. The caller holds
	// the answers' lock.
	expect_data_len :: proc(t: ^testing.T, answers: Answers, i, expected: int, loc := #caller_location) {
		data := mln_engine.response_data(&answers.responses[i])
		testing.expect(t, data != nil && len(data.bytes) == expected, loc = loc)
	}

	@(test)
	support__network__tests__a_transfer_takes_a_round_trip_and_its_share_of_the_bandwidth :: proc(t: ^testing.T) {
		testkit.begin(t)
		{
			network := network_to(sized_create(), LINK)
			defer network_destroy(&network)
			one, answers := request(&network, "https://t/1000")
			defer mln_engine.request_destroy(&one)
			defer support.arc_release(answers)
			// 200 ms: the frame of 200.000004 ms.
			testing.expect_value(t, frames_until(t, &network, answers, 1), 12)
			sync.guard(&answers.mutex)
			expect_data_len(t, answers, 0, 1000)
		}

		// Two at once take twice as long to receive: 300 ms.
		network := network_to(sized_create(), LINK)
		defer network_destroy(&network)
		first_request, first := request(&network, "https://t/a/1000")
		defer mln_engine.request_destroy(&first_request)
		defer support.arc_release(first)
		second_request, second := request(&network, "https://t/b/1000")
		defer mln_engine.request_destroy(&second_request)
		defer support.arc_release(second)
		testing.expect_value(t, frames_until(t, &network, first, 1), 18)
		testing.expectf(t, answers_len(second) == 1, "both at once: %d", answers_len(second))
		testing.expect_value(t, network_counts(&network), Counts{requests = 2, bytes = 2600})
	}

	@(test)
	support__network__tests__an_outage_fails_the_transfers_until_the_backoff_retries_after_it :: proc(t: ^testing.T) {
		testkit.begin(t)
		profile := profile_link(100, nil)
		profile.outage = Profile_Outage{500 * time.Millisecond, 2_000 * time.Millisecond}
		network := network_to(sized_create(), profile)
		defer network_destroy(&network)
		network_begin_faults(&network)
		for _ in 0 ..< 27 {
			network_pump(&network)
			network_advance(&network)
		}
		// In flight at 450 ms when the outage starts at 500 ms: it fails
		// then. The online file source retries after a second, at 1.5 s,
		// which fails too, and after two more, at 3.6 s, whose answer comes
		// at 3.7 s: the frame of 3,700.00007 ms.
		request_, answers := request(&network, "https://t/10")
		defer mln_engine.request_destroy(&request_)
		defer support.arc_release(answers)
		testing.expect_value(t, frames_until(t, &network, answers, 3), 222 - 27)
		sync.guard(&answers.mutex)
		testing.expect(
			t,
			mln_engine.response_is_error(&answers.responses[0]) && mln_engine.response_is_error(&answers.responses[1]),
		)
		expect_data_len(t, answers, 2, 10)
		counts := network_counts(&network)
		testing.expect_value(t, counts.requests, 3)
		testing.expect_value(t, counts.retries, 2)
		testing.expect_value(t, counts.wasted, 0)
	}

	@(test)
	support__network__tests__a_server_error_is_retried_after_a_second :: proc(t: ^testing.T) {
		testkit.begin(t)
		profile := profile_link(0, nil)
		profile.server_errors = 1000
		network := network_to(sized_create(), profile)
		defer network_destroy(&network)
		network_begin_faults(&network)
		request_, answers := request(&network, "https://t/10")
		defer mln_engine.request_destroy(&request_)
		defer support.arc_release(answers)
		// Each 503 comes the frame after its transfer starts, and the next
		// starts a second after it came: 503s at frames 1, 62 and 123.
		testing.expect_value(t, frames_until(t, &network, answers, 3), 123)
		{
			sync.guard(&answers.mutex)
			for &response in answers.responses {
				testing.expect(t, mln_engine.response_is_error(&response))
			}
		}
		counts := network_counts(&network)
		testing.expect_value(t, counts.requests, 3)
		testing.expect_value(t, counts.retries, 2)
		testing.expect_value(t, counts.bytes, 3 * HEADER_BYTES)
		testing.expect_value(t, counts.wasted, 3 * HEADER_BYTES)
	}

	@(test)
	support__network__tests__a_cancelled_transfer_wastes_what_it_received :: proc(t: ^testing.T) {
		testkit.begin(t)
		network := network_to(sized_create(), LINK)
		defer network_destroy(&network)
		request_, answers := request(&network, "https://t/1000")
		defer support.arc_release(answers)
		// At 150 ms, half of its 1,300 bytes have come.
		for _ in 0 ..< 9 {
			network_pump(&network)
			network_advance(&network)
		}
		counts := network_counts(&network)
		testing.expectf(t, counts.bytes == 650, "what has come so far: %d", counts.bytes)
		mln_engine.request_destroy(&request_)
		network_pump(&network)
		network_advance(&network)
		testing.expect(t, network_is_idle(&network))
		testing.expect(t, answers_len(answers) == 0)
		testing.expect_value(
			t,
			network_counts(&network),
			Counts{requests = 1, cancelled = 1, bytes = 650, wasted = 650},
		)
	}

	@(test)
	support__network__tests__faults_depend_on_the_transfer_alone :: proc(t: ^testing.T) {
		testkit.begin(t)
		state := state_make(LOCAL)
		defer state_destroy(&state)
		state.faults_from = u64(0)
		fails :: proc(state: ^State, attempt: u64) -> (drawn: [200]bool) {
			for &draws, n in drawn {
				draws = state_draws(state, fmt.tprintf("https://t/%d", n), attempt, 0, 100)
			}
			return drawn
		}
		testing.expect_value(t, fails(&state, 1), fails(&state, 1))
		testing.expect(t, fails(&state, 1) != fails(&state, 2), "a retry draws anew")
		failed := 0
		for draws in fails(&state, 1) {
			failed += 1 if draws else 0
		}
		testing.expectf(t, 10 <= failed && failed <= 30, "%d of 200 at 10%%", failed)
		before := state_make(LOCAL)
		defer state_destroy(&before)
		testing.expect(t, !state_draws(&before, "https://t/1", 1, 0, 1000), "no faults before they begin")
	}

	// `profile_link` and `mbit` give the profiles that are spelled out.
	@(test)
	port__support__network__const_asserts :: proc(t: ^testing.T) {
		testkit.begin(t)
		testing.expect_value(t, LOCAL, profile_link(0, nil))
		testing.expect_value(t, CDN, profile_link(50, mbit(500)))
		testing.expect_value(t, MOBILE_4G, profile_link(170, mbit(90)))
		testing.expect_value(t, SLOW, profile_link(300, mbit(16)))
		flaky := MOBILE_4G
		flaky.failures = 20
		flaky.outage = Profile_Outage{time.Second, 4 * time.Second}
		testing.expect_value(t, FLAKY, flaky)
		testing.expect_value(t, LINK, profile_link(100, u64(13_000)))
	}

	// Dropping a network drops its transfers without an answer, whether they
	// have started, are in flight or have ended; the leak check covers what they
	// own.
	@(test)
	port__support__network__a_dropped_network_leaves_its_transfers_unanswered :: proc(t: ^testing.T) {
		testkit.begin(t)
		expect_no_data :: proc(t: ^testing.T, answers: Answers, loc := #caller_location) {
			sync.guard(&answers.mutex)
			for &response in answers.responses {
				testing.expect(t, mln_engine.response_data(&response) == nil, loc = loc)
			}
		}
		network := network_to(sized_create(), profile_link(20, u64(1_000_000)))
		small_request, small := request(&network, "https://t/10")
		defer mln_engine.request_destroy(&small_request)
		defer support.arc_release(small)
		large_request, large := request(&network, "https://t/1000000")
		defer mln_engine.request_destroy(&large_request)
		defer support.arc_release(large)
		network_pump(&network)
		{
			sync.guard(&network.simulator.state_mutex)
			testing.expect_value(t, len(network.simulator.state.started), 2)
		}
		// The small transfer ends in the second frame, and isn't pumped; the
		// large one takes a second.
		network_advance(&network)
		network_advance(&network)
		{
			sync.guard(&network.simulator.state_mutex)
			testing.expect_value(t, len(network.simulator.state.ended), 1)
			testing.expect_value(t, len(network.simulator.state.flight), 1)
		}
		testing.expect(t, !network_is_idle(&network))
		network_destroy(&network)
		expect_no_data(t, small)
		expect_no_data(t, large)

		network = network_to(sized_create(), LOCAL)
		started_request, started := request(&network, "https://t/10")
		defer mln_engine.request_destroy(&started_request)
		defer support.arc_release(started)
		network_pump(&network)
		testing.expect(t, !network_is_idle(&network))
		network_destroy(&network)
		expect_no_data(t, started)
	}

	// Answers `https://t/<name>/<n>` with a body of `n` bytes, or for `n` of 404
	// a 404.
	Refusing :: struct {
		using arc:      support.Arc,
		network_origin: Network_Origin,
	}

	@(rodata)
	refusing_vtable := Network_Origin_VTable {
		answer = proc(_: ^Network_Origin, resource: ^mln_engine.Resource, allocator: runtime.Allocator) -> Answer {
			size, ok := support.parse_int(int, resource.url[strings.last_index_byte(resource.url, '/') + 1:])
			fmt.assertf(ok, "a size: %s", resource.url)
			headers := make([dynamic]Answer_Header, allocator)
			if size == 404 {
				return {status = 404, headers = headers, body = make([dynamic]u8, allocator), wire = HEADER_BYTES}
			}
			return {
				status = 200,
				headers = headers,
				body = make([dynamic]u8, size, allocator),
				wire = HEADER_BYTES + u64(size),
			}
		},
	}

	// The answers since the last frame, as ` <request>:<answer>` each.
	Log :: struct {
		mutex: sync.Mutex,
		text:  strings.Builder, // guarded by mutex. Borrowed.
	}

	// Writes the network's counts and answers after each frame of the script that
	// `seed` draws.
	run_script :: proc(out: ^strings.Builder, seed: u64) {
		hostile := Profile {
			rtt           = 80 * time.Millisecond,
			bandwidth     = u64(100_000),
			failures      = 200,
			server_errors = 150,
			outage        = Profile_Outage{1_500 * time.Millisecond, 2_250 * time.Millisecond},
		}
		instant := hostile
		instant.bandwidth = nil
		profiles := [?]Profile{LOCAL, CDN, MOBILE_4G, SLOW, FLAKY, hostile, instant}
		random := Random(seed)
		origin := support.arc_create(Refusing{})
		origin.network_origin = {
			owner  = &origin.arc,
			vtable = &refusing_vtable,
		}
		network := network_to(&origin.network_origin, profiles[seed % len(profiles)])
		defer network_destroy(&network)
		faults_at := random_below(&random, 60)
		log := Log {
			text = strings.builder_make(context.temp_allocator),
		}
		requests := make([dynamic]mln_engine.Request)
		defer {
			support.destroy_list(&requests, mln_engine.request_destroy)
		}
		last: string
		fmt.sbprintfln(out, "network %d", seed)
		for frame in 0 ..< 420 {
			if frame == faults_at {
				network_begin_faults(&network)
			}
			if random_below(&random, 150) == 0 {
				network_set_profile(&network, profiles[random_below(&random, len(profiles))])
			}
			if frame < 240 && random_below(&random, 5) == 0 {
				more := 1 + random_below(&random, 4)
				for _ in 0 ..< more {
					sizes := [?]int{10, 1_000, 20_000, 65_536, 404}
					size := sizes[random_below(&random, len(sizes))]
					resource := mln_engine.resource_source(
						fmt.tprintf("https://t/%d/%d", random_below(&random, 6), size),
					)
					defer mln_engine.resource_destroy(&resource)
					if random_below(&random, 4) == 0 {
						resource.data_range = [2]u64{u64(random_below(&random, 3)), 7}
					}
					Saved :: struct {
						log:   ^Log, // Borrowed.
						index: int,
					}
					request, responder := mln_engine.request_make(
						support.closure_create(
							Saved{&log, len(requests)},
							proc(env: rawptr, response: mln_engine.Response) {
								saved := (^Saved)(env)
								response := response
								defer mln_engine.response_destroy(&response)
								sync.guard(&saved.log.mutex)
								fmt.sbprintf(&saved.log.text, " %d:", saved.index)
								if data := mln_engine.response_data(&response); data != nil {
									fmt.sbprint(&saved.log.text, len(data.bytes))
								} else {
									fmt.sbprint(
										&saved.log.text,
										"error" if mln_engine.response_is_error(&response) else "none",
									)
								}
							},
						),
					)
					mln_engine.file_source_load(network.source, &resource, responder)
					append(&requests, request)
				}
			}
			if len(requests) > 0 && random_below(&random, 20) == 0 {
				mln_engine.request_destroy(&requests[random_below(&random, len(requests))])
			}
			network_pump(&network)
			network_advance(&network)
			counts := network_counts(&network)
			line := fmt.tprintf(
				"%d %d %d %d %d %d %t",
				counts.requests,
				counts.cancelled,
				counts.bytes,
				counts.wasted,
				counts.retries,
				counts.refetches,
				network_is_idle(&network),
			)
			sync.guard(&log.mutex)
			answers := strings.to_string(log.text)
			if line == last && answers == "" {
				continue
			}
			last = line
			fmt.sbprintfln(out, "%d %s%s", frame, line, answers)
			strings.builder_reset(&log.text)
		}
	}

	@(test)
	port__support__network__golden_scripts :: proc(t: ^testing.T) {
		testkit.begin(t)
		out := strings.builder_make(context.temp_allocator)
		for seed in u64(0) ..< 14 {
			run_script(&out, seed)
		}
		expect_golden(t, strings.to_string(out), "support-01/network.txt")
	}

	STYLE ::
		`{"version":8,"name":"é","sources":{"b":{"type":"vector","url":"pmtiles://asset://tiles/street.pmtiles"},` +
		`"geo":{"type":"geojson","data":"asset://a.geojson"},` +
		`"web":{"type":"vector","url":"https://example.com/t.json"},` +
		`"a":{"url":"pmtiles://asset://tiles/world.pmtiles","type":"vector"}},"sprite":"asset://sprites/ofm",` +
		`"glyphs":"asset://glyphs/{fontstack}/{range}.pbf?asset://","layers":[]}`

	// Writes what `server` answers a request for `path`.
	ask :: proc(
		out: ^strings.Builder,
		server: ^Server,
		path: string,
		range: Maybe([2]u64) = nil,
		etag: Maybe(string) = nil,
	) {
		resource := mln_engine.resource_source(fmt.tprintf("https://bench.invalid/%s", path))
		defer mln_engine.resource_destroy(&resource)
		resource.data_range = range
		fmt.sbprintf(out, "%s ", path)
		if bounds, ok := range.?; ok {
			fmt.sbprintf(out, "Some((%d, %d)) ", bounds[0], bounds[1])
		} else {
			strings.write_string(out, "None ")
		}
		if text, ok := etag.?; ok {
			resource.prior = mln_engine.Prior {
				etag      = strings.clone(text),
				allocator = context.allocator,
			}
			fmt.sbprintf(out, "Some(%q)", text)
		} else {
			strings.write_string(out, "None")
		}
		answer := network_origin_answer(&server.network_origin, &resource, context.allocator)
		defer answer_destroy(&answer)
		fmt.sbprintf(out, " -> %d [", answer.status)
		for header, i in answer.headers {
			fmt.sbprintf(out, "%s(%q, %q)", ", " if i > 0 else "", header.name, header.value)
		}
		// FNV-1a, and an 0xff after the body.
		hash := u64(0xcbf2_9ce4_8422_2325)
		for byte_ in answer.body {
			hash = (hash ~ u64(byte_)) * 0x0100_0000_01b3
		}
		hash = (hash ~ 0xff) * 0x0100_0000_01b3
		fmt.sbprintfln(out, "] %d %016x %d", len(answer.body), hash, answer.wire)
	}

	@(test)
	port__support__network__server_golden :: proc(t: ^testing.T) {
		testkit.begin(t)
		dir := testkit.temp_dir(t)
		join :: proc(dir, path: string) -> string {
			return support.path_join(dir, path, context.temp_allocator)
		}
		testing.expect_value(t, os.make_directory_all(join(dir, "tiles")), nil)
		testing.expect_value(t, os.make_directory_all(join(dir, "glyphs/Noto Sans")), nil)
		archives := testkit.package_file("../../third_party/pmtiles/testdata/archives")
		testing.expect_value(
			t,
			os.copy_file(join(dir, "tiles/street.pmtiles"), join(archives, "plain-gzip.pmtiles")),
			nil,
		)
		testing.expect_value(
			t,
			os.copy_file(join(dir, "tiles/world.pmtiles"), join(archives, "many-entries-gzip.pmtiles")),
			nil,
		)
		testing.expect_value(t, os.write_entire_file(join(dir, "glyphs/Noto Sans/0-255.pbf"), "glyphs"), nil)
		fixtures := Fixtures {
			{
				dir = strings.clone(dir),
				manifest = mln_bench_workload.manifest_current(),
				allocator = context.allocator,
			},
		}
		defer fixtures_destroy(&fixtures)

		out := strings.builder_make(context.temp_allocator)
		for serve in Serve {
			server := server_create(&fixtures, STYLE, serve)
			defer support.arc_release(server)
			fmt.sbprintfln(&out, "server %s", server.style)
			paths := []string {
				"style.json",
				"tiles/street.json",
				"tiles/world.json",
				"tiles/street/0/0/0",
				"tiles/street/1/1/0",
				"tiles/street/3/7/7/past",
				"tiles/world/3/7/7",
				"tiles/street/9/1/1",
				"tiles/street/300/1/1",
				"tiles/street/3/7",
				"tiles/streets/3/7/7",
			}
			for path in paths {
				ask(&out, server, path)
			}
			ask(&out, server, "tiles/street.pmtiles", [2]u64{0, 126})
			ask(&out, server, "tiles/street.pmtiles", [2]u64{100, 200_000})
			ask(&out, server, "tiles/street.pmtiles", [2]u64{200_000, 200_001})
			ask(&out, server, "tiles/cjk.pmtiles", [2]u64{0, 126})
			ask(&out, server, "glyphs/Noto%20Sans/0-255.pbf")
			ask(&out, server, "glyphs/Noto%20Sans/256-511.pbf")
			ask(&out, server, "glyphs")
			etag := `"04c9c0dacadde98e"`
			ask(&out, server, "style.json", etag = etag)
			ask(&out, server, "style.json", etag = `"other"`)
			server_set_expired(server, true)
			ask(&out, server, "style.json")
			ask(&out, server, "style.json", etag = etag)
		}
		for tile in ([][3]u32{{0, 0, 0}, {1, 0, 1}, {4, 9, 9}, {5, 0, 0}, {9, 1, 1}}) {
			fmt.sbprintf(&out, "tile %d/%d/%d ", tile[0], tile[1], tile[2])
			if data, ok := fixtures_tile(&fixtures, .Street, u8(tile[0]), tile[1], tile[2]); ok {
				defer delete(data)
				fmt.sbprintfln(&out, "Some(%v)", data[:])
			} else {
				strings.write_string(&out, "None\n")
			}
		}
		expect_golden(t, strings.to_string(out), "support-01/server.txt")
	}

	@(test)
	port__support__network__counts_declare_what_was_added :: proc(t: ^testing.T) {
		testkit.begin(t)
		bench := bench_make()
		defer bench_destroy(&bench)
		now := Counts {
			requests  = 107,
			cancelled = 26,
			bytes     = 3_005,
			wasted    = 404,
			retries   = 53,
			refetches = 62,
		}
		counts_declare(&now, &bench, {requests = 7, cancelled = 6, bytes = 5, wasted = 4, retries = 3, refetches = 2})
		expected := []Metric {
			{name = "requests", kind = .Count, unit = .Count, value = 100},
			{name = "requests_cancelled", kind = .Count, unit = .Count, value = 20},
			{name = "retries", kind = .Count, unit = .Count, value = 50},
			{name = "refetches", kind = .Count, unit = .Count, value = 60},
			{name = "bytes_transferred", kind = .Count, unit = .Bytes, value = 3_000},
			{name = "bytes_wasted", kind = .Count, unit = .Bytes, value = 400},
		}
		testing.expect_value(t, len(bench.own), len(expected))
		for &metric, i in bench.own {
			testing.expectf(t, metric_equal(&metric, &expected[i]), "%v", metric)
		}
	}
}
