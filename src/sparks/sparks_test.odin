package sparks

import "core:strings"
import "core:testing"

@(test)
test_osc_batch_formatting :: proc(t: ^testing.T) {
	e: Emitter
	emitter_init(&e, true)
	defer emitter_destroy(&e)

	emit_move(&e, 2, 3, true, "dir")
	emit_cd(&e, "in", 3, "/tmp/a\"b\nc")
	emit_danger(&e, true, "delete")

	out := format_osc_batch(&e, context.temp_allocator)
	testing.expect(t, strings.contains(out, "\x1b]44401;event;trek;{\"action\":\"move\",\"x\":4,\"y\":3,\"from_y\":2,\"is_dir\":true,\"kind\":\"dir\"}\x1b\\"))
	testing.expect(t, strings.contains(out, "\x1b]44401;event;trek;{\"action\":\"cd\",\"x\":5,\"y\":3,\"dir\":\"in\",\"text\":\"/tmp/a\\\"b c\"}\x1b\\"))
	testing.expect(t, strings.contains(out, "\x1b]44401;event;trek;{\"action\":\"danger\",\"active\":true,\"kind\":\"delete\"}\x1b\\"))
	testing.expect(t, !strings.contains(out, "\n"))
}

@(test)
test_term_ext_osc_detection :: proc(t: ^testing.T) {
	testing.expect(t, term_ext_osc_has("44000:1,44401:1,44500:1", "44401"))
	testing.expect(t, !term_ext_osc_has("44000:1,144401:1,44400:1", "44401"))
	testing.expect(t, !term_ext_osc_has("44401:", "44401"))
}

@(test)
test_media_kind :: proc(t: ^testing.T) {
	testing.expect_value(t, media_kind("/tmp/dir", true), "dir")
	testing.expect_value(t, media_kind("/tmp/clip.mp4", false), "video")
	testing.expect_value(t, media_kind("/tmp/doc.PDF", false), "pdf")
	testing.expect_value(t, media_kind("/tmp/pic.webp", false), "image")
	testing.expect_value(t, media_kind("/tmp/song.flac", false), "audio")
	testing.expect_value(t, media_kind("/tmp/a.tar.gz", false), "archive")
	testing.expect_value(t, media_kind("/tmp/main.odin", false), "code")
}

@(test)
test_interactive_spark_events :: proc(t: ^testing.T) {
	e: Emitter
	emitter_init(&e, true)
	defer emitter_destroy(&e)

	emit_enter(&e)
	emit_dialog(&e, true, "prompt", 10, 5, 34, 6)
	emit_type(&e, 14, 7)
	emit_click(&e, 8, 4)
	emit_scroll(&e, "down", 9)
	emit_commit_pick(&e, 6, "deadbee")

	out := format_osc_batch(&e, context.temp_allocator)
	testing.expect(t, strings.contains(out, "\x1b]44401;event;trek;{\"action\":\"enter\"}\x1b\\"))
	testing.expect(t, strings.contains(out, "\x1b]44401;event;trek;{\"action\":\"dialog\",\"open\":true,\"x\":10,\"y\":5,\"w\":34,\"h\":6,\"kind\":\"prompt\"}\x1b\\"))
	testing.expect(t, strings.contains(out, "\x1b]44401;event;trek;{\"action\":\"type\",\"x\":14,\"y\":7}\x1b\\"))
	testing.expect(t, strings.contains(out, "\x1b]44401;event;trek;{\"action\":\"click\",\"x\":8,\"y\":4}\x1b\\"))
	testing.expect(t, strings.contains(out, "\x1b]44401;event;trek;{\"action\":\"scroll\",\"y\":9,\"dir\":\"down\"}\x1b\\"))
	testing.expect(t, strings.contains(out, "\x1b]44401;event;trek;{\"action\":\"commit_pick\",\"x\":6,\"y\":6,\"text\":\"deadbee\"}\x1b\\"))
}
