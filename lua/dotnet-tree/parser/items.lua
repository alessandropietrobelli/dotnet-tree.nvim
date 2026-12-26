-- The file items a project names: `<Compile Include>`, `<None Remove>` and the
-- like, in document order. They say which files from outside the project
-- directory are linked into it, and which of its own are left out.
--
-- It is not MSBuild evaluation. Only what the project file itself says is
-- read, no import; an item that needs evaluating (a Condition, a `$(...)`, an
-- item inside a Target or a Choose) links nothing and removes nothing, but is
-- kept as `uncertain`: a file it could include is not called excluded.
--
-- How patterns match was checked against `dotnet msbuild -getItem` (SDK
-- 10.0.405), and is why this does not use vim.glob:
--
--   - case is ignored, whatever the file system;
--   - `[x]` and `{a,b}` are plain characters;
--   - `**` counts only as a whole segment: `Old**` and `**.cs` are file names;
--   - `*.*` matches a name with no dot too;
--   - `Old\**` is every file below Old, at any depth;
--   - an Exclude on a pattern is compared with the path as the pattern writes
--     it, so `.\Old\**` takes nothing out of `**\*.cs`, and `**\A.cs` takes
--     `..\Shared\A.cs` out of `..\Shared\*.cs`. A Remove compares both that
--     and the full path.
local props = require("dotnet-tree.parser.props")
local xml = require("dotnet-tree.parser.xml")

local M = {}

-- The item types whose files a project shows. Others can hold files too, but
-- as inputs of a tool or as references to binaries.
local FILE_ITEMS = {}
for name in
  ([[Compile None Content EmbeddedResource AdditionalFiles Page ApplicationDefinition Resource SplashScreen
  DesignData Protobuf TypeScriptCompile AvaloniaXaml AvaloniaResource MauiXaml MauiCss MauiImage MauiIcon MauiFont
  MauiAsset MauiSplashScreen AndroidResource AndroidAsset BundleResource]]):gmatch("%S+")
do
  FILE_ITEMS[name] = true
end

-- The items the F# compiler is given, in this order whatever the project's.
-- A `CompileOrder` on a Compile moves it.
local COMPILED = { CompileBefore = 2, Compile = 4, CompileAfter = 6 }
local COMPILE_ORDER = { compilefirst = 1, compilebefore = 3, compileafter = 5, compilelast = 7 }
for name in pairs(COMPILED) do
  FILE_ITEMS[name] = true
end

-- Items that never name a file of the project, left out of the list
local NOT_FILES = {
  PackageReference = true,
  PackageVersion = true,
  ProjectReference = true,
  FrameworkReference = true,
  Reference = true,
  Using = true,
  Folder = true,
  InternalsVisibleTo = true,
}

---@class DotnetTreeItemValue one path or pattern of an item
---@field text string as written
---@field path string|nil absolute, when it is a plain path
---@field key string|nil `path` in lower case
---@field base string|nil absolute, the directory a pattern starts from
---@field segments table[]|nil the pattern below `base`
---@field written string|nil `base` as written, with `/`
---@field whole table[] every segment as written, as a pattern
---@field rooted boolean whether it is written as an absolute path

---@class DotnetTreeItem
---@field type string "Compile", "None"...
---@field op string "include", "remove" or "update"
---@field values DotnetTreeItemValue[]
---@field maybe string[] Lua patterns for the ends of the values that need evaluating
---@field exclude DotnetTreeItemValue[]
---@field uncertain boolean whether it applies cannot be told
---@field link string|nil
---@field link_base string|nil
---@field link_unknown boolean its place in the project cannot be told
---@field visible boolean
---@field compile_order string|nil in lower case

-- ─── paths and patterns ────────────────────────────────────────────────────

-- `%XX`, as MSBuild escapes characters that mean something to it
local function unescape(text)
  return (text:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

local function needs_evaluating(text)
  return text:find("[$@%%]%(") ~= nil
end

-- Split on `;`, except inside `$(...)`, `@(...)` and `%(...)`
local function split_values(text)
  local values, from, depth, i = {}, 1, 0, 1
  while i <= #text + 1 do
    local c = text:sub(i, i)
    if c == "" or (c == ";" and depth == 0) then
      local value = vim.trim(text:sub(from, i - 1))
      if value ~= "" then
        table.insert(values, value)
      end
      from = i + 1
    elseif depth > 0 and c == "(" then
      depth = depth + 1
    elseif depth > 0 and c == ")" then
      depth = depth - 1
    elseif depth == 0 and text:find("^[$@%%]%(", i) then
      depth = 1
      i = i + 1
    end
    i = i + 1
  end
  return values
end

-- One path segment with `*` and `?`, as a Lua pattern; `?` is one character,
-- not one byte
local function segment_pattern(segment)
  if segment == "*.*" then
    return "^.*$"
  end
  local pattern = vim.pesc(unescape(segment):lower())
  pattern = pattern:gsub("%%%*", ".*"):gsub("%%%?", "[^\128-\191][\128-\191]*")
  return "^" .. pattern .. "$"
end

-- A value as MSBuild reads it from a project in `dir`, or nil when it can
-- match no file.
---@return DotnetTreeItemValue|nil
local function compile(text, dir)
  local slashed = text:gsub("\\", "/")
  if slashed:sub(-1) == "/" then
    return nil
  end
  local rooted = slashed:match("^/") ~= nil or slashed:match("^%a:/") ~= nil
  local fixed, segments, whole = {}, {}, {}
  for segment in slashed:gmatch("[^/]+") do
    local wild = segment:find("[*?]") ~= nil
    if #segments == 0 and not wild then
      table.insert(fixed, unescape(segment))
      table.insert(whole, { pattern = segment_pattern(segment) })
    elseif segment == ".." or (segment ~= "**" and segment:find("**", 1, true)) then
      return nil
    elseif segment == "**" then
      table.insert(segments, { any = true })
    elseif segment ~= "." then
      table.insert(segments, { pattern = segment_pattern(segment) })
    end
  end
  local written = table.concat(fixed, "/")
  local path = written
  if not rooted then
    path = dir .. "/" .. path
  elseif slashed:sub(1, 1) == "/" then
    path = "/" .. path
  end
  path = vim.fs.normalize(path)
  if #segments == 0 then
    return { text = text, path = path, key = path:lower(), whole = whole, rooted = rooted }
  end
  if segments[#segments].any then
    table.insert(segments, { pattern = "^.*$" })
  end
  vim.list_extend(whole, segments)
  return { text = text, base = path, segments = segments, written = written, whole = whole, rooted = rooted }
end

local function match_segments(segments, i, parts, j)
  local segment = segments[i]
  if not segment then
    return parts[j] == nil
  end
  if segment.any then
    for k = j, #parts do
      if match_segments(segments, i + 1, parts, k) then
        return true
      end
    end
    return false
  end
  return parts[j] ~= nil and parts[j]:find(segment.pattern) ~= nil and match_segments(segments, i + 1, parts, j + 1)
end

--- Whether `path` is `dir` or below it, ignoring case.
---@param path string
---@param dir string
---@return boolean
function M.within(path, dir)
  path, dir = path:lower(), (dir:lower():gsub("/$", ""))
  return path == dir or path:sub(1, #dir + 1) == dir .. "/"
end

local function split_path(path)
  return vim.split(path:lower(), "/", { trimempty = true })
end

---@param value DotnetTreeItemValue
---@param path string absolute, normalized
---@return boolean
function M.matches(value, path)
  if value.path then
    return value.key == path:lower()
  end
  if not M.within(path, value.base) then
    return false
  end
  return match_segments(value.segments, 1, split_path(path:sub(#value.base + 1)), 1)
end

local function matches_any(values, path)
  for _, value in ipairs(values) do
    if M.matches(value, path) then
      return true
    end
  end
  return false
end

-- What the default items of an SDK project are matched by
local function everything_in(dir)
  return { base = dir, written = "", rooted = false }
end

-- `path`, matched by the pattern `source`, as MSBuild writes it: `source` up
-- to its first wildcard, then the rest
local function as_written(source, path)
  return source.written .. "/" .. path:sub(#source.base + 1):gsub("^/", "")
end

-- Whether an Exclude next to `source`, the value of the Include that matched
-- `path`, takes it out
local function is_held_out(excludes, source, path)
  if source.path or source.rooted then
    return matches_any(excludes, path)
  end
  for _, value in ipairs(excludes) do
    if value.rooted then
      if source.written == "" and M.matches(value, path) then
        return true
      end
    elseif match_segments(value.whole, 1, split_path(as_written(source, path)), 1) then
      return true
    end
  end
  return false
end

-- Whether a Remove takes out `path`; `source` is as above
local function is_removed(values, source, path)
  if matches_any(values, path) then
    return true
  end
  return not (source.path or source.rooted) and is_held_out(values, source, path)
end

-- ─── reading ───────────────────────────────────────────────────────────────

-- The values of an attribute: those that can be read, and for the others what
-- the paths they give end in, all that is known of them.
local function read_values(text, dir)
  local values, maybe = {}, {}
  for _, value in ipairs(split_values(text or "")) do
    if needs_evaluating(value) then
      local ending = value:match("^.*%)(.*)$") or ""
      ending = ending:gsub("\\", "/"):gsub("^.*%.%./", "/")
      -- `**/` can be no directory at all, so its `/` goes with it
      ending = vim.pesc(unescape(ending):lower()):gsub("%%%*%%%*/", ".*"):gsub("%%%*", ".*"):gsub("%%%?", ".")
      table.insert(maybe, ending .. "$")
    else
      table.insert(values, compile(value, dir))
    end
  end
  return values, maybe
end

-- Metadata, written as an attribute or as a child element. The second value
-- says it is there but cannot be told.
local function metadata(node, name)
  local value = xml.attr_ci(node.attrs, name)
  if value then
    return value ~= "" and value or nil, false
  end
  for _, child in ipairs(node.children) do
    if child.tag == name and child.text ~= "" then
      if xml.attr_ci(child.attrs, "Condition") then
        return nil, true
      end
      value = child.text
    end
  end
  return value, false
end

-- `%(RecursiveDir)`, `%(Filename)` and `%(Extension)` are known; the rest is
-- MSBuild's to expand
local LINK_METADATA = { recursivedir = true, filename = true, extension = true }

local function is_known_link(link)
  local rest = link:gsub("%%%((%w+)%)", function(name)
    return LINK_METADATA[name:lower()] and "" or nil
  end)
  return not needs_evaluating(rest)
end

local OPS = { "Include", "Remove", "Update" }

local function read_item(node, dir, uncertain)
  local op, text
  for _, name in ipairs(OPS) do
    text = xml.attr_ci(node.attrs, name)
    if text then
      op = name:lower()
      break
    end
  end
  if not op then
    return nil
  end
  local values, maybe = read_values(text, dir)
  local exclude, unknown_exclude = read_values(xml.attr_ci(node.attrs, "Exclude"), dir)
  local link, link_unknown = metadata(node, "Link")
  local link_base, base_unknown = metadata(node, "LinkBase")
  local visible = metadata(node, "Visible")
  local compile_order = metadata(node, "CompileOrder")
  if link then
    link_unknown = not is_known_link(link)
  elseif link_base then
    link_unknown = link_unknown or needs_evaluating(link_base)
  else
    link_unknown = link_unknown or base_unknown
  end
  return {
    type = node.tag,
    op = op,
    values = values,
    maybe = maybe,
    exclude = exclude,
    uncertain = uncertain or #unknown_exclude > 0 or xml.attr_ci(node.attrs, "Condition") ~= nil,
    link = link,
    link_base = link_base,
    link_unknown = link_unknown,
    visible = not (visible and visible:lower() == "false"),
    compile_order = compile_order and compile_order:lower(),
  }
end

-- What `<DefaultItemExcludes>` adds to the SDK's own, from the assignments in
-- the project: those written out, next to the `$(DefaultItemExcludes)` that
-- keeps the previous ones.
local function default_excludes(root, dir)
  local excludes = {}
  for _, group in ipairs(xml.find_all(root, "PropertyGroup")) do
    for _, node in ipairs(group.children) do
      if node.tag == "DefaultItemExcludes" then
        if not node.text:lower():find("$(defaultitemexcludes)", 1, true) then
          excludes = {}
        end
        if not xml.attr_ci(group.attrs, "Condition") and not xml.attr_ci(node.attrs, "Condition") then
          vim.list_extend(excludes, (read_values(node.text, dir)))
        end
      end
    end
  end
  return excludes
end

local LANGUAGE = { csproj = ".cs", vbproj = ".vb", fsproj = "" }
-- The SDKs whose default items were read, by what they add to Microsoft.NET.Sdk's
local SDKS = {
  ["microsoft.net.sdk"] = "base",
  ["microsoft.net.sdk.windowsdesktop"] = "base",
  ["microsoft.net.sdk.worker"] = "worker",
  ["microsoft.net.sdk.web"] = "web",
  ["microsoft.net.sdk.razor"] = "web",
  ["microsoft.net.sdk.blazorwebassembly"] = "web",
}

-- Whether an F# project compiles only what its items name, as far as its own
-- file says: the F# SDK includes no source by itself, unless told to.
local function lists_sources(root, sdk)
  for name in (sdk or "unknown"):gmatch("[^;]+") do
    if not SDKS[vim.trim((name:gsub("/.*$", ""))):lower()] then
      return false
    end
  end
  return not props.turns_on_sources(root)
end

-- What decides which item a file is in without being named: nil when the
-- project has no default items, as an old one that lists every file.
local function read_defaults(root, project_path, sdk)
  local language = LANGUAGE[project_path:match("%.(%w+)$") or ""]
  local function is(name, expected)
    local value = props.property(root, name)
    return value ~= nil and value:lower() == expected
  end
  if not sdk or not language or is("EnableDefaultItems", "false") then
    return nil
  end
  local family = "unknown"
  for name in sdk:gmatch("[^;]+") do
    local known = SDKS[vim.trim((name:gsub("/.*$", ""))):lower()]
    if known and (family == "unknown" or family == "base") then
      family = known
    end
  end
  -- These bring default items of their own, for images and XAML
  if #xml.find_all(root, "UseMaui") + #xml.find_all(root, "UseWinUI") > 0 then
    family = "unknown"
  end
  local off = {}
  for _, name in ipairs({ "Compile", "None", "EmbeddedResource", "Content", "Page" }) do
    off[name] = is("EnableDefault" .. name .. "Items", "false")
  end
  if language == "" then
    -- The F# SDK turns these off unless told otherwise, as compile order matters
    off.Compile = true
    off.None = not is("EnableDefaultNoneItems", "true")
  end
  return { language = language, family = family, off = off, wpf = is("UseWPF", "true") }
end

---@class DotnetTreeItems
---@field list DotnetTreeItem[] in document order, those inside a Target last, as they run
---@field excludes DotnetTreeItemValue[] from DefaultItemExcludes
---@field defaults table|nil what the SDK includes by itself
---@field links boolean whether something outside the project may be linked
---@field removes boolean whether something may be left out
---@field index table|nil the places in `list` by path, made by the first M.is_excluded
---@field fsharp boolean whether files are compiled in the order of the items
---@field lists_sources boolean whether an F# source no item names is left out, unless an imported file has it
---@field place_of (fun(path: string): integer|nil)|nil what M.compile_order gave
---@field imports (string|false)[]|nil when `lists_sources`, the files the project imports

--- The file items of a parsed project file.
---@param root table from xml.parse
---@param project_path string
---@param sdk string|nil
---@return DotnetTreeItems
function M.read(root, project_path, sdk)
  local dir = vim.fs.dirname(project_path)
  local list, in_targets = {}, {}

  local function walk(node, uncertain, into)
    for _, child in ipairs(node.children) do
      if child.tag == "ItemGroup" then
        local group_uncertain = uncertain or xml.attr_ci(child.attrs, "Condition") ~= nil
        for _, item_node in ipairs(child.children) do
          local item = not NOT_FILES[item_node.tag] and read_item(item_node, dir, group_uncertain)
          if item then
            table.insert(into, item)
          end
        end
      elseif child.tag == "Target" then
        walk(child, true, in_targets)
      elseif child.tag == "Choose" or child.tag == "When" or child.tag == "Otherwise" then
        walk(child, true, into)
      end
    end
  end
  for _, project in ipairs(root.children) do
    if project.tag == "Project" then
      walk(project, false, list)
    end
  end
  vim.list_extend(list, in_targets)

  local result = { list = list, excludes = default_excludes(root, dir), links = false }
  result.removes = #result.excludes > 0
  for _, item in ipairs(list) do
    if not item.uncertain and FILE_ITEMS[item.type] then
      if item.op == "remove" or #item.exclude > 0 then
        result.removes = true
      end
      for _, value in ipairs(item.op == "include" and item.values or {}) do
        -- A pattern starting above the project reaches outside it as well
        if not M.within(value.path or value.base, dir) then
          result.links = true
        end
      end
    end
  end
  result.fsharp = project_path:lower():match("%.fsproj$") ~= nil
  result.lists_sources = result.fsharp and lists_sources(root, sdk)
  result.imports = result.lists_sources and props.imports(root) or nil
  if result.removes or result.lists_sources then
    result.defaults = read_defaults(root, project_path, sdk)
  end
  return result
end

-- ─── which files are left out ──────────────────────────────────────────────

local WEB_CONTENT = { json = true, config = true, cshtml = true, razor = true }
local WORKER_CONTENT = { json = true, config = true }

-- The items the SDK puts a file in by itself, as a set of types. `["?"]` is a
-- type that cannot be told, which no Remove takes it out of.
local function default_types(defaults, rel)
  if not defaults then
    return {}
  end
  rel = rel:lower()
  local ext = rel:match("%.([^./]*)$") or ""
  local off, family = defaults.off, defaults.family
  local is_content = (family == "web" and (WEB_CONTENT[ext] or rel:match("^wwwroot/")))
    or (family == "worker" and WORKER_CONTENT[ext])
  if is_content then
    return off.Content and { ["?"] = true } or { Content = true }
  elseif defaults.language ~= "" and "." .. ext == defaults.language then
    return { Compile = not off.Compile or nil }
  elseif ext == "resx" then
    return { EmbeddedResource = not off.EmbeddedResource or nil }
  elseif ext == "xaml" and defaults.wpf then
    if rel == "app.xaml" or rel == "application.xaml" or off.Page then
      return { ["?"] = true }
    end
    return { Page = true }
  end
  return { None = not off.None or nil, ["?"] = (family == "unknown" or ext == "xaml") or nil }
end

-- The items that can say something about `path`, in document order. Those of
-- plain paths are found by path: comparing every file with every item takes
-- most of a second in a project that lists thousands.
local function items_about(items, path)
  local index = items.index
  if not index then
    index = { plain = {}, others = {} }
    for i, item in ipairs(items.list) do
      local is_plain = #item.maybe == 0
      for _, value in ipairs(item.values) do
        is_plain = is_plain and value.path ~= nil
      end
      if not is_plain then
        table.insert(index.others, i)
      else
        for _, value in ipairs(item.values) do
          index.plain[value.key] = index.plain[value.key] or {}
          table.insert(index.plain[value.key], i)
        end
      end
    end
    items.index = index
  end
  local about = {}
  local plain, others, p, o = index.plain[path:lower()] or {}, index.others, 1, 1
  while plain[p] or others[o] do
    if not others[o] or (plain[p] and plain[p] < others[o]) then
      table.insert(about, items.list[plain[p]])
      p = p + 1
    else
      table.insert(about, items.list[others[o]])
      o = o + 1
    end
  end
  return about
end

local function is_fsharp_source(path)
  return path:lower():find("%.fsi?$") ~= nil
end

--- Whether the project leaves out `path`, a file under its directory: some
--- Remove, Exclude or DefaultItemExcludes took it out, and at the end no item
--- has it. Items apply in order, so a file taken out of None and put in
--- EmbeddedResource is in the project. A file nothing ever took out is not
--- excluded, even when no item has it, save for an F# source when
--- `sources_listed`: that one is compiled only if an item names it.
---@param items DotnetTreeItems
---@param dir string the project directory
---@param path string
---@param sources_listed boolean|nil
---@return boolean
function M.is_excluded(items, dir, path, sources_listed)
  local types = default_types(items.defaults, path:sub(#dir + 2))
  local taken_out = sources_listed == true and is_fsharp_source(path)
  if next(types) and is_held_out(items.excludes, everything_in(dir), path) then
    types, taken_out = {}, true
  end
  for _, item in ipairs(items_about(items, path)) do
    local shown = FILE_ITEMS[item.type]
    if item.op == "include" then
      for _, value in ipairs(item.values) do
        if M.matches(value, path) then
          if is_held_out(item.exclude, value, path) then
            taken_out = taken_out or (shown and not item.uncertain) or false
          elseif shown or not item.uncertain then
            types[item.type] = true
          end
        end
      end
      for _, ending in ipairs(shown and item.maybe or {}) do
        if path:lower():find(ending) then
          types[item.type] = true
        end
      end
    elseif item.op == "remove" and not item.uncertain and types[item.type] then
      if matches_any(item.values, path) then
        types[item.type] = nil
        taken_out = true
      end
    end
  end
  return taken_out and next(types) == nil
end

-- ─── the order F# compiles files in ────────────────────────────────────────

--- A function giving the place of a file, by its absolute path, among those an
--- F# project compiles, or nil for one that is not compiled. An item with a
--- Condition counts, as one that may be there. Files of one pattern share a
--- place, in which MSBuild sorts them by path.
---@param items DotnetTreeItems
---@return fun(path: string): integer|nil
function M.compile_order(items)
  if items.place_of then
    return items.place_of
  end
  local plain, others, removes, count = {}, {}, {}, 0
  for _, item in ipairs(items.list) do
    local rank = item.type == "Compile" and COMPILE_ORDER[item.compile_order] or COMPILED[item.type]
    if rank and item.op == "include" then
      local function add(list, value, ending)
        count = count + 1
        -- More than a project has items, so that the rank decides first
        local at = rank * 1e9 + count
        table.insert(list, { at = at, count = count, item = item, value = value, ending = ending })
      end
      for _, value in ipairs(item.values) do
        local key = value.path and value.path:lower()
        if key then
          plain[key] = plain[key] or {}
        end
        add(key and plain[key] or others, value)
      end
      for _, ending in ipairs(item.maybe) do
        add(others, nil, ending)
      end
    elseif rank and item.op == "remove" and not item.uncertain then
      count = count + 1
      table.insert(removes, { count = count, item = item })
    end
  end

  local function names(source, path)
    if source.ending then
      return is_fsharp_source(path) and path:lower():find(source.ending) ~= nil
    end
    return M.matches(source.value, path) and not is_held_out(source.item.exclude, source.value, path)
  end
  local function is_removed_later(source, path)
    for _, remove in ipairs(removes) do
      if remove.count > source.count and remove.item.type == source.item.type then
        local values = remove.item.values
        if matches_any(values, path) or (source.value and is_removed(values, source.value, path)) then
          return true
        end
      end
    end
    return false
  end

  local function find(path)
    local first
    for _, sources in ipairs({ plain[path:lower()] or {}, others }) do
      for _, source in ipairs(sources) do
        if (not first or source.at < first) and names(source, path) and not is_removed_later(source, path) then
          first = source.at
        end
      end
    end
    return first
  end

  -- It depends on the items alone, so it is kept with them: false is "none"
  local known = {}
  items.place_of = function(path)
    if known[path] == nil then
      known[path] = find(path) or false
    end
    return known[path] or nil
  end
  return items.place_of
end

-- ─── which files are linked ────────────────────────────────────────────────

-- Where a linked file sits in the project: its Link, or the SDK's default,
-- `%(LinkBase)/%(RecursiveDir)%(Filename)%(Extension)`. Relative, with `/`.
local function link_path(link, link_base, file)
  local name = vim.fs.basename(file.path)
  local extension = name:match("%.[^.]*$") or ""
  local values = {
    recursivedir = file.recursive_dir,
    filename = name:sub(1, #name - #extension),
    extension = extension,
  }
  local text
  if link then
    text = unescape(link):gsub("%%%((%w+)%)", function(key)
      return values[key:lower()]
    end)
  else
    text = (link_base and unescape(link_base) .. "/" or "") .. file.recursive_dir .. name
  end
  -- A path leading out of the project is shown from its root
  local parts = {}
  for part in text:gsub("\\", "/"):gmatch("[^/]+") do
    if part == ".." then
      table.remove(parts)
    elseif part ~= "." then
      table.insert(parts, part)
    end
  end
  return #parts > 0 and table.concat(parts, "/") or name
end

---@class DotnetTreeLink
---@field path string the file, absolute
---@field link string its place in the project, relative, with `/`
---@field by_pattern boolean whether `expand` gave it, so it is on disk

--- The files from outside the project directory its items link, in document
--- order. `expand` lists the files a pattern matches, none under `dir`. A plain
--- path is given back whether the file is there or not, as MSBuild does.
---@param items DotnetTreeItems
---@param dir string the project directory
---@param expand fun(value: DotnetTreeItemValue): string[]
---@return DotnetTreeLink[]
function M.links(items, dir, expand)
  local found = {}
  for _, item in ipairs(items.list) do
    if not item.uncertain and FILE_ITEMS[item.type] then
      if item.op == "include" then
        for _, value in ipairs(item.values) do
          local paths = {}
          if value.path then
            paths = not M.within(value.path, dir) and { value.path } or {}
          elseif not M.within(value.base, dir) then
            paths = expand(value)
          end
          for _, path in ipairs(paths) do
            if not is_held_out(item.exclude, value, path) then
              local parent = vim.fs.dirname(path)
              local below = value.base and parent:sub(#value.base + 1):gsub("^/", "") or ""
              table.insert(found, {
                type = item.type,
                path = path,
                source = value,
                recursive_dir = below ~= "" and below .. "/" or "",
                link = item.link,
                link_base = item.link_base,
                hidden = item.link_unknown or not item.visible,
              })
            end
          end
        end
      elseif item.op == "remove" then
        found = vim.tbl_filter(function(file)
          return file.type ~= item.type or not is_removed(item.values, file.source, file.path)
        end, found)
      elseif item.link or item.link_unknown then
        for _, file in ipairs(found) do
          if file.type == item.type and matches_any(item.values, file.path) then
            file.link, file.hidden = item.link, file.hidden or item.link_unknown
          end
        end
      end
    end
  end

  local links, seen = {}, {}
  for _, file in ipairs(found) do
    if not file.hidden then
      local link = link_path(file.link, file.link_base, file)
      if not seen[link .. "\n" .. file.path] then
        seen[link .. "\n" .. file.path] = true
        table.insert(links, { path = file.path, link = link, by_pattern = file.source.base ~= nil })
      end
    end
  end
  return links
end

-- Whether `path` is in the project by `rules`, its patterns from outside and
-- its Removes, in order
local function has_by_pattern(rules, path)
  local types = {}
  for _, rule in ipairs(rules) do
    local item = rule.item
    if not rule.value then
      if types[item.type] and matches_any(item.values, path) then
        types[item.type] = nil
      end
    elseif M.matches(rule.value, path) and not is_held_out(item.exclude, rule.value, path) then
      types[item.type] = true
    end
  end
  return next(types) ~= nil
end

--- What moving `old` to `new`, or deleting it when `new` is nil, does to a
--- project that is not its own: "named" when an Include of the project gives
--- its path, which is then wrong; "pattern" when one from outside matched it
--- and no longer does; nil when nothing changes. A Condition does not matter
--- here: the path is written all the same.
---@param items DotnetTreeItems
---@param dir string the directory of that project
---@param old string
---@param new string|nil
---@param files string[]|nil when `old` is a folder, the files that were below it
---@return "named"|"pattern"|nil
function M.broken_by_move(items, dir, old, new, files)
  local rules, reaches_out = {}, false
  for _, item in ipairs(items.list) do
    if FILE_ITEMS[item.type] and item.op == "include" then
      for _, value in ipairs(item.values) do
        local fixed = value.path or value.base
        if fixed:lower() == old:lower() or (files and M.within(fixed, old)) then
          return "named"
        end
        if value.base and not M.within(value.base, dir) then
          table.insert(rules, { item = item, value = value })
          reaches_out = true
        end
      end
    elseif item.op == "remove" and not item.uncertain then
      table.insert(rules, { item = item })
    end
  end
  for _, file in ipairs(reaches_out and (files or { old }) or {}) do
    if has_by_pattern(rules, file) and not (new and has_by_pattern(rules, new .. file:sub(#old + 1))) then
      return "pattern"
    end
  end
  return nil
end

return M
