local H = require("harness")
local Helpers = require("helpers")
local uv = vim.uv

-- ---------------------------------------------------------------------------
-- Platform detection
-- ---------------------------------------------------------------------------
H.test("normalize_arch: every alias maps to its canonical arch", function()
	local cases = {
		x86_64 = "x86_64", ["x86-64"] = "x86_64", amd64 = "x86_64", AMD64 = "x86_64", x64 = "x86_64",
		arm64 = "arm64", aarch64 = "arm64", AARCH64 = "arm64",
		x86 = "x86", i386 = "x86", i486 = "x86", i586 = "x86", i686 = "x86", ia32 = "x86",
		arm = "arm", ppc64le = "ppc64le", ppc64 = "ppc64", riscv64 = "riscv64", s390x = "s390x",
	}
	for raw, want in pairs(cases) do H.eq(Helpers.normalize_arch(raw), want, raw) end
	H.eq(Helpers.normalize_arch("unknown"), nil)
	H.eq(Helpers.normalize_arch("64bit_unknown"), nil)
	H.eq(Helpers.normalize_arch(nil), nil)
	H.eq(Helpers.normalize_arch(42), nil)
end)

-- get_os is cached; to test its parsing we feed it fake uname() results.
local function with_uname(uname, env, fn)
	local saved_uname, saved_cache = uv.os_uname, Helpers._os_cache
	local saved_env = {}
	for k, v in pairs(env or {}) do
		saved_env[k] = vim.env[k]
		vim.env[k] = v
	end
	uv.os_uname = function() return uname end
	Helpers._os_cache = nil
	local ok, err = pcall(fn)
	uv.os_uname = saved_uname
	Helpers._os_cache = saved_cache
	for k, _ in pairs(env or {}) do vim.env[k] = saved_env[k] end
	if not ok then error(err, 0) end
end

H.test("get_os: uname -> (os, arch, host_arch) for every supported host type", function()
	local cases = {
		-- sysname, machine, release, version, expected os, arch, host_arch
		{ "Linux", "x86_64", "6.1.0", "", "Linux", "x86_64", "x86_64" },
		{ "Linux", "aarch64", "6.1.0", "", "Linux", "arm64", "arm64" },
		{ "Linux", "i686", "6.1.0", "", "Linux", "x86", "x86" },
		{ "Linux", "riscv64", "6.1.0", "", "Linux", "riscv64", "riscv64" },
		{ "Linux", "ppc64le", "6.1.0", "", "Linux", "ppc64le", "ppc64le" },
		{ "Linux", "armv7l", "6.1.0", "", "Linux", "arm", "arm" },
		{ "Darwin", "arm64", "23.0.0", "", "Mac", "arm64", "arm64" },
		{ "Darwin", "x86_64", "23.0.0", "Darwin Kernel Version 23.0.0: RELEASE_X86_64", "Mac", "x86_64", "x86_64" },
		-- Rosetta: x64 Neovim on Apple Silicon -> host is really arm64
		{ "Darwin", "x86_64", "23.0.0", "Darwin Kernel Version 23.0.0: RELEASE_ARM64_T6000", "Mac", "x86_64", "arm64" },
		{ "Windows_NT", "AMD64", "10.0", "", "Windows", "x86_64", "x86_64" },
		{ "Windows_NT", "x86", "10.0", "", "Windows", "x86", "x86" },
		{ "Windows_NT", "ARM64", "10.0", "", "Windows", "arm64", "arm64" },
		{ "FreeBSD", "amd64", "14.0", "", "BSD", "x86_64", "x86_64" },
		{ "OpenBSD", "arm64", "7.4", "", "BSD", "arm64", "arm64" },
		{ "NetBSD", "amd64", "10", "", "BSD", "x86_64", "x86_64" },
	}
	for _, c in ipairs(cases) do
		with_uname({ sysname = c[1], machine = c[2], release = c[3], version = c[4] }, nil, function()
			local os_name, arch, info = Helpers.get_os()
			local label = c[1] .. "/" .. c[2] .. " " .. c[4]
			H.eq(os_name, c[5], label .. " os")
			H.eq(arch, c[6], label .. " arch")
			H.eq(info.host_arch, c[7], label .. " host_arch")
		end)
	end
end)

H.test("get_os: Windows-on-ARM running an x64 Neovim reports host_arch arm64", function()
	with_uname({ sysname = "Windows_NT", machine = "AMD64", release = "10", version = "" },
		{ PROCESSOR_IDENTIFIER = "ARMv8 (64-bit) Family 8 Model 1 Revision 201" }, function()
			local _, arch, info = Helpers.get_os()
			H.eq(arch, "x86_64")
			H.eq(info.host_arch, "arm64")
			H.eq(Helpers.get_platform().arch, "arm64")
		end)
end)

H.test("get_os: WSL is detected from the kernel release", function()
	with_uname({ sysname = "Linux", machine = "x86_64", release = "5.15.90.1-microsoft-standard-WSL2", version = "" }, nil, function()
		local _, _, info = Helpers.get_os()
		H.ok(info.is_wsl, "WSL not detected")
	end)
	with_uname({ sysname = "Linux", machine = "x86_64", release = "6.1.0-generic", version = "" }, nil, function()
		H.nok(select(3, Helpers.get_os()).is_wsl, "false WSL positive")
	end)
end)

H.test("get_os: unknown machine/os never crash and yield a nil platform arch", function()
	with_uname({ sysname = "Plan9", machine = "weirdcpu", release = "", version = "" }, nil, function()
		local p = Helpers.get_platform()
		H.eq(p.arch, nil)
		H.nok(p.is_win or p.is_mac or p.is_linux or p.is_bsd)
	end)
end)

H.test("get_platform: flags, exe suffix, overrides", function()
	local cases = {
		{ { os = "Windows", arch = "AMD64" }, { is_win = true, exe = ".exe", arch = "x86_64" } },
		{ { os = "Mac", arch = "aarch64" }, { is_mac = true, exe = "", arch = "arm64" } },
		{ { os = "Linux", arch = "x86_64", libc = "musl" }, { is_linux = true, libc = "musl", arch = "x86_64" } },
		{ { os = "BSD", arch = "amd64", bsd = "openbsd" }, { is_bsd = true, bsd = "openbsd", arch = "x86_64" } },
	}
	for _, c in ipairs(cases) do
		local p = Helpers.get_platform(c[1])
		for k, v in pairs(c[2]) do H.eq(p[k], v, vim.inspect(c[1]) .. " ." .. k) end
	end
	H.eq(Helpers.get_platform({ os = "Linux", arch = "x86_64", libc = "glibc" }).libc, "glibc")
	H.eq(Helpers.get_platform({ os = "Mac", arch = "arm64" }).libc, nil, "libc only applies to Linux")
	H.ok(Helpers.get_platform({ os = "Linux", arch = "x86_64" }).libc ~= nil, "linux libc should be auto-detected")
end)

H.test("detect_libc: musl vs glibc from the loader files present", function()
	local function root_with(files)
		local r = H.tmpdir("libc")
		for _, f in ipairs(files) do H.write(r .. f, "") end
		return r
	end
	H.eq(Helpers.detect_libc(root_with({ "/lib/ld-musl-x86_64.so.1" })), "musl", "alpine")
	H.eq(Helpers.detect_libc(root_with({ "/lib/ld-musl-aarch64.so.1" })), "musl", "alpine arm64")
	H.eq(Helpers.detect_libc(root_with({ "/lib64/ld-linux-x86-64.so.2" })), "glibc", "debian x86_64")
	H.eq(Helpers.detect_libc(root_with({ "/lib/ld-linux-aarch64.so.1" })), "glibc", "debian arm64")
	H.eq(Helpers.detect_libc(root_with({ "/lib/x86_64-linux-gnu/libc.so.6" })), "glibc", "multiarch")
	H.eq(Helpers.detect_libc(root_with({ "/lib/ld-musl-x86_64.so.1", "/lib64/ld-linux-x86-64.so.2" })), "glibc",
		"glibc distro that also has musl installed must stay glibc")
	H.eq(Helpers.detect_libc(root_with({})), "glibc", "no evidence defaults to glibc")
end)

-- ---------------------------------------------------------------------------
-- SYS global / OS-dependent switches
-- ---------------------------------------------------------------------------
H.test("is_windows_host honours the SYS global, and survives it being absent", function()
	_G.SYS = nil
	H.eq(Helpers.is_windows_host(), Helpers.get_os() == "Windows")
	_G.SYS = { is_win = true }
	H.eq(Helpers.is_windows_host(), true)
	H.eq(Helpers.path_sep(), ";")
	_G.SYS = { is_win = false }
	H.eq(Helpers.is_windows_host(), false)
	H.eq(Helpers.path_sep(), ":")
	_G.SYS = {} -- present but is_win unset: fall back to get_os()
	H.eq(Helpers.is_windows_host(), Helpers.get_os() == "Windows")
end)

H.test("is_valid_filename: Windows rules only apply on Windows hosts", function()
	_G.SYS = { is_win = false }
	for _, n in ipairs({ "a<b", "con", "trailing.", "x:y", "ok.txt", "a b" }) do
		H.eq((Helpers.is_valid_filename(n)), true, "unix " .. n)
	end
	for _, n in ipairs({ "", ".", "..", "a/b", "a\0b" }) do
		H.eq((Helpers.is_valid_filename(n)), false, "unix invalid " .. vim.inspect(n))
	end
	_G.SYS = { is_win = true }
	for _, n in ipairs({ "a<b", "CON", "con.txt", "nul", "com1", "lpt9", "trailing.", "trailing ", "x:y", 'q"q', "a|b", "a?b", "a*b", "a\\b" }) do
		H.eq((Helpers.is_valid_filename(n)), false, "windows " .. n)
	end
	for _, n in ipairs({ "ok.txt", "com10", "console", "a b" }) do
		H.eq((Helpers.is_valid_filename(n)), true, "windows valid " .. n)
	end
end)

-- ---------------------------------------------------------------------------
-- PATH handling
-- ---------------------------------------------------------------------------
H.test("path_has: separators, trailing slashes, empty entries, case rules", function()
	H.ok(Helpers.path_has("/a:/b:/c", "/b", { sep = ":", case_insensitive = false }))
	H.ok(Helpers.path_has("/a:/b/:/c", "/b", { sep = ":", case_insensitive = false }), "trailing slash entry")
	H.ok(Helpers.path_has("/a:/b:/c", "/b/", { sep = ":", case_insensitive = false }), "trailing slash query")
	H.nok(Helpers.path_has("/a:/bb:/c", "/b", { sep = ":", case_insensitive = false }), "prefix is not a match")
	H.nok(Helpers.path_has("/a::/c", "", { sep = ":", case_insensitive = false }), "empty dir")
	H.nok(Helpers.path_has("/a:/B", "/b", { sep = ":", case_insensitive = false }), "unix is case-sensitive")
	H.ok(Helpers.path_has("C:/Foo;D:/bar", "c:/foo", { sep = ";", case_insensitive = true }), "windows is case-insensitive")
	H.ok(Helpers.path_has("C:/Foo/;D:/bar", "C:/foo", { sep = ";", case_insensitive = true }))
	H.nok(Helpers.path_has("", "/a", { sep = ":" }))
	H.nok(Helpers.path_has(nil, "/a", { sep = ":" }))
end)

H.test("ensure_on_path: prepends once, is idempotent, keeps the rest intact", function()
	vim.env.PATH = "/x:/y"
	H.eq(Helpers.ensure_on_path("/z"), true)
	H.eq(vim.env.PATH, "/z:/x:/y")
	H.eq(Helpers.ensure_on_path("/z"), false)
	H.eq(Helpers.ensure_on_path("/y/"), false, "already present (trailing slash)")
	H.eq(vim.env.PATH, "/z:/x:/y")
	vim.env.PATH = ""
	H.eq(Helpers.ensure_on_path("/only"), true)
	H.eq(vim.env.PATH, "/only", "no dangling separator on empty PATH")
end)

H.test("ensure_on_path: Windows semantics (';' separator, case-insensitive)", function()
	_G.SYS = { is_win = true }
	vim.env.PATH = "C:/Windows;C:/Tools"
	H.eq(Helpers.ensure_on_path("c:/tools"), false)
	H.eq(Helpers.ensure_on_path("D:/bin"), true)
	H.eq(vim.env.PATH, "D:/bin;C:/Windows;C:/Tools")
end)

H.unix("env_prepend_path: returns a single PATH key built from the inherited value", function()
	vim.env.PATH = "/a:/b"
	local env = Helpers.env_prepend_path("/n/bin")
	H.eq(env, { PATH = "/n/bin:/a:/b" })
end)

-- ---------------------------------------------------------------------------
-- Filesystem
-- ---------------------------------------------------------------------------
H.test("norm_path / join_path", function()
	H.eq(Helpers.norm_path(""), "")
	H.eq(Helpers.norm_path(nil), "")
	H.eq(Helpers.norm_path("/"), "/")
	H.eq(Helpers.norm_path("//"), "/")
	H.eq(Helpers.norm_path("/a/b/"), "/a/b")
	H.eq(Helpers.norm_path("C:"), "C:/")
	H.eq(Helpers.norm_path("C:/"), "C:/")
	H.eq(Helpers.join_path("/a", "b", "c"), "/a/b/c")
	H.eq(Helpers.join_path("/a", "", nil, "c"), "/a/c")
	H.eq(Helpers.join_path(), "")
	H.eq(Helpers.join_path("/a/", "/b"), "/a/b")
end)

H.test("mkdir_p: nested, idempotent, refuses to clobber a file, refuses roots", function()
	local d = H.tmpdir("mk")
	H.eq((Helpers.mkdir_p(d .. "/a/b/c")), true)
	H.ok(Helpers.is_dir(d .. "/a/b/c"))
	H.eq((Helpers.mkdir_p(d .. "/a/b/c")), true, "idempotent")
	H.write(d .. "/file", "x")
	local ok = Helpers.mkdir_p(d .. "/file/sub")
	H.eq(ok, false, "cannot mkdir below a regular file")
	H.eq((Helpers.mkdir_p("")), false)
end)

H.test("rm_rf: removes trees, never follows symlinks, refuses filesystem roots", function()
	local d = H.tmpdir("rm")
	H.write(d .. "/t/a/b/c.txt", "x")
	H.write(d .. "/t/a/d.txt", "y")
	H.eq((Helpers.rm_rf(d .. "/t")), true)
	H.nok(H.exists(d .. "/t"))
	H.eq((Helpers.rm_rf(d .. "/does-not-exist")), true, "missing path is success")
	H.eq((Helpers.rm_rf("/")), false, "root")
	H.eq((Helpers.rm_rf("C:/")), false, "drive root")
	H.eq((Helpers.rm_rf("//server/share")), false, "UNC share root")
	H.eq((Helpers.rm_rf("")), false)
end)

H.unix("rm_rf: a symlinked directory is unlinked, its target survives", function()
	local d = H.tmpdir("rmln")
	H.write(d .. "/target/keep.txt", "keep")
	uv.fs_symlink(d .. "/target", d .. "/link")
	H.eq((Helpers.rm_rf(d .. "/link")), true)
	H.nok(H.exists(d .. "/link"))
	H.eq(H.read(d .. "/target/keep.txt"), "keep")
end)

H.unix("rm_rf: read-only files and read-only directories (e.g. .git objects)", function()
	local d = H.tmpdir("rmro")
	H.write(d .. "/t/ro.txt", "x", 292) -- 0444
	H.write(d .. "/t/sub/ro2.txt", "x", 292)
	uv.fs_chmod(d .. "/t/sub", 365) -- 0555
	uv.fs_chmod(d .. "/t", 365)
	H.eq((Helpers.rm_rf(d .. "/t")), true)
	H.nok(H.exists(d .. "/t"))
end)

H.unix("is_regular_file / is_executable_file", function()
	local d = H.tmpdir("exe")
	local plain = H.write(d .. "/plain", "data", 420)
	local exe = H.write(d .. "/exe", "#!/bin/sh\n", 493)
	local empty = H.write(d .. "/empty", "", 493)
	H.ok(Helpers.is_regular_file(plain))
	H.nok(Helpers.is_regular_file(d))
	H.nok(Helpers.is_regular_file(d .. "/missing"))
	H.nok(Helpers.is_regular_file(nil))
	H.nok(Helpers.is_executable_file(plain), "no exec bit")
	H.ok(Helpers.is_executable_file(exe))
	H.nok(Helpers.is_executable_file(empty), "zero-byte file is never a valid binary")
	H.nok(Helpers.is_executable_file(d), "directory")
	H.nok(Helpers.is_executable_file(""), "empty path")
	H.nok(Helpers.is_executable_file(nil))
	uv.fs_symlink(exe, d .. "/exe-link")
	H.ok(Helpers.is_executable_file(d .. "/exe-link"), "symlink to executable")
end)

H.test("find_in_tree: direct, bin/, nested, depth limit, hidden dirs, symlink loops", function()
	local d = H.tmpdir("find")
	H.write(d .. "/direct/tool", "x")
	H.eq(Helpers.find_in_tree(d .. "/direct", "tool"), d .. "/direct/tool")
	H.write(d .. "/inbin/bin/tool", "x")
	H.eq(Helpers.find_in_tree(d .. "/inbin", "tool"), d .. "/inbin/bin/tool")
	H.write(d .. "/nested/a/b/c/tool", "x")
	H.eq(Helpers.find_in_tree(d .. "/nested", "tool"), d .. "/nested/a/b/c/tool")
	H.eq(Helpers.find_in_tree(d .. "/nested", "other"), nil)
	H.eq(Helpers.find_in_tree(d .. "/missing-dir", "tool"), nil)
	-- depth limit: 8 levels is found, 12 is not
	H.write(d .. "/deep8/1/2/3/4/5/6/7/tool", "x")
	H.ok(Helpers.find_in_tree(d .. "/deep8", "tool"), "depth 8 should be found")
	H.write(d .. "/deep12/1/2/3/4/5/6/7/8/9/10/11/tool", "x")
	H.eq(Helpers.find_in_tree(d .. "/deep12", "tool"), nil, "beyond the depth limit")
	-- hidden directories are skipped
	H.write(d .. "/hidden/.git/tool", "x")
	H.eq(Helpers.find_in_tree(d .. "/hidden", "tool"), nil)
	-- a directory called like the target is not a match
	vim.fn.mkdir(d .. "/dirname/tool", "p")
	H.eq(Helpers.find_in_tree(d .. "/dirname", "tool"), nil)
end)

H.unix("find_in_tree: does not recurse through symlinks (no infinite loops)", function()
	local d = H.tmpdir("findloop")
	vim.fn.mkdir(d .. "/a", "p")
	uv.fs_symlink(d, d .. "/a/loop")
	H.eq(Helpers.find_in_tree(d, "nothing-here"), nil)
end)

H.test("find_single_subdir: unwraps exactly one top-level directory", function()
	local d = H.tmpdir("single")
	H.write(d .. "/one/top-level/x", "x")
	H.eq(Helpers.find_single_subdir(d .. "/one"), d .. "/one/top-level")
	H.write(d .. "/two/a/x", "x")
	H.write(d .. "/two/b/x", "x")
	H.eq(Helpers.find_single_subdir(d .. "/two"), d .. "/two", "two dirs")
	H.write(d .. "/mixed/dir/x", "x")
	H.write(d .. "/mixed/file", "x")
	H.eq(Helpers.find_single_subdir(d .. "/mixed"), d .. "/mixed", "dir + file")
	H.write(d .. "/hid/.hidden/x", "x")
	H.write(d .. "/hid/real/x", "x")
	H.eq(Helpers.find_single_subdir(d .. "/hid"), d .. "/hid/real", "dot-entries ignored")
	H.eq(Helpers.find_single_subdir(d .. "/nope"), d .. "/nope", "missing dir")
end)

H.test("move_tree: moves a tree, replaces an existing destination, creates parents", function()
	local d = H.tmpdir("mv")
	H.write(d .. "/src/bin/tool", "new")
	H.write(d .. "/src/lib/x/y.txt", "y")
	H.write(d .. "/dst/stale.txt", "stale")
	H.eq((Helpers.move_tree(d .. "/src", d .. "/dst")), true)
	H.eq(H.read(d .. "/dst/bin/tool"), "new")
	H.eq(H.read(d .. "/dst/lib/x/y.txt"), "y")
	H.nok(H.exists(d .. "/dst/stale.txt"), "stale content from the previous install must be gone")
	H.nok(H.exists(d .. "/src"), "source consumed")
	H.write(d .. "/src2/f", "f")
	H.eq((Helpers.move_tree(d .. "/src2", d .. "/new/parent/dst")), true)
	H.eq(H.read(d .. "/new/parent/dst/f"), "f")
end)

H.unix("move_tree: symlinks stay symlinks and relative targets still resolve (node's bin/npm)", function()
	local d = H.tmpdir("mvln")
	H.write(d .. "/src/lib/node_modules/npm/bin/npm-cli.js", "console.log(1)")
	vim.fn.mkdir(d .. "/src/bin", "p")
	uv.fs_symlink("../lib/node_modules/npm/bin/npm-cli.js", d .. "/src/bin/npm")
	H.eq((Helpers.move_tree(d .. "/src", d .. "/dst")), true)
	local lst = uv.fs_lstat(d .. "/dst/bin/npm")
	H.eq(lst.type, "link", "must remain a symlink")
	H.eq(H.read(d .. "/dst/bin/npm"), "console.log(1)", "relative link must still resolve after the move")
end)

H.unix("move_tree: merge-move fallback (when rename is impossible) keeps symlinks and contents", function()
	-- Force the fallback by making the destination's parent a different path than a plain rename can handle:
	-- we call the merge path via a pre-existing *file* destination being replaced.
	local d = H.tmpdir("mvmerge")
	H.write(d .. "/src/a/b.txt", "b")
	vim.fn.mkdir(d .. "/src/bin", "p")
	uv.fs_symlink("../a/b.txt", d .. "/src/bin/link")
	H.write(d .. "/dst", "i am a file in the way")
	H.eq((Helpers.move_tree(d .. "/src", d .. "/dst")), true)
	H.eq(H.read(d .. "/dst/a/b.txt"), "b")
	H.eq(uv.fs_lstat(d .. "/dst/bin/link").type, "link")
end)

-- ---------------------------------------------------------------------------
-- Process helpers
-- ---------------------------------------------------------------------------
H.unix("verify_binary: success, wrong output, nonzero exit, unexecutable file", function()
	local d = H.tmpdir("verify")
	local good = H.fake_exe(d .. "/good", "echo 'Universal Ctags 6.1.0'")
	local bad = H.fake_exe(d .. "/bad", "echo boom >&2; exit 3")
	local noexec = H.write(d .. "/noexec", "#!/bin/sh\n", 420)
	local ok, detail = H.await(function(cb) Helpers.verify_binary(good, { "--version" }, nil, cb) end)
	H.ok(ok, detail)
	H.has(detail, "Universal Ctags")
	ok = H.await(function(cb) Helpers.verify_binary(good, { "--version" }, { expect = "Universal Ctags" }, cb) end)
	H.ok(ok)
	ok, detail = H.await(function(cb) Helpers.verify_binary(good, { "--version" }, { expect = "Exuberant" }, cb) end)
	H.nok(ok)
	H.has(detail, "unexpected output")
	ok, detail = H.await(function(cb) Helpers.verify_binary(bad, { "--version" }, nil, cb) end)
	H.nok(ok)
	H.has(detail, "exit 3")
	H.has(detail, "boom")
	ok, detail = H.await(function(cb) Helpers.verify_binary(noexec, {}, nil, cb) end)
	H.nok(ok)
	ok, detail = H.await(function(cb) Helpers.verify_binary(d .. "/missing", {}, nil, cb) end)
	H.nok(ok)
	H.has(detail, "cannot execute")
end)

H.unix("find_python: skips broken interpreters, prefers python3 on unix, caches", function()
	local d = H.tmpdir("py")
	vim.env.PATH = d
	H.eq(Helpers.find_python({ fresh = true }), nil, "nothing on PATH")
	H.fake_exe(d .. "/python3", "exit 9") -- broken stub
	H.eq(Helpers.find_python({ fresh = true }), nil, "broken python3 only")
	H.fake_exe(d .. "/python", "printf ok")
	H.eq(Helpers.find_python({ fresh = true }), d .. "/python", "falls back to a working `python`")
	H.fake_exe(d .. "/python3", "printf ok")
	H.eq(Helpers.find_python({ fresh = true }), d .. "/python3", "python3 preferred")
	H.eq(Helpers.find_python({ candidates = { "python" } }), d .. "/python", "custom candidate list")
end)

H.unix("find_python: the Windows Store stub (…\\WindowsApps\\python.exe) is ignored", function()
	local d = H.tmpdir("py") .. "/Microsoft/WindowsApps"
	H.fake_exe(d .. "/python", "printf ok")
	vim.env.PATH = d
	_G.SYS = { is_win = true }
	H.eq(Helpers.find_python({ fresh = true, candidates = { "python" } }), nil)
	_G.SYS = { is_win = false }
	H.eq(Helpers.find_python({ fresh = true, candidates = { "python" } }), d .. "/python", "same file is fine elsewhere")
end)

H.unix("find_c_compiler: verifies candidates, honours per-OS order, `cl` is not probed", function()
	local d = H.tmpdir("cc")
	vim.env.PATH = d
	H.eq(Helpers.find_c_compiler({ os = "Linux" }), nil, "no compiler")
	H.fake_exe(d .. "/cc", "exit 1") -- e.g. macOS shim without Command Line Tools
	H.eq(Helpers.find_c_compiler({ os = "Mac" }), nil, "broken cc rejected")
	H.fake_exe(d .. "/gcc", "echo gcc")
	local exe, name = Helpers.find_c_compiler({ os = "Linux" })
	H.eq(name, "gcc", "falls through to the next working candidate")
	H.eq(exe, d .. "/gcc")
	H.fake_exe(d .. "/cc", "echo cc")
	H.eq(select(2, Helpers.find_c_compiler({ os = "Linux" })), "cc", "unix order: cc first")
	H.eq(select(2, Helpers.find_c_compiler({ os = "Windows" })), "gcc", "windows order: gcc before cc")
	H.eq(select(2, Helpers.find_c_compiler("Linux")), "cc", "accepts a bare OS name")
	local only_cl = H.tmpdir("cl")
	vim.env.PATH = only_cl
	H.fake_exe(only_cl .. "/cl", "exit 2") -- real cl.exe returns non-zero when run bare
	H.eq(select(2, Helpers.find_c_compiler({ os = "Windows" })), "cl")
	H.eq(Helpers.find_c_compiler({ os = "Linux" }, { verify = false, candidates = { "cl" } }) ~= nil, true)
end)

-- ---------------------------------------------------------------------------
-- Misc library functions (pre-existing behaviour, pinned)
-- ---------------------------------------------------------------------------
H.test("split / substitute / replace_char / contains / index_of / in_list / is_list", function()
	H.eq(Helpers.split(nil), {})
	H.eq(Helpers.split("a,b,,c", ","), { "a", "b", "", "c" })
	H.eq(Helpers.split("a  b\tc"), { "a", "b", "c" })
	H.eq(Helpers.split("abc", ""), { "a", "b", "c" })
	H.eq(Helpers.split("a::b::c", "::"), { "a", "b", "c" })
	H.eq(Helpers.split("a.b", "."), { "a", "b" }, "separator is literal, not a pattern")
	H.eq(Helpers.substitute("aXbXc", "X", "-", "g"), "a-b-c")
	H.eq(Helpers.substitute("aXbXc", "X", "-"), "a-bXc")
	H.eq(Helpers.substitute("abc", "", "-"), "abc")
	H.eq(Helpers.replace_char("a b:c", " :", "_", "g"), "a_b_c")
	H.eq(Helpers.replace_char("héllo wörld", "éö", "?", "g"), "h?llo w?rld", "multibyte chars are single units")
	H.ok(Helpers.contains("hello.world", "o.w"), "plain substring, not a pattern")
	H.nok(Helpers.contains("hello", "xyz"))
	H.nok(Helpers.contains(nil, "x"))
	H.eq(Helpers.index_of({ "a", "b" }, "b"), 2)
	H.eq(Helpers.index_of({ "a" }, "z"), nil)
	H.ok(Helpers.in_list("a", { "a" }))
	H.ok(Helpers.is_list({ 1, 2, 3 }))
	H.ok(Helpers.is_list({}))
	H.nok(Helpers.is_list({ a = 1 }))
	H.nok(Helpers.is_list("x"))
end)

H.test("with_job_progress: done() reports through vim.notify, errors in start_fn are caught", function()
	Helpers.with_job_progress("T", function(done) done("finished ok", vim.log.levels.INFO) end)
	H.wait_for(function() return H.notified("finished ok") ~= nil end, 3000, "done() message never arrived")
	Helpers.with_job_progress("Boom", function() error("kaput") end)
	H.wait_for(function() return H.notified("Boom failed") ~= nil end, 3000, "start_fn error not reported")
	H.has(H.notified("Boom failed").msg, "kaput")
end)

H.test("_filter_tiers keeps only the named tiers", function()
	local tiers = { { name = "a" }, { name = "b" }, { name = "c" } }
	H.eq(#Helpers._filter_tiers(tiers, nil), 3)
	H.eq(#Helpers._filter_tiers(tiers, { "a", "c" }), 2)
	H.eq(#Helpers._filter_tiers(tiers, { "zzz" }), 0)
end)
