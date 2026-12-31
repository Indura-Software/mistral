# Test image only: three access points on a simulated radio, in their own
# network namespace. Started when QEMU sets the serial number below.
{ pkgs, ... }:
let
  accessPoints = pkgs.writeText "hostapd.conf" ''
    interface=wlan1
    driver=nl80211
    hw_mode=g
    channel=1
    ieee80211n=1
    wmm_enabled=1
    ssid=Lab Open

    bss=wlan1_1
    ssid=Lab WPA2
    wpa=2
    wpa_key_mgmt=WPA-PSK
    rsn_pairwise=CCMP
    wpa_passphrase=lab password 2

    bss=wlan1_2
    ssid=Lab WPA3
    wpa=2
    wpa_key_mgmt=SAE
    rsn_pairwise=CCMP
    ieee80211w=2
    sae_password=lab password 3
  '';
in
{
  mistral.modules = [ "mac80211_hwsim" ];
  systemd.services.wifi-ap = {
    wantedBy = [ "multi-user.target" ];
    after = [ "probe.service" ];
    path = with pkgs; [ iproute2 iw kmod hostapd dnsmasq busybox ];
    serviceConfig = {
      ExecCondition = "${pkgs.gnugrep}/bin/grep -qx mistral-wifi-test /sys/class/dmi/id/product_serial";
      StandardOutput = "file:/dev/ttyS0";
      StandardError = "file:/dev/ttyS0";
    };
    script = ''
      modprobe mac80211_hwsim radios=2
      sleep 1
      ip netns add ap
      iw phy "$(cat /sys/class/net/wlan1/phy80211/name)" set netns name ap
      in_ap() { ip netns exec ap "$@"; }
      in_ap ip link set lo up
      in_ap hostapd -B ${accessPoints}
      n=1
      for i in wlan1 wlan1_1 wlan1_2; do in_ap ip addr add 10.9.$n.1/24 dev $i; n=$((n + 1)); done
      mkdir -p /run/www; echo '<h1>It works over Wi-Fi</h1>' > /run/www/index.html
      in_ap httpd -f -vv -p 80 -h /run/www &
      echo "WIFI-AP ready"
      in_ap dnsmasq -k --port=0 --log-dhcp --log-facility=- --dhcp-leasefile=/run/leases \
        --dhcp-range=10.9.1.10,10.9.1.50 --dhcp-range=10.9.2.10,10.9.2.50 --dhcp-range=10.9.3.10,10.9.3.50
    '';
  };
}
