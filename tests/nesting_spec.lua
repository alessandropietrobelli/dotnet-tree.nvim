-- Related files shown under one of them (#55): which ones, what the tree does
-- with them, and, in a real neo-tree, how they open and expand.

local csproj_parser = require("dotnet-tree.parser.csproj")
local git = require("dotnet-tree.git")
local nesting = require("dotnet-tree.nesting")
local project_files = require("dotnet-tree.project_files")

local ROOT = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

local function names_of(entries)
  return vim.tbl_map(function(entry)
    return entry.children and { entry.name, unpack(names_of(entry.children)) } or entry.name
  end, entries)
end

-- What `files`, siblings in this order, become: { parent, child... } or a name
local function nest(files, option)
  local entries = vim.tbl_map(function(file)
    local entry = type(file) == "table" and vim.deepcopy(file) or { name = file }
    entry.type, entry.path = entry.type or "file", entry.path or "/p/" .. entry.name
    return entry
  end, files)
  local rules = nesting.rules(option)
  if rules then
    nesting.nest(entries, rules)
  end
  return names_of(entries)
end

local function only(rules)
  for key in pairs(nesting.DEFAULTS) do
    rules[key] = rules[key] or false
  end
  return { enabled = true, rules = rules }
end

describe("nesting rules", function()
  local notify, messages

  before_each(function()
    notify, messages = vim.notify, {}
    vim.notify = function(message)
      table.insert(messages, message)
    end
    git.reset()
  end)

  after_each(function()
    vim.notify = notify
  end)

  it("built in, nest what the IDEs nest, whatever the case", function()
    assert.are.same(
      {
        { "AppSettings.json", "appsettings.Development.json", "appsettings.Prod.Eu.json" },
        { "Index.cshtml", "Index.cshtml.cs", "Index.cshtml.css" },
        { "Main.razor", "Main.razor.cs", "Main.razor.css", "main.razor.JS" },
        "Other.cs",
        { "Strings.resx", "Strings.Designer.cs" },
      },
      nest({
        "AppSettings.json",
        "appsettings.Development.json",
        "appsettings.Prod.Eu.json",
        "Index.cshtml",
        "Index.cshtml.cs",
        "Index.cshtml.css",
        "Main.razor",
        "Main.razor.cs",
        "Main.razor.css",
        "main.razor.JS",
        "Other.cs",
        "Strings.Designer.cs",
        "Strings.resx",
      })
    )
    assert.are.same({}, messages)
  end)

  it("leave a file whose parent is not there, and what only looks alike", function()
    local files = {
      "Gone.razor.cs",
      "Gone.Designer.cs",
      "Index.cshtml.js",
      "Index.cshtml",
      "Main.razor.ts",
      "Main.razor",
      "appsettings.json.bak",
      "appsettings.json",
      "myappsettings.Dev.json",
      "Mainxrazor.cs",
      ".razor",
      ".razor.cs",
    }
    assert.are.same(files, nest(files))
    -- A folder is no parent
    local folder = { name = "a.razor", type = "directory", children = {} }
    assert.are.same({ { "a.razor" }, "a.razor.cs" }, nest({ folder, "a.razor.cs" }))
  end)

  it("are off, added to, replaced and removed by the option", function()
    local files = { "A.cs", "A.g.cs", "M.razor", "M.razor.cs", "M.razor.scss" }
    assert.are.same(files, nest(files, { enabled = false }))
    assert.are.same(files, nest(files, false))
    assert.are.same({ "A.cs", "A.g.cs", { "M.razor", "M.razor.cs" }, "M.razor.scss" }, nest(files, { enabled = true }))
    assert.are.same(
      { { "A.cs", "A.g.cs" }, { "M.razor", "M.razor.cs", "M.razor.scss" } },
      nest(files, { rules = { cs = { "g.cs" }, razor = { "razor.scss" } } })
    )
    assert.are.same(
      { "A.cs", "A.g.cs", { "M.razor", "M.razor.scss" }, "M.razor.cs" },
      nest({ "A.cs", "A.g.cs", "M.razor", "M.razor.cs", "M.razor.scss" }, {
        rules = { ["*.razor"] = { pattern = "(.*)%.razor$", files = { "%1.razor.scss" } } },
      })
    )
    assert.are.same(files, nest(files, { rules = { ["*.razor"] = false } }))
  end)

  -- The rules and trees of neo-tree's own help
  it("read what neo-tree's do", function()
    local option = only({
      js = { "js.map" },
      ["package.json"] = { pattern = "^package%.json$", files = { "package-lock.json", "yarn*" } },
      go = { pattern = "(.*)%.go$", files = { "%1_test.go" } },
      docker = {
        pattern = "^dockerfile$",
        ignore_case = true,
        files = { ".dockerignore", "docker-compose.*", "dockerfile*" },
      },
    })
    assert.are.same(
      {
        { "Dockerfile", ".dockerignore", "Docker-compose.yml", "Dockerfile.dev" },
        { "a.go", "a_test.go" },
        { "a.js", "a.js.map" },
        "b.min.js.map",
        { "package.json", "package-lock.json", "yarn.lock" },
      },
      nest({
        ".dockerignore",
        "Docker-compose.yml",
        "Dockerfile",
        "Dockerfile.dev",
        "a.go",
        "a.js",
        "a.js.map",
        "a_test.go",
        "b.min.js.map",
        "package-lock.json",
        "package.json",
        "yarn.lock",
      }, option)
    )
  end)

  it("give a file to the rule of higher priority, then of lower key, then to the first parent", function()
    local bar = { pattern = "(.+)%.bar$", files = { "%1.baz" } }
    local foo = { pattern = "(.+)%.foo$", files = { "%1.baz" } }
    local files = { "a.bar", "a.baz", "a.foo" }
    assert.are.same({ { "a.bar", "a.baz" }, "a.foo" }, nest(files, only({ bar = bar, foo = foo })))
    foo.priority = 200
    assert.are.same({ "a.bar", { "a.foo", "a.baz" } }, nest(files, only({ bar = bar, foo = foo })))
    foo.priority, bar.priority = nil, 50
    assert.are.same({ "a.bar", { "a.foo", "a.baz" } }, nest(files, only({ bar = bar, foo = foo })))
    bar.priority = 200
    assert.are.same({ { "a.bar", "a.baz" }, "a.foo" }, nest(files, only({ bar = bar, foo = foo })))
    local shared = only({ x = { pattern = "^.*%.x$", files = { "all" } } })
    assert.are.same({ { "a.x", "all" }, "b.x" }, nest({ "a.x", "all", "b.x" }, shared))
  end)

  it("take names with characters that mean something in a pattern as they are", function()
    local option = only({ x = { pattern = "^(.*)%.x$", files = { "%1.*.y", "%1.z" } } })
    assert.are.same({ "[id].x", "i.1.y" }, nest({ "[id].x", "i.1.y" }, option))
    assert.are.same(
      { { "[id]%1.x", "[id]%1.1.y", "[id]%1.z" } },
      nest({ "[id]%1.x", "[id]%1.1.y", "[id]%1.z" }, option)
    )
    local sets = only({ x = { pattern = "^a%.x$", files = { "[bc]?*.y", "\\**" } } })
    assert.are.same(
      { { "a.x", "*lit", "b1.y", "c2.y" }, "b.y", "d1.y" },
      nest({ "*lit", "a.x", "b.y", "b1.y", "c2.y", "d1.y" }, sets)
    )
  end)

  it("ignore case in the pattern but not in what follows a %, and need no extension", function()
    local option = {
      rules = {
        docker = { pattern = "^DOCKER(%S+)$", files = { "%1.TXT" }, ignore_case = true },
        main = { pattern = "^Main", files = { "zero" } },
      },
    }
    assert.are.same(
      { { "Dockerfile", "FILE.txt" }, { "Main.razor", "Main.razor.cs", "zero.razor" } },
      nest({ "Dockerfile", "FILE.txt", "Main.razor", "Main.razor.cs", "zero.razor" }, option)
    )
  end)

  it("nest in chains, and never in a circle", function()
    local chain = only({
      a = { pattern = "^(.*)%.a$", files = { "%1.b" } },
      b = { pattern = "^(.*)%.b$", files = { "%1.c" } },
    })
    assert.are.same({ { "x.a", { "x.b", "x.c" } } }, nest({ "x.a", "x.b", "x.c" }, chain))
    chain.rules.c = { pattern = "^(.*)%.c$", files = { "%1.a", "%1.c" } }
    assert.are.same({ { "x.a", { "x.b", "x.c" } } }, nest({ "x.a", "x.b", "x.c" }, chain))
    local every = only({ every = { pattern = "^.*$", files = { "*" } } })
    assert.are.same({ { "1", "2", "3" } }, nest({ "1", "2", "3" }, every))
  end)

  it("nest a linked file only with linked ones, and no file an F# project compiles", function()
    local link = { name = "appsettings.Shared.json", link = "appsettings.Shared.json" }
    assert.are.same({ link.name, "appsettings.json" }, nest({ link, "appsettings.json" }))
    local parent = { name = "appsettings.json", link = "appsettings.json" }
    assert.are.same({ { "appsettings.json", link.name } }, nest({ link, parent }))
    local fs = only({ fs = { "g.fs" } })
    assert.are.same({ "A.fs", "A.g.fs" }, nest({ { name = "A.fs", at = 1 }, { name = "A.g.fs", at = 2 } }, fs))
    assert.are.same({ { "A.fs", "A.g.fs" } }, nest({ { name = "A.fs", at = 1 }, "A.g.fs" }, fs))
  end)

  it("that cannot be used are reported once, and the others still work", function()
    local option = {
      rules = {
        one = "x",
        two = { pattern = "(.*)%.cs$" },
        three = { pattern = "(.*%.cs$", files = { "a" } },
        four = { pattern = "^(.*)%.cs$", files = { "%2.cs" } },
        five = {},
        six = { 1 },
        seven = { pattern = "^A%.cs$", files = { "[!]*" } },
      },
    }
    for _ = 1, 2 do
      assert.are.same({ "A.cs", { "M.razor", "M.razor.cs" } }, nest({ "A.cs", "M.razor", "M.razor.cs" }, option))
    end
    assert.are.equal(7, #messages, vim.inspect(messages))
    assert.matches("has no capture 2", table.concat(messages, "\n"), 1, true)
  end)

  it("do not compare every file with each other", function()
    local files = {}
    for i = 1, 3000 do
      table.insert(files, ("F%d.cs"):format(i))
    end
    local started = vim.uv.hrtime()
    nest(files, only({ cs = { pattern = "^(.*)%.cs$", files = { "%1.*.cs", "%1.x" } } }))
    assert.is_true((vim.uv.hrtime() - started) / 1e6 < 1000)
  end)
end)

describe("nested files in the tree", function()
  local dir

  local function touch(...)
    for _, rel in ipairs({ ... }) do
      vim.fn.mkdir(vim.fs.dirname(dir .. "/" .. rel), "p")
      vim.fn.writefile({}, dir .. "/" .. rel)
    end
  end

  local function build(name, body, option)
    local path = dir .. "/" .. name
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    vim.fn.writefile({ '<Project Sdk="Microsoft.NET.Sdk.Web">' .. body .. "</Project>" }, path)
    csproj_parser.invalidate()
    return project_files.build({ guid = "G", path = path }, csproj_parser.parse(path), nil, nesting.rules(option))
  end

  before_each(function()
    dir = vim.fs.normalize(vim.fn.tempname())
    vim.fn.mkdir(dir, "p")
  end)

  after_each(function()
    vim.fn.delete(dir, "rf")
  end)

  it("are children of a file, with their ids and their own excluded state", function()
    touch("Pages/Main.razor", "Pages/Main.razor.cs", "Pages/Main.razor.css", "Other/Main.razor.js")
    local nodes = build("App.csproj", '<ItemGroup><Compile Remove="Pages/*.cs"/></ItemGroup>')
    assert.are.same(
      { { "Other", "Main.razor.js" }, { "Pages", { "Main.razor", "Main.razor.cs", "Main.razor.css" } } },
      names_of(nodes)
    )
    local prefix, main = "dotnet:proj:G:file:" .. dir .. "/Pages/", nodes[2].children[1]
    assert.are.equal("file", main.type)
    assert.are.same(
      { kind = "file", nested = { dir .. "/Pages/Main.razor.cs", dir .. "/Pages/Main.razor.css" } },
      main.extra
    )
    assert.are.equal(prefix .. "Main.razor", main.id)
    assert.are.equal(prefix .. "Main.razor.cs", main.children[1].id)
    assert.are.same({ kind = "file", excluded = true }, main.children[1].extra)
    assert.are.same({ kind = "file" }, main.children[2].extra)
  end)

  it("are known to every file above them in a chain", function()
    touch("Main.razor", "Main.razor.css", "Main.razor.css.map")
    local main = build("App.csproj", "", {
      rules = {
        razor = { "razor.css.map" },
        ["a"] = {
          pattern = "^(.*%.css)$",
          files = { "%1.map" },
          priority = 200,
        },
      },
    })[1]
    assert.are.same({ dir .. "/Main.razor.css", dir .. "/Main.razor.css.map" }, main.extra.nested)
    assert.are.same({ dir .. "/Main.razor.css.map" }, main.children[1].extra.nested)
  end)

  it("are not lost with the project file, which the tree does not list", function()
    touch("App.csproj.user")
    local option = { rules = { csproj = { "csproj.user" } } }
    assert.are.same({ "App.csproj.user" }, names_of((build("App.csproj", "", option))))
  end)

  it("leave the compile order of an F# project alone", function()
    touch("A.fs", "B.fs", "B.fs.md", "appsettings.json", "appsettings.Dev.json")
    local option = { rules = { fs = { "fs.md" }, ["b"] = { pattern = "^A%.fs$", files = { "B.fs" } } } }
    assert.are.same(
      { { "B.fs", "B.fs.md" }, "A.fs", { "appsettings.json", "appsettings.Dev.json" } },
      names_of((build("App.fsproj", '<ItemGroup><Compile Include="B.fs;A.fs"/></ItemGroup>', option)))
    )
  end)

  it("are nested by default when the tree is built, and not when the option is off", function()
    touch("App/appsettings.json", "App/appsettings.Dev.json")
    build("App/App.csproj", "")
    vim.fn.writefile({ '<Solution><Project Path="App/App.csproj"/></Solution>' }, dir .. "/All.slnx")
    local function files(option)
      local items = require("dotnet-tree.tree").build(dir .. "/All.slnx", { nesting = option })
      return names_of(items[1].children[1].children)
    end
    local config = require("dotnet-tree").default_config.nesting
    assert.are.same({ { "appsettings.json", "appsettings.Dev.json" } }, files(config))
    assert.are.same({ "appsettings.Dev.json", "appsettings.json" }, files({ enabled = false }))
  end)
end)

-- With neo-tree itself: which nodes have an expander, what a key does and what
-- a rebuild keeps are its own doing. Skipped where it is not installed.
local function find_plugin(name)
  for _, dir in ipairs({ ROOT .. "/deps/", vim.fn.expand("~/.local/share/nvim/lazy/") }) do
    if vim.fn.isdirectory(dir .. name) == 1 then
      return dir .. name
    end
  end
end

describe("nested files in neo-tree", function()
  local neo_tree, nui = find_plugin("neo-tree.nvim"), find_plugin("nui.nvim")
  if not neo_tree or not nui then
    pending("neo-tree.nvim and nui.nvim are not installed")
    return
  end

  local dir, state, buf
  local MAIN, CODE = "/App/Pages/Main.razor", "/App/Pages/Main.razor.cs"

  local function id(rel)
    return state.dotnet_index[dir .. rel]
  end

  -- The line showing `name`, and its number; nil when it is not shown
  local function line(name)
    for number, text in ipairs(vim.api.nvim_buf_get_lines(state.bufnr, 0, -1, false)) do
      if text:find(name .. " ", 1, true) or text:sub(-#name) == name then
        return text, number
      end
    end
  end

  local function cursor_on(name)
    local _, number = line(name)
    assert.is_not_nil(number, name .. " is not shown")
    vim.api.nvim_set_current_win(state.winid)
    vim.api.nvim_win_set_cursor(state.winid, { number, 0 })
  end

  local function press(key)
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(key, true, true, true), "xt", false)
  end

  local function open(config)
    vim.opt.runtimepath:append({ ROOT, neo_tree, nui })
    vim.o.columns, vim.o.lines = 120, 40
    vim.cmd.cd(dir)
    -- neo-tree merges the configuration into the source's own tables
    package.loaded["dotnet-tree"] = nil
    require("neo-tree").setup(vim.tbl_deep_extend("force", {
      sources = { "filesystem", "dotnet-tree" },
      enable_git_status = false,
      log_to_file = false,
      default_component_configs = { indent = { expander_collapsed = ">", expander_expanded = "v" } },
    }, config or {}))
    require("neo-tree.command").execute({ source = "dotnet-tree", action = "focus" })
    state = require("neo-tree.sources.manager").get_state("dotnet-tree")
    assert.is_true(vim.wait(5000, function()
      return state.tree ~= nil and state.dotnet_index ~= nil and vim.api.nvim_buf_line_count(state.bufnr) > 0
    end, 10))
    for _, rel in ipairs({ "/All.slnx", "/App/App.csproj", "/App/Pages" }) do
      state.tree:get_node(id(rel)):expand()
    end
    require("neo-tree.ui.renderer").redraw(state)
  end

  before_each(function()
    dir = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) .. "/nest" .. vim.uv.hrtime()
    vim.fn.mkdir(dir .. "/App/Pages", "p")
    for _, rel in ipairs({ MAIN, CODE, "/App/Pages/Other.cs" }) do
      vim.fn.writefile({ rel }, dir .. rel)
    end
    vim.fn.writefile({ '<Project Sdk="Microsoft.NET.Sdk.Web"/>' }, dir .. "/App/App.csproj")
    vim.fn.writefile({ '<Solution><Project Path="App/App.csproj"/></Solution>' }, dir .. "/All.slnx")
  end)

  after_each(function()
    if buf then
      vim.diagnostic.reset(nil, buf)
      buf = nil
    end
    pcall(function()
      require("neo-tree.command").execute({ action = "close" })
      require("neo-tree.sources.manager").dispose("dotnet-tree")
    end)
    vim.cmd.cd(ROOT)
    vim.cmd("silent! %bwipeout!")
    vim.fn.delete(dir, "rf")
  end)

  it("show an expander on the parent alone, though neo-tree nests nothing", function()
    open()
    assert.matches(">", (line("Main.razor")), 1, true)
    assert.is_nil(line("Main.razor.cs"))
    assert.is_nil((line("Other.cs")):find("[>v]"))
    assert.is_nil((line("Pages")):find(">", 1, true))
  end)

  it("show no expander when the user turned them off", function()
    open({ default_component_configs = { indent = { with_expanders = false } } })
    assert.is_nil((line("Main.razor")):find(">", 1, true))
  end)

  it("open the parent with <cr>, expand it with <space>, and stay expanded over a rebuild", function()
    open()
    cursor_on("Main.razor")
    press("<space>")
    assert.matches("v", (line("Main.razor")):gsub("Main.*", ""), 1, true)
    assert.is_not_nil(line("Main.razor.cs"))
    vim.fn.writefile({}, dir .. "/App/Pages/Main.razor.css")
    require("dotnet-tree").navigate(state)
    assert.is_not_nil(line("Main.razor.cs"))
    assert.is_not_nil(line("Main.razor.css"))
    cursor_on("Main.razor")
    press("<cr>")
    assert.are.equal(dir .. MAIN, vim.api.nvim_buf_get_name(0))
    assert.is_true(state.tree:get_node(id(MAIN)):is_expanded())
    cursor_on("Main.razor")
    press("<space>")
    assert.is_nil(line("Main.razor.cs"))
    require("dotnet-tree").navigate(state)
    assert.is_nil(line("Main.razor.cs"))
  end)

  it("show and hide with ,n where <space> is the leader, as in LazyVim", function()
    open({ window = { mappings = { ["<space>"] = "none" } } })
    cursor_on("Main.razor")
    press("<space>")
    assert.is_nil(line("Main.razor.cs"), "<space> is not mapped")
    cursor_on("Main.razor")
    press(",n")
    assert.is_not_nil(line("Main.razor.cs"))
    press(",n")
    assert.is_nil(line("Main.razor.cs"))
    press(",n")
    cursor_on("Main.razor.cs")
    press(",n")
    assert.is_nil(line("Main.razor.cs"))
    assert.are.equal(id(MAIN), state.tree:get_node():get_id())
  end)

  it("are what ,n is about: elsewhere it says so and changes nothing", function()
    open()
    local notify, messages = vim.notify, {}
    vim.notify = function(message)
      table.insert(messages, message)
    end
    local ok, err = pcall(function()
      for _, name in ipairs({ "Other.cs", "Pages" }) do
        cursor_on(name)
        press(",n")
      end
    end)
    vim.notify = notify
    assert.is_true(ok, err)
    assert.are.same({
      "[dotnet-tree] no files are nested under Other.cs",
      "[dotnet-tree] no files are nested under Pages",
    }, messages)
    assert.is_not_nil(line("Other.cs"), "the folder is still open")
  end)

  it("are not nested when the option is off, nor by neo-tree's own rules", function()
    local rules = { cs = { "razor" }, ["*.razor"] = { pattern = "^Other%.cs$", files = { "Main*" } } }
    open({ nesting_rules = rules, ["dotnet-tree"] = { nesting = { enabled = false } } })
    assert.is_not_nil(line("Main.razor.cs"))
    assert.is_not_nil(line("Main.razor"))
    assert.is_nil(state.tree:get_node(id("/App/Pages/Other.cs")):has_children() or nil)
  end)

  it("take the rules of the option", function()
    open({
      ["dotnet-tree"] = { nesting = { rules = { other = { pattern = "^Other%.cs$", files = { "Main.razor" } } } } },
    })
    assert.is_nil(line("Main.razor"))
    assert.is_true(state.tree:get_node(id("/App/Pages/Other.cs")):has_children())
    assert.is_true(state.tree:get_node(id(MAIN)):has_children(), "with the built-in ones")
  end)

  it("are left alone by a selection of the collapsed parent", function()
    open()
    cursor_on("Main.razor")
    press("Vx")
    assert.is_true(vim.wait(1000, function()
      return state.dotnet_clipboard ~= nil
    end, 10))
    assert.are.same(
      { dir .. MAIN },
      vim.tbl_map(function(target)
        return target.path
      end, state.dotnet_clipboard.targets)
    )
  end)

  it("open and close with every other command that does", function()
    open()
    cursor_on("Main.razor")
    press("Z")
    assert.is_true(vim.wait(1000, function()
      return line("Main.razor.cs") ~= nil
    end, 10))
    cursor_on("Main.razor.cs")
    press("C")
    assert.is_nil(line("Main.razor.cs"))
    assert.are.equal(id(MAIN), state.tree:get_node():get_id())
  end)

  it("are revealed by expanding the parent, which following another file closes again", function()
    open({ ["dotnet-tree"] = { follow_current_file = { enabled = true } } })
    vim.cmd("wincmd p")
    if vim.api.nvim_get_current_win() == state.winid then
      vim.cmd("vsplit | enew")
    end
    local reveal = require("dotnet-tree.reveal")
    assert.is_true(reveal.follow(state, dir .. CODE))
    assert.is_not_nil(line("Main.razor.cs"))
    assert.are.equal(id(CODE), state.tree:get_node():get_id())
    reveal.follow(state, dir .. "/App/Pages/Other.cs")
    assert.is_nil(line("Main.razor.cs"))
  end)

  it("show their diagnostics and git status on the parent only while it hides them", function()
    open()
    local before = line("Main.razor")
    buf = vim.fn.bufadd(dir .. CODE)
    vim.fn.bufload(buf)
    vim.diagnostic.set(vim.api.nvim_create_namespace("nesting_spec"), buf, {
      { lnum = 0, col = 0, message = "x", severity = vim.diagnostic.severity.ERROR },
    })
    require("neo-tree.ui.renderer").redraw(state)
    local collapsed = line("Main.razor")
    assert.are_not.equal(vim.trim(before), vim.trim(collapsed))
    cursor_on("Main.razor")
    press("<space>")
    local expanded = (line("Main.razor")):gsub("v", ">", 1)
    assert.are.equal(vim.trim(before), vim.trim(expanded))
  end)
end)
