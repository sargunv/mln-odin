#+build linux
#+build !linux:android
#+test
#+private file
package mln_style

import "core:fmt"
import "core:slice"
import "core:testing"

import "mln:support/testkit"
import "mln:sys/icu"

// Without ICU the library starts, and `collator` and `number-format` still give a
// result.
@(test)
port__expression__locale__icu__without_icu_the_services_fall_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.in_child_run() {
		names := make([dynamic]string, context.temp_allocator)
		for version in 62 ..< 100 {
			append(&names, fmt.tprintf("libicui18n.so.%d", version))
		}
		hidden := testkit.hidden_libraries(t, names[:])
		run, ran := testkit.child_run(
			t,
			{"mln_style.port__expression__locale__icu__without_icu_the_services_fall_back"},
			{hidden},
		)
		if ran {
			testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
		}
		return
	}
	_, problem := icu.load()
	testing.expect(t, problem != "")
	collator, collator_err := platform_collator_make("de-DE", {})
	testing.expect_value(t, collator_err, nil)
	defer platform_collator_destroy(&collator)
	testing.expect_value(t, collator.resolved_locale, "und")
	testing.expect_value(t, platform_collator_compare(&collator, "ä", "z"), slice.Ordering.Greater)
	text, err := platform_format_number(1234.5, "de-DE", "EUR", {})
	defer delete(text)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, text, "EUR 1234.50")
}
