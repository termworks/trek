package lua

import "base:runtime"
import c "core:c/libc"
import "core:strings"
import preview "../preview"
import clua "vendor:lua/5.4"

// Push `trek.preview` onto the Lua stack if it is a table.
push_preview_table :: proc(L: ^clua.State) -> bool {
	if !get_trek(L) do return false
	clua.getfield(L, -1, "preview")
	clua.remove(L, -2)
	if !clua.istable(L, -1) {
		clua.pop(L, 1)
		return false
	}
	return true
}

preview_field_is_fn :: proc(L: ^clua.State, table_idx: c.int, name: cstring) -> bool {
	clua.getfield(L, table_idx, name)
	is_fn := clua.isfunction(L, -1)
	clua.pop(L, 1)
	return is_fn
}

// Read an integer field from a Lua table, accepting both integers and floats.
lua_table_num :: proc(L: ^clua.State, table_idx: c.int, name: cstring) -> int {
	clua.getfield(L, table_idx, name)
	defer clua.pop(L, 1)
	if !clua.isnumber(L, -1) do return 0
	return int(clua.tonumber(L, -1))
}

push_rect_table :: proc(L: ^clua.State, rect: preview.Rect) {
	clua.createtable(L, 0, 5)
	clua.pushinteger(L, clua.Integer(rect.x))
	clua.setfield(L, -2, "x")
	clua.pushinteger(L, clua.Integer(rect.y))
	clua.setfield(L, -2, "y")
	clua.pushinteger(L, clua.Integer(rect.width))
	clua.setfield(L, -2, "width")
	clua.pushinteger(L, clua.Integer(rect.height))
	clua.setfield(L, -2, "height")
	if rect.id != "" {
		push_string(L, rect.id)
		clua.setfield(L, -2, "id")
	}
}

lua_preview_geometry :: proc(ud: rawptr, allocator: runtime.Allocator) -> (preview.Rect, string) {
	engine := cast(^Engine)ud
	L := engine.state
	base := clua.gettop(L)
	defer clua.settop(L, base)

	if !push_preview_table(L) do return {}, ""
	clua.getfield(L, -1, "geometry")
	if !clua.isfunction(L, -1) do return {}, ""
	if clua.pcall(L, 0, 2, 0) != 0 {
		msg := lua_string(L, -1, allocator)
		return {}, msg
	}
	if !clua.istable(L, -2) {
		err_msg := lua_string(L, -1, allocator)
		return {}, err_msg
	}
	rect_idx := clua.absindex(L, -2)
	id := table_string(L, rect_idx, "id", allocator)
	return preview.Rect {
		x      = lua_table_num(L, rect_idx, "x"),
		y      = lua_table_num(L, rect_idx, "y"),
		width  = lua_table_num(L, rect_idx, "width"),
		height = lua_table_num(L, rect_idx, "height"),
		id     = id,
		known  = true,
	}, ""
}

lua_preview_open :: proc(ud: rawptr, req: preview.Open_Request) -> (bool, string) {
	engine := cast(^Engine)ud
	L := engine.state
	base := clua.gettop(L)
	defer clua.settop(L, base)

	if engine.preview_handle_ref != clua.REFNIL {
		clua.L_unref(L, clua.REGISTRYINDEX, engine.preview_handle_ref)
		engine.preview_handle_ref = clua.REFNIL
	}

	if !push_preview_table(L) do return false, ""
	clua.getfield(L, -1, "open")
	if !clua.isfunction(L, -1) do return false, ""

	clua.createtable(L, 0, 7)
	push_string(L, req.command)
	clua.setfield(L, -2, "command")
	push_string(L, req.fifo)
	clua.setfield(L, -2, "fifo")
	push_string(L, req.script)
	clua.setfield(L, -2, "script")
	push_string(L, req.title)
	clua.setfield(L, -2, "title")
	clua.pushinteger(L, clua.Integer(req.shrink))
	clua.setfield(L, -2, "shrink")
	clua.pushinteger(L, clua.Integer(req.width))
	clua.setfield(L, -2, "width")
	if req.has_rect {
		push_rect_table(L, req.rect)
		clua.setfield(L, -2, "rect")
	}

	if clua.pcall(L, 1, 2, 0) != 0 {
		msg := lua_string(L, -1, engine.allocator)
		return false, msg
	}
	if !bool(clua.toboolean(L, -2)) {
		err_msg := lua_string(L, -1, engine.allocator)
		return false, err_msg
	}
	clua.pushvalue(L, -2)
	engine.preview_handle_ref = clua.L_ref(L, clua.REGISTRYINDEX)
	return true, ""
}

lua_preview_move :: proc(ud: rawptr, rect: preview.Rect) {
	engine := cast(^Engine)ud
	L := engine.state
	base := clua.gettop(L)
	defer clua.settop(L, base)

	if !push_preview_table(L) do return
	clua.getfield(L, -1, "move")
	if !clua.isfunction(L, -1) do return
	push_rect_table(L, rect)
	_ = clua.pcall(L, 1, 0, 0)
}

lua_preview_focus :: proc(ud: rawptr) {
	engine := cast(^Engine)ud
	L := engine.state
	base := clua.gettop(L)
	defer clua.settop(L, base)

	if !push_preview_table(L) do return
	clua.getfield(L, -1, "focus")
	if !clua.isfunction(L, -1) do return
	_ = clua.pcall(L, 0, 0, 0)
}

lua_preview_focused :: proc(ud: rawptr) -> bool {
	engine := cast(^Engine)ud
	L := engine.state
	base := clua.gettop(L)
	defer clua.settop(L, base)

	if !push_preview_table(L) do return true
	clua.getfield(L, -1, "focused")
	if !clua.isfunction(L, -1) do return true
	if clua.pcall(L, 0, 1, 0) != 0 do return true
	if clua.isnil(L, -1) do return true
	return bool(clua.toboolean(L, -1))
}

lua_preview_close :: proc(ud: rawptr) {
	engine := cast(^Engine)ud
	L := engine.state
	base := clua.gettop(L)
	defer clua.settop(L, base)

	ref := engine.preview_handle_ref
	engine.preview_handle_ref = clua.REFNIL
	defer if ref != clua.REFNIL {
		clua.L_unref(L, clua.REGISTRYINDEX, ref)
	}

	if !push_preview_table(L) do return
	clua.getfield(L, -1, "close")
	if !clua.isfunction(L, -1) do return
	if ref != clua.REFNIL {
		clua.rawgeti(L, clua.REGISTRYINDEX, clua.Integer(ref))
	} else {
		clua.pushnil(L)
	}
	_ = clua.pcall(L, 1, 0, 0)
}

// Build a preview backend from `trek.preview` when configured and available.
engine_preview_backend :: proc(engine: ^Engine) -> (preview.Backend, bool) {
	if engine == nil || engine.state == nil do return {}, false
	L := engine.state
	base := clua.gettop(L)
	defer clua.settop(L, base)

	if !push_preview_table(L) do return {}, false
	tbl := clua.absindex(L, -1)

	clua.getfield(L, tbl, "available")
	if clua.isfunction(L, -1) {
		if clua.pcall(L, 0, 1, 0) != 0 || !bool(clua.toboolean(L, -1)) {
			return {}, false
		}
		clua.pop(L, 1)
	} else {
		clua.pop(L, 1)
	}

	if !preview_field_is_fn(L, tbl, "open") do return {}, false

	return preview.Backend {
		userdata     = rawptr(engine),
		has_geometry = preview_field_is_fn(L, tbl, "geometry"),
		has_move     = preview_field_is_fn(L, tbl, "move"),
		has_focus    = preview_field_is_fn(L, tbl, "focus"),
		has_focused  = preview_field_is_fn(L, tbl, "focused"),
		has_close    = preview_field_is_fn(L, tbl, "close"),
		geometry     = lua_preview_geometry,
		open         = lua_preview_open,
		move         = lua_preview_move,
		focus        = lua_preview_focus,
		focused      = lua_preview_focused,
		close        = lua_preview_close,
	}, true
}
