#!/usr/bin/env bash
# Builds the Alpine + musl local runtime (ptrace-free tawcroot launch).
#
#   runtime/alpine/build-alpine-runtime.sh arm64-v8a
#   runtime/alpine/build-alpine-runtime.sh x86_64
#   RUNTIME_OUT=/path runtime/alpine/build-alpine-runtime.sh arm64-v8a
#
# Output (per ABI):
#   <out>/<abi>/assets/runtime/rootfs-<abi>.tar.gz
#   <out>/<abi>/assets/runtime/manifest.json
#   <out>/<abi>/jniLibs/<abi>/lib{proot,proot-loader,talloc,android-shmem}.so
#   <out>/<abi>/build-report.json
#
# The app still ships libtawcroot.so from runtime/tawcroot/build.py. This script
# only produces the Alpine guest. It does not run foreign-architecture code:
# apk resolves and extracts packages for the target ABI, and npm selects
# musl/arm64 optional dependencies.
set -euo pipefail

HERE="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(CDPATH= cd "$HERE/../.." && pwd)"
CACHE="$ROOT/runtime/.cache/alpine"
WORK="$ROOT/runtime/.work/alpine"
OUT="${RUNTIME_OUT:-$ROOT/runtime/out}"
PY=(python3 -I "$ROOT/runtime/lib/rtbuild.py")
ALPINE_VERSION="${ALPINE_VERSION:-3.24.4}"
ALPINE_BRANCH="${ALPINE_BRANCH:-v3.24}"
DSH_VERSION="${DSH_VERSION:-0.2.2-rc.1}"
PNPM_VERSION="${PNPM_VERSION:-11.28.5}"
ALPINE_MIRROR="${ALPINE_MIRROR:-https://dl-cdn.alpinelinux.org/alpine}"
NPM_REGISTRY="${NPM_REGISTRY:-https://registry.npmmirror.com}"
COMPRESS="${COMPRESS:-xz}"
# AAPT decompresses and renames .tar.gz assets to .tar, so the manifest path
# would not exist inside the APK. .tar.xz is stored verbatim (and noCompress has xz).
[[ "$COMPRESS" == xz ]] || { echo "alpine runtime must use xz compression (COMPRESS=$COMPRESS)" >&2; exit 2; }

case "${1:-}" in
  arm64-v8a)
    abi=arm64-v8a
    alpine_arch=aarch64
    npm_cpu=arm64
    termux_arch=aarch64
    mini_sha=4b14c18f7e90a063b61462ea1462a5732c154bf6adad594974fe6487cd98a8de
    proot_sha=10a394b585c2fc2b2c8502544f4e5f1be581dc8bfff79e8ba62f16207423e030
    talloc_sha=556591f43bb773ad8777e1a29522640866a55f95dab71914418b94a8c58ad5a7
    shmem_sha=0da3a24d558b93c92bcf8d611e0826a99ff96e396b148e6cdf33b47c47c57ff6
    ;;
  x86_64)
    abi=x86_64
    alpine_arch=x86_64
    npm_cpu=x64
    termux_arch=x86_64
    mini_sha=cdaa38cb8de3537967ee5b6c9b6cd00cc962da2b018e6eea48696bb274923012
    proot_sha=2497064226c15971be8131c7facead94a06c225347796326a383c832dca57758
    talloc_sha=b8c6d95f20075dc1f9ec6573575b2444e8d526e48e0d8d6d5cf4e071e6e06530
    shmem_sha=ffa9e4c87467b158b148d0ff92dda796aa038276c2075af3269cdcdb06f25797
    ;;
  *)
    echo "usage: $0 arm64-v8a|x86_64" >&2
    exit 2
    ;;
esac

log() { printf '[alpine %s] %s\n' "$(date +%H:%M:%S)" "$*" >&2; }
die() { printf '[alpine] error: %s\n' "$*" >&2; exit 1; }

mkdir -p "$CACHE" "$WORK" "$OUT/$abi/assets/runtime" "$OUT/$abi/jniLibs/$abi"
mini="alpine-minirootfs-$ALPINE_VERSION-$alpine_arch.tar.gz"
if [[ ! -f "$CACHE/$mini" ]]; then
  log "download $mini"
  curl -fL --retry 3 -o "$CACHE/$mini.part" \
    "$ALPINE_MIRROR/$ALPINE_BRANCH/releases/$alpine_arch/$mini"
  mv "$CACHE/$mini.part" "$CACHE/$mini"
fi
echo "$mini_sha  $CACHE/$mini" | sha256sum -c - >&2

apk_static="$CACHE/sbin/apk.static"
if [[ ! -x "$apk_static" ]]; then
  apk_pkg="$CACHE/apk-tools-static.apk"
  if [[ ! -f "$apk_pkg" ]]; then
    curl -fL --retry 3 -o "$apk_pkg.part" \
      "$ALPINE_MIRROR/$ALPINE_BRANCH/main/x86_64/apk-tools-static-3.0.9-r0.apk"
    mv "$apk_pkg.part" "$apk_pkg"
  fi
  echo "0a1a0682375f66a83b7b903f6e4638ccfe312547d50d336b5f2be9fc391281be  $apk_pkg" | sha256sum -c - >&2
  (cd "$CACHE" && tar xzf apk-tools-static.apk sbin/apk.static >/dev/null)
  chmod +x "$apk_static"
fi

rootfs="$WORK/rootfs-$alpine_arch"
base="$WORK/base-$alpine_arch"
node_tree="$WORK/node-v24.22.3"
dsh_tree="$WORK/dsh-$alpine_arch"
rm -rf "$rootfs" "$base" "$node_tree" "$dsh_tree"
mkdir -p "$rootfs" "$base"
tar xzf "$CACHE/$mini" -C "$rootfs"

log "install Alpine packages for $alpine_arch"
"$apk_static" --root "$rootfs" --arch "$alpine_arch" --no-scripts --allow-untrusted --no-cache \
  --repository "$ALPINE_MIRROR/$ALPINE_BRANCH/main" \
  --repository "$ALPINE_MIRROR/$ALPINE_BRANCH/community" \
  add nodejs npm bash ca-certificates tzdata git curl python3 py3-pip >&2

# DSH's npm lookup: target ABI and musl, no host scripts. Native addons with
# prebuilt musl packages (koffi, sharp, require-builtin) are selected here;
# node-pty's glibc prebuild is removed because it cannot load on musl.
log "install DSH $DSH_VERSION for musl/$npm_cpu"
mkdir -p "$dsh_tree"
cp "$ROOT/runtime/locks/dsh-$DSH_VERSION/package.json" \
   "$ROOT/runtime/locks/dsh-$DSH_VERSION/package-lock.json" "$dsh_tree/"
(cd "$dsh_tree" && npm ci --cpu="$npm_cpu" --os=linux --libc=musl --ignore-scripts \
  --registry="$NPM_REGISTRY" --no-audit --no-fund >&2)
rm -rf "$dsh_tree/node_modules/node-pty/prebuilds"
mkdir -p "$rootfs/opt/dsh"
cp -a "$dsh_tree/." "$rootfs/opt/dsh/"

log "install pnpm $PNPM_VERSION for the guest"
pnpm_prefix="$WORK/pnpm-$PNPM_VERSION"
rm -rf "$pnpm_prefix"
npm install --prefix "$pnpm_prefix" --ignore-scripts --no-audit --no-fund \
  --registry="$NPM_REGISTRY" "pnpm@$PNPM_VERSION" >&2

log "apply pinned DSH patches (android set)"
"${PY[@]}" patch-dsh --prefix "$rootfs/opt/dsh" --dsh-version "$DSH_VERSION" \
  --target android --out "$WORK/patches.json" >&2

# Node at /opt/node, matching the manifest launch template.
mkdir -p "$node_tree/bin" "$node_tree/lib/node_modules"
cp "$rootfs/usr/bin/node" "$node_tree/bin/node"
cp -a "$rootfs/usr/lib/node_modules/npm" "$node_tree/lib/node_modules/npm"
ln -s ../lib/node_modules/npm/bin/npm-cli.js "$node_tree/bin/npm"
ln -s ../lib/node_modules/npm/bin/npx-cli.js "$node_tree/bin/npx"
mkdir -p "$rootfs/opt/node"
cp -a "$node_tree/bin" "$node_tree/lib" "$rootfs/opt/node/"
(cd "$WORK" && tar czf "$WORK/node-v24.22.3.tar.gz" node-v24.22.3)

# Base tarball without /opt, so rtbuild.assemble can add Node and DSH itself.
(cd "$rootfs" && tar czf "$WORK/base-$alpine_arch.tar.gz" --exclude=./opt .)

log "assemble rootfs"
python3 - "$WORK/patches.json" "$abi" > "$WORK/runtime-info.json" <<'PY'
import json, sys
patches = json.load(open(sys.argv[1]))
print(json.dumps({
    "runtimeVersion": "alpine-r1-3.24.4",
    "abi": sys.argv[2],
    "dshVersion": "0.2.2-rc.1",
    "nodeVersion": "24.22.3",
    "pnpmVersion": "11.28.5",
    "ubuntuVersion": "alpine-3.24.4",
    "prootVersion": "5.1.107.102",
    "dshPatches": patches,
    "dshGoBridge": "0.1.0",
}))
PY
"${PY[@]}" assemble --abi "$abi" \
  --base "$WORK/base-$alpine_arch.tar.gz" \
  --node "$WORK/node-v24.22.3.tar.gz" \
  --dsh-prefix "$rootfs/opt/dsh" \
  --pnpm-prefix "$pnpm_prefix" \
  --bridge "$ROOT/runtime/bridge/dsh-go-bridge" \
  --out "$OUT/$abi/assets/runtime/rootfs-$abi.tar.$COMPRESS" \
  --report "$OUT/$abi/build-report.json" \
  --runtime-info "$(cat "$WORK/runtime-info.json")" \
  --libc musl --compress "$COMPRESS" >&2

# App jniLibs: Termux proot + talloc + android-shmem. They are the fallback
# launch and provide the argv prefix TawcrootLaunch understands.
jni="$OUT/$abi/jniLibs/$abi"
mkdir -p "$jni" "$WORK/deb" "$CACHE/termux"
fetch_deb() { # name sha
  local name=$1 sha=$2 pkg=${1%%_*} pool file
  file="$CACHE/termux/$name"
  if [[ ! -f "$file" ]]; then
    pool=${pkg:0:1}; [[ $pkg != lib* ]] || pool=${pkg:0:4}
    curl -fL --retry 3 -o "$file.part" \
      "https://packages.termux.dev/apt/termux-main/pool/main/$pool/$pkg/$name"
    mv "$file.part" "$file"
  fi
  echo "$sha  $file" | sha256sum -c - >&2
}
fetch_deb "proot_5.1.107.102_$termux_arch.deb" "$proot_sha"
fetch_deb "libtalloc_2.5.0_$termux_arch.deb" "$talloc_sha"
fetch_deb "libandroid-shmem_0.7_$termux_arch.deb" "$shmem_sha"
deb_for() {
  case "$1" in
    proot) echo "proot_5.1.107.102_$termux_arch.deb" ;;
    libtalloc) echo "libtalloc_2.5.0_$termux_arch.deb" ;;
    libandroid-shmem) echo "libandroid-shmem_0.7_$termux_arch.deb" ;;
    *) return 1 ;;
  esac
}
for pkg in proot libtalloc libandroid-shmem; do
  rm -rf "$WORK/deb/$pkg"
  "${PY[@]}" deb-extract "$CACHE/termux/$(deb_for "$pkg")" "$WORK/deb/$pkg" >&2
done
proot_usr="$WORK/deb/proot/data/data/com.termux/files/usr"
talloc_usr="$WORK/deb/libtalloc/data/data/com.termux/files/usr"
shmem_usr="$WORK/deb/libandroid-shmem/data/data/com.termux/files/usr"
cp "$proot_usr/bin/proot" "$jni/libproot.so"
cp "$proot_usr/libexec/proot/loader" "$jni/libproot-loader.so"
cp "$talloc_usr/lib/libtalloc.so.2.5.0" "$jni/libtalloc.so"
cp "$shmem_usr/lib/libandroid-shmem.so" "$jni/libandroid-shmem.so"
"${PY[@]}" patch-dynstr "$jni/libproot.so" libtalloc.so.2 libtalloc.so >&2

python3 - "$jni" "$OUT/$abi/jnilibs.json" <<'PY'
import hashlib, json, sys
from pathlib import Path
jni = Path(sys.argv[1])
out = {p.name: {"sha256": hashlib.sha256(p.read_bytes()).hexdigest(),
                "bytes": p.stat().st_size} for p in sorted(jni.iterdir())}
Path(sys.argv[2]).write_text(json.dumps(out, indent=2) + "\n")
PY

python3 - "$WORK/patches.json" > "$WORK/versions.json" <<'PY'
import json, sys
print(json.dumps({
    "runtimeVersion": "alpine-r1-3.24.4",
    "dshVersion": "0.2.2-rc.1",
    "nodeVersion": "24.22.3",
    "pnpmVersion": "11.28.5",
    "ubuntuVersion": "alpine-3.24.4",
    "prootVersion": "5.1.107.102",
    "tallocVersion": "2.5.0",
    "androidShmemVersion": "0.7",
    "dshPatches": json.load(open(sys.argv[1])),
    "dshGoBridge": "0.1.0",
    "libc": "musl",
}))
PY
"${PY[@]}" manifest --abi "$abi" --report "$OUT/$abi/build-report.json" \
  --jnilibs "$OUT/$abi/jnilibs.json" --versions "$(cat "$WORK/versions.json")" \
  --out "$OUT/$abi/assets/runtime/manifest.json" >&2

log "wrote $OUT/$abi/assets/runtime/rootfs-$abi.tar.$COMPRESS"
