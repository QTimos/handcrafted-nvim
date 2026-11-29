-- lsp.lua: server table, launcher resolution, bootstrap state machine, setup(), and every installer pipeline
-- (download -> extract -> place -> verify) run end-to-end against a loopback release server.
local H = require("harness")
local Helpers = require("helpers")
local F = require("fakes")
local Lsp = require("lsp")

local function join(...) return Helpers.join_path(...) end
local function with_path(dir) vim.env.PATH = dir end
local function stub(tbl, key, val)
	local old = tbl[key]
	tbl[key] = val
	return function() tbl[key] = old end
end
--- Hide every system tool: PATH becomes an empty directory.
local function empty_path()
	local d = H.tmpdir("emptypath")
	with_path(d)
	return d
end

-- ===========================================================================
-- Server table / launcher resolution
-- ===========================================================================
H.test("build_servers_table: shape (keys, names, install hooks, markers); no stray 'filetypes' key needed", function()
	local s = Lsp.build_servers_table()
	local expect = { python = "pyright", rust = "rust-analyzer", c = "clangd", go = "gopls", lua = "lua_ls" }
	for key, name in pairs(expect) do
		H.ok(s[key], "missing server " .. key)
		H.eq(s[key].name, name)
		H.eq(type(s[key].get_cmd), "function")
		H.eq(type(s[key].install), "function")
		H.ok(#s[key].root_markers > 0, key .. " needs root markers")
	end
	H.eq(s.lua.settings.Lua.diagnostics.globals, { "vim" })
end)

H.unix("get_cmd: nothing installed anywhere -> nil for every server", function()
	empty_path()
	for key, server in pairs(Lsp.build_servers_table()) do
		H.eq(server.get_cmd(), nil, key)
	end
end)

H.unix("get_cmd: local install is used, with the right arguments, for every server", function()
	empty_path()
	local bin = Helpers.get_bin_dir()
	local paths = {
		rust = join(bin, "rust-analyzer_dist", "rust-analyzer"),
		c = join(bin, "clangd_dist", "bin", "clangd"),
		go = join(bin, "gopls"),
		lua = join(bin, "lua-language-server-dist", "bin", "lua-language-server"),
	}
	for _, path in pairs(paths) do H.fake_exe(path, "exit 0") end
	local s = Lsp.build_servers_table()
	for key, path in pairs(paths) do H.eq(s[key].get_cmd(), { path }, key) end
end)

H.unix("get_cmd: falls back to the system binary, and a local install wins over it", function()
	local sysdir = H.tmpdir("sys")
	H.fake_exe(sysdir .. "/clangd", "exit 0")
	H.fake_exe(sysdir .. "/pyright-langserver", "exit 0")
	with_path(sysdir)
	local s = Lsp.build_servers_table()
	H.eq(s.c.get_cmd(), { sysdir .. "/clangd" })
	H.eq(s.python.get_cmd(), { sysdir .. "/pyright-langserver", "--stdio" })
	local local_clangd = join(Helpers.get_bin_dir(), "clangd_dist", "bin", "clangd")
	H.fake_exe(local_clangd, "exit 0")
	H.eq(s.c.get_cmd(), { local_clangd })
end)

H.unix("get_cmd: an empty (0-byte) or non-executable local file is not a usable binary", function()
	empty_path()
	local bin = Helpers.get_bin_dir()
	H.write(join(bin, "clangd_dist", "bin", "clangd"), "", 493)
	H.write(join(bin, "gopls"), "#!/bin/sh\n", 420) -- 0644
	local s = Lsp.build_servers_table()
	H.eq(s.c.get_cmd(), nil)
	H.eq(s.go.get_cmd(), nil)
end)

H.unix("pyright get_cmd: node + langserver.index.js (bundled node preferred, then system node, then shim, then system server)", function()
	local sysdir = H.tmpdir("sys")
	with_path(sysdir)
	local bin = Helpers.get_bin_dir()
	local entry = join(bin, "node_modules", "pyright", "langserver.index.js")
	local shim = join(bin, "node_modules", ".bin", "pyright-langserver")
	local bundled = join(bin, "node_dist", "bin", "node")
	local function cmd() return Lsp.build_servers_table().python.get_cmd() end

	H.eq(cmd(), nil, "nothing installed")

	H.write(entry, "// js")
	H.eq(cmd(), nil, "entry script but no node anywhere cannot run")

	H.fake_exe(sysdir .. "/node", "exit 0")
	H.eq(cmd(), { sysdir .. "/node", entry, "--stdio" }, "system node")

	H.fake_exe(bundled, "exit 0")
	H.eq(cmd(), { bundled, entry, "--stdio" }, "bundled node beats system node")

	vim.uv.fs_unlink(bundled); vim.uv.fs_unlink(sysdir .. "/node"); vim.uv.fs_unlink(entry)
	H.fake_exe(shim, "exit 0")
	H.eq(cmd(), nil, "a shim needs node as well")
	H.fake_exe(sysdir .. "/node", "exit 0")
	H.eq(cmd(), { shim, "--stdio" }, "shim + node")

	vim.uv.fs_unlink(shim)
	H.fake_exe(sysdir .. "/pyright-langserver", "exit 0")
	H.eq(cmd(), { sysdir .. "/pyright-langserver", "--stdio" }, "system server")
end)

-- ===========================================================================
-- start_for_buffer
-- ===========================================================================
local function capture_start()
	local calls = {}
	vim.lsp.start = function(cfg, opts)
		calls[#calls + 1] = { cfg = cfg, opts = opts }
		return 1
	end
	return calls
end

H.test("start_for_buffer: config content, root detection from markers, no unsupported keys", function()
	local calls = capture_start()
	local proj = H.tmpdir("proj")
	vim.fn.mkdir(proj .. "/src/deep", "p")
	H.write(proj .. "/MARKER_x", "")
	local buf = vim.api.nvim_create_buf(true, false)
	vim.api.nvim_buf_set_name(buf, proj .. "/src/deep/a.lua")
	local server = { name = "stub", root_markers = { "MARKER_x" }, settings = { a = { b = 1 } }, filetypes = { "lua" } }
	Lsp.start_for_buffer(server, { "/bin/stub", "--x" }, buf)
	H.eq(#calls, 1)
	H.eq(calls[1].cfg.name, "stub")
	H.eq(calls[1].cfg.cmd, { "/bin/stub", "--x" })
	H.eq(calls[1].cfg.root_dir, Helpers.norm_path(proj))
	H.eq(calls[1].cfg.settings, { a = { b = 1 } })
	H.eq(calls[1].cfg.filetypes, nil, "`filetypes` is not a vim.lsp.start key")
	H.eq(calls[1].opts, { bufnr = buf })
end)

H.test("start_for_buffer: no marker -> directory of the file; unnamed buffer -> cwd; invalid buffer -> nothing", function()
	local calls = capture_start()
	local d = H.tmpdir("nomarker")
	local buf = vim.api.nvim_create_buf(true, false)
	vim.api.nvim_buf_set_name(buf, d .. "/a.lua")
	Lsp.start_for_buffer({ name = "s", root_markers = { "NO_SUCH_MARKER_zz" } }, { "x" }, buf)
	H.eq(calls[1].cfg.root_dir, Helpers.norm_path(d))
	local cwd = H.tmpdir("cwd")
	vim.cmd("cd " .. vim.fn.fnameescape(cwd))
	local unnamed = vim.api.nvim_create_buf(true, false)
	Lsp.start_for_buffer({ name = "s", root_markers = { "NO_SUCH_MARKER_zz" } }, { "x" }, unnamed)
	H.eq(calls[2].cfg.root_dir, Helpers.norm_path(cwd))
	local dead = vim.api.nvim_create_buf(true, false)
	vim.api.nvim_buf_delete(dead, { force = true })
	Lsp.start_for_buffer({ name = "s", root_markers = {} }, { "x" }, dead)
	H.eq(#calls, 2, "a deleted buffer must not start a client")
end)

-- ===========================================================================
-- bootstrap_and_start state machine (stub server + scripted installer)
-- ===========================================================================
local function stub_server(opts)
	opts = opts or {}
	local s = { name = opts.name or "stubls", root_markers = {}, installs = 0, pending = nil, cmd = opts.cmd }
	s.get_cmd = function() return s.cmd end
	if not opts.no_install then
		s.install = function(bin_dir, cb)
			s.installs = s.installs + 1
			s.last_bin_dir = bin_dir
			s.pending = cb
			if opts.sync then cb(opts.sync.ok, opts.sync.err) end
		end
	end
	return s
end
local function newbuf() return vim.api.nvim_create_buf(true, false) end

H.test("bootstrap_and_start: an existing binary starts immediately and never installs", function()
	local calls = capture_start()
	local s = stub_server({ cmd = { "/x/ls" } })
	local b = newbuf()
	Lsp.bootstrap_and_start(s, b)
	H.eq(#calls, 1)
	H.eq(calls[1].cfg.cmd, { "/x/ls" })
	H.eq(s.installs, 0)
end)

H.test("bootstrap_and_start: concurrent buffers share ONE install and all get started afterwards", function()
	local calls = capture_start()
	local s = stub_server()
	local bufs = { newbuf(), newbuf(), newbuf() }
	for _, b in ipairs(bufs) do Lsp.bootstrap_and_start(s, b) end
	H.eq(s.installs, 1)
	H.eq(#calls, 0, "nothing starts before the install finished")
	H.eq(s.last_bin_dir, Helpers.get_bin_dir())
	s.cmd = { "/installed/ls" }
	s.pending(true, nil)
	H.wait_for(function() return #calls == 3 end, 5000, "all waiting buffers should start")
	local started = {}
	for _, c in ipairs(calls) do started[c.opts.bufnr] = true; H.eq(c.cfg.cmd, { "/installed/ls" }) end
	for _, b in ipairs(bufs) do H.ok(started[b], "buffer " .. b .. " not started") end
	H.wait_for(function() return H.notified("installed") end, 5000)
end)

H.test("bootstrap_and_start: a FAILED install is not retried on every new buffer; reset_failures re-arms it", function()
	local calls = capture_start()
	local s = stub_server()
	Lsp.bootstrap_and_start(s, newbuf())
	s.pending(false, "boom: no network")
	H.wait_for(function() return H.notified("boom: no network", vim.log.levels.ERROR) end, 5000, "failure must be reported")
	H.eq(#calls, 0)
	for _ = 1, 5 do Lsp.bootstrap_and_start(s, newbuf()) end
	H.eq(s.installs, 1, "must not re-download on every FileType event")
	Lsp.reset_failures()
	Lsp.bootstrap_and_start(s, newbuf())
	H.eq(s.installs, 2)
	s.cmd = { "/ok" }
	s.pending(true)
	H.wait_for(function() return #calls == 1 end, 5000)
end)

H.test("bootstrap_and_start: install 'succeeds' but no launcher resolves -> error + treated as failed", function()
	local calls = capture_start()
	local s = stub_server()
	Lsp.bootstrap_and_start(s, newbuf())
	s.pending(true)
	H.wait_for(function() return H.notified("launcher could not be resolved", vim.log.levels.ERROR) end, 5000)
	Lsp.bootstrap_and_start(s, newbuf())
	H.eq(s.installs, 1)
	H.eq(#calls, 0)
end)

H.test("bootstrap_and_start: buffers wiped while installing are skipped quietly", function()
	local calls = capture_start()
	local s = stub_server()
	local keep, gone = newbuf(), newbuf()
	Lsp.bootstrap_and_start(s, keep)
	Lsp.bootstrap_and_start(s, gone)
	vim.api.nvim_buf_delete(gone, { force = true })
	s.cmd = { "/ok" }
	s.pending(true)
	H.wait_for(function() return #calls >= 1 end, 5000)
	H.sleep(50)
	H.eq(#calls, 1)
	H.eq(calls[1].opts.bufnr, keep)
end)

H.test("bootstrap_and_start: after a successful install later buffers start without installing again", function()
	local calls = capture_start()
	local s = stub_server()
	Lsp.bootstrap_and_start(s, newbuf())
	s.cmd = { "/ok" }
	s.pending(true)
	H.wait_for(function() return #calls == 1 end, 5000)
	Lsp.bootstrap_and_start(s, newbuf())
	H.eq(#calls, 2)
	H.eq(s.installs, 1)
end)

H.test("bootstrap_and_start: a server without an installer only warns", function()
	capture_start()
	local s = stub_server({ no_install = true })
	Lsp.bootstrap_and_start(s, newbuf())
	H.ok(H.notified("no auto-install", vim.log.levels.WARN))
end)

H.test("bootstrap_and_start: an installer that calls back synchronously still works", function()
	local calls = capture_start()
	local s = stub_server({ sync = { ok = false, err = "sync failure" } })
	Lsp.bootstrap_and_start(s, newbuf())
	H.wait_for(function() return H.notified("sync failure") end, 5000)
	Lsp.bootstrap_and_start(s, newbuf())
	H.eq(s.installs, 1)
	H.eq(#calls, 0)
end)

-- ===========================================================================
-- setup(): autocmds, command, buffer-local keymaps
-- ===========================================================================
H.unix("setup: FileType starts the right server (cpp shares clangd), puts bin dir on PATH, defines :LspBootstrapRetry", function()
	local calls = capture_start()
	local sysdir = H.tmpdir("sys")
	H.fake_exe(sysdir .. "/clangd", "exit 0")
	with_path(sysdir)
	Lsp.setup()
	H.ok(Helpers.path_has(vim.env.PATH, Helpers.get_bin_dir()), "bin dir must be on PATH")
	H.eq(vim.fn.exists(":LspBootstrapRetry"), 2)
	vim.cmd("enew")
	vim.bo.filetype = "cpp"
	H.eq(#calls, 1)
	H.eq(calls[1].cfg.name, "clangd")
	H.eq(calls[1].cfg.cmd, { sysdir .. "/clangd" })
	vim.cmd("enew")
	vim.bo.filetype = "c"
	H.eq(#calls, 2)
	-- idempotent: a second setup() must not double-register
	Lsp.setup()
	vim.cmd("enew")
	vim.bo.filetype = "c"
	H.eq(#calls, 3, "clear=true augroup => exactly one handler")
end)

H.test("setup: :LspBootstrapRetry clears the failure flag for the current filetype", function()
	local calls = capture_start()
	empty_path()
	local fake = stub_server({ name = "lua_ls" })
	local real_build = Lsp.build_servers_table
	local restore = stub(Lsp, "build_servers_table", function()
		local t = real_build()
		t.lua = vim.tbl_extend("force", t.lua, { get_cmd = fake.get_cmd, install = fake.install })
		return t
	end)
	local ok, err = pcall(function()
		Lsp.setup()
		vim.cmd("enew")
		vim.bo.filetype = "lua"
		H.eq(fake.installs, 1)
		fake.pending(false, "offline")
		H.wait_for(function() return H.notified("offline") end, 5000)
		vim.cmd("enew")
		vim.bo.filetype = "lua"
		H.eq(fake.installs, 1, "failed -> not retried")
		vim.cmd("LspBootstrapRetry")
		H.eq(fake.installs, 2, ":LspBootstrapRetry retries")
		fake.pending(false, "cleanup") -- finish the job so its progress timer stops
		H.wait_for(function() return H.notified("cleanup") end, 5000)
	end)
	restore()
	H.eq(#calls, 0)
	if not ok then error(err, 0) end
end)

H.test("setup: completion keymaps are BUFFER-local and only for clients that support completion", function()
	if vim.fn.has("nvim-0.11") ~= 1 or not vim.lsp.completion then H.skip("needs Neovim 0.11+") end
	capture_start()
	empty_path()
	Lsp.setup()
	local enabled = {}
	local restores = {
		stub(vim.lsp.completion, "enable", function(...) enabled[#enabled + 1] = { ... } end),
		stub(vim.lsp, "get_client_by_id", function(id)
			if id == 7 then return { id = 7, supports_method = function() return true end } end
			if id == 8 then return { id = 8, supports_method = function() return false end } end
		end),
	}
	local ok, err = pcall(function()
		local with, without, other = newbuf(), newbuf(), newbuf()
		vim.api.nvim_exec_autocmds("LspAttach", { group = "LSPBootstrap", buffer = with, data = { client_id = 7 } })
		vim.api.nvim_exec_autocmds("LspAttach", { group = "LSPBootstrap", buffer = without, data = { client_id = 8 } })
		H.eq(#enabled, 1)
		H.eq({ enabled[1][1], enabled[1][2], enabled[1][3] }, { true, 7, with })
		H.eq(enabled[1][4], { autotrigger = false })
		local function mapped(buf, lhs)
			return vim.api.nvim_buf_call(buf, function()
				local m = vim.fn.maparg(lhs, "i", false, true)
				return type(m) == "table" and m.buffer == 1
			end)
		end
		for _, lhs in ipairs({ "<C-n>", "<Tab>", "<S-Tab>", "<CR>" }) do
			H.ok(mapped(with, lhs), lhs .. " should be mapped in the LSP buffer")
			H.nok(mapped(without, lhs), lhs .. " must not be mapped when completion is unsupported")
			H.nok(mapped(other, lhs), lhs .. " must not leak into other buffers")
		end
	end)
	for _, r in ipairs(restores) do r() end
	if not ok then error(err, 0) end
end)

-- ===========================================================================
-- Installer pipelines against a loopback release server (POSIX hosts)
-- ===========================================================================
--- PATH with only the archive/shell tools the pipelines need: system servers (clangd, node, ...) stay hidden.
local function base_path()
	local d = F.restricted_path(F.BASE_TOOLS)
	with_path(d)
	return d
end
local function fresh_servers() return Lsp.build_servers_table() end
local function run_install(key, timeout)
	local bin_dir = Helpers.get_bin_dir()
	return H.await(function(cb) fresh_servers()[key].install(bin_dir, cb) end, timeout or 120000)
end
local function enable_loopback(srv, names)
	Lsp.hooks.allow_loopback_http = true
	Lsp.hooks.fetch = F.fetcher(srv, names)
end
local function no_litter(bin_dir)
	local bad = {}
	for name in vim.fs.dir(bin_dir) do
		if name:match("^_.*stage$") or name:match("%.part$") then bad[#bad + 1] = name end
	end
	H.eq(bad, {}, "staging leftovers in the bin dir")
end
local function posix_host()
	if H.is_windows() then H.skip("shell-script fakes need a POSIX host") end
	local p = Helpers.get_platform()
	return p
end

H.test("rust-analyzer pipeline: download -> gunzip -> place -> chmod -> verify; install plan goes to dump_dir", function()
	local p = posix_host()
	local name, err, triple = Lsp.rust_analyzer_asset(p)
	if not name then H.skip("no rust-analyzer build for this host: " .. err) end
	base_path()
	local src = H.write(H.tmpdir("s") .. "/rust-analyzer-" .. triple, F.version_script("rust-analyzer 0.0.0-test", 150000), 493)
	local gz = H.make_compressed("gz", src, H.tmpdir("a") .. "/" .. name)
	local srv = F.serve_routes({ ["/dl/" .. name] = H.read(gz) })
	enable_loopback(srv, { "rust-analyzer-other.gz", name })

	local ok, e = run_install("rust")
	H.eq({ ok, e }, { true, nil })
	local bin = join(Helpers.get_bin_dir(), "rust-analyzer_dist", "rust-analyzer")
	H.ok(Helpers.is_executable_file(bin), "binary must be executable")
	H.eq(fresh_servers().rust.get_cmd(), { bin })
	no_litter(Helpers.get_bin_dir())
	local plan = vim.fn.glob(Lsp.hooks.dump_dir .. "/rust-analyzerInstallPlan_*.txt")
	H.ok(plan ~= "", "install plan was not written to hooks.dump_dir")
	H.has(H.read(plan), name)
	srv.close()
end)

H.test("rust-analyzer pipeline: every failure mode is reported and leaves no half-installed state", function()
	local p = posix_host()
	local name, err, triple = Lsp.rust_analyzer_asset(p)
	if not name then H.skip("no rust-analyzer build for this host: " .. err) end
	base_path()
	local bin_dir = Helpers.get_bin_dir()
	local good = H.read(H.make_compressed("gz", H.write(H.tmpdir("s") .. "/rust-analyzer-" .. triple, F.version_script("ra", 150000), 493), H.tmpdir("a") .. "/" .. name))
	local broken_bin = H.read(H.make_compressed("gz", H.write(H.tmpdir("s2") .. "/rust-analyzer-" .. triple, "#!/bin/sh\necho nope >&2\nexit 3\n# " .. F.pad_text(150000) .. "\n", 493), H.tmpdir("a2") .. "/" .. name))
	local cases = {
		{ "asset not in the release", { [name] = good }, { "other.gz" }, "No matching release asset" },
		{ "download 404", {}, { name }, "Download failed" },
		{ "tiny error body", { [name] = "oops" }, { name }, "Download failed" },
		{ "HTML error page", { [name] = "<!doctype html>" .. string.rep("x", 200000) }, { name }, "HTML" },
		{ "corrupt archive", { [name] = F.random_bytes(200000) }, { name }, "Extraction failed" },
		{ "binary that cannot run", { [name] = broken_bin }, { name }, "does not run" },
	}
	for _, c in ipairs(cases) do
		local routes = {}
		for n, body in pairs(c[2]) do routes["/dl/" .. n] = body end
		local srv = F.serve_routes(routes)
		enable_loopback(srv, c[3])
		local ok, e = run_install("rust")
		H.eq(ok, false, c[1])
		H.has(e, c[4], c[1])
		H.nok(Helpers.exists(join(bin_dir, "rust-analyzer_dist", "rust-analyzer")), c[1] .. ": binary must not remain")
		H.eq(fresh_servers().rust.get_cmd(), nil, c[1])
		no_litter(bin_dir)
		srv.close()
	end
end)

H.test("clangd pipeline: zip with a top-level folder is flattened into clangd_dist/, old install replaced", function()
	local p = posix_host()
	local rank, err = Lsp.clangd_ranker(p)
	if not rank then H.skip(err) end
	local name = "clangd-" .. (p.is_win and "windows" or p.is_mac and "mac" or "linux") .. "-21.1.0.zip"
	if not rank(name) then H.skip("no clangd asset kind for this host") end
	base_path()
	local zip = F.archive_bytes("zip", {
		["clangd_21.1.0/bin/clangd"] = { F.version_script("clangd version 21.1.0"), 493 },
		["clangd_21.1.0/lib/clang/21/include/stddef.h"] = "// header",
		["clangd_21.1.0/pad.bin"] = F.random_bytes(1200 * 1024),
	})
	local srv = F.serve_routes({ ["/dl/" .. name] = zip })
	enable_loopback(srv, { "clangd_indexing_tools-linux-21.1.0.zip", name })
	local dist = join(Helpers.get_bin_dir(), "clangd_dist")
	H.write(join(dist, "stale.txt"), "left over from the previous version")
	local ok, e = run_install("c")
	H.eq({ ok, e }, { true, nil })
	H.ok(Helpers.is_executable_file(join(dist, "bin", "clangd")))
	H.ok(Helpers.exists(join(dist, "lib", "clang", "21", "include", "stddef.h")), "the whole tree must be moved")
	H.nok(Helpers.exists(join(dist, "stale.txt")), "old installation must be replaced, not merged")
	H.eq(fresh_servers().c.get_cmd(), { join(dist, "bin", "clangd") })
	no_litter(Helpers.get_bin_dir())
	srv.close()
end)

H.test("clangd pipeline: a zip whose binary cannot run is rolled back", function()
	local p = posix_host()
	local rank, err = Lsp.clangd_ranker(p)
	if not rank then H.skip(err) end
	local name = "clangd-" .. (p.is_win and "windows" or p.is_mac and "mac" or "linux") .. "-21.1.0.zip"
	if not rank(name) then H.skip("no clangd asset kind for this host") end
	base_path()
	local zip = F.archive_bytes("zip", {
		["clangd_21.1.0/bin/clangd"] = { "\127ELF-but-not-really" .. F.pad_text(100), 493 },
		["clangd_21.1.0/pad.bin"] = F.random_bytes(1200 * 1024),
	})
	local srv = F.serve_routes({ ["/dl/" .. name] = zip })
	enable_loopback(srv, { name })
	local ok, e = run_install("c")
	H.eq(ok, false)
	H.has(e, "does not run on this system")
	H.nok(Helpers.exists(join(Helpers.get_bin_dir(), "clangd_dist")), "broken install must be removed")
	srv.close()
end)

H.test("lua-language-server pipeline: archive without a wrapper folder keeps its layout (bin/, main.lua, script/)", function()
	local p = posix_host()
	local suffix, err = Lsp.lua_ls_suffix(p)
	if not suffix then H.skip(err) end
	if suffix:sub(-4) == ".zip" then H.skip("zip layout covered by clangd; this host uses " .. suffix) end
	local name = "lua-language-server-3.15.0" .. suffix
	base_path()
	local tgz = F.archive_bytes("tar.gz", {
		["bin/lua-language-server"] = { F.version_script("3.15.0"), 493 },
		["main.lua"] = "-- entry",
		["script/core/x.lua"] = "-- x",
		["pad.bin"] = F.random_bytes(700 * 1024),
	})
	local srv = F.serve_routes({ ["/dl/" .. name] = tgz })
	enable_loopback(srv, { name })
	local ok, e = run_install("lua")
	H.eq({ ok, e }, { true, nil })
	local dist = join(Helpers.get_bin_dir(), "lua-language-server-dist")
	H.ok(Helpers.is_executable_file(join(dist, "bin", "lua-language-server")))
	H.ok(Helpers.is_regular_file(join(dist, "main.lua")))
	H.ok(Helpers.is_regular_file(join(dist, "script", "core", "x.lua")))
	H.eq(fresh_servers().lua.get_cmd(), { join(dist, "bin", "lua-language-server") })
	no_litter(Helpers.get_bin_dir())
	srv.close()
end)

-- pyright -------------------------------------------------------------------
local function fake_npm_body(mark, mode)
	local head = string.format("MARK=%q\necho \"$@\" > \"$MARK.args\"\nif command -v node >/dev/null 2>&1; then echo yes > \"$MARK.node\"; else echo no > \"$MARK.node\"; fi\n", mark)
	if mode == "fail" then return head .. "echo 'ERR! registry unreachable' >&2\nexit 1" end
	local tail = [[
while [ $# -gt 0 ]; do if [ "$1" = "--prefix" ]; then PREFIX="$2"; fi; shift; done
mkdir -p "$PREFIX/node_modules/pyright" "$PREFIX/node_modules/.bin"
]]
	if mode == "empty" then return head .. "exit 0" end
	return head .. tail .. [[
echo "// fake pyright" > "$PREFIX/node_modules/pyright/langserver.index.js"
printf '#!/bin/sh\nexit 0\n' > "$PREFIX/node_modules/.bin/pyright-langserver"
chmod +x "$PREFIX/node_modules/.bin/pyright-langserver"
exit 0]]
end
local function node_archive(p, target, with_tools)
	local files = { [target.folder .. "/lib/pad.bin"] = F.random_bytes(5600 * 1024) }
	if with_tools then
		files[target.folder .. "/bin/node"] = { F.version_script("v22.14.0"), 493 }
		files[target.folder .. "/bin/npm"] = { "#!/bin/sh\n" .. fake_npm_body(H.root .. "/bundled_npm", "ok"), 493 }
	end
	return F.archive_bytes(target.ext == ".zip" and "zip" or (target.ext == ".tar.xz" and "tar.xz" or "tar.gz"), files)
end
local function pyright_setup(opts)
	local p = posix_host()
	local target, err = Lsp.node_target(p)
	if not target then H.skip(err) end
	if target.ext == ".zip" then H.skip("zip node archives are exercised on Windows only") end
	local dir = F.restricted_path(F.BASE_TOOLS)
	local srv = F.serve_routes({
		["/node/" .. Lsp.NODE_VERSION .. "/" .. target.folder .. target.ext] = node_archive(p, target, opts.node_tools ~= false),
	})
	Lsp.NODE_DIST = srv.base .. "/node"
	Lsp.hooks.allow_loopback_http = true
	with_path(dir)
	return p, target, dir, srv
end

H.unix("pyright pipeline: NO system node/npm -> bundled Node is downloaded, KEPT, used for npm AND for running the server", function()
	local p, target, _, srv = pyright_setup({})
	local bin_dir = Helpers.get_bin_dir()
	local ok, e = run_install("python", 180000)
	H.eq({ ok, e }, { true, nil })
	H.eq(#srv.hits, 1, "exactly one Node download")
	local node = join(bin_dir, "node_dist", "bin", "node")
	H.ok(Helpers.is_executable_file(node), "bundled node must survive the install (pyright needs it at run time)")
	H.ok(Helpers.is_regular_file(join(bin_dir, "node_dist", "bin", "npm")))
	H.eq(vim.trim(H.read(H.root .. "/bundled_npm.node") or ""), "yes", "npm must see the bundled node on PATH")
	local args = vim.trim(H.read(H.root .. "/bundled_npm.args") or "")
	H.has(args, "install --no-save")
	H.has(args, "--prefix " .. bin_dir)
	H.matches(args, "pyright$")
	local entry = join(bin_dir, "node_modules", "pyright", "langserver.index.js")
	H.eq(fresh_servers().python.get_cmd(), { node, entry, "--stdio" })
	H.nok(Helpers.path_has(vim.env.PATH, join(bin_dir, "node_dist", "bin")), "the bundled node must not leak into the global PATH")
	no_litter(bin_dir)
	srv.close()
end)

H.unix("pyright pipeline: system node + npm -> no download, bundled node never created", function()
	local p, target, dir, srv = pyright_setup({})
	local mark = H.root .. "/sys_npm"
	H.fake_exe(dir .. "/npm", fake_npm_body(mark, "ok"))
	H.fake_exe(dir .. "/node", "exit 0")
	local bin_dir = Helpers.get_bin_dir()
	local ok, e = run_install("python")
	H.eq({ ok, e }, { true, nil })
	H.eq(#srv.hits, 0, "must not download Node when the system has node+npm")
	H.nok(Helpers.exists(join(bin_dir, "node_dist")))
	H.has(H.read(mark .. ".args"), "--prefix " .. bin_dir)
	H.eq(fresh_servers().python.get_cmd(), { dir .. "/node", join(bin_dir, "node_modules", "pyright", "langserver.index.js"), "--stdio" })
	srv.close()
end)

H.unix("pyright pipeline: npm present but node missing -> still bundles Node", function()
	local _, _, dir, srv = pyright_setup({})
	H.fake_exe(dir .. "/npm", fake_npm_body(H.root .. "/lonely_npm", "ok"))
	local ok, e = run_install("python", 180000)
	H.eq({ ok, e }, { true, nil })
	H.eq(#srv.hits, 1)
	H.ok(Helpers.is_executable_file(join(Helpers.get_bin_dir(), "node_dist", "bin", "node")))
	srv.close()
end)

H.unix("pyright pipeline: npm failure / npm that installs nothing are reported", function()
	local _, _, dir, srv = pyright_setup({})
	H.fake_exe(dir .. "/node", "exit 0")
	H.fake_exe(dir .. "/npm", fake_npm_body(H.root .. "/n1", "fail"))
	local ok, e = run_install("python")
	H.eq(ok, false)
	H.has(e, "npm install pyright failed")
	H.has(e, "registry unreachable")
	H.fake_exe(dir .. "/npm", fake_npm_body(H.root .. "/n2", "empty"))
	local ok2, e2 = run_install("python")
	H.eq(ok2, false)
	H.has(e2, "not found after npm install")
	srv.close()
end)

H.unix("pyright pipeline: a Node archive without node/npm is rejected and not left behind", function()
	local _, _, _, srv = pyright_setup({ node_tools = false })
	local ok, e = run_install("python", 180000)
	H.eq(ok, false)
	H.has(e, "node/npm not found")
	H.nok(Helpers.exists(join(Helpers.get_bin_dir(), "node_dist")))
	srv.close()
end)

H.unix("pyright pipeline: Node download failure and unsupported platforms give actionable errors", function()
	local _, target, dir, srv = pyright_setup({})
	srv.close()
	local srv2 = F.serve_routes({}) -- everything 404
	Lsp.NODE_DIST = srv2.base .. "/node"
	local ok, e = run_install("python")
	H.eq(ok, false)
	H.has(e, "Failed to download Node.js")
	srv2.close()
	Helpers._os_cache = { os = "Solaris", arch = "x86_64", host_arch = "x86_64" }
	local ok2, e2 = run_install("python")
	H.eq(ok2, false)
	H.has(e2, "Node.js")
	H.has(e2, "package manager")
end)

-- gopls ---------------------------------------------------------------------
H.unix("gopls pipeline: runs `go install ...@latest` with GOBIN=<bin dir> and requires the binary to appear", function()
	local dir = F.restricted_path(F.BASE_TOOLS)
	with_path(dir)
	local mark = H.root .. "/go"
	H.fake_exe(dir .. "/go", string.format([[
echo "$@" > %q.args
echo "$GOBIN" > %q.gobin
printf '#!/bin/sh\nexit 0\n' > "$GOBIN/gopls"
chmod +x "$GOBIN/gopls"]], mark, mark))
	local bin_dir = Helpers.get_bin_dir()
	local ok, e = run_install("go")
	H.eq({ ok, e }, { true, nil })
	H.eq(vim.trim(H.read(mark .. ".args")), "install golang.org/x/tools/gopls@latest")
	H.eq(vim.trim(H.read(mark .. ".gobin")), bin_dir)
	H.eq(fresh_servers().go.get_cmd(), { join(bin_dir, "gopls") })
end)

H.unix("gopls pipeline: no go, failing go, and go that produces nothing", function()
	local dir = F.restricted_path(F.BASE_TOOLS)
	with_path(dir)
	local ok, e = run_install("go")
	H.eq(ok, false)
	H.has(e, "Go toolchain")
	H.fake_exe(dir .. "/go", "echo 'proxy.golang.org unreachable' >&2\nexit 2")
	local ok2, e2 = run_install("go")
	H.eq(ok2, false)
	H.has(e2, "(2)")
	H.has(e2, "proxy.golang.org unreachable")
	H.fake_exe(dir .. "/go", "exit 0")
	local ok3, e3 = run_install("go")
	H.eq(ok3, false)
	H.has(e3, "go install failed")
end)

-- unsupported platforms never download anything -------------------------------
H.test("installers on an unsupported platform fail fast, with the reason, without touching the network", function()
	local srv = F.serve_routes({})
	enable_loopback(srv, { "anything" })
	Helpers._os_cache = { os = "Solaris", arch = "x86_64", host_arch = "x86_64" }
	for _, key in ipairs({ "rust", "c", "lua" }) do
		local ok, e = run_install(key)
		H.eq(ok, false, key)
		H.has(e, "Solaris", key)
	end
	H.eq(#srv.hits, 0)
	srv.close()
end)
