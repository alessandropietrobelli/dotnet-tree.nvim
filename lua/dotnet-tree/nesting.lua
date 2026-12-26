-- Related files shown under one of them, as Visual Studio and Rider do:
-- appsettings.Development.json under appsettings.json (#55).
--
-- Rules have the shape of neo-tree's `nesting_rules`, but are matched here:
-- neo-tree's own matcher keeps one set of rules for every source, which is the
-- user's for the filesystem one. As there, a rule of higher priority goes
-- first, then the one whose key sorts first, and a file nests once.
local M = {}

--- The rules on by default. The keys cannot be an extension, so that a rule of
--- the user's for one, `razor = { "razor.scss" }`, adds to these.
M.DEFAULTS = {
  ["appsettings.json"] = { pattern = "^(appsettings)%.json$", files = { "%1.*.json" }, ignore_case = true },
  ["*.razor"] = { pattern = "^(.+%.razor)$", files = { "%1.cs", "%1.css", "%1.js" }, ignore_case = true },
  ["*.cshtml"] = { pattern = "^(.+%.cshtml)$", files = { "%1.cs", "%1.css" }, ignore_case = true },
  ["*.resx"] = { pattern = "^(.+)%.resx$", files = { "%1.Designer.cs" }, ignore_case = true },
}

local DEFAULT_PRIORITY = 100

---@class DotnetTreeNestingRule
---@field key string
---@field priority number
---@field pattern string|nil a Lua pattern for the parent's name; nil for a rule by extension
---@field files { text: string, glob: boolean }[] what nests under it: names or globs, with `%1` for a capture
---@field ignore_case boolean
---@field exts string|nil the parent's extension, for a rule by extension

---@class DotnetTreeNestingRules
---@field list DotnetTreeNestingRule[] in the order they apply
---@field by_ending table<string, DotnetTreeNestingRule[]> lower-case last extension -> the rules it may fall under

-- ─── reading the rules ─────────────────────────────────────────────────────

local function report(key, why)
  require("dotnet-tree.git").warn_once("nesting-" .. key, ("nesting rule %s is not used: %s"):format(key, why))
end

-- Lower case, but for the letters after a `%`, which mean something else then
local function lower_pattern(pattern)
  return (pattern:gsub("(%%?)(.)", function(percent, c)
    return percent == "" and c:lower() or percent .. c
  end))
end

---@return DotnetTreeNestingRule|nil
---@return string|nil err
local function read_rule(key, rule)
  if type(rule) ~= "table" then
    return nil, "it is not a table"
  end
  local read = { key = key, priority = tonumber(rule.priority) or DEFAULT_PRIORITY, files = {} }
  local names = rule
  if rule.pattern then
    names = rule.files
    if type(rule.pattern) ~= "string" or type(names) ~= "table" then
      return nil, "`pattern` is a string and `files` a list"
    end
    read.ignore_case = rule.ignore_case == true
    read.pattern = read.ignore_case and lower_pattern(rule.pattern) or rule.pattern
  else
    read.ignore_case, read.exts = false, key
  end
  for _, name in ipairs(names) do
    if type(name) ~= "string" then
      return nil, "the files are strings"
    end
    if read.ignore_case then
      name = name:lower()
    end
    -- As in neo-tree, only a `*` makes a glob; `\*` is the character
    table.insert(read.files, { text = name, glob = name:gsub("\\.", ""):find("*", 1, true) ~= nil })
  end
  if #read.files == 0 then
    return nil, "it names no files"
  end
  return read
end

-- The last extension a parent must have, lower case, or nil when any will do
local function ending_of(rule)
  if rule.exts then
    return rule.exts:match("[^.]*$"):lower()
  end
  local before, ending = rule.pattern:match("^(.*)%%%.(%w+)%)?%$$")
  return ending and before:sub(-1) ~= "%" and ending:lower() or nil
end

--- The rules of the `nesting` option, ready for M.nest: the built-in ones, with
--- the user's added, or in place of those with the same key; `false` removes
--- one. Nil when nesting is off. A rule that cannot be used is reported once.
---@param option { enabled?: boolean, rules?: table }|boolean|nil
---@return DotnetTreeNestingRules|nil
function M.rules(option)
  if option == false or (type(option) == "table" and option.enabled == false) then
    return nil
  end
  local user = type(option) == "table" and option.rules or {}
  local list = {}
  for key, rule in pairs(vim.tbl_extend("force", M.DEFAULTS, user)) do
    if rule then
      local read, err = read_rule(tostring(key), rule)
      if read then
        table.insert(list, read)
      else
        report(tostring(key), err)
      end
    end
  end
  table.sort(list, function(a, b)
    if a.priority ~= b.priority then
      return a.priority > b.priority
    end
    return a.key < b.key
  end)

  -- Most files fall under no rule, and are told by their extension alone
  local any, by_ending = {}, {}
  for rank, rule in ipairs(list) do
    rule.rank = rank
    local ending = ending_of(rule)
    if ending then
      by_ending[ending] = by_ending[ending] or {}
      table.insert(by_ending[ending], rule)
    else
      table.insert(any, rule)
    end
  end
  for _, rules in pairs(by_ending) do
    vim.list_extend(rules, any)
  end
  setmetatable(by_ending, {
    __index = function()
      return any
    end,
  })
  return { list = list, by_ending = by_ending }
end

-- ─── matching ──────────────────────────────────────────────────────────────

local function escape_glob(text)
  return (text:gsub("[%*%?%[%]\\]", "\\%0"))
end

-- A glob as a Lua pattern, and the plain text it starts with
local function glob_pattern(glob)
  local pattern, plain, start, i = {}, true, {}, 1
  local function literal(c)
    table.insert(pattern, vim.pesc(c))
    if plain then
      table.insert(start, c)
    end
  end
  while i <= #glob do
    local c = glob:sub(i, i)
    local close = c == "[" and glob:find("]", i + 2, true)
    if c == "\\" and i < #glob then
      i = i + 1
      literal(glob:sub(i, i))
    elseif c == "*" or c == "?" then
      plain = false
      table.insert(pattern, c == "*" and ".*" or ".")
    elseif close then
      plain = false
      local set = glob:sub(i + 1, close - 1):gsub("%%", "%%%%"):gsub("^!", "^")
      table.insert(pattern, "[" .. set .. "]")
      i = close
    else
      literal(c)
    end
    i = i + 1
  end
  return "^" .. table.concat(pattern) .. "$", table.concat(start)
end

-- What `rule` nests under a file called `name`, as names and globs; nil when it
-- is not a parent for the rule. Raises on a pattern Lua does not accept.
---@return { text: string, glob: boolean }[]|nil
local function wanted(rule, name)
  if rule.exts then
    local base, exts = name:match("^([^.]+)%.(.+)$")
    if exts ~= rule.exts then
      return nil
    end
    return vim.tbl_map(function(file)
      return { text = (file.glob and escape_glob(base) or base) .. "." .. file.text, glob = file.glob }
    end, rule.files)
  end
  if rule.ignore_case then
    name = name:lower()
  end
  local found = { name:find(rule.pattern) }
  if not found[1] then
    return nil
  end
  local from, to = found[1], found[2]
  local captures = #found > 2 and vim.list_slice(found, 3) or { name:sub(from, to) }
  captures[0] = name:sub(from, to)
  return vim.tbl_map(function(file)
    local function plain(text)
      return file.glob and escape_glob(text) or text
    end
    -- As string.gsub, which neo-tree uses, but for the first match alone
    local text = file.text:gsub("%%(.)", function(c)
      local index = tonumber(c)
      if index and not captures[index] then
        error(("%s has no capture %d"):format(rule.pattern, index), 0)
      end
      return index and plain(tostring(captures[index])) or c
    end)
    return { text = plain(name:sub(1, from - 1)) .. text .. plain(name:sub(to + 1)), glob = file.glob }
  end, rule.files)
end

-- The files among `entries` that may nest, by name and by what comes before
-- the first dot, with the case as it is or lowered
local function index_names(entries, lowered)
  local by_name, by_head, all = {}, {}, {}
  local function add(map, key, item)
    map[key] = map[key] or {}
    table.insert(map[key], item)
  end
  for _, entry in ipairs(entries) do
    -- Its place among those an F# project compiles says more than a rule
    if entry.type ~= "directory" and not entry.at then
      local name = lowered and entry.name:lower() or entry.name
      local item = { entry = entry, name = name }
      add(by_name, name, item)
      add(by_head, name:match("^[^.]*"), item)
      table.insert(all, item)
    end
  end
  return { by_name = by_name, by_head = by_head, all = all }
end

local function matching(names, file)
  if not file.glob then
    return names.by_name[file.text] or {}
  end
  local pattern, start = glob_pattern(file.text)
  local head = start:match("^([^.]*)%.")
  return vim.tbl_filter(function(item)
    return item.name:find(pattern) ~= nil
  end, head and (names.by_head[head] or {}) or names.all)
end

-- The entries `rule` nests under `entry`, one of `entries`; `names` keeps their
-- index by whether case is ignored. Raises on what Lua does not accept, in the
-- parent's pattern or in a glob.
local function under(rule, entry, entries, names)
  local items = {}
  for _, file in ipairs(wanted(rule, entry.name) or {}) do
    names[rule.ignore_case] = names[rule.ignore_case] or index_names(entries, rule.ignore_case)
    vim.list_extend(items, matching(names[rule.ignore_case], file))
  end
  return items
end

--- Move the files that belong under another one of the same folder into its
--- `children`, at every level; the order is kept. A file whose parent is not
--- there stays where it is. A linked file and one of the folder's own are not
--- put together: only one of them is there to be renamed or deleted.
---@param entries DotnetTreeEntry[] sorted
---@param rules DotnetTreeNestingRules
function M.nest(entries, rules)
  local pairings, names = {}, {}
  for position, entry in ipairs(entries) do
    if entry.type == "directory" then
      M.nest(entry.children, rules)
    else
      for _, rule in ipairs(rules.by_ending[(entry.name:match("%.([^.]*)$") or ""):lower()]) do
        local ok, items = pcall(under, rule, entry, entries, names)
        if not ok then
          report(rule.key, tostring(items))
        else
          for _, item in ipairs(items) do
            table.insert(pairings, { rank = rule.rank, position = position, parent = entry, child = item.entry })
          end
        end
      end
    end
  end
  if #pairings == 0 then
    return
  end
  -- Pairings of one rule and one parent do not compete
  table.sort(pairings, function(a, b)
    if a.rank ~= b.rank then
      return a.rank < b.rank
    end
    return a.position < b.position
  end)

  local parent_of = {}
  local function is_below(entry, other)
    while entry and entry ~= other do
      entry = parent_of[entry]
    end
    return entry == other
  end
  for _, pair in ipairs(pairings) do
    local parent, child = pair.parent, pair.child
    -- Two files whose rules each want the other: the first pairing stands
    if not parent_of[child] and not is_below(parent, child) and (parent.link == nil) == (child.link == nil) then
      parent_of[child] = parent
    end
  end

  local all = vim.list_slice(entries)
  for i = #entries, 1, -1 do
    entries[i] = nil
  end
  for _, entry in ipairs(all) do
    local parent = parent_of[entry]
    if parent then
      parent.children = parent.children or {}
    end
    table.insert(parent and parent.children or entries, entry)
  end
end

return M
