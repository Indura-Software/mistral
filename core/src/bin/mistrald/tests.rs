use super::*;
use super::systems::Entry;

#[test]
fn online_means_a_default_route() {
    let head = "Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\n";
    let local = "eth0\t0002000A\t00000000\t0001\t0\t0\t100\t00FFFFFF\n";
    let way_out = "eth0\t00000000\t0202000A\t0003\t0\t0\t100\t00000000\n";
    let zero = "0".repeat(32);
    let v6 = |dev: &str| format!("{zero} 00 {zero} 00 {zero} ffffffff 00000001 00000000 00200200 {dev}\n");
    assert!(!online("", ""));
    assert!(!online(&format!("{head}{local}"), &v6("lo")));
    assert!(online(&format!("{head}{local}{way_out}"), ""));
    assert!(online(head, &v6("eth0")));
}

fn daemon(lock: Value) -> Daemon {
    let settings = serde_json::from_value(json!({
        "gpu": "", "gpu_modules": [], "wifi_modules": [], "version": "", "ui_uid": 0, "trusted_keys": "",
        "rescue_password_hash": null, "lock_password_hash": lock, "ssh_uid": 1, "network_uid": 2, "socket_gid": 3, "auto_start": 10, "default": {"root": "a/root"}, "interface": {},
    })).unwrap();
    Daemon::new(settings, TrustedKeys::parse("v2-PVHVsEjthX66XaKQZlXU81bigPSWsVB0LoJqTWzzN9E=").unwrap())
}

#[test]
fn ssh_can_only_unlock_and_start() {
    let mut d = daemon(Value::Null);
    for ask in [
        r#"{"op":"status"}"#, r#"{"op":"stay"}"#, r#"{"op":"enter","password":""}"#, r#"{"op":"open_partition","device":"a"}"#, r#"{"op":"other","id":1}"#,
        r#"{"op":"boot","source":"a","id":"b","cmdline":"init=/bin/sh"}"#, r#"{"op":"terminal","password":""}"#, r#"{"op":"browser","password":""}"#,
        r#"{"op":"wifi_scan","password":""}"#, r#"{"op":"wifi_join","id":"a","password":""}"#, r#"{"op":"wifi_look"}"#, r#"{"op":"leave"}"#, r#"{"op":"power","action":"reboot"}"#,
    ] {
        let e = d.handle(serde_json::from_str(ask).unwrap(), Asker::Ssh).err().expect(ask);
        assert_eq!(e.to_string(), "Not allowed over SSH", "{ask}");
    }
}

#[test]
fn the_network_can_only_unlock() {
    let mut d = daemon(Value::Null);
    for ask in [r#"{"op":"status"}"#, r#"{"op":"stay"}"#, r#"{"op":"boot","source":"a","id":"b"}"#, r#"{"op":"terminal","password":""}"#, r#"{"op":"leave"}"#, r#"{"op":"power","action":"reboot"}"#] {
        let e = d.handle(serde_json::from_str(ask).unwrap(), Asker::Network).err().expect(ask);
        assert_eq!(e.to_string(), "Not allowed over the network", "{ask}");
    }
}

#[test]
fn counts_down_only_to_the_default_and_only_when_unlocked() {
    let mut d = daemon(Value::Null);
    let entry = |generation: u64, root: &str, key: Option<&str>| Entry {
        source: "a/nix".into(),
        manifest: serde_json::from_value(json!({
            "generation": generation, "specialisation": null, "label": "", "created": 0, "cmdline": "",
            "kernel": {"path": "", "sha256": ""}, "initrd": {"path": "", "sha256": ""}, "root": {"dataset": root, "encryption_root": key},
        })).unwrap(),
    };
    d.found.entries = vec![entry(9, "b/root", None)];
    d.count_down();
    assert!(d.alone.is_none(), "counted down to another system");
    d.found.entries = vec![entry(9, "b/root", None), entry(3, "a/root", Some("a")), entry(2, "a/root", Some("a"))];
    d.count_down();
    assert!(d.alone.is_none(), "counted down to a locked system");
    d.found.passphrases.insert("a".into(), Zeroizing::new("x".into()));
    d.count_down();
    assert!(matches!(&d.alone, Some((_, Alone::Start { id, .. })) if id == "3"));
    assert!(d.status(Asker::Screen)["starting"]["ms"].as_u64().unwrap() > 9000);
    d.handle(Request::Status, Asker::Screen).ok().unwrap();
    assert!(d.alone.is_some(), "asking for the status stopped it");
    d.handle(Request::Stay, Asker::Screen).ok().unwrap();
    assert!(d.alone.is_none(), "a key did not stop it");
}

#[test]
fn a_passphrase_goes_only_to_the_volume_it_opened() {
    let mut d = daemon(Value::Null);
    let blob = json!({"path": "/nix/store/k", "sha256": ""});
    let entry = |source: &str| Entry {
        source: source.into(),
        manifest: serde_json::from_value(json!({
            "generation": 1, "specialisation": null, "label": "", "created": 0, "cmdline": "", "kernel": blob, "initrd": blob,
            "root": {"dataset": "/dev/mapper/root", "encryption_root": null, "luks": "mine"},
        })).unwrap(),
    };
    let volume = |mapping: &str, identity: &str| super::systems::Volume {
        partition: serde_json::from_value(json!({"device": "/dev/sda1", "filesystem": "crypto_LUKS", "label": "", "size": 1})).unwrap(),
        mapping: mapping.into(), inside: vec![mapping.into()], beside: vec![], identity: identity.into(),
    };
    d.found.entries = vec![entry("/dev/sdb1"), entry("/dev/mapper/mine"), entry("/dev/mapper/theirs")];
    d.found.volumes = vec![volume("/dev/mapper/mine", "mine"), volume("/dev/mapper/theirs", "theirs")];
    d.found.passphrases.insert("mine".into(), Zeroizing::new("x".into()));
    let mut refused = |source: &str| d.prepare(source, "1", None, String::new()).unwrap_err().to_string();
    assert!(refused("/dev/sdb1").contains("should be encrypted but is not"));
    assert!(refused("/dev/mapper/theirs").contains("signed for another encrypted volume"));
    // Past the checks: there is nothing to mount in a test.
    assert!(!refused("/dev/mapper/mine").contains("Refusing"));
}

#[test]
fn a_locked_menu_refuses_everything_else() {
    let mut d = daemon(json!("unused"));
    for ask in [
        r#"{"op":"look"}"#, r#"{"op":"stay"}"#, r#"{"op":"open_partition","device":"a"}"#, r#"{"op":"other","id":1}"#, r#"{"op":"unlock","dataset":"a","passphrase":"b"}"#,
        r#"{"op":"boot","source":"a","id":"b"}"#, r#"{"op":"terminal","password":""}"#, r#"{"op":"browser","password":""}"#,
        r#"{"op":"wifi_scan","password":""}"#, r#"{"op":"wifi_join","id":"a","password":""}"#, r#"{"op":"wifi_look"}"#, r#"{"op":"leave"}"#, r#"{"op":"power","action":"reboot"}"#,
    ] {
        let e = d.handle(serde_json::from_str(ask).unwrap(), Asker::Screen).err().expect(ask);
        assert_eq!(e.to_string(), "The menu is locked", "{ask}");
    }
    let (status, _) = d.handle(Request::Status, Asker::Screen).ok().unwrap();
    assert_eq!((&status["screen_locked"], &status["others"]), (&json!(true), &json!([])));
}
