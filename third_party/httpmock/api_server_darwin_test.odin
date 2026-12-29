#+build darwin
#+test
#+private file
// Tests of httpmock with NSURLSession, the client of the Apple transport, as
// the client.
package mln_third_party_httpmock

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "core:sync"
import NS "core:sys/darwin/Foundation"
import "core:testing"
import "core:time"

import "mln:support"
import "mln:support/testkit"

// One NSURLSession data task's result.
Fetch :: struct {
	allocator: runtime.Allocator,
	done:      sync.Sema,
	// Written by the completion handler, before it posts `done`.
	failed:    bool,
	status:    int,
	body:      string, // Owned.
	etag:      string, // Owned.
}

fetch_destroy :: proc(f: ^Fetch) {
	delete(f.body, f.allocator)
	delete(f.etag, f.allocator)
}

// An ephemeral session: no cache, cookies or credentials kept. Released by
// `session_destroy`.
session_create :: proc() -> ^NS.URLSession {
	support.autorelease_scope()
	configuration := NS.URLSessionConfiguration.ephemeralSessionConfiguration()
	session := NS.URLSession.sessionWithConfiguration(configuration)
	session->retain()
	return session
}

session_destroy :: proc(session: ^NS.URLSession) {
	session->invalidateAndCancel()
	session->release()
}

// Starts a GET of `url` with `headers`; the result arrives in `f`, which must
// stay put until its `done` is posted.
fetch_start :: proc(session: ^NS.URLSession, url: string, headers: []Header, f: ^Fetch) {
	support.autorelease_scope()
	f.allocator = context.allocator
	url_string := NS.to_ns_string(url)
	ns_url := NS.URL.URLWithString(url_string)
	url_string->release()
	request := NS.MutableURLRequest.requestWithURL(ns_url)
	for h in headers {
		name, value := NS.to_ns_string(h.name), NS.to_ns_string(h.value)
		request->setValue(value, name)
		name->release()
		value->release()
	}
	handler := intrinsics.objc_block(
		f,
		proc "c" (data: ^NS.Data, response: ^NS.URLResponse, error: ^NS.Error, f: ^Fetch) {
			context = support.thread_context(f.allocator)
			support.autorelease_scope()
			if error != nil || response == nil {
				f.failed = true
			} else {
				http := (^NS.HTTPURLResponse)(response)
				f.status = int(http->statusCode())
				if length := int(data->length()); length > 0 {
					f.body = strings.clone(string(([^]u8)(data->bytes())[:length]))
				}
				name := NS.to_ns_string("ETag")
				f.etag = strings.clone(http->valueForHTTPHeaderField(name)->odinString())
				name->release()
			}
			sync.sema_post(&f.done)
		},
	)
	task := session->dataTaskWithRequest(request, handler)
	task->resume()
}

// Waits for `f`'s task; false (failing the test) if it doesn't end in time.
fetch_wait :: proc(t: ^testing.T, f: ^Fetch) -> bool {
	return testing.expect(t, sync.sema_wait_with_timeout(&f.done, 30 * time.Second), "the task ends")
}

@(test)
port__httpmock__nsurlsession_gets_a_mocks_response :: proc(t: ^testing.T) {
	testkit.begin(t)
	server, err := mock_server_start()
	if !testing.expect_value(t, err, nil) {
		return
	}
	defer mock_server_destroy(server)
	style := mock_server_mock(
		server,
		{
			method = "GET",
			path = "/style.json",
			query_params = {{"v", "1"}},
			headers = {{"x-token", "secret"}, {"User-Agent", "CustomApp/1.0"}},
		},
		{status = 200, headers = {{"ETag", `"style-1"`}, {"Cache-Control", "max-age=3600"}}, body = `{"version":8}`},
	)
	session := session_create()
	defer session_destroy(session)

	url := mock_server_url(server, "/style.json?v=1")
	defer delete(url)
	f: Fetch
	defer fetch_destroy(&f)
	fetch_start(session, url, {{"X-Token", "secret"}, {"User-Agent", "CustomApp/1.0"}}, &f)
	if !fetch_wait(t, &f) {
		return
	}
	testing.expect(t, !f.failed)
	testing.expect_value(t, f.status, 200)
	testing.expect_value(t, f.body, `{"version":8}`)
	testing.expect_value(t, f.etag, `"style-1"`)
	mock_assert(t, style)
}

@(test)
port__httpmock__nsurlsession_gets_a_404_where_no_mock_matches :: proc(t: ^testing.T) {
	testkit.begin(t)
	server, err := mock_server_start()
	if !testing.expect_value(t, err, nil) {
		return
	}
	defer mock_server_destroy(server)
	style := mock_server_mock(server, {path = "/style.json", headers_missing = {"X-Token"}}, {status = 200})
	session := session_create()
	defer session_destroy(session)

	url := mock_server_url(server, "/style.json")
	defer delete(url)
	f: Fetch
	defer fetch_destroy(&f)
	fetch_start(session, url, {{"X-Token", "secret"}}, &f)
	if !fetch_wait(t, &f) {
		return
	}
	testing.expect(t, !f.failed)
	testing.expect_value(t, f.status, 404)
	testing.expect_value(t, f.body, `{"message":"Request did not match any route or mock"}`)
	mock_assert_calls(t, style, 0)
}

// Two servers answer requests in flight at once, each from its own mocks; the
// delay keeps the requests overlapping.
@(test)
port__httpmock__nsurlsession_requests_to_two_servers_at_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	servers: [2]^Mock_Server
	mocks: [2]^Mock
	bodies := [2]string{"first server", "second server"}
	for &server, i in servers {
		err: Start_Error
		server, err = mock_server_start()
		if !testing.expect_value(t, err, nil) {
			break
		}
		mocks[i] = mock_server_mock(
			server,
			{method = "GET", path = "/tile"},
			{status = 200, body = bodies[i], delay = 50 * time.Millisecond},
		)
	}
	defer for server in servers {
		mock_server_destroy(server)
	}
	if servers[1] == nil {
		return
	}
	session := session_create()
	defer session_destroy(session)

	FETCHES :: 16
	fetches: [FETCHES]Fetch
	defer for &f in fetches {
		fetch_destroy(&f)
	}
	urls: [2]string
	for &url, i in urls {
		url = mock_server_url(servers[i], "/tile")
	}
	defer for url in urls {
		delete(url)
	}
	for &f, i in fetches {
		fetch_start(session, urls[i % 2], nil, &f)
	}
	for &f, i in fetches {
		if !fetch_wait(t, &f) {
			// The handler still owns `f`: wait out the session before it goes.
			session->invalidateAndCancel()
			for &rest in fetches[i:] {
				sync.sema_wait(&rest.done)
			}
			return
		}
		testing.expect(t, !f.failed)
		testing.expect_value(t, f.status, 200)
		testing.expect_value(t, f.body, bodies[i % 2])
	}
	mock_assert_calls(t, mocks[0], FETCHES / 2)
	mock_assert_calls(t, mocks[1], FETCHES / 2)
}
