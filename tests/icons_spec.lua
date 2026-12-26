-- The icons of the nodes and git markers: an empty one is easy to miss.
describe("icons", function()
  local COMMON = "neo-tree.sources.common.components"
  local components

  before_each(function()
    package.loaded[COMMON] = {
      icon = function()
        return { text = "neo-tree's" }
      end,
    }
    package.loaded["dotnet-tree.components"] = nil
    components = require("dotnet-tree.components")
  end)

  after_each(function()
    package.loaded[COMMON] = nil
    package.loaded["dotnet-tree.components"] = nil
  end)

  it("are there for every kind of node that is not a file or folder", function()
    for _, kind in ipairs({
      "solution",
      "project",
      "dependencies",
      "projrefs",
      "packages",
      "frameworks",
      "package",
      "project_reference",
      "framework",
      "linked_file",
      "link_folder",
    }) do
      local icon = components.icon({}, { extra = { kind = kind } }, {})
      assert.are.equal(2, vim.fn.strchars(icon.text), kind .. ": one character and a space")
    end
  end)

  it("are there for every git status, without any configuration", function()
    -- What changed, and whether it is staged
    for code, count in pairs({
      [" M"] = 2,
      ["M "] = 2,
      ["A "] = 2,
      ["D "] = 2,
      ["R "] = 2,
      ["??"] = 1,
      ["!!"] = 1,
    }) do
      local parts = components.git_status({}, { extra = { git_status = code } }, {})
      -- One alone is not in a list
      parts = parts.text and parts.text ~= "" and { parts } or parts
      assert.are.equal(count, #parts, vim.inspect(code))
    end
    local conflict = components.git_status({}, { extra = { git_status = "UU" } }, {})
    assert.are.equal(" " .. vim.fn.nr2char(0xe727), conflict[1].text)
  end)
end)
