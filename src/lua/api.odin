package lua

import c "core:c/libc"
import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import model "../model"
import tui "../tui"
import clua "vendor:lua/5.4"

get_trek :: proc(L: ^clua.State) -> bool {
	clua.getglobal(L, "require")
	clua.pushstring(L, "trek")
	if clua.pcall(L, 1, 1, 0) != 0 do return false
	return clua.istable(L, -1)
}

table_string :: proc(L: ^clua.State, table: c.int, field: cstring, allocator := context.allocator) -> string {
	clua.getfield(L, table, field)
	defer clua.pop(L, 1)
	return lua_string(L, -1, allocator)
}

table_bool :: proc(L: ^clua.State, table: c.int, field: cstring, fallback: bool) -> bool {
	clua.getfield(L, table, field)
	defer clua.pop(L, 1)
	if !clua.isboolean(L, -1) do return fallback
	return bool(clua.toboolean(L, -1))
}

engine_read_settings :: proc(engine: ^Engine, trek_index: c.int) {
	delete(engine.settings.start_tab)
	engine.settings.hidden = table_bool(engine.state, trek_index, "hidden", false)
	engine.settings.start_tab = table_string(engine.state, trek_index, "start_tab", engine.allocator)
	engine.settings.width = table_extent(engine.state, trek_index, "width")
	engine.settings.height = table_extent(engine.state, trek_index, "height")
	delete(engine.settings.align)
	engine.settings.align = table_string(engine.state, trek_index, "align", engine.allocator)
	engine.settings.border = table_bool(engine.state, trek_index, "border", true)
	engine.settings.preview_shrink = table_int(engine.state, trek_index, "preview_shrink", 0)
	icon_scale := table_int(engine.state, trek_index, "icon_scale", 0)
	if icon_scale <= 0 {
		icon_scale = table_int(engine.state, trek_index, "sidebar_icon_scale", 1)
	}
	engine.settings.icon_scale = clamp(icon_scale, 1, 7)

	mark_col := table_int(engine.state, trek_index, "mark_color", -1)
	if mark_col < 0 {
		mark_col = table_int(engine.state, trek_index, "select_color", -1)
	}
	if mark_col >= 0 {
		engine.settings.mark_color_set = true
		engine.settings.mark_color = clamp(mark_col, 0, 255)
	} else {
		engine.settings.mark_color_set = false
		engine.settings.mark_color = 237
	}

	clua.getfield(engine.state, trek_index, "sparks")
	if clua.isboolean(engine.state, -1) {
		engine.settings.sparks_set = true
		engine.settings.sparks = bool(clua.toboolean(engine.state, -1))
	} else {
		engine.settings.sparks_set = false
		engine.settings.sparks = false
	}
	clua.pop(engine.state, 1)

	delete(engine.settings.decor.exec)
	delete(engine.settings.decor.header)
	delete(engine.settings.decor.footer)
	delete(engine.settings.decor.dialog)
	delete(engine.settings.decor.empty)
	delete(engine.settings.decor.sidebar)
	engine.settings.decor = {}
	clua.getfield(engine.state, trek_index, "decor")
	if clua.istable(engine.state, -1) {
		decor_idx := clua.absindex(engine.state, -1)
		engine.settings.decor.exec = table_string(engine.state, decor_idx, "exec", engine.allocator)
		engine.settings.decor.header = table_string(engine.state, decor_idx, "header", engine.allocator)
		engine.settings.decor.footer = table_string(engine.state, decor_idx, "footer", engine.allocator)
		engine.settings.decor.dialog = table_string(engine.state, decor_idx, "dialog", engine.allocator)
		engine.settings.decor.empty = table_string(engine.state, decor_idx, "empty", engine.allocator)
		engine.settings.decor.sidebar = table_string(engine.state, decor_idx, "sidebar", engine.allocator)
		engine.settings.decor.refresh_ms = max(table_int(engine.state, decor_idx, "refresh_ms", 0), 0)
	}
	clua.pop(engine.state, 1)
}

// A size the config gave as a number is cells; as a string it may carry a `%`. Both
// forms are read here so `trek.width = "50%"` and `trek.width = 60` mean what they
// look like, and a string that is neither is ignored rather than silently taken as
// zero -- which would read as "fill the terminal", the opposite of what was asked.
table_extent :: proc(L: ^clua.State, table: c.int, field: cstring) -> tui.Extent {
	clua.getfield(L, table, field)
	defer clua.pop(L, 1)
	if clua.type(L, -1) == .STRING {
		text := lua_string(L, -1, context.temp_allocator)
		if extent, ok := tui.extent_parse(text); ok do return extent
		return {}
	}
	if clua.isnumber(L, -1) do return tui.Extent{value = int(clua.tointeger(L, -1))}
	return {}
}

engine_read_tabs :: proc(engine: ^Engine, trek_index: c.int) {
	for &tab in engine.tabs do tab_def_destroy(&tab)
	clear(&engine.tabs)
	L := engine.state
	clua.getfield(L, trek_index, "_tab_order")
	if !clua.istable(L, -1) {
		clua.pop(L, 1)
		return
	}
	order_index := clua.absindex(L, -1)
	clua.getfield(L, trek_index, "_tabs")
	if !clua.istable(L, -1) {
		clua.pop(L, 2)
		return
	}
	tabs_index := clua.absindex(L, -1)
	count := int(clua.rawlen(L, order_index))
	for index in 1 ..= count {
		clua.rawgeti(L, order_index, clua.Integer(index))
		name := lua_string(L, -1, engine.allocator)
		clua.pop(L, 1)
		if name == "" do continue
		push_string(L, name)
		clua.gettable(L, tabs_index)
		if !clua.istable(L, -1) {
			clua.pop(L, 1)
			delete(name)
			continue
		}
		spec_index := clua.absindex(L, -1)
		title := table_string(L, spec_index, "title", engine.allocator)
		icon := table_string(L, spec_index, "icon", engine.allocator)
		if title == "" do title = strings.clone(name, engine.allocator)
		if icon == "" do icon = strings.clone("•", engine.allocator)
		append(&engine.tabs, Tab_Def{name = name, title = title, icon = icon})
		clua.pop(L, 1)
	}
	clua.pop(L, 2)
}

engine_read_api :: proc(engine: ^Engine) -> bool {
	L := engine.state
	if !get_trek(L) {
		stack_error(engine, "trek Lua API")
		return false
	}
	trek_index := clua.absindex(L, -1)
	engine_read_settings(engine, trek_index)
	engine_read_tabs(engine, trek_index)
	clua.pop(L, 1)
	return true
}

engine_apply_defaults :: proc(engine: ^Engine, hidden: bool, start_tab: string) -> bool {
	L := engine.state
	if !get_trek(L) do return false
	clua.pushboolean(L, b32(hidden))
	clua.setfield(L, -2, "hidden")
	push_string(L, start_tab)
	clua.setfield(L, -2, "start_tab")
	clua.pop(L, 1)
	return true
}

push_context :: proc(engine: ^Engine, tab_name, row_path: string, is_dir: bool) {
	L := engine.state
	clua.createtable(L, 0, 10)
	push_string(L, engine.root)
	clua.setfield(L, -2, "root")
	push_string(L, tab_name)
	clua.setfield(L, -2, "tab")
	clua.createtable(L, 0, 2)
	push_string(L, row_path)
	clua.setfield(L, -2, "path")
	clua.pushboolean(L, b32(is_dir))
	clua.setfield(L, -2, "is_dir")
	clua.setfield(L, -2, "row")
	clua.getglobal(L, "__trek_host")
	fields := [?]cstring{"exec", "goto_tab", "reveal", "stage", "suspend"}
	for field in fields {
		clua.getfield(L, -1, field)
		clua.setfield(L, -3, field)
	}
	clua.pop(L, 1)
}

call_error :: proc(engine: ^Engine, prefix: string) -> string {
	message := lua_string(engine.state, -1, engine.allocator)
	clua.pop(engine.state, 1)
	defer delete(message)
	if message == "" do return strings.clone(prefix, engine.allocator)
	return fmt.aprintf("%s: %s", prefix, message, allocator = engine.allocator)
}

push_tab_spec :: proc(engine: ^Engine, name: string) -> bool {
	L := engine.state
	if !get_trek(L) do return false
	clua.getfield(L, -1, "_tabs")
	if !clua.istable(L, -1) do return false
	push_string(L, name)
	clua.gettable(L, -2)
	return clua.istable(L, -1)
}

engine_tab_rows :: proc(engine: ^Engine, name: string, allocator := context.allocator) -> ([dynamic]tui.Node, string) {
	nodes := make([dynamic]tui.Node, allocator)
	L := engine.state
	base := clua.gettop(L)
	defer clua.settop(L, base)
	if !push_tab_spec(engine, name) do return nodes, strings.clone("Lua tab is not registered", allocator)
	clua.getfield(L, -1, "rows")
	if !clua.isfunction(L, -1) do return nodes, strings.clone("Lua tab rows must be a function", allocator)
	push_context(engine, name, "", false)
	if clua.pcall(L, 1, 1, 0) != 0 do return nodes, call_error(engine, "Lua rows")
	if !clua.istable(L, -1) do return nodes, strings.clone("Lua rows must return a list", allocator)
	rows_table := clua.absindex(L, -1)
	for index in 1 ..= int(clua.rawlen(L, rows_table)) {
		clua.rawgeti(L, rows_table, clua.Integer(index))
		node, ok := lua_to_node(L, -1, allocator)
		clua.pop(L, 1)
		if ok do append(&nodes, node)
	}
	return nodes, ""
}

engine_tab_select :: proc(engine: ^Engine, name, row_path: string, is_dir: bool) -> string {
	L := engine.state
	base := clua.gettop(L)
	defer clua.settop(L, base)
	if !push_tab_spec(engine, name) do return ""
	clua.getfield(L, -1, "on_select")
	if !clua.isfunction(L, -1) do return ""
	push_context(engine, name, row_path, is_dir)
	clua.getfield(L, -1, "row")
	if clua.pcall(L, 2, 0, 0) != 0 do return call_error(engine, "Lua on_select")
	return ""
}

key_text :: proc(key: tui.Key, allocator := context.allocator) -> string {
	value := ""
	owned := ""
	if key.code == .Rune {
		encoded, count := utf8.encode_rune(key.rune)
		owned = strings.clone(string(encoded[:count]), allocator)
		value = owned
	} else {
		switch key.code {
		case .Escape: value = "escape"
		case .Enter: value = "enter"
		case .Tab: value = "tab"
		case .Backspace: value = "backspace"
		case .Up: value = "up"
		case .Down: value = "down"
		case .Left: value = "left"
		case .Right: value = "right"
		case .Home: value = "home"
		case .End: value = "end"
		case .Page_Up: value = "pageup"
		case .Page_Down: value = "pagedown"
		case .Delete: value = "delete"
		case .Insert: value = "insert"
		case .F1: value = "f1"
		case .F2: value = "f2"
		case .F3: value = "f3"
		case .F4: value = "f4"
		case .None, .Rune: return ""
		}
	}
	if key.modifiers == {} {
		if owned != "" do return owned
		return strings.clone(value, allocator)
	}
	prefix := ""
	control := .Control in key.modifiers
	alt := .Alt in key.modifiers
	shift := .Shift in key.modifiers
	if control && alt && shift {
		prefix = "ctrl+alt+shift+"
	} else if control && alt {
		prefix = "ctrl+alt+"
	} else if control && shift {
		prefix = "ctrl+shift+"
	} else if alt && shift {
		prefix = "alt+shift+"
	} else if control {
		prefix = "ctrl+"
	} else if alt {
		prefix = "alt+"
	} else if shift {
		prefix = "shift+"
	}
	result := fmt.aprintf("%s%s", prefix, value, allocator = allocator)
	delete(owned, allocator)
	return result
}

push_key_handler :: proc(engine: ^Engine, tab_name, key: string) -> bool {
	L := engine.state
	if !get_trek(L) do return false
	clua.getfield(L, -1, "keys")
	if !clua.istable(L, -1) do return false
	clua.getfield(L, -1, strings.clone_to_cstring(tab_name, context.temp_allocator))
	if clua.istable(L, -1) {
		push_string(L, key)
		clua.gettable(L, -2)
		if clua.isfunction(L, -1) do return true
		clua.pop(L, 1)
	}
	clua.pop(L, 1)
	push_string(L, key)
	clua.gettable(L, -2)
	return clua.isfunction(L, -1)
}

engine_handle_key :: proc(engine: ^Engine, tab_name: string, key: tui.Key, row_path := "", is_dir := false) -> (bool, string) {
	text := key_text(key, context.temp_allocator)
	if text == "" do return false, ""
	L := engine.state
	base := clua.gettop(L)
	defer clua.settop(L, base)
	if !push_key_handler(engine, tab_name, text) do return false, ""
	push_context(engine, tab_name, row_path, is_dir)
	if clua.pcall(L, 1, 0, 0) != 0 do return true, call_error(engine, "Lua key handler")
	return true, ""
}

engine_emit :: proc(engine: ^Engine, event, value: string) -> string {
	L := engine.state
	base := clua.gettop(L)
	defer clua.settop(L, base)
	if !get_trek(L) do return ""
	clua.getfield(L, -1, "_handlers")
	clua.getfield(L, -1, strings.clone_to_cstring(event, context.temp_allocator))
	if !clua.istable(L, -1) do return ""
	first_error := ""
	count := int(clua.rawlen(L, -1))
	for index in 1 ..= count {
		clua.rawgeti(L, -1, clua.Integer(index))
		if !clua.isfunction(L, -1) {
			clua.pop(L, 1)
			continue
		}
		push_string(L, value)
		if clua.pcall(L, 1, 0, 0) != 0 {
			message := call_error(engine, "Lua event handler")
			if first_error == "" {
				first_error = message
			} else {
				delete(message)
			}
		}
	}
	return first_error
}

engine_menu_entries :: proc(
	engine: ^Engine,
	tab_name, row_path: string,
	is_dir: bool,
	allocator := context.allocator,
) -> ([dynamic]model.Menu_Entry, string) {
	entries := make([dynamic]model.Menu_Entry, allocator)
	L := engine.state
	base := clua.gettop(L)
	defer clua.settop(L, base)
	if !get_trek(L) do return entries, ""
	clua.getfield(L, -1, "menu")
	clua.getfield(L, -1, strings.clone_to_cstring(tab_name, context.temp_allocator))
	if !clua.istable(L, -1) do return entries, ""
	menu_table := clua.absindex(L, -1)
	first_error := ""
	clua.pushnil(L)
	for clua.next(L, menu_table) != 0 {
		id := lua_string(L, -2, allocator)
		if id == "" || !clua.istable(L, -1) {
			delete(id)
			clua.pop(L, 1)
			continue
		}
		spec := clua.absindex(L, -1)
		visible := true
		clua.getfield(L, spec, "when")
		if clua.isfunction(L, -1) {
			push_context(engine, tab_name, row_path, is_dir)
			if clua.pcall(L, 1, 1, 0) != 0 {
				message := call_error(engine, "Lua menu when")
				if first_error == "" {
					first_error = message
				} else {
					delete(message)
				}
				visible = false
			} else {
				visible = bool(clua.toboolean(L, -1))
				clua.pop(L, 1)
			}
		} else {
			clua.pop(L, 1)
		}
		if visible {
			label := table_string(L, spec, "label", allocator)
			if label == "" {
				delete(label)
				label = strings.clone(id, allocator)
			}
			append(&entries, model.Menu_Entry{
				id = id,
				label = label,
				action = .Lua,
				danger = table_bool(L, spec, "danger", false),
			})
		} else {
			delete(id)
		}
		clua.pop(L, 1)
	}
	return entries, first_error
}

engine_run_menu :: proc(engine: ^Engine, tab_name, id, row_path: string, is_dir: bool) -> string {
	L := engine.state
	base := clua.gettop(L)
	defer clua.settop(L, base)
	if !get_trek(L) do return ""
	clua.getfield(L, -1, "menu")
	clua.getfield(L, -1, strings.clone_to_cstring(tab_name, context.temp_allocator))
	if !clua.istable(L, -1) do return ""
	clua.getfield(L, -1, strings.clone_to_cstring(id, context.temp_allocator))
	if !clua.istable(L, -1) do return ""
	clua.getfield(L, -1, "run")
	if !clua.isfunction(L, -1) do return strings.clone("Lua menu run must be a function", engine.allocator)
	push_context(engine, tab_name, row_path, is_dir)
	if clua.pcall(L, 1, 0, 0) != 0 do return call_error(engine, "Lua menu run")
	return ""
}

// Whether a Lua tab wants to be in the activity bar. A tab with no `when` is always
// shown; `when` is called on root changes, never per frame, so it may do real work.
// A raise is reported and treated as "show it", because hiding a tab because its
// predicate is broken removes the only place the error could be read.
engine_tab_visible :: proc(engine: ^Engine, name: string) -> (bool, string) {
	L := engine.state
	base := clua.gettop(L)
	defer clua.settop(L, base)
	if !push_tab_spec(engine, name) do return true, ""
	clua.getfield(L, -1, "when")
	if clua.isnil(L, -1) do return true, ""
	if !clua.isfunction(L, -1) do return true, strings.clone("Lua tab `when` must be a function", engine.allocator)
	push_context(engine, name, "", false)
	if clua.pcall(L, 1, 1, 0) != 0 do return true, call_error(engine, "Lua when")
	return bool(clua.toboolean(L, -1)), ""
}
