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
	testing.expect(t, strings.contains(out, "\x1b]1334;event;trek;{\"action\":\"move\",\"x\":4,\"y\":3,\"from_y\":2,\"is_dir\":true,\"kind\":\"dir\"}\x1b\\"))
	testing.expect(t, strings.contains(out, "\x1b]1334;event;trek;{\"action\":\"cd\",\"x\":5,\"y\":3,\"dir\":\"in\",\"text\":\"/tmp/a\\\"b c\"}\x1b\\"))
	testing.expect(t, strings.contains(out, "\x1b]1334;event;trek;{\"action\":\"danger\",\"active\":true,\"kind\":\"delete\"}\x1b\\"))
	testing.expect(t, !strings.contains(out, "\n"))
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
