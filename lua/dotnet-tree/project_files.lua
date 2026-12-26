-- The files and folders listed under a project node.
--
-- `M.build` runs in stages: `scan` reads the project directory into plain
-- entries, `order` sorts them, and `to_nodes` makes them nodes. What changes
-- which files are listed, or how, is a stage of its own between `scan` and
-- `to_nodes`, working on entries: node ids and `extra` are only decided in
-- `to_nodes`.
local M = {}

--- Directories never listed or searched, by name.
---@type table<string, boolean>
M.IGNORED_DIRS = { bin = true, obj = true, [".vs"] = true, [".git"] = true, node_modules = true }

---@class DotnetTreeEntry
---@field name string
---@field path string
---@field type string as `fs_scandir_next` gives it: "directory", "file", "link"
---@field children DotnetTreeEntry[]|nil of a directory

--- What is on disk under `dir`, in no particular order. Every directory read
--- is appended to `dirs`.
---@param dir string
---@param dirs string[]
---@return DotnetTreeEntry[]
local function scan(dir, dirs)
  local entries = {}
  local handle = vim.uv.fs_scandir(dir)
  if not handle then
    return entries
  end
  table.insert(dirs, dir)
  while true do
    local name, ftype = vim.uv.fs_scandir_next(handle)
    if not name then
      break
    end
    if not M.IGNORED_DIRS[name] then
      local path = dir .. "/" .. name
      table.insert(entries, {
        name = name,
        path = path,
        type = ftype,
        children = ftype == "directory" and scan(path, dirs) or nil,
      })
    end
  end
  return entries
end

--- Sort every level in place: directories first, then by name.
---@param entries DotnetTreeEntry[]
local function order(entries)
  table.sort(entries, function(a, b)
    if a.type ~= b.type then
      return a.type == "directory"
    end
    return a.name:lower() < b.name:lower()
  end)
  for _, entry in ipairs(entries) do
    if entry.children then
      order(entry.children)
    end
  end
end

---@param entries DotnetTreeEntry[]
---@param id_prefix string
---@return table[]
local function to_nodes(entries, id_prefix)
  local nodes = {}
  for _, entry in ipairs(entries) do
    local is_dir = entry.type == "directory"
    table.insert(nodes, {
      id = id_prefix .. (is_dir and ":dir:" or ":file:") .. entry.path,
      name = entry.name,
      type = is_dir and "directory" or "file",
      path = entry.path,
      extra = { kind = is_dir and "folder" or "file" },
      children = entry.children and to_nodes(entry.children, id_prefix),
    })
  end
  return nodes
end

--- The nodes for the files of a project, and the directories read to find
--- them: the project's own first, none of the ignored ones.
---@param proj table a project from parser/solution.lua
---@param csproj table the same project from parser/csproj.lua
---@return table[] nodes
---@return string[] dirs
function M.build(proj, csproj)
  local dirs = {}
  local entries = scan(csproj.dir, dirs)
  order(entries)
  -- The project file is the project node itself
  for i = #entries, 1, -1 do
    if entries[i].path == proj.path then
      table.remove(entries, i)
    end
  end
  return to_nodes(entries, "dotnet:proj:" .. proj.guid), dirs
end

return M
