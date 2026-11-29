local M = {
	user = "hdyani",
	mail_domain = "marvin@42.fr",
	comments = {
		c = { left = "/*", right = "*/" },
		cpp = { left = "/*", right = "*/" },
		objc = { left = "/*", right = "*/" },
		objcpp = { left = "/*", right = "*/" },
		java = { left = "/*", right = "*/" },
		javascript = { left = "/*", right = "*/" },
		typescript = { left = "/*", right = "*/" },
		css = { left = "/*", right = "*/" },
		scss = { left = "/*", right = "*/" },
		rust = { left = "/*", right = "*/" },
		go = { left = "/*", right = "*/" },
		php = { left = "/*", right = "*/" },
		make = { left = "#",  right = "#"  },
		cmake = { left = "#",  right = "#"  },
		sh = { left = "#",  right = "#"  },
		bash = { left = "#",  right = "#"  },
		zsh = { left = "#",  right = "#"  },
		python = { left = "#",  right = "#"  },
		ruby = { left = "#",  right = "#"  },
		perl = { left = "#",  right = "#"  },
		yaml = { left = "#",  right = "#"  },
		toml = { left = "#",  right = "#"  },
		dockerfile = { left = "#",  right = "#"  },
		lua = { left = "--", right = "--" },
		sql = { left = "--", right = "--" },
		haskell = { left = "--", right = "--" },
		vim = { left = '"',  right = '"'  },
		tex = { left = "%",  right = "%"  },
		lisp = { left = ";;", right = ";;" },
	},
}

local unpack = table.unpack or unpack  ---@diagnostic disable-line: deprecated
function M.get_comment_delims(bufnr, file_name)
	local ft = vim.bo[bufnr].filetype
	local pair = (ft and ft ~= "") and M.comments[ft] or nil
	if pair then
		return pair.left, pair.right
	end
	local lower_name = file_name:lower()
	if lower_name == "makefile" or lower_name == "gnumakefile" or lower_name:match("%.mk$") or lower_name == "dockerfile" or lower_name == "cmakelists.txt" then
		return "#", "#"
	end
	local ext = vim.fn.fnamemodify(lower_name, ":e")
	local ext_map = {
		c = "c", h = "c",
		cpp = "cpp", hpp = "cpp", cc = "cpp", hh = "cpp", cxx = "cpp", hxx = "cpp",
		m = "objc", mm = "objcpp",
		py = "python", sh = "sh", bash = "bash", zsh = "zsh",
		lua = "lua", vim = "vim", rs = "rust", go = "go",
		js = "javascript", ts = "typescript", java = "java",
	}
	local mapped_ft = ext_map[ext]
	local mapped_pair = mapped_ft and M.comments[mapped_ft] or nil
	if mapped_pair then
		return mapped_pair.left, mapped_pair.right
	end
	return nil, nil
end
function M.wrap_line(inner, left, right)
	local left_pad = left .. string.rep(" ", 5 - #left)
	local right_pad = string.rep(" ", 5 - #right) .. right
	return left_pad .. inner .. right_pad
end
function M.border_line(left, right)
	local left_pad = left .. " "
	local right_pad = " " .. right
	local stars = string.rep("*", 80 - #left_pad - #right_pad)
	return left_pad .. stars .. right_pad
end
function M.get_user()
	if M.user and M.user ~= "" then
		return M.user
	end
	local uv = vim.uv or vim.loop
	if uv and uv.os_get_passwd then
		local ok, passwd = pcall(uv.os_get_passwd)
		if ok and passwd and passwd.username and passwd.username ~= "" then
			return passwd.username
		end
	end
	return os.getenv("USER") or os.getenv("USERNAME") or "marvin"
end
function M.format_time(sec)
	return os.date("%Y/%m/%d %H:%M:%S", sec or os.time())
end
function M.get_file_times(path, use_now_for_update)
	local now = os.time()
	local created_sec = now
	local updated_sec = now
	if path and path ~= "" then
		local uv = vim.uv or vim.loop
		local stat = uv.fs_stat(path)
		if stat then
			created_sec = (stat.birthtime and stat.birthtime.sec and stat.birthtime.sec > 0)
				and stat.birthtime.sec
				or (stat.ctime and stat.ctime.sec)
				or (stat.mtime and stat.mtime.sec)
				or now
			updated_sec = use_now_for_update
				and now
				or ((stat.mtime and stat.mtime.sec) or now)
		end
	end
	return "Created: " .. M.format_time(created_sec) .. " by ", "Updated: " .. M.format_time(updated_sec) .. " by "
end
function M.pad_username(user_name, base_spaces)
	if #user_name > 9 then
		return user_name:sub(1, 8), string.rep(" ", math.max(1, base_spaces))
	end
	return user_name, string.rep(" ", math.max(1, base_spaces + (9 - #user_name)))
end
function M.get_filename_line(file_name, left, right)
	local name = (#file_name > 41) and file_name:sub(1, 40) or file_name
	local spaces = string.rep(" ", 10 + (41 - #name))
	return M.wrap_line(name .. spaces .. ":+:      :+:    :+:", left, right)
end
function M.get_mail_line(user_name, left, right)
	local domain = M.mail_domain or "marvin@42.fr"
	if #domain > 30 then
		domain = domain:sub(1, 30)
	end
	local base_spaces = 19 + (12 - #domain)
	local name, spaces = M.pad_username(user_name, base_spaces)
	return M.wrap_line("By: " .. name .. " <" .. domain .. ">" .. spaces .. "+#+  +:+       +#+     ", left, right)
end
function M.get_created_line(user_name, created_prefix, left, right)
	local name, spaces = M.pad_username(user_name, 9)
	return M.wrap_line(created_prefix .. name .. spaces .. "#+#    #+#          ", left, right)
end
function M.get_updated_line(user_name, updated_prefix, left, right)
	local name, spaces = M.pad_username(user_name, 8)
	return M.wrap_line(updated_prefix .. name .. spaces .. "###   ########.fr    ", left, right)
end
function M.has_header(bufnr)
	if vim.api.nvim_buf_line_count(bufnr) < 11 then
		return false
	end
	local mail_line = vim.fn.getbufline(bufnr, 6)
	local created_line = vim.fn.getbufline(bufnr, 8)
	local updated_line = vim.fn.getbufline(bufnr, 9)
	local m = unpack(mail_line)
	local c = unpack(created_line)
	local u = unpack(updated_line)
	return (m and m:find("By:", 1, true) ~= nil)
		and (c and c:find("Created:", 1, true) ~= nil)
		and (u and u:find("Updated:", 1, true) ~= nil)
end
function M.update(bufnr, force)
	bufnr = bufnr or vim.api.nvim_get_current_buf()
	if not force and not vim.bo[bufnr].modified then
		return
	end
	if not M.has_header(bufnr) then
		return
	end
	local buf_path = vim.api.nvim_buf_get_name(bufnr)
	if buf_path == "" then
		return
	end
	local uv = vim.uv or vim.loop
	local full_path = uv.fs_realpath(buf_path) or buf_path
	local file_name = vim.fs.basename(full_path)
	local left, right = M.get_comment_delims(bufnr, file_name)
	if not left or not right then
		return
	end
	local _, updated_prefix = M.get_file_times(full_path, true)
	local user_name = M.get_user()
	local filename_line = M.get_filename_line(file_name, left, right)
	local updated_line = M.get_updated_line(user_name, updated_prefix, left, right)
	vim.api.nvim_buf_set_lines(bufnr, 3, 4, false, { filename_line })
	vim.api.nvim_buf_set_lines(bufnr, 8, 9, false, { updated_line })
end
function M.insert_or_update()
	local bufnr = vim.api.nvim_get_current_buf()
	local buf_path = vim.api.nvim_buf_get_name(bufnr)
	if buf_path == "" then
		vim.notify("Buffer has no filename!", vim.log.levels.WARN)
		return
	end
	local uv = vim.uv or vim.loop
	local full_path = uv.fs_realpath(buf_path) or buf_path
	local file_name = vim.fs.basename(full_path)
	local left, right = M.get_comment_delims(bufnr, file_name)
	if not left or not right then
		vim.notify("Unsupported filetype for 42 header: " .. file_name, vim.log.levels.WARN)
		return
	end
	if M.has_header(bufnr) then
		M.update(bufnr, true)
		return
	end
	local created_prefix, updated_prefix = M.get_file_times(full_path, true)
	local user_name = M.get_user()
	local lines = {
		M.border_line(left, right),
		M.wrap_line(string.rep(" ", 70), left, right),
		M.wrap_line(string.rep(" ", 53) .. ":::      ::::::::", left, right),
		M.get_filename_line(file_name, left, right),
		M.wrap_line(string.rep(" ", 49) .. "+:+ +:+         +:+  ", left, right),
		M.get_mail_line(user_name, left, right),
		M.wrap_line(string.rep(" ", 45) .. "+#+#+#+#+#+   +#+        ", left, right),
		M.get_created_line(user_name, created_prefix, left, right),
		M.get_updated_line(user_name, updated_prefix, left, right),
		M.wrap_line(string.rep(" ", 70), left, right),
		M.border_line(left, right),
		"",
	}
	vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, lines)
end
function M.setup()
	local ft_header_augroup = vim.api.nvim_create_augroup("Header42AutoUpdate", { clear = true })
	vim.api.nvim_create_autocmd("BufWritePre", {
		group = ft_header_augroup,
		pattern = "*",
		callback = function(args)
			M.update(args.buf, false)
		end,
	})
end

return M
