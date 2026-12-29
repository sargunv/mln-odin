#+build linux
#+build !linux:android
#+test
#+private file
package mln_engine

import "core:slice"
import "core:testing"

import "mln:support/testkit"

// The payload of an `RTM_NEWROUTE` message, in temp memory: a `struct rtmsg`,
// then the attributes, each its type and value.
route :: proc(family, type, dst_len: u8, attributes: []Attribute) -> []u8 {
	payload := make([dynamic]u8, context.temp_allocator)
	append(&payload, family, dst_len, 0, 0, 254, 3, 0, type, 0, 0, 0, 0)
	for attribute in attributes {
		length := u16(4 + len(attribute.value))
		append(&payload, ..slice.to_bytes([]u16{length, attribute.type}))
		append(&payload, ..attribute.value)
		for len(payload) % 4 != 0 {
			append(&payload, 0)
		}
	}
	return payload[:]
}

Attribute :: struct {
	type:  u16,
	value: []u8,
}

GATEWAY :: 5
OIF :: 4
MULTIPATH :: 9

@(test)
port__storage__network_monitor__linux__a_default_route_leaves_by_an_active_interface :: proc(t: ^testing.T) {
	testkit.begin(t)
	INET, INET6, BRIDGE :: 2, 10, 7
	UNICAST, BLACKHOLE :: 1, 6
	active := []u32{2, 7}
	two, three := Attribute{OIF, {2, 0, 0, 0}}, Attribute{OIF, {3, 0, 0, 0}}
	// An attribute of odd length, with its padding.
	odd := Attribute{GATEWAY, {10, 0, 0, 1, 9}}

	testing.expect(t, route_is_usable_default(route(INET, UNICAST, 0, {two}), active))
	testing.expect(t, route_is_usable_default(route(INET6, UNICAST, 0, {odd, two}), active))
	testing.expect(t, route_is_usable_default(route(INET, UNICAST, 1, {two}), active), "half of a split default")
	testing.expect(t, !route_is_usable_default(route(INET, UNICAST, 8, {two}), active), "a network's route")
	testing.expect(t, !route_is_usable_default(route(INET, UNICAST, 0, {three}), active), "an interface that is down")
	testing.expect(t, !route_is_usable_default(route(INET, BLACKHOLE, 0, {two}), active))
	testing.expect(t, !route_is_usable_default(route(BRIDGE, UNICAST, 0, {two}), active))
	testing.expect(t, !route_is_usable_default(route(INET, UNICAST, 0, {}), active))

	// `struct rtnexthop`: a length, flags, hops and the interface.
	hops := Attribute{MULTIPATH, {8, 0, 0, 0, 3, 0, 0, 0, 8, 0, 0, 0, 7, 0, 0, 0}}
	testing.expect(t, route_is_usable_default(route(INET, UNICAST, 0, {hops}), active))
	testing.expect(t, !route_is_usable_default(route(INET, UNICAST, 0, {hops}), {2}))
}

// Lengths that don't fit end the search.
@(test)
port__storage__network_monitor__linux__a_malformed_route_is_no_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	active := []u32{2}
	whole := route(2, 1, 0, {{GATEWAY, {10, 0, 0, 1}}, {OIF, {2, 0, 0, 0}}})
	testing.expect(t, route_is_usable_default(whole, active))
	for length in 0 ..< len(whole) {
		testing.expectf(t, !route_is_usable_default(whole[:length], active), "%d bytes", length)
	}
	for length in ([]u8{0, 3, 255}) {
		broken := slice.clone(whole, context.temp_allocator)
		broken[12] = length
		testing.expectf(t, !route_is_usable_default(broken, active), "an attribute of %d bytes", length)
	}
	empty_hop := route(2, 1, 0, {{MULTIPATH, {0, 0, 0, 0, 2, 0, 0, 0}}})
	testing.expect(t, !route_is_usable_default(empty_hop, active))
}
