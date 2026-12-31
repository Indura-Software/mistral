# Wi-Fi: drivers, their firmware and wpa_supplicant.
#
# Drivers parse whatever is in the air, so anyone nearby could attack them. They are
# blacklisted, and mistrald loads the right one by name once someone chooses Network in
# recovery, when the menu no longer holds a passphrase.
{ config, lib, pkgs, ... }:
let
  makers = {
    intel = [ "iwlwifi" "iwl4965" "iwl3945" ];
    # Atheros
    qualcomm = [ "ath9k" "ath9k_htc" "ath10k_pci" "ath10k_usb" "ath11k_pci" "ath12k" "carl9170" "ar5523" ];
    # And Ralink
    mediatek = [
      "mt7601u" "mt7603e" "mt7615e" "mt7663u" "mt76x0e" "mt76x0u" "mt76x2e" "mt76x2u" "mt7921e" "mt7921u" "mt7925e" "mt7925u"
      "rt2800pci" "rt2800usb" "rt73usb" "rt61pci"
    ];
    realtek = [
      "rtl8192ce" "rtl8192cu" "rtl8192de" "rtl8192du" "rtl8192ee" "rtl8192se" "rtl8188ee" "rtl8723ae" "rtl8723be" "rtl8821ae" "rtl8xxxu"
      "rtw88_8822be" "rtw88_8822bu" "rtw88_8822ce" "rtw88_8822cu" "rtw88_8723de" "rtw88_8723du" "rtw88_8821ce" "rtw88_8821cu"
      "rtw88_8821au" "rtw88_8812au" "rtw88_8814ae" "rtw88_8814au"
      "rtw89_8851be" "rtw89_8851bu" "rtw89_8852ae" "rtw89_8852be" "rtw89_8852bu" "rtw89_8852bte" "rtw89_8852ce" "rtw89_8922ae"
    ];
    # Older Macs, Surface
    broadcom = [ "bcma" "brcmsmac" "brcmfmac" ];
    marvell = [ "mwifiex_pcie" "mwifiex_usb" ];
  };
  drivers = lib.concatMap (m: makers.${m}) config.mistral.wifi;
  only = maker: lib.optionalString (lib.elem maker config.mistral.wifi);

  # linux-firmware is mostly for other hardware. This keeps what adapters in PCs use.
  firmware = pkgs.runCommand "mistral-wifi-firmware" { nativeBuildInputs = [ pkgs.kmod ]; } ''
    out=$out/lib/firmware; mkdir -p $out
    cd ${pkgs.linux-firmware}/lib/firmware
    shopt -s nullglob
    keep() { for f in "$@"; do [ -e "$f" ] || continue; mkdir -p "$out/$(dirname "$f")"; cp -rL --no-preserve=mode "$f" "$out/$(dirname "$f")/"; done; }

    ${only "qualcomm" ''
    keep ath9k_htc carl9170* ar5523.bin ath10k/QCA6174 ath10k/QCA9377 ath10k/QCA988X ath10k/QCA9887 ath10k/QCA9888
    keep ath11k/QCA6390 ath11k/WCN6855 ath11k/QCA2066 ath12k/WCN7850
    ''}
    ${only "mediatek" ''
    keep mt7601u.bin mt7603* mt7610* mt7612* mt7615* mt7650* mt7662* mt7663*
    keep mediatek/mt7601* mediatek/mt7610* mediatek/mt7615* mediatek/mt7650* mediatek/mt7662* mediatek/mt7663* mediatek/mt7902 mediatek/mt7922 mediatek/mt7925 mediatek/WIFI_*
    keep rt2*.bin rt3*.bin rt6*.bin rt7*.bin
    ''}
    ${only "realtek" "keep rtlwifi rtw88 rtw89"}
    ${only "broadcom" "keep brcm cypress"}
    ${only "marvell" "keep mrvl/pcie* mrvl/usb*"}

    ${only "intel" ''
    # Intel ships dozens of versions for each chip. The driver names the newest
    # it supports and falls back from there, so keep the best two. It names only
    # first revisions (a0) of newer chips, so match any revision.
    mod=$(find ${lib.getOutput "modules" config.boot.kernelPackages.kernel}/lib/modules -name 'iwlwifi.ko*')
    modinfo -F firmware $mod | grep '^iwlwifi-.*\.ucode$' | sort -u > $TMPDIR/wanted
    [ -s $TMPDIR/wanted ]
    while read -r want; do
      max=''${want##*-}; max=''${max%.ucode}; max=''${max#c}
      for f in $(sed -E 's/-[a-z][0-9](-|$)/-[a-z][0-9]\1/g; s/-[a-z][0-9](-|$)/-[a-z][0-9]\1/g' <<< "''${want%-*}")-*.ucode; do
        n=''${f##*-}; n=''${n%.ucode}; n=''${n#c}
        if [ "$n" -le "$max" ]; then echo "''${f%-*} $n $f"; fi
      done
    done < $TMPDIR/wanted | sort -u | sort -k1,1 -k2,2rn | awk 'seen[$1]++ < 2 { print $3 }' > $TMPDIR/best
    for f in $(cat $TMPDIR/best); do keep "$f"; done
    keep iwlwifi-*.pnvm intel/iwlwifi/iwlwifi-*.pnvm
    ls "$out"/iwlwifi-{cc,ty,so,bz,gl}-*.ucode > /dev/null
    ''}
  '';

  supplicant = pkgs.wpa_supplicant.override { dbusSupport = false; withPcsclite = false; };
  supplicantConfig = pkgs.writeText "wpa_supplicant.conf" ''
    ctrl_interface=/run/mistral-wifi/ctl
    # Both WPA3 password methods.
    sae_pwe=2
    # Nothing is ever written back.
    update_config=0
  '';
in
{
  options.mistral.wifiModules = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    internal = true;
    default = drivers;
  };

  config = {
    mistral.modules = drivers
    # Second halves, which the drivers above load by name once they know the chip. That
    # is not a dependency the module closure could see.
    ++ lib.optionals (lib.elem "intel" config.mistral.wifi) [ "iwlmvm" "iwlmld" "iwldvm" ]
    ++ lib.optionals (lib.elem "broadcom" config.mistral.wifi) [ "brcmfmac-wcc" "brcmfmac-cyw" "brcmfmac-bca" ]
    ++ [
      # Encryption, for adapters that leave it to the kernel.
      "ccm" "gcm" "cmac" "ctr" "aesni_intel" "ghash_clmulni_intel"
    ];
    boot.blacklistedKernelModules = drivers;
    hardware.firmware = [ firmware ];
    hardware.wirelessRegulatoryDatabase = true;

    systemd.services."mistral-wifi@" = {
      description = "Wi-Fi on %I";
      serviceConfig = {
        ExecStart = "${supplicant}/bin/wpa_supplicant -i%I -Dnl80211 -c${supplicantConfig}";
        RuntimeDirectory = "mistral-wifi";
        RuntimeDirectoryMode = "0700";
        Restart = "on-failure";
        RestartSec = 1;
        NoNewPrivileges = true;
        CapabilityBoundingSet = "CAP_NET_ADMIN CAP_NET_RAW";
        RestrictAddressFamilies = "AF_UNIX AF_NETLINK AF_PACKET AF_INET AF_INET6";
        SystemCallFilter = [ "@system-service" ];
        ProtectSystem = "strict";
        ProtectHome = true;
        ProtectKernelModules = true;
        PrivateTmp = true;
        MemoryDenyWriteExecute = true;
        InaccessiblePaths = [ "-/etc/mistral" "-/run/mistral-session" "-/run/seatd.sock" ];
        LimitCORE = 0;
      };
    };
  };
}
