#!/usr/bin/env bash
# Builds the browser-wasm static archive of lz4 or zstd with the Emscripten pack of a .NET wasm-tools workload.
#
# A browser app links native code into dotnet.native.wasm when it builds, with the Emscripten of its own workload,
# so an archive is built for the .NET versions that ship the same Emscripten. The workloads name their packs
# Microsoft.NET.Runtime.Emscripten.<version>.Sdk.<host-rid>, and the archive sets are named by that <version>,
# which is not always the version emcc reports.
# The archive name without extension is the DllImport library name ("lz4", "libzstd"), because the wasm build binds
# a P/Invoke to the native reference of that name.
#
# Usage: build-browser-wasm.sh <lz4|zstd> <pack-version> <output-dir>
#   3.1.56: dotnet workload install wasm-tools-net10 (on the .NET 11 SDK)
#   6.0.2:  dotnet workload install wasm-tools (on the .NET 11 SDK)
set -euo pipefail
# A fixed locale keeps the glob order, so the archive members are in the same order on every host.
export LC_ALL=C

if [ "$#" -ne 3 ]; then
  echo "usage: $0 <lz4|zstd> <pack-version> <output-dir>" >&2
  exit 2
fi
lib="$1"
emscripten="$2"
out="$3"
repo="$(cd "$(dirname "$0")/../.." && pwd)"

case "${lib}" in
  lz4) archive=lz4.a; prefix=LZ4_; interop="${repo}/src/NativeCompressions.LZ4.Core/Interop" ;;
  zstd) archive=libzstd.a; prefix=ZSTD_; interop="${repo}/src/NativeCompressions.Zstandard.Core/Interop" ;;
  *) echo "unknown library '${lib}', expected lz4 or zstd" >&2; exit 2 ;;
esac

dotnet_root="${DOTNET_ROOT:-$(dirname "$(readlink -f "$(command -v dotnet)")")}"
packs="${dotnet_root}/packs"

# Only the packs of the host RID are installed, so the first match is the one.
sdk_pack="$(find "${packs}" -maxdepth 1 -type d -name "Microsoft.NET.Runtime.Emscripten.${emscripten}.Sdk.*" 2>/dev/null | sort | head -1 || true)"
if [ -z "${sdk_pack}" ]; then
  echo "::error::No Microsoft.NET.Runtime.Emscripten.${emscripten}.Sdk pack under ${packs}. Install the wasm-tools workload that ships it."
  exit 1
fi
host="${sdk_pack##*.Sdk.}"
# sort -V ranks a prerelease above its release, so prereleases are left out when there is a release.
version="$(ls "${sdk_pack}" | grep -v -- - | sort -V | tail -1 || true)"
[ -n "${version}" ] || version="$(ls "${sdk_pack}" | sort -V | tail -1)"
pack() { echo "${packs}/Microsoft.NET.Runtime.Emscripten.${emscripten}.$1.${host}/${version}/tools"; }

exe=""
case "${host}" in win-*) exe=".exe" ;; esac
tools="$(pack Sdk)"
node="$(pack Node)"
# There is no Python pack on Linux. The workload uses the system python3 there.
python="$(pack Python)"
if [ -f "${python}/python.exe" ]; then
  export EMSDK_PYTHON="${python}/python.exe"
elif [ -f "${python}/bin/python3" ]; then
  export EMSDK_PYTHON="${python}/bin/python3"
else
  EMSDK_PYTHON="$(command -v python3 || true)"
  if [ -z "${EMSDK_PYTHON}" ]; then
    echo "::error::No Python pack under ${packs} and no python3 on PATH."
    exit 1
  fi
  export EMSDK_PYTHON
fi
export PYTHONUTF8=1 PYTHONHOME=
export EM_CACHE="$(pack Cache)/emscripten/cache" EM_FROZEN_CACHE=1
export DOTNET_EMSCRIPTEN_LLVM_ROOT="${tools}/bin" DOTNET_EMSCRIPTEN_BINARYEN_ROOT="${tools}"
export DOTNET_EMSCRIPTEN_NODE_JS="${node}/bin/node${exe}"
export PATH="${tools}/emscripten:${tools}/bin:${node}/bin:$(dirname "${EMSDK_PYTHON}"):${PATH}"

echo "Pack ${sdk_pack}/${version}"
emcc --version | head -1

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

# The sources are the same as on the other platforms. -ffile-prefix-map keeps the checkout path out of the archive (an assert in
# zstd embeds __FILE__), so the bytes do not depend on where the repository is.
# No -msimd128: the archive links into apps with WasmEnableSIMD on or off, and lz4 and zstd have no wasm SIMD code paths.
# No -pthread: the libraries are single threaded on every platform, and the archive links into apps with
# WasmEnableThreads on or off.
if [ "${lib}" = lz4 ]; then
  # lz4 is built with the frame API and HC, single threaded (no LZ4F_MULTITHREAD), and with xxhash under its own prefix
  # so that it does not collide with zstd's.
  (cd "${work}" && emcc -O3 -ffile-prefix-map="${repo}/=" -DXXH_NAMESPACE=LZ4_ -c \
    "${repo}/lz4/lib/lz4.c" "${repo}/lz4/lib/lz4hc.c" "${repo}/lz4/lib/lz4frame.c" "${repo}/lz4/lib/xxhash.c")
else
  # zstd is the whole library with the dictionary builder, single threaded, without the legacy formats and without
  # the asm, which is x86-64 only.
  (cd "${work}" && emcc -O3 -ffile-prefix-map="${repo}/=" -DXXH_NAMESPACE=ZSTD_ -DZSTD_LEGACY_SUPPORT=0 -DZSTD_DISABLE_ASM \
    -I"${repo}/zstd/lib" -c \
    "${repo}"/zstd/lib/common/*.c "${repo}"/zstd/lib/compress/*.c "${repo}"/zstd/lib/decompress/*.c "${repo}"/zstd/lib/dictBuilder/*.c)
fi

# The archive goes to the output only after the checks, so a failed run keeps the archive that is there.
built="${work}/${archive}"
# llvm-ar writes zero timestamps and owners (D), so a rebuild of the same sources with the same pack gives the same bytes.
emar rcsD "${built}" "${work}"/*.o

# xxhash has to stay under the library's prefix.
symbols="${work}/symbols.txt"
llvm-nm --defined-only -g "${built}" | awk 'NF >= 3 { print $3 }' | sort -u > "${symbols}"
if grep XXH "${symbols}" | grep -v "^${prefix}XXH"; then
  echo "::error::${archive} defines xxhash symbols without the ${prefix} prefix"
  exit 1
fi

# The archive has to define every function the binding imports. A run that moved the submodule to a new release
# (SUBMODULE_UPDATED=true) still checks the binding of the old release, which may import a function that the new
# release removed, so a missing function is only reported.
imports="${work}/imports.txt"
grep -ho 'EntryPoint = "[A-Za-z0-9_]*"' "${interop}"/*.cs | sed -E 's/^EntryPoint = "(.*)"$/\1/' | sort -u > "${imports}" || true
if [ ! -s "${imports}" ]; then
  echo "::error::No EntryPoint under ${interop}"
  exit 1
fi
missing="$(comm -23 "${imports}" "${symbols}" | tr '\n' ' ')"
if [ -n "${missing}" ]; then
  if [ "${SUBMODULE_UPDATED:-false}" = true ]; then
    echo "::warning::${archive} does not define these functions of the old binding: ${missing}"
  else
    echo "::error::${archive} does not define these functions the binding imports: ${missing}"
    exit 1
  fi
fi

# Link a module that exports the imported functions, so an undefined symbol fails here and not in the app build.
exports=()
while read -r name; do
  exports+=("-Wl,--export=${name}")
done < <(comm -12 "${imports}" "${symbols}")
if ! emcc -O0 --no-entry -o "${work}/link.wasm" "${built}" "${exports[@]}"; then
  echo "::error::${archive} leaves symbols undefined"
  exit 1
fi

mkdir -p "${out}"
cp -f "${built}" "${out}/${archive}"
ls -la "${out}/${archive}"
echo "$(wc -l < "${symbols}") defined symbols, ${#exports[@]} imported functions linked"
