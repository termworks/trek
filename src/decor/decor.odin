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
READ_TIMEOUT_MS :: 250
STARTUP_READ_TIMEOUT_MS :: 1000

Config :: struct {
	exec:       string,
	header:     string,
	footer:     string,
	dialog:     string,
	empty:      string,
	sidebar:    string,
	refresh_ms: int,
}

Sidebar_Tab :: struct {
	name:   string,
	icon:   string,
	active: bool,
	hover:  bool,
}

Sidebar_Icon_Item :: struct {
	row:    int,
	icon:   string,
	active: bool,
	hover:  bool,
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
	sidebar_tabs:       []Sidebar_Tab,
	sidebar_width:      int,
	sidebar_height:     int,
	sidebar_origin:     int,
	sidebar_slot:       int,
	sidebar_icon_scale: int,
	help_row:           int,
	hover_help:         bool,
}

Layer_Spec :: struct {
	present:          bool,
	role:             string,
	state:            string,
	pad_x:            int,
	has_pad_x:        bool,
	pad_y:            int,
	has_pad_y:        bool,
	border_w:         int,
	has_border_w:     bool,
	radius:           int,
	has_radius:       bool,
	panel_bg:         string,
	panel_bg2:        string,
	panel_grad:       string,
	panel_a:          int,
	has_panel_a:      bool,
	backdrop_blur:    int,
	has_blur:         bool,
	border:           string,
	border_a:         int,
	has_border_a:     bool,
	shadow:           int,
	has_shadow:       bool,
	shadow_rgb:       string,
	shadow_dy:        int,
	has_shadow_dy:    bool,
	shadow_a:         int,
	has_shadow_a:     bool,
	active_bg:        string,
	active_a:         int,
	has_active_a:     bool,
	active_fg:        int,
	has_active_fg:    bool,
	active_pad_x:     int,
	has_active_pad_x: bool,
	active_pad_y:     int,
	has_active_pad_y: bool,
	hover_bg:         string,
	hover_a:          int,
	has_hover_a:      bool,
}

Cached_Surface :: struct {
	fingerprint: string,
	width:       int,
	height:      int,
	bucket:      i64,
	ok:          bool,
	ansi:        string,
	layer:       Layer_Spec,
}

Sidebar_Layer :: struct {
	active:           bool,
	last_cfg:         string,
	last_uikit:       string,
	last_content:     string,
	act_active:       bool,
	last_act_cfg:     string,
	last_act_uikit:   string,
	last_act_content: string,
	hov_active:       bool,
	last_hov_cfg:     string,
	last_hov_uikit:   string,
	last_hov_content: string,
	allocator:        runtime.Allocator,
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
	config:        Config,
	process:       os.Process,
	stdin_w:       ^os.File,
	stdout_r:      ^os.File,
	running:       bool,
	failed:        bool,
	cache:         map[string]Cached_Line,
	surface_cache: map[string]Cached_Surface,
	allocator:     runtime.Allocator,
}

layer_spec_destroy :: proc(layer: ^Layer_Spec) {
	delete(layer.role)
	delete(layer.state)
	delete(layer.panel_bg)
	delete(layer.panel_bg2)
	delete(layer.panel_grad)
	delete(layer.border)
	delete(layer.shadow_rgb)
	delete(layer.active_bg)
	delete(layer.hover_bg)
	layer^ = {}
}

cached_surface_destroy :: proc(entry: ^Cached_Surface) {
	delete(entry.fingerprint)
	delete(entry.ansi)
	layer_spec_destroy(&entry.layer)
	entry^ = {}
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
		sidebar    = strings.clone(cfg.sidebar, allocator),
		refresh_ms = cfg.refresh_ms,
	}
	client.cache = make(map[string]Cached_Line, allocator)
	client.surface_cache = make(map[string]Cached_Surface, allocator)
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
	for key, &entry in client.surface_cache {
		delete(key)
		cached_surface_destroy(&entry)
	}
	delete(client.surface_cache)
	delete(client.config.exec)
	delete(client.config.header)
	delete(client.config.footer)
	delete(client.config.dialog)
	delete(client.config.empty)
	delete(client.config.sidebar)
	client^ = {}
}

term_has_osc :: proc(code: string) -> bool {
	if tui.ext_osc_disabled() do return false
	caps := tui.ext_osc_caps()
	switch code {
	case "44200": if caps.has_44200 do return true
	case "44300": if caps.has_44300 do return true
	case "44401": if caps.has_44401 do return true
	case "44600": if caps.has_44600 do return true
	}
	spec, ok := os.lookup_env("TERM_EXT_OSC", context.temp_allocator)
	if !ok || spec == "" do return false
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

client_enabled :: proc(client: ^Client) -> bool {
	return client != nil && client.config.exec != "" && !client.failed
}

client_has_footer :: proc(client: ^Client) -> bool {
	return client_enabled(client) && client.config.footer != ""
}

client_has_sidebar :: proc(client: ^Client) -> bool {
	return client_enabled(client) && client.config.sidebar != ""
}

client_has_sidebar_layer :: proc(client: ^Client) -> bool {
	return client_has_sidebar(client) && term_has_osc("44200")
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
	return build_request_json_ex(zone, "run", width, 1, false, ctx, now_ms, allocator)
}

build_request_json_ex :: proc(
	zone: string,
	mode: string,
	width: int,
	height: int,
	want_layer: bool,
	ctx: Context,
	now_ms: i64,
	allocator := context.temp_allocator,
) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, `{"select":[`)
	write_json_string(&b, zone)
	fmt.sbprintf(&b, `],"mode":`)
	write_json_string(&b, mode)
	if want_layer {
		strings.write_string(&b, `,"layer":"on"`)
	}
	fmt.sbprintf(&b, `,"width":%d,"height":%d,"now_ms":%d,"context":{{"values":{{`, max(width, 1), max(height, 1), now_ms)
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
	if len(ctx.sidebar_tabs) > 0 || ctx.sidebar_height > 0 {
		kv_int(&b, &first, "sidebar_width", ctx.sidebar_width)
		kv_int(&b, &first, "sidebar_height", ctx.sidebar_height)
		kv_int(&b, &first, "sidebar_origin", ctx.sidebar_origin)
		kv_int(&b, &first, "sidebar_slot", ctx.sidebar_slot)
		kv_int(&b, &first, "sidebar_icon_scale", max(ctx.sidebar_icon_scale, 1))
		kv_int(&b, &first, "help_row", ctx.help_row)
		kv_bool(&b, &first, "hover_help", ctx.hover_help)
		if !first do strings.write_byte(&b, ',')
		first = false
		strings.write_string(&b, `"sidebar_tabs":[`)
		for tab, idx in ctx.sidebar_tabs {
			if idx > 0 do strings.write_byte(&b, ',')
			strings.write_string(&b, `{"name":`)
			write_json_string(&b, tab.name)
			strings.write_string(&b, `,"icon":`)
			write_json_string(&b, tab.icon)
			strings.write_string(&b, `,"active":`)
			strings.write_string(&b, tab.active ? "true" : "false")
			strings.write_string(&b, `,"hover":`)
			strings.write_string(&b, tab.hover ? "true" : "false")
			strings.write_byte(&b, '}')
		}
		strings.write_byte(&b, ']')
	}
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

	was_running := client.running
	if !client_ensure_started(client) do return nil, false
	if len(req_json) > MAX_FRAME do return nil, false
	timeout_ms := READ_TIMEOUT_MS if was_running else STARTUP_READ_TIMEOUT_MS

	n := u32(len(req_json))
	hdr := [4]byte{byte(n >> 24), byte(n >> 16), byte(n >> 8), byte(n)}
	if !write_all(client.stdin_w, hdr[:]) || !write_all(client.stdin_w, transmute([]byte)req_json) {
		client_stop(client)
		client.failed = true
		return nil, false
	}

	resp_hdr: [4]byte
	if !read_exact_timeout(client.stdout_r, resp_hdr[:], timeout_ms) {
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
	if !read_exact_timeout(client.stdout_r, body, timeout_ms) {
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

json_int_field :: proc(obj: json.Object, key: string) -> (int, bool) {
	val, found := obj[key]
	if !found do return 0, false
	#partial switch v in val {
	case json.Integer: return int(v), true
	case json.Float: return int(v), true
	}
	return 0, false
}

json_str_field :: proc(obj: json.Object, key: string, allocator := context.allocator) -> (string, bool) {
	val, found := obj[key]
	if !found do return "", false
	s, ok := val.(json.String)
	if !ok do return "", false
	return strings.clone(s, allocator), true
}

parse_layer_spec :: proc(obj: json.Object, allocator := context.allocator) -> Layer_Spec {
	spec := Layer_Spec{present = true}
	if s, ok := json_str_field(obj, "role", allocator); ok do spec.role = s
	if s, ok := json_str_field(obj, "state", allocator); ok do spec.state = s
	if s, ok := json_str_field(obj, "panel_bg", allocator); ok do spec.panel_bg = s
	if s, ok := json_str_field(obj, "panel_bg2", allocator); ok do spec.panel_bg2 = s
	if s, ok := json_str_field(obj, "panel_grad", allocator); ok do spec.panel_grad = s
	if s, ok := json_str_field(obj, "border", allocator); ok do spec.border = s
	if s, ok := json_str_field(obj, "shadow_rgb", allocator); ok do spec.shadow_rgb = s
	if v, ok := json_int_field(obj, "pad_x"); ok { spec.pad_x = v; spec.has_pad_x = true }
	if v, ok := json_int_field(obj, "pad_y"); ok { spec.pad_y = v; spec.has_pad_y = true }
	if v, ok := json_int_field(obj, "border_w"); ok { spec.border_w = v; spec.has_border_w = true }
	if v, ok := json_int_field(obj, "radius"); ok { spec.radius = v; spec.has_radius = true }
	if v, ok := json_int_field(obj, "panel_a"); ok { spec.panel_a = v; spec.has_panel_a = true }
	if v, ok := json_int_field(obj, "backdrop_blur"); ok { spec.backdrop_blur = v; spec.has_blur = true }
	if v, ok := json_int_field(obj, "border_a"); ok { spec.border_a = v; spec.has_border_a = true }
	if v, ok := json_int_field(obj, "shadow"); ok { spec.shadow = v; spec.has_shadow = true }
	if v, ok := json_int_field(obj, "shadow_dy"); ok { spec.shadow_dy = v; spec.has_shadow_dy = true }
	if v, ok := json_int_field(obj, "shadow_a"); ok { spec.shadow_a = v; spec.has_shadow_a = true }
	if s, ok := json_str_field(obj, "active_bg", allocator); ok do spec.active_bg = s
	if v, ok := json_int_field(obj, "active_a"); ok { spec.active_a = v; spec.has_active_a = true }
	if v, ok := json_int_field(obj, "active_fg"); ok { spec.active_fg = v; spec.has_active_fg = true }
	if v, ok := json_int_field(obj, "active_pad_x"); ok { spec.active_pad_x = v; spec.has_active_pad_x = true }
	if v, ok := json_int_field(obj, "active_pad_y"); ok { spec.active_pad_y = v; spec.has_active_pad_y = true }
	if s, ok := json_str_field(obj, "hover_bg", allocator); ok do spec.hover_bg = s
	if v, ok := json_int_field(obj, "hover_a"); ok { spec.hover_a = v; spec.has_hover_a = true }
	return spec
}

parse_response_surface :: proc(body: []byte, allocator := context.allocator) -> (ansi: string, layer: Layer_Spec, ok: bool) {
	val, err := json.parse(body, allocator = context.temp_allocator)
	if err != nil do return "", {}, false
	root, is_obj := val.(json.Object)
	if !is_obj do return "", {}, false
	ok_val, has_ok := root["ok"].(json.Boolean)
	if !has_ok || !ok_val do return "", {}, false
	out_obj, has_out := root["output"].(json.Object)
	if !has_out do return "", {}, false
	ansi_s, has_ansi := out_obj["ansi"].(json.String)
	if !has_ansi do return "", {}, false
	if layer_val, has_layer := out_obj["layer"]; has_layer {
		if layer_obj, is_lobj := layer_val.(json.Object); is_lobj {
			layer = parse_layer_spec(layer_obj, allocator)
		}
	}
	return strings.clone(ansi_s, allocator), layer, true
}

render_surface :: proc(
	client: ^Client,
	zone: string,
	width, height: int,
	ctx: Context,
	now_ms: i64,
) -> (ansi: string, layer: Layer_Spec, ok: bool) {
	if !client_enabled(client) || zone == "" || width <= 0 || height <= 0 do return "", {}, false
	bucket: i64 = 0
	if client.config.refresh_ms > 0 {
		bucket = now_ms / i64(client.config.refresh_ms)
	}
	fp_b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&fp_b, "%s|%d|%d|%d|%d|%d|%d|%v", zone, width, height, ctx.sidebar_origin, ctx.sidebar_slot, max(ctx.sidebar_icon_scale, 1), ctx.help_row, ctx.hover_help)
	for tab in ctx.sidebar_tabs {
		fmt.sbprintf(&fp_b, "|%s:%s:%v:%v", tab.name, tab.icon, tab.active, tab.hover)
	}
	fp := strings.to_string(fp_b)
	if entry, found := &client.surface_cache[zone]; found {
		if entry.width == width && entry.height == height && entry.bucket == bucket && entry.fingerprint == fp {
			return entry.ansi, entry.layer, entry.ok
		}
	}

	was_running := client.running
	if !client_ensure_started(client) do return "", {}, false
	req_json := build_request_json_ex(zone, "surface", width, height, true, ctx, now_ms, context.temp_allocator)
	if len(req_json) > MAX_FRAME do return "", {}, false
	timeout_ms := READ_TIMEOUT_MS if was_running else STARTUP_READ_TIMEOUT_MS

	n := u32(len(req_json))
	hdr := [4]byte{byte(n >> 24), byte(n >> 16), byte(n >> 8), byte(n)}
	if !write_all(client.stdin_w, hdr[:]) || !write_all(client.stdin_w, transmute([]byte)req_json) {
		client_stop(client)
		client.failed = true
		return "", {}, false
	}

	resp_hdr: [4]byte
	if !read_exact_timeout(client.stdout_r, resp_hdr[:], timeout_ms) {
		client_stop(client)
		client.failed = true
		return "", {}, false
	}
	resp_len := (u32(resp_hdr[0]) << 24) | (u32(resp_hdr[1]) << 16) | (u32(resp_hdr[2]) << 8) | u32(resp_hdr[3])
	if resp_len == 0 || resp_len > MAX_FRAME {
		client_stop(client)
		client.failed = true
		return "", {}, false
	}
	body := make([]byte, int(resp_len), context.temp_allocator)
	if !read_exact_timeout(client.stdout_r, body, timeout_ms) {
		client_stop(client)
		client.failed = true
		return "", {}, false
	}

	parsed_ansi, parsed_layer, parsed_ok := parse_response_surface(body, client.allocator)
	if existing, found := &client.surface_cache[zone]; found {
		cached_surface_destroy(existing)
		existing^ = Cached_Surface{
			fingerprint = strings.clone(fp, client.allocator),
			width       = width,
			height      = height,
			bucket      = bucket,
			ok          = parsed_ok,
			ansi        = parsed_ansi,
			layer       = parsed_layer,
		}
		return existing.ansi, existing.layer, existing.ok
	}
	key := strings.clone(zone, client.allocator)
	client.surface_cache[key] = Cached_Surface{
		fingerprint = strings.clone(fp, client.allocator),
		width       = width,
		height      = height,
		bucket      = bucket,
		ok          = parsed_ok,
		ansi        = parsed_ansi,
		layer       = parsed_layer,
	}
	entry := &client.surface_cache[key]
	return entry.ansi, entry.layer, entry.ok
}

sidebar_layer_init :: proc(sl: ^Sidebar_Layer, allocator := context.allocator) {
	sl^ = {allocator = allocator}
}

sidebar_layer_destroy :: proc(sl: ^Sidebar_Layer) {
	delete(sl.last_cfg)
	delete(sl.last_uikit)
	delete(sl.last_content)
	delete(sl.last_act_cfg)
	delete(sl.last_act_uikit)
	delete(sl.last_act_content)
	delete(sl.last_hov_cfg)
	delete(sl.last_hov_uikit)
	delete(sl.last_hov_content)
	sl^ = {}
}

format_surface_rows :: proc(ansi: string, max_rows: int, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	rest := ansi
	row := 0
	for row < max_rows {
		line := rest
		has_more := false
		if idx := strings.index_byte(rest, '\n'); idx >= 0 {
			line = rest[:idx]
			rest = rest[idx + 1:]
			has_more = true
		} else {
			rest = ""
		}
		if len(line) > 0 && line[len(line) - 1] == '\r' {
			line = line[:len(line) - 1]
		}
		if len(line) > 0 {
			fmt.sbprintf(&b, "\x1b[%d;1H%s", row + 1, line)
		}
		row += 1
		if !has_more do break
	}
	strings.write_string(&b, "\x1b[0m")
	return strings.to_string(b)
}

sidebar_layer_clear :: proc(sl: ^Sidebar_Layer, active_tty: bool) {
	if !sl.active && !sl.act_active && !sl.hov_active do return
	if active_tty {
		out := strings.builder_make(context.temp_allocator)
		if sl.hov_active do strings.write_string(&out, "\x1b]44600;del;id=trek.sb.hover;anim=0\x1b\\\x1b]44200;free;layer=trek.sb.hover\x1b\\")
		if sl.act_active do strings.write_string(&out, "\x1b]44600;del;id=trek.sb.active;anim=0\x1b\\\x1b]44200;free;layer=trek.sb.active\x1b\\")
		if sl.active do strings.write_string(&out, "\x1b]44600;del;id=trek.sidebar;anim=0\x1b\\\x1b]44200;free;layer=trek.sidebar\x1b\\")
		if s := strings.to_string(out); len(s) > 0 do _, _ = os.write_string(os.stdout, s)
	}
	sl.active = false
	sl.act_active = false
	sl.hov_active = false
	delete(sl.last_cfg); sl.last_cfg = ""
	delete(sl.last_uikit); sl.last_uikit = ""
	delete(sl.last_content); sl.last_content = ""
	delete(sl.last_act_cfg); sl.last_act_cfg = ""
	delete(sl.last_act_uikit); sl.last_act_uikit = ""
	delete(sl.last_act_content); sl.last_act_content = ""
	delete(sl.last_hov_cfg); sl.last_hov_cfg = ""
	delete(sl.last_hov_uikit); sl.last_hov_uikit = ""
	delete(sl.last_hov_content); sl.last_hov_content = ""
}

format_scaled_sidebar :: proc(
	items: []Sidebar_Icon_Item,
	h: int,
	help_row: int,
	hover_help: bool,
	scale: int,
	allocator := context.temp_allocator,
) -> string {
	b := strings.builder_make(allocator)
	for item in items {
		if item.active || item.hover do continue
		if item.row < 0 || item.row + scale > h do continue
		fmt.sbprintf(&b, "\x1b[%d;1H\x1b[0;38;5;245;2m\x1b]66;s=%d:v=2:h=2;%s\x1b\\", item.row + 1, scale, item.icon)
	}
	if help_row >= 0 && help_row + scale <= h {
		if hover_help {
			fmt.sbprintf(&b, "\x1b[%d;1H\x1b[0;38;5;15;1m\x1b]66;s=%d:v=2:h=2;?\x1b\\", help_row + 1, scale)
		} else {
			fmt.sbprintf(&b, "\x1b[%d;1H\x1b[0;38;5;245;2m\x1b]66;s=%d:v=2:h=2;?\x1b\\", help_row + 1, scale)
		}
	}
	strings.write_string(&b, "\x1b[0m")
	return strings.to_string(b)
}

sidebar_layer_flush :: proc(
	sl: ^Sidebar_Layer,
	active_tty: bool,
	visible: bool,
	x, y, w, h: int,
	ansi: string,
	layer: Layer_Spec,
	active_row := -1,
	active_icon := "",
	hover_row := -1,
	hover_icon := "",
	items: []Sidebar_Icon_Item = nil,
	help_row := -1,
	hover_help := false,
	icon_scale := 1,
) {
	if !active_tty || !visible || !layer.present || w <= 0 || h <= 0 || !term_has_osc("44200") {
		sidebar_layer_clear(sl, active_tty)
		return
	}
	scale := clamp(icon_scale, 1, 7)
	use_uikit := term_has_osc("44600") && layer.role != ""
	out := strings.builder_make(context.temp_allocator)

	if !sl.active {
		strings.write_string(&out, "\x1b]44200;alloc;name=trek.sidebar;z=2;pin=1;sticky=1;quiet=1\x1b\\")
		sl.active = true
	}

	cfg_b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&cfg_b, "layer=trek.sidebar;z=2;pin=1;vis=1;local=1;clip=1;rx=%dc;ry=%dc;rw=%dc;rh=%dc", x, y, w, h)
	if use_uikit {
		strings.write_string(&cfg_b, ";panel_a=0;backdrop_blur=0;radius=0;pad_x=0;pad_y=0")
	} else {
		if layer.panel_bg != "" do fmt.sbprintf(&cfg_b, ";panel_bg=%s", layer.panel_bg)
		if layer.panel_bg2 != "" do fmt.sbprintf(&cfg_b, ";panel_bg2=%s", layer.panel_bg2)
		if layer.panel_grad != "" do fmt.sbprintf(&cfg_b, ";panel_grad=%s", layer.panel_grad)
		if layer.has_panel_a do fmt.sbprintf(&cfg_b, ";panel_a=%d", layer.panel_a)
		if layer.has_blur do fmt.sbprintf(&cfg_b, ";backdrop_blur=%d", layer.backdrop_blur)
		if layer.border != "" do fmt.sbprintf(&cfg_b, ";border=%s", layer.border)
		if layer.has_border_a do fmt.sbprintf(&cfg_b, ";border_a=%d", layer.border_a)
		if layer.has_border_w do fmt.sbprintf(&cfg_b, ";border_w=%d", layer.border_w)
		if layer.has_radius do fmt.sbprintf(&cfg_b, ";radius=%d", layer.radius)
		if layer.has_pad_x do fmt.sbprintf(&cfg_b, ";pad_x=%d", layer.pad_x)
		if layer.has_pad_y do fmt.sbprintf(&cfg_b, ";pad_y=%d", layer.pad_y)
		if layer.has_shadow && layer.shadow > 0 do fmt.sbprintf(&cfg_b, ";shadow=%d", layer.shadow)
		if layer.shadow_rgb != "" do fmt.sbprintf(&cfg_b, ";shadow_rgb=%s", layer.shadow_rgb)
		if layer.has_shadow_dy do fmt.sbprintf(&cfg_b, ";shadow_dy=%d", layer.shadow_dy)
		if layer.has_shadow_a do fmt.sbprintf(&cfg_b, ";shadow_a=%d", layer.shadow_a)
	}
	cfg_str := strings.to_string(cfg_b)
	if cfg_str != sl.last_cfg {
		fmt.sbprintf(&out, "\x1b]44200;cfg;%s\x1b\\", cfg_str)
		delete(sl.last_cfg)
		sl.last_cfg = strings.clone(cfg_str, sl.allocator)
	}

	if use_uikit {
		uk_b := strings.builder_make(context.temp_allocator)
		st := layer.state if layer.state != "" else "focused"
		fmt.sbprintf(&uk_b, "set;id=trek.sidebar;role=%s;layer=trek.sidebar;z=2;state=%s;anim=0", layer.role, st)
		if layer.has_pad_x do fmt.sbprintf(&uk_b, ";pad_x=%d", layer.pad_x)
		if layer.has_pad_y do fmt.sbprintf(&uk_b, ";pad_y=%d", layer.pad_y)
		if layer.has_border_w do fmt.sbprintf(&uk_b, ";border_w=%d", layer.border_w)
		if layer.has_radius do fmt.sbprintf(&uk_b, ";radius=%d", layer.radius)
		uk_str := strings.to_string(uk_b)
		if uk_str != sl.last_uikit {
			fmt.sbprintf(&out, "\x1b]44600;%s\x1b\\", uk_str)
			delete(sl.last_uikit)
			sl.last_uikit = strings.clone(uk_str, sl.allocator)
		}
	}

	formatted := scale > 1 ? format_scaled_sidebar(items, h, help_row, hover_help, scale, context.temp_allocator) : format_surface_rows(ansi, h, context.temp_allocator)
	if formatted != sl.last_content {
		fmt.sbprintf(&out, "\x1b]44200;clear;layer=trek.sidebar\x1b\\\x1b]44201;use;layer=trek.sidebar;own_cursor=1;ba=auto\x1b\\%s\x1b]44201;end\x1b\\", formatted)
		delete(sl.last_content)
		sl.last_content = strings.clone(formatted, sl.allocator)
	}

	band_px := layer.active_pad_x if layer.has_active_pad_x else max(layer.pad_x - layer.border_w, 0)
	band_py := layer.active_pad_y if layer.has_active_pad_y else 4

	if layer.hover_bg != "" && hover_row >= 0 && hover_row + scale <= h && hover_row != active_row {
		if !sl.hov_active {
			strings.write_string(&out, "\x1b]44200;alloc;name=trek.sb.hover;z=3;pin=1;sticky=1;quiet=1\x1b\\")
			sl.hov_active = true
		}
		ha := layer.hover_a if layer.has_hover_a else 85
		hcfg: string
		if use_uikit {
			hcfg = fmt.aprintf(
				"layer=trek.sb.hover;z=3;pin=1;vis=1;local=1;clip=1;rx=%dc;ry=%dc;rw=%dc;rh=%dc;panel_a=0;backdrop_blur=0;radius=0;pad_x=0;pad_y=0",
				x, y + hover_row, w, scale,
				allocator = context.temp_allocator,
			)
		} else {
			hcfg = fmt.aprintf(
				"layer=trek.sb.hover;z=3;pin=1;vis=1;local=1;clip=1;rx=%dc;ry=%dc;rw=%dc;rh=%dc;panel_bg=%s;panel_a=%d;pad_x=%d;pad_y=%d;border_w=0;radius=0",
				x, y + hover_row, w, scale, layer.hover_bg, ha, band_px, band_py,
				allocator = context.temp_allocator,
			)
		}
		if hcfg != sl.last_hov_cfg {
			fmt.sbprintf(&out, "\x1b]44200;cfg;%s\x1b\\", hcfg)
			delete(sl.last_hov_cfg)
			sl.last_hov_cfg = strings.clone(hcfg, sl.allocator)
		}
		if use_uikit {
			huk := fmt.aprintf(
				"set;id=trek.sb.hover;role=panel;layer=trek.sb.hover;z=3;state=focused;decor=none;bg=%s;panel_a=%d;pad_x=%d;pad_y=%d;border_w=0;radius=0;shadow=0;blur=0;anim=0",
				layer.hover_bg, ha, band_px, band_py,
				allocator = context.temp_allocator,
			)
			if huk != sl.last_hov_uikit {
				fmt.sbprintf(&out, "\x1b]44600;%s\x1b\\", huk)
				delete(sl.last_hov_uikit)
				sl.last_hov_uikit = strings.clone(huk, sl.allocator)
			}
		}
		hcnt: string
		if scale > 1 {
			hcnt = fmt.aprintf("\x1b[1;1H\x1b[0;38;5;15m\x1b]66;s=%d:v=2:h=2;%s\x1b\\\x1b[0m", scale, hover_icon, allocator = context.temp_allocator)
		} else {
			hcnt = w >= 3 ? fmt.aprintf("\x1b[1;1H\x1b[0;38;5;15m %s \x1b[0m", hover_icon, allocator = context.temp_allocator) : fmt.aprintf("\x1b[1;1H\x1b[0;38;5;15m%s\x1b[0m", hover_icon, allocator = context.temp_allocator)
		}
		if hcnt != sl.last_hov_content {
			fmt.sbprintf(&out, "\x1b]44200;clear;layer=trek.sb.hover\x1b\\\x1b]44201;use;layer=trek.sb.hover;own_cursor=1;ba=auto\x1b\\%s\x1b]44201;end\x1b\\", hcnt)
			delete(sl.last_hov_content)
			sl.last_hov_content = strings.clone(hcnt, sl.allocator)
		}
	} else if sl.hov_active {
		strings.write_string(&out, "\x1b]44600;del;id=trek.sb.hover;anim=0\x1b\\\x1b]44200;free;layer=trek.sb.hover\x1b\\")
		sl.hov_active = false
		delete(sl.last_hov_cfg); sl.last_hov_cfg = ""
		delete(sl.last_hov_uikit); sl.last_hov_uikit = ""
		delete(sl.last_hov_content); sl.last_hov_content = ""
	}

	if layer.active_bg != "" && active_row >= 0 && active_row + scale <= h {
		if !sl.act_active {
			strings.write_string(&out, "\x1b]44200;alloc;name=trek.sb.active;z=4;pin=1;sticky=1;quiet=1\x1b\\")
			sl.act_active = true
		}
		aa := layer.active_a if layer.has_active_a else 100
		afg := layer.active_fg if layer.has_active_fg else 0
		acfg: string
		if use_uikit {
			acfg = fmt.aprintf(
				"layer=trek.sb.active;z=4;pin=1;vis=1;local=1;clip=1;rx=%dc;ry=%dc;rw=%dc;rh=%dc;panel_a=0;backdrop_blur=0;radius=0;pad_x=0;pad_y=0",
				x, y + active_row, w, scale,
				allocator = context.temp_allocator,
			)
		} else {
			acfg = fmt.aprintf(
				"layer=trek.sb.active;z=4;pin=1;vis=1;local=1;clip=1;rx=%dc;ry=%dc;rw=%dc;rh=%dc;panel_bg=%s;panel_a=%d;pad_x=%d;pad_y=%d;border_w=0;radius=0",
				x, y + active_row, w, scale, layer.active_bg, aa, band_px, band_py,
				allocator = context.temp_allocator,
			)
		}
		if acfg != sl.last_act_cfg {
			fmt.sbprintf(&out, "\x1b]44200;cfg;%s\x1b\\", acfg)
			delete(sl.last_act_cfg)
			sl.last_act_cfg = strings.clone(acfg, sl.allocator)
		}
		if use_uikit {
			auk := fmt.aprintf(
				"set;id=trek.sb.active;role=panel;layer=trek.sb.active;z=4;state=focused;decor=none;bg=%s;panel_a=%d;pad_x=%d;pad_y=%d;border_w=0;radius=0;shadow=0;blur=0;anim=0",
				layer.active_bg, aa, band_px, band_py,
				allocator = context.temp_allocator,
			)
			if auk != sl.last_act_uikit {
				fmt.sbprintf(&out, "\x1b]44600;%s\x1b\\", auk)
				delete(sl.last_act_uikit)
				sl.last_act_uikit = strings.clone(auk, sl.allocator)
			}
		}
		acnt: string
		if scale > 1 {
			acnt = fmt.aprintf("\x1b[1;1H\x1b[0;38;5;%d;1m\x1b]66;s=%d:v=2:h=2;%s\x1b\\\x1b[0m", afg, scale, active_icon, allocator = context.temp_allocator)
		} else {
			acnt = w >= 3 ? fmt.aprintf("\x1b[1;1H\x1b[0;38;5;%d;1m %s \x1b[0m", afg, active_icon, allocator = context.temp_allocator) : fmt.aprintf("\x1b[1;1H\x1b[0;38;5;%d;1m%s\x1b[0m", afg, active_icon, allocator = context.temp_allocator)
		}
		if acnt != sl.last_act_content {
			fmt.sbprintf(&out, "\x1b]44200;clear;layer=trek.sb.active\x1b\\\x1b]44201;use;layer=trek.sb.active;own_cursor=1;ba=auto\x1b\\%s\x1b]44201;end\x1b\\", acnt)
			delete(sl.last_act_content)
			sl.last_act_content = strings.clone(acnt, sl.allocator)
		}
	} else if sl.act_active {
		strings.write_string(&out, "\x1b]44600;del;id=trek.sb.active;anim=0\x1b\\\x1b]44200;free;layer=trek.sb.active\x1b\\")
		sl.act_active = false
		delete(sl.last_act_cfg); sl.last_act_cfg = ""
		delete(sl.last_act_uikit); sl.last_act_uikit = ""
		delete(sl.last_act_content); sl.last_act_content = ""
	}

	payload := strings.to_string(out)
	if len(payload) > 0 {
		_, _ = os.write_string(os.stdout, payload)
	}
}
