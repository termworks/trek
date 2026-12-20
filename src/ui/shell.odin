package ui

import "base:runtime"
import "core:path/filepath"
import "core:strings"
import "core:time"
import decor "../decor"
import luaconfig "../lua"
import model "../model"
import settings "../settings"
import sparks "../sparks"
import tabpkg "../tabs"
import tui "../tui"

// The activity bar is a column down the left edge, VS Code style. Each tab owns a
// slot ACTIVITY_SLOT rows tall with its glyph on the middle row, so the icons read
// as a spaced column rather than a stack.
ACTIVITY_WIDTH :: 3
ACTIVITY_SLOT :: 2
// One blank column between the activity strip and the content, so rows do not butt
// straight against the bar.
CONTENT_GUTTER :: 1
HEADER_HEIGHT :: 1
FOOTER_HEIGHT :: 1

// The footer is only there when it has something to say. A permanent hint line at
// the bottom of a file tree is a row of chrome the reader stops seeing but keeps
// paying for, so it collapses when the message is empty.
shell_footer_height :: proc(shell: ^Shell) -> int {
	if decor.client_has_footer(shell.decor_client) do return 1
	return shell.footer == "" ? 0 : 1
}

Shell :: struct {
	tabs:            [dynamic]tabpkg.Tab,
	active:          int,
	rows:            [dynamic]tabpkg.Row,
	selected:        int,
	scroll:          int,
	hover:           int,
	hover_tab:       int,
	content_width:   int,
	last_width:      int,
	last_height:     int,
	hover_scrollbar: bool,
	help_lines:      [dynamic]string,
	hover_help:      bool,
	snap:            bool,
	footer:          string,
	overlay:         Overlay,
	config:          ^luaconfig.Engine,
	decor_client:         ^decor.Client,
	sparks_emitter:       ^sparks.Emitter,
	sidebar_layer_active: bool,
	sidebar_ansi:         string,
	sidebar_layer:        decor.Layer_Spec,
	sidebar_active_row:   int,
	sidebar_active_icon:  string,
	sidebar_hover_row:    int,
	sidebar_hover_icon:   string,
	sidebar_items:        [dynamic]decor.Sidebar_Icon_Item,
	sidebar_help_row:     int,
	sidebar_icon_scale:   int,
	preview_active:       bool,
	menu_entries:    [dynamic]model.Menu_Entry,
	preferences:     ^settings.Preferences,
	allocator:       runtime.Allocator,
	quit:            bool,
}

shell_init :: proc(shell: ^Shell, allocator := context.allocator) {
	shell.allocator = allocator
	shell.tabs = make([dynamic]tabpkg.Tab, allocator)
	shell.rows = make([dynamic]tabpkg.Row, allocator)
	shell.menu_entries = make([dynamic]model.Menu_Entry, allocator)
	shell.help_lines = make([dynamic]string, allocator)
	shell.sidebar_items = make([dynamic]decor.Sidebar_Icon_Item, allocator)
	shell.selected = -1
	shell.hover = -1
	shell.hover_tab = -1
	shell.hover_help = false
	shell.footer = strings.clone("", allocator)
	overlay_init(&shell.overlay, allocator)
}

shell_set_footer :: proc(shell: ^Shell, message: string) {
	delete(shell.footer)
	shell.footer = strings.clone(message, shell.allocator)
}

shell_destroy :: proc(shell: ^Shell) {
	tabpkg.rows_destroy(&shell.rows)
	for &tab in shell.tabs do tabpkg.tab_destroy(&tab)
	delete(shell.tabs)
	delete(shell.footer)
	shell_clear_menu(shell)
	delete(shell.menu_entries)
	delete(shell.help_lines)
	delete(shell.sidebar_items)
	overlay_destroy(&shell.overlay)
	shell^ = {}
}

shell_set_config :: proc(shell: ^Shell, config: ^luaconfig.Engine) {
	shell.config = config
}

shell_set_preferences :: proc(shell: ^Shell, preferences: ^settings.Preferences) {
	shell.preferences = preferences
}

shell_set_decor :: proc(shell: ^Shell, client: ^decor.Client) {
	shell.decor_client = client
}

shell_set_sparks :: proc(shell: ^Shell, emitter: ^sparks.Emitter) {
	shell.sparks_emitter = emitter
}

shell_set_preview_active :: proc(shell: ^Shell, active: bool) {
	shell.preview_active = active
}

shell_selected_screen_y :: proc(shell: ^Shell) -> int {
	if shell.selected < 0 || shell.selected >= len(shell.rows) do return HEADER_HEIGHT
	y := HEADER_HEIGHT + shell_row_top(shell, shell.selected) - shell.scroll
	return max(y, HEADER_HEIGHT)
}

shell_tab_slot_y :: proc(shell: ^Shell, tab_index: int) -> int {
	slot := shell_slot_of(shell, tab_index)
	if slot < 0 do return 1
	h := shell.last_height if shell.last_height > 0 else 24
	top, _ := shell_activity_bounds(shell, slot, h)
	return top + shell_slot_icon_offset(shell_icon_scale(shell))
}

shell_emit_dialog :: proc(shell: ^Shell, open: bool) {
	if shell.sparks_emitter == nil || shell.overlay.kind == .None do return
	kind := ""
	switch shell.overlay.kind {
	case .Menu: kind = "menu"
	case .Prompt: kind = "prompt"
	case .Confirm: kind = "confirm"
	case .Help: kind = "help"
	case .None: return
	}
	w := shell.last_width if shell.last_width > 0 else 80
	h := shell.last_height if shell.last_height > 0 else 24
	rect := overlay_rect(&shell.overlay, w, h)
	sparks.emit_dialog(shell.sparks_emitter, open, kind, rect.x, rect.y, rect.width, rect.height)
}

shell_changes_tab :: proc(shell: ^Shell) -> ^tabpkg.Tab {
	for &tab in shell.tabs {
		if tab.name == "changes" do return &tab
	}
	return nil
}

shell_decor_context :: proc(shell: ^Shell) -> decor.Context {
	ctx: decor.Context
	tab := shell_active_tab(shell)
	if tab != nil {
		ctx.tab = tab.name
		heading := tabpkg.tab_heading(tab)
		ctx.title = heading.title
		ctx.detail = heading.detail
		ctx.meta = heading.meta
	}
	if hidden, root, _, ok := tabpkg.tree_state(shell_tree_tab(shell)); ok {
		ctx.hidden = hidden
		ctx.root = root
		ctx.cwd = root
		ctx.flat = tabpkg.tree_is_flat(shell_tree_tab(shell))
	}
	if summary, ok := tabpkg.changes_summary(shell_changes_tab(shell)); ok && summary.has_repo {
		ctx.has_repo = true
		ctx.branch = summary.branch
		ctx.staged = summary.staged
		ctx.modified = summary.modified
		ctx.untracked = summary.untracked
		ctx.ahead = summary.ahead
		ctx.behind = summary.behind
		ctx.clean = summary.clean
	}
	if row := shell_selected_row(shell); row != nil {
		ctx.selected_path = row.path
		ctx.selected_is_dir = row.is_dir
		if row.path != "" {
			ctx.selected_name = filepath.base(row.path)
			ctx.selected_kind = sparks.media_kind(row.path, row.is_dir)
		}
	}
	ctx.row_count = len(shell.rows)
	ctx.cursor = max(shell.selected + 1, 0)
	ctx.footer = shell.footer
	ctx.preview = shell.preview_active
	switch shell.overlay.kind {
	case .Menu: ctx.dialog_kind = "menu"
	case .Prompt: ctx.dialog_kind = "prompt"
	case .Confirm:
		ctx.dialog_kind = "confirm"
		ctx.danger = true
	case .Help: ctx.dialog_kind = "help"
	case .None:
	}
	ctx.dialog_title = shell.overlay.title
	return ctx
}

shell_now_ms :: proc() -> i64 {
	return time.time_to_unix_nano(time.now()) / 1_000_000
}

shell_tree_tab :: proc(shell: ^Shell) -> ^tabpkg.Tab {
	for &tab in shell.tabs {
		if tab.name == "tree" do return &tab
	}
	return nil
}

shell_sync_preferences :: proc(shell: ^Shell) {
	if shell.preferences == nil do return
	hidden, root, expanded, ok := tabpkg.tree_state(shell_tree_tab(shell))
	if !ok do return
	shell.preferences.hidden = hidden
	settings.preferences_set_expanded(shell.preferences, root, expanded)
}

shell_save_preferences :: proc(shell: ^Shell) {
	if shell.preferences == nil do return
	shell_sync_preferences(shell)
	_ = settings.preferences_save(shell.preferences)
}

shell_clear_menu :: proc(shell: ^Shell) {
	for &entry in shell.menu_entries {
		delete(entry.id)
		delete(entry.label)
	}
	clear(&shell.menu_entries)
}

shell_open_menu :: proc(shell: ^Shell) {
	shell_clear_menu(shell)
	tab := shell_active_tab(shell)
	row := shell_selected_row(shell)
	if tab == nil || row == nil do return
	for entry in tabpkg.tab_menu(tab, row) {
		append(&shell.menu_entries, model.Menu_Entry{
			id = strings.clone(entry.id, shell.allocator),
			label = strings.clone(entry.label, shell.allocator),
			action = entry.action,
			danger = entry.danger,
		})
	}
	if shell.config != nil {
		extra, message := luaconfig.engine_menu_entries(shell.config, tab.name, row.path, row.is_dir, shell.allocator)
		append(&shell.menu_entries, ..extra[:])
		delete(extra)
		if message != "" {
			shell_set_footer(shell, message)
			delete(message)
		}
	}
	if len(shell.menu_entries) > 0 {
		overlay_menu(&shell.overlay, "Actions", shell.menu_entries[:])
		shell_emit_dialog(shell, true)
	}
}

shell_apply_lua_pending :: proc(shell: ^Shell) {
	if shell.config == nil do return
	if shell.config.pending_tab != "" {
		if !shell_switch_named(shell, shell.config.pending_tab) do shell_set_footer(shell, "Lua requested an unknown tab")
		delete(shell.config.pending_tab)
		shell.config.pending_tab = ""
	}
	if shell.config.pending_reveal != "" {
		shell_set_footer(shell, shell.config.pending_reveal)
		delete(shell.config.pending_reveal)
		shell.config.pending_reveal = ""
	}
	if shell.config.pending_refresh {
		shell_reload(shell)
		shell.config.pending_refresh = false
	}
}

shell_change_root :: proc(shell: ^Shell, root: string) {
	if shell.config != nil do luaconfig.engine_set_root(shell.config, root)
	for &tab in shell.tabs {
		if tab.name == "tree" do continue
		_ = tabpkg.tab_root(&tab, root)
	}
	// Re-rooting is what makes a tab appear or disappear, so this is the moment to
	// check whether the tab being shown still belongs in the bar.
	shell_ensure_visible_active(shell)
}

shell_add_tab :: proc(shell: ^Shell, tab: tabpkg.Tab) {
	append(&shell.tabs, tab)
	if len(shell.tabs) == 1 do shell_reload(shell)
}

shell_active_tab :: proc(shell: ^Shell) -> ^tabpkg.Tab {
	if shell.active < 0 || shell.active >= len(shell.tabs) do return nil
	return &shell.tabs[shell.active]
}

shell_selected_row :: proc(shell: ^Shell) -> ^tabpkg.Row {
	if shell.selected < 0 || shell.selected >= len(shell.rows) do return nil
	return &shell.rows[shell.selected]
}

shell_reload :: proc(shell: ^Shell) {
	selected_id := ""
	if row := shell_selected_row(shell); row != nil do selected_id = strings.clone(row.id, shell.allocator)
	defer if selected_id != "" do delete(selected_id)
	tabpkg.rows_destroy(&shell.rows)
	tab := shell_active_tab(shell)
	if tab == nil {
		shell.rows = make([dynamic]tabpkg.Row, shell.allocator)
		shell.selected = -1
		return
	}
	shell.rows = tabpkg.tab_rows(tab, shell.content_width, shell.allocator)
	shell.selected = -1
	if selected_id != "" {
		for row, index in shell.rows {
			if row.id == selected_id {
				shell.selected = index
				break
			}
		}
	}
	shell.scroll = min(shell.scroll, max(shell_total_height(shell) - 1, 0))
}

shell_switch_tab :: proc(shell: ^Shell, index: int) {
	if index < 0 || index >= len(shell.tabs) || index == shell.active do return
	// A hidden tab is not reachable by any route, including a Lua request by name.
	if !tabpkg.tab_visible(&shell.tabs[index]) do return
	old_active := shell.active
	old_name := ""
	if old_active >= 0 && old_active < len(shell.tabs) do old_name = shell.tabs[old_active].name
	from_y := shell_tab_slot_y(shell, old_active)
	shell.active = index
	to_y := shell_tab_slot_y(shell, index)
	sparks.emit_tab(shell.sparks_emitter, old_name, shell.tabs[index].name, from_y, to_y)
	shell.selected = -1
	shell.scroll = 0
	shell.hover = -1
	shell.hover_tab = -1
	shell.hover_help = false
	result := tabpkg.tab_focus(shell_active_tab(shell))
	if result.message != "" do shell_set_footer(shell, result.message)
	if result.quit do shell.quit = true
	shell_reload(shell)
}

shell_switch_named :: proc(shell: ^Shell, name: string) -> bool {
	for &tab, index in shell.tabs {
		if tab.name == name {
			shell_switch_tab(shell, index)
			return true
		}
	}
	return false
}

shell_total_height :: proc(shell: ^Shell) -> int {
	total := 0
	for row in shell.rows do total += max(row.height, 1)
	return total
}

shell_row_top :: proc(shell: ^Shell, index: int) -> int {
	top := 0
	for current in 0 ..< min(index, len(shell.rows)) do top += max(shell.rows[current].height, 1)
	return top
}

shell_row_at_line :: proc(shell: ^Shell, line: int) -> int {
	if line < 0 do return -1
	top := 0
	for row, index in shell.rows {
		height := max(row.height, 1)
		if line >= top && line < top + height do return index
		top += height
	}
	return -1
}

shell_select_delta :: proc(shell: ^Shell, delta: int, viewport: int) {
	if len(shell.rows) == 0 do return
	index := shell.selected
	if index < 0 {
		if delta >= 0 {
			index = 0
		} else {
			index = len(shell.rows) - 1
		}
	} else {
		index += delta
	}
	step := 1
	if delta < 0 do step = -1
	for index >= 0 && index < len(shell.rows) && !shell.rows[index].selectable do index += step
	if index < 0 || index >= len(shell.rows) {
		sparks.emit_boundary(shell.sparks_emitter, delta < 0 ? "top" : "bottom", shell_selected_screen_y(shell))
		return
	}
	old_y := shell_selected_screen_y(shell)
	shell.selected = index
	shell.snap = true
	shell_snap_selection(shell, viewport)
	new_y := shell_selected_screen_y(shell)
	row := &shell.rows[index]
	sparks.emit_move(shell.sparks_emitter, old_y, new_y, row.is_dir, sparks.media_kind(row.path, row.is_dir))
}

shell_snap_selection :: proc(shell: ^Shell, viewport: int) {
	if shell.selected < 0 || viewport <= 0 do return
	top := shell_row_top(shell, shell.selected)
	bottom := top + max(shell.rows[shell.selected].height, 1)
	if top < shell.scroll do shell.scroll = top
	if bottom > shell.scroll + viewport do shell.scroll = bottom - viewport
	shell.scroll = max(shell.scroll, 0)
}

shell_wheel :: proc(shell: ^Shell, delta, viewport: int) {
	old_scroll := shell.scroll
	total := shell_total_height(shell)
	maximum := max(total - viewport, 0)
	shell.scroll = clamp(shell.scroll + delta, 0, maximum)
	shell.snap = false
	if shell.scroll != old_scroll && viewport > 0 && maximum > 0 {
		thumb_y := HEADER_HEIGHT + shell.scroll * max(viewport - 1, 0) / maximum
		sparks.emit_scroll(shell.sparks_emitter, delta < 0 ? "up" : "down", thumb_y)
	}
}

shell_apply_result :: proc(shell: ^Shell, result: tabpkg.Tab_Result) {
	// The tab handed ownership over; the footer keeps its own copy.
	defer if result.owns_message do delete(result.message)
	y := shell_selected_screen_y(shell)
	prev_root := ""
	if _, r, _, ok := tabpkg.tree_state(shell_tree_tab(shell)); ok {
		prev_root = strings.clone(r, context.temp_allocator)
	}
	if result.message != "" do shell_set_footer(shell, result.message)
	if shell.config != nil && result.open_path != "" {
		message := luaconfig.engine_emit(shell.config, "open", result.open_path)
		if message != "" {
			shell_set_footer(shell, message)
			delete(message)
		}
	}
	if result.root_path != "" {
		dir := "in"
		if prev_root != "" && len(result.root_path) < len(prev_root) do dir = "out"
		sparks.emit_cd(shell.sparks_emitter, dir, y, result.root_path)
		shell_change_root(shell, result.root_path)
		if shell.config != nil {
			message := luaconfig.engine_emit(shell.config, "root", result.root_path)
			if message != "" {
				shell_set_footer(shell, message)
				delete(message)
			}
		}
	}
	if result.message != "" {
		switch result.message {
		case "already at the top":
			sparks.emit_boundary(shell.sparks_emitter, "root", 1)
		case "all folders collapsed":
			sparks.emit_fold(shell.sparks_emitter, false, true, y)
		case "hidden files toggled":
			hidden, _, _, _ := tabpkg.tree_state(shell_tree_tab(shell))
			sparks.emit_toggle(shell.sparks_emitter, "hidden", hidden, 0)
		case "explorer mode", "tree mode":
			sparks.emit_toggle(shell.sparks_emitter, "flat", result.message == "explorer mode", 0)
		case "tree refreshed", "refreshed":
			tab := shell_active_tab(shell)
			sparks.emit_refresh(shell.sparks_emitter, tab != nil ? tab.name : "")
		case "path copied":
			row := shell_selected_row(shell)
			sparks.emit_yank(shell.sparks_emitter, y, row != nil ? row.path : "")
		case "staged", "changes staged":
			sparks.emit_stage(shell.sparks_emitter, true, y)
		case "unstaged":
			sparks.emit_stage(shell.sparks_emitter, false, y)
		case "committed":
			sparks.emit_commit(shell.sparks_emitter, true, y)
		case "commit failed", "nothing staged", "commit message is empty":
			sparks.emit_commit(shell.sparks_emitter, false, y)
		case "invalid name", "could not create entry", "could not rename entry",
		     "could not delete entry", "folder does not exist", "could not copy path",
		     "staging failed", "git timed out", "git command failed":
			sparks.emit_error(shell.sparks_emitter, result.message)
		}
	}
	if result.switch_tab != "" do _ = shell_switch_named(shell, result.switch_tab)
	if result.rows_changed {
		shell_sync_preferences(shell)
		if shell.preferences != nil do _ = settings.preferences_save(shell.preferences)
		shell_reload(shell)
		shell_apply_selection(shell, result)
	}
	if result.open_menu {
		shell_open_menu(shell)
	}
	if result.quit do shell.quit = true
}

action_needs_prompt :: proc(action: model.Action) -> (string, bool) {
	#partial switch action {
	case .New_File: return "New file", true
	case .New_Folder: return "New folder", true
	case .Rename: return "Rename", true
	case .Change_Folder: return "Change folder", true
	case .Commit: return "Commit message", true
	}
	return "", false
}

shell_run_action :: proc(shell: ^Shell, action: model.Action, value := "") {
	tab := shell_active_tab(shell)
	row := shell_selected_row(shell)
	if tab == nil || row == nil do return
	y := shell_selected_screen_y(shell)
	was_dir := row.is_dir
	if action == .Change_Folder do shell_sync_preferences(shell)
	result := tabpkg.tab_action(tab, row, action, value)
	if result.rows_changed {
		#partial switch action {
		case .New_File: sparks.emit_create(shell.sparks_emitter, false, y, value)
		case .New_Folder: sparks.emit_create(shell.sparks_emitter, true, y, value)
		case .Rename: sparks.emit_rename(shell.sparks_emitter, y, value)
		case .Delete: sparks.emit_delete(shell.sparks_emitter, false, y, was_dir ? "dir" : "file")
		case .Discard_Changes: sparks.emit_delete(shell.sparks_emitter, true, y, "file")
		}
	}
	shell_apply_result(shell, result)
}

shell_overlay_result :: proc(shell: ^Shell, result: Overlay_Result) {
	if result.dismiss {
		if shell.overlay.kind == .Confirm do sparks.emit_danger(shell.sparks_emitter, false)
		shell_emit_dialog(shell, false)
		overlay_close(&shell.overlay)
		shell_clear_menu(shell)
		return
	}
	if !result.submit do return
	action := result.action
	value := result.value
	if action == .Lua {
		tab := shell_active_tab(shell)
		row := shell_selected_row(shell)
		if shell.config != nil && tab != nil && row != nil {
			message := luaconfig.engine_run_menu(shell.config, tab.name, result.entry_id, row.path, row.is_dir)
			if message != "" {
				shell_set_footer(shell, message)
				delete(message)
			}
		}
		shell_emit_dialog(shell, false)
		overlay_close(&shell.overlay)
		shell_clear_menu(shell)
		shell_apply_lua_pending(shell)
		return
	}
	if shell.overlay.kind == .Menu {
		if title, needed := action_needs_prompt(action); needed {
			initial := ""
			if action == .Rename {
				row := shell_selected_row(shell)
				if row != nil {
					at := strings.last_index_byte(row.path, '/')
					if at >= 0 do initial = row.path[at + 1:]
				}
			}
			overlay_prompt(&shell.overlay, title, action, initial)
			shell_emit_dialog(shell, true)
			return
		}
		if action == .Delete || action == .Discard_Changes {
			overlay_confirm(&shell.overlay, "Delete permanently?", action)
			if action == .Discard_Changes do shell.overlay.title = "Discard changes permanently?"
			sparks.emit_danger(shell.sparks_emitter, true, action == .Discard_Changes ? "discard" : "delete")
			shell_emit_dialog(shell, true)
			return
		}
	}
	if shell.overlay.kind == .Confirm do sparks.emit_danger(shell.sparks_emitter, false)
	shell_emit_dialog(shell, false)
	overlay_close(&shell.overlay)
	shell_clear_menu(shell)
	shell_run_action(shell, action, value)
}

shell_key :: proc(shell: ^Shell, key: tui.Key, viewport: int) {
	if shell.overlay.kind != .None {
		was_prompt := shell.overlay.kind == .Prompt
		res := overlay_key(&shell.overlay, key)
		shell_overlay_result(shell, res)
		if was_prompt && shell.overlay.kind == .Prompt && (key.code == .Rune || key.code == .Backspace) {
			w := shell.last_width if shell.last_width > 0 else 80
			h := shell.last_height if shell.last_height > 0 else 24
			if cx, cy, ok := shell_cursor_position(shell, w, h); ok {
				sparks.emit_type(shell.sparks_emitter, cx, cy)
			}
		}
		return
	}
	if key.code == .Up {
		shell_select_delta(shell, -1, viewport)
		return
	}
	if key.code == .Down {
		shell_select_delta(shell, 1, viewport)
		return
	}
	if key.code == .Page_Up {
		shell_wheel(shell, -viewport, viewport)
		return
	}
	if key.code == .Page_Down {
		shell_wheel(shell, viewport, viewport)
		return
	}
	if key.code == .Tab {
		// Cycle through what is actually in the bar, not through hidden tabs.
		slots := shell_visible_count(shell)
		if slots > 0 {
			next := (shell_slot_of(shell, shell.active) + 1) %% slots
			shell_switch_tab(shell, shell_visible_at(shell, next))
		}
		return
	}
	if key.code == .Rune && key.rune == '?' {
		shell_open_help(shell)
		return
	}
	if key.code == .Rune && key.rune >= '1' && key.rune <= '9' {
		// Numbers address slots in the bar, so they stay stable with what is on screen
		// rather than counting hidden tabs.
		if index := shell_visible_at(shell, int(key.rune - '1')); index >= 0 {
			shell_switch_tab(shell, index)
		}
		return
	}
	tab := shell_active_tab(shell)
	row := shell_selected_row(shell)
	was_dir := row != nil && row.is_dir
	was_expanded := row != nil && row.expanded
	y := shell_selected_screen_y(shell)
	if key.code == .Enter {
		res := tabpkg.tab_select(tab, row)
		if tab != nil && tab.name == "tree" && was_dir && res.rows_changed && res.root_path == "" {
			sparks.emit_fold(shell.sparks_emitter, !was_expanded, false, y)
		} else if tab != nil && tab.name == "graph" && row != nil && row.kind == .Graph_Commit {
			sparks.emit_commit_pick(shell.sparks_emitter, y, row.path)
		}
		shell_apply_result(shell, res)
		return
	}
	was_commit_box := row != nil && row.kind == .Commit_Box
	res := tabpkg.tab_key(tab, key, row)
	if tab != nil && tab.name == "tree" && was_dir && res.rows_changed && res.root_path == "" &&
	   (key.code == .Right || key.code == .Left) {
		sparks.emit_fold(shell.sparks_emitter, !was_expanded, false, y)
	}
	shell_apply_result(shell, res)
	if was_commit_box && (key.code == .Rune || key.code == .Backspace) {
		w := shell.last_width if shell.last_width > 0 else 80
		h := shell.last_height if shell.last_height > 0 else 24
		if cx, cy, ok := shell_cursor_position(shell, w, h); ok {
			sparks.emit_type(shell.sparks_emitter, cx, cy)
		}
	}
}

shell_paste :: proc(shell: ^Shell, value: string) {
	if shell.overlay.kind != .None {
		overlay_paste(&shell.overlay, value)
		return
	}
	shell_apply_result(shell, tabpkg.tab_paste(shell_active_tab(shell), value, shell_selected_row(shell)))
}

shell_mouse :: proc(shell: ^Shell, mouse: tui.Mouse_Event, width, height: int) {
	viewport := shell_viewport_height(shell, height)
	if mouse.action == .Scroll_Up {
		shell_wheel(shell, -3, viewport)
		return
	}
	if mouse.action == .Scroll_Down {
		shell_wheel(shell, 3, viewport)
		return
	}
	if mouse.action == .Press {
		sparks.emit_click(shell.sparks_emitter, mouse.x, mouse.y)
	}
	// The activity column owns every event in its width, including hover: a tab lights
	// up before the click lands.
	scale := shell_icon_scale(shell)
	act_hit := shell.sidebar_layer_active ? scale + 1 : shell_activity_width(shell)
	if mouse.x < act_hit {
		shell.hover = -1
		shell.hover_tab = -1
		for slot in 0 ..< shell_visible_count(shell) {
			top, bottom := shell_activity_bounds(shell, slot, height)
			if mouse.y >= top && mouse.y < bottom {
				index := shell_visible_at(shell, slot)
				shell.hover_tab = index
				if mouse.action == .Press do shell_switch_tab(shell, index)
				return
			}
		}
		help_y := shell_help_row(shell, height)
		shell.hover_help = mouse.y >= help_y && mouse.y < help_y + scale
		if shell.hover_help && mouse.action == .Press {
			shell_open_help(shell)
			return
		}
		return
	}
	shell.hover_tab = -1
	shell.hover_help = false
	// The scrollbar sits in the last column; give it a two-column grab zone, since a
	// one-column target is hard to hit deliberately with a mouse.
	shell.hover_scrollbar = mouse.x >= width - 2 && shell_total_height(shell) > shell_viewport_height(shell, height)
	body_top := HEADER_HEIGHT
	if mouse.y < body_top || mouse.y >= height - shell_footer_height(shell) do return
	index := shell_row_at_line(shell, shell.scroll + mouse.y - body_top)
	if mouse.action == .Move {
		shell.hover = index
		return
	}
	if mouse.action == .Press && index >= 0 && shell.rows[index].selectable {
		shell.selected = index
		if mouse.button == 2 {
			shell_open_menu(shell)
		}
	}
}

shell_icon_scale :: proc(shell: ^Shell) -> int {
	if shell == nil || shell.config == nil do return 1
	return clamp(shell.config.settings.icon_scale, 1, 7)
}

shell_activity_slot :: proc(shell: ^Shell) -> int {
	scale := shell_icon_scale(shell)
	if scale <= 1 do return ACTIVITY_SLOT
	return scale + 1
}

shell_slot_icon_offset :: proc(scale: int) -> int {
	if scale <= 1 do return ACTIVITY_SLOT / 2
	return 0
}

shell_activity_width :: proc(shell: ^Shell) -> int {
	scale := shell_icon_scale(shell)
	if shell.sidebar_layer_active do return scale
	if scale <= 1 do return ACTIVITY_WIDTH
	return scale + 2
}

shell_content_gutter :: proc(shell: ^Shell) -> int {
	if shell.sidebar_layer_active do return 2
	return CONTENT_GUTTER
}

shell_cursor_position :: proc(shell: ^Shell, width, height: int) -> (int, int, bool) {
	if shell.overlay.kind == .Prompt {
		rect := overlay_rect(&shell.overlay, width, height)
		input_width := max(rect.width - 6, 0)
		column := min(tui.text_width(string(shell.overlay.input[:])), input_width)
		return rect.x + 4 + column, rect.y + 1, true
	}
	if shell.overlay.kind != .None do return 0, 0, false
	row := shell_selected_row(shell)
	if row == nil || row.kind != .Commit_Box do return 0, 0, false
	line := shell_row_top(shell, shell.selected) - shell.scroll + HEADER_HEIGHT
	if line < HEADER_HEIGHT || line + 1 >= height - shell_footer_height(shell) do return 0, 0, false
	act_w := shell_activity_width(shell)
	gutter := shell_content_gutter(shell)
	column := min(tui.text_width(row.input_value), max(width - act_w - gutter - 5, 0))
	return act_w + gutter + 1 + column, line + 1, true
}

fill_rect :: proc(buffer: ^tui.Buffer, rect: tui.Rect, style: tui.Style) {
	tui.buffer_fill(buffer, rect, style)
}

shell_viewport_height :: proc(shell: ^Shell, height: int) -> int {
	return max(height - HEADER_HEIGHT - shell_footer_height(shell), 0)
}

// A tab carries its own icon. These used to be looked up by name here, which left the
// icon fields beside the built-in tabs unread — and an unread field rots: the changes
// tab's had become an empty string with nothing on screen to show it.
shell_tab_icon :: proc(shell: ^Shell, index: int) -> string {
	if index < 0 || index >= len(shell.tabs) do return ""
	return shell.tabs[index].icon
}

// Row of the first slot. The icon block is centred in the column's usable height
// rather than stacked at the top, so a tall terminal does not leave the icons
// stranded against the header.
// The activity bar shows only the tabs whose predicate currently passes, so slot
// positions and tab indices are two different things: a slot is a position in the
// bar, an index is a position in `shell.tabs`.
shell_visible_count :: proc(shell: ^Shell) -> int {
	count := 0
	for &tab in shell.tabs {
		if tabpkg.tab_visible(&tab) do count += 1
	}
	return count
}

// The tab index occupying a slot, or -1 when the bar is shorter than that.
shell_visible_at :: proc(shell: ^Shell, slot: int) -> int {
	if slot < 0 do return -1
	seen := 0
	for &tab, index in shell.tabs {
		if !tabpkg.tab_visible(&tab) do continue
		if seen == slot do return index
		seen += 1
	}
	return -1
}

// The slot a tab occupies, or -1 when it is hidden.
shell_slot_of :: proc(shell: ^Shell, index: int) -> int {
	seen := 0
	for &tab, current in shell.tabs {
		if !tabpkg.tab_visible(&tab) do continue
		if current == index do return seen
		seen += 1
	}
	return -1
}

// A tab can disappear under the cursor: walking out of a repository hides the git
// tabs while one of them is showing. Fall back to the first tab still in the bar.
shell_ensure_visible_active :: proc(shell: ^Shell) {
	if shell_slot_of(shell, shell.active) >= 0 do return
	fallback := shell_visible_at(shell, 0)
	if fallback < 0 || fallback == shell.active do return
	shell_switch_tab(shell, fallback)
}

shell_activity_origin :: proc(shell: ^Shell, height: int) -> int {
	scale := shell_icon_scale(shell)
	usable := max(height - shell_footer_height(shell) - scale - 1, 0)
	block := shell_visible_count(shell) * shell_activity_slot(shell)
	return max((usable - block) / 2, 0)
}

// Row range of a slot, counted in visible positions rather than tab indices.
shell_activity_bounds :: proc(shell: ^Shell, slot, height: int) -> (int, int) {
	if slot < 0 || slot >= shell_visible_count(shell) do return 0, 0
	slot_h := shell_activity_slot(shell)
	top := shell_activity_origin(shell, height) + slot * slot_h
	return top, top + slot_h
}

// One slot. The active tab lights its whole middle row with the selection colour and
// caps it above and below with half blocks drawn in that same colour, so the
// highlight reads as a capsule around the icon rather than a hard rectangle.
// The icon on its slot's middle row, dim unless this tab is the active one.
shell_draw_icon :: proc(shell: ^Shell, buffer: ^tui.Buffer, top_row: int, icon: string, style: tui.Style) {
	scale := shell_icon_scale(shell)
	if top_row < 0 || top_row + scale > buffer.height do return
	act_w := shell_activity_width(shell)
	if scale > 1 {
		x := max((act_w - scale) / 2, 0)
		tui.buffer_draw_scaled_icon(buffer, x, top_row, icon, scale, style)
		return
	}
	x := max((act_w - tui.text_width(icon)) / 2, 0)
	tui.buffer_draw_text(buffer, x, top_row, icon, style, act_w - x)
}

// The lit capsule: a full row under the icon, capped above and below by half blocks
// in the same colour. At this slot height the caps land on the neighbouring slots'
// blank rows, so it is drawn as an overlay after every slot has its icon.
shell_draw_capsule :: proc(shell: ^Shell, buffer: ^tui.Buffer, top_row: int, icon: string, colour: tui.Color) {
	scale := shell_icon_scale(shell)
	act_w := shell_activity_width(shell)
	if scale > 1 {
		for dy in 0 ..< scale {
			if top_row + dy >= 0 && top_row + dy < buffer.height {
				for x in 0 ..< act_w {
					tui.buffer_set(buffer, x, top_row + dy, tui.Cell{rune = ' ', style = tui.Style{bg = colour}})
				}
			}
		}
		shell_draw_icon(shell, buffer, top_row, icon, tui.Style{fg = tui.RAMP_BRIGHT, bg = colour})
		return
	}
	for x in 0 ..< act_w {
		if top_row - 1 >= 0 {
			tui.buffer_set(buffer, x, top_row - 1, tui.Cell{rune = '▄', style = tui.Style{fg = colour, bg = tui.ACTIVITY_BG}})
		}
		if top_row >= 0 && top_row < buffer.height {
			tui.buffer_set(buffer, x, top_row, tui.Cell{rune = ' ', style = tui.Style{bg = colour}})
		}
		if top_row + 1 < buffer.height {
			tui.buffer_set(buffer, x, top_row + 1, tui.Cell{rune = '▀', style = tui.Style{fg = colour, bg = tui.ACTIVITY_BG}})
		}
	}
	shell_draw_icon(shell, buffer, top_row, icon, tui.Style{fg = tui.RAMP_BRIGHT, bg = colour})
}

// Row of the "?" button at the foot of the strip.
shell_help_row :: proc(shell: ^Shell, height: int) -> int {
	scale := shell_icon_scale(shell)
	return max(height - shell_footer_height(shell) - scale - 1, 0)
}

shell_draw_activity :: proc(shell: ^Shell, buffer: ^tui.Buffer) {
	scale := shell_icon_scale(shell)
	icon_off := shell_slot_icon_offset(scale)
	act_w := shell_activity_width(shell)
	fill_rect(buffer, tui.Rect{x = 0, y = 0, width = act_w, height = buffer.height}, tui.Style{bg = tui.ACTIVITY_BG})
	slots := shell_visible_count(shell)
	for slot in 0 ..< slots {
		index := shell_visible_at(shell, slot)
		top, _ := shell_activity_bounds(shell, slot, buffer.height)
		if top >= buffer.height do break
		if index == shell.active || index == shell.hover_tab do continue
		style := tui.Style{fg = tui.RAMP_MUTED, bg = tui.ACTIVITY_BG, attrs = {.Dim}}
		shell_draw_icon(shell, buffer, top + icon_off, shell_tab_icon(shell, index), style)
	}
	if hover_slot := shell_slot_of(shell, shell.hover_tab); hover_slot >= 0 && shell.hover_tab != shell.active {
		top, _ := shell_activity_bounds(shell, hover_slot, buffer.height)
		shell_draw_capsule(shell, buffer, top + icon_off, shell_tab_icon(shell, shell.hover_tab), tui.HOVER_BG)
	}
	if active_slot := shell_slot_of(shell, shell.active); active_slot >= 0 {
		top, _ := shell_activity_bounds(shell, active_slot, buffer.height)
		shell_draw_capsule(shell, buffer, top + icon_off, shell_tab_icon(shell, shell.active), tui.ACTIVITY_ACTIVE_BG)
	}
	if help_y := shell_help_row(shell, buffer.height); help_y > 0 {
		style := tui.Style{fg = shell.hover_help ? tui.RAMP_BRIGHT : tui.RAMP_MUTED, bg = tui.ACTIVITY_BG}
		if !shell.hover_help do style.attrs = {.Dim}
		shell_draw_icon(shell, buffer, help_y, "?", style)
	}
}

shell_draw_header :: proc(shell: ^Shell, buffer: ^tui.Buffer, tab: ^tabpkg.Tab, dctx: decor.Context, now_ms: i64) {
	y := 0
	x := shell_activity_width(shell) + shell_content_gutter(shell)
	if shell.decor_client != nil && shell.decor_client.config.header != "" {
		w := max(buffer.width - x, 0)
		if runs, ok := decor.render_zone(shell.decor_client, shell.decor_client.config.header, w, dctx, now_ms); ok && len(runs) > 0 {
			decor.draw_runs(buffer, x, y, w, runs)
			return
		}
	}
	heading := tabpkg.tab_heading(tab)
	if tab.name == "tree" {
		label := heading.title
		if heading.is_path {
			// The action buttons sit hard right, so the path may only use what is left
			// after them; otherwise it slides underneath and both become unreadable.
			room := max(buffer.width - x - 1 - shell_header_actions_width(tab), 0)
			label = tui.shorten_path(label, room, context.temp_allocator)
		} else {
			// A bare folder name is a label and reads well upper-cased; a path is not,
			// and upper-casing it mangles case-sensitive directory names.
			label = strings.to_upper(label, context.temp_allocator)
		}
		x += tui.buffer_draw_text(buffer, x, y, " ", tui.PLAIN_STYLE, 1)
		x += tui.buffer_draw_text(buffer, x, y, label, tui.Style{fg = tui.ACCENT, attrs = {.Bold}}, buffer.width - x)
	} else {
		x += tui.buffer_draw_text(buffer, x, y, " ▾ ", tui.Style{attrs = {.Bold}}, min(3, buffer.width))
		x += tui.buffer_draw_text(buffer, x, y, heading.title, tui.Style{attrs = {.Bold}}, buffer.width - x)
		if heading.detail != "" && x < buffer.width {
			x += tui.buffer_draw_text(buffer, x, y, "  ", tui.Style{attrs = {.Dim}}, buffer.width - x)
			x += tui.buffer_draw_text(buffer, x, y, heading.detail, tui.Style{attrs = {.Dim}}, buffer.width - x)
		}
		if heading.meta != "" && x < buffer.width {
			x += tui.buffer_draw_text(buffer, x, y, " · ", tui.Style{attrs = {.Dim}}, buffer.width - x)
			_ = tui.buffer_draw_text(buffer, x, y, heading.meta, tui.Style{attrs = {.Dim}}, buffer.width - x)
		}
	}
	actions := shell_header_actions(tab)
	actions_width := tui.text_width(actions)
	if actions_width < buffer.width do tui.buffer_draw_text(buffer, buffer.width - actions_width, y, actions, tui.Style{attrs = {.Dim}}, actions_width)
}

shell_render :: proc(shell: ^Shell, buffer: ^tui.Buffer, layout: ^tui.Layout) {
	tui.buffer_clear(buffer)
	tui.layout_clear(layout)
	shell.last_width = buffer.width
	shell.last_height = buffer.height
	shell.sidebar_layer_active = false
	shell.sidebar_ansi = ""
	shell.sidebar_layer = {}
	shell.sidebar_active_row = -1
	shell.sidebar_active_icon = ""
	shell.sidebar_hover_row = -1
	shell.sidebar_hover_icon = ""
	clear(&shell.sidebar_items)
	scale := shell_icon_scale(shell)
	slot_h := shell_activity_slot(shell)
	icon_off := shell_slot_icon_offset(scale)
	shell.sidebar_icon_scale = scale
	shell.sidebar_help_row = shell_help_row(shell, buffer.height)
	if buffer.height < HEADER_HEIGHT + 1 do return
	selected_style := tui.Style{fg = tui.DEFAULT_COLOR, bg = tui.SELECTED_BG, attrs = {.Bold}}
	hover_style := tui.Style{fg = tui.DEFAULT_COLOR, bg = tui.HOVER_BG}
	now_ms := shell_now_ms()
	dctx: decor.Context
	layer_w := scale
	if decor.client_enabled(shell.decor_client) {
		dctx = shell_decor_context(shell)
		stabs := make([dynamic]decor.Sidebar_Tab, 0, len(shell.tabs), context.temp_allocator)
		slot_i := 0
		for &t, index in shell.tabs {
			if !tabpkg.tab_visible(&t) do continue
			is_act := index == shell.active
			is_hov := index == shell.hover_tab && !is_act
			append(&stabs, decor.Sidebar_Tab{
				name   = t.name,
				icon   = t.icon,
				active = is_act,
				hover  = is_hov,
			})
			top, _ := shell_activity_bounds(shell, slot_i, buffer.height)
			append(&shell.sidebar_items, decor.Sidebar_Icon_Item{
				row    = top + icon_off,
				icon   = t.icon,
				active = is_act,
				hover  = is_hov,
			})
			slot_i += 1
		}
		dctx.sidebar_tabs = stabs[:]
		dctx.sidebar_width = layer_w
		dctx.sidebar_height = buffer.height
		dctx.sidebar_origin = shell_activity_origin(shell, buffer.height)
		dctx.sidebar_slot = slot_h
		dctx.sidebar_icon_scale = scale
		dctx.help_row = shell.sidebar_help_row
		dctx.hover_help = shell.hover_help
	}
	sidebar_delegated := false
	if decor.client_has_sidebar_layer(shell.decor_client) {
		if ansi, layer, ok := decor.render_surface(shell.decor_client, shell.decor_client.config.sidebar, layer_w, buffer.height, dctx, now_ms); ok && layer.present {
			shell.sidebar_layer_active = true
			shell.sidebar_ansi = ansi
			shell.sidebar_layer = layer
			if active_slot := shell_slot_of(shell, shell.active); active_slot >= 0 {
				top, _ := shell_activity_bounds(shell, active_slot, buffer.height)
				shell.sidebar_active_row = top + icon_off
				shell.sidebar_active_icon = shell_tab_icon(shell, shell.active)
			}
			if hover_slot := shell_slot_of(shell, shell.hover_tab); hover_slot >= 0 && shell.hover_tab != shell.active {
				top, _ := shell_activity_bounds(shell, hover_slot, buffer.height)
				shell.sidebar_hover_row = top + icon_off
				shell.sidebar_hover_icon = shell_tab_icon(shell, shell.hover_tab)
			}
			sidebar_delegated = true
		}
	}
	act_w := shell_activity_width(shell)
	gutter := shell_content_gutter(shell)
	if buffer.width < act_w + gutter + 8 {
		shell.sidebar_layer_active = false
		return
	}
	if !sidebar_delegated do shell_draw_activity(shell, buffer)
	tab := shell_active_tab(shell)
	if tab == nil do return
	shell_draw_header(shell, buffer, tab, dctx, now_ms)
	content_x := act_w + gutter
	content_width := buffer.width - act_w - gutter
	// Rows are built for a width; if it changed, they must be rebuilt before they are
	// measured or drawn, or a wrapped row reports a stale height.
	if content_width != shell.content_width {
		shell.content_width = content_width
		shell_reload(shell)
	}
	body_top := HEADER_HEIGHT
	footer_y := buffer.height - shell_footer_height(shell)
	viewport := shell_viewport_height(shell, buffer.height)
	total := shell_total_height(shell)
	body_width := content_width
	if total > viewport do body_width = max(body_width - 1, 0)
	line := -shell.scroll
	for &row, index in shell.rows {
		height := max(row.height, 1)
		if line + height <= 0 {
			line += height
			continue
		}
		if line >= viewport do break
		y := body_top + max(line, 0)
		visible_height := min(height, viewport - max(line, 0))
		style := tui.PLAIN_STYLE
		if shell.selected == index && shell.selected >= 0 {
			if row.kind == .Commit_Box {
				style = tui.Style{fg = tui.BUTTON_BG}
			} else {
				style = selected_style
			}
		} else if shell.hover == index {
			style = hover_style
		}
		fill_rect(buffer, tui.Rect{x = content_x, y = y, width = body_width, height = visible_height}, style)
		tui.render_node(buffer, layout, &row.node, tui.Rect{x = content_x, y = y, width = body_width, height = visible_height}, style)
		line += height
	}
	if len(shell.rows) == 0 && shell.decor_client != nil && shell.decor_client.config.empty != "" {
		if runs, ok := decor.render_zone(shell.decor_client, shell.decor_client.config.empty, body_width, dctx, now_ms); ok && len(runs) > 0 {
			decor.draw_runs(buffer, content_x, body_top + viewport / 2, body_width, runs)
		}
	}
	if total > viewport {
		track_x := buffer.width - 1
		thumb_height := max(viewport * viewport / total, 1)
		maximum := max(total - viewport, 1)
		thumb_y := body_top + shell.scroll * max(viewport - thumb_height, 0) / maximum
		// The scrollbar mirrors the activity strip on the opposite edge: the rail takes
		// the strip's own background and the thumb takes its active-slot background, so
		// the two sides of the pane read as one piece of chrome.
		//
		// Hovering thickens it without changing the layout: a right half block paints
		// half a cell, and filling the cell instead doubles the apparent width while the
		// content keeps exactly the same room.
		for y in body_top ..< footer_y {
			cell := tui.Cell{rune = '▐', style = tui.Style{fg = tui.ACTIVITY_BG}}
			if shell.hover_scrollbar do cell = tui.Cell{rune = ' ', style = tui.Style{bg = tui.ACTIVITY_BG}}
			tui.buffer_set(buffer, track_x, y, cell)
		}
		for y in thumb_y ..< min(thumb_y + thumb_height, footer_y) {
			cell := tui.Cell{rune = '▐', style = tui.Style{fg = tui.ACTIVITY_ACTIVE_BG}}
			if shell.hover_scrollbar do cell = tui.Cell{rune = ' ', style = tui.Style{bg = tui.ACTIVITY_ACTIVE_BG}}
			tui.buffer_set(buffer, track_x, y, cell)
		}
	}
	footer_drawn := false
	if decor.client_has_footer(shell.decor_client) {
		if runs, ok := decor.render_zone(shell.decor_client, shell.decor_client.config.footer, content_width, dctx, now_ms); ok && len(runs) > 0 {
			decor.draw_runs(buffer, content_x, footer_y, content_width, runs)
			footer_drawn = true
		}
	}
	if !footer_drawn && shell.footer != "" {
		footer_style := tui.Style{attrs = {.Dim, .Italic}}
		footer := tui.truncate_text(shell.footer, max(content_width - 1, 0))
		defer delete(footer)
		tui.buffer_draw_text(buffer, content_x, footer_y, footer, footer_style, max(content_width - 1, 0))
	}
	overlay_render(&shell.overlay, buffer, shell.decor_client, dctx, now_ms)
}

// The hover action glyphs drawn hard right of the header.
shell_header_actions :: proc(tab: ^tabpkg.Tab) -> string {
	if tab != nil && tab.name == "tree" do return "     "
	return "   "
}

shell_header_actions_width :: proc(tab: ^tabpkg.Tab) -> int {
	return tui.text_width(shell_header_actions(tab))
}

// Put the cursor where the tab asked. A remembered row that no longer exists falls
// back to the first selectable one, so re-rooting never leaves nothing selected.
shell_apply_selection :: proc(shell: ^Shell, result: tabpkg.Tab_Result) {
	if result.select_id == "" && !result.select_first do return
	if result.select_id != "" {
		for row, index in shell.rows {
			if row.selectable && row.path == result.select_id {
				shell.selected = index
				shell.snap = true
				return
			}
		}
	}
	if !result.select_first do return
	for row, index in shell.rows {
		if row.selectable {
			shell.selected = index
			shell.snap = true
			return
		}
	}
}

// The shortcut list, grouped. A line starting with a space is an entry; anything
// else is a heading, which is how the renderer tells them apart.
SHELL_HELP_COMMON := []string{
	"Move",
	"  ↑ ↓        move the cursor",
	"  PgUp PgDn  page",
	"  Tab 1-9    switch panel",
	"",
	"Act",
	"  ⏎          open, or toggle a folder",
	"  m          menu for the selected row",
	"  p          preview beside this pane (hexe)",
	"  ?          this list",
	"  q          quit",
}

SHELL_HELP_TREE := []string{
	"",
	"Explorer",
	"  a          tree / explorer mode",
	"  → ←        enter a folder / go up",
	"  .          hidden files",
	"  r          reread the folder",
	"  c          collapse everything",
}

SHELL_HELP_CHANGES := []string{
	"",
	"Changes",
	"  ⏎          stage, or unstage a staged file",
	"  ⏎ in box   commit what is staged",
	"  r          refresh",
}

SHELL_HELP_GRAPH := []string{
	"",
	"Graph",
	"  r          reread the history",
}

shell_help_lines :: proc(shell: ^Shell, allocator := context.temp_allocator) -> []string {
	lines := make([dynamic]string, allocator)
	append(&lines, ..SHELL_HELP_COMMON)
	tab := shell_active_tab(shell)
	if tab != nil {
		switch tab.name {
		case "tree": append(&lines, ..SHELL_HELP_TREE)
		case "changes": append(&lines, ..SHELL_HELP_CHANGES)
		case "graph": append(&lines, ..SHELL_HELP_GRAPH)
		}
	}
	return lines[:]
}

// The overlay borrows the slice, so the shell owns the storage and reuses it.
shell_open_help :: proc(shell: ^Shell) {
	clear(&shell.help_lines)
	append(&shell.help_lines, ..shell_help_lines(shell))
	overlay_help(&shell.overlay, shell.help_lines[:])
	shell_emit_dialog(shell, true)
}

// Give every tab a second chance to say whether it belongs in the bar. Called when a
// background exec finishes, which is the moment a `when` that had to ask a process can
// finally answer -- and the moment its first, necessarily-pending answer stops binding.
shell_revisit :: proc(shell: ^Shell) {
	for &tab in shell.tabs {
		result := tabpkg.tab_revisit(&tab)
		if result.message != "" {
			shell_set_footer(shell, result.message)
			if result.owns_message do delete(result.message)
		}
	}
	shell_ensure_visible_active(shell)
}
