local M = {
  name = "dotnet-tree",
  display_name = " 󰘐 .NET ",
}

M.default_config = {
  -- Like the filesystem source's option: on every buffer switch, expand the
  -- tree down to the current file and put the cursor on it, keeping the focus
  -- in the editor. leave_dirs_open keeps the folders it opened on the way.
  follow_current_file = {
    enabled = false,
    leave_dirs_open = false,
  },
  -- Related files under one of them: appsettings.*.json, Index.razor.cs...
  -- `rules` has the shape of neo-tree's nesting_rules, and adds to the built-in
  -- ones (nesting.lua) or, with the same key, replaces one; `false` removes it.
  nesting = {
    enabled = true,
    rules = {},
  },
  window = {
    position = "left",
    width = 40,
    mappings = {
      ["<cr>"] = { "open", desc = "open" },
      ["<2-LeftMouse>"] = { "open", desc = "open" },
      ["o"] = { "open", desc = "open" },
      ["<space>"] = { "toggle_node", desc = "toggle node" },
      ["R"] = { "refresh", desc = "refresh tree" },
      ["z"] = { "close_all_nodes", desc = "close all" },
      ["Z"] = { "expand_all_nodes", desc = "expand all" },
      ["?"] = { "show_help", desc = "show help" },
      -- Files and folders, on neo-tree's own keys as in its filesystem source, plus `n`
      ["a"] = { "add", desc = "[file] add a file, or a folder ending in /" },
      ["A"] = { "add_directory", desc = "[file] add a folder" },
      ["d"] = { "delete", desc = "[file] delete, or remove package/reference/project" },
      ["r"] = { "rename", desc = "[file] rename" },
      ["b"] = { "rename_basename", desc = "[file] rename, keeping the extension" },
      ["m"] = { "move", desc = "[file] move" },
      ["c"] = { "copy", desc = "[file] copy" },
      ["y"] = { "copy_to_clipboard", desc = "[file] copy to clipboard" },
      ["x"] = { "cut_to_clipboard", desc = "[file] cut to clipboard" },
      ["p"] = { "paste_from_clipboard", desc = "[file] paste from clipboard" },
      ["n"] = { "new_file", desc = "[file] new file from template, or in a solution folder" },
      -- .NET actions, under a prefix neo-tree does not use. `,` itself waits
      -- for the next key and shows them (see commands.dotnet_actions); the `,`
      -- mappings below say which command each key runs.
      [","] = { "dotnet_actions", desc = "[.NET] .NET actions: shows them, then waits for the key" },
      [",s"] = { "select_solution", desc = "[.NET] select solution" },
      [",e"] = { "edit_project_file", desc = "[.NET] edit .csproj" },
      [",a"] = { "add_package_or_reference", desc = "[.NET] add package/reference" },
      [",b"] = { "build", desc = "[.NET] build project" },
      [",B"] = { "build_solution", desc = "[.NET] build solution" },
      [",c"] = { "clean", desc = "[.NET] clean project" },
      [",C"] = { "clean_solution", desc = "[.NET] clean solution" },
      [",r"] = { "run_project", desc = "[.NET] run project" },
      [",d"] = { "debug", desc = "[.NET] debug project" },
      [",t"] = { "test", desc = "[.NET] test project" },
      [",w"] = { "watch", desc = "[.NET] watch run/test/build" },
      [",l"] = { "choose_launch_profile", desc = "[.NET] choose launch profile" },
      -- `<space>` does it too, where it is not the leader: LazyVim unmaps it
      [",n"] = { "toggle_nested", desc = "[.NET] show/hide nested files" },
    },
  },
  renderers = {
    directory = {
      { "indent" },
      { "icon" },
      { "name" },
      { "diagnostics" },
      { "git_status" },
    },
    file = {
      { "indent" },
      { "icon" },
      { "name" },
      { "diagnostics" },
      { "git_status" },
    },
  },
}

-- follow_current_file runs on every buffer switch: an error there is logged
-- each time but shown once, rather than on every switch or never.
local follow_warned = false

local function on_buffer_enter()
  local ok, err = pcall(function()
    local manager = require("neo-tree.sources.manager")
    require("dotnet-tree.reveal").follow(manager.get_state(M.name), manager.get_path_to_reveal())
  end)
  if ok then
    return
  end
  pcall(function()
    require("neo-tree.log").debug("[dotnet-tree] follow_current_file failed: ", err)
  end)
  if not follow_warned then
    follow_warned = true
    vim.notify("[dotnet-tree] follow_current_file failed: " .. tostring(err), vim.log.levels.WARN)
  end
end

local function find_default_sln(cwd)
  return require("dotnet-tree.parser.solution").find(cwd)[1]
end

-- Decide what the tree has open (`state.dotnet_sln`), and return the solution
-- file that was open until now when it is gone (a checkout, a `.sln` migrated
-- to `.slnx`). It is kept in `state.dotnet_lost`, to go back to it when it
-- returns.
--
-- With no solution file the directory itself is opened, for the projects
-- below it. That is never remembered: a solution is looked for every time.
---@param state table
---@return string|nil gone
local function resolve(state)
  local lost = state.dotnet_lost
  if lost and lost.cwd == state.path and vim.fn.filereadable(lost.sln) == 1 then
    state.dotnet_sln, state.dotnet_lost = lost.sln, nil
    return nil
  end
  local current = state.dotnet_sln
  local gone = current and not vim.uv.fs_stat(current) and current or nil
  if current and not gone and not require("dotnet-tree.parser.solution").is_virtual(current) then
    return nil
  end
  if gone and not (lost and lost.cwd == state.path) then
    state.dotnet_lost = { sln = gone, cwd = state.path }
  end
  local persisted = require("dotnet-tree.store").get(state.path)
  if persisted and vim.fn.filereadable(persisted) == 1 then
    state.dotnet_sln = persisted
  else
    state.dotnet_sln = find_default_sln(state.path) or vim.fs.normalize(state.path)
  end
  return gone
end

function M.setup(config, _)
  local group = vim.api.nvim_create_augroup("DotnetTreeAutoRefresh", { clear = true })

  if config and config.follow_current_file and config.follow_current_file.enabled then
    require("neo-tree.sources.manager").subscribe(M.name, {
      event = require("neo-tree.events").VIM_BUFFER_ENTER,
      -- must not return true: neo-tree drops a handler that does
      handler = function()
        on_buffer_enter()
      end,
    })
  end

  local refresh = require("dotnet-tree.refresh")

  -- Roslyn publishes diagnostics all the time while you type. The counts are
  -- read from their own index (components.lua), so a redraw shows them; a
  -- rebuild here used to rescan the solution and block on git each time (#49).
  local diag_pending = false
  vim.api.nvim_create_autocmd("DiagnosticChanged", {
    group = group,
    callback = function()
      if diag_pending then
        return
      end
      diag_pending = true
      vim.defer_fn(function()
        diag_pending = false
        refresh.redraw()
      end, 200)
    end,
  })

  vim.api.nvim_create_autocmd("BufWritePost", {
    group = group,
    callback = function(args)
      -- `args.file` is the name as typed (`src/New.cs`); the caches and the
      -- tree's index are keyed by absolute path.
      local path = vim.fs.normalize(vim.api.nvim_buf_get_name(args.buf))
      if path == "" then
        return
      end
      if path:match("%.slnx?$") then
        require("dotnet-tree.parser.solution").invalidate(path)
        require("dotnet-tree.parser.csproj").invalidate()
      elseif path:match("Directory%.Packages%.props$") then
        require("dotnet-tree.parser.cpm").invalidate(path)
      elseif path:match("Directory%.Build%.props$") then
        require("dotnet-tree.parser.props").invalidate(path)
      elseif path:match("%.[cfv][sb]?proj$") then
        require("dotnet-tree.parser.csproj").invalidate(path)
      elseif path:match("Directory%.Build%.targets$") or require("dotnet-tree.parser.props").was_read(path) then
        -- What an F# project imports decides which of its files are dimmed
        require("dotnet-tree.parser.props").invalidate(path)
      else
        -- Any other file: its git marker, or a new node when it is new.
        refresh.on_write(path)
        return
      end
      refresh.rebuild()
    end,
  })

  -- A commit, a checkout or a `dotnet new` done outside Neovim changes files
  -- and markers without any write here: look again when back from another
  -- terminal or from a suspend, out of a terminal buffer such as lazygit, and
  -- after `:!` (#52, #61). Fugitive says so itself.
  vim.api.nvim_create_autocmd({ "FocusGained", "VimResume", "TermClose", "ShellCmdPost" }, {
    group = group,
    callback = function()
      refresh.on_outside_change()
    end,
  })
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "FugitiveChanged",
    callback = function()
      refresh.on_outside_change()
    end,
  })

  vim.api.nvim_create_autocmd("TabEnter", {
    group = group,
    callback = function()
      refresh.on_tab_enter()
    end,
  })

  -- nuget.nvim changes projects with dotnet, outside any buffer: BufWritePost never sees it
  require("dotnet-tree.nuget").watch(group, refresh.rebuild)
end

function M.navigate(state, path, path_to_reveal, callback, async)
  local renderer = require("neo-tree.ui.renderer")
  state.path = state.path or vim.fn.getcwd()

  local gone = resolve(state)
  local items, err
  local snapshot = require("dotnet-tree.snapshot")
  -- Kept when the build fails too, so that the solution coming back is noticed
  state.dotnet_snapshot = snapshot.record(function()
    local dirs
    if state.dotnet_lost then
      snapshot.stamp(state.dotnet_lost.sln)
    end
    items, err, dirs = require("dotnet-tree.tree").build(state.dotnet_sln, { nesting = state.nesting })
    return dirs
  end)
  -- neo-tree does not render in a tab that is not current. Its own
  -- `state.dirty` is left set, so `:Neotree` always builds again.
  state.dotnet_stale = state.tabid ~= nil and state.tabid ~= vim.api.nvim_get_current_tabpage()
  if not items then
    -- Nothing is shown, so no event is to look anything up in the old tree
    state.dotnet_index = nil
    local level = vim.log.levels.ERROR
    if require("dotnet-tree.parser.solution").is_virtual(state.dotnet_sln) then
      -- Nothing to open here: not an error, and nothing for the commands to act on
      level = vim.log.levels.WARN
      state.dotnet_sln = nil
    end
    -- Said again to whoever asks, not at every rebuild an event starts
    local message = "[dotnet-tree] " .. tostring(err)
    if message ~= state.dotnet_failure or not require("dotnet-tree.refresh").is_rebuilding() then
      vim.notify(message, level)
    end
    state.dotnet_failure = message
    renderer.show_nodes({}, state)
    if callback then
      callback()
    end
    return
  end

  state.dotnet_failure = nil
  if gone and gone ~= state.dotnet_sln then
    local message = "[dotnet-tree] %s is gone: showing %s"
    vim.notify(message:format(gone, state.dotnet_sln), vim.log.levels.WARN)
  end

  local reveal = require("dotnet-tree.reveal")
  state.dotnet_index = reveal.index(items)
  local restore_view = reveal.save_view(state)
  renderer.show_nodes(items, state)
  restore_view()
  -- The build painted the git status known before it; ask for the current one.
  require("dotnet-tree.refresh").git(require("dotnet-tree.parser.solution").dir(state.dotnet_sln))

  -- node ids are not paths here, so `:Neotree reveal` goes through the index.
  -- A file no node shows is not an error: with follow_current_file every
  -- :Neotree is an implied reveal of whatever buffer is current.
  local reveal_id = reveal.lookup(state.dotnet_index, path_to_reveal)
  if reveal_id then
    local ok, reveal_err = pcall(reveal.focus, state, reveal_id)
    if not ok then
      local msg = "[dotnet-tree] could not reveal " .. path_to_reveal .. ": " .. tostring(reveal_err)
      vim.notify(msg, vim.log.levels.ERROR)
    end
  end

  if callback then
    callback()
  end
end

return M
