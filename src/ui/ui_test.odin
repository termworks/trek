package ui

import "base:runtime"
import "core:encoding/base64"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:path/filepath"
import "core:testing"
import decor "../decor"
import luaconfig "../lua"
import model "../model"
import settings "../settings"
import tabpkg "../tabs"
import tui "../tui"

fake_rows :: proc(data: rawptr, width: int, allocator: runtime.Allocator) -> [dynamic]tabpkg.Row {
	rows := make([dynamic]tabpkg.Row, allocator)
	for index in 0 ..< 12 {
		id := fmt.aprintf("row-%d", index, allocator = allocator)
		append(&rows, tabpkg.Row{
			id = id,
			// Never alias id: rows_destroy frees both, and a shared pointer is a double free.
			path = strings.clone(id, allocator),
			selectable = true,
			height = 1,
			node = tui.text(id),
		})
	}
	return rows
}

fake_menu :: proc(data: rawptr, selected: ^tabpkg.Row) -> []model.Menu_Entry {
	return model.TREE_FILE_MENU[:]
}

fake_tab :: proc(name: string) -> tabpkg.Tab {
	return tabpkg.Tab{name = name, title = name, icon = "x", rows = fake_rows, menu = fake_menu}
}

@(test)
test_shell_keeps_wheel_and_selection_separate :: proc(t: ^testing.T) {
	shell: Shell
	shell_init(&shell)
	defer shell_destroy(&shell)
	shell_add_tab(&shell, fake_tab("one"))
	testing.expect_value(t, shell.selected, -1)
	shell_select_delta(&shell, 1, 5)
	testing.expect_value(t, shell.selected, 0)
	shell_wheel(&shell, 4, 5)
	testing.expect_value(t, shell.selected, 0)
	testing.expect_value(t, shell.scroll, 4)
}

@(test)
test_shell_switches_tabs_and_resets_selection :: proc(t: ^testing.T) {
	shell: Shell
	shell_init(&shell)
	defer shell_destroy(&shell)
	shell_add_tab(&shell, fake_tab("one"))
	shell_add_tab(&shell, fake_tab("two"))
	shell_select_delta(&shell, 1, 5)
	shell_switch_tab(&shell, 1)
	testing.expect_value(t, shell.active, 1)
	testing.expect_value(t, shell.selected, -1)
	testing.expect_value(t, shell.scroll, 0)
}

@(test)
test_shell_right_click_opens_menu :: proc(t: ^testing.T) {
	shell: Shell
	shell_init(&shell)
	defer shell_destroy(&shell)
	shell_add_tab(&shell, fake_tab("one"))
	shell_mouse(&shell, tui.Mouse_Event{x = ACTIVITY_WIDTH + CONTENT_GUTTER + 2, y = HEADER_HEIGHT, button = 2, action = .Press}, 40, 12)
	testing.expect_value(t, shell.selected, 0)
	testing.expect_value(t, shell.overlay.kind, Overlay_Kind.Menu)
}

@(test)
test_overlay_prompt_edits_unicode :: proc(t: ^testing.T) {
	overlay: Overlay
	overlay_init(&overlay)
	defer overlay_destroy(&overlay)
	overlay_prompt(&overlay, "Rename", .Rename)
	_ = overlay_key(&overlay, tui.Key{code = .Rune, rune = '界'})
	_ = overlay_key(&overlay, tui.Key{code = .Rune, rune = 'x'})
	overlay_backspace(&overlay)
	result := overlay_key(&overlay, tui.Key{code = .Enter})
	testing.expect(t, result.submit)
	testing.expect_value(t, result.value, "界")
}

@(test)
test_prompt_requests_a_visible_cursor :: proc(t: ^testing.T) {
	shell: Shell
	shell_init(&shell)
	defer shell_destroy(&shell)
	overlay_prompt(&shell.overlay, "Rename", .Rename, "name")
	x, y, visible := shell_cursor_position(&shell, 40, 10)
	testing.expect(t, visible)
	testing.expect(t, x > 0)
	testing.expect(t, y > 0)
}

@(test)
test_shell_renders_headless_buffer :: proc(t: ^testing.T) {
	shell: Shell
	shell_init(&shell)
	defer shell_destroy(&shell)
	shell_add_tab(&shell, fake_tab("Explorer"))
	buffer: tui.Buffer
	tui.buffer_init(&buffer, 40, 10)
	defer tui.buffer_destroy(&buffer)
	layout: tui.Layout
	tui.layout_init(&layout)
	defer tui.layout_destroy(&layout)
	shell_render(&shell, &buffer, &layout)
	cell, ok := tui.buffer_get(&buffer, ACTIVITY_WIDTH + CONTENT_GUTTER + 3, 0)
	testing.expect(t, ok)
	testing.expect_value(t, cell.rune, 'E')
	testing.expect(t, len(layout.regions) == 0)
	top, _ := shell_activity_bounds(&shell, 0, buffer.height)
	cap_top, cap_ok := tui.buffer_get(&buffer, 0, top)
	body, _ := tui.buffer_get(&buffer, 0, top + 1)
	cap_bottom, _ := tui.buffer_get(&buffer, 0, top + 2)
	testing.expect(t, cap_ok)
	testing.expect_value(t, cap_top.rune, '▄')
	testing.expect_value(t, cap_top.style.fg, tui.ACTIVITY_ACTIVE_BG)
	testing.expect_value(t, body.style.bg, tui.ACTIVITY_ACTIVE_BG)
	testing.expect_value(t, cap_bottom.rune, '▀')
}

@(test)
test_graph_has_its_own_activity_slot :: proc(t: ^testing.T) {
	shell: Shell
	shell_init(&shell)
	defer shell_destroy(&shell)
	shell_add_tab(&shell, fake_tab("tree"))
	shell_add_tab(&shell, fake_tab("changes"))
	shell_add_tab(&shell, fake_tab("graph"))
	shell_switch_tab(&shell, 2)
	buffer: tui.Buffer
	tui.buffer_init(&buffer, 40, 16)
	defer tui.buffer_destroy(&buffer)
	layout: tui.Layout
	tui.layout_init(&layout)
	defer tui.layout_destroy(&layout)
	shell_render(&shell, &buffer, &layout)
	// Every tab owns a slot; only the active one is lit.
	graph_top, _ := shell_activity_bounds(&shell, 2, buffer.height)
	testing.expect_value(t, graph_top, shell_activity_origin(&shell, buffer.height) + 2 * ACTIVITY_SLOT)
	lit, _ := tui.buffer_get(&buffer, 0, graph_top + 1)
	testing.expect_value(t, lit.style.bg, tui.ACTIVITY_ACTIVE_BG)
	changes_top, _ := shell_activity_bounds(&shell, 1, buffer.height)
	inactive, _ := tui.buffer_get(&buffer, 0, changes_top + 1)
	testing.expect_value(t, inactive.style.bg, tui.ACTIVITY_BG)
}

@(test)
test_tree_expansion_is_persisted :: proc(t: ^testing.T) {
	root, err := os.make_directory_temp("", "trek-ui-tree-*", context.allocator)
	testing.expect(t, err == nil)
	defer { _ = os.remove_all(root); delete(root) }
	dir, _ := filepath.join([]string{root, "src"}, context.allocator)
	defer delete(dir)
	_ = os.make_directory(dir)
	preferences: settings.Preferences
	settings.preferences_init(&preferences, root)
	defer settings.preferences_destroy(&preferences)
	shell: Shell
	shell_init(&shell)
	defer shell_destroy(&shell)
	shell_set_preferences(&shell, &preferences)
	shell_add_tab(&shell, tabpkg.tree_tab(root))
	shell_select_delta(&shell, 1, 8)
	shell_key(&shell, tui.Key{code = .Enter}, 8)
	paths := settings.preferences_expanded(&preferences, root)
	testing.expect_value(t, len(paths), 1)
	if len(paths) == 1 do testing.expect_value(t, paths[0], dir)
}

hidden_tab :: proc(name: string) -> tabpkg.Tab {
	tab := fake_tab(name)
	tab.visible = proc(data: rawptr) -> bool { return false }
	return tab
}

// Slots address what is on screen. A hidden tab occupies none, cannot be reached by
// number key or by name, and never leaves the bar with a gap in it.
@(test)
test_hidden_tabs_leave_the_activity_bar :: proc(t: ^testing.T) {
	shell: Shell
	shell_init(&shell)
	defer shell_destroy(&shell)
	shell_add_tab(&shell, fake_tab("tree"))
	shell_add_tab(&shell, hidden_tab("changes"))
	shell_add_tab(&shell, fake_tab("graph"))

	testing.expect_value(t, shell_visible_count(&shell), 2)
	// The graph tab is index 2 but sits in slot 1, right after the tree.
	testing.expect_value(t, shell_visible_at(&shell, 1), 2)
	testing.expect_value(t, shell_slot_of(&shell, 2), 1)
	testing.expect_value(t, shell_slot_of(&shell, 1), -1)

	// Pressing 2 reaches the graph, not the hidden changes tab.
	shell_key(&shell, tui.Key{code = .Rune, rune = '2'}, 8)
	testing.expect_value(t, shell.active, 2)

	// And a hidden tab refuses to be switched to by name.
	testing.expect(t, shell_switch_named(&shell, "changes"))
	testing.expect_value(t, shell.active, 2)
}

@(test)
test_active_tab_falls_back_when_it_disappears :: proc(t: ^testing.T) {
	shell: Shell
	shell_init(&shell)
	defer shell_destroy(&shell)
	shell_add_tab(&shell, fake_tab("tree"))
	shell_add_tab(&shell, fake_tab("changes"))
	shell_switch_tab(&shell, 1)
	testing.expect_value(t, shell.active, 1)
	// The tab vanishes under the cursor, as walking out of a repository does.
	shell.tabs[1].visible = proc(data: rawptr) -> bool { return false }
	shell_ensure_visible_active(&shell)
	testing.expect_value(t, shell.active, 0)
}

// The scrollbar mirrors the activity strip: rail in the strip's background, thumb in
// its active-slot background. Hovering fills the cell instead of half-filling it, so
// it thickens without taking a column from the content.
@(test)
test_scrollbar_mirrors_the_activity_strip :: proc(t: ^testing.T) {
	shell: Shell
	shell_init(&shell)
	defer shell_destroy(&shell)
	shell_add_tab(&shell, fake_tab("tree"))
	buffer: tui.Buffer
	tui.buffer_init(&buffer, 40, 6)
	defer tui.buffer_destroy(&buffer)
	layout: tui.Layout
	tui.layout_init(&layout)
	defer tui.layout_destroy(&layout)

	// fake_tab yields more rows than this height, so the bar is drawn.
	shell_render(&shell, &buffer, &layout)
	idle, ok := tui.buffer_get(&buffer, buffer.width - 1, HEADER_HEIGHT)
	testing.expect(t, ok)
	testing.expect_value(t, idle.rune, '▐')
	testing.expect_value(t, idle.style.fg, tui.ACTIVITY_ACTIVE_BG)

	// A move over the last column marks it hovered.
	shell_mouse(&shell, tui.Mouse_Event{x = buffer.width - 1, y = HEADER_HEIGHT, action = .Move}, buffer.width, buffer.height)
	testing.expect(t, shell.hover_scrollbar)
	shell_render(&shell, &buffer, &layout)
	hovered, _ := tui.buffer_get(&buffer, buffer.width - 1, HEADER_HEIGHT)
	testing.expect_value(t, hovered.rune, ' ')
	testing.expect_value(t, hovered.style.bg, tui.ACTIVITY_ACTIVE_BG)

	// Moving back into the content releases it.
	shell_mouse(&shell, tui.Mouse_Event{x = ACTIVITY_WIDTH + CONTENT_GUTTER, y = HEADER_HEIGHT, action = .Move}, buffer.width, buffer.height)
	testing.expect(t, !shell.hover_scrollbar)
}

// The footer is not a permanent hint line: it exists only while something is being
// said, and gives the row back to the content otherwise.
@(test)
test_footer_collapses_when_silent :: proc(t: ^testing.T) {
	shell: Shell
	shell_init(&shell)
	defer shell_destroy(&shell)
	shell_add_tab(&shell, fake_tab("tree"))
	testing.expect_value(t, shell_footer_height(&shell), 0)
	quiet := shell_viewport_height(&shell, 20)
	shell_set_footer(&shell, "staged")
	testing.expect_value(t, shell_footer_height(&shell), 1)
	testing.expect_value(t, shell_viewport_height(&shell, 20), quiet - 1)
}

// Every dialog is the same centred panel, so one lands where the last one did.
@(test)
test_dialogs_share_a_centred_panel :: proc(t: ^testing.T) {
	kinds := [?]Overlay_Kind{.Menu, .Prompt, .Confirm, .Help}
	for kind in kinds {
		overlay: Overlay
		overlay_init(&overlay)
		defer overlay_destroy(&overlay)
		switch kind {
		case .Menu: overlay_menu(&overlay, "Actions", model.TREE_FILE_MENU[:])
		case .Prompt: overlay_prompt(&overlay, "Rename", .Rename, "name")
		case .Confirm: overlay_confirm(&overlay, "Delete permanently?", .Delete)
		case .Help: overlay_help(&overlay, []string{"Move", "  ↑ ↓  move"})
		case .None:
		}
		rect := overlay_rect(&overlay, 100, 40)
		left := rect.x
		right := 100 - (rect.x + rect.width)
		top := rect.y
		bottom := 40 - (rect.y + rect.height)
		// Centred to within a column of rounding on each axis.
		testing.expectf(t, abs(left - right) <= 1, "%v not centred horizontally", kind)
		testing.expectf(t, abs(top - bottom) <= 1, "%v not centred vertically", kind)
	}
}

@(test)
test_help_lists_shortcuts_for_the_active_tab :: proc(t: ^testing.T) {
	shell: Shell
	shell_init(&shell)
	defer shell_destroy(&shell)
	shell_add_tab(&shell, fake_tab("tree"))
	shell_key(&shell, tui.Key{code = .Rune, rune = '?'}, 12)
	testing.expect_value(t, shell.overlay.kind, Overlay_Kind.Help)
	joined := strings.concatenate(shell.overlay.help, context.allocator)
	defer delete(joined)
	// The common keys plus the ones only the tree has.
	testing.expect(t, strings.contains(joined, "quit"))
	testing.expect(t, strings.contains(joined, "tree / explorer mode"))
	// And it closes on the key that opened it.
	shell_key(&shell, tui.Key{code = .Rune, rune = '?'}, 12)
	testing.expect_value(t, shell.overlay.kind, Overlay_Kind.None)
}

// A `when` that has to ask a background process is necessarily wrong the first time:
// the answer has not arrived. Visibility used to be settled only on root changes, so
// such a tab stayed hidden until you navigated -- which, for a tab about the directory
// you are already in, means it never appears at all.
Revisit_Probe :: struct {
	ready: bool,
	asked: int,
}

probe_visible :: proc(data: rawptr) -> bool {
	return (^Revisit_Probe)(data).ready
}

probe_revisit :: proc(data: rawptr) -> tabpkg.Tab_Result {
	probe := (^Revisit_Probe)(data)
	probe.asked += 1
	probe.ready = true
	return tabpkg.Tab_Result{rows_changed = true}
}

@(test)
test_a_tab_that_answered_late_still_appears :: proc(t: ^testing.T) {
	shell: Shell
	shell_init(&shell)
	defer shell_destroy(&shell)
	shell_add_tab(&shell, fake_tab("tree"))

	probe: Revisit_Probe
	pending := fake_tab("tags")
	pending.data = &probe
	pending.visible = probe_visible
	pending.revisit = probe_revisit
	shell_add_tab(&shell, pending)

	testing.expect_value(t, shell_visible_count(&shell), 1)
	shell_revisit(&shell)
	testing.expect_value(t, probe.asked, 1)
	testing.expect_value(t, shell_visible_count(&shell), 2)
}

// Launching with nothing under the cursor means the first arrow key is spent selecting
// rather than moving -- and in explorer mode, where the selection is what you act on,
// there is nothing to act on at all until you press one.
@(test)
test_launch_lands_the_cursor_on_a_row :: proc(t: ^testing.T) {
	shell: Shell
	shell_init(&shell)
	defer shell_destroy(&shell)
	shell_add_tab(&shell, fake_tab("tree"))
	shell_reload(&shell)
	testing.expect_value(t, shell.selected, -1)

	shell_apply_selection(&shell, tabpkg.Tab_Result{select_id = "row-3", select_first = true})
	testing.expect_value(t, shell.selected, 3)

	// A file that is not in this directory still has to leave the cursor somewhere.
	shell_reload(&shell)
	shell_apply_selection(&shell, tabpkg.Tab_Result{select_id = "/elsewhere/gone.txt", select_first = true})
	testing.expect_value(t, shell.selected, 0)
}

@(test)
test_shell_renders_scaled_activity_bar :: proc(t: ^testing.T) {
	engine: luaconfig.Engine
	engine.settings.icon_scale = 2

	shell: Shell
	shell_init(&shell)
	defer shell_destroy(&shell)
	shell_set_config(&shell, &engine)
	shell_add_tab(&shell, fake_tab("tree"))
	shell_add_tab(&shell, fake_tab("changes"))

	testing.expect_value(t, shell_icon_scale(&shell), 2)
	testing.expect_value(t, shell_activity_width(&shell), 4)
	testing.expect_value(t, shell_activity_slot(&shell), 3)

	buffer: tui.Buffer
	tui.buffer_init(&buffer, 40, 14)
	defer tui.buffer_destroy(&buffer)
	layout: tui.Layout
	tui.layout_init(&layout)
	defer tui.layout_destroy(&layout)
	shell_render(&shell, &buffer, &layout)

	top, _ := shell_activity_bounds(&shell, 0, buffer.height)
	icon_cell, ok := tui.buffer_get(&buffer, 1, top)
	testing.expect(t, ok)
	testing.expect_value(t, icon_cell.rune, 'x')
	testing.expect_value(t, icon_cell.scale, u8(2))
	testing.expect_value(t, icon_cell.style.bg, tui.ACTIVITY_ACTIVE_BG)

	// Clicking the second slot switches to tab 1.
	top1, _ := shell_activity_bounds(&shell, 1, buffer.height)
	shell_mouse(&shell, tui.Mouse_Event{x = 1, y = top1 + 1, button = 0, action = .Press}, 40, 14)
	testing.expect_value(t, shell.active, 1)
}

@(test)
test_shell_mouse_drag_and_osc72_drop :: proc(t: ^testing.T) {
	tmp_dir, mk_err := os.make_directory_temp("", "trek-dnd-test-*", context.allocator)
	testing.expect(t, mk_err == nil)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	src_dir, _ := filepath.join({tmp_dir, "src"}, context.allocator)
	dst_dir, _ := filepath.join({tmp_dir, "dst"}, context.allocator)
	defer {
		delete(src_dir)
		delete(dst_dir)
	}
	_ = os.make_directory(src_dir)
	_ = os.make_directory(dst_dir)
	src_file, _ := filepath.join({src_dir, "hello.txt"}, context.allocator)
	defer delete(src_file)
	_ = os.write_entire_file(src_file, transmute([]byte)(string("knot-dnd-payload")))

	shell: Shell
	shell_init(&shell)
	defer shell_destroy(&shell)
	shell_add_tab(&shell, tabpkg.tree_tab(dst_dir))

	// Dragging a selectable row triggers pending outbound drag paths; single click does not.
	shell_add_tab(&shell, fake_tab("fake"))
	shell_switch_tab(&shell, 1)
	buffer: tui.Buffer
	tui.buffer_init(&buffer, 40, 12)
	defer tui.buffer_destroy(&buffer)
	layout: tui.Layout
	tui.layout_init(&layout)
	defer tui.layout_destroy(&layout)
	shell_render(&shell, &buffer, &layout)

	x0 := ACTIVITY_WIDTH + CONTENT_GUTTER + 1
	shell_mouse(&shell, tui.Mouse_Event{x = x0, y = HEADER_HEIGHT, button = 0, action = .Press}, 40, 12)
	shell_mouse(&shell, tui.Mouse_Event{x = x0, y = HEADER_HEIGHT, button = 0, action = .Release}, 40, 12)
	none_drag := shell_take_pending_drag(&shell)
	defer delete(none_drag)
	testing.expect_value(t, len(none_drag), 0)

	shell_mouse(&shell, tui.Mouse_Event{x = x0, y = HEADER_HEIGHT, button = 0, action = .Press}, 40, 12)
	shell_mouse(&shell, tui.Mouse_Event{x = x0 + 3, y = HEADER_HEIGHT, button = 0, action = .Move}, 40, 12)
	dragged := shell_take_pending_drag(&shell)
	defer {
		for p in dragged do delete(p)
		delete(dragged)
	}
	testing.expect_value(t, len(dragged), 1)
	testing.expect_value(t, dragged[0], "row-0")

	// Dropping a file via OSC 72 into the tree tab copies it into dst_dir.
	shell_switch_tab(&shell, 0)
	shell_render(&shell, &buffer, &layout)
	rep1 := shell_dnd(&shell, "t=M:x=6:y=2;text/uri-list", 40, 12, 0, 0)
	testing.expect_value(t, rep1, "\x1b]72;t=r:x=1\x1b\\")
	uri_raw := fmt.tprintf("file://%s\r\n", src_file)
	b64 := base64.encode(transmute([]byte)(uri_raw), allocator = context.temp_allocator)
	chunk_body := fmt.tprintf("t=r:x=0:m=0;%s", b64)
	rep2 := shell_dnd(&shell, chunk_body, 40, 12, 0, 0)
	testing.expect_value(t, rep2, "\x1b]72;t=r:o=1\x1b\\")

	landed, _ := filepath.join({dst_dir, "hello.txt"}, context.allocator)
	defer delete(landed)
	got, read_err := os.read_entire_file(landed, context.allocator)
	testing.expect(t, read_err == nil)
	defer delete(got)
	testing.expect_value(t, string(got), "knot-dnd-payload")
}

@(test)
test_shell_space_select_mode_batch_ops_and_multi_drag :: proc(t: ^testing.T) {
	root, mk_err := os.make_directory_temp("", "trek-select-mode-*", context.allocator)
	testing.expect(t, mk_err == nil)
	defer {
		_ = os.remove_all(root)
		delete(root)
	}
	f1, _ := filepath.join({root, "alpha.txt"}, context.allocator)
	f2, _ := filepath.join({root, "beta.txt"}, context.allocator)
	f3, _ := filepath.join({root, "gamma.txt"}, context.allocator)
	defer { delete(f1); delete(f2); delete(f3) }
	_ = os.write_entire_file(f1, transmute([]byte)(string("a")))
	_ = os.write_entire_file(f2, transmute([]byte)(string("b")))
	_ = os.write_entire_file(f3, transmute([]byte)(string("c")))

	shell: Shell
	shell_init(&shell)
	defer shell_destroy(&shell)
	shell_add_tab(&shell, tabpkg.tree_tab(root))

	buffer: tui.Buffer
	tui.buffer_init(&buffer, 48, 14)
	defer tui.buffer_destroy(&buffer)
	layout: tui.Layout
	tui.layout_init(&layout)
	defer tui.layout_destroy(&layout)
	shell_render(&shell, &buffer, &layout)

	// Land cursor on alpha.txt, press Space, move down to beta.txt, press Space -> 2 marked in SELECT mode.
	shell_key(&shell, tui.Key{code = .Down}, 10)
	shell_key(&shell, tui.Key{code = .Rune, rune = ' '}, 10)
	testing.expect(t, shell.select_mode)
	testing.expect_value(t, len(shell.marked), 1)
	shell_key(&shell, tui.Key{code = .Down}, 10)
	shell_key(&shell, tui.Key{code = .Rune, rune = ' '}, 10)
	testing.expect_value(t, len(shell.marked), 2)

	// Render shows mark color (237) on marked non-cursor row and ✓ tick at right end.
	shell_render(&shell, &buffer, &layout)
	cx := ACTIVITY_WIDTH + CONTENT_GUTTER
	bw := 48 - ACTIVITY_WIDTH - CONTENT_GUTTER
	c_mark, _ := tui.buffer_get(&buffer, cx, HEADER_HEIGHT)
	testing.expect_value(t, c_mark.style.bg.index, u8(237))
	c_tick0, _ := tui.buffer_get(&buffer, cx + bw - 2, HEADER_HEIGHT)
	c_tick1, _ := tui.buffer_get(&buffer, cx + bw - 2, HEADER_HEIGHT + 1)
	testing.expect_value(t, c_tick0.rune, '✓')
	testing.expect_value(t, c_tick1.rune, '✓')

	// Dragging in SELECT mode drags ALL marked files together.
	shell_mouse(&shell, tui.Mouse_Event{x = cx + 2, y = HEADER_HEIGHT + 1, button = 0, action = .Press}, 48, 14)
	shell_mouse(&shell, tui.Mouse_Event{x = cx + 6, y = HEADER_HEIGHT + 1, button = 0, action = .Move}, 48, 14)
	dragged := shell_take_pending_drag(&shell)
	defer {
		for p in dragged do delete(p)
		delete(dragged)
	}
	testing.expect_value(t, len(dragged), 2)
	testing.expect_value(t, dragged[0], f1)
	testing.expect_value(t, dragged[1], f2)

	// Batch rename via `r` in SELECT mode: `.txt/.md`.
	shell_key(&shell, tui.Key{code = .Rune, rune = 'r'}, 10)
	testing.expect_value(t, shell.overlay.kind, Overlay_Kind.Prompt)
	for ch in ".txt/.md" do shell_key(&shell, tui.Key{code = .Rune, rune = ch}, 10)
	shell_key(&shell, tui.Key{code = .Enter}, 10)
	testing.expect(t, !shell.select_mode)
	m1, _ := filepath.join({root, "alpha.md"}, context.allocator)
	m2, _ := filepath.join({root, "beta.md"}, context.allocator)
	defer { delete(m1); delete(m2) }
	_, e1 := os.stat(m1, context.temp_allocator)
	_, e2 := os.stat(m2, context.temp_allocator)
	testing.expect(t, e1 == nil && e2 == nil)

	// New file via Space + `n`.
	shell_key(&shell, tui.Key{code = .Rune, rune = ' '}, 10)
	shell_key(&shell, tui.Key{code = .Rune, rune = 'n'}, 10)
	testing.expect_value(t, shell.overlay.kind, Overlay_Kind.Prompt)
	for ch in "fresh.txt" do shell_key(&shell, tui.Key{code = .Rune, rune = ch}, 10)
	shell_key(&shell, tui.Key{code = .Enter}, 10)
	nf, _ := filepath.join({root, "fresh.txt"}, context.allocator)
	defer delete(nf)
	_, en := os.stat(nf, context.temp_allocator)
	testing.expect(t, en == nil)

	// Delete via Space + `d` -> Confirm prompt -> `y`.
	shell_key(&shell, tui.Key{code = .Rune, rune = ' '}, 10)
	shell_key(&shell, tui.Key{code = .Rune, rune = 'd'}, 10)
	testing.expect_value(t, shell.overlay.kind, Overlay_Kind.Confirm)
	shell_key(&shell, tui.Key{code = .Rune, rune = 'y'}, 10)
	testing.expect(t, !shell.select_mode)
}

@(test)
test_hexe_style_dialogs_and_osc44200_glass_layer :: proc(t: ^testing.T) {
	// 1. Confirm supports Tab/Left/Right toggle + Enter matching hexe.
	ov: Overlay
	overlay_init(&ov)
	defer overlay_destroy(&ov)
	overlay_confirm(&ov, "Delete 2 items?", .Delete)
	testing.expect(t, ov.confirm_yes)
	_ = overlay_key(&ov, tui.Key{code = .Tab})
	testing.expect(t, !ov.confirm_yes)
	res_no := overlay_key(&ov, tui.Key{code = .Enter})
	testing.expect(t, res_no.dismiss && !res_no.submit)
	_ = overlay_key(&ov, tui.Key{code = .Left})
	testing.expect(t, ov.confirm_yes)
	res_yes := overlay_key(&ov, tui.Key{code = .Enter})
	testing.expect(t, res_yes.submit && res_yes.action == .Delete)

	// 2. Prompt supports Ctrl+U clear matching hexe.
	overlay_prompt(&ov, "Rename", .Rename, "old.txt")
	_ = overlay_key(&ov, tui.Key{code = .Rune, rune = 'u', modifiers = {.Control}})
	testing.expect_value(t, len(ov.input), 0)
	for ch in "new.txt" do _ = overlay_key(&ov, tui.Key{code = .Rune, rune = ch})
	res_p := overlay_key(&ov, tui.Key{code = .Enter})
	testing.expect(t, res_p.submit && res_p.value == "new.txt")

	// 3. Glass layer renderer emits hexe-style OSC 44300 pills and clean ANSI without ASCII box borders.
	overlay_confirm(&ov, "Delete 3 items?", .Batch_Delete)
	pills := make([dynamic]decor.Dialog_Pill, context.allocator)
	defer delete(pills)
	rect, ansi, ok := overlay_render_glass(&ov, 64, 18, &pills, context.allocator)
	defer delete(ansi)
	testing.expect(t, ok)
	testing.expect(t, rect.width >= 36)
	testing.expect_value(t, len(pills), 2)
	testing.expect_value(t, pills[0].fill, "p1")
	testing.expect_value(t, pills[1].fill, "bg+16")
	testing.expect(t, strings.contains(ansi, "Delete 3 items?"))
	testing.expect(t, !strings.contains(ansi, "╭"))
	pill_seq := decor.dialog_layer_format_pills(pills[:], context.allocator)
	defer delete(pill_seq)
	testing.expect(t, strings.contains(pill_seq, "\x1b]44300;rect;id=trek.dialog_p0;layer=trek.dialog;z=-1;pin=1;"))
	testing.expect(t, strings.contains(pill_seq, ";fill=p1"))

	// 4. Prompt glass renderer emits input pill with p1 border and inline block cursor.
	overlay_prompt(&ov, "Rename", .Rename, "draft.md")
	rect_p, ansi_p, ok_p := overlay_render_glass(&ov, 64, 18, &pills, context.allocator)
	defer delete(ansi_p)
	testing.expect(t, ok_p && rect_p.width >= 38)
	testing.expect_value(t, len(pills), 1)
	testing.expect_value(t, pills[0].fill, "bg+16")
	testing.expect_value(t, pills[0].stroke, "p1")
	testing.expect(t, strings.contains(ansi_p, "Rename"))
	testing.expect(t, strings.contains(ansi_p, "draft.md"))
}
