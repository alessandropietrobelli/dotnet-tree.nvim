-- The files and folders listed under a project node.
--
-- `M.build` runs in stages: `scan` reads the project directory into plain
-- entries, `mark_excluded` marks those the project leaves out, `add_links`
-- adds the files it links from elsewhere, `place` finds where an F# project
-- compiles each, `order` sorts them, `nesting.nest` puts related files under
-- one of them, and `to_nodes` makes them nodes. What changes which files are
-- listed, or how, is a stage of its own between `scan` and `to_nodes`, working
-- on entries: node ids and `extra` are only decided in `to_nodes`.
local items_parser = require("dotnet-tree.parser.items")
local nesting = require("dotnet-tree.nesting")
local props = require("dotnet-tree.parser.props")
local snapshot = require("dotnet-tree.snapshot")

local M = {}

--- Directories never listed or searched, by name.
---@type table<string, boolean>
M.IGNORED_DIRS = { bin = true, obj = true, [".vs"] = true, [".git"] = true, node_modules = true }

--- How many directories the linked patterns of a whole tree may have read
--- below the ones they start from: `..\\..\\**\\*.cs` in the wrong place would
--- otherwise walk a whole disk.
M.MAX_LINK_DIRS = 1000

--- What the projects of one tree share while it is built.
---@class DotnetTreeWalk
---@field listings table<string, {name: string, type: string}[]|false> by directory; false for one that cannot be read
---@field below integer how many were read for patterns, see M.MAX_LINK_DIRS
---@field stopped boolean whether that was too many, and was said

---@return DotnetTreeWalk
function M.new_walk()
  return { listings = {}, below = 0, stopped = false }
end

-- The entries of `dir` without the ignored directories, read once per walk;
-- false when it cannot be read
local function list_dir(dir, walk)
  if walk.listings[dir] == nil then
    walk.listings[dir] = snapshot.read_dir(dir) or false
  end
  return walk.listings[dir]
end

---@class DotnetTreeEntry
---@field name string
---@field path string|nil nil for a folder that exists only in link paths
---@field type string as `fs_scandir_next` gives it: "directory", "file", "link"
---@field children DotnetTreeEntry[]|nil of a directory, or the files nested under a file
---@field excluded boolean|nil on disk, but left out of the project
---@field link string|nil its place in the project, when that is not where it is on disk
---@field missing boolean|nil a linked file that is not on disk
---@field at integer|nil in an F# project, its place in the compile order; of a folder, that of its first file
---@field at_path string|nil what sorts the entries at one place

--- What is on disk under `dir`, in no particular order. Every directory read
--- is appended to `dirs`.
---@param dir string
---@param dirs string[]
---@param walk DotnetTreeWalk
---@return DotnetTreeEntry[]
local function scan(dir, dirs, walk)
  local entries = {}
  local found = list_dir(dir, walk)
  if not found then
    return entries
  end
  table.insert(dirs, dir)
  for _, item in ipairs(found) do
    local path = dir .. "/" .. item.name
    table.insert(entries, {
      name = item.name,
      path = path,
      type = item.type,
      children = item.type == "directory" and scan(path, dirs, walk) or nil,
    })
  end
  return entries
end

--- The files below `dir`, at any depth, without those in ignored directories.
---@param dir string
---@return string[]
function M.files_below(dir)
  local files = {}
  local function visit(entries)
    for _, entry in ipairs(entries) do
      if entry.children then
        visit(entry.children)
      else
        table.insert(files, entry.path)
      end
    end
  end
  visit(scan(dir, {}, M.new_walk()))
  return files
end

--- Mark the files the project leaves out, and the folders holding nothing else.
---@param entries DotnetTreeEntry[]
---@param csproj table
---@param place_of (fun(path: string): integer|nil)|nil see items.compile_order
---@param sources_listed boolean see items.is_excluded
---@return boolean all whether every entry is left out, and there is one
local function mark_excluded(entries, csproj, place_of, sources_listed)
  local all = #entries > 0
  for _, entry in ipairs(entries) do
    if entry.children then
      entry.excluded = mark_excluded(entry.children, csproj, place_of, sources_listed) or nil
    elseif not (place_of and place_of(entry.path)) then
      entry.excluded = items_parser.is_excluded(csproj.items, csproj.dir, entry.path, sources_listed) or nil
    end
    all = all and entry.excluded == true
  end
  return all
end

-- The files `value`, a pattern starting outside `project_dir`, matches, in the
-- order they are met: a directory's own files, then the directories below it.
-- The project's own directory is not entered, nor the ignored ones, nor links
-- to directories, and every directory read is appended to `dirs`.
local function expand(value, project_dir, dirs, walk)
  local matched, queue, next_dir = {}, { { path = value.base, depth = 0 } }, 1
  -- Above the first `**`, each level has one segment to match
  local leading = 0
  while value.segments[leading + 1] and not value.segments[leading + 1].any do
    leading = leading + 1
  end
  local any_depth = leading < #value.segments
  while queue[next_dir] do
    local dir, depth = queue[next_dir].path, queue[next_dir].depth + 1
    next_dir = next_dir + 1
    -- Where a pattern starts is always read, so that one too wide does not
    -- take away the files of a `..\\Shared\\*.cs` that comes after it
    if depth > 1 and walk.listings[dir] == nil then
      if walk.below >= M.MAX_LINK_DIRS then
        if not walk.stopped then
          walk.stopped = true
          local message = "the linked patterns span more than %d directories, reached at %s in %s: "
            .. "not all the files they match are shown"
          require("dotnet-tree.git").warn_once(
            "links-" .. project_dir .. value.text,
            message:format(M.MAX_LINK_DIRS, value.text, vim.fn.fnamemodify(project_dir, ":~:."))
          )
        end
        break
      end
      walk.below = walk.below + 1
    end
    local found = list_dir(dir, walk)
    if found then
      table.insert(dirs, dir)
    end
    local names, below = {}, {}
    for _, item in ipairs(found or {}) do
      local name, ftype = item.name, item.type
      local path = (dir == "/" and "" or dir) .. "/" .. name
      if ftype == "file" or (ftype ~= "directory" and vim.fn.isdirectory(path) == 0) then
        table.insert(names, path)
      elseif
        ftype == "directory"
        and path:lower() ~= project_dir:lower()
        and (depth < leading or any_depth)
        and (depth > leading or name:lower():find(value.segments[depth].pattern))
      then
        table.insert(below, { path = path, depth = depth })
      end
    end
    table.sort(names)
    table.sort(below, function(a, b)
      return a.path < b.path
    end)
    for _, path in ipairs(names) do
      if items_parser.matches(value, path) then
        table.insert(matched, path)
      end
    end
    vim.list_extend(queue, below)
  end
  return matched
end

-- The folder called `name` in `entries`: as written, else ignoring case, else
-- a new one that exists only in link paths
local function folder_in(entries, name, link)
  local other_case
  for _, entry in ipairs(entries) do
    if entry.children and entry.name == name then
      return entry
    elseif entry.children and entry.name:lower() == name:lower() then
      other_case = other_case or entry
    end
  end
  if not other_case then
    other_case = { name = name, type = "directory", link = link, children = {} }
    table.insert(entries, other_case)
  end
  return other_case
end

--- Add the files the project links from outside its directory, at their link
--- path. One named in the project but not on disk is added too, marked
--- missing: a build can fail on it, and the tree is where to see why.
---@param entries DotnetTreeEntry[]
---@param csproj table
---@param dirs string[]
---@param walk DotnetTreeWalk
local function add_links(entries, csproj, dirs, walk)
  local links = items_parser.links(csproj.items, csproj.dir, function(value)
    return expand(value, csproj.dir, dirs, walk)
  end)
  for _, linked in ipairs(links) do
    -- What a pattern matched was just read from disk
    local stat = linked.by_pattern and { type = "file" } or vim.uv.fs_stat(linked.path)
    if not linked.by_pattern then
      -- One that comes or goes is a change to the tree
      snapshot.stamp(linked.path)
    end
    if not stat or stat.type ~= "directory" then
      local level, at = entries, nil
      local parts = vim.split(linked.link, "/")
      local name = table.remove(parts)
      for _, part in ipairs(parts) do
        at = at and at .. "/" .. part or part
        local folder = folder_in(level, part, at)
        -- It now holds something of the project's
        folder.excluded = nil
        level = folder.children
      end
      table.insert(level, {
        name = name,
        path = linked.path,
        type = "file",
        link = linked.link,
        missing = not stat or nil,
      })
    end
  end
end

--- Give each compiled file its place in the compile order, and each folder
--- that of its first one: a folder shows once, also when the project compiles
--- others between its files.
---@param entries DotnetTreeEntry[]
---@param place_of fun(path: string): integer|nil
local function place(entries, place_of)
  for _, entry in ipairs(entries) do
    if entry.type == "directory" then
      place(entry.children, place_of)
      for _, child in ipairs(entry.children) do
        local earlier = child.at
          and (not entry.at or child.at < entry.at or (child.at == entry.at and child.at_path < entry.at_path))
        if earlier then
          entry.at, entry.at_path = child.at, child.at_path
        end
      end
    else
      entry.at = place_of(entry.path)
      -- MSBuild sorts what one pattern matches by path, comparing upper case
      entry.at_path = entry.at and entry.path:upper()
    end
  end
end

-- Compiled files in their order, then directories, then by name. Every two
-- entries compare one way or the other, as table.sort needs: names that differ
-- in case, or two files linked at one place, are told apart by the rest.
local function comes_before(a, b)
  if a.at ~= b.at then
    return a.at ~= nil and (b.at == nil or a.at < b.at)
  elseif a.at and a.at_path ~= b.at_path then
    return a.at_path < b.at_path
  end
  local a_dir, b_dir = a.type == "directory", b.type == "directory"
  if a_dir ~= b_dir then
    return a_dir
  end
  local a_name, b_name = a.name:lower(), b.name:lower()
  if a_name ~= b_name then
    return a_name < b_name
  elseif a.name ~= b.name then
    return a.name < b.name
  elseif a.path ~= b.path then
    return (a.path or "") < (b.path or "")
  end
  return (a.link or "") < (b.link or "")
end

--- Sort every level in place.
---@param entries DotnetTreeEntry[]
local function order(entries)
  table.sort(entries, comes_before)
  for _, entry in ipairs(entries) do
    if entry.children then
      order(entry.children)
    end
  end
end

-- The paths of the files nested under a file, at any depth
local function paths_below(entries, into)
  for _, entry in ipairs(entries) do
    table.insert(into, entry.path)
    paths_below(entry.children or {}, into)
  end
  return into
end

---@param entries DotnetTreeEntry[]
---@param id_prefix string
---@return table[]
local function to_nodes(entries, id_prefix)
  local nodes = {}
  for _, entry in ipairs(entries) do
    local is_dir = entry.type == "directory"
    local id = (is_dir and ":dir:" or ":file:") .. (entry.path or "")
    local kind = is_dir and "folder" or "file"
    if entry.link then
      -- One file can be linked at two places, and two files at one
      id = (is_dir and ":linkdir:" or ":link:") .. entry.link .. (entry.path and ":" .. entry.path or "")
      kind = is_dir and "link_folder" or "linked_file"
    end
    table.insert(nodes, {
      id = id_prefix .. id,
      name = entry.name,
      type = is_dir and "directory" or "file",
      path = entry.path,
      extra = {
        kind = kind,
        excluded = entry.excluded,
        missing = entry.missing,
        nested = not is_dir and entry.children and paths_below(entry.children, {}) or nil,
      },
      children = entry.children and to_nodes(entry.children, id_prefix),
    })
  end
  return nodes
end

--- The nodes for the files of a project, and the directories read to find
--- them: the project's own first, then those outside it that a linked pattern
--- covers, none of the ignored ones.
---@param proj table a project from parser/solution.lua
---@param csproj table the same project from parser/csproj.lua
---@param walk DotnetTreeWalk|nil shared by the projects of a tree
---@param nesting_rules DotnetTreeNestingRules|nil from nesting.rules
---@return table[] nodes
---@return string[] dirs
function M.build(proj, csproj, walk, nesting_rules)
  walk = walk or M.new_walk()
  local dirs = {}
  local entries = scan(csproj.dir, dirs, walk)
  local items = csproj.items
  local place_of = items and items.fsharp and items_parser.compile_order(items) or nil
  local sources_listed = items ~= nil and items.lists_sources and not props.may_add_sources(csproj.dir, items.imports)
  if items and (items.removes or sources_listed) then
    mark_excluded(entries, csproj, place_of, sources_listed)
  end
  if items and items.links then
    add_links(entries, csproj, dirs, walk)
  end
  if place_of then
    place(entries, place_of)
  end
  order(entries)
  -- The project file is the project node itself
  for i = #entries, 1, -1 do
    if entries[i].path == proj.path then
      table.remove(entries, i)
    end
  end
  -- After that, or what nests under the project file would go with it
  if nesting_rules then
    nesting.nest(entries, nesting_rules)
  end
  return to_nodes(entries, "dotnet:proj:" .. proj.guid), dirs
end

return M
