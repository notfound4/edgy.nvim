local Config = require("edgy.config")
local Util = require("edgy.util")

local M = {}

local animation_warning = false
local opposite = { left = "right", right = "left", top = "bottom", bottom = "top" }

---@class Edgy.Resize.Individual
---@field signature string
---@field sizes table<number, integer>
---@field budget integer

---@class Edgy.Resize.State
---@field shared? integer
---@field shared_request? {size:integer, from:integer}
---@field individual? Edgy.Resize.Individual
---@field blocked_shared? {size:integer, geometry:table}
---@field blocked_individual? {sizes:table<number, integer>, geometry:table}
---@field plan? {shared_minimum:integer, shared_size:integer, constrained_individual:boolean}

---@class Edgy.Resize.Item
---@field win Edgy.Window
---@field min integer
---@field natural integer
---@field hard integer
---@field size integer
---@field desired? integer
---@field automatic boolean
---@field locked boolean

---@type table<number, table<string, Edgy.Resize.State>>
M.states = {}

local function dimensions(edgebar)
  local shared = edgebar.vertical and "width" or "height"
  local individual = shared == "width" and "height" or "width"
  return shared, individual
end

local function get_size(win, dim)
  return vim.api["nvim_win_get_" .. dim](win.win)
end

local function visible_minimum(win, dim)
  if dim == "width" then
    -- winminwidth applies to the window itself. The split separator is
    -- outside nvim_win_get_width(), and a winbar can truncate horizontally.
    return math.max(vim.o.winminwidth, 1)
  end
  -- Keep one line of content even with winminheight=0.
  return math.max(vim.o.winminheight, 1) + (vim.wo[win.win].winbar ~= "" and 1 or 0)
end

local function prune()
  for tab in pairs(M.states) do
    if not vim.api.nvim_tabpage_is_valid(tab) then
      M.states[tab] = nil
    end
  end
end

---@param edgebar Edgy.Edgebar
---@param create? boolean
---@return Edgy.Resize.State?
local function get_state(edgebar, create)
  prune()
  local tab = vim.api.nvim_get_current_tabpage()
  local states = M.states[tab]
  if not states and create then
    states = {}
    M.states[tab] = states
  end
  if not states then
    return nil
  end
  local state = states[edgebar.pos]
  if not state and create then
    state = {}
    states[edgebar.pos] = state
  end
  return state
end

---@param edgebar Edgy.Edgebar
function M.enabled(edgebar)
  return edgebar ~= nil and edgebar.interactive_resize == true and not Config.animate.enabled
end

function M.setup()
  M.states = {}

  local group = vim.api.nvim_create_augroup("edgy_interactive_resize", { clear = true })
  vim.api.nvim_create_autocmd("TabEnter", {
    group = group,
    callback = function()
      prune()
      for _, edgebar in pairs(Config.layout) do
        if M.enabled(edgebar) then
          vim.schedule(require("edgy.layout").update)
          break
        end
      end
    end,
  })

  if Config.animate.enabled and not animation_warning then
    local opted_in = {}
    for pos, edgebar in pairs(Config.layout) do
      if edgebar.interactive_resize then
        opted_in[#opted_in + 1] = "options." .. pos .. ".interactive_resize"
      end
    end
    if #opted_in > 0 then
      table.sort(opted_in)
      animation_warning = true
      local verb = #opted_in == 1 and " requires " or " require "
      Util.warn(table.concat(opted_in, ", ") .. verb .. "animate.enabled = false; using stock resizing")
    end
  end
end

---@param edgebar Edgy.Edgebar
---@param dim? "width"|"height"
function M.reset(edgebar, dim)
  local shared, individual = dimensions(edgebar)
  local state = get_state(edgebar)
  if state then
    if dim == nil or dim == shared then
      state.shared = nil
      state.shared_request = nil
      state.blocked_shared = nil
    end
    if dim == nil or dim == individual then
      state.individual = nil
      state.blocked_individual = nil
    end
  end

  local dims = dim and { dim } or { shared, individual }
  for _, win in ipairs(edgebar.wins) do
    for _, name in ipairs(dims) do
      vim.w[win.win]["edgy_" .. name] = nil
    end
  end
end

---@param edgebar Edgy.Edgebar
local function membership_signature(edgebar)
  local signature = {}
  local view_indices = {}
  for idx, view in ipairs(edgebar.views) do
    view_indices[view] = idx
  end
  for _, win in ipairs(edgebar.wins) do
    signature[#signature + 1] = table.concat({
      win.win,
      view_indices[win.view],
      win.visible and "visible" or "hidden",
      win:is_pinned() and "pinned" or "normal",
    }, ":")
  end
  return table.concat(signature, "|")
end

---@param edgebar Edgy.Edgebar
---@param shared "width"|"height"
local function shared_minimum(edgebar, shared)
  local minimum = edgebar.min_size
  for _, win in ipairs(edgebar.wins) do
    if win.visible and not win:is_pinned() and win.view.min_size then
      minimum = math.max(minimum, win.view.min_size[shared] or 1)
    end
    minimum = math.max(minimum, visible_minimum(win, shared))
  end
  return minimum
end

local function shared_preference(edgebar, shared)
  local available = shared == "width" and vim.o.columns or vim.o.lines
  local size = require("edgy.edgebar").size
  local preferred = edgebar.explicit_size and size(edgebar.size, available) or nil

  for _, win in ipairs(edgebar.wins) do
    local value = win.view.size[shared]
    if value and win.visible and not win:is_pinned() then
      preferred = math.max(preferred or 1, size(value, available))
    end
  end
  return preferred or size(edgebar.size, available)
end

-- A failed request becomes eligible again when the grid, split tree, or
-- competing split geometry changes. Only take this snapshot after a clamp.
local function geometry(dim)
  local tree = vim.fn.winlayout()
  local minimum = vim.o["winmin" .. dim]
  -- At a zero minimum, Neovim reserves one content cell for the focused
  -- split. Focus between floats does not change any split's minimum.
  local current = minimum == 0 and vim.api.nvim_get_current_win()
  local wins = {}
  ---@param node LayoutTuple
  local function visit(node)
    if node[1] == "leaf" then
      local win = node[2]
      -- Both dimensions matter: the enclosing frame may span the grid.
      wins[win] = {
        vim.api.nvim_win_get_width(win),
        vim.api.nvim_win_get_height(win),
        vim.api.nvim_win_get_position(win),
        vim.wo[win]["winfix" .. dim],
        dim == "height" and vim.wo[win].winbar ~= "",
        win == current,
      }
    else
      for _, child in ipairs(node[2]) do
        visit(child)
      end
    end
  end
  -- The constraint tree excludes floats; Edgy's discovery still sees them.
  visit(tree)
  return {
    columns = vim.o.columns,
    lines = vim.o.lines,
    cmdheight = vim.o.cmdheight,
    laststatus = vim.o.laststatus,
    minimum = minimum,
    tree = tree,
    wins = wins,
  }
end

---@param items Edgy.Resize.Item[]
---@param amount integer
---@param weights? table<Edgy.Resize.Item, number>
local function distribute(items, amount, weights)
  if amount <= 0 or #items == 0 then
    return
  end

  local total_weight = 0
  for _, item in ipairs(items) do
    total_weight = total_weight + (weights and weights[item] or 1)
  end
  if total_weight <= 0 then
    return
  end

  local additions = {} ---@type table<Edgy.Resize.Item, integer>
  local remainders = {} ---@type {item:Edgy.Resize.Item, remainder:number, index:integer}[]
  local distributed = 0
  for idx, item in ipairs(items) do
    local weight = weights and weights[item] or 1
    local exact = amount * weight / total_weight
    local addition = math.floor(exact)
    additions[item] = addition
    distributed = distributed + addition
    remainders[#remainders + 1] = { item = item, remainder = exact - addition, index = idx }
  end

  table.sort(remainders, function(a, b)
    return a.remainder > b.remainder or (a.remainder == b.remainder and a.index < b.index)
  end)
  for idx = 1, amount - distributed do
    local item = remainders[((idx - 1) % #remainders) + 1].item
    additions[item] = additions[item] + 1
  end

  for item, addition in pairs(additions) do
    item.size = item.size + addition
  end
end

---@param items Edgy.Resize.Item[]
---@param deficit integer
---@param eligible? fun(item:Edgy.Resize.Item):boolean
---@param respect_hard? boolean
---@return integer remaining
local function shrink(items, deficit, eligible, respect_hard)
  local remaining = deficit
  while remaining > 0 do
    local changed = false
    for idx = #items, 1, -1 do
      local item = items[idx]
      if (not eligible or eligible(item)) and item.size > (respect_hard and item.hard or 0) and remaining > 0 then
        item.size = item.size - 1
        remaining = remaining - 1
        changed = true
      end
    end
    if not changed then
      break
    end
  end
  return remaining
end

---@param items Edgy.Resize.Item[]
---@param total integer
---@param manual boolean
local function allocate(items, total, manual)
  local free = total
  local visible = {} ---@type Edgy.Resize.Item[]
  local fixed = {} ---@type Edgy.Resize.Item[]
  local automatic = {} ---@type Edgy.Resize.Item[]

  for _, item in ipairs(items) do
    item.size = item.min
    free = free - item.min
    if not item.locked then
      visible[#visible + 1] = item
      if item.automatic then
        automatic[#automatic + 1] = item
      else
        fixed[#fixed + 1] = item
      end
    end
  end

  if free < 0 then
    -- Visible minima are only required when the budget can support them.
    free = -shrink(items, -free, function(item)
      return not item.locked
    end)
    if free < 0 then
      free = -shrink(items, -free)
    end
  end
  if free <= 0 then
    return
  end
  if #visible == 0 then
    return distribute(items, free)
  end

  if manual then
    local weights = {} ---@type table<Edgy.Resize.Item, number>
    local wanted = 0
    for _, item in ipairs(visible) do
      local extra = math.max((item.desired or item.min) - item.min, 0)
      weights[item] = extra
      wanted = wanted + extra
    end
    if free <= wanted then
      distribute(visible, free, weights)
    else
      for _, item in ipairs(visible) do
        item.size = math.max(item.desired or item.min, item.min)
      end
      distribute(visible, free - wanted)
    end
    return
  end

  local weights = {} ---@type table<Edgy.Resize.Item, number>
  local wanted = 0
  for _, item in ipairs(fixed) do
    local extra = math.max((item.desired or item.min) - item.min, 0)
    weights[item] = extra
    wanted = wanted + extra
  end

  if #fixed == 0 then
    distribute(automatic, free)
  elseif free <= wanted then
    distribute(fixed, free, weights)
  else
    for _, item in ipairs(fixed) do
      item.size = math.max(item.desired or item.min, item.min)
    end
    distribute(#automatic > 0 and automatic or fixed, free - wanted)
  end
end

local function individual_items(edgebar, individual)
  local items = {} ---@type Edgy.Resize.Item[]
  local wanted, natural, total = 0, 0, 0
  local constrained = false
  for _, win in ipairs(edgebar.wins) do
    local expanded = win.visible and not win:is_pinned()
    local configured = win.view.min_size and win.view.min_size[individual]
    constrained = constrained or configured ~= nil
    local actual = get_size(win, individual)
    local hard = individual == "width" and 1 or (vim.wo[win.win].winbar ~= "" and 1 or 0)
    local base = visible_minimum(win, individual)
    if not expanded then
      base = edgebar.vertical and 1 or vim.fn.strdisplaywidth(win.view.get_title()) + 3
    end
    local item = {
      win = win,
      min = math.max(base, expanded and configured or 0),
      natural = base,
      hard = math.min(hard, actual),
      size = base,
      automatic = true,
      locked = not expanded,
    } ---@type Edgy.Resize.Item
    items[#items + 1] = item
    wanted = wanted + item.min
    natural = natural + base
    total = total + actual
  end
  return items, total, wanted, natural, constrained
end

-- Normalize potentially huge configured minima before distributing their
-- additional space. distribute() already rounds ties in layout order.
local function proportional_minima(items, free)
  local weights = {}
  local largest = 0
  for _, item in ipairs(items) do
    weights[item] = item.min - item.natural
    largest = math.max(largest, weights[item])
  end
  if free > 0 then
    for _, item in ipairs(items) do
      weights[item] = weights[item] / largest
    end
    distribute(items, free, weights)
  end
end

local function reserve_footprints(items, deficit)
  -- Trim title/placeholder footprints before sacrificing expanded content.
  -- Width always keeps at least one cell; a height may reach zero only
  -- without a winbar, and only if natural geometry itself does not fit.
  deficit = shrink(items, deficit, function(item)
    return item.locked
  end, true)
  shrink(items, deficit, nil, true)
end

local function configured_sizes(items, individual, total, wanted, natural, constrained, manual)
  local size = require("edgy.edgebar").size
  if constrained and wanted > total then
    if natural > total then
      reserve_footprints(items, natural - total)
      return
    elseif not manual or manual.budget ~= total then
      proportional_minima(items, total - natural)
      return
    end
    -- This budget cannot honor every configured floor. Let an explicit
    -- transfer redistribute the proportional allocation down to natural floors.
    for _, item in ipairs(items) do
      item.min = item.natural
    end
  end
  for _, item in ipairs(items) do
    local win = item.win
    if item.locked then
      item.automatic = false
    elseif manual then
      item.desired = manual.sizes[win.win] or get_size(win, individual)
      item.automatic = false
    else
      local configured = win.view.size[individual]
      if configured then
        item.desired = size(configured, total)
        item.automatic = false
      end
    end
  end

  allocate(items, total, manual ~= nil)
end

---@param edgebar Edgy.Edgebar
---@return boolean|nil
function M.calculate(edgebar)
  if #edgebar.wins == 0 then
    return
  end

  vim.o.winminheight = 0
  vim.o.winminwidth = 1

  local shared, individual = dimensions(edgebar)
  local state = assert(get_state(edgebar, true))
  local minimum = shared_minimum(edgebar, shared)
  local request = state.shared_request
  local shared_size = math.max(minimum, request and request.size or state.shared or shared_preference(edgebar, shared))
  -- Include only the pane sizes; Neovim has already reserved the separators.
  local items, total, wanted, natural, constrained = individual_items(edgebar, individual)
  state.plan = { shared_minimum = minimum, shared_size = shared_size, constrained_individual = constrained }

  edgebar.bounds = { width = 0, height = 0 }
  edgebar.bounds[shared] = shared_size
  edgebar.bounds[individual] = total

  local manual = state.individual
  if manual and manual.signature ~= membership_signature(edgebar) then
    state.individual = nil
    manual = nil
  end

  configured_sizes(items, individual, total, wanted, natural, constrained, manual)
  local blocked_shared = state.blocked_shared
  local blocked_individual = state.blocked_individual
  if
    blocked_shared
    and (request or blocked_shared.size ~= shared_size or not vim.deep_equal(blocked_shared.geometry, geometry(shared)))
  then
    state.blocked_shared = nil
    blocked_shared = nil
  end
  if blocked_individual then
    local same = constrained and vim.deep_equal(blocked_individual.geometry, geometry(individual))
    for _, item in ipairs(items) do
      same = same and blocked_individual.sizes[item.win.win] == item.size
    end
    if not same then
      state.blocked_individual = nil
      blocked_individual = nil
    end
  end
  for _, item in ipairs(items) do
    local win = item.win
    win[shared] = blocked_shared and get_size(win, shared) or shared_size
    win[individual] = blocked_individual and get_size(win, individual) or item.size
  end
  if blocked_shared then
    edgebar.bounds[shared] = edgebar.wins[1][shared]
  end
  if manual then
    manual.budget = total
  end

  for _, win in ipairs(edgebar.wins) do
    if win:needs_resize() then
      return true
    end
  end
end

---@param edgebar Edgy.Edgebar
function M.apply(edgebar)
  local shared, individual = dimensions(edgebar)
  local first = edgebar.wins[1]
  local current = get_size(first, shared)
  if current ~= first[shared] then
    local grid = shared == "width" and vim.o.columns or vim.o.lines
    local set_size = vim.api["nvim_win_set_" .. shared]
    local state = get_state(edgebar)
    local other = Config.layout[opposite[edgebar.pos]]
    local competing = state and state.shared_request and first[shared] > current and other and other.wins[1]
    local reserved = competing and get_size(competing, shared)
    set_size(first.win, math.min(first[shared], grid))
    -- Neovim can use the opposite bar as a donor (even with winfixwidth).
    -- Give those cells back so a manual grow only claims available space.
    if reserved and get_size(competing, shared) < reserved then
      set_size(competing.win, reserved)
    end
  end

  -- Fix each boundary in order without changing the enclosing frame. In
  -- particular, nvim_win_set_width() can borrow from a pane on the wrong side
  -- or resize the enclosing column when asked to grow a pane.
  local move = individual == "width" and vim.fn.win_move_separator or vim.fn.win_move_statusline
  for idx = 1, #edgebar.wins - 1 do
    local win = edgebar.wins[idx]
    local delta = win[individual] - get_size(win, individual)
    if delta ~= 0 then
      move(win.win, delta)
    end
  end
end

---@param edgebar Edgy.Edgebar
function M.reconcile(edgebar)
  if not M.enabled(edgebar) then
    return
  end
  local shared, individual = dimensions(edgebar)
  local state = get_state(edgebar)
  if not state then
    return
  end
  local plan = state.plan
  local request = state.shared_request
  state.plan = nil
  state.shared_request = nil
  if #edgebar.wins == 0 then
    state.individual = nil
    state.blocked_shared = nil
    state.blocked_individual = nil
    return
  end

  if plan then
    local accepted = get_size(edgebar.wins[1], shared)
    local minimum = plan.shared_minimum
    local moved_as_requested = request
      and (
        (request.size > request.from and accepted > request.from)
        or (request.size < request.from and accepted < request.from)
      )
    if moved_as_requested then
      state.shared = accepted
    -- An automatic increase to meet a temporary floor is not manual growth.
    elseif state.shared and (state.shared >= minimum or accepted < state.shared) then
      state.shared = accepted
    end
    local target = not request and plan.shared_size or math.max(minimum, state.shared or accepted)
    -- Cache an automatic clamp, not a rejected manual request.
    state.blocked_shared = accepted ~= target and { size = target, geometry = geometry(shared) } or nil
    edgebar.bounds[shared] = accepted
    for _, win in ipairs(edgebar.wins) do
      win[shared] = get_size(win, shared)
    end
  end

  local manual = state.individual
  if manual and manual.signature ~= membership_signature(edgebar) then
    manual = nil
  end
  local constrained = plan and plan.constrained_individual
  if manual or constrained then
    local total, changed = 0, false
    local targets = {}
    for _, win in ipairs(edgebar.wins) do
      if win:is_valid() then
        local accepted = get_size(win, individual)
        total = total + accepted
        targets[win.win] = win[individual]
        changed = changed or accepted ~= win[individual]
        if manual then
          manual.sizes[win.win] = accepted
        end
        win[individual] = accepted
      end
    end
    if constrained then
      if changed and not state.blocked_individual and total == edgebar.bounds[individual] then
        state.blocked_individual = { sizes = targets, geometry = geometry(individual) }
      end
      edgebar.bounds[individual] = total
    end
  end
end

---@param active Edgy.Window
---@param amount integer
---@param individual "width"|"height"
---@param state Edgy.Resize.State
local function transfer(active, amount, individual, state)
  if amount == 0 or not active.visible or active:is_pinned() then
    return
  end

  local edgebar = active.view.edgebar
  local signature = membership_signature(edgebar)
  local manual = state.individual
  if manual and manual.signature ~= signature then
    manual = nil
    state.individual = nil
  end

  local items, total, wanted, natural, constrained = individual_items(edgebar, individual)
  if constrained and natural > total then
    return -- All available cells are needed for natural minima and footprints.
  end
  local sizes, floors = {}, {}
  for _, item in ipairs(items) do
    sizes[item.win.win] = get_size(item.win, individual)
    floors[item.win.win] = wanted > total and item.natural or item.min
  end

  local function eligible(win)
    return win.visible and not win:is_pinned() and win:is_valid()
  end

  -- Edgebar layout splits rightbelow in both orientations, so increasing
  -- indices mean below for height transfers and right for width transfers.
  local neighbors = {} ---@type Edgy.Window[]
  for idx = active.idx + 1, #edgebar.wins do
    if eligible(edgebar.wins[idx]) then
      neighbors[#neighbors + 1] = edgebar.wins[idx]
      break
    end
  end
  for idx = active.idx - 1, 1, -1 do
    if eligible(edgebar.wins[idx]) then
      neighbors[#neighbors + 1] = edgebar.wins[idx]
      break
    end
  end

  local requested = math.abs(amount)
  local active_room = amount < 0 and math.max(sizes[active.win] - floors[active.win], 0) or requested
  if active_room <= 0 then
    return
  end

  for _, neighbor in ipairs(neighbors) do
    local neighbor_room = amount > 0 and math.max(sizes[neighbor.win] - floors[neighbor.win], 0) or requested
    local delta = math.min(requested, active_room, neighbor_room)
    if delta > 0 then
      if amount > 0 then
        sizes[active.win] = sizes[active.win] + delta
        sizes[neighbor.win] = sizes[neighbor.win] - delta
      else
        sizes[active.win] = sizes[active.win] - delta
        sizes[neighbor.win] = sizes[neighbor.win] + delta
      end
      state.blocked_individual = nil
      state.individual = { signature = signature, sizes = sizes, budget = total }
      return
    end
  end
end

---@param window Edgy.Window
---@param dim "width"|"height"
---@param amount? number
function M.resize(window, dim, amount)
  local edgebar = window.view.edgebar
  -- A retained object may no longer be the window managed in this edgebar.
  if Config.layout[edgebar.pos] ~= edgebar or edgebar.wins[window.idx] ~= window then
    return
  end
  local shared, individual = dimensions(edgebar)
  if dim ~= shared and dim ~= individual then
    return
  end

  -- Until layout refreshes membership, the list can still include a closed window or the previous tab.
  local tab = vim.api.nvim_get_current_tabpage()
  for _, win in ipairs(edgebar.wins) do
    if not win:is_valid() or vim.api.nvim_win_get_tabpage(win.win) ~= tab then
      return
    end
  end

  for _, win in ipairs(edgebar.wins) do
    vim.w[win.win]["edgy_" .. dim] = nil
  end

  if amount == nil then
    M.reset(edgebar, dim)
  elseif amount ~= 0 then
    if dim == shared then
      local from = get_size(window, shared)
      local minimum = shared_minimum(edgebar, shared)
      -- When the minimum is infeasible, a shrink must not become a grow.
      local target = math.max(math.min(minimum, from), math.floor(from + amount))
      if target == from then
        return
      end
      local state = assert(get_state(edgebar, true))
      state.shared_request = { size = target, from = from }
    else
      transfer(window, math.floor(amount), individual, assert(get_state(edgebar, true)))
    end
  end

  require("edgy.layout").update()
end

return M
