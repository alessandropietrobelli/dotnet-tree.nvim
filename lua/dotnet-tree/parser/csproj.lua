local items = require("dotnet-tree.parser.items")
local props = require("dotnet-tree.parser.props")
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

-- See props.property: the last unconditional assignment, as written
local read_property = props.property

-- MSBuild booleans are the strings "true" and "false", compared without regard
-- to case. Anything else -- an unevaluated property, a typo -- is not a
-- boolean, and is treated as "the project did not say".
local function msbuild_bool(value)
  if value == nil then
    return nil
  end
  local lowered = value:lower()
  if lowered == "true" then
    return true
  elseif lowered == "false" then
    return false
  end
  return nil
end

-- The package that makes a project a test project as far as MSBuild is
-- concerned: it is what brings in the test targets, and every template that
-- produces a test project references it. NuGet ids are case-insensitive.
local TEST_SDK = "microsoft.net.test.sdk"

local function references_test_sdk(packages)
  for _, package in ipairs(packages) do
    if package.name:lower() == TEST_SDK then
      return true
    end
  end
  return false
end

-- MSBuild has no single default for `OutputType`: the SDK the project imports
-- decides it. A project that declares nothing is a library under
-- `Microsoft.NET.Sdk`, and an application under the Web and Worker SDKs, which
-- is why an ASP.NET Core project has no `<OutputType>` in it and still builds
-- something you can run.
--
-- Measured with `dotnet msbuild -getProperty:OutputType` on the templates, SDK
-- 10.0.302: webapi and mvc (`.Web`) -> Exe, worker (`.Worker`) -> Exe,
-- blazorwasm (`.BlazorWebAssembly`) -> exe, razorclasslib (`.Razor`) ->
-- Library, classlib (`Microsoft.NET.Sdk`) -> Library.
-- These are every `<OutputType>` assignment in the SDKs on disk (SDK 10.0.302),
-- not a guess from the SDK names: Microsoft.NET.Sdk itself sets Library when
-- nothing else did, and only four SDKs set anything at all.
local SDK_OUTPUT_TYPE = {
  ["microsoft.net.sdk.web"] = "Exe",
  ["microsoft.net.sdk.worker"] = "Exe",
  ["microsoft.net.sdk.blazorwebassembly"] = "Exe",
  -- Not runnable, and not a library either. Naming it keeps the refusal
  -- message from telling a .dcproj it is a Library, which it is not.
  ["microsoft.docker.sdk"] = "DockerCompose",
}

--- What `OutputType` means for a project that does not declare one.
---
--- Kept here rather than in the caller because it is a fact about MSBuild, the
--- same as the rest of this file; what to *do* with it is still the caller's.
---@param sdk string|nil the project's Sdk attribute, as written
---@return string output_type "Exe" or "Library"
function M.default_output_type(sdk)
  if sdk then
    -- An Sdk attribute may name several SDKs, separated by semicolons, and
    -- each may carry a version after a slash.
    for name in sdk:gmatch("[^;]+") do
      local bare = name:gsub("/.*$", ""):gsub("^%s+", ""):gsub("%s+$", "")
      local declared = SDK_OUTPUT_TYPE[bare:lower()]
      if declared then
        return declared
      end
    end
  end
  return "Library"
end

-- The SDK the project imports, as written: the `Sdk` attribute on `<Project>`,
-- or the `<Sdk Name="..."/>` element form. Legacy non-SDK projects have
-- neither and read nil.
local function read_sdk(root)
  local project = xml.find_all(root, "Project")[1]
  local attr = project and xml.attr_ci(project.attrs, "Sdk")
  if attr then
    return attr
  end
  for _, node in ipairs(xml.find_all(root, "Sdk")) do
    local name = xml.attr_ci(node.attrs, "Name")
    if name then
      return name
    end
  end
  return nil
end

function M.parse(csproj_path)
  csproj_path = vim.fs.normalize(csproj_path)
  local stamp = snapshot.stamp(csproj_path)
  if not stamp then
    return nil
  end
  local dir = vim.fn.fnamemodify(csproj_path, ":h")

  -- A project that declares no framework of its own inherits it from the
  -- Directory.Build.props above it, so the cached parse is only good while
  -- every props file that was read is unchanged too -- and while they are
  -- still the same files: a props file added in a closer directory takes over,
  -- and one that chains upward (#30) makes the file above it load-bearing as
  -- well. `props_stamp` covers the whole chain, which one path and one stamp
  -- could not.
  local inherited, frameworks_stamp = props.inherited_frameworks(dir)
  -- RootNamespace can come from further up the chain than the frameworks do,
  -- so the files it was read from count for the cache as well
  local inherited_namespace, namespace_stamp = props.inherited_root_namespace(dir)
  local props_stamp = (frameworks_stamp or "") .. "#" .. namespace_stamp

  local cached = cache[csproj_path]
  if cached and cached.stamp == stamp and cached.props_stamp == props_stamp then
    return cached.data
  end

  local f = io.open(csproj_path, "r")
  if not f then
    return nil
  end
  local content = f:read("*a")
  f:close()

  -- Drop comments before scanning, the way parser/slnx.lua already does.
  -- Without this a commented-out entry is reported as a real dependency, which
  -- is worse than missing one: the tree shows something that is not there.
  content = content:gsub("<!%-%-.-%-%->", "")

  local result = {
    path = csproj_path,
    dir = dir,
    target_frameworks = {},
    packages = {},
    project_references = {},
    sdk_style = content:match("<Project%s+[^>]*Sdk=") ~= nil,
  }

  local root = xml.parse(content)

  -- What the project file itself says wins: MSBuild imports
  -- Directory.Build.props above the project body, so a framework written here
  -- overrides an inherited one. Nothing written here and nothing inherited
  -- leaves the list empty -- unknown -- which is also what a `$(Property)`
  -- reference gives, because expanding it is MSBuild's job.
  result.target_frameworks = props.frameworks(root)
  if #result.target_frameworks == 0 and inherited then
    result.target_frameworks = inherited
  end

  -- What an action needs before it can point at a project's build output:
  -- whether the project produces something runnable, and what the file is
  -- called. Both stay nil when the project does not say, and the defaults are
  -- the caller's -- MSBuild's own are "Library" and the project file's
  -- basename, and the caller is the one that knows which it is looking at.
  result.output_type = read_property(root, "OutputType")
  result.assembly_name = read_property(root, "AssemblyName")
  -- The root namespace `n` builds a new file's namespace from: the project's
  -- own `<RootNamespace>`, else the one the Directory.Build.props chain sets,
  -- as written (dotnet-tree.namespace expands what it can)
  result.root_namespace = read_property(root, "RootNamespace") or inherited_namespace

  -- The SDK is what makes `output_type == nil` readable: nil means "the project
  -- did not say", and only the SDK says what that amounts to.
  result.sdk = read_sdk(root)

  -- The files the project names, in document order: see parser/items.lua
  result.items = items.read(root, csproj_path, result.sdk)

  -- A PackageReference declares its version either as a `Version` attribute or
  -- as a `<Version>` child element; MSBuild accepts both and repositories
  -- contain both. Reading the element tree covers the two forms in one pass.
  -- The two text patterns that used to do this could not: the single-line one
  -- matched the opening tag of the child-element form and recorded an empty
  -- version, which then hid that package from the loop written to read it.
  local seen_pkg = {}
  for _, node in ipairs(xml.find_all(root, "PackageReference")) do
    local include = xml.attr_ci(node.attrs, "Include")
    if include and not seen_pkg[include] then
      seen_pkg[include] = true
      local version = xml.attr_ci(node.attrs, "Version") or xml.child_text(node, "Version") or ""
      -- Under central package management a project pins its own version with
      -- VersionOverride, in either form; it beats the central one (#56).
      local override = xml.attr_ci(node.attrs, "VersionOverride") or xml.child_text(node, "VersionOverride")
      table.insert(result.packages, { name = include, version = version, override = override })
    end
  end

  -- Read from the same element tree. The pattern this replaces captured the
  -- attribute blob with a non-greedy `.-`, which two earlier fixes had to
  -- widen: `[^/>]` dropped every reference written with forward slashes, and
  -- `.-` still stopped at a literal '>' inside a quoted value.
  for _, node in ipairs(xml.find_all(root, "ProjectReference")) do
    local include = xml.attr_ci(node.attrs, "Include")
    if include then
      local norm = include:gsub("\\", "/")
      local abs = vim.fs.normalize(result.dir .. "/" .. norm)
      table.insert(result.project_references, { include = include, path = abs })
    end
  end

  -- Whether this is a test project, as far as *this file* says. OutputType
  -- does not answer it: an xunit v3 test project declares `Exe`, because v3
  -- runs each test assembly as its own process -- all 16 test projects in a
  -- jellyfin checkout do. An explicit property wins over the package reference,
  -- the way it does in MSBuild, so a project that opts out with
  -- `<IsTestProject>false</IsTestProject>` is believed.
  local declared_test = msbuild_bool(read_property(root, "IsTestProject"))
  if declared_test ~= nil then
    result.is_test_project = declared_test
  else
    result.is_test_project = references_test_sdk(result.packages)
  end

  cache[csproj_path] = { stamp = stamp, props_stamp = props_stamp, data = result }
  return result
end

return M
