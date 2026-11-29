-- GitHub release asset resolution: safety filter, ranking, paging, fallbacks, error reporting, and the real
-- HTTP client path (against a loopback "GitHub API").
local H = require("harness")
local Helpers = require("helpers")

local API = Helpers.GITHUB_API
local function asset(name, url)
	return { name = name, browser_download_url = url or (Helpers.GITHUB_DL .. "o/r/releases/download/v1/" .. name) }
end
local function rank_exact(want)
	return function(name) return name == want and 1 or nil end
end
--- Scripted fetcher: routes[url] = data | { err = "..." }. Records every requested URL.
local function fake_fetch(routes)
	local calls = {}
	local fn = function(url, cb)
		calls[#calls + 1] = url
		local r = routes[url]
		vim.schedule(function()
			if r == nil then cb(nil, "no route for " .. url)
			elseif type(r) == "table" and r.err then cb(nil, r.err)
			else cb(r) end
		end)
	end
	return fn, calls
end
local function find(opts)
	local asset_, err
	asset_, err = H.await(function(cb) Helpers.github_find_asset(opts, cb) end, 10000)
	return asset_, err
end

H.test("github_asset_is_safe: only plain names served from github.com are accepted", function()
	local ok = Helpers.github_asset_is_safe
	H.ok(ok(asset("clangd-linux-21.1.0.zip")))
	H.ok(ok(asset("a_b-c.d.tar.gz")))
	H.nok(ok(asset("../evil.zip")), "path traversal")
	H.nok(ok(asset("a/b.zip")), "slash")
	H.nok(ok(asset("a b.zip")), "space")
	H.nok(ok(asset("a..b.zip")), "double dot")
	H.nok(ok(asset("x.zip", "https://evil.example/x.zip")), "foreign host")
	H.nok(ok(asset("x.zip", "http://github.com/x.zip")), "plain http")
	H.nok(ok(asset("x.zip", "https://github.com.evil.example/x.zip")), "prefix trick: still must start with https://github.com/")
	H.nok(ok({ name = "x.zip" }), "no url")
	H.nok(ok({ browser_download_url = Helpers.GITHUB_DL .. "x" }), "no name")
	H.nok(ok({ name = 5, browser_download_url = Helpers.GITHUB_DL }), "non-string name")
	H.nok(ok(nil))
	H.nok(ok("string"))
end)

H.test("github_asset_is_safe: 'https://github.com.evil.example' really is rejected by the prefix rule", function()
	-- The prefix is "https://github.com/" (with the slash), so a lookalike host cannot pass.
	H.nok(Helpers.github_asset_is_safe(asset("x.zip", "https://github.com.evil.example/x.zip")))
	H.nok(Helpers.github_asset_is_safe(asset("x.zip", "https://github.company/x.zip")))
end)

H.test("pick_best_asset: lowest rank wins, ties keep the first, unsafe/unranked/throwing are ignored", function()
	local list = {
		asset("c.zip"), asset("a.zip"), asset("b.zip"), asset("../x.zip"),
		asset("evil.zip", "https://evil.example/evil.zip"),
	}
	local ranks = { ["c.zip"] = 3, ["a.zip"] = 1, ["b.zip"] = 1, ["../x.zip"] = 0, ["evil.zip"] = 0 }
	H.eq(Helpers.pick_best_asset(list, function(n) return ranks[n] end).name, "a.zip")
	H.eq(Helpers.pick_best_asset(list, function() return nil end), nil)
	H.eq(Helpers.pick_best_asset(list, function(n) if n == "a.zip" then error("boom") end return ranks[n] end).name, "b.zip")
	H.eq(Helpers.pick_best_asset(list, function() return "1" end), nil, "non-numeric rank")
	H.eq(Helpers.pick_best_asset(nil, function() return 1 end), nil)
	H.eq(Helpers.pick_best_asset({}, function() return 1 end), nil)
end)

H.test("github_find_asset latest-mode: asks /releases/latest once and returns the match", function()
	local fetch, calls = fake_fetch({ [API .. "repos/o/r/releases/latest"] = { assets = { asset("x.zip"), asset("y.zip") } } })
	local got, err = find({ repos = { "o/r" }, latest = true, rank = rank_exact("y.zip"), fetch = fetch })
	H.eq(err, nil)
	H.eq(got.name, "y.zip")
	H.eq(calls, { API .. "repos/o/r/releases/latest" })
end)

H.test("github_find_asset list-mode: newest releases first, drafts skipped, stops at the first hit", function()
	local url = API .. "repos/o/r/releases?per_page=4"
	local fetch, calls = fake_fetch({
		[url] = {
			{ draft = true, assets = { asset("want.zip") } },
			{ assets = { asset("other.zip") } },
			{ assets = { asset("want.zip", Helpers.GITHUB_DL .. "o/r/releases/download/v2/want.zip") } },
			{ assets = { asset("want.zip", Helpers.GITHUB_DL .. "o/r/releases/download/v3/want.zip") } },
		},
	})
	local got = find({ repos = { "o/r" }, rank = rank_exact("want.zip"), fetch = fetch })
	H.has(got.browser_download_url, "/v2/", "must take the first non-draft release that has a match")
	H.eq(#calls, 1)
	local _, calls2 = fake_fetch({})
	H.eq(#calls2, 0)
end)

H.test("github_find_asset: per_query controls how many releases are requested", function()
	local fetch, calls = fake_fetch({ [API .. "repos/o/r/releases?per_page=9"] = {} })
	find({ repos = { "o/r" }, rank = rank_exact("x"), per_query = 9, fetch = fetch })
	H.eq(calls[1], API .. "repos/o/r/releases?per_page=9")
end)

H.test("github_find_asset: falls through repos (error, then no-match, then hit)", function()
	local fetch, calls = fake_fetch({
		[API .. "repos/a/a/releases?per_page=4"] = { err = "HTTP 500" },
		[API .. "repos/b/b/releases?per_page=4"] = { { assets = { asset("nope.zip") } } },
		[API .. "repos/c/c/releases?per_page=4"] = { { assets = { asset("want.zip") } } },
	})
	local got = find({ repos = { "a/a", "b/b", "c/c" }, rank = rank_exact("want.zip"), fetch = fetch })
	H.eq(got.name, "want.zip")
	H.eq(#calls, 3)
end)

H.test("github_find_asset: a single-release object (not a list) is accepted too", function()
	local fetch = fake_fetch({ [API .. "repos/o/r/releases?per_page=4"] = { assets = { asset("want.zip") } } })
	H.eq(find({ repos = { "o/r" }, rank = rank_exact("want.zip"), fetch = fetch }).name, "want.zip")
end)

H.test("github_find_asset: error reporting distinguishes 'unreachable' from 'no matching asset'", function()
	-- every request failed -> surface the transport error
	local f1 = fake_fetch({ [API .. "repos/o/r/releases/latest"] = { err = "curl: (22) The requested URL returned error: 403 (GitHub API rate limit?)" } })
	local got, err = find({ repos = { "o/r" }, latest = true, rank = rank_exact("x"), fetch = f1 })
	H.eq(got, nil)
	H.has(err, "403")
	-- reachable but nothing matched -> not_found message, not the transport error
	local f2 = fake_fetch({
		[API .. "repos/a/a/releases/latest"] = { err = "HTTP 500" },
		[API .. "repos/b/b/releases/latest"] = { assets = { asset("other.zip") } },
	})
	local _, err2 = find({ repos = { "a/a", "b/b" }, latest = true, rank = rank_exact("x"), fetch = f2, not_found = "NOTHING FOR YOU" })
	H.eq(err2, "NOTHING FOR YOU")
	-- default not_found names the repos
	local f3 = fake_fetch({ [API .. "repos/o/r/releases/latest"] = { assets = {} } })
	local _, err3 = find({ repos = { "o/r" }, latest = true, rank = rank_exact("x"), fetch = f3 })
	H.has(err3, "o/r")
end)

H.test("github_find_asset: malformed API payloads never crash the resolver", function()
	local payloads = {
		{ "string payload", "just a string" },
		{ "list with junk", { 1, "x", false, {}, { assets = "nope" }, { assets = { 1, 2, "x", {} } } } },
		{ "release without assets", { {} } },
		{ "empty list", {} },
		{ "assets with null-ish fields", { { assets = { { name = vim.NIL, browser_download_url = vim.NIL } } } } },
	}
	for _, c in ipairs(payloads) do
		local fetch = fake_fetch({ [API .. "repos/o/r/releases?per_page=4"] = c[2] })
		local got, err = find({ repos = { "o/r" }, rank = rank_exact("x"), fetch = fetch })
		H.eq(got, nil, c[1])
		H.ok(type(err) == "string", c[1] .. ": needs an error string")
	end
end)

H.test("github_find_asset: pages through assets when the embedded list is truncated (30) or full (100)", function()
	local embedded = {}
	for i = 1, 30 do embedded[i] = asset("filler" .. i .. ".zip") end
	local page1, page2 = {}, {}
	for i = 1, 100 do page1[i] = asset("p1_" .. i .. ".zip") end
	page2[1] = asset("want.zip")
	local assets_url = API .. "repos/o/r/releases/1/assets"
	local fetch, calls = fake_fetch({
		[API .. "repos/o/r/releases?per_page=4"] = { { assets = embedded, assets_url = assets_url } },
		[assets_url .. "?per_page=100&page=1"] = page1,
		[assets_url .. "?per_page=100&page=2"] = page2,
	})
	local got = find({ repos = { "o/r" }, rank = rank_exact("want.zip"), fetch = fetch })
	H.eq(got and got.name, "want.zip")
	H.eq(calls, { API .. "repos/o/r/releases?per_page=4", assets_url .. "?per_page=100&page=1", assets_url .. "?per_page=100&page=2" })
end)

H.test("github_find_asset: paging stops at max_asset_pages and when a short page ends the list", function()
	local embedded = {}
	for i = 1, 30 do embedded[i] = asset("f" .. i .. ".zip") end
	local full = {}
	for i = 1, 100 do full[i] = asset("g" .. i .. ".zip") end
	local assets_url = API .. "repos/o/r/releases/1/assets"
	local routes = { [API .. "repos/o/r/releases?per_page=4"] = { { assets = embedded, assets_url = assets_url } } }
	for pg = 1, 9 do routes[assets_url .. "?per_page=100&page=" .. pg] = full end
	local fetch, calls = fake_fetch(routes)
	local got = find({ repos = { "o/r" }, rank = rank_exact("never"), max_asset_pages = 3, fetch = fetch })
	H.eq(got, nil)
	H.eq(#calls, 1 + 3, "1 release listing + exactly 3 asset pages")
	-- a short page ends paging
	routes[assets_url .. "?per_page=100&page=1"] = { asset("only.zip") }
	local fetch2, calls2 = fake_fetch(routes)
	find({ repos = { "o/r" }, rank = rank_exact("never"), fetch = fetch2 })
	H.eq(#calls2, 2)
end)

H.test("github_find_asset: no paging for small releases or for assets_url outside the GitHub API", function()
	local few = {}
	for i = 1, 29 do few[i] = asset("f" .. i .. ".zip") end
	local fetch, calls = fake_fetch({ [API .. "repos/o/r/releases?per_page=4"] = { { assets = few, assets_url = API .. "x" } } })
	find({ repos = { "o/r" }, rank = rank_exact("never"), fetch = fetch })
	H.eq(#calls, 1, "29 assets are the complete list")
	local many = {}
	for i = 1, 30 do many[i] = asset("f" .. i .. ".zip") end
	local fetch2, calls2 = fake_fetch({
		[API .. "repos/o/r/releases?per_page=4"] = { { assets = many, assets_url = "https://evil.example/assets" } },
	})
	find({ repos = { "o/r" }, rank = rank_exact("never"), fetch = fetch2 })
	H.eq(#calls2, 1, "must not follow an assets_url that is not api.github.com")
end)

H.test("github_find_asset: a failing asset page is skipped, not fatal", function()
	local embedded = {}
	for i = 1, 30 do embedded[i] = asset("f" .. i .. ".zip") end
	local assets_url = API .. "repos/o/r/releases/1/assets"
	local fetch = fake_fetch({
		[API .. "repos/o/r/releases?per_page=4"] = {
			{ assets = embedded, assets_url = assets_url },
			{ assets = { asset("want.zip") } },
		},
		[assets_url .. "?per_page=100&page=1"] = { err = "HTTP 502" },
	})
	H.eq(find({ repos = { "o/r" }, rank = rank_exact("want.zip"), fetch = fetch }).name, "want.zip")
end)

-- ---------------------------------------------------------------------------
-- The real HTTP client path
-- ---------------------------------------------------------------------------
local function api_server(handler)
	local srv = H.serve(handler)
	Helpers.GITHUB_API = srv.base .. "/"
	Helpers.GITHUB_DL = srv.base .. "/"
	Helpers.allow_loopback_http = true
	return srv
end
local function get(url) return H.await(function(cb) Helpers.github_api_get(url, cb) end, 30000) end

H.test("github_api_get: sends the GitHub Accept header and a User-Agent, decodes JSON", function()
	local srv = api_server(function(req)
		if req.path == "/repos/o/r/releases/latest" then
			return { body = vim.json.encode({ tag_name = "v1", assets = {} }), headers = { ["Content-Type"] = "application/json" } }
		end
	end)
	local data, err = get(srv.base .. "/repos/o/r/releases/latest")
	H.eq(err, nil)
	H.eq(data.tag_name, "v1")
	local req = srv.hits[#srv.hits]
	H.has(req.headers["accept"] or "", "application/vnd.github+json")
	H.ok((req.headers["user-agent"] or "") ~= "", "GitHub rejects API calls without a User-Agent")
	srv.close()
end)

H.test("github_api_get: invalid JSON, non-object JSON, HTML error pages and HTTP errors are all reported", function()
	local srv = api_server(function(req)
		if req.path == "/badjson" then return { body = "{not json" } end
		if req.path == "/scalar" then return { body = '"just a string"' } end
		if req.path == "/html" then return { body = "<!doctype html><html>rate limited</html>" } end
		if req.path == "/limit" then return { status = 403, reason = "rate limit exceeded", body = '{"message":"API rate limit exceeded"}' } end
		if req.path == "/gone" then return { status = 404, reason = "Not Found", body = "{}" } end
	end)
	local d1, e1 = get(srv.base .. "/badjson")
	H.eq(d1, nil); H.has(e1, "Invalid JSON")
	local d2, e2 = get(srv.base .. "/scalar")
	H.eq(d2, nil); H.has(e2, "Invalid JSON")
	local d3, e3 = get(srv.base .. "/html")
	H.eq(d3, nil); H.has(e3, "HTML")
	local d4, e4 = get(srv.base .. "/limit")
	H.eq(d4, nil); H.has(e4, "403"); H.has(e4, "rate limit", "403 must carry the rate-limit hint")
	local d5, e5 = get(srv.base .. "/gone")
	H.eq(d5, nil); H.has(e5, "404")
	srv.close()
end)

H.test("github_find_asset: end-to-end over HTTP (default client, no fetch stub)", function()
	local srv = api_server(function(req)
		if req.path == "/repos/o/r/releases/latest" then
			return { body = vim.json.encode({ assets = { asset("a.zip"), asset("want.zip", Helpers.GITHUB_DL .. "o/r/releases/download/v9/want.zip") } }) }
		end
	end)
	local got, err = find({ repos = { "o/r" }, latest = true, rank = rank_exact("want.zip") })
	H.eq(err, nil)
	H.eq(got.name, "want.zip")
	H.has(got.browser_download_url, "/v9/")
	srv.close()
end)
