package mln_plugins_vector_sprites

import "base:runtime"
import "core:strconv"
import "core:strings"
import mln_plugin "mln:plugin_sdk"

// The elements of an XML document, as SVG needs them. Names lose their prefix. What
// isn't of SVG's namespace, such as an editor's data, is left out with its children.

@(private)
SVG_NAMESPACE :: "http://www.w3.org/2000/svg"

// How deep elements may nest, how many there may be, and how many attributes one may
// have.
@(private = "file")
MAX_DEPTH :: 128
@(private = "file")
MAX_ELEMENTS :: 65_536
@(private = "file")
MAX_ATTRIBUTES :: 1024

// An element's index in `Xml_Document.elements`. The root is 0.
@(private)
Xml_Id :: distinct int

@(private)
XML_NONE :: Xml_Id(-1)

@(private)
Xml_Attribute :: struct {
	name:  string,
	value: string,
}

@(private)
Xml_Element :: struct {
	name:         string,
	attributes:   []Xml_Attribute,
	// The characters in it, without those of its children, in parts. Only a `style`
	// element has them.
	text:         [dynamic]string,
	parent:       Xml_Id,
	first_child:  Xml_Id,
	last_child:   Xml_Id,
	next_sibling: Xml_Id,
}

// What it has is from one allocator, which frees it whole. It borrows the text that
// it was parsed from.
@(private)
Xml_Document :: struct {
	elements: [dynamic]Xml_Element,
}

// The value of the attribute `name`.
@(private, require_results)
xml_attribute :: proc(element: ^Xml_Element, name: string) -> (value: string, ok: bool) {
	for attribute in element.attributes {
		if attribute.name == name {
			return attribute.value, true
		}
	}
	return
}

@(private = "file")
Parser :: struct {
	rest:      string,
	// The values of the document type's entities, by name.
	entities:  map[string]string,
	// The bytes that references to them gave so far.
	expanded:  int,
	allocator: runtime.Allocator,
}

@(private = "file")
malformed :: proc() -> mln_plugin.Error {
	return mln_plugin.error_invalid_argument("the SVG isn't well-formed XML")
}

// Parses `text`, whose root must be an `svg` element of SVG's namespace. The result
// borrows `text`, and the rest is from `allocator`, an arena's. The error lives in
// temp memory.
@(private)
xml_parse :: proc(text: string, allocator: runtime.Allocator) -> (document: Xml_Document, err: mln_plugin.Error) {
	p := Parser {
		rest      = strings.trim_prefix(text, "\ufeff"),
		entities  = make(map[string]string, allocator),
		allocator = allocator,
	}
	document.elements = make([dynamic]Xml_Element, allocator)
	// The elements that are open. One that isn't SVG's is `XML_NONE`, as what is in it.
	Open :: struct {
		id:   Xml_Id,
		name: string, // With its prefix.
	}
	open := make([dynamic]Open, allocator)
	// The prefixes that the open elements declared SVG's, and the depth they did at.
	Prefix :: struct {
		name:   string,
		is_svg: bool,
		depth:  int,
	}
	prefixes := make([dynamic]Prefix, allocator)
	ended := false
	for len(p.rest) > 0 {
		if p.rest[0] != '<' {
			end := strings.index_byte(p.rest, '<')
			if end < 0 {
				end = len(p.rest)
			}
			raw := p.rest[:end]
			p.rest = p.rest[end:]
			if len(open) == 0 {
				if strings.trim_space(raw) != "" {
					return {}, malformed()
				}
				continue
			}
			value := unescape(&p, raw) or_return
			if id := open[len(open) - 1].id; id != XML_NONE && document.elements[id].name == "style" {
				append(&document.elements[id].text, value)
			}
			continue
		}
		switch {
		case strings.has_prefix(p.rest, "<!--"):
			skip_past(&p, "-->") or_return
		case strings.has_prefix(p.rest, "<?"):
			skip_past(&p, "?>") or_return
		case strings.has_prefix(p.rest, "<![CDATA["):
			raw := p.rest[len("<![CDATA["):]
			end := strings.index(raw, "]]>")
			if end < 0 || len(open) == 0 {
				return {}, malformed()
			}
			if id := open[len(open) - 1].id; id != XML_NONE {
				append(&document.elements[id].text, raw[:end])
			}
			p.rest = raw[end + 3:]
		case strings.has_prefix(p.rest, "<!DOCTYPE"):
			if len(document.elements) > 0 || len(open) > 0 {
				return {}, malformed()
			}
			parse_document_type(&p) or_return
		case strings.has_prefix(p.rest, "</"):
			end := strings.index_byte(p.rest, '>')
			if end < 0 || len(open) == 0 || strings.trim_right_space(p.rest[2:end]) != open[len(open) - 1].name {
				return {}, malformed()
			}
			p.rest = p.rest[end + 1:]
			pop(&open)
			for len(prefixes) > 0 && prefixes[len(prefixes) - 1].depth > len(open) {
				pop(&prefixes)
			}
			ended = len(open) == 0
		case:
			if ended || len(open) >= MAX_DEPTH || len(document.elements) >= MAX_ELEMENTS {
				return {}, malformed()
			}
			name, attributes, closed := parse_tag(&p) or_return
			for attribute in attributes {
				prefix := ""
				if attribute.name != "xmlns" {
					if !strings.has_prefix(attribute.name, "xmlns:") {
						continue
					}
					prefix = attribute.name[len("xmlns:"):]
				}
				append(&prefixes, Prefix{prefix, attribute.value == SVG_NAMESPACE, len(open) + 1})
			}
			prefix, local := split_name(name)
			is_svg := false
			#reverse for known in prefixes {
				if known.name == prefix {
					is_svg = known.is_svg
					break
				}
			}
			parent := XML_NONE
			if len(open) > 0 {
				parent = open[len(open) - 1].id
				is_svg &&= parent != XML_NONE
			} else if !is_svg || local != "svg" {
				return {}, mln_plugin.error_invalid_argument("the document isn't an SVG")
			}
			id := XML_NONE
			if is_svg {
				for &attribute in attributes {
					// Another prefix is that of an editor's data.
					space, local_name := split_name(attribute.name)
					attribute.name = local_name if space == "" || space == "xlink" || space == "xml" else ""
				}
				id = Xml_Id(len(document.elements))
				append(
					&document.elements,
					Xml_Element {
						name = local,
						attributes = attributes,
						text = make([dynamic]string, allocator),
						parent = parent,
						first_child = XML_NONE,
						last_child = XML_NONE,
						next_sibling = XML_NONE,
					},
				)
				if parent != XML_NONE {
					if last := document.elements[parent].last_child; last != XML_NONE {
						document.elements[last].next_sibling = id
					} else {
						document.elements[parent].first_child = id
					}
					document.elements[parent].last_child = id
				}
			}
			if closed {
				for len(prefixes) > 0 && prefixes[len(prefixes) - 1].depth > len(open) {
					pop(&prefixes)
				}
				ended = len(open) == 0
			} else {
				append(&open, Open{id, name})
			}
		}
	}
	if !ended {
		return {}, malformed()
	}
	return document, nil
}

@(private = "file")
skip_past :: proc(p: ^Parser, end: string) -> mln_plugin.Error {
	at := strings.index(p.rest, end)
	if at < 0 {
		return malformed()
	}
	p.rest = p.rest[at + len(end):]
	return nil
}

@(private = "file", require_results)
split_name :: proc(name: string) -> (prefix, local: string) {
	colon := strings.index_byte(name, ':')
	if colon < 0 {
		return "", name
	}
	return name[:colon], name[colon + 1:]
}

// Skips a document type, and keeps the entities that it declares in itself: drawing
// programs put namespaces in them.
@(private = "file")
parse_document_type :: proc(p: ^Parser) -> mln_plugin.Error {
	p.rest = p.rest[len("<!DOCTYPE"):]
	quote: u8
	nested := false
	for i := 0; i < len(p.rest); i += 1 {
		c_ := p.rest[i]
		switch {
		case quote != 0:
			if c_ == quote {
				quote = 0
			}
		case strings.has_prefix(p.rest[i:], "<!--"):
			end := strings.index(p.rest[i:], "-->")
			if end < 0 {
				return malformed()
			}
			i += end + 2
		case strings.has_prefix(p.rest[i:], "<!ENTITY"):
			length := strings.index_byte(p.rest[i:], '>')
			if length < 0 {
				return malformed()
			}
			declaration := strings.trim_space(p.rest[i + len("<!ENTITY"):i + length])
			if name, value, ok := parse_entity(declaration); ok && name not_in p.entities {
				p.entities[name] = value
			}
			i += length
		case c_ == '"' || c_ == '\'':
			quote = c_
		case c_ == '[':
			nested = true
		case c_ == ']':
			nested = false
		case c_ == '>' && !nested:
			p.rest = p.rest[i + 1:]
			return nil
		}
	}
	return malformed()
}

// The name and the value of `name "value"`. An external one isn't read.
@(private = "file")
parse_entity :: proc(declaration: string) -> (name, value: string, ok: bool) {
	space := strings.index_any(declaration, " \t\r\n")
	if space <= 0 {
		return
	}
	value = strings.trim_space(declaration[space:])
	if len(value) < 2 || value[0] != '"' && value[0] != '\'' || value[len(value) - 1] != value[0] {
		return
	}
	return declaration[:space], value[1:len(value) - 1], true
}

@(private = "file")
is_space :: proc(c_: u8) -> bool {
	return c_ == ' ' || c_ == '\t' || c_ == '\r' || c_ == '\n'
}

// Parses an opening tag. `closed`: it ends itself.
@(private = "file")
parse_tag :: proc(p: ^Parser) -> (name: string, attributes: []Xml_Attribute, closed: bool, err: mln_plugin.Error) {
	// The name that `rest` begins with.
	take_name :: proc(rest: ^string) -> string {
		end := 0
		for end < len(rest) {
			c_ := rest[end]
			if is_space(c_) || c_ == '/' || c_ == '>' || c_ == '=' || c_ == '<' || c_ == '"' || c_ == '\'' {
				break
			}
			end += 1
		}
		taken := rest[:end]
		rest^ = rest[end:]
		return taken
	}
	p.rest = p.rest[1:]
	name = take_name(&p.rest)
	if name == "" {
		err = malformed()
		return
	}
	found := make([dynamic]Xml_Attribute, p.allocator)
	for {
		spaced := len(p.rest) > 0 && is_space(p.rest[0])
		p.rest = strings.trim_left_space(p.rest)
		if strings.has_prefix(p.rest, "/>") {
			p.rest = p.rest[2:]
			return name, found[:], true, nil
		}
		if strings.has_prefix(p.rest, ">") {
			p.rest = p.rest[1:]
			return name, found[:], false, nil
		}
		key := take_name(&p.rest)
		p.rest = strings.trim_left_space(p.rest)
		if key == "" || !spaced || !strings.has_prefix(p.rest, "=") {
			err = malformed()
			return
		}
		p.rest = strings.trim_left_space(p.rest[1:])
		if p.rest == "" || p.rest[0] != '"' && p.rest[0] != '\'' {
			err = malformed()
			return
		}
		end := strings.index_byte(p.rest[1:], p.rest[0])
		if end < 0 {
			err = malformed()
			return
		}
		raw := p.rest[1:][:end]
		p.rest = p.rest[end + 2:]
		if strings.index_byte(raw, '<') >= 0 {
			err = malformed()
			return
		}
		for other in found {
			if other.name == key {
				err = malformed()
				return
			}
		}
		if len(found) == MAX_ATTRIBUTES {
			err = malformed()
			return
		}
		value := unescape(p, raw) or_return
		append(&found, Xml_Attribute{key, value})
	}
}

// `raw` with the characters that its references name. Borrows `raw` where it has none.
@(private = "file")
unescape :: proc(p: ^Parser, raw: string) -> (text: string, err: mln_plugin.Error) {
	if strings.index_byte(raw, '&') < 0 {
		return raw, nil
	}
	b := strings.builder_make(0, len(raw), p.allocator)
	rest := raw
	for {
		start := strings.index_byte(rest, '&')
		if start < 0 {
			strings.write_string(&b, rest)
			return strings.to_string(b), nil
		}
		strings.write_string(&b, rest[:start])
		rest = rest[start + 1:]
		end := strings.index_byte(rest, ';')
		if end < 0 {
			return "", malformed()
		}
		name := rest[:end]
		rest = rest[end + 1:]
		switch {
		case name == "lt":
			strings.write_byte(&b, '<')
		case name == "gt":
			strings.write_byte(&b, '>')
		case name == "amp":
			strings.write_byte(&b, '&')
		case name == "quot":
			strings.write_byte(&b, '"')
		case name == "apos":
			strings.write_byte(&b, '\'')
		case strings.has_prefix(name, "#"):
			digits, base := name[1:], 10
			if strings.has_prefix(digits, "x") {
				digits, base = digits[1:], 16
			}
			code, ok := strconv.parse_uint(digits, base)
			if !ok || code == 0 || code > 0x10ffff || code >= 0xd800 && code < 0xe000 {
				return "", malformed()
			}
			strings.write_rune(&b, rune(code))
		case:
			// Its value isn't read for other references, which could grow without end.
			value, ok := p.entities[name]
			p.expanded += len(value)
			if !ok || p.expanded > MAX_DOCUMENT_BYTES {
				return "", malformed()
			}
			strings.write_string(&b, value)
		}
	}
}
