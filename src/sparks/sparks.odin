package sparks

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

MAX_QUEUED :: 32

Emitter :: struct {
	enabled:   bool,
	queue:     [dynamic]string,
	allocator: runtime.Allocator,
}

env_truthy :: proc(value: string) -> bool {
	trimmed := strings.trim_space(value)
	if trimmed == "" do return false
	lower := strings.to_lower(trimmed, context.temp_allocator)
	return lower != "0" && lower != "false" && lower != "off" && lower != "no"
}

term_ext_osc_has :: proc(spec: string, code: string) -> bool {
	rest := spec
	for len(rest) > 0 {
		entry := rest
		if comma := strings.index_byte(rest, ','); comma >= 0 {
			entry = rest[:comma]
			rest = rest[comma + 1:]
		} else {
			rest = ""
		}
		entry = strings.trim_space(entry)
		if colon := strings.index_byte(entry, ':'); colon > 0 {
			k := strings.trim_space(entry[:colon])
			v := strings.trim_space(entry[colon + 1:])
			if k == code && len(v) > 0 do return true
		}
	}
	return false
}

no_osc44xxx :: proc() -> bool {
	val, ok := os.lookup_env("NO_OSC44XXX", context.temp_allocator)
	if !ok do return false
	s := strings.trim_space(val)
	if len(s) == 0 do return false
	if strings.equal_fold(s, "0") || strings.equal_fold(s, "false") ||
	   strings.equal_fold(s, "no") || strings.equal_fold(s, "off") {
		return false
	}
	return true
}

detect_enabled :: proc(override_set: bool, override_val: bool) -> bool {
	if no_osc44xxx() do return false
	if override_set do return override_val
	if v, ok := os.lookup_env("TREK_SPARK", context.temp_allocator); ok {
		return env_truthy(v)
	}
	if v, ok := os.lookup_env("HEXE_EVENTS", context.temp_allocator); ok {
		return strings.trim_space(v) != ""
	}
	if v, ok := os.lookup_env("TERM_EXT_OSC", context.temp_allocator); ok {
		return term_ext_osc_has(v, "44401")
	}
	return false
}

emitter_init :: proc(e: ^Emitter, enabled: bool, allocator := context.allocator) {
	e^ = {}
	e.enabled = enabled
	e.allocator = allocator
	e.queue = make([dynamic]string, allocator)
}

emitter_clear :: proc(e: ^Emitter) {
	for item in e.queue do delete(item)
	clear(&e.queue)
}

emitter_destroy :: proc(e: ^Emitter) {
	emitter_clear(e)
	delete(e.queue)
	e^ = {}
}

write_json_str :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for i := 0; i < len(s); i += 1 {
		ch := s[i]
		switch ch {
		case '"': strings.write_string(b, `\"`)
		case '\\': strings.write_string(b, `\\`)
		case '\n', '\r', '\t': strings.write_byte(b, ' ')
		case:
			if ch >= 0x20 do strings.write_byte(b, ch)
		}
	}
	strings.write_byte(b, '"')
}

emit_raw :: proc(e: ^Emitter, body: string) {
	if e == nil || !e.enabled || body == "" do return
	if len(e.queue) >= MAX_QUEUED {
		delete(e.queue[0])
		ordered_remove(&e.queue, 0)
	}
	append(&e.queue, strings.clone(body, e.allocator))
}

// Classify a path into a preview media kind for spark color-coding.
media_kind :: proc(path: string, is_dir: bool) -> string {
	if is_dir do return "dir"
	ext := strings.to_lower(filepath.ext(path), context.temp_allocator)
	switch ext {
	case ".mp4", ".mkv", ".webm", ".mov", ".avi", ".m4v", ".gif":
		return "video"
	case ".pdf":
		return "pdf"
	case ".png", ".jpg", ".jpeg", ".webp", ".bmp", ".svg", ".ico", ".avif", ".tif", ".tiff":
		return "image"
	case ".mp3", ".flac", ".ogg", ".opus", ".wav", ".m4a", ".aac":
		return "audio"
	case ".zip", ".tar", ".gz", ".tgz", ".xz", ".bz2", ".zst", ".7z", ".rar":
		return "archive"
	}
	return "code"
}

emit_move :: proc(e: ^Emitter, from_y, y: int, is_dir: bool, kind := "") {
	if e == nil || !e.enabled do return
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, `{{"action":"move","x":4,"y":%d,"from_y":%d,"is_dir":%v`, y, from_y, is_dir)
	if kind != "" {
		strings.write_string(&b, `,"kind":`)
		write_json_str(&b, kind)
	}
	strings.write_byte(&b, '}')
	emit_raw(e, strings.to_string(b))
}

emit_cd :: proc(e: ^Emitter, dir: string, y: int, path := "") {
	if e == nil || !e.enabled do return
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, `{{"action":"cd","x":5,"y":%d,"dir":`, y)
	write_json_str(&b, dir)
	if path != "" {
		strings.write_string(&b, `,"text":`)
		write_json_str(&b, path)
	}
	strings.write_byte(&b, '}')
	emit_raw(e, strings.to_string(b))
}

emit_fold :: proc(e: ^Emitter, open, all: bool, y: int) {
	if e == nil || !e.enabled do return
	emit_raw(e, fmt.tprintf(`{{"action":"fold","x":5,"y":%d,"open":%v,"all":%v}}`, y, open, all))
}

emit_tab :: proc(e: ^Emitter, from_name, to_name: string, from_y, y: int) {
	if e == nil || !e.enabled do return
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, `{{"action":"tab","x":1,"y":%d,"from_y":%d,"text":`, y, from_y)
	write_json_str(&b, to_name)
	strings.write_string(&b, `,"kind":`)
	write_json_str(&b, from_name)
	strings.write_byte(&b, '}')
	emit_raw(e, strings.to_string(b))
}

emit_toggle :: proc(e: ^Emitter, what: string, on: bool, y: int, kind := "") {
	if e == nil || !e.enabled do return
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, `{{"action":"toggle","y":%d,"on":%v,"what":`, y, on)
	write_json_str(&b, what)
	if kind != "" {
		strings.write_string(&b, `,"kind":`)
		write_json_str(&b, kind)
	}
	strings.write_byte(&b, '}')
	emit_raw(e, strings.to_string(b))
}

emit_preview_follow :: proc(e: ^Emitter, y: int, kind: string) {
	if e == nil || !e.enabled do return
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, `{{"action":"preview_follow","y":%d,"kind":`, y)
	write_json_str(&b, kind)
	strings.write_byte(&b, '}')
	emit_raw(e, strings.to_string(b))
}

emit_create :: proc(e: ^Emitter, is_dir: bool, y: int, name := "") {
	if e == nil || !e.enabled do return
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, `{{"action":"create","x":6,"y":%d,"kind":"%s"`, y, is_dir ? "dir" : "file")
	if name != "" {
		strings.write_string(&b, `,"text":`)
		write_json_str(&b, name)
	}
	strings.write_byte(&b, '}')
	emit_raw(e, strings.to_string(b))
}

emit_rename :: proc(e: ^Emitter, y: int, name := "") {
	if e == nil || !e.enabled do return
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, `{{"action":"rename","x":5,"y":%d`, y)
	if name != "" {
		strings.write_string(&b, `,"text":`)
		write_json_str(&b, name)
	}
	strings.write_byte(&b, '}')
	emit_raw(e, strings.to_string(b))
}

emit_yank :: proc(e: ^Emitter, y: int, path := "") {
	if e == nil || !e.enabled do return
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, `{{"action":"yank","x":5,"y":%d`, y)
	if path != "" {
		strings.write_string(&b, `,"text":`)
		write_json_str(&b, path)
	}
	strings.write_byte(&b, '}')
	emit_raw(e, strings.to_string(b))
}

emit_delete :: proc(e: ^Emitter, is_discard: bool, y: int, kind := "file") {
	if e == nil || !e.enabled do return
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, `{{"action":"%s","x":5,"y":%d,"kind":`, is_discard ? "discard" : "delete", y)
	write_json_str(&b, kind)
	strings.write_byte(&b, '}')
	emit_raw(e, strings.to_string(b))
}

emit_stage :: proc(e: ^Emitter, staged: bool, y: int) {
	if e == nil || !e.enabled do return
	emit_raw(e, fmt.tprintf(`{{"action":"stage","x":5,"y":%d,"staged":%v}}`, y, staged))
}

emit_commit :: proc(e: ^Emitter, ok: bool, y: int) {
	if e == nil || !e.enabled do return
	emit_raw(e, fmt.tprintf(`{{"action":"commit","x":8,"y":%d,"ok":%v}}`, y, ok))
}

emit_refresh :: proc(e: ^Emitter, tab: string) {
	if e == nil || !e.enabled do return
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, `{"action":"refresh","text":`)
	write_json_str(&b, tab)
	strings.write_byte(&b, '}')
	emit_raw(e, strings.to_string(b))
}

emit_boundary :: proc(e: ^Emitter, edge: string, y: int) {
	if e == nil || !e.enabled do return
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, `{{"action":"boundary","y":%d,"edge":`, y)
	write_json_str(&b, edge)
	strings.write_byte(&b, '}')
	emit_raw(e, strings.to_string(b))
}

emit_danger :: proc(e: ^Emitter, active: bool, kind := "delete") {
	if e == nil || !e.enabled do return
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, `{{"action":"danger","active":%v,"kind":`, active)
	write_json_str(&b, kind)
	strings.write_byte(&b, '}')
	emit_raw(e, strings.to_string(b))
}

emit_open :: proc(e: ^Emitter, y: int, kind := "code") {
	if e == nil || !e.enabled do return
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, `{{"action":"open","x":6,"y":%d,"kind":`, y)
	write_json_str(&b, kind)
	strings.write_byte(&b, '}')
	emit_raw(e, strings.to_string(b))
}

emit_error :: proc(e: ^Emitter, msg: string) {
	if e == nil || !e.enabled do return
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, `{"action":"error","text":`)
	write_json_str(&b, msg)
	strings.write_byte(&b, '}')
	emit_raw(e, strings.to_string(b))
}

emit_enter :: proc(e: ^Emitter) {
	if e == nil || !e.enabled do return
	emit_raw(e, `{"action":"enter"}`)
}

emit_dialog :: proc(e: ^Emitter, open: bool, kind: string, x, y, w, h: int) {
	if e == nil || !e.enabled do return
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, `{{"action":"dialog","open":%v,"x":%d,"y":%d,"w":%d,"h":%d,"kind":`, open, x, y, w, h)
	write_json_str(&b, kind)
	strings.write_byte(&b, '}')
	emit_raw(e, strings.to_string(b))
}

emit_type :: proc(e: ^Emitter, x, y: int) {
	if e == nil || !e.enabled do return
	emit_raw(e, fmt.tprintf(`{{"action":"type","x":%d,"y":%d}}`, x, y))
}

emit_click :: proc(e: ^Emitter, x, y: int) {
	if e == nil || !e.enabled do return
	emit_raw(e, fmt.tprintf(`{{"action":"click","x":%d,"y":%d}}`, x, y))
}

emit_scroll :: proc(e: ^Emitter, dir: string, y: int) {
	if e == nil || !e.enabled do return
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, `{{"action":"scroll","y":%d,"dir":`, y)
	write_json_str(&b, dir)
	strings.write_byte(&b, '}')
	emit_raw(e, strings.to_string(b))
}

emit_commit_pick :: proc(e: ^Emitter, y: int, hash := "") {
	if e == nil || !e.enabled do return
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, `{{"action":"commit_pick","x":6,"y":%d`, y)
	if hash != "" {
		strings.write_string(&b, `,"text":`)
		write_json_str(&b, hash)
	}
	strings.write_byte(&b, '}')
	emit_raw(e, strings.to_string(b))
}

format_osc_batch :: proc(e: ^Emitter, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	for body in e.queue {
		strings.write_string(&b, "\x1b]44401;event;trek;")
		strings.write_string(&b, body)
		strings.write_string(&b, "\x1b\\")
	}
	return strings.to_string(b)
}

// Write all queued OSC 44401 events once per frame after buffer_flush.
flush :: proc(e: ^Emitter, active_tty: bool) {
	if e == nil || len(e.queue) == 0 do return
	defer emitter_clear(e)
	if !e.enabled || !active_tty do return
	batch := format_osc_batch(e, context.temp_allocator)
	if len(batch) > 0 {
		_, _ = os.write_string(os.stdout, batch)
	}
}

emit_exit_now :: proc(e: ^Emitter, active_tty: bool) {
	if e == nil || !e.enabled || !active_tty do return
	_, _ = os.write_string(os.stdout, "\x1b]44401;event;trek;{\"action\":\"exit\"}\x1b\\")
}
