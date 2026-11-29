-- syntax_highlighting.lua: compiler command lines for every compiler x platform, grammar sources, parser
-- bootstrap pipeline (fake compiler + loopback tarballs), FileType wiring, query sanity.
local H = require("harness")
local Helpers = require("helpers")
local F = require("fakes")
local Matrix = require("matrix")
local Syn = require("syntax_highlighting")

local function join(...) return Helpers.join_path(...) end
local function with_path(dir) vim.env.PATH = dir end
local function P(os_name, arch) return Helpers.get_platform({ os = os_name, arch = arch or "x86_64", libc = "glibc" }) end

-- ===========================================================================
-- build_compile_cmd
-- ===========================================================================
local function cmd_for(p, compiler, scanner)
	return Syn.build_compile_cmd(p, {
		compiler_exe = "/usr/bin/" .. compiler, compiler_name = compiler, src_dir = "/src/g", out_lib = "/stage/g.so",
		has_scanner = scanner, stage_dir = "/stage",
	})
end
local function index_of(t, v) return Helpers.index_of(t, v) end

H.test("build_compile_cmd: gcc/clang/cc on Linux and BSD -> -shared -fPIC, sources, -o last", function()
	for _, compiler in ipairs({ "gcc", "clang", "cc" }) do
		for _, p in ipairs({ P("Linux"), P("Linux", "arm64"), Helpers.get_platform({ os = "BSD", arch = "x86_64", bsd = "freebsd" }) }) do
			local cmd, cwd = cmd_for(p, compiler, true)
			H.eq(cmd, { "/usr/bin/" .. compiler, "-O2", "-shared", "-fPIC", "-I/src/g/src", "/src/g/src/parser.c", "/src/g/src/scanner.c", "-o", "/stage/g.so" }, compiler .. "/" .. p.os)
			H.eq(cwd, nil)
		end
	end
end)

H.test("build_compile_cmd: scanner.c only when the grammar has one", function()
	local cmd = cmd_for(P("Linux"), "cc", false)
	H.eq(index_of(cmd, "/src/g/src/scanner.c"), nil)
	H.ok(index_of(cmd, "/src/g/src/parser.c"))
end)

H.test("build_compile_cmd: macOS adds '-undefined dynamic_lookup' (before -o), other systems never do", function()
	for _, arch in ipairs({ "x86_64", "arm64" }) do
		local cmd = cmd_for(P("Mac", arch), "clang", true)
		local u = index_of(cmd, "-undefined")
		H.ok(u, "mac needs -undefined")
		H.eq(cmd[u + 1], "dynamic_lookup")
		H.ok(u < index_of(cmd, "-o"))
	end
	for _, os_name in ipairs({ "Linux", "Windows" }) do
		H.eq(index_of(cmd_for(P(os_name), "gcc", true), "-undefined"), nil, os_name)
	end
end)

H.test("build_compile_cmd: Windows gcc/clang (MinGW) drops -fPIC", function()
	local cmd = cmd_for(P("Windows"), "gcc", true)
	H.eq(index_of(cmd, "-fPIC"), nil)
	H.ok(index_of(cmd, "-shared"))
	H.eq(cmd[#cmd], "/stage/g.so")
end)

H.test("build_compile_cmd: MSVC cl keeps its .obj/.lib/.exp in the stage dir and runs there", function()
	local cmd, cwd = cmd_for(P("Windows"), "cl", true)
	H.eq(cwd, "/stage")
	H.eq(cmd[1], "/usr/bin/cl")
	for _, flag in ipairs({ "/nologo", "/O2", "/MD", "/LD", "/I/src/g/src" }) do H.ok(index_of(cmd, flag), "missing " .. flag) end
	H.ok(index_of(cmd, "/Fo\\stage\\"), "objects must go to the stage dir: " .. vim.inspect(cmd))
	H.ok(index_of(cmd, "/Fe:/stage/g.so"))
	H.ok(index_of(cmd, "/src/g/src/scanner.c"))
	H.eq(index_of(cmd, "-shared"), nil)
	local cmd2 = cmd_for(P("Windows"), "cl", false)
	H.eq(index_of(cmd2, "/src/g/src/scanner.c"), nil)
end)

H.test("build_compile_cmd: stage dir defaults to the output's directory for cl", function()
	local _, cwd = Syn.build_compile_cmd(P("Windows"), { compiler_exe = "cl", compiler_name = "cl", src_dir = "/s", out_lib = "/o/x.dll", has_scanner = false })
	H.eq(cwd, nil, "no stage_dir given -> no cwd override")
end)

-- ===========================================================================
-- Grammar specs, extension mapping, archive layout detection
-- ===========================================================================
H.test("TS_GRAMMAR_SPECS: https GitHub tarballs, every target has a language and a subdir", function()
	for _, name in ipairs({ "python", "rust", "markdown" }) do
		local spec = Syn.TS_GRAMMAR_SPECS[name]
		H.ok(spec, "missing spec " .. name)
		H.matches(spec.url, "^https://github%.com/[%w%-_]+/[%w%-_]+/archive/refs/heads/[%w_%-]+%.tar%.gz$", name)
		H.ok(#spec.targets >= 1)
		for _, t in ipairs(spec.targets) do
			H.ok(t.lang and t.lang ~= "")
			H.eq(type(t.subdir), "string")
		end
	end
	local langs = vim.tbl_map(function(t) return t.lang end, Syn.TS_GRAMMAR_SPECS.markdown.targets)
	H.eq(langs, { "markdown", "markdown_inline" })
end)

H.test("parser_ext_for_os: .dll / .dylib / .so", function()
	H.eq(Syn.parser_ext_for_os("Windows"), ".dll")
	H.eq(Syn.parser_ext_for_os("Mac"), ".dylib")
	for _, o in ipairs({ "Linux", "BSD", "Solaris", "unknown" }) do H.eq(Syn.parser_ext_for_os(o), ".so", o) end
end)

H.test("find_archive_root: repo root, single wrapper folder, markdown split layout, nothing usable", function()
	local a = H.tmpdir("a"); vim.fn.mkdir(a .. "/src", "p")
	H.eq(Syn.find_archive_root(a), Helpers.norm_path(a))
	local b = H.tmpdir("b"); vim.fn.mkdir(b .. "/tree-sitter-python-master/src", "p")
	H.eq(Syn.find_archive_root(b), join(b, "tree-sitter-python-master"))
	local c = H.tmpdir("c"); vim.fn.mkdir(c .. "/ts-md-split/tree-sitter-markdown/src", "p")
	H.eq(Syn.find_archive_root(c), join(c, "ts-md-split"))
	local d = H.tmpdir("d"); vim.fn.mkdir(d .. "/wrapper/docs", "p"); H.write(d .. "/readme", "x")
	H.eq(Syn.find_archive_root(d), nil)
	H.eq(Syn.find_archive_root(d .. "/does-not-exist"), nil)
end)

H.test("ts_add: reports failures as (false, message) on every Neovim version; bundled parsers load", function()
	local ok, err = Syn.ts_add("definitely_not_a_language_zz")
	H.eq(ok, false)
	H.ok(type(err) == "string" and #err > 0)
	local ok2, err2 = Syn.ts_add("lua")
	H.ok(ok2, "lua parser is bundled with Neovim: " .. tostring(err2))
	local bad = H.write(H.tmpdir("p") .. "/python.so", "this is not a shared library")
	local ok3, err3 = Syn.ts_add("python", { path = bad })
	H.eq(ok3, false)
	H.ok(type(err3) == "string")
	H.eq(Syn.has_bundled_parser("c"), true)
	H.eq(Syn.has_bundled_parser("definitely_not_a_language_zz"), false)
	H.info("bundled markdown=%s markdown_inline=%s", tostring(Syn.has_bundled_parser("markdown")), tostring(Syn.has_bundled_parser("markdown_inline")))
end)

-- ===========================================================================
-- Queries
-- ===========================================================================
H.test("queries: brackets and quotes are balanced in every query string", function()
	for name, q in pairs(Syn.queries) do
		local stripped = q:gsub('\\.', ''):gsub('"[^"\n]*"', '""')
		local depth_p, depth_b = 0, 0
		for ch in stripped:gmatch("[%(%)%[%]]") do
			if ch == "(" then depth_p = depth_p + 1 elseif ch == ")" then depth_p = depth_p - 1
			elseif ch == "[" then depth_b = depth_b + 1 else depth_b = depth_b - 1 end
			H.ok(depth_p >= 0 and depth_b >= 0, name .. ": closing bracket without opener")
		end
		H.eq({ depth_p, depth_b }, { 0, 0 }, name .. ": unbalanced brackets")
		H.eq(select(2, q:gsub('"', "")) % 2, select(2, q:gsub('\\"', "")) % 2, name .. ": odd number of quotes")
	end
end)

H.test("queries: markdown queries compile against the markdown parsers (bundled with Neovim)", function()
	if not (Syn.has_bundled_parser("markdown") and Syn.has_bundled_parser("markdown_inline")) then
		H.skip("this Neovim has no bundled markdown parsers (the integration tier builds and checks them)")
	end
	local Q = Syn.queries
	for _, c in ipairs({
		{ "markdown", Q.markdown_highlights, "markdown_highlights" },
		{ "markdown", Q.markdown_injections, "markdown_injections" },
		{ "markdown", Q.md_conceal_block, "md_conceal_block" },
		{ "markdown_inline", Q.markdown_inline_highlights, "markdown_inline_highlights" },
		{ "markdown_inline", Q.md_conceal_inline, "md_conceal_inline" },
	}) do
		local ok, err = pcall(vim.treesitter.query.parse, c[1], c[2])
		H.ok(ok, c[3] .. " does not parse against the " .. c[1] .. " grammar: " .. tostring(err))
	end
end)

-- ===========================================================================
-- bootstrap_parser pipeline (fake compiler, loopback tarballs)
-- ===========================================================================
local function with_spec(name, spec, fn)
	Syn.TS_GRAMMAR_SPECS[name] = spec
	local ok, err = pcall(fn)
	Syn.TS_GRAMMAR_SPECS[name] = nil
	if not ok then error(err, 0) end
end
--- PATH with archive tools and a fake `cc`; every invocation's argv is appended to <mark>/cc.log.
local function compiler_env(opts)
	opts = opts or {}
	if H.is_windows() then H.skip("shell-script fakes need a POSIX host") end
	local dir = F.restricted_path(F.BASE_TOOLS)
	with_path(dir)
	local mark = H.tmpdir("mark")
	if not opts.no_cc then
		H.fake_exe(dir .. "/cc", string.format([[
case "$1" in --version) echo "fake cc"; exit 0;; esac
echo "$@" >> %q/cc.log
pwd >> %q/cc.cwd
%s
out=""; while [ $# -gt 0 ]; do if [ "$1" = "-o" ]; then out="$2"; fi; shift; done
printf 'FAKELIB' > "$out"
exit 0]], mark, mark, opts.compile_fails and "echo 'parser.c:1:1: error: boom' >&2; exit 1" or ""))
	end
	return { dir = dir, mark = mark }
end
local function grammar_tar(wrapper, with_scanner, subdirs)
	local files = {}
	for _, sd in ipairs(subdirs or { "" }) do
		local prefix = wrapper .. "/" .. (sd ~= "" and (sd .. "/") or "")
		files[prefix .. "src/parser.c"] = "/* parser */"
		if with_scanner then files[prefix .. "src/scanner.c"] = "/* scanner */" end
	end
	files[wrapper .. "/pad.bin"] = F.random_bytes(8192) -- the downloader rejects archives under 1 KiB
	return F.archive_bytes("tar.gz", files)
end
local function build(name, timeout)
	return H.await(function(cb) Syn.bootstrap_parser(name, cb) end, timeout or 60000)
end
local function fake_spec(srv, extra)
	return vim.tbl_extend("force", { url = srv.base .. "/g.tar.gz", targets = { { lang = "fakelang", subdir = "" } } }, extra or {})
end
local function no_litter(bin_dir)
	for name in vim.fs.dir(bin_dir) do
		H.nok(name:match("_stage$") or name:match("%.old") , "leftover: " .. name)
	end
end

H.test("bootstrap_parser: download -> extract -> compile (right flags) -> install as <lang><ext>, stage removed", function()
	local env = compiler_env()
	local srv = F.serve_routes({ ["/g.tar.gz"] = grammar_tar("tree-sitter-fakelang-master", true) })
	Syn.hooks.allow_loopback_http = true
	with_spec("fakelang", fake_spec(srv), function()
		local ok, err = build("fakelang")
		H.eq({ ok, err }, { true, nil })
		local ext = Syn.parser_ext_for_os(Helpers.get_os())
		local lib = join(Helpers.get_bin_dir(), "fakelang" .. ext)
		H.eq(H.read(lib), "FAKELIB")
		no_litter(Helpers.get_bin_dir())
		local log = H.read(env.mark .. "/cc.log")
		H.has(log, "-shared")
		H.has(log, "/src/parser.c")
		H.has(log, "/src/scanner.c")
		H.has(log, "-o ")
	end)
	srv.close()
end)

H.test("bootstrap_parser: grammar without scanner.c; existing library replaced without leaving .old files", function()
	local env = compiler_env()
	local srv = F.serve_routes({ ["/g.tar.gz"] = grammar_tar("tree-sitter-fakelang-master", false) })
	Syn.hooks.allow_loopback_http = true
	with_spec("fakelang", fake_spec(srv), function()
		local ext = Syn.parser_ext_for_os(Helpers.get_os())
		local lib = join(Helpers.get_bin_dir(), "fakelang" .. ext)
		H.write(lib, "OLD BUILD")
		local ok = build("fakelang")
		H.eq(ok, true)
		H.eq(H.read(lib), "FAKELIB")
		H.lacks(H.read(env.mark .. "/cc.log"), "scanner.c")
		no_litter(Helpers.get_bin_dir())
	end)
	srv.close()
end)

H.test("bootstrap_parser: multi-target grammars (markdown layout) build every target from its subdir", function()
	local env = compiler_env()
	local tar = grammar_tar("tree-sitter-markdown-split", true, { "tree-sitter-markdown", "tree-sitter-markdown-inline" })
	local srv = F.serve_routes({ ["/g.tar.gz"] = tar })
	Syn.hooks.allow_loopback_http = true
	with_spec("fakemd", {
		url = srv.base .. "/g.tar.gz",
		targets = { { lang = "fakemd", subdir = "tree-sitter-markdown" }, { lang = "fakemd_inline", subdir = "tree-sitter-markdown-inline" } },
	}, function()
		local ok = build("fakemd")
		H.eq(ok, true)
		local ext = Syn.parser_ext_for_os(Helpers.get_os())
		H.ok(Helpers.is_regular_file(join(Helpers.get_bin_dir(), "fakemd" .. ext)))
		H.ok(Helpers.is_regular_file(join(Helpers.get_bin_dir(), "fakemd_inline" .. ext)))
		local log = H.read(env.mark .. "/cc.log")
		H.has(log, "tree-sitter-markdown/src/parser.c")
		H.has(log, "tree-sitter-markdown-inline/src/parser.c")
	end)
	srv.close()
end)

H.test("bootstrap_parser: compiler failure -> message with compiler output, nothing installed, no retry until reset_failures", function()
	compiler_env({ compile_fails = true })
	local srv = F.serve_routes({ ["/g.tar.gz"] = grammar_tar("tree-sitter-fakelang-master", true) })
	Syn.hooks.allow_loopback_http = true
	with_spec("fakelang", fake_spec(srv), function()
		local ok, err = build("fakelang")
		H.eq(ok, false)
		H.has(err, "Compiler failed (1)")
		H.has(err, "boom")
		H.eq(#srv.hits, 1)
		local ext = Syn.parser_ext_for_os(Helpers.get_os())
		H.nok(Helpers.exists(join(Helpers.get_bin_dir(), "fakelang" .. ext)))
		no_litter(Helpers.get_bin_dir())
		-- a FileType event for every new python buffer must not re-download + re-compile
		local ok2, err2 = build("fakelang")
		H.eq(ok2, false)
		H.has(err2, "not retrying")
		H.eq(#srv.hits, 1)
		Syn.reset_failures()
		build("fakelang")
		H.eq(#srv.hits, 2, "reset_failures re-arms the bootstrap")
	end)
	srv.close()
end)

H.test("bootstrap_parser: concurrent requests share one build and all callbacks fire", function()
	compiler_env()
	local srv = F.serve_routes({ ["/g.tar.gz"] = { body = grammar_tar("tree-sitter-fakelang-master", true), delay = 300 } })
	Syn.hooks.allow_loopback_http = true
	with_spec("fakelang", fake_spec(srv), function()
		local results = {}
		for i = 1, 3 do Syn.bootstrap_parser("fakelang", function(ok) results[i] = ok end) end
		H.wait_for(function() return results[1] ~= nil and results[2] ~= nil and results[3] ~= nil end, 30000)
		H.eq(results, { true, true, true })
		H.eq(#srv.hits, 1)
	end)
	srv.close()
end)

H.test("bootstrap_parser: unknown spec, no compiler, 404, corrupt archive, archive without src/ are each reported", function()
	local ok, err = build("no_such_grammar")
	H.eq(ok, false)
	H.has(err, "Unsupported tree-sitter grammar")

	compiler_env({ no_cc = true })
	local srv = F.serve_routes({ ["/g.tar.gz"] = grammar_tar("w", true) })
	Syn.hooks.allow_loopback_http = true
	with_spec("fakelang", fake_spec(srv), function()
		local ok2, err2 = build("fakelang")
		H.eq(ok2, false)
		H.has(err2, "No C compiler")
		H.eq(#srv.hits, 0, "must not download when it cannot compile")
	end)
	srv.close()

	compiler_env()
	local cases = {
		{ nil, "Failed to download" },
		{ F.random_bytes(5000), "Failed to extract" },
		{ F.archive_bytes("tar.gz", { ["w/readme"] = "x", ["w/pad"] = F.random_bytes(5000) }), "Could not locate grammar source" },
	}
	for _, c in ipairs(cases) do
		local routes = c[1] and { ["/g.tar.gz"] = c[1] } or {}
		local s = F.serve_routes(routes)
		with_spec("fakelang", fake_spec(s), function()
			Syn.reset_failures()
			local okc, errc = build("fakelang")
			H.eq(okc, false, c[2])
			H.has(errc, c[2])
			no_litter(Helpers.get_bin_dir())
		end)
		s.close()
	end
end)

-- ===========================================================================
-- setup(): FileType wiring
-- ===========================================================================
local function stub_bootstrap()
	local calls = {}
	local old = Syn.bootstrap_parser
	Syn.bootstrap_parser = function(name, cb) calls[#calls + 1] = name; if cb then vim.schedule(function() cb(false, "stubbed failure") end) end end
	return calls, function() Syn.bootstrap_parser = old end
end

H.test("setup: python/rust FileType with no parser installed triggers exactly one bootstrap and warns on failure", function()
	local calls, restore = stub_bootstrap()
	local ok, err = pcall(function()
		Syn.setup()
		vim.cmd("enew"); vim.bo.filetype = "python"
		H.eq(calls, { "python" })
		H.wait_for(function() return H.notified("stubbed failure", vim.log.levels.WARN) end, 5000)
		vim.cmd("enew"); vim.bo.filetype = "rust"
		H.eq(calls, { "python", "rust" })
		H.ok(H.notified("Building tree-sitter-rust parser"))
		H.wait_for(function()
			local n = 0
			for _, x in ipairs(H.notifications) do if x.msg:find("stubbed failure", 1, true) then n = n + 1 end end
			return n >= 2
		end, 5000, "both stubbed callbacks must be delivered before the notify stub is removed")
	end)
	restore()
	if not ok then error(err, 0) end
end)

H.test("setup: an installed-but-unloadable parser (e.g. ABI mismatch) warns with the loader's reason and does not rebuild", function()
	local calls, restore = stub_bootstrap()
	local ok, err = pcall(function()
		Syn.setup()
		local ext = Syn.parser_ext_for_os(Helpers.get_os())
		H.write(join(Helpers.get_bin_dir(), "python" .. ext), "not a real parser")
		vim.cmd("enew"); vim.bo.filetype = "python"
		H.eq(calls, {})
		H.ok(H.notified("Cannot load python parser", vim.log.levels.WARN), vim.inspect(H.notifications))
	end)
	restore()
	if not ok then error(err, 0) end
end)

H.test("setup: markdown only bootstraps when Neovim has no bundled markdown parsers", function()
	local calls, restore = stub_bootstrap()
	local ok, err = pcall(function()
		Syn.setup()
		vim.cmd("enew"); vim.bo.filetype = "markdown"
		local bundled = Syn.has_bundled_parser("markdown") and Syn.has_bundled_parser("markdown_inline")
		H.eq(#calls, bundled and 0 or 1, "bundled=" .. tostring(bundled))
		H.eq(vim.wo.conceallevel, 2)
		H.eq(vim.bo.textwidth, 100)
	end)
	restore()
	if not ok then error(err, 0) end
end)

H.test("setup: registers the autocmd groups once (idempotent) and a C buffer never throws", function()
	Syn.setup()
	Syn.setup()
	for _, g in ipairs({ "CSyntax", "PYSyntax", "RSSyntax", "MDSyntax" }) do
		H.ok(#vim.api.nvim_get_autocmds({ group = g }) >= 1, g)
	end
	H.eq(#vim.api.nvim_get_autocmds({ group = "PYSyntax" }), 1, "clear=true: no duplicate handlers")
	vim.cmd("enew")
	H.ok(pcall(function() vim.bo.filetype = "c" end))
end)
