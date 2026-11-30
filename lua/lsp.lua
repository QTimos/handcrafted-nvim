local helpers = require("helpers")

local M = {
	GITHUB_API = helpers.GITHUB_API,
	GITHUB_DL = helpers.GITHUB_DL,
	NODE_VERSION = "v22.14.0",
	NODE_DIST = "https://nodejs.org/dist",
	hooks = { fetch = nil, allow_loopback_http = false, dump_dir = nil },
	unpack = table.unpack or unpack,  ---@diagnostic disable-line: deprecated
}

local function dl_opts(extra)
	extra = extra or {}
	extra.allow_loopback_http = M.hooks.allow_loopback_http or nil
	return extra
end
local function dump_install_plan(server_name, lines)
	local dump_dir = M.hooks.dump_dir or helpers.join_path(vim.fn.stdpath("config"), ".cmd_dumps")
	if not helpers.mkdir_p(dump_dir) then
		return
	end
	local current_date = helpers.replace_char(tostring(os.date("%Y-%m-%d_%H-%M-%S")), " :", "_", "g")
	local dump_path = helpers.join_path(dump_dir, server_name .. "InstallPlan_" .. current_date .. ".txt")
	local content = "Cross-platform install plan for server '" .. server_name .. "':\n\t"
		.. table.concat(lines, "\n\t") .. "\n"
	local fh = io.open(dump_path, "w")
	if fh then
		fh:write(content)
		fh:close()
	end
end
local function find_github_release_asset(repo, match_fn, cb)
	helpers.github_find_asset({
		repos = { repo },
		latest = true,
		rank = match_fn,
		fetch = M.hooks.fetch,
		not_found = "No matching release asset in " .. repo .. " for current OS/arch",
	}, cb)
end
local function unsupported(what, p, hint, guide_tool)
	local base = string.format("No prebuilt %s for %s/%s%s%s", what, tostring(p.os), tostring(p.arch or p.raw_arch),
		p.libc == "musl" and " (musl)" or "", hint and ("; " .. hint) or "")
	local guide = helpers.manual_install_guide(guide_tool or what, p)
	return base .. (guide ~= "" and ("\n" .. guide) or "")
end
function M.rust_analyzer_asset(p)
	local triple
	if p.is_win then
		triple = ({ x86_64 = "x86_64-pc-windows-msvc", arm64 = "aarch64-pc-windows-msvc", x86 = "i686-pc-windows-msvc" })[p.arch or ""]
	elseif p.is_mac then
		triple = ({ x86_64 = "x86_64-apple-darwin", arm64 = "aarch64-apple-darwin" })[p.arch or ""]
	elseif p.is_linux and p.libc == "musl" then
		triple = ({ x86_64 = "x86_64-unknown-linux-musl" })[p.arch or ""]
	elseif p.is_linux then
		triple = ({
			x86_64 = "x86_64-unknown-linux-gnu",
			arm64 = "aarch64-unknown-linux-gnu",
			arm = "arm-unknown-linux-gnueabihf",
		})[p.arch or ""]
	end
	if not triple then
		return nil, unsupported("rust-analyzer", p, nil, "rust-analyzer")
	end
	return "rust-analyzer-" .. triple .. (p.is_win and ".zip" or ".gz"), nil, triple
end
function M.clangd_ranker(p)
	local os_slug = p.is_win and "windows" or p.is_mac and "mac" or p.is_linux and "linux" or nil
	if not os_slug then
		return nil, unsupported("clangd", p, nil, "clangd")
	end
	if p.is_linux and p.libc == "musl" then
		return nil, unsupported("clangd", p, "the official builds are glibc-only", "clangd")
	end
	if p.arch ~= "x86_64" and p.arch ~= "arm64" then
		return nil, unsupported("clangd", p, "no 32-bit/exotic builds are published", "clangd")
	end
	return function(name)
		local lower = name:lower()
		if not lower:match("^clangd%-" .. os_slug .. "%-.*%.zip$") then
			return nil
		end
		local is_arm = lower:find("arm64", 1, true) or lower:find("aarch64", 1, true)
		if p.arch == "arm64" then
			if is_arm then
				return 1
			end
			return (p.is_mac or p.is_win) and 2 or nil
		end
		return is_arm and nil or 1
	end
end
function M.lua_ls_suffix(p)
	local os_slug = p.is_win and "win32" or p.is_mac and "darwin" or p.is_linux and "linux" or nil
	if not os_slug then
		return nil, unsupported("lua-language-server", p, nil, "lua-language-server")
	end
	local arch_slug
	if p.arch == "x86_64" then
		arch_slug = "x64"
	elseif p.arch == "arm64" then
		arch_slug = (p.is_win) and "x64" or "arm64"
	elseif p.arch == "x86" and p.is_win then
		arch_slug = "ia32"
	end
	if not arch_slug then
		return nil, unsupported("lua-language-server", p, nil, "lua-language-server")
	end
	local musl = (p.is_linux and p.libc == "musl") and "-musl" or ""
	return string.format("-%s-%s%s.%s", os_slug, arch_slug, musl, p.is_win and "zip" or "tar.gz")
end
function M.node_target(p)
	local slug, ext
	if p.is_win then
		slug = ({ x86_64 = "win-x64", arm64 = "win-arm64", x86 = "win-x86" })[p.arch or ""]
		ext = ".zip"
	elseif p.is_mac then
		slug = ({ x86_64 = "darwin-x64", arm64 = "darwin-arm64" })[p.arch or ""]
		ext = ".tar.gz"
	elseif p.is_linux then
		if p.libc == "musl" then
			return nil, unsupported("Node.js", p, "official Node builds are glibc-only", "pyright")
		end
		slug = ({ x86_64 = "linux-x64", arm64 = "linux-arm64", ppc64le = "linux-ppc64le" })[p.arch or ""]
		ext = ".tar.xz"
	end
	if not slug then
		return nil, unsupported("Node.js", p, nil, "pyright")
	end
	local folder = string.format("node-%s-%s", M.NODE_VERSION, slug)
	return {
		slug = slug,
		ext = ext,
		folder = folder,
		url = string.format("%s/%s/%s%s", M.NODE_DIST, M.NODE_VERSION, folder, ext),
	}
end
local function install_from_github_release(spec, bin_dir, p, done)
	find_github_release_asset(spec.repo, spec.rank, function(asset, find_err)
		if not asset then
			done(false, find_err)
			return
		end
		local stage_dir = helpers.join_path(bin_dir, spec.stage_name)
		local archive_path = helpers.join_path(stage_dir, asset.name)
		local extract_dir = helpers.join_path(stage_dir, "out")
		local dist_dir = helpers.join_path(bin_dir, spec.dist_name)
		local final_bin = helpers.join_path(dist_dir, M.unpack(spec.rel_bin))
		local function fail(msg)
			helpers.rm_rf(stage_dir)
			done(false, msg)
		end
		helpers.rm_rf(stage_dir)
		helpers.mkdir_p(extract_dir)
		helpers.download_from_url(asset.browser_download_url, dl_opts({
			outpath = archive_path,
			timeout = 300000,
			min_size = spec.min_size,
		}), vim.schedule_wrap(function(dl_err)
			if dl_err then
				return fail("Download failed: " .. tostring(dl_err))
			end
			helpers.extract_archive(archive_path, extract_dir, { timeout = spec.extract_timeout }, vim.schedule_wrap(function(ext_err)
				if ext_err then
					return fail("Extraction failed: " .. tostring(ext_err))
				end
				if spec.place == "file" then
					local extracted = helpers.find_in_tree(extract_dir, spec.bin_name)
					for _, raw in ipairs(spec.raw_names or {}) do
						if not extracted and helpers.is_regular_file(helpers.join_path(extract_dir, raw)) then
							extracted = helpers.join_path(extract_dir, raw)
						end
					end
					if not extracted then
						return fail("Binary not found inside " .. spec.label .. " archive")
					end
					helpers.rm_rf(dist_dir)
					helpers.mkdir_p(dist_dir)
					local ok_cp, cp_err = vim.uv.fs_copyfile(extracted, final_bin)
					if not ok_cp then
						return fail("Install failed: " .. tostring(cp_err))
					end
				else
					local top_dir = helpers.find_single_subdir(extract_dir)
					local ok_mv, mv_err = helpers.move_tree(top_dir, dist_dir)
					if not ok_mv then
						return fail("Failed to place " .. spec.label .. " files: " .. tostring(mv_err))
					end
				end
				helpers.rm_rf(stage_dir)
				if not helpers.is_regular_file(final_bin) then
					return done(false, spec.label .. " binary missing after extract")
				end
				if not p.is_win then
					pcall(vim.uv.fs_chmod, final_bin, 493) -- 0755
				end
				helpers.verify_binary(final_bin, { "--version" }, nil, function(ok, detail)
					if not ok then
						helpers.rm_rf(dist_dir)
						done(false, spec.label .. " was installed but does not run on this system: " .. detail)
						return
					end
					done(true, nil)
				end)
			end))
		end))
	end)
end
local function install_rust_analyzer(bin_dir, done)
	local p = helpers.get_platform()
	local expected_name, err, triple = M.rust_analyzer_asset(p)
	if not expected_name then
		done(false, err)
		return
	end
	dump_install_plan("rust-analyzer", {
		"Query GitHub API: rust-lang/rust-analyzer -> " .. expected_name,
		"Download archive via Helpers.download_from_url",
		"Extract via Helpers.extract_archive into " .. helpers.join_path(bin_dir, "rust-analyzer_dist"),
	})
	local bin_name = "rust-analyzer" .. p.exe
	install_from_github_release({
		label = "rust-analyzer",
		repo = "rust-lang/rust-analyzer",
		rank = function(name) return (name == expected_name) and 1 or nil end,
		stage_name = "_ra_stage",
		dist_name = "rust-analyzer_dist",
		min_size = 1024 * 100,
		extract_timeout = 120000,
		place = "file",
		bin_name = bin_name,
		rel_bin = { bin_name },
		raw_names = { "rust-analyzer-" .. triple },
	}, bin_dir, p, done)
end
local function install_clangd(bin_dir, done)
	local p = helpers.get_platform()
	local rank, err = M.clangd_ranker(p)
	if not rank then
		done(false, err)
		return
	end
	dump_install_plan("clangd", {
		"Query GitHub API: clangd/clangd (os=" .. p.os .. ", arch=" .. tostring(p.arch) .. ")",
		"Download zip archive via Helpers.download_from_url",
		"Extract via Helpers.extract_archive into " .. helpers.join_path(bin_dir, "clangd_dist"),
	})
	install_from_github_release({
		label = "clangd",
		repo = "clangd/clangd",
		rank = rank,
		stage_name = "_clangd_stage",
		dist_name = "clangd_dist",
		min_size = 1024 * 1024,
		extract_timeout = 180000,
		place = "tree",
		bin_name = "clangd" .. p.exe,
		rel_bin = { "bin", "clangd" .. p.exe },
	}, bin_dir, p, done)
end
local function install_lua_ls(bin_dir, done)
	local p = helpers.get_platform()
	local suffix, err = M.lua_ls_suffix(p)
	if not suffix then
		done(false, err)
		return
	end
	dump_install_plan("lua_ls", {
		"Query GitHub API: LuaLS/lua-language-server (*" .. suffix .. ")",
		"Download prebuilt archive via Helpers.download_from_url",
		"Extract via Helpers.extract_archive into " .. helpers.join_path(bin_dir, "lua-language-server-dist"),
	})
	install_from_github_release({
		label = "lua-language-server",
		repo = "LuaLS/lua-language-server",
		rank = function(name) return (name:lower():sub(-#suffix) == suffix) and 1 or nil end,
		stage_name = "_luals_stage",
		dist_name = "lua-language-server-dist",
		min_size = 1024 * 500,
		extract_timeout = 180000,
		place = "tree",
		bin_name = "lua-language-server" .. p.exe,
		rel_bin = { "bin", "lua-language-server" .. p.exe },
	}, bin_dir, p, done)
end
local function install_gopls(bin_dir, done)
	local p = helpers.get_platform()
	local go_exe = vim.fn.exepath("go")
	if go_exe == "" or vim.fn.executable(go_exe) == 0 then
		done(false, "Go toolchain ('go') not found on PATH.")
		return
	end
	local final_bin = helpers.join_path(bin_dir, "gopls" .. p.exe)
	dump_install_plan("gopls", {
		"Run: " .. go_exe .. " install golang.org/x/tools/gopls@latest (with GOBIN=" .. bin_dir .. ")",
	})
	local ok_sp, sp_err = pcall(vim.system, { go_exe, "install", "golang.org/x/tools/gopls@latest" }, {
		env = { GOBIN = bin_dir },
		text = true,
		timeout = 300000,
	}, vim.schedule_wrap(function(res)
		if res.code ~= 0 or not helpers.is_regular_file(final_bin) then
			done(false, "go install failed (" .. tostring(res.code) .. "): " .. vim.trim(res.stderr or ""))
			return
		end
		done(true, nil)
	end))
	if not ok_sp then
		done(false, "Failed to spawn go: " .. tostring(sp_err))
	end
end
local function node_dist_dir(bin_dir)
	return helpers.join_path(bin_dir, "node_dist")
end
local function bundled_node_bin_dir(bin_dir, p)
	local d = node_dist_dir(bin_dir)
	return p.is_win and d or helpers.join_path(d, "bin")
end
local function bundled_node_exe(bin_dir, p)
	local exe = helpers.join_path(bundled_node_bin_dir(bin_dir, p), p.is_win and "node.exe" or "node")
	return helpers.is_regular_file(exe) and exe or nil
end
local function pyright_entry(bin_dir)
	return helpers.join_path(bin_dir, "node_modules", "pyright", "langserver.index.js")
end
local function pyright_shim(bin_dir, p)
	return helpers.join_path(bin_dir, "node_modules", ".bin", p.is_win and "pyright-langserver.cmd" or "pyright-langserver")
end
local function install_pyright(bin_dir, done)
	local p = helpers.get_platform()
	local npm_exe = vim.fn.exepath(p.is_win and "npm.cmd" or "npm")
	if npm_exe == "" then
		npm_exe = vim.fn.exepath("npm")
	end
	local function run_npm_install(npm_bin, node_bin_dir)
		local env = node_bin_dir and helpers.env_prepend_path(node_bin_dir) or nil
		local ok_sp, sp_err = pcall(
			vim.system,
			{ npm_bin, "install", "--no-save", "--no-audit", "--no-fund", "--prefix", bin_dir, "pyright" },
			{ env = env, text = true, timeout = 300000 },
			vim.schedule_wrap(function(res)
				if res.code ~= 0 then
					done(false, "npm install pyright failed: " .. vim.trim(res.stderr or ""))
					return
				end
				if not (helpers.is_regular_file(pyright_entry(bin_dir)) or helpers.is_regular_file(pyright_shim(bin_dir, p))) then
					done(false, "pyright-langserver not found after npm install")
					return
				end
				done(true, nil)
			end)
		)
		if not ok_sp then
			done(false, "Failed to spawn npm: " .. tostring(sp_err))
		end
	end
	if npm_exe ~= "" and vim.fn.executable(npm_exe) == 1 and vim.fn.executable("node") == 1 then
		dump_install_plan("pyright", {
			"Use system npm: " .. npm_exe .. " install --no-save --prefix " .. bin_dir .. " pyright",
		})
		run_npm_install(helpers.norm_path(npm_exe), nil)
		return
	end
	local target, terr = M.node_target(p)
	if not target then
		done(false, terr)
		return
	end
	local stage_dir = helpers.join_path(bin_dir, "_node_stage")
	local archive_path = helpers.join_path(stage_dir, target.folder .. target.ext)
	local extract_dir = helpers.join_path(stage_dir, "out")
	dump_install_plan("pyright", {
		"Download Node.js runtime: " .. target.url,
		"Extract via Helpers.extract_archive, keep in " .. node_dist_dir(bin_dir),
		"Install pyright into " .. bin_dir .. " using bundled npm",
	})
	helpers.rm_rf(stage_dir)
	helpers.mkdir_p(extract_dir)
	helpers.download_from_url(target.url, dl_opts({
		outpath = archive_path,
		timeout = 300000,
		min_size = 1024 * 1024 * 5,
	}), vim.schedule_wrap(function(dl_err)
		if dl_err then
			helpers.rm_rf(stage_dir)
			done(false, "Failed to download Node.js: " .. tostring(dl_err))
			return
		end
		helpers.extract_archive(archive_path, extract_dir, { timeout = 180000 }, vim.schedule_wrap(function(ext_err)
			if ext_err then
				helpers.rm_rf(stage_dir)
				done(false, "Failed to extract Node.js: " .. tostring(ext_err))
				return
			end
			local top_dir = helpers.find_single_subdir(extract_dir)
			local ok_mv, mv_err = helpers.move_tree(top_dir, node_dist_dir(bin_dir))
			helpers.rm_rf(stage_dir)
			if not ok_mv then
				done(false, "Failed to place Node.js: " .. tostring(mv_err))
				return
			end
			local node_bin_dir = bundled_node_bin_dir(bin_dir, p)
			local bundled_npm = helpers.join_path(node_bin_dir, p.is_win and "npm.cmd" or "npm")
			if not helpers.is_regular_file(bundled_npm) or not bundled_node_exe(bin_dir, p) then
				helpers.rm_rf(node_dist_dir(bin_dir))
				done(false, "node/npm not found inside extracted Node.js archive")
				return
			end
			run_npm_install(bundled_npm, node_bin_dir)
		end))
	end))
end
function M.build_servers_table()
	local bin_dir = helpers.get_bin_dir()
	local p = helpers.get_platform()
	local ra_local = helpers.join_path(bin_dir, "rust-analyzer_dist", "rust-analyzer" .. p.exe)
	local clangd_local = helpers.join_path(bin_dir, "clangd_dist", "bin", "clangd" .. p.exe)
	local gopls_local = helpers.join_path(bin_dir, "gopls" .. p.exe)
	local luals_local = helpers.join_path(bin_dir, "lua-language-server-dist", "bin", "lua-language-server" .. p.exe)
	local function resolve_cmd(local_bin, sys_name, extra_args)
		local exe = nil
		if helpers.is_executable_file(local_bin) then
			exe = local_bin
		else
			local sys = vim.fn.exepath(sys_name)
			if sys ~= "" and vim.fn.executable(sys) == 1 then
				exe = helpers.norm_path(sys)
			end
		end
		if not exe then
			return nil
		end
		local cmd = { exe }
		if extra_args then
			vim.list_extend(cmd, extra_args)
		end
		return cmd
	end
	return {
		python = {
			name = "pyright",
			get_cmd = function()
				local entry = pyright_entry(bin_dir)
				if helpers.is_regular_file(entry) then
					local node = bundled_node_exe(bin_dir, p)
					if not node then
						local sys_node = vim.fn.exepath("node")
						node = (sys_node ~= "" and vim.fn.executable(sys_node) == 1) and helpers.norm_path(sys_node) or nil
					end
					if node then
						return { node, entry, "--stdio" }
					end
				end
				local shim = pyright_shim(bin_dir, p)
				if helpers.is_executable_file(shim) and (bundled_node_exe(bin_dir, p) or vim.fn.executable("node") == 1) then
					return { shim, "--stdio" }
				end
				local sys = vim.fn.exepath("pyright-langserver")
				if sys ~= "" and vim.fn.executable(sys) == 1 then
					return { helpers.norm_path(sys), "--stdio" }
				end
				return nil
			end,
			install = install_pyright,
			filetypes = { "python" },
			root_markers = { "pyproject.toml", "setup.py", "requirements.txt", ".git" },
		},
		rust = {
			name = "rust-analyzer",
			get_cmd = function()
				return resolve_cmd(ra_local, "rust-analyzer")
			end,
			install = install_rust_analyzer,
			filetypes = { "rust" },
			root_markers = { "Cargo.toml", ".git" },
		},
		c = {
			name = "clangd",
			get_cmd = function()
				return resolve_cmd(clangd_local, "clangd")
			end,
			install = install_clangd,
			filetypes = { "c", "cpp" },
			root_markers = { "compile_commands.json", "compile_flags.txt", ".git" },
		},
		go = {
			name = "gopls",
			get_cmd = function()
				return resolve_cmd(gopls_local, "gopls")
			end,
			install = install_gopls,
			filetypes = { "go" },
			root_markers = { "go.mod", ".git" },
		},
		lua = {
			name = "lua_ls",
			get_cmd = function()
				return resolve_cmd(luals_local, "lua-language-server")
			end,
			install = install_lua_ls,
			filetypes = { "lua" },
			root_markers = { ".luarc.json", ".luarc.jsonc", ".git" },
			settings = {
				Lua = {
					workspace = {
						ignoreDir = { "bin" },
					},
					diagnostics = {
						globals = { "vim" },
					},
				},
			},
		},
	}
end
local installing_servers = {}
local failed_servers = {}
local server_waiters = {}
function M.reset_failures()
	failed_servers = {}
end
function M._reset_state()
	installing_servers, failed_servers, server_waiters = {}, {}, {}
end
function M.start_for_buffer(server, cmd, bufnr)
	if not vim.api.nvim_buf_is_valid(bufnr) then
		return
	end
	local buf_name = vim.api.nvim_buf_get_name(bufnr)
	local fallback_dir = (buf_name ~= "" and helpers.is_dir(vim.fs.dirname(buf_name)))
		and helpers.norm_path(vim.fs.dirname(buf_name))
		or helpers.norm_path(vim.fn.getcwd())
	local root_dir = vim.fs.root(bufnr, server.root_markers) or fallback_dir
	vim.lsp.start({
		name = server.name,
		cmd = cmd,
		root_dir = root_dir,
		settings = server.settings,
	}, { bufnr = bufnr })
end
function M.bootstrap_and_start(server, bufnr)
	local existing_cmd = server.get_cmd()
	if existing_cmd then
		M.start_for_buffer(server, existing_cmd, bufnr)
		return
	end
	local p = helpers.get_platform()
	if not server.install then
		vim.notify(
			"[Bootstrap] " .. server.name .. " not found and has no auto-install.\n" .. helpers.manual_install_guide(server.name, p),
			vim.log.levels.WARN
		)
		return
	end
	if failed_servers[server.name] then
		return
	end
	if installing_servers[server.name] then
		server_waiters[server.name][#server_waiters[server.name] + 1] = bufnr
		return
	end
	installing_servers[server.name] = true
	server_waiters[server.name] = { bufnr }
	local bin_dir = helpers.get_bin_dir()
	helpers.with_job_progress("[Bootstrap] Installing " .. server.name, function(done)
		server.install(bin_dir, function(ok, err)
			installing_servers[server.name] = false
			local waiters = server_waiters[server.name] or {}
			server_waiters[server.name] = {}
			local guide = helpers.manual_install_guide(server.name, p)
			if ok then
				local cmd = server.get_cmd()
				if cmd then
					done("[Bootstrap] " .. server.name .. " installed", vim.log.levels.INFO)
					for _, target_buf in ipairs(waiters) do
						M.start_for_buffer(server, cmd, target_buf)
					end
				else
					failed_servers[server.name] = true
					done("[Bootstrap] " .. server.name .. " installed but its launcher could not be resolved.\n" .. guide, vim.log.levels.ERROR)
				end
			else
				failed_servers[server.name] = true
				local err_str = tostring(err)
				local suffix = err_str:find(guide, 1, true) and "" or ("\n" .. guide)
				done("[Bootstrap] Failed to install " .. server.name .. ": " .. err_str .. suffix, vim.log.levels.ERROR)
			end
		end)
	end)
end
function M.setup()
	local bin_dir = helpers.get_bin_dir()
	helpers.ensure_on_path(bin_dir)
	local servers = M.build_servers_table()
	local lsp_augroup = vim.api.nvim_create_augroup("LSPBootstrap", { clear = true })
	vim.api.nvim_create_autocmd("FileType", {
		group = lsp_augroup,
		pattern = { "python", "c", "cpp", "lua", "rust", "go" },
		callback = function(args)
			local ft = vim.bo[args.buf].filetype
			local key = (ft == "cpp") and "c" or ft
			local server = servers[key]
			if server then
				M.bootstrap_and_start(server, args.buf)
			end
		end,
	})
	vim.api.nvim_create_user_command("LspBootstrapRetry", function()
		M.reset_failures()
		local ft = vim.bo.filetype
		local server = servers[(ft == "cpp") and "c" or ft]
		if server then
			M.bootstrap_and_start(server, vim.api.nvim_get_current_buf())
		end
	end, { desc = "Retry a failed LSP server bootstrap for the current buffer" })
	if vim.fn.has("nvim-0.11") ~= 1 or not vim.lsp.completion then
		return
	end
	vim.api.nvim_create_autocmd("LspAttach", {
		group = lsp_augroup,
		pattern = "*",
		callback = function(args)
			local client = vim.lsp.get_client_by_id(args.data.client_id)
			if not (client and client:supports_method("textDocument/completion")) then
				return
			end
			vim.lsp.completion.enable(true, client.id, args.buf, { autotrigger = false })
		end,
	})
end

return M
