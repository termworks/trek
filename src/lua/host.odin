package lua

import "base:runtime"
import c "core:c/libc"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"
import gitcore "../git"
import tui "../tui"
import clua "vendor:lua/5.4"

EXEC_OUTPUT_CAP :: 1024 * 1024
EXEC_WORKER_CAP :: 4
EXEC_TIMEOUT :: 5 * time.Second

Exec_Entry :: struct {
	engine:    ^Engine,
	key:       string,
	argv:      [dynamic]string,
	stdout:    []byte,
	stderr:    []byte,
	exit_code: int,
	success:   bool,
	timed_out: bool,
	thread:    ^thread.Thread,
	allocator: runtime.Allocator,
	result_allocator: runtime.Allocator,
}

exec_entry_destroy :: proc(entry: ^Exec_Entry) {
	if entry == nil do return
	if entry.thread != nil {
		thread.join(entry.thread)
		thread.destroy(entry.thread)
	}
	delete(entry.key, entry.allocator)
	for arg in entry.argv do delete(arg, entry.allocator)
	delete(entry.argv)
	delete(entry.stdout, entry.result_allocator)
	delete(entry.stderr, entry.result_allocator)
	allocator := entry.allocator
	free(entry, allocator)
}

read_capped :: proc(path: string, allocator: runtime.Allocator) -> []byte {
	file, err := os.open(path, {.Read})
	if err != nil do return nil
	defer os.close(file)
	buffer := make([]byte, EXEC_OUTPUT_CAP, allocator)
	count, _ := os.read_at(file, buffer, 0)
	if count <= 0 {
		delete(buffer)
		return nil
	}
	return buffer[:count]
}

exec_worker :: proc(worker: ^thread.Thread) {
	entry := cast(^Exec_Entry)worker.data
	defer sync.atomic_add(&entry.engine.exec_generation, 1)
	temp, temp_error := os.make_directory_temp("", "trek-exec-*", context.allocator)
	if temp_error != nil {
		entry.stderr = transmute([]byte)strings.clone("could not create command output directory", entry.result_allocator)
		return
	}
	defer { _ = os.remove_all(temp); delete(temp) }
	stdout_path, _ := filepath.join([]string{temp, "stdout"}, context.allocator)
	stderr_path, _ := filepath.join([]string{temp, "stderr"}, context.allocator)
	defer delete(stdout_path)
	defer delete(stderr_path)
	stdout_file, stdout_error := os.open(stdout_path, {.Write, .Create, .Trunc, .Inheritable})
	if stdout_error != nil {
		entry.stderr = transmute([]byte)strings.clone("could not capture command output", entry.result_allocator)
		return
	}
	stderr_file, stderr_error := os.open(stderr_path, {.Write, .Create, .Trunc, .Inheritable})
	if stderr_error != nil {
		os.close(stdout_file)
		entry.stderr = transmute([]byte)strings.clone("could not capture command errors", entry.result_allocator)
		return
	}
	sync.mutex_lock(&entry.engine.process_mutex)
	process, start_error := os.process_start(os.Process_Desc{
		working_dir = entry.engine.root,
		command = entry.argv[:],
		stdout = stdout_file,
		stderr = stderr_file,
	})
	sync.mutex_unlock(&entry.engine.process_mutex)
	if start_error != nil {
		os.close(stdout_file)
		os.close(stderr_file)
		entry.stderr = transmute([]byte)strings.clone("could not start command", entry.result_allocator)
		return
	}
	state, wait_error := os.process_wait(process, EXEC_TIMEOUT)
	if wait_error != nil && !state.exited {
		entry.timed_out = true
		_ = os.process_kill(process)
		state, _ = os.process_wait(process)
	}
	os.close(stdout_file)
	os.close(stderr_file)
	entry.stdout = read_capped(stdout_path, entry.result_allocator)
	entry.stderr = read_capped(stderr_path, entry.result_allocator)
	entry.exit_code = state.exit_code
	entry.success = state.exited && state.success && state.exit_code == 0 && !entry.timed_out
}

engine_from_state :: proc(L: ^clua.State) -> ^Engine {
	clua.getfield(L, clua.REGISTRYINDEX, "__trek_engine")
	engine := cast(^Engine)clua.touserdata(L, -1)
	clua.pop(L, 1)
	return engine
}

host_argument :: proc(L: ^clua.State, index: c.int) -> string {
	if clua.type(L, index) != .STRING do return ""
	value := clua.tostring(L, index)
	if value == nil do return ""
	return string(value)
}

path_inside :: proc(path, root: string) -> bool {
	if path == root do return true
	if !strings.has_prefix(path, root) do return false
	return len(path) > len(root) && os.is_path_separator(path[len(root)])
}

trusted_path :: proc(engine: ^Engine, path: string) -> (string, bool) {
	abs, err := filepath.abs(path, context.temp_allocator)
	if err != nil do return "", false
	config_root := filepath.dir(engine.config_path, context.temp_allocator)
	if path_inside(abs, engine.root) || path_inside(abs, config_root) || path_inside(abs, engine.state_path) {
		return abs, true
	}
	return "", false
}

host_env :: proc "c" (L: ^clua.State) -> c.int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	name := host_argument(L, 1)
	if name == "" {
		clua.pushnil(L)
		return 1
	}
	value := os.get_env(name, context.temp_allocator)
	if value == "" {
		clua.pushnil(L)
	} else {
		push_string(L, value)
	}
	return 1
}

host_read :: proc "c" (L: ^clua.State) -> c.int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	engine := engine_from_state(L)
	path, trusted := trusted_path(engine, host_argument(L, 1))
	if !trusted {
		clua.pushnil(L)
		return 1
	}
	contents, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil || len(contents) > 1024 * 1024 {
		clua.pushnil(L)
		return 1
	}
	push_string(L, string(contents))
	return 1
}

host_scandir :: proc "c" (L: ^clua.State) -> c.int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	engine := engine_from_state(L)
	path, trusted := trusted_path(engine, host_argument(L, 1))
	if !trusted {
		clua.pushnil(L)
		return 1
	}
	entries, err := os.read_all_directory_by_path(path, context.temp_allocator)
	if err != nil {
		clua.pushnil(L)
		return 1
	}
	clua.createtable(L, c.int(min(len(entries), 4096)), 0)
	for entry, index in entries[:min(len(entries), 4096)] {
		clua.createtable(L, 0, 2)
		push_string(L, entry.name)
		clua.setfield(L, -2, "name")
		clua.pushboolean(L, b32(entry.type == .Directory))
		clua.setfield(L, -2, "is_dir")
		clua.rawseti(L, -2, clua.Integer(index + 1))
	}
	return 1
}

host_cell_width :: proc "c" (L: ^clua.State) -> c.int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	clua.pushinteger(L, clua.Integer(tui.text_width(host_argument(L, 1))))
	return 1
}

host_state_dir :: proc "c" (L: ^clua.State) -> c.int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	engine := engine_from_state(L)
	push_string(L, engine.state_path)
	return 1
}

host_goto_tab :: proc "c" (L: ^clua.State) -> c.int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	engine := engine_from_state(L)
	delete(engine.pending_tab, engine.allocator)
	engine.pending_tab = strings.clone(host_argument(L, 1), engine.allocator)
	return 0
}

host_reveal :: proc "c" (L: ^clua.State) -> c.int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	engine := engine_from_state(L)
	delete(engine.pending_reveal, engine.allocator)
	engine.pending_reveal = strings.clone(host_argument(L, 1), engine.allocator)
	return 0
}

host_stage :: proc "c" (L: ^clua.State) -> c.int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	path := host_argument(L, 1)
	repo, message, ok := gitcore.owner_of(path)
	delete(message)
	if !ok {
		clua.pushboolean(L, false)
		return 1
	}
	defer gitcore.repo_destroy(&repo)
	result, stage_message, staged := gitcore.stage_under(&repo, path)
	delete(stage_message)
	engine := engine_from_state(L)
	if staged && result.count > 0 do engine.pending_refresh = true
	clua.pushboolean(L, b32(staged && result.count > 0))
	return 1
}

host_argv :: proc(L: ^clua.State, index: c.int, allocator: runtime.Allocator) -> ([dynamic]string, bool) {
	argv := make([dynamic]string, allocator)
	if !clua.istable(L, index) do return argv, false
	table := clua.absindex(L, index)
	count := min(int(clua.rawlen(L, table)), 64)
	if count == 0 do return argv, false
	for arg_index in 1 ..= count {
		clua.rawgeti(L, table, clua.Integer(arg_index))
		arg := lua_string(L, -1, allocator)
		clua.pop(L, 1)
		if arg == "" {
			delete(arg, allocator)
			for old in argv do delete(old, allocator)
			clear(&argv)
			return argv, false
		}
		append(&argv, arg)
	}
	return argv, true
}

argv_key :: proc(argv: []string, allocator: runtime.Allocator) -> string {
	builder := strings.builder_make(allocator)
	defer strings.builder_destroy(&builder)
	for arg in argv {
		fmt.sbprintf(&builder, "%d:", len(arg))
		strings.write_string(&builder, arg)
	}
	return strings.clone(strings.to_string(builder), allocator)
}

push_exec_result :: proc(L: ^clua.State, entry: ^Exec_Entry) {
	clua.createtable(L, 0, 5)
	push_string(L, string(entry.stdout))
	clua.setfield(L, -2, "stdout")
	push_string(L, string(entry.stderr))
	clua.setfield(L, -2, "stderr")
	clua.pushinteger(L, clua.Integer(entry.exit_code))
	clua.setfield(L, -2, "code")
	clua.pushboolean(L, b32(entry.success))
	clua.setfield(L, -2, "success")
	clua.pushboolean(L, b32(entry.timed_out))
	clua.setfield(L, -2, "timed_out")
}

host_exec :: proc "c" (L: ^clua.State) -> c.int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	engine := engine_from_state(L)
	argv, valid := host_argv(L, 1, engine.allocator)
	if !valid {
		delete(argv)
		clua.pushnil(L)
		return 1
	}
	key := argv_key(argv[:], engine.allocator)
	for entry in engine.execs {
		if entry.key != key do continue
		for arg in argv do delete(arg, engine.allocator)
		delete(argv)
		delete(key, engine.allocator)
		if !thread.is_done(entry.thread) {
			clua.pushnil(L)
		} else {
			push_exec_result(L, entry)
		}
		return 1
	}
	active := 0
	for entry in engine.execs {
		if !thread.is_done(entry.thread) do active += 1
	}
	if active >= EXEC_WORKER_CAP {
		for arg in argv do delete(arg, engine.allocator)
		delete(argv)
		delete(key, engine.allocator)
		clua.pushnil(L)
		return 1
	}
	entry := new(Exec_Entry, engine.allocator)
	entry.engine = engine
	entry.key = key
	entry.argv = argv
	entry.allocator = engine.allocator
	entry.result_allocator = runtime.heap_allocator()
	entry.thread = thread.create(exec_worker)
	entry.thread.data = rawptr(entry)
	append(&engine.execs, entry)
	thread.start(entry.thread)
	clua.pushnil(L)
	return 1
}

host_suspend :: proc "c" (L: ^clua.State) -> c.int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	engine := engine_from_state(L)
	argv, valid := host_argv(L, 1, engine.allocator)
	if !valid {
		delete(argv)
		clua.pushboolean(L, false)
		return 1
	}
	for arg in engine.pending_suspend do delete(arg, engine.allocator)
	delete(engine.pending_suspend)
	engine.pending_suspend = argv
	clua.pushboolean(L, true)
	return 1
}

host_set_function :: proc(L: ^clua.State, name: cstring, function: clua.CFunction) {
	clua.pushcfunction(L, function)
	clua.setfield(L, -2, name)
}

host_argv_any :: proc(L: ^clua.State, index: c.int, allocator: runtime.Allocator) -> ([dynamic]string, bool) {
	argv := make([dynamic]string, allocator)
	if !clua.istable(L, index) do return argv, false
	table := clua.absindex(L, index)
	count := min(int(clua.rawlen(L, table)), 64)
	if count == 0 do return argv, false
	for arg_index in 1 ..= count {
		clua.rawgeti(L, table, clua.Integer(arg_index))
		if clua.type(L, -1) != .STRING {
			clua.pop(L, 1)
			for old in argv do delete(old, allocator)
			clear(&argv)
			return argv, false
		}
		arg := lua_string(L, -1, allocator)
		clua.pop(L, 1)
		append(&argv, arg)
	}
	return argv, true
}

// Merge an optional Lua env override table over the current process environment.
host_merge_env :: proc(L: ^clua.State, opts_index: c.int, allocator: runtime.Allocator) -> []string {
	if !clua.istable(L, opts_index) do return nil
	clua.getfield(L, opts_index, "env")
	defer clua.pop(L, 1)
	if !clua.istable(L, -1) do return nil

	overrides := make(map[string]struct{ val: string, unset: bool }, 8, allocator)
	env_table := clua.absindex(L, -1)
	clua.pushnil(L)
	for clua.next(L, env_table) != 0 {
		if clua.type(L, -2) == .STRING {
			k := lua_string(L, -2, allocator)
			if clua.type(L, -1) == .STRING {
				overrides[k] = {val = lua_string(L, -1, allocator), unset = false}
			} else if clua.type(L, -1) == .BOOLEAN && !bool(clua.toboolean(L, -1)) {
				overrides[k] = {unset = true}
			}
		}
		clua.pop(L, 1)
	}
	if len(overrides) == 0 do return nil

	current, err := os.environ(allocator)
	if err != nil do return nil
	out := make([dynamic]string, 0, len(current) + len(overrides), allocator)
	for entry in current {
		eq := strings.index_byte(entry, '=')
		if eq > 0 {
			if _, replaced := overrides[entry[:eq]]; replaced do continue
		}
		append(&out, entry)
	}
	for k, ov in overrides {
		if ov.unset do continue
		append(&out, fmt.aprintf("%s=%s", k, ov.val, allocator = allocator))
	}
	return out[:]
}

// Run a short synchronous command and return { ok, code, stdout, stderr, timed_out }.
host_sys_run :: proc "c" (L: ^clua.State) -> c.int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	engine := engine_from_state(L)
	argv, valid := host_argv_any(L, 1, context.temp_allocator)
	if !valid {
		clua.createtable(L, 0, 5)
		clua.pushboolean(L, false)
		clua.setfield(L, -2, "ok")
		clua.pushinteger(L, -1)
		clua.setfield(L, -2, "code")
		clua.pushstring(L, "")
		clua.setfield(L, -2, "stdout")
		clua.pushstring(L, "invalid argv")
		clua.setfield(L, -2, "stderr")
		clua.pushboolean(L, false)
		clua.setfield(L, -2, "timed_out")
		return 1
	}

	timeout_ms := 2000
	if clua.istable(L, 2) {
		clua.getfield(L, 2, "timeout_ms")
		if clua.isnumber(L, -1) {
			timeout_ms = clamp(int(clua.tointeger(L, -1)), 50, 5000)
		}
		clua.pop(L, 1)
	}
	env := host_merge_env(L, 2, context.temp_allocator)

	temp, temp_err := os.make_directory_temp("", "trek-sys-*", context.temp_allocator)
	if temp_err != nil {
		clua.createtable(L, 0, 2)
		clua.pushboolean(L, false)
		clua.setfield(L, -2, "ok")
		clua.pushstring(L, "temp dir failed")
		clua.setfield(L, -2, "stderr")
		return 1
	}
	defer { _ = os.remove_all(temp) }

	stdout_path, _ := filepath.join([]string{temp, "stdout"}, context.temp_allocator)
	stderr_path, _ := filepath.join([]string{temp, "stderr"}, context.temp_allocator)
	stdout_file, out_err := os.open(stdout_path, {.Write, .Create, .Trunc, .Inheritable})
	stderr_file, err_err := os.open(stderr_path, {.Write, .Create, .Trunc, .Inheritable})
	null, null_err := os.open("/dev/null", os.O_RDWR)
	if out_err != nil || err_err != nil || null_err != nil {
		if out_err == nil do os.close(stdout_file)
		if err_err == nil do os.close(stderr_file)
		if null_err == nil do os.close(null)
		clua.createtable(L, 0, 2)
		clua.pushboolean(L, false)
		clua.setfield(L, -2, "ok")
		clua.pushstring(L, "pipe open failed")
		clua.setfield(L, -2, "stderr")
		return 1
	}

	sync.mutex_lock(&engine.process_mutex)
	proc_handle, start_err := os.process_start(os.Process_Desc{
		working_dir = engine.root,
		command     = argv[:],
		env         = env,
		stdin       = null,
		stdout      = stdout_file,
		stderr      = stderr_file,
	})
	sync.mutex_unlock(&engine.process_mutex)
	os.close(null)
	if start_err != nil {
		os.close(stdout_file)
		os.close(stderr_file)
		clua.createtable(L, 0, 5)
		clua.pushboolean(L, false)
		clua.setfield(L, -2, "ok")
		clua.pushinteger(L, -1)
		clua.setfield(L, -2, "code")
		clua.pushstring(L, "")
		clua.setfield(L, -2, "stdout")
		clua.pushstring(L, "spawn failed")
		clua.setfield(L, -2, "stderr")
		clua.pushboolean(L, false)
		clua.setfield(L, -2, "timed_out")
		return 1
	}

	state, wait_err := os.process_wait(proc_handle, time.Duration(timeout_ms) * time.Millisecond)
	timed_out := false
	if wait_err != nil && !state.exited {
		timed_out = true
		_ = os.process_kill(proc_handle)
		state, _ = os.process_wait(proc_handle)
	}
	os.close(stdout_file)
	os.close(stderr_file)

	stdout_bytes := read_capped(stdout_path, context.temp_allocator)
	stderr_bytes := read_capped(stderr_path, context.temp_allocator)
	ok := state.exited && state.success && state.exit_code == 0 && !timed_out

	clua.createtable(L, 0, 5)
	clua.pushboolean(L, b32(ok))
	clua.setfield(L, -2, "ok")
	clua.pushinteger(L, clua.Integer(state.exit_code))
	clua.setfield(L, -2, "code")
	push_string(L, string(stdout_bytes))
	clua.setfield(L, -2, "stdout")
	push_string(L, string(stderr_bytes))
	clua.setfield(L, -2, "stderr")
	clua.pushboolean(L, b32(timed_out))
	clua.setfield(L, -2, "timed_out")
	return 1
}

// Start a detached process with /dev/null stdio and optional env overrides.
host_sys_spawn :: proc "c" (L: ^clua.State) -> c.int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	engine := engine_from_state(L)
	argv, valid := host_argv_any(L, 1, context.temp_allocator)
	if !valid {
		clua.pushboolean(L, false)
		return 1
	}
	env := host_merge_env(L, 2, context.temp_allocator)
	null, null_err := os.open("/dev/null", os.O_RDWR)
	if null_err != nil {
		clua.pushboolean(L, false)
		return 1
	}
	defer os.close(null)

	sync.mutex_lock(&engine.process_mutex)
	_, start_err := os.process_start(os.Process_Desc{
		working_dir = engine.root,
		command     = argv[:],
		env         = env,
		stdin       = null,
		stdout      = null,
		stderr      = null,
	})
	sync.mutex_unlock(&engine.process_mutex)
	clua.pushboolean(L, b32(start_err == nil))
	return 1
}

// Push a decoded JSON value onto the Lua stack.
push_json_value :: proc(L: ^clua.State, value: json.Value, depth := 0) {
	if depth > 24 {
		clua.pushnil(L)
		return
	}
	switch v in value {
	case json.Null:
		clua.pushnil(L)
	case json.Boolean:
		clua.pushboolean(L, b32(v))
	case json.Integer:
		clua.pushinteger(L, clua.Integer(v))
	case json.Float:
		clua.pushnumber(L, clua.Number(v))
	case json.String:
		push_string(L, string(v))
	case json.Array:
		clua.createtable(L, c.int(len(v)), 0)
		for item, i in v {
			push_json_value(L, item, depth + 1)
			clua.rawseti(L, -2, clua.Integer(i + 1))
		}
	case json.Object:
		clua.createtable(L, 0, c.int(len(v)))
		for k, item in v {
			push_string(L, k)
			push_json_value(L, item, depth + 1)
			clua.settable(L, -3)
		}
	}
}

// Write all bytes to a stream socket, retrying on EINTR.
unix_send_all :: proc(fd: posix.FD, data: []byte) -> bool {
	sent := 0
	for sent < len(data) {
		rem := len(data) - sent
		n := posix.send(fd, raw_data(data[sent:]), uint(rem), {})
		if n < 0 {
			if posix.get_errno() == .EINTR do continue
			return false
		}
		if n == 0 do return false
		sent += int(n)
	}
	return true
}

// Read exactly len(buf) bytes from a stream socket, retrying on EINTR.
unix_recv_all :: proc(fd: posix.FD, buf: []byte) -> bool {
	got := 0
	for got < len(buf) {
		rem := len(buf) - got
		n := posix.recv(fd, raw_data(buf[got:]), uint(rem), {})
		if n < 0 {
			if posix.get_errno() == .EINTR do continue
			return false
		}
		if n == 0 do return false
		got += int(n)
	}
	return true
}

// Open a Unix stream socket with send/recv timeouts and write a 4-byte length-prefixed frame.
unix_connect_and_send :: proc(sock_path, payload: string, timeout_ms: int) -> (posix.FD, bool) {
	fd := posix.socket(.UNIX, .STREAM)
	if fd < 0 do return -1, false

	tv := posix.timeval {
		tv_sec  = posix.time_t(timeout_ms / 1000),
		tv_usec = posix.suseconds_t((timeout_ms % 1000) * 1000),
	}
	_ = posix.setsockopt(fd, posix.SOL_SOCKET, .RCVTIMEO, &tv, size_of(tv))
	_ = posix.setsockopt(fd, posix.SOL_SOCKET, .SNDTIMEO, &tv, size_of(tv))

	address: posix.sockaddr_un
	address.sun_family = .UNIX
	path_bytes := transmute([]byte)sock_path
	if len(path_bytes) >= len(address.sun_path) {
		posix.close(fd)
		return -1, false
	}
	for b, idx in path_bytes do address.sun_path[idx] = c.char(b)
	for {
		if posix.connect(fd, cast(^posix.sockaddr)&address, posix.socklen_t(size_of(posix.sockaddr_un))) == .OK {
			break
		}
		if posix.get_errno() == .EINTR do continue
		posix.close(fd)
		return -1, false
	}

	header := [4]byte{
		byte(len(payload) >> 24),
		byte(len(payload) >> 16),
		byte(len(payload) >> 8),
		byte(len(payload)),
	}
	if !unix_send_all(fd, header[:]) || !unix_send_all(fd, transmute([]byte)payload) {
		posix.close(fd)
		return -1, false
	}
	return fd, true
}

// Send a 4-byte length-prefixed JSON frame over a Unix stream socket without waiting for a reply.
host_sys_unix_send :: proc "c" (L: ^clua.State) -> c.int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	sock_path := host_argument(L, 1)
	payload := host_argument(L, 2)
	if sock_path == "" || payload == "" {
		clua.pushboolean(L, false)
		return 1
	}
	timeout_ms := 100
	if clua.isnumber(L, 3) {
		timeout_ms = clamp(int(clua.tointeger(L, 3)), 20, 2000)
	}
	fd, ok := unix_connect_and_send(sock_path, payload, timeout_ms)
	if ok do posix.close(fd)
	clua.pushboolean(L, b32(ok))
	return 1
}

// Send a 4-byte length-prefixed JSON frame over a Unix stream socket and decode the reply.
host_sys_unix_rpc :: proc "c" (L: ^clua.State) -> c.int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	sock_path := host_argument(L, 1)
	payload := host_argument(L, 2)
	if sock_path == "" || payload == "" {
		clua.pushnil(L)
		return 1
	}
	timeout_ms := 500
	if clua.isnumber(L, 3) {
		timeout_ms = clamp(int(clua.tointeger(L, 3)), 50, 5000)
	}

	fd, ok := unix_connect_and_send(sock_path, payload, timeout_ms)
	if !ok {
		clua.pushnil(L)
		return 1
	}
	defer posix.close(fd)

	reply_header: [4]byte
	if !unix_recv_all(fd, reply_header[:]) {
		clua.pushnil(L)
		return 1
	}
	length := int(reply_header[0]) << 24 | int(reply_header[1]) << 16 | int(reply_header[2]) << 8 | int(reply_header[3])
	if length <= 0 || length > 1024 * 1024 {
		clua.pushnil(L)
		return 1
	}

	body := make([]byte, length, context.temp_allocator)
	if !unix_recv_all(fd, body) {
		clua.pushnil(L)
		return 1
	}

	parsed, err := json.parse(body, allocator = context.temp_allocator)
	if err != nil {
		clua.pushnil(L)
		return 1
	}
	push_json_value(L, parsed)
	return 1
}

engine_register_host :: proc(engine: ^Engine) {
	L := engine.state
	clua.pushlightuserdata(L, rawptr(engine))
	clua.setfield(L, clua.REGISTRYINDEX, "__trek_engine")
	clua.createtable(L, 0, 15)
	when ODIN_OS == .Linux {
		clua.pushstring(L, "linux")
	} else when ODIN_OS == .Darwin {
		clua.pushstring(L, "macos")
	} else when ODIN_OS == .Windows {
		clua.pushstring(L, "windows")
	} else {
		clua.pushstring(L, "unknown")
	}
	clua.setfield(L, -2, "platform")
	host_set_function(L, "env", host_env)
	host_set_function(L, "read", host_read)
	host_set_function(L, "scandir", host_scandir)
	host_set_function(L, "exec", host_exec)
	host_set_function(L, "cell_width", host_cell_width)
	host_set_function(L, "state_dir", host_state_dir)
	host_set_function(L, "goto_tab", host_goto_tab)
	host_set_function(L, "reveal", host_reveal)
	host_set_function(L, "stage", host_stage)
	host_set_function(L, "suspend", host_suspend)
	host_set_function(L, "sys_run", host_sys_run)
	host_set_function(L, "sys_spawn", host_sys_spawn)
	host_set_function(L, "sys_unix_rpc", host_sys_unix_rpc)
	host_set_function(L, "sys_unix_send", host_sys_unix_send)
	clua.setglobal(L, "__trek_host")
}
