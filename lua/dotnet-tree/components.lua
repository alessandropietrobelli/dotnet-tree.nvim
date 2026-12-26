local common = require("neo-tree.sources.common.components")

local M = {}
for k, v in pairs(common) do
  M[k] = v
end

-- By code point: typed as characters, those of the private use area had got lost
-- on the way into this file, and nothing shows that a string is empty
local glyph = vim.fn.nr2char

local KIND_ICONS = {
  solution = { glyph(0xf0610), "Special" }, -- md-microsoft_visual_studio
  project = { glyph(0xf03d7), "Function" }, -- md-package_variant_closed
  dependencies = { glyph(0xf0645), "Type" }, -- md-file_tree
  projrefs = { glyph(0xf0339), "Function" }, -- md-link_variant
  packages = { glyph(0xf03d6), "Statement" }, -- md-package_variant
  frameworks = { glyph(0xf0328), "Constant" }, -- md-layers
  package = { glyph(0xf03d7), "String" }, -- md-package_variant_closed
  project_reference = { glyph(0xf0610), "Function" }, -- md-microsoft_visual_studio
  framework = { glyph(0xf0aae), "Constant" }, -- md-dot_net
  linked_file = { glyph(0xf0337), "NeoTreeSymbolicLinkTarget" }, -- md-link
  link_folder = { glyph(0xf0337), "NeoTreeDirectoryIcon" }, -- md-link
}

-- For a file on disk that the project leaves out, and a folder of only those
local EXCLUDED_HL = "NeoTreeDimText"

-- `icon` dimmed when the node is excluded; for a selected node neo-tree gives
-- back a list, which keeps its colours
local function dim_excluded(icon, node)
  if node.extra and node.extra.excluded and icon.text then
    icon.highlight = EXCLUDED_HL
  end
  return icon
end

function M.icon(config, node, state)
  local kind = node.extra and node.extra.kind
  local mapping = KIND_ICONS[kind]

  if mapping then
    return {
      text = mapping[1] .. " ",
      highlight = mapping[2],
    }
  end

  if kind == "folder" or kind == "sln_folder" then
    local saved_type = node.type
    node.type = "directory"
    local res = common.icon(config, node, state)
    node.type = saved_type
    return dim_excluded(res, node)
  end

  return dim_excluded(common.icon(config, node, state), node)
end

--- neo-tree draws an expander only when its own file nesting is set up. Here a
--- file with others under it has one unless `with_expanders` says otherwise,
--- or nothing would tell it from the rest.
function M.indent(config, node, state)
  if config.with_expanders == nil and node.extra and node.extra.nested then
    config = setmetatable({ with_expanders = true }, { __index = config })
  end
  return common.indent(config, node, state)
end

-- The paths of the files nested under this one, while they are not shown
local function hidden_files(node)
  local nested = node.extra and node.extra.nested
  return nested and not node:is_expanded() and nested or {}
end

-- neo-tree's own
local DEFAULT_SYMBOLS = {
  added = glyph(0x271a),
  modified = glyph(0xf444),
  deleted = glyph(0x2716),
  renamed = glyph(0xf0055),
  untracked = glyph(0xf128),
  ignored = glyph(0xf474),
  unstaged = glyph(0xf0131),
  staged = glyph(0xf046),
  conflict = glyph(0xe727),
}

local function resolve_symbols(state, config)
  local cfg = state and state.config and state.config.default_component_configs
  local from_state = cfg and cfg.git_status and cfg.git_status.symbols or {}
  local from_config = config and config.symbols or {}
  return vim.tbl_extend("force", DEFAULT_SYMBOLS, from_state, from_config)
end

function M.git_status(config, node, state)
  local code = node.extra and node.extra.git_status
  local rolled_up = node.extra and node.extra.git_rolled_up
  if not code and #hidden_files(node) > 0 then
    code, rolled_up = node.extra.git_below, true
  end
  if not code or code == "" then
    return { text = "" }
  end

  local symbols = resolve_symbols(state, config)
  local staged = code:sub(1, 1)
  local unstaged = code:sub(2, 2)

  local change_sym, change_hl
  if code == "??" then
    change_sym, change_hl = symbols.untracked, "NeoTreeGitUntracked"
  elseif code == "!!" then
    change_sym, change_hl = symbols.ignored, "NeoTreeGitIgnored"
  elseif
    staged == "U"
    or unstaged == "U"
    or (staged == "A" and unstaged == "A")
    or (staged == "D" and unstaged == "D")
  then
    change_sym, change_hl = symbols.conflict, "NeoTreeGitConflict"
  elseif staged == "R" or unstaged == "R" then
    change_sym, change_hl = symbols.renamed, "NeoTreeGitRenamed"
  elseif staged == "A" or unstaged == "A" then
    change_sym, change_hl = symbols.added, "NeoTreeGitAdded"
  elseif staged == "D" or unstaged == "D" then
    change_sym, change_hl = symbols.deleted, "NeoTreeGitDeleted"
  elseif staged == "M" or unstaged == "M" or staged == "T" or unstaged == "T" then
    change_sym, change_hl = symbols.modified, "NeoTreeGitModified"
  end

  local state_sym, state_hl
  if not rolled_up and code ~= "??" and code ~= "!!" then
    if unstaged ~= " " and unstaged ~= "" then
      state_sym, state_hl = symbols.unstaged, "NeoTreeGitUnstaged"
    elseif staged ~= " " and staged ~= "" then
      state_sym, state_hl = symbols.staged, "NeoTreeGitStaged"
    end
  end

  local parts = {}
  if change_sym and change_sym ~= "" then
    table.insert(parts, { text = " " .. change_sym, highlight = change_hl or "NeoTreeGitModified" })
  end
  if state_sym and state_sym ~= "" then
    table.insert(parts, { text = " " .. state_sym, highlight = state_hl or change_hl or "NeoTreeGitModified" })
  end

  if #parts == 0 then
    return { text = "" }
  end
  if #parts == 1 then
    return parts[1]
  end
  return parts
end

local function git_name_hl(code)
  if not code or code == "" then
    return nil
  end
  if code == "??" then
    return "NeoTreeFileNameUntracked"
  elseif code == "!!" then
    return "NeoTreeFileNameIgnored"
  end
  local s, u = code:sub(1, 1), code:sub(2, 2)
  if s == "U" or u == "U" or (s == "A" and u == "A") or (s == "D" and u == "D") then
    return "NeoTreeGitConflict"
  elseif s == "R" or u == "R" then
    return "NeoTreeGitRenamed"
  elseif s == "A" or u == "A" then
    return "NeoTreeGitAdded"
  elseif s == "D" or u == "D" then
    return "NeoTreeGitDeleted"
  elseif s == "M" or u == "M" or s == "T" or u == "T" then
    return "NeoTreeGitModified"
  end
  return nil
end

local SEVERITY_HL = {
  [vim.diagnostic.severity.ERROR] = "DiagnosticError",
  [vim.diagnostic.severity.WARN] = "DiagnosticWarn",
  [vim.diagnostic.severity.INFO] = "DiagnosticInfo",
  [vim.diagnostic.severity.HINT] = "DiagnosticHint",
}

-- Diagnostics index.
--
-- neo-tree calls the components once per rendered line, and this renderer used
-- to walk `vim.diagnostic.get(nil)` on every one of those calls, which makes the
-- cost of a redraw the product of visible lines and active diagnostics. The
-- index below collapses that to one pass per change: it is rebuilt lazily on
-- first use and invalidated by `DiagnosticChanged`, so it can never serve a
-- stale answer -- that autocmd fires exactly when the underlying data moves.
-- `BufFilePost` is included because renaming a buffer changes the path a
-- diagnostic maps to without changing the diagnostics themselves.
local diag_index = nil

local function invalidate_diag_index()
  diag_index = nil
end

vim.api.nvim_create_autocmd({ "DiagnosticChanged", "BufFilePost" }, {
  group = vim.api.nvim_create_augroup("DotnetTreeDiagnosticsIndex", { clear = true }),
  callback = invalidate_diag_index,
})

local function build_diag_index()
  local idx = { by_path = {}, by_base = {}, entries = {}, by_dir = {} }
  for _, d in ipairs(vim.diagnostic.get(nil) or {}) do
    if d.bufnr and vim.api.nvim_buf_is_valid(d.bufnr) then
      local bufname = vim.api.nvim_buf_get_name(d.bufnr)
      if bufname ~= "" then
        local path = vim.fs.normalize(bufname)
        local entry = idx.by_path[path]
        if not entry then
          entry = { path = path, errors = 0, warnings = 0, severities = {} }
          idx.by_path[path] = entry
          table.insert(idx.entries, entry)
          local base = path:match("([^/]+)$")
          if base then
            idx.by_base[base] = idx.by_base[base] or {}
            table.insert(idx.by_base[base], entry)
          end
        end
        entry.severities[d.severity] = true
        if d.severity == vim.diagnostic.severity.ERROR then
          entry.errors = entry.errors + 1
        elseif d.severity == vim.diagnostic.severity.WARN then
          entry.warnings = entry.warnings + 1
        end
      end
    end
  end
  return idx
end

local function get_diag_index()
  if not diag_index then
    diag_index = build_diag_index()
  end
  return diag_index
end

-- Errors/warnings under a project directory. Memoised per directory for the
-- lifetime of the index, so a project row costs one scan per diagnostics
-- change, shared by every redraw until the next one.
local function counts_under_dir(idx, dir)
  local cached = idx.by_dir[dir]
  if cached then
    return cached.errors, cached.warnings
  end
  local errors, warnings = 0, 0
  for _, entry in ipairs(idx.entries) do
    if entry.path:sub(1, #dir) == dir then
      errors = errors + entry.errors
      warnings = warnings + entry.warnings
    end
  end
  idx.by_dir[dir] = { errors = errors, warnings = warnings }
  return errors, warnings
end

-- Severities present on a single file. Exact path first; on a miss, fall back
-- to the original suffix-tolerant comparison, but only against entries that
-- share a basename rather than against every diagnostic in the session.
local function severities_for_path(idx, path)
  local target = vim.fs.normalize(path)
  local exact = idx.by_path[target]
  if exact then
    return exact.severities
  end
  local base = target:match("([^/]+)$")
  if not base then
    return nil
  end
  local present = nil
  for _, entry in ipairs(idx.by_base[base] or {}) do
    if entry.path:sub(-#target) == target or target:sub(-#entry.path) == entry.path then
      present = present or {}
      for sev in pairs(entry.severities) do
        present[sev] = true
      end
    end
  end
  return present
end

function M.diagnostics(config, node, state)
  local kind = node.extra and node.extra.kind

  if kind == "project" then
    local proj = node.extra.project
    if not proj or not proj.path then
      return { text = "" }
    end
    local dir = vim.fs.normalize(vim.fn.fnamemodify(proj.path, ":h")) .. "/"
    local errors, warnings = counts_under_dir(get_diag_index(), dir)
    if errors == 0 and warnings == 0 then
      return { text = "" }
    end
    local parts = {}
    if errors > 0 then
      table.insert(parts, { text = "  " .. errors, highlight = "DiagnosticError" })
    end
    if warnings > 0 then
      table.insert(parts, { text = "  " .. warnings, highlight = "DiagnosticWarn" })
    end
    return parts
  end

  if (kind == "file" or kind == "linked_file" or kind == nil) and node.path then
    local present = {}
    for _, path in ipairs({ node.path, unpack(hidden_files(node)) }) do
      for severity in pairs(severities_for_path(get_diag_index(), path) or {}) do
        present[severity] = true
      end
    end
    if not next(present) then
      return { text = "" }
    end
    local SEV_ICON = {
      [vim.diagnostic.severity.ERROR] = "",
      [vim.diagnostic.severity.WARN] = "",
      [vim.diagnostic.severity.INFO] = "",
      [vim.diagnostic.severity.HINT] = "",
    }
    local parts = {}
    for _, sev in ipairs({
      vim.diagnostic.severity.ERROR,
      vim.diagnostic.severity.WARN,
      vim.diagnostic.severity.INFO,
      vim.diagnostic.severity.HINT,
    }) do
      if present[sev] then
        table.insert(parts, { text = " " .. SEV_ICON[sev], highlight = SEVERITY_HL[sev] })
      end
    end
    return parts
  end

  return { text = "" }
end

function M.name(config, node, state)
  local kind = node.extra and node.extra.kind
  local hl = "NeoTreeFileName"
  if kind == "solution" then
    hl = "NeoTreeRootName"
  elseif kind == "project" or kind == "project_reference" then
    hl = "Function"
  elseif
    kind == "sln_folder"
    or kind == "dependencies"
    or kind == "projrefs"
    or kind == "packages"
    or kind == "frameworks"
  then
    hl = "NeoTreeDirectoryName"
  elseif kind == "package" then
    hl = "String"
  elseif kind == "framework" then
    hl = "Constant"
  elseif kind == "folder" or kind == "link_folder" then
    hl = "NeoTreeDirectoryName"
  end

  local git_hl = git_name_hl(node.extra and node.extra.git_status)
  if git_hl then
    hl = git_hl
  end

  -- The git marker still says an excluded file changed; its name says it is
  -- not in the project
  if node.extra and node.extra.excluded then
    hl = EXCLUDED_HL
  elseif node.extra and node.extra.missing then
    return { text = node.name .. "  missing", highlight = "DiagnosticWarn" }
  end

  return { text = node.name, highlight = hl }
end

return M
