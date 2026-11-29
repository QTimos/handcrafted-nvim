local Helpers = require("helpers")
local M = {
	defaults = {
		width = 0.8,
		height = 0.8,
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
		winblend = 0,
		winhighlight = "Normal:Normal,FloatBorder:FloatBorder",
		shell = nil,
		toggle_keymap = "<Leader>ter",
		kill_keymap = "<Leader>q",
		terminal_mappings = true,
		title = "Floating M",
		title_pos = "center",
	},
	config = {},
	registry = {},
	oneshot = {},
	_deferred_ops = {},
	_active_toggle_keymap = nil,
}

local is_list = vim.islist or vim.tbl_islist
function M.sanitize_title(title)
	local raw = (title ~= nil and title ~= "") and tostring(title) or tostring(M.config.title or "Floating M")
	return (raw:gsub("[%z\1-\31\127]+", " "))
end
function M.valid_title_pos()
	local pos = M.config.title_pos
	if pos == "left" or pos == "center" or pos == "right" then
		return pos
	end
	return "center"
end
function M.is_valid_cmd(cmd)
	if type(cmd) == "string" then
		return vim.trim(cmd) ~= ""
	end
	if type(cmd) == "table" and is_list(cmd) and #cmd > 0 then
		for i = 1, #cmd do
			if type(rawget(cmd, i)) ~= "string" then
				return false
			end
		end
		local exe = rawget(cmd, 1)
		return type(exe) == "string" and vim.trim(exe) ~= ""
	end
	return false
end
function M.is_job_alive(job_id)
	if not job_id or job_id <= 0 then
		return false
	end
	local ok, status = pcall(vim.fn.jobwait, { job_id }, 0)
	if not ok or type(status) ~= "table" then
		return false
	end
	return rawget(status, 1) == -1
end
function M.run_when_safe(fn)
	if vim.fn.getcmdwintype() == "" then
		fn()
		return
	end
	M._deferred_ops[#M._deferred_ops + 1] = fn
end
function M.flush_deferred_ops()
	if #M._deferred_ops == 0 or vim.fn.getcmdwintype() ~= "" then
		return
	end
	local ops = M._deferred_ops
	M._deferred_ops = {}
	for _, fn in ipairs(ops) do
		pcall(fn)
	end
end
function M.get_restore_win()
	local cur = vim.api.nvim_get_current_win()
	if vim.api.nvim_win_is_valid(cur) and vim.api.nvim_win_get_config(cur).relative == "" then
		return cur
	end
	for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		if vim.api.nvim_win_is_valid(w) and vim.api.nvim_win_get_config(w).relative == "" then
			return w
		end
	end
	return cur
end
function M.get_key()
	local cur = vim.api.nvim_get_current_buf()
	if not vim.api.nvim_buf_is_valid(cur) then
		return cur
	end
	if vim.bo[cur].buftype == "terminal" then
		local src = vim.b[cur].source_buf
		if src and vim.api.nvim_buf_is_valid(src) then
			return src
		end
	end
	return cur
end
function M.resolve_cwd(source_buf)
	if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
		local name = vim.api.nvim_buf_get_name(source_buf)
		if name ~= "" and not name:match("^[a-zA-Z][a-zA-Z0-9+.-]*://") then
			local norm = Helpers.norm_path(name)
			if norm ~= "" and norm ~= "." then
				if Helpers.is_dir(norm) then
					return Helpers.resolve_path(vim.fn.fnamemodify(norm, ":p"))
				end
				local dir = Helpers.norm_path(vim.fs.dirname(norm))
				if dir ~= "" and dir ~= "." and Helpers.is_dir(dir) then
					return Helpers.resolve_path(vim.fn.fnamemodify(dir, ":p"))
				end
			end
		end
	end
	local cwd = Helpers.norm_path(vim.uv.cwd() or vim.fn.getcwd())
	if cwd ~= "" and Helpers.is_dir(cwd) then
		return cwd
	end
	return Helpers.norm_path(vim.uv.os_homedir() or vim.fn.expand("~"))
end
function M.resolve_shell()
	local sh = M.config.shell
	if type(sh) == "function" then
		local ok, res = pcall(sh)
		sh = ok and res or nil
	end
	if type(sh) == "string" then
		sh = vim.trim(sh)
	end
	if M.is_valid_cmd(sh) then
		if type(sh) == "table" then
			local copy = vim.deepcopy(sh)
			rawset(copy, 1, vim.trim(rawget(copy, 1)))
			return copy
		end
		return sh
	end
	if Helpers.get_os() == "Windows" then
		for _, ps in ipairs({ "pwsh", "pwsh.exe" }) do
			if vim.fn.executable(ps) == 1 then
				local resolved = vim.fn.exepath(ps)
				return { resolved ~= "" and resolved or ps, "-NoLogo" }
			end
		end
		for _, ps in ipairs({ "powershell", "powershell.exe" }) do
			if vim.fn.executable(ps) == 1 then
				local resolved = vim.fn.exepath(ps)
				return { resolved ~= "" and resolved or ps, "-NoLogo" }
			end
		end
		local comspec = vim.trim(vim.env.COMSPEC or "")
		if comspec ~= "" and vim.fn.executable(comspec) == 1 then
			return comspec
		end
		return "cmd.exe"
	end
	local env_sh = vim.trim(vim.env.SHELL or "")
	if #env_sh >= 2 and ((env_sh:sub(1, 1) == '"' and env_sh:sub(-1) == '"') or (env_sh:sub(1, 1) == "'" and env_sh:sub(-1) == "'")) then
		env_sh = vim.trim(env_sh:sub(2, -2))
	end
	if env_sh ~= "" then
		if env_sh:sub(1, 1) == "~" then
			env_sh = vim.fn.expand(env_sh)
		end
		if vim.fn.executable(env_sh) == 1 and not env_sh:match("[/\\]nologin$") and not env_sh:match("[/\\]false$") then
			local resolved = vim.fn.exepath(env_sh)
			return resolved ~= "" and resolved or env_sh
		end
	end
	for _, candidate in ipairs({ "zsh", "bash", "sh" }) do
		if vim.fn.executable(candidate) == 1 then
			local resolved = vim.fn.exepath(candidate)
			return resolved ~= "" and resolved or candidate
		end
	end
	return "/bin/sh"
end
function M.compute_geometry()
	local columns = math.max(1, vim.o.columns)
	local tab_offset = (vim.o.showtabline == 2 or (vim.o.showtabline == 1 and #vim.api.nvim_list_tabpages() > 1)) and 1 or 0
	local avail_lines = math.max(1, vim.o.lines - vim.o.cmdheight - tab_offset)
	local b = M.config.border
	local pad = 2
	if b == nil or b == "none" or b == "" or (type(b) == "table" and #b == 0) then
		pad = 0
	elseif b == "shadow" then
		pad = 1
	end
	if columns <= pad or avail_lines <= pad then
		b = "none"
		pad = 0
	end
	local w_ratio = tonumber(M.config.width)
	if not w_ratio or w_ratio ~= w_ratio then
		w_ratio = 0.8
	end
	w_ratio = math.min(1.0, math.max(0.05, w_ratio))
	local h_ratio = tonumber(M.config.height)
	if not h_ratio or h_ratio ~= h_ratio then
		h_ratio = 0.8
	end
	h_ratio = math.min(1.0, math.max(0.05, h_ratio))
	local max_w = math.max(1, columns - pad)
	local max_h = math.max(1, avail_lines - pad)
	local width = math.min(max_w, math.max(1, math.floor(columns * w_ratio)))
	local height = math.min(max_h, math.max(1, math.floor(avail_lines * h_ratio)))
	local row = tab_offset + math.max(0, math.floor((avail_lines - height - pad) / 2))
	local col = math.max(0, math.floor((columns - width - pad) / 2))
	return {
		width = width,
		height = height,
		row = row,
		col = col,
		pad = pad,
		border = b,
	}
end
function M.close_window(win, prev_win)
	M.run_when_safe(function()
		local was_focused = win and vim.api.nvim_win_is_valid(win) and vim.api.nvim_get_current_win() == win
		if win and vim.api.nvim_win_is_valid(win) then
			pcall(vim.api.nvim_win_close, win, true)
		end
		if was_focused and prev_win and prev_win ~= win and vim.api.nvim_win_is_valid(prev_win) then
			if vim.api.nvim_win_get_tabpage(prev_win) == vim.api.nvim_get_current_tabpage() then
				pcall(vim.api.nvim_set_current_win, prev_win)
			end
		end
	end)
end
function M.delete_buffer(buf)
	M.run_when_safe(function()
		if buf and vim.api.nvim_buf_is_valid(buf) then
			pcall(vim.api.nvim_buf_delete, buf, { force = true })
		end
	end)
end
function M.spawn_pty(buf, cmd, cwd, on_exit)
	local opts = {
		cwd = cwd,
		on_exit = on_exit,
	}
	if vim.fn.has("nvim-0.11") == 1 then
		opts.term = true
		local ok, job_id = pcall(vim.fn.jobstart, cmd, opts)
		return ok and job_id or -1
	end
	local ok, job_id = pcall(vim.api.nvim_buf_call, buf, function()
		return vim.fn.termopen(cmd, opts)
	end)
	return ok and job_id or -1
end
function M.create_floating_window(buf, custom_title)
	local geom = M.compute_geometry()
	local clean_title = M.sanitize_title(custom_title)
	if vim.api.nvim_buf_is_valid(buf) then
		vim.b[buf]._term_custom_title = custom_title and clean_title or nil
	end
	local win_opts = {
		relative = "editor",
		row = geom.row,
		col = geom.col,
		width = geom.width,
		height = geom.height,
		style = "minimal",
		border = geom.border,
	}
	if geom.pad > 0 and geom.border ~= "shadow" and geom.width >= 4 then
		win_opts.title = clean_title
		win_opts.title_pos = M.valid_title_pos()
	end
	local ok, win = pcall(vim.api.nvim_open_win, buf, true, win_opts)
	if not ok or not win or not vim.api.nvim_win_is_valid(win) then
		ok, win = pcall(vim.api.nvim_open_win, buf, true, {
			relative = "editor",
			row = geom.row,
			col = geom.col,
			width = geom.width,
			height = geom.height,
			style = "minimal",
			border = geom.pad > 0 and "single" or "none",
		})
	end
	if not ok or not win or not vim.api.nvim_win_is_valid(win) then
		ok, win = pcall(vim.api.nvim_open_win, buf, true, {
			relative = "editor",
			row = 0,
			col = 0,
			width = 1,
			height = 1,
			style = "minimal",
			border = "none",
		})
		if not ok or not win or not vim.api.nvim_win_is_valid(win) then
			return nil
		end
	end
	vim.wo[win].winblend = math.min(100, math.max(0, tonumber(M.config.winblend) or 0))
	vim.wo[win].cursorline = true
	vim.wo[win].number = false
	vim.wo[win].relativenumber = false
	vim.wo[win].signcolumn = "no"
	vim.wo[win].foldcolumn = "0"
	vim.wo[win].winhighlight = M.config.winhighlight
	return win
end
function M.bind_buffer_keymaps(buf, persistent)
	if not vim.api.nvim_buf_is_valid(buf) then
		return
	end
	local prev = vim.b[buf]._term_keys
	if prev then
		if prev.toggle then
			pcall(vim.keymap.del, "t", prev.toggle, { buffer = buf })
			pcall(vim.keymap.del, "n", prev.toggle, { buffer = buf })
		end
		if prev.kill then
			pcall(vim.keymap.del, "t", prev.kill, { buffer = buf })
			pcall(vim.keymap.del, "n", prev.kill, { buffer = buf })
		end
		if prev.esc then
			pcall(vim.keymap.del, "t", "<Esc>", { buffer = buf })
		end
		if prev.quit then
			pcall(vim.keymap.del, "n", "q", { buffer = buf })
		end
		vim.b[buf]._term_keys = nil
	end
	if not M.config.terminal_mappings then
		return
	end
	local opts = { buffer = buf, noremap = true, silent = true }
	vim.keymap.set("t", "<Esc>", "<C-\\><C-n>", opts)
	if persistent then
		local tk = M.config.toggle_keymap
		local kk = M.config.kill_keymap
		local mapped_toggle = nil
		local mapped_kill = nil
		if type(tk) == "string" and tk ~= "" then
			vim.keymap.set({ "t", "n" }, tk, function()
				M.toggle()
			end, opts)
			mapped_toggle = tk
		end
		if type(kk) == "string" and kk ~= "" then
			vim.keymap.set({ "t", "n" }, kk, function()
				M.kill()
			end, opts)
			mapped_kill = kk
		end
		vim.b[buf]._term_keys = {
			esc = true,
			toggle = mapped_toggle,
			kill = mapped_kill,
		}
	else
		vim.keymap.set("n", "q", function()
			for w, item in pairs(M.oneshot) do
				if item.buf == buf then
					M.cleanup_oneshot(w, false, false)
					return
				end
			end
			M.delete_buffer(buf)
		end, opts)
		vim.b[buf]._term_keys = { esc = true, quit = true }
	end
end
function M.cleanup_oneshot(win, defer_buf_delete, skip_ui)
	local item = M.oneshot[win]
	if not item then
		return
	end
	M.oneshot[win] = nil
	if not item.exited and item.job_id and item.job_id > 0 then
		pcall(vim.fn.jobstop, item.job_id)
	end
	if skip_ui then
		return
	end
	if defer_buf_delete then
		vim.schedule(function()
			M.close_window(win, item.prev_win)
			M.delete_buffer(item.buf)
		end)
	else
		M.close_window(win, item.prev_win)
		M.delete_buffer(item.buf)
	end
end
function M.close_all_floats()
	for _, w in ipairs(vim.tbl_keys(M.oneshot)) do
		M.cleanup_oneshot(w, false, false)
	end
	local cur_tab = vim.api.nvim_get_current_tabpage()
	for _, e in pairs(M.registry) do
		if e.win and vim.api.nvim_win_is_valid(e.win) then
			local w = e.win
			local win_tab = vim.api.nvim_win_get_tabpage(w)
			local restore = e.prev_win
			M.close_window(w, win_tab == cur_tab and restore or nil)
			if not vim.api.nvim_win_is_valid(w) then
				e.win = nil
				e.prev_win = nil
			end
		end
	end
end
function M.toggle(cmd, close_on_exit)
	if vim.fn.getcmdwintype() ~= "" then
		vim.notify("Cannot toggle terminal from command-line window", vim.log.levels.WARN)
		return
	end
	if cmd ~= nil then
		if not M.is_valid_cmd(cmd) then
			vim.notify("M command must be a non-empty string or list of strings", vim.log.levels.WARN)
			return
		end
		local key = M.get_key()
		M.close_all_floats()
		local prev_win = M.get_restore_win()
		local cwd = M.resolve_cwd(key)
		local buf = vim.api.nvim_create_buf(false, true)
		vim.bo[buf].buflisted = false
		vim.b[buf].source_buf = key
		local raw_title = type(cmd) == "table" and vim.trim(table.concat(cmd, " ")) or vim.trim(cmd)
		local title = M.sanitize_title(raw_title)
		local win = M.create_floating_window(buf, title)
		if not win then
			M.delete_buffer(buf)
			vim.notify("Failed to open terminal window", vim.log.levels.ERROR)
			return
		end
		local job_id = M.spawn_pty(buf, cmd, cwd, function(_, exit_code)
			vim.schedule(function()
				local item = M.oneshot[win]
				if not item or item.buf ~= buf then
					return
				end
				item.exited = true
				if close_on_exit then
					M.cleanup_oneshot(win, false, false)
					return
				end
				if win and vim.api.nvim_win_is_valid(win) then
					local done_title = M.sanitize_title(string.format("[%d] %s", exit_code or 0, title))
					if vim.api.nvim_buf_is_valid(buf) then
						vim.b[buf]._term_custom_title = done_title
					end
					M.run_when_safe(function()
						local cur = M.oneshot[win]
						if not cur or cur.buf ~= buf or not vim.api.nvim_win_is_valid(win) then
							return
						end
						local geom = M.compute_geometry()
						if geom.pad > 0 and geom.border ~= "shadow" and geom.width >= 4 then
							pcall(vim.api.nvim_win_set_config, win, {
								border = geom.border,
								title = done_title,
								title_pos = M.valid_title_pos(),
							})
						end
					end)
					if vim.api.nvim_get_current_win() == win then
						pcall(vim.cmd, "stopinsert")
					end
				end
			end)
		end)
		if job_id <= 0 then
			M.close_window(win, prev_win)
			M.delete_buffer(buf)
			vim.notify("Failed to run command: " .. title, vim.log.levels.ERROR)
			return
		end
		M.oneshot[win] = { buf = buf, job_id = job_id, prev_win = prev_win, exited = false }
		M.bind_buffer_keymaps(buf, false)
		pcall(vim.cmd, "startinsert")
		return
	end
	local key = M.get_key()
	local entry = M.registry[key]
	local cur_tab = vim.api.nvim_get_current_tabpage()
	if entry and entry.win and vim.api.nvim_win_is_valid(entry.win) then
		local w = entry.win
		local win_tab = vim.api.nvim_win_get_tabpage(w)
		local restore = entry.prev_win
		M.close_window(w, win_tab == cur_tab and restore or nil)
		if not vim.api.nvim_win_is_valid(w) then
			entry.win = nil
			entry.prev_win = nil
		end
		if win_tab == cur_tab then
			return
		end
	end
	M.close_all_floats()
	local prev_win = M.get_restore_win()
	if entry
		and entry.buf
		and vim.api.nvim_buf_is_valid(entry.buf)
		and vim.api.nvim_buf_is_loaded(entry.buf)
		and M.is_job_alive(entry.job_id)
	then
		local existing_win = vim.fn.bufwinid(entry.buf)
		if existing_win ~= -1 and vim.api.nvim_win_is_valid(existing_win) then
			if vim.api.nvim_win_get_config(existing_win).relative ~= "" then
				entry.prev_win = (prev_win ~= existing_win) and prev_win or nil
				entry.win = existing_win
			else
				entry.prev_win = nil
				entry.win = nil
			end
			pcall(vim.api.nvim_set_current_win, existing_win)
			pcall(vim.cmd, "startinsert")
			return
		end
		local win = M.create_floating_window(entry.buf, vim.b[entry.buf]._term_custom_title)
		if not win then
			vim.notify("Failed to open terminal window", vim.log.levels.ERROR)
			return
		end
		entry.prev_win = (prev_win ~= win) and prev_win or nil
		entry.win = win
		pcall(vim.cmd, "startinsert")
		return
	end
	if entry then
		M.kill_by_key(key, false, false)
	end
	local cwd = M.resolve_cwd(key)
	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].buflisted = false
	vim.b[buf].source_buf = key
	local win = M.create_floating_window(buf)
	if not win then
		M.delete_buffer(buf)
		vim.notify("Failed to open terminal window", vim.log.levels.ERROR)
		return
	end
	local job_id = M.spawn_pty(buf, M.resolve_shell(), cwd, function()
		vim.schedule(function()
			local current = M.registry[key]
			local restore = nil
			local open_win = nil
			if current and current.buf == buf then
				restore = current.prev_win
				open_win = current.win
				M.registry[key] = nil
			end
			M.close_window(open_win, restore)
			M.delete_buffer(buf)
		end)
	end)
	if job_id <= 0 then
		M.close_window(win, prev_win)
		M.delete_buffer(buf)
		vim.notify("Failed to start terminal shell", vim.log.levels.ERROR)
		return
	end
	M.bind_buffer_keymaps(buf, true)
	M.registry[key] = {
		buf = buf,
		win = win,
		prev_win = (prev_win ~= win) and prev_win or nil,
		job_id = job_id,
	}
	pcall(vim.cmd, "startinsert")
end
function M.kill_by_key(key, defer_teardown, skip_ui)
	local entry = M.registry[key]
	if not entry then
		return
	end
	M.registry[key] = nil
	if entry.job_id and entry.job_id > 0 then
		pcall(vim.fn.jobstop, entry.job_id)
	end
	if skip_ui then
		return
	end
	if defer_teardown then
		vim.schedule(function()
			M.close_window(entry.win, entry.prev_win)
			M.delete_buffer(entry.buf)
		end)
	else
		M.close_window(entry.win, entry.prev_win)
		M.delete_buffer(entry.buf)
	end
end
function M.kill()
	local cur_win = vim.api.nvim_get_current_win()
	if M.oneshot[cur_win] then
		M.cleanup_oneshot(cur_win, false, false)
		return
	end
	M.kill_by_key(M.get_key(), false, false)
end
function M.reposition_open_windows()
	M.run_when_safe(function()
		local geom = M.compute_geometry()
		local blend = math.min(100, math.max(0, tonumber(M.config.winblend) or 0))
		local function apply_resize(win, buf)
			if not (win and vim.api.nvim_win_is_valid(win)) then
				return
			end
			local cfg = {
				relative = "editor",
				row = geom.row,
				col = geom.col,
				width = geom.width,
				height = geom.height,
				border = geom.border,
			}
			if geom.pad > 0 and geom.border ~= "shadow" then
				if geom.width >= 4 and buf and vim.api.nvim_buf_is_valid(buf) then
					cfg.title = vim.b[buf]._term_custom_title or M.sanitize_title(nil)
					cfg.title_pos = M.valid_title_pos()
				else
					cfg.title = ""
				end
			end
			pcall(vim.api.nvim_win_set_config, win, cfg)
			vim.wo[win].winblend = blend
			vim.wo[win].winhighlight = M.config.winhighlight
		end
		for _, e in pairs(M.registry) do
			apply_resize(e.win, e.buf)
		end
		for w, item in pairs(M.oneshot) do
			apply_resize(w, item.buf)
		end
	end)
end
function M.setup(opts)
	M.config = vim.tbl_deep_extend("force", {}, M.defaults, opts or {})
	if opts and opts.border ~= nil then
		M.config.border = vim.deepcopy(opts.border)
	end
	local terminal_augroup = vim.api.nvim_create_augroup("TermOps", { clear = true })
	vim.api.nvim_create_autocmd("CmdwinLeave", {
		group = terminal_augroup,
		pattern = "*",
		callback = function()
			vim.schedule(M.flush_deferred_ops)
		end,
	})
	vim.api.nvim_create_autocmd("WinEnter", {
		group = terminal_augroup,
		pattern = "*",
		callback = function()
			if next(M.oneshot) == nil then
				return
			end
			local cur_win = vim.api.nvim_get_current_win()
			local item = M.oneshot[cur_win]
			if item and item.exited then
				pcall(vim.cmd, "stopinsert")
			end
		end,
	})
	vim.api.nvim_create_autocmd("WinClosed", {
		group = terminal_augroup,
		pattern = "*",
		callback = function(ev)
			local closed_win = tonumber(ev.match)
			if not closed_win then
				return
			end
			if M.oneshot[closed_win] then
				M.cleanup_oneshot(closed_win, true, false)
			end
			for _, e in pairs(M.registry) do
				if e.win == closed_win then
					e.win = nil
				end
				if e.prev_win == closed_win then
					e.prev_win = nil
				end
			end
		end,
	})
	vim.api.nvim_create_autocmd("VimResized", {
		group = terminal_augroup,
		pattern = "*",
		callback = function()
			M.reposition_open_windows()
		end,
	})
	vim.api.nvim_create_autocmd("BufWipeout", {
		group = terminal_augroup,
		pattern = "*",
		callback = function(ev)
			if M.registry[ev.buf] then
				M.kill_by_key(ev.buf, true, false)
			end
			local stale_keys = {}
			for k, e in pairs(M.registry) do
				if e.buf == ev.buf then
					stale_keys[#stale_keys + 1] = k
				end
			end
			for _, k in ipairs(stale_keys) do
				M.kill_by_key(k, true, false)
			end
			local stale_wins = {}
			for w, item in pairs(M.oneshot) do
				if item.buf == ev.buf then
					stale_wins[#stale_wins + 1] = w
				end
			end
			for _, w in ipairs(stale_wins) do
				M.cleanup_oneshot(w, true, false)
			end
		end,
	})
	vim.api.nvim_create_autocmd("VimLeavePre", {
		group = terminal_augroup,
		pattern = "*",
		callback = function()
			M._deferred_ops = {}
			for _, k in ipairs(vim.tbl_keys(M.registry)) do
				M.kill_by_key(k, false, true)
			end
			for _, w in ipairs(vim.tbl_keys(M.oneshot)) do
				M.cleanup_oneshot(w, false, true)
			end
		end,
	})
	if M._active_toggle_keymap and M._active_toggle_keymap ~= M.config.toggle_keymap then
		pcall(vim.keymap.del, "n", M._active_toggle_keymap)
	end
	M._active_toggle_keymap = nil
	if type(M.config.toggle_keymap) == "string" and M.config.toggle_keymap ~= "" then
		M._active_toggle_keymap = M.config.toggle_keymap
		vim.keymap.set("n", M.config.toggle_keymap, function()
			M.toggle(nil)
		end, { noremap = true, silent = true, desc = "Toggle floating terminal" })
	end
	for _, e in pairs(M.registry) do
		if e.buf and vim.api.nvim_buf_is_valid(e.buf) then
			M.bind_buffer_keymaps(e.buf, true)
		end
	end
	for _, item in pairs(M.oneshot) do
		if item.buf and vim.api.nvim_buf_is_valid(item.buf) then
			M.bind_buffer_keymaps(item.buf, false)
		end
	end
	M.reposition_open_windows()
end

return M
