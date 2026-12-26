-- A directory with no solution file, read as a solution of the projects below
-- it (#53). `M.parse` returns the contract of parser/sln.lua, with
-- `virtual = true`, so the tree and the commands read it like any other.
--
-- Nothing is cached: every parse searches again, so a new project shows up on
-- the next rebuild. The search is bounded for that reason. It reads through
-- snapshot.lua, so that a project created later is noticed.

local snapshot = require("dotnet-tree.snapshot")

local M = {}

--- How far below the directory the search goes, and how many directories it
--- reads at most.
M.MAX_DEPTH = 8
M.MAX_DIRS = 5000

local KIND = { csproj = "csharp", fsproj = "fsharp", vbproj = "vbnet" }

---@param name string
---@return string lower case, "" for none
local function extension(name)
  return (name:match("%.(%w+)$") or ""):lower()
end

-- Whether an entry can change what the search finds: a project, a solution, or
-- a directory to look into
local function counts(name, ftype)
  if ftype == "directory" then
    return name:sub(1, 1) ~= "."
  elseif ftype == "file" then
    local ext = extension(name)
    return KIND[ext] ~= nil or ext == "sln" or ext == "slnx"
  end
  -- Some file systems do not say what an entry is
  return ftype == nil
end

local function same_file(a, b)
  return a ~= nil and b ~= nil and a.dev == b.dev and a.ino == b.ino
end

-- Why `root` is not searched, or nil when it is
local function refusal(root)
  local real = vim.uv.fs_realpath(root)
  if not real then
    return "there is no directory " .. root
  end
  real = vim.fs.normalize(real)
  if vim.fs.dirname(real) == real then
    return "projects are not searched for in the whole disk (" .. root .. ")"
  end
  local home = vim.uv.os_homedir()
  if home and same_file(vim.uv.fs_stat(real), vim.uv.fs_stat(home)) then
    return "projects are not searched for in the home directory"
  end
end

---@class DotnetTreeSearch
---@field projects string[] project files
---@field solutions string[] solution files, .slnx first
---@field dirs string[] the directories read, `root` first
---@field unreadable string[] the directories that could not be read
---@field limit "depth"|"dirs"|nil the limit that left directories unread

--- The project and solution files under `root`, level by level, so that the
--- shallowest are found before a limit is reached. Dot directories and the
--- ignored ones are skipped, symlinks are not followed.
---@param root string
---@return DotnetTreeSearch|nil
---@return string|nil reason why `root` is not searched
function M.search(root)
  root = vim.fs.normalize(root)
  local reason = refusal(root)
  if reason then
    return nil, reason
  end
  local found = { projects = {}, solutions = {}, dirs = {}, unreadable = {} }
  local sln = {}
  local queue, head = { { path = root, depth = 0 } }, 1

  while queue[head] do
    if #found.dirs >= M.MAX_DIRS then
      found.limit = "dirs"
      break
    end
    local dir = queue[head]
    head = head + 1
    table.insert(found.dirs, dir.path)
    local entries, err = snapshot.read_dir(dir.path, counts)
    if not entries and dir.depth == 0 then
      return nil, ("the directory cannot be read (%s)"):format(err)
    elseif not entries then
      table.insert(found.unreadable, dir.path)
    end
    for _, entry in ipairs(entries or {}) do
      local name = entry.name
      local path = (dir.path:gsub("/$", "")) .. "/" .. name
      local ftype = entry.type or (vim.uv.fs_lstat(path) or {}).type
      if ftype == "directory" and counts(name, ftype) then
        if dir.depth < M.MAX_DEPTH then
          table.insert(queue, { path = path, depth = dir.depth + 1 })
        else
          found.limit = "depth"
        end
      elseif ftype == "file" then
        local ext = extension(name)
        if KIND[ext] then
          table.insert(found.projects, path)
        elseif ext == "slnx" then
          table.insert(found.solutions, path)
        elseif ext == "sln" then
          table.insert(sln, path)
        end
      end
    end
  end

  vim.list_extend(found.solutions, sln)
  return found
end

-- Projects sharing a name show where they are, and two in one directory their
-- file name, which holds the extension
local function tell_apart(projects, root)
  local prefix = (root:gsub("/$", "")) .. "/"
  for _, label in ipairs({
    function(path)
      local dir = vim.fs.dirname(path)
      return dir == root and "." or dir:sub(#prefix + 1)
    end,
    function(path)
      return path:sub(#prefix + 1)
    end,
  }) do
    local count = {}
    for _, proj in ipairs(projects) do
      local key = proj.name:lower()
      count[key] = (count[key] or 0) + 1
    end
    local shared = vim.tbl_filter(function(proj)
      return count[proj.name:lower()] > 1
    end, projects)
    for _, proj in ipairs(shared) do
      proj.name = ("%s (%s)"):format(proj.file_name, label(proj.path))
    end
  end
end

--- What the search left out because it could not read it, or nil.
---@param unreadable string[]
---@return string|nil
function M.unreadable_message(unreadable)
  if #unreadable > 0 then
    local more = #unreadable > 1 and (" and %d more"):format(#unreadable - 1) or ""
    return ("the search for projects could not read %s%s"):format(unreadable[1], more)
  end
end

--- What the search of a parsed directory left out, or nil.
---@param limit "depth"|"dirs"|nil
---@return string|nil
function M.limit_message(limit)
  if limit == "depth" then
    return ("the search for projects stops %d directories deep: some are deeper"):format(M.MAX_DEPTH)
  elseif limit == "dirs" then
    return ("the search for projects stopped after %d directories"):format(M.MAX_DIRS)
  end
end

--- The projects below `root` as a solution named after it, or nil and why there
--- is none. Besides the usual fields it has `virtual` and `limit`.
---@param root string
---@return table|nil
---@return string|nil err
function M.parse(root)
  root = vim.fs.normalize(root)
  local found, reason = M.search(root)
  if not found then
    return nil, ("no .sln/.slnx found under %s, and %s"):format(root, reason)
  end
  if #found.projects == 0 then
    local message = "no .sln/.slnx or project file found under " .. root
    local left_out = M.limit_message(found.limit) or M.unreadable_message(found.unreadable)
    return nil, left_out and (message .. ": " .. left_out) or message
  end

  local projects, by_guid = {}, {}
  for _, path in ipairs(found.projects) do
    local name, ext = vim.fs.basename(path):match("^(.*)%.(%w+)$")
    local entry = {
      guid = "dirproj:" .. path,
      name = name,
      file_name = name,
      path = path,
      kind = KIND[ext:lower()],
      children_guids = {},
      solution_items = {},
    }
    table.insert(projects, entry)
    by_guid[entry.guid] = entry
  end
  tell_apart(projects, root)

  return {
    virtual = true,
    path = root,
    name = vim.fs.basename(root),
    dir = root,
    projects = projects,
    by_guid = by_guid,
    limit = found.limit,
  }
end

return M
