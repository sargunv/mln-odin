package mln_third_party_regex

// The translator from `Ast` to `Hir`, a visitor of the `Ast`
// (syntax_ast_visitor.odin).
//
// A translator can be reused, also after an error. Every `Hir` that it builds,
// and its stack, come from the allocator given to `translator_builder_build`.

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import "mln:support"

// A builder for constructing an AST->HIR translator.
@(private)
Translator_Builder :: struct {
	utf8:            bool,
	line_terminator: u8,
	flags:           Flags,
}

// Create a new translator builder with a default configuration.
@(private)
TRANSLATOR_BUILDER_DEFAULT :: Translator_Builder {
	utf8            = true,
	line_terminator = '\n',
}

// Build a translator using the current configuration.
//
// Returns memory from `allocator`; free with `translator_destroy`. Every
// `Hir` the translator builds comes from `allocator` too.
@(private)
translator_builder_build :: proc(self: ^Translator_Builder, allocator := context.allocator) -> Translator {
	return {
		stack = make([dynamic]Hir_Frame, allocator),
		flags = self.flags,
		utf8 = self.utf8,
		line_terminator = self.line_terminator,
		allocator = allocator,
	}
}

// When disabled, translation will permit the construction of a regular
// expression that may match invalid UTF-8.
//
// When enabled (the default), the translator is guaranteed to produce an
// expression that, for non-empty matches, will only ever produce spans
// that are entirely valid UTF-8 (otherwise, the translator will return an
// error).
//
// Perhaps surprisingly, when UTF-8 is enabled, an empty regex or even
// a negated ASCII word boundary (uttered as `(?-u:\B)` in the concrete
// syntax) will be allowed even though they can produce matches that split
// a UTF-8 encoded codepoint. This only applies to zero-width or "empty"
// matches, and it is expected that the regex engine itself must handle
// these cases if necessary (perhaps by suppressing any zero-width matches
// that split a codepoint).
@(private)
translator_builder_utf8 :: proc(self: ^Translator_Builder, yes: bool) -> ^Translator_Builder {
	self.utf8 = yes
	return self
}

// Sets the line terminator for use with `(?u-s:.)` and `(?-us:.)`.
//
// Namely, instead of `.` (by default) matching everything except for `\n`,
// this will cause `.` to match everything except for the byte given.
//
// If `.` is used in a context where Unicode mode is enabled and this byte
// isn't ASCII, then an error will be returned. When Unicode mode is
// disabled, then any byte is permitted, but will return an error if UTF-8
// mode is enabled and it is a non-ASCII byte.
//
// In short, any ASCII value for a line terminator is always okay. But a
// non-ASCII byte might result in an error depending on whether Unicode
// mode or UTF-8 mode are enabled.
//
// Note that if `R` mode is enabled then it always takes precedence and
// the line terminator will be treated as `\r` and `\n` simultaneously.
//
// Note also that this *doesn't* impact the look-around assertions
// `(?m:^)` and `(?m:$)`. That's usually controlled by additional
// configuration in the regex engine itself.
@(private)
translator_builder_line_terminator :: proc(self: ^Translator_Builder, byte_: u8) -> ^Translator_Builder {
	self.line_terminator = byte_
	return self
}

// Enable or disable the case insensitive flag (`i`) by default.
@(private)
translator_builder_case_insensitive :: proc(self: ^Translator_Builder, yes: bool) -> ^Translator_Builder {
	self.flags.case_insensitive = true if yes else nil
	return self
}

// Enable or disable the multi-line matching flag (`m`) by default.
@(private)
translator_builder_multi_line :: proc(self: ^Translator_Builder, yes: bool) -> ^Translator_Builder {
	self.flags.multi_line = true if yes else nil
	return self
}

// Enable or disable the "dot matches any character" flag (`s`) by
// default.
@(private)
translator_builder_dot_matches_new_line :: proc(self: ^Translator_Builder, yes: bool) -> ^Translator_Builder {
	self.flags.dot_matches_new_line = true if yes else nil
	return self
}

// Enable or disable the CRLF mode flag (`R`) by default.
@(private)
translator_builder_crlf :: proc(self: ^Translator_Builder, yes: bool) -> ^Translator_Builder {
	self.flags.crlf = true if yes else nil
	return self
}

// Enable or disable the "swap greed" flag (`U`) by default.
@(private)
translator_builder_swap_greed :: proc(self: ^Translator_Builder, yes: bool) -> ^Translator_Builder {
	self.flags.swap_greed = true if yes else nil
	return self
}

// Enable or disable the Unicode flag (`u`) by default.
@(private)
translator_builder_unicode :: proc(self: ^Translator_Builder, yes: bool) -> ^Translator_Builder {
	self.flags.unicode = nil if yes else false
	return self
}

// A translator maps abstract syntax to a high level intermediate
// representation.
//
// A translator may benefit from reuse. That is, a translator can translate many
// abstract syntax trees.
//
// A `Translator` can be configured in more detail via a `Translator_Builder`.
@(private)
Translator :: struct {
	// Our call stack, but on the heap.
	stack:           [dynamic]Hir_Frame, // Owned.
	// The current flag settings.
	flags:           Flags,
	// Whether we're allowed to produce HIR that can match arbitrary bytes.
	utf8:            bool,
	// The line terminator to use for `.`.
	line_terminator: u8,
	// The allocator of the stack and of every `Hir` the translator builds.
	allocator:       runtime.Allocator,
}

// Create a new translator using the default configuration.
//
// Returns memory from `allocator`; free with `translator_destroy`.
@(private)
translator_make :: proc(allocator := context.allocator) -> Translator {
	b := TRANSLATOR_BUILDER_DEFAULT
	return translator_builder_build(&b, allocator)
}

// Translate the given abstract syntax tree (AST) into a high level
// intermediate representation (HIR).
//
// If there was a problem doing the translation, then an HIR-specific
// error is returned.
//
// The original pattern string used to produce the `Ast` *must* also be
// provided. The translator does not use the pattern string during any
// correct translation, but is used for error reporting.
//
// The `Hir` comes from the translator's allocator; free it with
// `hir_destroy(&hir, self.allocator)`. The error lives in temp memory.
@(private)
translator_translate :: proc(self: ^Translator, pattern: string, ast_: ^Ast) -> (hir: Hir, err: Hir_Error) {
	old_flags := self.flags
	hir, err = visit(ast_, Translator_I{trans = self, pattern = pattern}, Hir, Hir_Error)
	if err != nil {
		// A failed visit leaves its frames behind, and the flags of the groups
		// it was in.
		translator_drop_frames(self)
		self.flags = old_flags
	}
	return
}

// Empties the translator's stack.
@(private = "file")
translator_drop_frames :: proc(self: ^Translator) {
	support.destroy_all(self.stack[:], hir_frame_destroy, self.allocator)
	clear(&self.stack)
}

// Frees the translator's stack, and any frame left on it.
@(private)
translator_destroy :: proc(self: ^Translator) {
	translator_drop_frames(self)
	delete(self.stack)
	self^ = {}
}

// A single stack frame, represented explicitly, which is created for each item
// in the Ast that we traverse.
//
// Note that technically, this type doesn't represent our entire stack frame. In
// particular, the Ast visitor represents any state associated with traversing
// the Ast itself.
@(private = "file")
Hir_Frame :: union #no_nil {
	// An arbitrary HIR expression. These get pushed whenever we hit a base case
	// in the Ast. They get popped after an inductive (i.e., recursive) step is
	// complete.
	Hir,
	// A literal that is being constructed, character by character, from the
	// AST. We need this because the AST gives each individual character its own
	// node. So as we see characters, we peek at the top-most frame. If it's a
	// literal, then we add to it. Otherwise, we push a new literal. When it
	// comes time to pop it, we convert it to an Hir via `hir_literal`.
	[dynamic]u8,
	// A Unicode character class. This frame is mutated as we descend into the
	// Ast of a character class (which is itself its own mini recursive
	// structure).
	Hir_Class_Unicode,
	// A byte-oriented character class. This frame is mutated as we descend into
	// the Ast of a character class (which is itself its own mini recursive
	// structure).
	//
	// Byte character classes are created when Unicode mode (`u`) is disabled.
	// If `utf8` is enabled (the default), then a byte character is only
	// permitted to match ASCII text.
	Class_Bytes,
	// This is pushed whenever a repetition is observed. After visiting every
	// sub-expression in the repetition, the translator's stack is expected to
	// have this sentinel at the top.
	//
	// This sentinel only exists to stop other things (like flattening
	// literals) from reaching across repetition operators.
	Hir_Frame_Repetition,
	// This is pushed on to the stack upon first seeing any kind of capture,
	// indicated by parentheses (including non-capturing groups). It is popped
	// upon leaving a group.
	Hir_Frame_Group,
	// This is pushed whenever a concatenation is observed. After visiting
	// every sub-expression in the concatenation, the translator's stack is
	// popped until it sees a Concat frame.
	Hir_Frame_Concat,
	// This is pushed whenever an alternation is observed. After visiting
	// every sub-expression in the alternation, the translator's stack is
	// popped until it sees an Alternation frame.
	Hir_Frame_Alternation,
	// This is pushed immediately before each sub-expression in an
	// alternation. This separates the branches of an alternation on the
	// stack and prevents literal flattening from reaching across alternation
	// branches.
	//
	// It is popped after each expression in a branch until an 'Alternation'
	// frame is observed when doing a post visit on an alternation.
	Hir_Frame_Alternation_Branch,
}

@(private = "file")
Hir_Frame_Repetition :: struct {}

@(private = "file")
Hir_Frame_Group :: struct {
	// The old active flags when this group was opened.
	//
	// If this group sets flags, then the new active flags are set to the
	// result of merging the old flags with the flags introduced by this
	// group. If the group doesn't set any flags, then this is simply
	// equivalent to whatever flags were set when the group was opened.
	//
	// When this group is popped, the active flags should be restored to
	// the flags set here.
	//
	// The "active" flags correspond to whatever flags are set in the
	// Translator.
	old_flags: Flags,
}

@(private = "file")
Hir_Frame_Concat :: struct {}

@(private = "file")
Hir_Frame_Alternation :: struct {}

@(private = "file")
Hir_Frame_Alternation_Branch :: struct {}

// Frees the frame's expression, literal or class, which must come from
// `allocator`.
@(private = "file")
hir_frame_destroy :: proc(self: ^Hir_Frame, allocator: runtime.Allocator) {
	switch &f in self^ {
	case Hir:
		hir_destroy(&f, allocator)
	case [dynamic]u8:
		delete(f)
	case Hir_Class_Unicode:
		hir_class_unicode_destroy(&f)
	case Class_Bytes:
		class_bytes_destroy(&f)
	case Hir_Frame_Repetition, Hir_Frame_Group, Hir_Frame_Concat, Hir_Frame_Alternation, Hir_Frame_Alternation_Branch:
	}
	self^ = {}
}

// impl(Visitor)
//
// Takes ownership of `self`.
@(private)
translator_i_finish :: proc(self: Translator_I) -> (output: Hir, err: Hir_Error) {
	self := self
	// We should have exactly one HIR on the stack. Anything else that is left
	// there is dropped.
	output = translator_i_pop_expr(&self) or_else hir_empty(self.trans.allocator)
	translator_drop_frames(self.trans)
	return output, nil
}

// impl(Visitor)
@(private)
translator_i_start :: proc(self: ^Translator_I) {
}

// impl(Visitor)
@(private)
translator_i_visit_pre :: proc(self: ^Translator_I, ast_: ^Ast) -> Hir_Error {
	switch x in ast_^ {
	case ^Class_Bracketed:
		translator_i_push_empty_class(self)
	case ^Ast_Repetition:
		translator_i_push(self, Hir_Frame_Repetition{})
	case ^Group:
		old_flags := self.trans.flags
		if ast_flags := group_flags(x); ast_flags != nil {
			translator_i_set_flags(self, ast_flags)
		}
		translator_i_push(self, Hir_Frame_Group{old_flags})
	case ^Concat:
		translator_i_push(self, Hir_Frame_Concat{})
	case ^Alternation:
		translator_i_push(self, Hir_Frame_Alternation{})
		if len(x.asts) != 0 {
			translator_i_push(self, Hir_Frame_Alternation_Branch{})
		}
	case Ast_Empty, ^Set_Flags, ^Ast_Literal, Ast_Dot, ^Assertion, ^Ast_Class_Unicode, ^Class_Perl:
	}
	return nil
}

// impl(Visitor)
@(private)
translator_i_visit_post :: proc(self: ^Translator_I, ast_: ^Ast) -> Hir_Error {
	allocator := self.trans.allocator
	switch x in ast_^ {
	case Ast_Empty:
		translator_i_push(self, hir_empty(allocator))
	case ^Set_Flags:
		translator_i_set_flags(self, &x.flags)
		// Flags in the AST are generally considered directives and
		// not actual sub-expressions. However, they can be used in
		// the concrete syntax like `((?i))`, and we need some kind of
		// indication of an expression there, and Empty is the correct
		// choice.
		//
		// There can also be things like `(?i)+`, but we rule those out
		// in the parser. In the future, we might allow them for
		// consistency sake.
		translator_i_push(self, hir_empty(allocator))
	case ^Ast_Literal:
		scalar := translator_i_ast_literal_to_scalar(self, x) or_return
		switch s in scalar {
		case u8:
			translator_i_push_literal(self, {s})
		case rune:
			if expr, ok := translator_i_case_fold_char(self, x.span, s) or_return; ok {
				translator_i_push(self, expr)
			} else {
				encoded, n := utf8.encode_rune(s)
				translator_i_push_literal(self, encoded[:n])
			}
		}
	case Ast_Dot:
		translator_i_push(self, translator_i_hir_dot(self, (^Ast_Span)(x)^) or_return)
	case ^Assertion:
		translator_i_push(self, hir_look(assertion_look(x.kind, self.trans.flags), allocator))
	case ^Class_Perl:
		if flags_unicode(self.trans.flags) {
			cls := translator_i_hir_perl_unicode_class(self, x) or_return
			translator_i_push(self, hir_class(cls, allocator))
		} else {
			cls := translator_i_hir_perl_byte_class(self, x) or_return
			translator_i_push(self, hir_class(cls, allocator))
		}
	case ^Ast_Class_Unicode:
		cls := translator_i_hir_unicode_class(self, x) or_return
		translator_i_push(self, hir_class(cls, allocator))
	case ^Class_Bracketed:
		if flags_unicode(self.trans.flags) {
			cls := translator_i_pop_class_unicode(self)
			if err := translator_i_unicode_fold_and_negate(self, x.span, x.negated, &cls); err != nil {
				hir_class_unicode_destroy(&cls)
				return err
			}
			translator_i_push(self, hir_class(cls, allocator))
		} else {
			cls := translator_i_pop_class_bytes(self)
			if err := translator_i_bytes_fold_and_negate(self, x.span, x.negated, &cls); err != nil {
				class_bytes_destroy(&cls)
				return err
			}
			translator_i_push(self, hir_class(cls, allocator))
		}
	case ^Ast_Repetition:
		expr := translator_i_pop_expr(self) or_else hir_empty(allocator)
		translator_i_drop_sentinel(self)
		translator_i_push(self, translator_i_hir_repetition(self, x, expr))
	case ^Group:
		expr := translator_i_pop_expr(self) or_else hir_empty(allocator)
		self.trans.flags = translator_i_pop_group(self)
		translator_i_push(self, translator_i_hir_capture(self, x, expr))
	case ^Concat:
		exprs := make([dynamic]Hir, allocator)
		for {
			expr := translator_i_pop_expr(self) or_break
			if _, ok := expr.kind.(Hir_Kind_Empty); ok {
				hir_destroy(&expr, allocator)
			} else {
				append(&exprs, expr)
			}
		}
		slice.reverse(exprs[:])
		translator_i_push(self, hir_concat(exprs, allocator))
	case ^Alternation:
		exprs := make([dynamic]Hir, allocator)
		for expr in translator_i_pop_expr(self) {
			translator_i_drop_sentinel(self)
			append(&exprs, expr)
		}
		slice.reverse(exprs[:])
		translator_i_push(self, hir_alternation(exprs, allocator))
	}
	return nil
}

// impl(Visitor)
@(private)
translator_i_visit_alternation_in :: proc(self: ^Translator_I) -> Hir_Error {
	translator_i_push(self, Hir_Frame_Alternation_Branch{})
	return nil
}

// impl(Visitor)
@(private)
translator_i_visit_concat_in :: proc(self: ^Translator_I) -> Hir_Error {
	return nil
}

// impl(Visitor)
@(private)
translator_i_visit_class_set_item_pre :: proc(self: ^Translator_I, ast_: ^Class_Set_Item) -> Hir_Error {
	switch _ in ast_^ {
	case ^Class_Bracketed:
		translator_i_push_empty_class(self)
	// We needn't handle the Union case here since the visitor will
	// do it for us.
	case Ast_Span, Ast_Literal, Class_Set_Range, Class_Ascii, Ast_Class_Unicode, Class_Perl, Class_Set_Union:
	}
	return nil
}

// impl(Visitor)
@(private)
translator_i_visit_class_set_item_post :: proc(self: ^Translator_I, ast_: ^Class_Set_Item) -> Hir_Error {
	unicode := flags_unicode(self.trans.flags)
	switch &x in ast_^ {
	case Ast_Span:
	case Ast_Literal:
		if unicode {
			cls := translator_i_pop_class_unicode(self)
			hir_class_unicode_push(&cls, {x.c, x.c})
			translator_i_push(self, cls)
		} else {
			b := translator_i_class_literal_byte(self, &x) or_return
			cls := translator_i_pop_class_bytes(self)
			class_bytes_push(&cls, {b, b})
			translator_i_push(self, cls)
		}
	case Class_Set_Range:
		if unicode {
			cls := translator_i_pop_class_unicode(self)
			hir_class_unicode_push(&cls, class_unicode_range_make(x.start.c, x.end.c))
			translator_i_push(self, cls)
		} else {
			start := translator_i_class_literal_byte(self, &x.start) or_return
			end := translator_i_class_literal_byte(self, &x.end) or_return
			cls := translator_i_pop_class_bytes(self)
			class_bytes_push(&cls, class_bytes_range_make(start, end))
			translator_i_push(self, cls)
		}
	case Class_Ascii:
		if unicode {
			cls := translator_i_hir_ascii_unicode_class(self, &x) or_return
			translator_i_union_class_unicode(self, &cls)
		} else {
			cls := translator_i_hir_ascii_byte_class(self, &x) or_return
			translator_i_union_class_bytes(self, &cls)
		}
	case Ast_Class_Unicode:
		cls := translator_i_hir_unicode_class(self, &x) or_return
		translator_i_union_class_unicode(self, &cls)
	case Class_Perl:
		if unicode {
			cls := translator_i_hir_perl_unicode_class(self, &x) or_return
			translator_i_union_class_unicode(self, &cls)
		} else {
			cls := translator_i_hir_perl_byte_class(self, &x) or_return
			translator_i_union_class_bytes(self, &cls)
		}
	case ^Class_Bracketed:
		if unicode {
			cls := translator_i_pop_class_unicode(self)
			if err := translator_i_unicode_fold_and_negate(self, x.span, x.negated, &cls); err != nil {
				hir_class_unicode_destroy(&cls)
				return err
			}
			translator_i_union_class_unicode(self, &cls)
		} else {
			cls := translator_i_pop_class_bytes(self)
			if err := translator_i_bytes_fold_and_negate(self, x.span, x.negated, &cls); err != nil {
				class_bytes_destroy(&cls)
				return err
			}
			translator_i_union_class_bytes(self, &cls)
		}
	// This is handled automatically by the visitor.
	case Class_Set_Union:
	}
	return nil
}

// impl(Visitor)
@(private)
translator_i_visit_class_set_binary_op_pre :: proc(self: ^Translator_I, _op: ^Class_Set_Binary_Op) -> Hir_Error {
	translator_i_push_empty_class(self)
	return nil
}

// impl(Visitor)
@(private)
translator_i_visit_class_set_binary_op_in :: proc(self: ^Translator_I, _op: ^Class_Set_Binary_Op) -> Hir_Error {
	translator_i_push_empty_class(self)
	return nil
}

// impl(Visitor)
@(private)
translator_i_visit_class_set_binary_op_post :: proc(self: ^Translator_I, op: ^Class_Set_Binary_Op) -> Hir_Error {
	if flags_unicode(self.trans.flags) {
		rhs := translator_i_pop_class_unicode(self)
		defer hir_class_unicode_destroy(&rhs)
		lhs := translator_i_pop_class_unicode(self)
		if flags_case_insensitive(self.trans.flags) {
			err: Hir_Error
			if hir_class_unicode_try_case_fold_simple(&rhs) != .None {
				err = translator_i_error(self, class_set_span(op.rhs)^, .Unicode_Case_Unavailable)
			} else if hir_class_unicode_try_case_fold_simple(&lhs) != .None {
				err = translator_i_error(self, class_set_span(op.lhs)^, .Unicode_Case_Unavailable)
			}
			if err != nil {
				hir_class_unicode_destroy(&lhs)
				return err
			}
		}
		switch op.kind {
		case .Intersection:
			hir_class_unicode_intersect(&lhs, &rhs)
		case .Difference:
			hir_class_unicode_difference(&lhs, &rhs)
		case .Symmetric_Difference:
			hir_class_unicode_symmetric_difference(&lhs, &rhs)
		}
		translator_i_union_class_unicode(self, &lhs)
	} else {
		rhs := translator_i_pop_class_bytes(self)
		defer class_bytes_destroy(&rhs)
		lhs := translator_i_pop_class_bytes(self)
		if flags_case_insensitive(self.trans.flags) {
			class_bytes_case_fold_simple(&rhs)
			class_bytes_case_fold_simple(&lhs)
		}
		switch op.kind {
		case .Intersection:
			class_bytes_intersect(&lhs, &rhs)
		case .Difference:
			class_bytes_difference(&lhs, &rhs)
		case .Symmetric_Difference:
			class_bytes_symmetric_difference(&lhs, &rhs)
		}
		translator_i_union_class_bytes(self, &lhs)
	}
	return nil
}

// The visitor of a single translation: a translator, and the original pattern
// string, which is not tied to the internal state of a translator.
@(private)
Translator_I :: struct {
	trans:   ^Translator, // Borrowed: valid until the translation returns.
	pattern: string, // Borrowed: valid until the translation returns.
}

// Push the given frame on to the call stack.
//
// Takes ownership of `frame`.
@(private = "file")
translator_i_push :: proc(self: ^Translator_I, frame: Hir_Frame) {
	append(&self.trans.stack, frame)
}

// Push an empty class of the kind that the active flags ask for.
@(private = "file")
translator_i_push_empty_class :: proc(self: ^Translator_I) {
	if flags_unicode(self.trans.flags) {
		translator_i_push(self, hir_class_unicode_empty(self.trans.allocator))
	} else {
		translator_i_push(self, class_bytes_empty(self.trans.allocator))
	}
}

// Push the encoded bytes of a literal on to the call stack.
//
// If the top-most element of the stack is a literal, then they are appended to
// the end of that literal. Otherwise, a new literal containing just these bytes
// is pushed to the top of the stack.
@(private = "file")
translator_i_push_literal :: proc(self: ^Translator_I, encoded: []u8) {
	stack := &self.trans.stack
	if len(stack) > 0 {
		if literal, ok := &stack[len(stack) - 1].([dynamic]u8); ok {
			append(literal, ..encoded)
			return
		}
	}
	literal := make([dynamic]u8, 0, len(encoded), self.trans.allocator)
	append(&literal, ..encoded)
	append(stack, literal)
}

// Pop the top of the call stack; `Hir_Frame_Repetition` if it is empty, which
// the visit order rules out.
@(private = "file")
translator_i_pop :: proc(self: ^Translator_I) -> Hir_Frame {
	return pop_safe(&self.trans.stack) or_else Hir_Frame_Repetition{}
}

// Pops the empty frame that a visit pushed as a marker.
@(private = "file")
translator_i_drop_sentinel :: proc(self: ^Translator_I) {
	frame := translator_i_pop(self)
	hir_frame_destroy(&frame, self.trans.allocator)
}

// Pops the class that a visit pushed; an empty class if another frame is on
// top, which goes too.
@(private = "file")
translator_i_pop_class_unicode :: proc(self: ^Translator_I) -> Hir_Class_Unicode {
	frame := translator_i_pop(self)
	if cls, ok := frame.(Hir_Class_Unicode); ok {
		return cls
	}
	hir_frame_destroy(&frame, self.trans.allocator)
	return hir_class_unicode_empty(self.trans.allocator)
}

// Like `translator_i_pop_class_unicode`, for a byte class.
@(private = "file")
translator_i_pop_class_bytes :: proc(self: ^Translator_I) -> Class_Bytes {
	frame := translator_i_pop(self)
	if cls, ok := frame.(Class_Bytes); ok {
		return cls
	}
	hir_frame_destroy(&frame, self.trans.allocator)
	return class_bytes_empty(self.trans.allocator)
}

// Adds `cls` to the class on top of the stack. Takes ownership of `cls`.
@(private = "file")
translator_i_union_class_unicode :: proc(self: ^Translator_I, cls: ^Hir_Class_Unicode) {
	top := translator_i_pop_class_unicode(self)
	hir_class_unicode_union(&top, cls)
	hir_class_unicode_destroy(cls)
	translator_i_push(self, top)
}

// Like `translator_i_union_class_unicode`, for a byte class.
@(private = "file")
translator_i_union_class_bytes :: proc(self: ^Translator_I, cls: ^Class_Bytes) {
	top := translator_i_pop_class_bytes(self)
	class_bytes_union(&top, cls)
	class_bytes_destroy(cls)
	translator_i_push(self, top)
}

// Pops a group's frame and returns the flags that were active when the group
// was entered; the active ones if another frame is on top, which goes too.
@(private = "file")
translator_i_pop_group :: proc(self: ^Translator_I) -> Flags {
	frame := translator_i_pop(self)
	if group, ok := frame.(Hir_Frame_Group); ok {
		return group.old_flags
	}
	hir_frame_destroy(&frame, self.trans.allocator)
	return self.trans.flags
}

// Pop an HIR expression from the top of the stack. `ok` is false if there is
// none: the other frame that is on top instead is dropped.
@(private = "file")
translator_i_pop_expr :: proc(self: ^Translator_I) -> (expr: Hir, ok: bool) {
	frame := translator_i_pop(self)
	#partial switch f in frame {
	case Hir:
		return f, true
	case [dynamic]u8:
		return hir_literal(f[:], self.trans.allocator), true
	}
	hir_frame_destroy(&frame, self.trans.allocator)
	return
}

// Create a new error with the given span and error type.
//
// The error and its copy of the pattern live in temp memory.
@(private = "file")
translator_i_error :: proc(self: ^Translator_I, span: Ast_Span, kind: Hir_Error_Kind) -> Hir_Error {
	data := Hir_Error_Data {
		kind    = kind,
		pattern = strings.clone(self.pattern, context.temp_allocator),
		span    = span,
	}
	return Hir_Error(new_clone(data, context.temp_allocator))
}

// Set the flags of this translator from the flags set in the given AST; those
// that it doesn't set stay as they are.
@(private = "file")
translator_i_set_flags :: proc(self: ^Translator_I, ast_flags: ^Ast_Flags) {
	flags := flags_from_ast(ast_flags)
	flags_merge(&flags, self.trans.flags)
	self.trans.flags = flags
}

// Convert an Ast literal to its scalar representation.
//
// When Unicode mode is enabled, then this always succeeds and returns a
// `rune` (Unicode scalar value).
//
// When Unicode mode is disabled, then a `rune` will still be returned
// whenever possible. A byte is returned only when invalid UTF-8 is
// allowed and when the byte is not ASCII. Otherwise, a non-ASCII byte
// will result in an error when invalid UTF-8 is not allowed.
@(private = "file")
translator_i_ast_literal_to_scalar :: proc(
	self: ^Translator_I,
	lit: ^Ast_Literal,
) -> (
	scalar: Either(rune, u8),
	err: Hir_Error,
) {
	if flags_unicode(self.trans.flags) {
		return lit.c, nil
	}
	byte_, ok := ast_literal_byte(lit)
	if !ok {
		return lit.c, nil
	}
	if byte_ <= 0x7F {
		return rune(byte_), nil
	}
	if self.trans.utf8 {
		return {}, translator_i_error(self, lit.span, .Invalid_Utf8)
	}
	return byte_, nil
}

// The class of the simple case folds of `c_`. `ok` is false if case insensitive
// matching is off or folding changes nothing. The `Hir` comes from the
// translator's allocator.
@(private = "file")
translator_i_case_fold_char :: proc(
	self: ^Translator_I,
	span: Ast_Span,
	c_: rune,
) -> (
	expr: Hir,
	ok: bool,
	err: Hir_Error,
) {
	allocator := self.trans.allocator
	if !flags_case_insensitive(self.trans.flags) {
		return
	}
	if flags_unicode(self.trans.flags) {
		// If case folding won't do anything, then don't bother trying.
		folder, fold_err := simple_case_folder_make()
		if fold_err != .None {
			return {}, false, translator_i_error(self, span, .Unicode_Case_Unavailable)
		}
		if !simple_case_folder_overlaps(&folder, c_, c_) {
			return
		}
		cls := hir_class_unicode_make({{c_, c_}}, allocator)
		if hir_class_unicode_try_case_fold_simple(&cls) != .None {
			hir_class_unicode_destroy(&cls)
			return {}, false, translator_i_error(self, span, .Unicode_Case_Unavailable)
		}
		return hir_class(cls, allocator), true, nil
	}
	// If case folding won't do anything, then don't bother trying.
	switch c_ {
	case 'A' ..= 'Z', 'a' ..= 'z':
		cls := class_bytes_make({{u8(c_), u8(c_)}}, allocator)
		class_bytes_case_fold_simple(&cls)
		return hir_class(cls, allocator), true, nil
	}
	return
}

@(private = "file")
translator_i_hir_dot :: proc(self: ^Translator_I, span: Ast_Span) -> (hir: Hir, err: Hir_Error) {
	flags, line_terminator := self.trans.flags, self.trans.line_terminator
	unicode := flags_unicode(flags)
	if self.trans.utf8 && (!unicode || line_terminator > 0x7F) {
		return {}, translator_i_error(self, span, .Invalid_Utf8)
	}
	dot: Dot
	switch {
	case flags_dot_matches_new_line(flags):
		dot = Dot(Dot_Any_Char{}) if unicode else Dot_Any_Byte{}
	case flags_crlf(flags):
		dot = Dot(Dot_Any_Char_Except_CRLF{}) if unicode else Dot_Any_Byte_Except_CRLF{}
	case !unicode:
		dot = line_terminator
	case line_terminator > 0x7F:
		return {}, translator_i_error(self, span, .Invalid_Line_Terminator)
	case:
		dot = rune(line_terminator)
	}
	return hir_dot(dot, self.trans.allocator), nil
}

@(private = "file")
assertion_look :: proc(kind: Assertion_Kind, flags: Flags) -> Look {
	unicode := flags_unicode(flags)
	switch kind {
	case .Start_Line:
		if !flags_multi_line(flags) {
			return .Start
		}
		return .Start_CRLF if flags_crlf(flags) else .Start_LF
	case .End_Line:
		if !flags_multi_line(flags) {
			return .End
		}
		return .End_CRLF if flags_crlf(flags) else .End_LF
	case .Start_Text:
		return .Start
	case .End_Text:
		return .End
	case .Word_Boundary:
		return .Word_Unicode if unicode else .Word_Ascii
	case .Not_Word_Boundary:
		return .Word_Unicode_Negate if unicode else .Word_Ascii_Negate
	case .Word_Boundary_Start, .Word_Boundary_Start_Angle:
		return .Word_Start_Unicode if unicode else .Word_Start_Ascii
	case .Word_Boundary_End, .Word_Boundary_End_Angle:
		return .Word_End_Unicode if unicode else .Word_End_Ascii
	case .Word_Boundary_Start_Half:
		return .Word_Start_Half_Unicode if unicode else .Word_Start_Half_Ascii
	case .Word_Boundary_End_Half:
		return .Word_End_Half_Unicode if unicode else .Word_End_Half_Ascii
	}
	return {}
}

// Takes ownership of `expr`.
@(private = "file")
translator_i_hir_capture :: proc(self: ^Translator_I, group: ^Group, expr: Hir) -> Hir {
	allocator := self.trans.allocator
	capture: Capture
	switch k in group.kind {
	case u32:
		capture.index = k
	case Group_Kind_Capture_Name:
		capture.index, capture.name = k.name.index, strings.clone(k.name.name, allocator)
	// The HIR doesn't need to use non-capturing groups, since the way
	// in which the data type is defined handles this automatically.
	case Ast_Flags:
		return expr
	}
	capture.sub = new_clone(expr, allocator)
	return hir_capture(capture, allocator)
}

// Takes ownership of `expr`.
@(private = "file")
translator_i_hir_repetition :: proc(self: ^Translator_I, rep: ^Ast_Repetition, expr: Hir) -> Hir {
	allocator := self.trans.allocator
	out := Hir_Repetition {
		greedy = rep.greedy != flags_swap_greed(self.trans.flags),
		sub    = new_clone(expr, allocator),
	}
	switch k in rep.op.kind {
	case Repetition_Kind_Zero_Or_One:
		out.min, out.max = 0, 1
	case Repetition_Kind_Zero_Or_More:
		out.min, out.max = 0, nil
	case Repetition_Kind_One_Or_More:
		out.min, out.max = 1, nil
	case Repetition_Range:
		switch r in k {
		case Repetition_Range_Exactly:
			out.min, out.max = u32(r), u32(r)
		case Repetition_Range_At_Least:
			out.min, out.max = u32(r), nil
		case Repetition_Range_Bounded:
			out.min, out.max = r.min, r.max
		}
	}
	return hir_repetition(out, allocator)
}

@(private = "file")
translator_i_hir_unicode_class :: proc(
	self: ^Translator_I,
	ast_class: ^Ast_Class_Unicode,
) -> (
	cls: Hir_Class_Unicode,
	err: Hir_Error,
) {
	allocator := self.trans.allocator
	if !flags_unicode(self.trans.flags) {
		return {}, translator_i_error(self, ast_class.span, .Unicode_Not_Allowed)
	}
	query: Class_Query
	switch k in ast_class.kind {
	case rune:
		query = k
	case string:
		query = k
	case Class_Unicode_Kind_Named_Value:
		query = Class_Query_By_Value{k.name, k.value}
	}
	unicode_err: Unicode_Error
	cls, unicode_err = class(query, allocator)
	translator_i_check_unicode(self, ast_class.span, unicode_err) or_return
	negated := ast_class_unicode_is_negated(ast_class)
	if err = translator_i_unicode_fold_and_negate(self, ast_class.span, negated, &cls); err != nil {
		hir_class_unicode_destroy(&cls)
	}
	return
}

@(private = "file")
translator_i_hir_ascii_unicode_class :: proc(
	self: ^Translator_I,
	ast_: ^Class_Ascii,
) -> (
	cls: Hir_Class_Unicode,
	err: Hir_Error,
) {
	pairs := ascii_class_ranges[ast_.kind]
	ranges := make([]Class_Unicode_Range, len(pairs), context.temp_allocator)
	for r, i in pairs {
		ranges[i] = {rune(r[0]), rune(r[1])}
	}
	cls = hir_class_unicode_make(ranges, self.trans.allocator)
	if err = translator_i_unicode_fold_and_negate(self, ast_.span, ast_.negated, &cls); err != nil {
		hir_class_unicode_destroy(&cls)
	}
	return
}

@(private = "file")
translator_i_hir_ascii_byte_class :: proc(
	self: ^Translator_I,
	ast_: ^Class_Ascii,
) -> (
	cls: Class_Bytes,
	err: Hir_Error,
) {
	cls = hir_ascii_class_bytes(ast_.kind, self.trans.allocator)
	if err = translator_i_bytes_fold_and_negate(self, ast_.span, ast_.negated, &cls); err != nil {
		class_bytes_destroy(&cls)
	}
	return
}

@(private = "file")
translator_i_hir_perl_unicode_class :: proc(
	self: ^Translator_I,
	ast_class: ^Class_Perl,
) -> (
	cls: Hir_Class_Unicode,
	err: Hir_Error,
) {
	allocator := self.trans.allocator
	// Only for Unicode mode, which every caller checks.
	unicode_err: Unicode_Error
	switch ast_class.kind {
	case .Digit:
		cls, unicode_err = perl_digit(allocator)
	case .Space:
		cls, unicode_err = perl_space(allocator)
	case .Word:
		cls, unicode_err = perl_word(allocator)
	}
	translator_i_check_unicode(self, ast_class.span, unicode_err) or_return
	// We needn't apply case folding here because the Perl Unicode classes
	// are already closed under Unicode simple case folding.
	if ast_class.negated {
		hir_class_unicode_negate(&cls)
	}
	return cls, nil
}

@(private = "file")
translator_i_hir_perl_byte_class :: proc(
	self: ^Translator_I,
	ast_class: ^Class_Perl,
) -> (
	cls: Class_Bytes,
	err: Hir_Error,
) {
	allocator := self.trans.allocator
	// Only for when Unicode mode is off, which every caller checks.
	switch ast_class.kind {
	case .Digit:
		cls = hir_ascii_class_bytes(.Digit, allocator)
	case .Space:
		cls = hir_ascii_class_bytes(.Space, allocator)
	case .Word:
		cls = hir_ascii_class_bytes(.Word, allocator)
	}
	// We needn't apply case folding here because the Perl ASCII classes
	// are already closed (under ASCII case folding).
	if ast_class.negated {
		class_bytes_negate(&cls)
	}
	// Negating a Perl byte class is likely to cause it to match invalid
	// UTF-8. That's only OK if the translator is configured to allow such
	// things.
	if self.trans.utf8 && !class_bytes_is_ascii(&cls) {
		class_bytes_destroy(&cls)
		return {}, translator_i_error(self, ast_class.span, .Invalid_Utf8)
	}
	return cls, nil
}

// Converts the given Unicode specific error to an HIR translation error; nil
// for `.None`.
//
// The span given should approximate the position at which an error would occur.
@(private = "file")
translator_i_check_unicode :: proc(self: ^Translator_I, span: Ast_Span, err: Unicode_Error) -> Hir_Error {
	switch err {
	case .None:
	case .Property_Not_Found:
		return translator_i_error(self, span, .Unicode_Property_Not_Found)
	case .Property_Value_Not_Found:
		return translator_i_error(self, span, .Unicode_Property_Value_Not_Found)
	case .Perl_Class_Not_Found:
		return translator_i_error(self, span, .Unicode_Perl_Class_Not_Found)
	}
	return nil
}

@(private = "file")
translator_i_unicode_fold_and_negate :: proc(
	self: ^Translator_I,
	span: Ast_Span,
	negated: bool,
	class: ^Hir_Class_Unicode,
) -> Hir_Error {
	// Note that we must apply case folding before negation!
	// Consider `(?i)[^x]`. If we applied negation first, then
	// the result would be the character class that matched any
	// Unicode scalar value.
	if flags_case_insensitive(self.trans.flags) && hir_class_unicode_try_case_fold_simple(class) != .None {
		return translator_i_error(self, span, .Unicode_Case_Unavailable)
	}
	if negated {
		hir_class_unicode_negate(class)
	}
	return nil
}

@(private = "file")
translator_i_bytes_fold_and_negate :: proc(
	self: ^Translator_I,
	span: Ast_Span,
	negated: bool,
	class: ^Class_Bytes,
) -> Hir_Error {
	// Note that we must apply case folding before negation!
	// Consider `(?i)[^x]`. If we applied negation first, then
	// the result would be the character class that matched any
	// Unicode scalar value.
	if flags_case_insensitive(self.trans.flags) {
		class_bytes_case_fold_simple(class)
	}
	if negated {
		class_bytes_negate(class)
	}
	if self.trans.utf8 && !class_bytes_is_ascii(class) {
		return translator_i_error(self, span, .Invalid_Utf8)
	}
	return nil
}

// Return a scalar byte value suitable for use as a literal in a byte
// character class.
@(private = "file")
translator_i_class_literal_byte :: proc(self: ^Translator_I, ast_: ^Ast_Literal) -> (byte_: u8, err: Hir_Error) {
	scalar := translator_i_ast_literal_to_scalar(self, ast_) or_return
	switch s in scalar {
	case u8:
		return s, nil
	case rune:
		if s <= 0x7F {
			return u8(s), nil
		}
		// We can't feasibly support Unicode in byte oriented classes.
		// Byte classes don't do Unicode case folding.
		return 0, translator_i_error(self, ast_.span, .Unicode_Not_Allowed)
	}
	return 0, nil
}

// A translator's representation of a regular expression's flags at any given
// moment in time.
//
// Each flag can be in one of three states: absent, present but disabled or
// present but enabled.
@(private = "file")
Flags :: struct {
	case_insensitive:     Maybe(bool),
	multi_line:           Maybe(bool),
	dot_matches_new_line: Maybe(bool),
	swap_greed:           Maybe(bool),
	unicode:              Maybe(bool),
	crlf:                 Maybe(bool),
	// Note that `ignore_whitespace` is omitted here because it is handled
	// entirely in the parser.
}

@(private = "file")
flags_from_ast :: proc(ast_: ^Ast_Flags) -> Flags {
	flags: Flags
	enable := true
	for item in ast_.items {
		switch k in item.kind {
		case Flags_Item_Kind_Negation:
			enable = false
		case Flag:
			switch k {
			case .Case_Insensitive:
				flags.case_insensitive = enable
			case .Multi_Line:
				flags.multi_line = enable
			case .Dot_Matches_New_Line:
				flags.dot_matches_new_line = enable
			case .Swap_Greed:
				flags.swap_greed = enable
			case .Unicode:
				flags.unicode = enable
			case .CRLF:
				flags.crlf = enable
			case .Ignore_Whitespace:
			}
		}
	}
	return flags
}

@(private = "file")
flags_merge :: proc(self: ^Flags, previous: Flags) {
	if self.case_insensitive == nil {
		self.case_insensitive = previous.case_insensitive
	}
	if self.multi_line == nil {
		self.multi_line = previous.multi_line
	}
	if self.dot_matches_new_line == nil {
		self.dot_matches_new_line = previous.dot_matches_new_line
	}
	if self.swap_greed == nil {
		self.swap_greed = previous.swap_greed
	}
	if self.unicode == nil {
		self.unicode = previous.unicode
	}
	if self.crlf == nil {
		self.crlf = previous.crlf
	}
}

@(private = "file")
flags_case_insensitive :: proc(self: Flags) -> bool {
	return self.case_insensitive.? or_else false
}

@(private = "file")
flags_multi_line :: proc(self: Flags) -> bool {
	return self.multi_line.? or_else false
}

@(private = "file")
flags_dot_matches_new_line :: proc(self: Flags) -> bool {
	return self.dot_matches_new_line.? or_else false
}

@(private = "file")
flags_swap_greed :: proc(self: Flags) -> bool {
	return self.swap_greed.? or_else false
}

@(private = "file")
flags_unicode :: proc(self: Flags) -> bool {
	return self.unicode.? or_else true
}

@(private = "file")
flags_crlf :: proc(self: Flags) -> bool {
	return self.crlf.? or_else false
}

// Returns memory from `allocator`; free with `class_bytes_destroy`.
@(private = "file")
hir_ascii_class_bytes :: proc(kind: Class_Ascii_Kind, allocator := context.allocator) -> Class_Bytes {
	pairs := ascii_class_ranges[kind]
	ranges := make([]Class_Bytes_Range, len(pairs), context.temp_allocator)
	for r, i in pairs {
		ranges[i] = {r[0], r[1]}
	}
	return class_bytes_make(ranges, allocator)
}

// The ranges of each class.
@(private = "file", rodata)
ascii_class_ranges := [Class_Ascii_Kind][][2]u8 {
	.Alnum  = {{'0', '9'}, {'A', 'Z'}, {'a', 'z'}},
	.Alpha  = {{'A', 'Z'}, {'a', 'z'}},
	.Ascii  = {{0x00, 0x7F}},
	.Blank  = {{'\t', '\t'}, {' ', ' '}},
	.Cntrl  = {{0x00, 0x1F}, {0x7F, 0x7F}},
	.Digit  = {{'0', '9'}},
	.Graph  = {{'!', '~'}},
	.Lower  = {{'a', 'z'}},
	.Print  = {{' ', '~'}},
	.Punct  = {{'!', '/'}, {':', '@'}, {'[', '`'}, {'{', '~'}},
	.Space  = {{'\t', '\t'}, {'\n', '\n'}, {0x0B, 0x0B}, {0x0C, 0x0C}, {'\r', '\r'}, {' ', ' '}},
	.Upper  = {{'A', 'Z'}},
	.Word   = {{'0', '9'}, {'A', 'Z'}, {'_', '_'}, {'a', 'z'}},
	.Xdigit = {{'0', '9'}, {'A', 'F'}, {'a', 'f'}},
}
