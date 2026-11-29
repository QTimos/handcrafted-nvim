-- Platform -> download resolution, for EVERY platform in the matrix, against fixed fixtures.
--
-- Provenance of the fixtures:
--   * rust-analyzer: the 9 existing names below were HEAD-checked against github.com/rust-lang/rust-analyzer
--     (releases/latest/download/<name> -> 200) and the 3 absent ones returned 404 (2026-11-28).
--   * clangd / lua-language-server / ctags: names follow the published naming schemes but could not be listed
--     from the build sandbox (api.github.com is blocked there). The `--online` tier re-checks all of them
--     against the live releases, so treat these as the *specification* the matchers are tested against.
local H = require("harness")
local Helpers = require("helpers")
local Matrix = require("matrix")
local Lsp = require("lsp")
local Tags = require("ctags")

local function asset(name, repo)
	return { name = name, browser_download_url = Helpers.GITHUB_DL .. (repo or "o/r") .. "/releases/download/v1/" .. name }
end
local function assets(names, repo)
	local t = {}
	for _, n in ipairs(names) do t[#t + 1] = asset(n, repo) end
	return t
end
local UNSUPPORTED = "UNSUPPORTED"

--- Run a resolver over the whole matrix and compare with `expected[label]` ("UNSUPPORTED" | asset name | nil).
local function check_matrix(tool, expected, resolve)
	local problems = {}
	for _, spec in ipairs(Matrix.list) do
		local ok, got = pcall(resolve, Matrix.platform(spec))
		if not ok then
			problems[#problems + 1] = string.format("%-28s threw: %s", spec.label, tostring(got))
		elseif got ~= expected[spec.label] then
			problems[#problems + 1] = string.format("%-28s expected %s, got %s", spec.label, tostring(expected[spec.label]), tostring(got))
		end
	end
	for label in pairs(expected) do
		if not Matrix.by_label[label] then problems[#problems + 1] = "expected-table has unknown platform " .. label end
	end
	if #problems > 0 then
		error(tool .. ": " .. #problems .. " platform(s) resolve wrongly:\n  " .. table.concat(problems, "\n  "), 0)
	end
end

-- ===========================================================================
-- rust-analyzer
-- ===========================================================================
local RA_VERIFIED_PRESENT = {
	["rust-analyzer-x86_64-unknown-linux-gnu.gz"] = true,
	["rust-analyzer-x86_64-unknown-linux-musl.gz"] = true,
	["rust-analyzer-aarch64-unknown-linux-gnu.gz"] = true,
	["rust-analyzer-arm-unknown-linux-gnueabihf.gz"] = true,
	["rust-analyzer-x86_64-apple-darwin.gz"] = true,
	["rust-analyzer-aarch64-apple-darwin.gz"] = true,
	["rust-analyzer-x86_64-pc-windows-msvc.zip"] = true,
	["rust-analyzer-aarch64-pc-windows-msvc.zip"] = true,
	["rust-analyzer-i686-pc-windows-msvc.zip"] = true,
}
local RA_VERIFIED_ABSENT = {
	"rust-analyzer-aarch64-unknown-linux-musl.gz",
	"rust-analyzer-powerpc64le-unknown-linux-gnu.gz",
	"rust-analyzer-riscv64gc-unknown-linux-gnu.gz",
}
local RA_EXPECTED = {
	["Windows/x86_64"] = "rust-analyzer-x86_64-pc-windows-msvc.zip",
	["Windows/arm64"] = "rust-analyzer-aarch64-pc-windows-msvc.zip",
	["Windows/x86"] = "rust-analyzer-i686-pc-windows-msvc.zip",
	["Mac/x86_64"] = "rust-analyzer-x86_64-apple-darwin.gz",
	["Mac/arm64"] = "rust-analyzer-aarch64-apple-darwin.gz",
	["Linux/x86_64"] = "rust-analyzer-x86_64-unknown-linux-gnu.gz",
	["Linux/arm64"] = "rust-analyzer-aarch64-unknown-linux-gnu.gz",
	["Linux/arm"] = "rust-analyzer-arm-unknown-linux-gnueabihf.gz",
	["Linux/x86_64/musl"] = "rust-analyzer-x86_64-unknown-linux-musl.gz",
}
for _, spec in ipairs(Matrix.list) do
	RA_EXPECTED[spec.label] = RA_EXPECTED[spec.label] or UNSUPPORTED
end

H.test("rust-analyzer: every platform resolves to the exact verified asset (or a clear 'unsupported')", function()
	check_matrix("rust-analyzer", RA_EXPECTED, function(p)
		local name, err = Lsp.rust_analyzer_asset(p)
		if not name then
			assert(type(err) == "string" and err:find("rust-analyzer", 1, true), "unsupported platforms need an explanatory error")
			return UNSUPPORTED
		end
		return name
	end)
end)

H.test("rust-analyzer: every name we can request is one that really exists upstream", function()
	for label, name in pairs(RA_EXPECTED) do
		if name ~= UNSUPPORTED then
			H.ok(RA_VERIFIED_PRESENT[name], label .. " -> " .. name .. " was never verified to exist")
		end
	end
	-- and the verified-missing ones must be reported as unsupported rather than requested
	for _, missing in ipairs(RA_VERIFIED_ABSENT) do
		for label, name in pairs(RA_EXPECTED) do H.ne(name, missing, label .. " requests a 404 asset") end
	end
end)

H.test("rust-analyzer: archive type matches the platform (zip on Windows, gz elsewhere); triple is returned", function()
	for _, spec in ipairs(Matrix.list) do
		local p = Matrix.platform(spec)
		local name, _, triple = Lsp.rust_analyzer_asset(p)
		if name then
			H.eq(name:sub(-4) == ".zip", p.is_win, spec.label)
			H.eq(name, "rust-analyzer-" .. triple .. (p.is_win and ".zip" or ".gz"), spec.label)
		end
	end
end)

H.test("rust-analyzer: the unsupported error tells the user what to do instead", function()
	local _, err = Lsp.rust_analyzer_asset(Matrix.platform(Matrix.by_label["Linux/riscv64"]))
	H.has(err, "rustup")
	H.has(err, "Linux")
	H.has(err, "riscv64")
	local _, err2 = Lsp.rust_analyzer_asset(Helpers.get_platform({ os = "Linux", arch = "arm64", libc = "musl" }))
	H.has(err2, "musl")
end)

-- ===========================================================================
-- clangd
-- ===========================================================================
local CLANGD_REAL = {
	"clangd-linux-21.1.0.zip", "clangd-mac-21.1.0.zip", "clangd-windows-21.1.0.zip",
	"clangd_indexing_tools-linux-21.1.0.zip", "clangd_indexing_tools-mac-21.1.0.zip", "clangd_indexing_tools-windows-21.1.0.zip",
}
local CLANGD_WITH_ARM = vim.list_extend(vim.deepcopy(CLANGD_REAL), { "clangd-linux-arm64-21.1.0.zip", "clangd-mac-arm64-21.1.0.zip", "clangd-windows-arm64-21.1.0.zip" })

local function resolve_clangd(names)
	return function(p)
		local rank, err = Lsp.clangd_ranker(p)
		if not rank then
			H.ok(type(err) == "string" and #err > 0)
			return UNSUPPORTED
		end
		local best = Helpers.pick_best_asset(assets(names, "clangd/clangd"), rank)
		return best and best.name or nil
	end
end

local CLANGD_EXPECTED = {
	["Windows/x86_64"] = "clangd-windows-21.1.0.zip",
	["Windows/arm64"] = "clangd-windows-21.1.0.zip", -- x64 build under emulation
	["Windows/x86"] = UNSUPPORTED,
	["Mac/x86_64"] = "clangd-mac-21.1.0.zip",
	["Mac/arm64"] = "clangd-mac-21.1.0.zip", -- x64 build under Rosetta
	["Linux/x86_64"] = "clangd-linux-21.1.0.zip",
	-- Linux/arm64: valid platform, but upstream publishes no build -> resolver finds nothing (nil)
}
for _, spec in ipairs(Matrix.list) do
	if CLANGD_EXPECTED[spec.label] == nil and spec.label ~= "Linux/arm64" then CLANGD_EXPECTED[spec.label] = UNSUPPORTED end
end

H.test("clangd: every platform against the published asset list", function()
	check_matrix("clangd", CLANGD_EXPECTED, resolve_clangd(CLANGD_REAL))
end)

H.test("clangd: if native arm64 builds appear they win on arm64 and are never picked on x86_64", function()
	local got = resolve_clangd(CLANGD_WITH_ARM)
	H.eq(got(Matrix.platform(Matrix.by_label["Linux/arm64"])), "clangd-linux-arm64-21.1.0.zip")
	H.eq(got(Matrix.platform(Matrix.by_label["Mac/arm64"])), "clangd-mac-arm64-21.1.0.zip")
	H.eq(got(Matrix.platform(Matrix.by_label["Windows/arm64"])), "clangd-windows-arm64-21.1.0.zip")
	H.eq(got(Matrix.platform(Matrix.by_label["Linux/x86_64"])), "clangd-linux-21.1.0.zip")
	H.eq(got(Matrix.platform(Matrix.by_label["Mac/x86_64"])), "clangd-mac-21.1.0.zip")
	H.eq(got(Matrix.platform(Matrix.by_label["Windows/x86_64"])), "clangd-windows-21.1.0.zip")
end)

H.test("clangd: the indexing-tools archives are never selected", function()
	for _, spec in ipairs(Matrix.list) do
		local got = resolve_clangd(CLANGD_REAL)(Matrix.platform(spec))
		if got and got ~= UNSUPPORTED then H.lacks(got, "indexing") end
	end
end)

H.test("clangd: musl is refused with a pointer to the package manager (glibc-only binaries)", function()
	local rank, err = Lsp.clangd_ranker(Matrix.platform(Matrix.by_label["Linux/x86_64/musl"]))
	H.eq(rank, nil)
	H.has(err, "glibc")
	H.has(err, "package manager")
end)

-- ===========================================================================
-- lua-language-server
-- ===========================================================================
local LUALS = {
	"lua-language-server-3.15.0-darwin-arm64.tar.gz", "lua-language-server-3.15.0-darwin-x64.tar.gz",
	"lua-language-server-3.15.0-linux-arm64.tar.gz", "lua-language-server-3.15.0-linux-x64.tar.gz",
	"lua-language-server-3.15.0-linux-x64-musl.tar.gz",
	"lua-language-server-3.15.0-win32-ia32.zip", "lua-language-server-3.15.0-win32-x64.zip",
}
local LUALS_EXPECTED = {
	["Windows/x86_64"] = "lua-language-server-3.15.0-win32-x64.zip",
	["Windows/arm64"] = "lua-language-server-3.15.0-win32-x64.zip",
	["Windows/x86"] = "lua-language-server-3.15.0-win32-ia32.zip",
	["Mac/x86_64"] = "lua-language-server-3.15.0-darwin-x64.tar.gz",
	["Mac/arm64"] = "lua-language-server-3.15.0-darwin-arm64.tar.gz",
	["Linux/x86_64"] = "lua-language-server-3.15.0-linux-x64.tar.gz",
	["Linux/arm64"] = "lua-language-server-3.15.0-linux-arm64.tar.gz",
	["Linux/x86_64/musl"] = "lua-language-server-3.15.0-linux-x64-musl.tar.gz",
	-- Linux/arm64/musl: valid platform, no such asset -> nil
}
for _, spec in ipairs(Matrix.list) do
	if LUALS_EXPECTED[spec.label] == nil and spec.label ~= "Linux/arm64/musl" then LUALS_EXPECTED[spec.label] = UNSUPPORTED end
end

H.test("lua-language-server: every platform against the published asset list", function()
	check_matrix("lua_ls", LUALS_EXPECTED, function(p)
		local suffix, err = Lsp.lua_ls_suffix(p)
		if not suffix then
			H.ok(type(err) == "string" and err:find("lua%-language%-server"))
			return UNSUPPORTED
		end
		local best = Helpers.pick_best_asset(assets(LUALS, "LuaLS/lua-language-server"), function(name)
			return (name:lower():sub(-#suffix) == suffix) and 1 or nil
		end)
		return best and best.name or nil
	end)
end)

H.test("lua-language-server: a glibc x64 host must never receive the musl build (and vice versa)", function()
	local glibc = Lsp.lua_ls_suffix(Helpers.get_platform({ os = "Linux", arch = "x86_64", libc = "glibc" }))
	local musl = Lsp.lua_ls_suffix(Helpers.get_platform({ os = "Linux", arch = "x86_64", libc = "musl" }))
	H.eq(glibc, "-linux-x64.tar.gz")
	H.eq(musl, "-linux-x64-musl.tar.gz")
	H.ok(("lua-language-server-3.15.0-linux-x64-musl.tar.gz"):sub(-#glibc) ~= glibc, "musl asset matches the glibc suffix")
end)

H.test("lua-language-server: 32-bit Windows gets ia32 (the old code mapped it to x64)", function()
	H.eq((Lsp.lua_ls_suffix(Helpers.get_platform({ os = "Windows", arch = "x86" }))), "-win32-ia32.zip")
end)

-- ===========================================================================
-- Node.js (bundled for pyright when no system node+npm)
-- ===========================================================================
local NODE_EXPECTED = {
	["Windows/x86_64"] = "https://nodejs.org/dist/v22.14.0/node-v22.14.0-win-x64.zip",
	["Windows/arm64"] = "https://nodejs.org/dist/v22.14.0/node-v22.14.0-win-arm64.zip",
	["Windows/x86"] = "https://nodejs.org/dist/v22.14.0/node-v22.14.0-win-x86.zip",
	["Mac/x86_64"] = "https://nodejs.org/dist/v22.14.0/node-v22.14.0-darwin-x64.tar.gz",
	["Mac/arm64"] = "https://nodejs.org/dist/v22.14.0/node-v22.14.0-darwin-arm64.tar.gz",
	["Linux/x86_64"] = "https://nodejs.org/dist/v22.14.0/node-v22.14.0-linux-x64.tar.xz",
	["Linux/arm64"] = "https://nodejs.org/dist/v22.14.0/node-v22.14.0-linux-arm64.tar.xz",
	["Linux/ppc64le"] = "https://nodejs.org/dist/v22.14.0/node-v22.14.0-linux-ppc64le.tar.xz",
}
for _, spec in ipairs(Matrix.list) do
	NODE_EXPECTED[spec.label] = NODE_EXPECTED[spec.label] or UNSUPPORTED
end
H.test("node: every platform resolves to the exact nodejs.org URL (or a clear 'unsupported')", function()
	check_matrix("node", NODE_EXPECTED, function(p)
		local target, err = Lsp.node_target(p)
		if not target then
			H.ok(type(err) == "string" and err:find("Node", 1, true))
			return UNSUPPORTED
		end
		return target.url
	end)
end)
H.test("node: version and base URL are taken from the module fields; folder/ext are consistent", function()
	Lsp.NODE_VERSION, Lsp.NODE_DIST = "v99.1.2", "http://127.0.0.1:1/dist"
	local t = Lsp.node_target(Helpers.get_platform({ os = "Linux", arch = "x86_64", libc = "glibc" }))
	H.eq(t.url, "http://127.0.0.1:1/dist/v99.1.2/node-v99.1.2-linux-x64.tar.xz")
	H.eq(t.folder, "node-v99.1.2-linux-x64")
	H.eq(t.ext, ".tar.xz")
end)
H.test("node: musl gets a package-manager hint instead of a glibc binary that cannot run", function()
	local t, err = Lsp.node_target(Helpers.get_platform({ os = "Linux", arch = "x86_64", libc = "musl" }))
	H.eq(t, nil)
	H.has(err, "musl")
	H.has(err, "package manager")
end)

-- ===========================================================================
-- universal-ctags
-- ===========================================================================
local CT_NIGHTLY = {
	"uctags-2026.11.20-linux-x86_64.tar.gz", "uctags-2026.11.20-linux-x86_64.tar.xz",
	"uctags-2026.11.20-linux-x86_64.pkg.tar.xz", "uctags-2026.11.20-linux-x86_64.debug.tar.xz",
	"uctags-2026.11.20-linux-aarch64.tar.gz", "uctags-2026.11.20-linux-aarch64.tar.xz",
	"uctags-2026.11.20-linux-ppc64le.tar.gz", "uctags-2026.11.20-linux-riscv64.tar.gz",
	"uctags-2026.11.20-linux-i686.tar.gz",
	"uctags-2026.11.20-macos-10.15-x86_64.tar.gz", "uctags-2026.11.20-macos-10.15-x86_64.tar.xz",
	"uctags-2026.11.20-macos-11.0-arm64.tar.gz", "uctags-2026.11.20-macos-11.0-arm64.tar.xz",
	"uctags-2026.11.20-x64.release.zip", "uctags-2026.11.20-x86.release.zip",
}
local CT_WIN32 = {
	"ctags-v6.2.1-x64.zip", "ctags-v6.2.1-x86.zip", "ctags-v6.2.1-clang-x64.zip", "ctags-v6.2.1-clang-x86.zip",
	"ctags-v6.2.1-x64.debug.zip", "ctags-v6.2.1-x86.debug.zip",
}
local function resolve_ctags(nightly, win32)
	return function(p)
		local repos, rank = Tags.asset_ranker(p)
		if not repos then
			H.ok(type(rank) == "string" and rank:find("Unsupported platform", 1, true), "needs an explanatory error")
			return UNSUPPORTED
		end
		local by_repo = { ["universal-ctags/ctags-nightly-build"] = nightly, ["universal-ctags/ctags-win32"] = win32 }
		for _, repo in ipairs(repos) do
			local best = Helpers.pick_best_asset(assets(by_repo[repo] or {}, repo), rank)
			if best then return best.name end
		end
		return nil
	end
end
local CT_EXPECTED = {
	["Windows/x86_64"] = "ctags-v6.2.1-x64.zip",
	["Windows/arm64"] = "ctags-v6.2.1-x64.zip",
	["Windows/x86"] = "ctags-v6.2.1-x86.zip",
	["Mac/x86_64"] = "uctags-2026.11.20-macos-10.15-x86_64.tar.gz",
	["Mac/arm64"] = "uctags-2026.11.20-macos-11.0-arm64.tar.gz",
	["Linux/x86_64"] = "uctags-2026.11.20-linux-x86_64.tar.gz",
	["Linux/arm64"] = "uctags-2026.11.20-linux-aarch64.tar.gz",
	["Linux/ppc64le"] = "uctags-2026.11.20-linux-ppc64le.tar.gz",
	["Linux/riscv64"] = "uctags-2026.11.20-linux-riscv64.tar.gz",
	["Linux/x86_64/musl"] = "uctags-2026.11.20-linux-x86_64.tar.gz",
	["Linux/arm64/musl"] = "uctags-2026.11.20-linux-aarch64.tar.gz",
	-- BSD x86_64/arm64: valid platform but no BSD build in this fixture -> nil
}
for _, spec in ipairs(Matrix.list) do
	if CT_EXPECTED[spec.label] == nil and spec.os ~= "BSD" then CT_EXPECTED[spec.label] = UNSUPPORTED end
end
H.test("ctags: every platform against the nightly + win32 asset lists", function()
	check_matrix("ctags", CT_EXPECTED, resolve_ctags(CT_NIGHTLY, CT_WIN32))
end)
H.test("ctags: Windows asks the dedicated win32 repo first, then the nightly repo; Unix only the nightly repo", function()
	local wrepos = Tags.asset_ranker(Matrix.platform(Matrix.by_label["Windows/x86_64"]))
	H.eq(wrepos, { "universal-ctags/ctags-win32", "universal-ctags/ctags-nightly-build" })
	local urepos = Tags.asset_ranker(Matrix.platform(Matrix.by_label["Linux/x86_64"]))
	H.eq(urepos, { "universal-ctags/ctags-nightly-build" })
end)
H.test("ctags: Windows falls back to the nightly zip when the win32 repo has no match", function()
	local got = resolve_ctags(CT_NIGHTLY, {})(Matrix.platform(Matrix.by_label["Windows/x86"]))
	H.eq(got, "uctags-2026.11.20-x86.release.zip")
end)
H.test("ctags: packages, debug and clang builds are never selected; .tar.gz beats .tar.xz", function()
	for _, spec in ipairs(Matrix.list) do
		local got = resolve_ctags(CT_NIGHTLY, CT_WIN32)(Matrix.platform(spec))
		if got and got ~= UNSUPPORTED then
			H.lacks(got, "debug", spec.label)
			H.lacks(got, "clang", spec.label)
			H.lacks(got, ".pkg", spec.label)
		end
	end
	local _, r = Tags.asset_ranker(Matrix.platform(Matrix.by_label["Linux/x86_64"]))
	H.ok(r("uctags-2026.11.20-linux-x86_64.tar.gz") < r("uctags-2026.11.20-linux-x86_64.tar.xz"), ".tar.gz should rank better")
end)
H.test("ctags: x86_64 hosts never receive arm builds and arm64 hosts never receive x86 builds", function()
	local fixture = vim.list_extend(vim.deepcopy(CT_NIGHTLY), { "uctags-2026.11.20-linux-armhf.tar.gz" })
	local x = resolve_ctags(fixture, {})(Matrix.platform(Matrix.by_label["Linux/x86_64"]))
	local a = resolve_ctags(fixture, {})(Matrix.platform(Matrix.by_label["Linux/arm64"]))
	H.ok(x:find("x86_64", 1, true) and not x:find("aarch64", 1, true))
	H.ok(a:find("aarch64", 1, true) and not a:find("x86", 1, true))
end)
H.test("ctags: each BSD only matches its own asset", function()
	local fixture = {
		"uctags-2026.11.20-freebsd-x86_64.tar.gz", "uctags-2026.11.20-openbsd-x86_64.tar.gz", "uctags-2026.11.20-netbsd-x86_64.tar.gz",
	}
	for _, bsd in ipairs({ "freebsd", "openbsd", "netbsd" }) do
		local got = resolve_ctags(fixture, {})(Helpers.get_platform({ os = "BSD", arch = "x86_64", bsd = bsd }))
		H.eq(got, "uctags-2026.11.20-" .. bsd .. "-x86_64.tar.gz")
	end
end)
H.test("ctags: rank functions tolerate junk names (nil, numbers, empty, huge)", function()
	for _, label in ipairs({ "Windows/x86_64", "Linux/x86_64", "Mac/arm64" }) do
		local _, rank = Tags.asset_ranker(Matrix.platform(Matrix.by_label[label]))
		for _, junk in ipairs({ "", ".tar.gz", ".zip", "uctags-.tar.gz", "uctags--linux-x86_64.tar.gz", string.rep("a", 5000) .. ".zip", 42, false }) do
			local ok, r = pcall(rank, junk)
			H.ok(ok, label .. " rank threw on " .. tostring(junk))
			H.ok(r == nil or type(r) == "number")
		end
	end
end)

-- ===========================================================================
-- Cross-tool guarantees
-- ===========================================================================
H.test("no resolver ever throws, for any platform in the matrix or a malformed one", function()
	local odd = { { os = "unknown" }, { os = "Linux", arch = "" }, { os = "Windows", arch = "sparc" }, { os = "BSD", arch = "x86_64", bsd = "dragonfly" } }
	local all = {}
	for _, spec in ipairs(Matrix.list) do all[#all + 1] = Matrix.platform(spec) end
	for _, o in ipairs(odd) do all[#all + 1] = Helpers.get_platform(o) end
	for i, p in ipairs(all) do
		for name, fn in pairs({
			ra = Lsp.rust_analyzer_asset, clangd = Lsp.clangd_ranker, luals = Lsp.lua_ls_suffix, node = Lsp.node_target, ctags = Tags.asset_ranker,
		}) do
			local ok, err = pcall(fn, p)
			H.ok(ok, string.format("%s threw for platform #%d (%s/%s): %s", name, i, tostring(p.os), tostring(p.arch), tostring(err)))
		end
	end
end)

H.test("support matrix (informational; run with -v to see it)", function()
	local rows = { string.format("%-26s %-4s %-7s %-8s %-6s %-6s", "platform", "ra", "clangd", "lua_ls", "node", "ctags") }
	local function mark(ok) return ok and "yes" or "-" end
	for _, spec in ipairs(Matrix.list) do
		local p = Matrix.platform(spec)
		rows[#rows + 1] = string.format("%-26s %-4s %-7s %-8s %-6s %-6s", spec.label,
			mark(Lsp.rust_analyzer_asset(p)), mark(Lsp.clangd_ranker(p)), mark(Lsp.lua_ls_suffix(p)),
			mark(Lsp.node_target(p)), mark(Tags.asset_ranker(p)))
	end
	for _, r in ipairs(rows) do H.info(r) end
	-- Mainstream platforms must be fully covered by every tool.
	for _, label in ipairs(Matrix.mainstream) do
		local p = Matrix.platform(Matrix.by_label[label])
		H.ok(Lsp.rust_analyzer_asset(p), label .. ": rust-analyzer")
		H.ok(Lsp.clangd_ranker(p), label .. ": clangd")
		H.ok(Lsp.lua_ls_suffix(p), label .. ": lua_ls")
		H.ok(Lsp.node_target(p), label .. ": node")
		H.ok(Tags.asset_ranker(p), label .. ": ctags")
	end
end)
