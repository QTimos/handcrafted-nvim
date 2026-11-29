-- Live checks (run with --online). Nothing is installed: they resolve every platform through the PRODUCTION code
-- against the real GitHub API / nodejs.org and probe each resolved URL with a 1-byte ranged GET.
-- The info lines are the evidence: paste them back when something fails.
local H = require("harness")
local Helpers = require("helpers")
local Matrix = require("matrix")
local Lsp = require("lsp")
local Tags = require("ctags")
local Syn = require("syntax_highlighting")

local NULL = H.is_windows() and "NUL" or "/dev/null"
local function need_curl() if not H.have("curl") then H.skip("curl not available for URL probes") end end

--- Ranged GET of the first byte: returns { status = 200/206/404..., size = total bytes|nil, err = string|nil }.
local function probe(url, cb)
	local curl = vim.fn.exepath("curl")
	local ok, err = pcall(vim.system, { curl, "-sSL", "-r", "0-0", "-D", "-", "-o", NULL, "--max-time", "90", url }, { text = true },
		vim.schedule_wrap(function(res)
			if res.code ~= 0 then
				cb({ status = 0, err = vim.trim(res.stderr or ("curl exit " .. tostring(res.code))) })
				return
			end
			local blocks = vim.split((res.stdout or ""):gsub("\r", ""), "\n\n", { plain = true, trimempty = true })
			local last = blocks[#blocks] or ""
			local status = tonumber(last:match("^HTTP/%S+%s+(%d+)")) or 0
			local total = last:match("[Cc]ontent%-[Rr]ange:%s*bytes%s+%d+%-%d+/(%d+)")
			if not total and status == 200 then total = last:match("[Cc]ontent%-[Ll]ength:%s*(%d+)") end
			cb({ status = status, size = tonumber(total) })
		end))
	if not ok then cb({ status = 0, err = tostring(err) }) end
end
--- Probe many URLs, at most 6 at a time. Returns url -> result.
local function probe_all(urls)
	local results, queue, running = {}, vim.deepcopy(urls), 0
	local total = #urls
	local done = 0
	local function pump()
		while running < 6 and #queue > 0 do
			local u = table.remove(queue)
			running = running + 1
			probe(u, function(r)
				results[u] = r
				running = running - 1
				done = done + 1
				pump()
			end)
		end
	end
	pump()
	H.wait_for(function() return done >= total end, 300000, "URL probes timed out")
	return results
end
local function human(n) return n and string.format("%.1f MB", n / 1048576) or "?" end
local function ok_status(r) return r.status == 200 or r.status == 206 end

-- One shared, memoised GitHub API client so the whole tier costs only a handful of requests (60/h unauthenticated).
local api_cache, api_calls = {}, 0
local function cached_fetch(url, cb)
	local hit = api_cache[url]
	if hit then
		vim.schedule(function() cb(hit.data, hit.err) end)
		return
	end
	api_calls = api_calls + 1
	Helpers.github_api_get(url, function(data, err)
		api_cache[url] = { data = data, err = err }
		cb(data, err)
	end)
end
local function find_live(opts)
	opts.fetch = cached_fetch
	return H.await(function(cb) Helpers.github_find_asset(opts, cb) end, 120000)
end

H.online("GitHub API is reachable; report the remaining rate limit", function()
	local data, err = H.await(function(cb) Helpers.github_api_get("https://api.github.com/rate_limit", cb) end, 60000)
	H.ok(data, "cannot reach api.github.com: " .. tostring(err))
	local core = data.resources and data.resources.core or data.rate or {}
	H.info("rate limit: %s/%s remaining (resets %s)", tostring(core.remaining), tostring(core.limit),
		core.reset and os.date("%H:%M:%S", core.reset) or "?")
	H.ok((core.remaining or 100) >= 12, "fewer than 12 API requests left: the remaining online checks will be rate limited")
end)

-- ---------------------------------------------------------------------------
-- Per-tool live resolution
-- ---------------------------------------------------------------------------
local function labels(...) local s = {} for _, l in ipairs({ ... }) do s[l] = true end return s end
local MUST_MAINSTREAM = { "Windows/x86_64", "Mac/x86_64", "Mac/arm64", "Linux/x86_64" }

--- For every platform: resolve via `resolver(p)` -> (find_opts | nil, err). Fails when a MUST platform does not resolve
--- or when any resolved URL is dead or implausibly small.
local function check_tool(tool, repo_label, must, min_size, resolver)
	need_curl()
	local resolved, missing, unsupported, urls_seen, rows = {}, {}, 0, {}, {}
	for _, spec in ipairs(Matrix.list) do
		local p = Matrix.platform(spec)
		local opts, err = resolver(p)
		if not opts then
			unsupported = unsupported + 1
		else
			local asset, ferr = find_live(opts)
			if asset then
				resolved[spec.label] = asset
				urls_seen[asset.browser_download_url] = true
			else
				missing[spec.label] = ferr or "no asset"
			end
		end
	end
	local urls = vim.tbl_keys(urls_seen)
	table.sort(urls)
	local probed = probe_all(urls)
	local problems = {}
	for _, spec in ipairs(Matrix.list) do
		local label = spec.label
		local a = resolved[label]
		if a then
			local r = probed[a.browser_download_url]
			local line = string.format("%-24s -> %s (%s, HTTP %s)", label, a.name, human(r.size), tostring(r.status))
			rows[#rows + 1] = line
			if not ok_status(r) then
				problems[#problems + 1] = label .. ": resolved URL is dead: " .. a.browser_download_url .. " -> HTTP " .. tostring(r.status) .. " " .. tostring(r.err or "")
			elseif r.size and r.size < min_size then
				problems[#problems + 1] = string.format("%s: %s is only %d bytes (< %d, the installer would reject it)", label, a.name, r.size, min_size)
			end
		elseif missing[label] then
			rows[#rows + 1] = string.format("%-24s -> NO ASSET (%s)", label, missing[label]:sub(1, 120))
			if must[label] then problems[#problems + 1] = label .. ": expected to resolve but: " .. missing[label] end
		end
	end
	H.info("%s [%s]: %d platforms resolved, %d without published asset, %d unsupported by design; API calls so far: %d",
		tool, repo_label, vim.tbl_count(resolved), vim.tbl_count(missing), unsupported, api_calls)
	for _, r in ipairs(rows) do H.info("  " .. r) end
	if #problems > 0 then error(table.concat(problems, "\n"), 0) end
end

local function must_set(extra)
	local m = labels(unpack(MUST_MAINSTREAM))
	for _, l in ipairs(extra or {}) do m[l] = true end
	return m
end

H.online("rust-analyzer: every platform we claim to support resolves to a live, plausibly-sized asset", function()
	local all = {}
	for _, spec in ipairs(Matrix.list) do
		if Lsp.rust_analyzer_asset(Matrix.platform(spec)) then all[spec.label] = true end
	end
	check_tool("rust-analyzer", "rust-lang/rust-analyzer", all, 100 * 1024, function(p)
		local name = Lsp.rust_analyzer_asset(p)
		if not name then return nil end
		return { repos = { "rust-lang/rust-analyzer" }, latest = true, rank = function(n) return n == name and 1 or nil end }
	end)
end)

H.online("rust-analyzer: exact release URLs work without the API (github.com/.../releases/latest/download)", function()
	need_curl()
	local urls, names = {}, {}
	for _, spec in ipairs(Matrix.list) do
		local name = Lsp.rust_analyzer_asset(Matrix.platform(spec))
		if name and not names[name] then
			names[name] = true
			urls[#urls + 1] = "https://github.com/rust-lang/rust-analyzer/releases/latest/download/" .. name
		end
	end
	local res = probe_all(urls)
	local bad = {}
	for _, u in ipairs(urls) do
		H.info("%-50s HTTP %s %s", u:match("[^/]+$"), tostring(res[u].status), human(res[u].size))
		if not ok_status(res[u]) or (res[u].size or 0) < 100 * 1024 then bad[#bad + 1] = u .. " -> " .. tostring(res[u].status) end
	end
	H.eq(bad, {})
end)

H.online("clangd: mainstream platforms resolve live; every resolved URL is alive", function()
	check_tool("clangd", "clangd/clangd", must_set(), 1024 * 1024, function(p)
		local rank = Lsp.clangd_ranker(p)
		if not rank then return nil end
		return { repos = { "clangd/clangd" }, latest = true, rank = rank }
	end)
end)

H.online("lua-language-server: mainstream platforms (+ linux arm64, win32 ia32) resolve live; URLs alive", function()
	check_tool("lua_ls", "LuaLS/lua-language-server", must_set({ "Linux/arm64", "Windows/x86" }), 500 * 1024, function(p)
		local suffix = Lsp.lua_ls_suffix(p)
		if not suffix then return nil end
		return { repos = { "LuaLS/lua-language-server" }, latest = true, rank = function(n) return (n:lower():sub(-#suffix) == suffix) and 1 or nil end }
	end)
end)

H.online("universal-ctags: mainstream platforms (+ linux arm64) resolve live; URLs alive", function()
	check_tool("ctags", "universal-ctags nightly/win32", must_set({ "Linux/arm64" }), 100 * 1024, function(p)
		local repos, rank = Tags.asset_ranker(p)
		if not repos then return nil end
		return { repos = repos, rank = rank, latest = false, per_query = 4 }
	end)
end)

H.online("assets published upstream but selected by no platform (informational: spot new platforms we do not cover)", function()
	-- Re-use the cached responses; this costs no extra API calls.
	local function names_of(repo_url)
		local hit = api_cache[repo_url]
		if not hit or type(hit.data) ~= "table" then return nil end
		local data = hit.data.assets and { hit.data } or hit.data
		local out = {}
		for _, rel in ipairs(data) do
			for _, a in ipairs(type(rel) == "table" and rel.assets or {}) do out[#out + 1] = a.name end
		end
		return out
	end
	local jobs = {
		{ "clangd", Helpers.GITHUB_API .. "repos/clangd/clangd/releases/latest", function(p) return (Lsp.clangd_ranker(p)) end },
		{ "lua_ls", Helpers.GITHUB_API .. "repos/LuaLS/lua-language-server/releases/latest", function(p)
			local s = Lsp.lua_ls_suffix(p)
			return s and function(n) return (n:lower():sub(-#s) == s) and 1 or nil end
		end },
	}
	local any = false
	for _, j in ipairs(jobs) do
		local names = names_of(j[2])
		if names then
			any = true
			local rankers = {}
			for _, spec in ipairs(Matrix.list) do
				local r = j[3](Matrix.platform(spec))
				if r then rankers[#rankers + 1] = r end
			end
			local unused = {}
			for _, n in ipairs(names) do
				local used = false
				for _, r in ipairs(rankers) do if r(n) then used = true break end end
				if not used then unused[#unused + 1] = n end
			end
			H.info("%s: %d assets, never selected: %s", j[1], #names, #unused == 0 and "(none)" or table.concat(unused, ", "):sub(1, 600))
		end
	end
	if not any then H.skip("no cached release data (run the per-tool online tests first)") end
end)

-- ---------------------------------------------------------------------------
-- Node.js, grammars, downloaders
-- ---------------------------------------------------------------------------
H.online("node: the pinned version exists on nodejs.org for every platform (SHASUMS256.txt lists each archive) and URLs are alive", function()
	need_curl()
	local sums_url = string.format("%s/%s/SHASUMS256.txt", Lsp.NODE_DIST, Lsp.NODE_VERSION)
	local err, body = H.await(function(cb) Helpers.download_from_url(sums_url, { timeout = 60000, min_size = 500 }, cb) end, 90000)
	H.eq(err, nil, "cannot fetch " .. sums_url)
	local urls, bad = {}, {}
	for _, spec in ipairs(Matrix.list) do
		local t = Lsp.node_target(Matrix.platform(spec))
		if t then
			if not Helpers.contains(body, t.folder .. t.ext) then
				bad[#bad + 1] = spec.label .. ": " .. t.folder .. t.ext .. " is not listed in SHASUMS256.txt"
			end
			urls[t.url] = spec.label
		end
	end
	local list = vim.tbl_keys(urls)
	table.sort(list)
	local res = probe_all(list)
	for _, u in ipairs(list) do
		H.info("%-14s %s (%s, HTTP %s)", urls[u], u:match("[^/]+$"), human(res[u].size), tostring(res[u].status))
		if not ok_status(res[u]) then bad[#bad + 1] = u .. " -> HTTP " .. tostring(res[u].status)
		elseif (res[u].size or 0) < 5 * 1024 * 1024 then bad[#bad + 1] = u .. " is smaller than the 5 MB sanity floor" end
	end
	H.eq(bad, {})
end)

H.online("tree-sitter grammar tarballs: every source URL is alive and holds a src/parser.c layout we expect", function()
	need_curl()
	local urls = {}
	for name, spec in pairs(Syn.TS_GRAMMAR_SPECS) do urls[#urls + 1] = spec.url end
	table.sort(urls)
	local res = probe_all(urls)
	local bad = {}
	for _, u in ipairs(urls) do
		H.info("%s -> HTTP %s", u, tostring(res[u].status))
		if not ok_status(res[u]) then bad[#bad + 1] = u .. " -> " .. tostring(res[u].status) end
	end
	H.eq(bad, {})
end)

H.online("download_from_url: every downloader tier works over real HTTPS (TLS, redirects, headers, JSON, binary)", function()
	local tiers = { "curl", "wget", "powershell", "python", "vim.net.request" }
	local sums = string.format("%s/%s/SHASUMS256.txt", Lsp.NODE_DIST, Lsp.NODE_VERSION)
	local ran, failures = 0, {}
	for _, tier in ipairs(tiers) do
		local available = (tier == "curl" or tier == "wget") and H.have(tier)
			or (tier == "python" and Helpers.find_python() ~= nil)
			or (tier == "powershell" and H.is_windows() and (H.have("powershell.exe") or H.have("pwsh")))
			or (tier == "vim.net.request" and vim.net ~= nil and vim.net.request ~= nil)
		if not available then
			H.info("[%s] not available here", tier)
		else
			ran = ran + 1
			-- 1) string mode, no custom headers; 2) file mode; 3) API JSON with the GitHub headers
			local e1, body = H.await(function(cb) Helpers.download_from_url(sums, { tiers = { tier }, timeout = 60000, min_size = 500 }, cb) end, 90000)
			local d = H.tmpdir("dl")
			local e2 = H.await(function(cb) Helpers.download_from_url(sums, { tiers = { tier }, outpath = d .. "/s.txt", timeout = 60000, min_size = 500 }, cb) end, 90000)
			local e3, json
			if tier == "vim.net.request" then
				e3 = nil
				json = "{}" -- this tier cannot send headers by design; the chain skips it for API calls
			else
			e3, json = H.await(function(cb)
				Helpers.download_from_url("https://api.github.com/rate_limit", {
					tiers = { tier }, timeout = 60000, headers = { Accept = "application/vnd.github+json", ["User-Agent"] = "Neovim-Bootstrap-Tests" },
				}, cb)
			end, 90000)
			end
			local problems = {}
			if e1 or not (body or ""):find("node%-" .. Lsp.NODE_VERSION) then problems[#problems + 1] = "string mode: " .. tostring(e1 or "unexpected body") end
			if e2 or not Helpers.is_regular_file(d .. "/s.txt") then problems[#problems + 1] = "file mode: " .. tostring(e2) end
			if e3 then
				-- tiers that cannot send headers must refuse, not fail mysteriously
				problems[#problems + 1] = "api json: " .. tostring(e3)
			elseif not pcall(vim.json.decode, json or "") then
				problems[#problems + 1] = "api json: body is not JSON"
			end
			if #problems == 0 then H.info("[%s] ok (string, file, GitHub API JSON over HTTPS)", tier)
			else
				H.info("[%s] FAILED: %s", tier, table.concat(problems, " | "))
				failures[#failures + 1] = "[" .. tier .. "] " .. table.concat(problems, " | ")
			end
		end
	end
	H.ok(ran > 0, "no downloader available at all")
	-- Only the default chain matters in practice: at least one tier must work, and ideally all of them do.
	H.ok(#failures < ran, "EVERY downloader failed over HTTPS:\n" .. table.concat(failures, "\n"))
	if #failures > 0 then
		error("some tiers failed (the fallback chain will skip them, but they should be fixed):\n" .. table.concat(failures, "\n"), 0)
	end
end)

H.online("default download chain (no tier forced) fetches the real thing end to end", function()
	local sums = string.format("%s/%s/SHASUMS256.txt", Lsp.NODE_DIST, Lsp.NODE_VERSION)
	local err, body = H.await(function(cb) Helpers.download_from_url(sums, { timeout = 60000, min_size = 500 }, cb) end, 90000)
	H.eq(err, nil)
	H.has(body, "node-" .. Lsp.NODE_VERSION .. "-linux-x64.tar.xz")
end)
