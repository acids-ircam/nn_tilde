#!/bin/bash
# Gives the torch dylibs of the Max package their official @rpath install names,
# after dylib_fix.py has renamed every dependency to @loader_path:
#   install/share_torch_dylibs.sh <support dir> <external binary>... [--sign_id ID]
#
# Why: when a library with a given install name is already loaded, dyld reuses
# it instead of loading a second copy. RAVE VST (and any other plugin linking
# the official @rpath/libtorch*.dylib) and nn~ then share one torch and one
# OpenMP in a host such as Ableton Live, whichever is loaded first, instead of
# loading two copies that clash. Both must use the same torch version.
# Without RAVE VST, nn~ still finds its own copy in support/ through its rpath.
#
# Safe to run several times (it runs after each external is built).
set -e

SUPPORT_DIR=""
SIGN_ID="-"
EXTERNALS=()
while [ $# -gt 0 ]; do
    case "$1" in
        --sign_id) SIGN_ID="${2:--}"; shift ;;
        *) if [ -z "$SUPPORT_DIR" ]; then SUPPORT_DIR="$1"; else EXTERNALS+=("$1"); fi ;;
    esac
    shift
done
[ -n "$SIGN_ID" ] || SIGN_ID="-"

TORCH_LIBS="libc10.dylib libtorch.dylib libtorch_cpu.dylib libomp.dylib"
# where an external (externals/X.mxo/Contents/MacOS/X) finds the package's support/
EXTERNAL_RPATH="@loader_path/../../../../support"

deps_of() {  # install names a binary links to (paths may contain spaces)
    otool -L "$1" | tail -n +2 | sed -E 's/^[[:space:]]+//; s/ \(compatibility version.*$//'
}
has_rpath() {
    otool -l "$1" | awk '/LC_RPATH/ {getline; getline; print}' | grep -q -F "path $2 "
}
to_rpath() {  # binary: rewrite references to the torch libs as @rpath/<lib>
    deps_of "$1" | while read -r dep; do
        name=$(basename "$dep")
        case " $TORCH_LIBS " in
            *" $name "*) [ "$dep" = "@rpath/$name" ] || install_name_tool -change "$dep" "@rpath/$name" "$1" 2>/dev/null ;;
        esac
    done
}
sign() {
    # an ad-hoc signature replacing a Developer ID one gets quarantined copies
    # (e.g. extracted from a downloaded archive) blocked by Gatekeeper
    if [ "$SIGN_ID" = "-" ]; then
        prev=$(codesign -dvv "$1" 2>&1 | grep -m1 "^Authority=Developer ID" || true)
        [ -n "$prev" ] && echo "[warning] share_torch_dylibs: replacing '${prev#Authority=}' by an ad-hoc signature on $(basename "$1"): pass --sign_id" >&2
    fi
    codesign --force --options=runtime --sign "$SIGN_ID" "$1" 2>/dev/null || codesign --force --sign - "$1"
}

for lib in $TORCH_LIBS; do
    path="$SUPPORT_DIR/$lib"
    [ -e "$path" ] || continue
    install_name_tool -id "@rpath/$lib" "$path" 2>/dev/null
    to_rpath "$path"
    has_rpath "$path" "@loader_path" || install_name_tool -add_rpath "@loader_path" "$path" 2>/dev/null
    sign "$path"
done

# other support libs linking torch (if any)
for path in "$SUPPORT_DIR"/*.dylib; do
    case " $TORCH_LIBS " in *" $(basename "$path") "*) continue ;; esac
    if deps_of "$path" | grep -q -E "/lib(torch|torch_cpu|c10|omp)\.dylib$"; then
        to_rpath "$path"
        has_rpath "$path" "@loader_path" || install_name_tool -add_rpath "@loader_path" "$path" 2>/dev/null
        sign "$path"
    fi
done

for ext in "${EXTERNALS[@]}"; do
    [ -e "$ext" ] || { echo "share_torch_dylibs: no such file: $ext" >&2; exit 1; }
    to_rpath "$ext"
    has_rpath "$ext" "$EXTERNAL_RPATH" || install_name_tool -add_rpath "$EXTERNAL_RPATH" "$ext" 2>/dev/null
    bundle="$(cd "$(dirname "$ext")/../.." && pwd)"
    if [ "$SIGN_ID" = "-" ] && codesign -dvv "$bundle" 2>&1 | grep -q "^Authority=Developer ID"; then
        echo "[warning] share_torch_dylibs: replacing a Developer ID signature by an ad-hoc one on $(basename "$bundle"): pass --sign_id" >&2
    fi
    case "$bundle" in *.mxo) codesign --deep --force --options=runtime --sign "$SIGN_ID" "$bundle" 2>/dev/null || codesign --deep --force --sign - "$bundle" ;; *) sign "$ext" ;; esac
done

echo "share_torch_dylibs: torch dylibs in $SUPPORT_DIR use @rpath names"
