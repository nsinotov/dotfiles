-- ===========================================
-- Neovim on Omarchy — my additions (module: omarchy)
-- ===========================================
-- Linked as lua/plugins/dotfiles.lua into Omarchy's LazyVim config, which stays
-- as it is. Returns the plugins of editor/nvim, NVIM_PLUGINS and the local ones,
-- and loads my options, keymaps and autocommands when LazyVim loads its own.
-- The extras are not here: LazyVim reads them earlier, so install.sh merges
-- them into lazyvim.json.

-- This file is reached through a link, so its real path leads to the repo
local this_file = vim.uv.fs_realpath(debug.getinfo(1, "S").source:sub(2))
local lua_dir = vim.fs.dirname(vim.fs.dirname(this_file)) .. "/editor/nvim/lua"

-- For lib.*. At the end of package.path and not on the runtime path, which
-- Neovim searches first: config.* and plugins.* stay Omarchy's.
local pattern = lua_dir .. "/?.lua"
if not package.path:find(pattern, 1, true) then
  package.path = package.path .. ";" .. pattern
end
local dotfiles = require("lib.dotfiles")

-- run — what one of my files returns. An error is shown as a message and costs
-- only that file: Neovim starts, and the other files load.
local function run(file)
  local ok, result = pcall(dofile, lua_dir .. "/" .. file)
  if ok then
    return result
  end
  vim.notify("dotfiles: " .. file .. ": " .. tostring(result), vim.log.levels.ERROR)
end

-- ---- Options ----
-- LazyVim's and Omarchy's are set before any plugin file is read
run("config/options.lua")

-- mmdc draws with the installed Chrome. Puppeteer checks that the file exists,
-- so it needs the whole path (also in mermaid_renders, lib/dotfiles.sh)
if dotfiles.module("mermaid") and not vim.env.PUPPETEER_EXECUTABLE_PATH then
  local chrome = vim.fn.exepath("google-chrome-stable")
  if chrome ~= "" then
    vim.env.PUPPETEER_EXECUTABLE_PATH = chrome
  end
end

-- ---- Autocommands and keymaps ----
local group = vim.api.nvim_create_augroup("dotfiles", { clear = true })

local autocmds_loaded = false
local function load_autocmds()
  if not autocmds_loaded then
    autocmds_loaded = true
    run("config/autocmds.lua")
  end
end

-- Right after LazyVim's and Omarchy's. With a file on the command line that is
-- before the file is read, long before VeryLazy; later, the autocommand that
-- turns spell off would miss that file.
vim.api.nvim_create_autocmd("User", {
  group = group,
  pattern = "LazyVimAutocmds",
  once = true,
  callback = load_autocmds,
})

-- LazyVim sets its keymaps in a later handler of this event, so wait for them
vim.api.nvim_create_autocmd("User", {
  group = group,
  pattern = "VeryLazy",
  once = true,
  callback = function()
    vim.schedule(function()
      load_autocmds()
      run("config/keymaps.lua")
    end)
  end,
})

-- ---- Plugins ----
local specs = {}
for _, path in ipairs(vim.fn.glob(lua_dir .. "/plugins/*.lua", false, true)) do
  local name = vim.fs.basename(path)
  if name ~= "jupyter.lua" then -- jupytext is not set up on Omarchy
    local spec = run("plugins/" .. name) or {}
    if name == "colorscheme.lua" then
      -- My italics for Catppuccin; which theme is used is Omarchy's choice
      spec = vim.tbl_filter(function(plugin)
        return plugin[1] == "catppuccin/nvim"
      end, spec)
    end
    table.insert(specs, spec)
  end
end
for _, spec in ipairs(dotfiles.optional_specs()) do
  if not spec.import then -- an extra, see above
    table.insert(specs, spec)
  end
end
vim.list_extend(specs, dotfiles.local_specs())

return specs
