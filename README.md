# handcrafted-nvim

A zero-plugin, modular Neovim configuration built from scratch in Lua (\~7,600+ lines of code). Designed for low-level systems work, custom terminal graphics in Kitty, and high-DPI displays without third-party plugin bloat.

## Architecture & Module Layout

```
~/.config/nvim/
├── init.lua                 # Entry point: initializes SYS, BinDir, modules, and global keymaps
├── bin/                     # External helper binaries (e.g., magick)
├── colors/                  # Optional drop-in colorscheme files (*.lua / *.vim)
├── tests/                   # Test suite for the configuration's Lua modules
└── lua/
    ├── helpers.lua          # Cross-platform filesystem, path, and keymap option utilities
    ├── options.lua          # Core Neovim globals, options, and defaults
    ├── terminal.lua         # Integrated/floating terminal & man/pydoc lookup integration
    ├── file_tree.lua        # Custom tree-style file explorer, built from scratch (no netrw)
    ├── netrw_file_tree.lua  # Netrw-based file explorer configuration and keymaps
    ├── file_preview.lua     # Toggleable file preview window for the file under cursor
    ├── file_skeletons.lua   # Filetype-specific skeleton insertion
    ├── ft_header.lua        # 42-style header insertion and updates
    ├── auto_pairs.lua       # Automatic delimiter pairing
    ├── syntax_highlighting.lua # Syntax and Tree-sitter setup
    ├── lsp.lua              # Language Server Protocol setup and completion mappings
    ├── ctags.lua            # Tag generation and navigation support
    ├── midnight_nexus.lua   # Custom MidnightNexus colorscheme
    ├── status_line.lua      # Custom status line
    ├── md_image_loading.lua # Inline Markdown image rendering via Kitty graphics protocol
    └── cursor_animate.lua   # Optional cursor animation module
```

## Key Features

* **Zero Third-Party Plugins**: Hand-written Lua modules replacing external plugin managers and dependencies.
* **OS & Architecture Awareness**: Detects platform and hardware details at startup (`_G.SYS`: OS, architecture, host architecture, pointer bits, endianness, WSL/Unix flags, and path/extension separators) to adapt paths and tool behavior across Linux, macOS, BSD, and Windows.
* **Kitty Graphics & Media Support**: Parses and renders inline Markdown images directly in Kitty via the Kitty graphics protocol with a local caching pipeline.
* **Built-in Tooling & Documentation**: Integrated floating terminal, `man` page and Python `pydoc` lookups for the word under the cursor, automatic `ctags` workflows, LSP completion, and 42 header/skeleton generators.

## Dependencies & External Tools

While this configuration requires **zero Neovim plugins**, the following system tools and binaries unlock full functionality:

| Tool / Binary | Location / Installation | Used By | Purpose |
| :--- | :--- | :--- | :--- |
| **Neovim** (`0.10+`) | System `PATH` | Core | Native `vim.uv`, `vim.lsp.completion`, and modern Lua APIs |
| **Kitty Terminal** | System `PATH` | `md_image_loading.lua` | Kitty graphics protocol for inline Markdown image rendering |
| **ImageMagick (`magick`)** | `~/.config/nvim/bin/magick` (or `PATH`) | `md_image_loading.lua` | Image conversion, resizing, and cache preparation for Kitty |
| **Universal Ctags (`ctags`)** | System `PATH` / `bin/` | `ctags.lua` | Generating and navigating symbol tags across projects |
| **Tree-sitter CLI / Parsers** | System `PATH` / `bin/` | `syntax_highlighting.lua` | Syntax parser compilation and highlighting |
| **Language Servers (LSP)** | System `PATH` / `bin/` | `lsp.lua` | Diagnostics, hover info, go-to-definition, and omnifunc/LSP completion |
| **`man` & `python3`** | System `PATH` | `init.lua` + `terminal.lua` | Inline terminal documentation lookups (`<Leader>man`, `<Leader>help`) |

## Keybindings Reference

### General & Windows

| Mode | Keymap | Action |
| :--- | :--- | :--- |
| `n` | `<C-h>` / `<C-j>` / `<C-k>` / `<C-l>` | Move focus to left / lower / upper / right window |
| `n` | `<Leader>o` | Close all other windows (`:only`) |
| `n` | `<Leader>q` | Force quit current window (`:q!`) |
| `n`, `v`, `t` | `<Leader>qa` | Force quit all windows (`:qa!`) |
| `n` | `<Leader>sc` | Reload configuration (`:so ~/.config/nvim/init.lua`) |
| `n` | `<CR>` | Toggle fold under cursor (`za`) |
| `n`, `v` | `<Leader>y` | Yank selection/motion to system clipboard (`"+y`) |

### Files, Navigation & Previews

| Mode | Keymap | Action |
| :--- | :--- | :--- |
| `n` | `<Leader>ft` | Open custom tree-style file explorer |
| `n` | `<Leader>bf` | Open `netrw` file explorer with banner |
| `n` | `<Leader>pr` | Toggle file preview window for file under cursor |
| `n` | `<Leader>n` | Next file in arglist (`:next`) |
| `n` | `<Leader>p` | Previous file in arglist (`:prev`) |

### Code, Documentation & Templates

| Mode | Keymap | Action |
| :--- | :--- | :--- |
| `n` | `<Leader> <Esc>` | Insert filetype-specific skeleton |
| `n` | `<Leader><Esc>` | Insert or update 42 header |
| `n` | `<Leader>man` | Open floating terminal with `man` page for `<cword>` |
| `n` | `<Leader>help` | Open floating terminal with Python `pydoc` help for `<cword>` |

### Completion (Insert Mode)

| Mode | Keymap | Action |
| :--- | :--- | :--- |
| `i` | `<C-n>` | Trigger LSP completion or select next item |
| `i` | `<Tab>` | Next completion item (when popup menu is visible) |
| `i` | `<S-Tab>` | Previous completion item (when popup menu is visible) |
| `i` | `<CR>` | Confirm selected completion item (when popup menu is visible) |

### Search, Substitution & Delimiter Wrapping

| Mode | Keymap | Action |
| :--- | :--- | :--- |
| `n` | `<Leader>h` | Toggle `hlsearch` highlighting |
| `n` | `<Leader>s` | Substitute `<cword>` across the entire buffer |
| `x` | `<Leader>s` | Substitute visual selection across the entire buffer |
| `n` | `<Leader>S` | Substitute `<cword>` on the current line |
| `x` | `<Leader>S` | Substitute visual selection on the current line |
| `n`, `x` | `<Leader>"` / `<Leader>'` | Wrap `<cword>` or visual selection in double / single quotes |
| `n`, `x` | `<Leader>{` / `<Leader>}` | Wrap `<cword>` or visual selection in curly braces `{...}` |
| `n`, `x` | `<Leader>(` / `<Leader>)` | Wrap `<cword>` or visual selection in parentheses `(...)` |
| `n`, `x` | `<Leader>[` / `<Leader>]` | Wrap `<cword>` or visual selection in square brackets `[...]` |

## Configuration & Extendability

Because every feature is isolated into standalone Lua modules with zero external framework lock-in, you can freely customize, disable, or extend any part of the setup:

* **Tweaking Options & Globals**: Edit `lua/options.lua` to adjust indentation, tab widths, line numbers, leader keys, or any native `vim.opt` / `vim.g` settings.
* **Swapping or Adding Colorschemes**:
  * **Built-in Theme**: Customize palette definitions directly in `lua/midnight_nexus.lua`.
  * **Custom or Online Colorschemes**: Drop any standalone `.lua` or `.vim` colorscheme file into `~/.config/nvim/colors/` (or add a Lua theme module under `lua/`), then replace `midnight_nexus.color_scheme()` in `init.lua` with `vim.cmd.colorscheme("your_theme")` or your custom module's setup call.
* **Adding Your Own Modules**: Create a new file in `lua/<your_module>.lua` returning a table with a `setup()` function, then load it in `init.lua`:
  ```lua
  local my_feature = require("my_feature")
  my_feature.setup()
  ```
* **Enabling/Disabling Features**: Comment out or remove any module's `require(...)` and `.setup()` call in `init.lua` (for example, `cursor_animate.setup()` is already structured as an optional toggle).
* **Extending Skeletons, LSPs & Keymaps**:
  * Add new filetype templates in `lua/file_skeletons.lua`.
  * Register additional language servers or custom capabilities in `lua/lsp.lua`.
  * Add your own keybindings in `init.lua` (or inside your custom modules) using `Helpers.get_keymap_set_opts("Description")`.

## Getting Started

1. Clone or place this configuration into `~/.config/nvim/` with `init.lua` at the root and all modules inside `lua/`.
2. Ensure all `require("...")` calls use module names relative to `lua/` (e.g., `require("helpers")`) so LuaLS diagnostics and `package.loaded` remain consistent.
3. Place external helper binaries (such as `magick`) in `~/.config/nvim/bin/`.
4. Launch `nvim` and reload anytime with `<Leader>sc`.

## Conventions

* **Keymap Options**: Always construct mapping options via `Helpers.get_keymap_set_opts(desc, extra_opts)` so mappings consistently enable `silent = true`, attach descriptive labels, and merge `extra_opts` (`expr = true`, `noremap = true`, etc.).
* **Module Loading**: Require modules relative to `lua/` rather than prefixing with `lua.`.

## License

This project is licensed under the MIT License.
See the [LICENSE](LICENSE) file for details.
