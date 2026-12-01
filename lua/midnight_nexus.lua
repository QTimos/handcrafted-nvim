local helpers = require("helpers")

local M = {
	highlight = vim.api.nvim_set_hl,
	colors = {
		bg = "#0F111A",
		bg_alt = "#171B26",
		bg_dark = "#0A0C14",
		fg = "#C0CAF5",
		fg_dark = "#A9B1D6",
		grey = "#3B4261",
		red = "#F7768E",
		green = "#9ECE6A",
		yellow = "#E0AF68",
		blue = "#7AA2F7",
		magenta = "#BB9AF7",
		cyan = "#7DCFFF",
		orange = "#FFB86C",
		pink = "#F5C2E7",
		selection = "#2A3A5A",
	}
}
function M.color_scheme()
	vim.cmd("highlight clear")
	if vim.fn.exists("syntax_on") then
		vim.cmd("syntax reset")
	end
	vim.o.termguicolors = true
	vim.g.colors_name = "midnightnexus"

	-- Base
	M.highlight(0, "Normal",       { fg = M.colors.fg, bg = M.colors.bg })
	M.highlight(0, "NormalFloat",  { fg = M.colors.fg, bg = M.colors.bg_alt })
	M.highlight(0, "FloatBorder",  { fg = M.colors.blue, bg = M.colors.bg_alt })
	M.highlight(0, "Comment",      { fg = M.colors.grey, italic = true })

	-- Legacy Syntax
	M.highlight(0, "Constant", { fg = M.colors.cyan })
	M.highlight(0, "String", { fg = M.colors.green })
	M.highlight(0, "Character", { fg = M.colors.green })
	M.highlight(0, "Number", { fg = M.colors.yellow })
	M.highlight(0, "Boolean", { fg = M.colors.red })
	M.highlight(0, "Float", { fg = M.colors.yellow })
	M.highlight(0, "Identifier", { fg = M.colors.fg })
	M.highlight(0, "Function", { fg = M.colors.blue })
	M.highlight(0, "Statement", { fg = M.colors.magenta, bold = true })
	M.highlight(0, "Conditional", { fg = M.colors.magenta, bold = true })
	M.highlight(0, "Repeat", { fg = M.colors.magenta, bold = true })
	M.highlight(0, "Label", { fg = M.colors.yellow })
	M.highlight(0, "Operator", { fg = M.colors.magenta })
	M.highlight(0, "Keyword", { fg = M.colors.magenta, bold = true })
	M.highlight(0, "Exception", { fg = M.colors.red, bold = true })
	M.highlight(0, "PreProc", { fg = M.colors.orange })
	M.highlight(0, "Include", { fg = M.colors.magenta })
	M.highlight(0, "Define", { fg = M.colors.magenta })
	M.highlight(0, "Macro", { fg = M.colors.orange })
	M.highlight(0, "PreCondit", { fg = M.colors.orange })
	M.highlight(0, "Type", { fg = M.colors.yellow, bold = true })
	M.highlight(0, "StorageClass", { fg = M.colors.magenta })
	M.highlight(0, "Structure", { fg = M.colors.magenta })
	M.highlight(0, "Typedef", { fg = M.colors.magenta })
	M.highlight(0, "Special", { fg = M.colors.orange })
	M.highlight(0, "SpecialChar", { fg = M.colors.red })
	M.highlight(0, "Tag", { fg = M.colors.red })
	M.highlight(0, "Delimiter", { fg = M.colors.fg })
	M.highlight(0, "SpecialComment", { fg = M.colors.grey })
	M.highlight(0, "Debug", { fg = M.colors.red })

	-- UI
	M.highlight(0, "CursorLine",   { underline = true, bg = M.colors.bg_alt })
	M.highlight(0, "CursorColumn", { bg = M.colors.bg_alt })
	M.highlight(0, "ColorColumn",  { bg = M.colors.bg_alt })
	M.highlight(0, "CursorLineNr", { fg = M.colors.yellow, bg = M.colors.bg, bold = true, })
	M.highlight(0, "LineNr", { fg = M.colors.grey, bg = M.colors.bg, })
	M.highlight(0, "SignColumn", { fg = M.colors.grey, bg = M.colors.bg, })
	M.highlight(0, "StatusLine", { fg = M.colors.fg, bg = M.colors.bg_alt, })
	M.highlight(0, "StatusLineNC", { fg = M.colors.grey, bg = M.colors.bg, })
	M.highlight(0, "WinSeparator", { fg = M.colors.grey, bg = M.colors.bg, })
	M.highlight(0, "VertSplit", { fg = M.colors.grey, bg = M.colors.bg, })
	M.highlight(0, "Title", { fg = M.colors.blue, bold = true, })
	M.highlight(0, "Directory", { fg = M.colors.blue, })

	-- Popup Menu
	M.highlight(0, "Pmenu", { fg = M.colors.fg, bg = M.colors.bg_alt, })
	M.highlight(0, "PmenuSel", { fg = M.colors.bg, bg = M.colors.blue, bold = true, })
	M.highlight(0, "PmenuSbar", { bg = M.colors.grey, })
	M.highlight(0, "PmenuThumb", { bg = M.colors.fg, })

	-- Search
	M.highlight(0, "Search", { fg = M.colors.bg, bg = M.colors.yellow, })
	M.highlight(0, "IncSearch", { fg = M.colors.bg, bg = M.colors.orange, bold = true, })
	M.highlight(0, "CurSearch", { fg = M.colors.bg, bg = M.colors.orange, bold = true, })

	-- Visual
	M.highlight(0, "Visual", { bg = M.colors.selection, })
	M.highlight(0, "VisualNOS", { bg = M.colors.bg_alt, })
	M.highlight(0, "MatchParen", { fg = M.colors.bg, bg = M.colors.cyan, bold = true, })

	-- Messages
	M.highlight(0, "Error", { fg = M.colors.red, bold = true, })
	M.highlight(0, "ErrorMsg", { fg = M.colors.red, bold = true, })
	M.highlight(0, "WarningMsg", { fg = M.colors.yellow, })
	M.highlight(0, "MoreMsg", { fg = M.colors.green, })
	M.highlight(0, "Question", { fg = M.colors.magenta, })
	M.highlight(0, "ModeMsg", { fg = M.colors.magenta, })
	M.highlight(0, "Todo", { fg = M.colors.yellow, bold = true, })

	-- Folding
	M.highlight(0, "Folded", { fg = M.colors.grey, bg = M.colors.bg_alt, })
	M.highlight(0, "FoldColumn", { fg = M.colors.grey, bg = M.colors.bg, })

	-- Diff
	M.highlight(0, "DiffAdd", { fg = M.colors.green, bg = M.colors.bg_dark, })
	M.highlight(0, "DiffDelete", { fg = M.colors.red, bg = M.colors.bg_dark, })
	M.highlight(0, "DiffChange", { fg = M.colors.yellow, bg = M.colors.bg_dark, })
	M.highlight(0, "DiffText", { fg = M.colors.blue, bg = M.colors.bg_dark, })

	-- Diagnostics
	M.highlight(0, "DiagnosticError", { fg = M.colors.red, })
	M.highlight(0, "DiagnosticWarn", { fg = M.colors.yellow, })
	M.highlight(0, "DiagnosticInfo", { fg = M.colors.blue, })
	M.highlight(0, "DiagnosticHint", { fg = M.colors.cyan, })
	M.highlight(0, "DiagnosticOk", { fg = M.colors.green, })
	M.highlight(0, "DiagnosticUnderlineError", { undercurl = true, sp = M.colors.red, })
	M.highlight(0, "DiagnosticUnderlineWarn", { undercurl = true, sp = M.colors.yellow, })
	M.highlight(0, "DiagnosticUnderlineInfo", { undercurl = true, sp = M.colors.blue, })
	M.highlight(0, "DiagnosticUnderlineHint", { undercurl = true, sp = M.colors.cyan, })

	-- Tree-sitter
	-- Comments
	M.highlight(0, "@comment", { fg = M.colors.grey, italic = true })
	-- Variables
	M.highlight(0, "@variable", { fg = M.colors.fg })
	M.highlight(0, "@variable.builtin", { fg = M.colors.red })
	M.highlight(0, "@variable.member", { fg = M.colors.cyan })
	-- Parameters
	M.highlight(0, "@parameter", { fg = M.colors.pink })
	M.highlight(0, "@parameter.reference", { fg = M.colors.pink })
	-- Properties / Fields
	M.highlight(0, "@property", { fg = M.colors.cyan })
	M.highlight(0, "@field", { fg = M.colors.cyan })
	-- Constants
	M.highlight(0, "@constant", { fg = M.colors.cyan })
	M.highlight(0, "@constant.builtin", { fg = M.colors.red })
	M.highlight(0, "@constant.macro", { fg = M.colors.magenta })
	-- Strings
	M.highlight(0, "@string", { fg = M.colors.green })
	M.highlight(0, "@string.documentation", { fg = M.colors.green })
	M.highlight(0, "@string.escape", { fg = M.colors.red })
	M.highlight(0, "@string.regex", { fg = M.colors.orange })
	M.highlight(0, "@string.special", { fg = M.colors.yellow })
	M.highlight(0, "@string.special.symbol", { fg = M.colors.yellow })
	-- Numbers
	M.highlight(0, "@number", { fg = M.colors.yellow })
	M.highlight(0, "@float", { fg = M.colors.yellow })
	M.highlight(0, "@boolean", { fg = M.colors.red })
	-- Types
	M.highlight(0, "@type", { fg = M.colors.yellow, bold = true })
	M.highlight(0, "@type.builtin", { fg = M.colors.yellow, bold = true })
	M.highlight(0, "@type.definition", { fg = M.colors.yellow, bold = true })
	M.highlight(0, "@constructor", { fg = M.colors.yellow })
	-- Functions
	M.highlight(0, "@function", { fg = M.colors.blue })
	M.highlight(0, "@function.method", { fg = M.colors.blue })
	M.highlight(0, "@function.call", { fg = M.colors.pink })
	M.highlight(0, "@function.method.call", { fg = M.colors.green })
	M.highlight(0, "@function.builtin", { fg = M.colors.yellow })
	M.highlight(0, "@function.macro", { fg = M.colors.orange })
	-- Keywords
	M.highlight(0, "@keyword", { fg = M.colors.magenta, bold = true })
	M.highlight(0, "@keyword.function", { fg = M.colors.magenta, bold = true })
	M.highlight(0, "@keyword.return", { fg = M.colors.magenta, bold = true })
	M.highlight(0, "@keyword.import", { fg = M.colors.magenta })
	M.highlight(0, "@keyword.operator", { fg = M.colors.magenta })
	M.highlight(0, "@keyword.repeat", { fg = M.colors.magenta })
	M.highlight(0, "@keyword.conditional", { fg = M.colors.magenta })
	M.highlight(0, "@keyword.exception", { fg = M.colors.red, bold = true })
	-- Operators
	M.highlight(0, "@operator", { fg = M.colors.magenta })
	-- Punctuation
	M.highlight(0, "@punctuation", { fg = M.colors.fg })
	M.highlight(0, "@punctuation.bracket", { fg = M.colors.fg })
	M.highlight(0, "@punctuation.delimiter", { fg = M.colors.fg })
	M.highlight(0, "@punctuation.special", { fg = M.colors.yellow })
	-- Modules
	M.highlight(0, "@module", { fg = M.colors.blue })
	M.highlight(0, "@module.builtin", { fg = M.colors.yellow })
	M.highlight(0, "@namespace", { fg = M.colors.blue })
	-- Attributes
	M.highlight(0, "@attribute", { fg = M.colors.magenta })
	-- Labels
	M.highlight(0, "@label", { fg = M.colors.orange })
	-- Tags
	M.highlight(0, "@tag", { fg = M.colors.red })
	M.highlight(0, "@tag.attribute", { fg = M.colors.yellow })
	M.highlight(0, "@tag.delimiter", { fg = M.colors.grey })

	-- LSP Semantic Tokens
	M.highlight(0, "@lsp.type.class", { link = "@type" })
	M.highlight(0, "@lsp.type.enum", { link = "@type" })
	M.highlight(0, "@lsp.type.interface", { link = "@type" })
	M.highlight(0, "@lsp.type.struct", { link = "@type" })
	M.highlight(0, "@lsp.type.type", { link = "@type" })
	M.highlight(0, "@lsp.type.typeParameter", { fg = M.colors.orange })
	M.highlight(0, "@lsp.type.function", { link = "@function" })
	M.highlight(0, "@lsp.type.method", { link = "@function.method" })
	M.highlight(0, "@lsp.type.parameter", { link = "@parameter" })
	M.highlight(0, "@lsp.type.property", { link = "@property" })
	M.highlight(0, "@lsp.type.variable", { link = "@variable" })
	M.highlight(0, "@lsp.type.namespace", { link = "@namespace" })
	M.highlight(0, "@lsp.type.keyword", { link = "@keyword" })
	M.highlight(0, "@lsp.type.enumMember", { fg = M.colors.cyan })

	-- Markdown
	M.highlight(0, "markdownH1", { fg = M.colors.red, bold = true })
	M.highlight(0, "markdownH2", { fg = M.colors.magenta, bold = true })
	M.highlight(0, "markdownH3", { fg = M.colors.pink, bold = true })
	M.highlight(0, "markdownH4", { fg = M.colors.green, bold = true })
	M.highlight(0, "markdownH5", { fg = M.colors.cyan, bold = true })
	M.highlight(0, "markdownH6", { fg = M.colors.orange, bold = true })
	M.highlight(0, "markdownHeadingDelimiter", { fg = M.colors.grey })
	M.highlight(0, "markdownBold", { fg = M.colors.orange, bold = true })
	M.highlight(0, "markdownItalic", { fg = M.colors.yellow, italic = true })
	M.highlight(0, "markdownCode", { fg = M.colors.green })
	M.highlight(0, "markdownCodeBlock", { fg = M.colors.green })
	M.highlight(0, "markdownLinkText", { fg = M.colors.blue, underline = true })
	M.highlight(0, "markdownUrl", { fg = M.colors.blue, underline = true })
	M.highlight(0, "markdownListMarker", { fg = M.colors.magenta })
	M.highlight(0, "markdownBlockquote", { fg = M.colors.grey, italic = true })

	-- Vim
	M.highlight(0, "vimCommand", { fg = M.colors.magenta, bold = true })
	M.highlight(0, "vimVar", { fg = M.colors.cyan })
	M.highlight(0, "vimFunctionScope", { fg = M.colors.cyan, bold = true })
	M.highlight(0, "vimVarScope", { fg = M.colors.cyan, bold = true })
	M.highlight(0, "vimDefName", { fg = M.colors.blue })
	M.highlight(0, "vim9UserFunc", { fg = M.colors.blue })
	M.highlight(0, "vimFuncName", { fg = M.colors.pink })
	M.highlight(0, "vimFunction", { fg = M.colors.pink })
	M.highlight(0, "vimFuncParam", { fg = M.colors.pink })
	M.highlight(0, "vimComment", { fg = M.colors.grey, italic = true })
	M.highlight(0, "vimLet", { fg = M.colors.yellow })
	M.highlight(0, "vimFBVar", { fg = M.colors.yellow })
	M.highlight(0, "vimHiGroup", { fg = M.colors.yellow })
	M.highlight(0, "vimHiGuiFgBg", { fg = M.colors.blue })
	M.highlight(0, "vimHiGui", { fg = M.colors.blue })
	M.highlight(0, "vimHiKeyList", { fg = M.colors.magenta })
	M.highlight(0, "vimHiGuiRgb", { fg = M.colors.green })
	M.highlight(0, "vimHiAttrib", { fg = M.colors.green })
	M.highlight(0, "vimOptionVarName", { fg = M.colors.green })
	M.highlight(0, "vimOptionVar", { fg = M.colors.green, bold = true })
	M.highlight(0, "vimHiCTerm", { fg = M.colors.blue })
	M.highlight(0, "CursorIM", { fg = M.colors.bg, bg = M.colors.pink })
	M.highlight(0, "ToolbarLine", { bg = M.colors.bg_alt })
	M.highlight(0, "ToolbarButton", { fg = M.colors.fg, bg = M.colors.grey, bold = true })
	M.highlight(0, "StatusLineTerm", { fg = M.colors.fg, bg = M.colors.bg_alt })
	M.highlight(0, "StatusLineTermNC", { fg = M.colors.grey, bg = M.colors.bg })
	M.highlight(0, "SpellBad", { undercurl = true, sp = M.colors.red })
	M.highlight(0, "SpellCap", { undercurl = true, sp = M.colors.yellow })
	M.highlight(0, "SpellRare", { undercurl = true, sp = M.colors.cyan })
	M.highlight(0, "SpellLocal", { undercurl = true, sp = M.colors.green })

	-- Misc
	M.highlight(0, "WinBar", { fg = M.colors.fg, bg = M.colors.bg })
	M.highlight(0, "WinBarNC", { fg = M.colors.grey, bg = M.colors.bg })
	M.highlight(0, "EndOfBuffer", { fg = M.colors.bg })
	M.highlight(0, "Conceal", { fg = M.colors.grey })
	M.highlight(0, "Whitespace", { fg = M.colors.grey })
	M.highlight(0, "NonText", { fg = M.colors.grey })
	M.highlight(0, "SpecialKey", { fg = M.colors.grey })
	M.highlight(0, "QuickFixLine", { bg = M.colors.bg_alt })
	M.highlight(0, "WildMenu", { fg = M.colors.bg, bg = M.colors.blue })
	M.highlight(0, "Cursor", { fg = M.colors.bg, bg = M.colors.fg })
	M.highlight(0, "lCursor", { fg = M.colors.bg, bg = M.colors.fg })
	M.highlight(0, "TermCursor", { fg = M.colors.bg, bg = M.colors.green })

	-- Netrw
	M.highlight(0, "NetrwSize", { fg = M.colors.yellow })
	M.highlight(0, "NetrwConnector", { fg = M.colors.blue, link = "Comment", default = true })
	M.highlight(0, "netrwDir", { fg = M.colors.cyan, bold = true })
	M.highlight(0, "netrwExe", { fg = M.colors.red })
	M.highlight(0, "netrwSymLink", { fg = M.colors.magenta, italic = true })
	M.highlight(0, "netrwClassify", { fg = M.colors.grey })

	local function set_terminal_colors()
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
		-- Terminal
		vim.g.terminal_color_0 = colors.bg
		vim.g.terminal_color_1 = colors.red
		vim.g.terminal_color_2 = colors.green
		vim.g.terminal_color_3 = colors.yellow
		vim.g.terminal_color_4 = colors.blue
		vim.g.terminal_color_5 = colors.magenta
		vim.g.terminal_color_6 = colors.cyan
		vim.g.terminal_color_7 = colors.fg
		vim.g.terminal_color_8 = colors.grey
		vim.g.terminal_color_9 = colors.red
		vim.g.terminal_color_10 = colors.green
		vim.g.terminal_color_11 = colors.yellow
		vim.g.terminal_color_12 = colors.blue
		vim.g.terminal_color_13 = colors.magenta
		vim.g.terminal_color_14 = colors.cyan
		vim.g.terminal_color_15 = colors.fg
	end

	local terminal_highlights_augroup = vim.api.nvim_create_augroup("TemHighlights", { clear = true })
	vim.api.nvim_create_autocmd("ColorScheme", {
		group = terminal_highlights_augroup,
		callback =function ()
			set_terminal_colors()
		end
	})
	vim.api.nvim_create_autocmd("BufEnter", {
		group = terminal_highlights_augroup,
		pattern = "*",
		callback =function ()
			local filetype = vim.bo[0].filetype
			if filetype == "term" then
				set_terminal_colors()
			end
		end
	})
	set_terminal_colors()

	vim.api.nvim_exec_autocmds("ColorScheme", {
		modeline = false
	})
end
function M.setup()
	vim.api.nvim_create_user_command("MidnightNexus", function()
		M.color_scheme()
	end, {})
	M.color_scheme()
end

return M
