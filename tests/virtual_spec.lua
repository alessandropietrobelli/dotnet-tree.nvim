-- A directory without a solution file, shown as a solution of the projects
-- below it (#53): the search, the parse, the tree, and what the commands and
-- `:checkhealth` say of it.

local virtual = require("dotnet-tree.parser.virtual")
local solution = require("dotnet-tree.parser.solution")

local dir, saved

local function stub(tbl, key, value)
  table.insert(saved, { tbl = tbl, key = key, value = tbl[key] })
  tbl[key] = value
end

local function touch(rel, lines)
  local path = dir .. "/" .. rel
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  vim.fn.writefile(lines or { '<Project Sdk="Microsoft.NET.Sdk" />' }, path)
  return path
end

local function relative(paths)
  return vim.tbl_map(function(path)
    return path:sub(#dir + 2)
  end, paths)
end

local function names(list)
  return vim.tbl_map(function(entry)
    return entry.name
  end, list)
end

describe("a directory without a solution", function()
  local messages

  local function said(part)
    for _, msg in ipairs(messages) do
      if msg:find(part, 1, true) then
        return true
      end
    end
    return false
  end

  before_each(function()
    saved, messages = {}, {}
    local tmp = vim.fn.tempname()
    vim.fn.mkdir(tmp .. "/App", "p")
    dir = vim.fs.normalize(vim.uv.fs_realpath(tmp .. "/App"))
    stub(vim, "notify", function(msg)
      table.insert(messages, msg)
    end)
  end)

  after_each(function()
    for i = #saved, 1, -1 do
      saved[i].tbl[saved[i].key] = saved[i].value
    end
    vim.fn.delete(vim.fs.dirname(dir), "rf")
  end)

  describe("search", function()
    it("finds the three kinds of project, shallowest first, and the directories it read", function()
      touch("src/Deep/Er/C.vbproj")
      touch("src/Api/A.csproj")
      touch("Root.fsproj")
      touch("src/Api/notes.txt")
      local found = virtual.search(dir)
      assert.are.same({ "Root.fsproj", "src/Api/A.csproj", "src/Deep/Er/C.vbproj" }, relative(found.projects))
      assert.are.equal(dir, found.dirs[1])
      assert.are.equal(5, #found.dirs)
      assert.is_nil(found.limit)
    end)

    it("skips the ignored and the dot directories", function()
      for _, name in ipairs({ "bin", "obj", "node_modules", ".git", ".vs", ".cache" }) do
        touch(name .. "/In.csproj")
        touch("src/" .. name .. "/In.csproj")
      end
      local found = virtual.search(dir)
      assert.are.same({}, found.projects)
      assert.are.same({ dir, dir .. "/src" }, found.dirs)
    end)

    it("does not follow symlinks", function()
      local outside = vim.fs.dirname(dir) .. "/outside"
      vim.fn.mkdir(outside, "p")
      vim.fn.writefile({}, outside .. "/Out.csproj")
      assert(vim.uv.fs_symlink(outside, dir .. "/link"))
      assert(vim.uv.fs_symlink(outside .. "/Out.csproj", dir .. "/Linked.csproj"))
      assert(vim.uv.fs_symlink(dir, dir .. "/loop"))
      local found = virtual.search(dir)
      assert.are.same({}, found.projects)
      assert.are.same({ dir }, found.dirs)
    end)

    it("refuses the root of the disk and the home directory, however it is reached", function()
      local found, reason = virtual.search("/")
      assert.is_nil(found)
      assert.matches("whole disk", reason, 1, true)

      touch("P.csproj")
      local home = vim.env.HOME
      stub(vim.env, "HOME", home)
      vim.env.HOME = dir
      local link = vim.fs.dirname(dir) .. "/to-home"
      assert(vim.uv.fs_symlink(dir, link))
      for _, path in ipairs({ dir, dir .. "/", link }) do
        found, reason = virtual.search(path)
        assert.is_nil(found)
        assert.matches("home directory", reason, 1, true)
      end
      local parsed, err = virtual.parse(dir)
      vim.env.HOME = home
      assert.is_nil(parsed)
      assert.matches("home directory", err, 1, true)
    end)

    it("stops 8 directories deep, and says so", function()
      touch("1/2/3/4/5/6/7/8/In.csproj")
      assert.is_nil(virtual.search(dir).limit)
      touch("1/2/3/4/5/6/7/8/9/TooDeep.csproj")
      local found = virtual.search(dir)
      assert.are.same({ "1/2/3/4/5/6/7/8/In.csproj" }, relative(found.projects))
      assert.are.equal("depth", found.limit)
      assert.matches("8 directories deep", virtual.limit_message(found.limit), 1, true)
    end)

    it("stops after 5000 directories, and says so", function()
      assert.are.equal(5000, virtual.MAX_DIRS)
      stub(virtual, "MAX_DIRS", 3)
      touch("a/A.csproj")
      touch("b/B.csproj")
      assert.is_nil(virtual.search(dir).limit)
      touch("c/C.csproj")
      local found = virtual.search(dir)
      assert.are.equal(3, #found.dirs)
      assert.are.same({ "a/A.csproj", "b/B.csproj" }, relative(found.projects))
      assert.are.equal("dirs", found.limit)
      local _, err = virtual.parse(dir .. "/c")
      assert.is_nil(err)
    end)

    it("tells a directory it cannot read from an empty one", function()
      touch("Api/Api.csproj")
      touch("Secret/In.csproj")
      assert(vim.uv.fs_chmod(dir .. "/Secret", 0))
      local found = virtual.search(dir)
      assert(vim.uv.fs_chmod(dir .. "/Secret", 493))
      assert.are.same({ "Secret" }, relative(found.unreadable))
      assert.are.same({ "Api/Api.csproj" }, relative(found.projects))

      vim.fn.delete(dir .. "/Api", "rf")
      assert(vim.uv.fs_chmod(dir .. "/Secret", 0))
      local _, nothing = virtual.parse(dir)
      assert(vim.uv.fs_chmod(dir .. "/Secret", 493))
      assert.matches("could not read " .. dir .. "/Secret", nothing, 1, true)

      assert(vim.uv.fs_chmod(dir, 0))
      local _, err = virtual.parse(dir)
      assert(vim.uv.fs_chmod(dir, 493))
      assert.matches("the directory cannot be read (EACCES", err, 1, true)
    end)

    it("names the limit when it kept every project out of reach", function()
      touch("1/2/3/4/5/6/7/8/9/TooDeep.csproj")
      local _, err = virtual.parse(dir)
      assert.matches("no .sln/.slnx or project file", err, 1, true)
      assert.matches("8 directories deep", err, 1, true)
    end)
  end)

  describe("parse", function()
    it("has the shape of a solution named after the directory, ids from the paths", function()
      local api = touch("src/Api/Api.csproj")
      local sln = assert(solution.parse(dir))
      assert.is_true(sln.virtual)
      assert.are.equal("App", sln.name)
      assert.are.equal(dir, sln.dir)
      assert.are.equal(dir, sln.path)
      assert.are.equal(dir, solution.dir(dir))
      assert.are.same({ dir, dir .. "/src", dir .. "/src/Api" }, sln.searched)
      local proj = sln.projects[1]
      assert.are.same({ "Api", api, "csharp" }, { proj.name, proj.path, proj.kind })
      assert.are.equal("dirproj:" .. api, proj.guid)
      assert.are.equal(proj, sln.by_guid[proj.guid])
    end)

    it("shows the directory of projects with the same name, the file of two side by side", function()
      touch("Api.csproj")
      touch("old/api.csproj")
      touch("two/Lib.csproj")
      touch("two/Lib.fsproj")
      touch("Solo/Solo.csproj")
      local shown = names(assert(solution.parse(dir)).projects)
      table.sort(shown)
      assert.are.same({ "Api (.)", "Lib (two/Lib.csproj)", "Lib (two/Lib.fsproj)", "Solo", "api (old)" }, shown)
    end)

    it("is an error with nothing to show", function()
      touch("readme.txt")
      local sln, err = solution.parse(dir)
      assert.is_nil(sln)
      assert.are.equal("no .sln/.slnx or project file found under " .. dir, err)
    end)
  end)

  describe("tree", function()
    it("lists the projects flat under the directory, which has no path", function()
      touch("src/Api/Api.csproj")
      touch("src/Api/Program.cs", {})
      touch("tests/T/T.csproj")
      local items = assert(require("dotnet-tree.tree").build(dir))
      local root = items[1]
      assert.are.equal("App", root.name)
      assert.are.equal("solution", root.extra.kind)
      assert.is_nil(root.path)
      assert.are.same({ "Api", "T" }, names(root.children))
      assert.are.same({ "Program.cs" }, names(root.children[1].children))
      local index = require("dotnet-tree.reveal").index(items)
      assert.are.equal(root.children[1].id, index[dir .. "/src/Api/Api.csproj"])
      assert.is_not_nil(index[dir .. "/src/Api/Program.cs"])
    end)

    it("rebuilds for a new file of a project, not for one elsewhere under the directory", function()
      touch("src/Api/Api.csproj")
      local index = require("dotnet-tree.reveal").index(assert(require("dotnet-tree.tree").build(dir)))
      local rebuilt = 0
      stub(package.loaded, "neo-tree.sources.manager", {
        refresh = function()
          rebuilt = rebuilt + 1
        end,
        _for_each_state = function(_, action)
          action({ dotnet_sln = dir, dotnet_index = index })
        end,
      })
      local refresh = require("dotnet-tree.refresh")
      local function write(rel)
        refresh.on_write(dir .. "/" .. rel)
        vim.wait(30, function()
          return false
        end, 5)
        return rebuilt
      end
      assert.are.equal(0, write("README.md"))
      assert.are.equal(0, write("docs/notes.md"))
      assert.are.equal(1, write("src/Api/New.cs"))
    end)
  end)

  describe("navigate", function()
    local source, state, shown, remembered

    before_each(function()
      shown, remembered = nil, nil
      stub(package.loaded, "neo-tree.ui.renderer", {
        show_nodes = function(items)
          shown = items
        end,
      })
      local store = require("dotnet-tree.store")
      stub(store, "get", function()
        return remembered
      end)
      stub(store, "set", function()
        error("the projects of a directory are not to be remembered")
      end)
      stub(require("dotnet-tree.refresh"), "git", function() end)
      source = require("dotnet-tree")
      state = { path = dir }
    end)

    it("opens the directory, and the solution file as soon as there is one", function()
      touch("Api/Api.csproj")
      source.navigate(state)
      assert.are.equal(dir, state.dotnet_sln)
      assert.are.equal("App", shown[1].name)
      local sln = touch("App.slnx", { "<Solution>", '  <Project Path="Api/Api.csproj" />', "</Solution>" })
      source.navigate(state)
      assert.are.equal(sln, state.dotnet_sln)
      assert.are.equal("App.slnx", shown[1].name)
    end)

    it("takes the solution remembered from a directory below", function()
      touch("Api/Api.csproj")
      source.navigate(state)
      remembered = touch("sub/Other.slnx", { "<Solution />" })
      source.navigate(state)
      assert.are.equal(remembered, state.dotnet_sln)
    end)

    it("shows nothing and says why with no project either, then finds a new one", function()
      source.navigate(state)
      assert.are.same({}, shown)
      assert.is_nil(state.dotnet_sln)
      assert.is_true(said("no .sln/.slnx or project file found under " .. dir))
      touch("Api/Api.csproj")
      source.navigate(state)
      assert.are.equal(dir, state.dotnet_sln)
    end)

    local SLNX = { "<Solution>", '  <Project Path="Api/Api.csproj" />', "</Solution>" }

    it("shows the projects when the solution goes away, and the solution when it is back", function()
      touch("Api/Api.csproj")
      local sln = touch("App.slnx", SLNX)
      source.navigate(state)
      os.remove(sln)
      source.navigate(state)
      source.navigate(state)
      assert.are.equal(dir, state.dotnet_sln)
      assert.are.equal("App", shown[1].name)
      assert.are.same({ ("[dotnet-tree] %s is gone: showing %s"):format(sln, dir) }, messages)
      touch("App.slnx", SLNX)
      source.navigate(state)
      assert.are.equal(sln, state.dotnet_sln)
    end)

    it("goes to another solution when the one chosen goes away, and back to it", function()
      touch("Api/Api.csproj")
      local new = touch("App.slnx", SLNX)
      local chosen = touch("Other.slnx", SLNX)
      remembered = chosen
      source.navigate(state)
      assert.are.equal(chosen, state.dotnet_sln)
      os.remove(chosen)
      source.navigate(state)
      assert.are.equal(new, state.dotnet_sln)
      touch("Other.slnx", SLNX)
      source.navigate(state)
      assert.are.equal(chosen, state.dotnet_sln)
    end)

    it("leaves nothing of a solution that goes away with its projects", function()
      touch("Api/Api.csproj")
      local sln = touch("App.slnx", SLNX)
      source.navigate(state)
      assert.is_not_nil(state.dotnet_index)
      os.remove(sln)
      vim.fn.delete(dir .. "/Api", "rf")
      source.navigate(state)
      assert.are.same({}, shown)
      assert.is_nil(state.dotnet_sln)
      assert.is_nil(state.dotnet_index)
      assert.is_true(said("no .sln/.slnx or project file found"))
    end)

    it("keeps no index of a solution that cannot be read any more", function()
      touch("Api/Api.csproj")
      touch("App.slnx", SLNX)
      source.navigate(state)
      stub(solution, "parse", function()
        return nil, "broken"
      end)
      source.navigate(state)
      assert.is_true(said("broken"))
      assert.is_nil(state.dotnet_index)
    end)

    it("says once that a limit was hit", function()
      require("dotnet-tree.git").reset()
      stub(virtual, "MAX_DIRS", 2)
      touch("a/A.csproj")
      touch("b/B.csproj")
      source.navigate(state)
      source.navigate(state)
      assert.are.equal(1, #vim.tbl_filter(function(msg)
        return msg:find("stopped after 2 directories", 1, true) ~= nil
      end, messages))
    end)
  end)

  describe("going back from a solution below to the projects", function()
    local source, commands, offered, pick

    local function open()
      local state = { path = dir }
      source.navigate(state)
      return state
    end

    local function select(state, choice)
      pick = choice
      commands.select_solution(state)
    end

    local PROJECTS = "Projects under App/ (no solution)"

    before_each(function()
      offered, pick = nil, nil
      local state_dir = vim.fs.dirname(dir) .. "/state"
      local stdpath = vim.fn.stdpath
      stub(vim.fn, "stdpath", function(what)
        return what == "state" and state_dir or stdpath(what)
      end)
      stub(package.loaded, "neo-tree.ui.renderer", { show_nodes = function() end })
      stub(package.loaded, "neo-tree.sources.common.commands", {})
      stub(require("dotnet-tree.refresh"), "git", function() end)
      stub(vim.ui, "select", function(items, _, on_choice)
        offered = items
        on_choice(vim.tbl_contains(items, pick) and pick or nil)
      end)
      stub(package.loaded, "dotnet-tree.commands", package.loaded["dotnet-tree.commands"])
      package.loaded["dotnet-tree.commands"] = nil
      commands = require("dotnet-tree.commands")
      source = require("dotnet-tree")
      touch("Api/Api.csproj")
    end)

    it("goes to a solution and back, and reopening keeps each choice", function()
      local sln = touch("sub/Other.slnx", { "<Solution />" })
      local store = require("dotnet-tree.store")
      local state = open()
      select(state, sln)
      assert.are.same({ PROJECTS, sln }, offered)
      assert.are.equal(sln, state.dotnet_sln)
      assert.are.equal(sln, open().dotnet_sln)

      select(state, PROJECTS)
      assert.are.same({ PROJECTS, sln }, offered)
      assert.are.equal(dir, state.dotnet_sln)
      assert.is_nil(store.get(dir))
      assert.are.equal(dir, open().dotnet_sln)
    end)

    it("opens the projects when the solution remembered is gone", function()
      local sln = touch("sub/Other.slnx", { "<Solution />" })
      local state = open()
      select(state, sln)
      os.remove(sln)
      assert.are.equal(dir, open().dotnet_sln)
      -- The tree still open on it has the way back too
      select(state, PROJECTS)
      assert.are.same({ PROJECTS }, offered)
      assert.are.equal(dir, state.dotnet_sln)
      assert.is_nil(require("dotnet-tree.store").get(dir))
    end)

    it("does not undo a choice when the solution that went away is back", function()
      local lost = touch("sub/Lost.slnx", { "<Solution />" })
      local other = touch("sub/Other.slnx", { "<Solution />" })
      local state = open()
      select(state, lost)
      os.remove(lost)
      source.navigate(state)
      select(state, other)
      touch("sub/Lost.slnx", { "<Solution />" })
      source.navigate(state)
      assert.are.equal(other, state.dotnet_sln)
    end)

    it("offers no list of projects when there are none", function()
      vim.fn.delete(dir .. "/Api", "rf")
      local sln = touch("sub/Other.slnx", { "<Solution />" })
      select({ path = dir }, nil)
      assert.are.same({ sln }, offered)
    end)
  end)

  describe("commands", function()
    local commands, built, terminals, asked, navigated, chosen, nuget_opts

    local function state_on(node)
      return {
        path = dir,
        dotnet_sln = dir,
        tree = {
          get_node = function(_, id)
            if not id then
              return node
            end
          end,
        },
      }
    end

    local function root_node()
      local sln = assert(solution.parse(dir))
      return {
        name = "App",
        extra = { kind = "solution", sln = sln },
        get_parent_id = function() end,
      }
    end

    local function project_node(path)
      return {
        name = "Api",
        path = path,
        extra = { kind = "project", project = { path = path } },
        get_parent_id = function() end,
      }
    end

    before_each(function()
      built, terminals, asked, navigated, chosen, nuget_opts = {}, {}, {}, 0, nil, nil
      stub(package.loaded, "neo-tree.sources.common.commands", {})
      stub(package.loaded, "neo-tree.sources.manager", { navigate = function() end })
      stub(package.loaded, "neo-tree.ui.inputs", {
        confirm = function(message)
          table.insert(asked, message)
        end,
      })
      stub(require("dotnet-tree"), "navigate", function()
        navigated = navigated + 1
      end)
      stub(require("dotnet-tree.build"), "build", function(path, opts)
        table.insert(built, { opts.action, path })
      end)
      stub(require("dotnet-tree.terminal"), "open", function(cmd)
        table.insert(terminals, cmd)
      end)
      stub(require("dotnet-tree.nuget"), "open", function(_, opts)
        nuget_opts = opts
        return true
      end)
      stub(require("dotnet-tree.store"), "set", function(_, path)
        chosen = path
      end)
      stub(vim.ui, "input", function(opts)
        table.insert(asked, opts.prompt)
      end)
      stub(vim.ui, "select", function(items, _, on_choice)
        table.insert(asked, table.concat(items, " "))
        on_choice(items[1])
      end)
      stub(package.loaded, "dotnet-tree.commands", package.loaded["dotnet-tree.commands"])
      package.loaded["dotnet-tree.commands"] = nil
      commands = require("dotnet-tree.commands")
    end)

    it("builds and cleans the only project with ,B and ,C", function()
      local api = touch("Api/Api.csproj")
      local state = state_on(root_node())
      commands.build_solution(state)
      commands.clean_solution(state)
      assert.are.same({ { "build", api }, { "clean", api } }, built)
    end)

    it("refuses ,B and ,C over several projects", function()
      touch("Api/Api.csproj")
      touch("Lib/Lib.csproj")
      local state = state_on(root_node())
      commands.build_solution(state)
      commands.clean_solution(state)
      assert.are.same({}, built)
      assert.is_true(said("cannot build 2 projects at once without a solution file: press `,b`"))
      assert.is_true(said("cannot clean 2 projects at once without a solution file: press `,c`"))
    end)

    it("refuses a solution folder and solution items", function()
      touch("Api/Api.csproj")
      local state = state_on(root_node())
      commands.new_file(state)
      commands.add(state)
      assert.are.same({}, asked)
      assert.is_true(said("no solution file to put a solution folder in"))
      assert.is_true(said("no solution file to add items to"))
    end)

    it("refuses to remove a project, without asking", function()
      local api = touch("Api/Api.csproj")
      commands.delete(state_on(project_node(api)))
      assert.are.same({}, asked)
      assert.are.same({}, terminals)
      assert.is_true(said("cannot remove Api: there is no solution file"))
    end)

    it("says what the directory's node is when asked to rename it", function()
      touch("Api/Api.csproj")
      commands.rename(state_on(root_node()))
      assert.is_true(said("there is no solution file, and the directory is not renamed"))
    end)

    it("gives nuget.nvim the project, never the directory", function()
      local api = touch("Api/Api.csproj")
      local node = project_node(api)
      stub(vim.ui, "select", function(_, _, on_choice)
        on_choice("package")
      end)
      commands.add_package_or_reference(state_on(node))
      assert.are.equal(api, nuget_opts.solution)
      assert.are.equal(api, nuget_opts.project)
    end)

    it("offers the other projects as references", function()
      local api = touch("Api/Api.csproj")
      local lib = touch("Lib/Lib.csproj")
      stub(vim.ui, "select", function(items, _, on_choice)
        on_choice(items[1] == "package" and "reference" or items[1])
      end)
      commands.add_package_or_reference(state_on(project_node(api)))
      assert.are.same({
        "dotnet add " .. vim.fn.shellescape(api) .. " reference " .. vim.fn.shellescape(lib),
      }, terminals)
    end)

    it("says there is no other project to reference, naming no solution", function()
      local api = touch("Api/Api.csproj")
      stub(vim.ui, "select", function(_, _, on_choice)
        on_choice("reference")
      end)
      commands.add_package_or_reference(state_on(project_node(api)))
      assert.is_true(said("no other projects under " .. dir))
      assert.is_false(said("in solution"))
    end)

    it("offers with ,s the solutions below, even a single one", function()
      local sln = touch("sub/Other.slnx", { "<Solution />" })
      touch("Api/Api.csproj")
      local state = state_on(root_node())
      stub(vim.ui, "select", function(items, _, on_choice)
        table.insert(asked, table.concat(items, " | "))
        on_choice(items[2])
      end)
      commands.select_solution(state)
      assert.are.same({ "Projects under App/ (no solution) | " .. sln }, asked)
      assert.are.equal(sln, chosen)
      assert.are.equal(sln, state.dotnet_sln)
      assert.are.equal(1, navigated)
    end)

    it("says with ,s why nothing was searched, and what was left out", function()
      touch("Api/Api.csproj")
      local sln = touch("sub/Other.slnx", { "<Solution />" })
      stub(virtual, "MAX_DIRS", 2)
      commands.select_solution(state_on(root_node()))
      assert.is_true(said("no .sln/.slnx found: the search for projects stopped after 2 directories"))
      virtual.MAX_DIRS = 3
      touch("tail/x.txt")
      commands.select_solution(state_on(root_node()))
      assert.matches(sln, asked[#asked], 1, true)
      assert.is_true(said("[dotnet-tree] the search for projects stopped after 3 directories"))

      local home = vim.env.HOME
      vim.env.HOME = dir
      commands.select_solution({ path = dir })
      vim.env.HOME = home
      assert.is_true(said("no .sln/.slnx found, and projects are not searched for in the home directory"))
    end)

    it("says with ,s that there is no solution anywhere", function()
      touch("Api/Api.csproj")
      commands.select_solution(state_on(root_node()))
      assert.is_true(said("no .sln/.slnx found"))
      assert.is_nil(chosen)
    end)
  end)

  describe("checkhealth", function()
    local report

    local function check()
      report = {}
      for _, level in ipairs({ "ok", "warn", "error", "start" }) do
        stub(vim.health, level, function(msg)
          table.insert(report, level .. ": " .. msg)
        end)
      end
      stub(vim.fn, "getcwd", function()
        return dir
      end)
      stub(require("dotnet-tree.store"), "get", function() end)
      stub(package.loaded, "neo-tree", { config = { sources = { "dotnet-tree" } } })
      require("dotnet-tree.health").check()
      return table.concat(report, "\n")
    end

    it("says the tree shows the projects, and where a limit cut it", function()
      stub(virtual, "MAX_DIRS", 3)
      touch("a/A.csproj")
      touch("b/B.csproj")
      touch("c/C.csproj")
      local text = check()
      assert.matches("ok: no .sln/.slnx: the tree shows the 2 project(s) below " .. dir, text, 1, true)
      assert.matches("warn: the search for projects stopped after 3 directories", text, 1, true)
      assert.is_nil(text:find("warn: no .sln", 1, true))
    end)

    it("names a directory it could not read", function()
      touch("Api/Api.csproj")
      touch("Secret/In.csproj")
      assert(vim.uv.fs_chmod(dir .. "/Secret", 0))
      local text = check()
      assert(vim.uv.fs_chmod(dir .. "/Secret", 493))
      assert.matches("warn: the search for projects could not read " .. dir .. "/Secret", text, 1, true)
    end)

    it("names the solutions further down", function()
      local sln = touch("sub/Other.slnx", { "<Solution />" })
      touch("Api/Api.csproj")
      assert.matches("`,s` in the tree offers those below: " .. sln, check(), 1, true)
    end)

    it("warns with no project either, and in the home directory", function()
      assert.matches("warn: no .sln/.slnx or project file found under " .. dir, check(), 1, true)
      local home = vim.env.HOME
      vim.env.HOME = dir
      local text = check()
      vim.env.HOME = home
      assert.matches("not searched for in the home directory", text, 1, true)
    end)
  end)
end)
