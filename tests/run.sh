#!/bin/sh
# Runs the VM scenarios. usage: tests/run.sh [SCENARIO...]
# Needs KVM, about 30 GB of RAM to run six at a time, and about 40 GB of disk
# for the Nix store. Screenshots and serial logs go to $MISTRAL_VM_OUT.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
bundle=$(nix build "path:$here?dir=tests/fleet" --no-link --print-out-paths)
out=${MISTRAL_VM_OUT:-${XDG_CACHE_HOME:-$HOME/.cache}/mistral-vm}
echo "results: $out"
exec nix shell --inputs-from "path:$here" nixpkgs#qemu_test nixpkgs#swtpm nixpkgs#tang nixpkgs#python3 nixpkgs#mtools nixpkgs#colmena nixpkgs#openssh \
  -c python3 "$here/tests/vm.py" "$bundle" "$out" "$@"
