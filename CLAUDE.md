# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Commands

### Build
The Core projects also target iOS and Mac Catalyst on macOS hosts, so building the solution there needs the workloads (`dotnet workload install ios maccatalyst`). The workload is only available on Windows and macOS hosts.

```bash
# Build entire solution in Debug mode
dotnet build -c Debug

# Build in Release mode
dotnet build -c Release

# Build specific project
dotnet build src/NativeCompressions.LZ4.Core/NativeCompressions.LZ4.Core.csproj
```

### Test
```bash
# Run all tests
dotnet test -c Release --no-build

# Run specific test project
dotnet test tests/NativeCompressions.Tests/NativeCompressions.Tests.csproj

# Run tests with filtering
dotnet test --filter "FullyQualifiedName~LZ4"
```

## Architecture

### Project Structure
The solution uses a multi-project structure with clear separation of concerns:

- **Core Libraries**: Located in `src/NativeCompressions.*.Core/`, these contain the main compression algorithm implementations
  - `NativeCompressions.LZ4.Core`: LZ4 compression implementation
  - `NativeCompressions.ZStandard.Core`: ZStandard compression implementation

- **Runtime Packages**: Platform-specific native binaries in `src/NativeCompressions.*.Runtime/`
  - Separate projects for each platform (win-x64, linux-x64, osx-arm64, etc.)
  - Native libraries are linked through P/Invoke in `Raw/NativeMethods.cs`

- **Meta Packages**: Aggregator packages in `src/` that bundle Core + Runtime dependencies
  - `NativeCompressions.LZ4.csproj`: Bundles LZ4 Core with all runtime packages except browser-wasm, which a browser app references directly
  - `NativeCompressions.csproj`: Main package that includes all compression algorithms

### Key Design Patterns

1. **Native Interop Pattern**: The library uses P/Invoke to call native LZ4/ZStandard libraries
   - Native methods defined in `Raw/NativeMethods.cs`
   - High-level APIs wrap native calls with safe C# interfaces

2. **Streaming API Design**: Three levels of APIs
   - **Simple API**: `byte[]` to `byte[]` conversion (e.g., `LZ4.Compress()`)
   - **Low-level Streaming**: `LZ4Encoder`/`LZ4Decoder` for non-allocating streaming
   - **High-level Streaming**: `CompressAsync`/`DecompressAsync` over `PipeReader`/`PipeWriter`, every source type is turned into a `PipeReader` and runs one shared core

### Native Library Management
- Native libraries stored in submodules: `/lz4` and `/zstd`
- Build scripts in `.github/workflows/build-native-*.yaml` compile native libraries. The browser-wasm archives come from `.github/scripts/build-browser-wasm.sh`, which the lz4 and zstd workflows run.
- Platform detection and library loading handled automatically at runtime. iOS and Mac Catalyst link the native libraries statically, and a browser-wasm app links the archives into its runtime at build time, through the buildTransitive targets of the `*.Runtime.browser-wasm` packages.

### Testing Strategy
- Unit tests in `tests/NativeCompressions.Tests/` using xunit.v3 (Microsoft.Testing.Platform runner, project is `OutputType=Exe`)
  - The test project targets net8.0, net9.0 and net11.0. The BCL Zstandard oracle tests and the fuzz regression tests compile only for net11.0.
  - `dotnet test -c Release -f net8.0 -p:TestCoreTfm=netstandard2.0` (or `netstandard2.1`) runs the tests against that netstandard build of the library (its own code paths for file handles and polyfills). CI runs both as separate steps.
- Fuzz targets in `tests/NativeCompressions.Fuzz/` (SharpFuzz), replayed by the unit tests over seeds and mutations
- `sandbox/WasmConsole` runs the round trips of `sandbox/BlazorWasm/WasmSmoke.cs` under Node.js, linked with the browser-wasm archives for net10.0 and net11.0. The browser-wasm job of `build-debug.yaml` publishes and runs it, which needs the `wasm-tools` and `wasm-tools-net10` workloads.
- Benchmarks in `sandbox/Benchmark/` using BenchmarkDotNet
- Profiling projects in `sandbox/Profiling/` for performance analysis