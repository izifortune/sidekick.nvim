local Config = require("sidekick.config")
local Util = require("sidekick.util")

---@class sidekick.cli.muxer.Wezterm: sidekick.cli.Session
---@field wezterm_pane_id integer
local M = {}
M.__index = M

---@return sidekick.cli.terminal.Cmd?
function M:attach()
  if self.wezterm_pane_id then
    -- Focus the existing external pane; no terminal cmd needed
    Util.exec(
      { "wezterm", "cli", "activate-pane", "--pane-id", tostring(self.wezterm_pane_id) },
      { notify = false }
    )
  end
end

function M:init()
  if self.started then
    self.external = self.mux_session ~= vim.env.WEZTERM_PANE
  else
    self.external = vim.env.WEZTERM_PANE ~= nil and Config.cli.mux.create ~= "terminal"
    self.mux_session = self.sid
  end
  self.priority = self.external and 10 or 50
end

---@return sidekick.cli.terminal.Cmd?
function M:start()
  if not self.external then
    -- Embedded in a Neovim terminal window; delegate to the terminal backend
    return { cmd = self.tool.cmd, env = self.tool.env }
  end

  local spawn_cmd = { "wezterm", "cli" }

  if Config.cli.mux.create == "split" then
    vim.list_extend(spawn_cmd, { "split-pane", "--cwd", self.cwd })
    spawn_cmd[#spawn_cmd + 1] = Config.cli.mux.split.vertical and "--right" or "--bottom"
    local size = Config.cli.mux.split.size
    if size and size < 1 then
      vim.list_extend(spawn_cmd, { "--percent", tostring(math.floor(size * 100)) })
    end
    Util.info(("Started **%s** in a new WezTerm split"):format(self.tool.name))
  else
    -- "window" creates a new OS window; "tab" (default) creates a new tab
    vim.list_extend(spawn_cmd, { "spawn", "--cwd", self.cwd })
    if Config.cli.mux.create == "window" then
      spawn_cmd[#spawn_cmd + 1] = "--new-window"
    end
    Util.info(("Started **%s** in a new WezTerm tab"):format(self.tool.name))
  end

  -- Inject environment variables supported by `wezterm cli spawn/split-pane`
  for key, value in pairs(self.tool.env or {}) do
    if value ~= false then
      vim.list_extend(spawn_cmd, { "--set-environment", key, tostring(value) })
    end
  end

  spawn_cmd[#spawn_cmd + 1] = "--"
  vim.list_extend(spawn_cmd, self.tool.cmd)

  local lines = Util.exec(spawn_cmd, { notify = true })
  if lines and lines[1] then
    local pane_id = tonumber(lines[1])
    if pane_id then
      self.wezterm_pane_id = pane_id
      self.mux_session = tostring(pane_id)
      self.started = true
      Util.set_state("wezterm-" .. pane_id, { tool = self.tool.name, cwd = self.cwd })
    end
  end
end

function M:is_running()
  if not self.wezterm_pane_id then
    return false
  end
  for _, pane in ipairs(M.panes()) do
    if pane.id == self.wezterm_pane_id then
      return true
    end
  end
  return false
end

---Send text to a WezTerm pane
function M:send(text)
  if not self.wezterm_pane_id then
    return
  end
  Util.exec(
    { "wezterm", "cli", "send-text", "--pane-id", tostring(self.wezterm_pane_id), "--", text },
    { notify = false }
  )
end

---Send a newline to submit the current input
function M:submit()
  if not self.wezterm_pane_id then
    return
  end
  Util.exec(
    { "wezterm", "cli", "send-text", "--no-paste", "--pane-id", tostring(self.wezterm_pane_id), "--", "\n" },
    { notify = false }
  )
end

---@return sidekick.wezterm.Pane[]
function M.panes()
  local lines = Util.exec({ "wezterm", "cli", "list", "--format", "json" }, { notify = false })
  if not lines then
    return {}
  end
  local ok, data = pcall(vim.fn.json_decode, table.concat(lines, "\n"))
  if not ok or type(data) ~= "table" then
    return {}
  end
  local panes = {} ---@type sidekick.wezterm.Pane[]
  for _, entry in ipairs(data) do
    ---@class sidekick.wezterm.Pane
    panes[#panes + 1] = {
      id = entry.pane_id, ---@type integer
      -- WezTerm reports cwd as a file:// URI; strip the scheme and host
      cwd = (entry.cwd or ""):gsub("^file://[^/]*", ""), ---@type string
      title = entry.title, ---@type string
    }
  end
  return panes
end

function M.sessions()
  local panes = M.panes()
  local ret = {} ---@type sidekick.cli.session.State[]
  local Terminal = require("sidekick.cli.terminal")

  local function find_pids(pane_id)
    local pids = {} ---@type integer[]
    for _, t in pairs(Terminal.terminals) do
      if t.mux_backend == "wezterm" and t.wezterm_pane_id == pane_id then
        vim.list_extend(pids, t.pids or {})
      end
    end
    return pids
  end

  -- Cross-reference live panes with persisted state to identify managed sessions
  for _, pane in ipairs(panes) do
    local state = Util.get_state("wezterm-" .. pane.id)
    if state then
      ret[#ret + 1] = {
        id = ("wezterm %d"):format(pane.id),
        cwd = state.cwd or pane.cwd,
        tool = state.tool,
        mux_session = tostring(pane.id),
        wezterm_pane_id = pane.id,
        pids = find_pids(pane.id),
      }
    end
  end

  return ret
end

---Capture the visible text of the pane
function M:dump()
  if not self.wezterm_pane_id then
    return
  end
  local _, ret = Util.exec(
    { "wezterm", "cli", "get-text", "--pane-id", tostring(self.wezterm_pane_id) },
    { notify = false }
  )
  return ret
end

return M
