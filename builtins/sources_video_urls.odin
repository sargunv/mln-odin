#+test
#+private file
package mln_builtins

@(require) import "core:fmt" // feature: video
@(require) import "core:strings" // feature: video
@(require) import "core:sync" // feature: video
@(require) import "core:testing" // feature: video
@(require) import mln_engine "mln:engine" // feature: video
@(require) import "mln:support" // feature: video
@(require) import "mln:support/testkit" // feature: video

// A video's URLs through the map's resource transform, for a player that
// loads them itself.
//
// Such a player runs in the browser only, so this file is for its tests alone.

when FEATURE_VIDEO {
	// What `transform_urls` answers: the URLs to play, in order, or why none
	// is left.
	//
	// `value` is empty when `err` isn't nil. The callback takes ownership of
	// `value`, whose strings are from the list's allocator; free it with
	// `transformed_destroy`. `err` lives in temp memory.
	Transformed :: struct {
		value: [dynamic]string, // Owned, as is each URL.
		err:   Maybe(string),
	}

	transformed_destroy :: proc(self: ^Transformed) {
		for url in self.value {
			delete(url, self.value.allocator)
		}
		delete(self.value)
		self^ = {}
	}

	Done :: support.Task(Transformed)

	// Rewrites each of `urls` with `transform` as a `Kind.Source` resource
	// and calls `done` once every answer came: with the rewritten URLs, in
	// order, less those the transform failed, or with why it failed them all.
	// Without a transform, or without URLs, `done` gets `urls` at once.
	//
	// Takes ownership of `urls`, with its strings, and of `done`; borrows
	// `transform`, which may be nil.
	transform_urls :: proc(
		urls: [dynamic]string,
		transform: mln_engine.Resource_Transform,
		done: Done,
		allocator := context.allocator,
	) {
		done := done
		if transform == nil || len(urls) == 0 {
			support.task_run(&done, Transformed{value = urls})
			return
		}
		pending := support.arc_create(
			Pending{answers = make([dynamic]Maybe(Pending_Answer), len(urls), allocator), done = done},
			pending_destroy,
			allocator,
		)
		Answer :: struct {
			index:    int,
			original: string, // Owned.
			pending:  ^Pending, // Strong.
		}
		for url, index in urls {
			answer := Answer{index, strings.clone(url, allocator), support.arc_clone(pending)}
			finished := support.task_make(answer, proc(answer: ^Answer, result: mln_engine.Transform_Result) {
					result := result
					defer mln_engine.transformed_destroy(&result.value)
					pending := answer.pending
					allocator := pending.arc.allocator
					done: Done
					answers: [dynamic]Pending_Answer
					finished: bool
					{
						sync.guard(&pending.mutex)
						if answer.index < len(pending.answers) {
							given: Pending_Answer
							if result.err != nil {
								given.err = mln_engine.resource_error_clone(result.err, allocator)
							} else if changed, ok := result.value.url.?; ok {
								given.value = strings.clone(changed, allocator)
							} else {
								given.value = answer.original
								answer.original = ""
							}
							pending.answers[answer.index] = given
						}
						done, answers, finished = pending_finished(pending)
					}
					if finished {
						support.task_run(&done, kept(answers, allocator))
					}
				}, proc(answer: ^Answer) {
					delete(answer.original, answer.pending.arc.allocator)
					support.arc_release(answer.pending)
				}, allocator)
			transform.closure.call(transform.closure.env, .Source, url, finished)
		}
		support.arc_release(pending)
		for url in urls {
			delete(url, urls.allocator)
		}
		delete(urls)
	}

	// What the transform made of one URL, or its error.
	Pending_Answer :: struct {
		value: string, // Owned.
		err:   mln_engine.Resource_Error, // Owned: a clone; nil without an error.
	}

	// `allocator` is the one that made the answer.
	pending_answer_destroy :: proc(self: ^Pending_Answer, allocator := context.allocator) {
		delete(self.value, allocator)
		mln_engine.resource_error_destroy(&self.err, allocator)
		self^ = {}
	}

	// What the callbacks share. Lives only behind its refcount. What it holds
	// is from its Arc's allocator. Crosses threads.
	Pending :: struct {
		using arc: support.Arc,
		mutex:     sync.Mutex,
		// Each URL's answer, once it came.
		answers:   [dynamic]Maybe(Pending_Answer), // guarded by mutex. Owned.
		done:      Done, // guarded by mutex. Owned; zero once it is called.
	}

	pending_destroy :: proc(self: ^Pending) {
		for &entry in self.answers {
			if answer, ok := &entry.?; ok {
				pending_answer_destroy(answer, self.arc.allocator)
			}
		}
		delete(self.answers)
		support.task_discard(&self.done)
	}

	// What `done` gets, once every answer came, the first time. The caller holds
	// the mutex and owns `done` and `answers`.
	@(require_results)
	pending_finished :: proc(self: ^Pending) -> (done: Done, answers: [dynamic]Pending_Answer, ok: bool) {
		for answer in self.answers {
			if answer == nil {
				return
			}
		}
		if self.done.run == nil {
			return
		}
		done = self.done
		self.done = {}
		answers = make([dynamic]Pending_Answer, 0, len(self.answers), self.arc.allocator)
		for &entry in self.answers {
			if answer, came := entry.?; came {
				append(&answers, answer)
			}
			entry = nil
		}
		return done, answers, true
	}

	// The URLs that `answers` kept, or the first failure when they kept none.
	// Takes ownership of `answers`, whose memory is from `allocator`, which the
	// result's is from too.
	@(require_results)
	kept :: proc(answers: [dynamic]Pending_Answer, allocator := context.allocator) -> Transformed {
		urls := make([dynamic]string, allocator)
		failure: Maybe(string)
		for &answer in answers {
			if answer.err == nil {
				append(&urls, answer.value)
				answer.value = ""
			} else if failure == nil {
				failure = strings.clone(answer.err.message, context.temp_allocator)
			}
			pending_answer_destroy(&answer, allocator)
		}
		delete(answers)
		if message, ok := failure.?; ok && len(urls) == 0 {
			delete(urls)
			return {err = fmt.tprintf("the resource transform failed the video's URLs: %s", message)}
		}
		return {value = urls}
	}

	owned_urls :: proc(urls: []string) -> [dynamic]string {
		list := make([dynamic]string, 0, len(urls))
		for url in urls {
			append(&list, strings.clone(url))
		}
		return list
	}

	// A `done` that sets the test's own variable `answer`, which must outlive
	// the call.
	set_answer :: proc(answer: ^Maybe(Transformed)) -> Done {
		return support.task_make(answer, proc(answer: ^^Maybe(Transformed), urls: Transformed) {
			answer^^ = urls
		})
	}

	// Checks that `answer` came (`ok`) with the URLs `expected`. Takes
	// ownership of `answer`.
	expect_urls :: proc(t: ^testing.T, expected: []string, answer: Transformed, ok: bool, loc := #caller_location) {
		transformed := answer
		defer transformed_destroy(&transformed)
		testing.expect(t, ok, "no answer came", loc = loc)
		testing.expect_value(t, transformed.err, nil, loc = loc)
		if !testing.expect_value(t, len(transformed.value), len(expected), loc = loc) {
			return
		}
		for url, i in expected {
			testing.expect_value(t, transformed.value[i], url, loc = loc)
		}
	}

	// What `transform_urls` answered for `urls`, if it answered. Borrows
	// `transform`; the caller owns the result.
	run :: proc(urls: []string, transform: mln_engine.Resource_Transform) -> (transformed: Transformed, ok: bool) {
		answer: Maybe(Transformed)
		transform_urls(owned_urls(urls), transform, set_answer(&answer))
		return answer.?
	}

	@(test)
	sources__video__urls__tests__without_a_transform_the_urls_stay :: proc(t: ^testing.T) {
		testkit.begin(t)
		expect_urls(t, {"a.webm"}, run({"a.webm"}, nil))
	}

	@(test)
	sources__video__urls__tests__the_transform_rewrites_each_url_as_a_source_and_drops_those_it_fails :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		transform := mln_engine.Resource_Transform(
			support.arc_closure_create(
				t,
				proc(env: rawptr, kind: mln_engine.Kind, url: string, finished: mln_engine.Finished_Callback) {
					t := (^^testing.T)(env)^
					done := finished
					testing.expect_value(t, kind, mln_engine.Kind.Source)
					if strings.has_prefix(url, "bad") {
						support.task_run(&done, {err = mln_engine.resource_error_make(.Other, "refused")})
					} else {
						support.task_run(
							&done,
							{
								value = {
									url = fmt.aprintf("https://example.com/%s", url),
									allocator = context.allocator,
								},
							},
						)
					}
				},
			),
		)
		defer support.arc_release(transform)
		expect_urls(
			t,
			{"https://example.com/a.mp4", "https://example.com/b.webm"},
			run({"a.mp4", "bad.ogv", "b.webm"}, transform),
		)
		failed, ok := run({"bad.mp4"}, transform)
		defer transformed_destroy(&failed)
		testing.expect(t, ok)
		testing.expect_value(t, failed.err, "the resource transform failed the video's URLs: refused")
	}

	// A URL that the transform holds, and the callback that wants its answer.
	Held_Answer :: struct {
		url:  string, // Owned.
		done: mln_engine.Finished_Callback, // Owned.
	}

	@(test)
	sources__video__urls__tests__the_urls_come_once_every_answer_did :: proc(t: ^testing.T) {
		testkit.begin(t)
		answers := make([dynamic]Held_Answer)
		transform := mln_engine.Resource_Transform(
			support.arc_closure_create(
				&answers,
				proc(env: rawptr, kind: mln_engine.Kind, url: string, done: mln_engine.Finished_Callback) {
					append((^^[dynamic]Held_Answer)(env)^, Held_Answer{strings.clone(url), done})
				},
			),
		)
		defer support.arc_release(transform)
		result: Maybe(Transformed)
		transform_urls(owned_urls({"a", "b"}), transform, set_answer(&result))
		pending := answers
		answers = nil
		defer delete(pending)
		// Answers the last URL of `pending` with the URL and `suffix`.
		answer :: proc(t: ^testing.T, pending: ^[dynamic]Held_Answer, suffix: string) {
			held, ok := pop_safe(pending)
			if !testing.expect(t, ok, "the transform got no URL") {
				return
			}
			defer delete(held.url)
			support.task_run(
				&held.done,
				{value = {url = fmt.aprintf("%s%s", held.url, suffix), allocator = context.allocator}},
			)
		}
		answer(t, &pending, "2")
		testing.expect(t, result == nil)
		answer(t, &pending, "1")
		answered, ok := result.?
		expect_urls(t, {"a1", "b2"}, answered, ok)
	}
}
