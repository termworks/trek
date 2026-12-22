package tui

import "core:strings"
import "core:testing"

@(test)
test_dnd_encode_and_parse_roundtrip :: proc(t: ^testing.T) {
	paths := []string{"/home/nova/tmp/my file.png", "/tmp/a.txt"}
	seq := dnd_encode_drag_paths(paths, context.allocator)
	defer delete(seq)

	testing.expect(t, strings.has_prefix(seq, "\x1b]72;t=o:x=0:o=3;text/uri-list\x1b\\"))
	testing.expect(t, strings.contains(seq, "\x1b]72;t=p:x=0:m=0;"))
	testing.expect(t, strings.has_suffix(seq, "\x1b]72;t=P:x=-1\x1b\\"))

	uris := dnd_parse_file_uri_list("# comment\r\nfile:///home/nova/tmp/my%20file.png\r\nfile://nova/tmp/a.txt\r\n", context.allocator)
	defer {
		for u in uris do delete(u)
		delete(uris)
	}
	testing.expect_value(t, len(uris), 2)
	testing.expect_value(t, uris[0], "/home/nova/tmp/my file.png")
	testing.expect_value(t, uris[1], "/tmp/a.txt")
}

@(test)
test_decoder_parses_fragmented_osc72_events :: proc(t: ^testing.T) {
	decoder: Decoder
	decoder_init(&decoder)
	defer decoder_destroy(&decoder)

	part1 := decoder_feed(&decoder, transmute([]byte)(string("\x1b]72;t=M:x=5:y=3;text/")))
	defer events_destroy(&part1)
	testing.expect_value(t, len(part1), 0)

	part2 := decoder_feed(&decoder, transmute([]byte)(string("uri-list\x1b\\\x1b]72;t=r:x=0:m=0;ZmlsZTovLy90bXAvYS50eHQ=\x07")))
	defer events_destroy(&part2)
	testing.expect_value(t, len(part2), 2)
	testing.expect_value(t, part2[0].kind, Event_Kind.Dnd)
	testing.expect_value(t, part2[1].kind, Event_Kind.Dnd)

	ev_drop := dnd_parse_osc72(part2[0].text)
	defer dnd_event_destroy(&ev_drop)
	testing.expect_value(t, ev_drop.kind, Dnd_Event_Kind.Drop)
	testing.expect_value(t, ev_drop.x, 5)
	testing.expect_value(t, ev_drop.y, 3)
	testing.expect_value(t, dnd_mime_index(ev_drop.mimes[:], "text/uri-list"), 1)

	ev_chunk := dnd_parse_osc72(part2[1].text)
	defer dnd_event_destroy(&ev_chunk)
	testing.expect_value(t, ev_chunk.kind, Dnd_Event_Kind.Data_Chunk)
	testing.expect_value(t, ev_chunk.more, false)
	testing.expect_value(t, string(ev_chunk.data), "file:///tmp/a.txt")
}
