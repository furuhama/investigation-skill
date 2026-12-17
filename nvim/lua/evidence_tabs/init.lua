-- evidence_tabs: open the core items of an evidence manifest as tabs titled by id and file name.
--
--   require('evidence_tabs').open('/path/to/manifest.json')
--   :EvidenceOpen {path} / :EvidenceReload / :EvidenceClose / :EvidenceGo {E#} / :EvidenceList
--
-- Principles:
--   * Never damage the user's buffers or tabs. Buffer names are left alone; tab titles
--     come from the tabline.
--   * Evidence tabs carry t:evidence_id and form one group that is reloaded and closed
--     as a unit.
--   * Highlights and notes live only in this plugin's extmark namespace and in
--     window-local winbars.
--
-- Requires Neovim 0.10+.
local M = {}

local SYMBOL_LOOKBACK = 80 -- keep in sync with scripts/validate_manifest.py

local ns = vim.api.nvim_create_namespace("evidence_tabs")

local state = {
  manifest_path = nil,
  manifest = nil,
  by_id = {}, -- id -> evidence item
  touched_bufs = {}, -- buffers we placed extmarks in
  loaded_by_us = {}, -- buffers this plugin loaded first (cleaned up on close)
  saved_tabline = nil, -- the user's 'tabline'
}

vim.api.nvim_set_hl(0, "EvidenceRange", { link = "Visual", default = true })
vim.api.nvim_set_hl(0, "EvidenceNote", { link = "Comment", default = true })
vim.api.nvim_set_hl(0, "EvidenceWarn", { link = "WarningMsg", default = true })

local function notify(msg, level)
  vim.notify("evidence: " .. msg, level or vim.log.levels.INFO)
end

local function esc(s)
  return (tostring(s):gsub("%%", "%%%%"))
end

local function lua_pattern_escape(s)
  return (s:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0"))
end

-- Whole-word match; same meaning as symbol_regex in validate_manifest.py.
local function has_symbol(line, symbol)
  -- Frontier patterns do not work when the symbol starts or ends with punctuation.
  if not symbol:match("^[%w_$]") or not symbol:match("[%w_$]$") then
    return line:find(symbol, 1, true) ~= nil
  end
  return line:find("%f[%w_$]" .. lua_pattern_escape(symbol) .. "%f[^%w_$]") ~= nil
end

local function read_manifest(path)
  local f, err = io.open(path, "r")
  if not f then
    return nil, "cannot open manifest: " .. tostring(err)
  end
  local content = f:read("*a")
  f:close()
  local ok, decoded = pcall(vim.json.decode, content, { luanil = { object = true, array = true } })
  if not ok or type(decoded) ~= "table" then
    return nil, "manifest is not valid JSON: " .. tostring(decoded)
  end
  if type(decoded.evidence) ~= "table" or type(decoded.repo_root) ~= "string" then
    return nil, "manifest has no repo_root or evidence"
  end
  return decoded
end

---------------------------------------------------------------------------
-- tabline: evidence tabs show "E1 state.ts"; other tabs show the buffer name as usual
---------------------------------------------------------------------------
local function evidence_tabs()
  local tabs = {}
  for _, tab in ipairs(vim.api.nvim_list_tabpages()) do
    local ok, eid = pcall(vim.api.nvim_tabpage_get_var, tab, "evidence_id")
    if ok then
      tabs[#tabs + 1] = { tab = tab, id = eid }
    end
  end
  return tabs
end

local LABEL_MAX_WIDTH = 20 -- display columns for one evidence tab label

-- Truncate to a display width, ending with "…" when cut.
local function truncate(s, width)
  if vim.fn.strdisplaywidth(s) <= width then
    return s
  end
  local out, n = "", vim.fn.strchars(s)
  for i = 0, n - 1 do
    local ch = vim.fn.strcharpart(s, i, 1)
    if vim.fn.strdisplaywidth(out .. ch) > width - 1 then
      break
    end
    out = out .. ch
  end
  return out .. "…"
end

-- File name of an evidence item; the parent directory is added when basenames collide.
local function file_label(e, counts)
  local base = vim.fn.fnamemodify(e.file, ":t")
  if (counts[base] or 0) > 1 then
    local parent = vim.fn.fnamemodify(e.file, ":h:t")
    if parent ~= "" and parent ~= "." then
      return parent .. "/" .. base
    end
  end
  return base
end

function M.tabline()
  local parts = {}
  local current = vim.api.nvim_get_current_tabpage()
  local counts = {}
  for _, t in ipairs(evidence_tabs()) do
    local e = state.by_id[t.id]
    if e then
      local base = vim.fn.fnamemodify(e.file, ":t")
      counts[base] = (counts[base] or 0) + 1
    end
  end
  for i, tab in ipairs(vim.api.nvim_list_tabpages()) do
    local hl = tab == current and "%#TabLineSel#" or "%#TabLine#"
    local ok, eid = pcall(vim.api.nvim_tabpage_get_var, tab, "evidence_id")
    local label
    if ok then
      local e = state.by_id[eid]
      if e then
        local warn = e._warn and " ⚠" or ""
        local prefix = e.id .. " "
        label = prefix .. truncate(file_label(e, counts), LABEL_MAX_WIDTH - vim.fn.strdisplaywidth(prefix .. warn)) .. warn
      else
        label = eid
      end
    else
      local win = vim.api.nvim_tabpage_get_win(tab)
      local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win))
      label = name ~= "" and vim.fn.fnamemodify(name, ":t") or "[No Name]"
    end
    table.insert(parts, string.format("%s%%%dT %s ", hl, i, esc(label)))
  end
  table.insert(parts, "%#TabLineFill#%T")
  return table.concat(parts)
end

local function install_tabline()
  if state.saved_tabline == nil then
    state.saved_tabline = vim.o.tabline
  end
  vim.o.tabline = "%!v:lua.require'evidence_tabs'.tabline()"
  if vim.o.showtabline < 1 then
    vim.o.showtabline = 1
  end
end

local function restore_tabline()
  if state.saved_tabline ~= nil then
    vim.o.tabline = state.saved_tabline
    state.saved_tabline = nil
  end
end

---------------------------------------------------------------------------
-- Evidence tabs
---------------------------------------------------------------------------
-- Re-locate the range from the symbol. Returns start, end, warning (or nil).
local function resolve_range(lines, e)
  local nlines = #lines
  local s, en = e.start_line, e.end_line
  local len = en - s
  if type(e.symbol) == "string" and e.symbol ~= "" then
    for i = math.max(1, s - SYMBOL_LOOKBACK), math.min(nlines, en) do
      if has_symbol(lines[i], e.symbol) then
        return math.min(s, nlines), math.min(en, nlines), nil
      end
    end
    -- Not where the manifest says: take the occurrence closest to start_line.
    local best
    for i = 1, nlines do
      if has_symbol(lines[i], e.symbol) and (not best or math.abs(i - s) < math.abs(best - s)) then
        best = i
      end
    end
    if best then
      return best,
        math.min(best + len, nlines),
        string.format("symbol '%s' re-located to L%d (was L%d-%d); range is estimated", e.symbol, best, s, en)
    end
    return math.max(1, math.min(s, nlines)),
      math.max(1, math.min(en, nlines)),
      string.format("symbol '%s' not found in the file; showing the original lines", e.symbol)
  end
  if s > nlines then
    return math.max(1, nlines), math.max(1, nlines), string.format("L%d is past the end of the file (%d lines)", s, nlines)
  end
  return s, math.min(en, nlines), nil
end

local function open_evidence_tab(e)
  local path = vim.fs.joinpath(state.manifest.repo_root, e.file)
  if vim.fn.filereadable(path) == 0 then
    e._warn = "file not found: " .. e.file
    vim.cmd("$tabnew")
    vim.bo.buftype = "nofile"
    vim.bo.bufhidden = "wipe"
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "[" .. e.id .. "] " .. e._warn })
    vim.t.evidence_id = e.id
    return
  end

  local existed = vim.fn.bufnr(path) ~= -1
  vim.cmd("$tabnew " .. vim.fn.fnameescape(path))
  vim.t.evidence_id = e.id
  local buf = vim.api.nvim_get_current_buf()
  local win = vim.api.nvim_get_current_win()
  if not existed then
    state.loaded_by_us[buf] = true
  end
  state.touched_bufs[buf] = true

  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local s, en, warn = resolve_range(lines, e)
  e._warn = warn

  vim.api.nvim_buf_set_extmark(buf, ns, s - 1, 0, {
    end_row = en, -- column 0 of the line after end_line = through the end of end_line
    end_col = 0,
    hl_group = "EvidenceRange",
    hl_eol = true,
    strict = false,
    priority = 150,
  })
  vim.api.nvim_buf_set_extmark(buf, ns, s - 1, 0, {
    virt_text = { { "  ◀ " .. e.id .. ": " .. e.why, "EvidenceNote" } },
    virt_text_pos = "eol",
    strict = false,
  })

  -- The winbar is window-local: role, range, reason, and any warning stay visible.
  local bar = string.format("%%#Title# %s %s %%#EvidenceNote# L%d-%d  %s", esc(e.id), esc(e.role), s, en, esc(e.why))
  if warn then
    bar = bar .. "  %#EvidenceWarn#⚠ " .. esc(warn)
  end
  vim.wo[win].winbar = bar

  vim.fn.winrestview({ topline = math.max(1, s - 3), lnum = s, col = 0 })
end

local function open_supporting_list(supporting)
  vim.cmd("$tabnew")
  vim.t.evidence_id = "supporting"
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "evidencelist"
  pcall(vim.api.nvim_buf_set_name, buf, "evidence://supporting")

  local lines = { "Supporting evidence (<CR> opens it as a tab, q closes this list)", "" }
  local line_to_id = {}
  for _, e in ipairs(supporting) do
    table.insert(lines, string.format("[%s] %s  %s:%d-%d", e.id, e.role, e.file, e.start_line, e.end_line))
    line_to_id[#lines] = e.id
    table.insert(lines, "      " .. e.why)
    line_to_id[#lines] = e.id
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  vim.keymap.set("n", "<CR>", function()
    local id = line_to_id[vim.api.nvim_win_get_cursor(0)[1]]
    if id then
      M.go(id)
    end
  end, { buffer = buf, desc = "Open evidence" })
  vim.keymap.set("n", "q", "<cmd>tabclose<CR>", { buffer = buf })
end

---------------------------------------------------------------------------
-- Public API
---------------------------------------------------------------------------

--- Close the evidence group. The user's own tabs and buffers are left alone.
function M.close()
  local tabs = evidence_tabs()
  if #tabs > 0 and #tabs == #vim.api.nvim_list_tabpages() then
    vim.cmd("$tabnew") -- keep one empty tab if every tab is an evidence tab
  end
  for _, t in ipairs(tabs) do
    if vim.api.nvim_tabpage_is_valid(t.tab) then
      vim.cmd(vim.api.nvim_tabpage_get_number(t.tab) .. "tabclose!")
    end
  end
  for buf in pairs(state.touched_bufs) do
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    end
  end
  -- Unload only buffers we loaded, that are unmodified and no longer shown anywhere.
  for buf in pairs(state.loaded_by_us) do
    if vim.api.nvim_buf_is_valid(buf) and not vim.bo[buf].modified and #vim.fn.win_findbuf(buf) == 0 then
      pcall(vim.api.nvim_buf_delete, buf, {})
    end
  end
  state.touched_bufs, state.loaded_by_us, state.by_id = {}, {}, {}
  state.manifest = nil
  restore_tabline()
end

--- Open a manifest, replacing any evidence group already open.
function M.open(manifest_path)
  manifest_path = manifest_path and vim.fn.fnamemodify(manifest_path, ":p") or state.manifest_path
  if not manifest_path then
    notify("give the path of a manifest", vim.log.levels.ERROR)
    return
  end
  local manifest, err = read_manifest(manifest_path)
  if not manifest then
    notify(err, vim.log.levels.ERROR)
    return
  end

  M.close()
  state.manifest_path = manifest_path
  state.manifest = manifest

  local core, supporting = {}, {}
  for _, e in ipairs(manifest.evidence) do
    state.by_id[e.id] = e
    if e.importance == "core" then
      table.insert(core, e)
    else
      table.insert(supporting, e)
    end
  end

  install_tabline()
  local origin = vim.api.nvim_get_current_tabpage()
  local origin_is_blank = vim.fn.tabpagenr("$") == 1
    and vim.api.nvim_buf_get_name(0) == ""
    and not vim.bo.modified
    and vim.api.nvim_buf_line_count(0) <= 1
    and vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] == ""

  for _, e in ipairs(core) do
    open_evidence_tab(e)
  end
  if #supporting > 0 then
    open_supporting_list(supporting)
  end
  -- Drop the empty tab Neovim started with (but never a tab the user is working in).
  if origin_is_blank and vim.api.nvim_tabpage_is_valid(origin) then
    vim.cmd(vim.api.nvim_tabpage_get_number(origin) .. "tabclose")
  end

  if #core > 0 then
    M.go(core[1].id)
  end
  local warns = {}
  for _, e in ipairs(manifest.evidence) do
    if e._warn then
      warns[#warns + 1] = e.id .. ": " .. e._warn
    end
  end
  notify(string.format("%d core / %d supporting  %s", #core, #supporting, manifest.question or ""))
  if #warns > 0 then
    notify(table.concat(warns, "\n"), vim.log.levels.WARN)
  end
end

function M.reload()
  M.open(state.manifest_path)
end

--- Jump to an evidence tab by ID ("E3", "[E3]" or "3"). Supporting items are opened on demand.
function M.go(id)
  id = tostring(id):upper():gsub("^%[", ""):gsub("%]$", "")
  if not id:match("^E") then
    id = "E" .. id
  end
  for _, t in ipairs(evidence_tabs()) do
    if t.id == id then
      vim.api.nvim_set_current_tabpage(t.tab)
      return true
    end
  end
  local e = state.by_id[id]
  if not e then
    notify(id .. " is not in the manifest", vim.log.levels.WARN)
    return false
  end
  open_evidence_tab(e)
  return true
end

function M.list()
  for _, t in ipairs(evidence_tabs()) do
    if t.id == "supporting" then
      vim.api.nvim_set_current_tabpage(t.tab)
      return
    end
  end
  notify("there is no supporting evidence")
end

function M.ids()
  local ids = {}
  if state.manifest then
    for _, e in ipairs(state.manifest.evidence) do
      ids[#ids + 1] = e.id
    end
  end
  return ids
end

return M
