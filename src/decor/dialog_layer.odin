package decor

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import tui "../tui"

Dialog_Pill :: struct {
	x:        int,
	y:        int,
	w:        int,
	h:        int,
	fill:     string,
	alpha:    int,
	r:        int,
	stroke:   string,
	stroke_a: int,
}

Dialog_Layer :: struct {
	active:       bool,
	last_cfg:     string,
	last_uikit:   string,
	last_pills:   string,
	last_content: string,
	allocator:    runtime.Allocator,
}

DIALOG_LAYER_NAME :: "trek.dialog"
DIALOG_LAYER_Z :: 50

dialog_layer_init :: proc(dl: ^Dialog_Layer, allocator := context.allocator) {
	dl^ = {allocator = allocator}
}

dialog_layer_destroy :: proc(dl: ^Dialog_Layer) {
	delete(dl.last_cfg)
	delete(dl.last_uikit)
	delete(dl.last_pills)
	delete(dl.last_content)
	dl^ = {}
}

dialog_layer_clear :: proc(dl: ^Dialog_Layer, active_tty: bool) {
	if !dl.active do return
	if active_tty {
		_, _ = os.write_string(
			os.stdout,
			"\x1b]44600;del;id=trek.dialog;anim=0\x1b\\\x1b]44200;free;layer=trek.dialog\x1b\\",
		)
	}
	dl.active = false
	delete(dl.last_cfg); dl.last_cfg = ""
	delete(dl.last_uikit); dl.last_uikit = ""
	delete(dl.last_pills); dl.last_pills = ""
	delete(dl.last_content); dl.last_content = ""
}

@(private = "file")
append_sgr_color :: proc(b: ^strings.Builder, prefix: int, col: tui.Color) {
	switch col.kind {
	case .Default:
	case .Indexed:
		fmt.sbprintf(b, ";%d;5;%d", prefix, col.index)
	case .RGB:
		fmt.sbprintf(b, ";%d;2;%d;%d;%d", prefix, col.r, col.g, col.b)
	}
}

// Serialize a dialog scratch buffer into ANSI positioned rows for OSC 44201.
dialog_layer_serialize_buffer :: proc(buf: ^tui.Buffer, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	for row in 0 ..< buf.height {
		fmt.sbprintf(&b, "\x1b[%d;1H", row + 1)
		has_prev := false
		prev_style: tui.Style
		col := 0
		for col < buf.width {
			cell, ok := tui.buffer_get(buf, col, row)
			if !ok {
				col += 1
				continue
			}
			if cell.continuation {
				col += 1
				continue
			}
			if !has_prev || cell.style != prev_style {
				strings.write_string(&b, "\x1b[0")
				append_sgr_color(&b, 38, cell.style.fg)
				append_sgr_color(&b, 48, cell.style.bg)
				if .Bold in cell.style.attrs do strings.write_string(&b, ";1")
				if .Dim in cell.style.attrs do strings.write_string(&b, ";2")
				if .Italic in cell.style.attrs do strings.write_string(&b, ";3")
				if .Underline in cell.style.attrs do strings.write_string(&b, ";4")
				if .Reverse in cell.style.attrs do strings.write_string(&b, ";7")
				strings.write_byte(&b, 'm')
				prev_style = cell.style
				has_prev = true
			}
			ch := cell.rune if cell.rune != 0 else ' '
			strings.write_rune(&b, ch)
			col += 1
		}
	}
	strings.write_string(&b, "\x1b[0m")
	return strings.to_string(b)
}

dialog_layer_format_pills :: proc(pills: []Dialog_Pill, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	for p, idx in pills {
		if p.w <= 0 || p.h <= 0 do continue
		fmt.sbprintf(
			&b,
			"\x1b]44300;rect;id=trek.dialog_p%d;layer=trek.dialog;z=-1;pin=1;x=%d;y=%d;w=%d;h=%d;r=%d;fa=%d",
			idx, p.x, p.y, p.w, p.h, p.r, p.alpha,
		)
		if p.fill != "" do fmt.sbprintf(&b, ";fill=%s", p.fill)
		if p.stroke != "" && p.stroke_a > 0 {
			fmt.sbprintf(&b, ";stroke=%s;sw=1;sa=%d", p.stroke, p.stroke_a)
		}
		strings.write_string(&b, "\x1b\\")
	}
	return strings.to_string(b)
}

// Flush the modal dialog onto term's OSC 44200/44300/44600 layer (z=50, role=modal),
// matching hexe's drawInBoundsGlass + stageOverlayCardWithChrome.
dialog_layer_flush :: proc(
	dl: ^Dialog_Layer,
	active_tty: bool,
	visible: bool,
	x, y, w, h: int,
	ansi: string,
	pills: []Dialog_Pill,
) {
	caps := tui.ext_osc_caps()
	if !active_tty || !visible || w <= 0 || h <= 0 || !caps.has_44200 {
		dialog_layer_clear(dl, active_tty)
		return
	}

	out := strings.builder_make(context.temp_allocator)
	if !dl.active {
		fmt.sbprintf(&out, "\x1b]44200;alloc;name=%s;z=%d;pin=1;quiet=1\x1b\\", DIALOG_LAYER_NAME, DIALOG_LAYER_Z)
		dl.active = true
	}

	cells_dirty := ansi != dl.last_content
	if cells_dirty {
		fmt.sbprintf(&out, "\x1b]44200;clear;layer=%s\x1b\\", DIALOG_LAYER_NAME)
	}

	cfg_b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(
		&cfg_b,
		"layer=%s;z=%d;pin=1;rx=%dc;ry=%dc;rw=%dc;rh=%dc;local=1;clip=1;vis=1;a=100;cursor_vis=0",
		DIALOG_LAYER_NAME, DIALOG_LAYER_Z, x, y, w, h,
	)
	if caps.has_44600 {
		strings.write_string(&cfg_b, ";panel_a=0;backdrop_blur=0;radius=0;pad_x=0;pad_y=0")
	} else {
		strings.write_string(&cfg_b, ";panel_bg=bg+10;panel_bg2=bg+4;panel_a=90;backdrop_blur=22;radius=12;pad_x=16;pad_y=10;border=p1;border_a=55;border_w=1;shadow=16;shadow_dx=0;shadow_dy=4;shadow_a=45")
	}
	cfg_str := strings.to_string(cfg_b)
	if cfg_str != dl.last_cfg {
		fmt.sbprintf(&out, "\x1b]44200;cfg;%s\x1b\\", cfg_str)
		delete(dl.last_cfg)
		dl.last_cfg = strings.clone(cfg_str, dl.allocator)
	}

	if caps.has_44600 {
		uk_str := fmt.aprintf("set;id=%s;role=modal;layer=%s;z=%d;state=focused", DIALOG_LAYER_NAME, DIALOG_LAYER_NAME, DIALOG_LAYER_Z, allocator = context.temp_allocator)
		if uk_str != dl.last_uikit {
			fmt.sbprintf(&out, "\x1b]44600;%s\x1b\\", uk_str)
			delete(dl.last_uikit)
			dl.last_uikit = strings.clone(uk_str, dl.allocator)
		}
	}

	if caps.has_44300 {
		pills_str := dialog_layer_format_pills(pills, context.temp_allocator)
		if cells_dirty || pills_str != dl.last_pills {
			if !cells_dirty {
				// Clear layer shapes before re-emitting when only pills changed.
				fmt.sbprintf(&out, "\x1b]44200;clear;layer=%s\x1b\\", DIALOG_LAYER_NAME)
				cells_dirty = true
			}
			strings.write_string(&out, pills_str)
			delete(dl.last_pills)
			dl.last_pills = strings.clone(pills_str, dl.allocator)
		}
	}

	if cells_dirty {
		fmt.sbprintf(
			&out,
			"\x1b]44201;use;layer=%s;own_cursor=1;ba=auto\x1b\\%s\x1b]44201;end\x1b\\",
			DIALOG_LAYER_NAME, ansi,
		)
		delete(dl.last_content)
		dl.last_content = strings.clone(ansi, dl.allocator)
	}

	if payload := strings.to_string(out); len(payload) > 0 {
		_, _ = os.write_string(os.stdout, payload)
	}
}
