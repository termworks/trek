package preview

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"

@(test)
test_an_anchor_is_not_a_centre :: proc(t: ^testing.T) {
	trek := Rect{x = 15, y = 50, width = 30, height = 70, known = true}
	preview := Rect{x = 65, y = 50, width = 70, height = 70, known = true}
	testing.expect_value(t, left_edge(trek), 10)
	testing.expect_value(t, right_edge(trek), 40)
	testing.expect_value(t, left_edge(preview), 19)
	testing.expect(t, overlaps(trek, preview))

	testing.expect_value(t, left_edge(Rect{x = 0, width = 30}), 0)
	testing.expect_value(t, right_edge(Rect{x = 100, width = 70}), 100)
}

@(test)
test_the_two_boxes_never_share_a_column :: proc(t: ^testing.T) {
	starts := [?]Rect {
		{x = 50, y = 50, width = 30, height = 70, known = true},
		{x = 15, y = 50, width = 30, height = 70, known = true},
		{x = 0, y = 50, width = 30, height = 70, known = true},
		{x = 100, y = 50, width = 30, height = 70, known = true},
		{x = 50, y = 50, width = 60, height = 70, known = true},
		{x = 50, y = 50, width = 80, height = 70, known = true},
	}
	for trek in starts {
		explorer, preview, ok := split(trek)
		testing.expectf(t, ok, "no room for x=%d w=%d", trek.x, trek.width)
		if !ok do continue
		testing.expectf(
			t,
			!overlaps(explorer, preview),
			"explorer [%d,%d] overlaps preview [%d,%d]",
			left_edge(explorer),
			right_edge(explorer),
			left_edge(preview),
			right_edge(preview),
		)
		testing.expect_value(t, left_edge(explorer), 0)
		testing.expect_value(t, right_edge(explorer), left_edge(preview))
		testing.expect_value(t, right_edge(preview), 100)
		testing.expect(t, preview.width >= MIN_PREVIEW)
	}
}

@(test)
test_no_room_means_no_preview :: proc(t: ^testing.T) {
	_, _, unknown := split(Rect{})
	testing.expect(t, !unknown)

	_, _, ok := split(Rect{x = 50, y = 50, width = 100, height = 70, known = true})
	testing.expect(t, ok)
}

@(test)
test_without_provider_nothing_happens :: proc(t: ^testing.T) {
	state: Preview
	init(&state)
	defer destroy(&state)
	testing.expect(t, !available(&state))
	testing.expect_value(t, toggle(&state), "no preview provider configured")
	testing.expect(t, !active(&state))
	follow(&state, "/tmp/somewhere")
	testing.expect_value(t, state.shown, "")
}

@(test)
test_the_explorer_shrinks_for_a_preview :: proc(t: ^testing.T) {
	trek := Rect{x = 50, y = 50, width = 30, height = 70, known = true}

	kept, _, _ := split(trek, 0)
	testing.expect_value(t, kept.width, 30)

	narrow, beside, ok := split(trek, 40)
	testing.expect(t, ok)
	testing.expect_value(t, narrow.width, 18)
	testing.expect_value(t, beside.width, 82)
	testing.expect(t, !overlaps(narrow, beside))
	testing.expect_value(t, right_edge(narrow), left_edge(beside))
}

@(test)
test_an_absurd_shrink_does_not_erase_the_explorer :: proc(t: ^testing.T) {
	wide := Rect{x = 50, y = 50, width = 95, height = 70, known = true}
	kept, beside, ok := split(wide, 99)
	testing.expect(t, ok)
	testing.expect(t, kept.width > 0)
	testing.expect(t, beside.width >= MIN_PREVIEW)
	testing.expect(t, !overlaps(kept, beside))
}

@(test)
test_the_reader_script_is_shell_a_shell_would_accept :: proc(t: ^testing.T) {
	script := strings.concatenate({READER_HEAD, "/run/user/1000/trek/preview-1.fifo", READER_TAIL}, context.temp_allocator)
	testing.expect(t, !strings.contains(script, "MISSING"))
	testing.expect(t, !strings.contains(script, "%!"))
	testing.expect_value(t, strings.count(script, "{"), strings.count(script, "}"))
	testing.expect(t, strings.contains(script, `done < "/run/user/1000/trek/preview-1.fifo"`))
	testing.expect(t, strings.contains(script, "mpv --vo=kitty"))
	testing.expect(t, strings.contains(script, "pdftoppm"))
	testing.expect(t, strings.contains(script, "stop_child"))
	testing.expect(t, strings.contains(script, "less -R -K -~ --mouse"))
}

Mock_Mux :: struct {
	rect:        Rect,
	allow_move:  bool,
	open_calls:  int,
	move_calls:  int,
	focus_calls: int,
	close_calls: int,
	last_req:    Open_Request,
}

mock_geometry :: proc(ud: rawptr, allocator: runtime.Allocator) -> (Rect, string) {
	m := cast(^Mock_Mux)ud
	r := m.rect
	if r.id != "" do r.id = strings.clone(r.id, allocator)
	return r, ""
}

mock_open :: proc(ud: rawptr, req: Open_Request) -> (bool, string) {
	m := cast(^Mock_Mux)ud
	m.open_calls += 1
	m.last_req = req
	return true, ""
}

mock_move :: proc(ud: rawptr, rect: Rect) {
	m := cast(^Mock_Mux)ud
	m.move_calls += 1
	if m.allow_move {
		m.rect.x = rect.x
		m.rect.width = rect.width
	}
}

mock_focus :: proc(ud: rawptr) {
	m := cast(^Mock_Mux)ud
	m.focus_calls += 1
}

mock_close :: proc(ud: rawptr) {
	m := cast(^Mock_Mux)ud
	m.close_calls += 1
}

@(test)
test_floating_backend_splits_moves_and_restores :: proc(t: ^testing.T) {
	mux := Mock_Mux {
		rect = Rect{x = 50, y = 50, width = 40, height = 70, id = "pane-1", known = true},
		allow_move = true,
	}
	state: Preview
	init(&state, Backend{
		userdata = &mux,
		has_geometry = true,
		has_move = true,
		has_focus = true,
		has_close = true,
		geometry = mock_geometry,
		open = mock_open,
		move = mock_move,
		focus = mock_focus,
		close = mock_close,
	})
	state.shrink = 40
	defer destroy(&state)

	testing.expect_value(t, toggle(&state), "preview on")
	testing.expect(t, active(&state))
	testing.expect_value(t, mux.open_calls, 1)
	testing.expect(t, mux.last_req.has_rect)
	testing.expect_value(t, mux.last_req.rect.x, 100)
	testing.expect_value(t, mux.last_req.rect.width, 76)
	testing.expect_value(t, mux.rect.x, 0)
	testing.expect_value(t, mux.rect.width, 24)
	testing.expect_value(t, mux.focus_calls, 1)

	testing.expect_value(t, toggle(&state), "preview off")
	testing.expect(t, !active(&state))
	testing.expect_value(t, mux.close_calls, 1)
	testing.expect_value(t, mux.rect.x, 50)
	testing.expect_value(t, mux.rect.width, 40)
	testing.expect_value(t, mux.focus_calls, 2)
}

@(test)
test_tiled_backend_opens_without_geometry_or_move :: proc(t: ^testing.T) {
	mux := Mock_Mux{}
	state: Preview
	init(&state, Backend{
		userdata = &mux,
		has_close = true,
		open = mock_open,
		close = mock_close,
	})
	state.shrink = 40
	defer destroy(&state)

	testing.expect_value(t, toggle(&state), "preview on")
	testing.expect(t, active(&state))
	testing.expect_value(t, mux.open_calls, 1)
	testing.expect(t, !mux.last_req.has_rect)
	testing.expect_value(t, mux.last_req.width, 40)
	testing.expect_value(t, mux.move_calls, 0)

	testing.expect_value(t, toggle(&state), "preview off")
	testing.expect(t, !active(&state))
	testing.expect_value(t, mux.close_calls, 1)
}
