-- The platform matrix shared by the offline resolution tests and the live (--online) tests.
local Helpers = require("helpers")
local M = { list = {}, by_label = {} }

local function add(os_name, arch, extra)
	extra = extra or {}
	local label = os_name .. "/" .. arch .. (extra.libc == "musl" and "/musl" or "") .. (extra.bsd and ("/" .. extra.bsd) or "")
	local spec = { label = label, os = os_name, arch = arch, libc = extra.libc, bsd = extra.bsd }
	M.list[#M.list + 1] = spec
	M.by_label[label] = spec
end

for _, a in ipairs({ "x86_64", "arm64", "x86" }) do add("Windows", a) end
for _, a in ipairs({ "x86_64", "arm64" }) do add("Mac", a) end
for _, a in ipairs({ "x86_64", "arm64", "arm", "x86", "ppc64le", "riscv64", "s390x" }) do add("Linux", a, { libc = "glibc" }) end
for _, a in ipairs({ "x86_64", "arm64" }) do add("Linux", a, { libc = "musl" }) end
for _, b in ipairs({ "freebsd", "openbsd", "netbsd" }) do
	for _, a in ipairs({ "x86_64", "arm64" }) do add("BSD", a, { bsd = b }) end
end
add("Solaris", "x86_64")
add("Linux", "mips64", { libc = "glibc" }) -- an arch nobody ships binaries for

--- Platforms every tool is expected to support (a failure there is a real bug, not a gap in upstream).
M.mainstream = { "Windows/x86_64", "Mac/x86_64", "Mac/arm64", "Linux/x86_64" }

---@return Platform
function M.platform(spec)
	return Helpers.get_platform({ os = spec.os, arch = spec.arch, libc = spec.libc, bsd = spec.bsd })
end

return M
