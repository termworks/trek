package preview

// Multiplexer-neutral file preview over a FIFO-fed reader process.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
import "core:sys/posix"

// Default explorer width percent when splitting a float.
TREK_WIDTH :: 30
// Minimum preview width percent.
MIN_PREVIEW :: 20
// Focus poll interval in milliseconds.
FOCUS_INTERVAL :: 250

// Float geometry in window percentages, with x/y as 0..100 free-space anchors.
Rect :: struct {
	x, y, width, height: int,
	id:                  string,
	known:               bool,
}

// Parameters passed to a preview backend's open callback.
Open_Request :: struct {
	command:  string,
	fifo:     string,
	script:   string,
	title:    string,
	shrink:   int,
	width:    int,
	rect:     Rect,
	has_rect: bool,
}

// Host multiplexer callbacks driving preview placement and lifecycle.
Backend :: struct {
	userdata:     rawptr,
	has_geometry: bool,
	has_move:     bool,
	has_focus:    bool,
	has_focused:  bool,
	has_close:    bool,
	geometry:     proc(ud: rawptr, allocator: runtime.Allocator) -> (Rect, string),
	open:         proc(ud: rawptr, req: Open_Request) -> (bool, string),
	move:         proc(ud: rawptr, rect: Rect),
	focus:        proc(ud: rawptr),
	focused:      proc(ud: rawptr) -> bool,
	close:        proc(ud: rawptr),
}

left_edge :: proc(rect: Rect) -> int {
	if rect.width >= 100 do return 0
	return (100 - rect.width) * rect.x / 100
}

right_edge :: proc(rect: Rect) -> int {
	return left_edge(rect) + rect.width
}

// Do these two boxes share any column?
overlaps :: proc(a, b: Rect) -> bool {
	return left_edge(a) < right_edge(b) && right_edge(a) > left_edge(b)
}

// The whole width, cut in two: the explorer on the left, the preview on the right.
//
// Adjacent by construction rather than by arithmetic done twice -- the preview starts
// exactly where the explorer ends, so there is no rounding gap to land in and no
// overlap to check for afterwards.
//
// The explorer keeps its own width when that leaves room, and is narrowed when it does
// not. A window with no room for both gets no preview at all: a preview squeezed into
// a few columns shows nothing and costs the explorer the space it had.
split :: proc(trek: Rect, shrink := 0) -> (explorer, preview: Rect, ok: bool) {
	if !trek.known do return {}, {}, false
	width := trek.width
	if width <= 0 do width = TREK_WIDTH
	// The explorer gives up a share of itself to the preview. A list of names needs
	// far less width than the file beside it, and the room has to come from somewhere.
	if shrink > 0 && shrink < 100 do width = max(width * (100 - shrink) / 100, 1)
	if 100 - width < MIN_PREVIEW do width = TREK_WIDTH
	if 100 - width < MIN_PREVIEW do return {}, {}, false

	// Flush to opposite edges, with the widths adding up to the whole window. Anchors
	// rather than computed positions: 0 and 100 mean "against that edge" whatever the
	// width works out to in cells, so the two cannot drift into each other on a window
	// size that divides badly.
	rest := 100 - width
	explorer = Rect{x = 0, y = trek.y, width = width, height = trek.height, known = true}
	preview = Rect{x = 100, y = trek.y, width = rest, height = trek.height, known = true}
	return explorer, preview, true
}

Preview :: struct {
	available:   bool,
	shrink:      int,
	checked:     time.Time,
	active:      bool,
	opened:      bool,
	moved:       bool,
	backend:     Backend,
	fifo_path:   string,
	script_path: string,
	fifo:        posix.FD,
	saved:       Rect,
	shown:       string,
	status_msg:  string,
	allocator:   runtime.Allocator,
}

init :: proc(state: ^Preview, backend: Backend = {}, allocator := context.allocator) {
	state.allocator = allocator
	state.fifo = -1
	state.backend = backend
	state.available = backend.open != nil
}

available :: proc(state: ^Preview) -> bool {
	return state != nil && state.available
}

active :: proc(state: ^Preview) -> bool {
	return state != nil && state.active
}

destroy :: proc(state: ^Preview) {
	close(state)
	delete(state.shown, state.allocator)
	delete(state.status_msg, state.allocator)
	delete(state.saved.id, state.allocator)
	state^ = {}
}

set_status :: proc(state: ^Preview, msg: string) -> string {
	delete(state.status_msg, state.allocator)
	state.status_msg = strings.clone(msg, state.allocator)
	return state.status_msg
}

// Reclaim focus from the preview pane when the backend supports focus polling.
keep_focus :: proc(state: ^Preview) {
	if !state.active || !state.backend.has_focused || !state.backend.has_focus do return
	now := time.now()
	if time.duration_milliseconds(time.diff(state.checked, now)) < FOCUS_INTERVAL do return
	state.checked = now
	if !state.backend.focused(state.backend.userdata) {
		state.backend.focus(state.backend.userdata)
	}
}

// Preview reader script split around the FIFO path.
READER_HEAD :: `#!/bin/sh
# Written by trek. One line in, one screen out; EOF ends it and the float closes.
child_pid=""
tmp_img=""
tmp_out=""

stop_child() {
  if [ -n "$child_pid" ]; then
    kill "$child_pid" 2>/dev/null
    wait "$child_pid" 2>/dev/null
    child_pid=""
  fi
  if [ -n "$tmp_img" ]; then
    rm -f -- "$tmp_img" 2>/dev/null
    tmp_img=""
  fi
  if [ -n "$tmp_out" ]; then
    rm -f -- "$tmp_out" 2>/dev/null
    tmp_out=""
  fi
}

reset_term() {
  printf '\033[?1000l\033[?1002l\033[?1003l\033[?1006l\033[?1049l\033[?25h\033_Ga=d,d=A\033\\'
}

trap 'stop_child; reset_term' EXIT INT TERM

show_paged() {
  if command -v less >/dev/null 2>&1; then
    less -R -K -~ --mouse --wheel-lines=3 -Ps' ' -- "$1" </dev/tty &
    child_pid=$!
  else
    head -n "$rows" -- "$1"
  fi
}

emit_kitty_png() {
  base64 | tr -d '\n' | awk -v c="$1" -v r="$2" '{
    n = length($0); if (n == 0) exit 1;
    for (i = 1; i <= n; i += 4096) {
      chunk = substr($0, i, 4096);
      m = (i + 4096 <= n) ? 1 : 0;
      if (i == 1) printf "\033_Gf=100,a=T,c=%s,r=%s,C=1,q=2,m=%d;%s\033\\", c, r, m, chunk;
      else printf "\033_Gm=%d;%s\033\\", m, chunk;
    }
  }'
}

fit_cells() {
  fc_file="$1"; fc_cols="$2"; fc_rows="$3"
  fit_c="$fc_cols"; fit_r="$fc_rows"
  if command -v ffprobe >/dev/null 2>&1; then
    dims=$(ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x -- "$fc_file" 2>/dev/null | head -n 1)
    iw=${dims%x*}; ih=${dims#*x}
    case "$iw:$ih" in
      ''|*[!0-9:]*) ;;
      *)
        if [ "$iw" -gt 0 ] 2>/dev/null && [ "$ih" -gt 0 ] 2>/dev/null; then
          if [ $((iw * fc_rows * 2)) -gt $((ih * fc_cols)) ]; then
            fit_c="$fc_cols"
            fit_r=$(( (ih * fc_cols + iw) / (iw * 2) ))
          else
            fit_r="$fc_rows"
            fit_c=$(( (iw * fc_rows * 2 + ih / 2) / ih ))
          fi
          [ "$fit_c" -lt 1 ] && fit_c=1
          [ "$fit_r" -lt 1 ] && fit_r=1
          [ "$fit_c" -gt "$fc_cols" ] && fit_c="$fc_cols"
          [ "$fit_r" -gt "$fc_rows" ] && fit_r="$fc_rows"
        fi ;;
    esac
  fi
}

show_image() {
  img_file="$1"; img_cols="$2"; img_rows="$3"
  if command -v chafa >/dev/null 2>&1; then
    chafa -f kitty --size "${img_cols}x${img_rows}" -- "$img_file" 2>/dev/null && return 0
  fi
  fit_cells "$img_file" "$img_cols" "$img_rows"
  case "$img_file" in
    *.png|*.PNG)
      emit_kitty_png "$fit_c" "$fit_r" < "$img_file" && return 0 ;;
  esac
  if command -v ffmpeg >/dev/null 2>&1; then
    ffmpeg -v error -i "$img_file" -frames:v 1 -f image2pipe -vcodec png - 2>/dev/null | emit_kitty_png "$fit_c" "$fit_r" && return 0
  fi
  printf 'no preview for %s -- install chafa or ffmpeg\n' "${img_file##*/}"
  ls -lh -- "$img_file"
}

while IFS= read -r target; do
  stop_child
  rows=$(tput lines 2>/dev/null || echo 40)
  cols=$(tput cols 2>/dev/null || echo 80)
  reset_term
  printf '\033[H\033[2J'
  if [ -d "$target" ]; then
    tmp_out=$(mktemp /tmp/trek-out-XXXXXX)
    { eza -la --icons --color=always -- "$target" 2>/dev/null || ls -la -- "$target"; } | head -n 2000 > "$tmp_out"
    show_paged "$tmp_out"
  elif [ -f "$target" ]; then
    ext=$(printf '%s' "${target##*.}" | tr '[:upper:]' '[:lower:]')
    [ "$ext" = "$(printf '%s' "$target" | tr '[:upper:]' '[:lower:]')" ] && ext=""
    case "$ext" in
      png|jpg|jpeg|gif|bmp|webp|tiff|tif|ico|avif|ppm|pgm|xpm|svg|jxl|heic)
        show_image "$target" "$cols" "$rows" ;;
      mp4|mkv|webm|mov|avi|m4v|flv|wmv|ogv|mpeg|mpg|ts|3gp)
        if command -v mpv >/dev/null 2>&1; then
          mpv --vo=kitty --vo-kitty-alt-screen=no --vo-kitty-use-shm=no \
            --vo-kitty-cols="$cols" --vo-kitty-rows="$rows" \
            --no-config --really-quiet --no-input-terminal --no-osd-bar --osd-level=0 \
            --loop-file=inf --mute=yes -- "$target" </dev/null 2>/dev/null &
          child_pid=$!
        elif command -v ffmpeg >/dev/null 2>&1; then
          tmp_img=$(mktemp /tmp/trek-vid-XXXXXX.png)
          if ffmpeg -v error -y -ss 1 -i "$target" -frames:v 1 "$tmp_img" 2>/dev/null \
            || ffmpeg -v error -y -i "$target" -frames:v 1 "$tmp_img" 2>/dev/null; then
            show_image "$tmp_img" "$cols" "$rows"
          else
            ls -lh -- "$target"
          fi
        else
          ls -lh -- "$target"
        fi ;;
      pdf)
        tmp_img=$(mktemp /tmp/trek-pdf-XXXXXX.png)
        if command -v pdftoppm >/dev/null 2>&1 \
          && pdftoppm -png -f 1 -l 1 -singlefile -r 150 -- "$target" "${tmp_img%.png}" 2>/dev/null \
          && [ -s "$tmp_img" ]; then
          show_image "$tmp_img" "$cols" "$rows"
        elif command -v mutool >/dev/null 2>&1 \
          && mutool draw -q -F png -r 150 -o "$tmp_img" -- "$target" 1 2>/dev/null \
          && [ -s "$tmp_img" ]; then
          show_image "$tmp_img" "$cols" "$rows"
        elif command -v gs >/dev/null 2>&1 \
          && gs -q -dNOPAUSE -dBATCH -sDEVICE=png16m -r150 -dFirstPage=1 -dLastPage=1 -sOutputFile="$tmp_img" -- "$target" 2>/dev/null \
          && [ -s "$tmp_img" ]; then
          show_image "$tmp_img" "$cols" "$rows"
        elif command -v pdftotext >/dev/null 2>&1; then
          tmp_out=$(mktemp /tmp/trek-out-XXXXXX)
          pdftotext -f 1 -l 20 -- "$target" - 2>/dev/null | head -n 2000 > "$tmp_out"
          show_paged "$tmp_out"
        elif command -v pdfinfo >/dev/null 2>&1; then
          tmp_out=$(mktemp /tmp/trek-out-XXXXXX)
          pdfinfo -- "$target" 2>/dev/null | head -n 2000 > "$tmp_out"
          show_paged "$tmp_out"
        else
          printf '%s\n\nPDF inline preview needs pdftoppm (poppler-utils) or mutool (mupdf).\n' "${target##*/}"
          ls -lh -- "$target"
        fi ;;
      mp3|flac|wav|ogg|opus|m4a|aac|wma|aiff)
        if command -v ffmpeg >/dev/null 2>&1; then
          tmp_img=$(mktemp /tmp/trek-art-XXXXXX.png)
          art_rows=$((rows / 2))
          [ "$art_rows" -lt 4 ] && art_rows=4
          if ffmpeg -v error -y -i "$target" -an -vcodec png -frames:v 1 "$tmp_img" 2>/dev/null && [ -s "$tmp_img" ]; then
            show_image "$tmp_img" "$cols" "$art_rows"
            printf '\033[%d;1H' $((art_rows + 2))
          fi
        fi
        if command -v ffprobe >/dev/null 2>&1; then
          ffprobe -v error -show_entries format=format_long_name,duration,bit_rate:format_tags=title,artist,album,date -of default=noprint_wrappers=1 -- "$target" 2>/dev/null | head -n "$rows"
        else
          ls -lh -- "$target"
        fi ;;
      zip|jar|whl)
        tmp_out=$(mktemp /tmp/trek-out-XXXXXX)
        { unzip -l -- "$target" 2>/dev/null || ls -lh -- "$target"; } | head -n 2000 > "$tmp_out"
        show_paged "$tmp_out" ;;
      tar|tgz|tbz2|txz|tzst|gz|bz2|xz|zst)
        tmp_out=$(mktemp /tmp/trek-out-XXXXXX)
        { tar -tvf -- "$target" 2>/dev/null || ls -lh -- "$target"; } | head -n 2000 > "$tmp_out"
        show_paged "$tmp_out" ;;
      7z)
        tmp_out=$(mktemp /tmp/trek-out-XXXXXX)
        { 7z l -- "$target" 2>/dev/null || ls -lh -- "$target"; } | head -n 2000 > "$tmp_out"
        show_paged "$tmp_out" ;;
      rar)
        tmp_out=$(mktemp /tmp/trek-out-XXXXXX)
        { unrar l -- "$target" 2>/dev/null || ls -lh -- "$target"; } | head -n 2000 > "$tmp_out"
        show_paged "$tmp_out" ;;
      json)
        tmp_out=$(mktemp /tmp/trek-out-XXXXXX)
        { jq -C . -- "$target" 2>/dev/null \
          || bat --color=always --style=numbers --paging=never --line-range=:2000 -- "$target" 2>/dev/null \
          || head -c 200000 -- "$target"; } | head -n 2000 > "$tmp_out"
        show_paged "$tmp_out" ;;
      *)
        tmp_out=$(mktemp /tmp/trek-out-XXXXXX)
        { bat --color=always --style=numbers --paging=never --line-range=:2000 -- "$target" 2>/dev/null \
          || head -c 200000 -- "$target"; } | head -n 2000 > "$tmp_out"
        show_paged "$tmp_out" ;;
    esac
  fi
done < "`
READER_TAIL :: `"
`

runtime_dir :: proc(allocator := context.allocator) -> string {
	base := os.get_env("XDG_RUNTIME_DIR", context.temp_allocator)
	if base == "" do base = "/tmp"
	path, _ := filepath.join([]string{base, "trek"}, allocator)
	return path
}


// Create the preview FIFO and reader script and open the write descriptor.
prepare_channel :: proc(state: ^Preview) -> (string, bool) {
	dir := runtime_dir(context.temp_allocator)
	if os.make_directory_all(dir) != nil && !os.exists(dir) do return "", false
	_ = os.chmod(dir, os.Permissions{.Read_User, .Write_User, .Execute_User})

	pid := os.get_pid()
	state.fifo_path = fmt.aprintf("%s/preview-%d.fifo", dir, pid, allocator = state.allocator)
	state.script_path = fmt.aprintf("%s/preview-%d.sh", dir, pid, allocator = state.allocator)

	os.remove(state.fifo_path)
	path := strings.clone_to_cstring(state.fifo_path, context.temp_allocator)
	if posix.mkfifo(path, {.IRUSR, .IWUSR}) != .OK do return "", false

	script := strings.concatenate({READER_HEAD, state.fifo_path, READER_TAIL}, context.temp_allocator)
	if os.write_entire_file(state.script_path, transmute([]byte)script) != nil do return "", false

	state.fifo = posix.open(path, {.RDWR, .NONBLOCK, .CLOEXEC})
	if state.fifo < 0 do return "", false

	return fmt.aprintf("sh %s", state.script_path, allocator = context.temp_allocator), true
}

// Toggle preview via the configured backend and return a footer status string.
toggle :: proc(state: ^Preview) -> string {
	if !state.available do return "no preview provider configured"
	if state.active {
		close(state)
		return "preview off"
	}

	req := Open_Request {
		title  = "preview",
		shrink = state.shrink,
	}
	explorer: Rect
	beside: Rect

	if state.backend.has_geometry {
		saved, gerr := state.backend.geometry(state.backend.userdata, state.allocator)
		if !saved.known {
			delete(saved.id, state.allocator)
			if gerr != "" {
				defer delete(gerr, state.allocator)
				return set_status(state, gerr)
			}
			return "preview could not read pane geometry"
		}
		delete(state.saved.id, state.allocator)
		state.saved = saved
		room: bool
		explorer, beside, room = split(state.saved, state.shrink)
		if !room {
			delete(state.saved.id, state.allocator)
			state.saved = {}
			return "no room beside the explorer"
		}
		beside.id = state.saved.id
		explorer.id = state.saved.id
		req.has_rect = true
		req.rect = beside
		req.width = beside.width
	} else {
		req.width = clamp(state.shrink, MIN_PREVIEW, 80) if state.shrink > 0 else 50
	}

	command, ch_ok := prepare_channel(state)
	if !ch_ok {
		close(state)
		return "preview could not start"
	}
	req.command = command
	req.fifo = state.fifo_path
	req.script = state.script_path

	opened, oerr := state.backend.open(state.backend.userdata, req)
	if !opened {
		close(state)
		if oerr != "" {
			defer delete(oerr, state.allocator)
			return set_status(state, oerr)
		}
		return "preview could not start"
	}
	state.opened = true

	if state.backend.has_geometry && state.backend.has_move {
		state.backend.move(state.backend.userdata, explorer)
		state.moved = true
		standing, _ := state.backend.geometry(state.backend.userdata, context.temp_allocator)
		if !standing.known || overlaps(standing, beside) {
			close(state)
			return "preview could not move explorer aside"
		}
	}

	if state.backend.has_focus {
		state.backend.focus(state.backend.userdata)
	}
	state.active = true
	return "preview on"
}

// Send the currently selected path to the running preview reader.
follow :: proc(state: ^Preview, path: string) {
	if !state.active || state.fifo < 0 do return
	if path == state.shown do return
	delete(state.shown, state.allocator)
	state.shown = strings.clone(path, state.allocator)
	if path == "" do return

	line := fmt.aprintf("%s\n", path, allocator = context.temp_allocator)
	written := posix.write(state.fifo, raw_data(line), uint(len(line)))
	if written < 0 do close(state)
}

close :: proc(state: ^Preview) {
	if state.fifo >= 0 {
		posix.close(state.fifo)
		state.fifo = -1
	}
	if state.fifo_path != "" {
		os.remove(state.fifo_path)
		delete(state.fifo_path, state.allocator)
		state.fifo_path = ""
	}
	if state.script_path != "" {
		os.remove(state.script_path)
		delete(state.script_path, state.allocator)
		state.script_path = ""
	}
	if state.opened && state.backend.has_close {
		state.backend.close(state.backend.userdata)
	}
	if state.moved && state.saved.known {
		if state.backend.has_move {
			state.backend.move(state.backend.userdata, state.saved)
		}
		if state.backend.has_focus {
			state.backend.focus(state.backend.userdata)
		}
	}
	delete(state.saved.id, state.allocator)
	state.saved = {}
	delete(state.shown, state.allocator)
	state.shown = ""
	state.opened = false
	state.moved = false
	state.active = false
}
