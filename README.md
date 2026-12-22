# 🪟 edgy.nvim

A Neovim plugin to easily create and manage predefined window layouts,
bringing a new edge to your workflow.

![image](https://github.com/folke/edgy.nvim/assets/292349/35e2b30c-4099-4f37-8830-48584529bfd5)

## ✨ Features

- 🔄 Automatically move windows (including floating windows) in a pre-defined layout
- 📐 Manage layouts while keeping your main editor splits untouched.
- 🔧 Personalize **edgebar** window options to fit your style.
- 📌 Pinned views are always shown in the edgebar even when they have no windows.
- ⌨️ Make navigation easier with personalized buffer-local _keymaps_ for **edgebar** windows.
- 🎆 Pretty animations (works well with [mini.animate](https://github.com/echasnovski/mini.animate))
- 🧩 Works with any plugin. Check [Show and Tell](https://github.com/folke/edgy.nvim/discussions/categories/show-and-tell)
  for snippets to integrate even better
  with plugins like [neo-tree.nvim](https://github.com/nvim-neo-tree/neo-tree.nvim),
  [bufferline.nvim](https://github.com/akinsho/bufferline.nvim)

## ⚠️ Limitations

- fully **collapsing** windows only works with the global statusline.
- **edgebar** windows can not be **resized** like normal windows.
  It's tricky to detect if a window was resized by the user or by a plugin.
  Check the config section about `keys`. Regular window keymaps have been added
  for resizing windows.
- requires **Neovim >= 0.9.2** or **Neovim >= 0.10.0 (after June 5, 2023)**
  for proper folding. If you're on an older nightly, you can set `fix_win_height`
  to `true` to make it work.
- some flickering may occur when windows are being moved in their
  correct position. Should be minimal, but may be more visible for some plugins
  that don't set the buffer `filetype` during the frame where the window was created.

## 📦 Installation

Install the plugin with your preferred package manager:

[lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "folke/edgy.nvim",
  event = "VeryLazy",
  opts = {}
}
```

> If you're not using **lazy.nvim**, make sure to call `require("edgy").setup(opts?)`.

Recommended **Neovim** options:

```lua
-- views can only be fully collapsed with the global statusline
vim.opt.laststatus = 3
-- Default splitting will cause your main splits to jump when opening an edgebar.
-- To prevent this, set `splitkeep` to either `screen` or `topline`.
vim.opt.splitkeep = "screen"
```

## ⚙️ Configuration

**edgy.nvim** comes with the following defaults:

```lua
{
  left = {}, ---@type (Edgy.View.Opts|string)[]
  bottom = {}, ---@type (Edgy.View.Opts|string)[]
  right = {}, ---@type (Edgy.View.Opts|string)[]
  top = {}, ---@type (Edgy.View.Opts|string)[]

  ---@type table<Edgy.Pos, {size?:number | fun():number, min_size?:integer, wo?:vim.wo, interactive_resize?:boolean}>
  options = {
    left = { size = 30, min_size = 1, interactive_resize = false },
    bottom = { size = 10, min_size = 1, interactive_resize = false },
    right = { size = 30, min_size = 1, interactive_resize = false },
    top = { size = 10, min_size = 1, interactive_resize = false },
  },
  -- edgebar animations
  animate = {
    enabled = true,
    fps = 100, -- frames per second
    cps = 120, -- cells per second
    on_begin = function()
      vim.g.minianimate_disable = true
    end,
    on_end = function()
      vim.g.minianimate_disable = false
    end,
    -- Spinner for pinned views that are loading.
    -- if you have noice.nvim installed, you can use any spinner from it, like:
    -- spinner = require("noice.util.spinners").spinners.circleFull,
    spinner = {
      frames = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" },
      interval = 80,
    },
  },
  -- enable this to exit Neovim when only edgy windows are left
  exit_when_last = false,
  -- close edgy when all windows are hidden instead of opening one of them
  -- disable to always keep at least one edgy split visible in each open section
  close_when_all_hidden = true,
  -- global window options for edgebar windows
  ---@type vim.wo
  wo = {
    -- Setting to `true`, will add an edgy winbar.
    -- Setting to `false`, won't set any winbar.
    -- Setting to a string, will set the winbar to that string.
    winbar = true,
    winfixwidth = true,
    winfixheight = false,
    winhighlight = "WinBar:EdgyWinBar,Normal:EdgyNormal",
    spell = false,
    signcolumn = "no",
  },
  -- buffer-local keymaps to be added to edgebar buffers.
  -- Existing buffer-local keymaps will never be overridden.
  -- Set to false to disable a builtin.
  ---@type table<string, fun(win:Edgy.Window)|false>
  keys = {
    -- close window
    ["q"] = function(win)
      win:close()
    end,
    -- hide window
    ["<c-q>"] = function(win)
      win:hide()
    end,
    -- close sidebar
    ["Q"] = function(win)
      win.view.edgebar:close()
    end,
    -- next open window
    ["]w"] = function(win)
      win:next({ visible = true, focus = true })
    end,
    -- previous open window
    ["[w"] = function(win)
      win:prev({ visible = true, focus = true })
    end,
    -- next loaded window
    ["]W"] = function(win)
      win:next({ pinned = false, focus = true })
    end,
    -- prev loaded window
    ["[W"] = function(win)
      win:prev({ pinned = false, focus = true })
    end,
    -- increase width
    ["<c-w>>"] = function(win)
      win:resize("width", 2)
    end,
    -- decrease width
    ["<c-w><lt>"] = function(win)
      win:resize("width", -2)
    end,
    -- increase height
    ["<c-w>+"] = function(win)
      win:resize("height", 2)
    end,
    -- decrease height
    ["<c-w>-"] = function(win)
      win:resize("height", -2)
    end,
    -- reset all custom sizing
    ["<c-w>="] = function(win)
      win.view.edgebar:equalize()
    end,
  },
  icons = {
    closed = " ",
    open = " ",
  },
  -- enable this on Neovim <= 0.10.0 to properly fold edgebar windows.
  -- Not needed on a nightly build >= June 5, 2023.
  fix_win_height = vim.fn.has("nvim-0.10.0") == 0,
}
```

### 👁️ `Edgy.View.Opts`

| **Property**  | **Type**                       | **Description**                                                                                             |
| --------------| ------------------------------ | ----------------------------------------------------------------------------------------------------------- |
| **ft**        | `string`                       | File type of the view                                                                                       |
| **filter**    | `fun(buf:buffer, win:window)?` | Optional function to filter buffers and windows                                                             |
| **title**     | `string?` or `fun():string`    | Optional title of the view. Defaults to the capitalized filetype                                            |
| **size**      | `{ width?, height? }`         | Preferred dimensions with interactive resizing; stock sizing uses the shared dimension as a minimum.        |
| **min_size**  | `{ width?: integer, height?: integer }` | Optional per-view minimum dimensions for [interactive resizing](#interactive-resizing).          |
| **pinned**    | `boolean?`                     | If true, the view will always be shown in the edgebar even when it has no windows                           |
| **collapsed** | `boolean?`                     | If true, the view will be initially closed/collapsed in the edgebar                                         |
| **open**      | `fun()` or `string`            | Function or command to open a pinned view                                                                   |
| **wo**        | `vim.wo?`                      | View-specific window options                                                                                |

### Interactive resizing

Interactive resizing is off by default. Opt in independently for any position with animations disabled. Positions you leave off keep stock resizing:

```lua
require("edgy").setup({
  animate = { enabled = false },
  options = {
    left = { interactive_resize = true },
    right = { interactive_resize = true },
    top = { interactive_resize = true },
    bottom = { interactive_resize = true },
  },
  -- Your existing views and other options...
})
```

Consumers continue to use the same API for both dimensions:

```lua
local win = require("edgy").get_win()
win:resize("width", 2) -- shared on left/right; individual on top/bottom
win:resize("height", -2) -- individual on left/right; shared on top/bottom
win:resize("width", nil) -- reset only width
win.view.edgebar:equalize() -- reset both dimensions
```

The **shared** dimension sizes the whole bar: width for left/right, height for top/bottom. The **individual** dimension sizes each pane: height for left/right, width for top/bottom. Consumers that detect the capability can still use `require("edgy.resize").enabled(edgebar)`.

#### Preferred sizes and minimum sizes

On interactive edgebars, `options.<pos>.size` is the preferred shared size and `view.size` gives preferred view dimensions. Integer, fractional and function-based preferences use the existing size resolution. Shared fractions are based on terminal columns or lines. For the shared preference, only expanded visible views contribute:

| Explicit edgebar `size` | Expanded visible view preferences | Shared preference |
| --- | --- | --- |
| No | None | Built-in default: 30 columns or 10 rows |
| No | Present | Largest view preference |
| Yes | None | Explicit edgebar preference |
| Yes | Present | Larger of the explicit edgebar preference and the largest view preference |

Omitting `size` is different from explicitly supplying the default value. This sidebar starts at 20% of terminal width (28 columns at 140 columns) but can shrink to five columns:

```lua
require("edgy").setup({
  animate = { enabled = false },
  options = {
    left = { interactive_resize = true, min_size = 1 }, -- `size` intentionally omitted
  },
  left = {
    { ft = "example_tree", size = { width = 0.2, height = 0.5 }, min_size = { width = 5, height = 10 } },
  },
})
```

`options.<pos>.min_size` is a scalar shared minimum and defaults to one cell. `view.min_size` supplies optional per-axis minima. Both take positive integer cell counts, not fractions or functions. As with the allocation targets, height **includes the winbar** if present, but not statuslines or split separators. Width excludes the vertical split separator. Stock sizing, including the animation-enabled fallback, keeps its old `size` semantics and ignores valid `min_size` settings.

- **Shared:** The minimum is the largest of the edgebar minimum, expanded visible views' `min_size` on the shared axis, and natural geometry. Automatic sizing raises a smaller preference to this minimum when feasible.
- **Individual:** Each expanded pane requests at least the larger of its `min_size` on the individual axis and its natural minimum. A smaller preference cannot override a feasible minimum.
- **Natural geometry:** An expanded pane normally needs at least one column and one row of content, plus one row if it has a winbar. A winbar can truncate horizontally.
- **Collapse and reopening:** Hidden panes and pinned placeholders keep their physical footprints when space permits but do not contribute expanded preferences or minima. Reopening a pane reapplies its expanded settings. Edgy does not collapse panes to make the bounds fit.

**Migrating an interactive configuration:** If you used `options.left.size = 30` as a hard floor, add `options.left.min_size = 30`; keep `size = 30` if you also want that explicit preference. If a view used `size.width = 25` to impose a floor, set `min_size.width = 25` on that view. No migration is needed for stock positions.

#### When minima do not fit

The individual allocator reserves natural minima and collapsed footprints when possible. It divides the remaining space proportionally to each pane's requested increase above its natural minimum, rounding to whole cells and breaking ties in layout order. If even the natural minima and footprints do not fit, Edgy trims the footprints first, then degrades to the geometry Neovim can represent.

In an over-constrained individual layout, an explicit resize can redistribute space down to the natural minima rather than being blocked by the proportional starting sizes. Neovim's accepted sizes become the next resize baseline; rejected deltas do not accumulate. Edgy reapplies full minima when the budget permits. For a shared dimension, Neovim may clamp the entire bar, especially when bars compete; Edgy uses the accepted size and retries a blocked configured floor when the available geometry changes. There is no global allocation pass across bars.

#### Shared and individual resizing

- A shared resize starts from Neovim's current accepted dimension and can move below or above the preference, between the effective minimum and the available geometry. One accepted manual value is kept per tab and edgebar position. Rejected requests do not accumulate, so reversing at a limit takes effect immediately when there is room.
- An individual resize tries the nearest visible, eligible pane below, then above on left/right bars, or right, then left on top/bottom bars. Hidden panes and pinned placeholders are skipped: they reserve one row in left/right bars, or their title's display width plus three columns in top/bottom bars, when space permits. Growth is bounded by the neighbor's minimum; shrinking is bounded by the active pane's minimum.
- Only one neighbor participates per call. A partial transfer is clamped, and the policy does not cascade to a more distant pane. Other panes keep their sizes.

#### Reset and lifecycle

| Operation | Shared manual size | Individual manual sizes |
| --- | --- | --- |
| `Window:resize(dim, nil)` | Reset only when `dim` is the shared dimension | Reset only when `dim` is the individual dimension |
| `Edgebar:equalize()` | Reset for the current tab/bar | Reset for the current tab/bar |
| Hide/show, close/reopen, reorder, or membership change | Preserved | Reset to the feasible configured allocation |
| Terminal resize | Reconciled with the accepted, clamped geometry | Refit to the new available budget |
| Tab switch/close | Restored per tab; closed tabs pruned on refresh | Restored per tab; closed tabs pruned on refresh |

Without a manual shared size, initial layout, resets, equalization and layout refreshes use the current shared preference. A new or expanded pane's higher preference does not replace a manual size. Its higher minimum can temporarily raise the accepted size; when that minimum no longer applies, the saved manual size still governs.

Direct writes to `vim.w.edgy_width` or `vim.w.edgy_height` are not consumer inputs to this policy; use `Window:resize()` instead.

#### Current limitations and future evolutions

- **Animation:** if `animate.enabled = true`, Edgy warns once and retains stock resizing. Animated target reconciliation is a future evolution.
- **Bounds:** Configurable maxima and dynamic minima are not supported. Neovim has the final say when the grid or competing splits cannot honor all bounds.
- **Membership persistence:** preserving individual manual allocations across hide/show, close/reopen, and other membership changes is a future evolution. This iteration deliberately resets them while retaining the shared manual size.

## 🚀 Usage

Just open windows/buffers as you normally do, but now they will be displayed
in your layout.

### ⌨️ Keymaps for Edgebar Windows

| **Keymap** | **Description**         |
| ---------- | ----------------------- |
| `q`        | Close the window        |
| `<c-q>`    | Hide the window         |
| `Q`        | Close the edgebar       |
| `]w`, `[w` | Next/Prev open window   |
| `]W`, `[W` | Next/Prev loaded window |

### 🔌 API

- `require("edgy").select(pos?, filter?)` select a window with `vim.ui.select`
  in the given position or in all edgebars using an optional filter
- `require("edgy").close(pos?)` close all edgebars or a edgebar in the given position
- `require("edgy").open(pos?)` open all pinned views in the given position
- `require("edgy").toggle(pos?)` toggle all pinned views in the given position
- `require("edgy").goto_main()` move the cursor to the last focused main window
- `require("edgy").get_win(window?)` get the Edgy.Window object for the given window
  or the current window

## 🪟 Example Setup

```lua
{
  "folke/edgy.nvim",
  event = "VeryLazy",
  init = function()
    vim.opt.laststatus = 3
    vim.opt.splitkeep = "screen"
  end,
  opts = {
    bottom = {
      -- toggleterm / lazyterm at the bottom with a height of 40% of the screen
      {
        ft = "toggleterm",
        size = { height = 0.4 },
        -- exclude floating windows
        filter = function(buf, win)
          return vim.api.nvim_win_get_config(win).relative == ""
        end,
      },
      {
        ft = "lazyterm",
        title = "LazyTerm",
        size = { height = 0.4 },
        filter = function(buf)
          return not vim.b[buf].lazyterm_cmd
        end,
      },
      "Trouble",
      { ft = "qf", title = "QuickFix" },
      {
        ft = "help",
        size = { height = 20 },
        -- only show help buffers
        filter = function(buf)
          return vim.bo[buf].buftype == "help"
        end,
      },
      { ft = "spectre_panel", size = { height = 0.4 } },
    },
    left = {
      -- Neo-tree filesystem always takes half the screen height
      {
        title = "Neo-Tree",
        ft = "neo-tree",
        filter = function(buf)
          return vim.b[buf].neo_tree_source == "filesystem"
        end,
        size = { height = 0.5 },
      },
      {
        title = "Neo-Tree Git",
        ft = "neo-tree",
        filter = function(buf)
          return vim.b[buf].neo_tree_source == "git_status"
        end,
        pinned = true,
        collapsed = true, -- show window as closed/collapsed on start
        open = "Neotree position=right git_status",
      },
      {
        title = "Neo-Tree Buffers",
        ft = "neo-tree",
        filter = function(buf)
          return vim.b[buf].neo_tree_source == "buffers"
        end,
        pinned = true,
        collapsed = true, -- show window as closed/collapsed on start
        open = "Neotree position=top buffers",
      },
      {
        title = function()
          local buf_name = vim.api.nvim_buf_get_name(0) or "[No Name]"
          return vim.fn.fnamemodify(buf_name, ":t")
        end,
        ft = "Outline",
        pinned = true,
        open = "SymbolsOutlineOpen",
        
      },
      -- any other neo-tree windows
      "neo-tree",
    },
  },
}
```

## 🐯 Tips & tricks

- disable edgy for a window/buffer by setting `vim.b[buf].edgy_disable`
  or `vim.w[win].edgy_disable`. You can even set this after the facts.
  Edgy will then expunge the window from the layout.

- check the [Show and Tell](https://github.com/folke/edgy.nvim/discussions/categories/show-and-tell)
  section of the github discussions for snippets for better integration
  with plugins like [neo-tree.nvim](https://github.com/nvim-neo-tree/neo-tree.nvim),
  [bufferline.nvim](https://github.com/akinsho/bufferline.nvim), ...
