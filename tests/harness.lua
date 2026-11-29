-- Minimal headless test harness: tiers, async await, sandboxing, loopback HTTP server, fixture builders.
local uv = vim.uv
local H = { tests = {}, root = nil }

local SKIP = {}
H.SKIP = SKIP

-- ---------------------------------------------------------------------------
-- Registration
-- ---------------------------------------------------------------------------
local function register(tier, name, fn, flags)
	H.tests[#H.tests + 1] = { tier = tier, name = name, fn = fn, flags = flags or {} }
end
function H.test(name, fn) register("unit", name, fn) end
--- Unit test that needs a POSIX host (shell-script fakes, chmod semantics, symlinks).
function H.unix(name, fn) register("unit", name, fn, { unix = true }) end
function H.online(name, fn) register("online", name, fn) end
function H.integration(name, fn) register("integration", name, fn) end
function H.skip(reason) error({ [SKIP] = true, reason = reason or "skipped" }, 0) end
function H.is_windows() return vim.fn.has("win32") == 1 end

-- ---------------------------------------------------------------------------
-- Assertions
-- ---------------------------------------------------------------------------
local function fmt(v) return type(v) == "string" and string.format("%q", v) or vim.inspect(v) end
function H.eq(actual, expected, msg)
	if not vim.deep_equal(actual, expected) then
		error(string.format("%sexpected %s\n       got      %s", msg and (msg .. ": ") or "", fmt(expected), fmt(actual)), 2)
	end
end
function H.ne(actual, unexpected, msg)
	if vim.deep_equal(actual, unexpected) then
		error(string.format("%sdid not expect %s", msg and (msg .. ": ") or "", fmt(actual)), 2)
	end
end
function H.ok(cond, msg) if not cond then error(msg or "assertion failed", 2) end end
function H.nok(cond, msg) if cond then error(msg or "expected falsy value", 2) end end
function H.has(str, sub, msg)
	if type(str) ~= "string" or not str:find(sub, 1, true) then
		error(string.format("%sexpected %s to contain %q", msg and (msg .. ": ") or "", fmt(str), sub), 2)
	end
end
function H.lacks(str, sub, msg)
	if type(str) == "string" and str:find(sub, 1, true) then
		error(string.format("%sexpected %s NOT to contain %q", msg and (msg .. ": ") or "", fmt(str), sub), 2)
	end
end
function H.matches(str, pat, msg)
	if type(str) ~= "string" or not str:match(pat) then
		error(string.format("%sexpected %s to match pattern %q", msg and (msg .. ": ") or "", fmt(str), pat), 2)
	end
end

-- ---------------------------------------------------------------------------
-- Output capture (info lines shown by the runner; notify/echo stubs)
-- ---------------------------------------------------------------------------
H.current = nil
function H.info(fmt_s, ...)
	local line = select("#", ...) > 0 and string.format(fmt_s, ...) or tostring(fmt_s)
	if H.current then H.current.info[#H.current.info + 1] = line end
end
H.notifications = {}
function H.notified(sub, level)
	for _, n in ipairs(H.notifications) do
		if n.msg:find(sub, 1, true) and (level == nil or n.level == level) then return n end
	end
	return nil
end

-- ---------------------------------------------------------------------------
-- Async
-- ---------------------------------------------------------------------------
--- Run an async starter `start(cb)` and block (pumping the event loop) until cb fires; returns cb's arguments.
function H.await(start, timeout_ms)
	local result, done = nil, false
	start(function(...)
		result = vim.F.pack_len(...)
		done = true
	end)
	local ok = vim.wait(timeout_ms or 30000, function() return done end, 5)
	if not ok then
		error(string.format("timed out after %d ms waiting for async callback", timeout_ms or 30000), 2)
	end
	return vim.F.unpack_len(result)
end
function H.wait_for(cond, timeout_ms, msg)
	if not vim.wait(timeout_ms or 10000, cond, 5) then
		error(msg or "timed out waiting for condition", 2)
	end
end
function H.sleep(ms) vim.wait(ms, function() return false end, 5) end

-- ---------------------------------------------------------------------------
-- Filesystem helpers
-- ---------------------------------------------------------------------------
local counter = 0
function H.init_root()
	local base = (uv.os_tmpdir() or "/tmp"):gsub("\\", "/")
	H.root = string.format("%s/nvim-bootstrap-tests-%d-%d", base, uv.os_getpid(), math.random(1e6))
	vim.fn.mkdir(H.root, "p")
end
function H.cleanup_root()
	if H.root then require("helpers").rm_rf(H.root) end
end
function H.tmpdir(label)
	counter = counter + 1
	local d = string.format("%s/%03d_%s", H.root, counter, (label or "t"):gsub("[^%w_%-]", "_"))
	vim.fn.mkdir(d, "p")
	return d
end
function H.write(path, content, mode)
	vim.fn.mkdir(vim.fs.dirname(path), "p")
	local f = assert(io.open(path, "wb"))
	f:write(content or "")
	f:close()
	if mode then uv.fs_chmod(path, mode) end
	return path
end
function H.read(path)
	local f = io.open(path, "rb")
	if not f then return nil end
	local d = f:read("*a")
	f:close()
	return d
end
--- POSIX shell-script stand-in for a native executable.
function H.fake_exe(path, body, mode)
	if H.is_windows() then H.skip("shell-script fakes need a POSIX host") end
	return H.write(path, "#!/bin/sh\n" .. body .. "\n", mode or 493)
end
function H.exists(path) return uv.fs_stat(path) ~= nil end
function H.mode(path)
	local st = uv.fs_stat(path)
	return st and (st.mode % 512) or nil
end
function H.run(cmd, opts)
	opts = opts or {}
	opts.text = opts.text ~= false
	return vim.system(cmd, opts):wait(opts.wait or 60000)
end
function H.have(tool) return vim.fn.executable(tool) == 1 end
function H.need(tool)
	if not H.have(tool) then H.skip(tool .. " not available") end
end

-- ---------------------------------------------------------------------------
-- Archive fixtures
-- ---------------------------------------------------------------------------
--- Build an archive of the *contents* of `srcdir`. kind: tar|tar.gz|tar.xz|tar.bz2|zip
function H.make_archive(kind, srcdir, out)
	local Helpers = require("helpers")
	if kind == "zip" then
		local py = Helpers.find_python()
		if py then
			local script = [[
import sys, os, zipfile
src, out = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for root, dirs, files in os.walk(src):
        for f in files:
            full = os.path.join(root, f)
            z.write(full, os.path.relpath(full, src))
]]
			local r = H.run({ py, "-c", script, srcdir, out })
			if r.code ~= 0 then error("zip fixture failed: " .. (r.stderr or "")) end
			return out
		end
		if H.have("zip") then
			local r = H.run({ "zip", "-qr", out, "." }, { cwd = srcdir })
			if r.code ~= 0 then error("zip fixture failed: " .. (r.stderr or "")) end
			return out
		end
		H.skip("no python or zip to build a zip fixture")
	end
	H.need("tar")
	local flag = ({ tar = "-cf", ["tar.gz"] = "-czf", ["tar.xz"] = "-cJf", ["tar.bz2"] = "-cjf" })[kind]
	local r = H.run({ "tar", flag, out, "-C", srcdir, "." })
	if r.code ~= 0 then H.skip("tar cannot build " .. kind .. ": " .. vim.trim(r.stderr or "")) end
	return out
end
--- Single-file compression: kind gz|xz|bz2
function H.make_compressed(kind, file, out)
	local tool = ({ gz = "gzip", xz = "xz", bz2 = "bzip2" })[kind]
	H.need(tool)
	local r = H.run({ tool, "-c", file }, { text = false })
	if r.code ~= 0 then H.skip(tool .. " failed: " .. vim.trim(r.stderr or "")) end
	H.write(out, r.stdout)
	return out
end
--- All 256 byte values repeated: catches text-mode / truncation corruption.
function H.binary_blob(n)
	local t = {}
	for i = 0, (n or 4096) - 1 do t[#t + 1] = string.char(i % 256) end
	return table.concat(t)
end

-- ---------------------------------------------------------------------------
-- Loopback HTTP server
-- ---------------------------------------------------------------------------
--- handler(req) -> { status?, body?, headers?, delay?(ms), hang?(bool), reason? }
function H.serve(handler)
	local srv = uv.new_tcp()
	assert(srv:bind("127.0.0.1", 0))
	local sock = srv:getsockname()
	local S = { port = sock.port, hits = {}, clients = {}, base = "http://127.0.0.1:" .. sock.port }
	srv:listen(64, function(err)
		if err then return end
		local c = uv.new_tcp()
		srv:accept(c)
		S.clients[#S.clients + 1] = c
		local buf = ""
		c:read_start(function(rerr, chunk)
			if rerr or not chunk then
				if not c:is_closing() then c:close() end
				return
			end
			buf = buf .. chunk
			local hdr_end = buf:find("\r\n\r\n", 1, true)
			if not hdr_end then return end
			c:read_stop()
			local head = buf:sub(1, hdr_end - 1)
			local method, path = head:match("^(%u+) (%S+)")
			local headers = {}
			for line in head:gmatch("[^\r\n]+") do
				local k, v = line:match("^([^:]+):%s*(.*)$")
				if k then headers[k:lower()] = v end
			end
			local req = { method = method, path = path, headers = headers }
			S.hits[#S.hits + 1] = req
			local res = handler(req) or { status = 404, reason = "Not Found", body = "nope" }
			if res.hang then return end
			local function send()
				local body = res.body or ""
				local lines = { string.format("HTTP/1.1 %d %s", res.status or 200, res.reason or "OK") }
				local hs = vim.tbl_extend("force", { ["Content-Length"] = tostring(#body), Connection = "close" }, res.headers or {})
				for k, v in pairs(hs) do lines[#lines + 1] = k .. ": " .. v end
				local payload = table.concat(lines, "\r\n") .. "\r\n\r\n" .. (method == "HEAD" and "" or body)
				c:write(payload, function()
					if not c:is_closing() then
						c:shutdown(function() if not c:is_closing() then c:close() end end)
					end
				end)
			end
			if res.delay then
				local t = uv.new_timer()
				t:start(res.delay, 0, function() t:close(); send() end)
			else
				send()
			end
		end)
	end)
	function S.close()
		for _, c in ipairs(S.clients) do if not c:is_closing() then c:close() end end
		if not srv:is_closing() then srv:close() end
	end
	return S
end

-- ---------------------------------------------------------------------------
-- State isolation: every test starts from, and returns to, the same global state
-- ---------------------------------------------------------------------------
local function shallow(t) return vim.tbl_extend("force", {}, t) end
local orig_notify, orig_echo = vim.notify, vim.api.nvim_echo
function H.begin(test)
	local Helpers = require("helpers")
	local saved = {
		bin_dir = Helpers.BinDir,
		path = vim.env.PATH,
		sys = rawget(_G, "SYS"),
		os_cache = Helpers._os_cache,
		gh_dl = Helpers.GITHUB_DL,
		gh_api = Helpers.GITHUB_API,
		loop = Helpers.allow_loopback_http,
		cwd = vim.fn.getcwd(),
		lsp_start = vim.lsp.start,
		hooks = {},
	}
	for _, name in ipairs({ "lsp", "ctags", "syntax_highlighting" }) do
		local mod = package.loaded[name]
		if mod and mod.hooks then saved.hooks[name] = shallow(mod.hooks) end
	end
	local lsp = package.loaded["lsp"]
	local saved_node = lsp and { v = lsp.NODE_VERSION, d = lsp.NODE_DIST }
	H.notifications = {}
	vim.notify = function(msg, level) H.notifications[#H.notifications + 1] = { msg = tostring(msg), level = level or vim.log.levels.INFO } end
	vim.api.nvim_echo = function() end
	H.current = { name = test.name, info = {} }
	-- Every test gets a private bin dir so the user's real <config>/bin is never touched.
	Helpers.BinDir = H.tmpdir("bin")
	if lsp then lsp.hooks.dump_dir = H.tmpdir("dumps") end
	for _, name in ipairs({ "lsp", "ctags", "syntax_highlighting" }) do
		local mod = package.loaded[name]
		if mod and mod.reset_cache then mod.reset_cache() end
		if mod and mod._reset_state then mod._reset_state() end
		if mod and mod.reset_failures then mod.reset_failures() end
	end
	return function()
		Helpers.BinDir = saved.bin_dir
		vim.env.PATH = saved.path
		_G.SYS = saved.sys
		Helpers._os_cache = saved.os_cache
		Helpers.GITHUB_DL = saved.gh_dl
		Helpers.GITHUB_API = saved.gh_api
		Helpers.allow_loopback_http = saved.loop
		vim.lsp.start = saved.lsp_start
		pcall(vim.cmd, "cd " .. vim.fn.fnameescape(saved.cwd))
		for name, h in pairs(saved.hooks) do
			local mod = package.loaded[name]
			for k in pairs(mod.hooks) do mod.hooks[k] = nil end
			for k, v in pairs(h) do mod.hooks[k] = v end
		end
		if lsp and saved_node then lsp.NODE_VERSION, lsp.NODE_DIST = saved_node.v, saved_node.d end
		-- Handlers registered by setup() functions must not leak into later tests (they would react to their FileType events).
		for _, g in ipairs({ "LSPBootstrap", "CSyntax", "PYSyntax", "RSSyntax", "MDSyntax" }) do
			pcall(vim.api.nvim_del_augroup_by_name, g)
		end
		for _, c in ipairs({ "LspBootstrapRetry", "CtagsBootstrap", "Cctags", "Pyctags" }) do
			pcall(vim.api.nvim_del_user_command, c)
		end
		for _, b in ipairs(vim.api.nvim_list_bufs()) do
			if b ~= 1 and vim.api.nvim_buf_is_valid(b) then pcall(vim.api.nvim_buf_delete, b, { force = true }) end
		end
		vim.notify, vim.api.nvim_echo = orig_notify, orig_echo
	end
end

-- ---------------------------------------------------------------------------
-- Runner
-- ---------------------------------------------------------------------------
local function out(s) io.stdout:write(s, "\n") end
H.out = out
function H.run_all(opts)
	local counts = { pass = 0, fail = 0, skip = 0 }
	local failures = {}
	local t_start = uv.hrtime()
	for _, t in ipairs(H.tests) do
		local selected = opts.tiers[t.tier] and (not opts.filter or t.name:lower():find(opts.filter:lower(), 1, true))
		if selected then
			if t.flags.unix and H.is_windows() then
				counts.skip = counts.skip + 1
				out(string.format("SKIP  [%s] %s  -- POSIX-only test", t.tier, t.name))
			else
				local restore = H.begin(t)
				local t0 = uv.hrtime()
				local ok, err = xpcall(t.fn, function(e)
					if type(e) == "table" and e[SKIP] then return e end
					return { msg = tostring(e), tb = debug.traceback("", 2) }
				end)
				local ms = (uv.hrtime() - t0) / 1e6
				local info = H.current.info
				local notes = H.notifications
				restore()
				if ok then
					counts.pass = counts.pass + 1
					if opts.verbose or t.tier ~= "unit" then
						out(string.format("PASS  [%s] %s (%.0f ms)", t.tier, t.name, ms))
						for _, l in ipairs(info) do out("        " .. l) end
					end
				elseif type(err) == "table" and err[SKIP] then
					counts.skip = counts.skip + 1
					out(string.format("SKIP  [%s] %s  -- %s", t.tier, t.name, err.reason))
				else
					counts.fail = counts.fail + 1
					failures[#failures + 1] = t.name
					out(string.format("FAIL  [%s] %s (%.0f ms)", t.tier, t.name, ms))
					for line in (err.msg .. "\n"):gmatch("(.-)\n") do out("        " .. line) end
					for _, l in ipairs(info) do out("        info: " .. l) end
					local shown = 0
					for _, n in ipairs(notes) do
						if shown < 6 then out("        notify: " .. n.msg:sub(1, 300)); shown = shown + 1 end
					end
					if opts.verbose then out(err.tb) end
				end
			end
		end
	end
	local secs = (uv.hrtime() - t_start) / 1e9
	out(string.rep("-", 70))
	out(string.format("%d passed, %d failed, %d skipped in %.1fs", counts.pass, counts.fail, counts.skip, secs))
	if #failures > 0 then
		out("FAILED TESTS:")
		for _, n in ipairs(failures) do out("  - " .. n) end
	end
	return counts.fail == 0
end

return H
