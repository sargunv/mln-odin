#+build darwin, freebsd, linux, netbsd, openbsd
package mln_tools_wgsl_test

// A headless Chrome with one page, driven over the DevTools protocol: JSON
// messages, each ended by a NUL, on the pipes that `--remote-debugging-pipe`
// has Chrome read from descriptor 3 and write to descriptor 4.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"

import tools_common "mln:tools/common"

// How long the browser may take over one answer, its start included.
@(private = "file")
ANSWER_TIMEOUT :: 60 * time.Second

// How long the browser may take to end once it is told to.
@(private = "file")
CLOSE_TIMEOUT :: 10 * time.Second

// The page. WebGPU is there only in a secure context, which a file's is.
@(private = "file")
PAGE :: "<!doctype html><meta charset=\"utf-8\"><title>WGSL</title>\n"

// `sh` moves the pipes of standard input and output to the descriptors that
// Chrome uses, and becomes Chrome: the process is Chrome's.
@(private = "file")
LAUNCH :: `log=$1; shift; exec "$@" 3<&0 4>&1 </dev/null >"$log" 2>&1`

@(private)
Browser :: struct {
	process:   os.Process,
	requests:  ^os.File, // Owned. Write end.
	answers:   ^os.File, // Owned. Read end.
	// What was read of `answers` and not yet taken.
	unread:    [dynamic]u8, // Owned.
	directory: string, // Owned. The profile, the page and the log, removed at the end.
	last_id:   int,
	session:   string, // Owned. The page's DevTools session.
}

// Starts the Chrome at `path` and opens the page. Close it with
// `browser_close`, unless it fails: then nothing is left of it. The error lives
// in temp memory.
@(private, require_results)
browser_open :: proc(path: string, allocator := context.allocator) -> (browser: Browser, err: Maybe(string)) {
	// A write to a browser that ended is an error, not this process's end.
	posix.signal(.SIGPIPE, auto_cast posix.SIG_IGN)
	directory, directory_err := os.make_directory_temp("", "mln-wgsl-test-*", allocator)
	if directory_err != nil {
		return {}, tools_common.path_error("the temporary directory", directory_err)
	}
	browser.directory = directory
	browser.unread = make([dynamic]u8, allocator)
	defer if err != nil {
		browser_close(&browser)
	}
	page := strings.concatenate({directory, "/page.html"}, context.temp_allocator)
	if write_err := os.write_entire_file(page, PAGE); write_err != nil {
		return browser, tools_common.path_error(page, write_err)
	}

	requests_r, requests_w, requests_err := os.pipe()
	if requests_err != nil {
		return browser, tools_common.path_error("a pipe", requests_err)
	}
	browser.requests = requests_w
	defer os.close(requests_r)
	answers_r, answers_w, answers_err := os.pipe()
	if answers_err != nil {
		return browser, tools_common.path_error("a pipe", answers_err)
	}
	browser.answers = answers_r
	defer os.close(answers_w)
	command := [?]string {
		"/bin/sh",
		"-c",
		LAUNCH,
		"sh",
		strings.concatenate({directory, "/log"}, context.temp_allocator),
		path,
		"--headless=new",
		"--remote-debugging-pipe",
		strings.concatenate({"--user-data-dir=", directory, "/profile"}, context.temp_allocator),
		"--no-first-run",
		"--no-default-browser-check",
		"--disable-background-networking",
		// WebGPU where Chrome has it off by default, as on Linux.
		"--enable-unsafe-webgpu",
		"about:blank",
	}
	process, start_err := os.process_start({command = command[:], stdin = requests_r, stdout = answers_w})
	if start_err != nil {
		return browser, tools_common.path_error(path, start_err)
	}
	browser.process = process

	target := request(&browser, "Target.createTarget", `{"url":"about:blank"}`) or_return
	target_id := field(target, "targetId") or_return
	attached := request(
		&browser,
		"Target.attachToTarget",
		fmt.tprintf(`{{"targetId":%s,"flatten":true}}`, json_text(target_id)),
	) or_return
	browser.session = strings.clone(field(attached, "sessionId") or_return, allocator)
	// Answered once the page is the target's document.
	navigated := request(
		&browser,
		"Page.navigate",
		fmt.tprintf(`{{"url":%s}}`, json_text(strings.concatenate({"file://", page}, context.temp_allocator))),
	) or_return
	if text, failed := navigated["errorText"].(json.String); failed {
		return browser, fmt.tprintf("the page: %s", text)
	}
	return browser, nil
}

// Tells the browser to end, waits for it, or kills it when it doesn't, and
// removes its files. `browser` may be one that `browser_open` made in part.
@(private)
browser_close :: proc(browser: ^Browser) {
	if browser.process.pid != 0 {
		// The command is the browser's, not the page's.
		delete(browser.session)
		browser.session = ""
		_, _ = request(browser, "Browser.close", "{}")
		if _, wait_err := os.process_wait(browser.process, CLOSE_TIMEOUT); wait_err != nil {
			_ = os.process_kill(browser.process)
			_, _ = os.process_wait(browser.process)
		}
	}
	os.close(browser.requests)
	os.close(browser.answers)
	delete(browser.unread)
	_ = os.remove_all(browser.directory)
	delete(browser.directory)
	browser^ = {}
}

// The value, as JSON, of the JavaScript `expression` in the page, or of what
// the promise that it gives resolves to. What the script throws is an error.
// The value and the error live in temp memory.
@(private, require_results)
browser_evaluate :: proc(browser: ^Browser, expression: string) -> (value: json.Value, err: Maybe(string)) {
	params := fmt.tprintf(`{{"expression":%s,"awaitPromise":true,"returnByValue":true}}`, json_text(expression))
	answer := request(browser, "Runtime.evaluate", params) or_return
	if details, threw := answer["exceptionDetails"].(json.Object); threw {
		if exception, has := details["exception"].(json.Object); has {
			if description, ok := exception["description"].(json.String); ok {
				return nil, description
			}
		}
		text, _ := details["text"].(json.String)
		return nil, text
	}
	result, _ := answer["result"].(json.Object)
	return result["value"], nil
}

// `text` as a JSON string, in temp memory.
@(private, require_results)
json_text :: proc(text: string) -> string {
	made, _ := json.marshal(text, allocator = context.temp_allocator)
	return string(made)
}

@(private = "file", require_results)
field :: proc(object: json.Object, name: string) -> (text: string, err: Maybe(string)) {
	value, ok := object[name].(json.String)
	if !ok {
		return "", fmt.tprintf("the browser's answer has no %s", name)
	}
	return value, nil
}

// The `result` of the command `method` with `params`, a JSON object. What
// Chrome says meanwhile, its events, is dropped. The result and the error live
// in temp memory.
@(private = "file", require_results)
request :: proc(browser: ^Browser, method: string, params: string) -> (result: json.Object, err: Maybe(string)) {
	browser.last_id += 1
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, `{{"id":%d,"method":"%s",`, browser.last_id, method)
	if browser.session != "" {
		fmt.sbprintf(&b, `"sessionId":"%s",`, browser.session)
	}
	fmt.sbprintf(&b, `"params":%s}}`, params)
	strings.write_byte(&b, 0)
	if _, write_err := os.write(browser.requests, b.buf[:]); write_err != nil {
		return nil, gone(browser)
	}
	for {
		message := next_message(browser) or_return
		parsed, parse_err := json.parse(message, parse_integers = true, allocator = context.temp_allocator)
		if parse_err != nil {
			return nil, fmt.tprintf("the browser sent no JSON: %v", parse_err)
		}
		answer, _ := parsed.(json.Object)
		id, is_answer := answer["id"].(json.Integer)
		if !is_answer || int(id) != browser.last_id {
			continue
		}
		if failure, failed := answer["error"].(json.Object); failed {
			text, _ := failure["message"].(json.String)
			return nil, fmt.tprintf("%s: %s", method, text)
		}
		result, _ = answer["result"].(json.Object)
		return result, nil
	}
}

// The next message from the browser, in temp memory.
@(private = "file", require_results)
next_message :: proc(browser: ^Browser) -> (message: []u8, err: Maybe(string)) {
	searched := 0
	for {
		if end := strings.index_byte(string(browser.unread[searched:]), 0); end >= 0 {
			size := searched + end
			message = make([]u8, size, context.temp_allocator)
			copy(message, browser.unread[:size])
			remove_range(&browser.unread, 0, size + 1)
			return message, nil
		}
		searched = len(browser.unread)
		ready := posix.pollfd {
			fd     = posix.FD(os.fd(browser.answers)),
			events = {.IN},
		}
		if posix.poll(&ready, 1, i32(ANSWER_TIMEOUT / time.Millisecond)) == 0 {
			return nil, fmt.tprintf("the browser gave no answer in %v", ANSWER_TIMEOUT)
		}
		buffer: [64 * 1024]u8
		count, read_err := os.read(browser.answers, buffer[:])
		if count <= 0 || read_err != nil {
			return nil, gone(browser)
		}
		append(&browser.unread, ..buffer[:count])
	}
}

// The error for a browser that ended, with the end of what it wrote.
@(private = "file", require_results)
gone :: proc(browser: ^Browser) -> string {
	log_path := strings.concatenate({browser.directory, "/log"}, context.temp_allocator)
	log, _ := os.read_entire_file(log_path, context.temp_allocator)
	return fmt.tprintf("the browser ended: %s", string(log[max(0, len(log) - 2000):]))
}
