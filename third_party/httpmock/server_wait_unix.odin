#+build !windows
package mln_third_party_httpmock

import "core:net"
import "core:sys/posix" // lint: system-import (a server for tests)

import "mln:sys/platform"

// What the threads of a server wait on: their socket, and the server's end.

// A pipe that `waker_wake` writes one byte to and nobody reads, so that its reading
// end then stays readable.
@(private)
Waker :: [2]posix.FD

// The caller frees it with `waker_destroy`.
@(private, require_results)
waker_make :: proc() -> (waker: Waker, err: platform.Errno) {
	if posix.pipe(&waker) != .OK {
		return {}, platform.Errno(posix.errno())
	}
	return waker, platform.NO_ERROR
}

@(private)
waker_wake :: proc(waker: ^Waker) {
	signal := [1]u8{1}
	posix.write(waker[1], raw_data(signal[:]), 1)
}

@(private)
waker_destroy :: proc(waker: ^Waker) {
	posix.close(waker[0])
	posix.close(waker[1])
	waker^ = {}
}

// Waits up to `timeout_ms`, or for good if it is negative, until the waker is woken
// or, with `watch`, the socket has something to say: a client, bytes, or its end.
// Both are false when the time is over, and now and then before.
@(private, require_results)
waker_wait :: proc(
	waker: ^Waker,
	socket: net.TCP_Socket,
	timeout_ms: i32,
	watch := true,
) -> (
	woken: bool,
	readable: bool,
) {
	fds := [2]posix.pollfd{{fd = waker[0], events = {.IN}}, {fd = posix.FD(socket), events = {.IN}}}
	count: posix.nfds_t = 2 if watch else 1
	if posix.poll(raw_data(fds[:]), count, timeout_ms) <= 0 {
		return false, false
	}
	return fds[0].revents != {}, watch && fds[1].revents != {}
}

// Whether a readable socket has bytes, which stay there, and whether its client has
// closed it.
@(private, require_results)
socket_peek :: proc(socket: net.TCP_Socket) -> (has_bytes: bool, closed: bool) {
	peek: [1]u8
	n := posix.recv(posix.FD(socket), raw_data(peek[:]), 1, {.PEEK})
	return n > 0, n == 0 || (n < 0 && posix.errno() != .EINTR)
}
