-- Finding a file in the tree: `:Neotree reveal` and `follow_current_file`.
--
-- neo-tree hands the source a path to reveal (`path_to_reveal`), while its
-- helpers such as `renderer.focus_node` look a node up by id. The filesystem
-- source uses the path as the id; this one cannot: a file here is
-- `dotnet:proj:<guid>:file:<path>`, because the id has to say which project it
-- sits under. So every lookup goes through an index from path to node id,
-- built once per tree and kept on the state. Following the current file is
-- then a table lookup, not a rebuild, which matters because a rebuild rescans
-- every project directory and would run on each buffer switch.

local M = {}

local function normalize(path)
  return vim.fs.normalize(path)
end

-- Node kinds that stand for a file or directory on disk. A project reference
-- carries the referenced .csproj as its path too, but it is a dependency, not
-- the project, so it is left out: opening a .csproj lands on the project node.
local INDEXED = { solution = true, project = true, folder = true, file = true, linked_file = true }

--- Builds the path -> node id index for a tree as `tree.build` returns it.
---
--- A project nested in another project's directory has its files listed
--- twice: under its own node, and under the outer project's folders. The
--- copy kept is the one under the innermost project, normally the one meant
--- to own the file. Two projects in one directory list each other's .csproj
--- as a plain file at the same depth; there the project node wins, so a
--- .csproj always lands on its project. A link to a file counts only when no
--- node shows the file itself; of several links, the first.
---@param items table[]
---@return table<string, string>
function M.index(items)
  local index, owner_depth = {}, {}

  local function visit(nodes, owner_dir)
    for _, node in ipairs(nodes) do
      local kind = node.extra and node.extra.kind
      local dir = owner_dir
      if kind == "project" and node.path then
        dir = vim.fn.fnamemodify(normalize(node.path), ":h")
      end
      if node.path and INDEXED[kind] then
        local path = normalize(node.path)
        local depth = kind == "linked_file" and -1 or #(dir or "")
        local deeper = not index[path] or depth > owner_depth[path]
        if deeper or (depth == owner_depth[path] and kind == "project") then
          index[path] = node.id
          owner_depth[path] = depth
        end
      end
      if node.children then
        visit(node.children, dir)
      end
    end
  end

  visit(items, nil)
  return index
end

--- The id of the node showing `path`, or nil when no node shows it: outside
--- every project directory and not a solution item, or under bin/obj. The
--- real path of the file is tried too, so a file opened through a symlink
--- (or /tmp vs /private/tmp on macOS) is still found, as long as the tree
--- itself was built from real paths.
---@param index table<string, string>|nil
---@param path string|nil
---@return string|nil
function M.lookup(index, path)
  if not index or not path or path == "" then
    return nil
  end
  local id = index[normalize(path)]
  if id then
    return id
  end
  local real = vim.uv.fs_realpath(path)
  return real and index[normalize(real)] or nil
end

--- The ids of the nodes above `id`, root first.
---@param tree table a NuiTree
---@param id string
---@return string[]
local function ancestors(tree, id)
  local chain = {}
  local node = tree:get_node(id)
  local parent_id = node and node:get_parent_id()
  while parent_id do
    table.insert(chain, 1, parent_id)
    local parent = tree:get_node(parent_id)
    parent_id = parent and parent:get_parent_id()
  end
  return chain
end

--- Remembers which node the cursor is on and how far down the window it is.
--- The function returned puts both back after a rebuild: neo-tree keeps the
--- line number, which is another node's once files above it come or go. A node
--- no longer in the tree leaves the cursor where neo-tree put it.
---@param state table neo-tree state
---@return fun()
function M.save_view(state)
  local function nothing() end
  local win = state.winid
  if not state.tree or not require("neo-tree.ui.renderer").window_exists(state) then
    return nothing
  end
  local view = vim.api.nvim_win_call(win, vim.fn.winsaveview)
  local node = state.tree:get_node(view.lnum)
  if not node then
    return nothing
  end
  local id = node:get_id()
  return function()
    if state.winid ~= win or not vim.api.nvim_win_is_valid(win) then
      return
    end
    local _, lnum = state.tree:get_node(id)
    if lnum then
      view.topline = math.max(1, view.topline + lnum - view.lnum)
      view.lnum = lnum
      vim.api.nvim_win_call(win, function()
        vim.fn.winrestview(view)
      end)
    end
  end
end

--- Expands the nodes above `id` and moves the tree cursor onto it.
---
--- With `opts.follow`, the editor keeps the focus, and unless
--- `opts.leave_dirs_open` is set, the directories a previous reveal or follow
--- opened and this one does not need are collapsed again. That is the intent
--- of the filesystem source's option, reached the other way round: it tracks
--- what the user opened, this tracks what reveal opened itself. A directory
--- the user toggles is dropped from that set (`M.forget`), so once you have
--- touched a directory it is yours and follow leaves it alone.
---@param state table neo-tree state, with `tree`
---@param id string
---@param opts? { follow?: boolean, leave_dirs_open?: boolean }
---@return boolean focused
function M.focus(state, id, opts)
  opts = opts or {}
  local renderer = require("neo-tree.ui.renderer")
  local tree = state.tree
  if not tree or not tree:get_node(id) then
    return false
  end

  local needed = {}
  local opened = state.dotnet_follow_opened or {}
  for _, parent_id in ipairs(ancestors(tree, id)) do
    needed[parent_id] = true
    local parent = tree:get_node(parent_id)
    if parent and not parent:is_expanded() then
      parent:expand()
      opened[parent_id] = true
    end
  end

  if opts.follow and not opts.leave_dirs_open then
    for opened_id in pairs(opened) do
      if not needed[opened_id] then
        local node = tree:get_node(opened_id)
        if node and node:is_expanded() then
          node:collapse()
        end
        opened[opened_id] = nil
      end
    end
  end
  state.dotnet_follow_opened = opened

  renderer.redraw(state)
  return renderer.focus_node(state, id, opts.follow) ~= false
end

--- Stops tracking `id` as opened by reveal, because the user toggled it.
--- Without an id, forgets every directory: the user closed or expanded all.
---@param state table
---@param id? string
function M.forget(state, id)
  if not state.dotnet_follow_opened then
    return
  end
  if id then
    state.dotnet_follow_opened[id] = nil
  else
    state.dotnet_follow_opened = {}
  end
end

--- The `follow_current_file` handler: reveals the current buffer's file in a
--- visible tree, keeping the focus in the editor.
---@param state table neo-tree state of this source
---@param path string|nil the file to follow
---@return boolean followed
function M.follow(state, path)
  local follow = state.follow_current_file
  if not follow or not follow.enabled then
    return false
  end
  if vim.bo.filetype == "neo-tree" or vim.bo.filetype == "neo-tree-popup" then
    return false
  end
  if state.current_position == "float" then
    return false
  end
  if not require("neo-tree.ui.renderer").window_exists(state) then
    return false
  end
  local id = M.lookup(state.dotnet_index, path)
  if not id then
    return false
  end
  local current = state.tree and state.tree:get_node()
  if current and current:get_id() == id then
    return false
  end
  return M.focus(state, id, { follow = true, leave_dirs_open = follow.leave_dirs_open })
end

return M
