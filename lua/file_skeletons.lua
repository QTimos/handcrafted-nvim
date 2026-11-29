local M = {
	ext_map = {
		c = "c",
		h = "h",
		cpp = "cpp",
		cc = "cpp",
		cxx = "cpp",
		hpp = "hpp",
		hh = "hpp",
		hxx = "hpp",
		py = "python",
		css = "css",
		html = "html",
		htm = "html",
		rs = "rust",
		go = "go",
		lua = "lua",
		vim = "vim",
	},
}

function M.make_header_guard(file_name, fallback_name)
	local base = (file_name ~= "" and vim.fs.basename(file_name)) or fallback_name
	return base:upper():gsub("[^A-Z0-9]", "_")
end
M.templates = {
	c = {
		cursor_pos = { 7, 1 },
		lines = {
			"#include <stdio.h>",
			"#include <stdlib.h>",
			"",
			"",
			"int main(int argc, char **argv)",
			"{",
			"\t",
			"\treturn (0);",
			"}",
		},
	},
	cpp = {
		cursor_pos = { 5, 1 },
		lines = {
			"#include <iostream>",
			"",
			"int main(int argc, char **argv)",
			"{",
			"\t",
			"\treturn 0;",
			"}",
		},
	},
	h = function(file_name)
		local guard = M.make_header_guard(file_name, "HEADER_H")
		return {
			cursor_pos = { 4, 0 },
			lines = {
				"#ifndef " .. guard,
				"# define " .. guard,
				"",
				"",
				"#endif",
			},
		}
	end,
	hpp = function(file_name)
		local guard = M.make_header_guard(file_name, "HEADER_HPP")
		return {
			cursor_pos = { 4, 0 },
			lines = {
				"#ifndef " .. guard,
				"#define " .. guard,
				"",
				"",
				"#endif // " .. guard,
			},
		}
	end,
	rust = {
		cursor_pos = { 2, 1 },
		lines = {
			"fn main() {",
			"\t",
			"}",
		},
	},
	go = {
		cursor_pos = { 6, 1 },
		lines = {
			"package main",
			"",
			'import "fmt"',
			"",
			"func main() {",
			"\t",
			'\t_ = fmt.Sprint("")',
			"}",
		},
	},
	lua = {
		cursor_pos = { 4, 1 },
		lines = {
			"local M = {}",
			"",
			"function M.setup()",
			"\t",
			"end",
			"",
			"return M",
		},
	},
	vim = {
		cursor_pos = { 3, 0 },
		lines = {
			'" Vim script',
			"scriptencoding utf-8",
			"",
			"",
		},
	},
	python = {
		cursor_pos = { 4, 4 },
		lines = {
			"",
			"",
			"def main() -> None:",
			"    raise NotImplementedError()",
			"",
			"",
			'if __name__ == "__main__":',
			"    main()",
		},
	},
	css = {
		cursor_pos = { 2, 12 },
		lines = {
			":root {",
			"\t--primary: ;",
			"\t--secondary: ;",
			"\t--bg-body: ;",
			"\t--text-main: ;",
			"\t--font-body: ;",
			"\t--font-heading: ;",
			"\t--radius: ;",
			"\t--container-width: ;",
			"}",
			"",
			"*, *::before, *::after {",
			"\tbox-sizing: border-box;",
			"}",
			"",
			"* {",
			"\tmargin: 0;",
			"\tpadding: 0;",
			"}",
			"",
			"html {",
			"\t-webkit-text-size-adjust: none;",
			"\ttext-size-adjust: none;",
			"\tscroll-behavior: smooth;",
			"\theight: 100%;",
			"}",
			"",
			"body {",
			"\tmin-height: 100vh;",
			"\tline-height: 1.5;",
			"\t-webkit-font-smoothing: antialiased;",
			"\t-moz-osx-font-smoothing: grayscale;",
			"\ttext-rendering: optimizeSpeed;",
			"}",
			"",
			"img, picture, video, canvas, svg {",
			"\tdisplay: block;",
			"\tmax-width: 100%;",
			"\theight: auto;",
			"}",
			"",
			"input, button, textarea, select {",
			"\tfont: inherit;",
			"}",
			"",
			"ul, ol {",
			"\tlist-style: none;",
			"}",
			"",
			'button, [type="button"], [type="submit"] {',
			"\tcursor: pointer;",
			"}",
			"",
			"@media (prefers-reduced-motion: reduce) {",
			"\t*, *::before, *::after {",
			"\t\tanimation-duration: 0.01ms !important;",
			"\t\tanimation-iteration-count: 1 !important;",
			"\t\ttransition-duration: 0.01ms !important;",
			"\t\tscroll-behavior: auto !important;",
			"\t}",
			"}",
		},
	},
	html = {
		cursor_pos = { 9, 1 },
		lines = {
			"<!DOCTYPE html>",
			'<html lang="en">',
			"<head>",
			'\t<meta charset="UTF-8">',
			'\t<meta name="viewport" content="width=device-width, initial-scale=1.0">',
			"\t<title>Page Title</title>",
			"</head>",
			"<body>",
			"\t",
			"</body>",
			"</html>",
		},
	},
}
function M.get_template(bufnr, file_name)
	local lower_name = file_name:lower()
	local ext = vim.fn.fnamemodify(lower_name, ":e")
	local mapped_ext = M.ext_map[ext]
	local key = (mapped_ext == "h" or mapped_ext == "hpp") and mapped_ext or nil
	if not key then
		local ft = vim.bo[bufnr].filetype
		key = (ft and ft ~= "" and M.templates[ft]) and ft or mapped_ext
	end
	local tpl = key and M.templates[key] or nil
	if type(tpl) == "function" then
		return tpl(file_name), key
	end
	return tpl, key or vim.bo[bufnr].filetype
end
function M.is_buffer_empty(bufnr)
	if vim.api.nvim_buf_line_count(bufnr) ~= 1 then
		return false
	end
	local first_line = vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1]
	return first_line == nil or first_line == ""
end
function M.insert_for_current_buf()
	local bufnr = vim.api.nvim_get_current_buf()
	if not vim.bo[bufnr].modifiable then
		vim.notify("Buffer is not modifiable.", vim.log.levels.ERROR)
		return
	end
	if not M.is_buffer_empty(bufnr) then
		vim.notify("Buffer is not empty; skipping skeleton.", vim.log.levels.WARN)
		return
	end
	local file_name = vim.api.nvim_buf_get_name(bufnr)
	local tpl, key = M.get_template(bufnr, file_name)
	if not tpl then
		local display_key = (key and key ~= "") and key or "none"
		vim.notify(("No skeleton defined for '%s'."):format(display_key), vim.log.levels.WARN)
		return
	end
	vim.api.nvim_buf_set_lines(bufnr, 0, 1, false, tpl.lines)
	if tpl.cursor_pos then
		local row, col = tpl.cursor_pos[1], tpl.cursor_pos[2]
		local line = tpl.lines[row] or ""
		if col >= #line then
			vim.api.nvim_win_set_cursor(0, { row, 0 })
			vim.cmd("startinsert!")
		else
			vim.api.nvim_win_set_cursor(0, { row, col })
			vim.cmd("startinsert")
		end
	end
end

return M
