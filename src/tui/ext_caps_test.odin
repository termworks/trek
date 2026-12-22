package tui

import "core:testing"

@(test)
test_ext_osc_parse_spec_and_probe_replies :: proc(t: ^testing.T) {
	caps := ext_osc_parse_spec("44000:1,44200:1,44300:1,44401:1")
	testing.expect(t, caps.has_44200)
	testing.expect(t, caps.has_44300)
	testing.expect(t, caps.has_44401)
	testing.expect(t, !caps.has_44600)

	probed: Ext_Osc_Caps
	reply := "\x1b]44000;have;44000:1,44200:1,44300:1\x1b\\\x1b]44600;have;1;theme=tsugumori\x1b\\\x1b[?62;4c"
	testing.expect(t, ext_osc_parse_probe_replies(&probed, transmute([]byte)(reply)))
	testing.expect(t, probed.has_44200)
	testing.expect(t, probed.has_44300)
	testing.expect(t, probed.has_44600)
	testing.expect(t, !probed.has_44401)

	plain: Ext_Osc_Caps
	testing.expect(t, !ext_osc_parse_probe_replies(&plain, transmute([]byte)(string("\x1b[?62;4c"))))
	testing.expect(t, !plain.has_44200)
	testing.expect(t, !plain.has_44600)

	testing.expect(t, ext_osc_disabled_value("1"))
	testing.expect(t, ext_osc_disabled_value("true"))
	testing.expect(t, !ext_osc_disabled_value(""))
	testing.expect(t, !ext_osc_disabled_value("0"))
	testing.expect(t, !ext_osc_disabled_value("false"))
	testing.expect(t, !ext_osc_disabled_value("off"))
}
