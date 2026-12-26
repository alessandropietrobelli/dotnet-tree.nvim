-- How much of the tree an event has to redo.
--
-- A rebuild walks every project directory and parses every project again, so
-- it is kept for the events that can change what the tree lists. The others
-- get less (#49):
--
--   diagnostics changed      redraw: the counts come from their own index
--   a file the tree shows    ask git again in the background; rebuild only
--   was written              when the status changed
--   a new file was written   rebuild, so it shows up
--   under a project
--   focus back, a terminal   compare the disk with what the tree was built
--   closed (lazygit), a      from; rebuild when it changed (#52), otherwise
--   shell command run        ask git again in the background (#61)
--
-- neo-tree is required lazily, so this module can be tested without it.
local M = {}

local SOURCE = "dotnet-tree"

-- neo-tree's manager, or nil before neo-tree is loaded: then there is no tree
-- to update and nothing to report.
local function manager()
  local ok, mgr = pcall(require, "neo-tree.sources.manager")
  return ok and mgr or nil
end

-- Run `fn`, reporting a failure once instead of on every keystroke or save.
local function guarded(what, fn)
  local ok, err = pcall(fn)
  if not ok then
    require("dotnet-tree.git").warn_once("refresh-" .. what, what .. " failed: " .. tostring(err))
  end
end

-- Whether a tree is on screen in the current tab, the only place neo-tree
-- renders one.
local function is_shown(state)
  if state.tabid and state.tabid ~= vim.api.nvim_get_current_tabpage() then
    return false
  end
  local ok, renderer = pcall(require, "neo-tree.ui.renderer")
  return not ok or renderer.window_exists(state)
end

local rebuilding = false

--- Whether the build in progress was started here, by an event, and not by
--- the user.
---@return boolean
function M.is_rebuilding()
  return rebuilding
end

-- Walk and parse again for the trees shown in this tab, keeping the focus
-- where it was: neo-tree's refresh may move it into the tree window.
local function rebuild_shown()
  local mgr = manager()
  if not mgr then
    return
  end
  local prev_win = vim.api.nvim_get_current_win()
  rebuilding = true
  guarded("rebuilding the tree", function()
    mgr.refresh(SOURCE)
  end)
  rebuilding = false
  if vim.api.nvim_win_is_valid(prev_win) then
    pcall(vim.api.nvim_set_current_win, prev_win)
  end
end

--- Rebuild the trees shown in this tab now, and those in other tabs when their
--- tab is entered.
function M.rebuild()
  local mgr = manager()
  if not mgr then
    return
  end
  rebuild_shown()
  guarded("marking the other tabs", function()
    mgr._for_each_state(SOURCE, function(state)
      if state.tabid and state.tabid ~= vim.api.nvim_get_current_tabpage() then
        state.dotnet_stale = true
      end
    end)
  end)
end

--- Render the nodes the tree already has, so components read their data again.
function M.redraw()
  local mgr = manager()
  if not mgr then
    return
  end
  guarded("redrawing the tree", function()
    mgr.redraw(SOURCE)
  end)
end

-- One rebuild for all the writes of a `:wa`, after they are done.
local rebuild_scheduled = false
local function schedule_rebuild()
  if rebuild_scheduled then
    return
  end
  rebuild_scheduled = true
  vim.schedule(function()
    rebuild_scheduled = false
    M.rebuild()
  end)
end

--- Ask git for the status of the solution in `sln_dir`, and rebuild when it
--- changed. Called after every rebuild, which only paints the status known
--- before it.
---@param sln_dir string
function M.git(sln_dir)
  require("dotnet-tree.git").fetch(sln_dir, M.rebuild)
end

-- The directories holding a project, from an index built by reveal.index.
local function project_dirs(index)
  local dirs = {}
  for path in pairs(index) do
    if path:match("%.[cfv][sb]?proj$") then
      dirs[vim.fs.dirname(path)] = true
    end
  end
  return dirs
end

--- Whether a file the tree does not show yet would be listed by a rebuild:
--- it sits under a directory the tree lists or under a project's directory,
--- and not under bin/, obj/ or another directory the walk skips.
---@param index table<string, string>
---@param path string normalized
---@return boolean
local function would_list(index, path)
  local dirs = project_dirs(index)
  local ignored = require("dotnet-tree.project_files").IGNORED_DIRS
  local dir = vim.fs.dirname(path)
  while dir and dir ~= "" do
    if ignored[vim.fs.basename(dir)] then
      return false
    end
    if index[dir] or dirs[dir] then
      return true
    end
    local parent = vim.fs.dirname(dir)
    if parent == dir then
      break
    end
    dir = parent
  end
  return false
end

--- What writing `path` does to the tree of each open dotnet-tree.
---@param path string absolute
function M.on_write(path)
  if not path or path == "" then
    return
  end
  local mgr = manager()
  if not mgr then
    return
  end
  path = vim.fs.normalize(path)
  local reveal = require("dotnet-tree.reveal")
  local rebuild, fetch = false, {}
  guarded("updating the tree after a write", function()
    mgr._for_each_state(SOURCE, function(state)
      local index = state.dotnet_index
      if not index or not state.dotnet_sln then
        return
      end
      if reveal.lookup(index, path) then
        fetch[require("dotnet-tree.parser.solution").dir(state.dotnet_sln)] = true
      elseif would_list(index, path) then
        rebuild = true
      end
    end)
  end)
  if rebuild then
    -- The rebuild asks git itself.
    schedule_rebuild()
    return
  end
  for sln_dir in pairs(fetch) do
    M.git(sln_dir)
  end
end

--- Milliseconds without a change on disk before it is taken as finished.
M.settle_ms = 300

-- How often a check in progress may rebuild before it gives up, until the
-- next event: something keeps writing files where the tree lists them.
local MAX_REBUILDS = 4

---@class DotnetTreeCheck
---@field settle integer milliseconds the disk has to stay still before a rebuild
---@field rebuilds integer done so far
---@field seen string|nil the changes found last time
---@field since integer|nil when changes were first found, since the last rebuild

-- The check in progress. An event starts a new one in its place: whatever the
-- old one had found still differs from the snapshot.
---@type DotnetTreeCheck|nil
local current_check = nil

---@param check DotnetTreeCheck
local function run_check(check)
  local mgr = manager()
  if not mgr then
    return
  end
  local states, changes, roots = {}, {}, {}
  mgr._for_each_state(SOURCE, function(state)
    -- One that found nothing to open has no solution, but may find one now
    if is_shown(state) then
      table.insert(states, state)
      local diff = state.dotnet_snapshot and require("dotnet-tree.snapshot").diff(state.dotnet_snapshot)
      if diff then
        table.insert(changes, diff)
      end
      if state.dotnet_index and state.dotnet_sln then
        roots[require("dotnet-tree.parser.solution").dir(state.dotnet_sln)] = true
      end
    end
  end)

  if #changes == 0 then
    current_check = nil
    for _, state in ipairs(states) do
      state.dotnet_unchecked = nil
    end
    -- A rebuild asks git itself.
    if check.rebuilds == 0 then
      for sln_dir in pairs(roots) do
        M.git(sln_dir)
      end
    end
    return
  end

  local now = vim.uv.hrtime() / 1e6
  local seen = table.concat(changes, "\n")
  check.since = check.since or now
  if seen ~= check.seen and now - check.since < 16 * check.settle then
    check.seen = seen
    return true
  end

  local before = vim.tbl_map(function(state)
    return state.dotnet_snapshot
  end, states)
  rebuild_shown()
  check.rebuilds = check.rebuilds + 1
  for i, state in ipairs(states) do
    if state.dotnet_snapshot == before[i] then
      -- The rebuild failed, and was reported: trying again would fail again.
      current_check = nil
      return
    end
  end
  if check.rebuilds == MAX_REBUILDS then
    current_check = nil
    return
  end
  -- Look once more: a checkout may only have paused, or still be filling a
  -- folder that was not watched before the rebuild. If so, be more patient.
  check.settle = 4 * check.settle
  check.seen, check.since = nil, nil
  return true
end

---@param check DotnetTreeCheck
local function schedule_check(check)
  vim.defer_fn(function()
    if check ~= current_check then
      return
    end
    local ok, again = pcall(run_check, check)
    if not ok then
      current_check = nil
      require("dotnet-tree.git").warn_once("refresh-check", "looking for changes failed: " .. tostring(again))
    elseif again then
      schedule_check(check)
    end
  end, check.settle)
end

--- Something ran outside this Neovim's buffers: a commit in another terminal,
--- a checkout in a lazygit float, `:!dotnet new`. Once the disk is still,
--- rebuild the trees shown in this tab if what they were built from changed;
--- otherwise ask git, rebuilding only when the status changed. Trees in other
--- tabs are looked at when their tab is entered, and a closed one is built
--- again when it opens.
function M.on_outside_change()
  local mgr = manager()
  if not mgr then
    return
  end
  local any_shown = false
  guarded("looking for changes", function()
    mgr._for_each_state(SOURCE, function(state)
      state.dotnet_unchecked = true
      any_shown = any_shown or is_shown(state)
    end)
  end)
  if any_shown then
    current_check = { settle = M.settle_ms, rebuilds = 0 }
    schedule_check(current_check)
  end
end

--- Whether a check is in progress, for tests.
---@return boolean
function M._checking()
  return current_check ~= nil
end

--- A tab was entered: catch up with what its tree missed.
function M.on_tab_enter()
  local mgr = manager()
  if not mgr then
    return
  end
  local stale, unchecked = false, false
  guarded("updating the tree of this tab", function()
    mgr._for_each_state(SOURCE, function(state)
      if is_shown(state) then
        stale = stale or state.dotnet_stale == true
        unchecked = unchecked or state.dotnet_unchecked == true
      end
    end)
  end)
  if stale then
    rebuild_shown()
  end
  if unchecked then
    M.on_outside_change()
  end
end

return M
