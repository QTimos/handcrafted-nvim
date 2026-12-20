local M = {
	GITHUB_API = "https://api.github.com/",
	GITHUB_DL = "https://github.com/",
	unpack = table.unpack or unpack,  ---@diagnostic disable-line: deprecated
	jit_comp = jit,  ---@diagnostic disable-line: undefined-global
}

local UTF8_PATS = {
	"[%z\1-\127]",
	"[\194-\223][\128-\191]",
	"[\224-\239][\128-\191][\128-\191]",
	"[\240-\244][\128-\191][\128-\191][\128-\191]",
}
local function iter_utf8_or_bytes(str)
	local i, len = 1, #str
	return function()
		if i > len then return nil end
		for _, pat in ipairs(UTF8_PATS) do
			local s, e = str:find("^" .. pat, i)
			if s then
				i = e + 1
				return str:sub(s, e)
			end
		end
		local b = str:sub(i, i)
		i = i + 1
		return b
	end
end
function M.get_os()
	if M._os_cache then
		return M._os_cache.os, M._os_cache.arch, M._os_cache
	end
	local raw_os, raw_arch, raw_release, raw_version = "", "", "", ""
	local uv = vim and (vim.uv or vim.loop)
	if uv and uv.os_uname then
		local uname = uv.os_uname()
		raw_os = uname.sysname or ""
		raw_arch = uname.machine or ""
		raw_release = uname.release or ""
		raw_version = uname.version or ""
	end
	if M.jit_comp then
		if raw_os == "" then raw_os = M.jit_comp.os or "" end
		if raw_arch == "" then raw_arch = M.jit_comp.arch or "" end
	end
	if raw_os == "" then
		local sep = package and package.config and package.config:sub(1, 1)
		if sep == "\\" or (os and os.getenv and (os.getenv("WINDIR") or os.getenv("COMSPEC"))) then
			raw_os = "windows"
		elseif os and os.getenv and os.getenv("OSTYPE") then
			raw_os = os.getenv("OSTYPE") or ""
		else
			local cpath = package and package.cpath or ""
			if cpath:match("%.dll") then raw_os = "windows"
			elseif cpath:match("%.dylib") then raw_os = "mac"
			elseif cpath:match("%.so") then raw_os = "linux" end
		end
	end
	if raw_arch == "" and os and os.getenv then
		raw_arch = os.getenv("PROCESSOR_ARCHITEW6432")
			or os.getenv("PROCESSOR_ARCHITECTURE")
			or os.getenv("HOSTTYPE")
			or ""
	end
	local norm_os   = raw_os:lower()
	local norm_arch = raw_arch:lower()
	local exact_os = {
		windows = "Windows", windows_nt = "Windows", win32 = "Windows", win64 = "Windows",
		linux = "Linux",
		darwin = "Mac", mac = "Mac", macos = "Mac", osx = "Mac",
		freebsd = "BSD", openbsd = "BSD", netbsd = "BSD",
		sunos = "Solaris",
	}
	local exact_arch = {
		x86_64 = "x86_64", ["x86-64"] = "x86_64", amd64 = "x86_64", x64 = "x86_64",
		i386 = "x86", i486 = "x86", i586 = "x86", i686 = "x86", x86 = "x86",
		aarch64 = "arm64", arm64 = "arm64",
		arm = "arm",
		ppc64 = "ppc64", ppc64le = "ppc64le",
		riscv64 = "riscv64",
	}
	local os_name   = exact_os[norm_os]
	local arch_name = exact_arch[norm_arch]
	if not os_name and norm_os ~= "" then
		local os_patterns = {
			{ pat = "^windows", val = "Windows" },
			{ pat = "^mingw", val = "Windows" },
			{ pat = "^cygwin", val = "Windows" },
			{ pat = "^msys", val = "Windows" },
			{ pat = "bsd$", val = "BSD" },
		}
		for _, rule in ipairs(os_patterns) do
			if norm_os:match(rule.pat) then
				os_name = rule.val
				break
			end
		end
	end
	if not arch_name and norm_arch ~= "" then
		local arch_patterns = {
			{ pat = "^aarch64", val = "arm64" },
			{ pat = "^arm64", val = "arm64" },
			{ pat = "^armv", val = "arm" },
			{ pat = "^ppc64", val = "ppc64" },
			{ pat = "power", val = "powerpc" },
			{ pat = "^mips", val = "mips" },
		}
		for _, rule in ipairs(arch_patterns) do
			if norm_arch:match(rule.pat) then
				arch_name = rule.val
				break
			end
		end
	end
	os_name   = os_name or "unknown"
	arch_name = arch_name or "unknown"
	local is_wsl = false
	if os_name == "Linux" then
		local rel = raw_release:lower()
		if rel:find("microsoft", 1, true) or rel:find("wsl", 1, true) or (os and os.getenv and os.getenv("WSL_DISTRO_NAME")) then
			is_wsl = true
		end
	end
	local ptr_bits, endian = nil, nil
	local ok_ffi, ffi = pcall(require, "ffi")
	if ok_ffi and ffi then
		ptr_bits = ffi.sizeof("void*") * 8
		endian   = ffi.abi("le") and "little" or "big"
		if arch_name == "unknown" then
			arch_name = (ptr_bits == 64) and "64bit_unknown" or "32bit_unknown"
		end
	end
	local host_arch = arch_name
	if os_name == "Mac" and arch_name == "x86_64" and raw_version:find("RELEASE_ARM64", 1, true) then
		host_arch = "arm64"
	elseif os_name == "Windows" and arch_name == "x86_64" and os and os.getenv then
		local proc_id = (os.getenv("PROCESSOR_IDENTIFIER") or ""):lower()
		if proc_id:find("arm", 1, true) then
			host_arch = "arm64"
		end
	end
	M._os_cache = {
		os = os_name,
		arch = arch_name,
		host_arch = host_arch,
		is_wsl = is_wsl,
		ptr_bits = ptr_bits,
		endian = endian,
	}
	return M._os_cache.os, M._os_cache.arch, M._os_cache
end
function M.print_module_functions(module)
	if type(module) ~= "table" then
		print("Error: Expected a table (module), got " .. type(module))
		return
	end
	local func_names = {}
	for k, v in pairs(module) do
		if type(v) == "function" then
			table.insert(func_names, k)
		end
	end
	table.sort(func_names, function(a, b)
		return tostring(a) < tostring(b)
	end)
	print("=== Module Functions ===")
	if #func_names == 0 then
		print("(No functions found)")
		return
	end
	for _, name in ipairs(func_names) do
		print(string.format("%-25s | %s", tostring(name), tostring(module[name])))
	end
	print("========================")
end
function M.get_keymap_set_opts(desc, extra_opts)
	local opts = {
		silent = true,
	}
	if desc and #desc > 0 then
		opts.desc = desc
	end
	if extra_opts then
		opts = vim.tbl_extend("force", opts, extra_opts)
	end
	return opts
end
function M.split(str, sep)
	if str == nil then return {} end
	local parts = {}
	if sep == nil then
		for word in str:gmatch("%S+") do
			parts[#parts + 1] = word
		end
		return parts
	end
	if sep == "" then
		for i = 1, #str do
			parts[#parts + 1] = str:sub(i, i)
		end
		return parts
	end
	local start_idx = 1
	local sep_len = #sep
	while true do
		local match_start = str:find(sep, start_idx, true)
		if not match_start then
			parts[#parts + 1] = str:sub(start_idx)
			break
		end
		parts[#parts + 1] = str:sub(start_idx, match_start - 1)
		start_idx = match_start + sep_len
	end
	return parts
end
function M.substitute(str, from, to, flag)
	if str == nil then return nil end
	if not from or #from == 0 then return str end
	to = to or ""
	local res = {}
	local start_idx = 1
	local from_len = #from
	local global = (flag == "g")
	while true do
		local match_start = str:find(from, start_idx, true)
		if not match_start then
			res[#res + 1] = str:sub(start_idx)
			break
		end
		res[#res + 1] = str:sub(start_idx, match_start - 1)
		res[#res + 1] = to
		start_idx = match_start + from_len
		if not global then
			res[#res + 1] = str:sub(start_idx)
			break
		end
	end
	return table.concat(res)
end
function M.replace_char(str, chars, to, flag)
	if str == nil then return nil end
	if not chars or #chars == 0 then return str end
	to = to or ""
	local lookup = {}
	for cp in iter_utf8_or_bytes(chars) do
		lookup[cp] = true
	end
	local res = {}
	local global = (flag == "g")
	local replaced = false
	for cp in iter_utf8_or_bytes(str) do
		if (global or not replaced) and lookup[cp] then
			res[#res + 1] = to
			replaced = true
		else
			res[#res + 1] = cp
		end
	end
	return table.concat(res)
end
function M.contains(str, sub)
	if str == nil or sub == nil then return false end
	return str:find(sub, 1, true) ~= nil
end
function M.index_of(list, value)
	for i, v in ipairs(list) do
		if v == value then
			return i
		end
	end
	return nil
end
function M.in_list(value, list)
	return M.index_of(list, value) ~= nil
end
function M.get_hl(groups, attr, fallback)
	for _, group in ipairs(groups) do
		local ok, hl = pcall(vim.api.nvim_get_hl, 0, { name = group, link = false })
		if ok and hl and hl[attr] then
			return string.format("#%06x", hl[attr])
		end
	end
	return fallback
end
function M.with_job_progress(title, start_fn)
	local width = 20
	local bar_len = math.min(5, width)
	local pos = 0
	local dir = 1
	local finished = false
	local timer = vim.uv.new_timer()
	local function cleanup(clear_echo)
		if finished then return end
		finished = true
		if timer and not timer:is_closing() then
			timer:stop()
			timer:close()
		end
		if clear_echo then
			vim.api.nvim_echo({ { "", "None" } }, false, {}) ---@diagnostic disable-line: redundant-parameter
		end
	end
	local function render()
		if finished then return end
		local left = string.rep("-", pos)
		local block = string.rep("#", bar_len)
		local right = string.rep("-", math.max(0, width - bar_len - pos))
		local msg = string.format("%s [%s%s%s]", title, left, block, right)
		local max_cols = math.max(1, (vim.o.columns or 80) - 12)
		if #msg > max_cols then
			msg = msg:sub(1, max_cols)
		end
		vim.api.nvim_echo({ { msg, "None" } }, false, {}) ---@diagnostic disable-line: redundant-parameter
		pos = pos + dir
		if pos + bar_len >= width or pos <= 0 then
			dir = -dir
		end
	end
	local function done(final_msg, level)
		vim.schedule(function()
			cleanup(final_msg == nil)
			if final_msg then
				vim.notify(final_msg, level or vim.log.levels.INFO)
			end
		end)
	end
	timer:start(0, 80, vim.schedule_wrap(render))
	local ok, err = pcall(start_fn, done)
	if not ok then
		cleanup(false)
		vim.notify(string.format("%s failed: %s", title, tostring(err)), vim.log.levels.ERROR)
	end
end
local function is_windows_host()
	local sys = rawget(_G, "SYS")
	if type(sys) == "table" and sys.is_win ~= nil then return sys.is_win end
	return M.get_os() == "Windows"
end
M.is_windows_host = is_windows_host
local function is_root_path(norm)
	if norm == "/"
		or norm:match("^[A-Za-z]:/?$") ~= nil
		or norm:match("^//[%?%.]/?$") ~= nil
		or norm:match("^//[%?%.]/[A-Za-z]:/?$") ~= nil
		or norm:match("^//%?/UNC/?$") ~= nil
		or norm:match("^//%?/UNC/[^/]+/?$") ~= nil
		or norm:match("^//%?/UNC/[^/]+/[^/]+/?$") ~= nil
		or norm:match("^//%?/GLOBALROOT") ~= nil
		or norm:match("^//[^/]+/?$") ~= nil
		or norm:match("^//[^/]+/[^/]+/?$") ~= nil then
		return true
	end
	if norm:match("^//%./") ~= nil and norm:match("^//%./[A-Za-z]:/") == nil then
		return true
	end
	return false
end
function M.join_path(...)
	local args = {}
	for i = 1, select("#", ...) do
		local v = select(i, ...)
		if v and v ~= "" then
			args[#args + 1] = v
		end
	end
	if #args == 0 then return "" end
	return M.norm_path(vim.fs.joinpath(M.unpack(args)))
end
function M.resolve_path(path)
	local norm = M.norm_path(path)
	if norm == "" then return "" end
	local real = vim.uv.fs_realpath(norm)
	return real and M.norm_path(real) or norm
end
function M.is_valid_filename(name)
	if not name or name == "" or name == "." or name == ".." or name:find("%z") or name:find("/", 1, true) then
		return false, "Invalid name."
	end
	if is_windows_host() then
		if name:find("\\", 1, true) or name:match('[<>:"|?*\1-\31]') or name:match("[%s%.]+$") then
			return false, "Invalid Windows filename characters, separator, or trailing dot/space."
		end
		local base = name:lower():match("^([^%.]+)")
		if base and (base == "con" or base == "prn" or base == "aux" or base == "nul"
			or base:match("^com[0-9]$") or base:match("^lpt[0-9]$")) then
			return false, "Reserved Windows device name: " .. name
		end
	end
	return true
end
function M.stat(path)
	if not path or path == "" then return nil end
	return vim.uv.fs_stat(path)
end
function M.is_dir(path)
	local st = M.stat(path)
	return st ~= nil and st.type == "directory"
end
function M.exists(path)
	return M.stat(path) ~= nil
end
function M.mkdir_p(path)
	local norm = M.norm_path(path)
	if norm == "" then return false, "Empty path." end
	if M.is_dir(norm) then return true end
	if is_root_path(norm) then
		return false, "Root path unavailable: " .. norm
	end
	local parent = M.norm_path(vim.fs.dirname(norm))
	if parent ~= "" and parent ~= norm then
		local ok, err = M.mkdir_p(parent)
		if not ok then return false, err end
	end
	local ok, err = vim.uv.fs_mkdir(norm, 493) -- 0755
	if not ok and not M.is_dir(norm) then
		return false, err
	end
	return true
end
function M.rm_rf(path)
	local norm = M.norm_path(path)
	if norm == "" then return false, "Empty path." end
	if is_root_path(norm) then
		return false, "Refusing to remove root path: " .. norm
	end
	local lst = vim.uv.fs_lstat(norm)
	if not lst then return true end
	local win = is_windows_host()
	if lst.type ~= "directory" then
		if win then
			pcall(vim.uv.fs_chmod, norm, 438) -- 0666
		end
		local ok, err = vim.uv.fs_unlink(norm)
		if not ok and win and lst.type == "link" then
			return vim.uv.fs_rmdir(norm)
		end
		return ok, err
	end
	pcall(vim.uv.fs_chmod, norm, win and 511 or 493)
	local req, scan_err = vim.uv.fs_scandir(norm)
	if not req then
		pcall(vim.uv.fs_chmod, norm, 493) -- 0755
		req, scan_err = vim.uv.fs_scandir(norm)
		if not req then return false, scan_err end
	end
	while true do
		local name = vim.uv.fs_scandir_next(req)
		if not name then break end
		local ok, err = M.rm_rf(M.join_path(norm, name))
		if not ok then return false, err end
	end
	pcall(vim.uv.fs_chmod, norm, win and 511 or 493)
	return vim.uv.fs_rmdir(norm)
end
function M.norm_path(path)
	if type(path) ~= "string" or path == "" then return "" end
	local p = vim.fs.normalize(path)
	if p:match("^/+$") then
		return "/"
	end
	if p:match("^[A-Za-z]:$") or p:match("^//[%?%.]/[A-Za-z]:$") then
		return p .. "/"
	end
	if p == "/"
		or p:match("^[A-Za-z]:/$")
		or p:match("^//[%?%.]/[A-Za-z]:/$") then
		return p
	end
	return (p:gsub("/+$", ""))
end
function M.touch(path)
	local norm = M.norm_path(path)
	if norm == "" then return false, "Empty path." end
	if is_root_path(norm) then
		return false, "Cannot touch root path: " .. norm
	end
	local sec, usec = vim.uv.gettimeofday()
	if not sec then return false, usec end
	local now = sec + (usec / 1e6)
	if M.stat(norm) ~= nil then
		local ok, err = vim.uv.fs_utime(norm, now, now)
		if not ok then return false, err end
		return true
	end
	local parent = M.norm_path(vim.fs.dirname(norm))
	if parent ~= "" and not M.is_dir(parent) then
		local ok, err = M.mkdir_p(parent)
		if not ok then return false, err end
	end
	local fd, err = vim.uv.fs_open(norm, "a", 420) -- 0644
	if not fd then return false, err end
	pcall(vim.uv.fs_futime, fd, now, now)
	vim.uv.fs_close(fd)
	return true
end
function M.is_list(tbl)
	if type(tbl) ~= "table" then return false end
	if vim and vim.islist then
		return vim.islist(tbl)
	end
	local count = 0
	local k = next(tbl)
	while k ~= nil do
		if type(k) ~= "number" or k < 1 or k % 1 ~= 0 then
			return false
		end
		count = count + 1
		k = next(tbl, k)
	end
	for i = 1, count do
		if rawget(tbl, i) == nil then
			return false
		end
	end
	return true
end
local function safe_tostring(val)
	local ok, str = pcall(tostring, val)
	str = ok and str or ("<" .. type(val) .. ">")
	return (str:gsub("%z", "\\000"))
end
local function safe_quote(str)
	return (string.format("%q", str):gsub("%z", "\\000"))
end
function M.print_list(list, indent, visited)
	indent = math.max(0, indent or 0)
	if type(list) ~= "table" then
		print(string.rep("  ", indent) .. safe_tostring(list))
		return
	end
	visited = visited or {}
	if visited[list] then
		print(string.rep("  ", indent) .. "<cycle>")
		return
	end
	visited[list] = true
	if indent == 0 then
		print("[")
	end
	for index, value in ipairs(list) do
		local item_padding = string.rep("  ", indent + 1)
		if type(value) == "table" then
			print(item_padding .. "[" .. index .. "] = {")
			M.print_table(value, indent + 2, visited)
			print(item_padding .. "}")
		elseif type(value) == "string" then
			print(item_padding .. safe_quote(value))
		else
			print(item_padding .. safe_tostring(value))
		end
	end
	if indent == 0 then
		print("]")
	end
	visited[list] = nil
end
function M.print_table(table_obj, indent, visited)
	indent = math.max(0, indent or 0)
	visited = visited or {}
	local padding = string.rep("  ", indent)
	if type(table_obj) ~= "table" then
		print(padding .. safe_tostring(table_obj))
		return
	end
	if visited[table_obj] then
		print(padding .. "<cycle>")
		return
	end
	visited[table_obj] = true
	if M.is_list(table_obj) and next(table_obj) ~= nil then
		for _, value in ipairs(table_obj) do
			if type(value) == "table" then
				print(padding .. "{")
				M.print_table(value, indent + 1, visited)
				print(padding .. "}")
			elseif type(value) == "string" then
				print(padding .. safe_quote(value))
			else
				print(padding .. safe_tostring(value))
			end
		end
		visited[table_obj] = nil
		return
	end
	local empty = true
	for key, value in pairs(table_obj) do
		empty = false
		local formatted_key = type(key) == "string"
			and ("[" .. safe_quote(key) .. "]")
			or ("[" .. safe_tostring(key) .. "]")
		if type(value) == "table" then
			print(padding .. formatted_key .. " = {")
			M.print_table(value, indent + 1, visited)
			print(padding .. "}")
		elseif type(value) == "string" then
			print(padding .. formatted_key .. " = " .. safe_quote(value))
		else
			print(padding .. formatted_key .. " = " .. safe_tostring(value))
		end
	end
	if indent == 0 and empty then
		print("{}")
	end
	visited[table_obj] = nil
end
local function dedent(s)
	return ("\n" .. s):gsub("\n    ", "\n"):sub(2)
end
local function ps_quote(s)
	return "'" .. (tostring(s):gsub("'", "''")) .. "'"
end
local function tail(s, mode)
	mode = mode or {}
	s = vim.trim(s or "")
	local lines = vim.split(s, "\n", { plain = true, trimempty = true })
	local line
	if mode.prefer_traceback and s:find("Traceback", 1, true) then
		line = lines[#lines]
	elseif mode.prefer_last then
		line = lines[#lines] or lines[1]
	else
		line = lines[1]
	end
	line = line or ""
	return #line > 300 and (line:sub(1, 300) .. "...") or line
end
local function run_process(cmd, opts, on_done)
	opts = opts or {}
	local tail_mode = opts.tail_mode == "last" and { prefer_last = true } or { prefer_traceback = true }
	local ok, spawn_err = pcall(vim.system, cmd,
		{ text = true, stdin = opts.stdin, timeout = opts.timeout_ms },
		vim.schedule_wrap(function(res)
			if res.code == 0 then return on_done(nil) end
			local why
			if res.code == nil or (res.signal or 0) ~= 0 then
				why = "timed out"
			else
				why = string.format("exit %d: %s", res.code, tail(res.stderr, tail_mode))
			end
			on_done(why)
		end))
	if not ok then
		on_done("spawn failed (" .. tail(tostring(spawn_err), tail_mode) .. ")")
	end
end
function M._filter_tiers(tiers, allowed)
	if not allowed then return tiers end
	local set = {}
	for _, n in ipairs(allowed) do set[n] = true end
	local out = {}
	for _, t in ipairs(tiers) do
		if set[t.name] then out[#out + 1] = t end
	end
	return out
end
local function run_tiers(tiers, label, runtime_opts, done)
	runtime_opts = runtime_opts or {}
	local errors = {}
	local function run(i)
		local tier = tiers[i]
		if not tier then
			return done(string.format("all %s failed:\n  %s", label, table.concat(errors, "\n  ")))
		end
		local reported = false
		local function record_failure_and_advance(err)
			errors[#errors + 1] = tier.name .. ": " .. err
			if runtime_opts.on_fail then runtime_opts.on_fail() end
			run(i + 1)
		end
		local function on_done(err)
			if reported then return end
			reported = true
			if err ~= nil then return record_failure_and_advance(err) end
			if runtime_opts.finish then
				local ok, ferr = pcall(runtime_opts.finish)
				if not ok then
					return record_failure_and_advance(
						"finish() failed: " .. tail(tostring(ferr), { prefer_traceback = true }))
				end
				return
			end
			done(nil)
		end
		local skip = tier.start(on_done)
		if skip then
			reported = true
			record_failure_and_advance("skipped (" .. skip .. ")")
		end
	end
	vim.schedule(function() run(1) end)
end
function M.download_from_url(url, opts, cb)
	local DEFAULT_USER_AGENT = "nvim-download.lua (+https://github.com/QTimos/vim-nvim-config)"
	local PY_SCRIPT = dedent([[
    import sys, json, urllib.request, urllib.error
    url, out, timeout = sys.argv[1], sys.argv[2], float(sys.argv[3])
    headers = dict(json.load(sys.stdin))
    class Https(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, req, fp, code, msg, hdrs, newurl):
            if not newurl.lower().startswith("https://"):
                raise urllib.error.URLError("refusing non-https redirect: " + newurl)
            return urllib.request.HTTPRedirectHandler.redirect_request(
                self, req, fp, code, msg, hdrs, newurl)
    opener = urllib.request.build_opener(Https)
    req = urllib.request.Request(url, headers=headers)
    with opener.open(req, timeout=timeout) as r, open(out, "wb") as f:
        while True:
            chunk = r.read(65536)
            if not chunk:
                break
            f.write(chunk)
	]])
	if type(cb) ~= "function" then
		error("download_from_url: cb must be a function", 2)
	end
	opts = opts or {}
	local timeout_ms = opts.timeout or 30000
	local secs = math.max(1, math.floor(timeout_ms / 1000))
	local outpath = opts.outpath
	if outpath == "" then outpath = nil end
	local want_string = outpath == nil
	local part_path = outpath and (outpath .. ".part") or vim.fn.tempname()
	local called = false
	local function done(err, body)
		if called then return end
		called = true
		if err or want_string then pcall(vim.uv.fs_unlink, part_path) end
		if err then
			cb(err)
		elseif want_string then
			cb(nil, body)
		else
			cb(nil, outpath)
		end
	end
	local function fail_async(msg)
		vim.schedule(function() done(msg) end)
	end
	local allow_http = opts.allow_loopback_http == true
		or (opts.allow_loopback_http == nil and M.allow_loopback_http == true)
	local is_loopback_http = type(url) == "string"
		and (url:lower():match("^http://127%.0%.0%.1[:/]") ~= nil or url:lower():match("^http://localhost[:/]") ~= nil)
	if type(url) ~= "string" or not (url:lower():match("^https://") or (allow_http and is_loopback_http)) then
		return fail_async("only https:// URLs are supported: " .. tostring(url))
	end
	local headers = opts.headers or {}
	do
		local has_ua = false
		for k in pairs(headers) do
			if type(k) == "string" and k:lower() == "user-agent" then
				has_ua = true
				break
			end
		end
		if not has_ua then
			headers = vim.tbl_extend("force", headers, { ["User-Agent"] = opts.user_agent or DEFAULT_USER_AGENT })
		end
	end
	local hdr = {}
	for k, v in pairs(headers) do
		k, v = tostring(k), tostring(v)
		if k == "" or k:find("[:\r\n]") or v:find("[\r\n]") then
			return fail_async("invalid header: " .. k)
		end
		hdr[#hdr + 1] = { k, v }
	end
	table.sort(hdr, function(a, b) return a[1] < b[1] end)
	local native_headers = {}
	for _, h in ipairs(hdr) do native_headers[h[1]] = h[2] end
	local parent = vim.fn.fnamemodify(part_path, ":h")
	if vim.fn.isdirectory(parent) == 0 then
		pcall(vim.fn.mkdir, parent, "p")
		if vim.fn.isdirectory(parent) == 0 then
			return fail_async("Cannot create directory: " .. parent)
		end
	end
	local function read_file(path, max_bytes)
		local f = io.open(path, "rb")
		if not f then return nil, "cannot read downloaded file" end
		local data = max_bytes and (f:read(max_bytes) or "") or (f:read("*a") or "")
		f:close()
		return data
	end
	local function looks_like_error_page(head)
		local lower = vim.trim(head):lower()
		local is_html = lower:find("^<!doctype%s+html") ~= nil or lower:find("^<html") ~= nil
		if not is_html then
			return false
		end
		local title = lower:match("<title[^>]*>(.-)</title>") or ""
		local h1 = lower:match("<h1[^>]*>(.-)</h1>") or ""
		local header_text = title .. " " .. h1
		local error_patterns = {
			"400%s+bad%s+request",
			"401%s+unauthorized",
			"403%s+forbidden",
			"404%s+not%s+found",
			"405%s+method%s+not%s+allowed",
			"408%s+request%s+timeout",
			"429%s+too%s+many%s+requests",
			"500%s+internal%s+server%s+error",
			"502%s+bad%s+gateway",
			"503%s+service%s+unavailable",
			"504%s+gateway%s+timeout",
			"attention%s+required!%s*|%s*cloudflare",
		}
		for _, pattern in ipairs(error_patterns) do
			if header_text:find(pattern) then
				return true
			end
		end
		return false
	end
	local function validate_payload(full_data_or_nil, path)
		local data = full_data_or_nil
		local need_full = opts.verify and opts.verify.sha256 ~= nil
		if data == nil and need_full then
			local d, err = read_file(path)
			if not d then return err end
			data = d
		end
		local head
		if data ~= nil then
			head = data:sub(1, 512)
		else
			local h, err = read_file(path, 512)
			if not h then return err end
			head = h
		end
		if looks_like_error_page(head) then
			return "downloaded content looks like an HTML error page, not the expected payload"
		end
		if opts.min_size then
			local size
			if data ~= nil then
				size = #data
			else
				local ok, stat = pcall(vim.uv.fs_stat, path)
				size = ok and stat and stat.size or nil
			end
			if size and size < opts.min_size then
				return string.format(
					"downloaded content is only %d bytes (expected at least %d) - likely an error response",
					size, opts.min_size)
			end
		end
		if need_full then
			local ok, actual = pcall(vim.fn.sha256, data)
			if not ok or type(actual) ~= "string" then
				return "cannot verify checksum: vim.fn.sha256() is unavailable in this Neovim build"
			end
			if actual:lower() ~= opts.verify.sha256:lower() then
				return string.format("checksum mismatch: expected sha256 %s, got %s", opts.verify.sha256, actual)
			end
		end
		return nil
	end
	local function finish()
		if want_string then
			local data, err = read_file(part_path)
			if not data then return done(err) end
			local verr = validate_payload(data, part_path)
			if verr then return done(verr) end
			return done(nil, data)
		end
		local verr = validate_payload(nil, part_path)
		if verr then return done(verr) end
		local ok, err = vim.uv.fs_rename(part_path, outpath)
		if not ok then
			return done("cannot move download into place: " .. tostring(err))
		end
		done(nil)
	end
	local tiers = {}
	local function add(name, start) tiers[#tiers + 1] = { name = name, start = start } end
	add("curl", function(on_done)
		local bin = vim.fn.exepath("curl")
		if bin == "" then return "not found" end
		local cmd = {
			bin, "-fsSL",
			"--proto", (allow_http and is_loopback_http) and "=https,http" or "=https", "--proto-redir", "=https",
			"--connect-timeout", tostring(math.min(15, secs)),
			"--max-time", tostring(secs),
		}
		for _, h in ipairs(hdr) do
			vim.list_extend(cmd, { "-H", h[1] .. ": " .. h[2] })
		end
		vim.list_extend(cmd, { "-o", part_path, url })
		run_process(cmd, { timeout_ms = timeout_ms + 1000 }, on_done)
	end)
	add("wget", function(on_done)
		local bin = vim.fn.exepath("wget")
		if bin == "" then return "not found" end
		local cmd = { bin, "-q", "-T", tostring(secs) }
		if not (allow_http and is_loopback_http) then
			cmd[#cmd + 1] = "--https-only"
		end
		for _, h in ipairs(hdr) do
			vim.list_extend(cmd, { "--header", h[1] .. ": " .. h[2] })
		end
		vim.list_extend(cmd, { "-O", part_path, url })
		run_process(cmd, { timeout_ms = timeout_ms + 1000 }, on_done)
	end)
	add("fetch", function(on_done)
		local bin = vim.fn.exepath("fetch")
		if bin == "" then return "not found" end
		if #hdr > 0 then return "cannot send custom headers" end
		run_process({ bin, "-q", "-T", tostring(secs), "-o", part_path, url },
			{ timeout_ms = timeout_ms + 1000 }, on_done)
	end)
	if vim.fn.has("win32") == 1 then
		add("powershell", function(on_done)
			local bin = vim.fn.exepath("powershell.exe")
			if bin == "" then bin = vim.fn.exepath("pwsh") end
			if bin == "" then return "not found" end
			local parts = {
				"$ErrorActionPreference='Stop'",
				"$ProgressPreference='SilentlyContinue'",
				"try{[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12}catch{}",
				"$h=@{}",
			}
			local ua = ""
			for _, h in ipairs(hdr) do
				if h[1]:lower() == "user-agent" then
					ua = " -UserAgent " .. ps_quote(h[2])
				else
					parts[#parts + 1] = string.format("$h[%s]=%s", ps_quote(h[1]), ps_quote(h[2]))
				end
			end
			parts[#parts + 1] = string.format(
				"Invoke-WebRequest -Uri %s -Headers $h%s -OutFile %s -UseBasicParsing -TimeoutSec %d",
				ps_quote(url), ua, ps_quote(part_path), secs)
			run_process({ bin, "-NoProfile", "-NonInteractive", "-Command", table.concat(parts, ";") },
				{ timeout_ms = timeout_ms + 1000 }, on_done)
		end)
	end
	add("python", function(on_done)
		local bin = M.find_python()
		if not bin then return "not found" end
		run_process({ bin, "-c", PY_SCRIPT, url, part_path, tostring(secs) },
			{ timeout_ms = timeout_ms + 1000, stdin = vim.json.encode(hdr) }, on_done)
	end)
	add("vim.net.request", function(on_done)
		if not (vim.net and vim.net.request) then return "not available" end
		if opts.headers and next(opts.headers) ~= nil then return "cannot send custom headers" end
		local settled = false
		local function finish_once(err)
			if settled then return end
			settled = true
			on_done(err)
		end
		local ok, job_or_err = pcall(vim.net.request, url, {
			headers = native_headers,
			outpath = part_path,
		}, vim.schedule_wrap(function(err, res)
			if err then
				finish_once(string.format("status %s: %s", res and res.status or "?", tostring(err)))
			elseif res and type(res.status) == "number" and res.status >= 400 then
				finish_once(string.format("status %d", res.status))
			else
				finish_once(nil)
			end
		end))
		if not ok then return "spawn failed (" .. tail(tostring(job_or_err), { prefer_traceback = true }) .. ")" end
		local job = job_or_err
		local timer = vim.uv.new_timer()
		if timer then
			timer:start(timeout_ms, 0, vim.schedule_wrap(function()
				pcall(function() timer:stop(); timer:close() end)
				if not settled then
					pcall(function() if job and job.close then job:close() end end)
					finish_once("timed out")
				end
			end))
		end
	end)
	tiers = M._filter_tiers(tiers, opts.tiers)
	run_tiers(tiers, "downloaders", {
		finish = finish,
		on_fail = function() pcall(vim.uv.fs_unlink, part_path) end,
	}, done)
end
function M.extract_archive(archive_path, dest_dir, opts, cb)
	if type(cb) ~= "function" then
		error("extract_archive: cb must be a function", 2)
	end
	opts = opts or {}
	local called = false
	local function done(err)
		if called then return end
		called = true
		cb(err)
	end
	local function fail_async(msg)
		vim.schedule(function() done(msg) end)
	end
	if vim.fn.filereadable(archive_path) == 0 then
		return fail_async("archive not found: " .. archive_path)
	end
	local function detect_format(path)
		local lower = path:lower()
		local patterns = {
			{ "%.tar%.gz$", "tar.gz" }, { "%.tgz$", "tar.gz" },
			{ "%.tar%.xz$", "tar.xz" }, { "%.txz$", "tar.xz" },
			{ "%.tar%.bz2$", "tar.bz2" }, { "%.tbz2?$", "tar.bz2" },
			{ "%.tar$", "tar" },
			{ "%.zip$", "zip" },
			{ "%.gz$", "gz" }, { "%.xz$", "xz" }, { "%.bz2$", "bz2" },
		}
		for _, p in ipairs(patterns) do
			if lower:match(p[1]) then return p[2] end
		end
		return nil
	end
	local format = opts.format or detect_format(archive_path)
	if not format then
		return fail_async("cannot determine archive format for: " .. archive_path)
	end
	pcall(vim.fn.mkdir, dest_dir, "p")
	if vim.fn.isdirectory(dest_dir) == 0 then
		return fail_async("cannot create destination directory: " .. dest_dir)
	end
	local timeout_ms = opts.timeout or 60000
	local PY_EXTRACT = dedent([[
    import sys, os, zipfile, tarfile, gzip, bz2, lzma, shutil
    src, dest, fmt = sys.argv[1], sys.argv[2], sys.argv[3]
    os.makedirs(dest, exist_ok=True)
    dest_real = os.path.realpath(dest)

    def safe_target(name):
        target = os.path.realpath(os.path.join(dest, name))
        if target != dest_real and not target.startswith(dest_real + os.sep):
            raise SystemExit("refusing to extract outside destination: " + name)

    if fmt == "zip":
        with zipfile.ZipFile(src) as z:
            for info in z.infolist():
                safe_target(info.filename)
            z.extractall(dest)
            for info in z.infolist():
                mode = (info.external_attr >> 16) & 0o777
                if mode and not info.is_dir() and os.name != "nt":
                    os.chmod(os.path.join(dest, info.filename), mode)
    elif fmt in ("tar", "tar.gz", "tar.xz", "tar.bz2"):
        with tarfile.open(src, "r:*") as t:
            for member in t.getmembers():
                safe_target(member.name)
            try:
                t.extractall(dest, filter="data")
            except TypeError:
                t.extractall(dest)
    elif fmt in ("gz", "xz", "bz2"):
        opener = {"gz": gzip.open, "xz": lzma.open, "bz2": bz2.open}[fmt]
        base = os.path.basename(src)
        for suf in (".gz", ".xz", ".bz2"):
            if base.lower().endswith(suf):
                base = base[: -len(suf)]
                break
        out_path = os.path.join(dest, base or "output")
        with opener(src, "rb") as fin, open(out_path, "wb") as fout:
            shutil.copyfileobj(fin, fout)
    else:
        raise SystemExit("unsupported format: " + fmt)
	]])
	local tiers = {}
	local function add(name, start) tiers[#tiers + 1] = { name = name, start = start } end
	local run_opts = { timeout_ms = timeout_ms, tail_mode = "last" }
	local COMPRESSORS = { gz = "gzip", xz = "xz", bz2 = "bzip2" }
	local function run_seq(cmds, cleanup, on_done)
		local function step(i)
			if i > #cmds then
				cleanup()
				return on_done(nil)
			end
			run_process(cmds[i], run_opts, function(err)
				if err then
					cleanup()
					return on_done(err)
				end
				step(i + 1)
			end)
		end
		step(1)
	end
	if format == "zip" then
		add("unzip", function(on_done)
			local bin = vim.fn.exepath("unzip")
			if bin == "" then return "not found" end
			run_process({ bin, "-o", "-q", archive_path, "-d", dest_dir }, run_opts, on_done)
		end)
		add("tar", function(on_done)
			local bin = vim.fn.exepath("tar")
			if bin == "" then return "not found" end
			run_process({ bin, "-xf", archive_path, "-C", dest_dir }, run_opts, on_done)
		end)
		if vim.fn.has("win32") == 1 then
			add("powershell", function(on_done)
				local bin = vim.fn.exepath("powershell.exe")
				if bin == "" then bin = vim.fn.exepath("pwsh") end
				if bin == "" then return "not found" end
				local cmd = string.format(
					"$ErrorActionPreference='Stop'; Expand-Archive -Path %s -DestinationPath %s -Force",
					ps_quote(archive_path), ps_quote(dest_dir))
				run_process({ bin, "-NoProfile", "-NonInteractive", "-Command", cmd }, run_opts, on_done)
			end)
		end
	elseif format:match("^tar") then
		add("tar", function(on_done)
			local bin = vim.fn.exepath("tar")
			if bin == "" then return "not found" end
			run_process({ bin, "-xf", archive_path, "-C", dest_dir }, run_opts, on_done)
		end)
		local comp = format:match("^tar%.(%w+)$")
		if comp and COMPRESSORS[comp] then
			add(COMPRESSORS[comp] .. "+tar", function(on_done)
				local tool = vim.fn.exepath(COMPRESSORS[comp])
				local tar = vim.fn.exepath("tar")
				if tool == "" or tar == "" then return "not found" end
				local tmp = M.join_path(dest_dir, "__extract_tmp.tar." .. comp)
				local tmp_tar = M.join_path(dest_dir, "__extract_tmp.tar")
				local ok_cp, cp_err = vim.uv.fs_copyfile(archive_path, tmp)
				if not ok_cp then return "cannot stage archive: " .. tostring(cp_err) end
				run_seq({
					{ tool, "-d", "-f", tmp },
					{ tar, "-xf", tmp_tar, "-C", dest_dir },
				}, function()
					pcall(vim.uv.fs_unlink, tmp)
					pcall(vim.uv.fs_unlink, tmp_tar)
				end, on_done)
			end)
		end
	elseif COMPRESSORS[format] then
		add(COMPRESSORS[format], function(on_done)
			local tool = vim.fn.exepath(COMPRESSORS[format])
			if tool == "" then return "not found" end
			local base = vim.fs.basename(archive_path):gsub("%." .. format .. "$", "")
			if base == "" then base = "output" end
			local tmp = M.join_path(dest_dir, base .. "." .. format)
			pcall(vim.uv.fs_unlink, M.join_path(dest_dir, base))
			local ok_cp, cp_err = vim.uv.fs_copyfile(archive_path, tmp)
			if not ok_cp then return "cannot stage archive: " .. tostring(cp_err) end
			run_seq({ { tool, "-d", "-f", tmp } }, function() pcall(vim.uv.fs_unlink, tmp) end, on_done)
		end)
	end
	add("python", function(on_done)
		local bin = M.find_python()
		if not bin then return "not found" end
		run_process({ bin, "-c", PY_EXTRACT, archive_path, dest_dir, format }, run_opts, on_done)
	end)
	tiers = M._filter_tiers(tiers, opts.tiers)
	run_tiers(tiers, "extractors", nil, done)
end
function M.path_sep()
	return is_windows_host() and ";" or ":"
end
function M.is_regular_file(path)
	local st = M.stat(path)
	return st ~= nil and st.type == "file"
end
function M.is_executable_file(path)
	if type(path) ~= "string" or path == "" then
		return false
	end
	local norm = M.norm_path(path)
	local st = M.stat(norm)
	if not st or st.type ~= "file" or (st.size and st.size == 0) then
		return false
	end
	if vim.fn.executable(norm) == 1 then
		return true
	end
	if not is_windows_host() and st.mode then
		local owner_exec = math.floor(st.mode / 64) % 2 == 1
		local group_exec = math.floor(st.mode / 8) % 2 == 1
		local other_exec = st.mode % 2 == 1
		return owner_exec or group_exec or other_exec
	end
	return false
end
function M.get_bin_dir()
	local bin_dir = M.norm_path(M.BinDir or M.join_path(vim.fn.stdpath("config"), "bin"))
	M.mkdir_p(bin_dir)
	return bin_dir
end
function M.path_has(path_str, dir, opts)
	opts = opts or {}
	local sep = opts.sep or M.path_sep()
	local ci = opts.case_insensitive
	if ci == nil then ci = is_windows_host() end
	local want = M.norm_path(dir)
	if ci then want = want:lower() end
	for _, entry in ipairs(M.split(path_str or "", sep)) do
		if entry ~= "" then
			local e = M.norm_path(entry)
			if ci then e = e:lower() end
			if e == want then return true end
		end
	end
	return false
end
function M.ensure_on_path(dir)
	local current = vim.env.PATH or ""
	if M.path_has(current, dir) then
		return false
	end
	local d = M.norm_path(dir)
	local sep = M.path_sep()
	vim.env.PATH = (current == "") and d or (d .. sep .. current)
	return true
end
function M.env_prepend_path(dir)
	local key = "PATH"
	local current = ""
	for k, v in pairs(vim.fn.environ()) do
		if k:lower() == "path" then
			key, current = k, v
			break
		end
	end
	local d = M.norm_path(dir)
	return { [key] = (current == "") and d or (d .. M.path_sep() .. current) }
end
function M.resolve_cwd(source_buf)
	if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
		local name = vim.api.nvim_buf_get_name(source_buf)
		if name ~= "" and not name:match("^[a-zA-Z][a-zA-Z0-9+.-]*://") then
			local norm = M.norm_path(name)
			if norm ~= "" and norm ~= "." then
				if M.is_dir(norm) then
					return M.resolve_path(vim.fn.fnamemodify(norm, ":p"))
				end
				local dir = M.norm_path(vim.fs.dirname(norm))
				if dir ~= "" and dir ~= "." and M.is_dir(dir) then
					return M.resolve_path(vim.fn.fnamemodify(dir, ":p"))
				end
			end
		end
	end
	local cwd = M.norm_path(vim.uv.cwd() or vim.fn.getcwd())
	if cwd ~= "" and M.is_dir(cwd) then
		return cwd
	end
	return M.norm_path(vim.uv.os_homedir() or vim.fn.expand("~"))
end
function M.find_in_tree(dir, name, depth)
	depth = depth or 0
	if depth > 8 then
		return nil
	end
	local direct = M.join_path(dir, name)
	if M.is_regular_file(direct) then
		return direct
	end
	local in_bin = M.join_path(dir, "bin", name)
	if M.is_regular_file(in_bin) then
		return in_bin
	end
	local req = vim.uv.fs_scandir(dir)
	if not req then
		return nil
	end
	while true do
		local entry, entry_type = vim.uv.fs_scandir_next(req)
		if not entry then
			break
		end
		if entry:sub(1, 1) ~= "." and entry_type ~= "link" and entry_type ~= "file" then
			local child = M.join_path(dir, entry)
			if entry_type == "directory" or M.is_dir(child) then
				local found = M.find_in_tree(child, name, depth + 1)
				if found then
					return found
				end
			end
		end
	end
	return nil
end
function M.find_single_subdir(root)
	local req = vim.uv.fs_scandir(root)
	if not req then
		return root
	end
	local subdirs = {}
	while true do
		local name, entry_type = vim.uv.fs_scandir_next(req)
		if not name then
			break
		end
		if name:sub(1, 1) ~= "." then
			local child = M.join_path(root, name)
			if entry_type == "directory" or M.is_dir(child) then
				subdirs[#subdirs + 1] = child
			else
				return root
			end
		end
	end
	return #subdirs == 1 and subdirs[1] or root
end
local function move_contents(src_dir, dst_dir)
	local ok_mk, mk_err = M.mkdir_p(dst_dir)
	if not ok_mk then
		return false, mk_err
	end
	local req = vim.uv.fs_scandir(src_dir)
	if not req then
		return false, "Cannot scan " .. src_dir
	end
	while true do
		local name, entry_type = vim.uv.fs_scandir_next(req)
		if not name then
			break
		end
		local s = M.join_path(src_dir, name)
		local d = M.join_path(dst_dir, name)
		if entry_type == "link" then
			pcall(vim.uv.fs_unlink, d)
			local ok_ren = vim.uv.fs_rename(s, d)
			if not ok_ren then
				local target = vim.uv.fs_readlink(s)
				local ok_ln = target and vim.uv.fs_symlink(target, d)
				if not ok_ln then
					return false, "Cannot move symlink " .. s
				end
				pcall(vim.uv.fs_unlink, s)
			end
		elseif entry_type == "directory" then
			local ok, err = move_contents(s, d)
			if not ok then
				return false, err
			end
		else
			pcall(vim.uv.fs_unlink, d)
			local ok_ren = vim.uv.fs_rename(s, d)
			if not ok_ren then
				local ok_cp, cp_err = vim.uv.fs_copyfile(s, d)
				if not ok_cp then
					return false, cp_err
				end
				pcall(vim.uv.fs_unlink, s)
			end
		end
	end
	return true
end
function M.move_tree(src, dst)
	M.rm_rf(dst)
	local parent = M.norm_path(vim.fs.dirname(M.norm_path(dst)))
	if parent ~= "" then
		M.mkdir_p(parent)
	end
	if vim.uv.fs_rename(src, dst) then
		return true
	end
	return move_contents(src, dst)
end
local ARCH_ALIASES = {
	x86_64 = "x86_64", ["x86-64"] = "x86_64", amd64 = "x86_64", x64 = "x86_64",
	arm64 = "arm64", aarch64 = "arm64",
	x86 = "x86", i386 = "x86", i486 = "x86", i586 = "x86", i686 = "x86", ia32 = "x86",
	arm = "arm", ppc64 = "ppc64", ppc64le = "ppc64le", riscv64 = "riscv64", s390x = "s390x",
}
function M.normalize_arch(raw)
	if type(raw) ~= "string" then return nil end
	return ARCH_ALIASES[raw:lower()]
end
function M.detect_libc(root)
	root = root or ""
	local function any(patterns)
		for _, pat in ipairs(patterns) do
			if vim.fn.glob(root .. pat) ~= "" then return true end
		end
		return false
	end
	local has_musl = any({ "/lib/ld-musl-*", "/usr/lib/ld-musl-*", "/lib64/ld-musl-*" })
	local has_glibc = any({
		"/lib64/ld-linux-*", "/lib/ld-linux-*", "/usr/lib64/ld-linux-*", "/usr/lib/ld-linux-*",
		"/lib/*-linux-gnu/ld-linux-*", "/lib/*-linux-gnu/libc.so.6", "/lib64/libc.so.6",
	})
	if has_musl and not has_glibc then return "musl" end
	return "glibc"
end
local libc_cache
function M.get_platform(override)
	override = override or {}
	local os_name, arch_name, info = M.get_os()
	local os_ = override.os or os_name
	local raw = override.arch or (info and info.host_arch) or arch_name
	local p = {
		os = os_,
		raw_arch = raw,
		arch = M.normalize_arch(raw),
		is_win = os_ == "Windows",
		is_mac = os_ == "Mac",
		is_linux = os_ == "Linux",
		is_bsd = os_ == "BSD",
	}
	p.exe = p.is_win and ".exe" or ""
	if p.is_linux then
		p.libc = override.libc
		if not p.libc then
			if not libc_cache then libc_cache = M.detect_libc() end
			p.libc = libc_cache
		end
	end
	if p.is_bsd then
		p.bsd = override.bsd
		if not p.bsd then
			local ok_u, uname = pcall(vim.uv.os_uname)
			local sysname = (ok_u and uname and uname.sysname or ""):lower()
			if sysname:find("openbsd", 1, true) then p.bsd = "openbsd"
			elseif sysname:find("netbsd", 1, true) then p.bsd = "netbsd"
			else p.bsd = "freebsd" end
		end
	end
	return p
end
function M.verify_binary(exe, args, opts, cb)
	opts = opts or {}
	local cmd = { exe }
	vim.list_extend(cmd, args or { "--version" })
	local ok, err = pcall(vim.system, cmd, { text = true, timeout = opts.timeout or 15000 },
		vim.schedule_wrap(function(res)
			local out = (res.stdout or "") .. (res.stderr or "")
			if res.code ~= 0 then
				cb(false, string.format("exit %s: %s", tostring(res.code), vim.trim(out):sub(1, 300)))
			elseif opts.expect and not M.contains(out, opts.expect) then
				cb(false, "unexpected output: " .. vim.trim(out):sub(1, 300))
			else
				cb(true, vim.trim(out):sub(1, 300))
			end
		end))
	if not ok then
		vim.schedule(function()
			cb(false, "cannot execute (wrong architecture/libc?): " .. tostring(err))
		end)
	end
end
local function is_python_stub(path)
	return is_windows_host() and path:lower():find("windowsapps", 1, true) ~= nil
end
local python_cache = {}
function M.find_python(opts)
	opts = opts or {}
	local candidates = opts.candidates
		or (is_windows_host() and { "python", "python3" } or { "python3", "python" })
	local key = table.concat(candidates, "|") .. "@" .. (vim.env.PATH or "")
	if not opts.fresh and python_cache[key] ~= nil then
		return python_cache[key] or nil
	end
	local found = nil
	for _, name in ipairs(candidates) do
		local exe = vim.fn.exepath(name)
		if exe ~= "" and not is_python_stub(exe) then
			local ok, res = pcall(function()
				return vim.system({ exe, "-c", "import sys; sys.stdout.write('ok')" }, { text = true, timeout = 5000 }):wait(6000)
			end)
			if ok and res and res.code == 0 and res.stdout == "ok" then
				found = exe
				break
			end
		end
	end
	python_cache[key] = found or false
	return found
end
function M.find_c_compiler(platform, opts)
	opts = opts or {}
	local os_name = type(platform) == "table" and platform.os or platform or M.get_os()
	local candidates = opts.candidates
		or (os_name == "Windows" and { "gcc", "clang", "cc", "cl" } or { "cc", "gcc", "clang" })
	for _, name in ipairs(candidates) do
		local exe = vim.fn.exepath(name)
		if exe ~= "" and vim.fn.executable(exe) == 1 then
			local usable = true
			if name ~= "cl" and opts.verify ~= false then
				local ok, res = pcall(function()
					return vim.system({ exe, "--version" }, { text = true, timeout = 5000 }):wait(6000)
				end)
				usable = ok and res ~= nil and res.code == 0
			end
			if usable then
				return M.norm_path(exe), name
			end
		end
	end
	return nil, nil
end
local EMBEDDED_ASSET_LIMIT = 30
function M.github_asset_is_safe(asset)
	return type(asset) == "table"
		and type(asset.name) == "string"
		and asset.name:match("^[%w%._%-]+$") ~= nil
		and asset.name:find("..", 1, true) == nil
		and type(asset.browser_download_url) == "string"
		and asset.browser_download_url:sub(1, #M.GITHUB_DL) == M.GITHUB_DL
end
function M.pick_best_asset(assets, rank_fn)
	local best, best_rank
	if type(assets) ~= "table" then return nil end
	for _, asset in ipairs(assets) do
		if M.github_asset_is_safe(asset) then
			local ok, r = pcall(rank_fn, asset.name)
			if ok and type(r) == "number" and (not best_rank or r < best_rank) then
				best, best_rank = asset, r
			end
		end
	end
	return best
end
function M.github_api_get(url, cb)
	M.download_from_url(url, {
		headers = {
			Accept = "application/vnd.github+json",
			["User-Agent"] = "Neovim-Bootstrap",
		},
		timeout = 30000,
		allow_loopback_http = M.allow_loopback_http,
	}, vim.schedule_wrap(function(dl_err, body)
		if dl_err then
			local hint = ""
			if tostring(dl_err):find("40[39]") or tostring(dl_err):find("429") then
				hint = " (GitHub API rate limit? unauthenticated requests are limited to 60/hour per IP)"
			end
			cb(nil, tostring(dl_err) .. hint)
			return
		end
		local ok_json, data = pcall(vim.json.decode, body or "")
		if not ok_json or type(data) ~= "table" then
			cb(nil, "Invalid JSON metadata from GitHub")
			return
		end
		cb(data, nil)
	end))
end
function M.github_find_asset(opts, cb)
	local fetch = opts.fetch or M.github_api_get
	local per_query = opts.per_query or 4
	local per_page = opts.assets_per_page or 100
	local max_pages = opts.max_asset_pages or 5
	local source_idx, last_err, any_ok = 0, nil, false
	local next_source
	local function page_assets(rel, page, done_page)
		local url = string.format("%s?per_page=%d&page=%d", rel.assets_url, per_page, page)
		fetch(url, function(list, err)
			if type(list) ~= "table" then
				last_err = err
				done_page(nil)
				return
			end
			local found = M.pick_best_asset(list, opts.rank)
			if found then
				done_page(found)
			elseif #list >= per_page and page < max_pages then
				page_assets(rel, page + 1, done_page)
			else
				done_page(nil)
			end
		end)
	end
	local function try_release(releases, idx)
		if idx > #releases then
			next_source()
			return
		end
		local rel = releases[idx]
		if type(rel) ~= "table" or rel.draft == true or type(rel.assets) ~= "table" then
			try_release(releases, idx + 1)
			return
		end
		local found = M.pick_best_asset(rel.assets, opts.rank)
		if found then
			cb(found)
			return
		end
		if #rel.assets >= EMBEDDED_ASSET_LIMIT
			and type(rel.assets_url) == "string"
			and rel.assets_url:sub(1, #M.GITHUB_API) == M.GITHUB_API
		then
			page_assets(rel, 1, function(paged)
				if paged then
					cb(paged)
				else
					try_release(releases, idx + 1)
				end
			end)
			return
		end
		try_release(releases, idx + 1)
	end
	next_source = function()
		source_idx = source_idx + 1
		local repo = opts.repos[source_idx]
		if not repo then
			if any_ok or not last_err then
				cb(nil, opts.not_found or ("No matching release asset in " .. table.concat(opts.repos, ", ") .. " for this OS/arch"))
			else
				cb(nil, last_err)
			end
			return
		end
		local url = opts.latest
			and string.format("%srepos/%s/releases/latest", M.GITHUB_API, repo)
			or string.format("%srepos/%s/releases?per_page=%d", M.GITHUB_API, repo, per_query)
		fetch(url, function(data, err)
			if type(data) ~= "table" then
				last_err = err
				next_source()
				return
			end
			any_ok = true
			if data.assets then
				data = { data }
			end
			try_release(data, 1)
		end)
	end
	next_source()
end
local function linux_pkg_prefix()
	if M.exists("/etc/alpine-release") then
		return "apk add"
	elseif M.exists("/etc/arch-release") then
		return "sudo pacman -S --noconfirm"
	elseif M.exists("/etc/debian_version") then
		return "sudo apt update && sudo apt install -y"
	elseif M.exists("/etc/fedora-release") or M.exists("/etc/redhat-release") then
		return "sudo dnf install -y"
	elseif M.exists("/etc/SuSE-release") or M.exists("/etc/os-release") then
		local f = io.open("/etc/os-release", "r")
		if f then
			local content = f:read("*a") or ""
			f:close()
			local lower = content:lower()
			if lower:find("alpine", 1, true) then return "apk add" end
			if lower:find("arch", 1, true) or lower:find("manjaro", 1, true) then return "sudo pacman -S --noconfirm" end
			if lower:find("debian", 1, true) or lower:find("ubuntu", 1, true) then return "sudo apt update && sudo apt install -y" end
			if lower:find("fedora", 1, true) or lower:find("rhel", 1, true) or lower:find("rocky", 1, true) or lower:find("alma", 1, true) then
				return "sudo dnf install -y"
			end
			if lower:find("opensuse", 1, true) or lower:find("sles", 1, true) then return "sudo zypper install -y" end
			if lower:find("void", 1, true) then return "sudo xbps-install -Sy" end
		end
	end
	return nil
end
local function bsd_pkg_cmd(plat, freebsd_pkg, openbsd_pkg, netbsd_pkg)
	if plat.bsd == "openbsd" then
		return "doas pkg_add " .. openbsd_pkg
	elseif plat.bsd == "netbsd" then
		return "pkgin -y install " .. netbsd_pkg
	end
	return "pkg install -y " .. freebsd_pkg
end
function M.manual_install_guide(tool, plat)
	local p = plat or M.get_platform()
	local prefix = p.is_linux and linux_pkg_prefix() or nil
	if tool == "ctags" then
		if p.is_win then
			return "Install Universal Ctags on Windows via `winget install UniversalCtags.UniversalCtags`, `scoop install universal-ctags`, or `choco install universal-ctags`."
		elseif p.is_mac then
			return "Install Universal Ctags on macOS via `brew install universal-ctags`."
		elseif p.is_bsd then
			return "Install Universal Ctags on " .. (p.bsd or "BSD") .. " via `" .. bsd_pkg_cmd(p, "universal-ctags", "ctags", "universal-ctags") .. "`."
		elseif p.is_linux then
			if prefix then
				local pkg = prefix:find("pacman", 1, true) and "ctags" or "universal-ctags"
				return "Install Universal Ctags on Linux via `" .. prefix .. " " .. pkg .. "`."
			end
			return "Install Universal Ctags via your Linux distribution's package manager (package `universal-ctags` or `ctags`)."
		end
		return "Install Universal Ctags for " .. tostring(p.os) .. "/" .. tostring(p.arch or p.raw_arch) .. " using your system package manager or build from source."
	end
	if tool == "imagemagick" then
		if p.is_win then
			return "Install ImageMagick on Windows via `winget install ImageMagick.ImageMagick`, `scoop install imagemagick`, or `choco install imagemagick`."
		elseif p.is_mac then
			return "Install ImageMagick on macOS via `brew install imagemagick`."
		elseif p.is_bsd then
			return "Install ImageMagick on " .. (p.bsd or "BSD") .. " via `" .. bsd_pkg_cmd(p, "ImageMagick7", "ImageMagick", "ImageMagick") .. "`."
		elseif p.is_linux then
			if prefix then
				return "Install ImageMagick on Linux via `" .. prefix .. " imagemagick`."
			end
			return "Install ImageMagick via your Linux distribution's package manager (package `imagemagick`)."
		end
		return "Install ImageMagick for " .. tostring(p.os) .. "/" .. tostring(p.arch or p.raw_arch) .. " using your system package manager."
	end
	if tool == "rust-analyzer" then
		if p.is_bsd then
			return "Install `rust-analyzer` on " .. (p.bsd or "BSD") .. " via `rustup component add rust-analyzer` or `" .. bsd_pkg_cmd(p, "rust-analyzer", "rust-analyzer", "rust-analyzer") .. "`."
		elseif p.is_win then
			return "Install `rust-analyzer` on Windows via `rustup component add rust-analyzer`, `winget install Rustlang.RustAnalyzer`, or `scoop install rust-analyzer`."
		elseif p.is_mac then
			return "Install `rust-analyzer` on macOS via `rustup component add rust-analyzer` or `brew install rust-analyzer`."
		elseif p.is_linux then
			local base = prefix and (" via `" .. prefix .. " rust-analyzer` or") or " via"
			return "Install `rust-analyzer` on Linux" .. base .. " `rustup component add rust-analyzer`."
		end
		return "Install `rust-analyzer` via `rustup component add rust-analyzer` or build from source."
	end
	if tool == "clangd" then
		if p.is_win then
			return "Install `clangd` on Windows via `winget install LLVM.LLVM`, `scoop install llvm`, or `choco install llvm`."
		elseif p.is_mac then
			return "Install `clangd` on macOS via `brew install llvm` (or Xcode Command Line Tools)."
		elseif p.is_bsd then
			return "Install `clangd` on " .. (p.bsd or "BSD") .. " via `" .. bsd_pkg_cmd(p, "llvm", "llvm", "clang") .. "`."
		elseif p.is_linux then
			if prefix then
				local pkg = prefix:find("apt", 1, true) and "clangd" or "clang"
				return "Install `clangd` on Linux via `" .. prefix .. " " .. pkg .. "`."
			end
			return "Install `clangd` via your Linux distribution's package manager (`clangd` or `llvm`/`clang`)."
		end
		return "Install `clangd` using your system package manager or LLVM release binaries."
	end
	if tool == "lua-language-server" or tool == "lua_ls" then
		if p.is_win then
			return "Install `lua-language-server` on Windows via `winget install LuaLS.lua-language-server`, `scoop install lua-language-server`, or `choco install lua-language-server`."
		elseif p.is_mac then
			return "Install `lua-language-server` on macOS via `brew install lua-language-server`."
		elseif p.is_bsd then
			return "Install `lua-language-server` on " .. (p.bsd or "BSD") .. " via `" .. bsd_pkg_cmd(p, "lua-language-server", "lua-language-server", "lua-language-server") .. "`."
		elseif p.is_linux then
			if prefix then
				return "Install `lua-language-server` on Linux via `" .. prefix .. " lua-language-server`."
			end
			return "Install `lua-language-server` via your Linux package manager or from LuaLS releases on GitHub."
		end
		return "Install `lua-language-server` via your package manager or LuaLS GitHub releases."
	end
	if tool == "gopls" then
		if p.is_win then
			return "Install Go (`winget install GoLang.Go` or `scoop install go`), then run `go install golang.org/x/tools/gopls@latest`."
		elseif p.is_mac then
			return "Install `gopls` on macOS via `brew install gopls` (or install Go with `brew install go` and run `go install golang.org/x/tools/gopls@latest`)."
		elseif p.is_bsd then
			return "Install Go on " .. (p.bsd or "BSD") .. " via `" .. bsd_pkg_cmd(p, "go", "go", "go") .. "` and run `go install golang.org/x/tools/gopls@latest`."
		elseif p.is_linux then
			local base = prefix and ("Install Go via `" .. prefix .. " golang` (or `go`), then run ") or "Install Go, then run "
			return base .. "`go install golang.org/x/tools/gopls@latest`."
		end
		return "Install Go and run `go install golang.org/x/tools/gopls@latest`."
	end
	if tool == "pyright" then
		if p.is_win then
			return "Install Node.js (`winget install OpenJS.NodeJS.LTS` or `scoop install nodejs-lts`), then run `npm install -g pyright` (or `pip install pyright`)."
		elseif p.is_mac then
			return "Install `pyright` on macOS via `brew install pyright` (or install Node.js and run `npm install -g pyright`)."
		elseif p.is_bsd then
			return "Install Node.js on " .. (p.bsd or "BSD") .. " via `" .. bsd_pkg_cmd(p, "node", "node", "nodejs") .. "` and run `npm install -g pyright`."
		elseif p.is_linux then
			local base = prefix and ("Install Node.js/npm via `" .. prefix .. " nodejs npm` (or `nodejs`), then run ") or "Install Node.js/npm, then run "
			return base .. "`npm install -g pyright` (or `pip install pyright`)."
		end
		return "Install Node.js/npm and run `npm install -g pyright`."
	end
	if tool == "tree-sitter" or tool == "c_compiler" then
		if p.is_win then
			return "Install a C compiler on Windows via `winget install LLVM.LLVM` (or `winget install BrechtSanders.WinLibs.POSIX.UCRT` / Visual Studio Build Tools) so tree-sitter grammars can compile."
		elseif p.is_mac then
			return "Install Xcode Command Line Tools (`xcode-select --install`) or `brew install llvm` so tree-sitter grammars can compile."
		elseif p.is_bsd then
			return "Install a C compiler on " .. (p.bsd or "BSD") .. " via `" .. bsd_pkg_cmd(p, "gcc", "gcc", "gcc") .. "`."
		elseif p.is_linux then
			if prefix then
				local pkg = prefix:find("apt", 1, true) and "build-essential" or "gcc"
				return "Install a C compiler on Linux via `" .. prefix .. " " .. pkg .. "` so tree-sitter grammars can compile."
			end
			return "Install a C compiler (`gcc` or `clang`) via your Linux distribution's package manager."
		end
		return "Install a C compiler (`gcc` or `clang`) for " .. tostring(p.os) .. "/" .. tostring(p.arch or p.raw_arch) .. "."
	end
	return "Install `" .. tostring(tool) .. "` using your system package manager for " .. tostring(p.os) .. "/" .. tostring(p.arch or p.raw_arch) .. "."
end
local function sys_setup()
	local os_name, arch_name, os_info = M.get_os()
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
	return SYS
end
M.SYS = sys_setup()
local BinDir = M.norm_path(vim.fn.stdpath("config") .. "/bin")
M.mkdir_p(BinDir)
M.BinDir = BinDir

return M
