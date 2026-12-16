-- Checks of omarchy/nvim.lua, run by test/omarchy.sh in its temporary home:
--   nvim --clean --headless -l test/omarchy-nvim.lua [broken]
-- Loads the linked plugin file as lazy.nvim does and plays LazyVim's events.
-- With "broken", the link leads to a repo where two files fail.

local config = vim.fn.stdpath("config")
assert(config:find(vim.env.HOME, 1, true) == 1, "not in the temporary home: " .. config)
vim.opt.rtp:prepend(config) -- left out by --clean
vim.loader.enable() -- as lazy.nvim does
vim.g.mapleader = " "

local function load_plugin_file()
  local specs = {}
  local function flatten(spec)
    if type(spec[1]) == "table" or #spec > 1 then
      vim.tbl_map(flatten, spec)
    elseif next(spec) then
      assert(not spec.import, "an extra must come from lazyvim.json: " .. vim.inspect(spec))
      assert(not vim.tbl_get(spec, "opts", "colorscheme"), "the colour scheme is Omarchy's choice")
      specs[spec[1]] = spec
    end
  end
  flatten(assert(loadfile(config .. "/lua/plugins/dotfiles.lua"))())
  return specs
end

-- resolve — the file that require(name) would run
local function resolve(name)
  for _, loader in ipairs(package.loaders) do
    local chunk = loader(name)
    if type(chunk) == "function" then
      return debug.getinfo(chunk, "S").source:sub(2)
    end
  end
end

local function mapping(lhs)
  return vim.fn.maparg(lhs, "n", false, true).desc
end

local function count(event)
  return #vim.api.nvim_get_autocmds({ event = event })
end

local function fire(pattern)
  vim.api.nvim_exec_autocmds("User", { pattern = pattern, modeline = false })
end

-- markdown_spell — the option in a new markdown buffer
local function markdown_spell()
  vim.cmd.enew({ bang = true })
  vim.bo.filetype = "markdown"
  return vim.wo.spell
end

if arg[1] == "broken" then
  local messages = {}
  vim.notify = function(message)
    table.insert(messages, message)
  end
  local specs = load_plugin_file()
  local text = table.concat(messages, "\n")
  assert(#messages == 2, "one message per broken file expected:\n" .. text)
  assert(text:find("dotfiles: plugins/matchup.lua: .*boom"), "matchup.lua is not named:\n" .. text)
  assert(text:find("dotfiles: config/options.lua: "), "options.lua is not named:\n" .. text)
  assert(specs["christoomey/vim-tmux-navigator"] and not specs["andymass/vim-matchup"], "the other files must load")
  return
end

-- ---- Specs ----
local before = { vim.o.relativenumber, vim.g.autoformat }
local specs = load_plugin_file()
for _, name in ipairs({
  "dlyongemallo/diffview-plus.nvim",
  "Wansmer/langmapper.nvim",
  "andymass/vim-matchup",
  "christoomey/vim-tmux-navigator",
  "folke/snacks.nvim",
  "catppuccin/nvim",
  "saghen/blink.cmp",
  "ci/plugin-one",
  "ci/plugin-two",
  "ci/local-plugin",
}) do
  assert(specs[name], "no spec for " .. name)
end
assert(not specs["GCBallesteros/jupytext.nvim"], "jupytext must not be there")
assert(specs["catppuccin/nvim"].opts.styles.comments[1] == "italic", "no italics")

-- ---- Modules ----
for _, name in ipairs({ "options", "keymaps", "autocmds" }) do
  local file = resolve("config." .. name)
  assert(file == config .. "/lua/config/" .. name .. ".lua", "config." .. name .. " is " .. tostring(file))
end
assert(resolve("lib.mermaid"), "lib.mermaid is not found")

-- ---- Options, at load time ----
assert(vim.o.langmap ~= "", "langmap is empty")
assert(vim.g.lazyvim_prettier_needs_config == true, "options.lua did not run")
assert(vim.deep_equal(before, { vim.o.relativenumber, vim.g.autoformat }), "Omarchy's options changed")
assert(vim.env.PUPPETEER_EXECUTABLE_PATH == vim.env.CHROME, "browser: " .. tostring(vim.env.PUPPETEER_EXECUTABLE_PATH))

-- ---- Autocommands and keys ----
-- LazyVim's handlers come after mine, because it sets them up later
vim.api.nvim_create_autocmd("FileType", {
  pattern = "markdown",
  callback = function()
    vim.opt_local.spell = true
  end,
})
vim.api.nvim_create_autocmd("User", {
  pattern = "VeryLazy",
  callback = function()
    vim.keymap.set("n", "<leader>yp", "<nop>", { desc = "LazyVim's" })
  end,
})
assert(count("CmdlineEnter") == 0 and not mapping("<leader>yp"), "loaded too early")
assert(markdown_spell(), "the stand-in for lazyvim_wrap_spell does not work")

-- "nvim README.md": LazyVim loads the autocommands before the file, long before VeryLazy
fire("LazyVimAutocmds")
assert(not markdown_spell(), "spell is on in a file from the command line")

fire("VeryLazy")
vim.wait(1000, function()
  return mapping("<leader>yP") ~= nil
end)
assert(mapping("<leader>yp") == "Copy relative file path", "<leader>yp: " .. tostring(mapping("<leader>yp")))
assert(not markdown_spell(), "spell is on after VeryLazy")
assert(count("CmdlineEnter") == 1 and vim.g.ci_local_init == 1, "the autocommands were loaded twice")

-- Latin layout on ":"; test/omarchy.sh looks at what was called
vim.api.nvim_feedkeys(vim.keycode(":<Esc>/<Esc>"), "tx", false)

-- Without LazyVim's own event, VeryLazy is enough
vim.api.nvim_clear_autocmds({ event = "CmdlineEnter" })
load_plugin_file()
fire("VeryLazy")
vim.wait(1000, function()
  return count("CmdlineEnter") > 0
end)
assert(count("CmdlineEnter") == 1, "VeryLazy does not load the autocommands")
