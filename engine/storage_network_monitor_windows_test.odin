#+build windows
#+test
#+private file
package mln_engine

import "core:testing"

import "mln:support/testkit"
import "mln:sys/iphlpapi"

@(test)
port__storage__network_monitor__windows__a_default_route_leaves_by_an_active_interface :: proc(t: ^testing.T) {
	testkit.begin(t)
	ETHERNET :: 6
	// `IfOperStatusDown`.
	DOWN :: iphlpapi.Oper_Status(2)
	interfaces := []iphlpapi.If_Row {
		{InterfaceLuid = 1, Type = iphlpapi.IF_TYPE_SOFTWARE_LOOPBACK, OperStatus = .Up},
		{InterfaceLuid = 2, Type = ETHERNET, OperStatus = .Up},
		{InterfaceLuid = 3, Type = ETHERNET, OperStatus = DOWN},
	}
	route :: proc(luid: iphlpapi.Net_Luid, prefix_length: u8) -> []iphlpapi.Ip_Forward_Row {
		routes := make([]iphlpapi.Ip_Forward_Row, 1, context.temp_allocator)
		routes[0] = {
			InterfaceLuid = luid,
			DestinationPrefix = {PrefixLength = prefix_length},
		}
		return routes
	}
	testing.expect(t, routes_have_default(route(2, 0), interfaces))
	testing.expect(t, routes_have_default(route(2, 1), interfaces), "half of a split default")
	testing.expect(t, !routes_have_default(route(2, 8), interfaces), "a network's route")
	testing.expect(t, !routes_have_default(route(1, 0), interfaces), "the loopback")
	testing.expect(t, !routes_have_default(route(3, 0), interfaces), "an interface that is down")
	testing.expect(t, !routes_have_default(route(2, 0), nil))
	testing.expect(t, !routes_have_default(nil, interfaces))
}
