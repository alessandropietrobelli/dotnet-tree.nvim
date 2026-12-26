-- Renaming the namespace a moved file declares, and leaving every file it
-- cannot do that safely to.

local namespace_edit = require("dotnet-tree.namespace_edit")

local OLD, NEW = "Api.Models", "Api.Domain"

local function lines(...)
  return table.concat({ ... }, "\n") .. "\n"
end

-- The text comes back with OLD replaced on the `namespace` line and nowhere else
local function renames(text, expected)
  local result, reason = namespace_edit.rewrite(text, OLD, NEW)
  assert.is_nil(reason)
  assert.are.equal(expected, result)
end

local function refuses(text, pattern)
  local result, reason = namespace_edit.rewrite(text, OLD, NEW)
  assert.is_nil(result)
  assert.truthy(reason and reason:find(pattern, 1, true), "reason: " .. tostring(reason))
end

-- A file whose real declaration follows `before` and precedes `after`; both
-- must come back untouched
local function renames_around(before, after)
  local function file(name)
    return before .. "\nnamespace " .. name .. "\n{\n" .. (after or "") .. "\n}\n"
  end
  renames(file(OLD), file(NEW))
end

local function renames_body(body)
  renames_around("", "class C\n{\n" .. body .. "\n}")
end

describe("namespace_edit", function()
  it("renames a file-scoped namespace", function()
    renames(lines("namespace Api.Models;", "class Order { }"), lines("namespace Api.Domain;", "class Order { }"))
  end)

  it("renames a block namespace", function()
    renames(lines("namespace Api.Models {", "}"), lines("namespace Api.Domain {", "}"))
  end)

  it("keeps the BOM, CRLF, indentation and trailing comments", function()
    local text = "\239\187\191// Ordine è qui\r\n  namespace Api.Models // was Api.Models\r\n  {\r\n  }\r\n"
    renames(text, (text:gsub("Api%.Models", "Api.Domain", 1)))
  end)

  it("renames a declaration that follows a BOM directly", function()
    renames("\239\187\191namespace Api.Models;", "\239\187\191namespace Api.Domain;")
  end)

  it("has nothing to do, and no reason, when both namespaces are the same", function()
    local result, reason = namespace_edit.rewrite("namespace Api.Models;", OLD, OLD)
    assert.is_nil(result)
    assert.is_nil(reason)
  end)

  it("has nothing to do when the file declares the new namespace already", function()
    local result, reason = namespace_edit.rewrite("namespace Api.Domain;\npartial class A { }", OLD, NEW)
    assert.is_nil(result)
    assert.is_nil(reason)
  end)

  it("gives the one replacement it makes", function()
    local text = "// è\nnamespace Api. // a\n  Models;"
    local result, _, change = namespace_edit.rewrite(text, OLD, NEW)
    assert.are.equal(result, text:sub(1, change.first - 1) .. change.text .. text:sub(change.last + 1))
    assert.are.equal("Api. // a\n  Models", text:sub(change.first, change.last))
  end)

  it("leaves a file without a namespace", function()
    refuses("class Order { }", "no namespace")
    refuses("", "no namespace")
    refuses("class @namespace { int @namespace; } // namespace Api.Models;", "no namespace")
  end)

  it("leaves several or nested namespaces", function()
    refuses(lines("namespace Api.Models { }", "namespace Other { }"), "more than one")
    refuses(lines("namespace Api.Models { namespace Inner { } }"), "more than one")
    refuses(lines("#if NET9_0", "namespace Api.Models;", "#else", "namespace Api.Models;", "#endif"), "more than one")
  end)

  it("leaves a namespace other than the old folder's", function()
    refuses("namespace Api.Other;", "is Api.Other, not Api.Models")
    refuses("namespace Api.Models.Orders;", "not Api.Models")
    refuses("namespace Api;", "not Api.Models")
  end)

  it("leaves a declaration it cannot read", function()
    refuses("namespace Api.Models", "could not be read")
    refuses("namespace Api.;", "could not be read")
    refuses("namespace Api.Models class C { }", "could not be read")
  end)

  it("leaves a partial type", function()
    for _, declaration in ipairs({
      "public partial class Order { }",
      "partial struct Order { }",
      "public partial interface IOrder { }",
      "public sealed partial record Order;",
      "partial record struct Order;",
      "public ref partial struct Order { }",
      "partial /* c */\n class Order { }",
      "class Outer { partial class Inner { } }",
    }) do
      refuses("namespace Api.Models;\n" .. declaration, "partial type")
    end
  end)

  it("does not take other uses of the word partial for a partial type", function()
    renames_body('int partial = 1; string s = "partial class"; // partial class\n void M() => partial++;')
    renames_around("using partial = System.Int32;", "class @partial { }")
  end)

  it("leaves text that is not UTF-8", function()
    refuses("\255\254n\0a\0", "not UTF-8")
    refuses("\254\255\0n\0a", "not UTF-8")
    refuses("n\0a\0m\0", "not UTF-8")
    refuses("// caf\233\nnamespace Api.Models;", "not UTF-8")
    refuses("// \192\175\nnamespace Api.Models;", "not UTF-8")
    refuses("// \237\160\128\nnamespace Api.Models;", "not UTF-8")
    refuses("namespace Api.Models; // \226\130", "not UTF-8")
  end)

  it("leaves an unterminated string or comment", function()
    for _, tail in ipairs({
      "/* open",
      '"open',
      '"open\n"',
      '"open \\',
      '@"open',
      "'x",
      '$"{1',
      '$"{1:x',
      '"""\nopen\n""',
      '"""open\n"""',
      '$$"""\n{{1}\n"""',
    }) do
      refuses("namespace Api.Models;\n" .. tail, "unterminated")
    end
  end)

  it("ignores the word in comments", function()
    renames_around("// namespace A;\n/// <summary>namespace B;</summary>\n/* namespace C;\n namespace D; */")
    renames_around("// one\rusing System; // namespace A;\226\128\168using System.IO;")
  end)

  it("ends a line comment at any of C#'s line breaks", function()
    for _, newline in ipairs({ "\r", "\194\133", "\226\128\168", "\226\128\169" }) do
      refuses("namespace Api.Models; //" .. newline .. "namespace Other;", "more than one")
    end
  end)

  it("reads C#'s blanks beyond ASCII's as blanks", function()
    for _, blank in ipairs({ "\194\160", "\226\128\131", "\227\128\128", "\239\187\191" }) do
      local text = "// è\nnamespace" .. blank .. "Api.Models" .. blank .. "; // è"
      renames(text, (text:gsub("Api%.Models", "Api.Domain")))
    end
  end)

  it("ignores it in char and ordinary string literals", function()
    renames_body([==[char a = '"', b = '\'', c = '\\'; string s = "\" namespace A; \\", t = "// /*";]==])
  end)

  it("ignores it in verbatim strings", function()
    renames_body('string s = @"a ""\nnamespace A;\n\\", t = "x";')
  end)

  it("ignores it in raw strings", function()
    renames_body('string s = """\n  namespace A; " ""\n  """;')
    renames_body('string s = """"\n  """\n  namespace A;\n  """";')
    renames_body('string s = """say "namespace" now""";')
  end)

  it("ignores it in interpolated strings and their holes", function()
    renames_body('var s = $"{{ namespace {x} \\" namespace }}";')
    renames_body('var s = $"a {F($"b {"}" + \'}\'} namespace")} namespace";')
    renames_body('var s = $"{new[] { "namespace" }[0]} {(global::System.Math.PI)} {(a ? "}" : "{")}";')
    renames_body('var s = $"{date:dd \'namespace} {x,5:N2}";')
    renames_body('var s = $@"""{x /* } namespace */}\nnamespace {y}", t = @$"\\{"namespace"}";')
    renames_body('var s = $"{x switch\n{\n _ => "namespace" // }\n}}";')
  end)

  it("ignores it in interpolated raw strings", function()
    renames_body('var s = $"""\n  {"""\n  namespace A;\n  """} namespace\n  """;')
    renames_body('var s = $$"""\n  { "namespace": {{F("}}")}}, "a": {{{x:N2}}} }\n  """;')
  end)

  it("reads past global using, extern alias, attributes and directives", function()
    renames_around(
      lines(
        "#nullable enable",
        "  #region Don't stop at this apostrophe \"",
        "extern alias Legacy;",
        "global using System;",
        "using static System.Math;",
        "using Ns = System.Text;",
        '[assembly: System.Reflection.AssemblyDescription("namespace X;")]',
        "#endregion",
        "#if DEBUG // namespace",
        "#endif"
      )
    )
  end)

  it("reads a name with whitespace in it", function()
    renames("namespace Api . \n\tModels ;", "namespace Api.Domain ;")
  end)

  it("keeps the comments inside a name, behind the new one", function()
    renames("namespace Api/* a */./* b */Models;", "namespace Api.Domain/* a *//* b */;")
    renames("namespace Api. // a\r\n  Models;", "namespace Api.Domain// a\r\n;")
  end)

  it("leaves a name a directive splits", function()
    refuses("namespace Api.\n#if X\nModels\n#endif\n;", "preprocessor")
  end)

  it("matches escaped segments however they are spelled", function()
    assert.are.equal(
      "namespace Api.@event;",
      namespace_edit.rewrite("namespace Api.@class;", "Api.@class", "Api.@event")
    )
    assert.are.equal("namespace Api.Domain;", namespace_edit.rewrite("namespace Api.@Models;", OLD, NEW))
  end)

  it("writes a new name holding pattern characters as it is", function()
    assert.are.equal("namespace A%1;", namespace_edit.rewrite("namespace Api.Models;", OLD, "A%1"))
  end)

  it("is quick on a long file", function()
    local body = {}
    for i = 1, 5000 do
      body[i] = ('    public string P%d => $"è {Id:N2} {"x"}"; // %d'):format(i, i)
    end
    local text = "namespace Api.Models;\nclass C\n{\n" .. table.concat(body, "\n") .. "\n}\n"
    local start = vim.uv.hrtime()
    renames(text, (text:gsub("Api%.Models", "Api.Domain")))
    local elapsed = (vim.uv.hrtime() - start) / 1e6
    print(("5000 lines: %.0f ms"):format(elapsed))
    assert.is_true(elapsed < 1000)
  end)
end)
