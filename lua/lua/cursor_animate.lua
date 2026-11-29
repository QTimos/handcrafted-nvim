local M = {
	OLDCURPOS = nil,
	NEWCURPOS = nil,
	FLOATWIN = nil,
	FLOATBUF = nil,
	TIMER = nil
}

local function screen_pos(win, pos)
	local ok, sp = pcall(vim.fn.screenpos, win, pos[1], pos[2] + 1)
	if not ok or sp.row == 0 then
		return nil
	end
	return { row = sp.row, col = sp.col }
end
local function char_under(pos)
	local line = vim.fn.getline(pos[1])
	local col = pos[2] + 1
	local ch = vim.fn.strcharpart(line, vim.fn.charidx(line, col - 1), 1)
	if ch == "" then
		ch = " "
	end
	return ch
end
local function ensure_float()
	if M.FLOATBUF == nil or not vim.api.nvim_buf_is_valid(M.FLOATBUF) then
		M.FLOATBUF = vim.api.nvim_create_buf(false, true)
	end
	if M.FLOATWIN == nil or not vim.api.nvim_win_is_valid(M.FLOATWIN) then
		M.FLOATWIN = vim.api.nvim_open_win(M.FLOATBUF, false, {
			relative = "editor",
			row = 0,
			col = 0,
			width = 1,
			height = 1,
			style = "minimal",
			focusable = false,
			zindex = 200,
		})
		vim.api.nvim_set_hl(0, "AnimCursor", { reverse = true })
		vim.wo[M.FLOATWIN].winhighlight = "Normal:AnimCursor"
	end
end
function M.cursor_animate()
	local win = vim.api.nvim_get_current_win()
	local cur = vim.api.nvim_win_get_cursor(0)
	if M.OLDCURPOS == nil then
		M.OLDCURPOS = cur
		return
	end
	M.NEWCURPOS = cur
	local from = screen_pos(win, M.OLDCURPOS)
	local to = screen_pos(win, M.NEWCURPOS)
	if from and to and (from.row ~= to.row or from.col ~= to.col) then
		ensure_float()
		vim.api.nvim_buf_set_lines(M.FLOATBUF, 0, -1, false, { char_under(M.NEWCURPOS) })
		if M.TIMER then
			M.TIMER:stop() ---@diagnostic disable-line: undefined-field
			M.TIMER:close() ---@diagnostic disable-line: undefined-field
			M.TIMER = nil
		end
		local steps = 6
		local i = 0
		M.TIMER = vim.uv.new_timer()
		M.TIMER:start(0, 16, vim.schedule_wrap(function() ---@diagnostic disable-line: undefined-field
			i = i + 1
			local t = i / steps
			local row = math.floor(from.row + (to.row - from.row) * t + 0.5)
			local col = math.floor(from.col + (to.col - from.col) * t + 0.5)
			if M.FLOATWIN and vim.api.nvim_win_is_valid(M.FLOATWIN) then
			vim.api.nvim_win_set_config(M.FLOATWIN, {
					relative = "editor",
					row = row - 1,
					col = col - 1,
				})
			end
			if i >= steps then
				if M.TIMER == nil then return end
				M.TIMER:stop() ---@diagnostic disable-line: undefined-field
				M.TIMER:close() ---@diagnostic disable-line: undefined-field
				M.TIMER = nil
			end
		end))
	end
	M.OLDCURPOS = M.NEWCURPOS
end
function M.setup()
	local cursor_animate_augroup = vim.api.nvim_create_augroup("CurAnim", { clear = true })
	vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
		group = cursor_animate_augroup,
		pattern = "*",
		callback = function()
			M.cursor_animate()
		end
	})
end

return M
