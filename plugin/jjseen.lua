if vim.g.loaded_jjseen then
  return
end
vim.g.loaded_jjseen = true

-- :Seen [rev] opens or closes the sidebar for trunk()..rev, rev defaulting to @.
vim.api.nvim_create_user_command("Seen", function(opts)
  require("jjseen").toggle(opts.args ~= "" and opts.args or nil)
end, { nargs = "?", desc = "Open or close the seen sidebar" })
