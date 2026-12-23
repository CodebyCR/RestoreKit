# Contributing

## Contributors

- **Christoph Rohde** ([@CodebyCR](https://github.com/CodebyCR)) — author and maintainer

## How to contribute

Issues and pull requests are welcome; please write them in English. Before opening a pull request:

1. Enable the pre-commit hook once per clone, so staged Swift files are formatted
   with swift-format:

   ```sh
   git config core.hooksPath .githooks
   ```

2. Make sure everything CI checks passes locally:

   ```sh
   swiftlint lint --strict
   scripts/swift-format.sh lint
   swift test
   swift test -c release --filter RestoreKitPerformanceTests   # when touching hot paths
   ```

3. Keep the package app-agnostic: no app types, no PDFKit, SwiftUI only behind
   `#if canImport(SwiftUI)`. See [`AGENTS.md`](AGENTS.md) for the full set of rules.

Add yourself to the list above with your first merged pull request.
