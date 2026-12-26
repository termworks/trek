# Changelog

## [0.1.24] - 2026-12-26

### <!-- 1 -->🐛 Bug Fixes

- Retry unix socket I/O on EINTR

## [0.1.23] - 2026-12-22

### <!-- 0 -->⛰️  Features

- Make preview and shell hooks lua-driven

## [0.1.22] - 2026-12-22

### <!-- 0 -->⛰️  Features

- Add NO_OSC44XXX env var

## [0.1.21] - 2026-12-22

### <!-- 0 -->⛰️  Features

- Modal select, OSC 72, and glass modals

## [0.1.20] - 2026-12-20

### <!-- 1 -->🐛 Bug Fixes

- Center scaled icons and sync sidebar

## [0.1.19] - 2026-12-20

### <!-- 0 -->⛰️  Features

- Add configurable sidebar icon scale

## [0.1.18] - 2026-12-20

### <!-- 0 -->⛰️  Features

- Delegate sidebar to pixy layer box

## [0.1.17] - 2026-12-18

### <!-- 0 -->⛰️  Features

- Migrate spark OSC to 44402

## [0.1.16] - 2026-12-15

### <!-- 1 -->🐛 Bug Fixes

- Harden client stub decode and uid

## [0.1.15] - 2026-12-15

### <!-- 1 -->🐛 Bug Fixes

- Unify socket dir and harden rpc

## [0.1.14] - 2026-12-10

### <!-- 7 -->⚙️ Miscellaneous Tasks

- Migrate .muros.lua to .cast.lua

## [0.1.13] - 2026-12-09

### <!-- 0 -->⛰️  Features

- Emit boot, dialog, type, click fx

## [0.1.12] - 2026-12-09

### <!-- 0 -->⛰️  Features

- Add external decor painter and OSC sparks

## [0.1.11] - 2026-12-07

### <!-- 1 -->🐛 Bug Fixes

- Page text with less --mouse

## [0.1.10] - 2026-12-07

### <!-- 0 -->⛰️  Features

- Add mpv video, pdf, media previews

## [0.1.9] - 2026-12-07

### <!-- 1 -->🐛 Bug Fixes

- Map file colors to lule defined palette

### <!-- 7 -->⚙️ Miscellaneous Tasks

- Drop github nix-cache, built by muros
- Build releases on build.bresilla.com
- Publish to cache.bresilla.com
- Retain five package revisions

## [0.1.8] - 2026-10-04

### <!-- 6 -->🧪 Testing

- Isolate PTY smoke fixture

## [0.1.7] - 2026-10-04

### <!-- 1 -->🐛 Bug Fixes

- Link Lua on ARM64

## [0.1.6] - 2026-10-04

### <!-- 0 -->⛰️  Features

- Show images, not just text
- Show images, not just text

### <!-- 1 -->🐛 Bug Fixes

- Backticks ended the script's raw string

### <!-- 7 -->⚙️ Miscellaneous Tasks

- Package trek and cache tagged releases

## [0.1.5] - 2026-08-29

### <!-- 0 -->⛰️  Features

- Plugin list, and a share/ like its siblings
- Shrink the explorer and hold the cursor

### <!-- 1 -->🐛 Bug Fixes

- Build the reader script without a formatter

### <!-- 2 -->🚜 Refactor

- [**breaking**] A runtimepath, the way neovim does it

### <!-- 7 -->⚙️ Miscellaneous Tasks

- Install the config with the binary
- Ship the config this repo is built against

## [0.1.4] - 2026-08-28

### <!-- 0 -->⛰️  Features

- Show the selected row in a hexe float
- Land the cursor on a row at launch
- Tell oslo where the walk went

### <!-- 1 -->🐛 Bug Fixes

- Place the float where hexe actually puts it
- Name the path that does not exist

## [0.1.3] - 2026-08-25

## [0.1.2] - 2026-08-25

### <!-- 0 -->⛰️  Features

- Add a tags plugin and revisit late tabs
- Push events to subscribers
- Answer other programs over a control socket
- Discover plugins from a config directory

### <!-- 1 -->🐛 Bug Fixes

- Let each tab carry its own icon
- Keep the tags icon out of the source
- Port git's own graph.c lane engine

## [0.1.1] - 2026-08-24

### <!-- 0 -->⛰️  Features

- Record asciinema casts for the readme
- Render refs as coloured chips
- Unify dialogs and add a shortcut list
- Mirror the activity strip in the scrollbar
- Wrap long names at separators
- Wrap file paths instead of truncating
- Reflow commit entries like git wrapping
- Lay commits out like git tree
- Remember selection and shorten paths
- Add sized, placeable viewport
- Make activity bar entries conditional
- Add explorer mode and cwd reporting
- Adopt lis icons, guides and git glyphs

### <!-- 1 -->🐛 Bug Fixes

- Bound command execution with a deadline
- Repair node ownership and error paths
- Narrow activity bar to three columns
- Tighten activity bar spacing
- Make activity strip visible and centered

### <!-- 2 -->🚜 Refactor

- Drop settings, themes and tree git markers
- Reduce to three lists and one commit

## [0.0.0] - 2026-08-24

### <!-- 0 -->⛰️  Features

- Vertical activity bar on themed palette
- Match herdr sidebar visuals
- Persist preferences and tree
- Embed configurable Lua runtime
- Add commit lane rendering
- Add multi-repo workflows
- Add status and staging core
- Add tabbed file tree
- Add terminal and layout core
- Odin reinit
- Refactor `lis` to use ncurses for UI
- Improve terminal rendering and options
- Implement the `lis` file browser as an executable
- Introduce "lis" interactive file browser utility

### <!-- 1 -->🐛 Bug Fixes

- Keep idle terminal session alive
- Complete interaction contracts

### <!-- 2 -->🚜 Refactor

- Drop vestigial suggest glyph

