-- Changes made on disk outside Neovim (#52), with a real neo-tree, real files
-- and real git: which ones rebuild the tree, how often, and what survives.

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
-- minimal_init may add it as a relative path, and these tests change directory
vim.opt.runtimepath:prepend(root)

-- The other specs need only plenary; this one says so when neo-tree is missing.
local function add_plugin(name)
  for _, path in ipairs({ root .. "/deps/" .. name, vim.fn.expand("~/.local/share/nvim/lazy/" .. name) }) do
    if vim.fn.isdirectory(path) == 1 then
      vim.opt.runtimepath:append(path)
      return true
    end
  end
  return false
end

if not (add_plugin("nui.nvim") and add_plugin("neo-tree.nvim")) then
  describe("changes outside Neovim", function()
    pending("needs neo-tree.nvim and nui.nvim in deps/")
  end)
  return
end

local SETTLE = 40

describe("changes outside Neovim", function()
  local dir, builds, fetches, refresh, manager
  local tree = require("dotnet-tree.tree")
  local real_build = tree.build

  local function write(rel, lines)
    local path = dir .. "/" .. rel
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    vim.fn.writefile(lines or { "x" }, path)
    return path
  end

  local function csproj(framework)
    return {
      '<Project Sdk="Microsoft.NET.Sdk">',
      framework and "<PropertyGroup><TargetFramework>" .. framework .. "</TargetFramework></PropertyGroup>" or "",
      "</Project>",
    }
  end

  local function sh(...)
    local out = vim.fn.system({ ... })
    assert.are.equal(0, vim.v.shell_error, out)
    return out
  end

  local function git(...)
    return sh("git", "-C", dir, "-c", "user.name=T", "-c", "user.email=t@example.com", ...)
  end

  local function state()
    return manager.get_state("dotnet-tree")
  end

  -- Until the check an event started is over, and the git status it asked for.
  local function wait_check()
    local done = vim.wait(10000, function()
      return not refresh._checking() and not require("dotnet-tree.git")._running(dir)
    end, 5)
    assert.is_true(done, "still checking")
  end

  -- Run a change, then the event, and return how many builds that took.
  local function after(change)
    local before = builds
    change()
    vim.api.nvim_exec_autocmds("FocusGained", {})
    wait_check()
    return builds - before
  end

  local function node(id_part)
    for id, found in pairs(state().tree.nodes.by_id) do
      if id:sub(-#id_part) == id_part then
        return found
      end
    end
  end

  local function show()
    require("neo-tree.command").execute({ source = "dotnet-tree", action = "show", dir = dir })
    wait_check()
  end

  before_each(function()
    dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    dir = vim.fs.normalize(vim.uv.fs_realpath(dir))
    write("App.slnx", { "<Solution>", '  <Project Path="Api/Api.csproj" />', "</Solution>" })
    write("Api/Api.csproj", csproj("net8.0"))
    write("Api/Program.cs")
    write("Api/Services/Users.cs")
    write(".gitignore", { "obj/", "bin/" })
    vim.cmd("cd " .. vim.fn.fnameescape(dir))

    require("neo-tree").setup({ sources = { "dotnet-tree" }, log_level = "error", log_to_file = false })
    require("dotnet-tree.git").reset()
    refresh = require("dotnet-tree.refresh")
    refresh.settle_ms = SETTLE
    manager = require("neo-tree.sources.manager")
    builds, fetches = 0, 0
    tree.build = function(...)
      builds = builds + 1
      return real_build(...)
    end
  end)

  after_each(function()
    tree.build = real_build
    vim.cmd("silent! tabonly!")
    manager._clear_state()
    vim.cmd("silent! only!")
    vim.cmd("cd " .. vim.fn.fnameescape(root))
    vim.fn.delete(dir, "rf")
  end)

  it("shows the other branch after a checkout between two clean ones, building once", function()
    git("init", "-q", "-b", "main")
    git("add", ".")
    git("commit", "-qm", "one")
    git("checkout", "-qb", "feature")
    write("Api/Feature.cs")
    write("Lib/Lib.csproj", csproj())
    write("App.slnx", {
      "<Solution>",
      '  <Project Path="Api/Api.csproj" />',
      '  <Project Path="Lib/Lib.csproj" />',
      "</Solution>",
    })
    git("add", ".")
    git("commit", "-qm", "two")
    show()
    assert.is_truthy(node("/Api/Feature.cs"))

    assert.are.equal(
      1,
      after(function()
        git("checkout", "-q", "main")
      end)
    )
    assert.is_nil(node("/Api/Feature.cs"))
    assert.is_nil(node("dotnet:proj:slnxproj:" .. dir .. "/Lib/Lib.csproj"))
    assert.are.equal(
      1,
      after(function()
        git("checkout", "-q", "feature")
      end)
    )
    assert.is_truthy(node("/Api/Feature.cs"))
    assert.is_truthy(node("dotnet:proj:slnxproj:" .. dir .. "/Lib/Lib.csproj"))
  end)

  it("reads a project again when it was edited within the same second", function()
    local path = dir .. "/Api/Api.csproj"
    vim.uv.fs_utime(path, 1700000000.1, 1700000000.1)
    show()
    assert.is_truthy(node(":net8.0"))
    assert.are.equal(
      1,
      after(function()
        write("Api/Api.csproj", csproj("net9.0")) -- the same size
        vim.uv.fs_utime(path, 1700000000.6, 1700000000.6)
      end)
    )
    assert.is_truthy(node(":net9.0"))
  end)

  it("reads a .sln and a packages file again when edited within the same second", function()
    local function edit(rel, lines, time)
      vim.uv.fs_utime(write(rel, lines), time, time)
    end
    local function sln(name)
      local line = 'Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "%s", "%s\\%s.csproj", "{%s}"'
      return { line:format(name, name, name, "11111111-1111-1111-1111-111111111111"), "EndProject" }
    end
    local function packages(version)
      return { '<Project><ItemGroup><PackageVersion Include="Pkg" Version="' .. version .. '" /></ItemGroup></Project>' }
    end
    vim.fn.delete(dir .. "/App.slnx")
    local uses_pkg = { '<Project><ItemGroup><PackageReference Include="Pkg" /></ItemGroup></Project>' }
    write("Api/Api.csproj", uses_pkg)
    write("Lib/Lib.csproj", uses_pkg)
    edit("App.sln", sln("Api"), 1700000000.1)
    edit("Directory.Packages.props", packages("1.0.0"), 1700000000.1)
    show()
    assert.is_truthy(node(":Pkg").name:find("1.0.0", 1, true))
    after(function()
      edit("Directory.Packages.props", packages("2.0.0"), 1700000000.6)
    end)
    assert.is_truthy(node(":Pkg").name:find("2.0.0", 1, true))
    assert.is_truthy(node("/Api/Program.cs"))
    after(function()
      edit("App.sln", sln("Lib"), 1700000000.6)
    end)
    assert.is_nil(node("/Api/Program.cs"))
  end)

  it("notices files created, deleted and renamed, at any level", function()
    show()
    assert.are.equal(
      1,
      after(function()
        write("Api/Services/Orders.cs")
      end)
    )
    assert.is_truthy(node("/Orders.cs"))
    assert.are.equal(
      1,
      after(function()
        vim.uv.fs_rename(dir .. "/Api/Services/Orders.cs", dir .. "/Api/Services/Carts.cs")
      end)
    )
    assert.is_nil(node("/Orders.cs"))
    assert.is_truthy(node("/Carts.cs"))
    assert.are.equal(
      1,
      after(function()
        vim.fn.delete(dir .. "/Api/Services/Carts.cs")
      end)
    )
    assert.is_nil(node("/Carts.cs"))
  end)

  it("notices a linked file that goes away and comes back, named or matched by a pattern", function()
    write("Shared/Version.cs")
    write("Common/Ids.cs")
    write("Api/Api.csproj", {
      "<Project><ItemGroup>",
      '  <Compile Include="..\\Shared\\Version.cs" />',
      '  <Compile Include="..\\Common\\*.cs" />',
      "</ItemGroup></Project>",
    })
    show()
    local version, ids = ":link:Version.cs:" .. dir .. "/Shared/Version.cs", "/Common/Ids.cs"
    assert.is_nil(node(version).extra.missing)
    assert.is_truthy(node(ids))
    -- One at a time: either is enough to build again
    after(function()
      vim.fn.delete(dir .. "/Shared/Version.cs")
    end)
    assert.is_true(node(version).extra.missing)
    after(function()
      write("Shared/Version.cs")
    end)
    assert.is_nil(node(version).extra.missing)
    after(function()
      vim.fn.delete(dir .. "/Common/Ids.cs")
    end)
    assert.is_nil(node(ids))
    after(function()
      write("Common/Ids.cs")
    end)
    assert.is_truthy(node(ids))
  end)

  it("notices a props file created, changed and deleted above the projects", function()
    write("Api/Api.csproj", csproj())
    show()
    for _, framework in ipairs({ "net8.0", "net9.0" }) do
      assert.are.equal(
        1,
        after(function()
          write("Directory.Build.props", csproj(framework))
        end)
      )
      assert.is_truthy(node(":" .. framework))
    end
    assert.are.equal(
      1,
      after(function()
        vim.fn.delete(dir .. "/Directory.Build.props")
      end)
    )
    assert.is_nil(node(":net9.0"))
  end)

  describe("to what is open", function()
    local notify, messages

    before_each(function()
      notify, messages = vim.notify, {}
      vim.notify = function(msg)
        table.insert(messages, msg)
      end
    end)

    after_each(function()
      vim.notify = notify
    end)

    local function move(from, to)
      return function()
        assert(vim.uv.fs_rename(dir .. "/" .. from, dir .. "/" .. to))
      end
    end

    local function opened()
      local sln = state().dotnet_sln
      return sln and vim.fs.basename(sln)
    end

    it("shows the projects while the solution is gone, saying so once", function()
      show()
      after(move("App.slnx", "App.bak"))
      assert.are.equal(dir, state().dotnet_sln)
      assert.is_truthy(node("/Program.cs"))
      after(function()
        write("Api/New.cs")
      end)
      after(function() end)
      assert.are.equal(1, #messages, vim.inspect(messages))
      assert.matches("App.slnx is gone", messages[1], 1, true)
      after(move("App.bak", "App.slnx"))
      assert.are.equal("App.slnx", opened())
    end)

    it("goes back to the solution from the one that stood in for it", function()
      write("Zed.slnx", { "<Solution />" })
      show()
      after(move("App.slnx", "App.bak"))
      assert.are.equal("Zed.slnx", opened())
      after(move("App.bak", "App.slnx"))
      assert.are.equal("App.slnx", opened())
    end)

    it("notices a project created where there is no solution, but no other file", function()
      vim.fn.delete(dir .. "/App.slnx")
      write("docs/a.md")
      show()
      assert.are.equal(
        1,
        after(function()
          write("Lib/Lib.csproj", csproj())
        end)
      )
      assert.is_truthy(node("/Lib/Lib.csproj"))
      assert.are.equal(
        0,
        after(function()
          write("docs/b.md")
          write("README.md")
        end)
      )
      -- In a project every file counts
      assert.are.equal(
        1,
        after(function()
          write("Lib/New.cs")
        end)
      )
      assert.is_truthy(node("/Lib/New.cs"))
    end)

    it("notices a solution created where there was none", function()
      vim.fn.delete(dir .. "/App.slnx")
      show()
      assert.are.equal(dir, state().dotnet_sln)
      after(function()
        write("New.slnx", { "<Solution>", '  <Project Path="Api/Api.csproj" />', "</Solution>" })
      end)
      assert.are.equal("New.slnx", opened())
    end)

    it("notices the first project of a directory that had nothing", function()
      vim.fn.delete(dir .. "/App.slnx")
      vim.fn.delete(dir .. "/Api", "rf")
      show()
      assert.is_nil(opened())
      after(function()
        write("Api/Api.csproj", csproj())
      end)
      assert.is_truthy(node("/Api/Api.csproj"))
    end)

    it("notices the only project coming back, and says once that it is gone", function()
      vim.fn.delete(dir .. "/App.slnx")
      show()
      after(move("Api/Api.csproj", "Api/Api.bak"))
      assert.is_nil(node("/Program.cs"))
      -- A directory more is a reason to search again, not to repeat the outcome
      assert.are.equal(
        1,
        after(function()
          write("docs/a.md")
        end)
      )
      assert.are.equal(1, #messages, vim.inspect(messages))
      require("dotnet-tree").navigate(state())
      assert.are.equal(2, #messages, "R says it again")
      after(move("Api/Api.bak", "Api/Api.csproj"))
      assert.is_truthy(node("/Program.cs"))
      after(move("Api/Api.csproj", "Api/Api.bak"))
      assert.are.equal(3, #messages, "a new outcome is said")
    end)
  end)

  it("does not build for bin and obj, created or written, nor for a file saved again", function()
    show()
    assert.are.equal(
      0,
      after(function()
        write("Api/obj/project.assets.json")
        write("Api/bin/Debug/Api.dll")
      end)
    )
    assert.are.equal(
      0,
      after(function()
        write("Api/obj/Other.cs")
      end)
    )
    -- As an editor saves: a temporary file takes the name of the old one
    assert.are.equal(
      0,
      after(function()
        write("Api/Program.cs.tmp", { "changed" })
        vim.uv.fs_rename(dir .. "/Api/Program.cs.tmp", dir .. "/Api/Program.cs")
      end)
    )
  end)

  it("asks git once, whether or not something changed on disk", function()
    show()
    local git_module = require("dotnet-tree.git")
    local real_fetch = git_module.fetch
    git_module.fetch = function(...)
      fetches = fetches + 1
      return real_fetch(...)
    end
    local built = after(function() end)
    local fetched = fetches
    local rebuilt = after(function()
      write("Api/New.cs")
    end)
    git_module.fetch = real_fetch
    assert.are.same({ 0, 1 }, { built, fetched })
    assert.are.same({ 1, 2 }, { rebuilt, fetches })
  end)

  it("does not build a closed tree until it is opened", function()
    show()
    manager.close("dotnet-tree")
    assert.are.equal(
      0,
      after(function()
        write("Api/New.cs")
      end)
    )
    show()
    assert.is_truthy(node("/New.cs"))
  end)

  it("brings the tree of another tab up to date when the tab is entered", function()
    show()
    local first = vim.api.nvim_get_current_tabpage()
    vim.cmd("tabnew")
    show()
    assert.are.equal(
      1,
      after(function()
        write("Api/New.cs")
      end)
    )
    assert.is_truthy(node("/New.cs"))

    vim.api.nvim_set_current_tabpage(first)
    assert.is_nil(node("/New.cs"))
    wait_check()
    assert.is_truthy(node("/New.cs"))

    -- A rebuild for a write in this Neovim is caught up with at once
    write("Api/Newer.cs")
    refresh.rebuild()
    vim.cmd("tabnext")
    assert.is_truthy(node("/Newer.cs"))

    -- Nothing missed any more: going back and forth builds nothing
    wait_check()
    local before = builds
    vim.cmd("tabnext")
    vim.cmd("tabnext")
    wait_check()
    assert.are.equal(before, builds)
  end)

  it("looks at another tab's tree when the tab in front has none", function()
    show()
    local first = vim.api.nvim_get_current_tabpage()
    vim.cmd("tabnew")
    assert.are.equal(
      0,
      after(function()
        write("Api/New.cs")
      end)
    )
    vim.api.nvim_set_current_tabpage(first)
    wait_check()
    assert.is_truthy(node("/New.cs"))
  end)

  it("builds once or twice for a checkout still running, and ends up to date", function()
    show()
    local before, written = builds, 0
    local timer = assert(vim.uv.new_timer())
    timer:start(
      0,
      5,
      vim.schedule_wrap(function()
        if written < 200 then
          written = written + 1
          -- Some in folders the tree does not know yet
          local folder = written % 2 == 0 and "Api" or ("Api/Burst%d"):format(written % 10)
          write(("%s/File%d.cs"):format(folder, written))
        end
      end)
    )
    vim.api.nvim_exec_autocmds("FocusGained", {})
    vim.wait(20000, function()
      return written == 200
    end, 5)
    assert.is_true(builds > before, "a checkout that takes long must not keep the old tree")
    timer:stop()
    timer:close()
    wait_check()
    assert.is_truthy(node("/File199.cs"))
    assert.is_truthy(node("/File200.cs"))
    assert.is_true(builds - before <= 3, "builds: " .. builds - before)
  end)

  it("stops when a rebuild does not settle anything", function()
    show()
    local refreshes, real_refresh = 0, manager.refresh
    manager.refresh = function()
      refreshes = refreshes + 1
    end
    after(function()
      write("Api/New.cs")
    end)
    manager.refresh = real_refresh
    assert.are.equal(1, refreshes)
  end)

  it("gives up when every rebuild finds the disk changed again", function()
    refresh.settle_ms = 4
    show()
    local counted, written = tree.build, 0
    tree.build = function(...)
      local items, err, dirs = counted(...)
      written = written + 1
      write(("Api/Again%d.cs"):format(written))
      return items, err, dirs
    end
    assert.are.equal(
      4,
      after(function()
        write("Api/New.cs")
      end)
    )
  end)

  it("keeps expanded folders, the node under the cursor and the scroll position", function()
    for i = 1, 80 do
      write(("Api/Services/S%02d.cs"):format(i))
    end
    show()
    for _, id in ipairs({ "dotnet:proj:slnxproj:" .. dir .. "/Api/Api.csproj", ":dir:" .. dir .. "/Api/Services" }) do
      node(id):expand()
    end
    require("neo-tree.ui.renderer").redraw(state())
    local win = state().winid
    local _, lnum = state().tree:get_node(node("/S60.cs"):get_id())
    vim.api.nvim_win_call(win, function()
      vim.fn.winrestview({ lnum = lnum, topline = lnum - 5 })
    end)

    assert.are.equal(
      1,
      after(function()
        write("Api/Services/A1.cs")
        write("Api/Services/A2.cs")
      end)
    )
    assert.is_true(node(":dir:" .. dir .. "/Api/Services"):is_expanded())
    local view = vim.api.nvim_win_call(win, vim.fn.winsaveview)
    assert.are.equal("S60.cs", state().tree:get_node(view.lnum).name)
    assert.are.equal(5, view.lnum - view.topline)
    assert.are_not.equal(win, vim.api.nvim_get_current_win())
  end)
end)

describe("snapshot", function()
  local snapshot = require("dotnet-tree.snapshot")

  it("counts every entry of a directory that is both listed and searched, in any order", function()
    local function projects_only(name)
      return name:match("proj$") ~= nil
    end
    local builds = {
      function(dir)
        snapshot.read_dir(dir)
        snapshot.read_dir(dir, projects_only)
      end,
      function(dir)
        snapshot.read_dir(dir, projects_only)
        return { [dir] = true }
      end,
    }
    for _, build in ipairs(builds) do
      local dir = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(dir, "p")
      local taken = snapshot.record(function()
        return build(dir)
      end)
      vim.fn.writefile({}, dir .. "/New.cs")
      assert.is_string(snapshot.diff(taken))
      vim.fn.delete(dir, "rf")
    end
  end)

  it("counts a directory given back by the build, and restores after an error", function()
    local dir = vim.fs.normalize(vim.fn.tempname())
    vim.fn.mkdir(dir, "p")
    local taken = snapshot.record(function()
      return { [dir] = true }
    end)
    assert.is_nil(snapshot.diff(taken))
    vim.fn.writefile({}, dir .. "/New.cs")
    assert.matches("^" .. vim.pesc(dir) .. "@", snapshot.diff(taken))

    assert.has_error(function()
      snapshot.record(function()
        error("broken build")
      end)
    end)
    -- Outside a build every question goes to the disk
    assert.is_nil(snapshot.stamp(dir .. "/Later.cs"))
    vim.fn.writefile({}, dir .. "/Later.cs")
    assert.is_string(snapshot.stamp(dir .. "/Later.cs"))
    vim.fn.delete(dir, "rf")
  end)
end)
