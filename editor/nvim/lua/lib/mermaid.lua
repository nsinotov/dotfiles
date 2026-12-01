-- Mermaid preview outside the buffer (module: mermaid)
--
-- snacks.nvim draws diagrams inline only in terminals with the kitty graphics
-- protocol. This renders the block under the cursor with the same mmdc theme
-- and opens the image in a viewer, which also works in GUIs such as Neovide.

local M = {}

-- block — source lines of the ```mermaid fence around the cursor, or nil
function M.block()
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  local first
  for i = row, 1, -1 do
    if lines[i]:match("^%s*```+%s*mermaid") then
      first = i
      break
    elseif i < row and lines[i]:match("^%s*```") then
      -- Another fence opens or closes above: the cursor is outside a mermaid block
      return nil
    end
  end
  if not first then
    return nil
  end
  for i = first + 1, #lines do
    if lines[i]:match("^%s*```+%s*$") then
      return i >= row and vim.list_slice(lines, first + 1, i - 1) or nil
    end
  end
end

-- render — draw the source with mmdc into the cache dir and call callback(png)
function M.render(source, callback)
  local config = vim.fn.stdpath("config") .. "/mermaid.json"
  local theme = table.concat(vim.fn.readfile(config), "\n")
  local ok, decoded = pcall(vim.json.decode, theme)
  -- A viewer has its own backdrop, so paint the theme's background instead of transparency
  local background = ok and decoded.themeVariables and decoded.themeVariables.background or "white"

  local dir = vim.fn.stdpath("cache") .. "/mermaid-preview"
  vim.fn.mkdir(dir, "p")
  -- Named by source and theme: an unchanged diagram is not drawn twice
  local base = dir .. "/" .. vim.fn.sha256(source .. theme):sub(1, 16)
  local png = base .. ".png"
  if vim.uv.fs_stat(png) then
    return callback(png)
  end

  vim.fn.writefile(vim.split(source, "\n"), base .. ".mmd")
  local cmd = { "mmdc", "-i", base .. ".mmd", "-o", png, "-b", background, "-c", config, "-s", "2" }
  vim.system(cmd, { text = true }, function(result)
    vim.schedule(function()
      if result.code == 0 and vim.uv.fs_stat(png) then
        callback(png)
      else
        vim.notify("mmdc failed: " .. (result.stderr or ""), vim.log.levels.ERROR, { title = "Mermaid" })
      end
    end)
  end)
end

-- preview — show the diagram under the cursor in Quick Look (macOS) or the default image viewer
function M.preview()
  local block = M.block()
  if not block then
    vim.notify("No mermaid block under the cursor", vim.log.levels.WARN, { title = "Mermaid" })
    return
  end
  if vim.fn.executable("mmdc") ~= 1 then
    vim.notify("mmdc not found (run install.sh)", vim.log.levels.ERROR, { title = "Mermaid" })
    return
  end
  M.render(table.concat(block, "\n"), function(png)
    if vim.fn.has("mac") == 1 and vim.fn.executable("qlmanage") == 1 then
      vim.system({ "qlmanage", "-p", png }, { stdout = false, stderr = false, detach = true })
    else
      vim.ui.open(png)
    end
  end)
end

return M
