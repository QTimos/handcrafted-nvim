local helpers = require("helpers")

local M = {}

local IMAGEMAGICK_REPOS = {
	"ImageMagick/ImageMagick",
	"ImageMagick/Dependencies",
}
local function has_imagemagick(bin_dir)
	local local_magick = helpers.join_path(bin_dir, "magick" .. (helpers.is_windows_host() and ".exe" or ""))
	return vim.fn.executable("magick") == 1
		or vim.fn.executable("convert") == 1
		or helpers.is_executable_file(local_magick)
		or helpers.is_executable_file(helpers.join_path(bin_dir, "magick"))
end
function M.imagemagick_asset_ranker(p)
	if not p or p.is_win then
		return nil, "Unsupported platform for ImageMagick bootstrap"
	end
	local arch = p.arch
	if arch ~= "x86_64" and arch ~= "arm64" then
		return nil, string.format("Unsupported architecture for ImageMagick bootstrap: %s", tostring(arch or p.raw_arch))
	end
	local function arch_matches(lower)
		if arch == "x86_64" then
			return lower:find("x86_64", 1, true) ~= nil or lower:find("amd64", 1, true) ~= nil
		end
		return lower:find("arm64", 1, true) ~= nil or lower:find("aarch64", 1, true) ~= nil
	end
	if p.is_linux then
		return function(name)
			if type(name) ~= "string" then return nil end
			local lower = name:lower()
			if not lower:match("%.appimage$") or not arch_matches(lower) then
				return nil
			end
			if arch == "x86_64" then
				return lower:find("gcc", 1, true) and 1 or 2
			end
			return 1
		end
	end
	if p.is_mac or p.is_bsd then
		return function(name)
			if type(name) ~= "string" then return nil end
			local lower = name:lower()
			local is_archive = lower:match("%.tar%.gz$")
				or lower:match("%.tgz$")
				or lower:match("%.tar%.xz$")
				or lower:match("%.txz$")
				or lower:match("%.tar%.bz2$")
				or lower:match("%.zip$")
			if not is_archive or not arch_matches(lower) then
				return nil
			end
			local os_match = false
			if p.is_mac then
				os_match = lower:find("macos", 1, true) ~= nil
					or lower:find("darwin", 1, true) ~= nil
					or lower:find("apple", 1, true) ~= nil
			elseif p.is_bsd then
				os_match = lower:find("bsd", 1, true) ~= nil
					or (p.bsd and lower:find(p.bsd, 1, true) ~= nil)
			end
			if not os_match then
				return nil
			end
			return lower:find("static", 1, true) and 1 or 2
		end
	end
	return nil, string.format("Unsupported OS for ImageMagick bootstrap: %s", tostring(p.os))
end
local function notify_pkg_fallback(plat)
	local p = plat or helpers.get_platform()
	local guide = helpers.manual_install_guide("imagemagick", p)
	vim.notify("[Bootstrap] ImageMagick not found (needed for non-PNG images).\n" .. guide, vim.log.levels.WARN)
end
local function install_from_github(plat, bin_dir, rank_asset)
	local local_magick = helpers.join_path(bin_dir, "magick")
	local stage_dir = helpers.join_path(vim.fn.stdpath("cache"), "_magick_stage")
	local guide = helpers.manual_install_guide("imagemagick", plat)
	helpers.with_job_progress("[Bootstrap] ImageMagick", function(done)
		helpers.github_find_asset({
			repos = IMAGEMAGICK_REPOS,
			latest = true,
			rank = rank_asset,
		}, function(asset, find_err)
			local url = asset and asset.browser_download_url
			if not url and plat.is_linux and plat.arch == "x86_64" then
				url = "https://github.com/ImageMagick/ImageMagick/releases/download/7.1.2-35/ImageMagick-7.1.2-35-gcc-x86_64.AppImage"
			end
			if not url then
				return done("[Bootstrap] ImageMagick release asset unavailable: " .. tostring(find_err) .. "\n" .. guide, vim.log.levels.WARN)
			end
			local function finalize_binary(candidate_exe, cleanup_dir)
				pcall(vim.uv.fs_chmod, candidate_exe, 493) -- 0755
				helpers.verify_binary(candidate_exe, { "--version" }, { expect = "ImageMagick" }, function(ok, ver_err)
					if ok then
						done("[Bootstrap] ImageMagick installed successfully!")
					else
						if cleanup_dir then
							helpers.rm_rf(cleanup_dir)
						end
						helpers.rm_rf(local_magick)
						done("[Bootstrap] ImageMagick binary unusable (" .. tostring(ver_err) .. ").\n" .. guide, vim.log.levels.WARN)
					end
				end)
			end
			if plat.is_linux and (asset and asset.name or url):lower():match("%.appimage$") then
				helpers.download_from_url(url, { outpath = local_magick, timeout = 60000 }, function(dl_err)
					if dl_err then
						return done("[Bootstrap] ImageMagick download failed: " .. tostring(dl_err) .. "\n" .. guide, vim.log.levels.ERROR)
					end
					finalize_binary(local_magick, nil)
				end)
				return
			end
			helpers.rm_rf(stage_dir)
			helpers.mkdir_p(stage_dir)
			local dl_name = (asset and asset.name) or "magick_archive.tar.gz"
			local archive_path = helpers.join_path(stage_dir, dl_name)
			local extract_dir = helpers.join_path(stage_dir, "out")
			helpers.mkdir_p(extract_dir)
			helpers.download_from_url(url, { outpath = archive_path, timeout = 120000 }, function(dl_err)
				if dl_err then
					helpers.rm_rf(stage_dir)
					return done("[Bootstrap] ImageMagick download failed: " .. tostring(dl_err) .. "\n" .. guide, vim.log.levels.WARN)
				end
				helpers.extract_archive(archive_path, extract_dir, { timeout = 120000 }, function(ext_err)
					if ext_err then
						helpers.rm_rf(stage_dir)
						return done("[Bootstrap] ImageMagick extract failed: " .. tostring(ext_err) .. "\n" .. guide, vim.log.levels.WARN)
					end
					local extracted_bin = helpers.find_in_tree(extract_dir, "magick")
						or helpers.find_in_tree(extract_dir, "convert")
					if not extracted_bin then
						helpers.rm_rf(stage_dir)
						return done("[Bootstrap] No magick/convert binary found in archive.\n" .. guide, vim.log.levels.WARN)
					end
					local bundle_dir = helpers.join_path(bin_dir, "imagemagick_dist")
					local top_dir = helpers.find_single_subdir(extract_dir)
					helpers.rm_rf(bundle_dir)
					if helpers.move_tree(top_dir, bundle_dir) then
						local bundled_bin = helpers.find_in_tree(bundle_dir, "magick")
							or helpers.find_in_tree(bundle_dir, "convert")
						helpers.rm_rf(stage_dir)
						if bundled_bin then
							pcall(vim.uv.fs_chmod, bundled_bin, 493) -- 0755
							pcall(vim.uv.fs_unlink, local_magick)
							if not vim.uv.fs_symlink(bundled_bin, local_magick) then
								vim.uv.fs_copyfile(bundled_bin, local_magick)
							end
							finalize_binary(local_magick, bundle_dir)
							return
						end
					end
					helpers.rm_rf(bundle_dir)
					pcall(vim.uv.fs_unlink, local_magick)
					local ok_cp, cp_err = vim.uv.fs_copyfile(extracted_bin, local_magick)
					helpers.rm_rf(stage_dir)
					if not ok_cp then
						return done("[Bootstrap] Failed to place ImageMagick binary: " .. tostring(cp_err) .. "\n" .. guide, vim.log.levels.WARN)
					end
					finalize_binary(local_magick, nil)
				end)
			end)
		end)
	end)
end
local function ensure_imagemagick(bin_dir)
	if has_imagemagick(bin_dir) then
		return true
	end
	local plat = helpers.get_platform()
	local rank_asset = M.imagemagick_asset_ranker(plat)
	if not rank_asset then
		notify_pkg_fallback(plat)
		return false
	end
	if plat.is_mac and vim.fn.executable("brew") == 1 then
		helpers.with_job_progress("[Bootstrap] ImageMagick (brew)", function(done)
			local ok_sp, sp_err = pcall(vim.system, { "brew", "install", "imagemagick" }, { ---@diagnostic disable-line: unused-local
				text = true,
				timeout = 300000,
			}, vim.schedule_wrap(function(res)
				if res.code == 0 and has_imagemagick(bin_dir) then
					return done("[Bootstrap] ImageMagick installed via Homebrew!")
				end
				done(nil)
				install_from_github(plat, bin_dir, rank_asset)
			end))
			if not ok_sp then
				done(nil)
				install_from_github(plat, bin_dir, rank_asset)
			end
		end)
		return false
	end
	install_from_github(plat, bin_dir, rank_asset)
	return false
end
function M.setup()
	if helpers.is_windows_host() then
		return
	end
	local bin_dir = helpers.get_bin_dir()
	helpers.ensure_on_path(bin_dir)
	vim.schedule(function()
		ensure_imagemagick(bin_dir)
	end)
	local is_kitty = vim.env.KITTY_WINDOW_ID ~= nil or (vim.env.TERM or ""):lower():find("kitty") ~= nil
	if not is_kitty then
		return
	end
	local ns = vim.api.nvim_create_namespace("load_image_kitty")
	local uv = vim.uv or vim.loop
	local function write(data)
		if not data or data == "" then return end
		vim.fn.chansend(2, data)
	end
	local image_ids = {}
	local next_id = 1
	local transmitted = {}
	local pending_downloads = {}
	local cache_dir = helpers.join_path(vim.fn.stdpath("cache"), "markdown_images")
	helpers.mkdir_p(cache_dir)
	local function ensure_hl(id)
		local name = "KittyImg" .. id
		if vim.fn.hlexists(name) == 0 then
			local r = math.floor(id / 65536) % 256
			local g = math.floor(id / 256) % 256
			local b = id % 256
			vim.api.nvim_set_hl(0, name, {
				fg = string.format("#%02x%02x%02x", r, g, b),
				bg = "NONE",
			})
		end
		return name
	end
	local function fetch_remote_image(url, on_ready)
		if not url or url == "" then return nil end
		local clean_url = url:match("^([^?#]+)") or url
		local ext = clean_url:match("%.([%w]+)$")
		if not ext or #ext > 4 then ext = "png" end
		local hash = vim.fn.sha256(url)
		local local_path = helpers.join_path(cache_dir, string.format("%s.%s", hash, ext))
		if helpers.is_regular_file(local_path) then
			return local_path
		end
		if not pending_downloads[url] then
			pending_downloads[url] = true
			helpers.download_from_url(url, {
				outpath = local_path,
				timeout = 30000,
				allow_loopback_http = helpers.allow_loopback_http,
			}, function(err)
				pending_downloads[url] = nil
				if err then
					vim.notify("[load_image_kitty] Failed to download image: " .. tostring(err), vim.log.levels.WARN)
					return
				end
				if helpers.is_regular_file(local_path) and on_ready then
					vim.schedule(on_ready)
				end
			end)
		end
		return nil
	end
	local function prepare_image(path)
		local ext = path:sub(-4):lower()
		if ext == ".png" then return path end
		local tmp_path = helpers.join_path(cache_dir, "converted_" .. vim.fn.sha256(path) .. ".png")
		if not helpers.is_regular_file(tmp_path) then
			local magick = vim.fn.executable("magick") == 1 and "magick"
				or (vim.fn.executable("convert") == 1 and "convert" or nil)
			if magick then
				vim.fn.system({ magick, path, tmp_path })
			else
				return nil
			end
		end
		return tmp_path
	end
	local ROWCOL_DIACRITICS = {
		0x0305, 0x030D, 0x030E, 0x0310, 0x0312, 0x033D, 0x033E, 0x033F, 0x0346, 0x034A, 0x034B, 0x034C,
		0x0350, 0x0351, 0x0352, 0x0357, 0x035B, 0x0363, 0x0364, 0x0365, 0x0366, 0x0367, 0x0368, 0x0369,
		0x036A, 0x036B, 0x036C, 0x036D, 0x036E, 0x036F, 0x0483, 0x0484, 0x0485, 0x0486, 0x0487, 0x0592,
		0x0593, 0x0594, 0x0595, 0x0597, 0x0598, 0x0599, 0x059C, 0x059D, 0x059E, 0x059F, 0x05A0, 0x05A1,
		0x05A8, 0x05A9, 0x05AB, 0x05AC, 0x05AF, 0x05C4, 0x0610, 0x0611, 0x0612, 0x0613, 0x0614, 0x0615,
		0x0616, 0x0617, 0x0657, 0x0658, 0x0659, 0x065A, 0x065B, 0x065D, 0x065E, 0x06D6, 0x06D7, 0x06D8,
		0x06D9, 0x06DA, 0x06DB, 0x06DC, 0x06DF, 0x06E0, 0x06E1, 0x06E2, 0x06E4, 0x06E7, 0x06E8, 0x06EB,
		0x06EC, 0x0730, 0x0732, 0x0733, 0x0735, 0x0736, 0x073A, 0x073D, 0x073F, 0x0740, 0x0741, 0x0743,
		0x0745, 0x0747, 0x0749, 0x074A, 0x07EB, 0x07EC, 0x07ED, 0x07EE, 0x07EF, 0x07F0, 0x07F1, 0x07F3,
		0x0816, 0x0817, 0x0818, 0x0819, 0x081B, 0x081C, 0x081D, 0x081E, 0x081F, 0x0820, 0x0821, 0x0822,
		0x0823, 0x0825, 0x0826, 0x0827, 0x0829, 0x082A, 0x082B, 0x082C, 0x082D, 0x0951, 0x0953, 0x0954,
		0x0F82, 0x0F83, 0x0F86, 0x0F87, 0x135D, 0x135E, 0x135F, 0x17DD, 0x193A, 0x1A17, 0x1A75, 0x1A76,
		0x1A77, 0x1A78, 0x1A79, 0x1A7A, 0x1A7B, 0x1A7C, 0x1B6B, 0x1B6D, 0x1B6E, 0x1B6F, 0x1B70, 0x1B71,
		0x1B72, 0x1B73, 0x1CD0, 0x1CD1, 0x1CD2, 0x1CDA, 0x1CDB, 0x1CE0, 0x1DC0, 0x1DC1, 0x1DC3, 0x1DC4,
		0x1DC5, 0x1DC6, 0x1DC7, 0x1DC8, 0x1DC9, 0x1DCB, 0x1DCC, 0x1DD1, 0x1DD2, 0x1DD3, 0x1DD4, 0x1DD5,
		0x1DD6, 0x1DD7, 0x1DD8, 0x1DD9, 0x1DDA, 0x1DDB, 0x1DDC, 0x1DDD, 0x1DDE, 0x1DDF, 0x1DE0, 0x1DE1,
		0x1DE2, 0x1DE3, 0x1DE4, 0x1DE5, 0x1DE6, 0x1DFE, 0x20D0, 0x20D1, 0x20D4, 0x20D5, 0x20D6, 0x20D7,
		0x20DB, 0x20DC, 0x20E1, 0x20E7, 0x20E9, 0x20F0, 0x2CEF, 0x2CF0, 0x2CF1, 0x2DE0, 0x2DE1, 0x2DE2,
		0x2DE3, 0x2DE4, 0x2DE5, 0x2DE6, 0x2DE7, 0x2DE8, 0x2DE9, 0x2DEA, 0x2DEB, 0x2DEC, 0x2DED, 0x2DEE,
		0x2DEF, 0x2DF0, 0x2DF1, 0x2DF2, 0x2DF3, 0x2DF4, 0x2DF5, 0x2DF6, 0x2DF7, 0x2DF8, 0x2DF9, 0x2DFA,
		0x2DFB, 0x2DFC, 0x2DFD, 0x2DFE, 0x2DFF, 0xA66F, 0xA67C, 0xA67D, 0xA6F0, 0xA6F1, 0xA8E0, 0xA8E1,
		0xA8E2, 0xA8E3, 0xA8E4, 0xA8E5, 0xA8E6, 0xA8E7, 0xA8E8, 0xA8E9, 0xA8EA, 0xA8EB, 0xA8EC, 0xA8ED,
		0xA8EE, 0xA8EF, 0xA8F0, 0xA8F1, 0xAAB0, 0xAAB2, 0xAAB3, 0xAAB7, 0xAAB8, 0xAABE, 0xAABF, 0xAAC1,
		0xFE20, 0xFE21, 0xFE22, 0xFE23, 0xFE24, 0xFE25, 0xFE26, 0x10A0F, 0x10A38, 0x1D185, 0x1D186, 0x1D187,
		0x1D188, 0x1D189, 0x1D1AA, 0x1D1AB, 0x1D1AC, 0x1D1AD, 0x1D242, 0x1D243, 0x1D244,
	}
	local function diacritic(n)
		return vim.fn.nr2char(ROWCOL_DIACRITICS[(n % #ROWCOL_DIACRITICS) + 1], true)
	end
	local PH = "\xF4\x8E\xBB\xAE"
	local function get_image_dimensions(path)
		local f = io.open(path, "rb")
		if not f then return nil, nil end
		local header = f:read(24)
		if not header or #header < 24 then f:close(); return nil, nil end
		if header:sub(2, 4) == "PNG" then
			f:close()
			local w = string.byte(header, 17) * 16777216 + string.byte(header, 18) * 65536 + string.byte(header, 19) * 256 + string.byte(header, 20)
			local h = string.byte(header, 21) * 16777216 + string.byte(header, 22) * 65536 + string.byte(header, 23) * 256 + string.byte(header, 24)
			return w, h
		end
		if string.byte(header, 1) == 0xFF and string.byte(header, 2) == 0xD8 then
			f:seek("set", 2)
			local data = f:read("*a")
			f:close()
			local i = 1
			while i < #data - 8 do
				if string.byte(data, i) ~= 0xFF then
					i = i + 1
				else
					local marker = string.byte(data, i + 1)
					if marker == 0xC0 or marker == 0xC1 or marker == 0xC2 or marker == 0xC3 then
						local h = string.byte(data, i + 5) * 256 + string.byte(data, i + 6)
						local w = string.byte(data, i + 7) * 256 + string.byte(data, i + 8)
						return w, h
					elseif marker == 0xD9 or marker == 0xDA then
						break
					else
						local len = string.byte(data, i + 2) * 256 + string.byte(data, i + 3)
						i = i + 2 + len
					end
				end
			end
			return nil, nil
		end
		f:close()
		return nil, nil
	end
	local function transmit(id, path, cols, rows)
		local key = id .. ":" .. cols .. "x" .. rows
		if transmitted[key] then return end
		local abs_path = helpers.resolve_path(path)
		local b64 = vim.base64.encode(abs_path):gsub("%-", "+"):gsub("_", "/")
		local chunks = {}
		for i = 1, #b64, 4096 do
			table.insert(chunks, b64:sub(i, i + 4095))
		end
		for i, chunk in ipairs(chunks) do
			local ctrl
			if i == 1 then
				ctrl = string.format("a=t,f=100,t=f,i=%d,q=2,U=1,C=1,m=%d", id, (#chunks > 1 and 1 or 0))
			else
				ctrl = string.format("m=%d", (i == #chunks) and 0 or 1)
			end
			write("\x1b_G" .. ctrl .. ";" .. chunk .. "\x1b\\")
			uv.sleep(1)
		end
		transmitted[key] = true
		local control_p = string.format("a=p,i=%d,p=%d,c=%d,r=%d,q=2,U=1,C=1", id, id, cols, rows)
		write("\x1b_G" .. control_p .. "\x1b\\")
	end
	local function refresh(buf)
		if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].filetype ~= "markdown" then return end
		vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
		local win = vim.fn.bufwinid(buf)
		if win == -1 then return end
		local win_info = vim.fn.getwininfo(win)[1]
		if not win_info then return end
		local available_width = win_info.width - win_info.textoff
		local max_cols = math.max(10, available_width - 2)
		local max_rows = 20
		local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
		local total_lines = #lines
		for i, line in ipairs(lines) do
			local target_path = nil
			local local_p = line:match('%-%-%s*LOAD_IMAGE%s*=%s*"([^"]+)"%s*%-%-')
			if local_p then
				if local_p:match("^https?://") then
					target_path = fetch_remote_image(local_p, function()
						pcall(refresh, buf)
					end)
				else
					target_path = helpers.resolve_path(vim.fn.expand(local_p))
				end
			end
			if target_path and helpers.is_regular_file(target_path) then
				local id = image_ids[target_path]
				if not id then
					id = next_id
					next_id = next_id + 1
					image_ids[target_path] = id
				end
				local hl_name = ensure_hl(id)
				local w, h = get_image_dimensions(target_path)
				local cols, rows
				if w and h and w > 0 and h > 0 then
					local aspect = w / h
					rows = math.floor(max_cols / (aspect * 2))
					if rows > max_rows then rows = max_rows end
					cols = math.floor(rows * aspect * 2)
					if cols > max_cols then
						cols = max_cols
						rows = math.floor(cols / (aspect * 2))
					end
				else
					cols = max_cols
					rows = max_rows
				end
				cols, rows = math.max(1, cols), math.max(1, rows)
				local png_path = prepare_image(target_path)
				if png_path and helpers.is_regular_file(png_path) then
					transmit(id, png_path, cols, rows)
					local virt = {}
					for r = 0, rows - 1 do
						local row_d = diacritic(r)
						local cells = {}
						for c = 0, cols - 1 do
							cells[#cells + 1] = PH .. row_d .. diacritic(c)
						end
						virt[#virt + 1] = { { table.concat(cells), hl_name } }
					end
					vim.api.nvim_buf_set_extmark(buf, ns, i - 1, 0, { end_col = #line, conceal = "" })
					local draw_above = (i >= total_lines)
					vim.api.nvim_buf_set_extmark(buf, ns, i - 1, 0, {
						virt_lines = virt,
						virt_lines_above = draw_above,
					})
				end
			end
		end
	end
	local group = vim.api.nvim_create_augroup("LoadImageKitty", { clear = true })
	vim.api.nvim_create_autocmd(
		{ "BufReadPost", "BufEnter", "BufWritePost", "TextChanged", "InsertLeave" },
		{
			group = group,
			pattern = { "*.md", "*.markdown" },
			callback = function(ev)
				vim.schedule(function() pcall(refresh, ev.buf) end)
			end,
		}
	)
end

return M
