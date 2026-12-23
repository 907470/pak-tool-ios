# Pak Tool

A small iPhone app that opens an Unreal Engine `.pak` file, lets you browse its folders and unpacks
the folders you pick into the Files app (On My iPhone > Pak Tool).

- Pak versions 3 to 11; stored and zlib-compressed files.
- Not supported yet: encrypted paks, Oodle/LZ4/Zstd compression.
- It does not convert Unreal's `.uasset`/`.uexp` files. It only unpacks them.

Built by GitHub Actions as an unsigned IPA, for sideloading. The parser (`Sources/Pak.swift`) is checked in CI
against the sample paks of [repak](https://github.com/trumank/repak).
