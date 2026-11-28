# Alpine + tawcroot runtime

This fork runs the local engine without ptrace: the guest is Alpine/musl and the
launcher is tawcroot (`runtime/tawcroot/build.py`).

Build the guest and app jniLibs for one ABI:

```bash
runtime/alpine/build-alpine-runtime.sh arm64-v8a
runtime/alpine/build-alpine-runtime.sh x86_64
runtime/tawcroot/build.py          # needs Android NDK 28.2.13676358
tooling/build-apk.sh --debug -f arm64 --keep-daemon
```

The script writes `runtime/out/<abi>/{assets/runtime,jniLibs,build-report.json}`.
It uses `apk.static` to resolve the target ABI and npm's `--cpu/--libc=musl`
selection, so no foreign binary is executed on the build host.

Known limits:

- `node-pty` is not built for musl here; the DSH web engine starts without it
  (`node-pty`'s prebuilds are glibc-only), but terminal features that need the
  native pty may fail. Build a musl `node-pty` before relying on them.
- Direct launch is not available in this runtime; tawcroot is the default and
  proot is only a fallback.
- The rootfs asset is `.tar.xz`, not `.tar.gz`: AAPT unpacks and renames `.gz`
  assets to `.tar`, which breaks the manifest path inside the APK.
- The Alpine package set is resolved from the v3.24 repositories; package
  versions are recorded in the build report, not individually pinned yet.
