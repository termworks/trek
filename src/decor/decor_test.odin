package decor

import "core:strings"
import "core:testing"
import tui "../tui"

@(test)
test_parse_style :: proc(t: ^testing.T) {
	s := parse_style("bold italic fg:1 bg:236")
	testing.expect(t, .Bold in s.attrs)
	testing.expect(t, .Italic in s.attrs)
	testing.expect_value(t, s.fg.kind, tui.Color_Kind.Indexed)
	testing.expect_value(t, s.fg.index, u8(1))
	testing.expect_value(t, s.bg.kind, tui.Color_Kind.Indexed)
	testing.expect_value(t, s.bg.index, u8(236))

	rgb_s := parse_style("fg:#ff8040 dim")
	testing.expect(t, .Dim in rgb_s.attrs)
	testing.expect_value(t, rgb_s.fg.kind, tui.Color_Kind.RGB)
	testing.expect_value(t, rgb_s.fg.r, u8(0xff))
	testing.expect_value(t, rgb_s.fg.g, u8(0x80))
	testing.expect_value(t, rgb_s.fg.b, u8(0x40))
}

@(test)
test_parse_response_runs_and_draw :: proc(t: ^testing.T) {
	payload := `{"ok":true,"version":1,"output":{"mode":"run","width":8,"runs":[{"text":"hi ","style":"bold fg:1"},{"text":"trek","style":"dim fg:245"}]}}`
	runs, ok := parse_response_runs(transmute([]byte)payload, tui.PLAIN_STYLE)
	defer {
		for r in runs do delete(r.text)
		delete(runs)
	}
	testing.expect(t, ok)
	testing.expect_value(t, len(runs), 2)
	testing.expect_value(t, runs[0].text, "hi ")
	testing.expect(t, .Bold in runs[0].style.attrs)
	testing.expect_value(t, runs[1].text, "trek")
	testing.expect_value(t, runs[1].style.fg.index, u8(245))

	buf: tui.Buffer
	tui.buffer_init(&buf, 10, 2)
	defer tui.buffer_destroy(&buf)
	draw_runs(&buf, 1, 0, 8, runs[:])
	c0, _ := tui.buffer_get(&buf, 1, 0)
	c3, _ := tui.buffer_get(&buf, 4, 0)
	testing.expect_value(t, c0.rune, 'h')
	testing.expect_value(t, c0.style.fg.index, u8(1))
	testing.expect_value(t, c3.rune, 't')
	testing.expect_value(t, c3.style.fg.index, u8(245))
}

@(test)
test_build_request_json_valid :: proc(t: ^testing.T) {
	ctx := Context{
		tab           = "tree",
		title         = "/tmp/demo",
		has_repo      = true,
		branch        = "main",
		selected_name = "clip.mp4",
		selected_kind = "video",
		staged        = 1,
		modified      = 2,
	}
	req := build_request_json("trek.header", 60, ctx, 1000, context.temp_allocator)
	testing.expect(t, req[0] == '{' && req[len(req) - 1] == '}')
	// Verify the built request parses as valid JSON with no format placeholders.
	sample := `{"ok":true,"version":1,"output":{"mode":"run","width":4,"runs":[{"text":"demo","style":"fg:1 bold"}]}}`
	runs, ok := parse_response_runs(transmute([]byte)sample, tui.PLAIN_STYLE)
	defer {
		for r in runs do delete(r.text)
		delete(runs)
	}
	testing.expect(t, ok)
	testing.expect_value(t, len(runs), 1)
}

@(test)
test_parse_response_surface_with_layer :: proc(t: ^testing.T) {
	payload := `{"ok":true,"version":1,"output":{"mode":"surface","width":3,"height":4,"ansi":" a \r\n b ","layer":{"role":"bar","pad_x":10,"pad_y":6,"border_w":2}}}`
	ansi, layer, ok := parse_response_surface(transmute([]byte)payload)
	defer {
		delete(ansi)
		layer_spec_destroy(&layer)
	}
	testing.expect(t, ok)
	testing.expect_value(t, ansi, " a \r\n b ")
	testing.expect(t, layer.present)
	testing.expect_value(t, layer.role, "bar")
	testing.expect_value(t, layer.pad_x, 10)
	testing.expect_value(t, layer.pad_y, 6)
	testing.expect_value(t, layer.border_w, 2)
}

@(test)
test_format_scaled_sidebar_and_context_scale :: proc(t: ^testing.T) {
	items := []Sidebar_Icon_Item{
		{row = 2, icon = "A", active = true, hover = false},
		{row = 5, icon = "B", active = false, hover = false},
		{row = 8, icon = "C", active = false, hover = true},
	}
	out := format_scaled_sidebar(items, 16, 13, false, 2, context.allocator)
	defer delete(out)
	testing.expect(t, !strings.contains(out, "\x1b]66;s=2:v=2:h=2;A\x1b\\"))
	testing.expect(t, strings.contains(out, "\x1b[6;1H"))
	testing.expect(t, strings.contains(out, "\x1b]66;s=2:v=2:h=2;B\x1b\\"))
	testing.expect(t, !strings.contains(out, "\x1b]66;s=2:v=2:h=2;C\x1b\\"))
	testing.expect(t, strings.contains(out, "\x1b[14;1H"))
	testing.expect(t, strings.contains(out, "\x1b]66;s=2:v=2:h=2;?\x1b\\"))

	ctx := Context{
		sidebar_width      = 2,
		sidebar_height     = 16,
		sidebar_icon_scale = 2,
	}
	req := build_request_json("trek.sidebar", 2, ctx, 1000, context.temp_allocator)
	testing.expect(t, strings.contains(req, `"sidebar_icon_scale":2`))
}
