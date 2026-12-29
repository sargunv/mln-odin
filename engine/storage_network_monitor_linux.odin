#+build !linux:android
package mln_engine

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:sys/linux"

import "mln:support"
import "mln:sys/platform"

// Linux network reachability via `rtnetlink` (`AF_NETLINK`, `NETLINK_ROUTE`).
//
// Subscribes to link, address, and route multicast notifications on a
// background thread (`poll` + `eventfd` for immediate shutdown) and determines
// reachability by checking for a unicast default route (`0.0.0.0/0`, `::/0`,
// or `/1` split-default VPN routes) bound to an active non-loopback interface.

@(private = "file")
DEBOUNCE_MS :: 50
@(private = "file")
DUMP_TIMEOUT_SECS :: 2

// `struct sockaddr_nl` from <linux/netlink.h>, padded to a size that
// `linux.bind` takes.
@(private = "file")
Netlink_Address :: struct #raw_union {
	any:      linux.Sock_Addr_Any,
	using nl: struct {
		family: u16,
		pad:    u16,
		pid:    u32,
		groups: u32,
	},
}

// `struct nlmsghdr` from <linux/netlink.h>.
@(private = "file")
Netlink_Header :: struct {
	len:   u32,
	type:  u16,
	flags: u16,
	seq:   u32,
	pid:   u32,
}

@(private = "file")
NLMSG_ERROR :: 2
@(private = "file")
NLMSG_DONE :: 3
@(private = "file")
NLM_F_REQUEST :: 0x1
@(private = "file")
NLM_F_DUMP :: 0x300

// The groups `RTMGRP_LINK`, `_IPV4_IFADDR`, `_IPV4_ROUTE`, `_IPV6_IFADDR` and
// `_IPV6_ROUTE` from <linux/rtnetlink.h>.
@(private = "file")
RTMGRP_WATCHED :: 0x1 | 0x10 | 0x40 | 0x100 | 0x400

@(private = "file")
RTM_NEWLINK :: 16
@(private = "file")
RTM_GETLINK :: 18
@(private = "file")
RTM_NEWROUTE :: 24
@(private = "file")
RTM_GETROUTE :: 26
@(private = "file")
RTN_UNICAST :: 1
@(private = "file")
RTA_OIF :: 4
@(private = "file")
RTA_MULTIPATH :: 9

// `struct ifinfomsg` from <linux/rtnetlink.h>.
@(private = "file")
Link_Message :: struct {
	family: u8,
	pad:    u8,
	type:   u16,
	index:  i32,
	flags:  u32,
	change: u32,
}

// `IFF_UP`, `IFF_LOOPBACK` and `IFF_RUNNING` from <linux/if.h>.
@(private = "file")
IFF_UP :: 0x1
@(private = "file")
IFF_LOOPBACK :: 0x8
@(private = "file")
IFF_RUNNING :: 0x40

// `struct rtmsg` from <linux/rtnetlink.h>.
@(private = "file")
Route_Message :: struct {
	family:   u8,
	dst_len:  u8,
	src_len:  u8,
	tos:      u8,
	table:    u8,
	protocol: u8,
	scope:    u8,
	type:     u8,
	flags:    u32,
}

// `struct rtattr` from <linux/rtnetlink.h>.
@(private = "file")
Route_Attribute :: struct {
	len:  u16,
	type: u16,
}

// `struct rtnexthop` from <linux/rtnetlink.h>.
@(private = "file")
Route_Next_Hop :: struct {
	len:     u16,
	flags:   u8,
	hops:    u8,
	ifindex: i32,
}

#assert(size_of(Netlink_Header) == 16)
#assert(size_of(Link_Message) == 16)
#assert(size_of(Route_Message) == 12)
#assert(size_of(Route_Next_Hop) == 8)

// The monitor and its worker. Crosses threads.
@(private = "file")
Linux_Monitor :: struct {
	platform_monitor: Platform_Monitor,
	callback:         Monitor_Callback, // Strong.
	event_socket:     linux.Fd, // Owned.
	wake_fd:          linux.Fd, // Owned.
	worker:           Join_Handle(struct {}), // Owned.
	finished:         bool, // atomic. The worker's loop has ended.
	allocator:        runtime.Allocator,
}

@(private = "file", rodata)
linux_monitor_vtable := Platform_Monitor_VTable {
	is_alive = linux_monitor_is_alive,
	destroy  = linux_monitor_destroy,
}

@(private = "file")
linux_monitor_is_alive :: proc(monitor: ^Platform_Monitor) -> bool {
	self := container_of(monitor, Linux_Monitor, "platform_monitor")
	return !sync.atomic_load_explicit(&self.finished, .Acquire)
}

// Wakes the worker, waits for it and frees the monitor.
@(private = "file")
linux_monitor_destroy :: proc(monitor: ^Platform_Monitor) {
	self := container_of(monitor, Linux_Monitor, "platform_monitor")
	value := u64(1)
	linux.write(self.wake_fd, slice.to_bytes(slice.from_ptr(&value, 1)))
	join_handle_join(self.worker)
	linux.close(self.event_socket)
	linux.close(self.wake_fd)
	support.arc_release(self.callback)
	free(self, self.allocator)
}

@(private = "file")
warn :: proc(message: string, err: i32) {
	text := strings.builder_make(context.temp_allocator)
	support.write_rust_os_error(&text, err)
	support.log_event(.Warn, LOG_TARGET_GENERAL, message, {"error", strings.to_string(text)})
}

// Starts a monitor of the routing table, or logs why it can't and returns nil,
// and the caller then assumes `Status.Online`. Takes ownership of `callback` on
// every path. The monitor is from `allocator`; free it with
// `platform_monitor_destroy`.
@(private)
network_monitor_start :: proc(callback: Monitor_Callback, allocator: runtime.Allocator) -> ^Platform_Monitor {
	event_socket, has_socket := open_multicast_socket()
	if !has_socket {
		support.arc_release(callback)
		return nil
	}
	wake_fd, wake_err := linux.eventfd(0, {.NONBLOCK, .CLOEXEC})
	if wake_err != .NONE {
		warn("Could not create network monitor eventfd", i32(wake_err))
		linux.close(event_socket)
		support.arc_release(callback)
		return nil
	}

	self := new(Linux_Monitor, allocator)
	self^ = {
		platform_monitor = {vtable = &linux_monitor_vtable},
		callback = callback,
		event_socket = event_socket,
		wake_fd = wake_fd,
		allocator = allocator,
	}
	// The worker probes the initial state, so that starting the monitor
	// doesn't wait for the routing table.
	worker, err := spawn("NetworkMonitor", support.job_make(self, proc(self: ^^Linux_Monitor) {
				self := self^
				linux_monitor_report(self, false)
				linux_monitor_run(self)
				sync.atomic_store_explicit(&self.finished, true, .Release)
			}, allocator = allocator), allocator)
	if err != platform.NO_ERROR {
		warn("Could not spawn Linux network monitor thread", i32(err))
		linux.close(event_socket)
		linux.close(wake_fd)
		support.arc_release(callback)
		free(self, allocator)
		return nil
	}
	self.worker = worker
	return &self.platform_monitor
}

// Tells the callback whether there is a default route now, if the system says.
@(private = "file")
linux_monitor_report :: proc(self: ^Linux_Monitor, path_changed: bool) {
	if online, known := has_default_route(); known {
		self.callback.closure.call(
			self.callback.closure.env,
			Status.Online if online else Status.Offline,
			path_changed,
		)
	}
	free_all(context.temp_allocator)
}

@(private = "file", require_results)
open_multicast_socket :: proc() -> (sock: linux.Fd, ok: bool) {
	err: linux.Errno
	sock, err = linux.socket(.NETLINK, .RAW, {.NONBLOCK, .CLOEXEC}, NETLINK_ROUTE)
	if err != .NONE {
		warn("Could not open rtnetlink socket", i32(err))
		return
	}
	address: Netlink_Address
	address.family = u16(linux.Address_Family.NETLINK)
	address.groups = RTMGRP_WATCHED
	if err = linux.bind(sock, &address.any); err != .NONE {
		warn("Could not bind rtnetlink multicast groups", i32(err))
		linux.close(sock)
		return
	}
	return sock, true
}

// `NETLINK_ROUTE` from <linux/netlink.h>.
@(private = "file")
NETLINK_ROUTE :: linux.Protocol(0)

// Reports each change of the network until the monitor is destroyed.
@(private = "file")
linux_monitor_run :: proc(self: ^Linux_Monitor) {
	// What ends a wait on the wake descriptor.
	WOKEN :: linux.Fd_Poll_Events{.IN, .ERR, .HUP, .NVAL}
	fds := [2]linux.Poll_Fd{{fd = self.event_socket, events = {.IN}}, {fd = self.wake_fd, events = {.IN}}}
	buf: [8192]u8
	for {
		fds[0].revents, fds[1].revents = {}, {}
		_, err := linux.poll(fds[:], -1)
		if err == .EINTR {
			continue
		}
		if err != .NONE || fds[1].revents & WOKEN != {} {
			return
		}
		if .IN not_in fds[0].revents {
			continue
		}
		drain_socket(self.event_socket, buf[:])

		// Coalesce rapid link, address and route bursts from DHCP or
		// NetworkManager.
		for {
			fds[0].revents, fds[1].revents = {}, {}
			ready, wait_err := linux.poll(fds[:], DEBOUNCE_MS)
			if wait_err == .EINTR {
				continue
			}
			if wait_err != .NONE || fds[1].revents & WOKEN != {} {
				return
			}
			if ready == 0 {
				break
			}
			if .IN in fds[0].revents {
				drain_socket(self.event_socket, buf[:])
			}
		}
		linux_monitor_report(self, true)
	}
}

// Reads what the socket, which doesn't block, has.
@(private = "file")
drain_socket :: proc(sock: linux.Fd, buf: []u8) {
	for {
		n, err := linux.recv(sock, buf, {})
		// On ENOBUFS the kernel dropped multicast messages; drain again and
		// let the full route snapshot recover the current state.
		if err == .ENOBUFS {
			continue
		}
		if err != .NONE || n == 0 {
			return
		}
	}
}

// The length of a message, an attribute or a hop with its padding.
@(private = "file", require_results)
align4 :: proc(length: int) -> int {
	return (length + 3) &~ 3
}

// The `T` at the start of `data`, which can lie at any address.
@(private = "file", require_results)
read :: proc($T: typeid, data: []u8) -> (value: T, ok: bool) {
	if len(data) < size_of(T) {
		return
	}
	copy(slice.to_bytes(slice.from_ptr(&value, 1)), data)
	return value, true
}

// Asks the kernel for all of its routes or links (`request`), and calls `visit`
// with the payload of each message of type `answer`. Not ok when an answer is
// missing or it fails; what came before was visited.
@(private = "file", require_results)
dump :: proc(request, answer: u16, visit: proc(payload: []u8, data: ^$D), data: ^D) -> (ok: bool) {
	sock, err := linux.socket(.NETLINK, .RAW, {.CLOEXEC}, NETLINK_ROUTE)
	if err != .NONE {
		return
	}
	defer linux.close(sock)
	timeout := linux.Time_Val {
		seconds = DUMP_TIMEOUT_SECS,
	}
	_ = linux.setsockopt(sock, linux.SOL_SOCKET, linux.Socket_Option.RCVTIMEO, &timeout)

	// A request's body is an `ifinfomsg` or an `rtmsg`. All zero is any family.
	Request :: struct {
		header: Netlink_Header,
		body:   [size_of(Link_Message)]u8,
	}
	message := Request {
		header = {
			len = u32(
				size_of(Netlink_Header) +
				(size_of(Link_Message) if request == RTM_GETLINK else size_of(Route_Message)),
			),
			type = request,
			flags = NLM_F_REQUEST | NLM_F_DUMP,
			seq = 1,
		},
	}
	bytes_ := slice.to_bytes(slice.from_ptr(&message, 1))
	if _, send_err := linux.send(sock, bytes_[:message.header.len], {}); send_err != .NONE {
		return
	}

	buf: [16384]u8
	for {
		n, recv_err := linux.recv(sock, buf[:], {})
		if recv_err != .NONE || n <= 0 {
			return
		}
		rest := buf[:n]
		for {
			header := read(Netlink_Header, rest) or_break
			length := int(header.len)
			if length < size_of(Netlink_Header) || length > len(rest) {
				break
			}
			switch header.type {
			case NLMSG_DONE:
				return true
			case NLMSG_ERROR:
				return
			case answer:
				visit(rest[size_of(Netlink_Header):length], data)
			}
			rest = rest[min(align4(length), len(rest)):]
		}
	}
}

// The indices of non-loopback interfaces that are currently `UP` and
// `RUNNING`, in temp memory. Not ok when the system doesn't say.
@(private = "file", require_results)
active_non_loopback_interfaces :: proc() -> (active: []u32, ok: bool) {
	found := make([dynamic]u32, context.temp_allocator)
	dump(RTM_GETLINK, RTM_NEWLINK, proc(payload: []u8, found: ^[dynamic]u32) {
			link, read_ok := read(Link_Message, payload)
			if read_ok &&
			   link.flags & (IFF_UP | IFF_RUNNING | IFF_LOOPBACK) == IFF_UP | IFF_RUNNING &&
			   link.index > 0 {
				append(found, u32(link.index))
			}
		}, &found) or_return
	return found[:], true
}

// Whether the kernel's routing table has a unicast default route (`0.0.0.0/0`,
// `::/0`, or `/1` split-default VPN routes) routed out of an active
// non-loopback interface. `known` is false when the system doesn't say.
@(private = "file", require_results)
has_default_route :: proc() -> (found: bool, known: bool) {
	Search :: struct {
		active: []u32,
		found:  bool,
	}
	search: Search
	search.active = active_non_loopback_interfaces() or_return
	if len(search.active) == 0 {
		return false, true
	}
	complete := dump(RTM_GETROUTE, RTM_NEWROUTE, proc(payload: []u8, search: ^Search) {
			search.found ||= route_is_usable_default(payload, search.active)
		}, &search)
	return search.found, search.found || complete
}

// Whether the route of an `RTM_NEWROUTE` message with this payload is a unicast
// default route out of one of the interfaces `active`.
@(private, require_results)
route_is_usable_default :: proc(payload: []u8, active: []u32) -> bool {
	route := read(Route_Message, payload) or_return
	if route.family != u8(linux.Address_Family.INET) && route.family != u8(linux.Address_Family.INET6) {
		return false
	}
	if route.type != RTN_UNICAST || route.dst_len > 1 {
		return false
	}
	attributes := payload[size_of(Route_Message):]
	for {
		attribute := read(Route_Attribute, attributes) or_break
		length := int(attribute.len)
		if length < size_of(Route_Attribute) || length > len(attributes) {
			break
		}
		value := attributes[size_of(Route_Attribute):length]
		switch attribute.type {
		case RTA_OIF:
			if interface, ok := read(u32, value); ok && slice.contains(active, interface) {
				return true
			}
		case RTA_MULTIPATH:
			if multipath_uses_active(value, active) {
				return true
			}
		}
		attributes = attributes[min(align4(length), len(attributes)):]
	}
	return false
}

// Whether one of the hops `data` goes out of one of the interfaces `active`.
@(private = "file", require_results)
multipath_uses_active :: proc(data: []u8, active: []u32) -> bool {
	data := data
	for {
		hop := read(Route_Next_Hop, data) or_break
		length := int(hop.len)
		if length < size_of(Route_Next_Hop) || length > len(data) {
			break
		}
		if hop.ifindex >= 0 && slice.contains(active, u32(hop.ifindex)) {
			return true
		}
		data = data[min(align4(length), len(data)):]
	}
	return false
}
