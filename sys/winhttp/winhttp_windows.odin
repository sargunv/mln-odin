package mln_sys_winhttp

import "core:fmt"
import "core:strings"
import "core:sync"
import win32 "core:sys/windows"

import "mln:support"
import "mln:sys/platform"

// `HINTERNET`: a session, a connection's server or a request.
Handle :: distinct rawptr

// `WINHTTP_ACCESS_TYPE_*`.
Access_Type :: enum u32 {
	NAMED_PROXY     = 3,
	AUTOMATIC_PROXY = 4,
}

FLAG_ASYNC :: 0x1000_0000

FLAG_SECURE :: 0x0080_0000
FLAG_ESCAPE_DISABLE :: 0x40
FLAG_ESCAPE_DISABLE_QUERY :: 0x80

ADDREQ_FLAG_ADD :: 0x2000_0000

QUERY_STATUS_CODE :: 19
QUERY_RAW_HEADERS_CRLF :: 22
QUERY_FLAG_NUMBER :: 0x2000_0000

// `WINHTTP_OPTION_*`. The value of each is a `u32`, but where it says otherwise.
Option :: enum u32 {
	RECEIVE_RESPONSE_TIMEOUT = 7, // in milliseconds
	CONTEXT_VALUE            = 45, // a `uintptr`
	CLIENT_CERT_CONTEXT      = 47, // nil, of 0 bytes, for none
	DISABLE_FEATURE          = 63, // `DISABLE_*`
	DECOMPRESSION            = 118, // `DECOMPRESSION_FLAG_*`
	ENABLE_HTTP_PROTOCOL     = 133, // `PROTOCOL_FLAG_*`
	IPV6_FAST_FALLBACK       = 140, // a `win32.BOOL`
}

DISABLE_COOKIES :: 1
DISABLE_REDIRECTS :: 2
DISABLE_AUTHENTICATION :: 4

DECOMPRESSION_FLAG_GZIP :: 1

PROTOCOL_FLAG_HTTP2 :: 1

// `WINHTTP_CALLBACK_STATUS_*`, each with the information that comes with it.
Callback_Status :: enum u32 {
	HANDLE_CLOSING       = 0x0000_0800, // the last call for the handle
	HEADERS_AVAILABLE    = 0x0002_0000,
	READ_COMPLETE        = 0x0008_0000, // the length is that of the data
	REQUEST_ERROR        = 0x0020_0000, // an `Async_Result`
	SENDREQUEST_COMPLETE = 0x0040_0000,
}

CALLBACK_FLAG_ALL_COMPLETIONS :: 0x007E_0000
CALLBACK_FLAG_HANDLES :: 0x0000_0C00

// `WINHTTP_ASYNC_RESULT`.
Async_Result :: struct {
	dwResult: uintptr,
	dwError:  Error,
}

// A Win32 error code: `ERROR_*` and `ERROR_WINHTTP_*`. Only what the callers tell
// apart is named.
Error :: enum u32 {
	SUCCESS                 = 0,
	NOT_ENOUGH_MEMORY       = 8,
	IO_PENDING              = 997,
	TIMEOUT                 = 12002,
	INVALID_URL             = 12005,
	UNRECOGNIZED_SCHEME     = 12006,
	NAME_NOT_RESOLVED       = 12007,
	CANNOT_CONNECT          = 12029,
	CONNECTION_ERROR        = 12030,
	RESEND_REQUEST          = 12032,
	INVALID_SERVER_RESPONSE = 12152,
	SECURE_CHANNEL_ERROR    = 12157,
}

// `WINHTTP_STATUS_CALLBACK`.
Status_Callback :: #type proc "system" (
	handle: Handle,
	user: uintptr,
	status: Callback_Status,
	information: rawptr,
	length: u32,
)

// WinHTTP's functions, by their names there after `WinHttp`. Each but `Open`,
// `Connect` and `OpenRequest`, which return nil, returns whether it succeeded, and
// `GetLastError` has the `Error` after one that failed.
Api :: struct {
	Open:              proc "system" (
		agent: cstring16,
		access: Access_Type,
		proxy, proxy_bypass: cstring16,
		flags: u32,
	) -> Handle,
	CloseHandle:       proc "system" (handle: Handle) -> win32.BOOL,
	SetStatusCallback: proc "system" (
		handle: Handle,
		callback: Status_Callback,
		notifications: u32,
		reserved: uintptr,
	) -> Status_Callback,
	SetOption:         proc "system" (handle: Handle, option: Option, value: rawptr, length: u32) -> win32.BOOL,
	// In milliseconds.
	SetTimeouts:       proc "system" (handle: Handle, resolve, connect, send, receive: i32) -> win32.BOOL,
	Connect:           proc "system" (session: Handle, host: cstring16, port: u16, reserved: u32) -> Handle,
	OpenRequest:       proc "system" (
		connection: Handle,
		verb, object, version, referrer: cstring16,
		accept: [^]cstring16,
		flags: u32,
	) -> Handle,
	AddRequestHeaders: proc "system" (request: Handle, headers: [^]u16, length: u32, modifiers: u32) -> win32.BOOL,
	SendRequest:       proc "system" (
		request: Handle,
		headers: cstring16,
		headers_length: u32,
		body: rawptr,
		body_length: u32,
		total_length: u32,
		user: uintptr,
	) -> win32.BOOL,
	ReceiveResponse:   proc "system" (request: Handle, reserved: rawptr) -> win32.BOOL,
	QueryHeaders:      proc "system" (
		request: Handle,
		info: u32,
		name: cstring16,
		buffer: rawptr,
		length: ^u32, // in bytes
		index: ^u32,
	) -> win32.BOOL,
	ReadData:          proc "system" (request: Handle, buffer: rawptr, size: u32, read: ^u32) -> win32.BOOL,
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
		library, why := platform.library_open_system("winhttp.dll")
		if library != nil {
			why = platform.library_table(library, &loaded.api, "WinHttp")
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

// WinHTTP's text for `error`, or the system's, in temp memory: `The operation timed
// out`.
@(require_results)
error_text :: proc(error: Error) -> string {
	wide: [512]u16
	length := win32.FormatMessageW(
		win32.FORMAT_MESSAGE_FROM_HMODULE |
		win32.FORMAT_MESSAGE_FROM_SYSTEM |
		win32.FORMAT_MESSAGE_IGNORE_INSERTS |
		win32.FORMAT_MESSAGE_MAX_WIDTH_MASK,
		win32.GetModuleHandleW("winhttp.dll"),
		u32(error),
		0,
		&wide[0],
		len(wide),
		nil,
	)
	text, _ := win32.utf16_to_utf8(wide[:length], context.temp_allocator)
	text = strings.trim_space(text)
	if text == "" {
		return fmt.tprintf("WinHTTP failed with error %d", u32(error))
	}
	return text
}
