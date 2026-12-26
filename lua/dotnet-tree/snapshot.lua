-- What a build of the tree read from disk, so that a change made outside
-- Neovim can be noticed later without building again (#52).
--
-- `M.record` runs a build and keeps, for everything the build looked at, how
-- it was at that moment: the files the parsers read, the ones they looked for
-- and did not find, the directories listed. `M.diff` compares that with the
-- disk as it is now.
--
-- To make something else count, inside a build:
--   a file          ask `M.stamp(path)` before reading it, or in place of
--                   checking that it exists
--   a directory     list it with `M.read_dir(path)`, or add its path to the
--                   set `tree.build` returns. When only some of its entries
--                   can matter, say which with `M.read_dir(path, counts)`
-- Both take the time before the content is read: a change made in between is
-- then seen as a change, at worst one rebuild too many.
local M = {}

---@class DotnetTreeStat
---@field sec integer
---@field nsec integer
---@field size integer
---@field listing string|nil of a directory: its entries, without the ignored ones
---@field counts DotnetTreeCounts|nil of a directory: which entries are in `listing`, nil for all

---@alias DotnetTreeCounts fun(name: string, ftype: string|nil): boolean

---@alias DotnetTreeSnapshot table<string, DotnetTreeStat|false> by path; false where nothing was

-- The snapshot being recorded, nil outside `M.record`.
---@type DotnetTreeSnapshot|nil
local recording = nil

---@param path string
---@return DotnetTreeStat|false
local function read_stat(path)
  local stat = vim.uv.fs_stat(path)
  return stat and { sec = stat.mtime.sec, nsec = stat.mtime.nsec, size = stat.size } or false
end

---@param stat DotnetTreeStat
---@return string
local function to_stamp(stat)
  return ("%d.%d.%d"):format(stat.sec, stat.nsec, stat.size)
end

--- What tells one content of `path` from another without reading it: the
--- modification time, nanoseconds included, and the size. Nil when there is
--- nothing at `path`. During a build the answer is part of the snapshot, and
--- the disk is asked once per path.
---@param path string
---@return string|nil
function M.stamp(path)
  local stat = recording and recording[path]
  if stat == nil then
    stat = read_stat(path)
    if recording then
      recording[path] = stat
    end
  end
  return stat and to_stamp(stat) or nil
end

---@class DotnetTreeDirEntry
---@field name string
---@field type string as `fs_scandir_next` gives it: "directory", "file", "link"

-- The entries of `path` the tree could list, and the same as one string; nil
-- and the error when it cannot be read.
---@param path string
---@param counts DotnetTreeCounts|nil
---@return DotnetTreeDirEntry[]|nil
---@return string
local function list(path, counts)
  local handle, err = vim.uv.fs_scandir(path)
  if not handle then
    return nil, err
  end
  local ignored = require("dotnet-tree.project_files").IGNORED_DIRS
  local entries, lines = {}, {}
  while true do
    local name, ftype = vim.uv.fs_scandir_next(handle)
    if not name then
      break
    end
    if not ignored[name] and (not counts or counts(name, ftype)) then
      table.insert(entries, { name = name, type = ftype })
      table.insert(lines, name .. "/" .. (ftype or ""))
    end
  end
  table.sort(lines)
  return entries, table.concat(lines, "\n")
end

---@param stat DotnetTreeStat|false|nil
---@return boolean
local function listed_whole(stat)
  return stat and stat.listing ~= nil and stat.counts == nil or false
end

--- The entries of a directory, without the ignored ones (bin, obj, ...), in no
--- particular order; nil and the error when it cannot be read. With `counts`,
--- only the entries it accepts, and only those make the tree build again.
---@param path string
---@param counts DotnetTreeCounts|nil
---@return DotnetTreeDirEntry[]|nil
---@return string|nil err
function M.read_dir(path, counts)
  local stat = recording and read_stat(path)
  local entries, listing = list(path, counts)
  -- A project directory is searched for projects and listed too: all count
  if recording and not (counts and listed_whole(recording[path])) then
    if stat and entries then
      stat.listing, stat.counts = listing, counts
    end
    recording[path] = stat
  end
  return entries, not entries and listing or nil
end

--- Run `build` and return the snapshot of what it read. `build` may return a
--- set of directories, which count too.
---@param build fun(): table<string, boolean>|nil
---@return DotnetTreeSnapshot
function M.record(build)
  local outer, snapshot = recording, {}
  recording = snapshot
  local ok, dirs = xpcall(build, debug.traceback)
  if ok then
    for dir in pairs(dirs or {}) do
      if not listed_whole(snapshot[dir]) then
        M.read_dir(dir)
      end
    end
  end
  recording = outer
  if not ok then
    error(dirs, 0)
  end
  return snapshot
end

--- What changed on disk since `snapshot`, as a string that stays the same for
--- as long as the disk does; nil when nothing the tree shows can have changed.
---
--- A directory's time also changes when obj/ is created in it, or when an
--- editor saves a file through a temporary one. So a directory with a new time
--- is listed again, and counts only if its entries are others.
---@param snapshot DotnetTreeSnapshot
---@return string|nil
function M.diff(snapshot)
  local changes = {}
  for path, old in pairs(snapshot) do
    local new = read_stat(path)
    local same
    if old and new then
      same = old.nsec == new.nsec and old.sec == new.sec and old.size == new.size
      if not same and old.listing then
        local _, listing = list(path, old.counts)
        if listing == old.listing then
          old.sec, old.nsec, old.size = new.sec, new.nsec, new.size
          same = true
        end
      end
    else
      same = old == new
    end
    if not same then
      table.insert(changes, path .. "@" .. (new and to_stamp(new) or "gone"))
    end
  end
  if #changes == 0 then
    return nil
  end
  table.sort(changes)
  return table.concat(changes, "\n")
end

return M
