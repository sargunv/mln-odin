package mln_third_party_regex

// The parser of regular expressions. It walks the pattern by codepoint with a
// byte offset, line and column; an invalid byte of a pattern that is not UTF-8
// reads as one U+FFFD of width 1.
//
// A `Parse_Parser` owns its state and builds every tree from its allocator, so
// a tree it returns is freed with `ast_destroy(&ast, parser.allocator)`. State
// a failed parse leaves on its stacks is freed by the next parse or by
// `parse_parser_destroy`. Errors live in temp memory.

import "base:intrinsics"
import "base:runtime"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import "mln:support"

// A primitive is an expression with no sub-expressions. This includes
// literals, assertions and non-set character classes. This representation
// is used as intermediate state in the parser.
//
// This does not include ASCII character classes, since they can only appear
// within a set character class.
@(private = "file")
Primitive :: union #no_nil {
	Ast_Literal,
	Assertion,
	// A dot.
	Ast_Span,
	Class_Perl,
	// Owned.
	Ast_Class_Unicode,
}

// Return the span of this primitive.
@(private = "file")
primitive_span :: proc(self: ^Primitive) -> ^Ast_Span {
	switch &x in self^ {
	case Ast_Literal:
		return &x.span
	case Assertion:
		return &x.span
	case Ast_Span:
		return &x
	case Class_Perl:
		return &x.span
	case Ast_Class_Unicode:
		return &x.span
	}
	return nil
}

// Convert this primitive into a proper AST. Takes ownership of `self`; the
// node comes from `allocator`.
@(private = "file")
primitive_into_ast :: proc(self: Primitive, allocator: runtime.Allocator) -> Ast {
	switch x in self {
	case Ast_Literal:
		return new_clone(x, allocator)
	case Assertion:
		return new_clone(x, allocator)
	case Ast_Span:
		return ast_dot(x, allocator)
	case Class_Perl:
		return new_clone(x, allocator)
	case Ast_Class_Unicode:
		return new_clone(x, allocator)
	}
	return ast_empty({}, allocator)
}

// Convert this primitive into an item in a character class. Takes ownership
// of `self`.
//
// If this primitive is not a legal item (i.e., an assertion or a dot),
// then return an error.
@(private = "file")
primitive_into_class_set_item :: proc(self: Primitive, p: ^Parser_I) -> (item: Class_Set_Item, err: Ast_Error) {
	x := self
	#partial switch v in x {
	case Ast_Literal:
		return v, nil
	case Class_Perl:
		return v, nil
	case Ast_Class_Unicode:
		return v, nil
	}
	err = parser_i_error(p, primitive_span(&x)^, Ast_Error_Kind_Class_Escape_Invalid{})
	primitive_destroy(&x, p.parser.allocator)
	return {}, err
}

// Convert this primitive into a literal in a character class. In
// particular, literals are the only valid items that can appear in
// ranges. Takes ownership of `self`.
//
// If this primitive is not a legal item (i.e., a class, assertion or a
// dot), then return an error.
@(private = "file")
primitive_into_class_literal :: proc(self: Primitive, p: ^Parser_I) -> (lit: Ast_Literal, err: Ast_Error) {
	x := self
	if l, ok := x.(Ast_Literal); ok {
		return l, nil
	}
	err = parser_i_error(p, primitive_span(&x)^, Ast_Error_Kind_Class_Range_Literal{})
	primitive_destroy(&x, p.parser.allocator)
	return {}, err
}

// Frees the primitive's Unicode class names, which must come from `allocator`.
@(private = "file")
primitive_destroy :: proc(self: ^Primitive, allocator: runtime.Allocator) {
	if cls, ok := &self.(Ast_Class_Unicode); ok {
		ast_class_unicode_destroy(cls, allocator)
	}
	self^ = {}
}

// Returns true if the given character is a hexadecimal digit.
@(private = "file")
is_hex :: proc(c_: rune) -> bool {
	return ('0' <= c_ && c_ <= '9') || ('a' <= c_ && c_ <= 'f') || ('A' <= c_ && c_ <= 'F')
}

// Returns true if the given character is a valid in a capture group name.
//
// If `first` is true, then `c` is treated as the first character in the
// group name (which must be alphabetic or underscore).
@(private = "file")
is_capture_char :: proc(c_: rune, first: bool) -> bool {
	if first {
		return c_ == '_' || support.is_alphabetic(c_)
	}
	return c_ == '_' || c_ == '.' || c_ == '[' || c_ == ']' || support.is_alphanumeric(c_)
}

// A builder for a regular expression parser.
//
// This builder permits modifying configuration options for the parser.
@(private)
Parse_Parser_Builder :: struct {
	ignore_whitespace: bool,
	nest_limit:        u32,
	octal:             bool,
	empty_min_range:   bool,
}

// Create a new parser builder with a default configuration.
@(private)
PARSE_PARSER_BUILDER_DEFAULT :: Parse_Parser_Builder {
	nest_limit = 250,
}

// Build a parser from this configuration with the given pattern.
//
// Returns memory from `allocator`; free with `parse_parser_destroy`. Every
// tree the parser builds comes from `allocator` too.
@(private)
parse_parser_builder_build :: proc(self: ^Parse_Parser_Builder, allocator := context.allocator) -> Parse_Parser {
	return {
		pos = {line = 1, column = 1},
		nest_limit = self.nest_limit,
		octal = self.octal,
		empty_min_range = self.empty_min_range,
		initial_ignore_whitespace = self.ignore_whitespace,
		ignore_whitespace = self.ignore_whitespace,
		comments = make([dynamic]Comment, allocator),
		stack_group = make([dynamic]Group_State, allocator),
		stack_class = make([dynamic]Class_State, allocator),
		capture_names = make([dynamic]Capture_Name, allocator),
		scratch = strings.builder_make(allocator),
		allocator = allocator,
	}
}

// Set the nesting limit for this parser.
//
// The nesting limit controls how deep the abstract syntax tree is allowed
// to be. If the AST exceeds the given limit (e.g., with too many nested
// groups), then an error is returned by the parser.
//
// The purpose of this limit is to act as a heuristic to prevent stack overflow
// for consumers that do structural induction on an `Ast` using explicit
// recursion. This package never does this (instead using constant stack space
// and moving the call stack to the heap).
//
// This limit is not checked until the entire AST is parsed. Therefore,
// if callers want to put a limit on the amount of heap space used, then
// they should impose a limit on the length, in bytes, of the concrete
// pattern string. In particular, this is viable since this parser
// implementation will limit itself to heap space proportional to the
// length of the pattern string.
//
// Note that a nest limit of `0` will return a nest limit error for most
// patterns but not all. For example, a nest limit of `0` permits `a` but
// not `ab`, since `ab` requires a concatenation, which results in a nest
// depth of `1`. In general, a nest limit is not something that manifests
// in an obvious way in the concrete syntax, therefore, it should not be
// used in a granular way.
@(private)
parse_parser_builder_nest_limit :: proc(self: ^Parse_Parser_Builder, limit: u32) -> ^Parse_Parser_Builder {
	self.nest_limit = limit
	return self
}

// Whether to support octal syntax or not.
//
// Octal syntax is a little-known way of uttering Unicode codepoints in
// a regular expression. For example, `a`, `\x61`, `\u0061` and
// `\141` are all equivalent regular expressions, where the last example
// shows octal syntax.
//
// While supporting octal syntax isn't in and of itself a problem, it does make
// good error messages harder. That is, in PCRE based regex engines, syntax like
// `\0` invokes a backreference, which is explicitly unsupported here. However,
// many users expect it to be supported. Therefore, when octal support is
// disabled, the error message will explicitly mention that backreferences
// aren't supported.
//
// Octal syntax is disabled by default.
@(private)
parse_parser_builder_octal :: proc(self: ^Parse_Parser_Builder, yes: bool) -> ^Parse_Parser_Builder {
	self.octal = yes
	return self
}

// Enable verbose mode in the regular expression.
//
// When enabled, verbose mode permits insignificant whitespace in many
// places in the regular expression, as well as comments. Comments are
// started using `#` and continue until the end of the line.
//
// By default, this is disabled. It may be selectively enabled in the
// regular expression by using the `x` flag regardless of this setting.
@(private)
parse_parser_builder_ignore_whitespace :: proc(self: ^Parse_Parser_Builder, yes: bool) -> ^Parse_Parser_Builder {
	self.ignore_whitespace = yes
	return self
}

// Allow using `{,n}` as an equivalent to `{0,n}`.
//
// When enabled, the parser accepts `{,n}` as valid syntax for `{0,n}`.
// Most regular expression engines don't support the `{,n}` syntax, but
// some others do it, namely Python's `re` library.
//
// This is disabled by default.
@(private)
parse_parser_builder_empty_min_range :: proc(self: ^Parse_Parser_Builder, yes: bool) -> ^Parse_Parser_Builder {
	self.empty_min_range = yes
	return self
}

// A regular expression parser.
//
// This parses a string representation of a regular expression into an
// abstract syntax tree. The size of the tree is proportional to the length
// of the regular expression pattern.
//
// It can be configured in more detail via a `Parse_Parser_Builder`.
@(private)
Parse_Parser :: struct {
	// The current position of the parser.
	pos:                       Position,
	// The current capture index.
	capture_index:             u32,
	// The maximum number of open parens/brackets allowed. If the parser
	// exceeds this number, then an error is returned.
	nest_limit:                u32,
	// Whether to support octal syntax or not. When `false`, the parser will
	// return an error helpfully pointing out that backreferences are not
	// supported.
	octal:                     bool,
	// The initial setting for `ignore_whitespace` as provided by
	// `Parse_Parser_Builder`. It is used when resetting the parser's state.
	initial_ignore_whitespace: bool,
	// Whether the parser supports `{,n}` repetitions as an equivalent to
	// `{0,n}.`
	empty_min_range:           bool,
	// Whether whitespace should be ignored. When enabled, comments are
	// also permitted.
	ignore_whitespace:         bool,
	// A list of comments, in order of appearance.
	comments:                  [dynamic]Comment, // Owned.
	// A stack of grouped sub-expressions, including alternations.
	stack_group:               [dynamic]Group_State, // Owned.
	// A stack of nested character classes. This is only non-empty when
	// parsing a class.
	stack_class:               [dynamic]Class_State, // Owned.
	// A sorted sequence of capture names. This is used to detect duplicate
	// capture names and report an error if one is detected.
	capture_names:             [dynamic]Capture_Name, // Owned.
	// A scratch buffer used in various places. Mostly this is used to
	// accumulate relevant characters from parts of a pattern.
	scratch:                   strings.Builder, // Owned.
	// The allocator of the parser's state and of every tree it builds.
	allocator:                 runtime.Allocator,
}

// The parse of one pattern.
//
// We use this separate type so that we can carry the provided pattern string
// along with us. In particular, a `Parse_Parser` is not tied to any one
// pattern, but a `Parser_I` is.
@(private)
Parser_I :: struct {
	// The parser state/configuration.
	parser:  ^Parse_Parser, // Borrowed: valid until the parse returns.
	// The full regular expression provided by the user.
	pattern: string, // Borrowed: valid until the parse returns.
}

// A single stack frame while parsing nested groups and alternations. Each frame
// records the state up to an opening parenthesis or an alternation bar `|`.
@(private = "file")
Group_State :: union #no_nil {
	// This state is pushed whenever an opening group is found.
	Group_State_Group,
	// This state is pushed whenever a new alternation branch is found. If an
	// alternation branch is found and this state is at the top of the stack,
	// then this state should be modified to include the new alternation. Owned.
	Alternation,
}
@(private = "file")
Group_State_Group :: struct {
	// The concatenation immediately preceding the opening group.
	concat:            Concat, // Owned.
	// The group that has been opened. Its sub-AST is always empty.
	group:             Group, // Owned.
	// Whether this group has the `x` flag enabled or not.
	ignore_whitespace: bool,
}

// Frees the frame's expressions, which must come from `allocator`.
@(private = "file")
group_state_destroy :: proc(self: ^Group_State, allocator: runtime.Allocator) {
	switch &s in self^ {
	case Group_State_Group:
		concat_destroy(&s.concat, allocator)
		group_destroy(&s.group, allocator)
	case Alternation:
		alternation_destroy(&s, allocator)
	}
	self^ = {}
}

// A single stack frame while parsing character classes. Each frame records the
// state up to an intersection, difference, symmetric difference or nested
// class.
//
// Note that a parser's character class stack is only non-empty when parsing
// a character class. In all other cases, it is empty.
@(private = "file")
Class_State :: union #no_nil {
	// This state is pushed whenever an opening bracket is found.
	Class_State_Open,
	// This state is pushed when a operator is seen. When popped, the stored
	// set becomes the left hand side of the operator.
	Class_State_Op,
}
@(private = "file")
Class_State_Open :: struct {
	// The union of class items immediately preceding this class.
	union_: Class_Set_Union `debug:"union"`, // Owned.
	// The class that has been opened. Typically this just corresponds
	// to the `[`, but it can also include `[^` since `^` indicates
	// negation of the class.
	set:    Class_Bracketed, // Owned.
}
@(private = "file")
Class_State_Op :: struct {
	// The type of the operation, i.e., &&, -- or ~~.
	kind: Class_Set_Binary_Op_Kind,
	// The left-hand side of the operator.
	lhs:  Class_Set, // Owned.
}

// Frees the frame's sets, which must come from `allocator`.
@(private = "file")
class_state_destroy :: proc(self: ^Class_State, allocator: runtime.Allocator) {
	switch &s in self^ {
	case Class_State_Open:
		class_set_union_destroy(&s.union_, allocator)
		class_bracketed_destroy(&s.set, allocator)
	case Class_State_Op:
		class_set_destroy(&s.lhs, allocator)
	}
	self^ = {}
}

// Create a new parser with a default configuration.
//
// The parser can be run with either `parse_parser_parse` or
// `parse_parser_parse_with_comments`.
//
// To set configuration options on the parser, use `Parse_Parser_Builder`.
//
// Returns memory from `allocator`; free with `parse_parser_destroy`.
@(private)
parse_parser_make :: proc(allocator := context.allocator) -> Parse_Parser {
	b := PARSE_PARSER_BUILDER_DEFAULT
	return parse_parser_builder_build(&b, allocator)
}

// Parse the regular expression into an abstract syntax tree.
//
// The tree comes from the parser's allocator; free it with
// `ast_destroy(&ast, self.allocator)`.
@(private)
parse_parser_parse :: proc(self: ^Parse_Parser, pattern: string) -> (ast_: Ast, err: Ast_Error) {
	p := Parser_I {
		parser  = self,
		pattern = pattern,
	}
	return parser_i_parse(&p)
}

// Parse the regular expression and return an abstract syntax tree with
// all of the comments found in the pattern.
//
// The result comes from the parser's allocator; free it with
// `with_comments_destroy(&wc, self.allocator)`.
@(private)
parse_parser_parse_with_comments :: proc(self: ^Parse_Parser, pattern: string) -> (wc: With_Comments, err: Ast_Error) {
	p := Parser_I {
		parser  = self,
		pattern = pattern,
	}
	return parser_i_parse_with_comments(&p)
}

// Reset the internal state of a parser.
//
// This is called at the beginning of every parse. This prevents the
// parser from running with inconsistent state (say, if a previous
// invocation returned an error and the parser is reused).
@(private = "file")
parse_parser_reset :: proc(self: ^Parse_Parser) {
	// These settings should be in line with `parse_parser_builder_build`.
	self.pos = {
		line   = 1,
		column = 1,
	}
	self.capture_index = 0
	self.ignore_whitespace = self.initial_ignore_whitespace
	support.destroy_all(self.comments[:], comment_destroy, self.allocator)
	clear(&self.comments)
	support.destroy_all(self.stack_group[:], group_state_destroy, self.allocator)
	clear(&self.stack_group)
	support.destroy_all(self.stack_class[:], class_state_destroy, self.allocator)
	clear(&self.stack_class)
	support.destroy_all(self.capture_names[:], capture_name_destroy, self.allocator)
	clear(&self.capture_names)
	strings.builder_reset(&self.scratch)
}

// Frees the parser's state.
@(private)
parse_parser_destroy :: proc(self: ^Parse_Parser) {
	support.destroy_list(&self.comments, comment_destroy, self.allocator)
	support.destroy_list(&self.stack_group, group_state_destroy, self.allocator)
	support.destroy_list(&self.stack_class, class_state_destroy, self.allocator)
	support.destroy_list(&self.capture_names, capture_name_destroy, self.allocator)
	strings.builder_destroy(&self.scratch)
	self^ = {}
}

// Create a new error with the given span and error type.
//
// The error and its copy of the pattern live in temp memory.
@(private = "file")
parser_i_error :: proc(self: ^Parser_I, span: Ast_Span, kind: Ast_Error_Kind) -> Ast_Error {
	data := Ast_Error_Data {
		kind    = kind,
		pattern = strings.clone(self.pattern, context.temp_allocator),
		span    = span,
	}
	return Ast_Error(new_clone(data, context.temp_allocator))
}

// Return the next capturing index. Each subsequent call increments the
// internal index.
//
// The span given should correspond to the location of the opening
// parenthesis.
//
// If the capture limit is exceeded, then an error is returned.
@(private = "file")
parser_i_next_capture_index :: proc(self: ^Parser_I, span: Ast_Span) -> (index: u32, err: Ast_Error) {
	i, overflow := intrinsics.overflow_add(self.parser.capture_index, 1)
	if overflow {
		return 0, parser_i_error(self, span, Ast_Error_Kind_Capture_Limit_Exceeded{})
	}
	self.parser.capture_index = i
	return i, nil
}

// Adds the given capture name to this parser. If this capture name has
// already been used, then an error is returned.
@(private = "file")
parser_i_add_capture_name :: proc(self: ^Parser_I, cap: ^Capture_Name) -> Ast_Error {
	names := &self.parser.capture_names
	i, found := slice.binary_search_by(names[:], cap.name, proc(c_: Capture_Name, name: string) -> slice.Ordering {
		return slice.cmp(c_.name, name)
	})
	if found {
		return parser_i_error(self, cap.span, Ast_Error_Kind_Group_Name_Duplicate{original = names[i].span})
	}
	inject_at(
		names,
		i,
		Capture_Name{span = cap.span, name = strings.clone(cap.name, self.parser.allocator), index = cap.index},
	)
	return nil
}

// Return the character at the current position of the parser.
//
// This returns NUL at the end of the pattern.
@(private = "file")
parser_i_char :: proc(self: ^Parser_I) -> rune {
	return parser_i_char_at(self, self.parser.pos.offset)
}

// Return the character at the given position.
//
// This returns NUL at the end of the pattern.
@(private = "file")
parser_i_char_at :: proc(self: ^Parser_I, i: int) -> rune {
	c, width := utf8.decode_rune_in_string(self.pattern[i:])
	if width == 0 {
		return 0
	}
	return c
}

// The byte width of the character at the current position (1 for an invalid
// byte, 0 at the end).
@(private = "file")
parser_i_char_len_utf8 :: proc(self: ^Parser_I) -> int {
	_, width := utf8.decode_rune_in_string(self.pattern[self.parser.pos.offset:])
	return width
}

// Bump the parser to the next Unicode scalar value.
//
// If the end of the input has been reached, then `false` is returned.
@(private = "file")
parser_i_bump :: proc(self: ^Parser_I) -> bool {
	if parser_i_is_eof(self) {
		return false
	}
	p := self.parser.pos
	if parser_i_char(self) == '\n' {
		p.line += 1
		p.column = 1
	} else {
		p.column += 1
	}
	p.offset += parser_i_char_len_utf8(self)
	self.parser.pos = p
	return self.parser.pos.offset < len(self.pattern)
}

// If the substring starting at the current position of the parser has
// the given prefix, then bump the parser to the character immediately
// following the prefix and return true. Otherwise, don't bump the parser
// and return false.
@(private = "file")
parser_i_bump_if :: proc(self: ^Parser_I, prefix: string) -> bool {
	if !strings.has_prefix(self.pattern[self.parser.pos.offset:], prefix) {
		return false
	}
	for _ in prefix {
		parser_i_bump(self)
	}
	return true
}

// Returns true if and only if the parser is positioned at a look-around
// prefix. The conditions under which this returns true must always
// correspond to a regular expression that would otherwise be consider
// invalid.
//
// This should only be called immediately after parsing the opening of
// a group or a set of flags.
@(private = "file")
parser_i_is_lookaround_prefix :: proc(self: ^Parser_I) -> bool {
	return(
		parser_i_bump_if(self, "?=") ||
		parser_i_bump_if(self, "?!") ||
		parser_i_bump_if(self, "?<=") ||
		parser_i_bump_if(self, "?<!") \
	)
}

// Bump the parser, and if the `x` flag is enabled, bump through any
// subsequent spaces. Return true if and only if the parser is not at
// EOF.
@(private = "file")
parser_i_bump_and_bump_space :: proc(self: ^Parser_I) -> bool {
	if !parser_i_bump(self) {
		return false
	}
	parser_i_bump_space(self)
	return !parser_i_is_eof(self)
}

// If the `x` flag is enabled (i.e., whitespace insensitivity with
// comments), then this will advance the parser through all whitespace
// and comments to the next non-whitespace non-comment byte.
//
// If the `x` flag is disabled, then this is a no-op.
//
// This should be used selectively throughout the parser where
// arbitrary whitespace is permitted when the `x` flag is enabled. For
// example, `{   5  , 6}` is equivalent to `{5,6}`.
@(private = "file")
parser_i_bump_space :: proc(self: ^Parser_I) {
	if !self.parser.ignore_whitespace {
		return
	}
	for !parser_i_is_eof(self) {
		if support.is_whitespace(parser_i_char(self)) {
			parser_i_bump(self)
		} else if parser_i_char(self) == '#' {
			start := self.parser.pos
			comment_text := strings.builder_make(self.parser.allocator)
			parser_i_bump(self)
			for !parser_i_is_eof(self) {
				c := parser_i_char(self)
				parser_i_bump(self)
				if c == '\n' {
					break
				}
				strings.write_rune(&comment_text, c)
			}
			append(
				&self.parser.comments,
				Comment{span = {start, self.parser.pos}, comment = strings.to_string(comment_text)},
			)
		} else {
			break
		}
	}
}

// Peek at the next character in the input without advancing the parser.
//
// If the input has been exhausted, then this returns nil.
@(private = "file")
parser_i_peek :: proc(self: ^Parser_I) -> Maybe(rune) {
	if parser_i_is_eof(self) {
		return nil
	}
	rest := self.pattern[self.parser.pos.offset + parser_i_char_len_utf8(self):]
	if len(rest) == 0 {
		return nil
	}
	c, _ := utf8.decode_rune_in_string(rest)
	return c
}

// Like peek, but will ignore spaces when the parser is in whitespace
// insensitive mode.
@(private = "file")
parser_i_peek_space :: proc(self: ^Parser_I) -> Maybe(rune) {
	if !self.parser.ignore_whitespace {
		return parser_i_peek(self)
	}
	if parser_i_is_eof(self) {
		return nil
	}
	start := self.parser.pos.offset + parser_i_char_len_utf8(self)
	in_comment := false
	for c, i in self.pattern[start:] {
		if support.is_whitespace(c) {
			continue
		}
		if !in_comment && c == '#' {
			in_comment = true
		} else if in_comment && c == '\n' {
			in_comment = false
		} else {
			start += i
			break
		}
	}
	rest := self.pattern[start:]
	if len(rest) == 0 {
		return nil
	}
	c, _ := utf8.decode_rune_in_string(rest)
	return c
}

// Returns true if the next call to `bump` would return false.
@(private = "file")
parser_i_is_eof :: proc(self: ^Parser_I) -> bool {
	return self.parser.pos.offset == len(self.pattern)
}

// Create a span at the current position of the parser. Both the start
// and end of the span are set.
@(private = "file")
parser_i_span :: proc(self: ^Parser_I) -> Ast_Span {
	return ast_span_splat(self.parser.pos)
}

// Create a span that covers the current character.
@(private = "file")
parser_i_span_char :: proc(self: ^Parser_I) -> Ast_Span {
	next := Position {
		offset = self.parser.pos.offset + parser_i_char_len_utf8(self),
		line   = self.parser.pos.line,
		column = self.parser.pos.column + 1,
	}
	if parser_i_char(self) == '\n' {
		next.line += 1
		next.column = 1
	}
	return {self.parser.pos, next}
}

// Parse and push a single alternation on to the parser's internal stack.
// If the top of the stack already has an alternation, then add to that
// instead of pushing a new one.
//
// The concatenation given corresponds to a single alternation branch.
// The concatenation returned starts the next branch and is empty.
//
// This assumes the parser is currently positioned at `|` and will advance
// the parser to the character following `|`. Takes ownership of `concat`.
@(private = "file")
parser_i_push_alternate :: proc(self: ^Parser_I, concat: Concat) -> (next: Concat, err: Ast_Error) {
	concat := concat
	// Callers dispatch here only at this character.
	assert(parser_i_char(self) == '|')
	concat.span.end = self.parser.pos
	parser_i_push_or_add_alternation(self, concat)
	parser_i_bump(self)
	return {span = parser_i_span(self), asts = make([dynamic]Ast, self.parser.allocator)}, nil
}

// Pushes or adds the given branch of an alternation to the parser's
// internal stack of state. Takes ownership of `concat`.
@(private = "file")
parser_i_push_or_add_alternation :: proc(self: ^Parser_I, concat: Concat) {
	a := self.parser.allocator
	stack := &self.parser.stack_group
	if len(stack) > 0 {
		if alts, ok := &stack[len(stack) - 1].(Alternation); ok {
			append(&alts.asts, concat_into_ast(concat, a))
			return
		}
	}
	alt := Alternation {
		span = {concat.span.start, self.parser.pos},
		asts = make([dynamic]Ast, a),
	}
	append(&alt.asts, concat_into_ast(concat, a))
	append(stack, alt)
}

// Parse and push a group AST (and its parent concatenation) on to the
// parser's internal stack. Return a fresh concatenation corresponding
// to the group's sub-AST.
//
// If a set of flags was found (with no group), then the concatenation
// is returned with that set of flags added.
//
// This assumes that the parser is currently positioned on the opening
// parenthesis. It advances the parser to the character at the start
// of the sub-expression (or adjoining expression).
//
// If there was a problem parsing the start of the group, then an error
// is returned. Takes ownership of `concat`.
@(private = "file")
parser_i_push_group :: proc(self: ^Parser_I, concat: Concat) -> (next: Concat, err: Ast_Error) {
	concat := concat
	a := self.parser.allocator
	// Callers dispatch here only at this character.
	assert(parser_i_char(self) == '(')
	defer if err != nil {
		concat_destroy(&concat, a)
	}
	group_or_flags := parser_i_parse_group(self) or_return
	switch &x in group_or_flags {
	case Set_Flags:
		if v, ok := ast_flags_flag_state(&x.flags, .Ignore_Whitespace); ok {
			self.parser.ignore_whitespace = v
		}
		append(&concat.asts, new_clone(x, a))
		return concat, nil
	case Group:
		append(
			&self.parser.stack_group,
			Group_State_Group{concat = concat, group = x, ignore_whitespace = self.parser.ignore_whitespace},
		)
		if f := group_flags(&x); f != nil {
			if v, ok := ast_flags_flag_state(f, .Ignore_Whitespace); ok {
				self.parser.ignore_whitespace = v
			}
		}
		return {span = parser_i_span(self), asts = make([dynamic]Ast, a)}, nil
	}
	return concat, nil
}

// Pop a group AST from the parser's internal stack and set the group's
// AST to the given concatenation. Return the concatenation containing
// the group.
//
// This assumes that the parser is currently positioned on the closing
// parenthesis and advances the parser to the character following the `)`.
//
// If no such group could be popped, then an unopened group error is
// returned. Takes ownership of `group_concat`.
@(private = "file")
parser_i_pop_group :: proc(self: ^Parser_I, group_concat: Concat) -> (prior: Concat, err: Ast_Error) {
	group_concat := group_concat
	a := self.parser.allocator
	// Callers dispatch here only at this character.
	assert(parser_i_char(self) == ')')
	stack := &self.parser.stack_group
	prior_concat: Concat
	group: Group
	ignore_whitespace: bool
	alt: Maybe(Alternation)
	defer if err != nil {
		concat_destroy(&group_concat, a)
	}
	top, has_top := pop_safe(stack)
	if !has_top {
		return {}, parser_i_error(self, parser_i_span_char(self), Ast_Error_Kind_Group_Unopened{})
	}
	switch &s in top {
	case Group_State_Group:
		prior_concat, group, ignore_whitespace = s.concat, s.group, s.ignore_whitespace
	case Alternation:
		below, has_below := pop_safe(stack)
		g, is_group := below.(Group_State_Group)
		if !has_below || !is_group {
			group_state_destroy(&below, a)
			alternation_destroy(&s, a)
			return {}, parser_i_error(self, parser_i_span_char(self), Ast_Error_Kind_Group_Unopened{})
		}
		prior_concat, group, ignore_whitespace, alt = g.concat, g.group, g.ignore_whitespace, s
	}
	self.parser.ignore_whitespace = ignore_whitespace
	group_concat.span.end = self.parser.pos
	parser_i_bump(self)
	group.span.end = self.parser.pos
	// The group's empty AST goes, but its box stays.
	ast_destroy(group.ast, a)
	if x, ok := alt.?; ok {
		x.span.end = group_concat.span.end
		append(&x.asts, concat_into_ast(group_concat, a))
		group.ast^ = alternation_into_ast(x, a)
	} else {
		group.ast^ = concat_into_ast(group_concat, a)
	}
	append(&prior_concat.asts, new_clone(group, a))
	return prior_concat, nil
}

// Pop the last state from the parser's internal stack, if it exists, and
// add the given concatenation to it. There either must be no state or a
// single alternation item on the stack. Any other scenario produces an
// error.
//
// This assumes that the parser has advanced to the end. Takes ownership of
// `concat`.
@(private = "file")
parser_i_pop_group_end :: proc(self: ^Parser_I, concat: Concat) -> (result: Ast, err: Ast_Error) {
	concat := concat
	a := self.parser.allocator
	concat.span.end = self.parser.pos
	stack := &self.parser.stack_group
	ast_: Ast
	top, has_top := pop_safe(stack)
	if !has_top {
		ast_ = concat_into_ast(concat, a)
	} else {
		switch &s in top {
		case Alternation:
			s.span.end = self.parser.pos
			append(&s.asts, concat_into_ast(concat, a))
			ast_ = new_clone(s, a)
		case Group_State_Group:
			err = parser_i_error(self, s.group.span, Ast_Error_Kind_Group_Unclosed{})
			group_state_destroy(&top, a)
			concat_destroy(&concat, a)
			return {}, err
		}
	}
	// If we try to pop again, there should be nothing.
	next, has_next := pop_safe(stack)
	if !has_next {
		return ast_, nil
	}
	switch &s in next {
	case Alternation:
		// This case can't happen because the only way we can be here is if
		// there were two `Alternation`s adjacent in the parser's stack, which
		// we guarantee to never happen because we never push an `Alternation`
		// if one is already at the top of the stack. This drops the frame and
		// keeps the tree.
		group_state_destroy(&next, a)
		return ast_, nil
	case Group_State_Group:
		err = parser_i_error(self, s.group.span, Ast_Error_Kind_Group_Unclosed{})
		group_state_destroy(&next, a)
		ast_destroy(&ast_, a)
		return {}, err
	}
	return ast_, nil
}

// Parse the opening of a character class and push the current class
// parsing context onto the parser's stack. This assumes that the parser
// is positioned at an opening `[`. The given union should correspond to
// the union of set items built up before seeing the `[`.
//
// If there was a problem parsing the opening of the class, then an error
// is returned. Otherwise, a new union of set items for the class is
// returned (which may be populated with either a `]` or a `-`). Takes
// ownership of `parent_union`.
@(private = "file")
parser_i_push_class_open :: proc(
	self: ^Parser_I,
	parent_union: Class_Set_Union,
) -> (
	nested: Class_Set_Union,
	err: Ast_Error,
) {
	parent_union := parent_union
	// Callers dispatch here only at this character.
	assert(parser_i_char(self) == '[')

	nested_set, nested_union, open_err := parser_i_parse_set_class_open(self)
	if open_err != nil {
		class_set_union_destroy(&parent_union, self.parser.allocator)
		return {}, open_err
	}
	append(&self.parser.stack_class, Class_State_Open{union_ = parent_union, set = nested_set})
	return nested_union, nil
}

// Parse the end of a character class set and pop the character class
// parser stack. The union given corresponds to the last union built
// before seeing the closing `]`. The union returned corresponds to the
// parent character class set with the nested class added to it.
//
// This assumes that the parser is positioned at a `]` and will advance
// the parser to the byte immediately following the `]`.
//
// If the stack is empty after popping, then this returns the final
// "top-level" character class AST (where a "top-level" character class
// is one that is not nested inside any other character class).
//
// If there is no corresponding opening bracket on the parser's stack,
// then an error is returned. Takes ownership of `nested_union`.
@(private = "file")
parser_i_pop_class :: proc(
	self: ^Parser_I,
	nested_union: Class_Set_Union,
) -> (
	result: Either(Class_Set_Union, Class_Bracketed),
	err: Ast_Error,
) {
	a := self.parser.allocator
	// Callers dispatch here only at this character.
	assert(parser_i_char(self) == ']')

	item := Class_Set(Class_Set_Item(class_set_union_into_item(nested_union)))
	prevset := parser_i_pop_class_op(self, item)
	stack := &self.parser.stack_class
	top, has_top := pop_safe(stack)
	if !has_top {
		// We can never observe an empty stack:
		//
		// 1) We are guaranteed to start with a non-empty stack since
		//    the character class parser is only initiated when it sees
		//    a `[`.
		// 2) If we ever observe an empty stack while popping after
		//    seeing a `]`, then we signal the character class parser
		//    to terminate.
		//
		// This reports the class as unclosed.
		class_set_destroy(&prevset, a)
		return {}, parser_i_error(self, parser_i_span(self), Ast_Error_Kind_Class_Unclosed{})
	}
	switch &s in top {
	case Class_State_Op:
		// This case is impossible since we already popped the Op state if one
		// exists above. Namely, every push to the class parser stack is guarded
		// by whether an existing Op is already on the top of the stack. If it
		// is, the existing Op is modified. That is, the stack can never have
		// consecutive Op states.
		//
		// This reports the class as unclosed.
		class_state_destroy(&top, a)
		class_set_destroy(&prevset, a)
		return {}, parser_i_error(self, parser_i_span(self), Ast_Error_Kind_Class_Unclosed{})
	case Class_State_Open:
		parser_i_bump(self)
		s.set.span.end = self.parser.pos
		class_set_destroy(&s.set.kind, a)
		s.set.kind = prevset
		if len(stack) == 0 {
			class_set_union_destroy(&s.union_, a)
			return s.set, nil
		}
		class_set_union_push(&s.union_, new_clone(s.set, a))
		return s.union_, nil
	}
	return {}, nil
}

// Return an "unclosed class" error whose span points to the most
// recently opened class.
//
// This should only be called while parsing a character class.
@(private = "file")
parser_i_unclosed_class_error :: proc(self: ^Parser_I) -> Ast_Error {
	#reverse for &state in self.parser.stack_class {
		if open, ok := &state.(Class_State_Open); ok {
			return parser_i_error(self, open.set.span, Ast_Error_Kind_Class_Unclosed{})
		}
	}
	// We are guaranteed to have a non-empty stack with at least
	// one open bracket, so we should never get here.
	//
	// This points at the current position.
	return parser_i_error(self, parser_i_span(self), Ast_Error_Kind_Class_Unclosed{})
}

// Push the current set of class items on to the class parser's stack as
// the left hand side of the given operator.
//
// A fresh set union is returned, which should be used to build the right
// hand side of this operator. Takes ownership of `next_union`.
@(private = "file")
parser_i_push_class_op :: proc(
	self: ^Parser_I,
	next_kind: Class_Set_Binary_Op_Kind,
	next_union: Class_Set_Union,
) -> Class_Set_Union {
	item := Class_Set(Class_Set_Item(class_set_union_into_item(next_union)))
	new_lhs := parser_i_pop_class_op(self, item)
	append(&self.parser.stack_class, Class_State_Op{kind = next_kind, lhs = new_lhs})
	return Class_Set_Union{span = parser_i_span(self), items = make([dynamic]Class_Set_Item, self.parser.allocator)}
}

// Pop a character class set from the character class parser stack. If the
// top of the stack is just an item (not an operation), then return the
// given set unchanged. If the top of the stack is an operation, then the
// given set will be used as the rhs of the operation on the top of the
// stack. In that case, the binary operation is returned as a set. Takes
// ownership of `rhs`.
@(private = "file")
parser_i_pop_class_op :: proc(self: ^Parser_I, rhs: Class_Set) -> Class_Set {
	rhs := rhs
	a := self.parser.allocator
	stack := &self.parser.stack_class
	top, has_top := pop_safe(stack)
	if !has_top {
		// A class is open whenever this runs, so the stack is never empty.
		return rhs
	}
	op, ok := top.(Class_State_Op)
	if !ok {
		append(stack, top)
		return rhs
	}
	return Class_Set_Binary_Op {
		span = {class_set_span(&op.lhs).start, class_set_span(&rhs).end},
		kind = op.kind,
		lhs = new_clone(op.lhs, a),
		rhs = new_clone(rhs, a),
	}
}

// Parse the regular expression into an abstract syntax tree.
@(private = "file")
parser_i_parse :: proc(self: ^Parser_I) -> (ast_: Ast, err: Ast_Error) {
	wc := parser_i_parse_with_comments(self) or_return
	support.destroy_list(&wc.comments, comment_destroy, self.parser.allocator)
	return wc.ast, nil
}

// Parse the regular expression and return an abstract syntax tree with
// all of the comments found in the pattern.
@(private = "file")
parser_i_parse_with_comments :: proc(self: ^Parser_I) -> (wc: With_Comments, err: Ast_Error) {
	// Reset before reading parser state so a parser can be reused.
	parse_parser_reset(self.parser)
	a := self.parser.allocator
	concat := Concat {
		span = parser_i_span(self),
		asts = make([dynamic]Ast, a),
	}
	for {
		parser_i_bump_space(self)
		if parser_i_is_eof(self) {
			break
		}
		switch parser_i_char(self) {
		case '(':
			concat = parser_i_push_group(self, concat) or_return
		case ')':
			concat = parser_i_pop_group(self, concat) or_return
		case '|':
			concat = parser_i_push_alternate(self, concat) or_return
		case '[':
			class, class_err := parser_i_parse_set_class(self)
			if class_err != nil {
				concat_destroy(&concat, a)
				return {}, class_err
			}
			append(&concat.asts, new_clone(class, a))
		case '?':
			concat = parser_i_parse_uncounted_repetition(self, concat, Repetition_Kind_Zero_Or_One{}) or_return
		case '*':
			concat = parser_i_parse_uncounted_repetition(self, concat, Repetition_Kind_Zero_Or_More{}) or_return
		case '+':
			concat = parser_i_parse_uncounted_repetition(self, concat, Repetition_Kind_One_Or_More{}) or_return
		case '{':
			concat = parser_i_parse_counted_repetition(self, concat) or_return
		case:
			prim, prim_err := parser_i_parse_primitive(self)
			if prim_err != nil {
				concat_destroy(&concat, a)
				return {}, prim_err
			}
			append(&concat.asts, primitive_into_ast(prim, a))
		}
	}
	ast_ := parser_i_pop_group_end(self, concat) or_return
	if limit_err := nest_limiter_check(Nest_Limiter{p = self}, &ast_); limit_err != nil {
		ast_destroy(&ast_, a)
		return {}, limit_err
	}
	comments := self.parser.comments
	self.parser.comments = make([dynamic]Comment, a)
	return {ast = ast_, comments = comments}, nil
}

// Parses an uncounted repetition operation. An uncounted repetition
// operator includes ?, * and +, but does not include the {m,n} syntax.
// The given `kind` should correspond to the operator observed by the
// caller.
//
// This assumes that the parser is currently positioned at the repetition
// operator and advances the parser to the first character after the
// operator. (Note that the operator may include a single additional `?`,
// which makes the operator ungreedy.)
//
// The caller should include the concatenation that is being built. The
// concatenation returned includes the repetition operator applied to the
// last expression in the given concatenation. Takes ownership of `concat`.
@(private = "file")
parser_i_parse_uncounted_repetition :: proc(
	self: ^Parser_I,
	concat: Concat,
	kind: Repetition_Kind,
) -> (
	next: Concat,
	err: Ast_Error,
) {
	concat := concat
	a := self.parser.allocator
	// Callers dispatch here only at this character.
	assert(parser_i_char(self) == '?' || parser_i_char(self) == '*' || parser_i_char(self) == '+')
	op_start := self.parser.pos
	ast_, has_ast := pop_safe(&concat.asts)
	defer if err != nil {
		ast_destroy(&ast_, a)
		concat_destroy(&concat, a)
	}
	if !has_ast {
		return {}, parser_i_error(self, parser_i_span(self), Ast_Error_Kind_Repetition_Missing{})
	}
	#partial switch _ in ast_ {
	case Ast_Empty, ^Set_Flags:
		return {}, parser_i_error(self, parser_i_span(self), Ast_Error_Kind_Repetition_Missing{})
	}
	greedy := true
	if parser_i_bump(self) && parser_i_char(self) == '?' {
		greedy = false
		parser_i_bump(self)
	}
	rep := Ast_Repetition {
		span = ast_span_with_end(ast_span(&ast_)^, self.parser.pos),
		op = {span = {op_start, self.parser.pos}, kind = kind},
		greedy = greedy,
		ast = new_clone(ast_, a),
	}
	append(&concat.asts, new_clone(rep, a))
	return concat, nil
}

// Parses a counted repetition operation. A counted repetition operator
// corresponds to the {m,n} syntax, and does not include the ?, * or +
// operators.
//
// This assumes that the parser is currently positioned at the opening `{`
// and advances the parser to the first character after the operator.
// (Note that the operator may include a single additional `?`, which
// makes the operator ungreedy.)
//
// The caller should include the concatenation that is being built. The
// concatenation returned includes the repetition operator applied to the
// last expression in the given concatenation. Takes ownership of `concat`.
@(private = "file")
parser_i_parse_counted_repetition :: proc(self: ^Parser_I, concat: Concat) -> (next: Concat, err: Ast_Error) {
	concat := concat
	a := self.parser.allocator
	// Callers dispatch here only at this character.
	assert(parser_i_char(self) == '{')
	start := self.parser.pos
	ast_, has_ast := pop_safe(&concat.asts)
	defer if err != nil {
		ast_destroy(&ast_, a)
		concat_destroy(&concat, a)
	}
	if !has_ast {
		return {}, parser_i_error(self, parser_i_span(self), Ast_Error_Kind_Repetition_Missing{})
	}
	#partial switch _ in ast_ {
	case Ast_Empty, ^Set_Flags:
		return {}, parser_i_error(self, parser_i_span(self), Ast_Error_Kind_Repetition_Missing{})
	}
	if !parser_i_bump_and_bump_space(self) {
		return {}, parser_i_error(self, {start, self.parser.pos}, Ast_Error_Kind_Repetition_Count_Unclosed{})
	}
	count_start, count_start_err := specialize_err(
		parser_i_parse_decimal(self),
		Ast_Error_Kind_Decimal_Empty{},
		Ast_Error_Kind_Repetition_Count_Decimal_Empty{},
	)
	if parser_i_is_eof(self) {
		return {}, parser_i_error(self, {start, self.parser.pos}, Ast_Error_Kind_Repetition_Count_Unclosed{})
	}
	range: Repetition_Range
	if parser_i_char(self) == ',' {
		if !parser_i_bump_and_bump_space(self) {
			return {}, parser_i_error(self, {start, self.parser.pos}, Ast_Error_Kind_Repetition_Count_Unclosed{})
		}
		if parser_i_char(self) != '}' {
			// `count_start` is 0 where the minimum may be left out.
			if count_start_err != nil {
				_, empty := count_start_err.kind.(Ast_Error_Kind_Repetition_Count_Decimal_Empty)
				if !empty || !self.parser.empty_min_range {
					return {}, count_start_err
				}
			}
			count_end := specialize_err(
				parser_i_parse_decimal(self),
				Ast_Error_Kind_Decimal_Empty{},
				Ast_Error_Kind_Repetition_Count_Decimal_Empty{},
			) or_return
			range = Repetition_Range_Bounded{count_start, count_end}
		} else {
			if count_start_err != nil {
				return {}, count_start_err
			}
			range = Repetition_Range_At_Least(count_start)
		}
	} else {
		if count_start_err != nil {
			return {}, count_start_err
		}
		range = Repetition_Range_Exactly(count_start)
	}

	if parser_i_is_eof(self) || parser_i_char(self) != '}' {
		return {}, parser_i_error(self, {start, self.parser.pos}, Ast_Error_Kind_Repetition_Count_Unclosed{})
	}

	greedy := true
	if parser_i_bump_and_bump_space(self) && parser_i_char(self) == '?' {
		greedy = false
		parser_i_bump(self)
	}

	op_span := Ast_Span{start, self.parser.pos}
	if !repetition_range_is_valid(&range) {
		return {}, parser_i_error(self, op_span, Ast_Error_Kind_Repetition_Count_Invalid{})
	}
	rep := Ast_Repetition {
		span = ast_span_with_end(ast_span(&ast_)^, self.parser.pos),
		op = {span = op_span, kind = range},
		greedy = greedy,
		ast = new_clone(ast_, a),
	}
	append(&concat.asts, new_clone(rep, a))
	return concat, nil
}

// Parse a group (which contains a sub-expression) or a set of flags.
//
// If a group was found, then it is returned with an empty AST. If a set
// of flags is found, then that set is returned.
//
// The parser should be positioned at the opening parenthesis.
//
// This advances the parser to the character before the start of the
// sub-expression (in the case of a group) or to the closing parenthesis
// immediately following the set of flags.
//
// # Errors
//
// If flags are given and incorrectly specified, then a corresponding
// error is returned.
//
// If a capture name is given and it is incorrectly specified, then a
// corresponding error is returned.
@(private = "file")
parser_i_parse_group :: proc(self: ^Parser_I) -> (result: Either(Set_Flags, Group), err: Ast_Error) {
	a := self.parser.allocator
	// Callers dispatch here only at this character.
	assert(parser_i_char(self) == '(')
	open_span := parser_i_span_char(self)
	parser_i_bump(self)
	parser_i_bump_space(self)
	if parser_i_is_lookaround_prefix(self) {
		return {}, parser_i_error(self, {open_span.start, parser_i_span(self).end}, Ast_Error_Kind_Unsupported_Look_Around{})
	}
	inner_span := parser_i_span(self)
	starts_with_p := true
	named := parser_i_bump_if(self, "?P<")
	if !named {
		starts_with_p = false
		named = parser_i_bump_if(self, "?<")
	}
	if named {
		capture_index := parser_i_next_capture_index(self, open_span) or_return
		name := parser_i_parse_capture_name(self, capture_index) or_return
		return Group {
				span = open_span,
				kind = Group_Kind_Capture_Name{starts_with_p = starts_with_p, name = name},
				ast = new_clone(ast_empty(parser_i_span(self), a), a),
			},
			nil
	}
	if parser_i_bump_if(self, "?") {
		if parser_i_is_eof(self) {
			return {}, parser_i_error(self, open_span, Ast_Error_Kind_Group_Unclosed{})
		}
		flags := parser_i_parse_flags(self) or_return
		char_end := parser_i_char(self)
		parser_i_bump(self)
		if char_end == ')' {
			// We don't allow empty flags, e.g., `(?)`. We instead
			// interpret it as a repetition operator missing its argument.
			if len(flags.items) == 0 {
				ast_flags_destroy(&flags, a)
				return {}, parser_i_error(self, inner_span, Ast_Error_Kind_Repetition_Missing{})
			}
			return Set_Flags{span = {open_span.start, self.parser.pos}, flags = flags}, nil
		}
		// `parser_i_parse_flags` stops only at ':' or ')'.
		assert(char_end == ':')
		return Group{span = open_span, kind = flags, ast = new_clone(ast_empty(parser_i_span(self), a), a)}, nil
	}
	capture_index := parser_i_next_capture_index(self, open_span) or_return
	return Group{span = open_span, kind = capture_index, ast = new_clone(ast_empty(parser_i_span(self), a), a)}, nil
}

// Parses a capture group name. Assumes that the parser is positioned at
// the first character in the name following the opening `<` (and may
// possibly be EOF). This advances the parser to the first character
// following the closing `>`.
//
// The caller must provide the capture index of the group for this name.
@(private = "file")
parser_i_parse_capture_name :: proc(self: ^Parser_I, capture_index: u32) -> (name: Capture_Name, err: Ast_Error) {
	if parser_i_is_eof(self) {
		return {}, parser_i_error(self, parser_i_span(self), Ast_Error_Kind_Group_Name_Unexpected_Eof{})
	}
	start := self.parser.pos
	for parser_i_char(self) != '>' {
		if !is_capture_char(parser_i_char(self), self.parser.pos == start) {
			return {}, parser_i_error(self, parser_i_span_char(self), Ast_Error_Kind_Group_Name_Invalid{})
		}
		if !parser_i_bump(self) {
			break
		}
	}
	end := self.parser.pos
	if parser_i_is_eof(self) {
		return {}, parser_i_error(self, parser_i_span(self), Ast_Error_Kind_Group_Name_Unexpected_Eof{})
	}
	// The loop above stops only at this character.
	assert(parser_i_char(self) == '>')
	parser_i_bump(self)
	text := self.pattern[start.offset:end.offset]
	if len(text) == 0 {
		return {}, parser_i_error(self, {start, start}, Ast_Error_Kind_Group_Name_Empty{})
	}
	capname := Capture_Name {
		span  = {start, end},
		name  = strings.clone(text, self.parser.allocator),
		index = capture_index,
	}
	if add_err := parser_i_add_capture_name(self, &capname); add_err != nil {
		capture_name_destroy(&capname, self.parser.allocator)
		return {}, add_err
	}
	return capname, nil
}

// Parse a sequence of flags starting at the current character.
//
// This advances the parser to the character immediately following the
// flags, which is guaranteed to be either `:` or `)`.
//
// # Errors
//
// If any flags are duplicated, then an error is returned.
//
// If the negation operator is used more than once, then an error is
// returned.
//
// If no flags could be found or if the negation operation is not followed
// by any flags, then an error is returned.
@(private = "file")
parser_i_parse_flags :: proc(self: ^Parser_I) -> (result: Ast_Flags, err: Ast_Error) {
	a := self.parser.allocator
	flags := Ast_Flags {
		span  = parser_i_span(self),
		items = make([dynamic]Flags_Item, a),
	}
	defer if err != nil {
		ast_flags_destroy(&flags, a)
	}
	last_was_negation: Maybe(Ast_Span)
	for parser_i_char(self) != ':' && parser_i_char(self) != ')' {
		if parser_i_char(self) == '-' {
			last_was_negation = parser_i_span_char(self)
			item := Flags_Item{parser_i_span_char(self), Flags_Item_Kind_Negation{}}
			if i, duplicate := ast_flags_add_item(&flags, item); duplicate {
				return {}, parser_i_error(self, parser_i_span_char(self), Ast_Error_Kind_Flag_Repeated_Negation{original = flags.items[i].span})
			}
		} else {
			last_was_negation = nil
			item_span := parser_i_span_char(self)
			flag := parser_i_parse_flag(self) or_return
			if i, duplicate := ast_flags_add_item(&flags, {item_span, flag}); duplicate {
				return {}, parser_i_error(self, parser_i_span_char(self), Ast_Error_Kind_Flag_Duplicate{original = flags.items[i].span})
			}
		}
		if !parser_i_bump(self) {
			return {}, parser_i_error(self, parser_i_span(self), Ast_Error_Kind_Flag_Unexpected_Eof{})
		}
	}
	if span, ok := last_was_negation.?; ok {
		return {}, parser_i_error(self, span, Ast_Error_Kind_Flag_Dangling_Negation{})
	}
	flags.span.end = self.parser.pos
	return flags, nil
}

// Parse the current character as a flag. Do not advance the parser.
//
// # Errors
//
// If the flag is not recognized, then an error is returned.
@(private = "file")
parser_i_parse_flag :: proc(self: ^Parser_I) -> (flag: Flag, err: Ast_Error) {
	switch parser_i_char(self) {
	case 'i':
		return .Case_Insensitive, nil
	case 'm':
		return .Multi_Line, nil
	case 's':
		return .Dot_Matches_New_Line, nil
	case 'U':
		return .Swap_Greed, nil
	case 'u':
		return .Unicode, nil
	case 'R':
		return .CRLF, nil
	case 'x':
		return .Ignore_Whitespace, nil
	case:
		return {}, parser_i_error(self, parser_i_span_char(self), Ast_Error_Kind_Flag_Unrecognized{})
	}
}

// Parse a primitive AST. e.g., A literal, non-set character class or
// assertion.
//
// This assumes that the parser expects a primitive at the current
// location. i.e., All other non-primitive cases have been handled.
// For example, if the parser's position is at `|`, then `|` will be
// treated as a literal (e.g., inside a character class).
//
// This advances the parser to the first character immediately following
// the primitive.
@(private = "file")
parser_i_parse_primitive :: proc(self: ^Parser_I) -> (prim: Primitive, err: Ast_Error) {
	c := parser_i_char(self)
	if c == '\\' {
		return parser_i_parse_escape(self)
	}
	span := parser_i_span_char(self)
	parser_i_bump(self)
	switch c {
	case '.':
		return span, nil
	case '^':
		return Assertion{span = span, kind = .Start_Line}, nil
	case '$':
		return Assertion{span = span, kind = .End_Line}, nil
	case:
		return Ast_Literal{span = span, kind = Literal_Kind_Verbatim{}, c = c}, nil
	}
}

// Parse an escape sequence as a primitive AST.
//
// This assumes the parser is positioned at the start of the escape
// sequence, i.e., `\`. It advances the parser to the first position
// immediately following the escape sequence.
@(private = "file")
parser_i_parse_escape :: proc(self: ^Parser_I) -> (prim: Primitive, err: Ast_Error) {
	// Callers dispatch here only at this character.
	assert(parser_i_char(self) == '\\')
	start := self.parser.pos
	if !parser_i_bump(self) {
		return {}, parser_i_error(self, {start, self.parser.pos}, Ast_Error_Kind_Escape_Unexpected_Eof{})
	}
	c := parser_i_char(self)
	// Put some of the more complicated routines into helpers.
	switch c {
	case '0' ..= '7':
		if !self.parser.octal {
			return {}, parser_i_error(self, {start, parser_i_span_char(self).end}, Ast_Error_Kind_Unsupported_Backreference{})
		}
		lit := parser_i_parse_octal(self)
		lit.span.start = start
		return lit, nil
	case '8' ..= '9':
		// With octal on, these fall through to the one letter sequences below.
		if !self.parser.octal {
			return {}, parser_i_error(self, {start, parser_i_span_char(self).end}, Ast_Error_Kind_Unsupported_Backreference{})
		}
	case 'x', 'u', 'U':
		lit := parser_i_parse_hex(self) or_return
		lit.span.start = start
		return lit, nil
	case 'p', 'P':
		cls := parser_i_parse_unicode_class(self) or_return
		cls.span.start = start
		return cls, nil
	case 'd', 's', 'w', 'D', 'S', 'W':
		cls := parser_i_parse_perl_class(self)
		cls.span.start = start
		return cls, nil
	}

	// Handle all of the one letter sequences inline.
	parser_i_bump(self)
	span := Ast_Span{start, self.parser.pos}
	if is_meta_character(c) {
		return Ast_Literal{span = span, kind = Literal_Kind_Meta{}, c = c}, nil
	}
	if is_escapeable_character(c) {
		return Ast_Literal{span = span, kind = Literal_Kind_Superfluous{}, c = c}, nil
	}
	switch c {
	case 'a':
		return Ast_Literal{span = span, kind = Special_Literal_Kind.Bell, c = '\x07'}, nil
	case 'f':
		return Ast_Literal{span = span, kind = Special_Literal_Kind.Form_Feed, c = '\x0C'}, nil
	case 't':
		return Ast_Literal{span = span, kind = Special_Literal_Kind.Tab, c = '\t'}, nil
	case 'n':
		return Ast_Literal{span = span, kind = Special_Literal_Kind.Line_Feed, c = '\n'}, nil
	case 'r':
		return Ast_Literal{span = span, kind = Special_Literal_Kind.Carriage_Return, c = '\r'}, nil
	case 'v':
		return Ast_Literal{span = span, kind = Special_Literal_Kind.Vertical_Tab, c = '\x0B'}, nil
	case 'A':
		return Assertion{span = span, kind = .Start_Text}, nil
	case 'z':
		return Assertion{span = span, kind = .End_Text}, nil
	case 'b':
		wb := Assertion{span, .Word_Boundary}
		// After a \b, we "try" to parse things like \b{start} for
		// special word boundary assertions.
		if !parser_i_is_eof(self) && parser_i_char(self) == '{' {
			special := parser_i_maybe_parse_special_word_boundary(self, start) or_return
			if kind, ok := special.?; ok {
				wb.kind = kind
				wb.span.end = self.parser.pos
			}
		}
		return wb, nil
	case 'B':
		return Assertion{span = span, kind = .Not_Word_Boundary}, nil
	case '<':
		return Assertion{span = span, kind = .Word_Boundary_Start_Angle}, nil
	case '>':
		return Assertion{span = span, kind = .Word_Boundary_End_Angle}, nil
	case:
		return {}, parser_i_error(self, span, Ast_Error_Kind_Escape_Unrecognized{})
	}
}

// Attempt to parse a specialty word boundary. That is, `\b{start}`,
// `\b{end}`, `\b{start-half}` or `\b{end-half}`.
//
// This is similar to `parser_i_maybe_parse_ascii_class` in that, in most cases,
// if it fails it will just return nil with no error. This is done because
// `\b{5}` is a valid expression and we want to let that be parsed by the
// existing counted repetition parsing code. (I thought about just invoking the
// counted repetition code from here, but it seemed a little ham-fisted.)
//
// Unlike `parser_i_maybe_parse_ascii_class` though, this can return an error.
// Namely, if we definitely know it isn't a counted repetition, then we return
// an error specific to the specialty word boundaries.
//
// This assumes the parser is positioned at a `{` immediately following a `\b`.
// When nil is returned, the parser is returned to the position at which it
// started: pointing at a `{`.
//
// The position given should correspond to the start of the `\b`.
@(private = "file")
parser_i_maybe_parse_special_word_boundary :: proc(
	self: ^Parser_I,
	wb_start: Position,
) -> (
	kind: Maybe(Assertion_Kind),
	err: Ast_Error,
) {
	// Callers dispatch here only at this character.
	assert(parser_i_char(self) == '{')

	is_valid_char :: proc(c_: rune) -> bool {
		switch c_ {
		case 'A' ..= 'Z', 'a' ..= 'z', '-':
			return true
		}
		return false
	}
	start := self.parser.pos
	if !parser_i_bump_and_bump_space(self) {
		return nil, parser_i_error(
			self,
			Ast_Span{wb_start, self.parser.pos},
			Ast_Error_Kind_Special_Word_Or_Repetition_Unexpected_Eof{},
		)
	}
	start_contents := self.parser.pos
	// This is one of the critical bits: if the first non-whitespace
	// character isn't in [-A-Za-z] (i.e., this can't be a special word
	// boundary), then we bail and let the counted repetition parser deal
	// with this.
	if !is_valid_char(parser_i_char(self)) {
		self.parser.pos = start
		return nil, nil
	}

	// Now collect up our chars until we see a '}'.
	scratch := &self.parser.scratch
	strings.builder_reset(scratch)
	for !parser_i_is_eof(self) && is_valid_char(parser_i_char(self)) {
		strings.write_rune(scratch, parser_i_char(self))
		parser_i_bump_and_bump_space(self)
	}
	if parser_i_is_eof(self) || parser_i_char(self) != '}' {
		return nil, parser_i_error(
			self,
			Ast_Span{start, self.parser.pos},
			Ast_Error_Kind_Special_Word_Boundary_Unclosed{},
		)
	}
	end := self.parser.pos
	parser_i_bump(self)
	switch strings.to_string(scratch^) {
	case "start":
		return .Word_Boundary_Start, nil
	case "end":
		return .Word_Boundary_End, nil
	case "start-half":
		return .Word_Boundary_Start_Half, nil
	case "end-half":
		return .Word_Boundary_End_Half, nil
	case:
		return nil, parser_i_error(
			self,
			Ast_Span{start_contents, end},
			Ast_Error_Kind_Special_Word_Boundary_Unrecognized{},
		)
	}
}

// Parse an octal representation of a Unicode codepoint up to 3 digits
// long. This expects the parser to be positioned at the first octal
// digit and advances the parser to the first character immediately
// following the octal number. This also assumes that parsing octal
// escapes is enabled.
//
// Assuming the preconditions are met, this routine can never fail.
@(private = "file")
parser_i_parse_octal :: proc(self: ^Parser_I) -> Ast_Literal {
	// Callers dispatch here only when octal is on.
	assert(self.parser.octal)
	// Callers dispatch here only at this character.
	assert('0' <= parser_i_char(self) && parser_i_char(self) <= '7')
	start := self.parser.pos
	// Parse up to two more digits.
	for parser_i_bump(self) &&
	    '0' <= parser_i_char(self) &&
	    parser_i_char(self) <= '7' &&
	    self.parser.pos.offset - start.offset <= 2 {
	}
	end := self.parser.pos
	octal := self.pattern[start.offset:end.offset]
	// Parsing the octal never fails since the above guarantees a valid number.
	codepoint, _ := support.parse_int_radix(u32, octal, 8)
	// The max value for 3 digit octal is 0777 = 511 and [0, 511] has no invalid
	// Unicode scalar values.
	c, _ := support.rune_from_u32(codepoint)
	return {span = {start, end}, kind = Literal_Kind_Octal{}, c = c}
}

// Parse a hex representation of a Unicode codepoint. This handles both
// hex notations, i.e., `\xFF` and `\x{FFFF}`. This expects the parser to
// be positioned at the `x`, `u` or `U` prefix. The parser is advanced to
// the first character immediately following the hexadecimal literal.
@(private = "file")
parser_i_parse_hex :: proc(self: ^Parser_I) -> (lit: Ast_Literal, err: Ast_Error) {
	// Callers dispatch here only at this character.
	assert(parser_i_char(self) == 'x' || parser_i_char(self) == 'u' || parser_i_char(self) == 'U')

	hex_kind := Hex_Literal_Kind.Unicode_Long
	switch parser_i_char(self) {
	case 'x':
		hex_kind = .X
	case 'u':
		hex_kind = .Unicode_Short
	}
	if !parser_i_bump_and_bump_space(self) {
		return {}, parser_i_error(self, parser_i_span(self), Ast_Error_Kind_Escape_Unexpected_Eof{})
	}
	if parser_i_char(self) == '{' {
		return parser_i_parse_hex_brace(self, hex_kind)
	}
	return parser_i_parse_hex_digits(self, hex_kind)
}

// Parse an N-digit hex representation of a Unicode codepoint. This
// expects the parser to be positioned at the first digit and will advance
// the parser to the first character immediately following the escape
// sequence.
//
// The number of digits given must be 2 (for `\xNN`), 4 (for `\uNNNN`)
// or 8 (for `\UNNNNNNNN`).
@(private = "file")
parser_i_parse_hex_digits :: proc(self: ^Parser_I, kind: Hex_Literal_Kind) -> (lit: Ast_Literal, err: Ast_Error) {
	scratch := &self.parser.scratch
	strings.builder_reset(scratch)

	start := self.parser.pos
	for i in 0 ..< hex_literal_kind_digits(kind) {
		if i > 0 && !parser_i_bump_and_bump_space(self) {
			return {}, parser_i_error(self, parser_i_span(self), Ast_Error_Kind_Escape_Unexpected_Eof{})
		}
		if !is_hex(parser_i_char(self)) {
			return {}, parser_i_error(self, parser_i_span_char(self), Ast_Error_Kind_Escape_Hex_Invalid_Digit{})
		}
		strings.write_rune(scratch, parser_i_char(self))
	}
	// The final bump just moves the parser past the literal, which may
	// be EOF.
	parser_i_bump_and_bump_space(self)
	end := self.parser.pos
	hex := strings.to_string(scratch^)
	if codepoint, ok := support.parse_int_radix(u32, hex, 16); ok {
		if c, valid := support.rune_from_u32(codepoint); valid {
			return {span = {start, end}, kind = Literal_Kind_Hex_Fixed(kind), c = c}, nil
		}
	}
	return {}, parser_i_error(self, {start, end}, Ast_Error_Kind_Escape_Hex_Invalid{})
}

// Parse a hex representation of any Unicode scalar value. This expects
// the parser to be positioned at the opening brace `{` and will advance
// the parser to the first character following the closing brace `}`.
@(private = "file")
parser_i_parse_hex_brace :: proc(self: ^Parser_I, kind: Hex_Literal_Kind) -> (lit: Ast_Literal, err: Ast_Error) {
	scratch := &self.parser.scratch
	strings.builder_reset(scratch)

	brace_pos := self.parser.pos
	start := parser_i_span_char(self).end
	for parser_i_bump_and_bump_space(self) && parser_i_char(self) != '}' {
		if !is_hex(parser_i_char(self)) {
			return {}, parser_i_error(self, parser_i_span_char(self), Ast_Error_Kind_Escape_Hex_Invalid_Digit{})
		}
		strings.write_rune(scratch, parser_i_char(self))
	}
	if parser_i_is_eof(self) {
		return {}, parser_i_error(self, {brace_pos, self.parser.pos}, Ast_Error_Kind_Escape_Unexpected_Eof{})
	}
	end := self.parser.pos
	hex := strings.to_string(scratch^)
	// The loop above stops only at this character.
	assert(parser_i_char(self) == '}')
	parser_i_bump_and_bump_space(self)

	if len(hex) == 0 {
		return {}, parser_i_error(self, {brace_pos, self.parser.pos}, Ast_Error_Kind_Escape_Hex_Empty{})
	}
	if codepoint, ok := support.parse_int_radix(u32, hex, 16); ok {
		if c, valid := support.rune_from_u32(codepoint); valid {
			return {span = {start, self.parser.pos}, kind = Literal_Kind_Hex_Brace(kind), c = c}, nil
		}
	}
	return {}, parser_i_error(self, {start, end}, Ast_Error_Kind_Escape_Hex_Invalid{})
}

// Parse a decimal number into a u32 while trimming leading and trailing
// whitespace.
//
// This expects the parser to be positioned at the first position where
// a decimal digit could occur. This will advance the parser to the byte
// immediately following the last contiguous decimal digit.
//
// If no decimal digit could be found or if there was a problem parsing
// the complete set of digits into a u32, then an error is returned.
@(private = "file")
parser_i_parse_decimal :: proc(self: ^Parser_I) -> (n: u32, err: Ast_Error) {
	scratch := &self.parser.scratch
	strings.builder_reset(scratch)

	for !parser_i_is_eof(self) && support.is_whitespace(parser_i_char(self)) {
		parser_i_bump(self)
	}
	start := self.parser.pos
	for !parser_i_is_eof(self) && '0' <= parser_i_char(self) && parser_i_char(self) <= '9' {
		strings.write_rune(scratch, parser_i_char(self))
		parser_i_bump_and_bump_space(self)
	}
	span := Ast_Span{start, self.parser.pos}
	for !parser_i_is_eof(self) && support.is_whitespace(parser_i_char(self)) {
		parser_i_bump_and_bump_space(self)
	}
	digits := strings.to_string(scratch^)
	if len(digits) == 0 {
		return 0, parser_i_error(self, span, Ast_Error_Kind_Decimal_Empty{})
	}
	value, ok := support.parse_int_radix(u32, digits, 10)
	if !ok {
		return 0, parser_i_error(self, span, Ast_Error_Kind_Decimal_Invalid{})
	}
	return value, nil
}

// Parse a standard character class consisting primarily of characters or
// character ranges, but can also contain nested character classes of
// any type (sans `.`).
//
// This assumes the parser is positioned at the opening `[`. If parsing
// is successful, then the parser is advanced to the position immediately
// following the closing `]`.
@(private = "file")
parser_i_parse_set_class :: proc(self: ^Parser_I) -> (class: Class_Bracketed, err: Ast_Error) {
	a := self.parser.allocator
	// Callers dispatch here only at this character.
	assert(parser_i_char(self) == '[')

	union_ := Class_Set_Union {
		span  = parser_i_span(self),
		items = make([dynamic]Class_Set_Item, a),
	}
	for {
		parser_i_bump_space(self)
		if parser_i_is_eof(self) {
			err = parser_i_unclosed_class_error(self)
			class_set_union_destroy(&union_, a)
			return {}, err
		}
		c := parser_i_char(self)
		if c == '[' {
			// If we've already parsed the opening bracket, then
			// attempt to treat this as the beginning of an ASCII
			// class. If ASCII class parsing fails, then the parser
			// backs up to `[`.
			if len(self.parser.stack_class) != 0 {
				if cls, ok := parser_i_maybe_parse_ascii_class(self); ok {
					class_set_union_push(&union_, cls)
					continue
				}
			}
			union_ = parser_i_push_class_open(self, union_) or_return
		} else if c == ']' {
			switch x in parser_i_pop_class(self, union_) or_return {
			case Class_Set_Union:
				union_ = x
			case Class_Bracketed:
				return x, nil
			}
		} else if c == '&' && parser_i_peek(self) == '&' {
			bumped := parser_i_bump_if(self, "&&")
			// The peek above saw both characters.
			assert(bumped)
			union_ = parser_i_push_class_op(self, .Intersection, union_)
		} else if c == '-' && parser_i_peek(self) == '-' {
			bumped := parser_i_bump_if(self, "--")
			// The peek above saw both characters.
			assert(bumped)
			union_ = parser_i_push_class_op(self, .Difference, union_)
		} else if c == '~' && parser_i_peek(self) == '~' {
			bumped := parser_i_bump_if(self, "~~")
			// The peek above saw both characters.
			assert(bumped)
			union_ = parser_i_push_class_op(self, .Symmetric_Difference, union_)
		} else {
			item, item_err := parser_i_parse_set_class_range(self)
			if item_err != nil {
				class_set_union_destroy(&union_, a)
				return {}, item_err
			}
			class_set_union_push(&union_, item)
		}
	}
}

// Parse a single primitive item in a character class set. The item to
// be parsed can either be one of a simple literal character, a range
// between two simple literal characters or a "primitive" character
// class like \w or \p{Greek}.
//
// If an invalid escape is found, or if a character class is found where
// a simple literal is expected (e.g., in a range), then an error is
// returned.
@(private = "file")
parser_i_parse_set_class_range :: proc(self: ^Parser_I) -> (item: Class_Set_Item, err: Ast_Error) {
	a := self.parser.allocator
	prim1 := parser_i_parse_set_class_item(self) or_return
	parser_i_bump_space(self)
	if parser_i_is_eof(self) {
		primitive_destroy(&prim1, a)
		return {}, parser_i_unclosed_class_error(self)
	}
	// If the next char isn't a `-`, then we don't have a range.
	// There are two exceptions. If the char after a `-` is a `]`, then
	// `-` is interpreted as a literal `-`. Alternatively, if the char
	// after a `-` is a `-`, then `--` corresponds to a "difference"
	// operation.
	if parser_i_char(self) != '-' || parser_i_peek_space(self) == ']' || parser_i_peek_space(self) == '-' {
		return primitive_into_class_set_item(prim1, self)
	}
	// OK, now we're parsing a range, so bump past the `-` and parse the
	// second half of the range.
	if !parser_i_bump_and_bump_space(self) {
		primitive_destroy(&prim1, a)
		return {}, parser_i_unclosed_class_error(self)
	}
	prim2, prim2_err := parser_i_parse_set_class_item(self)
	if prim2_err != nil {
		primitive_destroy(&prim1, a)
		return {}, prim2_err
	}
	span := Ast_Span{primitive_span(&prim1).start, primitive_span(&prim2).end}
	start, start_err := primitive_into_class_literal(prim1, self)
	if start_err != nil {
		primitive_destroy(&prim2, a)
		return {}, start_err
	}
	end := primitive_into_class_literal(prim2, self) or_return
	range := Class_Set_Range{span, start, end}
	if !class_set_range_is_valid(&range) {
		return {}, parser_i_error(self, range.span, Ast_Error_Kind_Class_Range_Invalid{})
	}
	return range, nil
}

// Parse a single item in a character class as a primitive, where the
// primitive either consists of a verbatim literal or a single escape
// sequence.
//
// This assumes the parser is positioned at the beginning of a primitive,
// and advances the parser to the first position after the primitive if
// successful.
//
// Note that it is the caller's responsibility to report an error if an
// illegal primitive was parsed.
@(private = "file")
parser_i_parse_set_class_item :: proc(self: ^Parser_I) -> (prim: Primitive, err: Ast_Error) {
	if parser_i_char(self) == '\\' {
		return parser_i_parse_escape(self)
	}
	literal := Ast_Literal {
		span = parser_i_span_char(self),
		kind = Literal_Kind_Verbatim{},
		c    = parser_i_char(self),
	}
	parser_i_bump(self)
	return literal, nil
}

// Parses the opening of a character class set. This includes the opening
// bracket along with `^` if present to indicate negation. This also
// starts parsing the opening set of unioned items if applicable, since
// there are special rules applied to certain characters in the opening
// of a character class. For example, `[^]]` is the class of all
// characters not equal to `]`. (`]` would need to be escaped in any other
// position.) Similarly for `-`.
//
// In all cases, the set inside the returned `Class_Bracketed` is an empty
// union. This empty union should be replaced with the actual item when it is
// popped from the parser's stack.
//
// This assumes the parser is positioned at the opening `[` and advances
// the parser to the first non-special byte of the character class.
//
// An error is returned if EOF is found.
@(private = "file")
parser_i_parse_set_class_open :: proc(
	self: ^Parser_I,
) -> (
	set: Class_Bracketed,
	union_: Class_Set_Union,
	err: Ast_Error,
) {
	a := self.parser.allocator
	// Callers dispatch here only at this character.
	assert(parser_i_char(self) == '[')
	start := self.parser.pos
	if !parser_i_bump_and_bump_space(self) {
		return {}, {}, parser_i_error(self, {start, self.parser.pos}, Ast_Error_Kind_Class_Unclosed{})
	}

	negated := false
	if parser_i_char(self) == '^' {
		if !parser_i_bump_and_bump_space(self) {
			return {}, {}, parser_i_error(self, {start, self.parser.pos}, Ast_Error_Kind_Class_Unclosed{})
		}
		negated = true
	}
	// Accept any number of `-` as literal `-`.
	items := Class_Set_Union {
		span  = parser_i_span(self),
		items = make([dynamic]Class_Set_Item, a),
	}
	for parser_i_char(self) == '-' {
		class_set_union_push(
			&items,
			Ast_Literal{span = parser_i_span_char(self), kind = Literal_Kind_Verbatim{}, c = '-'},
		)
		if !parser_i_bump_and_bump_space(self) {
			class_set_union_destroy(&items, a)
			return {}, {}, parser_i_error(self, {start, start}, Ast_Error_Kind_Class_Unclosed{})
		}
	}
	// If `]` is the *first* char in a set, then interpret it as a literal
	// `]`. That is, an empty class is impossible to write.
	if len(items.items) == 0 && parser_i_char(self) == ']' {
		class_set_union_push(
			&items,
			Ast_Literal{span = parser_i_span_char(self), kind = Literal_Kind_Verbatim{}, c = ']'},
		)
		if !parser_i_bump_and_bump_space(self) {
			class_set_union_destroy(&items, a)
			return {}, {}, parser_i_error(self, {start, self.parser.pos}, Ast_Error_Kind_Class_Unclosed{})
		}
	}
	bracketed := Class_Bracketed {
		span    = {start, self.parser.pos},
		negated = negated,
		kind    = class_set_union({span = ast_span_splat(items.span.start), items = make([dynamic]Class_Set_Item, a)}),
	}
	return bracketed, items, nil
}

// Attempt to parse an ASCII character class, e.g., `[:alnum:]`.
//
// This assumes the parser is positioned at the opening `[`.
//
// If no valid ASCII character class could be found, then this does not advance
// the parser and `ok` is false. Otherwise, the parser is advanced to the first
// byte following the closing `]` and the corresponding ASCII class is returned.
@(private = "file")
parser_i_maybe_parse_ascii_class :: proc(self: ^Parser_I) -> (class: Class_Ascii, ok: bool) {
	// ASCII character classes are interesting from a parsing perspective
	// because parsing cannot fail with any interesting error. For example,
	// in order to use an ASCII character class, it must be enclosed in
	// double brackets, e.g., `[[:alnum:]]`. Alternatively, you might think
	// of it as "ASCII character classes have the syntax `[:NAME:]` which
	// can only appear within character brackets." This means that things
	// like `[[:lower:]A]` are legal constructs.
	//
	// However, if one types an incorrect ASCII character class, e.g.,
	// `[[:loower:]]`, then we treat that as a normal nested character
	// class containing the characters `:elorw`. One might argue that we
	// should return an error instead since the repeated colons give away
	// the intent to write an ASCII class. But what if the user typed
	// `[[:lower]]` instead? How can we tell that was intended to be an
	// ASCII class and not just a normal nested class?
	//
	// Reasonable people can probably disagree over this, but for better or
	// worse, we implement semantics that never fails at the expense of better
	// failure modes.
	assert(parser_i_char(self) == '[')
	// If parsing fails, then we back up the parser to this starting point.
	start := self.parser.pos
	defer if !ok {
		self.parser.pos = start
	}
	if !parser_i_bump(self) || parser_i_char(self) != ':' || !parser_i_bump(self) {
		return {}, false
	}
	negated := parser_i_char(self) == '^'
	if negated && !parser_i_bump(self) {
		return {}, false
	}
	name_start := self.parser.pos.offset
	for parser_i_char(self) != ':' && parser_i_bump(self) {
	}
	if parser_i_is_eof(self) {
		return {}, false
	}
	name := self.pattern[name_start:self.parser.pos.offset]
	if !parser_i_bump_if(self, ":]") {
		return {}, false
	}
	kind := class_ascii_kind_from_name(name) or_return
	return {span = {start, self.parser.pos}, kind = kind, negated = negated}, true
}

// Parse a Unicode class in either the single character notation, `\pN`
// or the multi-character bracketed notation, `\p{Greek}`. This assumes
// the parser is positioned at the `p` (or `P` for negation) and will
// advance the parser to the character immediately following the class.
//
// Note that this does not check whether the class name is valid or not.
@(private = "file")
parser_i_parse_unicode_class :: proc(self: ^Parser_I) -> (cls: Ast_Class_Unicode, err: Ast_Error) {
	a := self.parser.allocator
	// Callers dispatch here only at this character.
	assert(parser_i_char(self) == 'p' || parser_i_char(self) == 'P')

	scratch := &self.parser.scratch
	strings.builder_reset(scratch)

	negated := parser_i_char(self) == 'P'
	if !parser_i_bump_and_bump_space(self) {
		return {}, parser_i_error(self, parser_i_span(self), Ast_Error_Kind_Escape_Unexpected_Eof{})
	}
	start: Position
	kind: Class_Unicode_Kind
	if parser_i_char(self) == '{' {
		start = parser_i_span_char(self).end
		for parser_i_bump_and_bump_space(self) && parser_i_char(self) != '}' {
			strings.write_rune(scratch, parser_i_char(self))
		}
		if parser_i_is_eof(self) {
			return {}, parser_i_error(self, parser_i_span(self), Ast_Error_Kind_Escape_Unexpected_Eof{})
		}
		// The loop above stops only at this character.
		assert(parser_i_char(self) == '}')
		parser_i_bump(self)

		name := strings.to_string(scratch^)
		if ne := strings.index(name, "!="); ne >= 0 {
			kind = Class_Unicode_Kind_Named_Value {
				op    = .Not_Equal,
				name  = strings.clone(name[:ne], a),
				value = strings.clone(name[ne + 2:], a),
			}
		} else if colon := strings.index_byte(name, ':'); colon >= 0 {
			kind = Class_Unicode_Kind_Named_Value {
				op    = .Colon,
				name  = strings.clone(name[:colon], a),
				value = strings.clone(name[colon + 1:], a),
			}
		} else if eq := strings.index_byte(name, '='); eq >= 0 {
			kind = Class_Unicode_Kind_Named_Value {
				op    = .Equal,
				name  = strings.clone(name[:eq], a),
				value = strings.clone(name[eq + 1:], a),
			}
		} else {
			kind = strings.clone(name, a)
		}
	} else {
		start = self.parser.pos
		c := parser_i_char(self)
		if c == '\\' {
			return {}, parser_i_error(self, parser_i_span_char(self), Ast_Error_Kind_Unicode_Class_Invalid{})
		}
		parser_i_bump_and_bump_space(self)
		kind = c
	}
	return {span = {start, self.parser.pos}, negated = negated, kind = kind}, nil
}

// Parse a Perl character class, e.g., `\d` or `\W`. This assumes the
// parser is currently at a valid character class name and will be
// advanced to the character immediately following the class.
@(private = "file")
parser_i_parse_perl_class :: proc(self: ^Parser_I) -> Class_Perl {
	c := parser_i_char(self)
	span := parser_i_span_char(self)
	parser_i_bump(self)
	kind := Class_Perl_Kind.Digit
	switch c {
	case 's', 'S':
		kind = .Space
	case 'w', 'W':
		kind = .Word
	}
	return {span = span, kind = kind, negated = c == 'D' || c == 'S' || c == 'W'}
}

// A type that traverses a fully parsed Ast and checks whether its depth
// exceeds the specified nesting limit. If it does, then an error is returned.
@(private)
Nest_Limiter :: struct {
	// The parser that is checking the nest limit.
	p:     ^Parser_I, // Borrowed: valid until the check returns.
	// The current depth while walking an Ast.
	depth: u32,
}

@(private = "file")
nest_limiter_check :: proc(self: Nest_Limiter, ast_: ^Ast) -> Ast_Error {
	_, err := visit(ast_, self, struct {}, Ast_Error)
	return err
}

@(private = "file")
nest_limiter_increment_depth :: proc(self: ^Nest_Limiter, span: ^Ast_Span) -> Ast_Error {
	new_, overflow := intrinsics.overflow_add(self.depth, 1)
	if overflow {
		return parser_i_error(self.p, span^, Ast_Error_Kind(u32(max(u32))))
	}
	limit := self.p.parser.nest_limit
	if new_ > limit {
		return parser_i_error(self.p, span^, Ast_Error_Kind(limit))
	}
	self.depth = new_
	return nil
}

@(private = "file")
nest_limiter_decrement_depth :: proc(self: ^Nest_Limiter) {
	// Assuming the correctness of the visitor, this never drops below 0.
	self.depth = intrinsics.saturating_sub(self.depth, 1)
}

// impl(Visitor)
@(private)
nest_limiter_finish :: proc(self: Nest_Limiter) -> (output: struct{}, err: Ast_Error) {
	return {}, nil
}

// impl(Visitor)
@(private)
nest_limiter_start :: proc(self: ^Nest_Limiter) {
}

// impl(Visitor)
@(private)
nest_limiter_visit_pre :: proc(self: ^Nest_Limiter, ast_: ^Ast) -> Ast_Error {
	switch _ in ast_^ {
	case Ast_Empty, ^Set_Flags, ^Ast_Literal, Ast_Dot, ^Assertion, ^Ast_Class_Unicode, ^Class_Perl:
	// These are all base cases, so we don't increment depth.
	case ^Class_Bracketed, ^Ast_Repetition, ^Group, ^Alternation, ^Concat:
		return nest_limiter_increment_depth(self, ast_span(ast_))
	}
	return nil
}

// impl(Visitor)
@(private)
nest_limiter_visit_post :: proc(self: ^Nest_Limiter, ast_: ^Ast) -> Ast_Error {
	switch _ in ast_^ {
	case Ast_Empty, ^Set_Flags, ^Ast_Literal, Ast_Dot, ^Assertion, ^Ast_Class_Unicode, ^Class_Perl:
	// These are all base cases, so we don't decrement depth.
	case ^Class_Bracketed, ^Ast_Repetition, ^Group, ^Alternation, ^Concat:
		nest_limiter_decrement_depth(self)
	}
	return nil
}

// impl(Visitor)
@(private)
nest_limiter_visit_alternation_in :: proc(self: ^Nest_Limiter) -> Ast_Error {
	return nil
}

// impl(Visitor)
@(private)
nest_limiter_visit_concat_in :: proc(self: ^Nest_Limiter) -> Ast_Error {
	return nil
}

// impl(Visitor)
@(private)
nest_limiter_visit_class_set_item_pre :: proc(self: ^Nest_Limiter, ast_: ^Class_Set_Item) -> Ast_Error {
	switch _ in ast_^ {
	case Ast_Span, Ast_Literal, Class_Set_Range, Class_Ascii, Ast_Class_Unicode, Class_Perl:
	// These are all base cases, so we don't increment depth.
	case ^Class_Bracketed, Class_Set_Union:
		return nest_limiter_increment_depth(self, class_set_item_span(ast_))
	}
	return nil
}

// impl(Visitor)
@(private)
nest_limiter_visit_class_set_item_post :: proc(self: ^Nest_Limiter, ast_: ^Class_Set_Item) -> Ast_Error {
	switch _ in ast_^ {
	case Ast_Span, Ast_Literal, Class_Set_Range, Class_Ascii, Ast_Class_Unicode, Class_Perl:
	// These are all base cases, so we don't decrement depth.
	case ^Class_Bracketed, Class_Set_Union:
		nest_limiter_decrement_depth(self)
	}
	return nil
}

// impl(Visitor)
@(private)
nest_limiter_visit_class_set_binary_op_pre :: proc(self: ^Nest_Limiter, ast_: ^Class_Set_Binary_Op) -> Ast_Error {
	return nest_limiter_increment_depth(self, &ast_.span)
}

// impl(Visitor)
@(private)
nest_limiter_visit_class_set_binary_op_post :: proc(self: ^Nest_Limiter, ast_: ^Class_Set_Binary_Op) -> Ast_Error {
	nest_limiter_decrement_depth(self)
	return nil
}

// impl(Visitor)
@(private)
nest_limiter_visit_class_set_binary_op_in :: proc(self: ^Nest_Limiter, ast_: ^Class_Set_Binary_Op) -> Ast_Error {
	return nil
}

// Turns an error of kind `from` into one of kind `to`, and returns anything
// else as it is. This is used to return clearer error messages when possible.
@(private = "file")
specialize_err :: proc(value: u32, err: Ast_Error, from, to: Ast_Error_Kind) -> (n: u32, new_err: Ast_Error) {
	if err == nil || err.kind != from {
		return value, err
	}
	data := err^
	data.kind = to
	return 0, Ast_Error(new_clone(data, context.temp_allocator))
}
