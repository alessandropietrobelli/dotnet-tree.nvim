-- How excluded and linked files are drawn (#54). neo-tree is stood in for by
-- the one module components.lua extends.

describe("components", function()
  local components

  before_each(function()
    package.loaded["neo-tree.sources.common.components"] = {
      icon = function(_, node)
        return { text = node.type == "directory" and "D " or "F ", highlight = "Themed" }
      end,
    }
    package.loaded["dotnet-tree.components"] = nil
    components = require("dotnet-tree.components")
  end)

  after_each(function()
    package.loaded["neo-tree.sources.common.components"] = nil
    package.loaded["dotnet-tree.components"] = nil
    vim.diagnostic.reset()
  end)

  local function node(kind, extra)
    extra = vim.tbl_extend("force", { kind = kind }, extra or {})
    return { name = "V.cs", type = kind:match("folder") and "directory" or "file", path = "/repo/V.cs", extra = extra }
  end

  it("dims an excluded file and folder, whatever git says of them", function()
    for _, kind in ipairs({ "file", "folder" }) do
      local plain, excluded = node(kind), node(kind, { excluded = true, git_status = " M" })
      assert.are.equal("Themed", components.icon({}, plain, {}).highlight)
      assert.are.equal("NeoTreeDimText", components.icon({}, excluded, {}).highlight)
      assert.are.same({ text = "V.cs", highlight = "NeoTreeDimText" }, components.name({}, excluded, {}))
    end
    assert.are.equal("NeoTreeGitModified", components.name({}, node("file", { git_status = " M" }), {}).highlight)
  end)

  it("marks a linked file and a folder of links with the link icon", function()
    local link = components.icon({}, node("linked_file"), {})
    assert.are_not.equal("F ", link.text)
    assert.are.equal("NeoTreeSymbolicLinkTarget", link.highlight)
    assert.are.equal(link.text, components.icon({}, node("link_folder"), {}).text)
    assert.are.equal("NeoTreeDirectoryName", components.name({}, node("link_folder"), {}).highlight)
    assert.are.same({ text = "V.cs", highlight = "NeoTreeFileName" }, components.name({}, node("linked_file"), {}))
  end)

  it("says a linked file is missing", function()
    local shown = components.name({}, node("linked_file", { missing = true }), {})
    assert.are.same({ text = "V.cs  missing", highlight = "DiagnosticWarn" }, shown)
  end)

  it("shows the diagnostics of a linked file", function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, "/repo/V.cs")
    local ns = vim.api.nvim_create_namespace("components_spec")
    vim.diagnostic.set(ns, buf, { { lnum = 0, col = 0, message = "x", severity = vim.diagnostic.severity.ERROR } })
    assert.are.equal("DiagnosticError", components.diagnostics({}, node("linked_file"), {})[1].highlight)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  describe("on a file with others nested under it", function()
    local parent, expanded

    before_each(function()
      expanded = false
      parent = node("file", { nested = { "/repo/V.g.cs" }, git_below = "??" })
      parent.is_expanded = function()
        return expanded
      end
    end)

    it("shows their git status while they are hidden, unless it has its own", function()
      local config = { symbols = { untracked = "?", modified = "m", staged = "s" } }
      assert.are.same({ text = " ?", highlight = "NeoTreeGitUntracked" }, components.git_status(config, parent, {}))
      assert.are.same({ text = "V.cs", highlight = "NeoTreeFileName" }, components.name({}, parent, {}))
      expanded = true
      assert.are.same({ text = "" }, components.git_status(config, parent, {}))
      expanded, parent.extra.git_status = false, "M "
      assert.are.equal("NeoTreeGitModified", components.git_status(config, parent, {})[1].highlight)
    end)

    it("shows their diagnostics with its own while they are hidden", function()
      local ns, bufs = vim.api.nvim_create_namespace("components_spec"), {}
      for path, severity in pairs({ ["/repo/V.cs"] = "WARN", ["/repo/V.g.cs"] = "ERROR" }) do
        local buf = vim.api.nvim_create_buf(false, true)
        table.insert(bufs, buf)
        vim.api.nvim_buf_set_name(buf, path)
        local item = { lnum = 0, col = 0, message = "x", severity = vim.diagnostic.severity[severity] }
        vim.diagnostic.set(ns, buf, { item })
      end
      local function shown()
        return vim.tbl_map(function(part)
          return part.highlight
        end, components.diagnostics({}, parent, {}))
      end
      assert.are.same({ "DiagnosticError", "DiagnosticWarn" }, shown())
      expanded = true
      assert.are.same({ "DiagnosticWarn" }, shown())
      for _, buf in ipairs(bufs) do
        vim.api.nvim_buf_delete(buf, { force = true })
      end
    end)
  end)
end)
