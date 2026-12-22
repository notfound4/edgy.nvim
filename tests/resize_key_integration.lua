local api = vim.api
local kind = vim.env.EDGY_KEY_KIND .. "explorer"
local explorer_ft = "snacks_" .. kind .. "_layout_box"
local dir = vim.env.EDGY_KEY_DIR
for _, path in ipairs({ vim.env.EDGY_KEY_ROOT, vim.env.EDGY_KEY_UNX, vim.env.EDGY_KEY_SNACKS, vim.env.EDGY_KEY_TROUBLE }) do
  vim.opt.rtp:prepend(path)
end
vim.o.laststatus = 3
vim.o.splitkeep = "screen"

-- Only backend data is faked. The picker, layout bridge and Trouble view are real.
package.loaded["UNL.api"] = {
  db = {
    query = function(name, _, callback)
      assert(name == "GetConfigData")
      vim.schedule(function()
        callback({
          {
            name = "Linux",
            sections = {
              {
                name = "Engine",
                parameters = {
                  { key = "Example", value = "1", history = {} },
                },
              },
            },
          },
        })
      end)
    end,
  },
}
package.loaded["UNX.context.uproject"] = {
  get = function()
    return { engine_root = dir }
  end,
}
package.loaded["UNX.config"] = {
  get = function()
    return {}
  end,
}
package.loaded["UNL.finder.project"] = {
  find_project = function()
    return nil
  end,
}

local doc = dir .. "/workspace/fixture.lua"
local sibling = dir .. "/workspace/other.lua"
vim.fn.writefile({ "local function example() end" }, doc)
vim.fn.writefile({ "return {}" }, sibling)
vim.cmd.edit(doc)
vim.cmd.badd(sibling)
if vim.env.EDGY_KEY_SESSION == "restored" then
  local session = dir .. "/fixture.vim"
  vim.cmd.mksession(session)
  vim.cmd("silent %bwipeout")
  vim.v.this_session = ""
  vim.cmd.source(session)
  assert(vim.v.this_session == session and vim.fn.buflisted(sibling) == 1, "session did not restore")
else
  assert(vim.v.this_session == "", "unexpected session")
end
assert(api.nvim_buf_get_name(0) == doc)
vim.bo.filetype = "lua"
local docbuf = api.nvim_get_current_buf()

require("snacks").setup({})
local lsp = require("trouble.sources.lsp")
lsp.get.document_symbols = function(callback)
  callback({
    require("trouble.item").new({
      source = "lsp",
      buf = docbuf,
      filename = doc,
      pos = { 1, 0 },
      end_pos = { 1, 28 },
      text = "example",
      item = { kind = "Function", symbol = { name = "example" } },
    }),
  })
end
require("trouble").setup({ auto_preview = false })
vim.cmd.runtime("plugin/trouble.lua")

local keys = {
  ["C-Up"] = { "height", 2, "edgy_height_increase", "resize +2" },
  ["C-Down"] = { "height", -2, "edgy_height_decrease", "resize -2" },
  ["C-Right"] = { "width", 2, "edgy_width_increase", "vertical resize +2" },
  ["C-Left"] = { "width", -2, "edgy_width_decrease", "vertical resize -2" },
}
local edgy_keys = {}
for key, spec in pairs(keys) do
  local lhs = "<" .. key .. ">"
  local dim, amount = spec[1], spec[2]
  edgy_keys[lhs] = function(win)
    win:resize(dim, amount)
  end
  vim.keymap.set("n", lhs, "<cmd>" .. spec[4] .. "<cr>", { desc = "Fixture global resize" })
end
require("edgy").setup({
  animate = { enabled = false },
  options = { left = { interactive_resize = true, min_size = 10 } },
  left = {
    { ft = explorer_ft, size = { width = 0.2, height = 0.5 } },
    { ft = "trouble", size = { width = 0.2 } },
  },
  keys = edgy_keys,
})

vim.keymap.set("n", "e", function()
  require("UNX-snacks")[kind]({ git_status = false, diagnostics = false })
end)
vim.keymap.set("n", "t", "<cmd>Trouble symbols toggle<cr>")

local config = require("edgy.config")
local resize = require("edgy.resize")
local original_resize = resize.resize
local requests = {}
resize.resize = function(win, dim, delta, ...)
  requests[#requests + 1] = { win.win, dim, delta }
  return original_resize(win, dim, delta, ...)
end

local function managed(ft)
  for _, win in ipairs(config.layout.left.wins) do
    if win.visible and api.nvim_win_is_valid(win.win) and vim.bo[api.nvim_win_get_buf(win.win)].ft == ft then
      return win.win
    end
  end
end

local function list_win()
  local picker = require("UNX-snacks.picker").get({ source = kind })[1]
  local win = picker and picker.list.win.win
  return win and api.nvim_win_is_valid(win) and win
end

local function geometry(win)
  return { width = api.nvim_win_get_width(win), height = api.nvim_win_get_height(win) }
end

local pane, probe, result
local function check()
  local p = probe
  local errors = {}
  local function expect(condition, message)
    if not condition then
      errors[#errors + 1] = message
    end
  end
  expect(p.owner, "wrong mapping owner: " .. p.mapping)
  local expected = { { p.target, p.dim, p.delta } }
  expect(
    vim.deep_equal(requests, expected),
    "allocator requests " .. vim.inspect(requests) .. ", expected " .. vim.inspect(expected)
  )
  local expected_target, expected_sibling = vim.deepcopy(p.target_before), vim.deepcopy(p.sibling_before)
  expected_target[p.dim] = expected_target[p.dim] + p.delta
  expected_sibling[p.dim] = expected_sibling[p.dim] + (p.dim == "width" and p.delta or -p.delta)
  local actual = { geometry(p.target), geometry(p.sibling) }
  expect(vim.deep_equal(actual, { expected_target, expected_sibling }), "settled geometry: " .. vim.inspect(actual))
  expect(api.nvim_get_current_win() == p.focus and api.nvim_get_current_buf() == p.buf, "focus changed")
  expect(vim.fn.mode() == "n", "not in Normal mode after resize")
  return #errors == 0 and "ok" or (p.pane .. " " .. p.key .. ": " .. table.concat(errors, "; "))
end

-- A real terminal key after each resize key acknowledges input consumption.
-- Compare two samples across a redraw/reflow interval before reporting success.
vim.keymap.set("n", "<F8>", function()
  local first
  vim.defer_fn(function()
    first = { geometry(probe.target), geometry(probe.sibling) }
    vim.defer_fn(function()
      local ok, value = pcall(check)
      local stable = vim.deep_equal(first, { geometry(probe.target), geometry(probe.sibling) })
      result = ok and value == "ok" and not stable and "geometry did not settle" or value
    end, 100)
  end, 100)
end)

_G.edgy_key_integration = function(stage)
  local ok, value = pcall(function()
    if stage == "ready" then
      return "ok"
    end
    local explorer, trouble = managed(explorer_ft), managed("trouble")
    if stage == "e" then
      return explorer and list_win() == api.nvim_get_current_win() and "ok" or "pending"
    elseif stage == "t" then
      return trouble and "ok" or "pending"
    elseif stage == "both" then
      return explorer and trouble and list_win() and "ok" or "pending"
    elseif stage == "checked" then
      return result or "pending"
    elseif stage == "trouble" or stage == "explorer" then
      pane = stage
      api.nvim_set_current_win(assert(pane == "trouble" and trouble or list_win()))
      return "ok"
    end

    assert(vim.fn.mode() == "n", "not in Normal mode before resize")
    local spec = assert(keys[stage])
    local target = pane == "trouble" and trouble or explorer
    local other = pane == "trouble" and explorer or trouble
    local focus = pane == "trouble" and trouble or list_win()
    assert(api.nvim_get_current_win() == focus, "unexpected focused window")
    local map = vim.fn.maparg("<" .. stage .. ">", "n", false, true)
    local owner = map.buffer == 1 and type(map.callback) == "function"
    if owner then
      if pane == "trouble" then
        owner = debug.getinfo(map.callback, "S").source == "@" .. vim.env.EDGY_KEY_ROOT .. "/lua/edgy/actions.lua"
      else
        owner = map.desc == spec[3]
      end
    end
    requests, result = {}, nil
    probe = {
      pane = pane,
      key = stage,
      owner = owner,
      mapping = ("buffer=%s desc=%s"):format(tostring(map.buffer), tostring(map.desc)),
      target = target,
      sibling = other,
      dim = spec[1],
      delta = spec[2],
      target_before = geometry(target),
      sibling_before = geometry(other),
      focus = focus,
      buf = api.nvim_get_current_buf(),
    }
    return "ok"
  end)
  return ok and value or tostring(value)
end
