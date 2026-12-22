local api = vim.api
local animate = require("edgy.animate")
local config = require("edgy.config")
local interactive = require("edgy.resize")
local layout = require("edgy.layout")

local project = "edgy_test_project"
local settings = "edgy_test_config"
local symbols = "edgy_test_symbols"
local right_ft = "edgy_test_right"
local opposite_sibling_ft = "edgy_test_opposite_sibling"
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
        { ft = project, size = { [individual] = span * 2 }, min_size = { [shared] = base + 2 } },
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

local function check_float_changes(dim, wins, accepted, take_calls, noautocmd)
  local failures = {}
  local function unchanged(label)
    assert.are.same(accepted, dimensions(dim, wins))
    layout.update()
    check(dim, wins, accepted)
    local calls = take_calls()
    if #calls > 0 then
      failures[label] = calls
    end
  end
  unchanged("idle")
  local float = api.nvim_open_win(api.nvim_create_buf(false, true), false, {
    noautocmd = noautocmd,
    relative = "editor",
    row = 2,
    col = 2,
    width = 10,
    height = 6,
    style = "minimal",
  })
  local ok, err = xpcall(function()
    unchanged("open")
    api["nvim_win_set_" .. dim](float, 12)
    assert.are.equal(12, api["nvim_win_get_" .. dim](float))
    unchanged("resize")
    api.nvim_win_close(float, true)
    unchanged("close")
    assert.are.same({}, failures)
  end, debug.traceback)
  if api.nvim_win_is_valid(float) then
    api.nvim_win_close(float, true)
  end
  assert(ok, err)
end

local function exercise_opposing(pos, opposite)
  local shared, individual, base, span = axes(pos)
  local a, b = pane(project), pane(symbols)
  local c, d = pane(right_ft), pane(opposite_sibling_ft)
  local wins = { a, b, c, d }
  setup_edges({
    [pos] = { active = true, views = { project, symbols } },
    [opposite] = { active = true, views = { right_ft, opposite_sibling_ft } },
  })

  local function check_shared(first, second)
    check(shared, wins, { first, first, second, second })
  end
  check_shared(base, base)
  local initial = dimensions(individual, wins)
  resize(a, individual, 2)
  resize(c, individual, 3)
  local allocations = { initial[1] + 2, initial[2] - 2, initial[3] + 3, initial[4] - 3 }
  check(individual, wins, allocations)
  resize(b, shared, 4)
  resize(d, shared, 3)
  check_shared(base + 4, base + 3)

  resize(a, shared, span * 10)
  local limit = dimensions(shared, wins)[1]
  assert.is_true(limit > base + 4)
  check_shared(limit, base + 3)
  for _, win in ipairs({ b, a, b }) do
    resize(win, shared, span * 10)
    check_shared(limit, base + 3)
  end
  resize(b, shared, -2)
  check_shared(limit - 2, base + 3)
  resize(b, shared, span * 10)
  check_shared(limit, base + 3)
  resize(a, shared, -2)
  check_shared(limit - 2, base + 3)
  check(individual, wins, allocations)

  resize(a, shared)
  check_shared(base, base + 3)
  check(individual, wins, allocations)
  resize(a, shared, 2)
  resize(b, individual)
  check_shared(base + 2, base + 3)
  check(individual, wins, { initial[1], initial[2], allocations[3], allocations[4] })
  resize(d, shared)
  check_shared(base + 2, base)
  check(individual, wins, { initial[1], initial[2], allocations[3], allocations[4] })
end

local function exercise_min_size(pos)
  local shared, individual, base, span = axes(pos)
  local a, b, c = pane(project), pane(settings), pane(symbols)
  local wins = { a, b, c }
  setup_edges({
    [pos] = {
      active = true,
      views = {
        { ft = project, min_size = { [shared] = base + 3 } },
        { ft = settings, size = { [shared] = base + 2, [individual] = 3 }, min_size = { [individual] = 8 } },
        { ft = symbols, min_size = { [shared] = base + 5, [individual] = 7 } },
      },
    },
  })

  local budget = span - 2
  local first = 1 + math.ceil((budget - 16) / 2)
  local last = budget - first - 8
  local initial = { first, 8, last }
  local shared_min = { base + 5, base + 5, base + 5 }
  check(individual, wins, initial)
  check(shared, wins, shared_min)
  resize(b, shared, -span)
  check(shared, wins, shared_min)
  resize(c, shared, 2)
  check(shared, wins, { base + 7, base + 7, base + 7 })

  resize(b, individual, -span)
  check(individual, wins, initial)
  resize(b, individual, span)
  check(individual, wins, { first, budget - first - 7, 7 })
  resize(b, individual, -2)
  check(individual, wins, { first, budget - first - 9, 9 })
  resize(a, shared)
  check(shared, wins, shared_min)
  check(individual, wins, { first, budget - first - 9, 9 })
  resize(c, shared, 3)
  resize(c, individual)
  check(shared, wins, { base + 8, base + 8, base + 8 })
  check(individual, wins, initial)
  resize(a, individual, -2)
  bar(pos):equalize()
  layout.update()
  check(shared, wins, shared_min)
  check(individual, wins, initial)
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

  case("does not retry a blocked shared size for unrelated float changes", function()
    local a, b, c = pane(project), pane(symbols), pane(right_ft)
    local wins = { a, b, c }
    setup_edges({
      left = { active = true, views = { project, symbols } },
      right = { active = true, views = { { ft = right_ft, min_size = { width = 50 } } } },
    }, { options = { left = { size = 100 } } })
    local state = interactive.states[api.nvim_get_current_tabpage()].left
    layout.update()
    local accepted = dimensions("width", wins)
    check("width", wins, accepted)
    assert.is_true(accepted[1] < 100)
    assert.are.equal(100, assert(state.blocked_shared).size)

    local set_width = api.nvim_win_set_width
    local calls = {}
    api.nvim_win_set_width = function(win, width)
      if vim.tbl_contains(wins, win) then
        calls[#calls + 1] = { win, width }
      end
      return set_width(win, width)
    end
    local ok, err = xpcall(function()
      check_float_changes("width", wins, accepted, function()
        local taken = calls
        calls = {}
        return taken
      end)

      assert.are.equal(100, assert(state.blocked_shared).size)
      resize(b, "width", -1)
      check("width", wins, { accepted[1] - 1, accepted[2] - 1, accepted[3] })
      assert.is_true(#calls > 0)
      resize(b, "width")
      check("width", wins, accepted)
      assert.are.equal(100, assert(state.blocked_shared).size)

      calls = {}
      terminal_resize(180)
      check("width", wins, { 100, 100, 50 })
      assert.is_true(#calls > 0)
      assert.is_nil(state.blocked_shared)

      resize(b, "width", 2)
      check("width", wins, { 102, 102, 50 })
      resize(a, "width", 1000)
      local limit = dimensions("width", wins)[1]
      assert.is_true(limit > 102)
      resize(b, "width", 1000)
      check("width", wins, { limit, limit, 50 })
      resize(b, "width", -1)
      check("width", wins, { limit - 1, limit - 1, 50 })
    end, debug.traceback)
    api.nvim_win_set_width = set_width
    assert(ok, err)
  end)

  case("does not retry a blocked individual size for unrelated float changes", function()
    local main = api.nvim_get_current_win()
    local a, b = pane(project), pane(symbols)
    local wins = { a, b }
    setup({
      { ft = project, collapsed = true },
      { ft = symbols, min_size = { height = 10 } },
    }, { wo = { winbar = true } })
    local collapsed = dimensions("height", wins)
    check("height", wins, collapsed)
    assert.are.equal(1, collapsed[1])

    -- Neovim reserves a content line for the focused pane, in addition to
    -- its winbar. Bypass WinEnter so Edgy leaves the pane collapsed.
    vim.cmd("noautocmd call win_gotoid(" .. a .. ")")
    api.nvim_win_set_height(a, 2)
    layout.update()
    local state = interactive.states[api.nvim_get_current_tabpage()].left
    local accepted = { 2, collapsed[2] - 1 }
    check("height", wins, accepted)
    assert.are.equal(1, assert(state.blocked_individual).sizes[a])

    local move = vim.fn.win_move_statusline
    local calls = {}
    vim.fn.win_move_statusline = function(win, delta)
      if vim.tbl_contains(wins, win) then
        calls[#calls + 1] = { win, delta }
      end
      return move(win, delta)
    end
    local ok, err = xpcall(function()
      -- BufWinEnter temporarily focuses the float during nvim_open_win.
      -- Suppress that event here so the split's real minimum stays unchanged.
      check_float_changes("height", wins, accepted, function()
        local taken = calls
        calls = {}
        return taken
      end, true)

      vim.cmd("noautocmd call win_gotoid(" .. main .. ")")
      layout.update()
      check("height", wins, collapsed)
      assert.is_true(#calls > 0)
      assert.is_nil(state.blocked_individual)
    end, debug.traceback)
    vim.fn.win_move_statusline = move
    assert(ok, err)
  end)

  case("left competes with an independently resized interactive right edge", function()
    exercise_opposing("left", "right")
  end)

  case("right competes with an independently resized interactive left edge", function()
    exercise_opposing("right", "left")
  end)

  case("top competes with an independently resized interactive bottom edge", function()
    exercise_opposing("top", "bottom")
  end)

  case("bottom competes with an independently resized interactive top edge", function()
    exercise_opposing("bottom", "top")
  end)

  case("uses the highest configured visible width minimum and reverses immediately", function()
    local a, b = pane(project), pane(symbols)
    setup({ { ft = project, min_size = { width = 24 } }, symbols })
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

  local function explorer_symbols(explicit)
    local explorer, outline = pane(project), pane(symbols)
    local wins = { explorer, outline }
    require("edgy").setup({
      animate = { enabled = false },
      options = { left = { size = explicit and 30 or nil, interactive_resize = true } },
      left = {
        {
          ft = project,
          title = "Explorer",
          size = { width = 0.2, height = 0.5 },
          min_size = { width = 5, height = 10 },
        },
        { ft = symbols, title = "Symbols", size = { width = 0.2 }, min_size = { width = 5, height = 10 } },
      },
      wo = { winbar = false },
    })
    local preference = explicit and 30 or 28
    local width = function(value)
      check("width", wins, { value, value })
      assert.are.equal(value, bar().bounds.width)
    end
    local initial = dimensions("height", wins)
    check("height", wins, { 18, 19 })
    width(preference)
    resize(outline, "width", -2)
    width(preference - 2)
    resize(explorer, "width", -1000)
    resize(outline, "width", -1000)
    width(5)
    resize(outline, "width", 1)
    width(6)
    resize(explorer, "width", 1000)
    local upper = api.nvim_win_get_width(outline)
    assert.is_true(upper > preference and upper < vim.o.columns)
    width(upper)
    local at_maximum = vim.deepcopy(interactive.states)
    resize(outline, "width", 1000)
    width(upper)
    assert.are.same(at_maximum, interactive.states)
    resize(outline, "width", -1)
    width(upper - 1)
    resize(explorer, "height", -1000)
    check("height", wins, { 10, 27 })
    resize(explorer, "height", 2)
    check("height", wins, { 12, 25 })
    resize(outline, "width")
    width(preference)
    check("height", wins, { 12, 25 })
    resize(explorer, "width", -4)
    resize(outline, "height")
    width(preference - 4)
    check("height", wins, initial)
    resize(explorer, "height", -3)
    bar():equalize()
    layout.update()
    width(preference)
    check("height", wins, initial)
  end

  case("starts Explorer and Symbols at fractional width with inherited edge size", function()
    explorer_symbols(false)
  end)

  case("starts Explorer and Symbols at explicitly configured default edge size", function()
    explorer_symbols(true)
  end)

  case("recomputes functional preferences on reset and does not mutate reused setup options", function()
    local a, b = pane(project), pane(symbols)
    local wins = { a, b }
    local view_size, edge_size = 18, 19
    local opts = {
      animate = { enabled = false },
      options = { left = { interactive_resize = true, min_size = 8 } },
      left = {
        {
          ft = project,
          size = {
            width = function()
              return view_size
            end,
          },
          min_size = {
            width = 6,
          },
        },
        { ft = symbols, size = { width = 16 } },
      },
      wo = { winbar = false },
    }
    local apply = function(expected)
      local snapshot = vim.deepcopy(opts)
      require("edgy").setup(opts)
      assert.are.same(snapshot, opts)
      check("width", wins, { expected, expected })
    end
    apply(18)
    view_size = 12
    resize(a, "width")
    check("width", wins, { 16, 16 })
    resize(b, "width", -100)
    check("width", wins, { 8, 8 })
    view_size = 17
    apply(17)
    opts.options.left.size = function()
      return edge_size
    end
    apply(19)
    edge_size = 11
    resize(b, "width")
    check("width", wins, { 17, 17 })
    opts.left = { project, symbols }
    opts.options.left.size = nil
    apply(30)
  end)

  case("recomputes visible preferences and temporarily clamps the manual baseline to joining minima", function()
    local a = pane(project)
    setup({
      { ft = project, size = { width = 22 } },
      { ft = symbols, size = { width = 38 }, min_size = { width = 25 } },
    })
    check("width", { a }, { 22 })
    local b = pane(symbols)
    local wins = { a, b }
    layout.update()
    check("width", wins, { 38, 38 })
    local function show(visible)
      local cmd = vim.cmd
      vim.cmd = function(command, ...)
        if command ~= "redrawstatus!" then
          return cmd(command, ...)
        end
      end
      local w = window(b)
      local ok, err = pcall(w.show, w, visible)
      vim.cmd = cmd
      assert(ok, err)
      layout.update()
      assert.are.equal(visible, window(b).visible)
    end
    show(false)
    check("width", wins, { 22, 22 })
    resize(a, "width", -10)
    check("width", wins, { 12, 12 })
    show(true)
    check("width", wins, { 25, 25 })
    show(false)
    check("width", wins, { 12, 12 })
    show(true)
    resize(b, "width", 2)
    check("width", wins, { 27, 27 })
    window(b):close()
    layout.update()
    check("width", { a }, { 27 })
    resize(a, "width")
    check("width", { a }, { 22 })
  end)

  local function shared_floor(pos)
    local shared, _, base = axes(pos)
    local a, b = pane(project), pane(symbols)
    local wins = { a, b }
    setup_edges({
      [pos] = { active = true, views = { project, symbols } },
    }, { wo = { winbar = true }, options = { [pos] = { min_size = 1 } } })
    check(shared, wins, { base, base })
    local minimum = shared == "height" and 2 or 1
    assert.is_not.equal("", vim.wo[a].winbar)
    resize(a, shared, -1000)
    check(shared, wins, { minimum, minimum })
    resize(b, shared, 1)
    check(shared, wins, { minimum + 1, minimum + 1 })
    resize(a, shared)
    check(shared, wins, { base, base })
  end

  case("allows left width below its preference down to the natural floor", function()
    shared_floor("left")
  end)

  case("allows right width below its preference down to the natural floor", function()
    shared_floor("right")
  end)

  case("allows top height below its preference down to the natural winbar floor", function()
    shared_floor("top")
  end)

  case("allows bottom height below its preference down to the natural winbar floor", function()
    shared_floor("bottom")
  end)

  case("preserves opposite accepted stock geometry during oversized shared growth on all edges", function()
    local opposite = { left = "right", right = "left", top = "bottom", bottom = "top" }
    for _, pos in ipairs(positions) do
      vim.cmd("tabnew")
      local shared, _, base = axes(pos)
      local a, b, stock = pane(project, true), pane(symbols, true), pane(right_ft, true)
      local wins = { a, b }
      setup_edges({
        [pos] = { active = true, views = { project, symbols } },
        [opposite[pos]] = { views = { right_ft } },
      })
      resize(stock, shared, 3)
      local stock_size = base + 3
      check(shared, { stock }, { stock_size })
      check(shared, wins, { base, base })

      resize(a, shared, 1000)
      local upper = api["nvim_win_get_" .. shared](a)
      local grid = shared == "width" and vim.o.columns or vim.o.lines
      assert.is_true(upper > base and upper + stock_size < grid, pos)
      check(shared, wins, { upper, upper })
      check(shared, { stock }, { stock_size })

      resize(b, shared, 1000)
      check(shared, wins, { upper, upper })
      check(shared, { stock }, { stock_size })

      resize(b, shared, -2)
      check(shared, wins, { upper - 2, upper - 2 })
      check(shared, { stock }, { stock_size })

      vim.cmd("tabclose!")
      layout.update()
    end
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

  case("left applies feasible min_size per axis through transfers and resets", function()
    exercise_min_size("left")
  end)

  case("right applies feasible min_size per axis through transfers and resets", function()
    exercise_min_size("right")
  end)

  case("top applies feasible min_size per axis through transfers and resets", function()
    exercise_min_size("top")
  end)

  case("bottom applies feasible min_size per axis through transfers and resets", function()
    exercise_min_size("bottom")
  end)

  case("excludes collapsed and pinned min_size until the real pane is expanded", function()
    local function show(win, visible)
      local cmd = vim.cmd
      vim.cmd = function(command, ...)
        -- Avoid the Neovim 0.12 headless statusline redraw assertion during a split transition.
        if command ~= "redrawstatus!" then
          return cmd(command, ...)
        end
      end
      local w = window(win)
      local ok, err = pcall(w.show, w, visible)
      vim.cmd = cmd
      assert(ok, err)
      layout.update()
    end
    local a, b = pane(project), pane(symbols)
    setup({
      { ft = project, size = { width = 25 }, min_size = { width = 23, height = 1 } },
      { ft = symbols, collapsed = true, min_size = { width = 35, height = 27 } },
      { ft = settings, pinned = true, min_size = { width = 60, height = 80 } },
    })
    local pinned = assert(bar().views[3].pinned_win).win
    local wins = { a, b, pinned }
    check("width", wins, { 25, 25, 25 })
    check("height", wins, { 34, 1, 1 })

    show(b, true)
    check("width", wins, { 35, 35, 35 })
    check("height", wins, { 5, 30, 1 })
    resize(b, "height", -100)
    check("height", wins, { 8, 27, 1 })
    show(b, false)
    check("width", wins, { 25, 25, 25 })
    check("height", wins, { 34, 1, 1 })
    local retained = window(b)
    window(b):close()
    layout.update()
    local remaining = { a, pinned }
    check_stale(retained, remaining)
    resize(a, "width")
    check("width", remaining, { 25, 25 })
    b = pane(symbols)
    layout.update()
    wins = { a, b, pinned }
    show(b, true)
    check("width", wins, { 35, 35, 35 })
    check("height", wins, { 5, 30, 1 })
  end)

  case("reserves winbar minima and a collapsed footprint before proportional allocation", function()
    local small = "edgy_test_small"
    local a, b, c, d = pane(project), pane(settings), pane(symbols), pane(small)
    setup({
      { ft = project, min_size = { height = 42 } },
      { ft = settings, collapsed = true, min_size = { height = 70 } },
      { ft = symbols, min_size = { height = 22 } },
      { ft = small, min_size = { height = 1 } },
    }, { wo = { winbar = true } })
    local wins = { a, b, c, d }
    -- Of 35 rows, reserve 2 + 1 + 2 + 2, then share 28 in the ratio 40:20.
    check("height", wins, { 21, 1, 11, 2 })
    resize(a, "height", 100)
    check("height", wins, { 30, 1, 2, 2 })
    resize(a, "height", 1)
    check("height", wins, { 30, 1, 2, 2 })
    resize(a, "height", -3)
    check("height", wins, { 27, 1, 5, 2 })
    resize(c, "height")
    check("height", wins, { 21, 1, 11, 2 })
  end)

  case("leaves min_size inactive on stock and animated edges", function()
    local a, b = pane(project), pane(symbols)
    local wins = { a, b }
    local views = {
      { ft = project, min_size = { height = 20, width = 110 } },
      { ft = symbols, min_size = { height = 20, width = 60 } },
    }
    local function settle()
      assert.is_true(vim.wait(1000, function()
        return not animate.is_active()
      end))
    end
    local opts = { options = { top = { min_size = 12 } } }
    setup_edges({ top = { views = views }, left = { active = true, views = { settings } } }, opts)
    check("height", wins, { 6, 6 })
    check("width", wins, { 70, 69 })
    resize(a, "height", 2)
    check("height", wins, { 8, 8 })
    setup_edges(
      { top = { active = true, views = views } },
      vim.tbl_extend("force", opts, { animate = { enabled = true, fps = 60, cps = 6000 } })
    )
    settle()
    assert.is_false(interactive.enabled(bar("top")))
    bar("top"):equalize()
    layout.update()
    settle()
    check("height", wins, { 6, 6 })
    check("width", wins, { 70, 69 })
    resize(b, "height", 2)
    settle()
    check("height", wins, { 8, 8 })
  end)

  case("validates malformed edgebar min_size with its options path", function()
    for _, bad in ipairs({ false, "5", {}, 0, -1, 0.5, math.huge, 0 / 0 }) do
      local ok, err = pcall(require("edgy").setup, { options = { right = { min_size = bad } } })
      assert.is_false(ok)
      assert.is_truthy(tostring(err):find("options.right.min_size", 1, true), tostring(err))
    end
  end)

  case("validates malformed min_size with the failing view field path", function()
    local bad = {
      { false, "min_size" },
      { 12, "min_size" },
      { { width = "12" }, "min_size.width" },
      { { height = 0.5 }, "min_size.height" },
      { { width = -2 }, "min_size.width" },
      { { height = 0 }, "min_size.height" },
      { { height = math.huge }, "min_size.height" },
      { { depth = 1 }, "min_size" },
    }
    for _, entry in ipairs(bad) do
      local ok, err = pcall(setup_edges, {
        right = { active = true, views = { settings, { ft = symbols, min_size = entry[1] } } },
      })
      assert.is_false(ok)
      assert.is_truthy(tostring(err):find(entry[2], 1, true), tostring(err))
    end
  end)

  case("isolates min_size overrides across tabs and opted-in positions", function()
    local first_tab = api.nvim_get_current_tabpage()
    local a, b = pane(project), pane(right_ft)
    setup_edges({
      left = { active = true, views = { { ft = project, min_size = { width = 30 } } } },
      right = { active = true, views = { { ft = right_ft, min_size = { width = 35 } } } },
    })
    resize(a, "width", 7)
    check("width", { a, b }, { 37, 35 })
    local retained = window(a)

    vim.cmd("tabnew")
    local second_tab = api.nvim_get_current_tabpage()
    local c, d = pane(project), pane(right_ft)
    layout.update()
    check("width", { c, d }, { 30, 35 })
    check_stale(retained, { a, b, c, d })
    resize(d, "width", 7)
    check("width", { c, d }, { 30, 42 })

    api.nvim_set_current_tabpage(first_tab)
    layout.update()
    check("width", { a, b }, { 37, 35 })
    bar("left"):equalize()
    layout.update()
    check("width", { a, b }, { 30, 35 })
    api.nvim_set_current_tabpage(second_tab)
    layout.update()
    check("width", { c, d }, { 30, 42 })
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

  case("restores configured minima after a terminal budget change with a competing edge", function()
    local a, b, stock = pane(project), pane(symbols), pane(right_ft)
    setup_edges({
      top = {
        active = true,
        views = {
          { ft = project, min_size = { width = 55, height = 9 } },
          { ft = symbols, min_size = { width = 55 } },
        },
      },
      left = { views = { { ft = right_ft, min_size = { width = 70 } } } },
    })
    local wins = { a, b }
    resize(stock, "width", 2)
    check("width", { stock }, { 22 })
    check("height", wins, { 9, 9 })
    check("width", wins, { 58, 58 })
    terminal_resize(81)
    -- 81 - 22 - two separators = 57. Equal remainders go to the first pane.
    check("width", wins, { 29, 28 })
    check_split_positions("top", wins)
    resize(a, "width", 100)
    check("width", wins, { 56, 1 })
    resize(a, "width", -3)
    check("width", wins, { 53, 4 })
    terminal_resize(140)
    local recovered = dimensions("width", wins)
    assert.are.equal(116, recovered[1] + recovered[2])
    assert.is_true(recovered[1] >= 55 and recovered[2] >= 55)
    check("width", wins, recovered)
    check("height", wins, { 9, 9 })
    check("width", { stock }, { 22 })
    resize(a, "width", 100)
    check("width", wins, { 61, 55 })
    check_split_positions("top", wins)
  end)

  case("reconciles competing shared min_size without retrying until the terminal grows", function()
    local a, b = pane(project), pane(symbols)
    local c, d = pane(right_ft), pane(settings)
    local wins = { a, b, c, d }
    setup_edges({
      left = { active = true, views = { { ft = project, min_size = { width = 64 } }, symbols } },
      right = { active = true, views = { { ft = right_ft, min_size = { width = 37 } }, settings } },
    }, { options = { left = { min_size = 20 }, right = { min_size = 20 } } })
    check("width", wins, { 64, 64, 37, 37 })
    terminal_resize(85)
    local left, _, right = unpack(dimensions("width", wins))
    assert.is_true(left >= 20 and right >= 20)
    assert.is_true(left < 64 or right < 37)
    local accepted = { left, left, right, right }
    check("width", wins, accepted)
    assert.are.equal(left, bar("left").bounds.width)
    assert.are.equal(right, bar("right").bounds.width)

    local set_width = api.nvim_win_set_width
    local requests = {}
    api.nvim_win_set_width = function(win, width)
      requests[#requests + 1] = { win, width }
      return set_width(win, width)
    end
    local ok, err = pcall(function()
      layout.update()
      layout.update()
    end)
    api.nvim_win_set_width = set_width
    assert(ok, err)
    assert.are.same({}, requests)
    check("width", wins, accepted)

    terminal_resize(140)
    check("width", wins, { 64, 64, 37, 37 })
  end)

  -- Keep the headless grid resize last: Neovim 0.12 can otherwise carry stale
  -- grid state into the next test even after the windows are closed.
  case("reconciles left width against a stock right sidebar when the terminal shrinks", function()
    local a, b, r = pane(project), pane(symbols), pane(right_ft)
    setup({ project, symbols }, { options = { left = { min_size = 20 } } })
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
