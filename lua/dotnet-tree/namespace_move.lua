-- Offering to update the namespace of the .cs files a move took to another
-- folder. commands.lua tells a batch, one per operation, what is about to move
-- and what has; the batch asks once, when neo-tree is done with all of it.
--
-- Nothing here may stop a move: every entry point catches its own errors.
local namespace = require("dotnet-tree.namespace")
local namespace_edit = require("dotnet-tree.namespace_edit")

local M = {}

--- How often a closed batch looks whether it can ask, in milliseconds, and how
--- many looks in a row it waits for a move that does not call back: neo-tree
--- logs a failed move and tells nobody.
M.TICK = 50
M.PATIENCE = 60

-- Files named in the summary, before "and N more"
local NAMED = 3

local function notify(message, level)
  vim.notify("[dotnet-tree] " .. message, level or vim.log.levels.INFO)
end

local function tail(path)
  return vim.fn.fnamemodify(path, ":t")
end

local function count(n)
  return n == 1 and "1 file" or n .. " files"
end

local function guarded(fn, ...)
  local ok, err = pcall(fn, ...)
  if not ok then
    notify("the namespaces of the moved files were not updated: " .. tostring(err), vim.log.levels.WARN)
  end
end

-- ─── which files, and which namespaces ─────────────────────────────────────

-- The .cs files at `path`, relative to it: "" for a file itself. Links are left
-- out: what they point to has not moved.
local function cs_files(path, is_dir)
  if not is_dir then
    local stat = path:lower():match("%.cs$") and vim.uv.fs_lstat(path)
    return stat and stat.type == "file" and { "" } or {}
  end
  local ignored = require("dotnet-tree.project_files").IGNORED_DIRS
  local found = {}
  local function scan(relative)
    for name, kind in vim.fs.dir(path .. relative) do
      local child = relative .. "/" .. name
      if kind == "unknown" then
        kind = (vim.uv.fs_lstat(path .. child) or {}).type
      end
      if kind == "directory" and not ignored[name] then
        scan(child)
      elseif kind == "file" and name:lower():match("%.cs$") then
        table.insert(found, child)
      end
    end
  end
  scan("")
  table.sort(found)
  return found
end

-- The project the files of `dir` belong to: the one in the nearest folder that
-- has any. Two in that folder, or one of another language, and it is anyone's
-- guess: nil.
local function project_of(dir)
  while true do
    local projects = {}
    for name in vim.fs.dir(dir) do
      if name:match("%.[cfv][sb]proj$") then
        table.insert(projects, name)
      end
    end
    if #projects > 0 then
      return #projects == 1 and projects[1]:match("%.csproj$") and dir .. "/" .. projects[1] or nil
    end
    local parent = vim.fs.dirname(dir)
    if parent == dir then
      return nil
    end
    dir = parent
  end
end

-- `dir`, below `top`, as the disk spells it: where case is ignored, a typed
-- `domain/` is the folder `Domain`
local function as_on_disk(top, dir)
  local path = top
  for name in dir:sub(#top + 1):gmatch("[^/]+") do
    local spelled = name
    for entry in vim.fs.dir(path) do
      if entry == name then
        spelled = name
        break
      elseif entry:lower() == name:lower() then
        spelled = entry
      end
    end
    path = path .. "/" .. spelled
  end
  return path
end

-- `dir -> namespace`, nil without a project, looking each folder up once
local function implied()
  local known = {}
  return function(dir)
    if known[dir] == nil then
      local project = project_of(dir)
      known[dir] = project and namespace.for_dir(project, as_on_disk(vim.fs.dirname(project), dir)) or false
    end
    return known[dir] or nil
  end
end

-- ─── reading and changing one file ─────────────────────────────────────────

-- The loaded buffer showing `path`, which may have been opened through a link
local function buffer_of(path)
  local real
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" then
      local name = vim.fs.normalize(vim.api.nvim_buf_get_name(buf))
      if name == path then
        return buf
      elseif vim.fs.basename(name) == vim.fs.basename(path) then
        real = real or vim.uv.fs_realpath(path)
        if real and vim.uv.fs_realpath(name) == real then
          return buf
        end
      end
    end
  end
end

-- libuv's "ENOENT: no such file or directory: /long/path" without the path
local function short(err)
  return (tostring(err):match("^%u+: [^:]+") or tostring(err))
end

local function read(path)
  local f, open_err = io.open(path, "rb")
  if not f then
    return nil, (open_err:sub(#path + 3))
  end
  local text, err = f:read("*a")
  f:close()
  return text, err
end

local function write_all(fd, text)
  local at = 0
  while at < #text do
    local written, err = vim.uv.fs_write(fd, text:sub(at + 1), at)
    if not written then
      return nil, err
    end
    at = at + written
  end
  return vim.uv.fs_ftruncate(fd, #text)
end

-- Over the same file, so that its permissions, owner and links stay; what was
-- there goes back when the new text does not fit
local function overwrite(path, text, before)
  local fd, open_err = vim.uv.fs_open(path, "r+", 420)
  if not fd then
    return nil, open_err
  end
  local ok, err = write_all(fd, text)
  if not ok then
    write_all(fd, before)
  end
  local closed, close_err = vim.uv.fs_close(fd)
  return ok and closed, err or close_err
end

local function buffer_text(buf)
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end

-- Row and column, from 0, of the byte at `offset`, from 0
local function position(text, offset)
  local before = text:sub(1, offset)
  local _, row = before:gsub("\n", "")
  return row, #before:match("[^\n]*$")
end

-- What `file` would become: its buffer when loaded, else its bytes.
-- Returns { buf, text, new_text, change }, or nil, why not, and whether that is
-- only that the namespace was not the old folder's
local function rewritten(file)
  local buf = buffer_of(file.path)
  local text, err
  if buf then
    text = buffer_text(buf)
  else
    text, err = read(file.path)
    if not text then
      return nil, "it could not be read: " .. short(err)
    end
  end
  local new_text, reason, change, unmatched = namespace_edit.rewrite(text, file.old, file.new)
  if not new_text then
    return nil, reason, unmatched
  end
  return { buf = buf, text = text, new_text = new_text, change = change }
end

-- Save `buf` without adding the final newline its file may lack
local function save(buf)
  local fixeol = vim.bo[buf].fixendofline
  vim.bo[buf].fixendofline = false
  local ok, err = pcall(vim.api.nvim_buf_call, buf, function()
    vim.cmd("silent write")
  end)
  if vim.api.nvim_buf_is_valid(buf) then
    vim.bo[buf].fixendofline = fixeol
  end
  return ok, err
end

-- Change `file`. Returns "saved" or "unsaved", nil when there was nothing to
-- change, or nil and what went wrong
local function update(file)
  local result, reason = rewritten(file)
  if not result then
    return nil, reason
  end
  local buf, change = result.buf, result.change
  if not buf then
    local ok, err = overwrite(file.path, result.new_text, result.text)
    if not ok then
      return nil, "it could not be written: " .. short(err)
    end
    return "saved"
  end
  local modified = vim.bo[buf].modified
  local row, col = position(result.text, change.first - 1)
  local end_row, end_col = position(result.text, change.last)
  local lines = vim.split(change.text, "\n", { plain = true })
  local ok, err = pcall(vim.api.nvim_buf_set_text, buf, row, col, end_row, end_col, lines)
  if not ok then
    return nil, "its buffer could not be changed: " .. tostring(err)
  end
  if modified then
    return "unsaved"
  end
  ok, err = save(buf)
  if not ok then
    local why = tostring(err):match("E%d+:.*") or tostring(err)
    return nil, "it is changed in its buffer, which could not be saved: " .. why
  end
  return "saved"
end

-- ─── asking and reporting ──────────────────────────────────────────────────

local function listed(files, describe)
  local names = {}
  for i = 1, math.min(#files, NAMED) do
    names[i] = describe(files[i])
  end
  if #files > NAMED then
    table.insert(names, ("and %d more"):format(#files - NAMED))
  end
  return table.concat(names, ", ")
end

local function name_of(file)
  return tail(file.path)
end

local function with_reason(file)
  return ("%s (%s)"):format(tail(file.path), file.reason)
end

-- "Api.Models → Api.Domain" when it is the same for all of `files`
local function shared_change(files)
  for _, file in ipairs(files) do
    if file.old ~= files[1].old or file.new ~= files[1].new then
      return nil
    end
  end
  return ("%s → %s"):format(files[1].old, files[1].new)
end

local function question(files)
  local change = shared_change(files)
  return ("Update the namespace of %s%s?\nReferences and `using` lines in other files are not updated."):format(
    #files == 1 and tail(files[1].path) or count(#files),
    change and ": " .. change or " to match their new folders"
  )
end

-- Files whose namespace never followed their folder are only counted: in some
-- projects that is all of them, and the ones a move breaks come first
local function left_as_before(left)
  local named, unmatched = {}, 0
  for _, file in ipairs(left) do
    if file.unmatched then
      unmatched = unmatched + 1
    else
      table.insert(named, file)
    end
  end
  local why = "namespace was not the one of the old folder"
  if #named == 0 then
    return ("left %s as before, whose %s"):format(count(unmatched), why)
  end
  local others = unmatched > 0 and (", and %d whose %s"):format(unmatched, why) or ""
  return ("left %s as before: %s%s"):format(count(#left), listed(named, with_reason), others)
end

local function report(updated, unsaved, left, failed)
  local parts = {}
  if #updated > 0 then
    local what = #updated == 1 and tail(updated[1].path) or count(#updated)
    table.insert(parts, "updated the namespace of " .. what)
  end
  if #unsaved > 0 then
    local names = listed(unsaved, name_of)
    table.insert(parts, ("not saved, as there were unsaved changes already: %s"):format(names))
  end
  if #left > 0 then
    table.insert(parts, left_as_before(left))
  end
  if #failed > 0 then
    table.insert(parts, ("failed on %s: %s"):format(count(#failed), listed(failed, with_reason)))
  end
  if #parts > 0 then
    notify(table.concat(parts, "; "), #failed > 0 and vim.log.levels.WARN or nil)
  end
end

-- Say what is left when nothing was updated. Not a word when no namespace
-- followed its folder: such a project would hear it at every move
local function report_left(left)
  for _, file in ipairs(left) do
    if not file.unmatched then
      report({}, {}, left, {})
      return
    end
  end
end

-- Ask about `files`, and do it
local function offer(files, single)
  local ready, left = {}, {}
  for _, file in ipairs(files) do
    local result, reason, unmatched = rewritten(file)
    if result then
      table.insert(ready, file)
    elseif reason and reason ~= namespace_edit.NO_NAMESPACE then
      file.reason, file.unmatched = reason, unmatched
      table.insert(left, file)
    end
  end
  if #ready == 0 then
    if single and #left == 1 then
      notify(("the namespace of %s is left as it was: %s"):format(name_of(left[1]), left[1].reason))
    else
      report_left(left)
    end
    return
  end
  -- Not neo-tree's popup: it has room for one line, and anything taking the
  -- focus closes it, as a "no"
  pcall(vim.cmd.redraw)
  if vim.fn.confirm(question(ready), "&Yes\n&No", 1) ~= 1 then
    report_left(left)
    return
  end
  local updated, unsaved, failed = {}, {}, {}
  for _, file in ipairs(ready) do
    local ok, how, reason = pcall(update, file)
    if not ok then
      how, reason = nil, tostring(how)
    end
    if how then
      table.insert(updated, file)
      if how == "unsaved" then
        table.insert(unsaved, file)
      end
    elseif reason then
      file.reason = reason
      table.insert(failed, file)
    end
  end
  report(updated, unsaved, left, failed)
  -- Files written without a buffer fire no event the git markers follow
  require("dotnet-tree.refresh").on_outside_change()
end

-- ─── a batch ───────────────────────────────────────────────────────────────

-- Whether Neovim or neo-tree is asking something: neo-tree's "Save under new
-- name?", for a buffer with unsaved changes, is still open when a move calls
-- back, and the answer decides whether the buffer is saved
local function prompting()
  if vim.api.nvim_get_mode().mode:match("^[cr]") then
    return true
  end
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local buf = vim.api.nvim_win_get_buf(win)
    if vim.bo[buf].buftype == "prompt" and vim.bo[buf].filetype == "neo-tree-popup" then
      return true
    end
  end
  return false
end

---@class DotnetTreeNamespaceBatch
---@field private entries table[] what is moving, and where it went
---@field private pending integer moves that have not called back
---@field private progress integer counts the callbacks
---@field private settled boolean asked, or found there is nothing to ask
local Batch = {}
Batch.__index = Batch

--- One operation from the tree, whatever it moves.
---@return DotnetTreeNamespaceBatch
function M.batch()
  return setmetatable({ entries = {}, pending = 0, progress = 0, settled = false }, Batch)
end

--- Note what is about to move, while it is still there.
---@param path string
---@param is_dir boolean?
---@return fun(final: string) moved to call with the new path once it has moved
function Batch:add(path, is_dir)
  local entry = { is_dir = is_dir, files = {} }
  guarded(function()
    path = vim.fs.normalize(path)
    local namespace_of = implied()
    for _, relative in ipairs(cs_files(path, is_dir)) do
      local old = namespace_of(vim.fs.dirname(path .. relative))
      if old then
        table.insert(entry.files, { relative = relative, old = old })
      end
    end
  end)
  table.insert(self.entries, entry)
  self.pending = self.pending + 1
  return function(final)
    if entry.final then
      return
    end
    entry.final = vim.fs.normalize(final)
    self.pending = self.pending - 1
    self.progress = self.progress + 1
    if self.settled and #entry.files > 0 then
      local message = "%s took too long to move: check the namespace there by hand"
      notify(message:format(tail(entry.final)), vim.log.levels.WARN)
    end
  end
end

-- The files that moved to a folder implying another namespace
local function changed(entries)
  local namespace_of, files = implied(), {}
  for _, entry in ipairs(entries) do
    for _, file in ipairs(entry.final and entry.files or {}) do
      file.path = entry.final .. file.relative
      -- Not there when it moved on its own as well as with its folder
      if vim.uv.fs_stat(file.path) then
        file.new = namespace_of(vim.fs.dirname(file.path))
        if file.new and file.new ~= file.old then
          table.insert(files, file)
        end
      end
    end
  end
  return files
end

--- Everything of the operation has been handed to neo-tree: ask once the moves
--- have called back and no prompt is open. Moves that never call back failed,
--- and are left out.
function Batch:close()
  local noted = false
  for _, entry in ipairs(self.entries) do
    noted = noted or #entry.files > 0
  end
  if not noted then
    return
  end
  local waited, progress, quiet = 0, self.progress, 0
  local function look()
    if self.progress ~= progress then
      waited, progress = 0, self.progress
    end
    if prompting() then
      quiet = 0
    elseif self.pending > 0 and waited < M.PATIENCE then
      waited, quiet = waited + 1, 0
    else
      quiet = quiet + 1
    end
    -- Twice: a prompt acts on its answer just after its window has closed
    if quiet < 2 then
      vim.defer_fn(function()
        guarded(look)
      end, M.TICK)
      return
    end
    self.settled = true
    offer(changed(self.entries), #self.entries == 1 and not self.entries[1].is_dir)
  end
  vim.defer_fn(function()
    guarded(look)
  end, M.TICK)
end

return M
