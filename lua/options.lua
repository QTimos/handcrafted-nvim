local M = {
	hl = vim.hl or vim.highlight
}
function M.setup()
	vim.g.mapleader = " "
	vim.g.localleader = " "
	vim.g.markdown_syntax_conceal = 1
	vim.g.netrw_list_hide = '^\\.\\.\\=/\\=$,^\\..*'
	vim.g.netrw_hide = 0
	vim.g.netrw_sizestyle = "b"
	vim.g.netrw_timefmt = "%Y-%m-%d %H:%Options:%S"

	-- General settings
	vim.opt.modelines = 0
	vim.opt.number = true
	vim.opt.relativenumber = true
	vim.opt.swapfile = false
	vim.opt.showcmd = true
	vim.opt.mouse = "a"
	vim.opt.pumheight = 10
	vim.opt.cmdheight = 1
	vim.opt.termguicolors = true
	vim.opt.showmode = true
	vim.opt.updatetime = 100
	vim.opt.timeoutlen = 300
	vim.opt.undofile = true

	-- Folds & indentation
	vim.opt.tabstop = 4
	vim.opt.shiftwidth = 4
	vim.opt.softtabstop = 4
	vim.opt.foldmethod = "syntax"
	vim.opt.foldlevelstart = 99
	vim.opt.foldcolumn = "1"
	vim.opt.cursorline = true
	vim.opt.colorcolumn = "80"
	vim.opt.list = true
	vim.opt.listchars = { tab = "»-", trail = "·", extends = "›", precedes = "‹" }

	-- Colorscheme settings
	M.hl.priorities.semantic_tokens = 0
end

return M
