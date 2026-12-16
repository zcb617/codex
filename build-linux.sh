#!/usr/bin/env bash
# 在 Ubuntu x86_64 上运行。传入 --check 只检查工具和依赖。
set -euo pipefail

if (( $# > 1 )) || [[ $# == 1 && $1 != --check ]]; then
    echo "用法：$0 [--check]" >&2
    exit 2
fi

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$root/codex-rs"
target=x86_64-unknown-linux-gnu
if [[ "$(rustc -vV | sed -n 's/^host: //p')" != "$target" ]]; then
    echo "需要 Linux x86_64 GNU 版 Rust。" >&2
    exit 1
fi
export CFLAGS="-march=x86-64 -mtune=generic"
export CXXFLAGS="$CFLAGS"
unset LIBSQLITE3_FLAGS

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

# Linux 发布版不生成 Rust 调试信息，并移除可执行文件中的调试信息和符号表。
export CARGO_PROFILE_RELEASE_DEBUG=0
export CARGO_PROFILE_RELEASE_STRIP=symbols

cargo build --release --target-dir target \
    --bin codex \
    --bin codex-code-mode-host

version="$(python3 -c 'import tomllib; print(tomllib.load(open("Cargo.toml", "rb"))["workspace"]["package"]["version"])')"
mkdir -p "$root/release-assets"
archive="$root/release-assets/codex-rust-v$version-$target.tar.gz"
tmp="$(mktemp "$archive.XXXXXX")"
trap 'unlink "$tmp"' EXIT
tar -C target/release -czf "$tmp" codex codex-code-mode-host
chmod 644 "$tmp"
mv -fT "$tmp" "$archive"
trap - EXIT
ls -lh "$archive"
