local Config = require("edgy.config")
local Util = require("edgy.util")

local M = {}

local animation_warning = false

---@class Edgy.Resize.Individual
---@field signature string
---@field sizes table<number, integer>

---@class Edgy.Resize.State
---@field shared? integer
---@field individual? Edgy.Resize.Individual

---@class Edgy.Resize.Item
---@field win Edgy.Window
---@field min integer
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
    if dim == nil then
      state.shared = nil
      state.individual = nil
    elseif dim == shared then
      state.shared = nil
    elseif dim == individual then
      state.individual = nil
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
  local available = shared == "width" and vim.o.columns or vim.o.lines
  local size = require("edgy.edgebar").size
  local minimum = size(edgebar.size, available)

  -- These are configured minima for the shared edgebar dimension, not exact sizes.
  for _, win in ipairs(edgebar.wins) do
    if win.visible and win.view.size[shared] then
      minimum = math.max(minimum, size(win.view.size[shared], available))
    end
    minimum = math.max(minimum, visible_minimum(win, shared))
  end
  return minimum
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
---@param include_locked boolean
---@return integer remaining
local function shrink(items, deficit, include_locked)
  local remaining = deficit
  while remaining > 0 do
    local changed = false
    for idx = #items, 1, -1 do
      local item = items[idx]
      if (include_locked or not item.locked) and item.size > 0 and remaining > 0 then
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
---@param manual? Edgy.Resize.Individual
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
    free = -shrink(items, -free, false)
    if free < 0 then
      free = -shrink(items, -free, true)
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

---@param edgebar Edgy.Edgebar
---@param individual "width"|"height"
---@param total integer
---@param manual? Edgy.Resize.Individual
---@return table<number, integer>
local function configured_sizes(edgebar, individual, total, manual)
  local size = require("edgy.edgebar").size
  local items = {} ---@type Edgy.Resize.Item[]

  for _, win in ipairs(edgebar.wins) do
    local item = {
      win = win,
      min = visible_minimum(win, individual),
      size = 1,
      automatic = true,
      locked = not win.visible,
    } ---@type Edgy.Resize.Item

    if not win.visible then
      if edgebar.vertical then
        item.min = 1
      else
        item.min = vim.fn.strdisplaywidth(win.view.get_title()) + 3
      end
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
    item.size = item.min
    items[#items + 1] = item
  end

  allocate(items, total, manual)
  local sizes = {} ---@type table<number, integer>
  for _, item in ipairs(items) do
    sizes[item.win.win] = item.size
  end
  return sizes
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
  local state = get_state(edgebar)
  local total = 0
  -- Include only the pane sizes; Neovim has already reserved the separators.
  for _, win in ipairs(edgebar.wins) do
    total = total + get_size(win, individual)
  end

  local shared_size = shared_minimum(edgebar, shared)
  if state and state.shared then
    shared_size = math.max(shared_size, state.shared)
  end

  edgebar.bounds = { width = 0, height = 0 }
  edgebar.bounds[shared] = shared_size
  edgebar.bounds[individual] = total

  local manual = state and state.individual or nil
  if manual and manual.signature ~= membership_signature(edgebar) then
    state.individual = nil
    manual = nil
  end

  local sizes = configured_sizes(edgebar, individual, total, manual)
  for _, win in ipairs(edgebar.wins) do
    win[shared] = shared_size
    win[individual] = sizes[win.win]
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
  if get_size(first, shared) ~= first[shared] then
    vim.api["nvim_win_set_" .. shared](first.win, first[shared])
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
  if #edgebar.wins == 0 then
    state.individual = nil
    return
  end

  if state.shared then
    local reference ---@type Edgy.Window?
    for _, win in ipairs(edgebar.wins) do
      if win.visible and win:is_valid() then
        reference = win
        break
      end
    end
    if reference then
      state.shared = get_size(reference, shared)
      for _, win in ipairs(edgebar.wins) do
        if win:is_valid() then
          win[shared] = get_size(win, shared)
        end
      end
    end
  end

  local manual = state.individual
  if manual and manual.signature == membership_signature(edgebar) then
    for _, win in ipairs(edgebar.wins) do
      if win:is_valid() then
        local accepted = get_size(win, individual)
        manual.sizes[win.win] = accepted
        win[individual] = accepted
      end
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

  local sizes = {} ---@type table<number, integer>
  for _, win in ipairs(edgebar.wins) do
    sizes[win.win] = get_size(win, individual)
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
  local active_room = amount < 0 and math.max(sizes[active.win] - visible_minimum(active, individual), 0) or requested
  if active_room <= 0 then
    return
  end

  for _, neighbor in ipairs(neighbors) do
    local neighbor_room = amount > 0 and math.max(sizes[neighbor.win] - visible_minimum(neighbor, individual), 0)
      or requested
    local delta = math.min(requested, active_room, neighbor_room)
    if delta > 0 then
      if amount > 0 then
        sizes[active.win] = sizes[active.win] + delta
        sizes[neighbor.win] = sizes[neighbor.win] - delta
      else
        sizes[active.win] = sizes[active.win] - delta
        sizes[neighbor.win] = sizes[neighbor.win] + delta
      end
      state.individual = { signature = signature, sizes = sizes }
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
    local state = assert(get_state(edgebar, true))
    if dim == shared then
      local minimum = shared_minimum(edgebar, shared)
      state.shared = math.max(minimum, math.floor(get_size(window, shared) + amount))
    else
      transfer(window, math.floor(amount), individual, state)
    end
  end

  require("edgy.layout").update()
end

return M
