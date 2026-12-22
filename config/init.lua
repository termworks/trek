local trek = require("trek")


-- Settings are assigned. Anything left unmentioned keeps its default, so this file is
-- the difference from stock rather than a copy of it.

trek.hidden = false
trek.start_tab = "tree"
-- Sidebar icon size multiplier (1 = default single-cell, 2 = 2x via Kitty OSC 66).
-- trek.icon_scale = 1

-- The viewport, when trek should not fill the terminal. Cells or a share of the screen:
-- `60` is sixty columns, `"50%"` is half of whatever the window is now, which is the
-- form that survives a resize.
--
-- Left unset here because the shell that opens trek usually decides — oslo's `nav` sizes
-- the float it draws trek in.
-- trek.width = "50%"
-- trek.height = "80%"
-- trek.align = "center"

-- How much of its own width the explorer gives up when `p` opens a preview beside it.
trek.preview_shrink = 40

-- Multiplexer-neutral preview provider: uses hexe floats when inside hexe,
-- or tmux horizontal splits when inside tmux.
local hexe_sock = os.getenv("HEXE_PANE_API_SOCKET")
if hexe_sock and hexe_sock ~= "" then
  trek.preview = {
    geometry = function()
      local res = trek.sys.unix_rpc(hexe_sock, '{"call":"pane"}')
      local pane = res and res.ok and res.result and res.result[1]
      if not pane or not pane.is_float then
        return nil, "preview needs a float to sit beside"
      end
      return {
        x = pane.pos_x_pct,
        y = pane.pos_y_pct,
        width = pane.width_pct,
        height = pane.height_pct,
        id = pane.uuid,
      }
    end,
    open = function(p)
      local size = string.format("%d,%d,%d,%d", p.rect.width, p.rect.height, p.rect.x - 50, p.rect.y - 50)
      local env = (p.rect.id and p.rect.id ~= "") and { HEXE_PANE_UUID = p.rect.id } or nil
      return trek.sys.spawn({
        "hexe", "terminal", "float",
        "--title", p.title,
        "--size", size,
        "--command", p.command,
      }, { env = env })
    end,
    move = function(rect)
      trek.sys.unix_rpc(hexe_sock, string.format('{"call":"geometry","arg":{"x":%d,"width":%d}}', rect.x, rect.width))
    end,
    focus = function()
      trek.sys.unix_rpc(hexe_sock, '{"call":"focus"}')
    end,
    focused = function()
      local res = trek.sys.unix_rpc(hexe_sock, '{"call":"pane"}')
      local pane = res and res.ok and res.result and res.result[1]
      if not pane or pane.focused == nil then return true end
      return pane.focused
    end,
  }
elseif os.getenv("TMUX") then
  trek.preview = {
    open = function(p)
      local res = trek.sys.run({
        "tmux", "split-window", "-h", "-d", "-P", "-F", "#{pane_id}",
        "-l", tostring(p.width) .. "%", p.command,
      })
      if not res.ok then return false, "tmux could not open preview split" end
      return res.stdout:gsub("%s+$", "")
    end,
    close = function(pane_id)
      if pane_id and pane_id ~= "" then
        trek.sys.run({ "tmux", "kill-pane", "-t", pane_id })
      end
    end,
  }
end

-- Delegate chrome (header, footer, dialog title, empty banner) to any serve --stdio
-- painter such as pixy. Unset fields fall back to trek's built-in chrome.
-- trek.decor = {
--   exec = "pixy serve --stdio",
--   header = "trek.header",
--   footer = "trek.footer",
--   dialog = "trek.dialog",
--   empty = "trek.empty",
--   sidebar = "trek.sidebar",
--   refresh_ms = 250,
-- }
--
-- Emit OSC 44401 events (`topic = "trek"`) for external spark engines (auto when
-- $HEXE_EVENTS, $TERM_EXT_OSC (`44401:1`), or $TREK_SPARK is set).
-- trek.sparks = true


-- Keys are registered per tab, keyed by the chord, so binding the same one twice
-- replaces rather than stacks.
--
-- `ctx` carries the row under the cursor and the ways to act on it: ctx.root, ctx.row,
-- ctx.exec, ctx.goto_tab, ctx.reveal, ctx.stage, ctx.suspend.

trek.keys.tree["ctrl+e"] = function(ctx)
  if ctx.row and not ctx.row.is_dir then
    ctx.suspend({os.getenv("EDITOR") or "vi", ctx.row.path})
  end
end

trek.keys.changes["ctrl+s"] = function(ctx)
  if ctx.row then ctx.stage(ctx.row.path) end
end


-- Handlers are registered, and registering again adds another rather than replacing the
-- first: one thing per function, several functions per event.
--
-- `on.root` is trek moving to a different directory; `on.open` is a row being opened.
-- Sync the parent shell's cwd when running inside oslo (fire-and-forget over $OSLO_SOCK).
local oslo_sock = os.getenv("OSLO_SOCK")
if oslo_sock and oslo_sock ~= "" then
  local json_escapes = {
    ['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b',
    ['\f'] = '\\f', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t',
  }
  trek.on.root(function(path)
    if type(path) ~= "string" or path == "" then return end
    local esc = path:gsub('[%c"\\]', function(c)
      return json_escapes[c] or string.format('\\u%04x', c:byte())
    end)
    trek.sys.unix_send(oslo_sock, '{"call":"cd","args":["' .. esc .. '"]}')
  end)
end


-- Tabs are registered the same way plugins register theirs — see plugin/tags.lua for
-- one that ships. `when` decides whether the tab belongs in the activity bar at all; it
-- runs on root changes, so it may do real work.

-- trek.tab("todo", {
--   icon = "\u{f0ae}",
--   title = "TODO",
--   when = function(ctx)
--     local result = ctx.exec({"test", "-d", ctx.root .. "/.git"})
--     return result ~= nil and result.success
--   end,
--   rows = function(ctx)
--     local result = ctx.exec({"rg", "--line-number", "TODO", ctx.root})
--     if result == nil then return {trek.text("  scanning…", {dim = true})} end
--     return {trek.text(result.stdout)}
--   end,
-- })
