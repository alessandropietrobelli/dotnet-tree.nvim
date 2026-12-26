-- Renaming, moving, copying and deleting from the tree (#50).

local edit = require("dotnet-tree.solution_edit")
local solution = require("dotnet-tree.parser.solution")

local FOLDER = "2150E333-8FDC-42A3-9474-1A3956D46DE8"

local function tempdir()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  return vim.uv.fs_realpath(dir)
end

local function write(path, text)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  local f = assert(io.open(path, "wb"))
  f:write(text)
  f:close()
  return path
end

local function bytes(path)
  local f = assert(io.open(path, "rb"))
  local content = f:read("*a")
  f:close()
  return content
end

local function display_of(path)
  return vim.fn.fnamemodify(path, ":~:.")
end

local function parse(path)
  solution.invalidate(path)
  return assert(solution.parse(path))
end

local function folder_named(sln, name)
  for _, entry in ipairs(sln.projects) do
    if entry.kind == "folder" and entry.name == name then
      return entry
    end
  end
end

local function items_of(folder)
  return vim.tbl_map(function(item)
    return item.path
  end, folder.solution_items)
end

local function sln_text(eol)
  return table.concat({
    ('Project("{%s}") = "build", "build", "{C8AD7A75-9928-4BAD-BD6E-305447D64F04}"'):format(FOLDER),
    "\tProjectSection(SolutionItems) = preProject",
    "\t\tbuild\\build.cake = build\\build.cake",
    "\t\tbuild\\version.props = build\\version.props",
    "\tEndProjectSection",
    "EndProject",
    "Global",
    "EndGlobal",
    "",
  }, eol)
end

local SLNX = table.concat({
  "<Solution>",
  '  <Folder Name="/build/">',
  '    <File Path="build/build.cake" />',
  '    <File Path="build/version.props" />',
  "  </Folder>",
  "</Solution>",
  "",
}, "\n")

describe("solution items renamed or taken off", function()
  for _, case in ipairs({
    { name = "All.sln", text = sln_text("\r\n") },
    { name = "All.slnx", text = SLNX },
  }) do
    it("takes an item off its folder in " .. case.name .. ", leaving the others and the file", function()
      local dir = tempdir()
      local path = write(dir .. "/" .. case.name, case.text)
      local cake = write(dir .. "/build/build.cake", "x")
      local build = folder_named(parse(path), "build")
      assert.is_true(edit.remove_item(path, build, cake))
      assert.are.same({ dir .. "/build/version.props" }, items_of(folder_named(parse(path), "build")))
      assert.are.equal(1, vim.fn.filereadable(cake))
      assert.is_nil(bytes(path):find("build.cake", 1, true))
      if case.name:match("sln$") then
        assert.is_nil(bytes(path):gsub("\r\n", ""):find("\n"), "CRLF kept")
      end
    end)

    it("writes an item's new path in " .. case.name, function()
      local dir = tempdir()
      local path = write(dir .. "/" .. case.name, case.text)
      local build = folder_named(parse(path), "build")
      local new = write(dir .. "/eng/build.cake", "x")
      assert.is_true(edit.rename_item(path, build, dir .. "/build/build.cake", new))
      assert.are.same({ new, dir .. "/build/version.props" }, items_of(folder_named(parse(path), "build")))
    end)

    it("says when the item is not listed in " .. case.name, function()
      local dir = tempdir()
      local path = write(dir .. "/" .. case.name, case.text)
      local before = bytes(path)
      local ok, err = edit.remove_item(path, folder_named(parse(path), "build"), dir .. "/build/other.txt")
      assert.is_nil(ok)
      assert.matches("not listed in build", err, 1, true)
      assert.are.equal(before, bytes(path))
    end)
  end
end)

describe("lsp_files", function()
  local lsp_files = require("dotnet-tree.lsp_files")
  local saved, requests, notifications, applied

  local function stub(tbl, key, value)
    table.insert(saved, { tbl = tbl, key = key, value = tbl[key] })
    tbl[key] = value
  end

  -- `answer` is what request_sync returns: a response, or a function giving
  -- its values (nil and a reason, or an error)
  local function client(name, capabilities, answer)
    -- Before Neovim 0.11 a client's functions are called without the client
    local function callable(fn)
      return vim.fn.has("nvim-0.11") == 1 and fn or function(...)
        return fn(nil, ...)
      end
    end
    return {
      name = name,
      offset_encoding = "utf-16",
      server_capabilities = { workspace = { fileOperations = capabilities } },
      request_sync = callable(function(_, method, params)
        table.insert(requests, { name = name, method = method, params = params })
        if type(answer) == "function" then
          return answer()
        end
        return answer
      end),
      notify = callable(function(_, method, params)
        table.insert(notifications, { name = name, method = method, params = params })
        return true
      end),
    }
  end

  local function edit_of(...)
    local changes = {}
    for _, path in ipairs({ ... }) do
      changes[vim.uri_from_fname(path)] = { { newText = "x", range = {} } }
    end
    return { result = { changes = changes } }
  end

  local messages

  before_each(function()
    saved, requests, notifications, applied, messages = {}, {}, {}, {}, {}
    stub(vim.lsp.util, "apply_workspace_edit", function(e)
      table.insert(applied, e)
    end)
    stub(vim, "notify", function(msg)
      table.insert(messages, msg)
    end)
  end)

  after_each(function()
    for i = #saved, 1, -1 do
      saved[i].tbl[saved[i].key] = saved[i].value
    end
    package.loaded["lsp-file-operations"] = nil
  end)

  local CS = { filters = { { pattern = { glob = "**/*.cs", matches = "file" } } } }

  it("asks the servers that want to know, applies their edits, and tells them after", function()
    local answer = edit_of("/src/Api/Foo.cs", "/src/Api/Uses.cs")
    stub(vim.lsp, "get_clients", function()
      return {
        client("roslyn", { willRename = CS, didRename = CS }, answer),
        client("other", {}, nil),
      }
    end)
    local edits = lsp_files.will_rename("/src/Api/Foo.cs", "/src/Api/Bar.cs")
    lsp_files.did_rename("/src/Api/Foo.cs", "/src/Api/Bar.cs")
    assert.are.same({ servers = { "roslyn" }, files = 2 }, edits)
    assert.are.equal(1, #requests)
    assert.are.equal("workspace/willRenameFiles", requests[1].method)
    assert.are.equal(vim.uri_from_fname("/src/Api/Bar.cs"), requests[1].params.files[1].newUri)
    assert.are.same({ answer.result }, applied)
    assert.are.same(
      { "workspace/didRenameFiles" },
      vim.tbl_map(function(n)
        return n.method
      end, notifications)
    )
  end)

  it("asks nothing about a file its filters leave out", function()
    stub(vim.lsp, "get_clients", function()
      return { client("roslyn", { willRename = CS }, {}) }
    end)
    assert.are.same({ servers = {}, files = 0 }, lsp_files.will_rename("/src/Api/appsettings.json", "/src/Api/a.json"))
    assert.are.same({}, requests)
  end)

  it("asks about a folder only a server matching folders", function()
    local folder = vim.fn.tempname()
    vim.fn.mkdir(folder, "p")
    local FOLDERS = { filters = { { pattern = { glob = "**", matches = "folder" } } } }
    stub(vim.lsp, "get_clients", function()
      return { client("folders", { willRename = FOLDERS }, edit_of("/x.cs")), client("files", { willRename = CS }, {}) }
    end)
    lsp_files.will_rename(folder, folder .. "-new")
    assert.are.same(
      { "folders" },
      vim.tbl_map(function(r)
        return r.name
      end, requests)
    )
    vim.fn.delete(folder, "rf")
  end)

  it("counts no edits from an answer that changes nothing", function()
    stub(vim.lsp, "get_clients", function()
      return { client("roslyn", { willRename = CS }, { result = { changes = {} } }) }
    end)
    assert.are.same({ servers = {}, files = 0 }, lsp_files.will_rename("/a/Foo.cs", "/a/Bar.cs"))
    assert.are.same({}, applied)
  end)

  it("says why a server was not heard, and goes on with the others", function()
    stub(vim.lsp, "get_clients", function()
      return {
        client("slow", { willRename = CS }, function()
          return nil, "timeout"
        end),
        client("refusing", { willRename = CS }, { err = { message = "boom" } }),
        client("broken", { willRename = CS }, function()
          error("crashed")
        end),
        client("good", { willRename = CS }, edit_of("/a/Foo.cs")),
      }
    end)
    local edits = lsp_files.will_rename("/a/Foo.cs", "/a/Bar.cs")
    assert.are.same({ "good" }, edits.servers)
    local text = table.concat(messages, "\n")
    assert.matches("slow was not asked about renaming Foo.cs: it did not answer in time", text, 1, true)
    assert.matches("refusing refused renaming Foo.cs: boom", text, 1, true)
    assert.matches("broken failed on renaming Foo.cs", text, 1, true)
  end)

  it("stops when the edits cannot be applied", function()
    stub(vim.lsp.util, "apply_workspace_edit", function()
      error("bad range")
    end)
    stub(vim.lsp, "get_clients", function()
      return { client("roslyn", { willRename = CS }, edit_of("/a/Foo.cs")) }
    end)
    local edits = lsp_files.will_rename("/a/Foo.cs", "/a/Bar.cs")
    assert.matches("roslyn's edits for renaming Foo.cs could not be applied", edits.err, 1, true)
  end)

  -- That plugin listens to neo-tree's events and would apply the same edits
  it("steps aside when nvim-lsp-file-operations is loaded", function()
    package.loaded["lsp-file-operations"] = {}
    stub(vim.lsp, "get_clients", function()
      return { client("roslyn", { willRename = CS, didRename = CS }, {}) }
    end)
    lsp_files.will_rename("/src/Api/Foo.cs", "/src/Api/Bar.cs")
    lsp_files.did_rename("/src/Api/Foo.cs", "/src/Api/Bar.cs")
    assert.are.same({}, requests)
    assert.are.same({}, notifications)
  end)
end)

-- The keys through commands.lua, with neo-tree's file operations standing in
-- by doing the same on disk
describe("file operations from the tree", function()
  local commands, saved, inputs, confirms, messages, terminals, lsp_calls, focused
  local dir, project, sln_path

  local function stub(tbl, key, value)
    table.insert(saved, { tbl = tbl, key = key, value = tbl[key] })
    tbl[key] = value
  end

  -- A state whose cursor is on `node`, inside the project node
  local function state_on(node)
    local project_node = {
      name = "Api",
      extra = { kind = "project", project = { path = project } },
      get_parent_id = function() end,
    }
    node.get_parent_id = node.get_parent_id or function()
      return "project"
    end
    return {
      dotnet_sln = sln_path,
      path = dir,
      tree = {
        get_node = function(_, id)
          if id == "project" then
            return project_node
          end
          return id and nil or node
        end,
      },
    }
  end

  local function said(text)
    for _, m in ipairs(messages) do
      if m:find(text, 1, true) then
        return true
      end
    end
    return false
  end

  before_each(function()
    saved, inputs, confirms, messages, terminals, lsp_calls, focused = {}, {}, {}, {}, {}, {}, {}
    dir = tempdir()
    project = write(dir .. "/src/Api/Api.csproj", "<Project />")
    write(dir .. "/src/Api/Foo.cs", "class Foo {}")
    sln_path = write(dir .. "/All.sln", sln_text("\n"))
    write(dir .. "/build/build.cake", "x")

    package.loaded["neo-tree.sources.common.commands"] = {}
    package.loaded["neo-tree.sources.manager"] = {
      navigate = function(_, _, _, callback)
        callback()
      end,
    }
    package.loaded["neo-tree.ui.inputs"] = {
      confirm = function(message, cb)
        table.insert(confirms, message)
        cb(true)
      end,
    }
    package.loaded["neo-tree.sources.filesystem.lib.fs_actions"] = {
      move_node = function(src, dest, cb)
        vim.fn.mkdir(vim.fn.fnamemodify(dest, ":h"), "p")
        assert(vim.uv.fs_rename(src, dest))
        cb(src, dest)
      end,
      copy_node = function(src, dest, cb)
        assert(vim.uv.fs_copyfile(src, dest))
        cb(src, dest)
      end,
      delete_node = function(path, cb)
        table.insert(confirms, "delete " .. path)
        vim.fn.delete(path, "rf")
        cb(path)
      end,
      create_node = function(in_dir, cb, root)
        local name = table.remove(inputs, 1)
        local dest = root .. "/" .. name
        if name:sub(-1) == "/" then
          vim.fn.mkdir(dest, "p")
        else
          write(dest, "")
        end
        cb(in_dir .. "/" .. name)
      end,
      create_directory = function(in_dir, cb, root)
        local name = table.remove(inputs, 1)
        vim.fn.mkdir(root .. "/" .. name, "p")
        cb(in_dir .. "/" .. name)
      end,
    }
    package.loaded["dotnet-tree.lsp_files"] = {
      will_rename = function(src, dest)
        table.insert(lsp_calls, { "will", src, dest })
        return { servers = { "roslyn" }, files = 2 }
      end,
      did_rename = function(src, dest)
        table.insert(lsp_calls, { "did", src, dest })
      end,
    }
    package.loaded["dotnet-tree.commands"] = nil
    stub(require("dotnet-tree.terminal"), "open", function(cmd, label)
      table.insert(terminals, { cmd = cmd, label = label })
    end)
    stub(require("dotnet-tree.reveal"), "focus", function(_, id)
      table.insert(focused, id)
    end)
    stub(vim.ui, "input", function(_, on_confirm)
      on_confirm(table.remove(inputs, 1))
    end)
    stub(vim, "notify", function(msg)
      table.insert(messages, msg)
    end)
    commands = require("dotnet-tree.commands")
  end)

  after_each(function()
    for i = #saved, 1, -1 do
      saved[i].tbl[saved[i].key] = saved[i].value
    end
    for _, name in ipairs({
      "neo-tree.sources.common.commands",
      "neo-tree.sources.manager",
      "neo-tree.ui.inputs",
      "neo-tree.sources.filesystem.lib.fs_actions",
      "dotnet-tree.lsp_files",
      "dotnet-tree.commands",
    }) do
      package.loaded[name] = nil
    end
    vim.fn.delete(dir, "rf")
  end)

  local function file(path)
    return {
      name = vim.fn.fnamemodify(path, ":t"),
      path = path,
      extra = { kind = "file" },
      get_parent_id = function()
        return "project"
      end,
    }
  end

  it("renames a file, telling the language servers before and after", function()
    inputs = { "Bar.cs" }
    commands.rename(state_on(file(dir .. "/src/Api/Foo.cs")))
    assert.are.equal(1, vim.fn.filereadable(dir .. "/src/Api/Bar.cs"))
    assert.are.same({
      { "will", dir .. "/src/Api/Foo.cs", dir .. "/src/Api/Bar.cs" },
      { "did", dir .. "/src/Api/Foo.cs", dir .. "/src/Api/Bar.cs" },
    }, lsp_calls)
    assert.is_true(said("2 files edited by roslyn, not saved yet: :wa"))
    assert.is_true(said("renamed Foo.cs to Bar.cs ("), "names only, within one folder")
  end)

  it("refuses a rename over another file, or to a path", function()
    write(dir .. "/src/Api/Bar.cs", "")
    inputs = { "Bar.cs" }
    commands.rename(state_on(file(dir .. "/src/Api/Foo.cs")))
    inputs = { "../Foo.cs" }
    commands.rename(state_on(file(dir .. "/src/Api/Foo.cs")))
    assert.are.equal(1, vim.fn.filereadable(dir .. "/src/Api/Foo.cs"))
    assert.is_true(said("already exists"))
    assert.is_true(said("`m` moves"))
    assert.are.same({}, lsp_calls)
  end)

  it("moves a file into a folder, keeping its name", function()
    vim.fn.mkdir(dir .. "/src/Api/Models", "p")
    inputs = { dir .. "/src/Api/Models/" }
    commands.move(state_on(file(dir .. "/src/Api/Foo.cs")))
    assert.are.equal(1, vim.fn.filereadable(dir .. "/src/Api/Models/Foo.cs"))
  end)

  it("copies and pastes into the folder under the cursor, and cut moves", function()
    vim.fn.mkdir(dir .. "/src/Api/Models", "p")
    local models = { name = "Models", path = dir .. "/src/Api/Models", extra = { kind = "folder" } }
    commands.copy_to_clipboard(state_on(file(dir .. "/src/Api/Foo.cs")))
    local state = state_on(models)
    state.dotnet_clipboard = nil
    commands.paste_from_clipboard(state)
    assert.is_true(said("nothing to paste"))
    local copied = state_on(file(dir .. "/src/Api/Foo.cs"))
    commands.copy_to_clipboard(copied)
    local target = state_on(models)
    target.dotnet_clipboard = copied.dotnet_clipboard
    commands.paste_from_clipboard(target)
    assert.are.equal(1, vim.fn.filereadable(dir .. "/src/Api/Foo.cs"))
    assert.are.equal(1, vim.fn.filereadable(dir .. "/src/Api/Models/Foo.cs"))
    write(dir .. "/src/Api/Baz.cs", "")
    local cut = state_on(file(dir .. "/src/Api/Baz.cs"))
    commands.cut_to_clipboard(cut)
    target.dotnet_clipboard = cut.dotnet_clipboard
    commands.paste_from_clipboard(target)
    assert.are.equal(0, vim.fn.filereadable(dir .. "/src/Api/Baz.cs"))
    assert.are.equal(1, vim.fn.filereadable(dir .. "/src/Api/Models/Baz.cs"))
    assert.is_nil(target.dotnet_clipboard, "a cut is pasted once")
  end)

  it("creates a folder in a project", function()
    inputs = { "Services" }
    commands.add_directory(state_on({ name = "Api", extra = { kind = "project", project = { path = project } } }))
    assert.are.equal(1, vim.fn.isdirectory(dir .. "/src/Api/Services"))
  end)

  it("deletes a file of a project", function()
    commands.delete(state_on(file(dir .. "/src/Api/Foo.cs")))
    assert.are.equal(0, vim.fn.filereadable(dir .. "/src/Api/Foo.cs"))
  end)

  it("takes a solution item off its folder, keeping the file, and moves it with the solution", function()
    local build = folder_named(parse(sln_path), "build")
    local cake = dir .. "/build/build.cake"
    local item = { name = "build.cake", path = cake, extra = { kind = "file", sln_folder = build.guid } }
    inputs = { "make.cake" }
    commands.rename(state_on(item))
    assert.are.same(
      { dir .. "/build/make.cake", dir .. "/build/version.props" },
      items_of(folder_named(parse(sln_path), "build"))
    )
    item.path = dir .. "/build/make.cake"
    commands.delete(state_on(item))
    assert.are.same({ dir .. "/build/version.props" }, items_of(folder_named(parse(sln_path), "build")))
    assert.are.equal(1, vim.fn.filereadable(dir .. "/build/make.cake"))
    assert.matches("The file stays on disk", confirms[1], 1, true)
  end)

  it("removes a package, a reference and a project with dotnet, after asking", function()
    local package = { name = "Serilog", extra = { kind = "package", package = { name = "Serilog" } } }
    local reference = { name = "Core", path = dir .. "/src/Core/Core.csproj", extra = { kind = "project_reference" } }
    local project_node = {
      name = "Api",
      extra = { kind = "project", project = { path = project } },
      get_parent_id = function() end,
    }
    commands.delete(state_on(package))
    commands.delete(state_on(reference))
    local state = state_on(project_node)
    state.tree.get_node = function()
      return project_node
    end
    commands.delete(state)
    assert.are.same(
      {
        "dotnet remove " .. vim.fn.shellescape(project) .. " package " .. vim.fn.shellescape("Serilog"),
        "dotnet remove " .. vim.fn.shellescape(project) .. " reference " .. vim.fn.shellescape(reference.path),
        "dotnet sln " .. vim.fn.shellescape(sln_path) .. " remove " .. vim.fn.shellescape(project),
      },
      vim.tbl_map(function(t)
        return t.cmd
      end, terminals)
    )
    assert.are.equal(3, #confirms)
    assert.matches("files stay on disk", confirms[3], 1, true)
  end)

  it("does nothing a confirmation turns down", function()
    package.loaded["neo-tree.ui.inputs"].confirm = function(_, cb)
      cb(false)
    end
    commands.delete(state_on({ name = "Serilog", extra = { kind = "package", package = { name = "Serilog" } } }))
    assert.are.same({}, terminals)
  end)

  it("refuses what has nothing on disk, with the reason", function()
    for _, node in ipairs({
      { name = "Serilog", extra = { kind = "package", package = { name = "Serilog" } } },
      { name = "Packages", extra = { kind = "packages" } },
      { name = "build", extra = { kind = "sln_folder", guid = "X" } },
      { name = "All.sln", extra = { kind = "solution" } },
      file(project),
    }) do
      commands.rename(state_on(node))
    end
    assert.is_true(said("cannot rename Serilog: a package is not a file"))
    assert.is_true(said("cannot rename Packages: this groups the packages"))
    assert.is_true(said("cannot rename build: a solution folder only exists"))
    assert.is_true(said("cannot rename All.sln: the solution file"))
    assert.is_true(said("cannot rename Api.csproj: the project file goes with its project"))
    commands.delete(state_on({ name = "Packages", extra = { kind = "packages" } }))
    assert.is_true(said("cannot delete Packages"))
    assert.are.same({}, terminals)
  end)

  -- A linked file belongs to whoever else uses it, and a folder of link paths
  -- is nowhere on disk
  describe("on a link", function()
    local linked, folder, shared

    before_each(function()
      shared = write(dir .. "/src/Shared/V.cs", "")
      linked = { name = "V.cs", path = shared, type = "file", extra = { kind = "linked_file" } }
      folder = { name = "Props", type = "directory", extra = { kind = "link_folder" } }
    end)

    it("refuses every operation on the file, and leaves it where it is", function()
      for _, op in ipairs({ "rename", "rename_basename", "move", "copy", "copy_to_clipboard", "cut_to_clipboard" }) do
        messages, inputs = {}, { dir .. "/src/Api/W.cs" }
        local state = state_on(linked)
        commands[op](state)
        assert.is_true(said("V.cs: it is a link to " .. display_of(shared) .. ", which other projects may use"), op)
        assert.is_nil(state.dotnet_clipboard, op)
        messages = {}
        commands[op](state_on(folder))
        assert.is_true(said("Props: this folder is not on disk"), op)
      end
      commands.delete(state_on(linked))
      commands.delete_visual(state_on(linked), { linked, file(dir .. "/src/Api/Foo.cs") })
      assert.are.same({}, confirms)
      assert.are.equal(1, vim.fn.filereadable(shared))
      assert.are.equal(1, vim.fn.filereadable(dir .. "/src/Api/Foo.cs"))
    end)

    it("creates and pastes nothing there", function()
      stub(vim.ui, "select", function()
        error("asked for a type")
      end)
      local copied = state_on(file(dir .. "/src/Api/Foo.cs"))
      commands.copy_to_clipboard(copied)
      for node, reason in pairs({ [linked] = "V.cs is a link to a file", [folder] = "Props is not on disk" }) do
        for _, op in ipairs({ "add", "add_directory", "new_file", "paste_from_clipboard" }) do
          messages, inputs = {}, { "New" }
          local state = state_on(node)
          state.dotnet_clipboard = copied.dotnet_clipboard
          commands[op](state)
          assert.is_true(said(reason), op)
        end
      end
      assert.are.same({ "V.cs" }, vim.fn.readdir(dir .. "/src/Shared"))
      assert.are.same({ "Api.csproj", "Foo.cs" }, vim.fn.readdir(dir .. "/src/Api"))
    end)

    it("opens the file, unless it is not there", function()
      local opened = {}
      package.loaded["neo-tree.sources.common.commands"] = {
        open = function()
          table.insert(opened, "open")
        end,
        open_split = function()
          table.insert(opened, "split")
        end,
      }
      package.loaded["dotnet-tree.commands"] = nil
      commands = require("dotnet-tree.commands")
      commands.open(state_on(linked))
      commands.open_split(state_on(linked))
      assert.are.same({ "open", "split" }, opened)
      os.remove(shared)
      commands.open(state_on(linked))
      assert.is_true(said("which is not there"))
      messages = {}
      commands.open_split(state_on(linked))
      assert.is_true(said("which is not there"))
      assert.are.same({ "open", "split" }, opened)
    end)
  end)

  describe("on a file with others nested under it", function()
    local parent, code, style

    before_each(function()
      parent = file(write(dir .. "/src/Api/Pages/M.razor", ""))
      code = file(write(dir .. "/src/Api/Pages/M.razor.cs", ""))
      style = file(write(dir .. "/src/Api/Pages/M.razor.css", ""))
      parent.extra.nested = { code.path, style.path }
    end)

    local function pages()
      return vim.fn.readdir(dir .. "/src/Api/Pages")
    end

    it("renames and moves it alone, and says which files stay", function()
      inputs = { "N.razor" }
      commands.rename(state_on(parent))
      assert.are.same({ "M.razor.cs", "M.razor.css", "N.razor" }, pages())
      assert.is_true(said("not saved yet: :wa); nested files stay: M.razor.cs, M.razor.css"))
      messages, inputs = {}, { "O.css" }
      commands.rename(state_on(style))
      assert.is_false(said("nested files stay"))
    end)

    it("deletes it alone, and says which files stay before it does", function()
      commands.delete(state_on(parent))
      assert.are.equal("Delete M.razor? The nested files stay: M.razor.cs, M.razor.css.", confirms[1])
      assert.are.same({ "M.razor.cs", "M.razor.css" }, pages())
      package.loaded["neo-tree.ui.inputs"].confirm = function(_, cb)
        cb(false)
      end
      code.extra.nested = { style.path }
      commands.delete(state_on(code))
      assert.are.same({ "M.razor.cs", "M.razor.css" }, pages())
    end)

    it("takes from a selection only what is selected, and names the rest", function()
      commands.delete_visual(state_on(parent), { parent, code })
      assert.are.equal("Delete M.razor, M.razor.cs? The nested files stay: M.razor.css.", confirms[1])
      assert.are.same({ "M.razor.css" }, pages())
    end)

    it("does not say a file stays that the same paste moves", function()
      local state = state_on(parent)
      commands.cut_to_clipboard_visual(state, { parent, code, style })
      state.tree = state_on({ name = "Api", extra = { kind = "project", project = { path = project } } }).tree
      commands.paste_from_clipboard(state)
      assert.are.same({}, pages())
      assert.is_false(said("nested files stay"))
    end)

    it("does not say a file stays that went after the parent was cut", function()
      local state = state_on(parent)
      commands.cut_to_clipboard(state)
      vim.fn.delete(code.path)
      state.tree = state_on({ name = "Api", extra = { kind = "project", project = { path = project } } }).tree
      commands.paste_from_clipboard(state)
      assert.is_true(said("nested files stay: M.razor.css"))
    end)

    it("asks once before it deletes", function()
      local fs_actions, noconfirm = package.loaded["neo-tree.sources.filesystem.lib.fs_actions"], nil
      fs_actions.delete_node = function(_, _, given)
        noconfirm = given
      end
      commands.delete(state_on(parent))
      assert.are.equal(1, #confirms)
      assert.is_true(noconfirm)
    end)

    it("counts them when they are many", function()
      parent.extra.nested = vim.tbl_map(function(name)
        return write(dir .. "/src/Api/" .. name, "")
      end, { "1", "2", "3", "4" })
      commands.delete(state_on(parent))
      assert.matches("stay: 1, 2, 2 more.", confirms[1], 1, true)
    end)

    it("creates and pastes beside a nested file", function()
      inputs = { "New.cs", "Sub" }
      code.get_parent_id = function()
        return "parent"
      end
      commands.add(state_on(code))
      commands.add_directory(state_on(code))
      local state = state_on(code)
      state.dotnet_clipboard = { action = "copy", targets = { { path = dir .. "/src/Api/Foo.cs" } } }
      commands.paste_from_clipboard(state)
      assert.are.same({ "Foo.cs", "M.razor", "M.razor.cs", "M.razor.css", "New.cs", "Sub" }, pages())
    end)
  end)

  describe("on a file another project links", function()
    before_each(function()
      write(
        dir .. "/src/Web/Web.csproj",
        '<Project><ItemGroup><Compile Include="..\\Api\\Foo.cs"/></ItemGroup></Project>'
      )
      write(
        dir .. "/src/Job/Job.csproj",
        '<Project><ItemGroup><Compile Include="..\\Api\\Models\\*.cs"/></ItemGroup></Project>'
      )
      write(dir .. "/src/Api/Models/M.cs", "")
      sln_path = write(
        dir .. "/All.slnx",
        '<Solution><Project Path="src/Api/Api.csproj"/><Project Path="src/Web/Web.csproj"/>'
          .. '<Project Path="src/Job/Job.csproj"/></Solution>'
      )
    end)

    it("warns when it is renamed, moved or deleted, naming the projects", function()
      inputs = { "Bar.cs" }
      commands.rename(state_on(file(dir .. "/src/Api/Foo.cs")))
      assert.is_true(said("Foo.cs is linked in Web.csproj: update the old path there"))
      assert.is_false(said("Job.csproj"))
      write(dir .. "/src/Api/Foo.cs", "")
      messages = {}
      commands.delete(state_on(file(dir .. "/src/Api/Foo.cs")))
      assert.is_true(said("Foo.cs is linked in Web.csproj"))
      write(dir .. "/src/Api/Foo.cs", "")
      messages = {}
      commands.delete_visual(state_on(file(dir .. "/src/Api/Foo.cs")), { file(dir .. "/src/Api/Foo.cs") })
      assert.is_true(said("Foo.cs is linked in Web.csproj"))
    end)

    it("warns for a pattern only when the file leaves it, and for a folder", function()
      inputs = { "N.cs" }
      commands.rename(state_on(file(dir .. "/src/Api/Models/M.cs")))
      assert.is_false(said("linked in"))
      inputs = { dir .. "/src/Api/N.cs" }
      commands.move(state_on(file(dir .. "/src/Api/Models/N.cs")))
      assert.is_true(said("N.cs was linked in Job.csproj by a pattern"))
      messages, inputs = {}, { "Entities" }
      commands.rename(state_on({ name = "Models", path = dir .. "/src/Api/Models", extra = { kind = "folder" } }))
      assert.is_true(said("Models is linked in Job.csproj"))
    end)

    it("looks for what a folder held before it goes", function()
      write(
        dir .. "/src/Job/Job.csproj",
        '<Project><ItemGroup><Compile Include="..\\Api\\**\\*.cs"/></ItemGroup></Project>'
      )
      write(dir .. "/src/Api/Docs/x.md", "")
      local function folder(name)
        return { name = name, path = dir .. "/src/Api/" .. name, extra = { kind = "folder" } }
      end
      commands.delete(state_on(folder("Docs")))
      assert.is_false(said("linked in"))
      commands.delete(state_on(folder("Models")))
      assert.is_true(said("Models was linked in Job.csproj by a pattern"))
      messages = {}
      write(dir .. "/src/Api/Models/M.cs", "")
      commands.delete_visual(state_on(folder("Models")), { folder("Models") })
      assert.is_true(said("Models was linked in Job.csproj by a pattern"))
      write(dir .. "/src/Api/Models/M.cs", "")
      messages, inputs = {}, { dir .. "/src/Models" }
      commands.move(state_on(folder("Models")))
      assert.is_true(said("Models was linked in Job.csproj by a pattern"))
    end)
  end)

  it("adds a file of any kind with a, or a folder when the name ends in /", function()
    inputs = { "appsettings.Development.json" }
    commands.add(state_on(file(dir .. "/src/Api/Foo.cs")))
    inputs = { "Views/" }
    commands.add(state_on({ name = "Api", extra = { kind = "project", project = { path = project } } }))
    assert.are.equal(1, vim.fn.filereadable(dir .. "/src/Api/appsettings.Development.json"))
    assert.are.equal(1, vim.fn.isdirectory(dir .. "/src/Api/Views"))
  end)

  it("adds a package or a reference with a on their groups, as ,a does", function()
    local offered
    stub(vim.ui, "select", function(items)
      offered = items
    end)
    local called = {}
    stub(require("dotnet-tree.nuget"), "open", function(kind)
      table.insert(called, kind)
      return true
    end)
    commands.add(state_on({ name = "Packages", extra = { kind = "packages" } }))
    assert.are.same({ "packages" }, called)
    commands.add_package_or_reference(state_on(file(dir .. "/src/Api/Foo.cs")))
    assert.are.same({ "package", "reference" }, offered)
  end)

  it("renames keeping the extension with b, and copies to a path with c", function()
    inputs = { "Bar" }
    commands.rename_basename(state_on(file(dir .. "/src/Api/Foo.cs")))
    assert.are.equal(1, vim.fn.filereadable(dir .. "/src/Api/Bar.cs"))
    vim.fn.mkdir(dir .. "/src/Api/Models", "p")
    inputs = { dir .. "/src/Api/Models/" }
    commands.copy(state_on(file(dir .. "/src/Api/Bar.cs")))
    assert.are.equal(1, vim.fn.filereadable(dir .. "/src/Api/Bar.cs"))
    assert.are.equal(1, vim.fn.filereadable(dir .. "/src/Api/Models/Bar.cs"))
    inputs = { dir .. "/src/Api/Models/" }
    commands.copy(state_on(file(dir .. "/src/Api/Bar.cs")))
    assert.is_true(said("already exists"))
  end)

  -- A selection: files and folders of projects only, with one question
  it("deletes a selection of files and folders after one question", function()
    vim.fn.mkdir(dir .. "/src/Api/Old", "p")
    write(dir .. "/src/Api/Old.cs", "")
    commands.delete_visual(state_on(file(dir .. "/src/Api/Foo.cs")), {
      file(dir .. "/src/Api/Foo.cs"),
      file(dir .. "/src/Api/Old.cs"),
      {
        name = "Old",
        path = dir .. "/src/Api/Old",
        extra = { kind = "folder" },
        get_parent_id = function()
          return "project"
        end,
      },
    })
    assert.are.equal(1, #vim.tbl_filter(function(c)
      return c:find("^Delete ")
    end, confirms))
    assert.are.equal(0, vim.fn.filereadable(dir .. "/src/Api/Foo.cs"))
    assert.are.equal(0, vim.fn.filereadable(dir .. "/src/Api/Old.cs"))
    assert.are.equal(0, vim.fn.isdirectory(dir .. "/src/Api/Old"))
  end)

  it("deletes nothing from a selection that reaches a project's file or a package", function()
    local package = { name = "Serilog", extra = { kind = "package", package = { name = "Serilog" } } }
    commands.delete_visual(state_on(file(dir .. "/src/Api/Foo.cs")), { file(dir .. "/src/Api/Foo.cs"), package })
    commands.delete_visual(state_on(file(dir .. "/src/Api/Foo.cs")), { file(dir .. "/src/Api/Foo.cs"), file(project) })
    assert.are.equal(1, vim.fn.filereadable(dir .. "/src/Api/Foo.cs"))
    assert.are.equal(1, vim.fn.filereadable(project))
    assert.are.same({}, confirms)
    assert.are.same({}, terminals)
    assert.is_true(said("only files and folders of projects can be deleted together, not Serilog"))
    assert.is_true(said("not Api.csproj"))
  end)

  it("cuts a selection and pastes it all, then forgets it", function()
    vim.fn.mkdir(dir .. "/src/Api/Models", "p")
    write(dir .. "/src/Api/Baz.cs", "")
    local state = state_on(file(dir .. "/src/Api/Foo.cs"))
    commands.cut_to_clipboard_visual(state, { file(dir .. "/src/Api/Foo.cs"), file(dir .. "/src/Api/Baz.cs") })
    local target = state_on({ name = "Models", path = dir .. "/src/Api/Models", extra = { kind = "folder" } })
    target.dotnet_clipboard = state.dotnet_clipboard
    commands.paste_from_clipboard(target)
    assert.are.equal(1, vim.fn.filereadable(dir .. "/src/Api/Models/Foo.cs"))
    assert.are.equal(1, vim.fn.filereadable(dir .. "/src/Api/Models/Baz.cs"))
    assert.is_nil(target.dotnet_clipboard)
  end)

  -- neo-tree moves in the background, so nothing is at the destination yet when
  -- the second file is checked
  it("does not paste two files with one name over each other", function()
    local fs = package.loaded["neo-tree.sources.filesystem.lib.fs_actions"]
    local queued = {}
    for _, name in ipairs({ "move_node", "copy_node" }) do
      local now = fs[name]
      fs[name] = function(...)
        local args = { ... }
        table.insert(queued, function()
          now(unpack(args))
        end)
      end
    end
    for _, action in ipairs({ "copy", "cut" }) do
      local into = dir .. "/src/Api/" .. action
      vim.fn.mkdir(into, "p")
      local a = write(dir .. "/src/Api/A/Same.cs", "a")
      local b = write(dir .. "/src/Api/B/same.cs", "b")
      local state = state_on(file(a))
      commands[action .. "_to_clipboard_visual"](state, { file(a), file(b) })
      local target = state_on({ name = action, path = into, extra = { kind = "folder" } })
      target.dotnet_clipboard = state.dotnet_clipboard
      commands.paste_from_clipboard(target)
      for _, run in ipairs(queued) do
        run()
      end
      queued = {}
      assert.are.equal("a", bytes(into .. "/Same.cs"))
      assert.are.equal("b", bytes(b))
      assert.is_true(said("same.cs was not pasted"))
      messages = {}
      if action == "cut" then
        assert.are.equal(b, target.dotnet_clipboard.targets[1].path, "still there to paste elsewhere")
      end
    end
  end)

  it("keeps a cut that did not move, and says why", function()
    local state = state_on(file(dir .. "/src/Api/Foo.cs"))
    commands.cut_to_clipboard(state)
    local same = state_on(file(dir .. "/src/Api/Foo.cs"))
    same.dotnet_clipboard = state.dotnet_clipboard
    commands.paste_from_clipboard(same)
    assert.is_true(said("is already there"))
    assert.truthy(same.dotnet_clipboard, "still there to paste elsewhere")
  end)

  it("says a copied file is gone instead of pasting it", function()
    local state = state_on(file(dir .. "/src/Api/Foo.cs"))
    commands.copy_to_clipboard(state)
    os.remove(dir .. "/src/Api/Foo.cs")
    vim.fn.mkdir(dir .. "/src/Api/Models", "p")
    local target = state_on({ name = "Models", path = dir .. "/src/Api/Models", extra = { kind = "folder" } })
    target.dotnet_clipboard = state.dotnet_clipboard
    commands.paste_from_clipboard(target)
    assert.is_true(said("is no longer there"))
    target.dotnet_clipboard.action = "cut"
    commands.paste_from_clipboard(target)
    assert.are.same({}, lsp_calls, "no language server asked about a file that is gone")
  end)

  -- The servers' edits come before the move, and neo-tree gives up in silence
  it("refuses a move neo-tree would refuse before asking the language servers", function()
    vim.fn.mkdir(dir .. "/src/Api/Models", "p")
    local models = { name = "Models", path = dir .. "/src/Api/Models", extra = { kind = "folder" } }
    inputs = { display_of(dir .. "/src/Api/Models") }
    commands.move(state_on(models))
    assert.is_true(said("cannot move"))
    assert.are.same({}, lsp_calls)
  end)

  it("moves a folder into another, keeping its name", function()
    vim.fn.mkdir(dir .. "/src/Api/Models", "p")
    write(dir .. "/src/Api/Models/Order.cs", "")
    vim.fn.mkdir(dir .. "/src/Api/Domain", "p")
    inputs = { dir .. "/src/Api/Domain/" }
    commands.move(state_on({ name = "Models", path = dir .. "/src/Api/Models", extra = { kind = "folder" } }))
    assert.are.equal(1, vim.fn.filereadable(dir .. "/src/Api/Domain/Models/Order.cs"))
    assert.are.same({ "will", dir .. "/src/Api/Models", dir .. "/src/Api/Domain/Models" }, lsp_calls[1])
  end)

  it("does not move when the language servers' edits could not be applied", function()
    package.loaded["dotnet-tree.lsp_files"].will_rename = function()
      return { servers = {}, files = 0, err = "roslyn's edits could not be applied" }
    end
    inputs = { "Bar.cs" }
    commands.rename(state_on(file(dir .. "/src/Api/Foo.cs")))
    assert.are.equal(1, vim.fn.filereadable(dir .. "/src/Api/Foo.cs"))
    assert.is_true(said("roslyn's edits could not be applied; "))
    assert.is_true(said("Foo.cs was not renamed"))
  end)

  -- A file listed as a solution item can be moved through its project too
  it("updates the solution when a solution item moves through its project", function()
    write(dir .. "/src/Api/appsettings.json", "{}")
    local text = bytes(sln_path):gsub(
      "\t\tbuild\\version.props = build\\version.props\n",
      "\t\tbuild\\version.props = build\\version.props\n\t\tsrc\\Api\\appsettings.json = src\\Api\\appsettings.json\n"
    )
    write(sln_path, text)
    inputs = { "appsettings.Base.json" }
    commands.rename(state_on(file(dir .. "/src/Api/appsettings.json")))
    assert.truthy(bytes(sln_path):find("src\\Api\\appsettings.Base.json", 1, true))
    assert.is_nil(bytes(sln_path):find("src\\Api\\appsettings.json", 1, true))
  end)

  it("warns when the project names a file renamed under it", function()
    write(project, '<Project><ItemGroup><None Update="appsettings.json" /></ItemGroup></Project>')
    write(dir .. "/src/Api/appsettings.json", "{}")
    inputs = { "settings.json" }
    commands.rename(state_on(file(dir .. "/src/Api/appsettings.json")))
    assert.is_true(said("appsettings.json is named in Api.csproj"))
  end)

  it("has no trash, and says so", function()
    commands.trash(state_on(file(dir .. "/src/Api/Foo.cs")))
    assert.is_true(said("there is no trash"))
    assert.are.equal(1, vim.fn.filereadable(dir .. "/src/Api/Foo.cs"))
  end)

  it("words a refused delete as a delete", function()
    commands.delete(state_on({ name = "All.sln", extra = { kind = "solution" } }))
    commands.delete(state_on({ name = "build", extra = { kind = "sln_folder", guid = "X" } }))
    assert.is_true(said("cannot delete All.sln: the solution file is not deleted from the tree"))
    assert.is_true(said("cannot delete build: a solution folder only exists in the solution file, and is not deleted"))
  end)
end)

-- tpodolak's point on #50: neo-tree's keys for files mean the same here, and
-- the .NET actions live under a prefix of their own
describe("default mappings", function()
  local mappings = require("dotnet-tree").default_config.window.mappings

  it("keep neo-tree's keys for files", function()
    for key, command in pairs({
      a = "add",
      A = "add_directory",
      d = "delete",
      r = "rename",
      b = "rename_basename",
      m = "move",
      c = "copy",
      y = "copy_to_clipboard",
      x = "cut_to_clipboard",
      p = "paste_from_clipboard",
    }) do
      assert.are.equal(command, mappings[key][1], key)
    end
  end)

  it("put every .NET action under ,", function()
    for _, command in ipairs({
      "select_solution",
      "edit_project_file",
      "add_package_or_reference",
      "build",
      "build_solution",
      "clean",
      "clean_solution",
      "run_project",
      "debug",
      "test",
      "watch",
      "choose_launch_profile",
    }) do
      local keys = {}
      for key, value in pairs(mappings) do
        if type(value) == "table" and value[1] == command then
          table.insert(keys, key)
        end
      end
      assert.are.equal(1, #keys, command)
      assert.matches("^,", keys[1], command)
    end
  end)

  -- neo-tree's `s`, `t`, `w`... open what a node's path names: a package has
  -- none, and would open as a buffer named after its id
  it("opens with neo-tree's open commands only nodes that are files", function()
    local opened = {}
    package.loaded["neo-tree.sources.common.commands"] = {
      open_vsplit = function()
        table.insert(opened, "vsplit")
      end,
      toggle_node = function()
        table.insert(opened, "toggle")
      end,
    }
    package.loaded["dotnet-tree.commands"] = nil
    local commands = require("dotnet-tree.commands")
    local function state_with(node)
      function node.has_children()
        return true
      end
      function node.get_id()
        return "id"
      end
      return { tree = {
        get_node = function()
          return node
        end,
      } }
    end
    commands.open_vsplit(state_with({ name = "Serilog", extra = { kind = "package" } }))
    commands.open_vsplit(
      state_with({ name = "Foo.cs", path = "/src/Foo.cs", type = "file", extra = { kind = "file" } })
    )
    assert.are.same({ "toggle", "vsplit" }, opened)
    package.loaded["neo-tree.sources.common.commands"] = nil
    package.loaded["dotnet-tree.commands"] = nil
  end)

  -- `,` then a pause then `r`: the pause must not turn it into `r`, rename
  describe(", and the key after it", function()
    local commands, ran, keys, messages, real_getcharstr, real_notify

    before_each(function()
      ran, messages = {}, {}
      package.loaded["neo-tree.sources.common.commands"] = {}
      package.loaded["dotnet-tree.commands"] = nil
      commands = require("dotnet-tree.commands")
      real_getcharstr, real_notify = vim.fn.getcharstr, vim.notify
      vim.fn.getcharstr = function()
        return table.remove(keys, 1)
      end
      vim.notify = function(msg)
        table.insert(messages, msg)
      end
    end)

    after_each(function()
      vim.fn.getcharstr, vim.notify = real_getcharstr, real_notify
      package.loaded["neo-tree.sources.common.commands"] = nil
      package.loaded["dotnet-tree.commands"] = nil
    end)

    local function state(extra)
      local all = vim.tbl_extend("force", mappings, extra or {})
      return {
        winid = vim.api.nvim_get_current_win(),
        window = { mappings = all },
        commands = setmetatable({
          run_project = function()
            table.insert(ran, "run")
          end,
          debug = function()
            table.insert(ran, "debug")
          end,
          rename = function()
            table.insert(ran, "rename")
          end,
        }, { __index = commands }),
      }
    end

    it("runs the action of the key that follows, however long it takes", function()
      local floats, lines
      keys = { "r" }
      local getcharstr = vim.fn.getcharstr
      vim.fn.getcharstr = function()
        floats = vim.tbl_filter(function(win)
          return vim.api.nvim_win_get_config(win).relative ~= ""
        end, vim.api.nvim_list_wins())
        lines = floats[1] and vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(floats[1]), 0, -1, false)
        return getcharstr()
      end
      commands.dotnet_actions(state())
      keys = { "d" }
      vim.fn.getcharstr = getcharstr
      commands.dotnet_actions(state())
      assert.are.same({ "run", "debug" }, ran)
      assert.are.equal(1, #floats, "a float shows the actions while it waits")
      assert.truthy(vim.tbl_contains(lines, " r  run project"), vim.inspect(lines))
      assert.are.same(
        {},
        vim.tbl_filter(function(win)
          return vim.api.nvim_win_get_config(win).relative ~= ""
        end, vim.api.nvim_list_wins()),
        "and closes after"
      )
    end)

    it("does nothing on <esc>, and says when a key has no action", function()
      keys = { "\27" }
      commands.dotnet_actions(state())
      keys = { "q" }
      commands.dotnet_actions(state())
      assert.are.same({}, ran)
      assert.matches("no .NET action on `,q`", messages[1], 1, true)
    end)

    local function float_lines()
      local captured
      local getcharstr = vim.fn.getcharstr
      vim.fn.getcharstr = function()
        for _, win in ipairs(vim.api.nvim_list_wins()) do
          if vim.api.nvim_win_get_config(win).relative ~= "" then
            captured = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
          end
        end
        return getcharstr()
      end
      return function()
        vim.fn.getcharstr = getcharstr
        return captured
      end
    end

    it("lists each lower-case key before its upper-case one, and runs the one pressed", function()
      local st = state()
      st.commands.build = function()
        table.insert(ran, "build")
      end
      st.commands.build_solution = function()
        table.insert(ran, "build solution")
      end
      keys = { "B" }
      local lines = float_lines()
      commands.dotnet_actions(st)
      assert.are.same(
        { " a  add package/reference", " b  build project", " B  build solution", " c  clean project" },
        vim.list_slice(lines(), 1, 4)
      )
      keys = { "b" }
      commands.dotnet_actions(st)
      assert.are.same({ "build solution", "build" }, ran)
    end)

    it("cancels quietly on <C-c>, a click or an interrupt, and closes the float", function()
      for _, key in ipairs({ "\3", vim.api.nvim_replace_termcodes("<LeftMouse>", true, true, true) }) do
        keys = { key }
        commands.dotnet_actions(state())
      end
      vim.fn.getcharstr = function()
        error("Keyboard interrupt")
      end
      commands.dotnet_actions(state())
      assert.are.same({}, ran)
      assert.are.same({}, messages)
      assert.are.same(
        {},
        vim.tbl_filter(function(win)
          return vim.api.nvim_win_get_config(win).relative ~= ""
        end, vim.api.nvim_list_wins())
      )
    end)

    it("runs function mappings and a special key, and passes the mapping's config", function()
      local got = {}
      local st = state({
        [",x"] = function(s)
          table.insert(got, "x:" .. tostring(s == nil))
        end,
        [",<C-r>"] = {
          function(s)
            table.insert(got, "ctrl-r:" .. vim.inspect(s.config))
          end,
          desc = "[.NET] again",
          config = { show_path = "relative" },
        },
      })
      keys = { "x" }
      commands.dotnet_actions(st)
      keys = { "\18" }
      commands.dotnet_actions(st)
      assert.are.same({ "x:false", 'ctrl-r:{\n  show_path = "relative"\n}' }, got)
    end)

    it("leaves out disabled mappings, and reports one too long to reach", function()
      local lines = float_lines()
      keys = { "\27" }
      commands.dotnet_actions(state({ [",r"] = "nop", [",rr"] = "run_project" }))
      local shown = lines()
      assert.is_false(vim.tbl_contains(shown, " r  nop"))
      assert.matches("`,rr` is more than one key after `,`", messages[1], 1, true)
    end)

    it("says when a mapping names something that is not a command", function()
      keys = { "x" }
      commands.dotnet_actions(state({ [",x"] = "no_such_command" }))
      assert.matches("`,x` is mapped to no_such_command", messages[1], 1, true)
    end)

    -- Neovim 0.9 has no float footer; any float that cannot open must not
    -- leave the next key taken without notice
    it("says what it waits for on the command line when the float cannot open", function()
      local open_win, echo = vim.api.nvim_open_win, vim.api.nvim_echo
      local echoed = {}
      vim.api.nvim_open_win = function()
        error("Invalid key: 'footer'")
      end
      vim.api.nvim_echo = function(chunks)
        table.insert(echoed, chunks)
      end
      local buffers = #vim.api.nvim_list_bufs()
      keys = { "r" }
      local ok, err = pcall(commands.dotnet_actions, state())
      vim.api.nvim_open_win, vim.api.nvim_echo = open_win, echo
      assert(ok, err)
      assert.are.same({ "run" }, ran)
      assert.are.equal(".NET: ", echoed[1][1][1])
      assert.are.equal(buffers, #vim.api.nvim_list_bufs(), "no buffer left behind")
    end)

    it("follows the , mappings of the configuration", function()
      keys = { "x" }
      commands.dotnet_actions(state({ [",x"] = { "rename", desc = "[.NET] my own" }, [",r"] = "none" }))
      keys = { "r" }
      commands.dotnet_actions(state({ [",x"] = { "rename", desc = "[.NET] my own" }, [",r"] = "none" }))
      assert.are.same({ "rename" }, ran)
      assert.matches("no .NET action on `,r`", messages[1], 1, true)
    end)
  end)

  it("map only commands the source has", function()
    package.loaded["neo-tree.sources.common.commands"] = {}
    package.loaded["dotnet-tree.commands"] = nil
    local commands = require("dotnet-tree.commands")
    for key, value in pairs(mappings) do
      local command = type(value) == "table" and value[1] or value
      if command ~= "show_help" and command ~= "toggle_node" and command ~= "open" then
        assert.is_function(commands[command], key .. " -> " .. tostring(command))
      end
    end
    package.loaded["neo-tree.sources.common.commands"] = nil
    package.loaded["dotnet-tree.commands"] = nil
  end)
end)
