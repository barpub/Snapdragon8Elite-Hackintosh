#!/bin/bash
# Build drivers/PianoPenCharger (Xiaomi Pad 8 Pro SC96231 wireless stylus charger
# & dual-Hall dock detector) as a k27 native kext: host tests first, then kext
# objects in out/native-kexts/PianoPenCharger for tooling/k27/kext/PianoPenCharger.json.
# Inert without boot argument piano-pen-charger=1 (or =2).
set -euo pipefail
D=$(cd "$(dirname "$0")/../.." && pwd)
. "$D/tooling/k27/k27-tree.sh"; K=$PIANO_K27_TREE
P=$D/drivers/PianoPenCharger; O=$D/out/native-kexts/PianoPenCharger
mkdir -p "$O/host-tests" "$D/out/k27/kext"
if [ "$(uname -s)" = "Linux" ] && [ -x /usr/bin/c++ ]; then
  # Inside the Linux cross-builder container, /opt/unixnu-linux/{bin,llvm/bin}
  # precedes /usr/bin on PATH (shadowing GNU as and host C++ headers).
  PATH="/usr/bin:/bin:$PATH" /usr/bin/c++ -std=c++20 -Wall -Wextra -Werror \
    -I "$P" "$P/tests/pen_charger_host.cpp" -o "$O/host-tests/pen_charger_host"
else
  "${CXX:-c++}" -std=c++20 -Wall -Wextra -Werror \
    -I "$P" "$P/tests/pen_charger_host.cpp" -o "$O/host-tests/pen_charger_host"
fi
"$O/host-tests/pen_charger_host" >&2 || { echo "Error: PianoPenCharger host tests failed" >&2; exit 1; }
python3 "$D/tooling/k27/build-native-kext.py" PianoPenCharger "$P/PianoPenCharger.cpp" "$D/tooling/k27/NativeKextGlue.cpp" -I "$P" \
  --obj "${K27_OBJ:-k27-native-obj}" >&2
KERNEL=${K27_KERNEL:-$K/out/k27/kernel-k27-0059-native.macho}
[ ! -f "$KERNEL" ] || python3 "$D/tooling/k27/check-kext-imports.py" "$O/objects.json" "$KERNEL" | cut -c1-160 >&2
sed "s#@OUT@#$D/out#" "$D/tooling/k27/kext/PianoPenCharger.json" > "$D/out/k27/kext/PianoPenCharger.json"
echo "$D/out/k27/kext/PianoPenCharger.json"
