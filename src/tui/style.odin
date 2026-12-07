package tui

Color_Kind :: enum {
	Default,
	Indexed,
	RGB,
}

Color :: struct {
	kind:  Color_Kind,
	index: u8,
	r:     u8,
	g:     u8,
	b:     u8,
}

DEFAULT_COLOR :: Color{kind = .Default}

default_color :: proc() -> Color {
	return DEFAULT_COLOR
}

indexed_color :: proc(index: u8) -> Color {
	return Color{kind = .Indexed, index = index}
}

rgb :: proc(r, g, b: u8) -> Color {
	return Color{kind = .RGB, r = r, g = g, b = b}
}

// lule defined semantic palette at indices 16..39.
LULE_DEFINED_RGB :: [24][3]u8{
	{228, 228, 228},
	{148, 148, 148},
	{198, 198, 132},
	{227, 199, 138},
	{238, 239, 159},
	{222, 147, 95},
	{240, 143, 133},
	{225, 150, 162},
	{255, 203, 251},
	{133, 220, 130},
	{136, 196, 95},
	{54, 198, 146},
	{126, 218, 200},
	{128, 160, 255},
	{138, 175, 255},
	{116, 178, 255},
	{173, 205, 243},
	{174, 129, 255},
	{207, 135, 238},
	{230, 94, 114},
	{255, 81, 137},
	{255, 84, 84},
	{244, 175, 111},
	{205, 172, 252},
}

// Nearest index in lule's defined palette (16..39), lifting dark chromatic RGB inputs.
cube :: proc(r, g, b: u8) -> Color {
	tr, tg, tb := int(r), int(g), int(b)
	hi := max(tr, max(tg, tb))
	lo := min(tr, min(tg, tb))
	if hi > 0 && hi < 200 && (hi - lo) > 25 {
		tr = min(tr * 225 / hi, 255)
		tg = min(tg * 225 / hi, 255)
		tb = min(tb * 225 / hi, 255)
	}
	best_index := 0
	best_dist := max(int)
	for entry, i in LULE_DEFINED_RGB {
		dr := tr - int(entry[0])
		dg := tg - int(entry[1])
		db := tb - int(entry[2])
		dist := dr * dr + dg * dg + db * db
		if dist < best_dist {
			best_dist = dist
			best_index = i
		}
	}
	return Color{kind = .Indexed, index = u8(16 + best_index)}
}

Attribute :: enum {
	Bold,
	Dim,
	Italic,
	Underline,
	Reverse,
}

Attributes :: bit_set[Attribute]

Style :: struct {
	fg:    Color,
	bg:    Color,
	attrs: Attributes,
}

PLAIN_STYLE :: Style{fg = DEFAULT_COLOR, bg = DEFAULT_COLOR}

plain_style :: proc() -> Style {
	return PLAIN_STYLE
}

merge_style :: proc(base, overlay: Style) -> Style {
	result := base
	if overlay.fg.kind != .Default {
		result.fg = overlay.fg
	}
	if overlay.bg.kind != .Default {
		result.bg = overlay.bg
	}
	result.attrs += overlay.attrs
	return result
}
