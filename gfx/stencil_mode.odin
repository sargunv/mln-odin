package mln_gfx

// A stencil test. `Never` and `Always` have no mask; the others carry one.
Test :: union #no_nil {
	Test_Never,
	Test_Less,
	Test_Equal,
	Test_Less_Equal,
	Test_Greater,
	Test_Not_Equal,
	Test_Greater_Equal,
	Test_Always,
}
Test_Never :: struct {}
Test_Less :: struct {
	mask: u32,
}
Test_Equal :: struct {
	mask: u32,
}
Test_Less_Equal :: struct {
	mask: u32,
}
Test_Greater :: struct {
	mask: u32,
}
Test_Not_Equal :: struct {
	mask: u32,
}
Test_Greater_Equal :: struct {
	mask: u32,
}
Test_Always :: struct {}

// The comparison that the test makes.
@(require_results)
test_func :: proc(t: Test) -> Compare_Function {
	switch _ in t {
	case Test_Never:
		return .Never
	case Test_Less:
		return .Less
	case Test_Equal:
		return .Equal
	case Test_Less_Equal:
		return .Less_Equal
	case Test_Greater:
		return .Greater
	case Test_Not_Equal:
		return .Not_Equal
	case Test_Greater_Equal:
		return .Greater_Equal
	case Test_Always:
		return .Always
	}
	return .Never
}

// The test's mask; false for `Test_Never` and `Test_Always`, which have none.
@(require_results)
test_masked :: proc(t: Test) -> (mask: u32, ok: bool) {
	switch v in t {
	case Test_Never, Test_Always:
		return {}, false
	case Test_Less:
		return v.mask, true
	case Test_Equal:
		return v.mask, true
	case Test_Less_Equal:
		return v.mask, true
	case Test_Greater:
		return v.mask, true
	case Test_Not_Equal:
		return v.mask, true
	case Test_Greater_Equal:
		return v.mask, true
	}
	return {}, false
}

Stencil_Mode :: struct {
	test:       Test,
	ref:        u8,
	mask:       u32,
	fail:       Stencil_Op_Type,
	depth_fail: Stencil_Op_Type,
	pass:       Stencil_Op_Type,
}

STENCIL_MODE_DISABLED :: Stencil_Mode {
	test       = Test_Always{},
	fail       = .Keep,
	depth_fail = .Keep,
	pass       = .Keep,
}
