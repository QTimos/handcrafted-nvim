-- ctags.lua: include-dir parsing, Universal-vs-BSD detection, bootstrap pipeline, tag generation.
-- (Asset selection for every platform lives in unit_platform.lua.)
local H = require("harness")
local Helpers = require("helpers")
local F = require("fakes")
local Tags = require("ctags")

local function join(...) return Helpers.join_path(...) end
local function with_path(dir) vim.env.PATH = dir end
local UNIVERSAL = [[
case "$1" in --version) echo "Universal Ctags %s, Copyright (C) 2015-2024 Universal Ctags Team"; exit 0;; esac
exit 0]]
local function universal(version) return string.format(UNIVERSAL, version or "6.1.0") end
local BSD = 'echo "usage: ctags [-BFadtuwvx] [-f tagsfile] file ..." >&2\nexit 1'
local EXUBERANT = 'echo "Exuberant Ctags 5.8, Copyright (C) 1996-2009 Darren Hiebert"\nexit 0'

-- ===========================================================================
-- Compiler probe parsing
-- ===========================================================================
local function all_exist() return true end

H.test("parse_include_dirs: GCC/clang '-E -v' output -> the <...> list only, in order", function()
	local gcc = table.concat({
		"Using built-in specs.", "COLLECT_GCC=gcc", "ignoring nonexistent directory \"/usr/local/include/x86_64-linux-gnu\"",
		"#include \"...\" search starts here:", " /quote/only",
		"#include <...> search starts here:",
		" /usr/lib/gcc/x86_64-linux-gnu/12/include", " /usr/local/include", " /usr/include/x86_64-linux-gnu", " /usr/include",
		"End of search list.", "# 1 \"<stdin>\"",
	}, "\n")
	H.eq(Tags.parse_include_dirs(gcc, all_exist), {
		"/usr/lib/gcc/x86_64-linux-gnu/12/include", "/usr/local/include", "/usr/include/x86_64-linux-gnu", "/usr/include",
	})
end)

H.test("parse_include_dirs: macOS clang output (framework directories, SDK paths with spaces)", function()
	local mac = table.concat({
		"#include <...> search starts here:",
		" /Library/Developer/CommandLineTools/usr/lib/clang/16/include",
		" /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk/usr/include",
		" /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk/System/Library/Frameworks (framework directory)",
		"End of search list.",
	}, "\n")
	local got = Tags.parse_include_dirs(mac, all_exist)
	H.eq(#got, 3)
	H.eq(got[3], "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk/System/Library/Frameworks", "'(framework directory)' suffix removed")
	local spaced = "#include <...> search starts here:\n /Applications/Xcode App.app/include\nEnd of search list."
	H.eq(Tags.parse_include_dirs(spaced, all_exist), { "/Applications/Xcode App.app/include" })
end)

H.test("parse_include_dirs: CRLF output, Windows-style drive paths, duplicates, missing dirs, blank lines", function()
	local win = "#include <...> search starts here:\r\n C:/msys64/mingw64/include\r\n C:/msys64/mingw64/include\r\n C:/gone\r\nEnd of search list.\r\n"
	local got = Tags.parse_include_dirs(win, function(d) return d ~= "C:/gone" end)
	H.eq(got, { "C:/msys64/mingw64/include" })
end)

H.test("parse_include_dirs: no block / empty input -> empty list; a localized end marker still terminates the list", function()
	H.eq(Tags.parse_include_dirs("", all_exist), {})
	H.eq(Tags.parse_include_dirs(nil, all_exist), {})
	H.eq(Tags.parse_include_dirs("nothing to see\n", all_exist), {})
	-- German gcc: "#include <...>" is not translated, the end marker is. Junk after the list must not become include dirs.
	local german = "#include <...> Suche beginnt hier:\n /usr/include\n /usr/local/include\nEnde der Suchliste.\n# 1 \"<stdin>\"\nint x;\n"
	H.eq(Tags.parse_include_dirs(german, all_exist), { "/usr/include", "/usr/local/include" })
	-- an unterminated list (compiler killed mid-output) keeps what was read
	H.eq(Tags.parse_include_dirs("#include <...> search starts here:\n /a\n /b", all_exist), { "/a", "/b" })
end)

H.test("parse_include_dirs: only existing directories survive by default", function()
	local real = H.tmpdir("inc")
	local text = "#include <...> search starts here:\n " .. real .. "\n /definitely/not/here\nEnd of search list."
	H.eq(Tags.parse_include_dirs(text), { Helpers.norm_path(real) })
end)

H.test("parse_msvc_include: splits on ';', trims, dedupes, drops empties and missing dirs", function()
	local got = Tags.parse_msvc_include("C:/VC/include;C:/SDK/ucrt;;  D:/x  ;C:/VC/include;E:/missing", function(d) return d ~= "E:/missing" end)
	H.eq(got, { "C:/VC/include", "C:/SDK/ucrt", "D:/x" })
	H.eq(Tags.parse_msvc_include(nil, all_exist), {})
	H.eq(Tags.parse_msvc_include("", all_exist), {})
end)

-- ===========================================================================
-- Detecting a usable Universal Ctags
-- ===========================================================================
H.unix("is_universal_ctags: Universal yes; Exuberant, BSD, failing, missing and non-executable no", function()
	local d = H.tmpdir("bins")
	H.fake_exe(d .. "/uc", universal())
	H.fake_exe(d .. "/ex", EXUBERANT)
	H.fake_exe(d .. "/bsd", BSD)
	H.fake_exe(d .. "/crash", "kill -9 $$")
	H.write(d .. "/noexec", "#!/bin/sh\n", 420)
	H.ok(Tags.is_universal_ctags(d .. "/uc"))
	H.nok(Tags.is_universal_ctags(d .. "/ex"), "Exuberant lacks the flags we rely on")
	H.nok(Tags.is_universal_ctags(d .. "/bsd"), "macOS /usr/bin/ctags")
	H.nok(Tags.is_universal_ctags(d .. "/crash"))
	H.nok(Tags.is_universal_ctags(d .. "/missing"))
	H.nok(Tags.is_universal_ctags(d .. "/noexec"))
end)

H.unix("is_universal_ctags: results are cached until reset_cache()", function()
	local d = H.tmpdir("bins")
	H.fake_exe(d .. "/c", universal())
	H.ok(Tags.is_universal_ctags(d .. "/c"))
	H.fake_exe(d .. "/c", BSD)
	H.ok(Tags.is_universal_ctags(d .. "/c"), "cached")
	Tags.reset_cache()
	H.nok(Tags.is_universal_ctags(d .. "/c"))
end)

H.unix("resolve_ctags_sync: managed install wins; a BSD ctags earlier on PATH must not hide a Universal one later", function()
	local a, b = H.tmpdir("pa"), H.tmpdir("pb")
	with_path(a .. ":" .. b)
	H.eq(Tags.resolve_ctags_sync(), nil, "nothing anywhere")
	H.fake_exe(a .. "/ctags", BSD)
	H.eq(Tags.resolve_ctags_sync(), nil, "only BSD ctags available")
	H.fake_exe(b .. "/ctags", universal())
	Tags.reset_cache()
	H.eq(Tags.resolve_ctags_sync(), b .. "/ctags", "the later Universal ctags is found")
	local managed = join(Helpers.get_bin_dir(), "ctags")
	H.fake_exe(managed, universal("9.9.9"))
	H.eq(Tags.resolve_ctags_sync(), managed, "managed binary takes priority")
	H.fake_exe(managed, BSD)
	Tags.reset_cache()
	H.eq(Tags.resolve_ctags_sync(), b .. "/ctags", "a broken managed binary is ignored")
end)

H.unix("resolve_ctags_sync: distro alias names (uctags, universal-ctags) are recognised", function()
	for _, name in ipairs({ "uctags", "universal-ctags" }) do
		local d = H.tmpdir("alias")
		with_path(d)
		Tags.reset_cache()
		H.fake_exe(d .. "/" .. name, universal())
		H.eq(Tags.resolve_ctags_sync(), d .. "/" .. name, name)
	end
end)

-- ===========================================================================
-- Bootstrap pipeline (POSIX hosts; fake release served from loopback)
-- ===========================================================================
local function host_asset()
	if H.is_windows() then H.skip("shell-script fakes need a POSIX host") end
	local p = Helpers.get_platform()
	local repos, rank = Tags.asset_ranker(p)
	if not repos then H.skip(rank) end
	local oslug = p.is_linux and "linux" or p.is_mac and "macos" or p.bsd
	local arch = ({ x86_64 = "x86_64", arm64 = p.is_linux and "aarch64" or "arm64", ppc64le = "ppc64le", riscv64 = "riscv64" })[p.arch]
	local name = string.format("uctags-2026.11.20-%s-%s.tar.gz", oslug, arch)
	H.ok(rank(name), "test fixture name must satisfy the production ranker: " .. name)
	return name, p
end
local function ctags_archive(script_body)
	return F.archive_bytes("tar.gz", {
		["uctags-2026.11.20/bin/ctags"] = { "#!/bin/sh\n" .. script_body .. "\n# " .. F.pad_text(130000) .. "\n", 493 },
		["uctags-2026.11.20/share/man/man1/ctags.1"] = "man page",
	})
end
local function boot(timeout)
	local result = H.await(function(cb)
		local ret = Tags.bootstrap_ctags(cb)
		if ret == "running" then error("unexpected 'running'") end
	end, timeout or 60000)
	return result
end
local function setup_release(name, body, extra_routes)
	local routes = { ["/dl/" .. name] = body }
	for k, v in pairs(extra_routes or {}) do routes[k] = v end
	local srv = F.serve_routes(routes)
	Tags.hooks.allow_loopback_http = true
	Tags.hooks.fetch = F.fetcher(srv, { "uctags-2026.11.20-plan9-mips.tar.gz", name })
	return srv
end
local function no_litter(bin_dir)
	for name in vim.fs.dir(bin_dir) do
		H.nok(name:match("stage$") or name:match("^ctags%.new") or name:match("^ctags%.old") or name:match("%.part$"), "leftover: " .. name)
	end
end

H.test("bootstrap: downloads, extracts, verifies, installs next to the other tools and puts the dir on PATH", function()
	local name = host_asset()
	with_path(F.restricted_path(F.BASE_TOOLS))
	local srv = setup_release(name, ctags_archive(universal("6.2.0")))
	local bin_dir = Helpers.get_bin_dir()
	H.nok(Helpers.path_has(vim.env.PATH, bin_dir))
	local got = boot()
	H.eq(got, join(bin_dir, "ctags"))
	H.ok(Helpers.is_executable_file(got))
	H.ok(Helpers.path_has(vim.env.PATH, bin_dir), "bin dir must be on PATH so :!ctags works")
	H.eq(Tags.resolve_ctags_sync(), got)
	H.has(H.run({ got, "--version" }).stdout, "6.2.0")
	no_litter(bin_dir)
	H.eq(#srv.hits, 1)
	H.wait_for(function() return H.notified("Universal Ctags installed to") end, 5000)
	srv.close()
end)

H.test("bootstrap: upgrading replaces the existing binary atomically and leaves no .old/.new behind", function()
	local name = host_asset()
	with_path(F.restricted_path(F.BASE_TOOLS))
	local srv = setup_release(name, ctags_archive(universal("7.0.0")))
	local final = join(Helpers.get_bin_dir(), "ctags")
	H.fake_exe(final, universal("1.0.0"))
	H.eq(boot(), final)
	H.has(H.run({ final, "--version" }).stdout, "7.0.0")
	no_litter(Helpers.get_bin_dir())
	srv.close()
end)

H.test("bootstrap: a binary that is not Universal Ctags is rejected and the existing install is untouched", function()
	local name = host_asset()
	with_path(F.restricted_path(F.BASE_TOOLS))
	local srv = setup_release(name, ctags_archive(EXUBERANT))
	local final = join(Helpers.get_bin_dir(), "ctags")
	H.fake_exe(final, universal("1.0.0"))
	H.eq(boot(), nil)
	H.has(H.run({ final, "--version" }).stdout, "1.0.0", "old binary must survive a bad download")
	H.wait_for(function() return H.notified("failed verification", vim.log.levels.ERROR) end, 5000)
	no_litter(Helpers.get_bin_dir())
	srv.close()
end)

H.test("bootstrap: every failure (no asset, 404, junk body, corrupt archive, archive without ctags) reports and cleans up", function()
	local name = host_asset()
	local bin_dir = Helpers.get_bin_dir()
	with_path(F.restricted_path(F.BASE_TOOLS))
	local cases = {
		{ "no matching asset", function()
			local srv = F.serve_routes({})
			Tags.hooks.allow_loopback_http = true
			Tags.hooks.fetch = F.fetcher(srv, { "uctags-2026.11.20-plan9-mips.tar.gz" })
			return srv
		end, "No prebuilt Universal Ctags" },
		{ "404", function() return setup_release(name, nil, { ["/dl/" .. name] = { status = 404, reason = "Not Found", body = "x" } }) end, "Failed to download" },
		{ "HTML", function() return setup_release(name, "<html>" .. string.rep("x", 200000) .. "</html>") end, "HTML" },
		{ "corrupt", function() return setup_release(name, F.random_bytes(200000)) end, "Failed to extract" },
		{ "no ctags inside", function()
			return setup_release(name, F.archive_bytes("tar.gz", { ["x/readme"] = "hi", ["x/pad"] = F.random_bytes(130000) }))
		end, "Could not find ctags" },
	}
	for _, c in ipairs(cases) do
		H.notifications = {}
		local srv = c[2]()
		H.eq(boot(), nil, c[1])
		H.wait_for(function() return H.notified(c[3], vim.log.levels.ERROR) end, 5000, c[1] .. ": expected an error containing '" .. c[3] .. "'")
		H.nok(Helpers.exists(join(bin_dir, "ctags")), c[1])
		no_litter(bin_dir)
		srv.close()
	end
end)

H.test("bootstrap: a second call while one is running returns 'running' and both callbacks fire exactly once", function()
	local name = host_asset()
	with_path(F.restricted_path(F.BASE_TOOLS))
	local srv = F.serve_routes({ ["/dl/" .. name] = { body = ctags_archive(universal()), delay = 300 } })
	Tags.hooks.allow_loopback_http = true
	Tags.hooks.fetch = F.fetcher(srv, { name })
	local first, second = {}, {}
	local r1 = Tags.bootstrap_ctags(function(p) first[#first + 1] = p end)
	local r2 = Tags.bootstrap_ctags(function(p) second[#second + 1] = p end)
	H.eq(r1, nil)
	H.eq(r2, "running")
	H.wait_for(function() return #first > 0 and #second > 0 end, 30000)
	H.sleep(100)
	H.eq(first, { join(Helpers.get_bin_dir(), "ctags") })
	H.eq(second, first)
	H.eq(#srv.hits, 1, "one download for both callers")
	-- and the guard is released afterwards: a third bootstrap starts normally (and is awaited, so nothing leaks)
	local third = false
	H.eq(Tags.bootstrap_ctags(function() third = true end), nil)
	H.wait_for(function() return third end, 30000)
	srv.close()
end)

H.test("bootstrap: unsupported platform -> immediate error, nil to the callback, and the guard is released", function()
	Helpers._os_cache = { os = "Solaris", arch = "x86_64", host_arch = "x86_64" }
	local cbs = {}
	local r = Tags.bootstrap_ctags(function(p) cbs[#cbs + 1] = p or "nil" end)
	H.eq(r, nil)
	H.eq(cbs, { "nil" })
	H.ok(H.notified("Unsupported platform for ctags bootstrap", vim.log.levels.ERROR))
	local r2 = Tags.bootstrap_ctags(function(p) cbs[#cbs + 1] = p or "nil" end)
	H.eq(r2, nil, "must not be stuck in 'running'")
	H.eq(cbs, { "nil", "nil" })
end)

H.test("ensure_ctags: an existing Universal ctags is used without any network access; otherwise it bootstraps", function()
	local name = host_asset()
	local dir = F.restricted_path(F.BASE_TOOLS)
	with_path(dir)
	Tags.hooks.fetch = function() error("network must not be touched when ctags already exists") end
	H.fake_exe(dir .. "/ctags", universal())
	local got = H.await(function(cb) Tags.ensure_ctags(cb) end, 10000)
	H.eq(got, dir .. "/ctags")
	-- now remove it and let it bootstrap
	vim.uv.fs_unlink(dir .. "/ctags")
	Tags.reset_cache()
	local srv = setup_release(name, ctags_archive(universal("8.0.0")))
	local got2 = H.await(function(cb) Tags.ensure_ctags(cb) end, 60000)
	H.eq(got2, join(Helpers.get_bin_dir(), "ctags"))
	srv.close()
end)

-- ===========================================================================
-- Tag generation
-- ===========================================================================
local function gen_env(opts)
	opts = opts or {}
	if H.is_windows() then H.skip("shell-script fakes need a POSIX host") end
	local tools = vim.deepcopy(F.BASE_TOOLS)
	if opts.no_python then
		tools = vim.tbl_filter(function(t) return t ~= "python3" and t ~= "python" end, tools)
	end
	local dir = F.restricted_path(tools)
	with_path(dir)
	local proj = H.tmpdir("proj")
	H.write(proj .. "/a.c", "int add(int a,int b){return a+b;}\n")
	vim.cmd("cd " .. vim.fn.fnameescape(proj))
	vim.cmd("enew")
	local mark = H.tmpdir("mark")
	local log = mark .. "/ctags.log"
	if not opts.no_ctags then
		H.fake_exe(dir .. "/ctags", string.format([[
case "$1" in --version) echo "Universal Ctags 6.1.0"; exit 0;; esac
echo "$@" >> %q
%s
touch tags
exit 0]], log, opts.ctags_extra or ""))
	end
	return { dir = dir, proj = Helpers.norm_path(vim.fn.getcwd()), log = log, mark = mark }
end
local function fake_cc(env, incs, opts)
	opts = opts or {}
	local body = string.format([[
case "$1" in --version) %s;; esac
echo "$LC_ALL" > %q/cc.lc
echo "$@" > %q/cc.args
cat >&2 <<'EOT'
#include "..." search starts here:
#include <...> search starts here:
%s
End of search list.
EOT
exit 0]], opts.broken and "echo broken >&2; exit 1" or 'echo "fake cc 1.0"; exit 0', env.mark, env.mark, table.concat(vim.tbl_map(function(d) return " " .. d end, incs), "\n"))
	H.fake_exe(env.dir .. "/cc", body)
end

H.unix("Cctags: probes the compiler (-E, LC_ALL=C), then runs the primary and the include pass with the right arguments", function()
	local env = gen_env()
	local inc1, inc2 = H.tmpdir("inc1"), H.tmpdir("inc2")
	fake_cc(env, { inc1, inc2, "/nonexistent/dir" })
	Tags.ctags()
	H.wait_for(function() return H.notified("C tags generated") or H.notified("Failed", vim.log.levels.ERROR) end, 15000)
	H.ok(H.notified("C tags generated in " .. env.proj), "notifications: " .. vim.inspect(H.notifications))
	H.eq(vim.trim(H.read(env.mark .. "/cc.lc")), "C")
	H.eq(vim.trim(H.read(env.mark .. "/cc.args")), "-E -v -x c -")
	local lines = F.lines(env.log)
	H.eq(lines[1], "-R --languages=C --c-kinds=+p " .. env.proj)
	H.eq(lines[2], "-R --language-force=C --c-kinds=+p -a " .. Helpers.norm_path(inc1) .. " " .. Helpers.norm_path(inc2), "missing dirs are filtered out")
	H.ok(Helpers.exists(env.proj .. "/tags"))
end)

H.unix("Cctags: no include directories -> a single pass; ctags failures surface their stderr", function()
	local env = gen_env()
	fake_cc(env, {})
	Tags.ctags()
	H.wait_for(function() return H.notified("C tags generated") end, 15000)
	H.eq(#F.lines(env.log), 1)
	-- first pass fails
	H.notifications = {}
	H.fake_exe(env.dir .. "/ctags", 'case "$1" in --version) echo "Universal Ctags 6"; exit 0;; esac\necho "ctags: bad option" >&2\nexit 1')
	Tags.reset_cache()
	Tags.ctags()
	H.wait_for(function() return H.notified("Failed to generate tags") end, 15000)
	H.ok(H.notified("bad option", vim.log.levels.ERROR))
	-- second pass fails
	H.notifications = {}
	local inc = H.tmpdir("inc")
	fake_cc(env, { inc })
	H.fake_exe(env.dir .. "/ctags", 'case "$1" in --version) echo "Universal Ctags 6"; exit 0;; esac\nfor a in "$@"; do if [ "$a" = "-a" ]; then echo "append failed" >&2; exit 1; fi; done\nexit 0')
	Tags.reset_cache()
	Tags.ctags()
	H.wait_for(function() return H.notified("library/include tags") end, 15000)
	H.ok(H.notified("append failed"))
end)

H.unix("Cctags: missing ctags / missing or broken compiler are explained", function()
	local env = gen_env({ no_ctags = true })
	fake_cc(env, {})
	Tags.ctags()
	H.ok(H.notified("Ctags not found", vim.log.levels.WARN))
	H.fake_exe(env.dir .. "/ctags", universal())
	Tags.reset_cache()
	vim.uv.fs_unlink(env.dir .. "/cc")
	Tags.ctags()
	H.ok(H.notified("No C compiler found", vim.log.levels.ERROR))
	H.notifications = {}
	fake_cc(env, {}, { broken = true })
	Tags.ctags()
	H.ok(H.notified("No C compiler found", vim.log.levels.ERROR), "a compiler that cannot run --version is not a compiler")
end)

H.unix("Pyctags: queries sys.path from the real interpreter and appends only existing library dirs", function()
	if not Helpers.find_python() then H.skip("no python") end
	local env = gen_env()
	Tags.pytags()
	H.wait_for(function() return H.notified("Python tags generated") or H.notified("No Python library", vim.log.levels.WARN) or H.notified("Failed", vim.log.levels.ERROR) end, 20000)
	H.ok(H.notified("Python tags generated in " .. env.proj), vim.inspect(H.notifications))
	local lines = F.lines(env.log)
	H.eq(lines[1], "-R --languages=Python --python-kinds=+cfmi " .. env.proj)
	H.has(lines[2], "-R --languages=Python --python-kinds=+cfmi -a ")
	local dirs = vim.split(lines[2]:sub(#"-R --languages=Python --python-kinds=+cfmi -a " + 1), " ", { plain = true, trimempty = true })
	H.ok(#dirs >= 1)
	for _, d in ipairs(dirs) do H.ok(Helpers.is_dir(d), "include dir must exist: " .. d) end
end)

H.unix("Pyctags: no ctags / no python are explained", function()
	local env = gen_env({ no_ctags = true, no_python = true })
	Tags.pytags()
	H.ok(H.notified("Ctags not found", vim.log.levels.WARN))
	H.fake_exe(env.dir .. "/ctags", universal())
	Tags.reset_cache()
	Helpers.find_python({ fresh = true })
	Tags.pytags()
	H.ok(H.notified("Python executable not found", vim.log.levels.ERROR))
end)

H.test("setup: registers :CtagsBootstrap/:Cctags/:Pyctags and puts the bin dir on PATH (idempotently)", function()
	Tags.setup()
	Tags.setup()
	for _, cmd in ipairs({ "CtagsBootstrap", "Cctags", "Pyctags" }) do H.eq(vim.fn.exists(":" .. cmd), 2, cmd) end
	H.ok(Helpers.path_has(vim.env.PATH, Helpers.get_bin_dir()))
	local sep = Helpers.path_sep()
	local n = 0
	for _, e in ipairs(vim.split(vim.env.PATH, sep, { plain = true })) do
		if Helpers.norm_path(e) == Helpers.get_bin_dir() then n = n + 1 end
	end
	H.eq(n, 1, "bin dir must appear once")
end)
