# `nix run .#keys -- DIR`: the keys one computer needs before its first start. A new
# computer cannot make them itself, because its first installation already has to be
# signed. DIR is laid out like the disk, for nixos-anywhere --extra-files.
{ pkgs, core }:
pkgs.writeShellApplication {
  name = "mistral-keys";
  runtimeInputs = [ core pkgs.sbctl pkgs.coreutils ];
  text = ''
    if [ $# -ne 1 ]; then echo "usage: mistral-keys DIR" >&2; exit 1; fi
    dir=$1
    if [ -e "$dir" ]; then echo "$dir already exists; keys are never replaced" >&2; exit 1; fi
    umask 077
    mkdir -p "$dir/var/lib/mistral" "$dir/var/lib/sbctl"
    public=$(mistral-sign keygen "$dir/var/lib/mistral/signing.key")
    sbctl --disable-landlock create-keys --database-path "$dir/var/lib/sbctl/GUID" --export "$dir/var/lib/sbctl/keys" >&2
    # The folders end up on the installed system, where /var has to be readable.
    chmod 755 "$dir" "$dir/var" "$dir/var/lib"
    echo "Keep $dir private: whoever has it can sign systems for this computer." >&2
    echo "trustedKeys = [ \"$public\" ];"
  '';
}
