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
end)
