#+test
#+private file
package mln_gfx

import "core:testing"
import "mln:support"
import "mln:support/testkit"

Compiled :: struct {
	using arc: support.Arc,
	number:    int,
}

// How a key compiles: to `number`, or not at all.
Compile :: struct {
	number: int,
	fails:  bool,
	calls:  int,
}

compile :: proc(self: ^Compile) -> (value: ^Compiled, err: Maybe(string)) {
	self.calls += 1
	if self.fails {
		return nil, "no shader"
	}
	return support.arc_create(Compiled{number = self.number}), nil
}

// A key compiles once, a failure is not kept, so that the next caller tries again, and the value outlives the cache for
// those who hold it.
@(test)
port__gpu__once_cache__a_key_compiles_once_and_a_failure_is_tried_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	cache := once_cache_make(int, Compiled, nil)
	defer once_cache_destroy(&cache)
	testing.expect(t, !once_cache_contains(&cache, 7))

	fails := Compile {
		fails = true,
	}
	none, err := once_cache_get_or_create(&cache, 7, compile, &fails)
	testing.expect(t, none == nil)
	testing.expect_value(t, err.? or_else "", "no shader")
	testing.expect(t, !once_cache_contains(&cache, 7))

	first := Compile {
		number = 1,
	}
	value, first_err := once_cache_get_or_create(&cache, 7, compile, &first)
	defer support.arc_release(value)
	testing.expect(t, first_err == nil && value != nil && value.number == 1)
	testing.expect(t, once_cache_contains(&cache, 7))
	testing.expect(t, !once_cache_contains(&cache, 8))

	second := Compile {
		number = 2,
	}
	again, again_err := once_cache_get_or_create(&cache, 7, compile, &second)
	defer support.arc_release(again)
	testing.expect(t, again_err == nil && again == value)
	testing.expect_value(t, [3]int{fails.calls, first.calls, second.calls}, [3]int{1, 1, 0})

	once_cache_destroy(&cache)
	testing.expect_value(t, value.number, 1)
}
