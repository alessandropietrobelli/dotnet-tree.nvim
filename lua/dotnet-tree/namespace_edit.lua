-- Rewrites the namespace a C# file declares after it moved to another folder.
-- Works on the text alone: it reads just enough C# to tell code from comments
-- and literals, and replaces nothing but the declared name.

local M = {}

--- The reason for a file with no namespace at all, where nothing is left behind
M.NO_NAMESPACE = "it declares no namespace"

local UNTERMINATED = "it has an unterminated string or comment"
local UNDECODABLE = "it is not UTF-8 text"

local function fail(reason, unmatched)
  error({ reason = reason, unmatched = unmatched }, 0)
end

-- UTF-8 without NUL bytes: UTF-16, UTF-32 and legacy code pages fail this
local function is_utf8(text)
  if text:find("\0", 1, true) then
    return false
  end
  local i = text:find("[\128-\255]")
  while i do
    local lead = text:byte(i)
    local length
    local low, high = 128, 191
    if lead >= 194 and lead <= 223 then
      length = 2
    elseif lead >= 224 and lead <= 239 then
      length, low, high = 3, lead == 224 and 160 or 128, lead == 237 and 159 or 191
    elseif lead >= 240 and lead <= 244 then
      length, low, high = 4, lead == 240 and 144 or 128, lead == 244 and 143 or 191
    else
      return false
    end
    for k = 1, length - 1 do
      local byte = text:byte(i + k)
      if not byte or byte < (k == 1 and low or 128) or byte > (k == 1 and high or 191) then
        return false
      end
    end
    i = text:find("[\128-\255]", i + length)
  end
  return true
end

-- The line breaks and blanks C# knows beyond ASCII's, and the byte order mark,
-- as ASCII ones of the same length, so that offsets into the text still hold
local BLANKS = {
  ["\194\133"] = "\n ",
  ["\226\128\168"] = "\n  ",
  ["\226\128\169"] = "\n  ",
  ["\194\160"] = "  ",
  ["\225\154\128"] = "   ",
  ["\226\128\175"] = "   ",
  ["\226\129\159"] = "   ",
  ["\227\128\128"] = "   ",
  ["\239\187\191"] = "   ",
}
-- U+2000 to U+200A
for byte = 128, 138 do
  BLANKS["\226\128" .. string.char(byte)] = "   "
end

local function line_end(text, i)
  return text:find("[\r\n]", i) or #text + 1
end

local function run_length(text, i, char)
  local _, last = text:find("^" .. char .. "+", i)
  return last and last - i + 1 or 0
end

local scan_code

-- Past the `}` closing the interpolation hole that opens before `i`, `braces`
-- long. A format clause is literal text, so it is skipped, not read as code
local function skip_hole(text, i, braces)
  local at = scan_code(text, i)
  if text:sub(at, at) == ":" then
    at = text:find("}", at, true) or fail(UNTERMINATED)
  end
  if run_length(text, at, "}") < braces then
    fail(UNTERMINATED)
  end
  return at + braces
end

-- A "..." or @"..." literal, interpolated or not, from after its opening quote
local function skip_string(text, i, verbatim, interpolated)
  while true do
    local at = text:find(verbatim and '["{]' or '["{\\\r\n]', i) or fail(UNTERMINATED)
    local char, following = text:sub(at, at), text:sub(at + 1, at + 1)
    if char == '"' then
      if not (verbatim and following == '"') then
        return at + 1
      end
      i = at + 2
    elseif char == "{" then
      if not interpolated then
        i = at + 1
      elseif following == "{" then
        i = at + 2
      else
        i = skip_hole(text, at + 1, 1)
      end
    elseif char == "\\" then
      if following == "\r" or following == "\n" then
        fail(UNTERMINATED)
      end
      i = at + 2
    else
      fail(UNTERMINATED)
    end
  end
end

-- A """...""" literal from its opening quotes, `dollars` being the number of
-- `$` before them: that many braces open a hole, fewer are text
local function skip_raw(text, i, dollars)
  local quotes = run_length(text, i, '"')
  i = i + quotes
  local multiline = text:find("^[ \t]*[\r\n]", i) ~= nil
  while true do
    local at = text:find('["{\r\n]', i) or fail(UNTERMINATED)
    local char = text:sub(at, at)
    if char == '"' then
      local found = run_length(text, at, '"')
      if found >= quotes then
        return at + found
      end
      i = at + found
    elseif char == "{" then
      local found = run_length(text, at, "{")
      if dollars > 0 and found >= dollars then
        i = skip_hole(text, at + found, dollars)
      else
        i = at + found
      end
    elseif multiline then
      i = at + 1
    else
      fail(UNTERMINATED)
    end
  end
end

local function skip_char(text, i)
  while true do
    local at = text:find("['\\\r\n]", i) or fail(UNTERMINATED)
    local char = text:sub(at, at)
    if char == "'" then
      return at + 1
    elseif char ~= "\\" then
      fail(UNTERMINATED)
    end
    i = at + 2
  end
end

-- Reads code from `i`. With `tokens` it reads the whole file, filling `tokens`
-- and `trivia` (comments and preprocessor lines). Without, it reads an
-- interpolation hole and stops at the `}` or `:` that ends the expression
function scan_code(text, i, tokens, trivia)
  local depth, line_start = 0, true
  local size = #text
  while i <= size do
    local char = text:sub(i, i)
    if char:find("^%s") then
      local _, last = text:find("^%s+", i)
      line_start = line_start or text:sub(i, last):find("[\r\n]") ~= nil
      i = last + 1
    elseif char == "#" and line_start and tokens then
      local stop = line_end(text, i)
      trivia[#trivia + 1] = { first = i, last = stop - 1, directive = true }
      i = stop
    elseif text:find("^//", i) then
      local stop = line_end(text, i)
      if trivia then
        trivia[#trivia + 1] = { first = i, last = stop - 1, line = true }
      end
      i = stop
    elseif text:find("^/%*", i) then
      local _, last = text:find("*/", i + 2, true)
      if not last then
        fail(UNTERMINATED)
      end
      if trivia then
        trivia[#trivia + 1] = { first = i, last = last }
      end
      i = last + 1
    else
      line_start = false
      local _, prefix = text:find('^[$@]*"', i)
      if prefix then
        local mark = text:sub(i, prefix - 1)
        local verbatim = mark:find("@", 1, true) ~= nil
        local _, dollars = mark:gsub("%$", "")
        if not verbatim and run_length(text, prefix, '"') >= 3 then
          i = skip_raw(text, prefix, dollars)
        else
          i = skip_string(text, prefix + 1, verbatim, dollars > 0)
        end
      elseif char == "'" then
        i = skip_char(text, i + 1)
      else
        -- identifiers, keywords and numbers; `\` for \uXXXX escapes
        local _, last = text:find("^@?[%w_\\\128-\255]+", i)
        if not last then
          last = i
          if not tokens then
            -- as in C#, even the first `:` of `::` starts the format clause
            if depth == 0 and (char == "}" or char == ":") then
              return i
            end
            if char:find("^[%(%[{]") then
              depth = depth + 1
            elseif char:find("^[%)%]}]") then
              depth = depth - 1
            end
          end
        end
        if tokens then
          tokens[#tokens + 1] = { text = text:sub(i, last), first = i, last = last }
        end
        i = last + 1
      end
    end
  end
  -- a hole the file ends in: skip_hole finds no `}` here
  return i
end

local TYPE_KEYWORDS = { class = true, struct = true, interface = true, record = true }

local function plain(name)
  return (name:gsub("@", ""))
end

-- The name of the declaration whose `namespace` keyword is token `at`: its
-- dotted spelling without `@`, and its first and last byte
local function declared_name(tokens, at)
  local parts = {}
  local i = at + 1
  while true do
    local part = tokens[i]
    if not part or not part.text:find("^@?[%a_\\\128-\255]") then
      break
    end
    parts[#parts + 1] = plain(part.text)
    local following = tokens[i + 1] and tokens[i + 1].text
    if following == ";" or following == "{" then
      return table.concat(parts, "."), tokens[at + 1].first, part.last
    elseif following ~= "." then
      break
    end
    i = i + 2
  end
  fail("its namespace declaration could not be read")
end

local function rewrite(text, old, new)
  if text:find("^\255\254") or text:find("^\254\255") or not is_utf8(text) then
    fail(UNDECODABLE)
  end
  local tokens, trivia = {}, {}
  scan_code((text:gsub("[\194-\244][\128-\191]+", BLANKS)), 1, tokens, trivia)

  local declaration, partial
  for i, token in ipairs(tokens) do
    if token.text == "namespace" then
      if declaration then
        fail("it declares more than one namespace")
      end
      declaration = i
    elseif token.text == "partial" and tokens[i + 1] and TYPE_KEYWORDS[tokens[i + 1].text] then
      partial = true
    end
  end
  if not declaration then
    fail(M.NO_NAMESPACE)
  end

  local name, first, last = declared_name(tokens, declaration)
  if name == plain(new) then
    -- a language server may have got there first
    return nil
  end
  if name ~= plain(old) then
    fail(("its namespace is %s, not %s"):format(name, old), true)
  end
  if partial then
    fail("it declares a partial type, whose parts must all change namespace together")
  end

  -- comments between the parts of the name move behind the new one
  local kept = {}
  for _, piece in ipairs(trivia) do
    if piece.first > first and piece.last < last then
      if piece.directive then
        fail("a preprocessor line splits its namespace name")
      end
      kept[#kept + 1] = text:sub(piece.first, piece.last)
      if piece.line then
        kept[#kept + 1] = text:match("^\r?\n", piece.last + 1) or "\n"
      end
    end
  end

  local name_text = new .. table.concat(kept)
  return text:sub(1, first - 1) .. name_text .. text:sub(last + 1), { first = first, last = last, text = name_text }
end

--- `text`, a .cs file's bytes, with its namespace `old` renamed to `new`: the
--- namespaces `namespace.for_dir` gives its old and new folder. Only a file with
--- one declaration, of `old`, and no partial type is changed.
---@param text string
---@param old string
---@param new string
---@return string? new_text nil when the file is to be left as it is
---@return string? reason why it is refused; nil too when there is nothing to
--- do: `old` equals `new`, or `new` is what the file declares already
---@return { first: integer, last: integer, text: string }? change the one
--- replacement that makes `new_text`: `text` for the bytes `first` to `last`
---@return boolean? unmatched refused because the namespace was not `old`
function M.rewrite(text, old, new)
  if old == new then
    return nil
  end
  local ok, result, change = pcall(rewrite, text, old, new)
  if ok then
    return result, nil, change
  end
  if type(result) ~= "table" then
    error(result, 0)
  end
  return nil, result.reason, nil, result.unmatched
end

return M
