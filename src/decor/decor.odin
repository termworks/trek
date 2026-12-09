package decor

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:time"
import tui "../tui"

MAX_FRAME :: 512 * 1024
READ_TIMEOUT_MS :: 80

Config :: struct {
	exec:       string,
	header:     string,
	footer:     string,
	dialog:     string,
	empty:      string,
	refresh_ms: int,
}

Context :: struct {
	tab:             string,
	title:           string,
	detail:          string,
	meta:            string,
	root:            string,
	cwd:             string,
	footer:          string,
	branch:          string,
	selected_name:   string,
	selected_path:   string,
	selected_kind:   string,
	dialog_kind:     string,
	dialog_title:    string,
	flat:            bool,
	hidden:          bool,
	preview:         bool,
	selected_is_dir: bool,
	has_repo:        bool,
	clean:           bool,
	danger:          bool,
	row_count:       int,
	cursor:          int,
	staged:          int,
	modified:        int,
	untracked:       int,
	ahead:           int,
	behind:          int,
}

Run :: struct {
	text:  string,
	style: tui.Style,
}

Cached_Line :: struct {
	fingerprint: string,
	width:       int,
	bucket:      i64,
	ok:          bool,
	runs:        [dynamic]Run,
}

Client :: struct {
	config:    Config,
	process:   os.Process,
	stdin_w:   ^os.File,
	stdout_r:  ^os.File,
	running:   bool,
	failed:    bool,
	cache:     map[string]Cached_Line,
	allocator: runtime.Allocator,
}

client_init :: proc(client: ^Client, cfg: Config, allocator := context.allocator) {
	client^ = {}
	client.allocator = allocator
	client.config = Config{
		exec       = strings.clone(cfg.exec, allocator),
		header     = strings.clone(cfg.header, allocator),
		footer     = strings.clone(cfg.footer, allocator),
		dialog     = strings.clone(cfg.dialog, allocator),
		empty      = strings.clone(cfg.empty, allocator),
		refresh_ms = cfg.refresh_ms,
	}
	client.cache = make(map[string]Cached_Line, allocator)
}

cached_line_destroy :: proc(entry: ^Cached_Line) {
	delete(entry.fingerprint)
	for run in entry.runs do delete(run.text)
	delete(entry.runs)
	entry^ = {}
}

client_stop :: proc(client: ^Client) {
	if client.stdin_w != nil {
		os.close(client.stdin_w)
		client.stdin_w = nil
	}
	if client.stdout_r != nil {
		os.close(client.stdout_r)
		client.stdout_r = nil
	}
	if client.running {
		_ = os.process_kill(client.process)
		_, _ = os.process_wait(client.process)
		client.running = false
	}
}

client_destroy :: proc(client: ^Client) {
	client_stop(client)
	for key, &entry in client.cache {
		delete(key)
		cached_line_destroy(&entry)
	}
	delete(client.cache)
	delete(client.config.exec)
	delete(client.config.header)
	delete(client.config.footer)
	delete(client.config.dialog)
	delete(client.config.empty)
	client^ = {}
}

client_enabled :: proc(client: ^Client) -> bool {
	return client != nil && client.config.exec != "" && !client.failed
}

client_has_footer :: proc(client: ^Client) -> bool {
	return client_enabled(client) && client.config.footer != ""
}

client_ensure_started :: proc(client: ^Client) -> bool {
	if client.running do return true
	if client.failed || client.config.exec == "" do return false

	in_r, in_w, in_err := os.pipe()
	if in_err != nil {
		client.failed = true
		return false
	}
	out_r, out_w, out_err := os.pipe()
	if out_err != nil {
		os.close(in_r)
		os.close(in_w)
		client.failed = true
		return false
	}

	devnull, null_err := os.open("/dev/null", {.Write})
	desc := os.Process_Desc{
		command = []string{"sh", "-c", client.config.exec},
		stdin   = in_r,
		stdout  = out_w,
		stderr  = devnull if null_err == nil else nil,
	}
	proc_handle, start_err := os.process_start(desc)
	os.close(in_r)
	os.close(out_w)
	if null_err == nil do os.close(devnull)
	if start_err != nil {
		os.close(in_w)
		os.close(out_r)
		client.failed = true
		return false
	}
	client.process = proc_handle
	client.stdin_w = in_w
	client.stdout_r = out_r
	client.running = true
	return true
}

write_all :: proc(file: ^os.File, data: []byte) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := os.write(file, data[sent:])
		if err != nil || n <= 0 do return false
		sent += n
	}
	return true
}

read_exact_timeout :: proc(file: ^os.File, buf: []byte, timeout_ms: int) -> bool {
	fd := posix.FD(os.fd(file))
	got := 0
	deadline := time.time_add(time.now(), time.Duration(timeout_ms) * time.Millisecond)
	for got < len(buf) {
		remaining := time.diff(time.now(), deadline)
		if remaining <= 0 do return false
		ms := max(int(time.duration_milliseconds(remaining)), 1)
		pfd := [1]posix.pollfd{{fd = fd, events = {.IN}}}
		rc := posix.poll(raw_data(pfd[:]), 1, i32(ms))
		if rc <= 0 do return false
		n, err := os.read(file, buf[got:])
		if err != nil || n <= 0 do return false
		got += n
	}
	return true
}

write_json_string :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for i := 0; i < len(s); i += 1 {
		ch := s[i]
		switch ch {
		case '"': strings.write_string(b, `\"`)
		case '\\': strings.write_string(b, `\\`)
		case '\n': strings.write_string(b, `\n`)
		case '\r': strings.write_string(b, `\r`)
		case '\t': strings.write_string(b, `\t`)
		case:
			if ch < 0x20 {
				fmt.sbprintf(b, "\\u%04x", int(ch))
			} else {
				strings.write_byte(b, ch)
			}
		}
	}
	strings.write_byte(b, '"')
}

build_request_json :: proc(zone: string, width: int, ctx: Context, now_ms: i64, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, `{"select":[`)
	write_json_string(&b, zone)
	fmt.sbprintf(&b, `],"mode":"run","width":%d,"height":1,"now_ms":%d,"context":{{"values":{{`, max(width, 1), now_ms)
	kv_str :: proc(b: ^strings.Builder, first: ^bool, key, val: string) {
		if !first^ do strings.write_byte(b, ',')
		first^ = false
		write_json_string(b, key)
		strings.write_byte(b, ':')
		write_json_string(b, val)
	}
	kv_bool :: proc(b: ^strings.Builder, first: ^bool, key: string, val: bool) {
		if !first^ do strings.write_byte(b, ',')
		first^ = false
		write_json_string(b, key)
		strings.write_string(b, val ? ":true" : ":false")
	}
	kv_int :: proc(b: ^strings.Builder, first: ^bool, key: string, val: int) {
		if !first^ do strings.write_byte(b, ',')
		first^ = false
		write_json_string(b, key)
		fmt.sbprintf(b, ":%d", val)
	}
	first := true
	kv_str(&b, &first, "tab", ctx.tab)
	kv_str(&b, &first, "title", ctx.title)
	kv_str(&b, &first, "detail", ctx.detail)
	kv_str(&b, &first, "meta", ctx.meta)
	kv_str(&b, &first, "root", ctx.root)
	kv_str(&b, &first, "cwd", ctx.cwd)
	kv_str(&b, &first, "footer", ctx.footer)
	kv_str(&b, &first, "branch", ctx.branch)
	kv_str(&b, &first, "selected_name", ctx.selected_name)
	kv_str(&b, &first, "selected_path", ctx.selected_path)
	kv_str(&b, &first, "selected_kind", ctx.selected_kind)
	kv_str(&b, &first, "dialog_kind", ctx.dialog_kind)
	kv_str(&b, &first, "dialog_title", ctx.dialog_title)
	kv_bool(&b, &first, "flat", ctx.flat)
	kv_bool(&b, &first, "hidden", ctx.hidden)
	kv_bool(&b, &first, "preview", ctx.preview)
	kv_bool(&b, &first, "selected_is_dir", ctx.selected_is_dir)
	kv_bool(&b, &first, "has_repo", ctx.has_repo)
	kv_bool(&b, &first, "clean", ctx.clean)
	kv_bool(&b, &first, "danger", ctx.danger)
	kv_int(&b, &first, "row_count", ctx.row_count)
	kv_int(&b, &first, "cursor", ctx.cursor)
	kv_int(&b, &first, "staged", ctx.staged)
	kv_int(&b, &first, "modified", ctx.modified)
	kv_int(&b, &first, "untracked", ctx.untracked)
	kv_int(&b, &first, "ahead", ctx.ahead)
	kv_int(&b, &first, "behind", ctx.behind)
	strings.write_string(&b, `}}}`)
	return strings.to_string(b)
}

parse_hex_byte :: proc(s: string) -> (u8, bool) {
	if len(s) != 2 do return 0, false
	v, ok := strconv.parse_uint(s, 16)
	if !ok || v > 255 do return 0, false
	return u8(v), true
}

parse_color :: proc(token: string) -> (tui.Color, bool) {
	if token == "" || token == "default" || token == "none" do return tui.DEFAULT_COLOR, true
	if strings.has_prefix(token, "#") && len(token) == 7 {
		r, ok_r := parse_hex_byte(token[1:3])
		g, ok_g := parse_hex_byte(token[3:5])
		b, ok_b := parse_hex_byte(token[5:7])
		if ok_r && ok_g && ok_b do return tui.rgb(r, g, b), true
		return {}, false
	}
	num_str := token
	if strings.has_prefix(token, "color") do num_str = token[5:]
	if n, ok := strconv.parse_int(num_str); ok && n >= 0 && n <= 255 {
		return tui.indexed_color(u8(n)), true
	}
	switch token {
	case "black": return tui.indexed_color(0), true
	case "red": return tui.indexed_color(1), true
	case "green": return tui.indexed_color(2), true
	case "yellow": return tui.indexed_color(3), true
	case "blue": return tui.indexed_color(4), true
	case "magenta", "purple": return tui.indexed_color(5), true
	case "cyan": return tui.indexed_color(6), true
	case "white": return tui.indexed_color(7), true
	case "bright_black", "gray", "grey": return tui.indexed_color(8), true
	case "bright_red": return tui.indexed_color(9), true
	case "bright_green": return tui.indexed_color(10), true
	case "bright_yellow": return tui.indexed_color(11), true
	case "bright_blue": return tui.indexed_color(12), true
	case "bright_magenta": return tui.indexed_color(13), true
	case "bright_cyan": return tui.indexed_color(14), true
	case "bright_white": return tui.indexed_color(15), true
	}
	return {}, false
}

// Parse pixy's run style string ("bold fg:1 bg:236 fg:#aabbcc") into tui.Style.
parse_style :: proc(spec: string, base := tui.PLAIN_STYLE) -> tui.Style {
	style := base
	rest := spec
	for tok in strings.fields_iterator(&rest) {
		switch tok {
		case "bold": style.attrs += {.Bold}
		case "dim", "faint": style.attrs += {.Dim}
		case "italic": style.attrs += {.Italic}
		case "underline": style.attrs += {.Underline}
		case "reverse", "invert": style.attrs += {.Reverse}
		case "reset", "none": style = base
		case:
			if strings.has_prefix(tok, "fg:") {
				if col, ok := parse_color(tok[3:]); ok do style.fg = col
			} else if strings.has_prefix(tok, "bg:") {
				if col, ok := parse_color(tok[3:]); ok do style.bg = col
			} else if col, ok := parse_color(tok); ok {
				style.fg = col
			}
		}
	}
	return style
}

parse_response_runs :: proc(body: []byte, base_style: tui.Style, allocator := context.allocator) -> ([dynamic]Run, bool) {
	runs := make([dynamic]Run, allocator)
	val, err := json.parse(body, allocator = context.temp_allocator)
	if err != nil {
		delete(runs)
		return nil, false
	}
	root, is_obj := val.(json.Object)
	if !is_obj {
		delete(runs)
		return nil, false
	}
	ok_val, has_ok := root["ok"].(json.Boolean)
	if !has_ok || !ok_val {
		delete(runs)
		return nil, false
	}
	out_obj, has_out := root["output"].(json.Object)
	if !has_out {
		delete(runs)
		return nil, false
	}
	arr, has_runs := out_obj["runs"].(json.Array)
	if !has_runs {
		delete(runs)
		return nil, false
	}
	for item in arr {
		run_obj, ok_item := item.(json.Object)
		if !ok_item do continue
		text_s, _ := run_obj["text"].(json.String)
		style_s, _ := run_obj["style"].(json.String)
		append(&runs, Run{
			text  = strings.clone(text_s, allocator),
			style = parse_style(style_s, base_style),
		})
	}
	return runs, true
}

render_zone :: proc(
	client: ^Client,
	zone: string,
	width: int,
	ctx: Context,
	now_ms: i64,
	base_style := tui.PLAIN_STYLE,
) -> ([]Run, bool) {
	if !client_enabled(client) || zone == "" || width <= 0 do return nil, false
	bucket: i64 = 0
	if client.config.refresh_ms > 0 {
		bucket = now_ms / i64(client.config.refresh_ms)
	}
	req_json := build_request_json(zone, width, ctx, now_ms, context.temp_allocator)
	// Strip the volatile `now_ms` from the cache key via bucketed comparison.
	fp := fmt.aprintf(
		"%s|%d|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%v|%v|%v|%d|%d|%d|%d|%d|%v|%v",
		zone, width, ctx.tab, ctx.title, ctx.detail, ctx.meta, ctx.root, ctx.footer, ctx.branch,
		ctx.selected_name, ctx.dialog_kind, ctx.dialog_title, ctx.flat, ctx.hidden, ctx.preview,
		ctx.row_count, ctx.cursor, ctx.staged, ctx.modified, ctx.untracked, ctx.clean, ctx.danger,
		allocator = context.temp_allocator,
	)
	if entry, found := &client.cache[zone]; found {
		if entry.width == width && entry.bucket == bucket && entry.fingerprint == fp {
			return entry.runs[:], entry.ok
		}
	}

	if !client_ensure_started(client) do return nil, false
	if len(req_json) > MAX_FRAME do return nil, false

	n := u32(len(req_json))
	hdr := [4]byte{byte(n >> 24), byte(n >> 16), byte(n >> 8), byte(n)}
	if !write_all(client.stdin_w, hdr[:]) || !write_all(client.stdin_w, transmute([]byte)req_json) {
		client_stop(client)
		client.failed = true
		return nil, false
	}

	resp_hdr: [4]byte
	if !read_exact_timeout(client.stdout_r, resp_hdr[:], READ_TIMEOUT_MS) {
		client_stop(client)
		client.failed = true
		return nil, false
	}
	resp_len := (u32(resp_hdr[0]) << 24) | (u32(resp_hdr[1]) << 16) | (u32(resp_hdr[2]) << 8) | u32(resp_hdr[3])
	if resp_len == 0 || resp_len > MAX_FRAME {
		client_stop(client)
		client.failed = true
		return nil, false
	}
	body := make([]byte, int(resp_len), context.temp_allocator)
	if !read_exact_timeout(client.stdout_r, body, READ_TIMEOUT_MS) {
		client_stop(client)
		client.failed = true
		return nil, false
	}

	runs, ok := parse_response_runs(body, base_style, client.allocator)
	if existing, found := &client.cache[zone]; found {
		cached_line_destroy(existing)
		existing^ = Cached_Line{
			fingerprint = strings.clone(fp, client.allocator),
			width       = width,
			bucket      = bucket,
			ok          = ok,
			runs        = runs,
		}
		return existing.runs[:], existing.ok
	}
	key := strings.clone(zone, client.allocator)
	client.cache[key] = Cached_Line{
		fingerprint = strings.clone(fp, client.allocator),
		width       = width,
		bucket      = bucket,
		ok          = ok,
		runs        = runs,
	}
	entry := &client.cache[key]
	return entry.runs[:], entry.ok
}

draw_runs :: proc(buffer: ^tui.Buffer, x, y, width: int, runs: []Run, fill_style := tui.PLAIN_STYLE) {
	if width <= 0 || y < 0 || y >= buffer.height do return
	tui.buffer_fill(buffer, tui.Rect{x = x, y = y, width = width, height = 1}, fill_style)
	col := x
	limit := x + width
	for run in runs {
		if col >= limit do break
		drawn := tui.buffer_draw_text(buffer, col, y, run.text, run.style, limit - col)
		col += drawn
	}
}
