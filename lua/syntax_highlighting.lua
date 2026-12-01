local helpers = require("helpers")

local M = {
	os_name = helpers.SYS.os,
}

local function is_regular_file(path)
	return helpers.is_regular_file(path)
end
local function parser_ext_for_os(os_name)
	if os_name == "Windows" then
		return ".dll"
	elseif os_name == "Mac" then
		return ".dylib"
	end
	return ".so"
end
local function find_archive_root(extract_root)
	if helpers.is_dir(helpers.join_path(extract_root, "src"))
		or helpers.is_dir(helpers.join_path(extract_root, "tree-sitter-markdown"))
	then
		return extract_root
	end
	local req = vim.uv.fs_scandir(extract_root)
	if not req then
		return nil
	end
	while true do
		local name, entry_type = vim.uv.fs_scandir_next(req)
		if not name then
			break
		end
		local child = helpers.join_path(extract_root, name)
		if entry_type == "directory" or helpers.is_dir(child) then
			if helpers.is_dir(helpers.join_path(child, "src"))
				or helpers.is_dir(helpers.join_path(child, "tree-sitter-markdown"))
			then
				return child
			end
		end
	end
	return nil
end
M.find_archive_root = find_archive_root
M.parser_ext_for_os = parser_ext_for_os
function M.build_compile_cmd(p, opts)
	local parser_c = helpers.join_path(opts.src_dir, "src", "parser.c")
	local scanner_c = helpers.join_path(opts.src_dir, "src", "scanner.c")
	local inc_dir = helpers.join_path(opts.src_dir, "src")
	local cmd
	if opts.compiler_name == "cl" then
		local stage = (opts.stage_dir or vim.fs.dirname(opts.out_lib)):gsub("/", "\\")
		cmd = {
			opts.compiler_exe,
			"/nologo",
			"/O2",
			"/MD",
			"/LD",
			"/I" .. inc_dir,
			"/Fo" .. stage .. "\\",
			parser_c,
		}
		if opts.has_scanner then
			cmd[#cmd + 1] = scanner_c
		end
		cmd[#cmd + 1] = "/Fe:" .. opts.out_lib
		return cmd, opts.stage_dir
	end
	cmd = { opts.compiler_exe, "-O2", "-shared" }
	if not p.is_win then
		cmd[#cmd + 1] = "-fPIC"
	end
	cmd[#cmd + 1] = "-I" .. inc_dir
	cmd[#cmd + 1] = parser_c
	if opts.has_scanner then
		cmd[#cmd + 1] = scanner_c
	end
	if p.is_mac then
		cmd[#cmd + 1] = "-undefined"
		cmd[#cmd + 1] = "dynamic_lookup"
	end
	cmd[#cmd + 1] = "-o"
	cmd[#cmd + 1] = opts.out_lib
	return cmd, nil
end
local function compile_ts_library(compiler_exe, compiler_name, p, src_dir, out_lib, stage_dir, on_done)
	local parser_c = helpers.join_path(src_dir, "src", "parser.c")
	if not is_regular_file(parser_c) then
		on_done(false, "Missing src/parser.c in " .. src_dir)
		return
	end
	local cmd, cwd = M.build_compile_cmd(p, {
		compiler_exe = compiler_exe,
		compiler_name = compiler_name,
		src_dir = src_dir,
		out_lib = out_lib,
		has_scanner = is_regular_file(helpers.join_path(src_dir, "src", "scanner.c")),
		stage_dir = stage_dir,
	})
	local ok_comp, comp_err = pcall(vim.system, cmd, { text = true, timeout = 120000, cwd = cwd }, vim.schedule_wrap(function(res)
		if res.code ~= 0 or not is_regular_file(out_lib) then
			on_done(false, "Compiler failed (" .. tostring(res.code) .. "): " .. vim.trim((res.stderr or "") .. (res.stdout or "")))
			return
		end
		on_done(true, nil)
	end))
	if not ok_comp then
		on_done(false, "Failed to spawn compiler: " .. tostring(comp_err))
	end
end
M.hooks = { allow_loopback_http = false }
local ts_building = {}
local ts_failed = {}
local ts_waiters = {}
function M.reset_failures()
	ts_failed = {}
end
function M._reset_state()
	ts_building, ts_failed, ts_waiters = {}, {}, {}
end
local TS_GRAMMAR_SPECS = {
	python = {
		url = "https://github.com/tree-sitter/tree-sitter-python/archive/refs/heads/master.tar.gz",
		targets = {
			{ lang = "python", subdir = "" },
		},
	},
	rust = {
		url = "https://github.com/tree-sitter/tree-sitter-rust/archive/refs/heads/master.tar.gz",
		targets = {
			{ lang = "rust", subdir = "" },
		},
	},
	markdown = {
		url = "https://github.com/tree-sitter-grammars/tree-sitter-markdown/archive/refs/heads/split_parser.tar.gz",
		targets = {
			{ lang = "markdown", subdir = "tree-sitter-markdown" },
			{ lang = "markdown_inline", subdir = "tree-sitter-markdown-inline" },
		},
	},
}
M.TS_GRAMMAR_SPECS = TS_GRAMMAR_SPECS
function M.ts_add(lang, opts)
	local ok, res, err = pcall(vim.treesitter.language.add, lang, opts)
	if not ok then
		return false, tostring(res)
	end
	if res == nil and err ~= nil then
		return false, tostring(err)
	end
	return true, nil
end
function M.has_bundled_parser(lang)
	return (M.ts_add(lang))
end
function M.bootstrap_parser(spec_name, on_done)
	local cb = type(on_done) == "function" and on_done or function() end
	local p = helpers.get_platform()
	local guide = helpers.manual_install_guide("tree-sitter", p)
	local spec = TS_GRAMMAR_SPECS[spec_name]
	if not spec then
		cb(false, "Unsupported tree-sitter grammar: " .. tostring(spec_name) .. "\n" .. guide) ---@diagnostic disable-line: redundant-parameter
		return
	end
	if ts_building[spec_name] then
		ts_waiters[spec_name][#ts_waiters[spec_name] + 1] = cb
		return
	end
	if ts_failed[spec_name] then
		cb(false, ts_failed[spec_name] .. " (not retrying this session; restart Neovim or call require('syntax_highlighting').reset_failures())") ---@diagnostic disable-line: redundant-parameter
		return
	end
	ts_building[spec_name] = true
	ts_waiters[spec_name] = { cb }
	local function finish(ok, err)
		ts_building[spec_name] = false
		local full_err = err
		if not ok and err ~= nil then
			local err_str = tostring(err)
			full_err = err_str:find(guide, 1, true) and err_str or (err_str .. "\n" .. guide)
			ts_failed[spec_name] = full_err
		end
		local waiters = ts_waiters[spec_name] or {}
		ts_waiters[spec_name] = {}
		for _, fn in ipairs(waiters) do
			pcall(fn, ok, full_err)
		end
	end
	local os_name = p.os
	local compiler_exe, compiler_name = helpers.find_c_compiler(p)
	if not compiler_exe then
		finish(false, "No C compiler found to build tree-sitter-" .. spec_name .. ".")
		return
	end
	local bin_dir = helpers.get_bin_dir()
	local ext = parser_ext_for_os(os_name)
	local cache_root = helpers.join_path(bin_dir, "_ts_" .. spec_name .. "_stage")
	local archive_path = helpers.join_path(cache_root, "tree-sitter-" .. spec_name .. ".tar.gz")
	local extract_dir = helpers.join_path(cache_root, "src")
	helpers.rm_rf(cache_root)
	local ok_mk, mk_err = helpers.mkdir_p(extract_dir)
	if not ok_mk then
		finish(false, "Failed to create build directory: " .. tostring(mk_err))
		return
	end
	helpers.download_from_url(spec.url, {
		outpath = archive_path,
		timeout = 120000,
		min_size = 1024,
		allow_loopback_http = M.hooks.allow_loopback_http or nil,
	}, vim.schedule_wrap(function(dl_err)
		if dl_err then
			helpers.rm_rf(cache_root)
			finish(false, "Failed to download tree-sitter-" .. spec_name .. ": " .. tostring(dl_err))
			return
		end
		helpers.extract_archive(archive_path, extract_dir, { timeout = 120000 }, vim.schedule_wrap(function(ext_err)
			if ext_err then
				helpers.rm_rf(cache_root)
				finish(false, "Failed to extract tree-sitter-" .. spec_name .. ": " .. tostring(ext_err))
				return
			end
			local repo_root = find_archive_root(extract_dir)
			if not repo_root then
				helpers.rm_rf(cache_root)
				finish(false, "Could not locate grammar source in tree-sitter-" .. spec_name .. " archive.")
				return
			end
			local function build_next(idx)
				local target = spec.targets[idx]
				if not target then
					helpers.rm_rf(cache_root)
					finish(true, nil)
					return
				end
				local src_dir = (target.subdir ~= "") and helpers.join_path(repo_root, target.subdir) or repo_root
				local staged_lib = helpers.join_path(cache_root, target.lang .. ext)
				local final_lib = helpers.join_path(bin_dir, target.lang .. ext)
				local old_lib = helpers.join_path(bin_dir, target.lang .. ".old" .. ext)
				compile_ts_library(compiler_exe, compiler_name, p, src_dir, staged_lib, cache_root, function(ok_build, build_err)
					if not ok_build then
						helpers.rm_rf(cache_root)
						finish(false, build_err)
						return
					end
					pcall(vim.uv.fs_unlink, old_lib)
					if helpers.exists(final_lib) then
						local ok_bak = vim.uv.fs_rename(final_lib, old_lib)
						if not ok_bak then
							pcall(vim.uv.fs_unlink, final_lib)
						end
					end
					local ok_copy, copy_err = vim.uv.fs_copyfile(staged_lib, final_lib)
					if not ok_copy then
						if helpers.exists(old_lib) then
							pcall(vim.uv.fs_rename, old_lib, final_lib)
						end
						helpers.rm_rf(cache_root)
						finish(false, "Failed to install " .. target.lang .. " parser: " .. tostring(copy_err))
						return
					end
					pcall(vim.uv.fs_unlink, old_lib)
					build_next(idx + 1)
				end)
			end
			build_next(1)
		end))
	end))
end
local PYTHON_HIGHLIGHT_QUERY = [[
	((identifier) @constant.builtin (#any-of? @constant.builtin "__name__" "__main__" "__init__"))
	((call
	  function: (identifier) @function.builtin)
	 (#match?
	   @function.builtin
	   "^(abs|all|any|ascii|bin|bool|breakpoint|bytearray|bytes|callable|chr|classmethod|compile|complex|delattr|dict|dir|divmod|enumerate|eval|exec|filter|float|format|frozenset|getattr|globals|hasattr|hash|help|hex|id|input|int|isinstance|issubclass|iter|len|list|locals|map|max|memoryview|min|next|object|oct|open|ord|pow|print|property|range|repr|reversed|round|set|setattr|slice|sorted|staticmethod|str|sum|super|tuple|type|vars|zip|__import__)$"))
	(function_definition name: (identifier) @function.method)
	(call function: (attribute attribute: (identifier) @function.call))
	(call function: (identifier) @function.call)
	(decorator) @function.call
	(decorator (identifier) @function.call)
	((identifier) @constructor (#match? @constructor "^[A-Z]"))
	((identifier) @constant (#match? @constant "^[A-Z][A-Z_]*$"))
	(attribute attribute: (identifier) @property)
	(type (identifier) @type)
	[ (none) (true) (false) ] @constant.builtin
	[ (integer) (float) ] @number
	(comment) @comment
	(string) @string
	(escape_sequence) @escape
	(interpolation "{" @punctuation.special "}" @punctuation.special) @embedded
	[
	  "-" "-=" "!=" "*" "**" "**=" "*=" "/" "//" "//=" "/=" "&" "&=" "%" "%="
	  "^" "^=" "+" "->" "+=" "<" "<<" "<<=" "<=" "<>" "=" ":=" "==" ">" ">="
	  ">>" ">>=" "|" "|=" "~" "@=" "and" "in" "is" "not" "or" "is not" "not in"
	 ] @operator
	[
	  "as" "assert" "async" "await" "break" "class" "continue" "def" "del" "elif"
	  "else" "except" "exec" "finally" "for" "from" "global" "if" "import" "lambda"
	  "nonlocal" "pass" "print" "raise" "return" "try" "while" "with" "yield" "match" "case"
	] @keyword
]]
local RUST_HIGHLIGHT_QUERY = [[
	(type_identifier) @type
	(primitive_type) @type.builtin
	(field_identifier) @property
	((identifier) @constant
	 (#match? @constant "^[A-Z][A-Z\d_]+$"))
	((identifier) @constructor
	 (#match? @constructor "^[A-Z]"))
	((scoped_identifier
	  path: (identifier) @type)
	 (#match? @type "^[A-Z]"))
	((scoped_identifier
	  path: (scoped_identifier
		name: (identifier) @type))
	 (#match? @type "^[A-Z]"))
	((scoped_type_identifier
	  path: (identifier) @type)
	 (#match? @type "^[A-Z]"))
	((scoped_type_identifier
	  path: (scoped_identifier
		name: (identifier) @type))
	 (#match? @type "^[A-Z]"))
	(struct_pattern
	  type: (scoped_type_identifier
		name: (type_identifier) @constructor))
	(call_expression
	  function: (identifier) @function.call)
	(call_expression
	  function: (field_expression
		field: (field_identifier) @function.call))
	(call_expression
	  function: (scoped_identifier
		"::"
		name: (identifier) @function.call))
	(generic_function
	  function: (identifier) @function.call)
	(generic_function
	  function: (scoped_identifier
		name: (identifier) @function.call))
	(generic_function
	  function: (field_expression
		field: (field_identifier) @function.call))
	(macro_invocation
	  macro: (identifier) @function.macro
	  "!" @function.macro)
	(function_item (identifier) @function)
	(function_signature_item (identifier) @function)
	(line_comment) @comment
	(block_comment) @comment
	(line_comment (doc_comment)) @comment.documentation
	(block_comment (doc_comment)) @comment.documentation
	"(" @punctuation.bracket
	")" @punctuation.bracket
	"[" @punctuation.bracket
	"]" @punctuation.bracket
	"{" @punctuation.bracket
	"}" @punctuation.bracket
	(type_arguments
	  "<" @punctuation.bracket
	  ">" @punctuation.bracket)
	(type_parameters
	  "<" @punctuation.bracket
	  ">" @punctuation.bracket)
	"::" @punctuation.delimiter
	":" @punctuation.delimiter
	"." @punctuation.delimiter
	"," @punctuation.delimiter
	";" @punctuation.delimiter
	(parameter (identifier) @variable.parameter)
	(lifetime (identifier) @label)
	[
	  "as" "async" "await" "break" "const" "continue" "default"
	  "dyn" "else" "enum" "extern" "fn" "for" "gen" "if" "impl"
	  "in" "let" "loop" "macro_rules!" "match" "mod" "move" "pub"
	  "raw" "ref" "return" "static" "struct" "trait" "type"
	  "union" "unsafe" "use" "where" "while" "yield"
	] @keyword
	(crate) @keyword
	(mutable_specifier) @keyword
	(use_list (self) @keyword)
	(scoped_use_list (self) @keyword)
	(scoped_identifier (self) @keyword)
	(super) @keyword
	(self) @variable.builtin
	(char_literal) @string
	(string_literal) @string
	(raw_string_literal) @string
	(boolean_literal) @constant.builtin
	(integer_literal) @constant.builtin
	(float_literal) @constant.builtin
	(escape_sequence) @escape
	(attribute_item) @attribute
	(inner_attribute_item) @attribute
	[
	  "+" "-" "*" "/" "%" "=" "==" "!=" "<" ">" "<=" ">="
	  "&&" "||" "!" "&" "|" "^" "<<" ">>"
	  "+=" "-=" "*=" "/=" "%=" "&=" "|=" "^=" "<<=" ">>="
	  "->" ".." "..."
	] @operator
	"*" @operator
	"&" @operator
	"'" @operator
]]
local MARKDOWN_HIGHLIGHT_QUERY = [[
	(atx_heading (atx_h1_marker)) @markup.heading.1
	(atx_heading (atx_h2_marker)) @markup.heading.2
	(atx_heading (atx_h3_marker)) @markup.heading.3
	(atx_heading (atx_h4_marker)) @markup.heading.4
	(atx_heading (atx_h5_marker)) @markup.heading.5
	(atx_heading (atx_h6_marker)) @markup.heading.6
	(fenced_code_block) @markup.raw.block
	(block_quote) @markup.quote
	(thematic_break) @punctuation.special
	(list_marker_minus) @punctuation.special
	(list_marker_plus) @punctuation.special
	(list_marker_star) @punctuation.special
]]
local MARKDOWN_INJECTION_QUERY = [[
	[(inline) (pipe_table_cell)] @injection.content
	(#set! injection.language "markdown_inline")
]]
local MARKDOWN_INLINE_HIGHLIGHT_QUERY = [[
	(strong_emphasis) @markup.strong
	(emphasis) @markup.italic
	(strikethrough) @markup.strikethrough
	(code_span) @markup.raw
	(link_text) @markup.link.label
	(link_destination) @markup.link.url
	(uri_autolink) @markup.link.url
]]
local MD_CONCEAL_BLOCK_QUERY = [[
	(atx_heading (atx_h1_marker) @h)
	(atx_heading (atx_h2_marker) @h)
	(atx_heading (atx_h3_marker) @h)
	(atx_heading (atx_h4_marker) @h)
	(atx_heading (atx_h5_marker) @h)
	(atx_heading (atx_h6_marker) @h)
	(thematic_break) @line
	(fenced_code_block (fenced_code_block_delimiter) @code_fence)
]]
local MD_CONCEAL_INLINE_QUERY = [[
	(strong_emphasis) @strong
	(emphasis) @em
	(code_span) @code
]]
M.queries = {
	python = PYTHON_HIGHLIGHT_QUERY,
	rust = RUST_HIGHLIGHT_QUERY,
	markdown_highlights = MARKDOWN_HIGHLIGHT_QUERY,
	markdown_injections = MARKDOWN_INJECTION_QUERY,
	markdown_inline_highlights = MARKDOWN_INLINE_HIGHLIGHT_QUERY,
	md_conceal_block = MD_CONCEAL_BLOCK_QUERY,
	md_conceal_inline = MD_CONCEAL_INLINE_QUERY,
}
local md_conceal_ns = vim.api.nvim_create_namespace("mdview_conceal")
local cached_md_block_query = nil
local cached_md_inline_query = nil
local function apply_markdown_highlights()
	local highlight = vim.api.nvim_set_hl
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
	highlight(0, "@markup.heading.1", { fg = colors.red, bold = true })
	highlight(0, "@markup.heading.2", { fg = colors.magenta, bold = true })
	highlight(0, "@markup.heading.3", { fg = colors.pink, bold = true })
	highlight(0, "@markup.heading.4", { fg = colors.green, bold = true })
	highlight(0, "@markup.heading.5", { fg = colors.cyan, bold = true })
	highlight(0, "@markup.heading.6", { fg = colors.orange, bold = true })
	highlight(0, "@markup.strong", { fg = colors.orange, bold = true })
	highlight(0, "@markup.italic", { fg = colors.yellow, italic = true })
	highlight(0, "@markup.raw", { fg = colors.green, bg = colors.bg_alt })
	highlight(0, "@markup.raw.block", { fg = colors.green, bg = colors.bg_alt })
	highlight(0, "@markup.quote", { fg = colors.grey, italic = true })
	highlight(0, "@markup.link.label", { fg = colors.blue, underline = true })
	highlight(0, "@markup.link.url", { fg = colors.grey })
end
local function apply_conceal(buf)
	if not buf or buf == 0 then
		buf = vim.api.nvim_get_current_buf()
	end
	if not vim.api.nvim_buf_is_valid(buf) then
		return
	end
	local ok_parser, parser = pcall(vim.treesitter.get_parser, buf, "markdown")
	if not ok_parser or not parser then
		return
	end
	if not cached_md_block_query then
		local ok_bq, bq = pcall(vim.treesitter.query.parse, "markdown", MD_CONCEAL_BLOCK_QUERY)
		if not ok_bq then
			return
		end
		cached_md_block_query = bq
	end
	if not cached_md_inline_query then
		local ok_iq, iq = pcall(vim.treesitter.query.parse, "markdown_inline", MD_CONCEAL_INLINE_QUERY)
		if not ok_iq then
			return
		end
		cached_md_inline_query = iq
	end
	pcall(function()
		parser:parse(true)
	end)
	vim.api.nvim_buf_clear_namespace(buf, md_conceal_ns, 0, -1)
	local win = vim.fn.bufwinid(buf)
	local win_width = (win ~= -1) and vim.api.nvim_win_get_width(win) or vim.api.nvim_win_get_width(0)
	local line_width = math.max(1, win_width - 6)
	local dynamic_line = string.rep("─", line_width)
	local line_count = vim.api.nvim_buf_line_count(buf)
	parser:for_each_tree(function(tree, ltree)
		local lang = ltree:lang()
		if lang == "markdown" then
			for id, node in cached_md_block_query:iter_captures(tree:root(), buf) do
				local name = cached_md_block_query.captures[id]
				local sr, sc, _, ec = node:range()
				if sr < line_count then
					local line_text = vim.api.nvim_buf_get_lines(buf, sr, sr + 1, false)[1] or ""
					local line_len = #line_text
					if name == "h" then
						local end_col = math.min(ec + 1, line_len)
						if sc < end_col then
							pcall(vim.api.nvim_buf_set_extmark, buf, md_conceal_ns, sr, sc, {
								end_col = end_col,
								conceal = "",
							})
						end
					elseif name == "code_fence" then
						local backticks_end = sc
						local ch = line_text:sub(sc + 1, sc + 1)
						if ch == "`" or ch == "~" then
							while line_text:sub(backticks_end + 1, backticks_end + 1) == ch do
								backticks_end = backticks_end + 1
							end
						end
						if sc < backticks_end then
							pcall(vim.api.nvim_buf_set_extmark, buf, md_conceal_ns, sr, sc, {
								end_col = backticks_end,
								conceal = "",
							})
						end
					elseif name == "line" then
						local actual_ec = #(line_text:gsub("%s+$", ""))
						if sc < actual_ec then
							pcall(vim.api.nvim_buf_set_extmark, buf, md_conceal_ns, sr, sc, {
								end_col = actual_ec,
								conceal = "",
								virt_text = { { dynamic_line, "Comment" } },
								virt_text_pos = "inline",
							})
						end
					end
				end
			end
		elseif lang == "markdown_inline" then
			for id, node in cached_md_inline_query:iter_captures(tree:root(), buf) do
				local name = cached_md_inline_query.captures[id]
				local sr, sc, er, ec = node:range()
				if (name == "strong" or name == "em") and sr < line_count and er < line_count then
					local delim = (name == "strong") and 2 or 1
					local start_line = vim.api.nvim_buf_get_lines(buf, sr, sr + 1, false)[1] or ""
					local end_line = vim.api.nvim_buf_get_lines(buf, er, er + 1, false)[1] or ""
					local open_end = math.min(sc + delim, #start_line)
					local close_start = math.max(0, ec - delim)
					local close_end = math.min(ec, #end_line)
					if sc < open_end then
						pcall(vim.api.nvim_buf_set_extmark, buf, md_conceal_ns, sr, sc, {
							end_col = open_end,
							conceal = "",
						})
					end
					if close_start < close_end then
						pcall(vim.api.nvim_buf_set_extmark, buf, md_conceal_ns, er, close_start, {
							end_col = close_end,
							conceal = "",
						})
					end
				end
			end
		end
	end)
end
local function setup_compiled_language(group_name, lang, display_name, query_string)
	local augroup = vim.api.nvim_create_augroup(group_name, { clear = true })
	vim.api.nvim_create_autocmd("FileType", {
		group = augroup,
		pattern = lang,
		callback = function()
			vim.opt_local.expandtab = true
			local parser = helpers.join_path(helpers.get_bin_dir(), lang .. parser_ext_for_os(M.os_name))
			pcall(vim.treesitter.query.set, lang, "highlights", query_string)
			local function attach_all_buffers()
				local ok_add, add_err = M.ts_add(lang, { path = parser })
				if not ok_add then
					vim.notify(
						"[Bootstrap] Cannot load " .. lang .. " parser: " .. tostring(add_err) .. "\n" .. helpers.manual_install_guide("tree-sitter", helpers.get_platform()),
						vim.log.levels.WARN
					)
					return
				end
				for _, buf in ipairs(vim.api.nvim_list_bufs()) do
					if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].filetype == lang then
						pcall(vim.treesitter.start, buf, lang)
					end
				end
			end
			if is_regular_file(parser) then
				attach_all_buffers()
				return
			end
			vim.notify("[Bootstrap] Building tree-sitter-" .. lang .. " parser...", vim.log.levels.INFO)
			M.bootstrap_parser(lang, function(ok, err)
				if ok then
					vim.notify("[Bootstrap] " .. display_name .. " parser compiled and loaded!", vim.log.levels.INFO)
					attach_all_buffers()
				else
					vim.notify("[Bootstrap] " .. tostring(err), vim.log.levels.WARN)
				end
			end)
		end,
	})
end
local function setup_markdown_syntax()
	local augroup = vim.api.nvim_create_augroup("MDSyntax", { clear = true })
	vim.api.nvim_create_autocmd("ColorScheme", {
		group = augroup,
		callback = apply_markdown_highlights,
	})
	vim.api.nvim_create_autocmd("FileType", {
		group = augroup,
		pattern = "markdown",
		callback = function()
			vim.opt_local.textwidth = 100
			vim.opt_local.wrap = true
			vim.opt_local.linebreak = true
			vim.opt_local.conceallevel = 2
			vim.opt_local.concealcursor = "nc"
			vim.opt_local.list = false
			vim.opt_local.colorcolumn = ""
			vim.opt_local.spelllang = "en"
			apply_markdown_highlights()
			pcall(vim.treesitter.query.set, "markdown", "highlights", MARKDOWN_HIGHLIGHT_QUERY)
			pcall(vim.treesitter.query.set, "markdown", "injections", MARKDOWN_INJECTION_QUERY)
			pcall(vim.treesitter.query.set, "markdown_inline", "highlights", MARKDOWN_INLINE_HIGHLIGHT_QUERY)
			local ext = parser_ext_for_os(M.os_name)
			local bin_dir = helpers.get_bin_dir()
			local md_parser = helpers.join_path(bin_dir, "markdown" .. ext)
			local mdi_parser = helpers.join_path(bin_dir, "markdown_inline" .. ext)
			local function attach_all_markdown_buffers()
				local ok_md, md_err = M.ts_add("markdown", { path = md_parser })
				local ok_mdi, mdi_err = M.ts_add("markdown_inline", { path = mdi_parser })
				if not (ok_md and ok_mdi) then
					vim.notify(
						"[Bootstrap] Cannot load markdown parsers: " .. tostring(md_err or mdi_err) .. "\n" .. helpers.manual_install_guide("tree-sitter", helpers.get_platform()),
						vim.log.levels.WARN
					)
					return
				end
				for _, buf in ipairs(vim.api.nvim_list_bufs()) do
					if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].filetype == "markdown" then
						pcall(vim.treesitter.start, buf, "markdown")
						apply_conceal(buf)
					end
				end
			end
			if is_regular_file(md_parser) and is_regular_file(mdi_parser) then
				attach_all_markdown_buffers()
				return
			end
			if M.has_bundled_parser("markdown") and M.has_bundled_parser("markdown_inline") then
				for _, buf in ipairs(vim.api.nvim_list_bufs()) do
					if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].filetype == "markdown" then
						pcall(vim.treesitter.start, buf, "markdown")
						apply_conceal(buf)
					end
				end
				return
			end
			vim.notify("[Bootstrap] Building tree-sitter-markdown parsers...", vim.log.levels.INFO)
			M.bootstrap_parser("markdown", function(ok, err)
				if ok then
					vim.notify("[Bootstrap] Markdown parsers compiled and loaded!", vim.log.levels.INFO)
					attach_all_markdown_buffers()
				else
					vim.notify("[Bootstrap] " .. tostring(err), vim.log.levels.WARN)
				end
			end)
		end,
	})
	vim.api.nvim_create_autocmd("BufEnter", {
		group = augroup,
		pattern = "*",
		callback = function(ev)
			if vim.bo[ev.buf].filetype == "markdown" then
				apply_conceal(ev.buf)
			end
		end,
	})
	vim.api.nvim_create_autocmd({ "WinResized", "VimResized" }, {
		group = augroup,
		pattern = "*",
		callback = function()
			for _, buf in ipairs(vim.api.nvim_list_bufs()) do
				if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype == "markdown" then
					apply_conceal(buf)
				end
			end
		end,
	})
	vim.api.nvim_create_autocmd({ "TextChanged", "InsertLeave" }, {
		group = augroup,
		pattern = "*",
		callback = function(ev)
			if vim.bo[ev.buf].filetype == "markdown" then
				apply_conceal(ev.buf)
			end
		end,
	})
end
function M.setup()
	helpers.get_bin_dir()
	local c_syntax_augroup = vim.api.nvim_create_augroup("CSyntax", { clear = true })
	vim.api.nvim_create_autocmd("FileType", {
		group = c_syntax_augroup,
		pattern = "c",
		callback = function(args)
			pcall(vim.treesitter.start, args.buf, "c")
		end,
	})
	setup_compiled_language("PYSyntax", "python", "Python", PYTHON_HIGHLIGHT_QUERY)
	setup_compiled_language("RSSyntax", "rust", "Rust", RUST_HIGHLIGHT_QUERY)
	setup_markdown_syntax()
end

return M
