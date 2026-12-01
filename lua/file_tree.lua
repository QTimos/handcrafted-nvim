local helpers = require("helpers")

local M = {
	buf = nil,
	win = nil,
	root = nil,
	expanded = {},
	nodes = {},
	sort_by = "name",
	show_hidden = false,
	ns = vim.api.nvim_create_namespace("filetree_connectors"),
	is_win = helpers.is_windows_host(),
	unpack = table.unpack or unpack, ---@diagnostic disable-line: deprecated
}

local yanked_paths = {}
local cut_paths = {}
local watchers = {}
local refresh_timer = nil
local is_refreshing = false
local pending_refresh = false
local BUF_NAME = "filetree://tree"
local inline_nodes = {}
local function setup_highlights()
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
	vim.api.nvim_set_hl(0, "FileTreeConnector", { fg = colors.grey })
	vim.api.nvim_set_hl(0, "FileTreeArrow", { fg = colors.grey })
	vim.api.nvim_set_hl(0, "FileTreeParent", { fg = colors.fg, bold = true })
	vim.api.nvim_set_hl(0, "FileTreeRoot", { fg = colors.blue, bold = true })
	vim.api.nvim_set_hl(0, "FileTreeDir", { fg = colors.blue, bold = true })
	vim.api.nvim_set_hl(0, "FileTreeFile", { fg = colors.fg })
	vim.api.nvim_set_hl(0, "FileTreeExec", { fg = colors.green, bold = true })
	vim.api.nvim_set_hl(0, "FileTreeLink", { fg = colors.cyan })
	vim.api.nvim_set_hl(0, "FileTreeLinkArrow", { fg = colors.orange })
	vim.api.nvim_set_hl(0, "FileTreeLinkTarget", { fg = colors.fg_dark, italic = true })
	vim.api.nvim_set_hl(0, "FileTreeSuffix", { fg = colors.magenta })
end
local function is_executable_file(path, st, is_dir, is_link)
	if is_dir or is_link or not path then return false end
	if M.is_win then
		local ext = path:match("%.([^.]+)$")
		if not ext then return false end
		ext = ext:lower()
		return ext == "exe" or ext == "bat" or ext == "cmd" or ext == "com" or ext == "ps1"
	end
	if st and st.mode then
		return (st.mode % 512) >= 64 and (math.floor(st.mode / 64) % 2 == 1
			or math.floor(st.mode / 8) % 2 == 1
			or (st.mode % 2 == 1))
	end
	return vim.fn.executable(path) == 1
end
local function clean(p)
	if type(p) ~= "string" or p == "" then return nil end
	local norm = helpers.norm_path(p)
	if not norm or norm == "" then return nil end
	return norm
end
local function path_eq(a, b)
	if not a or not b then return false end
	if M.is_win then return a:lower() == b:lower() end
	return a == b
end
local function is_same_or_descendant(candidate, ancestor)
	if not candidate or not ancestor then return false end
	if M.is_win then
		candidate = candidate:lower()
		ancestor = ancestor:lower()
	end
	if candidate == ancestor then return true end
	local prefix = ancestor:match("^/+$") and "/" or (ancestor .. "/")
	return candidate:sub(1, #prefix) == prefix
end
local function basename(p)
	return vim.fs.basename(p) or p
end
local function dirname(p)
	return clean(vim.fs.dirname(p))
end
local function last_char_byte_col(start_col, name)
	if not name or name == "" then
		return start_col
	end
	local char_count = vim.str_utfindex(name)
	if char_count <= 1 then
		return start_col
	end
	return start_col + vim.str_byteindex(name, char_count - 1)
end
function M.is_tree_open()
	if not M.buf or not vim.api.nvim_buf_is_valid(M.buf) then
		return nil
	end
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == M.buf then
			return win
		end
	end
	return nil
end
function M.get_root()
	return M.root
end
function M.target_width()
	return math.max(15, math.floor(vim.o.columns * 0.15))
end
function M.lock_width(win)
	win = win or M.is_tree_open()
	if not win or not vim.api.nvim_win_is_valid(win) then return end
	vim.wo[win].winfixwidth = true
	if #vim.api.nvim_tabpage_list_wins(0) > 1 then
		local wanted = M.target_width()
		if vim.api.nvim_win_get_width(win) ~= wanted then
			pcall(vim.api.nvim_win_set_width, win, wanted)
		end
	end
end
local function close_uv_handle(handle)
	if not handle then return end
	pcall(function()
		if not handle:is_closing() then
			handle:stop()
			handle:close()
		end
	end)
end
local function stop_watchers()
	close_uv_handle(refresh_timer)
	refresh_timer = nil
	for dir, handle in pairs(watchers) do
		close_uv_handle(handle)
		watchers[dir] = nil
	end
end
local function schedule_debounced_refresh(delay_ms)
	delay_ms = delay_ms or 80
	if not refresh_timer then
		refresh_timer = vim.uv.new_timer()
	end
	if not refresh_timer then return end
	pcall(function()
		refresh_timer:stop()
		refresh_timer:start(delay_ms, 0, vim.schedule_wrap(function()
			if M.is_tree_open() then
				M.refresh()
			end
		end))
	end)
end
local function should_skip_watch_dir(dir_path)
	local base = basename(dir_path)
	if not base then return false end
	local lower = M.is_win and base:lower() or base
	return lower == ".git" or lower == "node_modules" or lower == ".cache"
end
local function watch_directory(dir_path)
	local norm = clean(dir_path)
	if not norm or watchers[norm] or should_skip_watch_dir(norm) then return end
	if not helpers.is_dir(norm) then return end
	local handle = vim.uv.new_fs_event()
	if not handle then return end
	local ok = pcall(function()
		handle:start(norm, {}, function(err)
			if err then return end
			schedule_debounced_refresh(80)
		end)
	end)
	if ok then
		watchers[norm] = handle
	else
		close_uv_handle(handle)
	end
end
local function sync_watchers()
	local desired = {}
	if M.root then desired[M.root] = true end
	for dir in pairs(M.expanded) do
		if not should_skip_watch_dir(dir) then desired[dir] = true end
	end
	for existing, handle in pairs(watchers) do
		if not desired[existing] then
			close_uv_handle(handle)
			watchers[existing] = nil
		end
	end
	for dir in pairs(desired) do
		watch_directory(dir)
	end
end
local function list_dir_entries(dir)
	local entries = {}
	local handle = vim.uv.fs_scandir(dir)
	if not handle then return entries end
	while true do
		local name, typ = vim.uv.fs_scandir_next(handle)
		if not name then break end
		if M.show_hidden or name:sub(1, 1) ~= "." then
			local full = helpers.join_path(dir, name)
			local st = helpers.stat(full) or vim.uv.fs_lstat(full)
			local is_link = (typ == "link")
			local is_dir = (typ == "directory")
			if is_link and st then
				local target_st = vim.uv.fs_stat(full)
				if target_st then is_dir = (target_st.type == "directory") end
			end
			entries[#entries + 1] = {
				name = name,
				path = full,
				is_dir = is_dir,
				is_link = is_link,
				is_exec = is_executable_file(full, st, is_dir, is_link),
				size = st and st.size or 0,
				mtime = st and st.mtime and st.mtime.sec or 0,
			}
		end
	end
	local sort_by = M.sort_by
	table.sort(entries, function(a, b)
		if a.is_dir ~= b.is_dir then return a.is_dir end -- dirs first
		if sort_by == "time" then
			if a.mtime ~= b.mtime then return a.mtime > b.mtime end
		elseif sort_by == "size" then
			if a.size ~= b.size then return a.size > b.size end
		elseif sort_by == "exten" then
			local ea, eb = a.name:match("%.([^.]+)$") or "", b.name:match("%.([^.]+)$") or ""
			if ea ~= eb then return ea < eb end
		end
		return a.name:lower() < b.name:lower()
	end)
	return entries
end
local function walk(dir, depth, prefix, lines, nodes)
	local entries = list_dir_entries(dir)
	for i, e in ipairs(entries) do
		local is_last = (i == #entries)
		local connector = is_last and "╰─" or "├─"
		local icon
		if e.is_dir then
			icon = M.expanded[clean(e.path)] and "▾ " or "▸ "
		else
			icon = "  "
		end
		local target = e.is_link and (vim.uv.fs_realpath(e.path) or vim.uv.fs_readlink(e.path) or "?") or nil
		local suffix = e.is_link and ("  ➔  " .. target) or (e.is_dir and "/" or "")
		local conn_part = prefix .. connector
		local head = conn_part .. icon
		local start_col = #head
		lines[#lines + 1] = head .. e.name .. suffix
		nodes[#nodes + 1] = {
			path = clean(e.path),
			depth = depth,
			is_dir = e.is_dir,
			is_link = e.is_link,
			is_exec = e.is_exec,
			link_target = target,
			size = e.size,
			mtime = e.mtime,
			name = e.name,
			conn_end_col = #conn_part,
			name_start_col = start_col,
			name_end_col = last_char_byte_col(start_col, e.name),
			raw_name_end_col = start_col + #e.name,
		}
		if e.is_dir and M.expanded[clean(e.path)] then
			local child_prefix = prefix .. (is_last and "  " or "│ ")
			walk(e.path, depth + 1, child_prefix, lines, nodes)
		end
	end
end
local function apply_node_highlights(buf, lines, nodes)
	vim.api.nvim_buf_clear_namespace(buf, M.ns, 0, -1)
	for i, node in ipairs(nodes) do
		local line = lines[i]
		if node and line then
			local row = i - 1
			local name_start = node.name_start_col or 0
			local raw_name_end = node.raw_name_end_col or #line
			if node.conn_end_col and node.conn_end_col > 0 then
				vim.api.nvim_buf_set_extmark(buf, M.ns, row, 0, {
					end_col = node.conn_end_col,
					hl_group = "FileTreeConnector",
				})
			end
			if node.conn_end_col and name_start > node.conn_end_col then
				vim.api.nvim_buf_set_extmark(buf, M.ns, row, node.conn_end_col, {
					end_col = name_start,
					hl_group = "FileTreeArrow",
				})
			end
			local name_hl = "FileTreeFile"
			if node.is_parent then
				name_hl = "FileTreeParent"
			elseif node.is_root then
				name_hl = "FileTreeRoot"
			elseif node.is_link then
				name_hl = "FileTreeLink"
			elseif node.is_dir then
				name_hl = "FileTreeDir"
			elseif node.is_exec then
				name_hl = "FileTreeExec"
			end
			if raw_name_end > name_start then
				vim.api.nvim_buf_set_extmark(buf, M.ns, row, name_start, {
					end_col = raw_name_end,
					hl_group = name_hl,
				})
			end
			if #line > raw_name_end then
				if node.is_link then
					local arrow_prefix = "  ➔  "
					local arrow_end = math.min(#line, raw_name_end + #arrow_prefix)
					if arrow_end > raw_name_end then
						vim.api.nvim_buf_set_extmark(buf, M.ns, row, raw_name_end, {
							end_col = arrow_end,
							hl_group = "FileTreeLinkArrow",
						})
					end
					if #line > arrow_end then
						vim.api.nvim_buf_set_extmark(buf, M.ns, row, arrow_end, {
							end_col = #line,
							hl_group = "FileTreeLinkTarget",
						})
					end
				else
					vim.api.nvim_buf_set_extmark(buf, M.ns, row, raw_name_end, {
						end_col = #line,
						hl_group = "FileTreeSuffix",
					})
				end
			end
		end
	end
end
local function format_size(bytes)
	local n = tonumber(bytes)
	if not n or n < 0 then return "" end
	local units = { "B", "K", "M", "G", "T" }
	local i = 1
	while n >= 1024 and i < #units do
		n = n / 1024
		i = i + 1
	end
	if i == 1 then return string.format("%d%s", n, units[i]) end
	return string.format("%.1f%s", n, units[i])
end
local function format_time(epoch)
	if not epoch or epoch <= 0 then return "" end
	local ok, formatted = pcall(os.date, "%Y-%m-%d %H:%M", epoch)
	return (ok and type(formatted) == "string") and formatted or ""
end
function M.render()
	if not M.buf or not vim.api.nvim_buf_is_valid(M.buf) then return end
	if not M.root then return end
	local lines, nodes = {}, {}
	local parent = dirname(M.root)
	if parent and not path_eq(parent, M.root) then
		lines[#lines + 1] = ".."
		nodes[#nodes + 1] = {
			path = parent, is_dir = true, is_parent = true, name = "..",
			name_start_col = 0, name_end_col = 1, raw_name_end_col = 2,
		}
	end
	local root_name = basename(M.root)
	lines[#lines + 1] = root_name .. "/"
	nodes[#nodes + 1] = {
		path = M.root, is_dir = true, is_root = true, name = root_name,
		name_start_col = 0,
		name_end_col = last_char_byte_col(0, root_name),
		raw_name_end_col = #root_name,
	}
	walk(M.root, 1, "", lines, nodes)
	vim.bo[M.buf].modifiable = true
	vim.api.nvim_buf_set_lines(M.buf, 0, -1, false, lines)
	vim.bo[M.buf].modifiable = false
	vim.bo[M.buf].modified = false
	M.nodes = nodes
	apply_node_highlights(M.buf, lines, nodes)
	local show_meta = (M.sort_by == "size" or M.sort_by == "time")
	for i, node in ipairs(nodes) do
		if node then
			local text = ""
			if node.is_root then
				text = "  " .. M.root
			elseif M.sort_by == "size" and not node.is_dir then
				text = "  " .. format_size(node.size)
			elseif M.sort_by == "time" then
				text = "  " .. format_time(node.mtime)
			end
			if (show_meta or node.is_root) and text ~= "" then
				vim.api.nvim_buf_set_extmark(M.buf, M.ns, i - 1, 0, {
					virt_text = { { text, "Comment" } },
					virt_text_pos = "eol",
				})
			end
		end
	end
end
function M.refresh()
	if is_refreshing then
		pending_refresh = true
		return
	end
	if not M.is_tree_open() then return end
	is_refreshing = true
	pending_refresh = false
	local win = M.is_tree_open()
	local cursor = win and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_cursor(win) or { 1, 0 }
	local ok, err = pcall(M.render)
	if ok and win and vim.api.nvim_win_is_valid(win) then
		local last_line = vim.api.nvim_buf_line_count(M.buf)
		local target_line = math.max(1, math.min(cursor[1], last_line))
		pcall(vim.api.nvim_win_set_cursor, win, { target_line, cursor[2] })
	end
	sync_watchers()
	is_refreshing = false
	if not ok then
		vim.notify("Tree refresh failed: " .. tostring(err), vim.log.levels.WARN)
	elseif pending_refresh then
		pending_refresh = false
		vim.schedule(function()
			if M.is_tree_open() then M.refresh() end
		end)
	end
end
function M.toggle_hidden_files()
	M.show_hidden = not M.show_hidden
	M.refresh()
end
local inline_dir_of
local refresh_current
local function nodes_for_buf(buf)
	buf = buf or vim.api.nvim_get_current_buf()
	if buf == M.buf then return M.nodes end
	return inline_nodes[buf]
end
local function root_for_buf(buf)
	buf = buf or vim.api.nvim_get_current_buf()
	if buf == M.buf then return M.root end
	return inline_dir_of(buf)
end
function M.node_at(lnum, buf)
	buf = buf or vim.api.nvim_get_current_buf()
	lnum = lnum or select(1, M.unpack(vim.api.nvim_win_get_cursor(0)))
	local nodes = nodes_for_buf(buf)
	return nodes and nodes[lnum]
end
function M.get_fullpath_under_cursor(lnum, buf)
	local node = M.node_at(lnum, buf)
	if not node then return root_for_buf(buf) end
	return node.path
end
local function is_protected_path(path, buf)
	return path_eq(clean(path), root_for_buf(buf))
end
local function get_visual_paths(buf)
	buf = buf or vim.api.nvim_get_current_buf()
	local nodes = nodes_for_buf(buf)
	if not nodes then return {} end
	local start_line = vim.fn.line("v")
	local end_line = vim.fn.line(".")
	if start_line > end_line then start_line, end_line = end_line, start_line end
	local paths, seen = {}, {}
	for lnum = start_line, end_line do
		local node = nodes[lnum]
		if node and not node.is_parent and not seen[node.path] and not is_protected_path(node.path, buf) then
			seen[node.path] = true
			paths[#paths + 1] = node.path
		end
	end
	return paths
end
local function exit_visual_mode()
	local mode = vim.api.nvim_get_mode().mode
	if mode == "v" or mode == "V" or mode == "" then
		pcall(vim.api.nvim_feedkeys, "", "n", false)
	end
end
local function drain_typeahead()
	for _ = 1, 100 do
		local c = vim.fn.getchar(0)
		if c == 0 or c == "" then break end
	end
end
function M.toggle_dir_under_cursor()
	local node = M.node_at()
	if not node then
		M.refresh()
		return
	end
	if node.is_parent then
		M.go_up()
		return
	end
	if node.is_root then
		M.refresh()
		return
	end
	if not node.is_dir then return end
	if M.expanded[node.path] then
		M.expanded[node.path] = nil
	else
		M.expanded[node.path] = true
	end
	M.refresh()
end
function M.enter_directory_under_cursor()
	local node = M.node_at()
	local target = node and node.path or M.root
	if not target or not helpers.is_dir(target) then return end
	stop_watchers()
	M.root = helpers.resolve_path(target) or target
	M.expanded = {}
	M.refresh()
end
function M.go_up()
	if not M.root then return end
	local parent = dirname(M.root)
	if not parent or parent == "" or path_eq(parent, M.root) then return end
	M.root = parent
	M.refresh()
end
local function open_in_window(win, path)
	vim.api.nvim_set_current_win(win)
	local ok, err = pcall(vim.cmd, "edit " .. vim.fn.fnameescape(path))
	if not ok then
		vim.notify("Cannot open file: " .. tostring(err), vim.log.levels.WARN)
	end
end
function M.open_under_cursor_split() -- !!
	local node = M.node_at()
	if not node then return end
	if node.is_dir then
		M.toggle_dir_under_cursor()
		return
	end
	local tree_win = vim.api.nvim_get_current_win()
	local right_winnr = vim.fn.winnr("l")
	if right_winnr ~= vim.fn.winnr() then
		local right_winid = vim.fn.win_getid(right_winnr)
		open_in_window(right_winid, node.path)
		return
	end
	vim.cmd("rightbelow vsplit " .. vim.fn.fnameescape(node.path))
	local proportional_width = M.target_width()
	if vim.api.nvim_win_is_valid(tree_win) then
		vim.api.nvim_win_set_width(tree_win, proportional_width)
	end
end
function M.open_under_cursor_only()
	local node = M.node_at()
	if not node then return end
	if node.is_dir then
		M.enter_directory_under_cursor()
		return
	end
	local ok = pcall(vim.cmd, "silent only")
	if not ok or #vim.api.nvim_tabpage_list_wins(0) > 1 then
		vim.notify("Cannot close other windows (unsaved changes).", vim.log.levels.WARN)
		return
	end
	vim.cmd("edit " .. vim.fn.fnameescape(node.path))
end
function M.open_under_cursor_vsplit()
	local node = M.node_at()
	if not node then return end
	if node.is_dir then
		M.toggle_dir_under_cursor()
		return
	end
	local tree_win = vim.api.nvim_get_current_win()
	local was_single = (#vim.api.nvim_tabpage_list_wins(0) == 1)
	vim.cmd("silent botright vsplit " .. vim.fn.fnameescape(node.path))
	if was_single and vim.api.nvim_win_is_valid(tree_win) then
		vim.api.nvim_win_set_width(tree_win, M.target_width())
	end
end
local function validate_relative_subpath(rel_path)
	local cleaned = rel_path:gsub("^[/\\]+", ""):gsub("[/\\]+$", "")
	if cleaned == "" then return false, "Path cannot consist solely of slashes." end
	for seg in cleaned:gmatch("[^/\\]+") do
		local ok, err = helpers.is_valid_filename(seg)
		if not ok then return false, err end
	end
	return true
end
function M.create_entry()
	vim.cmd("echohl Question")
	local f_name = vim.fn.input("Input name (directories must end with / or \\): ", "", "file")
	vim.cmd("echohl None")
	if not f_name or f_name:match("^%s*$") then
		vim.notify("File or directory name must not be empty.", vim.log.levels.WARN)
		return
	end
	local is_dir_req = f_name:match("[/\\]$") ~= nil
	local valid, v_err = validate_relative_subpath(f_name)
	if not valid then
		vim.notify(v_err, vim.log.levels.WARN)
		return
	end
	local buf = vim.api.nvim_get_current_buf()
	local node = M.node_at(nil, buf)
	local directory
	if not node then
		directory = root_for_buf(buf)
	elseif node.is_parent then
		directory = root_for_buf(buf)
	elseif node.is_dir then
		directory = node.path
	else
		directory = dirname(node.path)
	end
	directory = clean(directory) or root_for_buf(buf)
	if not directory then
		vim.notify("Cannot determine target directory.", vim.log.levels.WARN)
		return
	end
	local clean_rel = f_name:gsub("^[/\\]+", ""):gsub("[/\\]+$", "")
	local full_path = clean(helpers.join_path(directory, clean_rel))
	if not full_path or helpers.exists(full_path) then
		vim.notify("File or directory already exists: " .. clean_rel, vim.log.levels.WARN)
		return
	end
	local ok, err = is_dir_req and helpers.mkdir_p(full_path) or helpers.touch(full_path) ---@diagnostic disable-line: unbalanced-assignments
	if not ok then
		vim.notify("Create failed: " .. tostring(err), vim.log.levels.ERROR)
		return
	end
	if is_dir_req then M.expanded[directory] = true end
	refresh_current()
end
function M.delete_under_cursor()
	local buf = vim.api.nvim_get_current_buf()
	local node = M.node_at(nil, buf)
	if not node or node.is_parent or is_protected_path(node.path, buf) then
		vim.notify("Cannot delete the tree root.", vim.log.levels.WARN)
		return
	end
	vim.cmd("echohl Question")
	local confirm = vim.fn.input(("Delete %s? (y/n): "):format(basename(node.path)))
	vim.cmd("echohl None")
	if confirm == "y" then
		if helpers.exists(node.path) then
			local ok, err = helpers.rm_rf(node.path)
			if not ok then
				vim.notify("Delete failed: " .. tostring(err), vim.log.levels.ERROR)
			end
		end
		M.expanded[node.path] = nil
		refresh_current()
	end
end
function M.delete_selected()
	local paths = get_visual_paths()
	if #paths == 0 then
		vim.notify("No deletable items selected.", vim.log.levels.WARN)
		return
	end
	exit_visual_mode()
	vim.schedule(function()
		drain_typeahead()
		vim.cmd("echohl Question")
		local confirm = vim.fn.input(("Delete %d item(s)? (y/n): "):format(#paths))
		vim.cmd("echohl None")
		if confirm ~= "y" then return end
		for _, p in ipairs(paths) do
			if helpers.exists(p) then
				local ok, err = helpers.rm_rf(p)
				if not ok then
					vim.notify("Delete failed: " .. tostring(err), vim.log.levels.ERROR)
				end
			end
			M.expanded[p] = nil
		end
		refresh_current()
	end)
end
function M.rename_entry()
	local buf = vim.api.nvim_get_current_buf()
	local node = M.node_at(nil, buf)
	if not node or node.is_parent or is_protected_path(node.path, buf) then
		vim.notify("Cannot rename the tree root.", vim.log.levels.WARN)
		return
	end
	local old_path = node.path
	local old_name = basename(old_path)
	local directory = dirname(old_path)
	if not directory then
		vim.notify("Cannot determine parent directory.", vim.log.levels.WARN)
		return
	end
	vim.cmd("echohl Question")
	local new_name = vim.fn.input("Rename to: ", old_name, "file")
	vim.cmd("echohl None")
	if not new_name or new_name:match("^%s*$") or new_name == old_name then return end
	local valid, v_err = validate_relative_subpath(new_name)
	if not valid then
		vim.notify(v_err, vim.log.levels.WARN)
		return
	end
	local clean_new = new_name:gsub("^[/\\]+", ""):gsub("[/\\]+$", "")
	local new_path = clean(helpers.join_path(directory, clean_new))
	if not new_path then return end
	if helpers.exists(new_path) then
		vim.notify("Target already exists: " .. clean_new, vim.log.levels.WARN)
		return
	end
	local new_parent = dirname(new_path)
	if new_parent and new_parent ~= "" and not helpers.is_dir(new_parent) then
		helpers.mkdir_p(new_parent)
	end
	local ok, err = vim.uv.fs_rename(old_path, new_path)
	if not ok then
		vim.notify("Rename failed: " .. tostring(err), vim.log.levels.ERROR)
		return
	end
	if M.expanded[old_path] then
		M.expanded[old_path] = nil
		M.expanded[new_path] = true
	end
	refresh_current()
end
function M.yank_under_cursor()
	local buf = vim.api.nvim_get_current_buf()
	local node = M.node_at(nil, buf)
	if not node or node.is_parent or is_protected_path(node.path, buf) then
		vim.notify("Cannot yank the tree root.", vim.log.levels.WARN)
		return
	end
	yanked_paths = { node.path }
	cut_paths = {}
	vim.notify(("Yanked 1 item: %s"):format(basename(node.path)), vim.log.levels.INFO)
end
function M.yank_selected()
	local paths = get_visual_paths()
	if #paths == 0 then
		vim.notify("No yankable items selected.", vim.log.levels.WARN)
		return
	end
	yanked_paths = paths
	cut_paths = {}
	exit_visual_mode()
	vim.notify(("Yanked %d item(s)."):format(#paths), vim.log.levels.INFO)
end
function M.cut_under_cursor()
	local buf = vim.api.nvim_get_current_buf()
	local node = M.node_at(nil, buf)
	if not node or node.is_parent or is_protected_path(node.path, buf) then
		vim.notify("Cannot cut the tree root.", vim.log.levels.WARN)
		return
	end
	cut_paths = { node.path }
	yanked_paths = {}
	vim.notify(("Cut 1 item: %s"):format(basename(node.path)), vim.log.levels.INFO)
end
function M.cut_selected()
	local paths = get_visual_paths()
	if #paths == 0 then
		vim.notify("No cuttable items selected.", vim.log.levels.WARN)
		return
	end
	cut_paths = paths
	yanked_paths = {}
	exit_visual_mode()
	vim.notify(("Cut %d item(s)."):format(#paths), vim.log.levels.INFO)
end
local function filter_nested_paths(paths)
	local result = {}
	for _, p in ipairs(paths) do
		local nested = false
		for _, other in ipairs(paths) do
			if not path_eq(p, other) and is_same_or_descendant(p, other) then
				nested = true
				break
			end
		end
		if not nested then result[#result + 1] = p end
	end
	return result
end
local function copy_entry_recursive(src, dst)
	local src_norm, dst_norm = clean(src), clean(dst)
	if not src_norm or not dst_norm then return false, "Invalid source or destination path." end
	if helpers.exists(dst_norm) then return false, "Target already exists: " .. basename(dst_norm) end
	if helpers.is_dir(src_norm) then
		local src_resolved = clean(helpers.resolve_path(src_norm)) or src_norm
		local dst_parent_resolved = clean(helpers.resolve_path(dirname(dst_norm))) or dst_norm
		if is_same_or_descendant(dst_parent_resolved, src_resolved) then
			return false, "Cannot copy directory into itself: " .. basename(src_norm)
		end
		local ok_dir, dir_err = helpers.mkdir_p(dst_norm)
		if not ok_dir then return false, tostring(dir_err) end
		local handle = vim.uv.fs_scandir(src_norm)
		if not handle then return false, "scandir failed" end
		while true do
			local name = vim.uv.fs_scandir_next(handle)
			if not name then break end
			local ok_child, child_err = copy_entry_recursive(
				helpers.join_path(src_norm, name), helpers.join_path(dst_norm, name))
			if not ok_child then return false, child_err end
		end
		return true
	end
	local parent = dirname(dst_norm)
	if parent and parent ~= "" and not helpers.is_dir(parent) then
		local ok_parent, parent_err = helpers.mkdir_p(parent)
		if not ok_parent then return false, tostring(parent_err) end
	end
	local ok_copy, copy_err = vim.uv.fs_copyfile(src_norm, dst_norm)
	if not ok_copy then return false, tostring(copy_err) end
	return true
end
local function move_entry(src, dst)
	local src_norm, dst_norm = clean(src), clean(dst)
	if not src_norm or not dst_norm then return false, "Invalid source or destination path." end
	if helpers.exists(dst_norm) then return false, "Target already exists: " .. basename(dst_norm) end
	if helpers.is_dir(src_norm) then
		local src_resolved = clean(helpers.resolve_path(src_norm)) or src_norm
		local dst_parent_resolved = clean(helpers.resolve_path(dirname(dst_norm))) or dst_norm
		if is_same_or_descendant(dst_parent_resolved, src_resolved) then
			return false, "Cannot move directory into itself: " .. basename(src_norm)
		end
	end
	local parent = dirname(dst_norm)
	if parent and parent ~= "" and not helpers.is_dir(parent) then
		local ok, err = helpers.mkdir_p(parent)
		if not ok then return false, tostring(err) end
	end
	local ok, rename_err = vim.uv.fs_rename(src_norm, dst_norm)
	if ok then return true end
	local ok_copy, copy_err = copy_entry_recursive(src_norm, dst_norm)
	if not ok_copy then
		return false, ("rename failed (%s), copy failed: %s"):format(tostring(rename_err), tostring(copy_err))
	end
	local ok_rm, rm_err = helpers.rm_rf(src_norm)
	if not ok_rm then return false, "moved but source cleanup failed: " .. tostring(rm_err) end
	return true
end
function M.paste_under_cursor()
	local is_move = #cut_paths > 0
	local paths = is_move and cut_paths or yanked_paths
	if #paths == 0 then
		vim.notify("Nothing to paste.", vim.log.levels.WARN)
		return
	end
	local buf = vim.api.nvim_get_current_buf()
	local node = M.node_at(nil, buf)
	local dest_dir
	if not node then
		dest_dir = root_for_buf(buf)
	elseif node.is_parent then
		dest_dir = root_for_buf(buf)
	elseif node.is_dir then
		dest_dir = node.path
	else
		dest_dir = dirname(node.path)
	end
	dest_dir = clean(dest_dir) or root_for_buf(buf)
	if not dest_dir then
		vim.notify("Cannot determine destination directory.", vim.log.levels.WARN)
		return
	end
	local filtered = is_move and filter_nested_paths(paths) or paths
	local pasted, skipped = 0, 0
	for _, src in ipairs(filtered) do
		if helpers.exists(src) then
			if is_move and path_eq(dirname(src), dest_dir) then
				skipped = skipped + 1
			else
				local dst = helpers.join_path(dest_dir, basename(src))
				local ok, err
				if is_move then ok, err = move_entry(src, dst) else ok, err = copy_entry_recursive(src, dst) end
				if ok then pasted = pasted + 1 else vim.notify("Paste failed: " .. tostring(err), vim.log.levels.WARN) end
			end
		end
	end
	if is_move then cut_paths = {} end
	if pasted > 0 or skipped > 0 then
		local verb = is_move and "Moved" or "Copied"
		local msg = ("%s %d item(s)"):format(verb, pasted)
		if skipped > 0 then msg = msg .. (" - skipped %d already in place"):format(skipped) end
		vim.notify(msg, vim.log.levels.INFO)
		refresh_current()
	end
end
local function format_shell_cmd(template, target_path)
	local norm = clean(target_path) or target_path
	local base = basename(norm)
	local quoted_path = vim.fn.shellescape(norm)
	local quoted_base = vim.fn.shellescape(base)
	local cmd = template
	local had_path_placeholder = false
	if helpers.contains(cmd, "{path}") then
		cmd = helpers.substitute(cmd, "{path}", quoted_path, "g"); had_path_placeholder = true
	end
	if helpers.contains(cmd, "{}") then
		cmd = helpers.substitute(cmd, "{}", quoted_path, "g"); had_path_placeholder = true
	end
	if helpers.contains(cmd, "{name}") then
		cmd = helpers.substitute(cmd, "{name}", quoted_base, "g")
	end
	if not had_path_placeholder then cmd = cmd .. " " .. quoted_path end
	return cmd
end
local function build_shell_argv(full_cmd)
	if M.is_win then return { "cmd.exe", "/c", full_cmd } end
	return { "sh", "-c", full_cmd }
end
local function run_command_on_paths(paths, prompt_text)
	if #paths == 0 then
		vim.notify("No items selected.", vim.log.levels.WARN)
		return
	end
	vim.cmd("echohl Question")
	local cmd_template = vim.fn.input(prompt_text)
	vim.cmd("echohl None")
	if not cmd_template or cmd_template:match("^%s*$") then return end
	local cwd = root_for_buf(nil) or vim.uv.cwd()
	local any_failed = false
	for _, p in ipairs(paths) do
		local full_cmd = format_shell_cmd(cmd_template, p)
		local ok_sys, res = pcall(function()
			return vim.system(build_shell_argv(full_cmd), { cwd = cwd }):wait()
		end)
		if not ok_sys or not res then
			any_failed = true
			vim.notify(("Failed to start command on %s: %s"):format(basename(p), tostring(res)), vim.log.levels.WARN)
		else
			if res.stdout and res.stdout ~= "" then vim.notify(vim.trim(res.stdout), vim.log.levels.INFO) end
			if res.stderr and res.stderr ~= "" then vim.notify(vim.trim(res.stderr), vim.log.levels.WARN) end
			if res.code ~= 0 then
				any_failed = true
				vim.notify(("Command failed (exit %d) on %s"):format(res.code, basename(p)), vim.log.levels.WARN)
			end
		end
	end
	if not any_failed then
		vim.notify(("Applied command to %d item(s)."):format(#paths), vim.log.levels.INFO)
	end
	refresh_current()
end
function M.run_cmd_under_cursor()
	local buf = vim.api.nvim_get_current_buf()
	local node = M.node_at(nil, buf)
	if not node or node.is_parent or is_protected_path(node.path, buf) then
		vim.notify("Cannot run command on the tree root.", vim.log.levels.WARN)
		return
	end
	if not helpers.exists(node.path) then
		vim.notify("Path does not exist: " .. node.path, vim.log.levels.WARN)
		return
	end
	run_command_on_paths({ node.path }, ("Command on %s: "):format(basename(node.path)))
end
function M.run_cmd_selected()
	local paths = get_visual_paths()
	local valid = {}
	for _, p in ipairs(paths) do
		if helpers.exists(p) then valid[#valid + 1] = p end
	end
	exit_visual_mode()
	vim.schedule(function()
		drain_typeahead()
		run_command_on_paths(valid, ("Command on %d item(s): "):format(#valid))
	end)
end
function M.cycle_sort()
	local sort_modes = { name = "time", time = "size", size = "exten", exten = "name" }
	M.sort_by = sort_modes[M.sort_by] or "name"
	vim.g.file_tree_sort_by = M.sort_by
	M.refresh()
end
local function render_inline(buf, dir)
	if not vim.api.nvim_buf_is_valid(buf) then return end
	local lines, nodes = {}, {}
	local parent = dirname(dir)
	if parent and not path_eq(parent, dir) then
		lines[#lines + 1] = ".."
		nodes[#nodes + 1] = {
			path = parent, is_dir = true, is_parent = true, name = "..",
			name_start_col = 0, name_end_col = 1, raw_name_end_col = 2,
		}
	end
	local root_name = basename(dir)
	lines[#lines + 1] = root_name .. "/"
	nodes[#nodes + 1] = {
		path = dir, is_dir = true, is_root = true, name = root_name,
		name_start_col = 0,
		name_end_col = last_char_byte_col(0, root_name),
		raw_name_end_col = #root_name,
	}
	for _, e in ipairs(list_dir_entries(dir)) do
		local target = e.is_link and (vim.uv.fs_realpath(e.path) or vim.uv.fs_readlink(e.path) or "?") or nil
		local suffix = e.is_link and ("  ➔  " .. target) or (e.is_dir and "/" or "")
		local indent = "  "
		local start_col = #indent
		lines[#lines + 1] = indent .. e.name .. suffix
		nodes[#nodes + 1] = {
			path = clean(e.path),
			is_dir = e.is_dir,
			is_link = e.is_link,
			is_exec = e.is_exec,
			link_target = target,
			name = e.name,
			name_start_col = start_col,
			name_end_col = last_char_byte_col(start_col, e.name),
			raw_name_end_col = start_col + #e.name,
		}
	end
	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable = false
	vim.bo[buf].modified = false
	inline_nodes[buf] = nodes
	apply_node_highlights(buf, lines, nodes)
end
local function take_over_directory_buffer(buf, dir)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].swapfile = false
	vim.bo[buf].buflisted = false
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].filetype = "filetree_inline"
	render_inline(buf, dir)
end
inline_dir_of = function(buf)
	local name = vim.api.nvim_buf_get_name(buf)
	return clean(name)
end
refresh_current = function()
	local buf = vim.api.nvim_get_current_buf()
	if buf == M.buf then
		M.refresh()
	elseif inline_nodes[buf] then
		M.inline_refresh(buf)
	end
end
function M.inline_open_under_cursor(buf) -- !!
	local lnum = select(1, M.unpack(vim.api.nvim_win_get_cursor(0)))
	local node = inline_nodes[buf] and inline_nodes[buf][lnum]
	if not node then return end
	local cwd = helpers.resolve_cwd(buf)
	if node.path == cwd then return end
	vim.cmd("edit " .. vim.fn.fnameescape(node.path))
end
function M.inline_go_up(buf)
	local dir = inline_dir_of(buf)
	if not dir then return end
	local parent = dirname(dir)
	if not parent or path_eq(parent, dir) then return end
	vim.cmd("edit " .. vim.fn.fnameescape(parent))
end
function M.inline_toggle_hidden(buf)
	M.show_hidden = not M.show_hidden
	local dir = inline_dir_of(buf)
	if dir then render_inline(buf, dir) end
end
function M.inline_refresh(buf)
	local dir = inline_dir_of(buf)
	if dir then render_inline(buf, dir) end
end
local function ensure_buffer()
	if M.buf and vim.api.nvim_buf_is_valid(M.buf) then
		return M.buf
	end
	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "hide"
	vim.bo[buf].swapfile = false
	vim.bo[buf].filetype = "filetree"
	pcall(vim.api.nvim_buf_set_name, buf, BUF_NAME)
	M.buf = buf
	return buf
end
function M.open_file_tree()
	local win = M.is_tree_open()
	if win then
		vim.api.nvim_set_current_win(win)
		sync_watchers()
		return
	end
	local cur_buf_name = vim.api.nvim_buf_get_name(0)
	local raw_start = (cur_buf_name ~= "" and helpers.exists(cur_buf_name))
		and (helpers.is_dir(cur_buf_name) and cur_buf_name or dirname(cur_buf_name))
		or vim.uv.cwd()
		or vim.uv.os_homedir()
		or "."
	local start_dir = clean(raw_start) or "."
	start_dir = helpers.resolve_path(start_dir) or start_dir
	if not path_eq(start_dir, M.root) then
		M.root = start_dir
		M.expanded = {}
	end
	local buf = ensure_buffer()
	vim.cmd("topleft vsplit")
	local tree_win = vim.api.nvim_get_current_win()
	vim.api.nvim_win_set_buf(tree_win, buf)
	vim.api.nvim_win_set_width(tree_win, M.target_width())
	vim.wo[tree_win].number = false
	vim.wo[tree_win].relativenumber = false
	vim.wo[tree_win].wrap = false
	vim.wo[tree_win].signcolumn = "no"
	vim.wo[tree_win].cursorline = true
	M.render()
	M.lock_width(tree_win)
	sync_watchers()
end
local function clamp_explorer_cursor(buf)
	local nodes = nodes_for_buf(buf)
	if not nodes then return end
	local win = vim.api.nvim_get_current_win()
	if not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_buf(win) ~= buf then
		return
	end
	local cursor = vim.api.nvim_win_get_cursor(win)
	local lnum, col = cursor[1], cursor[2]
	local node = nodes[lnum]
	if not node then return end
	local min_col = node.name_start_col or 0
	local max_col = math.max(min_col, node.name_end_col or min_col)
	if col < min_col then
		pcall(vim.api.nvim_win_set_cursor, win, { lnum, min_col })
	elseif col > max_col then
		pcall(vim.api.nvim_win_set_cursor, win, { lnum, max_col })
	end
end
function M.setup()
	vim.g.file_tree_sort_by = M.sort_by
	setup_highlights()
	local augroup = vim.api.nvim_create_augroup("FileTreeOwn", { clear = true })
	vim.api.nvim_create_autocmd({ "ColorScheme", "VimEnter" }, {
		group = augroup,
		callback = setup_highlights,
	})
	vim.api.nvim_create_autocmd("FileType", {
		group = augroup,
		pattern = "filetree",
		callback = function(ev)
			local opts = { buffer = ev.buf, silent = true }
			vim.keymap.set("n", "<CR>", M.open_under_cursor_split, opts)
			vim.keymap.set("n", "<Leader><CR>", M.open_under_cursor_only, opts)
			vim.keymap.set("n", "<Leader>s<CR>", M.open_under_cursor_vsplit, opts)
			vim.keymap.set("n", "o", M.toggle_dir_under_cursor, opts)
			vim.keymap.set("n", "%", M.create_entry, opts)
			vim.keymap.set("n", "r", M.rename_entry, opts)
			vim.keymap.set("n", "d", M.delete_under_cursor, opts)
			vim.keymap.set("v", "d", M.delete_selected, opts)
			vim.keymap.set("n", "y", M.yank_under_cursor, opts)
			vim.keymap.set("v", "y", M.yank_selected, opts)
			vim.keymap.set("n", "x", M.cut_under_cursor, opts)
			vim.keymap.set("v", "x", M.cut_selected, opts)
			vim.keymap.set("n", "p", M.paste_under_cursor, opts)
			vim.keymap.set("n", "!", M.run_cmd_under_cursor, opts)
			vim.keymap.set("v", "!", M.run_cmd_selected, opts)
			vim.keymap.set("n", "i", M.toggle_hidden_files, opts)
			vim.keymap.set("n", "s", M.cycle_sort, opts)
			vim.keymap.set("n", "R", M.refresh, opts)
			vim.keymap.set("n", "<C-l>", "<C-w>l", opts)
			vim.keymap.set("n", "<C-h>", "<C-w>h", opts)
			vim.keymap.set("n", "<C-k>", "<C-w>k", opts)
			vim.keymap.set("n", "<C-j>", "<C-w>j", opts)
		end,
	})
	vim.api.nvim_create_autocmd("FileType", {
		group = augroup,
		pattern = "filetree_inline",
		callback = function(ev)
			local opts = { buffer = ev.buf, silent = true }
			vim.keymap.set("n", "<CR>", function() M.inline_open_under_cursor(ev.buf) end, opts)
			vim.keymap.set("n", "-", function() M.inline_go_up(ev.buf) end, opts)
			vim.keymap.set("n", "i", function() M.inline_toggle_hidden(ev.buf) end, opts)
			vim.keymap.set("n", "R", function() M.inline_refresh(ev.buf) end, opts)
			vim.keymap.set("n", "%", M.create_entry, opts)
			vim.keymap.set("n", "r", M.rename_entry, opts)
			vim.keymap.set("n", "d", M.delete_under_cursor, opts)
			vim.keymap.set("v", "d", M.delete_selected, opts)
			vim.keymap.set("n", "y", M.yank_under_cursor, opts)
			vim.keymap.set("v", "y", M.yank_selected, opts)
			vim.keymap.set("n", "x", M.cut_under_cursor, opts)
			vim.keymap.set("v", "x", M.cut_selected, opts)
			vim.keymap.set("n", "p", M.paste_under_cursor, opts)
			vim.keymap.set("n", "!", M.run_cmd_under_cursor, opts)
			vim.keymap.set("v", "!", M.run_cmd_selected, opts)
		end,
	})
	vim.api.nvim_create_autocmd("BufEnter", {
		group = augroup,
		pattern = "*",
		callback = function(args)
			local buf = args.buf
			if buf == M.buf then return end
			if vim.bo[buf].filetype == "filetree_inline" then return end
			local name = vim.api.nvim_buf_get_name(buf)
			if name == "" or vim.fn.isdirectory(name) ~= 1 then return end
			local full = clean(helpers.resolve_path(name)) or clean(name)
			if not full then return end
			pcall(vim.api.nvim_buf_set_name, buf, full)
			take_over_directory_buffer(buf, full)
		end,
	})
	vim.api.nvim_create_autocmd({ "CursorMoved", "BufWinEnter" }, {
		group = augroup,
		callback = function(args)
			clamp_explorer_cursor(args.buf)
		end,
	})
	vim.api.nvim_create_autocmd("BufWipeout", {
		group = augroup,
		callback = function(ev)
			if ev.buf == M.buf then
				stop_watchers()
				M.buf = nil
			end
			inline_nodes[ev.buf] = nil
		end,
	})
	vim.api.nvim_create_autocmd("VimLeavePre", { group = augroup, callback = stop_watchers })
	vim.api.nvim_create_autocmd("FocusGained", {
		group = augroup,
		callback = function()
			if M.is_tree_open() then schedule_debounced_refresh(50) end
		end,
	})
	vim.api.nvim_create_autocmd({ "WinResized", "VimResized" }, {
		group = augroup,
		callback = function() M.lock_width() end,
	})
	vim.api.nvim_create_user_command("FileTree", M.open_file_tree, {})
end

return M
