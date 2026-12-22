package tui

import "core:c"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"

Ext_Osc_Caps :: struct {
	has_44200: bool,
	has_44300: bool,
	has_44401: bool,
	has_44600: bool,
}

@(private = "file")
g_ext_osc_caps: Ext_Osc_Caps
@(private = "file")
g_ext_osc_initialized: bool

ext_osc_parse_spec :: proc(spec: string) -> Ext_Osc_Caps {
	caps: Ext_Osc_Caps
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
		colon := strings.index_byte(entry, ':')
		if colon <= 0 do continue
		code := strings.trim_space(entry[:colon])
		ver := strings.trim_space(entry[colon + 1:])
		if len(ver) == 0 do continue
		switch code {
		case "44200": caps.has_44200 = true
		case "44300": caps.has_44300 = true
		case "44401": caps.has_44401 = true
		case "44600": caps.has_44600 = true
		}
	}
	return caps
}

ext_osc_disabled_value :: proc(val: string) -> bool {
	s := strings.trim_space(val)
	if len(s) == 0 do return false
	if strings.equal_fold(s, "0") || strings.equal_fold(s, "false") ||
	   strings.equal_fold(s, "no") || strings.equal_fold(s, "off") {
		return false
	}
	return true
}

ext_osc_disabled :: proc() -> bool {
	val, ok := os.lookup_env("NO_OSC44XXX", context.temp_allocator)
	if !ok do return false
	return ext_osc_disabled_value(val)
}

ext_osc_from_env :: proc() -> Ext_Osc_Caps {
	if ext_osc_disabled() do return {}
	spec, ok := os.lookup_env("TERM_EXT_OSC", context.temp_allocator)
	if !ok || spec == "" do return {}
	return ext_osc_parse_spec(spec)
}

ext_osc_merge :: proc(a, b: Ext_Osc_Caps) -> Ext_Osc_Caps {
	return Ext_Osc_Caps{
		has_44200 = a.has_44200 || b.has_44200,
		has_44300 = a.has_44300 || b.has_44300,
		has_44401 = a.has_44401 || b.has_44401,
		has_44600 = a.has_44600 || b.has_44600,
	}
}

ext_osc_apply_reply :: proc(caps: ^Ext_Osc_Caps, body: string) -> bool {
	if strings.has_prefix(body, "44000;have;") {
		parsed := ext_osc_parse_spec(body[len("44000;have;"):])
		caps^ = ext_osc_merge(caps^, parsed)
		return true
	}
	if strings.has_prefix(body, "44200;have;") {
		caps.has_44200 = true
		return true
	}
	if strings.has_prefix(body, "44300;have;") {
		caps.has_44300 = true
		return true
	}
	if strings.has_prefix(body, "44401;have;") {
		caps.has_44401 = true
		return true
	}
	if strings.has_prefix(body, "44600;have;") {
		caps.has_44600 = true
		return true
	}
	return false
}

@(private = "file")
contains_primary_da :: proc(data: []byte) -> bool {
	for i := 0; i < len(data); i += 1 {
		j := 0
		if data[i] == 0x1b && i + 1 < len(data) && data[i + 1] == '[' {
			j = i + 2
		} else if data[i] == 0x9b {
			j = i + 1
		} else {
			continue
		}
		if j < len(data) && data[j] == '?' do j += 1
		pstart := j
		for j < len(data) && ((data[j] >= '0' && data[j] <= '9') || data[j] == ';') {
			j += 1
		}
		if j > pstart && j < len(data) && data[j] == 'c' do return true
	}
	return false
}

ext_osc_parse_probe_replies :: proc(caps: ^Ext_Osc_Caps, data: []byte) -> bool {
	applied := false
	for i := 0; i < len(data); i += 1 {
		if data[i] != 0x1b || i + 1 >= len(data) || data[i + 1] != ']' do continue
		start := i + 2
		j := start
		for j < len(data) {
			if data[j] == 0x07 {
				if ext_osc_apply_reply(caps, string(data[start:j])) do applied = true
				i = j
				break
			}
			if data[j] == 0x1b && j + 1 < len(data) && data[j + 1] == '\\' {
				if ext_osc_apply_reply(caps, string(data[start:j])) do applied = true
				i = j + 1
				break
			}
			j += 1
		}
	}
	return applied
}

ext_osc_caps :: proc() -> Ext_Osc_Caps {
	if ext_osc_disabled() do return {}
	if !g_ext_osc_initialized {
		return ext_osc_from_env()
	}
	return g_ext_osc_caps
}

ext_osc_set_caps :: proc(caps: Ext_Osc_Caps) {
	g_ext_osc_caps = caps
	g_ext_osc_initialized = true
}

ext_osc_reset_caps :: proc() {
	g_ext_osc_caps = {}
	g_ext_osc_initialized = false
}

// Probe the outer terminal for OSC 44200/44300/44600 when TERM_EXT_OSC does not
// already advertise them, using a DA1 sentinel to return immediately on non-term hosts.
terminal_probe_ext_osc :: proc(terminal: ^Terminal) {
	if ext_osc_disabled() {
		ext_osc_set_caps({})
		return
	}
	caps := ext_osc_from_env()
	defer ext_osc_set_caps(caps)
	if caps.has_44200 && caps.has_44300 && caps.has_44600 do return
	if terminal == nil || !terminal.active do return
	if term_env, ok := os.lookup_env("TERM", context.temp_allocator); ok && term_env == "dumb" do return

	probe := "\x1b]44000;ask\x1b\\\x1b]44200;ask\x1b\\\x1b]44600;ask\x1b\\\x1b[c"
	if _, err := os.write_string(os.stdout, probe); err != nil do return

	_, ssh_c := os.lookup_env("SSH_CONNECTION", context.temp_allocator)
	_, ssh_t := os.lookup_env("SSH_TTY", context.temp_allocator)
	budget_ms: i64 = (ssh_c || ssh_t) ? 250 : 80
	deadline := time.now()
	deadline._nsec += budget_ms * 1_000_000

	buf: [1024]byte
	n_total := 0
	pfd := posix.pollfd{fd = posix.STDIN_FILENO, events = {.IN}}
	for n_total < len(buf) {
		rem_ns := deadline._nsec - time.now()._nsec
		if rem_ns <= 0 do break
		rem_ms := c.int(min(rem_ns / 1_000_000, 40))
		if rem_ms <= 0 do rem_ms = 1
		pfd.revents = {}
		ready := posix.poll(&pfd, 1, rem_ms)
		if ready <= 0 do continue
		if !(.IN in pfd.revents) do break
		got, err := os.read(os.stdin, buf[n_total:])
		if err != nil || got <= 0 do break
		n_total += got
		if contains_primary_da(buf[:n_total]) do break
	}
	if n_total > 0 {
		_ = ext_osc_parse_probe_replies(&caps, buf[:n_total])
	}
}
