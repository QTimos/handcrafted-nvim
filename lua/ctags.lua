local helpers = require("helpers")

local M = {
	hooks = { fetch = nil, allow_loopback_http = false },
}

local NIGHTLY_REPO = "universal-ctags/ctags-nightly-build"
local WIN32_REPO = "universal-ctags/ctags-win32"
local CTAGS_UNIX_ARCH_SLUGS = {
	x86_64 = { x86_64 = true, amd64 = true },
	arm64 = { arm64 = true, aarch64 = true },
	ppc64le = { ppc64le = true },
	riscv64 = { riscv64 = true },
}
function M.asset_ranker(p)
	if p.is_win then
		local win_arch = (p.arch == "x86") and "x86" or "x64"
		local arch_suffix = "-" .. win_arch
		return { WIN32_REPO, NIGHTLY_REPO }, function(name)
			if type(name) ~= "string" then
				return nil
			end
			local base = name:match("^(.+)%.zip$")
			if not base then
				return nil
			end
			base = base:gsub("%.release$", "")
			local lower = base:lower()
			if lower:find("debug", 1, true) or lower:find("clang", 1, true) then
				return nil
			end
			if not lower:match("^u?ctags") then
				return nil
			end
			if base:sub(-#arch_suffix) ~= arch_suffix then
				return nil
			end
			return 1
		end
	end
	local os_slugs
	if p.is_linux then
		os_slugs = { linux = true }
	elseif p.is_mac then
		os_slugs = { macos = true, darwin = true }
	elseif p.is_bsd then
		os_slugs = { [p.bsd or "freebsd"] = true }
	end
	local arch_slugs = CTAGS_UNIX_ARCH_SLUGS[p.arch or ""]
	if not os_slugs or not arch_slugs then
		return nil, string.format("Unsupported platform for ctags bootstrap: %s (%s)", tostring(p.os), tostring(p.arch or p.raw_arch))
	end
	return { NIGHTLY_REPO }, function(name)
		if type(name) ~= "string" then
			return nil
		end
		local base, comp = name:match("^(.+)%.tar%.([xg]z)$")
		if not base then
			return nil
		end
		base = base:gsub("%.release$", "")
		if base:find("debug", 1, true) or base:find("%.pkg$") then
			return nil
		end
		local rest = base:match("^uctags%-%d[%w%.]*%-(.+)$")
		if not rest then
			return nil
		end
		local parts = {}
		for part in rest:gmatch("[^%-]+") do
			parts[#parts + 1] = part
		end
		local os_part, arch_part
		if #parts == 2 then
			os_part, arch_part = parts[1], parts[2]
		elseif #parts == 3 and parts[2]:match("^%d[%d%.]*$") then
			os_part, arch_part = parts[1], parts[3]
		else
			return nil
		end
		if not os_slugs[os_part] or not arch_slugs[arch_part] then
			return nil
		end
		return comp == "gz" and 1 or 2
	end
end
local universal_cache = {}
function M.reset_cache()
	universal_cache = {}
end
function M.is_universal_ctags(path)
	if universal_cache[path] ~= nil then
		return universal_cache[path]
	end
	local ok, res = pcall(function()
		return vim.system({ path, "--version" }, { text = true, timeout = 5000 }):wait(6000)
	end)
	local is_uc = ok and res ~= nil and res.code == 0
		and helpers.contains((res.stdout or "") .. (res.stderr or ""), "Universal Ctags")
	universal_cache[path] = is_uc and true or false
	return universal_cache[path]
end
local function ctags_names()
	return helpers.is_windows_host() and { "ctags.exe", "uctags.exe" } or { "ctags", "uctags", "universal-ctags" }
end
local function managed_ctags_path()
	return helpers.join_path(helpers.get_bin_dir(), helpers.is_windows_host() and "ctags.exe" or "ctags")
end
local function find_system_ctags()
	local managed = managed_ctags_path()
	if helpers.is_executable_file(managed) and M.is_universal_ctags(managed) then
		return managed
	end
	local seen = {}
	local function consider(path)
		local norm = helpers.norm_path(path)
		if seen[norm] then
			return nil
		end
		seen[norm] = true
		if helpers.is_executable_file(norm) and M.is_universal_ctags(norm) then
			return norm
		end
	end
	for _, bin_name in ipairs(ctags_names()) do
		local exepath = vim.fn.exepath(bin_name)
		if exepath ~= "" then
			local ok = consider(exepath)
			if ok then
				return ok
			end
		end
	end
	local sep = helpers.path_sep()
	for _, dir in ipairs(helpers.split(vim.env.PATH or "", sep)) do
		if dir ~= "" then
			for _, bin_name in ipairs(ctags_names()) do
				local ok = consider(helpers.join_path(dir, bin_name))
				if ok then
					return ok
				end
			end
		end
	end
	return nil
end
local function resolve_ctags_sync()
	return find_system_ctags()
end
M.resolve_ctags_sync = resolve_ctags_sync
local bootstrap_in_progress = false
local bootstrap_waiters = {}
function M._reset_state()
	bootstrap_in_progress = false
	bootstrap_waiters = {}
end
function M.bootstrap_ctags(on_complete)
	local finish_cb = type(on_complete) == "function" and on_complete or function() end
	local finished = false
	local function finish(result)
		if finished then
			return result
		end
		finished = true
		bootstrap_in_progress = false
		local waiters = bootstrap_waiters
		bootstrap_waiters = {}
		pcall(finish_cb, result)
		for _, cb in ipairs(waiters) do
			pcall(cb, result)
		end
		return result
	end
	if bootstrap_in_progress then
		vim.notify("Ctags bootstrap is already in progress.", vim.log.levels.WARN)
		bootstrap_waiters[#bootstrap_waiters + 1] = finish_cb
		return "running"
	end
	bootstrap_in_progress = true
	local DOWNLOAD_TIMEOUT_MS = 5 * 60 * 1000
	local EXTRACT_TIMEOUT_MS = 2 * 60 * 1000
	local MIN_ARCHIVE_BYTES = 100 * 1024
	local p = helpers.get_platform()
	local repos, rank_asset = M.asset_ranker(p)
	if not repos then
		vim.notify(tostring(rank_asset) .. "\n" .. helpers.manual_install_guide("ctags", p), vim.log.levels.ERROR)
		finish(nil)
		return nil
	end
	local bin_name = "ctags" .. p.exe
	local bin_dir = helpers.get_bin_dir()
	local stage_dir = helpers.join_path(bin_dir, "_ctags_stage")
	local final_bin = helpers.join_path(bin_dir, bin_name)
	local new_bin = helpers.join_path(bin_dir, "ctags.new" .. p.exe)
	local old_bin = helpers.join_path(bin_dir, "ctags.old" .. p.exe)
	helpers.with_job_progress("Bootstrapping Universal Ctags", function(done)
		local function fail(msg)
			if finished then
				return
			end
			pcall(helpers.rm_rf, stage_dir)
			pcall(vim.uv.fs_unlink, new_bin)
			pcall(done, tostring(msg) .. "\n" .. helpers.manual_install_guide("ctags", p), vim.log.levels.ERROR)
			finish(nil)
		end
		local function step(fn)
			return vim.schedule_wrap(function(...)
				if finished then
					return
				end
				local ok, err = pcall(fn, ...)
				if not ok then
					fail("Unexpected error while bootstrapping ctags: " .. tostring(err))
				end
			end)
		end
		local function install(asset)
			local asset_name = asset.name
			helpers.rm_rf(stage_dir)
			local ok_mk, mk_err = helpers.mkdir_p(stage_dir)
			if not ok_mk then
				fail("Failed to create staging directory: " .. tostring(mk_err))
				return
			end
			local archive_path = helpers.join_path(stage_dir, asset_name)
			local extract_dir = helpers.join_path(stage_dir, "out")
			local ok_ex, ex_err = helpers.mkdir_p(extract_dir)
			if not ok_ex then
				fail("Failed to create extraction directory: " .. tostring(ex_err))
				return
			end
			helpers.download_from_url(asset.browser_download_url, {
				outpath = archive_path,
				timeout = DOWNLOAD_TIMEOUT_MS,
				min_size = MIN_ARCHIVE_BYTES,
				allow_loopback_http = M.hooks.allow_loopback_http or nil,
			}, step(function(dl_err)
				if dl_err then
					fail("Failed to download " .. asset_name .. ": " .. tostring(dl_err))
					return
				end
				helpers.extract_archive(archive_path, extract_dir, { timeout = EXTRACT_TIMEOUT_MS }, step(function(ext_err)
					if ext_err then
						fail("Failed to extract " .. asset_name .. ": " .. tostring(ext_err))
						return
					end
					local extracted_bin = helpers.find_in_tree(extract_dir, bin_name)
					if not extracted_bin then
						fail("Could not find " .. bin_name .. " inside extracted archive.")
						return
					end
					local ok_bin_dir, bin_dir_err = helpers.mkdir_p(bin_dir)
					if not ok_bin_dir then
						fail("Failed to create bin directory: " .. tostring(bin_dir_err))
						return
					end
					pcall(vim.uv.fs_unlink, new_bin)
					local ok_copy, copy_err = vim.uv.fs_copyfile(extracted_bin, new_bin)
					helpers.rm_rf(stage_dir)
					if not ok_copy then
						fail("Failed to install ctags binary: " .. tostring(copy_err))
						return
					end
					if not p.is_win then
						pcall(vim.uv.fs_chmod, new_bin, 493) -- 0755
					end
					helpers.verify_binary(new_bin, { "--version" }, { expect = "Universal Ctags" }, step(function(ok_ver, detail)
						if not ok_ver then
							fail("Installed ctags binary failed verification: " .. tostring(detail))
							return
						end
						pcall(vim.uv.fs_unlink, old_bin)
						local had_existing = helpers.exists(final_bin)
						if had_existing then
							if p.is_win then
								pcall(vim.uv.fs_chmod, final_bin, 438) -- 0666
							end
							local ok_bak = vim.uv.fs_rename(final_bin, old_bin)
							if not ok_bak then
								pcall(vim.uv.fs_unlink, final_bin)
							end
						end
						local ok_mv, mv_err = vim.uv.fs_rename(new_bin, final_bin)
						if not ok_mv then
							if had_existing and helpers.exists(old_bin) then
								pcall(vim.uv.fs_rename, old_bin, final_bin)
							end
							fail("Failed to replace existing ctags binary: " .. tostring(mv_err))
							return
						end
						pcall(vim.uv.fs_unlink, old_bin)
						M.reset_cache()
						helpers.ensure_on_path(bin_dir)
						finish(final_bin)
						pcall(done, "Universal Ctags installed to " .. final_bin, vim.log.levels.INFO)
					end))
				end))
			end))
		end
		local ok_start, start_err = pcall(helpers.github_find_asset, {
			repos = repos,
			rank = rank_asset,
			latest = false,
			per_query = 4,
			fetch = M.hooks.fetch,
			not_found = "No prebuilt Universal Ctags asset found for this OS/arch.",
		}, function(asset, err)
			if not asset then
				fail(err or "No prebuilt Universal Ctags asset found for this OS/arch.")
				return
			end
			install(asset)
		end)
		if not ok_start then
			fail("Unexpected error while bootstrapping ctags: " .. tostring(start_err))
		end
	end)
	return nil
end
---@param on_ready fun(bin: string|nil)
function M.ensure_ctags(on_ready)
	local cb = type(on_ready) == "function" and on_ready or function() end
	local existing = resolve_ctags_sync()
	if existing then
		cb(existing)
		return
	end
	M.bootstrap_ctags(function(bootstrapped_bin)
		if bootstrapped_bin and helpers.is_executable_file(bootstrapped_bin) then
			cb(helpers.norm_path(bootstrapped_bin))
		else
			cb(resolve_ctags_sync())
		end
	end)
end
function M.parse_include_dirs(text, exists)
	exists = exists or helpers.is_dir
	local include_dirs, seen, in_includes = {}, {}, false
	for _, line in ipairs(helpers.split(text or "", "\n")) do
		line = line:gsub("\r$", "")
		if line:find("#include <...>", 1, true) then
			in_includes = true
		elseif in_includes then
			if line:find("End of search list", 1, true) or not line:match("^%s") then
				break
			end
			local cleaned = vim.trim(line):gsub("%s*%(framework directory%)$", "")
			local dir = helpers.norm_path(cleaned)
			if dir ~= "" and not seen[dir] and exists(dir) then
				seen[dir] = true
				include_dirs[#include_dirs + 1] = dir
			end
		end
	end
	return include_dirs
end
function M.parse_msvc_include(value, exists)
	exists = exists or helpers.is_dir
	local include_dirs, seen = {}, {}
	for _, raw_dir in ipairs(helpers.split(value or "", ";")) do
		local dir = helpers.norm_path(vim.trim(raw_dir))
		if dir ~= "" and not seen[dir] and exists(dir) then
			seen[dir] = true
			include_dirs[#include_dirs + 1] = dir
		end
	end
	return include_dirs
end
local function get_target_dir()
	local buf_path = vim.api.nvim_buf_get_name(0)
	if buf_path ~= "" then
		local buf_dir = vim.fs.dirname(buf_path)
		if buf_dir and buf_dir ~= "" and helpers.is_dir(buf_dir) then
			return helpers.norm_path(buf_dir)
		end
	end
	return helpers.norm_path(vim.fn.getcwd())
end
local function run_ctags_passes(ctags_bin, cwd, primary_args, append_args, done)
	local cmd1 = { ctags_bin }
	vim.list_extend(cmd1, primary_args)
	local ok1, err1 = pcall(vim.system, cmd1, { cwd = cwd, text = true }, vim.schedule_wrap(function(res1)
		if res1.code ~= 0 then
			local msg = vim.trim((res1.stderr or "") .. " " .. (res1.stdout or ""))
			done(false, "Failed to generate tags" .. (msg ~= "" and (": " .. msg) or "."))
			return
		end
		if not append_args then
			done(true, nil)
			return
		end
		local cmd2 = { ctags_bin }
		vim.list_extend(cmd2, append_args)
		local ok2, err2 = pcall(vim.system, cmd2, { cwd = cwd, text = true }, vim.schedule_wrap(function(res2)
			if res2.code ~= 0 then
				local msg = vim.trim((res2.stderr or "") .. " " .. (res2.stdout or ""))
				done(false, "Failed to generate library/include tags" .. (msg ~= "" and (": " .. msg) or "."))
				return
			end
			done(true, nil)
		end))
		if not ok2 then
			done(false, "Failed to spawn ctags append pass: " .. tostring(err2))
		end
	end))
	if not ok1 then
		done(false, "Failed to spawn ctags: " .. tostring(err1))
	end
end
function M.ctags()
	local ctags = resolve_ctags_sync()
	if not ctags then
		vim.notify(
			"Ctags not found; run :CtagsBootstrap or install manually.\n" .. helpers.manual_install_guide("ctags", helpers.get_platform()),
			vim.log.levels.WARN
		)
		return
	end
	local compiler_exe, compiler_name = helpers.find_c_compiler()
	if not compiler_exe then
		vim.notify(
			"No C compiler found to detect include paths.\n" .. helpers.manual_install_guide("c_compiler", helpers.get_platform()),
			vim.log.levels.ERROR
		)
		return
	end
	local target_dir = get_target_dir()
	local function build_tags(include_dirs)
		helpers.with_job_progress("Generating C Ctags", function(done)
			local primary = { "-R", "--languages=C", "--c-kinds=+p", target_dir }
			local secondary = nil
			if #include_dirs > 0 then
				secondary = { "-R", "--language-force=C", "--c-kinds=+p", "-a" }
				vim.list_extend(secondary, include_dirs)
			end
			run_ctags_passes(ctags, target_dir, primary, secondary, function(ok, err)
				if ok then
					done("C tags generated in " .. target_dir, vim.log.levels.INFO)
				else
					done(err, vim.log.levels.ERROR)
				end
			end)
		end)
	end
	if compiler_name == "cl" then
		build_tags(M.parse_msvc_include(vim.env.INCLUDE))
		return
	end
	local ok_spawn, spawn_err = pcall(vim.system, { compiler_exe, "-E", "-v", "-x", "c", "-" },
		{ stdin = "", text = true, env = { LC_ALL = "C", LANG = "C" } },
		vim.schedule_wrap(function(res)
			build_tags(M.parse_include_dirs((res.stdout or "") .. "\n" .. (res.stderr or "")))
		end))
	if not ok_spawn then
		vim.notify("Failed to run compiler probe: " .. tostring(spawn_err), vim.log.levels.ERROR)
	end
end
function M.pytags()
	local ctags = resolve_ctags_sync()
	if not ctags then
		vim.notify(
			"Ctags not found; run :CtagsBootstrap or install manually.\n" .. helpers.manual_install_guide("ctags", helpers.get_platform()),
			vim.log.levels.WARN
		)
		return
	end
	local python = helpers.find_python()
	if not python then
		vim.notify("Python executable not found on PATH.", vim.log.levels.ERROR)
		return
	end
	local target_dir = get_target_dir()
	local ok_spawn, spawn_err = pcall(
		vim.system,
		{ python, "-c", "import sys; print('\\n'.join(p for p in sys.path if p))" },
		{ text = true },
		vim.schedule_wrap(function(res)
			if res.code ~= 0 then
				vim.notify("Failed to query Python sys.path.", vim.log.levels.ERROR)
				return
			end
			local include_dirs = {}
			local seen = {}
			for _, line in ipairs(helpers.split(res.stdout or "", "\n")) do
				local dir = helpers.norm_path(vim.trim(line))
				if dir ~= "" and dir ~= target_dir and not seen[dir] and helpers.is_dir(dir) then
					seen[dir] = true
					include_dirs[#include_dirs + 1] = dir
				end
			end
			if #include_dirs == 0 then
				vim.notify("No Python library include paths found.", vim.log.levels.WARN)
				return
			end
			helpers.with_job_progress("Generating Python Ctags", function(done)
				local primary = { "-R", "--languages=Python", "--python-kinds=+cfmi", target_dir }
				local secondary = { "-R", "--languages=Python", "--python-kinds=+cfmi", "-a" }
				vim.list_extend(secondary, include_dirs)
				run_ctags_passes(ctags, target_dir, primary, secondary, function(ok, err)
					if ok then
						done("Python tags generated in " .. target_dir, vim.log.levels.INFO)
					else
						done(err, vim.log.levels.ERROR)
					end
				end)
			end)
		end)
	)
	if not ok_spawn then
		vim.notify("Failed to query Python sys.path: " .. tostring(spawn_err), vim.log.levels.ERROR)
	end
end
function M.setup()
	local bin_dir = helpers.get_bin_dir()
	helpers.ensure_on_path(bin_dir)
	vim.api.nvim_create_user_command("CtagsBootstrap", function()
		M.bootstrap_ctags()
	end, {})
	vim.api.nvim_create_user_command("Cctags", function()
		M.ctags()
	end, {})
	vim.api.nvim_create_user_command("Pyctags", function()
		M.pytags()
	end, {})
end

return M
