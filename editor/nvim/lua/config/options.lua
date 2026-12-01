-- Options are automatically loaded before lazy.nvim startup
-- Default options that are always set: https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/config/options.lua
-- Add any additional options here

-- ---- Cyrillic → Latin langmap (RU + UA), module: keyboard-ua-ru ----
-- Translates Cyrillic keystrokes to their QWERTY positional equivalents in
-- Normal, Visual, Select, and Operator-pending modes. Insert mode is untouched.
-- The input method itself is not switched on mode changes; langmap makes
-- Normal mode work whatever layout is active.
--
-- langremap is off by default in Neovim, which is correct: langmap applies to
-- raw keystrokes only, not to keys produced by mappings. <leader> sequences
-- therefore work normally — the Cyrillic key after <Space> is a raw keystroke
-- and gets translated before which-key sees it.
--
-- Escaping inside langmap strings (format: fromstring;tostring):
--   ';' in to-string → '\;' in langmap → '\\;' in Lua double-quoted string
--   ',' in to-string → '\,' in langmap → '\\,' in Lua double-quoted string
--   '"' in to-string → not a langmap special char, but needs '\"' in Lua string

if require("lib.dotfiles").module("keyboard-ua-ru") then
  vim.opt.langmap = table.concat({
    -- Russian lowercase (33 chars each): й→q  ц→w  у→e  к→r  е→t  н→y  г→u
    --   ш→i  щ→o  з→p  х→[  ъ→]  ф→a  ы→s  в→d  а→f  п→g  р→h  о→j  л→k
    --   д→l  ж→;  э→'  я→z  ч→x  с→c  м→v  и→b  т→n  ь→m  б→,  ю→.  ё→`
    "йцукенгшщзхъфывапролджэячсмитьбюё;qwertyuiop[]asdfghjkl\\;'zxcvbnm\\,.`",

    -- Russian uppercase (33 chars each): Й→Q … Ё→~
    --   Х→{  Ъ→}  Ж→:  Э→"  Б→<  Ю→>
    "ЙЦУКЕНГШЩЗХЪФЫВАПРОЛДЖЭЯЧСМИТЬБЮЁ;QWERTYUIOP{}ASDFGHJKL:\"ZXCVBNM<>~",

    -- Ukrainian-only lowercase (4 chars): і→s  ї→]  є→'  ґ→`
    "іїєґ;s]'`",

    -- Ukrainian-only uppercase (4 chars): І→S  Ї→}  Є→"  Ґ→~
    "ІЇЄҐ;S}\"~",
  }, ",")
end

-- Limitations:
--   ё / ґ (backtick position): included, but the actual key depends on the
--     specific UA-RU variant. If backtick produces neither, the entries are
--     harmless no-ops. Verify with ':verbose set langmap?' and test the key.
--
--   / key (search mode entry): on most Mac ЙЦУКЕН variants '/' stays as '/'.
--     If the active layout remaps it to a Cyrillic char, add that char→'/' pair here.
--     Inside the search prompt, langmap does not apply (not Normal mode), so
--     the IM must be English.
--
--   Command-line input (:w, :q, etc.): langmap translates Ж→':' to enter
--     command mode, but keys typed inside the command line are raw — see the
--     CmdlineEnter autocmd in autocmds.lua for the safety-net IM switch.

-- ---- Formatting ----
-- Run Prettier only in projects that have a Prettier config (no default-style rewrites)
vim.g.lazyvim_prettier_needs_config = true

-- ---- Neovide (GUI frontend) ----
if vim.g.neovide then
  -- The font is set in Neovide's own config.toml ([font]), not here: guifont
  -- cannot switch off ligatures, and a non-empty guifont replaces that whole
  -- section, features and italic faces included
  vim.o.linespace = 4

  -- Left Option sends Alt/Meta (<A-j>, <A-k>, …) as in Ghostty; right Option
  -- still types special characters
  vim.g.neovide_input_macos_option_key_is_meta = "only_left"
  vim.g.neovide_cursor_animation_length = 0.04
  vim.g.neovide_scroll_animation_length = 0.1
  vim.g.neovide_cursor_trail_size = 0.3

  -- macOS standard clipboard shortcuts
  vim.keymap.set({ "n", "v" }, "<D-c>", '"+y')
  vim.keymap.set({ "n", "v" }, "<D-v>", '"+p')
  vim.keymap.set("i", "<D-v>", "<C-r>+")
  vim.keymap.set({ "c", "t" }, "<D-v>", "<C-r>+")
end
