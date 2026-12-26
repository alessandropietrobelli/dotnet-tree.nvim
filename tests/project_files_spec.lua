-- The files under a project node, read from a project directory on disk.

local project_files = require("dotnet-tree.project_files")

describe("project_files", function()
  local dir

  local function touch(rel)
    local path = dir .. "/" .. rel
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    vim.fn.writefile({}, path)
  end

  local function build(name)
    return project_files.build({ guid = "G", path = dir .. "/" .. name }, { dir = dir })
  end

  before_each(function()
    dir = vim.fs.normalize(vim.fn.tempname())
    vim.fn.mkdir(dir, "p")
  end)

  after_each(function()
    vim.fn.delete(dir, "rf")
  end)

  it("lists folders first, then files, by name whatever the case, at every level", function()
    for _, rel in ipairs({ "b.cs", "A.cs", "zoo/Two.cs", "zoo/one.cs", "zoo/Sub/X.cs", "Api/Y.cs" }) do
      touch(rel)
    end
    local function outline(nodes)
      return vim.tbl_map(function(node)
        return node.children and { node.name, outline(node.children) } or node.name
      end, nodes)
    end
    assert.are.same(
      { { "Api", { "Y.cs" } }, { "zoo", { { "Sub", { "X.cs" } }, "one.cs", "Two.cs" } }, "A.cs", "b.cs" },
      outline((build("App.csproj")))
    )
  end)

  it("sorts a symlink among the files by its name", function()
    -- More than table.sort insertion-sorts, in an order that is not sorted yet
    for i = 1, 20 do
      local name = ("%02d.cs"):format(i * 7 % 23)
      if i % 3 == 0 then
        vim.uv.fs_symlink(dir .. "/nowhere", dir .. "/" .. name)
      else
        touch(name)
      end
    end
    touch("Sub/X.cs")
    local names = vim.tbl_map(function(node)
      return node.name
    end, (build("App.csproj")))
    assert.are.equal("Sub", names[1])
    local sorted = vim.deepcopy(names)
    table.sort(sorted, function(a, b)
      return a ~= b and (a == "Sub" or (b ~= "Sub" and a < b))
    end)
    assert.are.same(sorted, names)
    assert.are.equal(21, #names)
  end)

  it("makes nodes whose id says the project and the path", function()
    touch("Api/Y.cs")
    assert.are.same({
      {
        id = "dotnet:proj:G:dir:" .. dir .. "/Api",
        name = "Api",
        type = "directory",
        path = dir .. "/Api",
        extra = { kind = "folder" },
        children = {
          {
            id = "dotnet:proj:G:file:" .. dir .. "/Api/Y.cs",
            name = "Y.cs",
            type = "file",
            path = dir .. "/Api/Y.cs",
            extra = { kind = "file" },
          },
        },
      },
    }, (build("App.csproj")))
  end)

  it("leaves out the project's own file, not another project's beside it", function()
    touch("App.csproj")
    touch("Other.csproj")
    local nodes = build("App.csproj")
    assert.are.equal(1, #nodes)
    assert.are.equal("Other.csproj", nodes[1].name)
  end)

  it("gives back the directories it read, empty ones too, and not the ignored ones", function()
    touch("src/Deep/X.cs")
    vim.fn.mkdir(dir .. "/Empty", "p")
    for name in pairs(project_files.IGNORED_DIRS) do
      touch(name .. "/Inside.cs")
      touch("src/" .. name .. "/Inside.cs")
    end
    local nodes, dirs = build("App.csproj")
    assert.are.equal(2, #nodes)
    assert.are.equal(dir, dirs[1])
    table.sort(dirs)
    assert.are.same({ dir, dir .. "/Empty", dir .. "/src", dir .. "/src/Deep" }, dirs)
  end)

  it("lists nothing and reads nothing when the directory is gone", function()
    vim.fn.delete(dir, "rf")
    local nodes, dirs = build("App.csproj")
    assert.are.same({}, nodes)
    assert.are.same({}, dirs)
  end)

  it("tells tree.build's caller every directory read, across the projects", function()
    touch("One/src/A.cs")
    touch("Two/B.cs")
    vim.fn.writefile({ '<Project Sdk="Microsoft.NET.Sdk" />' }, dir .. "/One/One.csproj")
    vim.fn.writefile({ '<Project Sdk="Microsoft.NET.Sdk" />' }, dir .. "/Two/Two.csproj")
    vim.fn.writefile({
      "<Solution>",
      '  <Project Path="One/One.csproj" />',
      '  <Folder Name="/Nested/"><Project Path="Two/Two.csproj" /></Folder>',
      "</Solution>",
    }, dir .. "/App.slnx")
    local items, err, dirs = require("dotnet-tree.tree").build(dir .. "/App.slnx")
    assert.is_table(items)
    assert.is_nil(err)
    assert.are.same({ [dir .. "/One"] = true, [dir .. "/One/src"] = true, [dir .. "/Two"] = true }, dirs)
  end)
end)
