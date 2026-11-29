-- Shared fixtures for the offline pipeline tests: fake release servers, fake archives, restricted PATHs.
local H = require("harness")
local Helpers = require("helpers")
local F = {}

--- Incompressible raw bytes (archives must clear the installers' minimum-size checks honestly).
function F.random_bytes(n) return vim.uv.random(n) end
--- Incompressible *printable* text (safe to append to a shell script after `exit`).
function F.pad_text(n) return (vim.base64.encode(vim.uv.random(n)):gsub("[^%w]", "")) end

--- A directory whose only entries are symlinks to the named host tools. Setting PATH to it hides everything else
--- (node, npm, clangd, ctags, ... installed on the machine running the tests).
function F.restricted_path(tools, extra_dirs)
	local dir = H.tmpdir("path")
	for _, t in ipairs(tools or {}) do
		local exe = vim.fn.exepath(t)
		if exe ~= "" then vim.uv.fs_symlink(exe, dir .. "/" .. t) end
	end
	local path = dir
	for _, d in ipairs(extra_dirs or {}) do path = d .. ":" .. path end
	return dir, path
end
--- Tools every fake pipeline needs to extract archives and run shell-script fakes.
F.BASE_TOOLS = { "sh", "env", "mkdir", "chmod", "cat", "tar", "xz", "gzip", "bzip2", "unzip", "curl", "wget", "python3", "python", "dirname", "rm", "cp", "mv", "ln", "touch", "head", "sed", "grep", "tr" }

--- Write {relpath = content | {content, mode}} under a fresh directory and return it.
function F.tree(files)
	local d = H.tmpdir("src")
	for rel, spec in pairs(files) do
		if type(spec) == "table" then H.write(d .. "/" .. rel, spec[1], spec[2]) else H.write(d .. "/" .. rel, spec) end
	end
	return d
end
--- Build `kind` archive from a file table; returns the archive bytes.
function F.archive_bytes(kind, files)
	local out = H.tmpdir("arc") .. "/a." .. kind
	H.make_archive(kind, F.tree(files), out)
	return H.read(out)
end

--- Serve `routes[path] = body | {status=,body=}`; also point the GitHub download prefix at the server.
function F.serve_routes(routes)
	local srv = H.serve(function(req)
		local r = routes[req.path]
		if r == nil then return { status = 404, reason = "Not Found", body = "missing" } end
		if type(r) == "table" then return r end
		return { body = r }
	end)
	Helpers.GITHUB_DL = srv.base .. "/"
	Helpers.allow_loopback_http = true
	return srv
end
--- Stand-in for the GitHub API: every query answers with one release whose assets are `names`.
function F.fetcher(srv, names, prefix)
	local list = {}
	for _, n in ipairs(names) do list[#list + 1] = { name = n, browser_download_url = srv.base .. (prefix or "/dl/") .. n } end
	return function(url, cb)
		vim.schedule(function()
			if url:find("/releases/latest", 1, true) then cb({ assets = list }) else cb({ { assets = list } }) end
		end)
	end
end

--- Shell-script "binary" that answers --version; `pad` makes the file large (put after `exit` so sh never reads it).
function F.version_script(version_line, pad)
	return "#!/bin/sh\necho '" .. version_line .. "'\nexit 0\n" .. (pad and ("# " .. F.pad_text(pad) .. "\n") or "")
end

--- Read a file's lines (or {}).
function F.lines(path)
	local out = {}
	local d = H.read(path)
	if not d then return out end
	for l in (d .. "\n"):gmatch("(.-)\n") do if l ~= "" then out[#out + 1] = l end end
	return out
end

return F
