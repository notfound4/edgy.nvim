local api = vim.api
local animate = require("edgy.animate")
local config = require("edgy.config")
local layout = require("edgy.layout")

local project = "edgy_test_project"
local settings = "edgy_test_config"
local symbols = "edgy_test_symbols"
local right_ft = "edgy_test_right"
local notify

local function pane(ft)
  local main = api.nvim_get_current_win()
  vim.cmd("belowright new")
  local win = api.nvim_get_current_win()
  vim.bo.bufhidden = "wipe"
  vim.bo.filetype = ft
  api.nvim_set_current_win(main)
  return win
end

local function bar(pos)
  return config.layout[pos or "left"]
end

local function window(win)
  for _, pos in ipairs({ "left", "right" }) do
    for _, w in ipairs(bar(pos).wins) do
      if w.win == win then
        return w
      end
    end
  end
  error("Edgy did not manage window " .. win)
end

local function setup(left, opts)
  require("edgy").setup(vim.tbl_deep_extend("force", {
    animate = { enabled = false },
    options = { left = { size = 20, interactive_resize = true }, right = { size = 24 } },
    left = left,
    right = { right_ft },
    wo = { winbar = false },
  }, opts or {}))
end

-- Keep the assertion on Neovim geometry separate from the targets: a solver
-- can calculate correct targets but still apply an infeasible split resize.
local function dimensions(dim, wins)
  return vim.tbl_map(api["nvim_win_get_" .. dim], wins)
end

local function check(dim, wins, expected)
  assert.are.same(expected, dimensions(dim, wins))
  assert.are.same(
    expected,
    vim.tbl_map(function(win)
      return window(win)[dim]
    end, wins)
  )
end

local function resize(win, dim, delta)
  window(win):resize(dim, delta)
  -- Flush the normal layout entry point without depending on UI event timing.
  layout.update()
end

local selected_case = vim.env.EDGY_TEST_CASE
local function case(name, fn)
  if not selected_case or selected_case == name then
    it(name, fn)
  end
end

describe("left interactive resize", function()
  before_each(function()
    notify = vim.notify
    vim.o.columns = 140
    vim.o.lines = 39
    vim.o.laststatus = 0
    vim.o.showtabline = 0
    vim.o.cmdheight = 1
    vim.o.winheight = 1
    vim.o.winwidth = 1
    vim.o.equalalways = false
    vim.o.winminheight = 0
    vim.o.winminwidth = 1
  end)

  after_each(function()
    vim.notify = notify
    animate.stop()
    vim.cmd("silent! tabonly!")
    vim.cmd("silent! only!")
    vim.cmd("enew!")
    layout.update()
    -- Flush scheduled layout work and closed placeholder windows before the next grid resize.
    vim.wait(100)
  end)

  case("uses the highest configured visible width minimum and reverses immediately", function()
    local a, b = pane(project), pane(symbols)
    setup({ { ft = project, size = { width = 24 } }, symbols })
    local wins = { a, b }
    check("width", wins, { 24, 24 })
    resize(a, "width", 6)
    check("width", wins, { 30, 30 })
    for _, win in ipairs({ a, b, a, b }) do
      resize(win, "width", -10)
      check("width", wins, { 24, 24 })
    end
    resize(b, "width", 2)
    check("width", wins, { 26, 26 })
  end)

  case("reverses from the accepted upper width through either sibling", function()
    local a, b = pane(project), pane(symbols)
    setup({ project, symbols })
    for _, pair in ipairs({ { a, b }, { b, a } }) do
      local request = vim.o.columns * 2
      resize(pair[1], "width", request)
      local accepted = api.nvim_win_get_width(a)
      assert.is_true(accepted > 20 and accepted < request)
      assert.are.equal(accepted, api.nvim_win_get_width(b))
      resize(pair[2], "width", -2)
      check("width", { a, b }, { accepted - 2, accepted - 2 })
    end
  end)

  case("transfers a conserved two-pane budget and reverses at both limits", function()
    local a, b = pane(project), pane(symbols)
    setup({ project, symbols })
    local wins = { a, b }
    local heights = dimensions("height", wins)
    local total = heights[1] + heights[2]
    assert.are.equal(37, total)
    resize(a, "height", 2)
    check("height", wins, { heights[1] + 2, heights[2] - 2 })
    resize(a, "height", 100)
    resize(a, "height", 2)
    check("height", wins, { total - 1, 1 })
    resize(a, "height", -2)
    check("height", wins, { total - 3, 3 })
    resize(a, "height", -100)
    resize(a, "height", -2)
    check("height", wins, { 1, total - 1 })
    resize(a, "height", 2)
    check("height", wins, { 3, total - 3 })
  end)

  case("shrinks Explorer to one row after first shrinking auto-sized Symbols", function()
    local explorer, outline = pane(project), pane(symbols)
    setup({ { ft = project, title = "Explorer", size = { height = 0.5 } }, { ft = symbols, title = "Symbols" } })
    local wins = { explorer, outline }
    local initial = dimensions("height", wins)
    assert.are.equal(37, initial[1] + initial[2])
    resize(outline, "height", -2)
    check("height", wins, { initial[1] + 2, initial[2] - 2 })
    for height = initial[1], 1, -2 do
      resize(explorer, "height", -2)
      check("height", wins, { height, 37 - height })
    end
    resize(explorer, "height", -2)
    check("height", wins, { 1, 36 })
  end)

  case("reserves one row for auto Symbols and transfers with only the nearest neighbor", function()
    local a, b, c = pane(project), pane(settings), pane(symbols)
    setup({
      { ft = project, title = "Project", size = { height = 0.5 } },
      { ft = settings, title = "Config", size = { height = 0.5 } },
      { ft = symbols, title = "Symbols" },
    })
    local wins = { a, b, c }
    assert.are.same(
      wins,
      vim.tbl_map(function(w)
        return w.win
      end, bar().wins)
    )
    check("height", wins, { 18, 17, 1 })
    resize(b, "height", 100) -- below is at minimum; fall back to Project above
    check("height", wins, { 1, 34, 1 })
    bar():equalize()
    check("height", wins, { 18, 17, 1 })
    resize(b, "height", -4)
    check("height", wins, { 18, 13, 5 })
    resize(b, "height", 100) -- partial transfer; do not cascade to Project
    check("height", wins, { 18, 17, 1 })
    resize(c, "height", 2) -- no pane below Symbols, so use Config above
    check("height", wins, { 18, 15, 3 })
  end)

  case("honors the Neovim winbar minimum during allocation and transfer", function()
    local a, b, c = pane(project), pane(settings), pane(symbols)
    setup({
      { ft = project, size = { height = 0.5 } },
      { ft = settings, size = { height = 0.5 } },
      symbols,
    }, { wo = { winbar = true } })
    local wins = { a, b, c }
    check("height", wins, { 17, 17, 2 })
    resize(c, "height", -2)
    check("height", wins, { 17, 17, 2 })
    resize(c, "height", 2)
    check("height", wins, { 17, 15, 4 })
  end)

  case("skips hidden panes and pinned placeholders without changing their footprints", function()
    local a, hidden, c = pane(project), pane(settings), pane(symbols)
    setup({ project, { ft = settings, collapsed = true }, { ft = "edgy_test_pinned", pinned = true }, symbols })
    local pinned = assert(bar().views[3].pinned_win).win
    local wins = { a, hidden, pinned, c }
    local h = dimensions("height", wins)
    assert.are.same({ 1, 1 }, { h[2], h[3] })
    resize(a, "height", -2)
    check("height", wins, { h[1] - 2, h[2], h[3], h[4] + 2 })
  end)

  case("keeps allocations per tab and equalizes only the current tab", function()
    local t1 = api.nvim_get_current_tabpage()
    local a, b = pane(project), pane(symbols)
    setup({ project, symbols })
    local initial = dimensions("height", { a, b })
    resize(a, "width", 12)
    resize(a, "height", 4)
    vim.cmd("tabnew")
    local t2 = api.nvim_get_current_tabpage()
    local c, d = pane(project), pane(symbols)
    layout.update()
    check("width", { c, d }, { 20, 20 })
    check("height", { c, d }, initial)
    resize(d, "width", 6)
    resize(c, "height", -2)
    api.nvim_set_current_tabpage(t1)
    layout.update()
    check("width", { a, b }, { 32, 32 })
    check("height", { a, b }, { initial[1] + 4, initial[2] - 4 })
    bar():equalize()
    layout.update()
    check("width", { a, b }, { 20, 20 })
    check("height", { a, b }, initial)
    api.nvim_set_current_tabpage(t2)
    layout.update()
    check("width", { c, d }, { 26, 26 })
    check("height", { c, d }, { initial[1] - 2, initial[2] + 2 })
    vim.cmd("tabclose!")
    layout.update()
    assert.is_false(api.nvim_tabpage_is_valid(t2))
    check("width", { a, b }, { 20, 20 })
    check("height", { a, b }, initial)
  end)

  case("resets one dimension independently, or both with equalize", function()
    local a, b = pane(project), pane(symbols)
    setup({ project, symbols })
    local wins = { a, b }
    local initial = dimensions("height", wins)
    resize(a, "width", 10)
    resize(a, "height", -4)
    resize(b, "width")
    check("width", wins, { 20, 20 })
    check("height", wins, { initial[1] - 4, initial[2] + 4 })
    resize(a, "width", 10)
    resize(b, "height")
    check("width", wins, { 30, 30 })
    check("height", wins, initial)
    resize(a, "height", 4)
    bar():equalize()
    layout.update()
    check("width", wins, { 20, 20 })
    check("height", wins, initial)
  end)

  case("preserves shared width but resets individual heights on membership changes", function()
    local a, b = pane(project), pane(symbols)
    setup({ { ft = project, size = { height = 0.5 } }, symbols })
    local wins = { a, b }
    local initial = dimensions("height", wins)
    resize(a, "width", 10)
    resize(a, "height", -4)
    local original_cmd = vim.cmd
    vim.cmd = function(command, ...)
      -- Neovim 0.12 headless can assert while redrawing statuslines during this split transition.
      if command == "redrawstatus!" then
        return
      end
      return original_cmd(command, ...)
    end
    window(b):hide()
    layout.update()
    check("width", wins, { 30, 30 })
    check("height", wins, { 36, 1 })
    window(b):show()
    layout.update()
    check("width", wins, { 30, 30 })
    check("height", wins, initial)
    resize(a, "height", 4)
    window(b):close()
    layout.update()
    check("width", { a }, { 30 })
    check("height", { a }, { 38 })
    b = pane(symbols)
    layout.update()
    check("width", { a, b }, { 30, 30 })
    check("height", { a, b }, initial)
    vim.cmd = original_cmd
  end)

  case("leaves non-opt-in left and stock right width overrides per window", function()
    local a, b, c, d = pane(project), pane(symbols), pane(right_ft), pane(right_ft)
    setup({ project, symbols }, { options = { left = { interactive_resize = false } } })
    for _, pair in ipairs({ { a, b, 20 }, { c, d, 24 } }) do
      local first, sibling, minimum = unpack(pair)
      resize(first, "width", 8)
      resize(sibling, "width", -2)
      check("width", { first, sibling }, { minimum + 8, minimum + 8 })
    end
  end)

  case("warns once when animation disables the opt-in and keeps the stock resize path", function()
    local a, b = pane(project), pane(symbols)
    local warnings = {}
    vim.notify = function(msg, level)
      if level == vim.log.levels.WARN and tostring(msg):lower():find("interactive", 1, true) then
        warnings[#warnings + 1] = msg
      end
    end
    setup({ project, symbols }, { animate = { enabled = true, fps = 60, cps = 6000 } })
    local function settle()
      assert.is_true(vim.wait(1000, function()
        return not animate.is_active()
      end))
    end
    settle()
    resize(a, "width", 8)
    settle()
    resize(b, "width", -2)
    settle()
    check("width", { a, b }, { 28, 28 })
    assert.is_true(vim.wait(1000, function()
      return #warnings > 0
    end))
    assert.are.equal(1, #warnings)
  end)

  -- Keep the headless grid resize last: Neovim 0.12 can otherwise carry stale
  -- grid state into the next test even after the windows are closed.
  case("reconciles left width against a stock right sidebar when the terminal shrinks", function()
    local a, b, r = pane(project), pane(symbols), pane(right_ft)
    setup({ project, symbols })
    resize(r, "width", 6)
    check("width", { r }, { 30 })
    resize(a, "width", 75)
    check("width", { a, b }, { 95, 95 })
    local function terminal_resize(columns)
      local eventignore = vim.o.eventignore
      vim.o.eventignore = "all"
      vim.o.columns = columns
      local fixed = {}
      for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        fixed[win] = vim.wo[win].winfixwidth
        vim.wo[win].winfixwidth = false
      end
      -- Changing columns does not reflow an existing headless grid by itself.
      vim.cmd("wincmd =")
      for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        vim.wo[win].winfixwidth = fixed[win]
      end
      vim.o.eventignore = eventignore
      layout.update()
    end
    terminal_resize(75)
    local accepted = api.nvim_win_get_width(a)
    assert.is_true(accepted >= 20 and accepted < 95)
    check("width", { a, b }, { accepted, accepted })
    check("width", { r }, { 30 })
    terminal_resize(140)
    check("width", { a, b }, { accepted, accepted })
    resize(b, "width", -2)
    check("width", { a, b }, { accepted - 2, accepted - 2 })
    check("width", { r }, { 30 })
  end)
end)
