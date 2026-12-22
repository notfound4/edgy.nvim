local api = vim.api
local key = "<C-Up>"
local ft = "edgy_test_actions"

local function local_mapping(buf)
  for _, mapping in ipairs(api.nvim_buf_get_keymap(buf, "n")) do
    if mapping.lhs == key then
      return mapping
    end
  end
end

local function register(mappings, check)
  vim.cmd.tabnew()
  local source_win = api.nvim_get_current_win()
  local source_buf = api.nvim_get_current_buf()
  local target_buf = api.nvim_create_buf(false, true)
  local function map(buf, desc)
    vim.keymap.set("n", key, "g0", { buffer = buf, desc = desc })
  end

  local ok, err = pcall(function()
    if mappings.source then
      map(source_buf, "source-local")
    end
    if mappings.target then
      map(target_buf, "target-local")
    end
    if mappings.global then
      map(nil, "global")
    end

    -- Let Edgy discover the new split from the original window, not as a
    -- side effect of entering the target during nvim_open_win().
    vim.bo[target_buf].filetype = ft
    local target_win = api.nvim_open_win(target_buf, false, { split = "right", win = source_win, noautocmd = true })
    assert.are.equal(source_win, api.nvim_get_current_win())
    require("edgy").setup({ left = { ft }, keys = { [key] = function() end } })
    assert(require("edgy").get_win(target_win), "Edgy did not register the target split")
    check(target_buf, source_win, source_buf)
  end)

  if mappings.global then
    vim.keymap.del("n", key)
  end
  vim.cmd("noautocmd tabclose!")
  api.nvim_buf_delete(target_buf, { force = true })
  assert(ok, err)
end

describe("Edgy action mappings", function()
  it("installs a target mapping despite a conflict in the focused buffer", function()
    register({ source = true }, function(target, _, source)
      assert.are.equal("source-local", local_mapping(source).desc)
      assert.is_function(assert(local_mapping(target), "missing target-local mapping").callback)
    end)
  end)

  it("preserves an existing mapping in the target buffer", function()
    register({ target = true }, function(target)
      local mapping = assert(local_mapping(target), "missing existing target-local mapping")
      assert.same({ desc = "target-local", rhs = "g0" }, { desc = mapping.desc, rhs = mapping.rhs })
    end)
  end)

  it("installs a target-local mapping over a global fallback", function()
    register({ global = true }, function(target)
      assert.is_function(assert(local_mapping(target), "missing target-local mapping").callback)
      assert.are.equal("global", vim.fn.maparg(key, "n", false, true).desc)
    end)
  end)

  it("preserves the original focused window and buffer", function()
    register({ source = true }, function(_, win, buf)
      assert.are.equal(win, api.nvim_get_current_win())
      assert.are.equal(buf, api.nvim_get_current_buf())
    end)
  end)
end)
