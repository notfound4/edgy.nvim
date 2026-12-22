-- Fixture for scripts/tui-smoke. Loaded by the attached --clean Neovim.
local api = vim.api
vim.opt.runtimepath:prepend(assert(vim.env.EDGY_TUI_SMOKE_ROOT))
vim.o.laststatus = 3
vim.o.showtabline = 0
vim.o.cmdheight = 1

local function pane(ft)
  local main = api.nvim_get_current_win()
  vim.cmd("belowright new")
  local win = api.nvim_get_current_win()
  vim.bo.bufhidden = "wipe"
  vim.bo.filetype = ft
  api.nvim_set_current_win(main)
  return win
end

local a, b, sidebar = pane("edgy_smoke_a"), pane("edgy_smoke_b"), pane("edgy_smoke_sidebar")
local config = require("edgy.config")
local opts = {
  animate = { enabled = false },
  options = {
    top = { size = 6, interactive_resize = true },
    left = { size = 22, min_size = 5 },
  },
  top = {
    { ft = "edgy_smoke_a", min_size = { width = 55, height = 9 } },
    { ft = "edgy_smoke_b", title = "B", min_size = { width = 55 } },
  },
  left = { "edgy_smoke_sidebar" },
  wo = { winbar = false },
}
require("edgy").setup(opts)

local resized = 0
api.nvim_create_autocmd("VimResized", {
  callback = function()
    resized = resized + 1
  end,
})

local function window(edge, id)
  for _, win in ipairs(config.layout[edge].wins) do
    if win.win == id then
      return win
    end
  end
end

local function same(label, expected, actual)
  assert(
    vim.deep_equal(expected, actual),
    ("%s: expected %s, got %s"):format(label, vim.inspect(expected), vim.inspect(actual))
  )
end

local function check(columns, widths, events, visible, side_width, top_height)
  side_width = side_width or 22
  top_height = top_height or 9
  -- Retry assertions only. The normal VimResized/debounced layout path must
  -- settle without forcing a layout update or editing the Neovim grid.
  local failure
  local ok = vim.wait(2000, function()
    local passed
    passed, failure = pcall(function()
      local ui = api.nvim_list_uis()[1]
      assert(ui and not ui.ext_multigrid, "expected an attached terminal UI")
      same("UI width", columns, ui.width)
      same("columns", columns, vim.o.columns)
      assert(resized >= events, "VimResized did not fire")
      local wa, wb = assert(window("top", a)), assert(window("top", b))
      local ws = assert(window("left", sidebar))
      same("visible", visible, wb.visible)
      same("width geometry", widths, { api.nvim_win_get_width(a), api.nvim_win_get_width(b) })
      same("width targets", widths, { wa.width, wb.width })
      same("height geometry", { top_height, top_height }, { api.nvim_win_get_height(a), api.nvim_win_get_height(b) })
      same("height targets", { top_height, top_height }, { wa.height, wb.height })
      same("competing sidebar width", { side_width, side_width }, { api.nvim_win_get_width(sidebar), ws.width })
      local first, second = vim.fn.win_screenpos(a), vim.fn.win_screenpos(b)
      same("adjacent top panes", { first[1], first[2] + widths[1] + 1 }, second)
    end)
    return passed
  end, 20)
  assert(ok, failure)
end

local stages = {
  initial = function()
    check(140, { 58, 58 }, 0, true)
  end,
  shrink = function()
    -- 81 - 22 (left edge) - 2 (separators) = 57. Both expanded panes
    -- have the same minimum; the odd remainder goes to the first pane.
    check(81, { 29, 28 }, 1, true)
  end,
  regrow = function()
    check(140, { 58, 58 }, 2, true)
    assert(window("top", a)):resize("width", 100)
    check(140, { 61, 55 }, 2, true)
  end,
  collapse = function()
    assert(window("top", b)):hide()
    -- The collapsed pane reserves its title width plus three cells, not 55.
    check(140, { 112, 4 }, 2, false)
  end,
  reopen = function()
    assert(window("top", b)):show(true)
    check(140, { 58, 58 }, 2, true)
  end,
  independent_resets = function()
    local wa, wb = assert(window("top", a)), assert(window("top", b))
    wa:resize("width", 2)
    check(140, { 60, 56 }, 2, true)
    wb:resize("height", 2)
    check(140, { 60, 56 }, 2, true, nil, 11)
    wa:resize("height")
    check(140, { 60, 56 }, 2, true)
    wb:resize("height", 2)
    wa:resize("width")
    check(140, { 58, 58 }, 2, true, nil, 11)
    wb:resize("height")
    check(140, { 58, 58 }, 2, true)
  end,
  manual = function()
    opts.options.left.interactive_resize = true
    require("edgy").setup(opts)
    check(140, { 58, 58 }, 2, true)
    local side = assert(window("left", sidebar))
    side:resize("width", -4)
    check(140, { 60, 60 }, 2, true, 18)
    side:resize("width", -100)
    check(140, { 67, 66 }, 2, true, 5)
    side:resize("width", -100)
    check(140, { 67, 66 }, 2, true, 5)
    side:resize("width", 2)
    check(140, { 66, 65 }, 2, true, 7)
    side:resize("width")
    check(140, { 58, 58 }, 2, true)
    side:resize("width", -4)
    check(140, { 60, 60 }, 2, true, 18)
    config.layout.left:equalize()
    check(140, { 58, 58 }, 2, true)
  end,
}

function _G.edgy_tui_smoke(stage)
  local ok, err = xpcall(assert(stages[stage]), debug.traceback)
  return ok and "ok" or err
end
vim.g.edgy_tui_smoke_ready = 1
