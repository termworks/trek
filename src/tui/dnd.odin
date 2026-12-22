package tui

import "base:runtime"
import "core:encoding/base64"
import "core:fmt"
import "core:strconv"
import "core:strings"

Dnd_Event_Kind :: enum {
	None,
	Query_Reply,
	Hover,
	Drop,
	Data_Chunk,
	Error,
	End,
	Cancel,
}

Dnd_Event :: struct {
	kind:   Dnd_Event_Kind,
	x:      int,
	y:      int,
	more:   bool,
	index:  int,
	mimes:  [dynamic]string,
	data:   []byte,
	alloc:  runtime.Allocator,
}

dnd_event_destroy :: proc(ev: ^Dnd_Event) {
	if len(ev.data) > 0 do delete(ev.data, ev.alloc)
	for m in ev.mimes do delete(m, ev.alloc)
	delete(ev.mimes)
	ev^ = {}
}

dnd_register_drop_seq :: proc() -> string {
	return "\x1b]72;t=a:o=3;text/uri-list\x1b\\"
}

dnd_unregister_drop_seq :: proc() -> string {
	return "\x1b]72;t=A\x1b\\"
}

dnd_accept_hover_seq :: proc(accept: bool) -> string {
	if accept do return "\x1b]72;t=m:o=1;text/uri-list\x1b\\"
	return "\x1b]72;t=m:o=0\x1b\\"
}

dnd_read_request_seq :: proc(idx := 1, allocator := context.allocator) -> string {
	return fmt.aprintf("\x1b]72;t=r:x=%d\x1b\\", idx, allocator = allocator)
}

dnd_end_seq :: proc(accepted := true) -> string {
	if accepted do return "\x1b]72;t=r:o=1\x1b\\"
	return "\x1b]72;t=r:o=0\x1b\\"
}

dnd_mime_index :: proc(mimes: []string, target: string) -> int {
	for m, idx in mimes {
		if m == target do return idx + 1
	}
	return 0
}

dnd_hex_val :: proc(b: byte) -> int {
	if b >= '0' && b <= '9' do return int(b - '0')
	if b >= 'a' && b <= 'f' do return int(b - 'a' + 10)
	if b >= 'A' && b <= 'F' do return int(b - 'A' + 10)
	return -1
}

dnd_percent_encode :: proc(path: string, allocator := context.allocator) -> string {
	hex := "0123456789ABCDEF"
	b := strings.builder_make(allocator)
	for c in transmute([]byte)(path) {
		safe := (c >= '0' && c <= '9') ||
			(c >= 'A' && c <= 'Z') ||
			(c >= 'a' && c <= 'z') ||
			c == '/' || c == '-' || c == '.' || c == '_' || c == '~'
		if safe {
			strings.write_byte(&b, c)
		} else {
			strings.write_byte(&b, '%')
			strings.write_byte(&b, hex[(c >> 4) & 0x0f])
			strings.write_byte(&b, hex[c & 0x0f])
		}
	}
	return strings.to_string(b)
}

dnd_percent_decode :: proc(raw: string, allocator := context.allocator) -> string {
	src := transmute([]byte)(raw)
	b := strings.builder_make(allocator)
	i := 0
	for i < len(src) {
		if src[i] == '%' && i + 2 < len(src) {
			hi := dnd_hex_val(src[i + 1])
			lo := dnd_hex_val(src[i + 2])
			if hi >= 0 && lo >= 0 {
				val := byte((hi << 4) | lo)
				if val != 0 do strings.write_byte(&b, val)
				i += 3
				continue
			}
		}
		strings.write_byte(&b, src[i])
		i += 1
	}
	return strings.to_string(b)
}

dnd_encode_drag_paths :: proc(paths: []string, allocator := context.allocator) -> string {
	if len(paths) == 0 do return strings.clone("", allocator)
	uri_b := strings.builder_make(context.temp_allocator)
	for p in paths {
		if len(p) == 0 do continue
		enc := dnd_percent_encode(p, context.temp_allocator)
		strings.write_string(&uri_b, "file://")
		strings.write_string(&uri_b, enc)
		strings.write_string(&uri_b, "\r\n")
	}
	uri_list := strings.to_string(uri_b)
	if len(uri_list) == 0 do return strings.clone("", allocator)

	out := strings.builder_make(allocator)
	strings.write_string(&out, "\x1b]72;t=o:x=0:o=3;text/uri-list\x1b\\")
	CHUNK :: 3072
	raw := transmute([]byte)(uri_list)
	off := 0
	for off < len(raw) {
		end := min(len(raw), off + CHUNK)
		more := end < len(raw) ? "1" : "0"
		b64 := base64.encode(raw[off:end], allocator = context.temp_allocator)
		strings.write_string(&out, "\x1b]72;t=p:x=0:m=")
		strings.write_string(&out, more)
		strings.write_byte(&out, ';')
		strings.write_string(&out, b64)
		strings.write_string(&out, "\x1b\\")
		off = end
	}
	strings.write_string(&out, "\x1b]72;t=P:x=-1\x1b\\")
	return strings.to_string(out)
}

dnd_parse_osc72 :: proc(body: string, allocator := context.allocator) -> Dnd_Event {
	ev := Dnd_Event{alloc = allocator}
	meta := body
	payload := ""
	if sep := strings.index_byte(body, ';'); sep >= 0 {
		meta = body[:sep]
		payload = body[sep + 1:]
	}
	kind_s := ""
	it := meta
	for tok in strings.split_iterator(&it, ":") {
		eq := strings.index_byte(tok, '=')
		if eq <= 0 do continue
		k := tok[:eq]
		v := tok[eq + 1:]
		switch k {
		case "t": kind_s = v
		case "x":
			if n, ok := strconv.parse_int(v); ok {
				ev.x = n
				ev.index = n
			}
		case "y":
			if n, ok := strconv.parse_int(v); ok do ev.y = n
		case "m":
			if n, ok := strconv.parse_int(v); ok do ev.more = n != 0
		}
	}
	switch kind_s {
	case "q": ev.kind = .Query_Reply
	case "m", "M":
		ev.kind = kind_s == "m" ? .Hover : .Drop
		if len(payload) > 0 {
			ev.mimes = make([dynamic]string, allocator)
			mit := payload
			for tok in strings.split_iterator(&mit, " ") {
				if len(tok) > 0 do append(&ev.mimes, strings.clone(tok, allocator))
			}
		}
	case "r":
		ev.kind = .Data_Chunk
		if len(payload) > 0 {
			if decoded, err := base64.decode(payload, allocator = allocator); err == .None {
				ev.data = decoded
			}
		}
	case "R": ev.kind = .Error
	case "e", "E": ev.kind = .End
	case "k": ev.kind = .Cancel
	}
	return ev
}

dnd_parse_file_uri_list :: proc(raw: string, allocator := context.allocator) -> [dynamic]string {
	out := make([dynamic]string, allocator)
	it := raw
	for raw_line in strings.split_lines_iterator(&it) {
		line := strings.trim_right(raw_line, "\r")
		if len(line) == 0 || line[0] == '#' do continue
		if strings.has_prefix(line, "file://") {
			rest := line[7:]
			path_part := ""
			if strings.has_prefix(rest, "/") {
				path_part = rest
			} else if sl := strings.index_byte(rest, '/'); sl >= 0 {
				path_part = rest[sl:]
			}
			if len(path_part) > 0 {
				append(&out, dnd_percent_decode(path_part, allocator))
			}
		} else if strings.has_prefix(line, "/") {
			append(&out, strings.clone(line, allocator))
		}
	}
	return out
}
