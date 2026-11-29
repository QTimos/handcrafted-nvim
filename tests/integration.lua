-- Real installs (run with --integration). Each test installs into a private temp BinDir (never your <config>/bin),
-- verifies the binary runs, and where possible does a real LSP handshake / real tag generation / real parser load.
-- Needs network access to GitHub, nodejs.org, the npm registry (and the Go proxy for gopls).
local H = require("harness")
local Helpers = require("helpers")
local Lsp = require("lsp")
local Tags = require("ctags")
local Syn = require("syntax_highlighting")

local function servers() return Lsp.build_servers_table() end

local function install(key, timeout, allow_system)
	local srv = servers()[key]
	local t0 = vim.uv.hrtime()
	local ok, err = H.await(function(cb) srv.install(Helpers.BinDir, cb) end, timeout or 300000)
	H.info("%s install: ok=%s err=%s (%.1fs)", srv.name, tostring(ok), tostring(err), (vim.uv.hrtime() - t0) / 1e9)
	H.ok(ok, srv.name .. " install failed: " .. tostring(err))
	local fresh = servers()[key]
	local cmd = fresh.get_cmd()
	H.ok(cmd, srv.name .. ": get_cmd() found nothing after a successful install")
	H.info("%s cmd: %s", srv.name, table.concat(cmd, " "))
	-- the installed (not system) binary must be the one we resolved
	if not allow_system then
		H.has(cmd[1]:gsub("\\", "/"), Helpers.BinDir:gsub("\\", "/"), "resolved a system binary, not the installed one")
	end
	return fresh, cmd
end

--- Real `initialize` handshake: start the server through the production code and wait for the client to be ready.
local function handshake(server, cmd, ft, lines, fname)
	local dir = H.tmpdir("proj")
	local path = dir .. "/" .. fname
	H.write(path, table.concat(lines, "\n") .. "\n")
	vim.cmd("edit " .. vim.fn.fnameescape(path))
	local buf = vim.api.nvim_get_current_buf()
	vim.bo[buf].filetype = ft
	Lsp.start_for_buffer(server, cmd, buf)
	H.wait_for(function()
		for _, c in ipairs(vim.lsp.get_clients({ bufnr = buf, name = server.name })) do
			if c.initialized then return true end
		end
		return false
	end, 60000, server.name .. " never completed the LSP initialize handshake")
	local client = vim.lsp.get_clients({ bufnr = buf, name = server.name })[1]
	H.ok(client and not client:is_stopped(), server.name .. " client stopped right after start")
	H.info("%s handshake ok (server capabilities: %d keys)", server.name, vim.tbl_count(client.server_capabilities or {}))
	client:stop(true)
	H.wait_for(function() return client:is_stopped() end, 10000, "client did not stop")
	vim.cmd("bwipeout! " .. buf)
end

H.integration("rust-analyzer: install, verify, LSP handshake", function()
	local srv, cmd = install("rust")
	H.ok(H.await(function(cb) Helpers.verify_binary(cmd[1], { "--version" }, { expect = "rust-analyzer" }, cb) end, 30000))
	handshake(srv, cmd, "rust", { "fn main() {}" }, "main.rs")
end)

H.integration("clangd: install, verify, LSP handshake", function()
	local srv, cmd = install("c")
	H.ok(H.await(function(cb) Helpers.verify_binary(cmd[1], { "--version" }, { expect = "clangd" }, cb) end, 30000))
	handshake(srv, cmd, "c", { "int main(void) { return 0; }" }, "main.c")
end)

H.integration("lua-language-server: install, verify, LSP handshake", function()
	local srv, cmd = install("lua")
	H.ok(H.await(function(cb) Helpers.verify_binary(cmd[1], { "--version" }, {}, cb) end, 30000))
	handshake(srv, cmd, "lua", { "local x = 1", "print(x)" }, "a.lua")
end)

H.integration("pyright: install (bundled Node + npm), node kept, LSP handshake", function()
	local srv, cmd = install("python", 600000, true)
	H.eq(#cmd, 3)
	H.eq(cmd[3], "--stdio")
	H.ok(Helpers.is_regular_file(cmd[2]), "pyright entry script missing: " .. cmd[2])
	H.has(cmd[2]:gsub("\\", "/"), Helpers.BinDir:gsub("\\", "/"), "pyright was not installed into the private BinDir")
	-- the node we launch with must run
	H.ok(H.await(function(cb) Helpers.verify_binary(cmd[1], { "--version" }, { expect = "v" }, cb) end, 30000))
	-- Either the bundled Node is kept on disk (needed at run time) or a system node was used (no download then).
	local bundled = cmd[1]:gsub("\\", "/"):find(Helpers.BinDir:gsub("\\", "/"), 1, true)
	H.info("pyright runs on %s node", bundled and "BUNDLED" or "SYSTEM")
	H.ok(bundled or cmd[1] == Helpers.norm_path(vim.fn.exepath("node")), "node is neither bundled nor the system node")
	handshake(srv, cmd, "python", { "x: int = 1" }, "m.py")
end)

H.integration("gopls: install via the Go toolchain, verify, LSP handshake", function()
	if not H.have("go") then H.skip("go toolchain not installed") end
	local srv, cmd = install("go", 600000)
	H.ok(H.await(function(cb) Helpers.verify_binary(cmd[1], { "version" }, {}, cb) end, 30000))
	local dir = H.tmpdir("gomod")
	H.write(dir .. "/go.mod", "module example.com/t\n\ngo 1.20\n")
	handshake(srv, cmd, "go", { "package main", "", "func main() {}" }, "main.go")
end)

-- ---------------------------------------------------------------------------
-- ctags
-- ---------------------------------------------------------------------------
H.integration("ctags: bootstrap a real Universal Ctags, then generate real tags for a C file", function()
	-- Hide any system ctags so the download path is what is exercised.
	local FK = require("fakes")
	local saved_path = vim.env.PATH
	local ok_cc = Helpers.find_c_compiler()
	H.ok(ok_cc, "a C compiler is required to resolve include dirs")
	Tags._reset_state()
	Tags.reset_cache()
	local sep = Helpers.path_sep()
	local keep = {}
	local cc_dir = vim.fs.dirname(ok_cc)
	-- compiler dir stays, but is filtered of ctags binaries by shadowing: build a PATH of only the compiler dir
	-- when it does not itself contain ctags.
	local has_ctags_there = vim.uv.fs_stat(cc_dir .. "/ctags") or vim.uv.fs_stat(cc_dir .. "/ctags.exe")
	if has_ctags_there then H.skip("compiler directory also holds a ctags; cannot hide system ctags") end
	vim.env.PATH = FK.restricted_path and FK.restricted_path(FK.BASE_TOOLS) or cc_dir
	vim.env.PATH = cc_dir .. sep .. vim.env.PATH
	local path, err
	local done = false
	Tags.bootstrap_ctags(function(p) path = p; done = true end)
	H.wait_for(function() return done end, 300000, "bootstrap_ctags never completed")
	vim.env.PATH = saved_path
	H.info("bootstrapped ctags: %s", tostring(path))
	H.ok(path and Helpers.is_executable_file(path), "no executable ctags came out of the bootstrap")
	H.ok(Tags.is_universal_ctags(path), "bootstrapped binary is not Universal Ctags")

	local proj = H.tmpdir("ctagsproj")
	H.write(proj .. "/a.c", "#include <stdio.h>\nint integration_marker_fn(int x) { return x + 1; }\nint main(void){ return integration_marker_fn(1); }\n")
	local old_cwd = vim.fn.getcwd()
	vim.cmd("cd " .. vim.fn.fnameescape(proj))
	vim.cmd("edit " .. vim.fn.fnameescape(proj .. "/a.c"))
	Tags.ctags()
	H.wait_for(function() return Helpers.is_regular_file(proj .. "/tags") end, 120000, "no tags file was generated")
	H.sleep(500)
	vim.cmd("cd " .. vim.fn.fnameescape(old_cwd))
	local tags = H.read(proj .. "/tags")
	H.has(tags, "integration_marker_fn", "tags file lacks the symbol we defined")
	H.has(tags, "main")
end)

-- ---------------------------------------------------------------------------
-- tree-sitter
-- ---------------------------------------------------------------------------
local QUERY_LANG = {
	python = "python", rust = "rust",
	markdown_highlights = "markdown", markdown_injections = "markdown", md_conceal_block = "markdown",
	markdown_inline_highlights = "markdown_inline", md_conceal_inline = "markdown_inline",
}
local SNIPPETS = {
	python = "import os\n\nasync def f(x: int) -> str:\n    \"\"\"doc\"\"\"\n    return f'{x}' + r'raw'\n",
	rust = "/// doc\nfn main() { let x: u32 = 1; println!(\"{}\", x); }\n",
}

local function build_parser(name)
	Syn._reset_state()
	local t0 = vim.uv.hrtime()
	local ok, err = H.await(function(cb) Syn.bootstrap_parser(name, cb) end, 400000)
	H.info("parser %s: ok=%s err=%s (%.1fs)", name, tostring(ok), tostring(err), (vim.uv.hrtime() - t0) / 1e9)
	H.ok(ok, name .. " parser bootstrap failed: " .. tostring(err))
end

for _, spec in ipairs({ "python", "rust", "markdown" }) do
	H.integration("tree-sitter " .. spec .. ": download grammar, compile, load, parse, and every highlight query compiles against it", function()
		if not Helpers.find_c_compiler() then H.skip("no C compiler") end
		build_parser(spec)
		local langs = spec == "markdown" and { "markdown", "markdown_inline" } or { spec }
		for _, lang in ipairs(langs) do
			local ok, err = Syn.ts_add(lang)
			H.ok(ok, lang .. " parser did not load after bootstrap: " .. tostring(err))
		end
		if SNIPPETS[spec] then
			local parser = vim.treesitter.get_string_parser(SNIPPETS[spec], spec)
			local tree = parser:parse()[1]
			H.ok(tree and not tree:root():has_error(), spec .. " snippet parsed with errors: " .. tostring(tree and tree:root():sexpr()))
		end
		local bad = {}
		for qname, lang in pairs(QUERY_LANG) do
			local belongs = (spec == "markdown") == (lang:find("^markdown") ~= nil)
			if belongs and (lang == spec or (spec == "markdown" and lang:find("^markdown"))) then
				local ok, err = pcall(vim.treesitter.query.parse, lang, Syn.queries[qname])
				H.info("query %-28s on %-16s %s", qname, lang, ok and "ok" or ("FAIL: " .. tostring(err)))
				if not ok then bad[#bad + 1] = qname .. ": " .. tostring(err) end
			end
		end
		H.eq(bad, {}, "queries drifted from the grammar")
	end)
end

-- ---------------------------------------------------------------------------
-- Full flow
-- ---------------------------------------------------------------------------
H.integration("bootstrap_and_start: with no system server, opening a file installs and starts rust-analyzer", function()
	local FK = require("fakes")
	local saved_path = vim.env.PATH
	vim.env.PATH = FK.restricted_path(FK.BASE_TOOLS)
	Lsp._reset_state()
	local srv = servers().rust
	H.eq(srv.get_cmd(), nil, "rust-analyzer still visible on the restricted PATH")
	local dir = H.tmpdir("flow")
	H.write(dir .. "/Cargo.toml", "[package]\nname=\"t\"\nversion=\"0.1.0\"\nedition=\"2021\"\n")
	H.write(dir .. "/main.rs", "fn main() {}\n")
	vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/main.rs"))
	local buf = vim.api.nvim_get_current_buf()
	vim.bo[buf].filetype = "rust"
	Lsp.bootstrap_and_start(srv, buf)
	local ok = pcall(H.wait_for, function()
		if H.notified("Failed to install") then return true end
		for _, c in ipairs(vim.lsp.get_clients({ bufnr = buf, name = "rust-analyzer" })) do
			if c.initialized then return true end
		end
		return false
	end, 300000, "rust-analyzer was not installed+started")
	ok = ok and #vim.lsp.get_clients({ bufnr = buf, name = "rust-analyzer" }) > 0
	vim.env.PATH = saved_path
	H.ok(ok, "bootstrap_and_start did not produce a running rust-analyzer")
	for _, c in ipairs(vim.lsp.get_clients({ bufnr = buf })) do c:stop(true) end
end)
