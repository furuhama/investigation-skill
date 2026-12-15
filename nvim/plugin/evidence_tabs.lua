if vim.g.loaded_evidence_tabs then
  return
end
vim.g.loaded_evidence_tabs = true

local function et()
  return require("evidence_tabs")
end

vim.api.nvim_create_user_command("EvidenceOpen", function(o)
  et().open(o.args ~= "" and o.args or nil)
end, { nargs = "?", complete = "file", desc = "Open an evidence manifest" })

vim.api.nvim_create_user_command("EvidenceReload", function()
  et().reload()
end, { desc = "Reload the current evidence manifest" })

vim.api.nvim_create_user_command("EvidenceClose", function()
  et().close()
end, { desc = "Close all evidence tabs" })

vim.api.nvim_create_user_command("EvidenceGo", function(o)
  et().go(o.args)
end, {
  nargs = 1,
  complete = function()
    return et().ids()
  end,
  desc = "Jump to an evidence tab (e.g. :EvidenceGo E3)",
})

vim.api.nvim_create_user_command("EvidenceList", function()
  et().list()
end, { desc = "Show the supporting evidence list" })
