-- The files a project links from elsewhere and those it leaves out (#54).
--
-- fixtures/items/msbuild.json is what `dotnet msbuild -getItem` (SDK 10.0.405)
-- answers for the three projects beside it: the files of its own directory in
-- some item, and the link path of the others. The rest of the expectations
-- were checked the same way, on throwaway projects.

local csproj_parser = require("dotnet-tree.parser.csproj")
local items_parser = require("dotnet-tree.parser.items")
local project_files = require("dotnet-tree.project_files")

local FIXTURES = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fixtures/items"

-- Every node below `nodes`, depth first
local function flatten(nodes, into)
  into = into or {}
  for _, node in ipairs(nodes) do
    table.insert(into, node)
    flatten(node.children or {}, into)
  end
  return into
end

describe("file items", function()
  local dir

  local function touch(rel)
    local path = dir .. "/" .. rel
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    vim.fn.writefile({}, path)
  end

  -- Build the project App/App.csproj made of `body`
  local function build(body, opts)
    opts = opts or {}
    local path = dir .. "/App/App." .. (opts.ext or "csproj")
    vim.fn.mkdir(dir .. "/App", "p")
    local open = opts.legacy and "<Project>" or ('<Project Sdk="%s">'):format(opts.sdk or "Microsoft.NET.Sdk")
    vim.fn.writefile(vim.split(open .. body .. "</Project>", "\n"), path)
    csproj_parser.invalidate(path)
    local csproj = csproj_parser.parse(path)
    local nodes, dirs = project_files.build({ guid = "G", path = path }, csproj)
    return nodes, dirs, csproj
  end

  local function excluded(nodes)
    local names = {}
    for _, node in ipairs(flatten(nodes)) do
      if node.extra.excluded then
        table.insert(names, (node.path:sub(#dir + #"/App/" + 1)))
      end
    end
    table.sort(names)
    return names
  end

  -- "link path <- file", both relative
  local function links(nodes, root)
    local found = {}
    local function visit(list, prefix)
      for _, node in ipairs(list) do
        if node.extra.kind == "linked_file" then
          table.insert(found, prefix .. node.name .. " <- " .. node.path:sub(#(root or dir) + 2))
        end
        visit(node.children or {}, prefix .. node.name .. "/")
      end
    end
    visit(nodes, "")
    table.sort(found)
    return found
  end

  local function group(items)
    return "<ItemGroup>" .. items .. "</ItemGroup>"
  end

  before_each(function()
    dir = vim.fs.normalize(vim.fn.tempname())
    vim.fn.mkdir(dir, "p")
  end)

  after_each(function()
    vim.fn.delete(dir, "rf")
  end)

  describe("on the fixtures, against MSBuild's own answer", function()
    local recorded = vim.json.decode(table.concat(vim.fn.readfile(FIXTURES .. "/msbuild.json"), "\n"))

    local function build_fixture(name)
      local path = ("%s/%s/%s.csproj"):format(FIXTURES, name, name)
      return project_files.build({ guid = "G", path = path }, csproj_parser.parse(path))
    end

    for name, expected in pairs(recorded) do
      it("links in " .. name, function()
        assert.are.same(expected.links, links(build_fixture(name), FIXTURES))
      end)
    end

    for _, name in ipairs({ "App", "Web" }) do
      it("dims in " .. name .. " exactly the files no item has", function()
        local shown = {}
        for _, node in ipairs(flatten((build_fixture(name)))) do
          if node.extra.kind == "file" and not node.extra.excluded then
            table.insert(shown, (node.path:sub(#FIXTURES + #name + 3)))
          end
        end
        table.sort(shown)
        assert.are.same(recorded[name].files, shown)
      end)
    end

    it("dims in an old project only what it lists and then removes", function()
      local dimmed = {}
      for _, node in ipairs(flatten((build_fixture("Legacy")))) do
        if node.extra.excluded then
          table.insert(dimmed, node.name)
        end
      end
      -- Not Unlisted.cs: it was in no item to begin with, like most files there
      assert.are.same({ "Old", "O.cs" }, dimmed)
    end)
  end)

  describe("left out", function()
    before_each(function()
      for _, rel in ipairs({ "A.cs", "data.json", "Old/O.cs", "Old/In/I.cs", "Older/P.cs", "Old/notes.txt" }) do
        touch("App/" .. rel)
      end
    end)

    it("matches as MSBuild does, not as vim.glob does", function()
      touch("App/[x]/X.cs")
      touch("App/noext")
      local OLD = { "Old/In", "Old/In/I.cs", "Old/O.cs" }
      for pattern, expected in pairs({
        ["Old\\**"] = OLD,
        ["OLD/**/*.CS"] = OLD,
        [".\\Old\\..\\Old\\**"] = OLD,
        ["..\\App\\Old\\**"] = OLD,
        ["Old**"] = {},
        ["**.cs"] = {},
        ["Old"] = {},
        ["Old\\"] = {},
        ["*\\*.cs"] = { "Old/O.cs", "Older", "Older/P.cs", "[x]", "[x]/X.cs" },
        ["**\\In\\*"] = { "Old/In", "Old/In/I.cs" },
        ["?.cs"] = { "A.cs" },
        ["A?.cs"] = {},
        ["a.CS"] = { "A.cs" },
        ["{A,B}.cs"] = {},
        ["[x]\\*.cs"] = { "[x]", "[x]/X.cs" },
        ["%41.cs ; Older\\P.cs"] = { "A.cs", "Older", "Older/P.cs" },
      }) do
        assert.are.same(expected, excluded((build(group(('<Compile Remove="%s"/>'):format(pattern))))), pattern)
      end
      assert.are.same(
        { "Old/notes.txt", "data.json", "noext" },
        excluded((build(group('<None Remove="**\\*.*"/>')))),
        "*.* is any name"
      )
    end)

    it("dims a folder only when everything in it is left out", function()
      assert.are.same(
        { "Old", "Old/In", "Old/In/I.cs", "Old/O.cs", "Old/notes.txt" },
        excluded((build(group('<Compile Remove="Old\\**"/><None Remove="Old\\**"/>'))))
      )
    end)

    it("does not dim a folder of excluded files that a link is shown in", function()
      touch("Shared/V.cs")
      local items = '<Compile Remove="Older\\**"/><Compile Include="..\\Shared\\V.cs" Link="Older\\V.cs"/>'
      local dimmed = {}
      for _, node in ipairs(flatten((build(group(items))))) do
        if node.extra.excluded then
          table.insert(dimmed, node.name)
        end
      end
      assert.are.same({ "P.cs" }, dimmed)
    end)

    it("applies the items in order", function()
      local remove, include = '<None Remove="data.json"/>', '<EmbeddedResource Include="data.json"/>'
      assert.are.same({ "data.json" }, excluded((build(group(remove)))))
      assert.are.same({}, excluded((build(group(remove .. include)))))
      assert.are.same({}, excluded((build(group(include .. remove)))), "the Remove is of another item")
      assert.are.same({ "A.cs" }, excluded((build(group('<Compile Include="A.cs"/><Compile Remove="A.cs"/>')))))
      assert.are.same({}, excluded((build(group('<Compile Remove="A.cs"/><Compile Include="A.cs"/>')))))
      assert.are.same({}, excluded((build(group('<None Remove="data.json"/><MyTool Include="*.json"/>')))))
    end)

    it("ignores a Remove from an item the file is not in", function()
      assert.are.same({}, excluded((build(group('<None Remove="A.cs"/><Compile Remove="data.json"/>')))))
      local sdk = { sdk = "Microsoft.NET.Sdk.Web" }
      assert.are.same({}, excluded((build(group('<None Remove="data.json"/>'), sdk))))
      assert.are.same({ "data.json" }, excluded((build(group('<Content Remove="data.json"/>'), sdk))))
    end)

    it("does not dim what an SDK it does not know could have elsewhere", function()
      local items = group('<None Remove="data.json"/><Compile Remove="A.cs"/>')
      assert.are.same({ "A.cs" }, excluded((build(items, { sdk = "Godot.NET.Sdk/4.3.0" }))))
      local maui = "<PropertyGroup><UseMaui>true</UseMaui></PropertyGroup>"
      assert.are.same({ "A.cs" }, excluded((build(maui .. items))))
    end)

    -- Each of these could put A.cs back, or might not take it out
    it("does not dim when what cannot be evaluated could matter", function()
      local remove = '<Compile Remove="A.cs"/>'
      for _, body in ipairs({
        group(remove .. '<Compile Include="$(Extra)"/>'),
        group(remove .. '<Compile Include="$(Extra)\\*.cs"/>'),
        group(remove .. '<Compile Include="@(Generated)"/>'),
        group(remove .. "<Compile Include=\"$([System.IO.Path]::Combine('a;b', 'c'))\"/>"),
        group(remove .. "<Compile Include=\"A.cs\" Condition=\"'$(X)' == '1'\"/>"),
        group(remove .. '<Compile Include="*.cs" Exclude="$(Skip)"/>'),
        group(remove) .. "<ItemGroup Condition=\"'$(X)' == '1'\"><Compile Include=\"A.cs\"/></ItemGroup>",
        group(remove)
          .. "<Choose><When Condition=\"'$(X)' == '1'\">"
          .. group('<Compile Include="*.cs"/>')
          .. "</When></Choose>",
        '<Target Name="Gen">' .. group('<Compile Include="*.cs"/>') .. "</Target>" .. group(remove),
        group("<Compile Remove=\"A.cs\" Condition=\"'$(X)' == '1'\"/>"),
        "<ItemGroup Condition=\"'$(X)' == '1'\">" .. remove .. "</ItemGroup>",
        "<Choose><Otherwise>" .. group(remove) .. "</Otherwise></Choose>",
        '<Target Name="T">' .. group(remove) .. "</Target>",
        group('<Compile Remove="$(Skip)"/>'),
      }) do
        assert.are.same({}, excluded((build(body))), body)
      end
      assert.are.same({ "A.cs" }, excluded((build(group(remove .. '<Compile Include="$(Extra)\\Other.cs"/>')))))
    end)

    it("takes the ** after a property for any depth, none included", function()
      local remove = '<Compile Remove="Old\\**;Older\\**"/>'
      local OLDER = { "Older", "Older/P.cs" }
      for _, include in ipairs({ "\\Old\\**\\*.cs", "Old/**/*.cs", "\\Old\\**" }) do
        local item = '<Compile Include="$(MSBuildProjectDirectory)' .. include .. '"/>'
        assert.are.same(OLDER, excluded((build(group(remove .. item)))), include)
      end
      local named = '<Compile Include="$(MSBuildProjectDirectory)\\**\\In\\**\\I.cs"/>'
      assert.are.same({ "Old/O.cs", "Older", "Older/P.cs" }, excluded((build(group(remove .. named)))))
    end)

    it("answers for thousands of files without comparing each with each", function()
      local items = {}
      for i = 1, 3000 do
        items[i] = ('<Compile Include="F%d.cs"/>'):format(i)
      end
      -- A pattern in between: order counts among plain paths and patterns
      table.insert(items, 1, '<Compile Include="f1.cs"/>')
      table.insert(items, '<Compile Remove="F?.cs"/><Compile Include="F2.cs"/><Compile Remove="F3000.cs"/>')
      local _, _, csproj = build(group(table.concat(items)), { legacy = true })
      local started, left_out = vim.uv.hrtime(), {}
      for i = 1, 3000 do
        if items_parser.is_excluded(csproj.items, csproj.dir, ("%s/F%d.cs"):format(csproj.dir, i)) then
          table.insert(left_out, i)
        end
      end
      assert.are.same({ 1, 3, 4, 5, 6, 7, 8, 9, 3000 }, left_out)
      assert.is_true((vim.uv.hrtime() - started) / 1e6 < 200)
    end)

    it("reads DefaultItemExcludes as far as it is written out", function()
      local function property(...)
        local lines = {}
        for _, value in ipairs({ ... }) do
          table.insert(lines, ("<DefaultItemExcludes>%s</DefaultItemExcludes>"):format(value))
        end
        return "<PropertyGroup>" .. table.concat(lines) .. "</PropertyGroup>"
      end
      local OLDER = { "Older", "Older/P.cs" }
      assert.are.same(OLDER, excluded((build(property("$(DefaultItemExcludes);Older\\**;$(More)")))))
      assert.are.same(OLDER, excluded((build(property("A.cs", "Older\\**")))), "the last one replaces it")
      assert.are.same(
        { "A.cs", "Older", "Older/P.cs" },
        excluded((build(property("A.cs", "$(DefaultItemExcludes);Older\\**"))))
      )
      assert.are.same({}, excluded((build(property("Older\\**") .. group('<Compile Include="Older\\P.cs"/>')))))
      assert.are.same({}, excluded((build(property(".\\Older\\**")))), "compared as written")
      assert.are.same(
        {},
        excluded(
          (
            build(
              "<PropertyGroup Condition=\"'$(X)' == '1'\"><DefaultItemExcludes>A.cs</DefaultItemExcludes></PropertyGroup>"
            )
          )
        )
      )
      assert.are.same({}, excluded((build(property("Older\\**"), { legacy = true }))))
    end)

    it("dims nothing without default items, but what the project includes and then holds out", function()
      local off = "<PropertyGroup><EnableDefaultItems>false</EnableDefaultItems></PropertyGroup>"
      local remove = group('<Compile Remove="A.cs"/>')
      assert.are.same({}, excluded((build(off .. remove))))
      assert.are.same({}, excluded((build(remove, { legacy = true }))))
      local held = group('<Compile Include="**\\*.cs" Exclude="Old\\**"/><Compile Remove="A.cs"/>')
      assert.are.same({ "A.cs", "Old/In", "Old/In/I.cs", "Old/O.cs" }, excluded((build(held, { legacy = true }))))
      local fs = group('<Compile Remove="A.cs"/><None Remove="data.json"/>')
      assert.are.same({}, excluded((build(fs, { ext = "fsproj" }))), "F# lists its files")
    end)
  end)

  describe("linked", function()
    before_each(function()
      for _, rel in ipairs({ "App/Properties/Own.cs", "Shared/V.cs", "Shared/Sub/A.cs", "Shared/Sub/Deep/B.cs" }) do
        touch(rel)
      end
    end)

    it("puts them at their Link, else where the SDK does", function()
      for items, expected in pairs({
        ['<Compile Include="..\\Shared\\V.cs"/>'] = { "V.cs <- Shared/V.cs" },
        ['<Compile Include="../Shared/V.cs" Link=""/>'] = { "V.cs <- Shared/V.cs" },
        ['<Compile Include="..\\Shared\\V.cs" Link="Properties\\W.cs"/>'] = { "Properties/W.cs <- Shared/V.cs" },
        ['<Compile Include="..\\Shared\\V.cs"><Link>In\\W.cs</Link></Compile>'] = { "In/W.cs <- Shared/V.cs" },
        ['<Compile Include="..\\Shared\\V.cs" LinkBase="In\\To"/>'] = { "In/To/V.cs <- Shared/V.cs" },
        ['<None Include="..\\Shared\\Sub\\**\\*.cs"/>'] = {
          "A.cs <- Shared/Sub/A.cs",
          "Deep/B.cs <- Shared/Sub/Deep/B.cs",
        },
        ['<None Include="..\\Shared\\*\\*.cs"/>'] = { "Sub/A.cs <- Shared/Sub/A.cs" },
        ['<None Include="..\\Sh*\\S?b\\**\\B.cs"/>'] = { "Shared/Sub/Deep/B.cs <- Shared/Sub/Deep/B.cs" },
        ['<None Include="..\\Shared\\**\\B.cs" Link="L\\%(recursivedir)%(Filename)x%(Extension)"/>'] = {
          "L/Sub/Deep/Bx.cs <- Shared/Sub/Deep/B.cs",
        },
        ['<Compile Include="..\\Shared\\V.cs" Link="..\\Up\\%(Filename)%2ecs"/>'] = { "Up/V.cs <- Shared/V.cs" },
        ['<Compile Include="..\\Shared\\V.cs;..\\Shared\\Sub\\A.cs" />'] = {
          "A.cs <- Shared/Sub/A.cs",
          "V.cs <- Shared/V.cs",
        },
        ['<Compile Include="..\\Shared\\V.cs"/><None Include="..\\Shared\\V.cs"/><None Include="..\\Shared\\V.cs" Link="W.cs"/>'] = {
          "V.cs <- Shared/V.cs",
          "W.cs <- Shared/V.cs",
        },
      }) do
        assert.are.same(expected, links((build(group(items)))), items)
      end
    end)

    it("applies Exclude, Remove and Update as MSBuild does", function()
      local all = '<Compile Include="..\\Shared\\**\\*.cs"%s/>'
      for items, expected in pairs({
        [all:format(' Exclude="**\\A.cs;..\\shared\\v.cs"')] = { "Sub/Deep/B.cs <- Shared/Sub/Deep/B.cs" },
        [all:format("") .. '<Compile Remove="..\\Shared\\Sub\\**"/>'] = { "V.cs <- Shared/V.cs" },
        [all:format("") .. '<Compile Remove="**"/>'] = {},
        ['<Compile Include="..\\Shared\\V.cs"/><Analyzer Include="..\\Shared\\Sub\\A.cs"/>'] = {
          "V.cs <- Shared/V.cs",
        },
        ['<Compile Include="..\\Shared\\V.cs"/><Compile Remove="**\\*.cs"/>'] = { "V.cs <- Shared/V.cs" },
        ['<Compile Include="..\\Shared\\V.cs"/><None Remove="..\\Shared\\V.cs"/>'] = { "V.cs <- Shared/V.cs" },
        ['<Compile Include="..\\Shared\\V.cs"/><Compile Update="..\\Shared\\V.cs" Link="U\\V.cs"/>'] = {
          "U/V.cs <- Shared/V.cs",
        },
      }) do
        assert.are.same(expected, links((build(group(items)))), items)
      end
    end)

    it("leaves alone what needs evaluating, what is no file of the project and what says Visible=false", function()
      for _, items in ipairs({
        '<Compile Include="$(Shared)\\V.cs"/>',
        '<Compile Include="..\\Shared\\V.cs" Link="$(Where)\\V.cs"/>',
        '<Compile Include="..\\Shared\\V.cs" Link="%(Directory)V.cs"/>',
        '<Compile Include="..\\Shared\\V.cs" LinkBase="$(Where)"/>',
        "<Compile Include=\"..\\Shared\\V.cs\" Condition=\"'$(X)' == '1'\"/>",
        "<Compile Include=\"..\\Shared\\V.cs\"><Link Condition=\"'$(X)' == '1'\">W.cs</Link></Compile>",
        '<Compile Include="..\\Shared\\*.cs" Exclude="$(Skip)"/>',
        '<None Include="..\\Shared\\V.cs" Visible="false"/>',
        '<ProjectReference Include="..\\Shared\\V.cs"/>',
        '<Analyzer Include="..\\Shared\\V.cs"/>',
        '<Compile Include="..\\App\\Properties\\Own.cs" Link="Z.cs"/>',
        '<Compile Include="..\\Shared\\Sub"/>',
      }) do
        assert.are.same({}, links((build(group(items)))), items)
      end
      assert.are.same(
        {},
        links((build('<Target Name="T">' .. group('<Compile Include="..\\Shared\\V.cs"/>') .. "</Target>")))
      )
    end)

    it("makes nodes of their own kind, in the real folder when there is one", function()
      local nodes = build(
        group(
          '<Compile Include="..\\Shared\\V.cs" Link="properties\\V.cs"/><Compile Include="..\\Shared\\V.cs" Link="Only\\Here\\V.cs"/>'
        )
      )
      assert.are.same({
        {
          id = "dotnet:proj:G:linkdir:Only",
          name = "Only",
          type = "directory",
          extra = { kind = "link_folder" },
          children = {
            {
              id = "dotnet:proj:G:linkdir:Only/Here",
              name = "Here",
              type = "directory",
              extra = { kind = "link_folder" },
              children = {
                {
                  id = "dotnet:proj:G:link:Only/Here/V.cs:" .. dir .. "/Shared/V.cs",
                  name = "V.cs",
                  type = "file",
                  path = dir .. "/Shared/V.cs",
                  extra = { kind = "linked_file" },
                },
              },
            },
          },
        },
        {
          id = "dotnet:proj:G:dir:" .. dir .. "/App/Properties",
          name = "Properties",
          type = "directory",
          path = dir .. "/App/Properties",
          extra = { kind = "folder" },
          children = {
            {
              id = "dotnet:proj:G:file:" .. dir .. "/App/Properties/Own.cs",
              name = "Own.cs",
              type = "file",
              path = dir .. "/App/Properties/Own.cs",
              extra = { kind = "file" },
            },
            {
              id = "dotnet:proj:G:link:properties/V.cs:" .. dir .. "/Shared/V.cs",
              name = "V.cs",
              type = "file",
              path = dir .. "/Shared/V.cs",
              extra = { kind = "linked_file" },
            },
          },
        },
      }, nodes)
    end)

    it("gives every node its own id when links meet at one place", function()
      local nodes = build(group('<Compile Include="..\\Shared\\V.cs;..\\Shared\\Sub\\A.cs" Link="Same.cs"/>'))
      local ids = {}
      for _, node in ipairs(flatten(nodes)) do
        assert.is_nil(ids[node.id], node.id)
        ids[node.id] = true
      end
      assert.are.equal(2, #links(nodes))
    end)

    it("shows one that is not on disk, marked missing", function()
      local nodes = build(group('<Compile Include="..\\Shared\\Gone.cs"/><Compile Include="..\\Nowhere\\*.cs"/>'))
      assert.are.same({ kind = "linked_file", missing = true }, nodes[2].extra)
      assert.are.equal("Gone.cs", nodes[2].name)
      assert.are.equal(2, #nodes)
    end)

    it("reads the directories a pattern covers, and gives them back", function()
      for name in pairs(project_files.IGNORED_DIRS) do
        touch("Shared/" .. name .. "/Inside.cs")
      end
      touch("Shared/Other/C.txt")
      touch("Shared/Sub/Folder.cs/C.txt")
      local function read(items)
        local nodes, dirs = build(group(items))
        local outside = vim.tbl_filter(function(path)
          return not items_parser.within(path, dir .. "/App")
        end, dirs)
        return outside, nodes
      end
      local S = dir .. "/Shared"
      local outside, nodes = read('<Compile Include="..\\Shared\\**\\*.cs"/>')
      assert.are.same({ S, S .. "/Other", S .. "/Sub", S .. "/Sub/Deep", S .. "/Sub/Folder.cs" }, outside)
      assert.are.equal(3, #links(nodes), "none from bin or obj")
      assert.are.same({ S }, (read('<Compile Include="..\\Shared\\*.cs"/>')), "no deeper than the pattern")
      assert.are.same({ S, S .. "/Sub" }, (read('<Compile Include="..\\Shared\\S*\\*.cs"/>')))
      assert.are.same({}, (read('<Compile Include="..\\Shared\\V.cs"/>')), "a plain path reads none")
      assert.is_true(vim.tbl_contains((read('<Compile Include="..\\**\\A.cs"/>')), dir))
    end)

    it("does not list the project's own files again for a pattern from above it", function()
      local nodes, dirs = build(group('<Compile Include="..\\**\\*.cs"/>'))
      assert.are.equal(3, #links(nodes))
      local seen = {}
      for _, path in ipairs(dirs) do
        assert.is_nil(seen[path], path .. " read twice")
        seen[path] = true
      end
    end)

    it("does not list them again when the solution writes the directory in another case", function()
      local path = dir .. "/app/App.csproj"
      build(group('<Compile Include="..\\**\\*.cs"/>'))
      local csproj = vim.tbl_extend("force", csproj_parser.parse(dir .. "/App/App.csproj"), { dir = dir .. "/app" })
      assert.are.equal(3, #links((project_files.build({ guid = "G", path = path }, csproj))))
    end)

    it("reads a directory once for all the projects of a tree, against one limit", function()
      local limit, scandir, notify = project_files.MAX_LINK_DIRS, vim.uv.fs_scandir, vim.notify
      local reads, messages = {}, {}
      touch("Wide/a/A.cs")
      touch("Wide/b/B.cs")
      touch("Narrow/N.cs")
      for _, name in ipairs({ "One", "Two" }) do
        vim.fn.mkdir(dir .. "/" .. name, "p")
        local items = '<Compile Include="..\\Shared\\**\\*.cs;..\\Wide\\**\\*.cs;..\\Narrow\\*.cs"/>'
        vim.fn.writefile(
          { "<Project>" .. group(items) .. "</Project>" },
          dir .. "/" .. name .. "/" .. name .. ".csproj"
        )
      end
      vim.fn.writefile({
        '<Solution><Project Path="One/One.csproj"/><Project Path="Two/Two.csproj"/></Solution>',
      }, dir .. "/All.slnx")
      -- Shared/Sub, Shared/Sub/Deep and one of the two below Wide
      project_files.MAX_LINK_DIRS = 3
      vim.uv.fs_scandir = function(path, ...)
        reads[path] = (reads[path] or 0) + 1
        return scandir(path, ...)
      end
      vim.notify = function(message)
        table.insert(messages, message)
      end
      local ok, err = pcall(function()
        local tree = assert(require("dotnet-tree.tree").build(dir .. "/All.slnx"))
        for _, project in ipairs(tree[1].children) do
          assert.are.same({
            "N.cs <- Narrow/N.cs",
            "Sub/A.cs <- Shared/Sub/A.cs",
            "Sub/Deep/B.cs <- Shared/Sub/Deep/B.cs",
            "V.cs <- Shared/V.cs",
            "a/A.cs <- Wide/a/A.cs",
          }, links(project.children), project.name)
        end
      end)
      project_files.MAX_LINK_DIRS, vim.uv.fs_scandir, vim.notify = limit, scandir, notify
      require("dotnet-tree.git").reset()
      assert.is_true(ok, err)
      for path, count in pairs(reads) do
        assert.are.equal(1, count, path)
      end
      assert.are.equal(1, #messages)
      assert.matches("..\\Wide\\**\\*.cs in ", messages[1], 1, true)
    end)

    it("stops a pattern that spans too much, and says so once", function()
      local limit, notify, messages = project_files.MAX_LINK_DIRS, vim.notify, {}
      project_files.MAX_LINK_DIRS = 1
      vim.notify = function(message)
        table.insert(messages, message)
      end
      local ok, err = pcall(function()
        for _ = 1, 2 do
          local nodes, dirs = build(group('<Compile Include="..\\Shared\\**\\*.cs"/>'))
          assert.are.same({ "Sub/A.cs <- Shared/Sub/A.cs", "V.cs <- Shared/V.cs" }, links(nodes))
          assert.are.equal(2 + 2, #dirs)
        end
      end)
      project_files.MAX_LINK_DIRS, vim.notify = limit, notify
      require("dotnet-tree.git").reset()
      assert.is_true(ok, err)
      assert.are.equal(1, #messages)
      assert.matches("more than 1 directories", messages[1], 1, true)
    end)
  end)

  it("keeps the items in document order, for whoever needs it", function()
    local _, _, csproj = build(
      group('<Compile Include="b.fs;a.fs"/><None Include="x.txt"/>') .. group('<Compile Include="c.fs"/>'),
      { ext = "fsproj" }
    )
    local order = {}
    for _, item in ipairs(csproj.items.list) do
      for _, value in ipairs(item.values) do
        table.insert(order, item.type .. " " .. value.text)
      end
    end
    assert.are.same({ "Compile b.fs", "Compile a.fs", "None x.txt", "Compile c.fs" }, order)
  end)

  it("knows which projects a move breaks", function()
    local function broken(items, old, new, is_dir)
      local files = is_dir and project_files.files_below(dir .. "/" .. old) or nil
      local _, _, csproj = build(items)
      new = new and dir .. "/" .. new
      return items_parser.broken_by_move(csproj.items, csproj.dir, dir .. "/" .. old, new, files)
    end
    touch("Shared/Sub/A.cs")
    touch("Shared/docs/x.md")
    touch("Shared/Old/O.cs")
    local named = group("<Compile Include=\"..\\Shared\\Sub\\A.cs\" Condition=\"'$(X)' == '1'\"/>")
    assert.are.equal("named", broken(named, "Shared/Sub/A.cs", "Shared/Sub/B.cs"))
    assert.are.equal("named", broken(named, "Shared/Sub/A.cs"))
    assert.are.equal("named", broken(named, "Shared/Sub", "Shared/Tub", true))
    assert.is_nil(broken(named, "Shared/V.cs"))
    local pattern = group('<Compile Include="..\\Shared\\**\\*.cs" Exclude="**\\V.cs"/>')
    assert.is_nil(broken(pattern, "Shared/Sub/A.cs", "Shared/A.cs"), "still matched")
    assert.are.equal("pattern", broken(pattern, "Shared/Sub/A.cs", "Other/A.cs"))
    assert.are.equal("pattern", broken(pattern, "Shared/Sub/A.cs"))
    assert.are.equal("pattern", broken(pattern, "Shared/Sub", nil, true))
    assert.is_nil(broken(pattern, "Shared/Sub", "Shared/Tub", true))
    assert.are.equal("named", broken(pattern, "Shared", "Common", true))
    assert.is_nil(broken(pattern, "Shared/V.cs"), "it was excluded")
    assert.is_nil(broken(pattern, "Shared/docs", nil, true), "nothing in it was linked")
    local but_old = group('<Compile Include="..\\Shared\\**\\*.cs" Exclude="..\\Shared\\Old\\**"/>')
    assert.is_nil(broken(but_old, "Shared/Old", nil, true), "all of it was excluded")
    assert.are.equal("pattern", broken(but_old, "Shared/Sub", "Shared/Old/Sub", true), "it is excluded there")
    local one_level = group('<Compile Include="..\\Shared\\*\\*.cs"/>')
    assert.are.equal("pattern", broken(one_level, "Shared/Sub", nil, true))
    assert.is_nil(broken(one_level, "Shared/Sub", "Shared/Tub", true))
    assert.is_nil(broken(group('<Compile Remove="..\\Shared\\V.cs"/>'), "Shared/V.cs"))
    assert.is_nil(broken(group('<Compile Include="**\\*.cs"/>'), "App/Properties/Own.cs"), "not a link")
  end)
end)
