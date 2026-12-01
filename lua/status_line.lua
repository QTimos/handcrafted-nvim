local helpers = require("helpers")

local M = {
	highlight = vim.api.nvim_set_hl
}

function M.status_line_render(flag)
	local sort_modes = {
		name = "\u{f15d} ",
		time = "\u{f017} ",
		size = "\u{f0a0} ",
		exten = "\u{f1c9} ",
		default = "\u{f0dc} ",
	}
	local ft = vim.bo[0].filetype
	if flag == 2 then
		local name = vim.fn.expand("%:t")
		local focused = vim.g.statusline_winid == vim.api.nvim_get_current_win()
		if not focused then
			return "  "..name
	end
		local n = "Unknown"
		if ft == "netrw" then
			n = "Netrw"
		elseif ft == "filetree" then
			n = "FileTree"
		end
		local netrw_line = string.format("%%#%s# 󰙅 " .. n .. " %%*", "MyStlReplace")
		local prompt = string.format("%%#%s# Sorted by:%%*", "MyNetrwSort")
		local current_sort = vim.g.file_tree_sort_by or vim.g.netrw_sort_by
		local sort = string.format("%%#%s# "..current_sort.." %s %%*", "MyStlVisual", sort_modes[current_sort])
		return table.concat({
			netrw_line,
			"%=",
			prompt,
			sort,
		})
	end
	local mode_names = {
	  n = "NORMAL", i = "INSERT", v = "VISUAL", V = "V-LINE", ic = "I-COMPLETION",
	  ["\22"] = "V-BLOCK", c = "COMMAND", R = "REPLACE", t = "TERMINAL" , nt = "N-TERMINAL" }
	local mode_hl = {
	  n = "MyStlNormal", i = "MyStlInsert", v = "MyStlVisual", V = "MyStlVisual", ic = "MyStlICompletion",
	  ["\22"] = "MyStlVisual", c = "MyStlCommand", R = "MyStlReplace", t = "MyStlTerminal", nt = "MyStlTerminal" }
	local file_types = { lua = "", vim = "", python = "",
		py = "", c = "", h = "", cpp = "",
		hpp = "", cc = "", cxx = "", java = "",
		javascript = "", js = "", typescript = "", ts = "",
		jsx = "", tsx = "", html = "", css = "",
		scss = "", json = "", yaml = "", yml = "",
		toml = "", xml = "󰗀", sh = "", bash = "",
		zsh = "", fish = "󰈺", make = "", makefile = "",
		cmake = "", go = "", rust = "", rs = "",
		php = "", ruby = "", perl = "", swift = "",
		kotlin = "", dart = "", r = "󰟔", julia = "",
		sql = "", dockerfile = "󰡨", docker = "󰡨", gitconfig  = "󰊢",
		gitignore = "󰊢", gitattributes = "󰊢", markdown = "", md = "",
		tex = "󰙩", txt = "󰈙", conf = "", config = "",
		ini = "", log = "󰌱", csv = "󰈛", tsv = "󰈛",
		pdf = "", zip = "󰗄", tar = "󰗄", gz = "󰗄",
		xz = "󰗄", mp3 = "󰎆", wav = "󰎆", flac = "󰎆",
		mp4 = "󰈫", mkv = "󰈫", avi = "󰈫", png = "󰸭",
		jpg = "󰸭", jpeg = "󰸭", gif = "󰵸", svg = "󰜡",
		lock = "󰌾", default = "󰈚" }
	local mode_icons = { n  = "", i  = "", v  = "󰈈", V  = "󰈈", ["\22"] = "󰈈",
	  c  = "", r  = "󰑕", R  = "󰑕", nt = "", t  = "", ic = "" }
	local m = vim.api.nvim_get_mode().mode
	local mode_comp = string.format("%%#%s#  %s %%*", mode_hl[m] or "MyStlNormal", mode_names[m] or m)..string.format("%%#%s#%s  %%*", mode_hl[m] or "MyStlNormal", mode_icons[m])
	local name = vim.fn.expand("%:t")
	if name == "" then name = "[No Name]" end
	local file_comp = vim.bo.modified and (name.." [+]") or name
	local file_type = string.format("%%#%s#  %s %s  %%*", "MyStlFileType", file_types[vim.bo.filetype] or file_types.default, vim.bo.filetype)
	local file_lines = string.format("%%#%s#  %s %%*", "MyStlFileLines", vim.fn.line(".")..":"..vim.fn.col(".").." ")
	local focused = vim.g.statusline_winid == vim.api.nvim_get_current_win()
	if not focused then
		return "  "..file_comp
	end
	return table.concat({
		mode_comp, " ", file_comp,
		"%=",
		file_type,
		file_lines
	})
end
function M.setup()
	local function setup_colors()
		local colors = {
			bg = helpers.get_hl({ "Normal" }, "bg", "#0F111A"),
			bg_alt = helpers.get_hl({ "CursorLine" }, "bg", "#171B26"),
			bg_dark = helpers.get_hl({ "NormalFloat" }, "bg", "#0A0C14"),
			fg = helpers.get_hl({ "Normal" }, "fg", "#C0CAF5"),
			fg_dark = helpers.get_hl({ "Comment" }, "fg", "#A9B1D6"),
			grey = helpers.get_hl({ "LineNr" }, "fg", "#3B4261"),
			red = helpers.get_hl({ "Error" }, "fg", "#F7768E"),
			green = helpers.get_hl({ "String" }, "fg", "#9ECE6A"),
			yellow = helpers.get_hl({ "DiagnosticWarn", "WarningMsg" }, "fg", "#E0AF68"),
			blue = helpers.get_hl({ "Function", "Directory" }, "fg", "#7AA2F7"),
			magenta = helpers.get_hl({ "Keyword", "Statement" }, "fg", "#BB9AF7"),
			cyan = helpers.get_hl({ "@string.special", "DiagnosticInfo", "Special" }, "fg", "#7DCFFF"),
			orange = helpers.get_hl({ "Number", "@constant", "Constant" }, "fg", "#FFB86C"),
			pink = helpers.get_hl({ "@parameter", "@field", "Identifier" }, "fg", "#F5C2E7"),
			selection = helpers.get_hl({ "Visual" }, "bg", "#2A3A5A"),
		}
		M.highlight(0, "MyStlNormal", { bg = colors.cyan, fg = colors.bg, bold = true })
		M.highlight(0, "MyStlInsert", { bg = colors.yellow, fg = colors.bg, italic = true, bold = true })
		M.highlight(0, "MyStlVisual", { bg = colors.pink, fg = colors.bg, italic = true })
		M.highlight(0, "MyStlCommand", { bg = colors.red, fg = colors.bg, bold = true })
		M.highlight(0, "MyStlReplace", { bg = colors.magenta, fg = colors.bg, bold = true })
		M.highlight(0, "MyStlICompletion", { bg = colors.green, fg = colors.bg, bold = true })
		M.highlight(0, "MyStlTerminal", { bg = colors.fg_dark, fg = colors.bg, bold = true, italic = true })
		M.highlight(0, "MyStlFileType", { bg = colors.pink, fg = colors.bg, bold = true, italic = true })
		M.highlight(0, "MyStlFileLines", { bg = colors.bg_alt, fg = colors.red, bold = true, italic = true })
		M.highlight(0, "MyNetrwSort", { bg = colors.pink, fg = colors.bg, bold = true })
		vim.o.laststatus = 2
		vim.g.c_syntax_for_h = 1
	end
	local status_line_augroup = vim.api.nvim_create_augroup("StatusLine", { clear = true })
	vim.api.nvim_create_autocmd({"BufEnter", "ColorScheme"}, {
		group = status_line_augroup,
		pattern = "*",
		callback = function()
			local file_type = vim.bo[0].filetype
			_G.StatusLineRender = M.status_line_render
			if file_type == "filetree" or file_type == "netrw" then
				vim.o.statusline = "%!v:lua.StatusLineRender(2)"
			else
				vim.o.statusline = "%!v:lua.StatusLineRender(1)"
			end
			setup_colors()
		end
	})
end

return M
