#!/bin/bash
# Names the function and the source line behind an address inside a Silver Wine module, to read a crash
# report. winedbg and the game's crash reporter give such an address as module+offset (the offset from
# where the module is loaded).
#   runtime/symbolize-wine.sh <standard package> ntdll+0x57b10 [kernelbase+0x1a2b ...]
#   runtime/symbolize-wine.sh --32 <standard package> kernelbase+0x83f95     an address of a 32-bit program
# <standard package>: silver-wine-*-<rev>.tar.xz (the wine-<rev> release, the launcher's cache, $WORK/out on
# the build Mac) or its unpacked wine folder. A module is named with or without its extension; with it when
# two modules share the name (msacm32.dll, msacm32.drv).
# In a backtrace every frame but the first is a return address, the instruction after the call: take 1 off
# such an offset to get the line of the call itself.
# Silver Wine lite has no debug information, but its modules are the standard package's of the same revision
# with the same code at the same addresses (runtime/build-wine.sh, cmd_package_lite). So an address from a
# lite user is looked up in the standard package. The revision is rev= in wine/.silver-wine and the standard
# package's checksum is standard_sha256= there; the launcher's problem report prints that file ("Runtime info").
# Needs addr2line and objdump for Windows modules: mingw-w64's (brew install mingw-w64, the Wine build
# needs it too) or GNU binutils'.
set -euo pipefail
fail() { echo "symbolize-wine: $*" >&2; exit 1; }
usage() { fail "usage: runtime/symbolize-wine.sh [--32] <standard package .tar.xz or wine folder> <module>+0x<offset>..."; }
arch=x86_64
if [ "${1:-}" = --32 ]; then arch=i386; shift; fi
[ $# -ge 2 ] || usage
pkg="$1"; shift
tool=""   # the x86_64 tools read 32-bit modules as well
for t in x86_64-w64-mingw32-addr2line addr2line; do
  if command -v "$t" >/dev/null; then tool="$t"; break; fi
done
[ -n "$tool" ] || fail "no addr2line for Windows modules: brew install mingw-w64"
if [ -f "$pkg" ]; then
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  echo "Unpacking $(basename "$pkg")" >&2
  tar -xJf "$pkg" -C "$tmp" "wine/lib/wine/$arch-windows" wine/.silver-wine || fail "$pkg is not a Silver Wine package"
  pkg="$tmp/wine"
fi
dir="$pkg/lib/wine/$arch-windows"
[ -d "$dir" ] && [ -f "$pkg/.silver-wine" ] || fail "$pkg is not a Silver Wine package"
if grep -qx "flavor=lite" "$pkg/.silver-wine"; then
  fail "this is a lite package, without debug information: give the standard package of the same revision"
fi
echo "Silver Wine $(sed -n 's/^rev=//p' "$pkg/.silver-wine"), $arch modules" >&2
for a in "$@"; do
  [[ "$a" =~ ^([A-Za-z0-9_.-]+)\+(0x[0-9A-Fa-f]+)$ ]] || usage
  mod="$(printf '%s' "${BASH_REMATCH[1]}" | tr '[:upper:]' '[:lower:]')"
  off="${BASH_REMATCH[2]}"
  file="$dir/$mod"
  if [ ! -f "$file" ]; then   # named without its extension
    shopt -s nullglob
    files=("$dir/$mod".*)
    shopt -u nullglob
    [ "${#files[@]}" != 0 ] || fail "no module $mod in $dir"
    [ "${#files[@]}" = 1 ] || fail "$mod is one of several files, name it in full: $(basename -a "${files[@]}" | tr '\n' ' ')"
    file="${files[0]}"
  fi
  # the address the module is linked for (awk reads to the end: objdump must not lose its pipe)
  base="$("${tool%addr2line}objdump" -p "$file" | awk '$1 == "ImageBase" {print $2}')"
  [ -n "$base" ] || fail "$(basename "$file") is not a Windows module"
  printf '%s+%s: ' "$(basename "$file")" "$off"
  "$tool" -f -i -p -e "$file" "$(printf '0x%x' $((0x$base + off)))" | sed -e 's|/[^ ]*/wine-src/||g'
done
