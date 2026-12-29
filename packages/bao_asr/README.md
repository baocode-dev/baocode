# bao_asr

On-device speech recognition and spoken language identification for BaoCode,
wrapping [`dkaraush/tinyasr`](https://github.com/dkaraush/tinyasr) behind a
panic-safe C FFI built via Dart native assets (`hook/build.dart`).

## Upstream & License

- Upstream repository: `https://github.com/dkaraush/tinyasr`
- Pinned upstream commit: `8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0`
- License: GNU GPL v3 or later (`LICENSE`), with the upstream GPLv3 Section 7
  additional permission (`LICENSE-EXCEPTION.md`).
- Dependencies: zero external Rust crates and zero external system libraries.
- Local patch: fixed unsigned debug-mode underflow in `vendor/tinyasr/src/kernels.rs`
  (`Mmla` fast-path column-split offset computation `(2 * p0 - r0) * stride + j0 - c0`)
  so Apple Silicon debug builds and `cargo test` run without overflow panics.

## Build

The Rust crate lives under `rust/`. Local builds and `flutter test` compile it
automatically through `hook/build.dart` unless a prebuilt binary is restored
under `build/prebuilt/<target>/` by CI (`.github/workflows/bao_asr.yml`).
