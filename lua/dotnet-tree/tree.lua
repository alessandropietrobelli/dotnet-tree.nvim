local sln_parser = require("dotnet-tree.parser.solution")
local csproj_parser = require("dotnet-tree.parser.csproj")
local cpm_parser = require("dotnet-tree.parser.cpm")
local project_files = require("dotnet-tree.project_files")

local M = {}

-- `dirs` collects, as a set, the directories read to build the nodes; `walk` is
-- what the projects share, see project_files.new_walk, and `nesting` what
-- nesting.rules gives.
local function build_project_node(proj, dirs, walk, nesting)
  local children = {}
  local csproj = proj.path and csproj_parser.parse(proj.path) or nil

  if csproj then
    local deps_children = {}

    if #csproj.target_frameworks > 0 then
      local tf_children = {}
      for _, tf in ipairs(csproj.target_frameworks) do
        table.insert(tf_children, {
          id = "dotnet:tf:" .. proj.guid .. ":" .. tf,
          name = tf,
          type = "file",
          extra = { kind = "framework" },
        })
      end
      table.insert(deps_children, {
        id = "dotnet:frameworks:" .. proj.guid,
        name = "Frameworks",
        type = "directory",
        extra = { kind = "frameworks" },
        children = tf_children,
      })
    end

    if #csproj.project_references > 0 then
      local pref_children = {}
      table.sort(csproj.project_references, function(a, b)
        return a.path:lower() < b.path:lower()
      end)
      for _, pref in ipairs(csproj.project_references) do
        local pname = vim.fn.fnamemodify(pref.path, ":t:r")
        table.insert(pref_children, {
          id = "dotnet:pref:" .. proj.guid .. ":" .. pref.path,
          name = pname,
          type = "file",
          path = pref.path,
          extra = { kind = "project_reference" },
        })
      end
      table.insert(deps_children, {
        id = "dotnet:projrefs:" .. proj.guid,
        name = "Projects",
        type = "directory",
        extra = { kind = "projrefs" },
        children = pref_children,
      })
    end

    if #csproj.packages > 0 then
      local pkg_children = {}
      table.sort(csproj.packages, function(a, b)
        return a.name:lower() < b.name:lower()
      end)
      -- The versions of the Directory.Packages.props nearest to this project,
      -- not to the solution: MSBuild looks from the project (#56).
      local cpm_versions = cpm_parser.versions_for(csproj.dir)
      for _, pkg in ipairs(csproj.packages) do
        local version, source = cpm_parser.resolve(pkg, cpm_versions)
        local from_cpm, override = source == "central", source == "override"
        local label
        if version and version ~= "" then
          label = pkg.name .. "  " .. version .. (from_cpm and "  ⓒ" or override and "  override" or "")
        else
          label = pkg.name
        end
        table.insert(pkg_children, {
          id = "dotnet:pkg:" .. proj.guid .. ":" .. pkg.name,
          name = label,
          type = "file",
          extra = {
            kind = "package",
            package = { name = pkg.name, version = version, from_cpm = from_cpm, override = override },
          },
        })
      end
      table.insert(deps_children, {
        id = "dotnet:packages:" .. proj.guid,
        name = "Packages",
        type = "directory",
        extra = { kind = "packages" },
        children = pkg_children,
      })
    end

    if #deps_children > 0 then
      table.insert(children, {
        id = "dotnet:deps:" .. proj.guid,
        name = "Dependencies",
        type = "directory",
        extra = { kind = "dependencies" },
        children = deps_children,
      })
    end

    local file_nodes, read = project_files.build(proj, csproj, walk, nesting)
    vim.list_extend(children, file_nodes)
    for _, dir in ipairs(read) do
      dirs[dir] = true
    end
  end

  return {
    id = "dotnet:proj:" .. proj.guid,
    name = proj.name,
    type = "directory",
    path = proj.path,
    extra = { kind = "project", project = proj },
    children = children,
  }
end

local function make_solution_item_node(item, owner_guid)
  return {
    id = "dotnet:slnitem:" .. owner_guid .. ":" .. item.path,
    name = vim.fn.fnamemodify(item.path, ":t"),
    type = "file",
    path = item.path,
    -- The folder it is listed in, so `n` and `a` on it act on that folder (#66)
    extra = { kind = "file", sln_folder = owner_guid },
  }
end

local function build_folder_node(folder, sln, dirs, walk, nesting)
  local children = {}
  if folder.solution_items then
    for _, item in ipairs(folder.solution_items) do
      table.insert(children, make_solution_item_node(item, folder.guid))
    end
  end
  for _, child_guid in ipairs(folder.children_guids) do
    local child = sln.by_guid[child_guid]
    if child then
      local node
      if child.kind == "folder" then
        node = build_folder_node(child, sln, dirs, walk, nesting)
      else
        node = build_project_node(child, dirs, walk, nesting)
      end
      if node then
        table.insert(children, node)
      end
    end
  end
  local order = { sln_folder = 1, project = 2, file = 3 }
  table.sort(children, function(a, b)
    local ao, bo = order[a.extra.kind] or 9, order[b.extra.kind] or 9
    if ao ~= bo then
      return ao < bo
    end
    return a.name:lower() < b.name:lower()
  end)
  return {
    id = "dotnet:slnfolder:" .. folder.guid,
    name = folder.name,
    type = "directory",
    extra = { kind = "sln_folder", guid = folder.guid },
    children = children,
  }
end

--- The tree of the solution at `sln_path`, or nil and why it could not be read.
---@param sln_path string
---@param opts? { nesting?: table|boolean } the source's `nesting` option
---@return table[]|nil items
---@return string|nil err
---@return table<string, boolean>|nil dirs the directories read, all levels, as a set: those of the
---   projects, and those outside them that a linked pattern covers
function M.build(sln_path, opts)
  local sln, err = sln_parser.parse(sln_path)
  if not sln then
    return nil, err
  end

  local roots, dirs, walk = {}, {}, project_files.new_walk()
  local nesting = require("dotnet-tree.nesting").rules(opts and opts.nesting)
  for _, proj in ipairs(sln.projects) do
    if not proj.parent_guid then
      local node
      if proj.kind == "folder" then
        node = build_folder_node(proj, sln, dirs, walk, nesting)
      else
        node = build_project_node(proj, dirs, walk, nesting)
      end
      if node then
        table.insert(roots, node)
      end
    end
  end

  table.sort(roots, function(a, b)
    local ak, bk = a.extra.kind, b.extra.kind
    if ak ~= bk then
      return ak == "sln_folder"
    end
    return a.name:lower() < b.name:lower()
  end)

  local items = {
    {
      id = "dotnet:sln:" .. sln_path,
      name = sln.name,
      type = "directory",
      -- A directory is no file of the tree's: with a path, every file written
      -- below it would count as listed (refresh.lua)
      path = not sln.virtual and sln_path or nil,
      extra = { kind = "solution", sln = sln },
      children = roots,
    },
  }

  -- Painting the known status runs no git; a failure here is a bug, reported
  -- once rather than taking the tree down with it.
  local git = require("dotnet-tree.git")
  if sln.limit then
    git.warn_once("search-" .. sln.dir, require("dotnet-tree.parser.virtual").limit_message(sln.limit))
  end
  local painted, paint_err = pcall(git.apply_to_tree, items, sln.dir)
  if not painted then
    git.warn_once("git-apply", "painting git status failed: " .. tostring(paint_err))
  end

  return items, nil, dirs
end

return M
