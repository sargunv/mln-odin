package mln_third_party_httpmock

import "core:net"
import win32 "core:sys/windows"

import "mln:sys/platform"

// See server_wait_unix.odin.

// A socket that `waker_wake` sends a datagram to from itself, as only sockets can be
// waited on together. Nobody reads it.
@(private)
Waker :: struct {
	socket:   net.UDP_Socket,
	endpoint: net.Endpoint,
}

@(private, require_results)
waker_make :: proc() -> (waker: Waker, err: platform.Errno) {
	socket, socket_err := net.make_bound_udp_socket(net.IP4_Loopback, 0)
	if socket_err != nil {
		return {}, platform.Errno(win32.WSAGetLastError())
	}
	endpoint, endpoint_err := net.bound_endpoint(socket)
	if endpoint_err != nil {
		err = platform.Errno(win32.WSAGetLastError())
		net.close(socket)
		return {}, err
	}
	return {socket, endpoint}, platform.NO_ERROR
}

@(private)
waker_wake :: proc(waker: ^Waker) {
	signal := [1]u8{1}
	net.send_udp(waker.socket, signal[:], waker.endpoint)
}

@(private)
waker_destroy :: proc(waker: ^Waker) {
	net.close(waker.socket)
	waker^ = {}
}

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
	fds := [2]win32.WSA_POLLFD {
		{fd = win32.SOCKET(waker.socket), events = win32.POLLIN},
		{fd = win32.SOCKET(socket), events = win32.POLLIN},
	}
	if win32.WSAPoll(raw_data(fds[:]), 2 if watch else 1, timeout_ms) <= 0 {
		return false, false
	}
	return fds[0].revents != 0, watch && fds[1].revents != 0
}

@(private, require_results)
socket_peek :: proc(socket: net.TCP_Socket) -> (has_bytes: bool, closed: bool) {
	peek: [1]u8
	n := win32.recv(win32.SOCKET(socket), raw_data(peek[:]), 1, win32.MSG_PEEK)
	return n > 0, n <= 0
}
