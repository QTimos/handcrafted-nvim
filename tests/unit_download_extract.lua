local H = require("harness")
local Helpers = require("helpers")
local uv = vim.uv

-- ===========================================================================
-- download_from_url: every available tier against a loopback HTTP server
-- ===========================================================================
local DL_TIERS = { "curl", "wget", "powershell", "python", "vim.net.request" }
-- ("fetch" is excluded: it cannot send headers and download_from_url always sends a User-Agent.)

-- Tiers that cannot honour caller-supplied headers (they must step aside rather than silently drop them).
local NO_CUSTOM_HEADERS = { ["vim.net.request"] = true }
local function tier_available(name)
	if name == "curl" or name == "wget" then return H.have(name) end
	if name == "powershell" then return H.is_windows() and (H.have("powershell.exe") or H.have("pwsh")) end
	if name == "python" then return Helpers.find_python() ~= nil end
	if name == "vim.net.request" then return vim.net ~= nil and vim.net.request ~= nil end
	return false
end

--- Run `fn(tier)` for each downloader that exists on this machine; aggregate failures per tier.
local function each_tier(label, fn)
	local failures, ran = {}, 0
	for _, tier in ipairs(DL_TIERS) do
		if tier_available(tier) then
			ran = ran + 1
			local ok, err = pcall(fn, tier)
			if ok then
				H.info("%s [%s]: ok", label, tier)
			else
				failures[#failures + 1] = string.format("[%s] %s", tier, tostring(err))
			end
		else
			H.info("%s [%s]: not available on this machine", label, tier)
		end
	end
	if #failures > 0 then error(table.concat(failures, "\n"), 0) end
	if ran == 0 then H.skip("no downloader available") end
end

local function dl(url, opts)
	opts = opts or {}
	if opts.allow_loopback_http == nil then opts.allow_loopback_http = true end
	return H.await(function(cb) Helpers.download_from_url(url, opts, cb) end, opts.await_ms or 45000)
end
local function leftovers(dir)
	local names = {}
	for name in vim.fs.dir(dir) do names[#names + 1] = name end
	table.sort(names)
	return names
end

H.test("download: binary payload round-trips byte-for-byte to outpath (every tier)", function()
	local blob = H.binary_blob(300 * 1024)
	local srv = H.serve(function(req) if req.path == "/blob.bin" then return { body = blob } end end)
	each_tier("binary download", function(tier)
		local d = H.tmpdir("dl")
		local out = d .. "/blob.bin"
		local err, path = dl(srv.base .. "/blob.bin", { outpath = out, tiers = { tier }, min_size = 1000 })
		H.eq(err, nil, "download error")
		H.eq(path, out)
		H.ok(H.read(out) == blob, "payload differs from what the server sent")
		H.eq(leftovers(d), { "blob.bin" }, "no .part file may be left behind")
	end)
	srv.close()
end)

H.test("download: string mode returns the body and leaves no temp file (every tier)", function()
	local srv = H.serve(function() return { body = '{"hello":"world"}' } end)
	each_tier("string download", function(tier)
		local err, body = dl(srv.base .. "/x", { tiers = { tier } })
		H.eq(err, nil)
		H.eq(body, '{"hello":"world"}')
	end)
	srv.close()
end)

H.test("download: HTTP errors are errors, and leave nothing behind (every tier)", function()
	for _, status in ipairs({ 404, 403, 500 }) do
		local srv = H.serve(function() return { status = status, reason = "Nope", body = "{}" } end)
		each_tier("HTTP " .. status, function(tier)
			local d = H.tmpdir("dl404")
			local err = dl(srv.base .. "/x", { outpath = d .. "/f", tiers = { tier } })
			H.ok(err ~= nil, "expected an error for HTTP " .. status)
			H.eq(leftovers(d), {}, "no partial/zero-byte file may remain")
		end)
		srv.close()
	end
end)

H.test("download: an HTML error page served with 200 is rejected (captive portals, proxies)", function()
	local srv = H.serve(function() return { body = "<!DOCTYPE html><html><body>Please log in</body></html>" } end)
	each_tier("html page", function(tier)
		local d = H.tmpdir("dlhtml")
		local err = dl(srv.base .. "/x", { outpath = d .. "/f", tiers = { tier } })
		H.ok(err ~= nil)
		H.has(err, "HTML error page")
		H.eq(leftovers(d), {})
	end)
	srv.close()
end)

H.test("download: min_size rejects truncated/stub payloads", function()
	local srv = H.serve(function() return { body = string.rep("x", 500) } end)
	each_tier("min_size", function(tier)
		local d = H.tmpdir("dlmin")
		local err = dl(srv.base .. "/x", { outpath = d .. "/f", tiers = { tier }, min_size = 1000 })
		H.ok(err ~= nil)
		H.has(err, "only 500 bytes")
		H.eq(leftovers(d), {})
		err = dl(srv.base .. "/x", { outpath = d .. "/f", tiers = { tier }, min_size = 400 })
		H.eq(err, nil, "above the minimum is fine")
	end)
	srv.close()
end)

H.test("download: sha256 verification accepts the right digest and rejects the wrong one", function()
	if vim.fn.exists("*sha256") == 0 then H.skip("vim.fn.sha256 unavailable") end
	local body = H.binary_blob(5000)
	local srv = H.serve(function() return { body = body } end)
	local good = vim.fn.sha256(body)
	each_tier("sha256", function(tier)
		local d = H.tmpdir("dlsha")
		local err = dl(srv.base .. "/x", { outpath = d .. "/f", tiers = { tier }, verify = { sha256 = good } })
		H.eq(err, nil)
		err = dl(srv.base .. "/x", { outpath = d .. "/g", tiers = { tier }, verify = { sha256 = string.rep("0", 64) } })
		H.ok(err ~= nil)
		H.has(err, "checksum mismatch")
		H.nok(H.exists(d .. "/g"), "a file failing verification must not be installed")
	end)
	srv.close()
end)

H.test("download: custom headers and the default User-Agent are really sent (every tier)", function()
	local srv = H.serve(function() return { body = "ok" } end)
	each_tier("headers", function(tier)
		if NO_CUSTOM_HEADERS[tier] then
			-- must refuse (so the next tier gets a chance) instead of sending the request without the headers
			srv.hits = {}
			local err = dl(srv.base .. "/x", { tiers = { tier }, headers = { ["X-Probe"] = "42" } })
			H.ok(err ~= nil and err:find("cannot send custom headers", 1, true), "should step aside, got: " .. tostring(err))
			H.eq(#srv.hits, 0, "request must not be sent without its headers")
			return
		end
		srv.hits = {}
		local err = dl(srv.base .. "/x", { tiers = { tier }, headers = { Accept = "application/vnd.github+json", ["X-Probe"] = "42" } })
		H.eq(err, nil)
		local req = srv.hits[#srv.hits]
		H.ok(req, "server saw no request")
		H.eq(req.headers["x-probe"], "42", "custom header")
		H.has(req.headers["accept"] or "", "application/vnd.github+json")
		H.has(req.headers["user-agent"] or "", "nvim-download.lua", "default UA")
		srv.hits = {}
		err = dl(srv.base .. "/x", { tiers = { tier }, headers = { ["User-Agent"] = "Custom/1.0" } })
		H.eq(err, nil)
		H.eq(srv.hits[#srv.hits].headers["user-agent"], "Custom/1.0", "caller UA must win over the default")
	end)
	srv.close()
end)

H.test("download: a stalled server hits the timeout instead of hanging (every tier)", function()
	local srv = H.serve(function() return { hang = true } end)
	each_tier("timeout", function(tier)
		local t0 = uv.hrtime()
		local err = dl(srv.base .. "/x", { tiers = { tier }, timeout = 2000, await_ms = 20000 })
		local secs = (uv.hrtime() - t0) / 1e9
		H.ok(err ~= nil, "expected a timeout error")
		H.ok(secs < 15, string.format("took %.1fs to give up", secs))
	end)
	srv.close()
end)

H.test("download: redirects to plain http are refused (curl, python)", function()
	local srv
	srv = H.serve(function(req)
		if req.path == "/redir" then return { status = 302, reason = "Found", headers = { Location = srv.base .. "/target" }, body = "" } end
		return { body = string.rep("payload", 100) }
	end)
	local ran = 0
	for _, tier in ipairs({ "curl", "python" }) do
		if tier_available(tier) then
			ran = ran + 1
			local err = dl(srv.base .. "/redir", { tiers = { tier } })
			H.ok(err ~= nil, tier .. " followed a redirect to http://")
		end
	end
	srv.close()
	if ran == 0 then H.skip("neither curl nor python available") end
end)

H.test("download: tier fall-through — a broken first downloader does not fail the download", function()
	H.need("python3")
	local fakes = H.tmpdir("fakebin")
	H.fake_exe(fakes .. "/curl", "echo 'curl: (7) Failed to connect' >&2; exit 7")
	H.fake_exe(fakes .. "/wget", "exit 4")
	vim.env.PATH = fakes .. ":" .. vim.env.PATH
	local srv = H.serve(function() return { body = "survived" } end)
	local err, body = dl(srv.base .. "/x", { tiers = { "curl", "wget", "python" } })
	srv.close()
	H.eq(err, nil)
	H.eq(body, "survived")
end)

H.test("download: when every tier fails the error names each tier and its reason", function()
	local err = dl("https://127.0.0.1:1/never", { tiers = { "nonexistent" } })
	H.has(err, "all downloaders failed")
	local fakes = H.tmpdir("fakebin2")
	H.fake_exe(fakes .. "/curl", "echo 'curl: (7) Failed to connect to host' >&2; exit 7")
	vim.env.PATH = fakes
	err = dl("https://127.0.0.1:1/never", { tiers = { "curl" } })
	H.has(err, "curl:")
	H.has(err, "exit 7")
end)

H.test("download: URL validation — only https (or opt-in loopback http), no file:// or ftp://", function()
	for _, url in ipairs({ "http://example.com/x", "ftp://example.com/x", "file:///etc/passwd", "example.com/x", "" }) do
		local err = dl(url, { allow_loopback_http = false })
		H.ok(err ~= nil and err:find("only https", 1, true), "should reject " .. url .. ", got " .. tostring(err))
	end
	local err = dl("http://example.com/x", { allow_loopback_http = true })
	H.has(err, "only https", "loopback opt-in must not open up arbitrary hosts")
	err = dl("http://127.0.0.1.evil.com/x", { allow_loopback_http = true })
	H.has(err, "only https", "lookalike host")
	err = dl("http://localhost.evil.com/x", { allow_loopback_http = true })
	H.has(err, "only https", "lookalike host")
end)

H.test("download: header values with CR/LF are rejected (header injection)", function()
	local err = dl("https://127.0.0.1:1/x", { headers = { ["X-A"] = "ok\r\nInjected: yes" } })
	H.has(err, "invalid header")
	err = dl("https://127.0.0.1:1/x", { headers = { ["Bad:Key"] = "v" } })
	H.has(err, "invalid header")
end)

H.test("download: callback is mandatory", function()
	local ok, err = pcall(Helpers.download_from_url, "https://x", {}, nil)
	H.nok(ok)
	H.has(tostring(err), "cb must be a function")
end)

-- ===========================================================================
-- extract_archive
-- ===========================================================================
local function extract(archive, dest, opts)
	opts = opts or {}
	opts.timeout = opts.timeout or 60000
	return H.await(function(cb) Helpers.extract_archive(archive, dest, opts, cb) end, 90000)
end

--- Source tree used for every archive kind.
local function make_source(with_symlink)
	local src = H.tmpdir("src")
	H.write(src .. "/bin/tool", "#!/bin/sh\necho tool\n", 493)
	H.write(src .. "/lib/data.txt", "data\n")
	H.write(src .. "/lib/deep/er/file.bin", H.binary_blob(2048))
	H.write(src .. "/README", "readme\n", 420)
	if with_symlink and not H.is_windows() then uv.fs_symlink("../lib/data.txt", src .. "/bin/link") end
	return src
end
local function assert_tree(dest, opts)
	opts = opts or {}
	H.eq(H.read(dest .. "/lib/data.txt"), "data\n", "lib/data.txt")
	H.ok(H.read(dest .. "/lib/deep/er/file.bin") == H.binary_blob(2048), "binary file corrupted")
	H.eq(H.read(dest .. "/README"), "readme\n")
	H.eq(H.read(dest .. "/bin/tool"), "#!/bin/sh\necho tool\n")
	if not H.is_windows() and not opts.no_modes then
		H.ok(H.mode(dest .. "/bin/tool") % 64 >= 1 and math.floor(H.mode(dest .. "/bin/tool") / 64) % 2 == 1,
			string.format("bin/tool lost its exec bit (mode %o)", H.mode(dest .. "/bin/tool") or 0))
	end
	if opts.symlink and not H.is_windows() then
		local lst = uv.fs_lstat(dest .. "/bin/link")
		H.ok(lst and lst.type == "link", "symlink not preserved")
	end
end

-- Which tier names each format offers, and which of them *must* work when their tool exists.
local FORMATS = {
	{ kind = "tar.gz", tiers = { "tar", "gzip+tar", "python" }, must = { tar = "tar", ["gzip+tar"] = "gzip", python = "python" } },
	{ kind = "tar.xz", tiers = { "tar", "xz+tar", "python" }, must = { tar = "tar", ["xz+tar"] = "xz", python = "python" } },
	{ kind = "tar.bz2", tiers = { "tar", "bzip2+tar", "python" }, must = { tar = "tar", ["bzip2+tar"] = "bzip2", python = "python" } },
	{ kind = "tar", tiers = { "tar", "python" }, must = { tar = "tar", python = "python" } },
	{ kind = "zip", tiers = { "unzip", "tar", "powershell", "python" }, must = { unzip = "unzip", python = "python" } },
}

for _, fmt in ipairs(FORMATS) do
	H.test("extract " .. fmt.kind .. ": default tier chain extracts a correct tree", function()
		local src = make_source(fmt.kind ~= "zip")
		local arch = H.make_archive(fmt.kind, src, H.tmpdir("arch") .. "/a." .. fmt.kind)
		local dest = H.tmpdir("dest")
		local err = extract(arch, dest)
		H.eq(err, nil, "extraction error")
		assert_tree(dest, { symlink = fmt.kind ~= "zip" })
		for name in vim.fs.dir(dest) do
			H.nok(name:find("__extract_tmp", 1, true), "temp file left behind: " .. name)
		end
	end)

	H.test("extract " .. fmt.kind .. ": each individual tier (reports which work on this machine)", function()
		local src = make_source(false)
		local arch = H.make_archive(fmt.kind, src, H.tmpdir("arch") .. "/a." .. fmt.kind)
		local problems = {}
		for _, tier in ipairs(fmt.tiers) do
			local dest = H.tmpdir("dest_" .. tier)
			local err = extract(arch, dest, { tiers = { tier } })
			local tool_missing = err and err:find("skipped (not found)", 1, true)
			if not err then
				local ok, aerr = pcall(assert_tree, dest)
				if ok then H.info("%s via %s: ok", fmt.kind, tier) else problems[#problems + 1] = tier .. ": " .. aerr end
			elseif tool_missing then
				H.info("%s via %s: tool not installed", fmt.kind, tier)
			elseif fmt.must[tier] and (fmt.must[tier] == "python" and Helpers.find_python() or H.have(fmt.must[tier])) then
				problems[#problems + 1] = tier .. " failed although its tool exists: " .. err
			else
				H.info("%s via %s: not applicable here (%s)", fmt.kind, tier, (err or ""):gsub("\n.*", ""))
			end
		end
		if #problems > 0 then error(table.concat(problems, "\n"), 0) end
	end)
end

for _, kind in ipairs({ "gz", "xz", "bz2" }) do
	H.test("extract single compressed file ." .. kind .. " (rust-analyzer style): every tier", function()
		local d = H.tmpdir("single")
		local payload = H.binary_blob(50000)
		H.write(d .. "/rust-analyzer-x86_64-unknown-linux-gnu", payload)
		local arch = H.make_compressed(kind, d .. "/rust-analyzer-x86_64-unknown-linux-gnu", d .. "/rust-analyzer-x86_64-unknown-linux-gnu." .. kind)
		local tool = ({ gz = "gzip", xz = "xz", bz2 = "bzip2" })[kind]
		local tried = 0
		for _, tier in ipairs({ tool, "python" }) do
			local dest = H.tmpdir("dest_" .. tier)
			local err = extract(arch, dest, { tiers = { tier } })
			if err and err:find("skipped (not found)", 1, true) then
				H.info(".%s via %s: tool not installed", kind, tier)
			else
				tried = tried + 1
				H.eq(err, nil, tier)
				H.ok(H.read(dest .. "/rust-analyzer-x86_64-unknown-linux-gnu") == payload, tier .. ": decompressed content differs")
				for name in vim.fs.dir(dest) do
					H.nok(name:find("%." .. kind .. "$"), "compressed copy left behind: " .. name)
				end
			end
		end
		if tried == 0 then H.skip("no decompressor available") end
	end)
end

H.test("extract: failure modes give clear errors", function()
	local d = H.tmpdir("bad")
	H.eq(extract(d .. "/missing.tar.gz", d .. "/o"), "archive not found: " .. d .. "/missing.tar.gz")
	H.write(d .. "/weird.rar", "x")
	H.has(extract(d .. "/weird.rar", d .. "/o"), "cannot determine archive format")
	H.write(d .. "/corrupt.tar.gz", "this is definitely not gzip data")
	local err = extract(d .. "/corrupt.tar.gz", d .. "/o2")
	H.has(err, "all extractors failed")
	H.write(d .. "/corrupt.zip", "PK\3\4 truncated")
	H.has(extract(d .. "/corrupt.zip", d .. "/o3"), "all extractors failed")
	local ok, e = pcall(Helpers.extract_archive, d .. "/x.zip", d, {}, nil)
	H.nok(ok)
	H.has(tostring(e), "cb must be a function")
end)

H.test("extract: format can be forced when the file name lies", function()
	local src = make_source(false)
	local arch = H.make_archive("tar.gz", src, H.tmpdir("arch") .. "/download.bin")
	local dest = H.tmpdir("dest")
	H.eq(extract(arch, dest, { format = "tar.gz" }), nil)
	assert_tree(dest)
end)

H.test("extract: path traversal ('zip-slip' / tar-slip) never writes outside the destination", function()
	local py = Helpers.find_python()
	if not py then H.skip("python needed to craft malicious archives") end
	local base = H.tmpdir("slip")
	local script = [[
import sys, zipfile, tarfile, io
out = sys.argv[1]
with zipfile.ZipFile(out + "/evil.zip", "w") as z:
    z.writestr("../evil_zip.txt", "pwned")
    z.writestr("ok.txt", "fine")
with tarfile.open(out + "/evil.tar.gz", "w:gz") as t:
    data = b"pwned"
    info = tarfile.TarInfo("../evil_tar.txt"); info.size = len(data)
    t.addfile(info, io.BytesIO(data))
    info2 = tarfile.TarInfo("ok.txt"); info2.size = 4
    t.addfile(info2, io.BytesIO(b"fine"))
]]
	local r = H.run({ py, "-c", script, base })
	H.eq(r.code, 0, r.stderr)
	for _, name in ipairs({ "evil.zip", "evil.tar.gz" }) do
		local dest = base .. "/dest_" .. name:gsub("%.", "_")
		extract(base .. "/" .. name, dest) -- may succeed (tool strips ..) or fail; either is safe
		H.nok(H.exists(base .. "/evil_zip.txt"), name .. ": escaped the destination (zip)")
		H.nok(H.exists(base .. "/evil_tar.txt"), name .. ": escaped the destination (tar)")
		H.nok(H.exists(dest .. "/../evil_zip.txt"))
	end
	-- the python tier specifically must refuse
	local err = extract(base .. "/evil.zip", base .. "/dest_py", { tiers = { "python" } })
	H.ok(err ~= nil and err:find("outside destination", 1, true), "python tier must refuse traversal, got: " .. tostring(err))
	err = extract(base .. "/evil.tar.gz", base .. "/dest_py2", { tiers = { "python" } })
	H.ok(err ~= nil, "python tier must refuse tar traversal")
end)

H.unix("extract zip via python tier preserves unix exec bits (clangd / lua-language-server binaries)", function()
	local py = Helpers.find_python()
	if not py then H.skip("python not available") end
	local src = make_source(false)
	local arch = H.make_archive("zip", src, H.tmpdir("arch") .. "/a.zip")
	local dest = H.tmpdir("dest")
	H.eq(extract(arch, dest, { tiers = { "python" } }), nil)
	H.eq(math.floor(H.mode(dest .. "/bin/tool") / 64) % 2, 1, "owner exec bit lost")
end)
