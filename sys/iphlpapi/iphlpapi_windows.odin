package mln_sys_iphlpapi

import "core:strings"
import "core:sync"
import win32 "core:sys/windows"

import "mln:support"
import "mln:sys/platform"

NO_ERROR :: 0

AF_UNSPEC :: 0

// `IF_TYPE_SOFTWARE_LOOPBACK`.
IF_TYPE_SOFTWARE_LOOPBACK :: 24

// `IF_OPER_STATUS`. Only what the callers tell apart is named.
Oper_Status :: enum i32 {
	Up = 1,
}

// `NET_LUID`: an interface, for as long as the system has it.
Net_Luid :: distinct u64

// `MIB_IF_ROW2`: a network interface.
If_Row :: struct {
	InterfaceLuid:     Net_Luid,
	InterfaceIndex:    u32,
	InterfaceGuid:     win32.GUID,
	Alias:             [257]u16,
	Description:       [257]u16,
	// `PhysicalAddressLength` and two addresses.
	_:                 u32,
	_:                 [64]u8,
	Mtu:               u32,
	Type:              u32,
	// `TunnelType` to `DirectionType`.
	_:                 [5]i32,
	// `InterfaceAndOperStatusFlags`.
	_:                 u8,
	OperStatus:        Oper_Status,
	AdminStatus:       i32,
	MediaConnectState: i32,
	NetworkGuid:       win32.GUID,
	ConnectionType:    i32,
	// The link's speeds and counters.
	_:                 [20]u64,
}

// `MIB_IF_TABLE2`: `NumEntries` rows from `Table`.
If_Table :: struct {
	NumEntries: u32,
	Table:      [1]If_Row,
}

// `SOCKADDR_INET`.
Sockaddr_Inet :: distinct [7]u32

// `MIB_IPFORWARD_ROW2`: a route.
Ip_Forward_Row :: struct {
	InterfaceLuid:        Net_Luid,
	InterfaceIndex:       u32,
	// `IP_ADDRESS_PREFIX`.
	DestinationPrefix:    struct {
		Prefix:       Sockaddr_Inet,
		PrefixLength: u8,
	},
	NextHop:              Sockaddr_Inet,
	SitePrefixLength:     u8,
	ValidLifetime:        u32,
	PreferredLifetime:    u32,
	Metric:               u32,
	Protocol:             i32,
	Loopback:             b8,
	AutoconfigureAddress: b8,
	Publish:              b8,
	Immortal:             b8,
	Age:                  u32,
	Origin:               i32,
}

// `MIB_IPFORWARD_TABLE2`: `NumEntries` rows from `Table`.
Ip_Forward_Table :: struct {
	NumEntries: u32,
	Table:      [1]Ip_Forward_Row,
}

#assert(offset_of(If_Row, Mtu) == 1124)
#assert(offset_of(If_Row, OperStatus) == 1156)
#assert(size_of(If_Row) == 1352)
#assert(offset_of(Ip_Forward_Row, NextHop) == 44)
#assert(size_of(Ip_Forward_Row) == 104)

// `PIPFORWARD_CHANGE_CALLBACK`, and `PIPINTERFACE_CHANGE_CALLBACK`, whose row is of
// another type.
Change_Callback :: #type proc "system" (caller_context: rawptr, row: rawptr, notification_type: i32)

// IP Helper's functions, by their names there. Each but `FreeMibTable` returns
// a Win32 error code.
Api :: struct {
	GetIfTable2:             proc "system" (table: ^^If_Table) -> u32,
	GetIpForwardTable2:      proc "system" (family: u16, table: ^^Ip_Forward_Table) -> u32,
	FreeMibTable:            proc "system" (table: rawptr),
	NotifyRouteChange2:      proc "system" (
		family: u16,
		callback: Change_Callback,
		caller_context: rawptr,
		initial_notification: b8,
		notification: ^win32.HANDLE,
	) -> u32,
	NotifyIpInterfaceChange: proc "system" (
		family: u16,
		callback: Change_Callback,
		caller_context: rawptr,
		initial_notification: b8,
		notification: ^win32.HANDLE,
	) -> u32,
	// Waits for the callbacks that run.
	CancelMibChangeNotify2:  proc "system" (notification: win32.HANDLE) -> u32,
}

@(private = "file")
loaded: struct {
	once:    sync.Once,
	// These are written under `once`: every function, or none and `problem` says
	// why, in memory of the process.
	api:     Api,
	problem: string,
}

// The library, or why the system has none. The first call looks for it, and it
// then stays loaded.
@(require_results)
load :: proc() -> (api: ^Api, problem: string) {
	sync.once_do(&loaded.once, proc() {
		library, why := platform.library_open_system("iphlpapi.dll")
		if library != nil {
			why = platform.library_table(library, &loaded.api, "")
			if why == "" {
				return
			}
			platform.library_close(library)
		}
		loaded.problem = strings.clone(why, support.process_allocator())
	})
	if loaded.problem != "" {
		return nil, loaded.problem
	}
	return &loaded.api, ""
}
