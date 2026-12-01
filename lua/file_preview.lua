local helpers = require("helpers")
local file_tree = require("file_tree")

local M = {
	PREVIEW_ON = false,
	PREVIEW_WIN = nil
}

function M.create_preview_window(buf)
	local width = math.floor(vim.o.columns * 0.8)
	local height = math.floor(vim.o.lines * 0.8)
	local opts = {
		relative = "editor",
		row = math.floor((vim.o.lines - vim.o.cmdheight - height)/2),
		col = math.floor((vim.o.columns - width)/2),
		width = width,
		height = height,
		style = "minimal",
		border = {
			{ "╭", "FloatBorder" },
			{ "─", "FloatBorder" },
			{ "╮", "FloatBorder" },
			{ "│", "FloatBorder" },
			{ "╯", "FloatBorder" },
			{ "─", "FloatBorder" },
			{ "╰", "FloatBorder" },
			{ "│", "FloatBorder" },
		},
		title = "File Preview",
		title_pos = "center",
		focusable = false,
	}
	local win = vim.api.nvim_open_win(buf, false, opts)
	vim.wo[win].winblend = 0
	vim.wo[win].winhighlight = "Normal:Normal,FloatBorder:FloatBorder"
	return win
end
function M.preview()
	if M.PREVIEW_WIN and vim.api.nvim_win_is_valid(M.PREVIEW_WIN) then
		vim.api.nvim_win_close(M.PREVIEW_WIN, true)
		M.PREVIEW_WIN = nil
	end
	local cwin = vim.api.nvim_get_current_win()
	local cbuf = vim.api.nvim_get_current_buf()
	local filetype = vim.bo[cbuf].filetype
	if vim.api.nvim_win_is_valid(cwin) then
		local filename = file_tree.get_fullpath_under_cursor()
		if helpers.is_dir(filename) then
			return
		end
		if filename ~= nil and vim.fn.filereadable(filename) and (filetype == "netrw" or filetype == "filetree") then
			local buf = vim.api.nvim_create_buf(false, true)
			local file_type = vim.filetype.match({ filename = filename })
			local content = vim.fn.readfile(filename)
			local success, _ = pcall(vim.api.nvim_buf_set_lines, buf, 0, -1, false, content)
			if not success then return end
			vim.bo[buf].filetype = file_type
			M.PREVIEW_WIN = M.create_preview_window(buf)
		end
	end
end
function M.setup()
	local file_preview_augroup = vim.api.nvim_create_augroup("FilePreview", { clear = true })
	vim.api.nvim_create_autocmd("CursorMoved", {
		group = file_preview_augroup,
		pattern = "*",
		callback = function()
			if M.PREVIEW_ON then
				M.preview()
			end
		end
	})
	vim.api.nvim_create_autocmd("BufEnter", {
		group = file_preview_augroup,
		pattern = "*",
		callback = function ()
			local file_type = vim.bo.filetype
			if file_type ~= "filetree" and file_type ~= "netrw" then
				if M.PREVIEW_ON then
					vim.api.nvim_win_close(M.PREVIEW_WIN, true)
					M.PREVIEW_WIN = nil
					M.PREVIEW_ON = false
				end
			end
		end
	})
end

return M
