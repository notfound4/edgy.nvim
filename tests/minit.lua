#!/usr/bin/env -S nvim -l

vim.env.LAZY_STDPATH = vim.fn.fnamemodify(".tests", ":p")
local lazypath = vim.env.LAZY_STDPATH .. "/lazy.nvim"
if not vim.uv.fs_stat(lazypath) then
  local output = vim.fn.system({
    "git",
    "clone",
    "--filter=blob:none",
    "https://github.com/folke/lazy.nvim.git",
    lazypath,
  })
  assert(vim.v.shell_error == 0, output)
end
vim.opt.rtp:prepend(lazypath)

require("lazy.minit").setup({
  spec = { { dir = vim.uv.cwd() } },
})
