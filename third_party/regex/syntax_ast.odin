package mln_third_party_regex

// The syntax tree of a regular expression: the parser builds it and the
// translator turns it into a `Hir`. A tree is built from one allocator (the
// parser's), which every `_destroy` here takes. The `_destroy` procs of `Ast`
// and `Class_Set` free a tree of any depth in constant stack space.

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "mln:support"

// An error that occurred while parsing a regular expression into an abstract
// syntax tree.
//
// Note that not all ASTs represents a valid regular expression. For example, an
// AST is constructed without error for `\p{Quux}`, but `Quux` is not a valid
// Unicode property name. That particular error is reported when translating an
// AST to the `Hir`.
//
// nil is no error. The data lives in temp memory; keepers clone.
@(private)
Ast_Error :: distinct ^Ast_Error_Data

// The data of an `Ast_Error`.
@(private)
Ast_Error_Data :: struct {
	// The kind of error.
	kind:    Ast_Error_Kind,
	// The original pattern that the parser generated the error from. Every
	// span in an error is a valid range into this string.
	pattern: string, // Borrowed: valid until the error's temp memory is freed.
	// The span of this error.
	span:    Ast_Span,
}

// Return an auxiliary span. This span exists only for some errors that
// benefit from being able to point to two locations in the original
// regular expression. For example, "duplicate" errors will have the
// main error position set to the duplicate occurrence while its
// auxiliary span will be set to the initial occurrence.
//
// nil is no span.
@(private)
ast_error_auxiliary_span :: proc(self: Ast_Error) -> ^Ast_Span {
	#partial switch &k in self.kind {
	case Ast_Error_Kind_Flag_Duplicate:
		return &k.original
	case Ast_Error_Kind_Flag_Repeated_Negation:
		return &k.original
	case Ast_Error_Kind_Group_Name_Duplicate:
		return &k.original
	}
	return nil
}

// The type of an error that occurred while building an AST.
@(private)
Ast_Error_Kind :: union #no_nil {
	// The capturing group limit was exceeded.
	//
	// Note that this represents a limit on the total number of capturing
	// groups in a regex and not necessarily the number of nested capturing
	// groups. That is, the nest limit can be low and it is still possible for
	// this error to occur.
	Ast_Error_Kind_Capture_Limit_Exceeded,
	// An invalid escape sequence was found in a character class set.
	Ast_Error_Kind_Class_Escape_Invalid,
	// An invalid character class range was found. An invalid range is any
	// range where the start is greater than the end.
	Ast_Error_Kind_Class_Range_Invalid,
	// An invalid range boundary was found in a character class. Range
	// boundaries must be a single literal codepoint, but this error indicates
	// that something else was found, such as a nested class.
	Ast_Error_Kind_Class_Range_Literal,
	// An opening `[` was found with no corresponding closing `]`.
	Ast_Error_Kind_Class_Unclosed,
	// The parser reports this as
	// `Ast_Error_Kind_Repetition_Count_Decimal_Empty`, since a decimal number
	// can only appear as a repetition quantifier.
	Ast_Error_Kind_Decimal_Empty,
	// An invalid decimal number was given where one was expected.
	Ast_Error_Kind_Decimal_Invalid,
	// A bracketed hex literal was empty.
	Ast_Error_Kind_Escape_Hex_Empty,
	// A bracketed hex literal did not correspond to a Unicode scalar value.
	Ast_Error_Kind_Escape_Hex_Invalid,
	// An invalid hexadecimal digit was found.
	Ast_Error_Kind_Escape_Hex_Invalid_Digit,
	// EOF was found before an escape sequence was completed.
	Ast_Error_Kind_Escape_Unexpected_Eof,
	// An unrecognized escape sequence.
	Ast_Error_Kind_Escape_Unrecognized,
	// A dangling negation was used when setting flags, e.g., `i-`.
	Ast_Error_Kind_Flag_Dangling_Negation,
	// A flag was used twice, e.g., `i-i`.
	Ast_Error_Kind_Flag_Duplicate,
	// The negation operator was used twice, e.g., `-i-s`.
	Ast_Error_Kind_Flag_Repeated_Negation,
	// Expected a flag but got EOF, e.g., `(?`.
	Ast_Error_Kind_Flag_Unexpected_Eof,
	// Unrecognized flag, e.g., `a`.
	Ast_Error_Kind_Flag_Unrecognized,
	// A duplicate capture name was found.
	Ast_Error_Kind_Group_Name_Duplicate,
	// A capture group name is empty, e.g., `(?P<>abc)`.
	Ast_Error_Kind_Group_Name_Empty,
	// An invalid character was seen for a capture group name. This includes
	// errors where the first character is a digit (even though subsequent
	// characters are allowed to be digits).
	Ast_Error_Kind_Group_Name_Invalid,
	// A closing `>` could not be found for a capture group name.
	Ast_Error_Kind_Group_Name_Unexpected_Eof,
	// An unclosed group, e.g., `(ab`.
	//
	// The span of this error corresponds to the unclosed parenthesis.
	Ast_Error_Kind_Group_Unclosed,
	// An unopened group, e.g., `ab)`.
	Ast_Error_Kind_Group_Unopened,
	// The nest limit, which was exceeded.
	u32,
	// The range provided in a counted repetition operator is invalid. The
	// range is invalid if the start is greater than the end.
	Ast_Error_Kind_Repetition_Count_Invalid,
	// An opening `{` was not followed by a valid decimal value.
	// For example, `x{}` or `x{]}` would fail.
	Ast_Error_Kind_Repetition_Count_Decimal_Empty,
	// An opening `{` was found with no corresponding closing `}`.
	Ast_Error_Kind_Repetition_Count_Unclosed,
	// A repetition operator was applied to a missing sub-expression. This
	// occurs, for example, in the regex consisting of just a `*` or even
	// `(?i)*`. It is, however, possible to create a repetition operating on
	// an empty sub-expression. For example, `()*` is still considered valid.
	Ast_Error_Kind_Repetition_Missing,
	// The special word boundary syntax, `\b{something}`, was used, but
	// either EOF without `}` was seen, or an invalid character in the
	// braces was seen.
	Ast_Error_Kind_Special_Word_Boundary_Unclosed,
	// The special word boundary syntax, `\b{something}`, was used, but
	// `something` was not recognized as a valid word boundary kind.
	Ast_Error_Kind_Special_Word_Boundary_Unrecognized,
	// The syntax `\b{` was observed, but afterwards the end of the pattern
	// was observed without being able to tell whether it was meant to be a
	// bounded repetition on the `\b` or the beginning of a special word
	// boundary assertion.
	Ast_Error_Kind_Special_Word_Or_Repetition_Unexpected_Eof,
	// The Unicode class is not valid. This typically occurs when a `\p` is
	// followed by something other than a `{`.
	Ast_Error_Kind_Unicode_Class_Invalid,
	// When octal support is disabled, this error is produced when an octal
	// escape is used. The octal escape is assumed to be an invocation of
	// a backreference, which is the common case.
	Ast_Error_Kind_Unsupported_Backreference,
	// When syntax similar to PCRE's look-around is used, this error is
	// returned. Some example syntaxes that are rejected include, but are
	// not necessarily limited to, `(?=re)`, `(?!re)`, `(?<=re)` and
	// `(?<!re)`. Note that all of these syntaxes are otherwise invalid; this
	// error is used to improve the user experience.
	Ast_Error_Kind_Unsupported_Look_Around,
}
@(private)
Ast_Error_Kind_Capture_Limit_Exceeded :: struct {}
@(private)
Ast_Error_Kind_Class_Escape_Invalid :: struct {}
@(private)
Ast_Error_Kind_Class_Range_Invalid :: struct {}
@(private)
Ast_Error_Kind_Class_Range_Literal :: struct {}
@(private)
Ast_Error_Kind_Class_Unclosed :: struct {}
@(private)
Ast_Error_Kind_Decimal_Empty :: struct {}
@(private)
Ast_Error_Kind_Decimal_Invalid :: struct {}
@(private)
Ast_Error_Kind_Escape_Hex_Empty :: struct {}
@(private)
Ast_Error_Kind_Escape_Hex_Invalid :: struct {}
@(private)
Ast_Error_Kind_Escape_Hex_Invalid_Digit :: struct {}
@(private)
Ast_Error_Kind_Escape_Unexpected_Eof :: struct {}
@(private)
Ast_Error_Kind_Escape_Unrecognized :: struct {}
@(private)
Ast_Error_Kind_Flag_Dangling_Negation :: struct {}
@(private)
Ast_Error_Kind_Flag_Duplicate :: struct {
	// The position of the original flag. The error position
	// points to the duplicate flag.
	original: Ast_Span,
}
@(private)
Ast_Error_Kind_Flag_Repeated_Negation :: struct {
	// The position of the original negation operator. The error position
	// points to the duplicate negation operator.
	original: Ast_Span,
}
@(private)
Ast_Error_Kind_Flag_Unexpected_Eof :: struct {}
@(private)
Ast_Error_Kind_Flag_Unrecognized :: struct {}
@(private)
Ast_Error_Kind_Group_Name_Duplicate :: struct {
	// The position of the initial occurrence of the capture name. The
	// error position itself points to the duplicate occurrence.
	original: Ast_Span,
}
@(private)
Ast_Error_Kind_Group_Name_Empty :: struct {}
@(private)
Ast_Error_Kind_Group_Name_Invalid :: struct {}
@(private)
Ast_Error_Kind_Group_Name_Unexpected_Eof :: struct {}
@(private)
Ast_Error_Kind_Group_Unclosed :: struct {}
@(private)
Ast_Error_Kind_Group_Unopened :: struct {}
@(private)
Ast_Error_Kind_Repetition_Count_Invalid :: struct {}
@(private)
Ast_Error_Kind_Repetition_Count_Decimal_Empty :: struct {}
@(private)
Ast_Error_Kind_Repetition_Count_Unclosed :: struct {}
@(private)
Ast_Error_Kind_Repetition_Missing :: struct {}
@(private)
Ast_Error_Kind_Special_Word_Boundary_Unclosed :: struct {}
@(private)
Ast_Error_Kind_Special_Word_Boundary_Unrecognized :: struct {}
@(private)
Ast_Error_Kind_Special_Word_Or_Repetition_Unexpected_Eof :: struct {}
@(private)
Ast_Error_Kind_Unicode_Class_Invalid :: struct {}
@(private)
Ast_Error_Kind_Unsupported_Backreference :: struct {}
@(private)
Ast_Error_Kind_Unsupported_Look_Around :: struct {}

// Writes the kind's message.
@(private)
ast_error_kind_format :: proc(b: ^strings.Builder, self: ^Ast_Error_Kind) {
	switch k in self^ {
	case Ast_Error_Kind_Capture_Limit_Exceeded:
		fmt.sbprintf(b, "exceeded the maximum number of capturing groups (%d)", max(u32))
	case Ast_Error_Kind_Class_Escape_Invalid:
		strings.write_string(b, "invalid escape sequence found in character class")
	case Ast_Error_Kind_Class_Range_Invalid:
		strings.write_string(b, "invalid character class range, the start must be <= the end")
	case Ast_Error_Kind_Class_Range_Literal:
		strings.write_string(b, "invalid range boundary, must be a literal")
	case Ast_Error_Kind_Class_Unclosed:
		strings.write_string(b, "unclosed character class")
	case Ast_Error_Kind_Decimal_Empty:
		strings.write_string(b, "decimal literal empty")
	case Ast_Error_Kind_Decimal_Invalid:
		strings.write_string(b, "decimal literal invalid")
	case Ast_Error_Kind_Escape_Hex_Empty:
		strings.write_string(b, "hexadecimal literal empty")
	case Ast_Error_Kind_Escape_Hex_Invalid:
		strings.write_string(b, "hexadecimal literal is not a Unicode scalar value")
	case Ast_Error_Kind_Escape_Hex_Invalid_Digit:
		strings.write_string(b, "invalid hexadecimal digit")
	case Ast_Error_Kind_Escape_Unexpected_Eof:
		strings.write_string(b, "incomplete escape sequence, reached end of pattern prematurely")
	case Ast_Error_Kind_Escape_Unrecognized:
		strings.write_string(b, "unrecognized escape sequence")
	case Ast_Error_Kind_Flag_Dangling_Negation:
		strings.write_string(b, "dangling flag negation operator")
	case Ast_Error_Kind_Flag_Duplicate:
		strings.write_string(b, "duplicate flag")
	case Ast_Error_Kind_Flag_Repeated_Negation:
		strings.write_string(b, "flag negation operator repeated")
	case Ast_Error_Kind_Flag_Unexpected_Eof:
		strings.write_string(b, "expected flag but got end of regex")
	case Ast_Error_Kind_Flag_Unrecognized:
		strings.write_string(b, "unrecognized flag")
	case Ast_Error_Kind_Group_Name_Duplicate:
		strings.write_string(b, "duplicate capture group name")
	case Ast_Error_Kind_Group_Name_Empty:
		strings.write_string(b, "empty capture group name")
	case Ast_Error_Kind_Group_Name_Invalid:
		strings.write_string(b, "invalid capture group character")
	case Ast_Error_Kind_Group_Name_Unexpected_Eof:
		strings.write_string(b, "unclosed capture group name")
	case Ast_Error_Kind_Group_Unclosed:
		strings.write_string(b, "unclosed group")
	case Ast_Error_Kind_Group_Unopened:
		strings.write_string(b, "unopened group")
	case u32:
		fmt.sbprintf(b, "exceed the maximum number of nested parentheses/brackets (%d)", k)
	case Ast_Error_Kind_Repetition_Count_Invalid:
		strings.write_string(b, "invalid repetition count range, the start must be <= the end")
	case Ast_Error_Kind_Repetition_Count_Decimal_Empty:
		strings.write_string(b, "repetition quantifier expects a valid decimal")
	case Ast_Error_Kind_Repetition_Count_Unclosed:
		strings.write_string(b, "unclosed counted repetition")
	case Ast_Error_Kind_Repetition_Missing:
		strings.write_string(b, "repetition operator missing expression")
	case Ast_Error_Kind_Special_Word_Boundary_Unclosed:
		strings.write_string(b, "special word boundary assertion is either unclosed or contains an invalid character")
	case Ast_Error_Kind_Special_Word_Boundary_Unrecognized:
		strings.write_string(
			b,
			"unrecognized special word boundary assertion, valid choices are: start, end, start-half or end-half",
		)
	case Ast_Error_Kind_Special_Word_Or_Repetition_Unexpected_Eof:
		strings.write_string(
			b,
			"found either the beginning of a special word boundary or a bounded repetition on a \\b with an opening brace, but no closing brace",
		)
	case Ast_Error_Kind_Unicode_Class_Invalid:
		strings.write_string(b, "invalid Unicode character class")
	case Ast_Error_Kind_Unsupported_Backreference:
		strings.write_string(b, "backreferences are not supported")
	case Ast_Error_Kind_Unsupported_Look_Around:
		strings.write_string(b, "look-around, including look-ahead and look-behind, is not supported")
	}
}

// Span represents the position information of a single AST item.
//
// All span positions are absolute byte offsets that can be used on the
// original regular expression that was parsed.
@(private)
Ast_Span :: struct {
	// The start byte offset.
	start: Position,
	// The end byte offset.
	end:   Position,
}

// Orders by start, then by end (each by `position_cmp`).
@(private)
ast_span_cmp :: proc(a, b: Ast_Span) -> slice.Ordering {
	if o := position_cmp(a.start, b.start); o != .Equal {
		return o
	}
	return position_cmp(a.end, b.end)
}

// A single position in a regular expression.
//
// A position encodes one half of a span, and include the byte offset, line
// number and column number.
@(private)
Position :: struct {
	// The absolute offset of this position, starting at `0` from the
	// beginning of the regular expression pattern string.
	offset: int,
	// The line number, starting at `1`.
	line:   int,
	// The approximate column number, starting at `1`.
	column: int,
}

// Orders by offset, then by line, then by column.
@(private)
position_cmp :: proc(a, b: Position) -> slice.Ordering {
	if o := slice.cmp(a.offset, b.offset); o != .Equal {
		return o
	}
	if o := slice.cmp(a.line, b.line); o != .Equal {
		return o
	}
	return slice.cmp(a.column, b.column)
}

// Create a new span using the given position as the start and end.
@(private)
ast_span_splat :: proc(pos: Position) -> Ast_Span {
	return {pos, pos}
}

// Create a new span by replacing the starting the position with the one
// given.
@(private)
ast_span_with_start :: proc(self: Ast_Span, pos: Position) -> Ast_Span {
	return {pos, self.end}
}

// Create a new span by replacing the ending the position with the one
// given.
@(private)
ast_span_with_end :: proc(self: Ast_Span, pos: Position) -> Ast_Span {
	return {self.start, pos}
}

// Returns true if and only if this span occurs on a single line.
@(private)
ast_span_is_one_line :: proc(self: ^Ast_Span) -> bool {
	return self.start.line == self.end.line
}

// Returns true if and only if this span is empty. That is, it points to
// a single position in the concrete syntax of a regular expression.
@(private)
ast_span_is_empty :: proc(self: ^Ast_Span) -> bool {
	return self.start.offset == self.end.offset
}

// An abstract syntax tree for a singular expression along with comments
// found.
//
// Comments are not stored in the tree itself to avoid complexity. Each
// comment contains a span of precisely where it occurred in the original
// regular expression.
@(private)
With_Comments :: struct {
	// The actual ast.
	ast:      Ast, // Owned.
	// All comments found in the original regular expression.
	comments: [dynamic]Comment, // Owned.
}

// Frees the tree and the comments, which must come from `allocator`.
@(private)
with_comments_destroy :: proc(self: ^With_Comments, allocator: runtime.Allocator) {
	ast_destroy(&self.ast, allocator)
	support.destroy_list(&self.comments, comment_destroy, allocator)
	self^ = {}
}

// A comment from a regular expression with an associated span.
//
// A regular expression can only contain comments when the `x` flag is
// enabled.
@(private)
Comment :: struct {
	// The span of this comment, including the beginning `#` and ending `\n`.
	span:    Ast_Span,
	// The comment text, starting with the first character following the `#`
	// and ending with the last character preceding the `\n`.
	comment: string, // Owned.
}

// Frees the comment's text, which must come from `allocator`.
@(private)
comment_destroy :: proc(self: ^Comment, allocator: runtime.Allocator) {
	delete(self.comment, allocator)
	self^ = {}
}

// An abstract syntax tree for a single regular expression.
//
// Every variant owns its node, allocated from the tree's allocator. The zero
// value (`Ast_Empty(nil)`) is a destroyed tree, whose span must not be read.
@(private)
Ast :: union #no_nil {
	// An empty regex that matches everything.
	Ast_Empty,
	// A set of flags, e.g., `(?is)`.
	^Set_Flags,
	// A single character literal, which includes escape sequences.
	^Ast_Literal,
	// The "any character" class.
	Ast_Dot,
	// A single zero-width assertion.
	^Assertion,
	// A single Unicode character class, e.g., `\pL` or `\p{Greek}`.
	^Ast_Class_Unicode,
	// A single perl character class, e.g., `\d` or `\W`.
	^Class_Perl,
	// A single bracketed character class set, which may contain zero or more
	// character ranges and/or zero or more nested classes. e.g.,
	// `[a-zA-Z\pL]`.
	^Class_Bracketed,
	// A repetition operator applied to an arbitrary regular expression.
	^Ast_Repetition,
	// A grouped regular expression.
	^Group,
	// An alternation of regular expressions.
	^Alternation,
	// A concatenation of regular expressions.
	^Concat,
}
@(private)
Ast_Empty :: distinct ^Ast_Span
@(private)
Ast_Dot :: distinct ^Ast_Span

// Create an "empty" AST item.
@(private)
ast_empty :: proc(span: Ast_Span, allocator := context.allocator) -> Ast {
	return Ast_Empty(new_clone(span, allocator))
}

// Create a "dot" AST item.
@(private)
ast_dot :: proc(span: Ast_Span, allocator := context.allocator) -> Ast {
	return Ast_Dot(new_clone(span, allocator))
}

// Return the span of this abstract syntax tree.
@(private)
ast_span :: proc(self: ^Ast) -> ^Ast_Span {
	switch x in self^ {
	case Ast_Empty:
		return (^Ast_Span)(x)
	case ^Set_Flags:
		return &x.span
	case ^Ast_Literal:
		return &x.span
	case Ast_Dot:
		return (^Ast_Span)(x)
	case ^Assertion:
		return &x.span
	case ^Ast_Class_Unicode:
		return &x.span
	case ^Class_Perl:
		return &x.span
	case ^Class_Bracketed:
		return &x.span
	case ^Ast_Repetition:
		return &x.span
	case ^Group:
		return &x.span
	case ^Alternation:
		return &x.span
	case ^Concat:
		return &x.span
	}
	return nil
}

// Return true if and only if this Ast is empty.
@(private)
ast_is_empty :: proc(self: ^Ast) -> bool {
	_, ok := self^.(Ast_Empty)
	return ok
}

// Returns true if and only if this AST has any (including possibly empty)
// subexpressions.
@(private = "file")
ast_has_subexprs :: proc(self: ^Ast) -> bool {
	switch _ in self^ {
	case Ast_Empty, ^Set_Flags, ^Ast_Literal, Ast_Dot, ^Assertion, ^Ast_Class_Unicode, ^Class_Perl:
		return false
	case ^Class_Bracketed, ^Ast_Repetition, ^Group, ^Alternation, ^Concat:
		return true
	}
	return false
}

// An alternation of regular expressions.
@(private)
Alternation :: struct {
	// The span of this alternation.
	span: Ast_Span,
	// The alternate regular expressions.
	asts: [dynamic]Ast, // Owned.
}

// Return this alternation as an AST. Takes ownership of `self`; the result's
// nodes come from `allocator`, the alternation's.
//
// With zero ASTs, that is an `Ast_Empty`, and with exactly 1 AST, the
// corresponding AST.
@(private)
alternation_into_ast :: proc(self: Alternation, allocator := context.allocator) -> Ast {
	self := self
	switch len(self.asts) {
	case 0:
		delete(self.asts)
		return ast_empty(self.span, allocator)
	case 1:
		ast_ := pop(&self.asts)
		delete(self.asts)
		return ast_
	case:
		return new_clone(self, allocator)
	}
}

// Frees the alternates, which must come from `allocator`.
@(private)
alternation_destroy :: proc(self: ^Alternation, allocator: runtime.Allocator) {
	support.destroy_list(&self.asts, ast_destroy, allocator)
	self^ = {}
}

// A concatenation of regular expressions.
@(private)
Concat :: struct {
	// The span of this concatenation.
	span: Ast_Span,
	// The concatenation regular expressions.
	asts: [dynamic]Ast, // Owned.
}

// Return this concatenation as an AST. Takes ownership of `self`; the
// result's nodes come from `allocator`, the concatenation's.
//
// With zero ASTs, that is an `Ast_Empty`, and with exactly 1 AST, the
// corresponding AST.
@(private)
concat_into_ast :: proc(self: Concat, allocator := context.allocator) -> Ast {
	self := self
	switch len(self.asts) {
	case 0:
		delete(self.asts)
		return ast_empty(self.span, allocator)
	case 1:
		ast_ := pop(&self.asts)
		delete(self.asts)
		return ast_
	case:
		return new_clone(self, allocator)
	}
}

// Frees the concatenated expressions, which must come from `allocator`.
@(private)
concat_destroy :: proc(self: ^Concat, allocator: runtime.Allocator) {
	support.destroy_list(&self.asts, ast_destroy, allocator)
	self^ = {}
}

// A single literal expression.
//
// A literal corresponds to a single Unicode scalar value. Literals may be
// represented in their literal form, e.g., `a` or in their escaped form,
// e.g., `\x61`.
@(private)
Ast_Literal :: struct {
	// The span of this literal.
	span: Ast_Span,
	// The kind of this literal.
	kind: Literal_Kind,
	// The Unicode scalar value corresponding to this literal.
	c:    rune,
}

// If this literal was written as a `\x` hex escape, then this returns
// the corresponding byte value; otherwise `ok` is false.
@(private)
ast_literal_byte :: proc(self: ^Ast_Literal) -> (byte_: u8, ok: bool) {
	k := self.kind.(Literal_Kind_Hex_Fixed) or_return
	return u8(self.c), k == .X && self.c <= 0xff
}

// The kind of a single literal expression.
@(private)
Literal_Kind :: union #no_nil {
	// The literal is written verbatim, e.g., `a` or `☃`.
	Literal_Kind_Verbatim,
	// The literal is written as an escape because it is otherwise a special
	// regex meta character, e.g., `\*` or `\[`.
	Literal_Kind_Meta,
	// The literal is written as an escape despite the fact that the escape is
	// unnecessary, e.g., `\%` or `\/`.
	Literal_Kind_Superfluous,
	// The literal is written as an octal escape, e.g., `\141`.
	Literal_Kind_Octal,
	// The literal is written as a hex code with a fixed number of digits
	// depending on the type of the escape, e.g., `\x61` or `\u0061` or
	// `\U00000061`.
	Literal_Kind_Hex_Fixed,
	// The literal is written as a hex code with a bracketed number of
	// digits. The only restriction is that the bracketed hex code must refer
	// to a valid Unicode scalar value.
	Literal_Kind_Hex_Brace,
	// The literal is written as a specially recognized escape, e.g., `\f`
	// or `\n`.
	Special_Literal_Kind,
}
@(private)
Literal_Kind_Verbatim :: struct {}
@(private)
Literal_Kind_Meta :: struct {}
@(private)
Literal_Kind_Superfluous :: struct {}
@(private)
Literal_Kind_Octal :: struct {}
@(private)
Literal_Kind_Hex_Fixed :: distinct Hex_Literal_Kind
@(private)
Literal_Kind_Hex_Brace :: distinct Hex_Literal_Kind

// The type of a special literal.
//
// A special literal is a special escape sequence recognized by the regex
// parser, e.g., `\f` or `\n`.
@(private)
Special_Literal_Kind :: enum u8 {
	// Bell, spelled `\a` (`\x07`).
	Bell,
	// Form feed, spelled `\f` (`\x0C`).
	Form_Feed,
	// Tab, spelled `\t` (`\x09`).
	Tab,
	// Line feed, spelled `\n` (`\x0A`).
	Line_Feed,
	// Carriage return, spelled `\r` (`\x0D`).
	Carriage_Return,
	// Vertical tab, spelled `\v` (`\x0B`).
	Vertical_Tab,
	// Space, spelled `\ ` (`\x20`). Note that this can only appear when
	// parsing in verbose mode.
	Space,
}

// The type of a Unicode hex literal.
//
// Note that all variants behave the same when used with brackets. They only
// differ when used without brackets in the number of hex digits that must
// follow.
@(private)
Hex_Literal_Kind :: enum u8 {
	// A `\x` prefix. When used without brackets, this form is limited to
	// two digits.
	X,
	// A `\u` prefix. When used without brackets, this form is limited to
	// four digits.
	Unicode_Short,
	// A `\U` prefix. When used without brackets, this form is limited to
	// eight digits.
	Unicode_Long,
}

// The number of digits that must be used with this literal form when
// used without brackets. When used with brackets, there is no
// restriction on the number of digits.
@(private)
hex_literal_kind_digits :: proc(self: Hex_Literal_Kind) -> u32 {
	@(static, rodata)
	digits := [Hex_Literal_Kind]u32 {
		.X             = 2,
		.Unicode_Short = 4,
		.Unicode_Long  = 8,
	}
	return digits[self]
}

// A Perl character class.
@(private)
Class_Perl :: struct {
	// The span of this class.
	span:    Ast_Span,
	// The kind of Perl class.
	kind:    Class_Perl_Kind,
	// Whether the class is negated or not. e.g., `\d` is not negated but
	// `\D` is.
	negated: bool,
}

// The available Perl character classes.
@(private)
Class_Perl_Kind :: enum u8 {
	// Decimal numbers.
	Digit,
	// Whitespace.
	Space,
	// Word characters.
	Word,
}

// An ASCII character class.
@(private)
Class_Ascii :: struct {
	// The span of this class.
	span:    Ast_Span,
	// The kind of ASCII class.
	kind:    Class_Ascii_Kind,
	// Whether the class is negated or not. e.g., `[[:alpha:]]` is not negated
	// but `[[:^alpha:]]` is.
	negated: bool,
}

// The available ASCII character classes.
@(private)
Class_Ascii_Kind :: enum u8 {
	// `[0-9A-Za-z]`
	Alnum,
	// `[A-Za-z]`
	Alpha,
	// `[\x00-\x7F]`
	Ascii,
	// `[ \t]`
	Blank,
	// `[\x00-\x1F\x7F]`
	Cntrl,
	// `[0-9]`
	Digit,
	// `[!-~]`
	Graph,
	// `[a-z]`
	Lower,
	// `[ -~]`
	Print,
	// ``[!-/:-@\[-`{-~]``
	Punct,
	// `[\t\n\v\f\r ]`
	Space,
	// `[A-Z]`
	Upper,
	// `[0-9A-Za-z_]`
	Word,
	// `[0-9A-Fa-f]`
	Xdigit,
}

// Return the ASCII class of the given lowercase name, e.g., `cntrl`.
//
// `ok` is false if no class has the name.
@(private)
class_ascii_kind_from_name :: proc(name: string) -> (kind: Class_Ascii_Kind, ok: bool) {
	switch name {
	case "alnum":
		return .Alnum, true
	case "alpha":
		return .Alpha, true
	case "ascii":
		return .Ascii, true
	case "blank":
		return .Blank, true
	case "cntrl":
		return .Cntrl, true
	case "digit":
		return .Digit, true
	case "graph":
		return .Graph, true
	case "lower":
		return .Lower, true
	case "print":
		return .Print, true
	case "punct":
		return .Punct, true
	case "space":
		return .Space, true
	case "upper":
		return .Upper, true
	case "word":
		return .Word, true
	case "xdigit":
		return .Xdigit, true
	case:
		return {}, false
	}
}

// A Unicode character class.
@(private)
Ast_Class_Unicode :: struct {
	// The span of this class.
	span:    Ast_Span,
	// Whether this class is negated or not.
	//
	// Note: be careful when using this field. This specifically refers to
	// whether the class is written as `\p` or `\P`, where the latter is
	// `negated = true`. However, it also possible to write something like
	// `\P{scx!=Katakana}` which is actually equivalent to `\p{scx=Katakana}`
	// and is therefore not actually negated even though `negated = true` here.
	// To test whether this class is truly negated or not, use
	// `ast_class_unicode_is_negated`.
	negated: bool,
	// The kind of Unicode class.
	kind:    Class_Unicode_Kind, // Owned.
}

// Returns true if this class has been negated.
//
// Note that this takes the Unicode op into account, if it's present: it is
// false for `\P{scx!=Katakana}`.
@(private)
ast_class_unicode_is_negated :: proc(self: ^Ast_Class_Unicode) -> bool {
	if nv, ok := self.kind.(Class_Unicode_Kind_Named_Value); ok && nv.op == .Not_Equal {
		return !self.negated
	}
	return self.negated
}

// Frees the class's names, which must come from `allocator`.
@(private)
ast_class_unicode_destroy :: proc(self: ^Ast_Class_Unicode, allocator: runtime.Allocator) {
	class_unicode_kind_destroy(&self.kind, allocator)
	self^ = {}
}

// The available forms of Unicode character classes.
@(private)
Class_Unicode_Kind :: union #no_nil {
	// A one letter abbreviated class, e.g., `\pN`.
	rune,
	// A binary property, general category or script; may be empty. Owned.
	string,
	// A property name and an associated value.
	Class_Unicode_Kind_Named_Value,
}
@(private)
Class_Unicode_Kind_Named_Value :: struct {
	// The type of Unicode op used to associate `name` with `value`.
	op:    Class_Unicode_Op_Kind,
	// The property name (which may be empty).
	name:  string, // Owned.
	// The property value (which may be empty).
	value: string, // Owned.
}

// Frees the kind's strings, which must come from `allocator`.
@(private)
class_unicode_kind_destroy :: proc(self: ^Class_Unicode_Kind, allocator: runtime.Allocator) {
	switch &k in self^ {
	case rune:
	case string:
		delete(k, allocator)
	case Class_Unicode_Kind_Named_Value:
		delete(k.name, allocator)
		delete(k.value, allocator)
	}
	self^ = {}
}

// The type of op used in a Unicode character class.
@(private)
Class_Unicode_Op_Kind :: enum u8 {
	// A property set to a specific value, e.g., `\p{scx=Katakana}`.
	Equal,
	// A property set to a specific value using a colon, e.g.,
	// `\p{scx:Katakana}`.
	Colon,
	// A property that isn't a particular value, e.g., `\p{scx!=Katakana}`.
	Not_Equal,
}

// Whether the op is an equality op or not.
@(private)
class_unicode_op_kind_is_equal :: proc(self: Class_Unicode_Op_Kind) -> bool {
	return self != .Not_Equal
}

// A bracketed character class, e.g., `[a-z0-9]`.
@(private)
Class_Bracketed :: struct {
	// The span of this class.
	span:    Ast_Span,
	// Whether this class is negated or not. e.g., `[a]` is not negated but
	// `[^a]` is.
	negated: bool,
	// The type of this set. A set is either a normal union of things, e.g.,
	// `[abc]` or a result of applying set operations, e.g., `[\pL--c]`.
	kind:    Class_Set, // Owned.
}

// Frees the class's set, which must come from `allocator`.
@(private)
class_bracketed_destroy :: proc(self: ^Class_Bracketed, allocator: runtime.Allocator) {
	class_set_destroy(&self.kind, allocator)
	self^ = {}
}

// A character class set.
//
// This type corresponds to the internal structure of a bracketed character
// class. That is, every bracketed character is one of two types: a union of
// items (literals, ranges, other bracketed classes) or a tree of binary set
// operations.
@(private)
Class_Set :: union #no_nil {
	// An item, which can be a single literal, range, nested character class
	// or a union of items.
	Class_Set_Item,
	// A single binary operation (i.e., &&, -- or ~~).
	Class_Set_Binary_Op,
}

// Build a set from a union. Takes ownership of `ast_`.
@(private)
class_set_union :: proc(ast_: Class_Set_Union) -> Class_Set {
	return Class_Set_Item(ast_)
}

// Return the span of this character class set.
@(private)
class_set_span :: proc(self: ^Class_Set) -> ^Ast_Span {
	switch &x in self^ {
	case Class_Set_Item:
		return class_set_item_span(&x)
	case Class_Set_Binary_Op:
		return &x.span
	}
	return nil
}

// Return true if and only if this class set is empty.
@(private = "file")
class_set_is_empty :: proc(self: ^Class_Set) -> bool {
	item := self^.(Class_Set_Item) or_return
	_, ok := item.(Ast_Span)
	return ok
}

// A single component of a character class set.
@(private)
Class_Set_Item :: union #no_nil {
	// An empty item.
	//
	// Note that a bracketed character class cannot contain a single empty
	// item. Empty items can appear when using one of the binary operators.
	// For example, `[&&]` is the intersection of two empty classes.
	Ast_Span,
	// A single literal.
	Ast_Literal,
	// A range between two literals.
	Class_Set_Range,
	// An ASCII character class, e.g., `[:alnum:]` or `[:punct:]`.
	Class_Ascii,
	// A Unicode character class, e.g., `\pL` or `\p{Greek}`.
	Ast_Class_Unicode,
	// A perl character class, e.g., `\d` or `\W`.
	Class_Perl,
	// A bracketed character class set, which may contain zero or more
	// character ranges and/or zero or more nested classes. e.g.,
	// `[a-zA-Z\pL]`. Owned.
	^Class_Bracketed,
	// A union of items.
	Class_Set_Union,
}

// Return the span of this character class set item.
@(private)
class_set_item_span :: proc(self: ^Class_Set_Item) -> ^Ast_Span {
	switch &x in self^ {
	case Ast_Span:
		return &x
	case Ast_Literal:
		return &x.span
	case Class_Set_Range:
		return &x.span
	case Class_Ascii:
		return &x.span
	case Class_Perl:
		return &x.span
	case Ast_Class_Unicode:
		return &x.span
	case ^Class_Bracketed:
		return &x.span
	case Class_Set_Union:
		return &x.span
	}
	return nil
}

// Frees the item and everything under it, which must come from `allocator`,
// in constant stack space (through `class_set_destroy`).
@(private)
class_set_item_destroy :: proc(self: ^Class_Set_Item, allocator: runtime.Allocator) {
	set: Class_Set = Class_Set_Item(self^)
	self^ = {}
	class_set_destroy(&set, allocator)
}

// A single character class range in a set.
@(private)
Class_Set_Range :: struct {
	// The span of this range.
	span:  Ast_Span,
	// The start of this range.
	start: Ast_Literal,
	// The end of this range.
	end:   Ast_Literal,
}

// Returns true if and only if this character class range is valid.
//
// The only case where a range is invalid is if its start is greater than
// its end.
@(private)
class_set_range_is_valid :: proc(self: ^Class_Set_Range) -> bool {
	return self.start.c <= self.end.c
}

// A union of items inside a character class set.
@(private)
Class_Set_Union :: struct {
	// The span of the items in this operation. e.g., the `a-z0-9` in
	// `[^a-z0-9]`
	span:  Ast_Span,
	// The sequence of items that make up this union.
	items: [dynamic]Class_Set_Item, // Owned.
}

// Push a new item in this union. Takes ownership of `item`.
//
// The ending position of this union's span is updated to the ending
// position of the span of the item given. If the union is empty, then
// the starting position of this union is set to the starting position
// of this item.
//
// In other words, if you only use this proc to add items to a union and you set
// the spans on each item correctly, then you should never need to adjust the
// span of the union directly.
@(private)
class_set_union_push :: proc(self: ^Class_Set_Union, item: Class_Set_Item) {
	item := item
	if len(self.items) == 0 {
		self.span.start = class_set_item_span(&item).start
	}
	self.span.end = class_set_item_span(&item).end
	append(&self.items, item)
}

// Return this union as a character class set item. Takes ownership of
// `self`.
//
// With zero items, that is an empty item with the union's span, and with
// exactly 1 item, the corresponding item.
@(private)
class_set_union_into_item :: proc(self: Class_Set_Union) -> Class_Set_Item {
	self := self
	switch len(self.items) {
	case 0:
		delete(self.items)
		return self.span
	case 1:
		item := pop(&self.items)
		delete(self.items)
		return item
	case:
		return self
	}
}

// Frees the items, which must come from `allocator`, in constant stack
// space.
@(private)
class_set_union_destroy :: proc(self: ^Class_Set_Union, allocator: runtime.Allocator) {
	item: Class_Set_Item = self^
	self^ = {}
	class_set_item_destroy(&item, allocator)
}

// A Unicode character class set operation.
@(private)
Class_Set_Binary_Op :: struct {
	// The span of this operation. e.g., the `a-z--[h-p]` in `[a-z--h-p]`.
	span: Ast_Span,
	// The type of this set operation.
	kind: Class_Set_Binary_Op_Kind,
	// The left hand side of the operation.
	lhs:  ^Class_Set, // Owned.
	// The right hand side of the operation.
	rhs:  ^Class_Set, // Owned.
}

// Frees both sides, which must come from `allocator`, in constant stack
// space.
@(private)
class_set_binary_op_destroy :: proc(self: ^Class_Set_Binary_Op, allocator: runtime.Allocator) {
	set: Class_Set = self^
	self^ = {}
	class_set_destroy(&set, allocator)
}

// The type of a Unicode character class set operation.
//
// Note that this doesn't explicitly represent union since there is no
// explicit union operator. Concatenation inside a character class corresponds
// to the union operation.
@(private)
Class_Set_Binary_Op_Kind :: enum u8 {
	// The intersection of two sets, e.g., `\pN&&[a-z]`.
	Intersection,
	// The difference of two sets, e.g., `\pN--[0-9]`.
	Difference,
	// The symmetric difference of two sets. The symmetric difference is the
	// set of elements belonging to one but not both sets.
	// e.g., `[\pL~~[:ascii:]]`.
	Symmetric_Difference,
}

// A single zero-width assertion.
@(private)
Assertion :: struct {
	// The span of this assertion.
	span: Ast_Span,
	// The assertion kind, e.g., `\b` or `^`.
	kind: Assertion_Kind,
}

// An assertion kind.
@(private)
Assertion_Kind :: enum u8 {
	// `^`
	Start_Line,
	// `$`
	End_Line,
	// `\A`
	Start_Text,
	// `\z`
	End_Text,
	// `\b`
	Word_Boundary,
	// `\B`
	Not_Word_Boundary,
	// `\b{start}`
	Word_Boundary_Start,
	// `\b{end}`
	Word_Boundary_End,
	// `\<` (alias for `\b{start}`)
	Word_Boundary_Start_Angle,
	// `\>` (alias for `\b{end}`)
	Word_Boundary_End_Angle,
	// `\b{start-half}`
	Word_Boundary_Start_Half,
	// `\b{end-half}`
	Word_Boundary_End_Half,
}

// A repetition operation applied to a regular expression.
@(private)
Ast_Repetition :: struct {
	// The span of this operation.
	span:   Ast_Span,
	// The actual operation.
	op:     Repetition_Op,
	// Whether this operation was applied greedily or not.
	greedy: bool,
	// The regular expression under repetition.
	ast:    ^Ast, // Owned.
}

// Frees the expression under repetition, which must come from `allocator`,
// in constant stack space. Nil is allowed.
@(private)
ast_repetition_destroy :: proc(self: ^Ast_Repetition, allocator: runtime.Allocator) {
	if self == nil {
		return
	}
	if self.ast != nil {
		ast_destroy(self.ast, allocator)
		free(self.ast, allocator)
	}
	self^ = {}
}

// The repetition operator itself.
@(private)
Repetition_Op :: struct {
	// The span of this operator. This includes things like `+`, `*?` and
	// `{m,n}`.
	span: Ast_Span,
	// The type of operation.
	kind: Repetition_Kind,
}

// The kind of a repetition operator.
@(private)
Repetition_Kind :: union #no_nil {
	// `?`
	Repetition_Kind_Zero_Or_One,
	// `*`
	Repetition_Kind_Zero_Or_More,
	// `+`
	Repetition_Kind_One_Or_More,
	// `{m,n}`
	Repetition_Range,
}
@(private)
Repetition_Kind_Zero_Or_One :: struct {}
@(private)
Repetition_Kind_Zero_Or_More :: struct {}
@(private)
Repetition_Kind_One_Or_More :: struct {}

// A range repetition operator.
@(private)
Repetition_Range :: union #no_nil {
	// `{m}`
	Repetition_Range_Exactly,
	// `{m,}`
	Repetition_Range_At_Least,
	// `{m,n}`
	Repetition_Range_Bounded,
}
@(private)
Repetition_Range_Exactly :: distinct u32
@(private)
Repetition_Range_At_Least :: distinct u32
@(private)
Repetition_Range_Bounded :: struct {
	min: u32,
	max: u32,
}

// Returns true if and only if this repetition range is valid.
//
// The only case where a repetition range is invalid is if it is bounded
// and its start is greater than its end.
@(private)
repetition_range_is_valid :: proc(self: ^Repetition_Range) -> bool {
	r, ok := self^.(Repetition_Range_Bounded)
	return !ok || r.min <= r.max
}

// A grouped regular expression.
//
// This includes both capturing and non-capturing groups. This does **not**
// include flag-only groups like `(?is)`, but does contain any group that
// contains a sub-expression, e.g., `(a)`, `(?P<name>a)`, `(?:a)` and
// `(?is:a)`.
@(private)
Group :: struct {
	// The span of this group.
	span: Ast_Span,
	// The kind of this group.
	kind: Group_Kind, // Owned.
	// The regular expression in this group.
	ast:  ^Ast, // Owned.
}

// If this group is non-capturing, then this returns the (possibly empty) set of
// flags. Otherwise, nil is returned.
@(private)
group_flags :: proc(self: ^Group) -> ^Ast_Flags {
	flags_, _ := &self.kind.(Ast_Flags)
	return flags_
}

// Returns true if and only if this group is capturing.
@(private)
group_is_capturing :: proc(self: ^Group) -> bool {
	_, ok := self.kind.(Ast_Flags)
	return !ok
}

// Returns the capture index of this group, if this is a capturing group.
@(private)
group_capture_index :: proc(self: ^Group) -> (index: u32, ok: bool) {
	switch k in self.kind {
	case u32:
		return k, true
	case Group_Kind_Capture_Name:
		return k.name.index, true
	case Ast_Flags:
		return {}, false
	}
	return {}, false
}

// Frees the group's kind and expression, which must come from `allocator`,
// in constant stack space. Nil is allowed.
@(private)
group_destroy :: proc(self: ^Group, allocator: runtime.Allocator) {
	if self == nil {
		return
	}
	group_kind_destroy(&self.kind, allocator)
	if self.ast != nil {
		ast_destroy(self.ast, allocator)
		free(self.ast, allocator)
	}
	self^ = {}
}

// The kind of a group.
@(private)
Group_Kind :: union #no_nil {
	// The capture index of `(a)`
	u32,
	// `(?<name>a)` or `(?P<name>a)`
	Group_Kind_Capture_Name,
	// The flags of a non-capturing group: `(?:a)` and `(?i:a)`
	Ast_Flags,
}
@(private)
Group_Kind_Capture_Name :: struct {
	// True if the `?P<` syntax is used and false if the `?<` syntax is used.
	starts_with_p: bool,
	// The capture name.
	name:          Capture_Name, // Owned.
}

// Frees the kind's name or flags, which must come from `allocator`.
@(private)
group_kind_destroy :: proc(self: ^Group_Kind, allocator: runtime.Allocator) {
	switch &k in self^ {
	case u32:
	case Group_Kind_Capture_Name:
		capture_name_destroy(&k.name, allocator)
	case Ast_Flags:
		ast_flags_destroy(&k, allocator)
	}
	self^ = {}
}

// A capture name.
//
// This corresponds to the name itself between the angle brackets in, e.g.,
// `(?P<foo>expr)`.
@(private)
Capture_Name :: struct {
	// The span of this capture name.
	span:  Ast_Span,
	// The capture name.
	name:  string, // Owned.
	// The capture index.
	index: u32,
}

// Frees the name, which must come from `allocator`.
@(private)
capture_name_destroy :: proc(self: ^Capture_Name, allocator: runtime.Allocator) {
	delete(self.name, allocator)
	self^ = {}
}

// A group of flags that is not applied to a particular regular expression.
@(private)
Set_Flags :: struct {
	// The span of these flags, including the grouping parentheses.
	span:  Ast_Span,
	// The actual sequence of flags.
	flags: Ast_Flags, // Owned.
}

// Frees the flags.
@(private)
set_flags_destroy :: proc(self: ^Set_Flags, allocator: runtime.Allocator) {
	ast_flags_destroy(&self.flags, allocator)
	self^ = {}
}

// A group of flags.
//
// This corresponds only to the sequence of flags themselves, e.g., `is-u`.
@(private)
Ast_Flags :: struct {
	// The span of this group of flags.
	span:  Ast_Span,
	// A sequence of flag items. Each item is either a flag or a negation
	// operator.
	items: [dynamic]Flags_Item, // Owned.
}

// Add the given item to this sequence of flags.
//
// An item whose kind is in the sequence already is not added: then `ok` is
// true and `duplicate` the index of that one.
@(private)
ast_flags_add_item :: proc(self: ^Ast_Flags, item: Flags_Item) -> (duplicate: int, ok: bool) {
	for x, i in self.items {
		if x.kind == item.kind {
			return i, true
		}
	}
	append(&self.items, item)
	return
}

// Returns the state of the given flag in this set.
//
// `on` is false if the flag is negated; `ok` is false if it isn't in the
// set.
@(private)
ast_flags_flag_state :: proc(self: ^Ast_Flags, flag: Flag) -> (on: bool, ok: bool) {
	negated := false
	for x in self.items {
		switch k in x.kind {
		case Flags_Item_Kind_Negation:
			negated = true
		case Flag:
			if k == flag {
				return !negated, true
			}
		}
	}
	return
}

// Frees the items. The items array carries its own allocator; `allocator`
// is the tree's, taken for symmetry with the other `_destroy` procs.
@(private)
ast_flags_destroy :: proc(self: ^Ast_Flags, allocator: runtime.Allocator) {
	delete(self.items)
	self^ = {}
}

// A single item in a group of flags.
@(private)
Flags_Item :: struct {
	// The span of this item.
	span: Ast_Span,
	// The kind of this item.
	kind: Flags_Item_Kind,
}

// The kind of an item in a group of flags.
@(private)
Flags_Item_Kind :: union #no_nil {
	// A negation operator applied to all subsequent flags in the enclosing
	// group.
	Flags_Item_Kind_Negation,
	// A single flag in a group.
	Flag,
}
@(private)
Flags_Item_Kind_Negation :: struct {}

// Returns true if and only if this item is a negation operator.
@(private)
flags_item_kind_is_negation :: proc(self: Flags_Item_Kind) -> bool {
	_, ok := self.(Flags_Item_Kind_Negation)
	return ok
}

// A single flag.
@(private)
Flag :: enum u8 {
	// `i`
	Case_Insensitive,
	// `m`
	Multi_Line,
	// `s`
	Dot_Matches_New_Line,
	// `U`
	Swap_Greed,
	// `u`
	Unicode,
	// `R`
	CRLF,
	// `x`
	Ignore_Whitespace,
}

// Frees the tree, which must come from `allocator`. It uses constant stack
// space but heap space proportional to the depth of the tree. Nil is allowed.
@(private)
ast_destroy :: proc(self: ^Ast, allocator: runtime.Allocator) {
	if self == nil {
		return
	}
	// A tree whose node has no children with children of their own is freed
	// without a stack.
	switch x in self^ {
	case Ast_Empty, ^Set_Flags, ^Ast_Literal, Ast_Dot, ^Assertion, ^Ast_Class_Unicode, ^Class_Perl, ^Class_Bracketed:
		// Bracketed classes are recursive, they get their own destroy
		// (`class_set_destroy`).
		ast_free_node(self^, allocator)
		self^ = {}
		return
	case ^Ast_Repetition:
		if x == nil || x.ast == nil || !ast_has_subexprs(x.ast) {
			ast_repetition_destroy(x, allocator)
			free(x, allocator)
			self^ = {}
			return
		}
	case ^Group:
		if x == nil || x.ast == nil || !ast_has_subexprs(x.ast) {
			group_destroy(x, allocator)
			free(x, allocator)
			self^ = {}
			return
		}
	case ^Alternation:
		if x == nil || len(x.asts) == 0 {
			ast_free_node(self^, allocator)
			self^ = {}
			return
		}
	case ^Concat:
		if x == nil || len(x.asts) == 0 {
			ast_free_node(self^, allocator)
			self^ = {}
			return
		}
	}

	// A node is freed once its children are on the stack.
	stack := make([dynamic]Ast, 0, 1, allocator)
	append(&stack, self^)
	self^ = {}
	for len(stack) > 0 {
		ast_ := pop(&stack)
		switch x in ast_ {
		case Ast_Empty,
		     ^Set_Flags,
		     ^Ast_Literal,
		     Ast_Dot,
		     ^Assertion,
		     ^Ast_Class_Unicode,
		     ^Class_Perl,
		     ^Class_Bracketed:
			// Bracketed classes are recursive, so they get their own
			// destroy.
			ast_free_node(ast_, allocator)
		case ^Ast_Repetition:
			if x.ast != nil {
				append(&stack, x.ast^)
				free(x.ast, allocator)
				x.ast = nil
			}
			ast_free_node(ast_, allocator)
		case ^Group:
			if x.ast != nil {
				append(&stack, x.ast^)
				free(x.ast, allocator)
				x.ast = nil
			}
			ast_free_node(ast_, allocator)
		case ^Alternation:
			append(&stack, ..x.asts[:])
			clear(&x.asts)
			ast_free_node(ast_, allocator)
		case ^Concat:
			append(&stack, ..x.asts[:])
			clear(&x.asts)
			ast_free_node(ast_, allocator)
		}
	}
	delete(stack)
}

// Frees one node of a tree and what it owns besides child `Ast`s, which
// must have been taken out (a Repetition's or Group's `ast` nil, an
// Alternation's or Concat's `asts` empty) or be leaves.
@(private = "file")
ast_free_node :: proc(ast_: Ast, allocator: runtime.Allocator) {
	switch x in ast_ {
	case Ast_Empty:
		free(x, allocator)
	case ^Set_Flags:
		set_flags_destroy(x, allocator)
		free(x, allocator)
	case ^Ast_Literal:
		free(x, allocator)
	case Ast_Dot:
		free(x, allocator)
	case ^Assertion:
		free(x, allocator)
	case ^Ast_Class_Unicode:
		ast_class_unicode_destroy(x, allocator)
		free(x, allocator)
	case ^Class_Perl:
		free(x, allocator)
	case ^Class_Bracketed:
		class_bracketed_destroy(x, allocator)
		free(x, allocator)
	case ^Ast_Repetition:
		ast_repetition_destroy(x, allocator)
		free(x, allocator)
	case ^Group:
		group_destroy(x, allocator)
		free(x, allocator)
	case ^Alternation:
		alternation_destroy(x, allocator)
		free(x, allocator)
	case ^Concat:
		concat_destroy(x, allocator)
		free(x, allocator)
	}
}

// Frees the set, which must come from `allocator`. It uses constant stack space
// but heap space proportional to the depth of the set.
@(private)
class_set_destroy :: proc(self: ^Class_Set, allocator: runtime.Allocator) {
	// A set with no nested sets is freed without a stack.
	switch &x in self^ {
	case Class_Set_Item:
		switch &item in x {
		case Ast_Span, Ast_Literal, Class_Set_Range, Class_Ascii, Class_Perl:
			self^ = {}
			return
		case Ast_Class_Unicode:
			ast_class_unicode_destroy(&item, allocator)
			self^ = {}
			return
		case ^Class_Bracketed:
			if item == nil || class_set_is_empty(&item.kind) {
				free(item, allocator)
				self^ = {}
				return
			}
		case Class_Set_Union:
			if len(item.items) == 0 {
				delete(item.items)
				self^ = {}
				return
			}
		}
	case Class_Set_Binary_Op:
		if (x.lhs == nil || class_set_is_empty(x.lhs)) && (x.rhs == nil || class_set_is_empty(x.rhs)) {
			free(x.lhs, allocator)
			free(x.rhs, allocator)
			self^ = {}
			return
		}
	}

	// A set is freed once its nested sets are on the stack.
	stack := make([dynamic]Class_Set, 0, 1, allocator)
	append(&stack, self^)
	self^ = {}
	for len(stack) > 0 {
		set := pop(&stack)
		switch &x in set {
		case Class_Set_Item:
			switch &item in x {
			case Ast_Span, Ast_Literal, Class_Set_Range, Class_Ascii, Class_Perl:
			case Ast_Class_Unicode:
				ast_class_unicode_destroy(&item, allocator)
			case ^Class_Bracketed:
				if item != nil {
					append(&stack, item.kind)
				}
				free(item, allocator)
			case Class_Set_Union:
				for it in item.items {
					append(&stack, Class_Set_Item(it))
				}
				delete(item.items)
			}
		case Class_Set_Binary_Op:
			if x.lhs != nil {
				append(&stack, x.lhs^)
			}
			if x.rhs != nil {
				append(&stack, x.rhs^)
			}
			free(x.lhs, allocator)
			free(x.rhs, allocator)
		}
	}
	delete(stack)
}
