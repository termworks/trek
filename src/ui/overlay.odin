package ui

import "base:runtime"
import "core:fmt"
import "core:unicode/utf8"
import decor "../decor"
import model "../model"
import tui "../tui"

Overlay_Kind :: enum {
	None,
	Menu,
	Prompt,
	Confirm,
	Help,
}

Overlay :: struct {
	kind:        Overlay_Kind,
	title:       string,
	entries:     []model.Menu_Entry,
	selected:    int,
	confirm_yes: bool,
	action:      model.Action,
	input:       [dynamic]byte,
	help:        []string,
	allocator:   runtime.Allocator,
}

Overlay_Result :: struct {
	dismiss:  bool,
	submit:   bool,
	action:   model.Action,
	value:    string,
	entry_id: string,
}

DIALOG_CONFIRM_HINT :: "←/→/Tab toggle · Enter confirm · y/n · Esc cancel"
DIALOG_INPUT_HINT :: "Enter confirm · Ctrl+U clear · Esc cancel"
DIALOG_MENU_HINT :: "↑↓/jk move · Enter select · Esc cancel"
DIALOG_HELP_HINT :: "Esc / ? / q close"

GLASS_FG :: tui.Color{kind = .Default}
GLASS_MUTED_FG :: tui.Color{kind = .Indexed, index = 8}
GLASS_ACCENT_FG :: tui.Color{kind = .Indexed, index = 1}
GLASS_HI_FG :: tui.Color{kind = .Indexed, index = 0}
GLASS_BG :: tui.Color{kind = .Default}

OVERLAY_PAD :: 2
OVERLAY_MIN_WIDTH :: 36

overlay_init :: proc(overlay: ^Overlay, allocator := context.allocator) {
	overlay.allocator = allocator
	overlay.input = make([dynamic]byte, allocator)
	overlay.confirm_yes = true
}

overlay_destroy :: proc(overlay: ^Overlay) {
	delete(overlay.input)
	overlay^ = {}
}

overlay_close :: proc(overlay: ^Overlay) {
	overlay.kind = .None
	overlay.title = ""
	overlay.entries = nil
	overlay.help = nil
	overlay.selected = 0
	overlay.confirm_yes = true
	clear(&overlay.input)
}

overlay_menu :: proc(overlay: ^Overlay, title: string, entries: []model.Menu_Entry) {
	overlay_close(overlay)
	overlay.kind = .Menu
	overlay.title = title
	overlay.entries = entries
}

overlay_prompt :: proc(overlay: ^Overlay, title: string, action: model.Action, initial := "") {
	overlay_close(overlay)
	overlay.kind = .Prompt
	overlay.title = title
	overlay.action = action
	append(&overlay.input, ..transmute([]byte)(initial))
}

overlay_confirm :: proc(overlay: ^Overlay, title: string, action: model.Action) {
	overlay_close(overlay)
	overlay.kind = .Confirm
	overlay.title = title
	overlay.action = action
	overlay.confirm_yes = true
}

overlay_help :: proc(overlay: ^Overlay, lines: []string) {
	overlay_close(overlay)
	overlay.kind = .Help
	overlay.title = "Shortcuts"
	overlay.help = lines
}

overlay_append_rune :: proc(overlay: ^Overlay, value: rune) {
	encoded, count := utf8.encode_rune(value)
	append(&overlay.input, ..encoded[:count])
}

overlay_backspace :: proc(overlay: ^Overlay) {
	if len(overlay.input) == 0 do return
	_, width := utf8.decode_last_rune(string(overlay.input[:]))
	n := min(width, len(overlay.input))
	for _ in 0 ..< n do ordered_remove(&overlay.input, len(overlay.input) - 1)
}

overlay_key :: proc(overlay: ^Overlay, key: tui.Key) -> Overlay_Result {
	if overlay.kind == .None do return {}
	if key.code == .Escape {
		return Overlay_Result{dismiss = true}
	}
	switch overlay.kind {
	case .Menu:
		if key.code == .Rune && key.rune == 'q' do return Overlay_Result{dismiss = true}
		if key.code == .Up || (key.code == .Rune && key.rune == 'k') {
			overlay.selected = max(overlay.selected - 1, 0)
		}
		if key.code == .Down || (key.code == .Rune && key.rune == 'j') {
			overlay.selected = min(overlay.selected + 1, max(len(overlay.entries) - 1, 0))
		}
		if key.code == .Rune && key.rune >= '1' && key.rune <= '9' {
			idx := int(key.rune - '1')
			if idx < len(overlay.entries) {
				overlay.selected = idx
				entry := &overlay.entries[idx]
				return Overlay_Result{submit = true, action = entry.action, entry_id = entry.id}
			}
		}
		if key.code == .Enter && len(overlay.entries) > 0 {
			entry := &overlay.entries[overlay.selected]
			return Overlay_Result{submit = true, action = entry.action, entry_id = entry.id}
		}
	case .Prompt:
		if key.code == .Backspace {
			overlay_backspace(overlay)
		} else if key.code == .Rune && .Control in key.modifiers && (key.rune == 'u' || key.rune == 'U') {
			clear(&overlay.input)
		} else if key.code == .Rune && !(.Control in key.modifiers) && !(.Alt in key.modifiers) {
			overlay_append_rune(overlay, key.rune)
		} else if key.code == .Enter {
			return Overlay_Result{submit = true, action = overlay.action, value = string(overlay.input[:])}
		}
	case .Confirm:
		if key.code == .Left || key.code == .Right || key.code == .Tab ||
		   (key.code == .Rune && (key.rune == 'h' || key.rune == 'l')) {
			overlay.confirm_yes = !overlay.confirm_yes
		} else if key.code == .Enter {
			if overlay.confirm_yes {
				return Overlay_Result{submit = true, action = overlay.action}
			}
			return Overlay_Result{dismiss = true}
		} else if key.code == .Rune && (key.rune == 'y' || key.rune == 'Y') {
			return Overlay_Result{submit = true, action = overlay.action}
		} else if key.code == .Rune && (key.rune == 'n' || key.rune == 'N' || key.rune == 'q') {
			return Overlay_Result{dismiss = true}
		}
	case .Help:
		if key.code == .Enter do return Overlay_Result{dismiss = true}
		if key.code == .Rune && (key.rune == 'q' || key.rune == '?') do return Overlay_Result{dismiss = true}
	case .None:
	}
	return {}
}

overlay_paste :: proc(overlay: ^Overlay, value: string) {
	if overlay.kind == .Prompt do append(&overlay.input, ..transmute([]byte)(value))
}

overlay_fill :: proc(buffer: ^tui.Buffer, rect: tui.Rect, style: tui.Style) {
	tui.buffer_fill(buffer, rect, style)
}

overlay_rect :: proc(overlay: ^Overlay, width, height: int) -> tui.Rect {
	max_w := width > 4 ? width - 2 : width
	max_h := height > 2 ? height - 2 : height
	panel_w := OVERLAY_MIN_WIDTH
	panel_h := 7

	switch overlay.kind {
	case .Confirm:
		msg_w := tui.text_width(overlay.title)
		hint_w := tui.text_width(DIALOG_CONFIRM_HINT)
		btns_w := len("Yes") + len("No") + 14
		content_w := max(max(msg_w, hint_w), btns_w)
		panel_w = min(max(content_w + OVERLAY_PAD * 2 + 2, min(36, max_w)), max_w)
		panel_h = min(7, max_h)
	case .Prompt:
		title_w := tui.text_width(overlay.title) + 8
		hint_w := tui.text_width(DIALOG_INPUT_HINT)
		content_w := max(max(title_w, hint_w), 38)
		panel_w = min(content_w + OVERLAY_PAD * 2 + 2, max_w)
		panel_h = min(7, max_h)
	case .Menu:
		max_row_w := 0
		for entry in overlay.entries {
			max_row_w = max(max_row_w, 4 + tui.text_width(entry.label))
		}
		title_w := tui.text_width(overlay.title) + 14
		hint_w := tui.text_width(DIALOG_MENU_HINT)
		content_w := max(max(max_row_w, title_w), hint_w)
		panel_w = min(max(content_w + 4, min(44, max_w)), max_w)
		list_rows := max(len(overlay.entries), 1)
		panel_h = min(list_rows + 4, max_h)
	case .Help:
		widest := tui.text_width(overlay.title) + 10
		for line in overlay.help do widest = max(widest, tui.text_width(line))
		widest = max(widest, tui.text_width(DIALOG_HELP_HINT))
		panel_w = min(max(widest + OVERLAY_PAD * 2 + 2, min(44, max_w)), max_w)
		panel_h = min(len(overlay.help) + 4, max_h)
	case .None:
		return {}
	}

	panel_w = max(panel_w, min(10, width))
	panel_h = max(panel_h, min(5, height))
	x := max((width - panel_w) / 2, 0)
	y := max((height - panel_h) / 2, 0)
	return tui.Rect{x = x, y = y, width = panel_w, height = panel_h}
}

@(private = "file")
overlay_push_pill :: proc(
	pills: ^[dynamic]decor.Dialog_Pill,
	glass: bool,
	x, y, w, h: int,
	fill: string,
	alpha, r: int,
	stroke := "",
	stroke_a := 0,
) {
	if !glass || pills == nil || w <= 0 || h <= 0 do return
	append(pills, decor.Dialog_Pill{
		x = x, y = y, w = w, h = h,
		fill = fill, alpha = alpha, r = r,
		stroke = stroke, stroke_a = stroke_a,
	})
}

@(private = "file")
overlay_draw_rule :: proc(buffer: ^tui.Buffer, rect: tui.Rect, y: int, glass: bool, border_fg, bg: tui.Color) {
	if rect.width < 2 || y < rect.y || y >= rect.y + rect.height do return
	if glass {
		s := tui.Style{fg = GLASS_MUTED_FG, bg = bg, attrs = {.Dim}}
		for x in rect.x + 1 ..< rect.x + rect.width - 1 {
			tui.buffer_set(buffer, x, y, tui.Cell{rune = '─', style = s})
		}
		return
	}
	s := tui.Style{fg = border_fg, bg = bg}
	tui.buffer_set(buffer, rect.x, y, tui.Cell{rune = '├', style = s})
	for x in rect.x + 1 ..< rect.x + rect.width - 1 {
		tui.buffer_set(buffer, x, y, tui.Cell{rune = '─', style = s})
	}
	tui.buffer_set(buffer, rect.x + rect.width - 1, y, tui.Cell{rune = '┤', style = s})
}

@(private = "file")
overlay_draw_frame :: proc(
	buffer: ^tui.Buffer,
	rect: tui.Rect,
	glass: bool,
	title: string,
	right_badge: string,
	border_fg, bg: tui.Color,
	decor_client: ^decor.Client = nil,
	dctx: decor.Context = {},
	now_ms: i64 = 0,
) {
	base := tui.Style{fg = glass ? GLASS_FG : tui.RAMP_TEXT, bg = bg}
	overlay_fill(buffer, rect, base)
	right := rect.x + rect.width - 1
	bottom := rect.y + rect.height - 1

	if !glass {
		border := tui.Style{fg = border_fg, bg = bg}
		for x in rect.x + 1 ..< right {
			tui.buffer_set(buffer, x, rect.y, tui.Cell{rune = '─', style = border})
			tui.buffer_set(buffer, x, bottom, tui.Cell{rune = '─', style = border})
		}
		for y in rect.y + 1 ..< bottom {
			tui.buffer_set(buffer, rect.x, y, tui.Cell{rune = '│', style = border})
			tui.buffer_set(buffer, right, y, tui.Cell{rune = '│', style = border})
		}
		tui.buffer_set(buffer, rect.x, rect.y, tui.Cell{rune = '╭', style = border})
		tui.buffer_set(buffer, right, rect.y, tui.Cell{rune = '╮', style = border})
		tui.buffer_set(buffer, rect.x, bottom, tui.Cell{rune = '╰', style = border})
		tui.buffer_set(buffer, right, bottom, tui.Cell{rune = '╯', style = border})
	}

	badge_w := right_badge != "" ? tui.text_width(right_badge) + 2 : 0
	if right_badge != "" && rect.width > badge_w + 4 {
		bx := rect.x + rect.width - 2 - badge_w
		badge_style := tui.Style{fg = glass ? GLASS_MUTED_FG : tui.RAMP_MUTED, bg = bg}
		badge_txt := fmt.aprintf(" %s ", right_badge, allocator = context.temp_allocator)
		tui.buffer_draw_text(buffer, bx, rect.y, badge_txt, badge_style, rect.x + rect.width - 1 - bx)
	}

	if title != "" {
		reserve := badge_w > 0 ? 7 + badge_w : 6
		if rect.width > reserve {
			max_t := rect.width - reserve
			if !glass && decor_client != nil && decor_client.config.dialog != "" && right_badge == "" {
				base_d := tui.Style{fg = tui.ACCENT, bg = bg, attrs = {.Bold}}
				if runs, ok := decor.render_zone(decor_client, decor_client.config.dialog, max_t + 2, dctx, now_ms, base_d); ok && len(runs) > 0 {
					decor.draw_runs(buffer, rect.x + 2, rect.y, max_t + 2, runs, tui.Style{bg = bg})
					return
				}
			}
			clipped := tui.truncate_text(title, max_t)
			defer delete(clipped)
			title_str := fmt.aprintf(" %s ", clipped, allocator = context.temp_allocator)
			title_style := tui.Style{fg = glass ? GLASS_ACCENT_FG : tui.ACCENT, bg = bg, attrs = {.Bold}}
			tui.buffer_draw_text(buffer, rect.x + 2, rect.y, title_str, title_style, max_t + 2)
		}
	}
}

@(private = "file")
overlay_render_into :: proc(
	overlay: ^Overlay,
	buffer: ^tui.Buffer,
	rect: tui.Rect,
	glass: bool,
	pills: ^[dynamic]decor.Dialog_Pill,
	decor_client: ^decor.Client = nil,
	dctx: decor.Context = {},
	now_ms: i64 = 0,
) {
	if overlay.kind == .None || rect.width < 10 || rect.height < 5 do return

	bg := glass ? GLASS_BG : tui.ACTIVITY_BG
	fg := glass ? GLASS_FG : tui.RAMP_TEXT
	muted_fg := glass ? GLASS_MUTED_FG : tui.RAMP_MUTED
	border_fg := overlay.kind == .Confirm ? tui.ACCENT : tui.RAMP_BORDER
	inner_x := rect.x + 1
	inner_w := max(rect.width - 2, 1)
	hint_style := tui.Style{fg = muted_fg, bg = bg, attrs = {.Dim}}

	switch overlay.kind {
	case .Confirm:
		overlay_draw_frame(buffer, rect, glass, "", "", border_fg, bg)

		// Centered bold message (matching hexe drawConfirmInBounds).
		msg_y := rect.y + 1
		max_msg_w := max(inner_w - OVERLAY_PAD * 2, 1)
		msg := tui.truncate_text(overlay.title, max_msg_w)
		defer delete(msg)
		msg_x := inner_x + OVERLAY_PAD + max((max_msg_w - tui.text_width(msg)) / 2, 0)
		tui.buffer_draw_text(buffer, msg_x, msg_y, msg, tui.Style{fg = fg, bg = bg, attrs = {.Bold}}, max_msg_w)

		// Centered Yes / No toggle buttons with hexe pills.
		btns_y := min(msg_y + 2, rect.y + rect.height - 2)
		yes_w := len("Yes") + 4
		no_w := len("No") + 4
		total_w := yes_w + 4 + no_w
		bx := inner_x + max((inner_w - total_w) / 2, 0)

		yes_sel := overlay.confirm_yes
		yes_fg := yes_sel ? (glass ? GLASS_HI_FG : tui.BUTTON_FG) : fg
		yes_bg := yes_sel ? (glass ? GLASS_BG : tui.BUTTON_BG) : bg
		overlay_push_pill(
			pills, glass,
			bx - rect.x, btns_y - rect.y, yes_w, 1,
			yes_sel ? "p1" : "bg+16",
			yes_sel ? 92 : 80,
			6,
			yes_sel ? "" : "fg",
			yes_sel ? 0 : 22,
		)
		yes_txt := glass ? "  Yes  " : "[ Yes ]"
		yes_style := tui.Style{fg = yes_fg, bg = yes_bg, attrs = yes_sel ? {.Bold} : {}}
		tui.buffer_draw_text(buffer, bx, btns_y, yes_txt, yes_style, yes_w)

		bx += yes_w + 4
		no_sel := !overlay.confirm_yes
		no_fg := no_sel ? (glass ? GLASS_HI_FG : tui.BUTTON_FG) : fg
		no_bg := no_sel ? (glass ? GLASS_BG : tui.BUTTON_BG) : bg
		overlay_push_pill(
			pills, glass,
			bx - rect.x, btns_y - rect.y, no_w, 1,
			no_sel ? "p1" : "bg+16",
			no_sel ? 92 : 80,
			6,
			no_sel ? "" : "fg",
			no_sel ? 0 : 22,
		)
		no_txt := glass ? "  No  " : "[ No ]"
		no_style := tui.Style{fg = no_fg, bg = no_bg, attrs = no_sel ? {.Bold} : {}}
		tui.buffer_draw_text(buffer, bx, btns_y, no_txt, no_style, no_w)

		// Rule + centered hint footer.
		if rect.height >= 6 {
			hint_y := rect.y + rect.height - 2
			if hint_y > btns_y + 1 {
				overlay_draw_rule(buffer, rect, hint_y - 1, glass, border_fg, bg)
				h := tui.truncate_text(DIALOG_CONFIRM_HINT, max(inner_w - 2, 1))
				defer delete(h)
				hx := inner_x + max((inner_w - tui.text_width(h)) / 2, 0)
				tui.buffer_draw_text(buffer, hx, hint_y, h, hint_style, inner_w)
			}
		}

	case .Prompt:
		overlay_draw_frame(buffer, rect, glass, overlay.title, "", border_fg, bg, decor_client, dctx, now_ms)

		pad_x := min(OVERLAY_PAD, max((rect.width - 4) / 2, 0))
		field_x := inner_x + pad_x
		field_w := max(inner_w - pad_x * 2, 1)
		input_y := min(rect.y + 2, rect.y + rect.height - 2)

		overlay_push_pill(pills, glass, field_x - rect.x, input_y - rect.y, field_w, 1, "bg+16", 85, 6, "p1", 55)
		field_bg := glass ? GLASS_BG : tui.RAMP_SELECT
		field_fg := glass ? GLASS_FG : tui.RAMP_BRIGHT
		field_style := tui.Style{fg = field_fg, bg = field_bg}
		overlay_fill(buffer, tui.Rect{x = field_x, y = input_y, width = field_w, height = 1}, field_style)

		view_w := max(field_w - 2, 0)
		input_str := tui.input_tail(string(overlay.input[:]), view_w)
		defer delete(input_str)
		drawn := tui.buffer_draw_text(buffer, field_x + 1, input_y, input_str, field_style, view_w)

		// Inline block cursor inside the glass input pill (matching hexe drawInputInBounds).
		if glass {
			cur_x := field_x + 1 + drawn
			if cur_x < field_x + field_w {
				tui.buffer_set(buffer, cur_x, input_y, tui.Cell{
					rune = ' ',
					style = tui.Style{fg = GLASS_HI_FG, bg = GLASS_ACCENT_FG, attrs = {.Bold}},
				})
			}
		}

		if rect.height >= 6 {
			hint_y := rect.y + rect.height - 2
			if hint_y > input_y + 1 {
				overlay_draw_rule(buffer, rect, hint_y - 1, glass, border_fg, bg)
				h := tui.truncate_text(DIALOG_INPUT_HINT, max(inner_w - 2, 1))
				defer delete(h)
				hx := inner_x + max((inner_w - tui.text_width(h)) / 2, 0)
				tui.buffer_draw_text(buffer, hx, hint_y, h, hint_style, inner_w)
			}
		}

	case .Menu:
		total := len(overlay.entries)
		badge := total > 0 ? fmt.aprintf("%d/%d", overlay.selected + 1, total, allocator = context.temp_allocator) : "0/0"
		overlay_draw_frame(buffer, rect, glass, overlay.title, badge, border_fg, bg, decor_client, dctx, now_ms)

		row_x := rect.x + 2
		row_w := max(rect.width - 4, 1)
		max_rows := max(rect.height - 4, 1)
		cur_y := rect.y + 1

		for entry, idx in overlay.entries {
			if idx >= max_rows do break
			is_sel := idx == overlay.selected
			item_fg := is_sel ? (glass ? GLASS_HI_FG : tui.RAMP_BRIGHT) : fg
			item_bg := is_sel ? (glass ? GLASS_BG : tui.ACTIVITY_ACTIVE_BG) : bg
			item_style := tui.Style{fg = item_fg, bg = item_bg, attrs = is_sel ? {.Bold} : {}}

			overlay_fill(buffer, tui.Rect{x = rect.x + 1, y = cur_y, width = inner_w, height = 1}, item_style)
			if is_sel {
				overlay_push_pill(pills, glass, 1, cur_y - rect.y, inner_w, 1, "p1", 92, 6)
			}
			tui.buffer_set(buffer, row_x, cur_y, tui.Cell{rune = is_sel ? '▸' : ' ', style = item_style})
			ix := row_x + 2
			rem := max(row_w - 2, 0)
			if idx < 9 && rem >= 2 {
				num_s := fmt.aprintf("%d ", idx + 1, allocator = context.temp_allocator)
				num_style := tui.Style{fg = is_sel ? item_fg : muted_fg, bg = item_bg, attrs = is_sel ? {} : {.Dim}}
				n := tui.buffer_draw_text(buffer, ix, cur_y, num_s, num_style, rem)
				ix += n
				rem -= n
			}
			tui.buffer_draw_text(buffer, ix, cur_y, entry.label, item_style, rem)
			cur_y += 1
		}

		if rect.height >= 5 {
			hint_y := rect.y + rect.height - 2
			if hint_y > rect.y + 1 {
				overlay_draw_rule(buffer, rect, hint_y - 1, glass, border_fg, bg)
				h := tui.truncate_text(DIALOG_MENU_HINT, max(inner_w - 2, 1))
				defer delete(h)
				tui.buffer_draw_text(buffer, row_x, hint_y, h, hint_style, row_w)
			}
		}

	case .Help:
		overlay_draw_frame(buffer, rect, glass, overlay.title, "?", border_fg, bg, decor_client, dctx, now_ms)

		row_x := rect.x + OVERLAY_PAD
		row_w := max(rect.width - OVERLAY_PAD * 2, 1)
		max_rows := max(rect.height - 4, 1)
		for line, idx in overlay.help {
			if idx >= max_rows do break
			row := rect.y + 1 + idx
			style := tui.Style{fg = fg, bg = bg}
			if len(line) > 0 && line[0] != ' ' {
				style = tui.Style{fg = glass ? GLASS_ACCENT_FG : tui.ACCENT, bg = bg, attrs = {.Bold}}
			}
			tui.buffer_draw_text(buffer, row_x, row, line, style, row_w)
		}

		if rect.height >= 5 {
			hint_y := rect.y + rect.height - 2
			if hint_y > rect.y + 1 {
				overlay_draw_rule(buffer, rect, hint_y - 1, glass, border_fg, bg)
				h := tui.truncate_text(DIALOG_HELP_HINT, max(inner_w - 2, 1))
				defer delete(h)
				hx := inner_x + max((inner_w - tui.text_width(h)) / 2, 0)
				tui.buffer_draw_text(buffer, hx, hint_y, h, hint_style, inner_w)
			}
		}

	case .None:
	}
}

// Layer 0 fallback dialog renderer (used when OSC 44200 is not available).
overlay_render :: proc(
	overlay: ^Overlay,
	buffer: ^tui.Buffer,
	decor_client: ^decor.Client = nil,
	dctx: decor.Context = {},
	now_ms: i64 = 0,
) {
	if overlay.kind == .None || buffer.width < 12 || buffer.height < 5 do return
	rect := overlay_rect(overlay, buffer.width, buffer.height)
	overlay_render_into(overlay, buffer, rect, false, nil, decor_client, dctx, now_ms)
}

// Glass layer dialog renderer (used when OSC 44200 is available): draws into a local
// scratch buffer with transparent backgrounds and OSC 44300 pills so Layer 0 stays untouched.
overlay_render_glass :: proc(
	overlay: ^Overlay,
	width, height: int,
	pills: ^[dynamic]decor.Dialog_Pill,
	allocator := context.allocator,
) -> (rect: tui.Rect, ansi: string, ok: bool) {
	if overlay.kind == .None || width < 12 || height < 5 do return {}, "", false
	rect = overlay_rect(overlay, width, height)
	if rect.width < 10 || rect.height < 5 do return {}, "", false

	scratch: tui.Buffer
	tui.buffer_init(&scratch, rect.width, rect.height, context.temp_allocator)
	defer tui.buffer_destroy(&scratch)

	clear(pills)
	local_rect := tui.Rect{x = 0, y = 0, width = rect.width, height = rect.height}
	overlay_render_into(overlay, &scratch, local_rect, true, pills)
	ansi = decor.dialog_layer_serialize_buffer(&scratch, allocator)
	return rect, ansi, true
}
