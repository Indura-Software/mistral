# mistral-revoke: makes the firmware refuse old menus for good. After a change of the
# signing key, a menu that someone kept still trusts the old key, and Secure Boot would
# still start it.
{ writeShellApplication, sbsigntool, pesign, coreutils, e2fsprogs, gnugrep, installTo, secureBoot }:
let
  dbx = "dbx-d719b2cb-3d3a-4596-a3bc-dad00e67656f";
in
writeShellApplication {
  name = "mistral-revoke";
  runtimeInputs = [ sbsigntool pesign coreutils e2fsprogs gnugrep ];
  excludeShellChecks = [ "SC2043" ]; # one EFI partition, or one kind of menu
  text = ''
    if [ $# -lt 3 ]; then
      echo "usage: mistral-revoke KEK.key KEK.pem MENU.efi..."
      echo "Adds menus to the firmware's list of forbidden files (dbx), signed or not."
      echo "Only clearing the Secure Boot keys in the firmware's setup takes them off again."
      exit 1
    fi
    kek=$1 cert=$2; shift 2
    tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

    # The firmware compares the hash that the signature is for, not that of the file.
    hash_of() { pesign --in "$1" --hash --digest-type sha256 | grep -oE '[0-9a-f]{64}'; }
    listed() { od -An -v -tx1 /sys/firmware/efi/efivars/${dbx} 2> /dev/null | tr -d ' \n' | grep -qF "$1"; }

    kept=
    for esp in ${toString installTo}; do
      for menu in "$esp"/EFI/mistral/*.efi "$esp"/EFI/BOOT/*.EFI "$esp"/EFI/BOOT/*.efi; do
        if [ -f "$menu" ]; then kept="$kept $(hash_of "$menu")"; fi
      done
    done
    if [ -z "$kept" ]; then echo "mistral: found no installed menu to compare with; nothing was changed" >&2; exit 1; fi

    : > "$tmp/lists"
    count=0
    for menu in "$@"; do
      # These are unsigned, from the Nix store. Signing pads the file, which changes the
      # hash, so sign it again to get the hash that the installed one had.
      sbsign --key ${secureBoot.keyFile} --cert ${secureBoot.certFile} --output "$tmp/signed" "$menu" 2> /dev/null
      hash=$(hash_of "$tmp/signed")
      case " $kept " in *" $hash "*) echo "mistral: $menu is installed; nothing was changed" >&2; exit 1 ;; esac
      if listed "$hash"; then echo "already there: $hash $menu"; continue; fi
      printf '%b' "$(printf '%s' "$hash" | fold -w 2 | while read -r b || [ "$b" ]; do printf '\\x%s' "$b"; done)" > "$tmp/hash"
      [ "$(stat -c %s "$tmp/hash")" = 32 ]
      sbsiglist --owner 6d697374-7261-6c00-0000-000000000000 --type sha256 --output "$tmp/list" "$tmp/hash"
      cat "$tmp/list" >> "$tmp/lists"
      echo "$hash $menu"
      echo "$hash" >> "$tmp/added"
      count=$((count + 1))
    done
    if [ "$count" = 0 ]; then exit 0; fi

    sbvarsign --key "$kek" --cert "$cert" --include-attrs \
      --attr NON_VOLATILE,BOOTSERVICE_ACCESS,RUNTIME_ACCESS,TIME_BASED_AUTHENTICATED_WRITE_ACCESS,APPEND_WRITE \
      --guid d719b2cb-3d3a-4596-a3bc-dad00e67656f --output "$tmp/update" dbx "$tmp/lists"
    var=/sys/firmware/efi/efivars/${dbx}
    if [ -e "$var" ]; then chattr -i "$var"; fi
    # The firmware takes it in one piece, and adds it to what is there.
    dd if="$tmp/update" of="$var" bs="$(stat -c %s "$tmp/update")" count=1 conv=notrunc oflag=append status=none
    while read -r hash; do
      if ! listed "$hash"; then echo "mistral: the firmware did not take $hash" >&2; exit 1; fi
    done < "$tmp/added"
    echo "mistral: forbidden: $count. The menu's SSH host key changes with this, and network unlocking has to be set up again."
  '';
}
