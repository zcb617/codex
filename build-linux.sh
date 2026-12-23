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
unset RUSTY_V8_ARCHIVE RUSTY_V8_SRC_BINDING_PATH RUSTY_V8_ARCHIVE_SHA256 RUSTY_V8_SRC_BINDING_URL V8_FROM_SOURCE RUSTY_V8_SKIP_DOWNLOAD
v8_env="$(CODEX_REPO_ROOT="$root" PYTHONPATH="$root/scripts" python3 -B - "$target" <<'PYTHON'
import hashlib
import os
import shutil
import sys
import tomllib
from pathlib import Path
from codex_package.v8 import cargo_v8_env


def digest(path):
    """计算 V8 缓存文件的摘要，用于校验文件内容。"""
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def checksums(path):
    """读取 V8 校验清单，按文件名查找对应摘要。"""
    return {
        name: value
        for value, name in (
            line.split() for line in path.read_text().splitlines()
            if line.strip() and not line.startswith("#")
        )
    }


# 根据锁定版本定位当前目标平台的缓存和仓库校验清单。
root = Path(os.environ["CODEX_REPO_ROOT"])
target = sys.argv[1]
with (root / "codex-rs" / "Cargo.lock").open("rb") as lock_file:
    packages = tomllib.load(lock_file)["package"]
version = next(package["version"] for package in packages if package["name"] == "v8")
cache = Path.home() / ".cache" / "codex-package" / f"rusty-v8-{version}-{target}"
archive = cache / f"librusty_v8_ptrcomp_sandbox_release_{target}.a.gz"
binding = cache / f"src_binding_ptrcomp_sandbox_release_{target}.rs"
manifest = cache / f"rusty_v8_ptrcomp_sandbox_release_{target}.sha256"
repository_manifest = (
    root / "third_party" / "v8"
    / f"rusty_v8_{version.replace('.', '_')}_release_manifests.sha256"
)

# 先校验缓存清单，再使用清单校验压缩包和绑定文件。
cache_valid = (
    repository_manifest.is_file()
    and manifest.is_file()
    and archive.is_file()
    and binding.is_file()
    and digest(manifest) == checksums(repository_manifest).get(manifest.name)
)
if cache_valid:
    expected = checksums(manifest)
    cache_valid = (
        digest(archive) == expected.get(archive.name)
        and digest(binding) == expected.get(binding.name)
    )
if cache_valid:
    os.environ.update({
        "RUSTY_V8_ARCHIVE": str(archive),
        "RUSTY_V8_SRC_BINDING_PATH": str(binding),
        "RUSTY_V8_ARCHIVE_SHA256": expected[archive.name],
    })

# 缓存不可用时交由仓库构建流程生成 V8，并输出构建环境。
if not cache_valid and not shutil.which(os.environ.get("CODEX_BAZEL_BIN", "bazel")):
    sys.exit("V8 缓存未通过校验且缺少 bazel。")
env = cargo_v8_env(target)
for key in ("RUSTY_V8_ARCHIVE", "RUSTY_V8_SRC_BINDING_PATH", "RUSTY_V8_ARCHIVE_SHA256"):
    print(f"{key}={env.get(key) or os.environ[key]}")
PYTHON
)"
while IFS= read -r entry; do
    export "$entry"
done <<< "$v8_env"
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
