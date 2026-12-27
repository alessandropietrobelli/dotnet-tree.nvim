# Changelog

All notable changes to this project are documented here.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
While the version stays below `1.0.0`, breaking changes to configuration and
mappings may land in a minor release; they will always be listed here.

## [Unreleased]

## [0.5.0] - 2026-12-27

### Added

- **A directory without a solution shows its projects.** When the working directory has no
  `.sln` or `.slnx`, the `.csproj`, `.fsproj` and `.vbproj` files below it are listed, flat,
  under a solution named after the directory, and everything on a project works as usual. `,B`
  and `,C` work when there is one project; removing a project, solution folders and solution
  items need a solution file. `,s` offers the solutions found further down, and the way back to
  the projects, and a solution created in the directory takes over. The search skips `bin`,
  `obj`, `node_modules` and dot directories, follows no symlink, stops at 8 levels or 5,000
  directories, and does not run in the home directory or at the root of the disk
  ([#53](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/53))
- **The tree notices changes made outside Neovim**: a `git checkout`, a
  `dotnet new`, files created, deleted or renamed by another program. When
  Neovim gets the focus back or resumes, a terminal closes or a `:!` command
  ends, it compares the disk with what it was built from and is rebuilt if
  that changed, once the changes have stopped. Open folders, the node under the
  cursor and the scroll position stay. `R` was needed before, also after
  switching between two clean branches. Without a solution file, a new project
  or solution shows up the same way
  ([#52](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/52))
- Saving `Directory.Build.props` rebuilds the tree, as saving
  `Directory.Packages.props` does
- Files a project links from outside its directory, such as
  `<Compile Include="..\Shared\Version.cs" Link="Properties\Version.cs" />`,
  show under it at their link path, with a link icon; patterns
  (`..\Shared\**\*.cs`) too. They open, and show their diagnostics and git
  status, but are not renamed, moved, copied or deleted from there, since other
  projects may use the same file. One that is not on disk is marked `missing`
  ([#54](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/54))
- Files on disk that the project leaves out, with a `Remove`, an `Exclude` or
  `DefaultItemExcludes`, are dimmed instead of looking like part of it
  ([#54](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/54))
- Renaming, moving or deleting a file or folder that other projects of the
  solution link says which ones, as their project files are not rewritten
  ([#54](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/54))
- F# projects list their files in compile order, the order of the
  `<Compile Include>` items, instead of by name; a folder is where its first
  compiled file is, and files that are not compiled follow. `.fs` and `.fsi`
  files on disk that the project does not list are dimmed
  ([#58](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/58))
- Related files are nested under the one they belong to: `appsettings.*.json`
  under `appsettings.json`, `.razor.cs`, `.razor.css` and `.razor.js` under the
  `.razor`, `.cshtml.cs` and `.cshtml.css` under the `.cshtml`, `.Designer.cs`
  under the `.resx`. `,n` or `<space>` expands the parent: LazyVim unmaps
  `<space>`. The new `nesting` option turns it off, or adds rules in the shape of
  neo-tree's `nesting_rules`
  ([#55](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/55),
  [#86](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/86))
- Moving `.cs` files to another folder, with `m` or by cut and paste, or moving
  or renaming a folder that holds some, offers to update their namespace to the
  one of the new folder. It asks once for the whole operation. A file whose
  namespace was not the one of its old folder, that declares several, or that
  holds a partial type (`.razor.cs` files too) is left as it is, and a message
  says why. References and `using` lines in other files are not updated
  ([#71](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/71))

### Fixed

- **A solution file that goes away no longer leaves the tree empty.** After a checkout without
  it, or a `.sln` migrated to `.slnx`, `R` and even reopening the tree only repeated
  `cannot stat`. The tree now says so and shows another solution of the directory, or its
  projects, and goes back when the file does
- A project, solution or props file that another program changes twice within
  one second is read again: the second change used to be missed
- A tree open in another tab is brought up to date when its tab is entered,
  instead of staying as it was until `R`
- **Neovim 0.10 is the oldest version supported**, and the README, the help and
  `:checkhealth` say so: they said 0.9, where the tree could not open. On 0.10
  itself, commands that open a terminal without a folder of their own, such as
  `dotnet add package`, run instead of failing with `E475`
- `n` in an F# project creates a `.fs` module, class or interface, and says to
  list it in the `.fsproj`; it used to create a C# file
  ([#58](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/58))
- Symlinks are listed among the files by name; they could end up anywhere
- The Dependencies, Packages, Projects and Frameworks nodes, and each framework,
  have an icon; they never did. So do the git markers where neo-tree's
  configuration gives none

## [0.4.1] - 2026-12-26

### Fixed

- **Pasting two files with the same name no longer loses one.** With files such
  as two `appsettings.json` from different folders cut together, `p` moved both
  to the same place and one replaced the other. The second is now left where it
  is, still cut, with a message; the same goes for copies

## [0.4.0] - 2026-11-17

### Changed

- **The keys follow neo-tree's.** Files and folders use the keys neo-tree's
  filesystem source uses, and the .NET actions moved under `,`, which neo-tree
  does not use, so `d` no longer starts a debugger where neo-tree deletes, and
  neo-tree's `s`, `S`, `t` and `w` (open in a split, a tab, a picked window)
  and `e` (toggle auto-expand width) work again. `,` shows the .NET actions in
  a window and waits for the key, so a pause after it does not run `r`
  (rename) or `d` (delete) instead
  ([#50](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/50)):

  | Action | 0.3 | Now |
  |---|---|---|
  | select solution | `s` | `,s` |
  | edit `.csproj` | `e` | `,e` |
  | add package / reference | `a` | `,a` (and `a` on Packages or Projects) |
  | build / build solution | `b` / `B` | `,b` / `,B` |
  | clean / clean solution | `c` / `C` | `,c` / `,C` |
  | run / debug / test / watch | `r` / `d` / `t` / `w` | `,r` / `,d` / `,t` / `,w` |

  To keep the old keys, map them back in the source's `window.mappings`; the
  README has the snippet.
- A `launchSettings.json` with comments or trailing commas, which `dotnet`
  reads and Visual Studio writes, is read too: `,d` used to ignore it and start
  without its environment. A file that cannot be read at all is reported
  instead of skipped in silence.
- Run, test and watch terminals open side by side in one strip along the
  bottom, sharing its width evenly, instead of stacking up until each one is a
  couple of lines tall.

### Added

- Files and folders are managed from the tree on neo-tree's keys: `a` adds a
  file of any kind (`appsettings.json`, `.cshtml`, not only `.cs` from a
  template) or a folder when the name ends in `/`, `A` adds a folder, `r` and
  `b` rename, `m` moves, `c` copies, `y`, `x` and `p` copy, cut and paste, and
  `d` deletes. `d` on a package, a project reference or a project removes it
  with `dotnet`, after asking, and on a solution item takes it off its folder,
  leaving the file on disk; a renamed or moved solution item keeps its place in
  the solution. `d`, `y` and `x` take a selection of files and folders.
  Renames and moves are sent to the language servers that ask for them
  (`workspace/willRenameFiles`)
  ([#50](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/50)).
- Solution folders can be edited from the tree: `n` on the solution creates
  one, `n` on a solution folder creates a file in its directory and adds it, or
  a subfolder, and `a` on a solution folder adds an existing file. `.sln` and
  `.slnx` are edited as text: only new lines are added, in the file's line
  endings, and the BOM is kept
  ([#66](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/66)).
- A project with several launch profiles (`commandName: Project`) asks which
  one `,r`, `,d` and `,w` → run use, the first time, and remembers the answer
  per project; `,r` and `,w` → run pass it as `--launch-profile`. `,l` on a
  project asks again. A project with one such profile or none starts as before,
  without a question
  ([#51](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/51)).

### Fixed

- `,d` on an Azure Functions app says debugging one is not supported yet and
  points to `,r`, instead of building it and launching its assembly on its
  own, where no function runs. An in-process app was refused as a library
  ([#65](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/65)).
- `n` uses the project's `<RootNamespace>`, from the project or the
  `Directory.Build.props` above it, with `$(MSBuildProjectName)` and
  `$(AssemblyName)` expanded, instead of always the project's name; without one
  it uses MSBuild's default. Folder names that are not valid in C# become valid
  parts (`Read-Models` → `Read_Models`, `event` → `@event`).
- `,d` debugs a project whose `AssemblyName` is written as a property, such as
  `$(ToolName)`, instead of refusing it. MSBuild names the assembly whatever the
  property expands to. When MSBuild cannot be asked, as on an SDK older than 8,
  `,d` stops after the build and says why, quoting MSBuild's error when it
  failed for another reason
  ([#35](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/35)).

## [0.3.2] - 2026-11-08

### Fixed

- The notification that announces a build lists the arguments it runs with: `d`
  now shows `dotnet build Foo.csproj -c Debug`, the build it actually starts,
  instead of leaving out `-c Debug`
  ([#40](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/40)).
- The editor no longer stalls while you type on a large solution. A diagnostics
  change used to rebuild the whole tree, rescanning every project and waiting
  for `git status`; it now only redraws it (on jellyfin, 57 ms down to under
  1 ms). Git status is read in the background, so a full rebuild no longer
  waits for it either. When git fails, the markers already shown are kept and
  the error is reported once, instead of the tree turning clean
  ([#49](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/49)).
- A package pinned with `VersionOverride` shows that version, marked `override`,
  instead of the central version marked `ⓒ`. Central versions come from the
  `Directory.Packages.props` nearest to each project, as MSBuild reads them,
  not from the one nearest to the solution. A nested file that imports the
  root one inherits its versions and can change them with `Update`; a package
  defined in both keeps the root's version, as NuGet does (NU1506). Package
  ids are matched ignoring case
  ([#56](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/56)).
- `r` starts an Azure Functions app. It used to fail from the solution root
  with `An error occurred trying to start process 'func'`: the Worker SDK 2.x
  starts the Functions host from a folder relative to where `dotnet run` was
  launched. `r` now starts in the project's folder; an in-process app or one
  on Worker SDK 1.x, which `dotnet run` cannot start, runs with `func start`.
  `r` and `w` → run stop with a message when `func` is not installed, and
  warn when the app uses `UseDevelopmentStorage=true` and Azurite is not
  listening. `:checkhealth dotnet-tree` reports `func`, and Azurite when an
  app uses it
  ([#57](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/57)).
- `r`, `t` and `w` work on a project whose path contains `%` or `#`, such as
  a `C#` folder: `:terminal` expanded them as file names and failed with
  `E194` or `E499`.
- An `Import` of the file above written without quotes,
  `GetPathOfFileAbove(Directory.Build.props, ...)`, is followed like the
  quoted form; NuGet's documentation writes the `Directory.Packages.props` one
  that way. Before, a project relying on it for its framework had none
  ([#56](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/56)).

### Changed

- `r`, `t` and `w` start in the project's folder, for every project, instead
  of Neovim's working directory: an ASP.NET Core app finds its
  `appsettings.json` wherever Neovim was opened. A project the solution lists
  but that is no longer on disk is reported instead of opening a terminal,
  and `:checkhealth dotnet-tree` names it
  ([#57](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/57)).
- Git markers follow what happens outside Neovim: a commit, a checkout or a
  stash in another terminal, in lazygit or through fugitive. Git is asked again
  when Neovim gets the focus back, when a terminal buffer closes and after
  fugitive changes the repository, and the tree is rebuilt only when the
  status changed
  ([#61](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/61)).
- Files created, deleted or renamed outside Neovim show up on `R`, not at the
  next diagnostics change: that was a side effect of the rebuild removed in
  [#49](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/49),
  until [#52](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/52).
  Writing a new file inside a project from Neovim still adds it to the tree.

## [0.3.1] - 2026-11-07

### Fixed

- The tree now follows neo-tree's `default_component_configs.indent`, so
  expanders configured once for every source show here too. The default
  renderers no longer set `with_expanders = false` on the indent component,
  which overrode the global setting
  ([#46](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/46)).

## [0.3.0] - 2026-11-06

### Added

- `follow_current_file`, the same option the filesystem source has: on
  every buffer switch the tree expands down to the current file and puts the
  cursor on it, keeping the focus in the editor. With `leave_dirs_open =
  false` it closes the folders a previous reveal or follow opened, never one
  you toggled yourself. As with the filesystem source, enabling it makes
  every `:Neotree dotnet-tree` reveal the current file
  (`|dotnet-tree-follow-current-file|`, #43).

### Changed

- The terminal `r`, `t`, `w` and `a` open is named after what it runs and on
  which project — `dotnet-tree://run Api`, `dotnet-tree://watch test
  Api.Tests` — instead of the `term://` command line, and the label is shown
  in the split's winbar, so a run and a watch side by side are told apart. A
  second terminal for the same command gets a number: `run Api (2)`
  (`|dotnet-tree-quickfix|`, #41).
- That terminal buffer is unlisted, so a bufferline no longer shows it next
  to the files, where clicking it opened the terminal in the editor window.
  `:ls!` still lists it (#41).

### Fixed

- `:Neotree reveal` left the cursor on the solution instead of the current
  file. neo-tree hands the source the path to reveal, and `navigate` passed
  it to `renderer.focus_node`, which looks a node up by id; the ids here are
  not paths. The lookup now goes through an index from path to node, and
  the folders above the file are expanded (`|dotnet-tree-reveal|`, #43).

## [0.2.0] - 2026-11-02

### Added

- Works with [nuget.nvim](https://github.com/alessandropietrobelli/nuget.nvim)
  when it is installed: `a` on a project's Packages node opens its Browse tab
  with that project picked, `a` on a package opens it on that package, and the
  tree reloads after nuget.nvim changes packages. Without it, `a` still asks
  for a package name (`|dotnet-tree-nuget|`).
- A "See also" section in the README and in `:help`
  (`|dotnet-tree-see-also|`) pointing to dotnet-counters.nvim and nuget.nvim,
  and a trademark note (`|dotnet-tree-trademarks|`).
- `d` reads `Properties/launchSettings.json` and starts the debugger with what
  the launch profile declares: the environment variables, the arguments from
  `commandLineArgs`, the working directory, and `ASPNETCORE_URLS` from
  `applicationUrl`. On a `dotnet new webapi` that is the difference between
  debugging in Production on port 5000 and debugging in Development on the
  port the profile names — `IsDevelopment()` true, the OpenAPI endpoints
  mapped, `appsettings.Development.json` read. The profile chosen is the one
  `dotnet run` would choose: the first `commandName: Project` one in the file.
  A project with no `launchSettings.json`, or one whose file cannot be read,
  behaves exactly as before.

### Fixed

- `d` now builds the configuration it is about to debug. The build ran with no
  arguments while the query that finds the assembly pinned `Debug`, so a
  `<Configuration>` written without a `Condition` in `Directory.Build.props`
  was enough to make them disagree: either netcoredbg was handed a path the
  build never wrote, or — where the layout pins `<OutputPath>` and the two
  paths collide — it silently loaded the optimised assembly and breakpoints
  were never hit. `b`, `B`, `c` and `C` are unchanged and still respect the
  configuration the project and its props chose.

### Changed

- `b`, `B`, `c` and `C` send their diagnostics to the quickfix list instead of
  running in a `:terminal` split, so a failed build is a list you can jump
  through rather than a buffer you have to read. `r`, `t` and `w` still open a
  terminal, where their output is interactive. The quickfix window opens only
  when the command failed; a successful build is a single message.
- The XML reading that `parser/slnx.lua` already did — quote-aware tag
  boundaries, attribute parsing, entity unescaping — now lives in
  `parser/xml.lua` and is shared with the `.csproj` and
  `Directory.Packages.props` readers. No new parser was written: the `.slnx`
  reader has handled this construct correctly since the first release. It now
  also carries element text, which is what lets the package readers see a
  `<Version>` child. MSBuild is still not evaluated: `Version="$(SerilogVersion)"`
  comes back verbatim, as it always has.

### Added

- The `.csproj` reader returns `is_test_project`, and `d` says so before it
  debugs one. `OutputType` cannot answer that question: an xunit v3 test
  project declares `Exe`, because v3 runs each test assembly as its own
  process — all 16 test projects in the jellyfin checkout this was measured
  against do — so a launcher keyed on `OutputType` alone offers every test
  project in a solution as if it were an application. The signals are an
  explicit `<IsTestProject>` and a `PackageReference` to
  `Microsoft.NET.Test.Sdk`, with the property winning over the package as it
  does in MSBuild. Debugging a test project is not refused, because running a
  suite under the debugger is a real thing to want; it is named, in the message
  and in the dap session.
  ([#24](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/24))

- `d` on a project builds it and then starts netcoredbg on what it built,
  through nvim-dap. The debugger is the usual reason to leave Neovim for an
  IDE, and the gesture is the one the tree is built around: cursor on a
  project, one key, no prompt asking which project. The launch is refused with
  the reason rather than attempted when the project is a library, when
  `OutputType` or `AssemblyName` is an MSBuild property this parser cannot
  evaluate, or when the build fails — in which case the quickfix list with the
  compiler errors is what stays on screen. A multi-targeted project asks which
  framework; a project that declares none is resolved from what the build put
  under `bin/Debug/`. nvim-dap and netcoredbg are both optional: without them
  `d` says what is missing and `:checkhealth dotnet-tree` names it.
  ([#18](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/18))

- `lua/dotnet-tree/build.lua`, with an errorformat that covers the diagnostics
  MSBuild reports without a line and column. Neovim's bundled
  `compiler/dotnet.vim` carries only `%E%f(%l\,%c): %trror %m`, which yields
  zero quickfix entries for a restore failure such as `NU1101` — and a failed
  restore masks compilation, so those errors are the only ones the user gets.
  Duplicate entries are collapsed: MSBuild prints each diagnostic inline and
  again under `Build FAILED.`, and once per target framework.

- The `.csproj` reader now returns `output_type` and `assembly_name`, the two
  properties an action needs before it can point at a project's build output:
  without the first, a launcher targets a library that has no entry point and
  the failure arrives as an opaque runtime error; without the second, the guess
  that the output is named after the project file is silently wrong for every
  project that overrides it. Both are `nil` when the project does not say, and
  the defaults — output type `Library`, assembly name = the project file's
  basename — are left to the caller. A value declared only under a `Condition`
  reads as `nil` rather than being guessed at, and a value written as
  `$(Property)` comes back verbatim: reading XML is not evaluating MSBuild.
  ([#16](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/16))

### Fixed

- `d` built the right project and then looked for its assembly in the wrong
  place whenever the repository moves its output — `<ArtifactsPath>`,
  `<UseArtifactsOutput>`, `<OutputPath>`, `<BaseOutputPath>` or
  `<AppendTargetFrameworkToOutputPath>`. `bin/<Configuration>/<tfm>/` is the
  default layout, not the only one, so the path is now asked of MSBuild
  (`-getProperty:TargetPath`) instead of composed, and the composed path stays
  as the fallback for an SDK older than 8, which does not know the switch —
  there only the default layout is found, since a guess is all that is left.
  That costs nothing for the artifacts layout, which is itself .NET 8 and
  later, and it does mean `<OutputPath>` and `<BaseOutputPath>` stay wrong on
  an SDK that old. The
  query stays a second process on purpose: `dotnet build -getProperty:...`
  prints a path and exits 0 even when compilation failed, which would turn a
  broken build into a debug session on a stale assembly.
- `d` refused an ASP.NET Core project as a library. `OutputType` has no single
  default in MSBuild: the SDK sets it, and `Microsoft.NET.Sdk.Web` and
  `Microsoft.NET.Sdk.Worker` set `Exe`, which is why a web project never writes
  `<OutputType>` and is still an application. The parser now reports the SDK a
  project imports, and the default follows it. A Blazor WebAssembly app is an
  `Exe` by that rule and is refused for its own reason: it runs in the browser,
  where netcoredbg cannot start it.

- A package that declares its version as a `<Version>` child element instead of
  an attribute now keeps that version in `.csproj`, and keeps it in
  `Directory.Packages.props` even when a self-closing entry is declared before
  it. Both readers take the two forms from one element tree, so neither the
  ordering bug in `csproj.lua` — which made the branch written for this form
  unreachable — nor the pattern that ran from the first `<PackageVersion` in a
  file to the first `</PackageVersion>` survives.
  ([#9](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/9))
- `TargetFramework` is read in two shapes it used to miss, which together
  accounted for 15 of the 42 projects in a jellyfin checkout rendering with no
  framework at all. A project that declares none of its own now inherits it
  from the nearest `Directory.Build.props` — the same upward walk, and the same
  stopping rule, already used for `Directory.Packages.props` — and an element
  carrying a `Condition`, such as the `<TargetFramework Condition="'$(TargetFramework)' == ''">`
  default guard, is read from the element tree instead of being missed by a
  pattern that required the bare open tag. MSBuild is still not evaluated: a
  framework written as `$(DefaultTfm)` reads as unknown rather than as a guess,
  an `Import` inside a props file is not followed, and no property other than
  the two framework ones is inherited. A conditional branch is a candidate only
  when nothing unconditional names a framework, so a project that answers
  plainly is never widened by a branch we cannot decide.
  ([#23](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/23))
- A literal `>` inside an attribute value no longer truncates a tag in
  `.csproj` and `Directory.Packages.props`. That `>` is valid XML — XML 1.0
  §2.4 forbids `<` and `&` in an attribute value, not `>` — and MSBuild builds
  such a project without a warning, so a project reference or a package whose
  `Include` sat behind an MSBuild `Condition` disappeared from the tree with no
  error at all. Both attribute orders now read the same.
  ([#10](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/10))

## [0.1.2] - 2026-08-18

Documentation only. No plugin code changed between `v0.1.1` and `v0.1.2`.

### Fixed

- `0.1.1` corrected the install snippet and the troubleshooting entry in the
  README but left `doc/dotnet-tree.txt` behind, so the manual shipped inside
  the tag still carried both defects: an install snippet without
  `lazy = false`, and an error string neo-tree does not raise. Someone with a
  working install who opened `:help dotnet-tree-installation` to set up a
  second machine would have copied the broken recipe back out. The two
  documents now agree.

## [0.1.1] - 2026-08-18

Documentation only. No plugin code changed between `v0.1.0` and `v0.1.1`.

### Fixed

- The lazy.nvim install snippet in the README gave neo-tree only a `keys`
  handler, so on a cold install neither plugin was on the `runtimepath` until
  the mapping was pressed: `:checkhealth dotnet-tree` reported no healthcheck
  found, `:help dotnet-tree` reported `E149`, and `:Neotree` was not yet a
  command — exactly the two steps the README tells you to run first. The
  snippet now sets `lazy = false`, as neo-tree's own README recommends, and
  pins `branch = "v3.x"`.
- The troubleshooting entry quoted an error neo-tree does not raise. Omitting
  `"dotnet-tree"` from `opts.sources` produces
  `neo-tree/command/parser.lua:199: Invalid argument: dotnet-tree`, which is
  what someone searching the error text will have in their clipboard.

## [0.1.0] - 2026-08-18

First public release. Extracted, with its history, from the author's Neovim
configuration, where it had been in daily use on .NET solutions of up to ~200
projects.

### Added

- A neo-tree source, `dotnet-tree`, that renders a solution as the solution
  declares it — solution folders, projects, project references and package
  references — rather than as the files sit on disk.
- Both solution formats: legacy `.sln` and the newer XML `.slnx`. Discovery
  walks the working directory and prefers `.slnx` when a directory holds both.
- Central Package Management: package versions are resolved from the nearest
  `Directory.Packages.props`, found by walking up from the project.
- LSP diagnostics and git status propagated onto tree nodes. With a language
  server doing background analysis over the whole solution, markers appear on
  files that have never been opened, and project rows carry the error and
  warning counts underneath them.
- `dotnet` CLI actions on the node under the cursor: build, clean, run, test,
  watch, add package reference, add project reference, and new file from a
  template with the namespace inferred from the folder.
- Multiple solutions in one repository: pick one with `s`. The choice is
  remembered per working directory in
  `stdpath("state")/dotnet-tree/solutions.json`.
- Auto refresh on `DiagnosticChanged` and on writing `*.csproj`, `*.sln`,
  `*.slnx` or `Directory.Packages.props`.
- `:checkhealth dotnet-tree` — verifies that neo-tree is installed, that the
  source is registered in `opts.sources`, and that `dotnet` is on the `PATH`.
- `:help dotnet-tree` (`doc/dotnet-tree.txt`), with tags regenerated in CI.
- A plenary test suite over the parsers, with fixtures covering the path styles
  and tag shapes real projects contain.
- CI on Neovim stable and nightly: `stylua --check`, `luacheck`, a load check of
  every module, the test suite, and doc tag generation.

### Fixed

- Project references written with forward slashes were silently dropped. The tag
  patterns captured their attribute blob with a negated class that stopped at
  the first slash, so any `Include` holding a POSIX path never matched and the
  reference vanished with no error, leaving `Dependencies > Projects` empty or
  truncated. Forward slashes are what `dotnet add reference` writes on macOS and
  Linux, so this affected most cross-platform repositories. Measured against a
  Jellyfin checkout (42 `.csproj`, 93 declared references): 63 found before, all
  93 after. ([#1](https://github.com/alessandropietrobelli/dotnet-tree.nvim/pull/1))
- References and packages inside XML comments were reported as real
  dependencies. `parser/slnx.lua` stripped comments before scanning;
  `csproj.lua` and `cpm.lua` did not, so the tree could show a package that is
  not there and, under Central Package Management, quote a version that is not
  in force. ([#1](https://github.com/alessandropietrobelli/dotnet-tree.nvim/pull/1))
- Diagnostics were recomputed once per rendered line. The cost of a redraw was
  the product of visible lines and active diagnostics, so on a 50-project
  solution with 300 diagnostics an expand-all cost about 7 s, repeated on every
  `DiagnosticChanged`. Diagnostics are now indexed once per change, keyed by
  path and invalidated by `DiagnosticChanged`. Measured on a deterministic
  50-project / 3000-file corpus: expand-all with 300 diagnostics 7076 ms ->
  910 ms; 600 visible lines with 1000 diagnostics 2828 ms -> 4 ms. The
  component's return values are unchanged, verified by a 414-assertion
  before/after snapshot.
  ([#2](https://github.com/alessandropietrobelli/dotnet-tree.nvim/pull/2))

### Known limitations

- A package that declares its version as a `<Version>` child element instead of
  an attribute loses that version in `.csproj`, but **not** in
  `Directory.Packages.props`. `csproj.lua` has a branch written for exactly this
  form, and it is unreachable: the single-line loop matches the opening tag,
  records the package with an empty version and marks it as seen
  (`csproj.lua:57-64`), so the child-element loop skips it (`csproj.lua:66-72`).
  `cpm.lua` is unaffected because its first loop requires both `Include` and
  `Version` and therefore records nothing for this form (`cpm.lua:35-41`),
  leaving its own child-element branch reachable (`cpm.lua:42-49`). Measured:
  `csproj.lua` returns an empty version, `cpm.lua` returns the declared one.
  Recorded as pending tests. Tracked in
  [#9](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/9),
  and fixed after `0.1.2` — see Unreleased.
- A literal `>` inside an attribute value is **valid** XML — XML 1.0 §2.4
  forbids `<` and `&` in attribute values, not `>` — and MSBuild builds such a
  project without a warning. The tag scanners in `csproj.lua` and `cpm.lua` read
  up to the first `>` regardless of quoting, so they truncate the tag and
  degrade asymmetrically: when the `Include` precedes the offending attribute the
  reference survives, when it follows the reference is dropped with no error.
  This is silent data loss on a file the toolchain accepts, not graceful
  degradation on malformed input. `parser/slnx.lua` already handles the same
  construct correctly (`find_tag_end`, `slnx.lua:86-103`). The rest of the file
  still scans correctly. Asserted in the tests as current behaviour. Tracked in
  [#10](https://github.com/alessandropietrobelli/dotnet-tree.nvim/issues/10),
  and fixed after `0.1.2` — see Unreleased.

[Unreleased]: https://github.com/alessandropietrobelli/dotnet-tree.nvim/compare/v0.5.0...HEAD
[0.5.0]: https://github.com/alessandropietrobelli/dotnet-tree.nvim/compare/v0.4.1...v0.5.0
[0.4.1]: https://github.com/alessandropietrobelli/dotnet-tree.nvim/compare/v0.4.0...v0.4.1
[0.4.0]: https://github.com/alessandropietrobelli/dotnet-tree.nvim/compare/v0.3.2...v0.4.0
[0.3.2]: https://github.com/alessandropietrobelli/dotnet-tree.nvim/compare/v0.3.1...v0.3.2
[0.3.1]: https://github.com/alessandropietrobelli/dotnet-tree.nvim/compare/v0.3.0...v0.3.1
[0.3.0]: https://github.com/alessandropietrobelli/dotnet-tree.nvim/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/alessandropietrobelli/dotnet-tree.nvim/compare/v0.1.2...v0.2.0
[0.1.2]: https://github.com/alessandropietrobelli/dotnet-tree.nvim/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/alessandropietrobelli/dotnet-tree.nvim/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/alessandropietrobelli/dotnet-tree.nvim/releases/tag/v0.1.0
