-- test_load_image_kitty.lua
-- Run with: nvim --headless -u NONE -c "luafile tests/test_load_image_kitty.lua" -c "qa!"

local uv = vim.uv or vim.loop

local cwd = uv.cwd()
local cfg = vim.fn.stdpath("config")
package.path = table.concat({
	cwd .. "/lua/?.lua",
	cwd .. "/lua/?/init.lua",
	cwd .. "/?.lua",
	cwd .. "/?/init.lua",
	cfg .. "/lua/?.lua",
	cfg .. "/lua/?/init.lua",
	package.path,
}, ";")

local Helpers = require("helpers")
Helpers.allow_loopback_http = true

local MOD_NAME = package.searchpath("md_image_loading", package.path) and "md_image_loading" or "load_image_kitty"

--------------------------------------------------------------------------------
-- Test Harness
--------------------------------------------------------------------------------
local results = {
	passed = 0,
	failed = 0,
	skipped = 0,
	details = {},
}

local function log(msg)
	io.stdout:write(msg .. "\n")
	io.stdout:flush()
end

local function record(status, suite, name, err)
	if status == "PASS" then
		results.passed = results.passed + 1
		log(string.format("  [PASS] %s :: %s", suite, name))
	elseif status == "SKIP" then
		results.skipped = results.skipped + 1
		log(string.format("  [SKIP] %s :: %s (%s)", suite, name, tostring(err or "")))
	else
		results.failed = results.failed + 1
		log(string.format("  [FAIL] %s :: %s\n         -> %s", suite, name, tostring(err)))
	end
	table.insert(results.details, { status = status, suite = suite, name = name, err = err })
end

local function assert_eq(actual, expected, msg)
	if actual ~= expected then
		error(string.format("%s (expected %s, got %s)", msg or "Assertion failed", vim.inspect(expected), vim.inspect(actual)), 2)
	end
end

local function assert_true(cond, msg)
	if not cond then
		error(msg or "Expected truthy value", 2)
	end
end

local function assert_match(str, pat, msg)
	if type(str) ~= "string" or not str:match(pat) then
		error(string.format("%s (pattern %q not found in %s)", msg or "Pattern mismatch", pat, vim.inspect(str)), 2)
	end
end

local function run_test(suite, name, fn)
	local ok, err = xpcall(fn, debug.traceback)
	if ok then
		record("PASS", suite, name)
	else
		record("FAIL", suite, name, err)
	end
end

local function wait_until(predicate, timeout_ms)
	timeout_ms = timeout_ms or 15000
	return vim.wait(timeout_ms, function()
		return predicate() == true
	end, 20)
end

--------------------------------------------------------------------------------
-- Binary Fixture Generators (Valid PNG & JPEG)
--------------------------------------------------------------------------------
local crc_table = {}
for n = 0, 255 do
	local c = n
	for _ = 0, 7 do
		if bit.band(c, 1) == 1 then
			c = bit.bxor(0xedb88320, bit.rshift(c, 1))
		else
			c = bit.rshift(c, 1)
		end
	end
	crc_table[n] = c
end

local function crc32(data)
	local c = 0xffffffff
	for i = 1, #data do
		local b = data:byte(i)
		c = bit.bxor(crc_table[bit.band(bit.bxor(c, b), 0xff)], bit.rshift(c, 8))
	end
	c = bit.bxor(c, 0xffffffff)
	if c < 0 then c = c + 4294967296 end
	return c
end

local function u32be(n)
	return string.char(
		math.floor(n / 16777216) % 256,
		math.floor(n / 65536) % 256,
		math.floor(n / 256) % 256,
		n % 256
	)
end

local function png_chunk(chunk_type, data)
	return u32be(#data) .. chunk_type .. data .. u32be(crc32(chunk_type .. data))
end

local function make_png_bytes(width, height)
	local sig = "\137PNG\r\n\26\n"
	local ihdr_data = u32be(width) .. u32be(height) .. "\8\2\0\0\0"
	local idat_data = "\x78\x9c\x63\x60\x60\x60\x00\x00\x00\x04\x00\x01"
	return sig .. png_chunk("IHDR", ihdr_data) .. png_chunk("IDAT", idat_data) .. png_chunk("IEND", "")
end

local function make_jpeg_header_bytes(width, height)
	local soi = "\xff\xd8"
	local app0 = "\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00"
	local sof0 = "\xff\xc0\x00\x0b\x08"
		.. string.char(math.floor(height / 256) % 256, height % 256)
		.. string.char(math.floor(width / 256) % 256, width % 256)
		.. "\x01\x01\x11\x00"
	local eoi = "\xff\xd9"
	return soi .. app0 .. sof0 .. eoi
end

local function write_file(path, bytes)
	Helpers.mkdir_p(vim.fs.dirname(path))
	local f = assert(io.open(path, "wb"))
	f:write(bytes)
	f:close()
end

--------------------------------------------------------------------------------
-- Locate Target Module Source
--------------------------------------------------------------------------------
local module_path = package.searchpath(MOD_NAME, package.path)
assert(module_path, "Could not find module '" .. MOD_NAME .. "' in package.path: " .. package.path)
log("=== Running Test Suite for: " .. module_path .. " ===")
local host_os, host_arch = Helpers.get_os()
log(string.format("Host OS: %s | Arch: %s | Neovim: %s\n",
	tostring(host_os),
	tostring(Helpers.normalize_arch(host_arch) or host_arch),
	tostring(vim.version())
))

local source_code = assert(io.open(module_path, "rb")):read("*a")

--------------------------------------------------------------------------------
-- SUITE 1: Static Code & Hygiene Checks
--------------------------------------------------------------------------------
log("[Suite 1] Static & Cross-Platform Code Audit")

run_test("Static", "Module compiles cleanly without syntax errors", function()
	local chunk, err = loadfile(module_path)
	assert_true(chunk ~= nil, "Syntax error: " .. tostring(err))
end)

run_test("Static", "No hardcoded /tmp paths or blocking shell calls", function()
	assert_true(not source_code:find('"/tmp/', 1, true), "Found hardcoded /tmp path")
	assert_true(not source_code:find("os.execute", 1, true), "Found blocking os.execute call")
end)

run_test("Static", "No undefined global BinDir references", function()
	for line_no, line in ipairs(Helpers.split(source_code, "\n")) do
		assert_true(not line:match("[^%w_.]BinDir[^%w_]"), "Found undefined global BinDir on line " .. line_no)
	end
end)

run_test("Static", "Base64 encoding preserves hyphens in paths", function()
	assert_true(not source_code:find(':gsub("%%-", "/")', 1, true),
		"Found destructive :gsub('%-', '/') that corrupts paths with hyphens")
end)

run_test("Static", "No non-interactive sudo/doas package manager calls", function()
	assert_true(not source_code:match('["\']doas["\']'), "Found non-interactive doas call")
	assert_true(not source_code:match('["\']sudo["\']'), "Found non-interactive sudo call")
end)

--------------------------------------------------------------------------------
-- SUITE 2: Asset Ranking Across All Platforms & Architectures
--------------------------------------------------------------------------------
log("\n[Suite 2] Cross-Platform Asset Ranker Matrix")

package.loaded[MOD_NAME] = nil
local BaseMod = require(MOD_NAME)

run_test("Ranker", "Linux x86_64 prefers gcc AppImage and rejects archives/wrong arch", function()
	assert_true(type(BaseMod.imagemagick_asset_ranker) == "function", "Expected imagemagick_asset_ranker(p)")
	local rank = BaseMod.imagemagick_asset_ranker({ os = "Linux", arch = "x86_64", is_linux = true })
	assert_true(type(rank) == "function")
	assert_eq(rank("ImageMagick-7.1.2-35-gcc-x86_64.AppImage"), 1)
	assert_eq(rank("ImageMagick-7.1.2-35-clang-x86_64.AppImage"), 2)
	assert_true(rank("ImageMagick-7.1.2-35-gcc-aarch64.AppImage") == nil)
	assert_true(rank("ImageMagick-macos-arm64-static.zip") == nil)
end)

run_test("Ranker", "Linux arm64 / aarch64 matches arm64 AppImage", function()
	local rank = BaseMod.imagemagick_asset_ranker({ os = "Linux", arch = "arm64", is_linux = true })
	assert_eq(rank("ImageMagick-7.1.2-35-aarch64.AppImage"), 1)
	assert_eq(rank("ImageMagick-7.1.2-35-arm64.AppImage"), 1)
	assert_true(rank("ImageMagick-7.1.2-35-gcc-x86_64.AppImage") == nil)
end)

run_test("Ranker", "macOS x86_64 & arm64 rank darwin/macos archives and prefer static", function()
	local rank_arm = BaseMod.imagemagick_asset_ranker({ os = "Mac", arch = "arm64", is_mac = true })
	assert_eq(rank_arm("ImageMagick-macos-arm64-static.zip"), 1)
	assert_eq(rank_arm("ImageMagick-darwin-arm64.tar.gz"), 2)
	assert_true(rank_arm("ImageMagick-macos-x86_64-static.zip") == nil)

	local rank_x64 = BaseMod.imagemagick_asset_ranker({ os = "Mac", arch = "x86_64", is_mac = true })
	assert_eq(rank_x64("ImageMagick-macos-x86_64-static.zip"), 1)
	assert_eq(rank_x64("ImageMagick-darwin-amd64.tar.xz"), 2)
end)

run_test("Ranker", "FreeBSD, OpenBSD, and NetBSD rank matching BSD archives", function()
	for _, bsd_name in ipairs({ "freebsd", "openbsd", "netbsd" }) do
		local rank = BaseMod.imagemagick_asset_ranker({
			os = "BSD",
			bsd = bsd_name,
			arch = "x86_64",
			is_bsd = true,
		})
		assert_eq(rank(string.format("ImageMagick-%s-x86_64-static.tar.xz", bsd_name)), 1)
		assert_eq(rank("ImageMagick-bsd-amd64.tar.gz"), 2)
		assert_true(rank("ImageMagick-macos-x86_64-static.zip") == nil)
	end
end)

run_test("Ranker", "Windows and unsupported arches return nil + reason", function()
	local r_win, err_win = BaseMod.imagemagick_asset_ranker({ os = "Windows", arch = "x86_64", is_win = true })
	assert_true(r_win == nil and type(err_win) == "string")

	local r_mips, err_mips = BaseMod.imagemagick_asset_ranker({ os = "Linux", arch = "mips", is_linux = true })
	assert_true(r_mips == nil and type(err_mips) == "string")
end)

--------------------------------------------------------------------------------
-- SUITE 3: Live GitHub Release Discovery & URL Reachability Per Platform
--------------------------------------------------------------------------------
log("\n[Suite 3] Live GitHub API & Release URL Checks Across Platforms")

local platform_probes = {
	{ label = "linux-x86_64", plat = { os = "Linux", arch = "x86_64", is_linux = true } },
	{ label = "linux-arm64",  plat = { os = "Linux", arch = "arm64",  is_linux = true } },
	{ label = "macos-arm64",  plat = { os = "Mac",   arch = "arm64",  is_mac = true } },
	{ label = "macos-x86_64", plat = { os = "Mac",   arch = "x86_64", is_mac = true } },
	{ label = "freebsd-x86_64", plat = { os = "BSD", bsd = "freebsd", arch = "x86_64", is_bsd = true } },
	{ label = "openbsd-x86_64", plat = { os = "BSD", bsd = "openbsd", arch = "x86_64", is_bsd = true } },
	{ label = "netbsd-x86_64",  plat = { os = "BSD", bsd = "netbsd",  arch = "x86_64", is_bsd = true } },
}

local function probe_url(url)
	local tmp_probe = vim.fn.tempname()
	local done, dl_err = false, nil
	Helpers.download_from_url(url, {
		outpath = tmp_probe,
		headers = { Range = "bytes=0-1023" },
		timeout = 20000,
	}, function(err)
		dl_err = err
		done = true
	end)
	assert_true(wait_until(function() return done end, 22000), "Timed out probing URL: " .. url)
	local st = Helpers.stat(tmp_probe)
	Helpers.rm_rf(tmp_probe)
	assert_true(dl_err == nil, "URL check failed for " .. url .. ": " .. tostring(dl_err))
	assert_true(st ~= nil and st.size > 0, "URL returned 0 bytes: " .. url)
end

for _, probe in ipairs(platform_probes) do
	run_test("GitHubURLs", "GitHub lookup & URL probe for " .. probe.label, function()
		local rank_fn = BaseMod.imagemagick_asset_ranker(probe.plat)
		assert_true(type(rank_fn) == "function")

		local done, got_asset, got_err = false, nil, nil
		Helpers.github_find_asset({
			repos = { "ImageMagick/ImageMagick", "ImageMagick/Dependencies" },
			latest = true,
			rank = rank_fn,
		}, function(asset, err)
			got_asset, got_err, done = asset, err, true
		end)

		assert_true(wait_until(function() return done end, 20000), "Timed out querying GitHub API for " .. probe.label)
		if got_err and tostring(got_err):find("rate limit", 1, true) then
			record("SKIP", "GitHubURLs", "GitHub rate-limited on " .. probe.label, got_err)
			return
		end
		if not got_asset then
			log(string.format("         -> [%s] No matching asset in upstream releases (%s)", probe.label, tostring(got_err)))
			return
		end

		log(string.format("         -> [%s] Matched %s -> %s", probe.label, got_asset.name, got_asset.browser_download_url))
		probe_url(got_asset.browser_download_url)
	end)
end

run_test("GitHubURLs", "Fallback AppImage URL in source is reachable", function()
	local fallback_url = source_code:match('"(https://github%.com/ImageMagick/ImageMagick/releases/download/[^"]+)"')
	assert_true(fallback_url ~= nil, "Could not extract fallback URL from source")
	log("         -> Probing fallback URL: " .. fallback_url)
	probe_url(fallback_url)
end)

--------------------------------------------------------------------------------
-- SUITE 4: OS Bootstrap Behavior & Windows Guard Tests
--------------------------------------------------------------------------------
log("\n[Suite 4] OS Bootstrap Behavior & Windows Guard")

run_test("Platform", "Windows host exits setup early without modifying PATH", function()
	local orig_is_win = Helpers.is_windows_host
	local orig_path = vim.env.PATH
	Helpers.is_windows_host = function() return true end

	package.loaded[MOD_NAME] = nil
	local mod = require(MOD_NAME)
	mod.setup()

	Helpers.is_windows_host = orig_is_win
	package.loaded[MOD_NAME] = nil
	assert_eq(vim.env.PATH, orig_path, "PATH should not be modified on Windows")
end)

--------------------------------------------------------------------------------
-- SUITE 5: End-to-End Kitty Protocol, Rendering & Loopback HTTP Tests
--------------------------------------------------------------------------------
log("\n[Suite 5] End-to-End Kitty Protocol, Rendering & Loopback HTTP Tests")

local active_clients = {}
local server = uv.new_tcp()
assert(server:bind("127.0.0.1", 0))
local server_port = server:getsockname().port
local png_payload = make_png_bytes(400, 200)

server:listen(128, function(err)
	assert(not err)
	local client = uv.new_tcp()
	server:accept(client)
	active_clients[client] = true
	local req_buf = ""
	local responded = false

	client:read_start(function(rerr, chunk)
		if rerr or not chunk then
			active_clients[client] = nil
			if not client:is_closing() then client:close() end
			return
		end
		if responded then return end
		req_buf = req_buf .. chunk
		if not req_buf:find("\r\n\r\n", 1, true) then
			return
		end
		responded = true
		client:read_stop()

		local path = req_buf:match("^GET%s+([^%s]+)")
		local body, status_line, ctype = "Not Found", "HTTP/1.1 404 Not Found", "text/plain"
		if path and path:find("test-banner.png", 1, true) then
			body, status_line, ctype = png_payload, "HTTP/1.1 200 OK", "image/png"
		end

		local resp = table.concat({
			status_line,
			"Content-Type: " .. ctype,
			"Content-Length: " .. #body,
			"Connection: close",
			"",
			body,
		}, "\r\n")
		client:write(resp, function()
			client:shutdown(function()
				active_clients[client] = nil
				if not client:is_closing() then client:close() end
			end)
		end)
	end)
end)

local sandbox = vim.fn.tempname() .. "-kitty-test-dir"
Helpers.mkdir_p(sandbox)
local local_png = Helpers.join_path(sandbox, "sample-photo.png")
local local_jpg = Helpers.join_path(sandbox, "sample-photo.jpg")
write_file(local_png, make_png_bytes(800, 400))
write_file(local_jpg, make_jpeg_header_bytes(640, 480))

local transmitted_sequences = {}
local orig_chansend = vim.fn.chansend
local orig_kitty_id = vim.env.KITTY_WINDOW_ID
local orig_executable = vim.fn.executable

vim.env.KITTY_WINDOW_ID = "1"
vim.fn.executable = function(bin)
	if bin == "magick" then return 1 end
	return orig_executable(bin)
end
vim.fn.chansend = function(chan, data)
	if chan == 2 then
		table.insert(transmitted_sequences, data)
		return #data
	end
	return orig_chansend(chan, data)
end

vim.o.columns = 100
vim.o.lines = 40

package.loaded[MOD_NAME] = nil
local KittyMod = require(MOD_NAME)
KittyMod.setup()

run_test("KittyE2E", "Local PNG renders virt_lines, conceal extmark, highlight & APC codes", function()
	transmitted_sequences = {}
	local md_file = Helpers.join_path(sandbox, "doc1.md")
	write_file(md_file, table.concat({
		"# Heading",
		string.format('-- LOAD_IMAGE="%s" --', local_png),
		"Footer text",
	}, "\n"))

	vim.cmd("edit " .. vim.fn.fnameescape(md_file))
	vim.bo.filetype = "markdown"
	vim.api.nvim_exec_autocmds("BufReadPost", { buffer = 0 })

	assert_true(wait_until(function() return #transmitted_sequences >= 2 end, 3000),
		"Expected Kitty APC transmit + placement sequences (got " .. #transmitted_sequences .. ")")

	local tx = transmitted_sequences[1]
	assert_match(tx, "^\27_Ga=t,f=100,t=f,i=%d+,q=2,U=1,C=1,m=0;([^\27]+)\27\\$", "Malformed transmit APC sequence")
	local b64_payload = tx:match(";([^\27]+)\27\\$")
	assert_eq(vim.base64.decode(b64_payload), Helpers.resolve_path(local_png), "Decoded path mismatch")

	local pl = transmitted_sequences[2]
	assert_match(pl, "^\27_Ga=p,i=%d+,p=%d+,c=%d+,r=%d+,q=2,U=1,C=1\27\\$", "Malformed placement APC sequence")

	local hl = vim.api.nvim_get_hl(0, { name = "KittyImg1" })
	assert_eq(hl.fg, 0x000001, "Highlight group KittyImg1 should encode id=1 as #000001")

	local ns = vim.api.nvim_get_namespaces()["load_image_kitty"]
	assert_true(ns ~= nil, "Namespace load_image_kitty not registered")
	local marks = vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })
	assert_eq(#marks, 2, "Expected 2 extmarks (conceal + virt_lines)")

	local virt_mark = marks[1][4].virt_lines and marks[1] or marks[2]
	assert_eq(virt_mark[4].virt_lines_above, false, "Middle-of-file image should render below line")
	assert_true(#virt_mark[4].virt_lines > 0 and #virt_mark[4].virt_lines <= 20, "Row count out of bounds")
	assert_true(virt_mark[4].virt_lines[1][1][1]:find("\xF4\x8E\xBB\xAE", 1, true) == 1, "Cell must start with U+10EEEE")
end)

run_test("KittyE2E", "Final-line image sets virt_lines_above = true", function()
	local md_file = Helpers.join_path(sandbox, "doc_last_line.md")
	write_file(md_file, table.concat({
		"# Heading",
		string.format('-- LOAD_IMAGE="%s" --', local_png),
	}, "\n"))

	vim.cmd("edit " .. vim.fn.fnameescape(md_file))
	vim.bo.filetype = "markdown"
	vim.api.nvim_exec_autocmds("BufReadPost", { buffer = 0 })
	wait_until(function()
		local ns = vim.api.nvim_get_namespaces()["load_image_kitty"]
		return ns and #vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {}) >= 2
	end, 2000)

	local ns = vim.api.nvim_get_namespaces()["load_image_kitty"]
	local marks = vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })
	local virt_mark = marks[1][4].virt_lines and marks[1] or marks[2]
	assert_eq(virt_mark[4].virt_lines_above, true, "Final-line image should render virt_lines_above = true")
end)

run_test("KittyE2E", "Remote loopback HTTP image downloads asynchronously and re-renders", function()
	transmitted_sequences = {}
	local remote_url = string.format("http://127.0.0.1:%d/assets/test-banner.png?v=2&w=400", server_port)
	local md_file = Helpers.join_path(sandbox, "doc_remote.md")
	write_file(md_file, string.format('-- LOAD_IMAGE="%s" --\n', remote_url))

	vim.cmd("edit " .. vim.fn.fnameescape(md_file))
	vim.bo.filetype = "markdown"
	vim.api.nvim_exec_autocmds("BufReadPost", { buffer = 0 })

	assert_true(wait_until(function() return #transmitted_sequences >= 2 end, 5000),
		"Remote image did not download and transmit within 5s")

	local b64_payload = transmitted_sequences[1]:match(";([^\27]+)\27\\$")
	assert_match(vim.base64.decode(b64_payload), "%.png$", "Cached remote image should have .png extension")
end)

run_test("KittyE2E", "Non-PNG (JPEG) invokes ImageMagick conversion to cache directory", function()
	transmitted_sequences = {}
	local system_calls = {}
	local orig_system = vim.fn.system
	vim.fn.system = function(cmd)
		table.insert(system_calls, cmd)
		if type(cmd) == "table" and cmd[3] then
			write_file(cmd[3], make_png_bytes(640, 480))
		end
		return ""
	end

	local md_file = Helpers.join_path(sandbox, "doc_jpg.md")
	write_file(md_file, string.format('-- LOAD_IMAGE="%s" --\n', local_jpg))

	vim.cmd("edit " .. vim.fn.fnameescape(md_file))
	vim.bo.filetype = "markdown"
	vim.api.nvim_exec_autocmds("BufReadPost", { buffer = 0 })

	local ok = wait_until(function() return #transmitted_sequences >= 2 end, 3000)
	vim.fn.system = orig_system

	assert_true(ok, "Converted JPEG did not transmit")
	assert_eq(#system_calls, 1, "Expected 1 ImageMagick conversion call")
	assert_eq(system_calls[1][1], "magick", "Expected magick executable")
	assert_eq(system_calls[1][2], Helpers.resolve_path(local_jpg), "Expected source JPEG path")
	assert_match(system_calls[1][3], "converted_[0-9a-f]+%.png$", "Expected converted PNG in cache dir")
end)

--------------------------------------------------------------------------------
-- Cleanup & Final Summary
--------------------------------------------------------------------------------
vim.fn.chansend = orig_chansend
vim.env.KITTY_WINDOW_ID = orig_kitty_id
vim.fn.executable = orig_executable

for client in pairs(active_clients) do
	if client and not client:is_closing() then
		client:close()
	end
end
if server and not server:is_closing() then
	server:close()
end
Helpers.rm_rf(sandbox)

log("\n========================================")
log(string.format("SUMMARY: %d Passed | %d Failed | %d Skipped",
	results.passed, results.failed, results.skipped))
log("========================================")

if results.failed > 0 then
	os.exit(1)
end
