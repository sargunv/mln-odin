package mln_tools_render_test

import "base:runtime"
import "core:encoding/base64"
import "core:fmt"
import "core:os"
import "core:strings"

import "mln:support"
import common "mln:tools/common"

// How a test that ran ended.
// derive(Json)
Status :: enum {
	Passed, // json:"Passed"
	// It rendered, but not as expected.
	Failed, // json:"Failed"
	// It couldn't render or query.
	Errored, // json:"Errored"
}

// What a test that ran left: its status, and what the report shows of it. For a
// test that didn't pass, its actual, expected and diff images or JSON are in the
// run's output, in the test's id's directory.
//
// It owns its strings, from its `allocator`. Free it with
// `test_result_destroy`.
// derive(Json)
Test_Result :: struct {
	id:                    string, // Owned.
	status:                Status,
	// Why the test is expected to fail, if it is.
	ignored:               Maybe(string), // Owned.
	// Why the test errored or failed.
	error:                 Maybe(string), // Owned.
	// The fraction of the pixels that differ from the closest expected image, for
	// a render test that rendered.
	difference:            Maybe(f64),
	// The size of the render in logical pixels, for a render test that rendered.
	image_size:            Maybe([2]u32) `json:",with=array2_u32"`,
	// The HTML line diff of a query test's features that differ.
	query_diff:            Maybe(string), // Owned.
	// The test passes on its own expected images alone, without the manifest's:
	// those are no longer needed.
	unneeded_expectations: bool `json:",optional,omitempty"`,
	allocator:             runtime.Allocator, // Of the strings above.
}

test_result_destroy :: proc(self: ^Test_Result) {
	delete(self.id, self.allocator)
	maybe_string_destroy(&self.ignored, self.allocator)
	maybe_string_destroy(&self.error, self.allocator)
	maybe_string_destroy(&self.query_diff, self.allocator)
	self^ = {}
}

@(require_results)
test_result_equal :: proc(a, b: ^Test_Result) -> bool {
	return(
		a.id == b.id &&
		a.status == b.status &&
		a.ignored == b.ignored &&
		a.error == b.error &&
		a.difference == b.difference &&
		a.image_size == b.image_size &&
		a.query_diff == b.query_diff &&
		a.unneeded_expectations == b.unneeded_expectations \
	)
}

// The result of the test `id` that errored with `error`. Copies all three.
// Returns memory from `allocator`; free it with `test_result_destroy`.
@(require_results)
test_result_errored :: proc(
	id: string,
	ignored: Maybe(string),
	error: string,
	allocator := context.allocator,
) -> Test_Result {
	return {
		id = strings.clone(id, allocator),
		status = .Errored,
		ignored = maybe_string_clone(ignored, allocator),
		error = strings.clone(error, allocator),
		allocator = allocator,
	}
}

// Whether the run counts the test as a failure: it didn't pass, and isn't
// expected to fail.
@(require_results)
test_result_unexpected :: proc(self: ^Test_Result) -> bool {
	return self.status != .Passed && self.ignored == nil
}

// The test's line in the run's output. Returns memory from `allocator`; free it
// with `delete`.
@(require_results)
test_result_line :: proc(self: ^Test_Result, allocator := context.allocator) -> string {
	line := strings.builder_make(allocator)
	if reason, ignored := self.ignored.?; ignored {
		strings.write_string(&line, "* ignored passed " if self.status == .Passed else "* ignored ")
		strings.write_string(&line, self.id)
		strings.write_string(&line, " (")
		strings.write_string(&line, reason)
		strings.write_byte(&line, ')')
	} else {
		switch self.status {
		case .Passed:
			strings.write_string(&line, "* passed ")
		case .Failed:
			strings.write_string(&line, "* failed ")
		case .Errored:
			strings.write_string(&line, "* errored ")
		}
		strings.write_string(&line, self.id)
		if error, ok := self.error.?; ok {
			strings.write_string(&line, "\n  ")
			strings.write_string(&line, error)
		}
	}
	if self.unneeded_expectations {
		strings.write_string(&line, "\n  passes on its own expected images, without the manifest's")
	}
	return strings.to_string(line)
}

// How many tests ended how.
Statistics :: struct {
	passed:                int,
	failed:                int,
	errored:               int,
	// Ignored tests that failed or errored, as expected.
	ignored:               int,
	// Ignored tests that passed: their ignores are stale.
	ignored_passed:        int,
	// Tests that pass without the manifest's expectations of them, which are
	// stale.
	unneeded_expectations: int,
}

@(require_results)
statistics_of :: proc(results: []Test_Result) -> Statistics {
	statistics: Statistics
	for &result in results {
		count: ^int
		if result.ignored != nil {
			count = &statistics.ignored_passed if result.status == .Passed else &statistics.ignored
		} else {
			switch result.status {
			case .Passed:
				count = &statistics.passed
			case .Failed:
				count = &statistics.failed
			case .Errored:
				count = &statistics.errored
			}
		}
		count^ += 1
		statistics.unneeded_expectations += int(result.unneeded_expectations)
	}
	return statistics
}

@(require_results)
statistics_total :: proc(self: ^Statistics) -> int {
	return self.passed + self.failed + self.errored + self.ignored + self.ignored_passed
}

// The run's summary lines. Returns memory from `allocator`; free it with
// `delete`.
@(require_results)
statistics_summary :: proc(self: ^Statistics, allocator := context.allocator) -> string {
	Row :: struct {
		count: int,
		what:  string,
	}
	total := statistics_total(self)
	summary := strings.builder_make(allocator)
	rows := [?]Row {
		{self.passed, "passed"},
		{self.ignored_passed, "passed but are ignored"},
		{self.ignored, "ignored"},
		{self.failed, "failed"},
		{self.errored, "errored"},
	}
	for row in rows {
		if row.count > 0 {
			percent := 100.0 * f64(row.count) / f64(total)
			fmt.sbprintf(&summary, "%d %s (%.1f%%)\n", row.count, row.what, percent) // lint: fmt-verb (one decimal)
		}
	}
	if self.unneeded_expectations > 0 {
		fmt.sbprintf(&summary, "%d pass without their expectations\n", self.unneeded_expectations)
	}
	return strings.to_string(summary)
}

@(private = "file")
STYLE :: `
body { font: 16px/1.3 -apple-system, BlinkMacSystemFont, 'Helvetica Neue', Helvetica, Arial, sans-serif; padding: 10px; }
h1 { font-size: 28px; }
h2 { font-size: 20px; font-weight: normal; margin: 10px 0; }
img { margin: 0 10px 10px 0; border: 1px dotted #ccc; }
.test { border-top: 1px dotted #bbb; padding-top: 5px; }
.label { color: white; padding: 2px 6px 3px; border-radius: 3px; margin-right: 3px; }
.failed .label, .errored .label { background: red; }
.error { color: red; }
.diff { color: #777; }
pre { font-size: 13px; }
`

// Swaps an image with its `data-alt-src` while the pointer is over it.
@(private = "file")
SCRIPT :: `
for (const event of ['mouseover', 'mouseout']) {
  document.addEventListener(event, (e) => {
    const img = e.target;
    if (img.tagName === 'IMG' && img.dataset.altSrc) {
      [img.src, img.dataset.altSrc] = [img.dataset.altSrc, img.src];
    }
  });
}
`

// `data` as a base64 `data:` URL of a PNG. Returns memory from `allocator`; free
// it with `delete`.
@(private, require_results)
png_url :: proc(data: []u8, allocator := context.allocator) -> string {
	encoded := base64.encode(data, allocator = context.temp_allocator)
	return strings.concatenate({"data:image/png;base64,", encoded}, allocator)
}

// The HTML report of a run, which shows the tests that failed or errored
// unexpectedly, with their images from the run's `output` embedded. Returns
// memory from `allocator`; free it with `delete`.
@(private, require_results)
report :: proc(results: []Test_Result, output: string, allocator := context.allocator) -> string {
	// The file of a test's directory in `output` as a URL, in temp memory; not ok
	// where it doesn't read.
	image :: proc(output, id, file: string) -> (url: string, ok: bool) {
		directory := support.path_join(output, id, context.temp_allocator)
		path := support.path_join(directory, file, context.temp_allocator)
		png, err := os.read_entire_file(path, context.temp_allocator)
		if err != nil {
			return "", false
		}
		return png_url(png, context.temp_allocator), true
	}

	statistics := statistics_of(results)
	unexpected := make([dynamic]^Test_Result, context.temp_allocator)
	for &result in results {
		if test_result_unexpected(&result) {
			append(&unexpected, &result)
		}
	}
	html := strings.builder_make(allocator)
	strings.write_string(&html, "<!doctype html>\n<meta charset=\"utf-8\">\n<style>")
	strings.write_string(&html, STYLE)
	strings.write_string(&html, "</style>\n")
	if len(unexpected) == 0 {
		strings.write_string(&html, "<h1 style=\"color: green\">All tests passed!</h1>\n")
	} else {
		fmt.sbprintf(&html, "<h1 style=\"color: red\">%d tests failed.</h1>\n", len(unexpected))
	}
	summary := support.trim_end(statistics_summary(&statistics, context.temp_allocator))
	summary, _ = strings.replace_all(summary, "\n", ", ", context.temp_allocator)
	fmt.sbprintf(&html, "<p>%s</p>\n", summary)
	for result in unexpected {
		status := "failed" if result.status == .Failed else "errored"
		fmt.sbprintf(
			&html,
			"<div class=\"test %s\">\n<h2><span class=\"label\">%s</span> %s</h2>\n",
			status,
			status,
			escape(result.id, context.temp_allocator),
		)
		difference, differs := result.difference.?
		if image_size, rendered := result.image_size.?; rendered {
			size := fmt.tprintf("width=\"%d\" height=\"%d\"", image_size[0], image_size[1])
			if actual, has_actual := image(output, result.id, "actual.png"); has_actual {
				fmt.sbprintf(&html, "<img %s src=\"%s\"", size, actual)
				if differs {
					if expected, has_expected := image(output, result.id, "expected.png"); has_expected {
						fmt.sbprintf(&html, " data-alt-src=\"%s\"", expected)
					}
				}
				strings.write_byte(&html, '>')
			}
			if differs {
				if diff, has_diff := image(output, result.id, "diff.png"); has_diff {
					fmt.sbprintf(&html, "<img %s src=\"%s\">", size, diff)
				}
			}
			strings.write_byte(&html, '\n')
		}
		if error, ok := result.error.?; ok {
			fmt.sbprintf(
				&html,
				"<p class=\"error\"><strong>Error:</strong> %s</p>\n",
				escape(error, context.temp_allocator),
			)
		}
		if differs {
			strings.write_string(&html, "<p class=\"diff\"><strong>Diff:</strong> ")
			support.write_rust_display_f64(&html, difference)
			strings.write_string(&html, "</p>\n")
		}
		if diff, ok := result.query_diff.?; ok {
			strings.write_string(&html, diff)
		}
		strings.write_string(&html, "</div>\n")
	}
	strings.write_string(&html, "<script>")
	strings.write_string(&html, SCRIPT)
	strings.write_string(&html, "</script>\n")
	return strings.to_string(html)
}

// Writes the report of `results`, whose images are in `output`, to `file`. Fails
// when the file doesn't write.
@(private, require_results)
write_report :: proc(file: string, results: []Test_Result, output: string) -> os.Error {
	if dir, has_dir := support.path_parent(file); has_dir && dir != "" {
		common.make_directories(dir) or_return
	}
	html := report(results, output)
	defer delete(html)
	return os.write_entire_file(file, html)
}
