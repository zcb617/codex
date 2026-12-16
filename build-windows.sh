#!/usr/bin/env bash
# 在 Ubuntu x86_64 上运行。传入 --check 只检查工具和依赖。
set -euo pipefail

if (( $# > 1 )) || [[ $# == 1 && $1 != --check ]]; then
    echo "用法：$0 [--check]" >&2
    exit 2
fi

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$root/codex-rs"
target=x86_64-pc-windows-msvc

# 本机的用户级工具优先，其他机器可直接使用 PATH 中安装的工具。
tools="$HOME/.cache/my_codex/windows-tools"
if [[ -d "$tools" ]]; then
    export PATH="$tools/venv/bin:$tools/usr/lib/llvm-18/bin:$tools/usr/bin:$PATH"
    export LD_LIBRARY_PATH="$tools/usr/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi
for tool in cargo-xwin clang clang-cl lld-link llvm-lib llvm-rc nasm cmake; do
    if ! command -v "$tool" >/dev/null; then
        echo "缺少 $tool。请安装 clang、lld、llvm、nasm、cmake 和 cargo-xwin。" >&2
        exit 1
    fi
done
if ! rustup target list --installed | grep -Fxq "$target"; then
    echo "请先进入 $PWD 执行 rustup target add $target" >&2
    exit 1
fi
unset CFLAGS CXXFLAGS
export XWIN_ARCH=x86_64
export LIBSQLITE3_FLAGS=SQLITE_DISABLE_INTRINSIC

# 使用仓库锁定的版本和校验值，覆盖终端里可能遗留的另一个平台的 V8 配置。
unset RUSTY_V8_SRC_BINDING_URL V8_FROM_SOURCE
paths="$(CODEX_REPO_ROOT="$root" PYTHONPATH="$root/scripts" python3 -B - "$target" <<'PYTHON'
import sys
from pathlib import Path
from codex_package.targets import TARGET_SPECS
from codex_package.v8 import fetch_codex_v8_artifacts

files = fetch_codex_v8_artifacts(
    TARGET_SPECS[sys.argv[1]], cache_root=Path.home() / ".cache" / "codex-package"
)
print(files.archive)
print(files.binding)
PYTHON
)"
export RUSTY_V8_ARCHIVE="${paths%%$'\n'*}"
export RUSTY_V8_SRC_BINDING_PATH="${paths#*$'\n'}"
printf 'V8 校验通过：%s\n%s\n' "$RUSTY_V8_ARCHIVE" "$RUSTY_V8_SRC_BINDING_PATH"

if [[ ${1:-} == --check ]]; then
    cargo tree --locked --target "$target" --depth 0 -p v8
    echo "$target 依赖检查通过，未执行完整编译。"
    exit 0
fi

# 首次构建会下载微软开发工具包，使用前请确认接受微软许可。
# https://go.microsoft.com/fwlink/?LinkId=2086102
# 仅关闭 Windows 链接阶段的调试信息，不生成新的 PDB 文件。
cargo xwin build --release --target "$target" --target-dir target \
    --config 'target.x86_64-pc-windows-msvc.rustflags=["-C","link-arg=/DEBUG:NONE"]' \
    --bin codex \
    --bin codex-code-mode-host \
    --bin codex-windows-sandbox-setup \
    --bin codex-command-runner

version="$(python3 -c 'import tomllib; print(tomllib.load(open("Cargo.toml", "rb"))["workspace"]["package"]["version"])')"
mkdir -p "$root/release-assets"
archive="$root/release-assets/codex-rust-v$version-$target.zip"
tmp="$(mktemp "$archive.XXXXXX")"
trap 'unlink "$tmp"' EXIT
(
    cd "target/$target/release"
    # -MM 让任何一个文件缺失时打包失败，避免发布不完整的 ZIP。
    zip -q -MM - codex.exe codex-code-mode-host.exe \
        codex-windows-sandbox-setup.exe codex-command-runner.exe
) > "$tmp"
chmod 644 "$tmp"
mv -fT "$tmp" "$archive"
trap - EXIT
ls -lh "$archive"
