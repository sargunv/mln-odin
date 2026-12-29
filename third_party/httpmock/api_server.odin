// Package httpmock has a local HTTP server for tests, with the matching rules
// and default answers of the httpmock crate 0.9.1 (MIT). A test starts a
// server, registers mocks (what a request must be, and the answer to give),
// points the code under test at `mock_server_url`, and checks each mock's call
// count.
//
//	server, err := httpmock.mock_server_start()
//	if !testing.expect_value(t, err, nil) do return
//	defer httpmock.mock_server_destroy(server)
//	style := httpmock.mock_server_mock(server,
//		{method = "GET", path = "/style.json", headers = {{"If-None-Match", `"v1"`}}},
//		{status = 304},
//	)
//	...
//	httpmock.mock_assert_calls(t, style, 1)
//
// Every server listens at 127.0.0.1 on its own ephemeral port, so tests run
// side by side. A request that no mock matches gets a 404 with a JSON body.
// Each connection has its own thread and stays open across requests until the
// client closes it or asks to; `mock_server_destroy` ends every connection and
// joins every thread.
package mln_third_party_httpmock

import "base:runtime"
import "core:fmt"
import "core:net"
import "core:sync"

import "mln:sys/platform"

// A local HTTP/1.1 server that answers from its mocks. Crosses threads: its
// connections run on threads of their own.
Mock_Server :: struct {
	allocator:     runtime.Allocator,
	listener:      net.TCP_Socket, // Owned.
	endpoint:      net.Endpoint,
	// `mock_server_destroy` wakes every thread of the server with it.
	waker:         Waker, // Owned.
	accept_thread: platform.Thread,
	mutex:         sync.Mutex,
	mocks:         [dynamic]^Mock, // guarded by mutex; Owned.
	// Every connection whose thread has not been joined yet.
	connections:   [dynamic]^Connection, // guarded by mutex; Owned.
	stopping:      bool, // guarded by mutex
}

// Why a server could not start: the listening socket's error, or the error of
// the waker or the accepting thread.
Start_Error :: union #shared_nil {
	net.Network_Error,
	platform.Errno,
}

// The stack of a server's threads.
@(private)
THREAD_STACK_SIZE :: 512 * 1024

// Starts a server at 127.0.0.1, on an ephemeral port. Returns memory from
// `allocator`, which the server's threads also use, so it must be thread-safe;
// free with `mock_server_destroy`.
mock_server_start :: proc(allocator := context.allocator) -> (server: ^Mock_Server, err: Start_Error) {
	listener := net.listen_tcp({net.IP4_Loopback, 0}) or_return
	endpoint, info_err := net.bound_endpoint(listener)
	if info_err != nil {
		net.close(listener)
		return nil, net.Network_Error(info_err)
	}
	// The accepting thread polls before it accepts; a client that hangs up in
	// between must not leave it blocked in `accept`.
	if blocking_err := net.set_blocking(listener, false); blocking_err != nil {
		net.close(listener)
		return nil, net.Network_Error(blocking_err)
	}
	waker, waker_err := waker_make()
	if waker_err != platform.NO_ERROR {
		net.close(listener)
		return nil, waker_err
	}
	server = new(Mock_Server, allocator)
	server^ = Mock_Server {
		allocator   = allocator,
		listener    = listener,
		endpoint    = endpoint,
		waker       = waker,
		mocks       = make([dynamic]^Mock, allocator),
		connections = make([dynamic]^Connection, allocator),
	}
	thread_err: platform.Errno
	server.accept_thread, thread_err = platform.thread_start(THREAD_STACK_SIZE, accept_entry, server)
	if thread_err != platform.NO_ERROR {
		net.close(listener)
		waker_destroy(&server.waker)
		delete(server.mocks)
		delete(server.connections)
		free(server, allocator)
		return nil, thread_err
	}
	return server, nil
}

// Stops accepting, ends every connection (a response waiting out its delay ends
// without an answer), joins the server's threads, closes its sockets, and frees
// the server and its mocks. Nil is allowed.
mock_server_destroy :: proc(server: ^Mock_Server) {
	if server == nil {
		return
	}
	allocator := server.allocator
	sync.mutex_lock(&server.mutex)
	server.stopping = true
	// Unblocks a thread blocked sending to a client that doesn't read.
	for c in server.connections {
		if !c.closed {
			net.shutdown(c.socket, .Both)
		}
	}
	sync.mutex_unlock(&server.mutex)
	waker_wake(&server.waker)
	_ = platform.thread_join(server.accept_thread)
	// The accepting thread has ended, so the list no longer changes.
	for c in server.connections {
		_ = platform.thread_join(c.thread)
		free(c, allocator)
	}
	net.close(server.listener)
	waker_destroy(&server.waker)
	for m in server.mocks {
		mock_destroy(m, allocator)
	}
	delete(server.mocks)
	delete(server.connections)
	free(server, allocator)
}

// Registers a mock that answers requests matching `request` with `response`.
// Both are copied. The result is valid until `mock_server_destroy`. Mocks may
// be registered while the server serves.
mock_server_mock :: proc(server: ^Mock_Server, request: When, response: Then) -> ^Mock {
	m := mock_create(request, response, server.allocator)
	sync.mutex_lock(&server.mutex)
	append(&server.mocks, m)
	sync.mutex_unlock(&server.mutex)
	return m
}

// `http://127.0.0.1:<port>` followed by `path`. Returns memory from
// `allocator`.
mock_server_url :: proc(server: ^Mock_Server, path: string, allocator := context.allocator) -> string {
	return fmt.aprintf(
		"http://%s%s",
		net.endpoint_to_string(server.endpoint, context.temp_allocator),
		path,
		allocator = allocator,
	)
}

// `http://127.0.0.1:<port>`. Returns memory from `allocator`.
mock_server_base_url :: proc(server: ^Mock_Server, allocator := context.allocator) -> string {
	return mock_server_url(server, "", allocator)
}
