local helpers = require("helpers")

local M = {}

function M.setup()
	local auto_pairs_augroup = vim.api.nvim_create_augroup("Pairs", { clear = true })
	vim.api.nvim_create_autocmd({"FileType"}, {
		group = auto_pairs_augroup,
		pattern = { "c", "python", "lua", "vim", "rust", "go" },
		callback = function()
			vim.keymap.set("i", "(", "()<Left>", { buffer = 0, silent = true })
			vim.keymap.set("i", "[", "[]<Left>", { buffer = 0, silent = true })
			vim.keymap.set("i", "{", "{}<Left>", { buffer = 0, silent = true })
			vim.keymap.set("i", "\"", "\"\"<Left>", { buffer = 0, silent = true })
			vim.keymap.set("i", "'", "''<Left>", { buffer = 0, silent = true })
			vim.keymap.set("i", ")", "getline('.')[col('.')-1] == ')' ? '<Right>' : ')'", { buffer = 0, expr = true, silent = true, replace_keycodes = false })
			vim.keymap.set("i", "]", "getline('.')[col('.')-1] == ']' ? '<Right>' : ']'", { buffer = 0, expr = true, silent = true, replace_keycodes = false })
			vim.keymap.set("i", "}", "getline('.')[col('.')-1] == '}' ? '<Right>' : '}'", { buffer = 0, expr = true, silent = true, replace_keycodes = false })
			vim.keymap.set("i", "<BS>", function()
				local line = vim.fn.getline('.')
				local col = vim.fn.col('.')
				local pair = string.sub(line, col - 1, col)
				local pairs = { ['""']=true, ["''"]=true, ['()']=true, ['[]']=true, ['{}']=true }
				if pairs[pair] then
					return "<BS><Del>"
				else
					return "<BS>"
				end
			end, { buffer = 0, expr = true, silent = true })
		end
	})
	vim.api.nvim_create_autocmd({"BufEnter"}, {
		pattern = "*",
		group = auto_pairs_augroup,
		callback = function()
			local file_type = vim.bo[0].filetype
			if helpers.in_list(file_type, { "c", "python", "lua", "vim", "rust", "go" }) then
				vim.opt.colorcolumn = "80"
			end
		end
	})
end

return M
