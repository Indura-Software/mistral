# `mistral-network-unlock`, for the installed system. It has to be run by hand once, because
# only a person knows the passphrase and can say that the server is the right one.
# ../image/network-unlock.nix explains how it works.
{ writeShellApplication, clevis, jose, jq, curl, e2fsprogs, util-linux, zfs }:
writeShellApplication {
  name = "mistral-network-unlock";
  runtimeInputs = [ clevis jose jq curl e2fsprogs util-linux zfs ];
  text = ''
    usage() {
      echo "usage: mistral-network-unlock [-d DATASET] [-t THUMBPRINT] http://SERVER[:PORT]   set it up, or again after a change of passphrase
           mistral-network-unlock -r                                                 forget it" >&2
      exit 2
    }
    vars=/sys/firmware/efi/efivars
    guid=6d697374-7261-6c00-0000-000000000000
    out=$vars/MistralNetworkUnlock-$guid
    dataset="" thumbprint="" remove=""
    while getopts d:t:r o; do
      case $o in d) dataset=$OPTARG ;; t) thumbprint=$OPTARG ;; r) remove=1 ;; *) usage ;; esac
    done
    shift $((OPTIND - 1))
    umask 077

    if [ -n "$remove" ]; then
      if [ -e "$out" ]; then chattr -i "$out"; rm "$out"; fi
      exit
    fi
    [ $# = 1 ] || usage
    case $1 in http://* | https://*) ;; *) usage ;; esac
    if [ ! -e "$vars/MistralNetworkKey-$guid" ]; then
      echo "The menu has no key yet. Set boot.loader.mistral.networkUnlock = true, rebuild, and start this computer through the menu once. It needs a TPM 2.0." >&2
      exit 1
    fi
    [ -n "$dataset" ] || dataset=$(findmnt -no SOURCE /)
    dataset=$(zfs get -H -o value encryptionroot "$dataset")
    if [ "$dataset" = - ]; then echo "That dataset is not encrypted." >&2; exit 1; fi

    if [ -t 0 ]; then
      IFS= read -rsp "Passphrase for $dataset: " passphrase
      echo
    else
      IFS= read -r passphrase
    fi
    zfs load-key -n -L prompt "$dataset" <<< "$passphrase" > /dev/null

    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    tail -c +5 "$vars/MistralNetworkKey-$guid" | head -n 1 > "$work/key"
    # Without a thumbprint, clevis shows the server's and asks.
    config=$(jq -nc --arg url "$1" --arg thp "$thumbprint" '{url: $url} + if $thp == "" then {} else {thp: $thp} end')
    secret=$(printf %s "$passphrase" | clevis-encrypt-tang "$config" | jose jwe enc -i '{}' -I- -k "$work/key" -c)
    {
      printf '\7\0\0\0'
      if [ -e "$out" ]; then tail -c +5 "$out" | awk -F '\t' -v d="$dataset" '$1 != d'; fi
      printf '%s\t%s\n' "$dataset" "$secret"
    } > "$work/new"
    if [ -e "$out" ]; then chattr -i "$out"; fi
    cat "$work/new" > "$out"
    echo "From the next start, the menu unlocks $dataset while $1 answers."
  '';
}
