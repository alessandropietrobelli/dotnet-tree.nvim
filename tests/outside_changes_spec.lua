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

  it("notices the solution going away and coming back", function()
    show()
    local notify = vim.notify
    vim.notify = function() end
    after(function()
      vim.uv.fs_rename(dir .. "/App.slnx", dir .. "/App.bak")
    end)
    vim.notify = notify
    assert.is_nil(node("/Program.cs"))
    after(function()
      vim.uv.fs_rename(dir .. "/App.bak", dir .. "/App.slnx")
    end)
    assert.is_truthy(node("/Program.cs"))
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
