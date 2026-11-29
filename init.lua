local Helpers = require("helpers")
_G.Helpers = Helpers

-- Getting the os and architecture
local os_name, arch_name, os_info = Helpers.get_os()
local is_win = (os_name == "Windows")
local is_mac = (os_name == "Mac")
local is_linux = (os_name == "Linux")
local is_bsd = (os_name == "BSD")
local SYS = {
	os = os_name,
	arch = arch_name,
	host_arch = os_info.host_arch,
	ptr_bits = os_info.ptr_bits,
	endian = os_info.endian,
	is_win = is_win,
	is_mac = is_mac,
	is_linux = is_linux,
	is_bsd = is_bsd,
	is_wsl = os_info.is_wsl,
	is_unix = (is_linux or is_mac or is_bsd),
	exe_ext = is_win and ".exe" or "",
	lib_ext = is_win and ".dll" or (is_mac and ".dylib" or ".so"),
	path_sep = is_win and ";" or ":",
	dir_sep = is_win and "\\" or "/",
}
_G.SYS = SYS

-- Bin directory for all external tools
local BinDir = Helpers.norm_path(vim.fn.stdpath("config") .. "/bin")
Helpers.mkdir_p(BinDir)
_G.BinDir = BinDir

local vim_globals_and_options = require("vim_globals_and_options")
vim_globals_and_options.setup()

local file_skeletons = require("file_skeletons")
vim.keymap.set("n", "<Leader> <Esc>", function() --KEYMAP: Insert file type spesific skeleton
		file_skeletons.insert_for_current_buf()
end, Helpers.get_keymap_set_opts("Insert filetype skeleton"))

local ft_header = require("ft_header")
vim.keymap.set("n", "<Leader><Esc>", function() --KEYMAP: Insert 42 Header
	ft_header.insert_or_update()
end, Helpers.get_keymap_set_opts("Insert 42 header"))

local file_tree = require("file_tree")
file_tree.setup()
vim.keymap.set("n", "<Leader>ft", function() --KEYMAP: Open file tree
	file_tree.open_file_tree()
end, Helpers.get_keymap_set_opts("Open file tree"))

local terminal = require("terminal")
terminal.setup()
vim.keymap.set("n", "<Leader>man", function() --KEYMAP: Open terminal with manpage for word under cursor
	local cword = vim.fn.expand('<cword>')
	if cword == "" then return end
	vim.fn.jobstart("man -w "..cword, {
		on_exit = function(_, exit_code)
			if exit_code == 0 then
				vim.schedule(function()
					terminal.toggle("man " .. cword)
				end)
			else
				vim.schedule(function()
					vim.api.nvim_echo({{ "No manual entry for " .. cword, "ErrorMsg" }}, true, {}) ---@diagnostic disable-line: redundant-parameter
				end)
			end
		end
	})
end, Helpers.get_keymap_set_opts("Open terminal with manpage for word under cursor", { noremap = true }))
vim.keymap.set("n", "<Leader>help", function() --KEYMAP: Open terminal with pydocs for word under cursor
	local cword = vim.fn.expand('<cword>')
	if cword == "" then return end
	local check_cmd = string.format("python3 -c \"import pydoc; pydoc.render_doc('%s')\"", cword)
	vim.fn.jobstart(check_cmd, {
		on_exit = function(_, exit_code)
			if exit_code == 0 then
				vim.schedule(function()
					terminal.toggle("python3 -c \"help(" .. cword .. ")\"")
				end)
			else
				vim.schedule(function()
					vim.api.nvim_echo({{ "No Python help found for " .. cword, "ErrorMsg" }}, true, {}) ---@diagnostic disable-line: redundant-parameter
				end)
			end
		end
	})
end, Helpers.get_keymap_set_opts("Open terminal with pydocs for word under cursor", { noremap = true }))

local syntax_highlighting = require("syntax_highlighting")
syntax_highlighting.setup()

local auto_pairs = require("auto_pairs")
auto_pairs.setup()

local lsp = require("lsp")
lsp.setup()
vim.keymap.set("i", "<C-n>", function()
	if vim.fn.pumvisible() == 1 then
		return "<C-n>"
	end
	vim.lsp.completion.get()
	return ""
end, Helpers.get_keymap_set_opts("Next completion", { expr = true }))
vim.keymap.set("i", "<Tab>", function()
	return vim.fn.pumvisible() == 1 and "<C-n>" or "<Tab>"
end, Helpers.get_keymap_set_opts("Next completion", { expr = true }))
vim.keymap.set("i", "<S-Tab>", function()
	return vim.fn.pumvisible() == 1 and "<C-p>" or "<S-Tab>"
end, Helpers.get_keymap_set_opts("Previous completion", { expr = true }))
vim.keymap.set("i", "<CR>", function()
	return vim.fn.pumvisible() == 1 and "<C-y>" or "<CR>"
end, Helpers.get_keymap_set_opts("Aplly completion", { expr = true }))

local file_preview = require("file_preview")
file_preview.setup()
vim.keymap.set("n", "<Leader>pr", function()
	file_preview.PREVIEW_ON = not file_preview.PREVIEW_ON
	if file_preview.PREVIEW_ON then
		file_preview.preview()
	end
	if not file_preview.PREVIEW_ON and file_preview.PREVIEW_WIN and vim.api.nvim_win_is_valid(file_preview.PREVIEW_WIN) then
		vim.api.nvim_win_close(file_preview.PREVIEW_WIN, true)
		file_preview.PREVIEW_WIN = nil
	end
end, Helpers.get_keymap_set_opts("Toggle file preview of file under cursor"))

local md_image_loading = require("md_image_loading")
md_image_loading.setup()

local ctags = require("ctags")
ctags.setup()

local cursor_animate = require("cursor_animate") ---@diagnostic disable-line: unused-local
-- cursor_animate.setup() -- Enabling cursor animation

-- Search highlight
vim.opt.hlsearch = false
local function toggle_hlsearch()
	vim.opt.hlsearch = not vim.opt.hlsearch:get()  ---@diagnostic disable-line: undefined-field
end
vim.keymap.set("n", "<Leader>h", toggle_hlsearch, Helpers.get_keymap_set_opts("Toggle search highlight"))
-- @#


-- Keymaps
vim.keymap.set("n", "<C-l>", "<C-w>l", Helpers.get_keymap_set_opts("Move to right window"))
vim.keymap.set("n", "<C-h>", "<C-w>h", Helpers.get_keymap_set_opts("Move to left window"))
vim.keymap.set("n", "<C-k>", "<C-w>k", Helpers.get_keymap_set_opts("Move to upper window"))
vim.keymap.set("n", "<C-j>", "<C-w>j", Helpers.get_keymap_set_opts("Move to lower window"))
vim.keymap.set("n", "<Leader>n", ":next<CR>", Helpers.get_keymap_set_opts("Next file in arglist"))
vim.keymap.set("n", "<Leader>p", ":prev<CR>", Helpers.get_keymap_set_opts("Previous file in arglist"))
vim.keymap.set("n", "<Leader>bf", ":let g:netrw_banner = 1<CR>:Ex<CR>", Helpers.get_keymap_set_opts("Open netrw file explorer with banner"))
vim.keymap.set("n", "<Leader>sc", ":so ~/.config/nvim/init.lua <CR>", Helpers.get_keymap_set_opts("Source init.lua"))
vim.keymap.set("n", "<Leader>o", ":only<CR>", Helpers.get_keymap_set_opts("Close other windows"))

vim.keymap.set("n", "<Leader>q", "<C-\\><C-n>:q!<CR>", Helpers.get_keymap_set_opts("Force quit current window"))
vim.keymap.set({ "n", "v" }, "<Leader>y", '"+y', Helpers.get_keymap_set_opts("Yank to system clipboard"))
vim.keymap.set("n", "<CR>", "za", Helpers.get_keymap_set_opts("Toggle fold under cursor"))
vim.keymap.set({ "n", "v" }, "<Leader>qa", ":qa!<CR>", Helpers.get_keymap_set_opts("Force quit all windows"))
vim.keymap.set("t", "<Leader>qa", "<C-\\><C-n>:qa!<CR>", Helpers.get_keymap_set_opts("Force quit all windows from terminal"))

vim.keymap.set("n", "<Leader>s", ":%s/\\<<C-r><C-w>\\>//gI<Left><Left><Left>", Helpers.get_keymap_set_opts("Substitute word under cursor in buffer"))
vim.keymap.set("x", "<leader>s", [["vy:%s/\V<C-r>=escape(@v, '/\')<CR>//g<Left><Left>]], Helpers.get_keymap_set_opts("Substitute visual selection in buffer"))
vim.keymap.set("n", "<Leader>S", ":s/\\<<C-r><C-w>\\>//gI<Left><Left><Left>", Helpers.get_keymap_set_opts("Substitute word under cursor on line"))
vim.keymap.set("x", "<leader>S", [["vy:s/\V<C-r>=escape(@v, '/\')<CR>//<Left><Left>]], Helpers.get_keymap_set_opts("Substitute visual selection on line"))


local function visual_wrap(left, right)
	return function()
		local m = vim.api.nvim_get_mode().mode
		local map = {
			v = "c"..left..'<C-r>"'..right.."<Esc>",
			V = [[:s/\%V.*\%V/]]..left.."&"..right..[[/g<CR>]],
			["\22"] = "c"..left..'<C-r>"'..right.."<Esc>",
		}
		return map[m]
	end
end
vim.keymap.set("n", '<Leader>"', ':s/\\<<C-r><C-w>\\>/"<C-r><C-w>"/ <CR>', Helpers.get_keymap_set_opts('Wrap word under cursor in double quotes'))
vim.keymap.set("x", '<leader>"', visual_wrap('"', '"'), Helpers.get_keymap_set_opts('Wrap visual selection in double quotes', { expr = true }))
vim.keymap.set("n", "<Leader>'", ":s/\\<<C-r><C-w>\\>/'<C-r><C-w>'/ <CR>", Helpers.get_keymap_set_opts("Wrap word under cursor in single quotes"))
vim.keymap.set("x", "<leader>'", visual_wrap("'", "'"), Helpers.get_keymap_set_opts("Wrap visual selection in single quotes", { expr = true }))
vim.keymap.set("n", "<Leader>{", ":s/\\<<C-r><C-w>\\>/{<C-r><C-w>}/ <CR>", Helpers.get_keymap_set_opts("Wrap word under cursor in curly braces"))
vim.keymap.set("x", "<leader>{", visual_wrap("{", "}"), Helpers.get_keymap_set_opts("Wrap visual selection in curly braces", { expr = true }))
vim.keymap.set("n", "<Leader>}", ":s/\\<<C-r><C-w>\\>/{<C-r><C-w>}/ <CR>", Helpers.get_keymap_set_opts("Wrap word under cursor in curly braces"))
vim.keymap.set("x", "<leader>}", visual_wrap("{", "}"), Helpers.get_keymap_set_opts("Wrap visual selection in curly braces", { expr = true }))
vim.keymap.set("n", "<Leader>(", ":s/\\<<C-r><C-w>\\>/(<C-r><C-w>)/ <CR>", Helpers.get_keymap_set_opts("Wrap word under cursor in parentheses"))
vim.keymap.set("x", "<leader>(", visual_wrap("(", ")"), Helpers.get_keymap_set_opts("Wrap visual selection in parentheses", { expr = true }))
vim.keymap.set("n", "<Leader>)", ":s/\\<<C-r><C-w>\\>/(<C-r><C-w>)/ <CR>", Helpers.get_keymap_set_opts("Wrap word under cursor in parentheses"))
vim.keymap.set("x", "<leader>)", visual_wrap("(", ")"), Helpers.get_keymap_set_opts("Wrap visual selection in parentheses", { expr = true }))
vim.keymap.set("n", "<Leader>[", ":s/\\<<C-r><C-w>\\>/[<C-r><C-w>]/ <CR>", Helpers.get_keymap_set_opts("Wrap word under cursor in square brackets"))
vim.keymap.set("x", "<leader>[", visual_wrap("[", "]"), Helpers.get_keymap_set_opts("Wrap visual selection in square brackets", { expr = true }))
vim.keymap.set("n", "<Leader>]", ":s/\\<<C-r><C-w>\\>/[<C-r><C-w>]/ <CR>", Helpers.get_keymap_set_opts("Wrap word under cursor in square brackets"))
vim.keymap.set("x", "<leader>]", visual_wrap("[", "]"), Helpers.get_keymap_set_opts("Wrap visual selection in square brackets", { expr = true }))

local midnight_nexus = require("midnight_nexus")
midnight_nexus.color_scheme()

local status_line = require("status_line")
status_line.setup()
