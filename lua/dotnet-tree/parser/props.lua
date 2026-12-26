-- The MSBuild framework properties, and the `Directory.Build.props` above a
-- project file.
--
-- MSBuild imports `Directory.Build.props` implicitly, at the top of every
-- project, which is why a project can declare no `TargetFramework` of its own
-- and still target one (15 of jellyfin's 42 projects, #23). What is read here
-- is deliberately narrow: the frameworks from the *nearest* props file, found
-- with the same upward walk and the same stopping rule cpm.lua already uses
-- for `Directory.Packages.props`.
--
-- For these properties one `Import` is followed: the
-- `$([MSBuild]::GetPathOfFileAbove('Directory.Build.props', ...))` that a
-- `src/Directory.Build.props` uses to chain to the repository-root one (#30),
-- with the file name quoted or bare. cpm.lua follows the same import for
-- Directory.Packages.props (#56).
-- Stopping at the nearest file was right for jellyfin, whose nearest props
-- file names the framework itself, and wrong for every repository that splits
-- rules between `src/` and `tests/`: there the nearest file names no framework
-- at all, it imports the file that does.
--
-- It is still not MSBuild evaluation. A property set in another import, or
-- further up than the chain reaches, is not seen, and a framework written as
-- `$(DefaultTfm)` stays unknown rather than being guessed at. The other imports
-- are read for one question only: whether they may add F# sources to a project
-- (`M.may_add_sources`).

local snapshot = require("dotnet-tree.snapshot")
local xml = require("dotnet-tree.parser.xml")

local M = {}

local cache = {}

function M.invalidate(path)
  if path then
    cache[vim.fs.normalize(path)] = nil
  else
    cache = {}
  end
end

--- Whether `path`, a props file or another that a project imports, was read:
--- the tree may depend on what it says.
---@param path string
---@return boolean
function M.was_read(path)
  return cache[vim.fs.normalize(path)] ~= nil
end

-- The nearest `filename` at or above `start_dir`, or nil. Stops at `stop_dir`
-- when one is given, at the filesystem root otherwise; the guard is what keeps
-- a symlinked parent from turning the walk into a loop.
function M.find_up(start_dir, filename, stop_dir)
  local dir = vim.fs.normalize(start_dir)
  stop_dir = stop_dir and vim.fs.normalize(stop_dir) or nil
  local guard = 32
  while dir and dir ~= "" and guard > 0 do
    guard = guard - 1
    local candidate = dir .. "/" .. filename
    -- Asked first because it also makes the tree notice a file created there
    if snapshot.stamp(candidate) and vim.fn.filereadable(candidate) == 1 then
      return candidate
    end
    if stop_dir and dir == stop_dir then
      break
    end
    local parent = vim.fn.fnamemodify(dir, ":h")
    if parent == dir then
      break
    end
    dir = parent
  end
  return nil
end

local function push_frameworks(list, seen, text)
  -- `TargetFrameworks` is semicolon separated; `TargetFramework` is a single
  -- value, and splitting it the same way costs nothing and cannot go wrong.
  for tf in text:gmatch("([^;%s]+)") do
    if not tf:find("%$%(", 1, false) and not seen[tf] then
      seen[tf] = true
      table.insert(list, tf)
    end
  end
end

-- Every framework an element tree names, in document order, without
-- duplicates.
--
-- Read from the tree the way `OutputType` is (#16), rather than with a literal
-- `<TargetFramework>` text pattern: the pattern required nothing between the
-- tag name and the '>', so `<TargetFramework Condition="...">net9.0</...>`
-- read as no framework at all even though the value sits in the file we are
-- already reading.
--
-- Frameworks differ from a single-valued property such as `OutputType` in what
-- a `Condition` should mean. `OutputType` gets one answer and a guess picks the
-- wrong build output, so an unevaluated condition reads as unknown. Frameworks
-- are a list the tree displays, so a conditional assignment is kept as a
-- candidate -- but only when nothing unconditional names a framework, so a
-- project whose real answer is written plainly is never widened by a branch we
-- cannot evaluate.
function M.frameworks(root)
  local plain, conditional = {}, {}
  local seen_plain, seen_conditional = {}, {}
  for _, group in ipairs(xml.find_all(root, "PropertyGroup")) do
    local group_conditional = xml.attr_ci(group.attrs, "Condition") ~= nil
    for _, node in ipairs(group.children) do
      if (node.tag == "TargetFramework" or node.tag == "TargetFrameworks") and node.text ~= "" then
        if group_conditional or xml.attr_ci(node.attrs, "Condition") ~= nil then
          push_frameworks(conditional, seen_conditional, node.text)
        else
          push_frameworks(plain, seen_plain, node.text)
        end
      end
    end
  end
  if #plain > 0 then
    return plain
  end
  return conditional
end

-- Whether a props file chains to the one above it with the single import form
-- in scope: `<Import Project="$([MSBuild]::GetPathOfFileAbove(
-- 'Directory.Build.props', ...))" />`, the file name quoted or bare.
-- `filename` is the file chained to: Directory.Build.props by default,
-- Directory.Packages.props for cpm.lua (#56). Only the file name argument is
-- read -- the second argument is a start directory, and "the nearest file of
-- that name strictly above this one" is what every use of it in a repository
-- root chain means. A path built out of a `$(Property)` is not resolved, so an
-- import whose file name argument is not the literal `filename` is not
-- followed.
--
-- A `Condition` on the import is not decided. For Directory.Build.props that
-- is safe: an inherited framework is only ever consulted when neither the
-- project nor any nearer props file named one, so the choice is between a
-- candidate and nothing at all -- not between two answers. For
-- Directory.Packages.props it is an accepted inaccuracy: a conditional chain
-- is followed as if the condition held.
function M.imports_file_above(root, filename)
  filename = (filename or "Directory.Build.props"):lower()
  for _, node in ipairs(xml.find_all(root, "Import")) do
    local project = xml.attr_ci(node.attrs, "Project") or ""
    -- The file name may be quoted or not: NuGet's central package management
    -- docs write it bare, `GetPathOfFileAbove(Directory.Packages.props, ...)`,
    -- and repositories write Directory.Build.props chains that way too.
    local arg = project:match("GetPathOfFileAbove%s*%(%s*['\"]?([^'\",%)]+)")
    arg = arg and vim.trim(arg)
    if arg and arg:lower() == filename then
      return true
    end
  end
  return false
end
local imports_file_above = M.imports_file_above

--- An MSBuild property is whatever the last unconditional assignment says. A
--- `Condition` we cannot evaluate is skipped rather than guessed at, so a
--- property declared only conditionally reads as nil -- unknown -- and the
--- caller decides what to do about it. The value is returned as written: a
--- `$(Property)` reference is not expanded here.
---@param root table parsed XML
---@param name string
---@return string|nil
function M.property(root, name)
  local value = nil
  for _, group in ipairs(xml.find_all(root, "PropertyGroup")) do
    if xml.attr_ci(group.attrs, "Condition") == nil then
      for _, node in ipairs(group.children) do
        if node.tag == name and xml.attr_ci(node.attrs, "Condition") == nil and node.text ~= "" then
          value = node.text
        end
      end
    end
  end
  return value
end

--- Whether a file has F# projects include files they do not name, or may, as
--- when it says so under a Condition.
---@param root table parsed XML
---@return boolean
function M.turns_on_sources(root)
  for _, name in ipairs({ "EnableDefaultCompileItems", "EnableDefaultNoneItems" }) do
    for _, node in ipairs(xml.find_all(root, name)) do
      if node.text:lower() ~= "false" then
        return true
      end
    end
  end
  return false
end

--- The `<Import>`s of a file: the path of each as written, false for one that
--- comes from an SDK.
---@param root table parsed XML
---@return (string|false)[]
function M.imports(root)
  local imports = {}
  for _, node in ipairs(xml.find_all(root, "Import")) do
    local project = xml.attr_ci(node.attrs, "Project")
    table.insert(imports, not xml.attr_ci(node.attrs, "Sdk") and project or false)
  end
  return imports
end

-- Whether a file may add F# sources to the projects importing it
local function adds_sources(root)
  if M.turns_on_sources(root) then
    return true
  end
  for _, group in ipairs(xml.find_all(root, "ItemGroup")) do
    for _, item in ipairs(group.children) do
      local include = xml.attr_ci(item.attrs, "Include")
      if include and (item.tag:find("^Compile") or include:lower():find("%.fs") or include:find("%*$")) then
        return true
      end
    end
  end
  return false
end

-- One props file, parsed once per (path, stamp): the frameworks it names,
-- whether it chains upward, and what matters to an F# project.
local function read_props(path)
  local stamp = snapshot.stamp(path)
  if not stamp then
    return nil
  end
  local cached = cache[path]
  if not (cached and cached.stamp == stamp) then
    local f = io.open(path, "r")
    if not f then
      return nil
    end
    local content = f:read("*a")
    f:close()
    local root = xml.parse(content)
    cached = {
      stamp = stamp,
      frameworks = M.frameworks(root),
      root_namespace = M.property(root, "RootNamespace"),
      imports_above = imports_file_above(root),
      adds_sources = adds_sources(root),
      imports = M.imports(root),
    }
    cache[path] = cached
  end
  return cached
end

-- The frameworks inherited by a project in `dir`, from the nearest
-- `Directory.Build.props` at or above it and, when that file only chains
-- upward, from the file it chains to.
--
-- The second return value is a stamp over every props file the walk actually
-- read, path and stamp, so a caller that caches a project can tell when any of
-- them changed underneath it -- adding a props file in a closer directory
-- moves the whole chain. It is nil only when there is no props file above the
-- project at all; the frameworks are nil whenever the chain named none.
--
-- The chain is bounded by the same guard `find_up` uses, and each step looks
-- strictly above the file it came from, so a props file cannot import itself
-- into a loop.
function M.inherited_frameworks(dir)
  local path = M.find_up(dir, "Directory.Build.props")
  local stamp = {}
  local guard = 32
  while path and guard > 0 do
    guard = guard - 1
    path = vim.fs.normalize(path)
    local entry = read_props(path)
    if not entry then
      break
    end
    table.insert(stamp, path .. "@" .. entry.stamp)
    if #entry.frameworks > 0 then
      return vim.deepcopy(entry.frameworks), table.concat(stamp, "|")
    end
    if not entry.imports_above then
      break
    end
    -- Strictly above: start the next lookup in the parent of this file's own
    -- directory, never in it.
    local dir_of_file = vim.fn.fnamemodify(path, ":h")
    local above = vim.fn.fnamemodify(dir_of_file, ":h")
    path = above ~= dir_of_file and M.find_up(above, "Directory.Build.props") or nil
  end
  if #stamp == 0 then
    return nil, nil
  end
  return nil, table.concat(stamp, "|")
end

--- The `RootNamespace` a project in `dir` inherits, from the nearest
--- `Directory.Build.props` and the files it chains up to; nil when none sets
--- one. Written as it is, `$(...)` references included. The nearest file that
--- sets it wins, as it does in MSBuild when the import comes first.
---
--- The second value is a stamp over the files read, path and stamp, for a
--- caller that caches what it found (see M.inherited_frameworks).
---@param dir string
---@return string|nil
---@return string stamp
function M.inherited_root_namespace(dir)
  local path = M.find_up(dir, "Directory.Build.props")
  local stamp = {}
  local guard = 32
  while path and guard > 0 do
    guard = guard - 1
    path = vim.fs.normalize(path)
    local entry = read_props(path)
    if not entry then
      break
    end
    table.insert(stamp, path .. "@" .. entry.stamp)
    if entry.root_namespace then
      return entry.root_namespace, table.concat(stamp, "|")
    end
    if not entry.imports_above then
      break
    end
    local dir_of_file = vim.fn.fnamemodify(path, ":h")
    local above = vim.fn.fnamemodify(dir_of_file, ":h")
    path = above ~= dir_of_file and M.find_up(above, "Directory.Build.props") or nil
  end
  return nil, table.concat(stamp, "|")
end

-- The file `import` names, written in a file in `dir`; false when there is
-- none, nil when it cannot be told.
local function imported_file(import, dir, project_dir)
  if not import then
    return nil
  end
  local above = import:match("^%s*%$%(%[MSBuild%]::GetPathOfFileAbove%s*%(%s*['\"]?([^'\",%)%$]+)")
  if above then
    local parent = vim.fs.dirname(dir)
    return parent ~= dir and M.find_up(parent, vim.trim(above)) or false
  end
  local path = import:gsub("\\", "/")
  for name, value in pairs({ MSBuildThisFileDirectory = dir .. "/", MSBuildProjectDirectory = project_dir }) do
    path = path:gsub("%$%(" .. name .. "%)", (value:gsub("%%", "%%%%")))
  end
  if path:find("[$@%%]%(") or path:find("[*?]") then
    return nil
  end
  if not path:match("^/") and not path:match("^%a:/") then
    path = dir .. "/" .. path
  end
  return vim.fs.normalize(path)
end

--- Whether some file the F# project in `dir` imports, or MSBuild does for it
--- (`Directory.Build.props` and `.targets`), may include source files the
--- project does not name. True also when that cannot be told.
---@param dir string the project directory
---@param imports (string|false)[] those of the project file, as M.imports gives them
---@return boolean
function M.may_add_sources(dir, imports)
  local seen = {}
  local function any(list, from)
    for _, import in ipairs(list) do
      local path = imported_file(import, from, dir)
      if path == nil then
        return true
      elseif path and not seen[path] then
        seen[path] = true
        local entry = read_props(path)
        if entry and (entry.adds_sources or any(entry.imports, vim.fs.dirname(path))) then
          return true
        end
      end
    end
    return false
  end
  local implied = {}
  for _, name in ipairs({ "Directory.Build.props", "Directory.Build.targets" }) do
    table.insert(implied, M.find_up(dir, name))
  end
  return any(implied, dir) or any(imports, dir)
end

return M
