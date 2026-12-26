-- F# projects: files in compile order, the ones the project does not list
-- dimmed (#58). The orders, and which files are compiled, were checked
-- against `dotnet msbuild -getItem:Compile` (SDK 10.0.405).

local csproj_parser = require("dotnet-tree.parser.csproj")
local items_parser = require("dotnet-tree.parser.items")
local project_files = require("dotnet-tree.project_files")
local props = require("dotnet-tree.parser.props")

describe("an F# project", function()
  local dir

  local function touch(...)
    for _, rel in ipairs({ ... }) do
      vim.fn.mkdir(vim.fs.dirname(dir .. "/" .. rel), "p")
      vim.fn.writefile({}, dir .. "/" .. rel)
    end
  end

  local function write(rel, text)
    vim.fn.mkdir(vim.fs.dirname(dir .. "/" .. rel), "p")
    vim.fn.writefile(vim.split(text, "\n"), dir .. "/" .. rel)
  end

  local function group(items)
    return "<ItemGroup>" .. items .. "</ItemGroup>"
  end

  -- Build App/App.fsproj made of `body`
  local function build(body, opts)
    opts = opts or {}
    local rel = "App/App." .. (opts.ext or "fsproj")
    local open = opts.legacy and "<Project>" or ('<Project Sdk="%s">'):format(opts.sdk or "Microsoft.NET.Sdk")
    write(rel, open .. body .. "</Project>")
    csproj_parser.invalidate()
    props.invalidate()
    local path = dir .. "/" .. rel
    local csproj = csproj_parser.parse(path)
    return project_files.build({ guid = "G", path = path }, csproj), csproj
  end

  -- "name", or { "name", ... } for a folder; excluded ones end in `-`. Without
  -- the Directory.Build files a test writes beside the project
  local function outline(nodes)
    nodes = vim.tbl_filter(function(node)
      return not node.name:find("^Directory%.Build")
    end, nodes)
    return vim.tbl_map(function(node)
      local name = node.name .. (node.extra.excluded and "-" or "")
      return node.children and { name, unpack(outline(node.children)) } or name
    end, nodes)
  end

  before_each(function()
    dir = vim.fs.normalize(vim.fn.tempname())
    vim.fn.mkdir(dir, "p")
  end)

  after_each(function()
    vim.fn.delete(dir, "rf")
  end)

  describe("lists its files", function()
    it("in the order it compiles them, then the others as usual", function()
      touch("App/Domain.fs", "App/Program.fs", "App/Api/Routes.fs", "App/Api/Handlers.fs", "App/Api/notes.md")
      touch("App/zeta.fsx", "App/Build.fsx", "App/docs/x.md")
      local compile = '<Compile Include="Domain.fs"/><Compile Include="Api\\Routes.fs;Api/Handlers.fs"/>'
      local items = group(compile .. '<None Include="Build.fsx"/><Compile Include="Program.fs"/>')
      assert.are.same({
        "Domain.fs",
        { "Api", "Routes.fs", "Handlers.fs", "notes.md" },
        "Program.fs",
        { "docs", "x.md" },
        "Build.fsx",
        "zeta.fsx",
      }, outline((build(items))))
    end)

    it("showing once, at its first file, a folder compiled in more than one run", function()
      touch("App/A.fs", "App/B.fs", "App/In/Deep/X.fs", "App/In/Y.fs")
      local items = '<Compile Include="A.fs;In/Deep/X.fs;B.fs;In/Y.fs"/>'
      assert.are.same({ "A.fs", { "In", { "Deep", "X.fs" }, "Y.fs" }, "B.fs" }, outline((build(group(items)))))
    end)

    it("counting an item with a Condition, in a Choose or with a path to evaluate", function()
      touch("App/A.fs", "App/B.fs", "App/C.fs", "App/D.fs", "App/E.fs")
      local items = "<Compile Include=\"D.fs\" Condition=\"'$(X)' == '1'\"/>"
        .. '<Compile Include="C.fs"/><Compile Include="$(MSBuildProjectDirectory)/B.fs"/>'
      local choose = "<Choose><When Condition=\"'$(X)' == '1'\">"
        .. group('<Compile Include="A.fs"/>')
        .. "</When></Choose>"
      assert.are.same({ "D.fs", "C.fs", "B.fs", "A.fs", "E.fs-" }, outline((build(group(items) .. choose))))
    end)

    it("at the first of the items that include a file", function()
      touch("App/A.fs", "App/B.fs", "App/In/X.fs")
      local items = '<Compile Include="In/*.fs"/><Compile Include="B.fs"/><Compile Include="A.fs;In/X.fs;B.fs"/>'
      assert.are.same({ { "In", "X.fs" }, "B.fs", "A.fs" }, outline((build(group(items)))))
    end)

    it("with linked files at their place", function()
      touch("App/A.fs", "App/Z.fs", "Shared/M.fs", "Shared/N.fs")
      local items = '<Compile Include="Z.fs"/><Compile Include="../Shared/N.fs"/>'
        .. '<Compile Include="../Shared/M.fs" Link="Common/M.fs"/><Compile Include="A.fs"/>'
      assert.are.same({ "Z.fs", "N.fs", { "Common", "M.fs" }, "A.fs" }, outline((build(group(items)))))
    end)

    it("sorting what one pattern matches by path, and minding Remove and Exclude", function()
      for _, rel in ipairs({ "sub.fs", "sub-x.fs", "z.fs", "B.fs", "a.fs", "_u.fs", "sub/q.fs", "sub/A.fs" }) do
        touch("App/" .. rel)
      end
      local sub = { "sub", "A.fs", "q.fs" }
      assert.are.same(
        { "a.fs", "B.fs", "sub-x.fs", "sub.fs", sub, "z.fs", "_u.fs" },
        outline((build(group('<Compile Include="**/*.fs"/>'))))
      )
      local again = '<Compile Include="**/*.fs" Exclude="z.fs"/><Compile Remove="a.fs"/><Compile Include="z.fs;a.fs"/>'
      assert.are.same({ "B.fs", "sub-x.fs", "sub.fs", sub, "_u.fs", "z.fs", "a.fs" }, outline((build(group(again)))))
    end)

    it("putting CompileBefore and CompileAfter around Compile", function()
      touch("App/A.fs", "App/B.fs", "App/C.fs")
      local items = '<CompileAfter Include="A.fs"/><Compile Include="B.fs"/><CompileBefore Include="C.fs"/>'
      assert.are.same({ "C.fs", "B.fs", "A.fs" }, outline((build(group(items)))))
    end)

    -- Against `-t:FSharpSourceCodeCompileOrder -getItem:Compile`: without that
    -- target MSBuild gives the items as they are written
    it("minding CompileOrder", function()
      touch("App/A.fs", "App/B.fs", "App/C.fs", "App/D.fs", "App/E.fs", "App/F.fs", "App/G.fs", "App/H.fs")
      local items = '<Compile Include="A.fs" CompileOrder="CompileLast"/><CompileAfter Include="B.fs"/>'
        .. '<Compile Include="C.fs"><CompileOrder>compileafter</CompileOrder></Compile><Compile Include="D.fs"/>'
        .. '<Compile Include="E.fs" CompileOrder="CompileBefore"/><CompileBefore Include="F.fs"/>'
        .. '<Compile Include="G.fs" CompileOrder="CompileFirst"/><CompileFirst Include="H.fs"/>'
      assert.are.same(
        { "G.fs", "F.fs", "E.fs", "D.fs", "C.fs", "B.fs", "A.fs", "H.fs" },
        outline((build(group(items))))
      )
    end)

    it("giving a place to the files at any depth below a ** after a property", function()
      touch("App/A.fs", "App/Gen/G.fs", "App/Gen/Sub/S.fs", "App/Loose.fs")
      local items = '<Compile Include="$(MSBuildThisFileDirectory)Gen\\**\\*.fs"/><Compile Include="A.fs"/>'
      assert.are.same({ { "Gen", "G.fs", { "Sub", "S.fs" } }, "A.fs", "Loose.fs-" }, outline((build(group(items)))))
    end)

    it("while a C# one keeps folders first and names", function()
      touch("App/B.cs", "App/A.cs", "App/In/X.cs")
      local items = group('<Compile Update="B.cs"/><Compile Include="B.cs"/>')
      assert.are.same({ { "In", "X.cs" }, "A.cs", "B.cs" }, outline((build(items, { ext = "csproj" }))))
    end)
  end)

  describe("dims", function()
    before_each(function()
      touch("App/A.fs", "App/Loose.fs", "App/Loose.fsi", "App/run.fsx", "App/readme.md", "App/Old/O.fs")
    end)

    local LISTED = group('<Compile Include="A.fs"/>')
    local DIMMED = { "A.fs", { "Old-", "O.fs-" }, "Loose.fs-", "Loose.fsi-", "readme.md", "run.fsx" }
    local PLAIN = { "A.fs", { "Old", "O.fs" }, "Loose.fs", "Loose.fsi", "readme.md", "run.fsx" }

    it("the sources it does not list, and nothing else", function()
      assert.are.same(DIMMED, outline((build(LISTED))))
      assert.are.same(DIMMED, outline((build(LISTED, { sdk = "Microsoft.NET.Sdk.Web" }))))
    end)

    it("no source that some item has", function()
      local items = '<None Include="Loose.fs"/><Compile Include="Old/*.fs"/><CompileBefore Include="Loose.fsi"/>'
      for _, node in ipairs((build(LISTED .. group(items)))) do
        assert.is_nil(node.extra.excluded, node.name)
      end
    end)

    it("nothing when the project has default None items, which hold .fsi files", function()
      local on = "<PropertyGroup><EnableDefaultNoneItems>true</EnableDefaultNoneItems></PropertyGroup>"
      assert.are.same(PLAIN, outline((build(on .. LISTED))))
    end)

    it("nothing when the project may include sources by itself", function()
      local on = "<PropertyGroup><EnableDefaultCompileItems%s>%s</EnableDefaultCompileItems></PropertyGroup>"
      assert.are.same(PLAIN, outline((build(on:format("", "true") .. LISTED))))
      assert.are.same(PLAIN, outline((build(on:format("", "$(Glob)") .. LISTED))))
      assert.are.same(PLAIN, outline((build(on:format(" Condition=\"'$(X)' == '1'\"", "true") .. LISTED))))
      assert.are.same(DIMMED, outline((build(on:format("", "false") .. LISTED))))
      assert.are.same(PLAIN, outline((build(LISTED, { sdk = "Some.Other.Sdk/1.0" }))))
      assert.are.same(PLAIN, outline((build(LISTED, { sdk = "Microsoft.NET.Sdk;Some.Other.Sdk" }))))
      assert.are.same(PLAIN, outline((build(LISTED, { legacy = true }))))
    end)

    it("nothing when an imported file may include sources", function()
      local adding = "<Project>" .. group('<Compile Include="Loose.fs"/>') .. "</Project>"
      for _, rel in ipairs({ "Directory.Build.props", "App/Directory.Build.targets" }) do
        write(rel, adding)
        assert.are.same(PLAIN, outline((build(LISTED))), rel)
        vim.fn.delete(dir .. "/" .. rel)
      end
      write("Directory.Build.props", "<Project>" .. group('<PackageReference Include="FSharp.Core"/>') .. "</Project>")
      assert.are.same(DIMMED, outline((build(LISTED))))
      write("eng/more.props", adding)
      write("eng/none.props", "<Project/>")
      for import, expected in pairs({
        ['Project="../eng/more.props"'] = PLAIN,
        ['Project="$(MSBuildThisFileDirectory)..\\eng\\more.props"'] = PLAIN,
        ['Project="$(Somewhere)/x.props"'] = PLAIN,
        ['Project="../eng/*.props"'] = PLAIN,
        ['Project="Sdk.props" Sdk="Other"'] = PLAIN,
        ['Project="../eng/none.props"'] = DIMMED,
        ['Project="../eng/gone.props"'] = DIMMED,
      }) do
        assert.are.same(expected, outline((build("<Import " .. import .. "/>" .. LISTED))), import)
      end
      -- Through a chain, and one that comes back on itself
      local above = "$([MSBuild]::GetPathOfFileAbove('Directory.Build.props', '$(MSBuildThisFileDirectory)../'))"
      write("App/Directory.Build.props", ('<Project><Import Project="%s"/></Project>'):format(above))
      assert.are.same(DIMMED, outline((build(LISTED))))
      write("Directory.Build.props", '<Project><Import Project="App/Directory.Build.props"/></Project>')
      assert.are.same(DIMMED, outline((build(LISTED))))
      write("Directory.Build.props", '<Project><Import Project="eng/more.props"/></Project>')
      assert.are.same(PLAIN, outline((build(LISTED))))
    end)
  end)

  it("answers for thousands of files without comparing each with each", function()
    local includes = {}
    for i = 1, 3000 do
      includes[i] = ('<Compile Include="F%d.fs"/>'):format(i)
    end
    local _, csproj = build(group(table.concat(includes)))
    local place_of = items_parser.compile_order(csproj.items)
    local started = vim.uv.hrtime()
    local last = 0
    for i = 1, 3000 do
      local at = place_of(("%s/App/F%d.fs"):format(dir, i))
      assert.is_true(at > last)
      last = at
    end
    assert.is_true((vim.uv.hrtime() - started) / 1e6 < 1000)
  end)
end)

describe("`n` in an F# project", function()
  local dir, stubs, commands, messages, offered

  local function stub(tbl, key, value)
    table.insert(stubs, { tbl, key, tbl[key] })
    tbl[key] = value
  end

  before_each(function()
    dir = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) .. "/fs" .. vim.uv.hrtime()
    vim.fn.mkdir(dir .. "/type", "p")
    stubs, messages = {}, {}
    package.loaded["neo-tree.sources.common.commands"] = {}
    package.loaded["dotnet-tree.commands"] = nil
    commands = require("dotnet-tree.commands")
    stub(vim, "notify", function(message)
      table.insert(messages, message)
    end)
    vim.fn.writefile({ '<Project Sdk="Microsoft.NET.Sdk" />' }, dir .. "/App.fsproj")
  end)

  after_each(function()
    for i = #stubs, 1, -1 do
      stubs[i][1][stubs[i][2]] = stubs[i][3]
    end
    package.loaded["neo-tree.sources.common.commands"] = nil
    package.loaded["dotnet-tree.commands"] = nil
    vim.cmd("silent! %bwipeout!")
    vim.fn.delete(dir, "rf")
  end)

  -- Press `n` on `folder`, pick `kind` and type `name`; the lines created
  local function create(folder, kind, name)
    stub(vim.ui, "select", function(choices, _, cb)
      offered = choices
      cb(kind)
    end)
    stub(vim.ui, "input", function(_, cb)
      cb(name)
    end)
    local project = { extra = { kind = "project", project = { path = dir .. "/App.fsproj" } } }
    local node = { path = dir .. folder, extra = { kind = "folder" } }
    node.get_parent_id = function()
      return "project"
    end
    commands.new_file({
      tree = {
        get_node = function(_, id)
          return id and project or node
        end,
      },
    })
    return vim.fn.readfile(vim.api.nvim_buf_get_name(0))
  end

  it("creates a module or a type, and says to list the file", function()
    assert.are.same({ "module App.``type``.Domain" }, create("/type", "module", "Domain.fs"))
    assert.are.same({ "module", "class", "interface" }, offered)
    assert.are.equal(dir .. "/type/Domain.fs", vim.api.nvim_buf_get_name(0))
    assert.are.same({ "[dotnet-tree] Domain.fs is compiled once App.fsproj lists it: `,e` opens it" }, messages)
    assert.are.same({ "namespace App", "", "type Thing() =", "    class", "    end" }, create("", "class", "Thing"))
    assert.are.same(
      { "namespace App", "", "type IThing =", "    interface", "    end" },
      create("", "interface", "Thing")
    )
  end)
end)
