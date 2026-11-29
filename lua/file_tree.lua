local Helpers = require("helpers")
local M = {
	cr_orig = nil,
	x_orig = nil,
	ns = vim.api.nvim_create_namespace("netrw_connectors"),
	has_inline = vim.fn.has("nvim-0.10") == 1,
}

local is_win = Helpers.is_windows_host()
local yanked_paths = {}
local cut_paths = {}
local watchers = {}
local refresh_timer = nil
local is_refreshing = false
local pending_refresh = false
vim.g.netrw_liststyle = 3
vim.g.netrw_banner = 0
vim.g.netrw_keepdir = 0
vim.g.netrw_browse_split = 4
vim.g.netrw_sort_by = "name"
vim.g.netrw_hide = 1
if not vim.g.netrw_list_hide or vim.g.netrw_list_hide == "" then
	vim.g.netrw_list_hide = [[\%(^\|\s\)\.\S\+]]
end
vim.g.netrw_localrmdir = is_win and "rmdir /s /q" or "rm -rf"
local function clean_target_path(raw_path)
	if type(raw_path) ~= "string" or raw_path == "" then return nil end
	local norm = Helpers.norm_path(raw_path)
	if not norm or norm == "" then return nil end
	return norm
end
local function path_eq(a, b)
	if not a or not b then return false end
	if is_win then
		return a:lower() == b:lower()
	end
	return a == b
end
local function is_same_or_descendant(candidate, ancestor)
	if not candidate or not ancestor then return false end
	if is_win then
		candidate = candidate:lower()
		ancestor = ancestor:lower()
	end
	if candidate == ancestor then return true end
	local prefix = ancestor:match("^/+$") and "/" or (ancestor .. "/")
	return candidate:sub(1, #prefix) == prefix
end
local function exit_visual_mode()
	local mode = vim.api.nvim_get_mode().mode
	if mode == "v" or mode == "V" or mode == "\22" then
		pcall(vim.api.nvim_feedkeys, "\x1b", "n", false)
	end
end
local function drain_typeahead()
	for _ = 1, 100 do
		local c = vim.fn.getchar(0)
		if c == 0 or c == "" then break end
	end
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
local function validate_relative_subpath(rel_path)
	local cleaned = rel_path:gsub("^[/\\]+", ""):gsub("[/\\]+$", "")
	if cleaned == "" then
		return false, "Path cannot consist solely of slashes."
	end
	for seg in cleaned:gmatch("[^/\\]+") do
		local ok, err = Helpers.is_valid_filename(seg)
		if not ok then
			return false, err
		end
	end
	return true
end
function M.is_tree_open()
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		local buf = vim.api.nvim_win_get_buf(win)
		if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].filetype == "netrw" then
			return win
		end
	end
	return nil
end
function M.turn_off_banner(netrw_win)
	if vim.g.netrw_banner == 0 then return end
	vim.g.netrw_banner = 0
	if not netrw_win or not vim.api.nvim_win_is_valid(netrw_win) then return end
	local buf = vim.api.nvim_win_get_buf(netrw_win)
	if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].filetype == "netrw" then
		vim.api.nvim_win_call(netrw_win, function()
			pcall(vim.fn["netrw#Explore"], 0, false, 0, "")
		end)
	end
end
function M.get_root()
	local raw = vim.w.netrw_treetop or vim.b.netrw_curdir
	local cleaned = clean_target_path(raw)
	if cleaned then
		return Helpers.resolve_path(cleaned) or cleaned
	end
	return nil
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
	local base = vim.fs.basename(dir_path)
	if not base then return false end
	local lower = is_win and base:lower() or base
	return lower == ".git" or lower == "node_modules" or lower == ".cache"
end
local function watch_directory(dir_path)
	local norm = clean_target_path(dir_path)
	if not norm or norm == "" or watchers[norm] or should_skip_watch_dir(norm) then return end
	if not Helpers.is_dir(norm) then return end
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
local function collect_watched_dirs(buf)
	local dirs = {}
	local root = M.get_root()
	if root then
		dirs[#dirs + 1] = root
	end
	if buf and vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].filetype == "netrw" then
		local line_count = vim.api.nvim_buf_line_count(buf)
		for lnum = 1, line_count do
			local line = table.concat(vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false))
			local p = clean_target_path(M.get_fullpath_under_cursor(lnum, false))
			if p and Helpers.is_dir(p) and (line:match("/%s*$") or line:match("/%s+%-+>") or lnum == 1) then
				dirs[#dirs + 1] = p
			end
		end
	end
	return dirs
end
local function sync_watchers(buf)
	local desired = {}
	for _, d in ipairs(collect_watched_dirs(buf)) do
		local norm = clean_target_path(d)
		if norm and not should_skip_watch_dir(norm) then
			desired[norm] = true
		end
	end
	for existing, handle in pairs(watchers) do
		if not desired[existing] then
			close_uv_handle(handle)
			watchers[existing] = nil
		end
	end
	for norm in pairs(desired) do
		watch_directory(norm)
	end
end
local function parse_tree_line(line)
	local depth_str = "| "
	local classify = (vim.g.netrw_classify == nil or vim.g.netrw_classify ~= 0)
	local d = 0
	local rest = line
	while rest:sub(1, #depth_str) == depth_str do
		d = d + 1
		rest = rest:sub(#depth_str + 1)
	end
	rest = rest:gsub("%s*%-+>.*$", "")
	if classify then
		rest = rest:gsub("[/@%*=|]%s*$", "")
	end
	return d, rest
end
local function is_line_expanded(buf, lnum)
	local line_count = vim.api.nvim_buf_line_count(buf)
	if lnum < 1 or lnum >= line_count then
		return false
	end
	local line = table.concat(vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false))
	local next_line = table.concat(vim.api.nvim_buf_get_lines(buf, lnum, lnum + 1, false))
	local cur_depth = select(1, parse_tree_line(line))
	local next_depth = select(1, parse_tree_line(next_line))
	return next_depth > cur_depth
end
local function collect_expanded_paths(buf, root)
	local expanded = {}
	if not buf or not vim.api.nvim_buf_is_valid(buf) or not root then
		return expanded
	end
	local line_count = vim.api.nvim_buf_line_count(buf)
	for lnum = 1, line_count - 1 do
		if is_line_expanded(buf, lnum) then
			local full = clean_target_path(M.get_fullpath_under_cursor(lnum, false))
			if full and Helpers.is_dir(full) then
				expanded[#expanded + 1] = full
			end
		end
	end
	return expanded
end
local function cleanup_spurious_empty_wins(tree_win)
	for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		if w ~= tree_win and vim.api.nvim_win_is_valid(w) then
			local b = vim.api.nvim_win_get_buf(w)
			if vim.api.nvim_buf_is_valid(b) then
				local name = vim.api.nvim_buf_get_name(b)
				local ft = vim.bo[b].filetype
				local bt = vim.bo[b].buftype
				local lines = vim.api.nvim_buf_get_lines(b, 0, -1, false)
				local empty_unnamed = (name == "" and ft == "" and bt == "" and #lines == 1 and lines[1] == "")
				if empty_unnamed and #vim.api.nvim_tabpage_list_wins(0) > 1 then
					pcall(vim.api.nvim_win_close, w, true)
				end
			end
		end
	end
end
local function clear_netrw_window_vars(win)
	if not win or not vim.api.nvim_win_is_valid(win) then return end
	for k in pairs(vim.fn.getwinvar(win, "")) do
		if type(k) == "string" and k:match("^netrw_") then
			pcall(vim.api.nvim_win_del_var, win, k)
		end
	end
end
local function wipe_netrw_buffers(keep_buf)
	for _, b in ipairs(vim.api.nvim_list_bufs()) do
		if b ~= keep_buf and vim.api.nvim_buf_is_valid(b) and vim.bo[b].filetype == "netrw" then
			pcall(vim.api.nvim_buf_delete, b, { force = true })
		end
	end
end
local function trigger_toggle_sync(tree_win)
	if not tree_win or not vim.api.nvim_win_is_valid(tree_win) then return end
	local wins_before = {}
	for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		wins_before[w] = true
	end
	vim.api.nvim_win_call(tree_win, function()
		if M.cr_orig and type(M.cr_orig.callback) == "function" then ---@diagnostic disable-line: undefined-field
			pcall(M.cr_orig.callback) ---@diagnostic disable-line: undefined-field
		elseif M.cr_orig and type(M.cr_orig.rhs) == "string" and M.cr_orig.rhs ~= "" then ---@diagnostic disable-line: undefined-field
			local keys = vim.api.nvim_replace_termcodes(M.cr_orig.rhs, true, false, true) ---@diagnostic disable-line: undefined-field
			local cmd = (M.cr_orig.noremap == 1) and "normal! " or "normal " ---@diagnostic disable-line: undefined-field
			pcall(vim.cmd, cmd .. keys)
		else
			local keys = vim.api.nvim_replace_termcodes("<Plug>NetrwLocalBrowseCheck", true, false, true)
			pcall(vim.cmd, "normal " .. keys)
		end
	end)
	for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		if not wins_before[w] and w ~= tree_win and vim.api.nvim_win_is_valid(w) then
			pcall(vim.api.nvim_win_close, w, true)
		end
	end
	cleanup_spurious_empty_wins(tree_win)
	if vim.api.nvim_win_is_valid(tree_win) then
		pcall(vim.api.nvim_set_current_win, tree_win)
	end
end
local function reopen_expanded_dirs(tree_win, buf, target_paths)
	if not target_paths or #target_paths == 0 then return end
	local sorted = {}
	for _, p in ipairs(target_paths) do
		local norm = clean_target_path(p)
		if norm and Helpers.is_dir(norm) then
			sorted[#sorted + 1] = norm
		end
	end
	table.sort(sorted, function(a, b) return #a < #b end)
	for _, target in ipairs(sorted) do
		buf = vim.api.nvim_win_get_buf(tree_win)
		local line_count = vim.api.nvim_buf_line_count(buf)
		for lnum = 2, line_count do
			local full = clean_target_path(M.get_fullpath_under_cursor(lnum, false))
			if full and path_eq(full, target) then
				if not is_line_expanded(buf, lnum) then
					pcall(vim.api.nvim_win_set_cursor, tree_win, { lnum, 0 })
					trigger_toggle_sync(tree_win)
				end
				break
			end
		end
	end
end
function M.refresh(target_dir)
	if is_refreshing then
		pending_refresh = true
		return
	end
	local tree_win = M.is_tree_open()
	if not tree_win then
		local cur_win = vim.api.nvim_get_current_win()
		if cur_win and vim.api.nvim_win_is_valid(cur_win) then
			local cur_buf = vim.api.nvim_win_get_buf(cur_win)
			if vim.api.nvim_buf_is_valid(cur_buf) and vim.bo[cur_buf].filetype == "netrw" then
				tree_win = cur_win
			end
		end
	end
	if not tree_win or not vim.api.nvim_win_is_valid(tree_win) then return end
	is_refreshing = true
	pending_refresh = false
	local ok, err = pcall(function()
		vim.api.nvim_win_call(tree_win, function()
			local buf = vim.api.nvim_win_get_buf(tree_win)
			local raw_root = target_dir or vim.w.netrw_treetop or vim.b.netrw_curdir
			local root = clean_target_path(raw_root)
			if root then
				root = Helpers.resolve_path(root) or root
			end
			if not root or root == "" then return end
			local cursor = vim.api.nvim_win_get_cursor(tree_win)
			local saved_line, saved_col = cursor[1], cursor[2]
			local prev_expanded = collect_expanded_paths(buf, root)
			local orig_fastbrowse = vim.g.netrw_fastbrowse
			vim.g.netrw_fastbrowse = 0
			clear_netrw_window_vars(tree_win)
			wipe_netrw_buffers(buf)
			vim.w.netrw_treetop = root
			vim.b.netrw_curdir = root
			pcall(vim.fn["netrw#Explore"], 0, false, 0, root)
			buf = vim.api.nvim_win_get_buf(tree_win)
			reopen_expanded_dirs(tree_win, buf, prev_expanded)
			vim.g.netrw_fastbrowse = orig_fastbrowse
			cleanup_spurious_empty_wins(tree_win)
			buf = vim.api.nvim_win_get_buf(tree_win)
			local last_line = vim.api.nvim_buf_line_count(buf)
			local target_line = math.max(1, math.min(saved_line, last_line))
			pcall(vim.api.nvim_win_set_cursor, tree_win, { target_line, saved_col })
			sync_watchers(buf)
		end)
	end)
	is_refreshing = false
	if not ok then
		vim.notify("Refresh failed: " .. tostring(err), vim.log.levels.WARN)
	elseif pending_refresh then
		pending_refresh = false
		vim.schedule(function()
			if M.is_tree_open() then
				M.refresh()
			end
		end)
	end
end
function M.toggle_hidden_files()
	if not vim.g.netrw_list_hide or vim.g.netrw_list_hide == "" then
		vim.g.netrw_list_hide = [[\%(^\|\s\)\.\S\+]]
	end
	vim.g.netrw_hide = (vim.g.netrw_hide == 1) and 0 or 1
	M.refresh()
end
function M.get_fullpath_under_cursor(target_lnum, resolve)
	if resolve == nil then resolve = true end
	local base_dir = M.get_root()
	if not base_dir then return nil end
	local depth_str = "| "
	local classify = (vim.g.netrw_classify == nil or vim.g.netrw_classify ~= 0)
	local function depth_and_name(line)
		local d = 0
		local rest = line
		while rest:sub(1, #depth_str) == depth_str do
			d = d + 1
			rest = rest:sub(#depth_str + 1)
		end
		rest = rest:gsub("%s*%-+>.*$", "")
		if classify then
			rest = rest:gsub("[/@%*=|]%s*$", "")
		end
		return d, rest
	end
	local lnum = target_lnum or select(1, Helpers.unpack(vim.api.nvim_win_get_cursor(0)))
	local line_str = table.concat(vim.api.nvim_buf_get_lines(0, lnum - 1, lnum, false))
	local cur_depth, name = depth_and_name(line_str)
	local raw_path
	if name == ".." then
		raw_path = Helpers.join_path(base_dir, "..")
	elseif name == "" or cur_depth == 0 then
		raw_path = base_dir
	else
		local parts = { name }
		local want_depth = cur_depth
		while want_depth > 1 and lnum > 1 do
			lnum = lnum - 1
			local prev_line = table.concat(vim.api.nvim_buf_get_lines(0, lnum - 1, lnum, false))
			local d, n = depth_and_name(prev_line)
			if d < want_depth and d > 0 then
				table.insert(parts, 1, n)
				want_depth = d
			end
		end
		raw_path = Helpers.join_path(base_dir, table.concat(parts, "/"))
	end
	return resolve and clean_target_path(Helpers.resolve_path(raw_path)) or clean_target_path(raw_path)
end
local function is_protected_path(path)
	local root = M.get_root()
	local norm_p = clean_target_path(path)
	if not norm_p or not root then return true end
	local parent = clean_target_path(Helpers.join_path(root, ".."))
	local res_p = clean_target_path(Helpers.resolve_path(norm_p))
	local res_root = clean_target_path(Helpers.resolve_path(root))
	return path_eq(norm_p, root)
		or (parent ~= nil and path_eq(norm_p, parent))
		or (res_p ~= nil and res_root ~= nil and path_eq(res_p, res_root))
end
local function get_visual_paths()
	local start_line = vim.fn.line("v")
	local end_line = vim.fn.line(".")
	if start_line > end_line then start_line, end_line = end_line, start_line end
	local paths = {}
	local seen = {}
	for lnum = start_line, end_line do
		local p = clean_target_path(M.get_fullpath_under_cursor(lnum, false))
		if p and not seen[p] and not is_protected_path(p) then
			seen[p] = true
			paths[#paths + 1] = p
		end
	end
	return paths
end
local function format_shell_cmd(template, target_path)
	local norm = clean_target_path(target_path) or target_path
	local base = vim.fs.basename(norm) or norm
	local quoted_path = vim.fn.shellescape(norm)
	local quoted_base = vim.fn.shellescape(base)
	local cmd = template
	local had_path_placeholder = false
	if Helpers.contains(cmd, "{path}") then
		cmd = Helpers.substitute(cmd, "{path}", quoted_path, "g")
		had_path_placeholder = true
	end
	if Helpers.contains(cmd, "{}") then
		cmd = Helpers.substitute(cmd, "{}", quoted_path, "g")
		had_path_placeholder = true
	end
	if Helpers.contains(cmd, "{name}") then
		cmd = Helpers.substitute(cmd, "{name}", quoted_base, "g")
	end
	if not had_path_placeholder then
		cmd = cmd .. " " .. quoted_path
	end
	return cmd
end
local function build_shell_argv(full_cmd)
	if is_win then
		return { "cmd.exe", "/c", full_cmd }
	end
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
	local cwd = M.get_root() or vim.uv.cwd()
	local any_failed = false
	for _, p in ipairs(paths) do
		local full_cmd = format_shell_cmd(cmd_template, p)
		local ok_sys, res = pcall(function()
			return vim.system(build_shell_argv(full_cmd), { cwd = cwd }):wait()
		end)
		if not ok_sys or not res then
			any_failed = true
			vim.notify(("Failed to start command on %s: %s"):format(vim.fs.basename(p), tostring(res)), vim.log.levels.WARN)
		else
			if res.stdout and res.stdout ~= "" then
				vim.notify(vim.trim(res.stdout), vim.log.levels.INFO)
			end
			if res.stderr and res.stderr ~= "" then
				vim.notify(vim.trim(res.stderr), vim.log.levels.WARN)
			end
			if res.code ~= 0 then
				any_failed = true
				vim.notify(("Command failed (exit %d) on %s"):format(res.code, vim.fs.basename(p)), vim.log.levels.WARN)
			end
		end
	end
	if not any_failed then
		vim.notify(("Applied command to %d item(s)."):format(#paths), vim.log.levels.INFO)
	end
	M.refresh()
end
function M.run_cmd_under_cursor()
	local path = clean_target_path(M.get_fullpath_under_cursor(nil, false))
	if not path or is_protected_path(path) then
		vim.notify("Cannot run command on tree root or parent directory.", vim.log.levels.WARN)
		return
	end
	if not Helpers.exists(path) then
		vim.notify("Path does not exist: " .. path, vim.log.levels.WARN)
		return
	end
	run_command_on_paths({ path }, ("Command on %s: "):format(vim.fs.basename(path)))
end
function M.run_cmd_selected()
	local paths = get_visual_paths()
	local valid = {}
	for _, p in ipairs(paths) do
		if Helpers.exists(p) then
			valid[#valid + 1] = p
		end
	end
	exit_visual_mode()
	vim.schedule(function()
		drain_typeahead()
		run_command_on_paths(valid, ("Command on %d item(s): "):format(#valid))
	end)
end
local function copy_entry_recursive(src, dst)
	local src_norm = clean_target_path(src)
	local dst_norm = clean_target_path(dst)
	if not src_norm or not dst_norm then
		return false, "Invalid source or destination path."
	end
	if Helpers.exists(dst_norm) then
		return false, "Target already exists: " .. vim.fs.basename(dst_norm)
	end
	if Helpers.is_dir(src_norm) then
		local src_resolved = clean_target_path(Helpers.resolve_path(src_norm)) or src_norm
		local dst_parent_resolved = clean_target_path(Helpers.resolve_path(vim.fs.dirname(dst_norm))) or dst_norm
		if is_same_or_descendant(dst_parent_resolved, src_resolved) then
			return false, "Cannot copy directory into itself: " .. vim.fs.basename(src_norm)
		end
		local ok_dir, dir_err = Helpers.mkdir_p(dst_norm)
		if not ok_dir then
			return false, tostring(dir_err)
		end
		local handle, scan_err = vim.uv.fs_scandir(src_norm)
		if not handle then
			return false, tostring(scan_err)
		end
		while true do
			local name = vim.uv.fs_scandir_next(handle)
			if not name then break end
			local ok_child, child_err = copy_entry_recursive(
				Helpers.join_path(src_norm, name),
				Helpers.join_path(dst_norm, name)
			)
			if not ok_child then
				return false, child_err
			end
		end
		return true
	end
	local parent = clean_target_path(vim.fs.dirname(dst_norm))
	if parent and parent ~= "" and not Helpers.is_dir(parent) then
		local ok_parent, parent_err = Helpers.mkdir_p(parent)
		if not ok_parent then
			return false, tostring(parent_err)
		end
	end
	local ok_copy, copy_err = vim.uv.fs_copyfile(src_norm, dst_norm)
	if not ok_copy then
		return false, tostring(copy_err)
	end
	return true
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
local function move_entry(src, dst)
	local src_norm = clean_target_path(src)
	local dst_norm = clean_target_path(dst)
	if not src_norm or not dst_norm then
		return false, "Invalid source or destination path."
	end
	if Helpers.exists(dst_norm) then
		return false, "Target already exists: " .. vim.fs.basename(dst_norm)
	end
	if Helpers.is_dir(src_norm) then
		local src_resolved = clean_target_path(Helpers.resolve_path(src_norm)) or src_norm
		local dst_parent_resolved = clean_target_path(Helpers.resolve_path(vim.fs.dirname(dst_norm))) or dst_norm
		if is_same_or_descendant(dst_parent_resolved, src_resolved) then
			return false, "Cannot move directory into itself: " .. vim.fs.basename(src_norm)
		end
	end
	local parent = clean_target_path(vim.fs.dirname(dst_norm))
	if parent and parent ~= "" and not Helpers.is_dir(parent) then
		local ok, err = Helpers.mkdir_p(parent)
		if not ok then return false, tostring(err) end
	end
	local ok, rename_err = vim.uv.fs_rename(src_norm, dst_norm)
	if ok then return true end
	local ok_copy, copy_err = copy_entry_recursive(src_norm, dst_norm)
	if not ok_copy then
		return false, ("rename failed (%s), copy failed: %s"):format(tostring(rename_err), tostring(copy_err))
	end
	local ok_rm, rm_err = Helpers.rm_rf(src_norm)
	if not ok_rm then
		return false, "moved but source cleanup failed: " .. tostring(rm_err)
	end
	return true
end
function M.yank_under_cursor()
	local path = clean_target_path(M.get_fullpath_under_cursor(nil, false))
	if not path or is_protected_path(path) then
		vim.notify("Cannot yank tree root or parent directory.", vim.log.levels.WARN)
		return
	end
	if not Helpers.exists(path) then
		vim.notify("Path does not exist: " .. path, vim.log.levels.WARN)
		return
	end
	yanked_paths = { path }
	cut_paths = {}
	vim.notify(("Yanked 1 item: %s"):format(vim.fs.basename(path)), vim.log.levels.INFO)
end
function M.yank_selected()
	local paths = get_visual_paths()
	if #paths == 0 then
		vim.notify("No yankable items selected.", vim.log.levels.WARN)
		return
	end
	local valid = {}
	for _, p in ipairs(paths) do
		if Helpers.exists(p) then
			valid[#valid + 1] = p
		end
	end
	if #valid == 0 then
		vim.notify("No existing items selected.", vim.log.levels.WARN)
		return
	end
	yanked_paths = valid
	cut_paths = {}
	exit_visual_mode()
	vim.notify(("Yanked %d item(s)."):format(#valid), vim.log.levels.INFO)
end
function M.cut_under_cursor()
	local path = clean_target_path(M.get_fullpath_under_cursor(nil, false))
	if not path or is_protected_path(path) then
		vim.notify("Cannot cut tree root or parent directory.", vim.log.levels.WARN)
		return
	end
	if not Helpers.exists(path) then
		vim.notify("Path does not exist: " .. path, vim.log.levels.WARN)
		return
	end
	cut_paths = { path }
	yanked_paths = {}
	vim.notify(("Cut 1 item: %s"):format(vim.fs.basename(path)), vim.log.levels.INFO)
end
function M.cut_selected()
	local paths = get_visual_paths()
	if #paths == 0 then
		vim.notify("No cuttable items selected.", vim.log.levels.WARN)
		return
	end
	local valid = {}
	for _, p in ipairs(paths) do
		if Helpers.exists(p) then
			valid[#valid + 1] = p
		end
	end
	if #valid == 0 then
		vim.notify("No existing items selected.", vim.log.levels.WARN)
		return
	end
	cut_paths = valid
	yanked_paths = {}
	exit_visual_mode()
	vim.notify(("Cut %d item(s)."):format(#valid), vim.log.levels.INFO)
end
function M.paste_under_cursor()
	local is_move = #cut_paths > 0
	local paths = is_move and cut_paths or yanked_paths
	if #paths == 0 then
		vim.notify("Nothing to paste.", vim.log.levels.WARN)
		return
	end
	local dest_dir
	local row = select(1, Helpers.unpack(vim.api.nvim_win_get_cursor(0)))
	if row == 1 then
		dest_dir = M.get_root()
	else
		local target = clean_target_path(M.get_fullpath_under_cursor(nil, false))
		if target and vim.fs.basename(target) == ".." then
			dest_dir = clean_target_path(vim.fs.dirname(Helpers.resolve_path(target)))
		elseif target and Helpers.is_dir(target) then
			dest_dir = target
		elseif target then
			dest_dir = clean_target_path(vim.fs.dirname(target))
		else
			dest_dir = M.get_root()
		end
	end
	if not dest_dir or dest_dir == "" then
		vim.notify("Cannot determine destination directory.", vim.log.levels.WARN)
		return
	end
	local filtered = is_move and filter_nested_paths(paths) or paths
	local pasted, skipped = 0, 0
	for _, src in ipairs(filtered) do
		if Helpers.exists(src) then
			if is_move and path_eq(clean_target_path(vim.fs.dirname(src)), dest_dir) then
				skipped = skipped + 1
			else
				local dst = Helpers.join_path(dest_dir, vim.fs.basename(src))
				local ok, err
				if is_move then
					ok, err = move_entry(src, dst)
				else
					ok, err = copy_entry_recursive(src, dst)
				end
				if ok then
					pasted = pasted + 1
				else
					vim.notify("Paste failed: " .. tostring(err), vim.log.levels.WARN)
				end
			end
		end
	end
	if is_move then
		cut_paths = {}
	end
	if pasted > 0 or skipped > 0 then
		local verb = is_move and "FileTreeoved" or "Copied"
		local msg = ("%s %d item(s)"):format(verb, pasted)
		if skipped > 0 then
			msg = msg .. (" - skipped %d already in place"):format(skipped)
		end
		vim.notify(msg, vim.log.levels.INFO)
		M.refresh()
	end
end
function M.enter_directory_under_cursor()
	local target = clean_target_path(M.get_fullpath_under_cursor())
	if not target or not Helpers.is_dir(target) then return end
	stop_watchers()
	local tree_win = vim.api.nvim_get_current_win()
	vim.api.nvim_win_call(tree_win, function()
		vim.w.netrw_treetop = target
		M.refresh(target)
	end)
	sync_watchers(vim.api.nvim_win_get_buf(tree_win))
end
function M.open_file_tree()
	vim.g.netrw_banner = 0
	vim.g.netrw_liststyle = 3
	vim.g.netrw_winsize = 15
	vim.g.netrw_keepdir = 0
	vim.g.netrw_browse_split = 4
	vim.g.netrw_sort_by = "name"
	local win = M.is_tree_open()
	if win ~= nil then
		vim.api.nvim_set_current_win(win)
		sync_watchers(vim.api.nvim_win_get_buf(win))
		return
	end
	local buf_path = vim.api.nvim_buf_get_name(0)
	local raw_start = (buf_path ~= "" and Helpers.exists(buf_path))
		and (Helpers.is_dir(buf_path) and buf_path or vim.fs.dirname(buf_path))
		or vim.uv.cwd()
		or vim.uv.os_homedir()
		or "."
	local start_dir = clean_target_path(raw_start)
	if start_dir then
		start_dir = Helpers.resolve_path(start_dir) or start_dir
	end
	clear_netrw_window_vars(vim.api.nvim_get_current_win())
	vim.cmd.Lexplore(start_dir)
	local opened_win = M.is_tree_open()
	if opened_win then
		cleanup_spurious_empty_wins(opened_win)
		M.lock_width(opened_win)
		sync_watchers(vim.api.nvim_win_get_buf(opened_win))
	end
end
function M.open_under_cursor_split()
	local full_path = clean_target_path(M.get_fullpath_under_cursor())
	local root_norm = M.get_root()
	if not full_path or path_eq(full_path, root_norm) then return end
	if Helpers.is_dir(full_path) then
		trigger_toggle_sync(vim.api.nvim_get_current_win())
		sync_watchers(vim.api.nvim_get_current_buf())
		return
	end
	local netrw_win = vim.api.nvim_get_current_win()
	local right_winnr = vim.fn.winnr("l")
	if right_winnr ~= vim.fn.winnr() then
		local right_winid = vim.fn.win_getid(right_winnr)
		local right_buf = vim.api.nvim_win_get_buf(right_winid)
		if vim.bo[right_buf].buftype == "" then
			vim.api.nvim_set_current_win(right_winid)
			local ok, err = pcall(vim.cmd.edit, full_path)
			if not ok then
				vim.notify("Cannot open file: " .. tostring(err), vim.log.levels.WARN)
			end
			return
		end
	end
	M.turn_off_banner(netrw_win)
	vim.cmd("rightbelow vsplit " .. vim.fn.fnameescape(full_path))
	local proportional_width = math.max(15, math.floor(vim.o.columns * 0.15))
	vim.api.nvim_win_set_width(netrw_win, proportional_width)
end
function M.open_under_cursor_only()
	local full_path = clean_target_path(M.get_fullpath_under_cursor())
	local root_norm = M.get_root()
	if not full_path or path_eq(full_path, root_norm) then return end
	if Helpers.is_dir(full_path) then
		M.enter_directory_under_cursor()
		return
	end
	local ok = pcall(vim.cmd, "silent only")
	if not ok or #vim.api.nvim_tabpage_list_wins(0) > 1 then
		vim.notify("Cannot close other windows (unsaved changes).", vim.log.levels.WARN)
		return
	end
	vim.cmd.edit(full_path)
end
function M.open_under_cursor_vsplit()
	local full_path = clean_target_path(M.get_fullpath_under_cursor())
	local root_norm = M.get_root()
	if not full_path or path_eq(full_path, root_norm) then return end
	if Helpers.is_dir(full_path) then
		trigger_toggle_sync(vim.api.nvim_get_current_win())
		sync_watchers(vim.api.nvim_get_current_buf())
		return
	end
	local netrw_win = vim.api.nvim_get_current_win()
	local was_single = (#vim.api.nvim_tabpage_list_wins(0) == 1)
	vim.cmd("silent botright vsplit " .. vim.fn.fnameescape(full_path))
	if was_single and vim.api.nvim_win_is_valid(netrw_win) then
		local proportional_width = math.max(15, math.floor(vim.o.columns * 0.15))
		vim.api.nvim_win_set_width(netrw_win, proportional_width)
	end
end
function M.create_entry()
	vim.cmd("echohl Question")
	local f_name = vim.fn.input("\nInput name (directories must end with / or \\): ", "", "file")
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
	local directory
	local row = select(1, Helpers.unpack(vim.api.nvim_win_get_cursor(0)))
	if row == 1 then
		directory = M.get_root()
	else
		local target = clean_target_path(M.get_fullpath_under_cursor(nil, false))
		if target and Helpers.is_dir(target) then
			directory = target
		elseif target then
			directory = clean_target_path(vim.fs.dirname(target))
		end
	end
	directory = clean_target_path(directory) or M.get_root()
	if not directory or directory == "" then
		vim.notify("Cannot determine target directory.", vim.log.levels.WARN)
		return
	end
	local clean_rel = f_name:gsub("^[/\\]+", ""):gsub("[/\\]+$", "")
	local full_path = clean_target_path(Helpers.join_path(directory, clean_rel))
	if not full_path or Helpers.exists(full_path) then
		vim.notify("File or directory already exists: " .. clean_rel, vim.log.levels.WARN)
		return
	end
	local ok, err = is_dir_req and Helpers.mkdir_p(full_path) or Helpers.touch(full_path) ---@diagnostic disable-line: unbalanced-assignments
	if not ok then
		vim.notify("Create failed: " .. tostring(err), vim.log.levels.ERROR)
		return
	end
	M.refresh()
end
function M.delete_under_cursor()
	local path = clean_target_path(M.get_fullpath_under_cursor(nil, false))
	if not path or is_protected_path(path) then
		vim.notify("Cannot delete tree root or parent directory.", vim.log.levels.WARN)
		return
	end
	vim.cmd("echohl Question")
	local confirm = vim.fn.input(("Delete %s? (y/n): "):format(vim.fs.basename(path)))
	vim.cmd("echohl None")
	if confirm == "y" then
		if Helpers.exists(path) then
			local ok, err = Helpers.rm_rf(path)
			if not ok then
				vim.notify("Delete failed: " .. tostring(err), vim.log.levels.ERROR)
			end
		end
		M.refresh()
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
			local norm_p = clean_target_path(p)
			if norm_p and Helpers.exists(norm_p) then
				local ok, err = Helpers.rm_rf(norm_p)
				if not ok then
					vim.notify("Delete failed: " .. tostring(err), vim.log.levels.ERROR)
				end
			end
		end
		M.refresh()
	end)
end
function M.rename_entry()
	local old_path = clean_target_path(M.get_fullpath_under_cursor(nil, false))
	if not old_path or is_protected_path(old_path) then
		vim.notify("Cannot rename tree root or parent directory.", vim.log.levels.WARN)
		return
	end
	local old_name = vim.fs.basename(old_path)
	local directory = clean_target_path(vim.fs.dirname(old_path))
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
	local new_path = clean_target_path(Helpers.join_path(directory, clean_new))
	if not new_path then return end
	if Helpers.exists(new_path) then
		vim.notify("Target already exists: " .. clean_new, vim.log.levels.WARN)
		return
	end
	local new_parent = clean_target_path(vim.fs.dirname(new_path))
	if new_parent and new_parent ~= "" and not Helpers.is_dir(new_parent) then
		Helpers.mkdir_p(new_parent)
	end
	local ok, err = vim.uv.fs_rename(old_path, new_path)
	if not ok then
		vim.notify("Rename failed: " .. tostring(err), vim.log.levels.ERROR)
		return
	end
	M.refresh()
end
function M.cd_to_current_file()
	if vim.bo.buftype ~= "" or vim.bo.filetype == "netrw" or vim.fn.win_gettype() ~= "" then return end
	local file_name = vim.api.nvim_buf_get_name(0)
	if file_name == "" or Helpers.is_dir(file_name) or not Helpers.exists(file_name) then return end
	local dir = clean_target_path(Helpers.resolve_path(vim.fs.dirname(file_name)))
	if dir and dir ~= "" and Helpers.is_dir(dir) then
		pcall(vim.api.nvim_set_current_dir, dir)
	end
end
function M.netrw_operations_setup()
	local netrw_maps_augroup = vim.api.nvim_create_augroup("NetrwFileTreeaps", { clear = true })
	vim.api.nvim_create_autocmd("FileType", {
		group = netrw_maps_augroup,
		pattern = "netrw",
		callback = function(ev)
			vim.cmd([[cnoreabbrev <buffer> <expr> w (getcmdtype() ==# ':' && getcmdline() ==# 'w') ? '' : 'w']])
			if not M.cr_orig or vim.tbl_isempty(M.cr_orig) then
				local mapped = vim.fn.maparg("<CR>", "n", false, true)
				if mapped and not vim.tbl_isempty(mapped) then
					M.cr_orig = mapped
				end
			end
			if not M.x_orig or vim.tbl_isempty(M.x_orig) then
				local mapped = vim.fn.maparg("x", "n", false, true)
				if mapped and not vim.tbl_isempty(mapped) then
					M.x_orig = mapped
				end
			end
			vim.api.nvim_set_hl(0, "Question", { fg = "#BB9AF7", bold = true })
			vim.opt_local.colorcolumn = "0"
			vim.opt_local.statusline = "%!v:lua.StatusLineRender(2)"
			sync_watchers(ev.buf)
			local opts = { buffer = ev.buf, silent = true }
			local unmap_keys = { "<CR>", "<Space>", "<C-l>", "<C-h>", "<C-k>", "<C-j>", "%", "o", "d", "D", "R", "v", "i", "I", "s", "y", "p", "P", "!", "x" }
			for _, lhs in ipairs(unmap_keys) do
				pcall(vim.keymap.del, "n", lhs, opts)
			end
			pcall(vim.keymap.del, "v", "y", opts)
			pcall(vim.keymap.del, "v", "x", opts)
			pcall(vim.keymap.del, "v", "!", opts)
			vim.keymap.set("n", "s", function()
				local sort_modes = { name = "time", time = "size", size = "exten", exten = "name" }
				local current = vim.b.netrw_sort_by or vim.g.netrw_sort_by or "name"
				local next_mode = sort_modes[current] or "name"
				vim.g.netrw_sort_by = next_mode
				vim.b.netrw_sort_by = next_mode
				M.refresh()
			end, opts)
			vim.keymap.set("n", "<CR>", M.open_under_cursor_split, opts)
			vim.keymap.set("n", "<Leader><CR>", M.open_under_cursor_only, opts)
			vim.keymap.set("n", "<Leader>s<CR>", M.open_under_cursor_vsplit, opts)
			vim.keymap.set("n", "%", M.create_entry, { buffer = ev.buf, silent = true, nowait = true })
			vim.keymap.set("n", "r", M.rename_entry, opts)
			vim.keymap.set("n", "<C-l>", "<C-w>l", opts)
			vim.keymap.set("n", "<C-h>", "<C-w>h", opts)
			vim.keymap.set("n", "<C-k>", "<C-w>k", opts)
			vim.keymap.set("n", "<C-j>", "<C-w>j", opts)
			vim.keymap.set("n", "i", M.toggle_hidden_files, opts)
			vim.keymap.set("n", "d", M.delete_under_cursor, opts)
			vim.keymap.set("v", "d", M.delete_selected, opts)
			vim.keymap.set("n", "y", M.yank_under_cursor, opts)
			vim.keymap.set("v", "y", M.yank_selected, opts)
			vim.keymap.set("n", "x", M.cut_under_cursor, opts)
			vim.keymap.set("v", "x", M.cut_selected, opts)
			vim.keymap.set("n", "p", M.paste_under_cursor, opts)
			vim.keymap.set("n", "!", M.run_cmd_under_cursor, opts)
			vim.keymap.set("v", "!", M.run_cmd_selected, opts)
			vim.keymap.set("n", "<Leader>x", function()
				if M.x_orig and not vim.tbl_isempty(M.x_orig) then
					if type(M.x_orig.callback) == "function" then ---@diagnostic disable-line: undefined-field
						pcall(M.x_orig.callback) ---@diagnostic disable-line: undefined-field
					elseif type(M.x_orig.rhs) == "string" and M.x_orig.rhs ~= "" then ---@diagnostic disable-line: undefined-field
						local keys = vim.api.nvim_replace_termcodes(M.x_orig.rhs, true, false, true) ---@diagnostic disable-line: undefined-field
						local cmd = (M.x_orig.noremap == 1) and "normal! " or "normal " ---@diagnostic disable-line: undefined-field
						pcall(vim.cmd, cmd .. keys)
					end
				else
					pcall(vim.cmd, "silent! call netrw#SpecialOpen()")
				end
			end, { buffer = ev.buf, silent = true, nowait = true })
		end,
	})
	vim.api.nvim_create_autocmd("BufWipeout", {
		group = netrw_maps_augroup,
		pattern = "*",
		callback = function(ev)
			if vim.api.nvim_buf_is_valid(ev.buf) and vim.bo[ev.buf].filetype == "netrw" and not M.is_tree_open() then
				stop_watchers()
			end
		end,
	})
	vim.api.nvim_create_autocmd("VimLeavePre", {
		group = netrw_maps_augroup,
		callback = stop_watchers,
	})
	vim.api.nvim_create_autocmd("FocusGained", {
		group = netrw_maps_augroup,
		callback = function()
			if M.is_tree_open() then
				schedule_debounced_refresh(50)
			end
		end,
	})
	local cd_to_file_augroup = vim.api.nvim_create_augroup("CdToFile", { clear = true })
	vim.api.nvim_create_autocmd("BufEnter", {
		group = cd_to_file_augroup,
		pattern = "*",
		callback = M.cd_to_current_file,
	})
	vim.api.nvim_create_autocmd({ "WinResized", "VimResized" }, {
		group = netrw_maps_augroup,
		callback = function()
			M.lock_width()
		end,
	})
end
local function read_netrw_var(buf, key)
	local bval = vim.b[buf][key]
	if bval ~= nil and bval ~= vim.NIL then
		return bval
	end
	local gval = vim.g[key]
	if gval ~= nil and gval ~= vim.NIL then
		return gval
	end
	return nil
end
local function set_netrw_hl()
	vim.api.nvim_set_hl(0, "NetrwSize", { fg = "#E0AF68" })
	vim.api.nvim_set_hl(0, "NetrwConnector", { link = "Comment", default = true })
end
local function parse_netrw_line(line, depth_str)
	local depth = 0
	local rest = line
	local step = #depth_str
	while step > 0 and rest:sub(1, step) == depth_str do
		depth = depth + 1
		rest = rest:sub(step + 1)
	end
	local name = rest:gsub("^%d+/?%s*", "")
	name = name:gsub("%s*%->.*$", "")
	local classify = vim.g.netrw_classify
	if classify == nil or classify == vim.NIL or classify ~= 0 then
		name = name:gsub("[/@%*=|]+%s*$", "")
	else
		name = name:gsub("/%s*$", "")
	end
	return depth, name
end
local function is_netrw_banner(line)
	return line:match('^"[ =]') ~= nil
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
	if i == 1 then
		return string.format("%d%s", n, units[i])
	end
	return string.format("%.1f%s", n, units[i])
end
local function format_time(epoch)
	if not epoch or epoch < 0 then return "" end
	local ok, formatted = pcall(os.date, "%Y-%m-%d %H:%M", epoch)
	return (ok and type(formatted) == "string") and formatted or ""
end
local function get_buf_base_dir(buf, is_tree)
	if is_tree then
		for _, win in ipairs(vim.api.nvim_list_wins()) do
			if vim.api.nvim_win_get_buf(win) == buf and vim.w[win] then
				local treetop = vim.w[win].netrw_treetop
				if treetop ~= nil and treetop ~= vim.NIL and treetop ~= "" then
					return treetop
				end
			end
		end
	end
	local curdir = vim.b[buf].netrw_curdir
	if curdir ~= nil and curdir ~= vim.NIL and curdir ~= "" then
		return curdir
	end
	return nil
end
local function ensure_window_conceal(buf)
	for _, win in ipairs(vim.api.nvim_list_wins()) do
		if vim.api.nvim_win_get_buf(win) == buf then
			vim.wo[win].conceallevel = 2
			vim.wo[win].concealcursor = "nvc"
		end
	end
end
function M.render(buf)
	if not vim.api.nvim_buf_is_valid(buf) then return end
	if vim.bo[buf].filetype ~= "netrw" then return end
	vim.api.nvim_buf_clear_namespace(buf, M.ns, 0, -1)
	local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
	local count = #lines
	if count == 0 then return end
	local raw_depth = read_netrw_var(buf, "netrw_treedepthstring")
	local depth_str = (type(raw_depth) == "string" and raw_depth ~= "") and raw_depth or "| "
	local depth_step = #depth_str
	local depths = {}
	local names = {}
	local has_tree_lines = false
	for i = 1, count do
		local d, name = parse_netrw_line(lines[i], depth_str)
		depths[i] = d
		names[i] = name
		if d > 0 then has_tree_lines = true end
	end
	local is_last = {}
	local active_depth = {}
	for i = count, 1, -1 do
		local d = depths[i]
		for k, _ in pairs(active_depth) do
			if k > d then
				active_depth[k] = nil
			end
		end
		if d > 0 then
			is_last[i] = not active_depth[d]
			active_depth[d] = true
		end
	end
	local sort_mode = tostring(read_netrw_var(buf, "netrw_sort_by") or "name"):lower()
	local is_size = sort_mode:sub(1, 1) == "s"
	local is_time = sort_mode:sub(1, 1) == "t"
	local liststyle = tonumber(read_netrw_var(buf, "netrw_liststyle")) or 0
	local is_tree = (liststyle == 3) or has_tree_lines
	local base_dir = get_buf_base_dir(buf, is_tree)
	local show_meta = (is_size or is_time)
		and base_dir ~= nil
		and (liststyle == 0 or liststyle == 3)
	local branch_stack = {}
	local dir_stack = {}
	local uv = vim.uv or vim.loop
	local virt_pos = M.has_inline and "inline" or "overlay"
	local conceal_val = M.has_inline and "" or nil
	local leaf_last = M.has_inline and "╰▸ " or "╰─"
	local leaf_mid = M.has_inline and "├▸ " or "├─"
	for i = 1, count do
		local line = lines[i]
		local d = depths[i]
		local name = names[i]
		if d > 0 then
			local prefix_parts = {}
			for k = 1, d - 1 do
				prefix_parts[k] = branch_stack[k] and "│ " or "  "
			end
			prefix_parts[d] = is_last[i] and leaf_last or leaf_mid
			branch_stack[d] = not is_last[i]
			vim.api.nvim_buf_set_extmark(buf, M.ns, i - 1, 0, {
				end_col = math.min(d * depth_step, #line),
				conceal = conceal_val,
				virt_text = { { table.concat(prefix_parts), "NetrwConnector" } },
				virt_text_pos = virt_pos,
				strict = false,
			})
			for k = 1, d - 1 do
				if dir_stack[k] == nil then
					dir_stack[k] = ""
				end
			end
			dir_stack[d] = name
			for k = d + 1, #dir_stack do
				dir_stack[k] = nil
			end
		else
			branch_stack = {}
			dir_stack = {}
		end
		if show_meta and not is_netrw_banner(line) and name ~= "" and name ~= "." and name ~= ".." then
			local full_path = nil
			if d > 0 then
				full_path = Helpers.join_path(base_dir, Helpers.unpack(dir_stack, 1, d))
			elseif is_tree then
				full_path = Helpers.norm_path(base_dir)
			else
				full_path = Helpers.join_path(base_dir, name)
			end
			if full_path and full_path ~= "" then
				local st = Helpers.stat(full_path) or (uv and uv.fs_lstat and uv.fs_lstat(full_path))
				if st then
					local formatted = ""
					if is_size and st.type == "file" then
						formatted = "  " .. format_size(st.size)
					elseif is_time and st.mtime then
						formatted = "  " .. format_time(st.mtime.sec)
					end
					if formatted ~= "" then
						vim.api.nvim_buf_set_extmark(buf, M.ns, i - 1, 0, {
							virt_text = { { formatted, "NetrwSize" } },
							virt_text_pos = "eol",
							strict = false,
						})
					end
				end
			end
		end
	end
end
function M.render_all()
	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype == "netrw" then
			M.render(buf)
		end
	end
end
function M.netrw_syntax_setup()
	local group = vim.api.nvim_create_augroup("NetrwSyntax", { clear = true })
	set_netrw_hl()
	vim.api.nvim_create_autocmd("ColorScheme", {
		group = group,
		pattern = "*",
		callback = set_netrw_hl,
	})
	vim.api.nvim_create_autocmd({ "FileType", "BufWinEnter", "BufEnter", "TextChanged" }, {
		group = group,
		pattern = "*",
		callback = function(args)
			if vim.bo[args.buf].filetype == "netrw" then
				ensure_window_conceal(args.buf)
				M.render(args.buf)
			end
		end,
	})
	vim.api.nvim_create_autocmd({ "FocusGained", "WinResized", "VimResized" }, {
		group = group,
		pattern = "*",
		callback = M.render_all,
	})
end
function M.setup()
	M.netrw_operations_setup()
	M.netrw_syntax_setup()
end

return M
