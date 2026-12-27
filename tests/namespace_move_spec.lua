-- The namespace question after a move, through the tree's commands, with
-- neo-tree's file operations standing in: they rename on disk and call back
-- later, or never when the move fails, as neo-tree does.

describe("namespaces after a move", function()
  local commands, batches, saved, dir, asked, answer, messages, input, broken, before_callback
  -- Moves and timers under way, and how long `settle` waits for them
  local busy, limit

  local function stub(tbl, key, value)
    table.insert(saved, { tbl = tbl, key = key, value = tbl[key] })
    tbl[key] = value
  end

  local function write(path, text)
    path = dir .. "/" .. path
    vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
    local f = assert(io.open(path, "wb"))
    f:write(text)
    f:close()
    return path
  end

  local function bytes(path)
    local f = assert(io.open(dir .. "/" .. path, "rb"))
    local text = f:read("*a")
    f:close()
    return text
  end

  local function said(text)
    return table.concat(messages, "\n"):find(text, 1, true) ~= nil
  end

  local function node(path)
    path = dir .. "/" .. path
    local kind = vim.fn.isdirectory(path) == 1 and "folder" or "file"
    return { name = vim.fs.basename(path), path = path, extra = { kind = kind } }
  end

  local function state_on(path)
    return {
      path = dir,
      tree = {
        get_node = function(_, id)
          return not id and node(path) or nil
        end,
      },
    }
  end

  -- Until every move has called back and no timer of a batch is left, however
  -- slow the machine is
  local function settle()
    vim.wait(limit, function()
      return busy == 0
    end, 2)
  end

  local function move(path, dest)
    input = dest:match("^/") and dest or dir .. "/" .. dest
    commands.move(state_on(path))
    settle()
  end

  local function rename(path, name)
    input = name
    commands.rename(state_on(path))
    settle()
  end

  local function paste(paths, into, op)
    local state = state_on(into)
    commands[(op or "cut") .. "_to_clipboard_visual"](state, vim.tbl_map(node, paths))
    commands.paste_from_clipboard(state)
    settle()
  end

  -- The buffer on `path`, as neo-tree leaves one after a move
  local function open(path)
    local buf = vim.fn.bufadd(dir .. "/" .. path)
    vim.fn.bufload(buf)
    return buf
  end

  before_each(function()
    saved, asked, answer, messages, broken, before_callback = {}, {}, 1, {}, {}, nil
    busy, limit = 0, 10000
    dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    dir = vim.uv.fs_realpath(dir)
    write("Api/Api.csproj", "<Project />")
    write(
      "Web/Web.csproj",
      "<Project><PropertyGroup><RootNamespace>Acme.Site</RootNamespace></PropertyGroup></Project>"
    )
    write("Api/Models/Order.cs", "namespace Api.Models;\n")
    vim.fn.mkdir(dir .. "/Api/Domain", "p")

    package.loaded["neo-tree.sources.common.commands"] = {}
    package.loaded["neo-tree.sources.manager"] = { navigate = function() end, _for_each_state = function() end }
    package.loaded["neo-tree.sources.filesystem.lib.fs_actions"] = {
      move_node = function(src, dest, cb)
        if broken[vim.fs.basename(src)] then
          return
        end
        vim.fn.mkdir(vim.fn.fnamemodify(dest, ":h"), "p")
        busy = busy + 1
        vim.uv.fs_rename(src, dest, function(err)
          vim.schedule(function()
            busy = busy - 1
            if not err then
              if before_callback then
                before_callback(dest)
              end
              cb(src, dest)
            end
          end)
        end)
      end,
      copy_node = function(src, dest, cb)
        assert(vim.uv.fs_copyfile(src, dest))
        cb(src, dest)
      end,
    }
    package.loaded["dotnet-tree.commands"] = nil
    package.loaded["dotnet-tree.namespace_move"] = nil
    batches = require("dotnet-tree.namespace_move")
    batches.TICK, batches.PATIENCE = 1, 5000
    local defer_fn = vim.defer_fn
    stub(vim, "defer_fn", function(fn, ms)
      busy = busy + 1
      return defer_fn(function()
        busy = busy - 1
        fn()
      end, ms)
    end)
    stub(vim.ui, "input", function(_, on_confirm)
      on_confirm(input)
    end)
    stub(vim.fn, "confirm", function(message)
      table.insert(asked, message)
      return answer
    end)
    stub(vim, "notify", function(message)
      table.insert(messages, message)
    end)
    commands = require("dotnet-tree.commands")
  end)

  after_each(function()
    settle()
    for i = #saved, 1, -1 do
      saved[i].tbl[saved[i].key] = saved[i].value
    end
    for _, name in ipairs({
      "neo-tree.sources.common.commands",
      "neo-tree.sources.manager",
      "neo-tree.sources.filesystem.lib.fs_actions",
      "dotnet-tree.commands",
      "dotnet-tree.namespace_move",
    }) do
      package.loaded[name] = nil
    end
    vim.cmd("silent! %bwipeout!")
    vim.fn.delete(dir, "rf")
  end)

  it("asks, naming the file and the change, and updates it", function()
    move("Api/Models/Order.cs", "Api/Domain/")
    assert.are.equal(1, #asked)
    assert.matches("Update the namespace of Order.cs: Api.Models → Api.Domain?", asked[1], 1, true)
    assert.matches("References and `using` lines in other files are not updated", asked[1], 1, true)
    assert.are.equal("namespace Api.Domain;\n", bytes("Api/Domain/Order.cs"))
    assert.is_true(said("updated the namespace of Order.cs"))
  end)

  it("changes nothing when the answer is no, or no answer", function()
    for _, no in ipairs({ 2, 0 }) do
      answer = no
      move("Api/Models/Order.cs", "Api/Domain/")
      assert.are.equal("namespace Api.Models;\n", bytes("Api/Domain/Order.cs"))
      assert.is_false(said("namespace"))
      vim.uv.fs_rename(dir .. "/Api/Domain/Order.cs", dir .. "/Api/Models/Order.cs")
    end
    assert.are.equal(2, #asked)
  end)

  it("keeps the BOM, the line endings and the permissions", function()
    local path = write("Api/Models/Order.cs", "\239\187\191// è\r\nnamespace Api.Models;\r\nclass A { }")
    vim.uv.fs_chmod(path, 416)
    move("Api/Models/Order.cs", "Api/Domain/")
    assert.are.equal("\239\187\191// è\r\nnamespace Api.Domain;\r\nclass A { }", bytes("Api/Domain/Order.cs"))
    assert.are.equal(416, vim.uv.fs_stat(dir .. "/Api/Domain/Order.cs").mode % 512)
  end)

  it("leaves no tail behind when the new name is shorter", function()
    write("Api/Models/Order.cs", "namespace Api.Models;\nclass A { }\n")
    move("Api/Models/Order.cs", "Api/")
    assert.are.equal("namespace Api;\nclass A { }\n", bytes("Api/Order.cs"))
  end)

  it("follows the RootNamespace of the project the file is in now", function()
    move("Api/Models/Order.cs", "Web/Pages/Order.cs")
    assert.are.equal("namespace Acme.Site.Pages;\n", bytes("Web/Pages/Order.cs"))
  end)

  it("asks once for a selection, however many files", function()
    write("Api/Models/Item.cs", "namespace Api.Models;\n")
    write("Api/Models/notes.txt", "namespace Api.Models;\n")
    paste({ "Api/Models/Order.cs", "Api/Models/Item.cs", "Api/Models/notes.txt" }, "Api/Domain")
    assert.are.equal(1, #asked)
    assert.matches("of 2 files: Api.Models → Api.Domain?", asked[1], 1, true)
    assert.are.equal("namespace Api.Domain;\n", bytes("Api/Domain/Order.cs"))
    assert.are.equal("namespace Api.Domain;\n", bytes("Api/Domain/Item.cs"))
    assert.are.equal("namespace Api.Models;\n", bytes("Api/Domain/notes.txt"))
    assert.is_true(said("updated the namespace of 2 files"))
  end)

  it("updates what a moved folder holds, but not in the ignored directories", function()
    write("Api/Models/Sub/Deep.cs", "namespace Api.Models.Sub;\n")
    write("Api/Models/obj/Gen.cs", "namespace Api.Models.obj;\n")
    move("Api/Models", "Web/")
    assert.are.equal(1, #asked)
    assert.matches("of 2 files to match their new folders?", asked[1], 1, true)
    assert.are.equal("namespace Acme.Site.Models;\n", bytes("Web/Models/Order.cs"))
    assert.are.equal("namespace Acme.Site.Models.Sub;\n", bytes("Web/Models/Sub/Deep.cs"))
    assert.are.equal("namespace Api.Models.obj;\n", bytes("Web/Models/obj/Gen.cs"))
  end)

  it("updates what a renamed folder holds, but nothing for a renamed file", function()
    rename("Api/Models/Order.cs", "Bill.cs")
    assert.are.same({}, asked)
    assert.is_false(said("namespace"))
    rename("Api/Models", "Entities")
    assert.are.equal(1, #asked)
    assert.are.equal("namespace Api.Entities;\n", bytes("Api/Entities/Bill.cs"))
  end)

  it("leaves copies alone", function()
    paste({ "Api/Models/Order.cs" }, "Api/Domain", "copy")
    input = dir .. "/Web/"
    commands.copy(state_on("Api/Models/Order.cs"))
    settle()
    assert.are.same({}, asked)
    assert.are.equal("namespace Api.Models;\n", bytes("Api/Domain/Order.cs"))
    assert.are.equal("namespace Api.Models;\n", bytes("Web/Order.cs"))
  end)

  it("skips files with no project before or after, or two in one folder", function()
    write("Loose/A.cs", "namespace Loose;\n")
    write("Two/One.csproj", "<Project />")
    write("Two/Two.csproj", "<Project />")
    write("Two/B.cs", "namespace One;\n")
    write("Two/Sub/C.cs", "namespace One.Sub;\n")
    paste({ "Loose/A.cs", "Two/B.cs", "Two/Sub/C.cs" }, "Api/Domain")
    move("Api/Models/Order.cs", "Two/Sub/")
    move("Two/Sub/Order.cs", "Loose/")
    assert.are.same({}, asked)
    assert.is_false(said("namespace"))
  end)

  it("says why a single file is left, and nothing about one without a namespace", function()
    write("Api/Models/Page.razor.cs", "namespace Api.Models;\npublic partial class Page { }\n")
    write("Api/Models/Other.cs", "namespace Elsewhere;\n")
    write("Api/Models/Top.cs", "Console.WriteLine();\n")
    move("Api/Models/Page.razor.cs", "Api/Domain/")
    assert.is_true(said("the namespace of Page.razor.cs is left as it was: it declares a partial type"))
    move("Api/Models/Other.cs", "Api/Domain/")
    assert.is_true(said("Other.cs is left as it was: its namespace is Elsewhere, not Api.Models"))
    messages = {}
    move("Api/Models/Top.cs", "Api/Domain/")
    assert.is_false(said("namespace"))
    assert.are.same({}, asked)
  end)

  it("says what is left of a folder when nothing can be updated", function()
    local partial = "namespace Api.Models;\npartial class P { }\n"
    write("Api/Models/Order.cs", "namespace Elsewhere;\n")
    write("Api/Models/Page.razor.cs", partial)
    rename("Api/Models", "Views")
    assert.are.same({}, asked)
    assert.is_true(said("left 2 files as before: Page.razor.cs (it declares a partial type"))
    assert.is_true(said("together), and 1 whose namespace was not the one of the old folder"))
    assert.is_false(said("Order.cs"))
    assert.are.equal(partial, bytes("Api/Views/Page.razor.cs"))
  end)

  it("says nothing of a folder where no namespace followed it", function()
    write("Api/Models/Order.cs", "namespace Elsewhere;\n")
    write("Api/Models/Top.cs", "")
    move("Api/Models", "Web/")
    assert.are.same({}, asked)
    assert.is_false(said("as before"))
  end)

  it("only counts the files whose namespace never followed their folder", function()
    write("Api/Models/Order.cs", "namespace Api.Models;\n")
    write("Api/Models/Other.cs", "namespace Elsewhere;\n")
    move("Api/Models", "Web/")
    assert.is_true(said("left 1 file as before, whose namespace was not the one of the old folder"))
  end)

  it("says what is left after a no too", function()
    write("Api/Models/Page.razor.cs", "namespace Api.Models;\npartial class Page { }\n")
    answer = 2
    move("Api/Models", "Web/")
    assert.are.equal(1, #asked)
    assert.are.equal("namespace Api.Models;\n", bytes("Web/Models/Order.cs"))
    assert.is_true(said("left 1 file as before: Page.razor.cs (it declares a partial type"))
    assert.is_false(said("updated"))
  end)

  it("spells a folder as the disk does, whatever the case typed", function()
    local ignores_case = vim.uv.fs_stat(dir .. "/api/domain") ~= nil
    move("Api/Models/Order.cs", "Api/domain/")
    local expected = ignores_case and "Api.Domain" or "Api.domain"
    assert.are.equal("namespace " .. expected .. ";\n", bytes("Api/domain/Order.cs"))
  end)

  it("does not touch what a link points to", function()
    local target = write("Shared/Order.cs", "namespace Api.Models;\n")
    assert(vim.uv.fs_symlink(target, dir .. "/Api/Models/Link.cs"))
    move("Api/Models/Link.cs", "Api/Domain/")
    write("Api/Models/Order.cs", "")
    assert(vim.uv.fs_symlink(target, dir .. "/Api/Models/Link.cs"))
    move("Api/Models", "Web/")
    assert.are.same({}, asked)
    assert.are.equal("namespace Api.Models;\n", bytes("Shared/Order.cs"))
  end)

  it("counts once a file that moved on its own as well as with its folder", function()
    local batch = batches.batch()
    local folder = batch:add(dir .. "/Api/Models", true)
    local order = batch:add(dir .. "/Api/Models/Order.cs")
    vim.uv.fs_rename(dir .. "/Api/Models/Order.cs", dir .. "/Api/Domain/Order.cs")
    vim.uv.fs_rename(dir .. "/Api/Models", dir .. "/Web/Models")
    folder(dir .. "/Web/Models")
    order(dir .. "/Api/Domain/Order.cs")
    batch:close()
    settle()
    assert.are.same({ "[dotnet-tree] updated the namespace of Order.cs" }, messages)
  end)

  it("asks git again, as no write event tells of a file without a buffer", function()
    local calls = 0
    stub(require("dotnet-tree.refresh"), "on_outside_change", function()
      calls = calls + 1
    end)
    move("Api/Models/Order.cs", "Api/Domain/")
    assert.are.equal(1, calls)
  end)

  it("sums up the files left as they are, naming a few", function()
    for i = 1, 5 do
      write(("Api/Models/P%d.cs"):format(i), "namespace Api.Models;\npartial class P { }\n")
    end
    write("Api/Models/Top.cs", "")
    move("Api/Models", "Web/")
    assert.is_true(said("updated the namespace of Order.cs; left 5 files as before: P1.cs (it declares a partial type"))
    assert.is_true(said("P3.cs ("))
    assert.is_true(said("and 2 more"))
    assert.is_false(said("P4.cs"))
    assert.is_false(said("Top.cs"))
  end)

  it("asks once, about the files that moved, when a move fails without a word", function()
    write("Api/Models/Item.cs", "namespace Api.Models;\n")
    broken["Item.cs"] = true
    batches.PATIENCE = 200
    paste({ "Api/Models/Item.cs", "Api/Models/Order.cs" }, "Api/Domain")
    assert.are.equal(1, #asked)
    assert.matches("of Order.cs:", asked[1], 1, true)
    assert.are.equal("namespace Api.Domain;\n", bytes("Api/Domain/Order.cs"))
    broken["Order.cs"] = true
    move("Api/Domain/Order.cs", "Web/")
    assert.are.equal(1, #asked, "nothing moved, nothing asked")
  end)

  it("waits for a move that takes its time", function()
    local batch = batches.batch()
    local moved = { batch:add(dir .. "/Api/Models/Order.cs"), batch:add(dir .. "/Api/Api.csproj") }
    batch:close()
    vim.wait(10, function()
      return false
    end, 1)
    assert.are.same({}, asked)
    vim.uv.fs_rename(dir .. "/Api/Models/Order.cs", dir .. "/Api/Domain/Order.cs")
    moved[1](dir .. "/Api/Domain/Order.cs")
    moved[2](dir .. "/Api/Api.csproj")
    settle()
    assert.are.equal(1, #asked)
  end)

  it("says so when a move calls back after it stopped waiting", function()
    batches.PATIENCE = 40
    local batch = batches.batch()
    local moved = batch:add(dir .. "/Api/Models/Order.cs")
    batch:close()
    settle()
    vim.uv.fs_rename(dir .. "/Api/Models/Order.cs", dir .. "/Api/Domain/Order.cs")
    moved(dir .. "/Api/Domain/Order.cs")
    settle()
    assert.are.same({}, asked)
    assert.is_true(said("Order.cs took too long to move"))
  end)

  it("does not ask before the operation has handed over all its moves", function()
    write("Api/Models/Item.cs", "namespace Api.Models;\n")
    -- As a language server that takes its time over the second file
    package.loaded["dotnet-tree.lsp_files"] = {
      will_rename = function()
        settle()
        return { servers = {}, files = 0 }
      end,
      did_rename = function() end,
    }
    paste({ "Api/Models/Item.cs", "Api/Models/Order.cs" }, "Api/Domain")
    package.loaded["dotnet-tree.lsp_files"] = nil
    assert.are.equal(1, #asked)
    assert.matches("of 2 files", asked[1], 1, true)
  end)

  it("waits for neo-tree's own prompt to close, however long it is open", function()
    limit = 150
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].buftype = "prompt"
    vim.bo[buf].filetype = "neo-tree-popup"
    local win
    before_callback = function()
      win = vim.api.nvim_open_win(buf, false, { relative = "editor", row = 1, col = 1, width = 10, height = 1 })
    end
    move("Api/Models/Order.cs", "Api/Domain/")
    settle()
    assert.are.same({}, asked)
    vim.api.nvim_win_close(win, true)
    limit = 10000
    settle()
    assert.are.equal(1, #asked)
  end)

  it("asks at the second look without a prompt, and not while Neovim has one", function()
    local looks, mode = {}, "c"
    stub(vim, "defer_fn", function(fn)
      table.insert(looks, fn)
    end)
    stub(vim.api, "nvim_get_mode", function()
      return { mode = mode, blocking = false }
    end)
    local function look()
      table.remove(looks, 1)()
      return #asked
    end
    local batch = batches.batch()
    local moved = batch:add(dir .. "/Api/Models/Order.cs")
    vim.uv.fs_rename(dir .. "/Api/Models/Order.cs", dir .. "/Api/Domain/Order.cs")
    moved(dir .. "/Api/Domain/Order.cs")
    batch:close()
    assert.are.same({ 0, 0, 0 }, { look(), look(), look() })
    mode = "n"
    assert.are.same({ 0, 1 }, { look(), look() })
  end)

  describe("in a loaded buffer", function()
    it("adds no final newline when it saves, and leaves the option as it was", function()
      write("Api/Models/Order.cs", "namespace Api.Models;\nclass A { }")
      local buf
      before_callback = function()
        buf = open("Api/Domain/Order.cs")
      end
      move("Api/Models/Order.cs", "Api/Domain/")
      assert.are.equal("namespace Api.Domain;\nclass A { }", bytes("Api/Domain/Order.cs"))
      assert.is_false(vim.bo[buf].modified)
      assert.is_true(vim.bo[buf].fixendofline)
    end)

    it("finds one opened through a link", function()
      vim.fn.mkdir(dir .. "/Links")
      assert(vim.uv.fs_symlink(dir .. "/Api/Domain/Order.cs", dir .. "/Links/Order.cs"))
      local buf
      before_callback = function()
        buf = open("Links/Order.cs")
      end
      move("Api/Models/Order.cs", "Api/Domain/")
      assert.are.same({ "namespace Api.Domain;" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
    end)

    it("leaves one with a NUL byte, which is no line break", function()
      write("Api/Models/Order.cs", "// \0\nnamespace Api.Models;\n")
      before_callback = function()
        open("Api/Domain/Order.cs")
      end
      move("Api/Models/Order.cs", "Api/Domain/")
      assert.are.same({}, asked)
      assert.is_true(said("it is not UTF-8 text"))
    end)

    it("changes only the name, so that undo works, and saves", function()
      write("Api/Models/Order.cs", "\239\187\191// è\r\nnamespace Api.Models;\r\nclass A { }\r\n")
      local buf, touched
      before_callback = function()
        buf = open("Api/Domain/Order.cs")
        touched = {}
        vim.api.nvim_buf_attach(buf, false, {
          on_bytes = function(_, _, _, row, col, _, _, _, old_length)
            table.insert(touched, { row, col, old_length })
          end,
        })
      end
      move("Api/Models/Order.cs", "Api/Domain/")
      assert.are.same({ { 1, 10, #"Api.Models" } }, touched)
      assert.is_false(vim.bo[buf].modified)
      assert.are.equal("\239\187\191// è\r\nnamespace Api.Domain;\r\nclass A { }\r\n", bytes("Api/Domain/Order.cs"))
      vim.api.nvim_buf_call(buf, function()
        vim.cmd("silent undo")
      end)
      assert.are.same(
        { "// è", "namespace Api.Models;", "class A { }" },
        vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      )
    end)

    it("does not save one with unsaved changes, and says so", function()
      local buf
      before_callback = function()
        buf = open("Api/Domain/Order.cs")
        vim.api.nvim_buf_set_lines(buf, -1, -1, false, { "// mine" })
      end
      move("Api/Models/Order.cs", "Api/Domain/")
      assert.are.same({ "namespace Api.Domain;", "// mine" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
      assert.is_true(vim.bo[buf].modified)
      assert.are.equal("namespace Api.Models;\n", bytes("Api/Domain/Order.cs"))
      assert.is_true(said("not saved, as there were unsaved changes already: Order.cs"))
    end)

    it("has nothing to do when a language server changed it already", function()
      before_callback = function()
        vim.api.nvim_buf_set_lines(open("Api/Domain/Order.cs"), 0, 1, false, { "namespace Api.Domain;" })
      end
      move("Api/Models/Order.cs", "Api/Domain/")
      assert.are.same({}, asked)
      assert.is_false(said("namespace"))
    end)

    it("says when the buffer could not be saved", function()
      before_callback = function()
        vim.bo[open("Api/Domain/Order.cs")].readonly = true
      end
      move("Api/Models/Order.cs", "Api/Domain/")
      assert.is_true(said("failed on 1 file: Order.cs (it is changed in its buffer, which could not be saved: E45"))
    end)
  end)

  it("puts back what was there when a write fails halfway", function()
    local text = "namespace Api.Models;\nclass A { }\n"
    write("Api/Models/Order.cs", text)
    local real, calls = vim.uv.fs_write, 0
    stub(vim.uv, "fs_write", function(fd, data, offset)
      calls = calls + 1
      if calls == 2 then
        return nil, "ENOSPC: no space left on device"
      end
      return real(fd, calls == 1 and data:sub(1, 15) or data, offset)
    end)
    move("Api/Models/Order.cs", "Web/")
    assert.are.equal(text, bytes("Web/Order.cs"))
    assert.is_true(said("Order.cs (it could not be written: ENOSPC: no space left on device)"))
  end)

  it("reports a file it cannot write, and updates the others", function()
    vim.uv.fs_chmod(write("Api/Models/Item.cs", "namespace Api.Models;\n"), 292)
    paste({ "Api/Models/Item.cs", "Api/Models/Order.cs" }, "Api/Domain")
    assert.are.equal("namespace Api.Models;\n", bytes("Api/Domain/Item.cs"))
    assert.are.equal("namespace Api.Domain;\n", bytes("Api/Domain/Order.cs"))
    assert.is_true(said("failed on 1 file: Item.cs (it could not be written: EACCES: permission denied)"))
  end)

  it("never stops the move when it fails itself", function()
    stub(require("dotnet-tree.namespace"), "for_dir", function()
      error("boom")
    end)
    move("Api/Models/Order.cs", "Api/Domain/")
    assert.are.equal("namespace Api.Models;\n", bytes("Api/Domain/Order.cs"))
    assert.is_true(said("moved "))
    assert.is_true(said("namespaces of the moved files were not updated"))
  end)
end)
