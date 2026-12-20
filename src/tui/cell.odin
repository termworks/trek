package tui

import "core:fmt"
import "core:os"
import "core:strings"
import "core:unicode/utf8"

Cell :: struct {
	rune:         rune,
	style:        Style,
	continuation: bool,
	scale:        u8,
}

Buffer :: struct {
	width:    int,
	height:   int,
	cells:    [dynamic]Cell,
	previous: [dynamic]Cell,
	dirty:    bool,
}

blank_cell :: proc(style := PLAIN_STYLE) -> Cell {
	return Cell{rune = ' ', style = style}
}

buffer_init :: proc(buffer: ^Buffer, width, height: int, allocator := context.allocator) {
	buffer.width = max(width, 0)
	buffer.height = max(height, 0)
	count := buffer.width * buffer.height
	buffer.cells = make([dynamic]Cell, count, allocator)
	buffer.previous = make([dynamic]Cell, count, allocator)
	for index in 0 ..< count {
		buffer.cells[index] = blank_cell()
		buffer.previous[index] = Cell{rune = 0}
	}
	buffer.dirty = true
}

buffer_destroy :: proc(buffer: ^Buffer) {
	delete(buffer.cells)
	delete(buffer.previous)
	buffer^ = {}
}

buffer_resize :: proc(buffer: ^Buffer, width, height: int) {
	if width == buffer.width && height == buffer.height {
		return
	}
	allocator := buffer.cells.allocator
	delete(buffer.cells)
	delete(buffer.previous)
	buffer_init(buffer, width, height, allocator)
}

buffer_clear :: proc(buffer: ^Buffer, style := PLAIN_STYLE) {
	cell := blank_cell(style)
	for index in 0 ..< len(buffer.cells) {
		buffer.cells[index] = cell
	}
	buffer.dirty = true
}

buffer_invalidate :: proc(buffer: ^Buffer) {
	for index in 0 ..< len(buffer.previous) do buffer.previous[index] = Cell{rune = 0}
	buffer.dirty = true
}

buffer_index :: proc(buffer: ^Buffer, x, y: int) -> (int, bool) {
	if x < 0 || y < 0 || x >= buffer.width || y >= buffer.height {
		return 0, false
	}
	return y * buffer.width + x, true
}

buffer_get :: proc(buffer: ^Buffer, x, y: int) -> (Cell, bool) {
	index, ok := buffer_index(buffer, x, y)
	if !ok {
		return {}, false
	}
	return buffer.cells[index], true
}

buffer_set :: proc(buffer: ^Buffer, x, y: int, cell: Cell) {
	index, ok := buffer_index(buffer, x, y)
	if !ok {
		return
	}
	buffer.cells[index] = cell
	buffer.dirty = true
}

buffer_fill :: proc(buffer: ^Buffer, rect: Rect, style := PLAIN_STYLE, value := ' ') {
	for y in rect.y ..< rect.y + rect.height {
		for x in rect.x ..< rect.x + rect.width {
			buffer_set(buffer, x, y, Cell{rune = value, style = style})
		}
	}
}

buffer_draw_text :: proc(buffer: ^Buffer, x, y: int, value: string, style := PLAIN_STYLE, limit := -1) -> int {
	column := x
	max_column := buffer.width
	if limit >= 0 {
		max_column = min(max_column, x + limit)
	}
	clusters, _, _, _ := utf8.decode_grapheme_clusters(value, allocator = context.allocator)
	defer delete(clusters)
	for cluster, index in clusters {
		if column + cluster.width > max_column {
			break
		}
		end := len(value)
		if index + 1 < len(clusters) {
			end = clusters[index + 1].byte_index
		}
		grapheme := value[cluster.byte_index:end]
		r, _ := utf8.decode_rune(grapheme)
		buffer_set(buffer, column, y, Cell{rune = r, style = style})
		for offset in 1 ..< cluster.width {
			buffer_set(buffer, column + offset, y, Cell{rune = ' ', style = style, continuation = true})
		}
		column += cluster.width
	}
	return column - x
}

buffer_draw_scaled_icon :: proc(buffer: ^Buffer, x, y: int, value: string, scale: int, style := PLAIN_STYLE) {
	if scale <= 1 {
		buffer_draw_text(buffer, x, y, value, style, 1)
		return
	}
	s := clamp(scale, 2, 7)
	r, _ := utf8.decode_rune_in_string(value)
	if r == utf8.RUNE_ERROR || r == 0 do r = ' '
	for dy in 0 ..< s {
		for dx in 0 ..< s {
			if dx == 0 && dy == 0 {
				buffer_set(buffer, x, y, Cell{rune = r, style = style, scale = u8(s)})
			} else {
				buffer_set(buffer, x + dx, y + dy, Cell{rune = ' ', style = style, continuation = true})
			}
		}
	}
}

write_color :: proc(builder: ^strings.Builder, color: Color, foreground: bool) {
	prefix := 38
	if !foreground {
		prefix = 48
	}
	switch color.kind {
	case .Default:
		if foreground {
			strings.write_string(builder, "39")
		} else {
			strings.write_string(builder, "49")
		}
	case .Indexed:
		fmt.sbprintf(builder, "%d;5;%d", prefix, color.index)
	case .RGB:
		fmt.sbprintf(builder, "%d;2;%d;%d;%d", prefix, color.r, color.g, color.b)
	}
}

write_style :: proc(builder: ^strings.Builder, style: Style) {
	strings.write_string(builder, "\x1b[0;")
	write_color(builder, style.fg, true)
	strings.write_byte(builder, ';')
	write_color(builder, style.bg, false)
	if .Bold in style.attrs do strings.write_string(builder, ";1")
	if .Dim in style.attrs do strings.write_string(builder, ";2")
	if .Italic in style.attrs do strings.write_string(builder, ";3")
	if .Underline in style.attrs do strings.write_string(builder, ";4")
	if .Reverse in style.attrs do strings.write_string(builder, ";7")
	strings.write_byte(builder, 'm')
}

buffer_render_diff :: proc(buffer: ^Buffer, allocator := context.allocator) -> string {
	if !buffer.dirty {
		return strings.clone("", allocator)
	}
	builder := strings.builder_make(allocator)
	defer strings.builder_destroy(&builder)
	active_style := plain_style()
	have_style := false
	for y in 0 ..< buffer.height {
		x := 0
		for x < buffer.width {
			index := y * buffer.width + x
			if buffer.cells[index] == buffer.previous[index] {
				x += 1
				continue
			}
			if buffer.cells[index].continuation {
				buffer.previous[index] = buffer.cells[index]
				x += 1
				continue
			}
			fmt.sbprintf(&builder, "\x1b[%d;%dH", y + 1, x + 1)
			skip_cols := 0
			for x < buffer.width {
				index = y * buffer.width + x
				cell := buffer.cells[index]
				if x > 0 && cell == buffer.previous[index] {
					break
				}
				if cell.continuation {
					buffer.previous[index] = cell
					x += 1
					if skip_cols > 0 {
						skip_cols -= 1
						continue
					}
					break
				}
				if !have_style || cell.style != active_style {
					write_style(&builder, cell.style)
					active_style = cell.style
					have_style = true
				}
				if cell.scale > 1 {
					fmt.sbprintf(&builder, "\x1b]66;s=%d:v=2:h=2;%r\x1b\\", cell.scale, cell.rune)
					skip_cols = int(cell.scale) - 1
				} else {
					strings.write_rune(&builder, cell.rune)
					encoded, n := utf8.encode_rune(cell.rune)
					_, _, w := utf8.grapheme_count(string(encoded[:n]))
					skip_cols = max(w - 1, 0)
				}
				buffer.previous[index] = cell
				x += 1
			}
		}
	}
	if have_style {
		strings.write_string(&builder, "\x1b[0m")
	}
	buffer.dirty = false
	return strings.clone(strings.to_string(builder), allocator)
}

buffer_flush :: proc(buffer: ^Buffer) -> bool {
	output := buffer_render_diff(buffer)
	defer delete(output)
	if len(output) == 0 {
		return true
	}
	_, err := os.write_string(os.stdout, output)
	return err == nil
}

// Where a sized viewport sits inside the terminal.
Align :: enum {
	Center,
	Top_Left,
	Top_Right,
	Bottom_Left,
	Bottom_Right,
}

align_parse :: proc(value: string) -> (Align, bool) {
	switch value {
	case "center": return .Center, true
	case "top-left": return .Top_Left, true
	case "top-right": return .Top_Right, true
	case "bottom-left": return .Bottom_Left, true
	case "bottom-right": return .Bottom_Right, true
	}
	return .Center, false
}

// The rect a viewport of `width` x `height` occupies in a terminal of `columns` x
// `rows`. A request of zero, or one larger than the terminal, means "all of it", so
// a configured size never makes trek smaller than the space it was given by accident.
viewport_rect :: proc(columns, rows, width, height: int, align: Align) -> Rect {
	w := width <= 0 ? columns : min(width, columns)
	h := height <= 0 ? rows : min(height, rows)
	x, y := 0, 0
	switch align {
	case .Center:
		x = (columns - w) / 2
		y = (rows - h) / 2
	case .Top_Left:
	case .Top_Right:
		x = columns - w
	case .Bottom_Left:
		y = rows - h
	case .Bottom_Right:
		x = columns - w
		y = rows - h
	}
	return Rect{x = max(x, 0), y = max(y, 0), width = w, height = h}
}

// Copy one buffer into another at an offset. Cells outside the destination are
// dropped rather than wrapping.
buffer_blit :: proc(dst: ^Buffer, src: ^Buffer, x, y: int) {
	for row in 0 ..< src.height {
		for column in 0 ..< src.width {
			source, ok := buffer_get(src, column, row)
			if !ok do continue
			buffer_set(dst, x + column, y + row, source)
		}
	}
}

// A single-line box around a rect, for a viewport that does not fill the terminal.
draw_frame :: proc(buffer: ^Buffer, rect: Rect, style: Style) {
	if rect.width < 2 || rect.height < 2 do return
	right := rect.x + rect.width - 1
	bottom := rect.y + rect.height - 1
	for x in rect.x + 1 ..< right {
		buffer_set(buffer, x, rect.y, Cell{rune = '─', style = style})
		buffer_set(buffer, x, bottom, Cell{rune = '─', style = style})
	}
	for y in rect.y + 1 ..< bottom {
		buffer_set(buffer, rect.x, y, Cell{rune = '│', style = style})
		buffer_set(buffer, right, y, Cell{rune = '│', style = style})
	}
	buffer_set(buffer, rect.x, rect.y, Cell{rune = '╭', style = style})
	buffer_set(buffer, right, rect.y, Cell{rune = '╮', style = style})
	buffer_set(buffer, rect.x, bottom, Cell{rune = '╰', style = style})
	buffer_set(buffer, right, bottom, Cell{rune = '╯', style = style})
}

// A viewport dimension, as the user said it: a count of cells, or a share of the
// terminal.
//
// Cells are exact and stop meaning what you chose the moment the window is a
// different size, which is the whole reason for the second form -- "half the screen"
// survives a resize where "60 columns" only survives a screen wide enough for it.
Extent :: struct {
	value:   int,
	percent: bool,
}

// `"60"` is cells, `"50%"` is a share. Zero means "unset", which viewport_rect reads
// as filling the terminal.
extent_parse :: proc(text: string) -> (Extent, bool) {
	if text == "" do return {}, false
	body := text
	percent := false
	if body[len(body) - 1] == '%' {
		percent = true
		body = body[:len(body) - 1]
		if body == "" do return {}, false
	}
	number := 0
	for character in body {
		if character < '0' || character > '9' do return {}, false
		number = number * 10 + int(character - '0')
		if number > 100000 do return {}, false
	}
	// A share over the whole is a typo rather than an intention, and silently clamping
	// it would hide the typo behind a window that looks almost right.
	if percent && number > 100 do return {}, false
	return Extent{value = number, percent = percent}, true
}

// The dimension in cells, against a terminal of `total`. A share always keeps at least
// one cell: rounding a small window down to nothing would draw no trek at all.
extent_cells :: proc(extent: Extent, total: int) -> int {
	if extent.value <= 0 do return 0
	if !extent.percent do return extent.value
	return max(total * extent.value / 100, 1)
}
