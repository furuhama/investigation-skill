-- Headless tests for the Neovim plugin. Run through tests/run_tests.sh, which sets
-- EVIDENCE_FIXTURES to a temporary copy of the fixtures with real repo_root paths.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root .. "/nvim")
vim.cmd.runtime("plugin/evidence_tabs.lua")
local et = require("evidence_tabs")
local fx = vim.env.EVIDENCE_FIXTURES or error("run this through tests/run_tests.sh")
local ns = vim.api.nvim_get_namespaces().evidence_tabs
local fails = 0

local function check(cond, msg)
  print((cond and "PASS " or "FAIL ") .. msg)
  if not cond then
    fails = fails + 1
  end
end

local function evtabs()
  local r = {}
  for _, t in ipairs(vim.api.nvim_list_tabpages()) do
    local ok, id = pcall(vim.api.nvim_tabpage_get_var, t, "evidence_id")
    if ok then
      r[#r + 1] = id
    end
  end
  return r
end

-- The user's own tab, with an unsaved edit.
vim.cmd("edit " .. fx .. "repo/db/schema.sql")
vim.api.nvim_buf_set_lines(0, 0, 0, false, { "-- user edit" })
local user_buf = vim.api.nvim_get_current_buf()

et.open(fx .. "good.json")
check(vim.deep_equal(evtabs(), { "E1", "E2", "supporting" }), "core tabs in manifest order, then the supporting list: " .. vim.inspect(evtabs()))
check(vim.fn.tabpagenr("$") == 4, "the user's tab is kept (tabs=" .. vim.fn.tabpagenr("$") .. ")")
check(vim.t.evidence_id == "E1", "starts on the first core tab")
check(vim.api.nvim_win_get_cursor(0)[1] == 105, "cursor on E1's start_line")
check(vim.api.nvim_buf_get_name(0):match("state%.ts$") ~= nil, "buffer keeps its real file name")
local tl = et.tabline()
check(tl:find("E1 state.ts", 1, true) ~= nil, "tabline shows 'E1 <file name>'")
check(tl:find("E2 schema.sql", 1, true) ~= nil, "tabline shows 'E2 <file name>'")
check(tl:find("Branch deciding billing", 1, true) == nil, "tabline does not show the role")
check(tl:find("schema.sql", 1, true) ~= nil, "the user's tab shows its file name")
local hl
for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })) do
  if m[4].hl_group == "EvidenceRange" then
    hl = m
  end
end
check(hl and hl[2] == 104 and hl[4].end_row == 110, "lines 105-110 highlighted")
check(vim.wo.winbar:find("returns free", 1, true) ~= nil, "winbar shows why")
check(vim.api.nvim_buf_get_lines(user_buf, 0, 1, false)[1] == "-- user edit", "the user's unsaved edit survives")

et.go("E3")
check(vim.t.evidence_id == "E3", ":EvidenceGo E3 opens a supporting item as a tab")
vim.cmd("EvidenceGo [E2]")
check(vim.t.evidence_id == "E2", "[E2] form works too")

et.open(fx .. "good.json")
check(#evtabs() == 3, "reopening does not multiply tabs: " .. #evtabs())

et.open(fx .. "drift_symbol.json")
et.go("E1")
check(vim.api.nvim_win_get_cursor(0)[1] == 105, "shifted lines are re-located to line 105 via symbol")
check(vim.wo.winbar:find("re-located", 1, true) ~= nil, "winbar says it was re-located")

et.open(fx .. "bad_symbol_substring.json")
check(vim.tbl_contains(evtabs(), "E1"), "tab stays open when the symbol is not found")
et.go("E1")
check(vim.wo.winbar:find("not found", 1, true) ~= nil, "winbar says the symbol was not found")

et.open(fx .. "bad_missing_file.json")
check(vim.tbl_contains(evtabs(), "E1"), "a missing file does not raise an error")

et.close()
check(#evtabs() == 0, "close removes every evidence tab")
check(vim.fn.tabpagenr("$") == 1 and vim.api.nvim_get_current_buf() == user_buf, "only the user's tab is left")
check(vim.o.tabline == "", "tabline is restored")
check(vim.api.nvim_buf_get_lines(user_buf, 0, 1, false)[1] == "-- user edit", "the user's edit survives close")
local leftover = 0
for _, b in ipairs(vim.api.nvim_list_bufs()) do
  if vim.api.nvim_buf_get_name(b):match("state%.ts$") and vim.api.nvim_buf_is_loaded(b) then
    leftover = leftover + 1
  end
end
check(leftover == 0, "buffers the plugin loaded are cleaned up")
check(#vim.api.nvim_buf_get_extmarks(user_buf, ns, 0, -1, {}) == 0, "no extmarks left in the user's buffer")

print(fails == 0 and "ALL PASS" or (fails .. " FAILED"))
vim.cmd("qa!")
