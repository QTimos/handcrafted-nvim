-- Headless test runner.
--
--   nvim --headless -u NONE -l tests/run.lua [options]
--
--   (no options)        offline unit tests only (no network, nothing is installed)
--   --online            also run live checks: GitHub API + HEAD/range requests against every resolved download URL
--   --integration       also install every tool for real into a throw-away dir, run it, do an LSP handshake,
--                       compile + load tree-sitter parsers, generate tags (downloads ~200 MB, needs a C compiler)
--   --all               --online --integration
--   --filter=TEXT       only run tests whose name contains TEXT (case-insensitive)
--   --modules=DIR       directory holding helpers.lua, lsp.lua, ... (default: ../lua next to this file;
--                       or set NVIM_MODULES)
--   -v                  print passing unit tests and tracebacks
--
-- Exit code is 0 only if nothing failed. Nothing here touches your real <config>/bin.
local args = { tiers = { unit = true } }
for _, a in ipairs(arg or {}) do
	if a == "--online" then args.tiers.online = true
	elseif a == "--integration" then args.tiers.integration = true
	elseif a == "--all" then args.tiers.online, args.tiers.integration = true, true
	elseif a == "-v" or a == "--verbose" then args.verbose = true
	elseif a:match("^--filter=") then args.filter = a:sub(10)
	elseif a:match("^--modules=") then args.modules = a:sub(11)
	elseif a == "--help" or a == "-h" then
		io.stdout:write("see the header of tests/run.lua\n")
		vim.cmd("qa!")
	else
		io.stdout:write("unknown argument: " .. a .. "\n")
		vim.cmd("cquit 2")
	end
end

local script = vim.fn.fnamemodify(arg and arg[0] or "tests/run.lua", ":p")
local tests_dir = vim.fs.dirname(script)
local modules = args.modules or vim.env.NVIM_MODULES or (vim.fs.dirname(tests_dir) .. "/lua")
package.path = table.concat({ modules .. "/?.lua", tests_dir .. "/?.lua", package.path }, ";")
math.randomseed(os.time())

local ok_req, Helpers = pcall(require, "helpers")
if not ok_req then
	io.stdout:write("cannot load helpers.lua from " .. modules .. ":\n" .. tostring(Helpers) .. "\n")
	vim.cmd("cquit 2")
	return
end
for _, m in ipairs({ "lsp", "ctags", "syntax_highlighting" }) do
	local ok, err = pcall(require, m)
	if not ok then
		io.stdout:write("cannot load " .. m .. ".lua: " .. tostring(err) .. "\n")
		vim.cmd("cquit 2")
		return
	end
end

local H = require("harness")
H.init_root()

-- Environment report: this is what makes pasted output actionable.
local v = vim.version()
local p = Helpers.get_platform()
local uname = vim.uv.os_uname()
H.out(string.rep("=", 70))
H.out(string.format("nvim %d.%d.%d (%s)  |  %s %s %s", v.major, v.minor, v.patch, vim.fn.has("nvim-0.12") == 1 and "0.12+" or "older",
	uname.sysname, uname.release, uname.machine))
H.out(string.format("platform: os=%s arch=%s (raw=%s) libc=%s wsl=%s", p.os, tostring(p.arch), tostring(p.raw_arch), tostring(p.libc),
	tostring(select(3, Helpers.get_os()).is_wsl)))
H.out("modules:  " .. modules)
local tools = {}
for _, t in ipairs({ "curl", "wget", "fetch", "tar", "unzip", "gzip", "xz", "bzip2", "cc", "gcc", "clang", "cl", "node", "npm", "go", "cargo", "powershell.exe", "pwsh" }) do
	tools[#tools + 1] = t .. "=" .. (vim.fn.executable(t) == 1 and "yes" or "no")
end
H.out("tools:    " .. table.concat(tools, " "))
H.out("python:   " .. tostring(Helpers.find_python()))
local compiler, cname = Helpers.find_c_compiler(p)
H.out("compiler: " .. tostring(compiler) .. " (" .. tostring(cname) .. ")")
H.out("tiers:    " .. table.concat(vim.tbl_keys(args.tiers), ", ") .. (args.filter and ("  filter=" .. args.filter) or ""))
H.out(string.rep("=", 70))

for _, f in ipairs({ "unit_helpers", "unit_download_extract", "unit_github", "unit_platform", "unit_lsp", "unit_ctags", "unit_syntax", "online", "integration" }) do
	local ok, err = pcall(require, f)
	if not ok then
		H.out("cannot load test file " .. f .. ": " .. tostring(err))
		vim.cmd("cquit 2")
		return
	end
end

local ok = H.run_all(args)
H.cleanup_root()
io.stdout:flush()
vim.cmd(ok and "qa!" or "cquit 1")
