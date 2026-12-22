local api = vim.api
local animate = require("edgy.animate")
local config = require("edgy.config")
local interactive = require("edgy.resize")
local layout = require("edgy.layout")

local project = "edgy_test_project"
local settings = "edgy_test_config"
local symbols = "edgy_test_symbols"
local right_ft = "edgy_test_right"
local positions = { "left", "right", "top", "bottom" }
local notify

local function pane(ft, vertical)
  local main = api.nvim_get_current_win()
  vim.cmd(vertical and "botright 2vnew" or "belowright new")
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
  for _, pos in ipairs(positions) do
    for _, w in ipairs(bar(pos) and bar(pos).wins or {}) do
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

local function check_stale(ref, wins)
  local function snapshot()
    local ret = { states = vim.deepcopy(interactive.states), windows = {} }
    for _, win in ipairs(wins) do
      ret.windows[win] = {
        width = api.nvim_win_get_width(win),
        height = api.nvim_win_get_height(win),
        edgy_width = vim.w[win].edgy_width,
        edgy_height = vim.w[win].edgy_height,
      }
    end
    return ret
  end

  local original = snapshot()
  for _, win in ipairs(wins) do
    vim.w[win].edgy_width = 42
    vim.w[win].edgy_height = 7
  end
  local update = layout.update
  local calls = 0
  layout.update = function()
    calls = calls + 1
  end
  local ok, err = pcall(function()
    local failures = {}
    for _, op in ipairs({ { "width", 3 }, { "height", 2 }, { "width" }, { "height" } }) do
      local before = snapshot()
      local called, failure = pcall(ref.resize, ref, unpack(op))
      local label = op[1] .. (op[2] and " delta" or " reset")
      if not called then
        failures[#failures + 1] = label .. " errored: " .. tostring(failure)
      end
      if calls ~= 0 then
        failures[#failures + 1] = label .. " called layout.update"
      end
      if not vim.deep_equal(before, snapshot()) then
        failures[#failures + 1] = label .. " changed resize state, geometry, or window overrides"
      end
      calls = 0
    end
    assert.are.same({}, failures)
  end)
  layout.update = update
  for _, win in ipairs(wins) do
    vim.w[win].edgy_width = original.windows[win].edgy_width
    vim.w[win].edgy_height = original.windows[win].edgy_height
  end
  assert(ok, err)
end

local function check_not_managed(win, pos)
  for _, w in ipairs(bar(pos).wins) do
    assert.are_not.equal(win, w.win)
  end
end

local selected_case = vim.env.EDGY_TEST_CASE
local function case(name, fn)
  if not selected_case or selected_case == name then
    it(name, fn)
  end
end

local function axes(pos)
  if pos == "left" or pos == "right" then
    return "width", "height", 20, vim.o.lines - vim.o.cmdheight
  end
  return "height", "width", 6, vim.o.columns
end

local function setup_edges(edges, extra)
  local opts = { options = {}, animate = { enabled = false }, wo = { winbar = false } }
  for pos, edge in pairs(edges) do
    local _, _, size = axes(pos)
    opts[pos] = edge.views
    opts.options[pos] = { size = size, interactive_resize = edge.active }
  end
  require("edgy").setup(vim.tbl_deep_extend("force", opts, extra or {}))
end

local function check_split_positions(pos, wins)
  local shared, individual = axes(pos)
  local axis = shared == "width" and "row" or "col"
  local at = function(win)
    return vim.fn.win_screenpos(win)[axis == "row" and 1 or 2]
  end
  for i = 2, #wins do
    local previous = wins[i - 1]
    assert.are.equal(at(previous) + api["nvim_win_get_" .. individual](previous) + 1, at(wins[i]))
  end
end

local function exercise_edge(pos)
  local shared, individual, base, span = axes(pos)
  local a, b, c = pane(project), pane(settings), pane(symbols)
  local wins = { a, b, c }
  setup_edges({
    [pos] = {
      active = true,
      views = {
        { ft = project, size = { [shared] = base + 2, [individual] = span * 2 } },
        { ft = settings, size = { [individual] = span * 2 } },
        symbols,
      },
    },
  })
  for _, other in ipairs(positions) do
    assert.are.equal(other == pos, interactive.enabled(bar(other)))
  end
  local budget = span - 2
  local initial = { math.ceil((budget - 1) / 2), math.floor((budget - 1) / 2), 1 }
  local minimum = base + 2
  check(individual, wins, initial)
  check_split_positions(pos, wins)
  check(shared, wins, { minimum, minimum, minimum })

  resize(b, individual, -4)
  check(individual, wins, { initial[1], initial[2] - 4, 5 })
  resize(b, individual, span) -- use only the next pane, even when it cannot supply the entire request
  check(individual, wins, initial)
  resize(b, individual, span) -- the next pane is now blocked; fall back to the previous pane
  check(individual, wins, { 1, budget - 2, 1 })
  resize(c, individual, 2)
  check(individual, wins, { 1, budget - 4, 3 })
  check_split_positions(pos, wins)

  resize(a, shared, -span)
  check(shared, wins, { minimum, minimum, minimum })
  resize(c, shared, 2)
  check(shared, wins, { minimum + 2, minimum + 2, minimum + 2 })
  resize(a, shared, span * 10)
  local max = api["nvim_win_get_" .. shared](a)
  local grid = shared == "width" and vim.o.columns or vim.o.lines
  assert.is_true(max > minimum + 2 and max < grid)
  check(shared, wins, { max, max, max })
  resize(c, shared, -2)
  check(shared, wins, { max - 2, max - 2, max - 2 })
  resize(a, shared)
  check(shared, wins, { minimum, minimum, minimum })
  check(individual, wins, { 1, budget - 4, 3 })
  resize(a, shared, 3)
  resize(c, individual)
  check(shared, wins, { minimum + 3, minimum + 3, minimum + 3 })
  check(individual, wins, initial)
  resize(a, individual, -2)
  bar(pos):equalize()
  layout.update()
  check(shared, wins, { minimum, minimum, minimum })
  check(individual, wins, initial)
end

local function exercise_pair(pos)
  local shared, individual, base, span = axes(pos)
  local a, b = pane(project), pane(symbols)
  local wins = { a, b }
  setup_edges({ [pos] = { views = { project, symbols }, active = true } }, { wo = { winbar = true } })
  local budget = span - 1
  local minimum = individual == "height" and 2 or 1
  assert.is_not.equal("", vim.wo[a].winbar)
  check(individual, wins, { math.ceil(budget / 2), math.floor(budget / 2) })
  resize(a, individual, span)
  check(individual, wins, { budget - minimum, minimum })
  resize(a, individual, -2)
  check(individual, wins, { budget - minimum - 2, minimum + 2 })
  resize(a, individual, -span)
  check(individual, wins, { minimum, budget - minimum })
  resize(a, individual, 2)
  check(individual, wins, { minimum + 2, budget - minimum - 2 })
  check(shared, wins, { base, base })
  check_split_positions(pos, wins)
end

describe("interactive resize", function()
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
    local retained = window(a)
    vim.cmd("tabnew")
    local t2 = api.nvim_get_current_tabpage()
    local c, d = pane(project), pane(symbols)
    layout.update()
    check("width", { c, d }, { 20, 20 })
    check("height", { c, d }, initial)
    resize(d, "width", 6)
    resize(c, "height", -2)
    assert.are.equal(t1, api.nvim_win_get_tabpage(retained.win))
    assert.are.equal(t2, api.nvim_get_current_tabpage())
    check_not_managed(a)
    check_stale(retained, { a, b, c, d })
    api.nvim_set_current_tabpage(t1)
    layout.update()
    retained = window(a)
    vim.cmd("noautocmd tabnext " .. api.nvim_tabpage_get_number(t2))
    assert.are.equal(t2, api.nvim_get_current_tabpage())
    assert.is_true(rawequal(retained, window(a)))
    check_stale(retained, { a, b, c, d })
    vim.cmd("noautocmd tabnext " .. api.nvim_tabpage_get_number(t1))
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

  case("ignores a retained reference closed before layout refreshes membership", function()
    local a, b = pane(project), pane(symbols)
    setup({ project, symbols })
    resize(a, "width", 8)
    local retained = window(a)
    api.nvim_win_close(a, true)
    assert.is_false(api.nvim_win_is_valid(a))
    assert.is_true(rawequal(retained, window(a)))
    check_stale(retained, { b })
    check_stale(window(b), { b })
    layout.update()
    resize(b, "width", 2)
    check("width", { b }, { 30 })
  end)

  case("ignores a retained reference after its window becomes unmanaged", function()
    local a, b = pane(project), pane(symbols)
    setup({ project, symbols })
    resize(a, "width", 8)
    local retained = window(a)
    vim.w[a].edgy_disable = true
    layout.update()
    assert.is_true(api.nvim_win_is_valid(a))
    check_not_managed(a)
    check_not_managed(a, "right")
    check_stale(retained, { a, b })
    resize(b, "width", 2)
    check("width", { b }, { 30 })
  end)

  case("ignores a retained left reference after its window moves to the stock right edgebar", function()
    local a, b = pane(project), pane(symbols)
    setup({ project, symbols })
    resize(a, "width", 8)
    local retained = window(a)
    vim.bo[api.nvim_win_get_buf(a)].filetype = right_ft
    layout.update()
    local fresh = window(a)
    check_not_managed(a)
    assert.is_true(rawequal(bar("right"), fresh.view.edgebar))
    assert.is_false(rawequal(retained, fresh))
    check_stale(retained, { a, b })
    resize(a, "width", 6)
    check("width", { a, b }, { 30, 28 })
  end)

  case("ignores a replaced reference with the same window ID and left edgebar", function()
    local a, b = pane(project), pane(symbols)
    setup({ project, settings, symbols })
    resize(a, "width", 8)
    local retained = window(a)
    vim.bo[api.nvim_win_get_buf(a)].filetype = settings
    layout.update()
    local fresh = window(a)
    assert.are.equal(retained.win, fresh.win)
    assert.is_true(rawequal(retained.view.edgebar, fresh.view.edgebar))
    assert.is_false(rawequal(retained, fresh))
    local wins = { a, b }
    check_stale(retained, wins)
    local initial = dimensions("height", wins)
    resize(a, "height", 2)
    check("height", wins, { initial[1] + 2, initial[2] - 2 })
    resize(a, "width", 2)
    check("width", wins, { 30, 30 })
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

  case("right clamps oversized splits and resizes either dimension independently", function()
    exercise_edge("right")
  end)

  case("top clamps oversized splits and resizes either dimension independently", function()
    exercise_edge("top")
  end)

  case("bottom clamps oversized splits and resizes either dimension independently", function()
    exercise_edge("bottom")
  end)

  case("right two-pane transfers account for winbars at both limits", function()
    exercise_pair("right")
  end)

  case("top two-pane transfers account for separators and minimum widths", function()
    exercise_pair("top")
  end)

  case("bottom two-pane transfers account for separators and minimum widths", function()
    exercise_pair("bottom")
  end)

  case("keeps collapsed and pinned horizontal footprints out of transfers", function()
    local a, hidden, c = pane(project), pane(settings), pane(symbols)
    setup_edges({
      top = {
        active = true,
        views = {
          project,
          { ft = settings, title = "Config", collapsed = true },
          { ft = "edgy_test_pin", title = "Pin", pinned = true },
          symbols,
        },
      },
    })
    local pinned = assert(bar("top").views[3].pinned_win).win
    local wins = { a, hidden, pinned, c }
    local widths = dimensions("width", wins)
    assert.are.same({ 9, 6 }, { widths[2], widths[3] })
    assert.are.equal(vim.o.columns - 3, widths[1] + widths[2] + widths[3] + widths[4])
    resize(hidden, "width", 2)
    resize(pinned, "width", -2)
    check("width", wins, widths)
    resize(a, "width", -4)
    check("width", wins, { widths[1] - 4, widths[2], widths[3], widths[4] + 4 })
    check_split_positions("top", wins)
  end)

  case("mixes default and explicitly disabled stock edges with an opted-in top", function()
    local top = { pane("edgy_top_a", true), pane("edgy_top_b", true) }
    local right = { pane("edgy_right_a", true), pane("edgy_right_b", true) }
    local bottom = { pane("edgy_bottom_a", true), pane("edgy_bottom_b", true) }
    setup_edges({
      top = { active = true, views = { "edgy_top_a", "edgy_top_b" } },
      right = { views = { "edgy_right_a", "edgy_right_b" } },
      bottom = { active = false, views = { "edgy_bottom_a", "edgy_bottom_b" } },
    })
    for _, pos in ipairs(positions) do
      assert.are.equal(pos == "top", interactive.enabled(bar(pos)))
    end
    for _, pair in ipairs({ { "top", top }, { "right", right }, { "bottom", bottom } }) do
      local pos, wins = unpack(pair)
      local shared, _, base = axes(pos)
      resize(wins[1], shared, 3)
      resize(wins[2], shared, -1)
      local expected = base + (pos == "top" and 2 or 3)
      check(shared, wins, { expected, expected })
    end
    check("height", top, { 8, 8 })
  end)

  case("isolates four simultaneously active positions and equalizes only the selected edge", function()
    local edges, panes = {}, {}
    for _, pos in ipairs(positions) do
      local first, second = "edgy_" .. pos .. "_a", "edgy_" .. pos .. "_b"
      edges[pos] = { active = true, views = { first, second } }
      panes[pos] = { pane(first, true), pane(second, true) }
    end
    setup_edges(edges)
    for i, pos in ipairs(positions) do
      assert.is_true(interactive.enabled(bar(pos)))
      local shared = axes(pos)
      resize(panes[pos][1], shared, i)
    end
    local adjusted = {}
    for _, pos in ipairs(positions) do
      local _, individual = axes(pos)
      local wins = panes[pos]
      local initial = dimensions(individual, wins)
      resize(wins[1], individual, 2)
      adjusted[pos] = { initial[1] + 2, initial[2] - 2 }
      check(individual, wins, adjusted[pos])
    end
    for i, pos in ipairs(positions) do
      local shared, individual, base = axes(pos)
      check(shared, panes[pos], { base + i, base + i })
      check(individual, panes[pos], adjusted[pos])
    end
    bar("right"):equalize()
    layout.update()
    for i, pos in ipairs(positions) do
      local shared, individual, base = axes(pos)
      local expected = pos == "right" and base or base + i
      check(shared, panes[pos], { expected, expected })
      -- Left and right have the same span before and after the right edge narrows.
      if pos == "left" then
        check(individual, panes[pos], adjusted[pos])
      elseif pos == "right" then
        local budget = adjusted[pos][1] + adjusted[pos][2]
        check(individual, panes[pos], { math.ceil(budget / 2), math.floor(budget / 2) })
      end
    end
  end)

  case("keeps horizontal tab allocations separate and rejects off-tab references", function()
    local first_tab = api.nvim_get_current_tabpage()
    local a, b = pane(project), pane(symbols)
    setup_edges({ bottom = { active = true, views = { project, symbols } } })
    local initial = dimensions("width", { a, b })
    resize(a, "width", 4)
    resize(b, "height", 2)
    local retained = window(a)

    vim.cmd("tabnew")
    local second_tab = api.nvim_get_current_tabpage()
    local c, d = pane(project), pane(symbols)
    layout.update()
    check_stale(retained, { a, b, c, d })
    check("width", { c, d }, initial)
    check("height", { c, d }, { 6, 6 })
    resize(c, "width", -3)
    resize(d, "height", 4)

    api.nvim_set_current_tabpage(first_tab)
    layout.update()
    check("width", { a, b }, { initial[1] + 4, initial[2] - 4 })
    check("height", { a, b }, { 8, 8 })
    bar("bottom"):equalize()
    layout.update()
    check("width", { a, b }, initial)
    check("height", { a, b }, { 6, 6 })
    api.nvim_set_current_tabpage(second_tab)
    layout.update()
    check("width", { c, d }, { initial[1] - 3, initial[2] + 3 })
    check("height", { c, d }, { 10, 10 })
    assert.is_not_nil(interactive.states[second_tab].bottom)
    vim.cmd("tabclose!")
    layout.update()
    assert.is_false(api.nvim_tabpage_is_valid(second_tab))
    assert.is_nil(interactive.states[second_tab])
    assert.are.equal(first_tab, api.nvim_get_current_tabpage())
    check("width", { a, b }, initial)
    check("height", { a, b }, { 6, 6 })
  end)

  case("retains shared sizes but resets allocations when a pane moves between active horizontal edges", function()
    local a, b, c, d = pane(project), pane(symbols), pane(right_ft), pane("edgy_bottom_b")
    setup_edges({
      top = { active = true, views = { project, symbols } },
      bottom = { active = true, views = { right_ft, "edgy_bottom_b" } },
    })
    resize(a, "height", 3)
    resize(c, "height", 5)
    resize(a, "width", 9)
    resize(c, "width", -7)
    local retained = window(a)
    vim.bo[api.nvim_win_get_buf(a)].filetype = right_ft
    layout.update()
    assert.is_true(rawequal(bar("bottom"), window(a).view.edgebar))
    assert.is_false(rawequal(retained, window(a)))
    check_not_managed(a, "top")
    check_stale(retained, { a, b, c, d })
    check("height", { b }, { 9 })
    check("width", { b }, { vim.o.columns })
    local bottom = vim.tbl_map(function(w)
      return w.win
    end, bar("bottom").wins)
    assert.are.equal(3, #bottom)
    check("height", bottom, { 11, 11, 11 })
    check("width", bottom, { 46, 46, 46 })
    resize(bottom[2], "width", 2)
    check("width", bottom, { 46, 48, 44 })
    check("width", { b }, { vim.o.columns })
  end)

  case("warns once for multiple animated opt-ins without requiring left and uses stock horizontal resize", function()
    local top = { pane(project), pane(symbols) }
    local bottom = { pane(settings), pane(right_ft) }
    local warnings = {}
    vim.notify = function(msg, level)
      if level == vim.log.levels.WARN and tostring(msg):lower():find("interactive", 1, true) then
        warnings[#warnings + 1] = msg
      end
    end
    setup_edges({
      top = { active = true, views = { project, symbols } },
      bottom = { active = true, views = { settings, right_ft } },
    }, { animate = { enabled = true, fps = 60, cps = 6000 } })
    local function settle()
      assert.is_true(vim.wait(1000, function()
        return not animate.is_active()
      end))
    end
    settle()
    for _, pair in ipairs({ { "top", top }, { "bottom", bottom } }) do
      local pos, wins = unpack(pair)
      assert.is_false(interactive.enabled(bar(pos)))
      resize(wins[1], "height", 3)
      settle()
      resize(wins[2], "height", -1)
      settle()
      check("height", wins, { 9, 9 })
    end
    assert.is_true(vim.wait(1000, function()
      return #warnings > 0
    end))
    assert.are.equal(1, #warnings)
  end)

  case("reconciles horizontal split allocations when the terminal shrinks and regrows", function()
    local a, b, stock = pane(project), pane(symbols), pane(right_ft)
    setup_edges({
      top = { active = true, views = { project, symbols } },
      left = { views = { right_ft } },
    })
    local wins = { a, b }
    resize(stock, "width", 2)
    check("width", { stock }, { 22 })
    resize(a, "height", 3)
    check("height", wins, { 9, 9 })
    resize(a, "width", 200)
    -- Reserve the 22-column stock bar and its separator, plus the top panes' separator.
    check("width", wins, { 115, 1 })

    terminal_resize(80)
    check("width", wins, { 55, 1 })
    check_split_positions("top", wins)
    check("height", wins, { 9, 9 })
    check("width", { stock }, { 22 })
    terminal_resize(140)
    check("width", wins, { 85, 31 })
    check("width", { stock }, { 22 })
    resize(b, "width", 2)
    check("width", wins, { 83, 33 })
    check_split_positions("top", wins)
    check("height", wins, { 9, 9 })
    check("width", { stock }, { 22 })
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
