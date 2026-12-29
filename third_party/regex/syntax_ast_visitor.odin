package mln_third_party_regex

// A visitor sees every node of an `Ast` in depth first order without recursion:
// the stack use is constant, which matters because an `Ast` can be as deep as
// the end user's input makes it. `visit` runs one.
//
// A visitor is a type `X` with these procs. Each is marked `// impl(Visitor)`,
// from which tools/derive_gen writes the groups `visitor_finish`,
// `visitor_start` and so on, and all of them are needed, also those that do
// nothing:
//
//	x_finish :: proc(self: X) -> (output: Output, err: Err)  // takes ownership of self
//	x_start :: proc(self: ^X)
//	x_visit_pre :: proc(self: ^X, ast_: ^Ast) -> Err
//	x_visit_post :: proc(self: ^X, ast_: ^Ast) -> Err
//	x_visit_alternation_in :: proc(self: ^X) -> Err
//	x_visit_concat_in :: proc(self: ^X) -> Err
//	x_visit_class_set_item_pre :: proc(self: ^X, ast_: ^Class_Set_Item) -> Err
//	x_visit_class_set_item_post :: proc(self: ^X, ast_: ^Class_Set_Item) -> Err
//	x_visit_class_set_binary_op_pre :: proc(self: ^X, ast_: ^Class_Set_Binary_Op) -> Err
//	x_visit_class_set_binary_op_post :: proc(self: ^X, ast_: ^Class_Set_Binary_Op) -> Err
//	x_visit_class_set_binary_op_in :: proc(self: ^X, ast_: ^Class_Set_Binary_Op) -> Err
//
// `Output` and `Err` are the type parameters of `visit`. `Err` is nil on
// success.

// Runs `visitor` over every node in the given `Ast`, in constant stack space.
//
// The primary use case is case analysis over an `Ast` without using a stack
// size proportional to the depth of the `Ast`. Heap space proportional to its
// size is used instead.
//
// If the visitor returns an error at any point, then visiting is stopped and
// the error is returned (`finish` is not called).
//
// Takes ownership of `visitor`, which `finish` consumes. The traversal's stacks
// come from `context.allocator` and are freed before it returns.
@(private)
visit :: proc(ast_: ^Ast, visitor: $V, $Output, $Err: typeid) -> (output: Output, err: Err) {
	hv := heap_visitor_make()
	defer heap_visitor_destroy(&hv)
	return heap_visitor_visit(&hv, ast_, visitor, Output, Err)
}

// Visits every item in an `Ast` with constant stack size and a heap size
// proportional to the size of the `Ast`.
@(private = "file")
Heap_Visitor :: struct {
	// A stack of `Ast` nodes. This is roughly analogous to the call stack
	// used in a typical recursive visitor.
	stack:       [dynamic]Heap_Visitor_Stack, // Owned.
	// Similar to the `Ast` stack above, but is used only for character
	// classes. In particular, character classes embed their own mini
	// recursive syntax.
	stack_class: [dynamic]Heap_Visitor_Stack_Class, // Owned.
}

// An `Ast` whose child nodes are being visited, and how far that is.
@(private = "file")
Heap_Visitor_Stack :: struct {
	ast:   ^Ast, // Borrowed: valid until the visit returns.
	frame: Visitor_Frame,
}

// A class node whose child nodes are being visited, and how far that is.
@(private = "file")
Heap_Visitor_Stack_Class :: struct {
	node:  Class_Induct,
	frame: Class_Frame,
}

// Represents a single stack frame while performing structural induction over
// an `Ast`. Every pointer and slice borrows from the tree being visited.
@(private = "file")
Visitor_Frame :: union #no_nil {
	// A stack frame allocated just before descending into a repetition
	// operator's child node.
	^Ast_Repetition,
	// A stack frame allocated just before descending into a group's child
	// node.
	^Group,
	// The stack frame used while visiting every child node of a concatenation
	// of expressions.
	Visitor_Frame_Concat,
	// The stack frame used while visiting every child node of an alternation
	// of expressions.
	Visitor_Frame_Alternation,
}
@(private = "file")
Visitor_Frame_Concat :: struct {
	// The child node we are currently visiting.
	head: ^Ast, // Borrowed: valid until the visit returns.
	// The remaining child nodes to visit (which may be empty).
	tail: []Ast, // Borrowed: valid until the visit returns.
}
@(private = "file")
Visitor_Frame_Alternation :: struct {
	// The child node we are currently visiting.
	head: ^Ast, // Borrowed: valid until the visit returns.
	// The remaining child nodes to visit (which may be empty).
	tail: []Ast, // Borrowed: valid until the visit returns.
}

// Represents a single stack frame while performing structural induction over
// a character class. Every pointer and slice borrows from the tree being
// visited.
@(private = "file")
Class_Frame :: union #no_nil {
	// The stack frame used while visiting every child node of a union of
	// character class items.
	Class_Frame_Union,
	// The stack frame used while a binary class operation.
	Class_Frame_Binary,
	// A stack frame allocated just before descending into a binary operator's
	// left hand child node.
	Class_Frame_Binary_LHS,
	// A stack frame allocated just before descending into a binary operator's
	// right hand child node.
	Class_Frame_Binary_RHS,
}
@(private = "file")
Class_Frame_Union :: struct {
	// The child node we are currently visiting.
	head: ^Class_Set_Item, // Borrowed: valid until the visit returns.
	// The remaining child nodes to visit (which may be empty).
	tail: []Class_Set_Item, // Borrowed: valid until the visit returns.
}
@(private = "file")
Class_Frame_Binary :: struct {
	op: ^Class_Set_Binary_Op, // Borrowed: valid until the visit returns.
}
@(private = "file")
Class_Frame_Binary_LHS :: struct {
	op:  ^Class_Set_Binary_Op, // Borrowed: valid until the visit returns.
	lhs: ^Class_Set, // Borrowed: valid until the visit returns.
	rhs: ^Class_Set, // Borrowed: valid until the visit returns.
}
@(private = "file")
Class_Frame_Binary_RHS :: struct {
	op:  ^Class_Set_Binary_Op, // Borrowed: valid until the visit returns.
	rhs: ^Class_Set, // Borrowed: valid until the visit returns.
}

// A representation of the inductive step when performing structural induction
// over a character class.
//
// Note that there is no analogous explicit type for the inductive step for
// `Ast` nodes because the inductive step is just an `Ast`. For character
// classes, the inductive step can produce one of two possible child nodes:
// an item or a binary operation. (An item cannot be a binary operation
// because that would imply binary operations can be unioned in the concrete
// syntax, which is not possible.)
@(private = "file")
Class_Induct :: union #no_nil {
	^Class_Set_Item,
	^Class_Set_Binary_Op,
}

// Returns memory from `allocator`; free with `heap_visitor_destroy`.
@(private = "file")
heap_visitor_make :: proc(allocator := context.allocator) -> Heap_Visitor {
	return {
		stack = make([dynamic]Heap_Visitor_Stack, allocator),
		stack_class = make([dynamic]Heap_Visitor_Stack_Class, allocator),
	}
}

@(private = "file")
heap_visitor_destroy :: proc(self: ^Heap_Visitor) {
	delete(self.stack)
	delete(self.stack_class)
	self^ = {}
}

// Takes ownership of `visitor`.
@(private = "file")
heap_visitor_visit :: proc(
	self: ^Heap_Visitor,
	ast_: ^Ast,
	visitor: $V,
	$Output, $Err: typeid,
) -> (
	output: Output,
	err: Err,
) {
	ast_ := ast_
	visitor := visitor
	clear(&self.stack)
	clear(&self.stack_class)

	visitor_start(&visitor)
	for {
		visitor_visit_pre(&visitor, ast_) or_return
		if frame, ok := heap_visitor_induct(self, ast_, &visitor, Err) or_return; ok {
			append(&self.stack, Heap_Visitor_Stack{ast_, frame})
			ast_ = visitor_frame_child(frame)
			continue
		}
		// No induction means we have a base case, so we can post visit
		// it now.
		visitor_visit_post(&visitor, ast_) or_return

		// At this point, we now try to pop our call stack until it is
		// either empty or we hit another inductive case.
		for {
			if len(self.stack) == 0 {
				return visitor_finish(visitor)
			}
			post := pop(&self.stack)
			// If this is a concat/alternate, then we might have additional
			// inductive steps to process.
			if frame, ok := visitor_frame_next(post.frame); ok {
				#partial switch _ in frame {
				case Visitor_Frame_Alternation:
					visitor_visit_alternation_in(&visitor) or_return
				case Visitor_Frame_Concat:
					visitor_visit_concat_in(&visitor) or_return
				}
				append(&self.stack, Heap_Visitor_Stack{post.ast, frame})
				ast_ = visitor_frame_child(frame)
				break
			}
			// Otherwise, we've finished visiting all the child nodes for
			// this AST, so we can post visit it now.
			visitor_visit_post(&visitor, post.ast) or_return
		}
	}
}

// Builds a stack frame for the given AST if one is needed (which occurs if and
// only if there are child nodes in the AST).
//
// If this visits a class, then the visitor may return an error which will be
// passed on here.
@(private = "file")
heap_visitor_induct :: proc(
	self: ^Heap_Visitor,
	ast_: ^Ast,
	visitor: ^$V,
	$Err: typeid,
) -> (
	frame: Visitor_Frame,
	ok: bool,
	err: Err,
) {
	switch x in ast_^ {
	case ^Class_Bracketed:
		heap_visitor_visit_class(self, x, visitor, Err) or_return
	case ^Ast_Repetition:
		return x, true, nil
	case ^Group:
		return x, true, nil
	case ^Concat:
		if len(x.asts) > 0 {
			return Visitor_Frame_Concat{head = &x.asts[0], tail = x.asts[1:]}, true, nil
		}
	case ^Alternation:
		if len(x.asts) > 0 {
			return Visitor_Frame_Alternation{head = &x.asts[0], tail = x.asts[1:]}, true, nil
		}
	case Ast_Empty, ^Set_Flags, ^Ast_Literal, Ast_Dot, ^Assertion, ^Ast_Class_Unicode, ^Class_Perl:
	}
	return
}

// The frame that follows `frame`, if it has an additional inductive step.
@(private = "file")
visitor_frame_next :: proc(frame: Visitor_Frame) -> (next: Visitor_Frame, ok: bool) {
	switch x in frame {
	case ^Ast_Repetition, ^Group:
	case Visitor_Frame_Concat:
		if len(x.tail) > 0 {
			return Visitor_Frame_Concat{head = &x.tail[0], tail = x.tail[1:]}, true
		}
	case Visitor_Frame_Alternation:
		if len(x.tail) > 0 {
			return Visitor_Frame_Alternation{head = &x.tail[0], tail = x.tail[1:]}, true
		}
	}
	return
}

@(private = "file")
heap_visitor_visit_class :: proc(
	self: ^Heap_Visitor,
	ast_: ^Class_Bracketed,
	visitor: ^$V,
	$Err: typeid,
) -> (
	err: Err,
) {
	node := class_induct_from_set(&ast_.kind)
	for {
		switch x in node {
		case ^Class_Set_Item:
			visitor_visit_class_set_item_pre(visitor, x) or_return
		case ^Class_Set_Binary_Op:
			visitor_visit_class_set_binary_op_pre(visitor, x) or_return
		}
		if frame, ok := class_frame_make(node); ok {
			append(&self.stack_class, Heap_Visitor_Stack_Class{node, frame})
			node = class_frame_child(frame)
			continue
		}
		class_induct_visit_post(node, visitor, Err) or_return

		// At this point, we now try to pop our call stack until it is
		// either empty or we hit another inductive case.
		for {
			if len(self.stack_class) == 0 {
				return
			}
			post := pop(&self.stack_class)
			// If this is a union or a binary op, then we might have
			// additional inductive steps to process.
			if frame, ok := class_frame_next(post.frame); ok {
				if rhs, is_rhs := frame.(Class_Frame_Binary_RHS); is_rhs {
					visitor_visit_class_set_binary_op_in(visitor, rhs.op) or_return
				}
				append(&self.stack_class, Heap_Visitor_Stack_Class{post.node, frame})
				node = class_frame_child(frame)
				break
			}
			// Otherwise, we've finished visiting all the child nodes for
			// this class node, so we can post visit it now.
			class_induct_visit_post(post.node, visitor, Err) or_return
		}
	}
}

// Calls the visitor after the child nodes of `node` have been visited.
@(private = "file")
class_induct_visit_post :: proc(node: Class_Induct, visitor: ^$V, $Err: typeid) -> (err: Err) {
	switch x in node {
	case ^Class_Set_Item:
		return visitor_visit_class_set_item_post(visitor, x)
	case ^Class_Set_Binary_Op:
		return visitor_visit_class_set_binary_op_post(visitor, x)
	}
	return
}

// Builds a stack frame for the given class node if one is needed (which occurs
// if and only if there are child nodes).
@(private = "file")
class_frame_make :: proc(node: Class_Induct) -> (frame: Class_Frame, ok: bool) {
	switch x in node {
	case ^Class_Set_Item:
		switch &item in x^ {
		case ^Class_Bracketed:
			switch &k in item.kind {
			case Class_Set_Item:
				return Class_Frame_Union{head = &k}, true
			case Class_Set_Binary_Op:
				return Class_Frame_Binary{op = &k}, true
			}
		case Class_Set_Union:
			if len(item.items) > 0 {
				return Class_Frame_Union{head = &item.items[0], tail = item.items[1:]}, true
			}
		case Ast_Span, Ast_Literal, Class_Set_Range, Class_Ascii, Ast_Class_Unicode, Class_Perl:
		}
	case ^Class_Set_Binary_Op:
		return Class_Frame_Binary_LHS{op = x, lhs = x.lhs, rhs = x.rhs}, true
	}
	return
}

// The frame that follows `frame`, if it has an additional inductive step.
@(private = "file")
class_frame_next :: proc(frame: Class_Frame) -> (next: Class_Frame, ok: bool) {
	switch x in frame {
	case Class_Frame_Union:
		if len(x.tail) > 0 {
			return Class_Frame_Union{head = &x.tail[0], tail = x.tail[1:]}, true
		}
	case Class_Frame_Binary_LHS:
		return Class_Frame_Binary_RHS{op = x.op, rhs = x.rhs}, true
	case Class_Frame_Binary, Class_Frame_Binary_RHS:
	}
	return
}

// The child AST node that this frame is at.
@(private = "file")
visitor_frame_child :: proc(frame: Visitor_Frame) -> ^Ast {
	switch x in frame {
	case ^Ast_Repetition:
		return x.ast
	case ^Group:
		return x.ast
	case Visitor_Frame_Concat:
		return x.head
	case Visitor_Frame_Alternation:
		return x.head
	}
	return nil
}

// The child class node that this frame is at.
@(private = "file")
class_frame_child :: proc(frame: Class_Frame) -> Class_Induct {
	switch x in frame {
	case Class_Frame_Union:
		return x.head
	case Class_Frame_Binary:
		return x.op
	case Class_Frame_Binary_LHS:
		return class_induct_from_set(x.lhs)
	case Class_Frame_Binary_RHS:
		return class_induct_from_set(x.rhs)
	}
	return {}
}

@(private = "file")
class_induct_from_set :: proc(set: ^Class_Set) -> Class_Induct {
	switch &x in set {
	case Class_Set_Item:
		return &x
	case Class_Set_Binary_Op:
		return &x
	}
	return {}
}
