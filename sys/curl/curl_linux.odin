package mln_sys_curl

import "core:c"
import "core:strings"
import "core:sync"

import "mln:support"
import "mln:sys/platform"

Easy :: struct {} // opaque `CURL`
Multi :: struct {} // opaque `CURLM`

// `struct curl_slist`, a list of texts.
Slist :: struct {
	data: cstring,
	next: ^Slist,
}

// `CURLcode`: how a transfer ended. Only those that the callers tell apart are
// named.
Code :: enum c.int {
	OK                       = 0,
	URL_MALFORMAT            = 3,
	COULDNT_RESOLVE_PROXY    = 5,
	COULDNT_RESOLVE_HOST     = 6,
	COULDNT_CONNECT          = 7,
	HTTP2                    = 16,
	PARTIAL_FILE             = 18,
	WRITE_ERROR              = 23,
	OPERATION_TIMEDOUT       = 28,
	SSL_CONNECT_ERROR        = 35,
	GOT_NOTHING              = 52,
	SEND_ERROR               = 55,
	RECV_ERROR               = 56,
	PEER_FAILED_VERIFICATION = 60,
	HTTP2_STREAM             = 92,
	HTTP3                    = 95,
	QUIC_CONNECT_ERROR       = 96,
}

// `CURLMcode`.
Multi_Code :: enum c.int {
	OK = 0,
}

// `CURLoption`, with the type of the argument that each takes.
Option :: enum c.int {
	LOW_SPEED_LIMIT          = 19, // c.long, bytes a second
	LOW_SPEED_TIME           = 20, // c.long, seconds
	CONNECTTIMEOUT           = 78, // c.long, seconds
	NOSIGNAL                 = 99, // c.long, a bool
	PROTOCOLS                = 181, // c.long, `PROTOCOL_*` flags
	PIPEWAIT                 = 237, // c.long, a bool
	SUPPRESS_CONNECT_HEADERS = 265, // c.long, a bool
	QUICK_EXIT               = 322, // c.long, a bool. Since 7.87.0
	WRITEDATA                = 10001, // rawptr
	URL                      = 10002, // cstring, which libcurl copies
	ERRORBUFFER              = 10010, // [^]u8 of `ERROR_SIZE`, kept
	HTTPHEADER               = 10023, // ^Slist, kept
	HEADERDATA               = 10029, // rawptr
	ACCEPT_ENCODING          = 10102, // cstring, which libcurl copies
	PRIVATE                  = 10103, // rawptr
	RESOLVE                  = 10203, // ^Slist, kept
	WRITEFUNCTION            = 20011, // Write_Function
	HEADERFUNCTION           = 20079, // Write_Function
}

// `CURLMoption`. Each takes a c.long.
Multi_Option :: enum c.int {
	MAXCONNECTS           = 6,
	MAX_TOTAL_CONNECTIONS = 13,
}

// `CURLINFO`, with the type of what each writes.
Info :: enum c.int {
	PRIVATE       = 0x100000 + 21, // rawptr
	RESPONSE_CODE = 0x200000 + 2, // c.long
}

PROTOCOL_HTTP :: 1
PROTOCOL_HTTPS :: 2

// `CURL_ERROR_SIZE`.
ERROR_SIZE :: 256

// `CURL_GLOBAL_DEFAULT`.
@(private = "file")
GLOBAL_DEFAULT :: 3

// Takes `size * nmemb` bytes at `data`, and returns how many it took: any other
// number ends the transfer with `Code.WRITE_ERROR`.
Write_Function :: #type proc "c" (data: [^]u8, size, nmemb: c.size_t, user: rawptr) -> c.size_t

// `CURLMSG`.
Message_Kind :: enum c.int {
	NONE,
	DONE,
}

// `struct CURLMsg`.
Message :: struct {
	kind: Message_Kind,
	easy: ^Easy,
	data: struct #raw_union {
		whatever: rawptr,
		result:   Code, // of a `DONE`
	},
}

// libcurl's functions, by their names there after `curl_`.
Api :: struct {
	global_init:         proc "c" (flags: c.long) -> Code,
	easy_init:           proc "c" () -> ^Easy,
	easy_cleanup:        proc "c" (easy: ^Easy),
	easy_setopt:         proc "c" (easy: ^Easy, option: Option, #c_vararg _: ..any) -> Code,
	easy_getinfo:        proc "c" (easy: ^Easy, info: Info, #c_vararg _: ..any) -> Code,
	easy_strerror:       proc "c" (code: Code) -> cstring,
	slist_append:        proc "c" (list: ^Slist, text: cstring) -> ^Slist,
	slist_free_all:      proc "c" (list: ^Slist),
	multi_init:          proc "c" () -> ^Multi,
	multi_cleanup:       proc "c" (multi: ^Multi) -> Multi_Code,
	multi_setopt:        proc "c" (multi: ^Multi, option: Multi_Option, #c_vararg _: ..any) -> Multi_Code,
	multi_add_handle:    proc "c" (multi: ^Multi, easy: ^Easy) -> Multi_Code,
	multi_remove_handle: proc "c" (multi: ^Multi, easy: ^Easy) -> Multi_Code,
	multi_perform:       proc "c" (multi: ^Multi, running: ^c.int) -> Multi_Code,
	multi_poll:          proc "c" (
		multi: ^Multi,
		extra_fds: rawptr,
		extra_nfds: c.uint,
		timeout_ms: c.int,
		numfds: ^c.int,
	) -> Multi_Code,
	multi_wakeup:        proc "c" (multi: ^Multi) -> Multi_Code,
	multi_info_read:     proc "c" (multi: ^Multi, queued: ^c.int) -> ^Message,
	multi_strerror:      proc "c" (code: Multi_Code) -> cstring,
}

// The names of libcurl with each TLS library that distributions build it with,
// and that of the package for developers.
@(private = "file", rodata)
library_names := [?]string{"libcurl.so.4", "libcurl-gnutls.so.4", "libcurl-nss.so.4", "libcurl.so"}

@(private = "file")
loaded: struct {
	once:    sync.Once,
	// These are written under `once`: every function, or none and `problem` says
	// why, in memory of the process.
	api:     Api,
	problem: string,
}

// The library, ready for use, or why the system has none. The first call looks
// for it, and it then stays loaded.
@(require_results)
load :: proc() -> (api: ^Api, problem: string) {
	sync.once_do(&loaded.once, proc() {
		loaded.api, loaded.problem = find()
	})
	if loaded.problem != "" {
		return nil, loaded.problem
	}
	return &loaded.api, ""
}

@(private = "file")
find :: proc() -> (api: Api, problem: string) {
	for name in library_names {
		library, why := platform.library_open(name)
		if library != nil {
			why = platform.library_table(library, &api, "curl_")
			if why == "" {
				if code := api.global_init(GLOBAL_DEFAULT); code != .OK {
					return {}, strings.clone(string(api.easy_strerror(code)), support.process_allocator())
				}
				return api, ""
			}
			platform.library_close(library)
		}
		problem = problem if problem != "" else why
	}
	return {}, strings.clone(problem, support.process_allocator())
}
