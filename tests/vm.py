"""Drives the built menu in QEMU with Secure Boot on, through the keyboard and the screen, as
a person would. What happened is read from the log on the serial port: comparing pictures
would fail with every change to a theme.

Each function named scenario_* is a test of its own, and its first line says what it shows.

usage: vm.py BUNDLE OUT_DIR [SCENARIO...]
"""
import json, os, re, select, shutil, socket, struct, subprocess, sys, tempfile, time, zlib
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from pathlib import Path

BUNDLE, OUT = (Path(p).resolve() for p in sys.argv[1:3])
FW = BUNDLE / "firmware"
PASSPHRASE = "correct horse"
# Seconds the page takes to draw. Nothing logs that, so it is the one thing with a fixed wait.
DRAWN = 1
RESCUE = "rescue-test-pw"
KEYS = {" ": "spc", "-": "minus", ".": "dot", "/": "slash", "=": "equal", ";": "semicolon", "\n": "ret", ",": "comma", "'": "apostrophe"}
SHIFT = {"+": "equal", ">": "dot", "<": "comma", "%": "5", "&": "7", "|": "backslash", "_": "minus", '"': "apostrophe", "*": "8", "$": "4", ":": "semicolon", "(": "9", ")": "0", "{": "bracket_left", "}": "bracket_right"}


# The machines are new each time, so their host keys mean nothing.
SSH_OPTIONS = [w for o in ("StrictHostKeyChecking=no", "UserKnownHostsFile=/dev/null", "LogLevel=ERROR", "ConnectTimeout=5") for w in ("-o", o)]


def ssh_to(port, key=None):
    """The start of an ssh command, without anything from the tester's own configuration."""
    return ["ssh", "-F", "none", "-p", str(port), *SSH_OPTIONS, *(["-i", str(key)] if key else [])]


def fleet_key(folder):
    """A copy of the test key that ssh accepts: in the source, others can read it."""
    key = Path(folder) / "ssh"
    shutil.copy(Path(__file__).parent / "fleet/ssh", key); key.chmod(0o600)
    return key


def overlay(base, path, base_format="qcow2"):
    """A disk that stores only what differs from `base`, which is large, read-only and shared by scenarios."""
    path.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", "-F", base_format, "-b", base.resolve(), path], check=True)


@contextmanager
def spare_disk(name, pool):
    """Another disk for a machine, gone afterwards."""
    disk = OUT / f"{name}.qcow2"
    overlay(BUNDLE / pool / "pool.qcow2", disk)
    try: yield disk
    finally: disk.unlink(missing_ok=True)


def png(ppm):
    """By hand, so that the tests need nothing beyond Python itself."""
    _, size, _, px = ppm.split(b"\n", 3)
    w, h = map(int, size.split())
    rows = b"".join(b"\0" + px[y * w * 3:(y + 1) * w * 3] for y in range(h))
    chunk = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


class VM:
    """`card`: the graphics card; VGA has a screen before its driver, like real ones. `usb`: starts from a USB disk. `net`: True, or {port here: port in the VM}. `screen`: None for no graphics card. `tpm`: with a TPM 2.0."""
    def __init__(self, name, *extra, pool="disk", half="pool", swappable=False, net=False, esp=None, screen=(1280, 800), tpm=False, second=False, usb=False, card="virtio-gpu-pci"):
        self.dir = OUT / name
        shutil.rmtree(self.dir, ignore_errors=True)
        self.dir.mkdir(parents=True)
        self.disk, self.esp = self.dir / "pool.qcow2", self.dir / "esp"
        overlay(BUNDLE / pool / f"{half}.qcow2", self.disk)
        base = BUNDLE / (pool if pool in ("ext4", "fleet", "luks", "luks-lvm") else "disk") / "esp.raw"
        if esp:
            # Edit a copy of the ESP the way someone holding the disk would.
            subprocess.run(["cp", "--sparse=always", base, self.esp], check=True)
            os.chmod(self.esp, 0o644)
            esp(self)
        else:
            overlay(base, self.esp, "raw")
        self.esp_format = "raw" if esp else "qcow2"
        self.extra, self.net, self.pool, self.swappable, self.screen, self.tpm = extra, net, pool, swappable, screen, None
        self.log = self.dir / "serial.log"
        # Its second head is plugged in by `plug_display`.
        self.second = second
        self.usb, self.card = usb, card
        if tpm:
            # Not in self.dir: the path of a socket can only have 107 characters.
            self.tpm = tempfile.mkdtemp()
            self.extra += ("-chardev", f"socket,id=tpm,path={self.tpm}/s", "-tpmdev", "emulator,id=tpm0,chardev=tpm", "-device", "tpm-crb,tpmdev=tpm0")

    def put(self, path, data):
        """Writes a file to the ESP copy."""
        src = self.dir / "put"
        src.write_bytes(data if isinstance(data, bytes) else data.encode())
        at = f"{self.esp}@@1M"
        parts = path.split("/")[:-1]
        for i in range(len(parts)):
            subprocess.run(["mmd", "-D", "s", "-i", at, "::/" + "/".join(parts[:i + 1])], capture_output=True)
        subprocess.run(["mcopy", "-o", "-i", at, src, f"::/{path}"], check=True)
        src.unlink()

    def __enter__(self):
        shutil.copy(FW / "vars.fd", self.dir / "vars.fd")
        os.chmod(self.dir / "vars.fd", 0o644)
        code = next(p for p in (FW / "OVMF_CODE.fd", *sorted(FW.glob("OVMF_CODE*"))) if p.exists())
        sock = self.dir / "qmp"
        if self.tpm:
            self.swtpm = subprocess.Popen(["swtpm", "socket", "--tpm2", "--tpmstate", f"dir={self.tpm}", "--ctrl", f"type=unixio,path={self.tpm}/s"])
            while not os.path.exists(f"{self.tpm}/s"): time.sleep(0.1)
        self.proc = subprocess.Popen([
            "qemu-system-x86_64", "-enable-kvm", "-machine", "q35,smm=on", "-cpu", "host", "-smp", "4", "-m", "5120",
            "-global", "driver=cfi.pflash01,property=secure,value=on",
            "-drive", f"if=pflash,format=raw,unit=0,readonly=on,file={code}",
            "-drive", f"if=pflash,format=raw,unit=1,file={self.dir}/vars.fd",
            "-drive", f"file={self.esp},format={self.esp_format},if=none,id=d0", "-device", "qemu-xhci",
            "-device", ("usb-storage" if self.usb else "virtio-blk-pci") + ",drive=d0,bootindex=0",
            "-drive", f"file={self.disk},if=none,id=d1", "-device", "usb-storage,id=genuine,drive=d1" if self.swappable else "virtio-blk-pci,drive=d1" + (",bootindex=1" if self.pool == "fleet" else ""),
            "-vga", "none", "-display", "none",
            *(["-device", f"{self.card},xres={self.screen[0]},yres={self.screen[1]}" + (",id=gpu,max_outputs=2" if self.second else "")] if self.screen else []),
            *(["-vnc", f"unix:{self.dir}/vnc,display=gpu,head=1"] if self.second else []),
            "-device", "usb-kbd,id=kbd", "-device", "usb-tablet",
            *(["-nic", "user,model=virtio-net-pci" + "".join(f",hostfwd=tcp:127.0.0.1:{a}-:{b}" for a, b in (self.net.items() if self.net is not True else []))] if self.net else ["-nic", "none"]),
            "-serial", f"file:{self.log}", "-qmp", f"unix:{sock},server,nowait", *self.extra,
        ], stderr=open(self.dir / "qemu.log", "w"))
        for _ in range(100):
            if sock.exists(): break
            time.sleep(0.1)
        self.s = socket.socket(socket.AF_UNIX); self.s.connect(str(sock))
        self.f = self.s.makefile("rw")
        self.f.readline(); self.qmp("qmp_capabilities")
        return self

    def __exit__(self, kind, err, tb):
        try:
            if err and self.screen: self.shot("failure")
        except OSError: pass  # it has turned itself off
        self.proc.kill(); self.proc.wait()
        if self.tpm: self.swtpm.kill(); self.swtpm.wait(); shutil.rmtree(self.tpm)
        self.disk.unlink(); self.esp.unlink()

    def qmp(self, cmd, **args):
        self.f.write(json.dumps({"execute": cmd, "arguments": args}) + "\n"); self.f.flush()
        while True:
            r = json.loads(self.f.readline())
            if "return" in r: return r["return"]
            if "error" in r: raise RuntimeError(r["error"])

    def key(self, *codes):
        self.qmp("send-key", keys=[{"type": "qcode", "data": c} for c in codes], **{"hold-time": 20})
        time.sleep(0.06)

    def press(self, *codes):
        """Presses each key by itself, and waits for what it does to be drawn. Nothing logs that."""
        for c in codes: self.key(c); time.sleep(DRAWN)

    def type(self, text, shift=None):
        shift = SHIFT | (shift or {})
        for c in text:
            if c in shift: self.key("shift", shift[c])
            elif c.isupper(): self.key("shift", c.lower())
            else: self.key(KEYS.get(c, c))

    def plug_display(self, width, height):
        """Gives the second display a size, the way a VNC viewer's window does."""
        with socket.socket(socket.AF_UNIX) as s:
            s.settimeout(10); s.connect(str(self.dir / "vnc")); f = s.makefile("rb")
            f.read(12); s.sendall(b"RFB 003.008\n")
            f.read(f.read(1)[0]); s.sendall(b"\1"); f.read(4)
            s.sendall(b"\1"); f.read(struct.unpack(">20xI", f.read(24))[0])
            s.sendall(struct.pack(">BxHHBxIHHHHI", 251, width, height, 1, 0, 0, 0, width, height, 0))
            time.sleep(1)

    def accent(self, head):
        """How many pixels of one display have the menu's orange."""
        ppm = self.dir / "head.ppm"
        self.qmp("screendump", filename=str(ppm), device="gpu", head=head)
        data = ppm.read_bytes(); ppm.unlink()
        return data.count(b"\xf0\x87\x24")

    def lit(self):
        """How many pixels are not black."""
        ppm = self.dir / "lit.ppm"
        self.qmp("screendump", filename=str(ppm))
        data = ppm.read_bytes(); ppm.unlink()
        return len(data) // 3 - data.count(bytes(3))

    def shot(self, name, head=0):
        ppm = self.dir / f"{name}.ppm"
        self.qmp("screendump", filename=str(ppm), **({"device": "gpu", "head": head} if self.second else {}))
        ppm.with_suffix(".png").write_bytes(png(ppm.read_bytes()))
        ppm.unlink()

    def text(self):
        return self.log.read_text(errors="replace") if self.log.exists() else ""

    def wait(self, pattern, timeout=60, since=0, times=1):
        """The `times`th match in the log, after the first `since` characters of it."""
        end = time.time() + timeout
        while time.time() < end:
            found = list(re.finditer(pattern, self.text()[since:]))
            if len(found) >= times: return found[times - 1]
            if "Enter key for" in self.text(): raise AssertionError("the target asked for the passphrase again")
            if self.proc.poll() is not None: raise RuntimeError(f"QEMU exited, see {self.dir}/qemu.log")
            time.sleep(0.25)
        raise TimeoutError(f"no {pattern!r} on serial")


def shown(vm, start=1, timeout=90):
    """The computer's `start`th start has the menu's page on the screen, with the disks read, and takes keys."""
    # The logo goes after four seconds even if a disk is slow, and the page is empty until this answer.
    for line in ("the menu can be seen", "the menu is up"): vm.wait(line, timeout, times=start)
    time.sleep(DRAWN)


def menu(vm):
    shown(vm)
    if vm.pool == "ext4" and "menu unlocked" not in vm.text():  # that image has a lock screen
        vm.type(RESCUE + "\n"); vm.wait("(?s)menu unlocked.*disks: ", 20); time.sleep(DRAWN)


def expect(ok, why):
    if not ok: raise AssertionError(why)


def unlock(vm, passphrase=PASSPHRASE):
    """Opens the selected system, which asks for its passphrase, and waits for the answer."""
    before = len(vm.text())
    vm.press("ret"); vm.type(passphrase + "\n")
    said = vm.wait(r"refused: Wrong passphrase|unlocked (?!.*over the network)", 40, since=before)[0]
    expect(said.startswith("refused") == (passphrase == "wrong"), f"{passphrase}: {said}"); time.sleep(DRAWN)


def terminal(vm, *password):
    """The terminal has been opened. Its shell says nothing until it is asked."""
    for p in password: vm.type(p + "\n")
    vm.wait("Started mistral-terminal"); time.sleep(4)


def close_recovery(vm):
    before = len(vm.text())
    vm.press("f1", "esc", "ret")
    # It looks at the disks again after that.
    vm.wait("(?s)recovery closed.*disks: ", 40, since=before); time.sleep(DRAWN)


def scenario_boot():
    """Unlock, choose the newest generation, arrive in NixOS without a second prompt."""
    with VM("boot") as vm:
        menu(vm); vm.shot("1-locked")
        vm.press("ret"); vm.shot("1-prompt"); vm.type(PASSPHRASE + "\n")
        vm.wait("(?s)rejected an entry: signature is not from a trusted key.*signature is not from a trusted key.*unlocked ")  # the planted generations 98 and 99
        time.sleep(DRAWN); vm.shot("2-unlocked")
        vm.key("ret"); time.sleep(0.7); vm.shot("3-booting")
        m = vm.wait(r"TARGET-BOOTED root=(\S+) key=(\S+) cmdline=(.*)", 90)
        expect(m[1] == "rpool/crypt/root" and m[2] == "available", m[0])
        expect("mistral.test" not in m[3], "booted the wrong entry")


def film(vm, until):
    """What the screen shows, each time that changes, until `until` says so or the VM is gone."""
    start, seen = time.time(), []
    ppm = vm.dir / "now.ppm"
    while not until() and time.time() - start < 60:
        try: vm.qmp("screendump", filename=str(ppm))
        except Exception: break
        data = ppm.read_bytes()
        w, h = map(int, data.split(b"\n", 2)[1].split()); px = data[-w * h * 3:]
        orange = b"\xf0\x87\x24"
        rows = [px[y * w * 3:(y + 1) * w * 3] for y in range(0, h, 4)]
        top, middle = rows[:h // 48], rows[h // 10:h * 3 // 20]
        what = ("menu" if any(orange * (w // 8) in r for r in rows)  # the selected row
            # Linux begins at the top. QEMU has a text of its own, in the middle, while no driver has the screen.
            else "text" if px[:h // 4 * w * 3].count(b"\xaa" * 3) > 20
            else "part of the menu" if any(orange in r for r in top)
            else "logo" if any(orange * 3 in r for r in middle)
            else "white" if min(px[:30000]) > 200 else "empty")
        if not seen or seen[-1][0] != what:
            seen.append((what, round(time.time() - start, 2))); (vm.dir / f"{len(seen):02}-{what}.png".replace(" ", "-")).write_bytes(png(data))
    print(vm.dir.name + ":", ", ".join(f"{w} {t}s" for w, t in seen), flush=True)
    return [w for w, _ in seen]


def scenario_first_screen():
    """From the firmware to the menu there is only the logo, and then all of the menu at once."""
    with VM("first_screen", screen=(2560, 1600), card="virtio-vga") as vm:
        end = []
        def done():
            if not end and "the menu can be seen" in vm.text(): end.append(time.time() + 2)
            return end and time.time() > end[0]
        seen = film(vm, done)
        expect("logo" in seen and seen[-1] == "menu", f"no logo or no menu: {seen}")
        after = seen[seen.index("logo"):]
        expect(not {"text", "white", "part of the menu"} & set(after), f"something else in between: {after}")
        # NixOS adds a level of its own, and the last one counts.
        expect(re.findall(r"loglevel=(\d)", vm.wait(r"PROBE cmdline=(.*)")[1])[-1] == "3", "the kernel may write on the screen")


def scenario_specialisation():
    """A wrong passphrase first, then the second row by keyboard."""
    with VM("specialisation") as vm:
        menu(vm)
        unlock(vm, "wrong"); vm.shot("1-wrong")
        vm.type(PASSPHRASE + "\n"); vm.wait("unlocked "); time.sleep(DRAWN); vm.shot("2-unlocked")
        vm.key("down"); vm.key("ret")
        m = vm.wait(r"TARGET-BOOTED .*cmdline=(.*)", 90)
        expect("mistral.test=specialisation" in m[1], m[0])


EVIL_UNIT = "[Service]\nExecStart=/bin/sh -c 'touch /run/evil-unit'\n[Install]\nWantedBy=multi-user.target\n"
SMBIOS = [
    "-smbios", "type=11,value=io.systemd.stub.kernel-cmdline-extra=evil.smbios=1",
    "-smbios", "type=11,value=io.systemd.credential:tmpfiles.extra=f /run/evil-smbios",
    "-fw_cfg", "name=opt/io.systemd.credentials/tmpfiles.extra,string=f /run/evil-fwcfg",
]


def plant(vm):
    creds = {"tmpfiles.extra.cred": "f /run/evil-cred\n", "systemd.extra-unit.evil.service.cred": EVIL_UNIT}
    for name, data in creds.items():
        vm.put(f"EFI/BOOT/BOOTX64.EFI.extra.d/{name}", data)
        vm.put(f"loader/credentials/{name}", data)
    vm.put("EFI/BOOT/BOOTX64.EFI.extra.d/evil.raw", b"not really a sysext")
    vm.put("EFI/BOOT/BOOTX64.EFI.extra.d/evil.confext.raw", b"not really a confext")


def probe(vm):
    vm.wait("PROBE done", 60)
    return dict(re.findall(r"PROBE (\w+)=(.*?)\r?\n", vm.text()))


def scenario_hostile_inputs():
    """Every unsigned channel at once: ESP files, SMBIOS strings, fw_cfg."""
    with VM("hostile_inputs", *SMBIOS, esp=plant) as vm:
        p = probe(vm)
        expect("evil" not in p["cmdline"], f"command line changed: {p['cmdline']}")
        for k in ("credentials", "stub", "evil"): expect(not p[k].strip(), f"{k}: {p[k]}")
        expect('"us"' in p["layout"], p["layout"])
        menu(vm); vm.shot("menu")


def scenario_control_stock_stub():
    """The same attack against systemd's own stub has to succeed, or the test above proves nothing."""
    def esp(vm):
        plant(vm)
        vm.put("EFI/BOOT/BOOTX64.EFI", (BUNDLE / "control").read_bytes())
    with VM("control_stock_stub", *SMBIOS, esp=esp) as vm:
        p = probe(vm)
        expect("evil.smbios=1" in p["cmdline"], "the stock stub ignored the SMBIOS string")


def scenario_modified_efi():
    """One changed byte in the EFI file: the firmware must refuse it."""
    def esp(vm):
        efi = vm.dir / "efi"
        subprocess.run(["mcopy", "-i", f"{vm.esp}@@1M", "::/EFI/BOOT/BOOTX64.EFI", efi], check=True)
        data = bytearray(efi.read_bytes()); data[len(data) // 2] ^= 1; efi.unlink()
        vm.put("EFI/BOOT/BOOTX64.EFI", bytes(data))
    with VM("modified_efi", esp=esp) as vm:
        time.sleep(25); vm.shot("firmware")
        expect("mistral" not in vm.text().lower(), "a modified image started")


def large(esp):
    """The path of the menu's second file on an ESP, and its bytes."""
    for d in ("BOOT", "mistral"):
        found = re.findall(r"[0-9a-f]{64}\.img", subprocess.run(["mdir", "-b", "-i", f"{esp}@@1M", f"::/EFI/{d}"], capture_output=True, text=True).stdout)
        if found:
            path = f"EFI/{d}/{found[0]}"
            return path, subprocess.run(["mcopy", "-i", f"{esp}@@1M", f"::/{path}", "-"], check=True, capture_output=True).stdout
    raise AssertionError("no second file")


def scenario_large_file():
    """The second file: a changed, cut off or missing one is refused, and one on another disk is found."""
    def without(vm): subprocess.run(["mdel", "-i", f"{vm.esp}@@1M", f"::/{large(vm.esp)[0]}"], check=True)
    def changed(vm):
        path, data = large(vm.esp); data = bytearray(data); data[len(data) // 2] ^= 1; vm.put(path, bytes(data))
    def changed_list(vm):
        # The hashes it is checked with are at its end.
        path, data = large(vm.esp); data = bytearray(data); data[-100] ^= 1; vm.put(path, bytes(data))
    def cut(vm):
        path, data = large(vm.esp); vm.put(path, data[:len(data) // 2])
    def refused(name, esp, why):
        with VM(f"large_file-{name}", esp=esp, card="VGA") as vm:
            vm.wait(rf"Mistral could not start: its second file \([0-9a-f]{{8}}\.\.\.img\) is {why}", 60); time.sleep(2); vm.shot("refused")
            expect(vm.lit() > 1000, "the screen does not say so")
            expect("systemd" not in vm.text(), "it started")
    def other_disk():
        # The one it starts from has a damaged file, and a USB disk a good one.
        good = OUT / "large_file-other.raw"
        subprocess.run(["cp", "--sparse=always", BUNDLE / "disk/esp.raw", good], check=True)
        try:
            with VM("large_file-other", "-drive", f"file={good},format=raw,if=none,id=d2", "-device", "usb-storage,drive=d2,bootindex=9", esp=changed) as vm: menu(vm)
        finally: good.unlink()
    def usb():
        with VM("large_file-usb", usb=True) as vm: menu(vm)
    with ThreadPoolExecutor(2) as pool:
        for f in [pool.submit(refused, "changed", changed, "damaged"), pool.submit(refused, "cut", cut, "damaged"), pool.submit(refused, "list", changed_list, "damaged"),
                  pool.submit(refused, "without", without, "missing"), pool.submit(other_disk), pool.submit(usb)]: f.result()


def scenario_plaintext_root():
    """A pool with a genuine signed entry but an unencrypted root of the same name."""
    with VM("plaintext_root", pool="plaintext") as vm:
        menu(vm); vm.shot("1-menu"); vm.press("ret"); vm.key("ret")
        vm.wait("refused: The root dataset should be encrypted but is not")
        time.sleep(1); vm.shot("2-refused")
        expect("TARGET" not in vm.text() and "Stopping mistral-session" not in vm.text(), "it booted")


def scenario_tampered_kernel():
    """A genuine signed entry whose kernel file was changed on disk."""
    with VM("tampered_kernel", pool="tampered") as vm:
        menu(vm); vm.shot("menu"); unlock(vm); vm.key("ret")
        vm.wait("refused: .*does not match its signed hash")
        time.sleep(1); vm.shot("refused")
        expect("Stopping mistral-session" not in vm.text(), "it booted")


def scenario_power():
    """The arrow keys reach every choice in the power menu."""
    with VM("power") as vm:
        menu(vm); vm.shot("1-menu"); vm.press("f10"); vm.shot("2-power")
        vm.press("down", "down", "up"); vm.shot("3-shut-down")
        vm.key("ret")
        expect("text" not in film(vm, lambda: vm.proc.poll() is not None), "there was text while it turned off")
        vm.proc.wait(20)


def scenario_uhd():
    """Everything is drawn larger on a 4K display, and typing still keeps up."""
    with VM("uhd", screen=(3840, 2160)) as vm:
        vm.wait(r"display \S+: scale 1\.875"); menu(vm); vm.shot("1-menu")
        vm.press("f9"); vm.shot("1-recovery"); vm.press("ret")
        vm.type("not the password\n"); t = time.time(); vm.wait("refused: Wrong rescue password")
        print(f"uhd: password handled {time.time() - t:.1f}s after it was typed", flush=True)
        expect(time.time() - t < 5, "typing falls behind")
        time.sleep(1.5); terminal(vm, RESCUE); vm.shot("2-terminal")
        vm.press("f1"); vm.shot("3-recovery")


def scenario_sizes():
    """Between 1080p and 4K the menu grows with the display, and on a small one it still fits."""
    for name, screen, scale in [("1440p", (2560, 1440), r"1\.25"), ("ultrawide", (3440, 1440), r"1\.25"), ("small", (800, 600), None), ("upright", (1080, 1920), None)]:
        with VM("sizes-" + name, screen=screen) as vm:
            if scale: vm.wait(rf"display \S+: scale {scale}\b")
            menu(vm); vm.shot("1-menu")
            expect(scale or not re.search(r"display \S+: scale", vm.text()), "a small display was scaled")


def scenario_monitors():
    """Two displays: the menu, the keyboard and recovery are on the chosen one, and on the other while it is unplugged."""
    with VM("monitors", pool="luks", second=True) as vm:
        vm.plug_display(1024, 1280)
        def on(head, name, both=True):
            for h in (0, 1) if both else (head,): vm.shot(f"{name}-display{h + 1}", h)
            # The bar has a little orange on both.
            here, there = vm.accent(head), vm.accent(1 - head) if both else 0
            expect(here > 5000 > there, f"{name}: {here} orange pixels where the menu should be, {there} on the other")
        menu(vm); on(1, "1-chosen")
        vm.press("f9", "ret"); terminal(vm, RESCUE)
        for h in (0, 1): vm.shot(f"2-terminal-display{h + 1}", h)
        vm.type("export SWAYSOCK=$(ls /run/mistral-session/sway-ipc*); PATH=$PATH:$(ls -d /nix/store/*-sway-unwrapped-*/bin | head -1)\n")
        vm.type("w() { echo $(swaymsg -r -t get_workspaces | grep -E 'name|output|focused') $1. > /dev/ttyS0; }\n")
        def where(name):
            vm.type(f"w {name}\n"); return re.sub(r' |"focused":(true|false),', "", vm.wait(rf'("name".*) {name}\.', 10)[1])
        expect('"name":"F2","output":"Virtual-2"' in (at := where("before")), f"recovery is on another display: {at}")
        # Off as if unplugged. A new size makes the kernel look again.
        vm.type("echo off > /sys/class/drm/card0-Virtual-2/status\n"); vm.plug_display(1024, 1200); time.sleep(3); vm.shot("3-off-terminal")
        vm.key("f2"); at = where("off"); expect("Virtual-2" not in at and '"F1"' in at and '"F2"' in at, f"not moved: {at}")
        vm.press("f1"); on(0, "4-off", both=False)
        vm.press("f2"); vm.type("echo detect > /sys/class/drm/card0-Virtual-2/status\n"); vm.plug_display(1024, 1280); time.sleep(3)
        vm.key("f2"); at = where("on"); expect(at.count("Virtual-2") >= 2, f"not moved back: {at}")
        close_recovery(vm); on(1, "5-back")
        unlock(vm, "wrong")


def scenario_late_keyboard():
    """A keyboard plugged in while the menu is up works, with the first one gone."""
    with VM("late_keyboard", pool="luks") as vm:
        menu(vm)
        vm.qmp("device_add", driver="usb-kbd", id="late"); time.sleep(2); vm.qmp("device_del", id="kbd"); time.sleep(3)
        unlock(vm, "wrong")


def scenario_offline_menu():
    """Whatever runs in the menu's session cannot open a network socket, where root in the terminal can."""
    with VM("offline_menu", pool="luks") as vm:
        menu(vm)
        vm.press("f9", "ret"); terminal(vm, RESCUE)
        vm.type("export SWAYSOCK=$(ls /run/mistral-session/sway-ipc*); PATH=$PATH:$(ls -d /nix/store/*-sway-unwrapped-*/bin | head -1)\n")
        # The same try twice: started by the compositor, and from here. Nothing listens there.
        attempt = "bash -c 'exec 3<>/dev/tcp/127.0.0.1/9'"
        vm.type(f'swaymsg exec "{attempt} 2> /run/mistral-session/tried"; sleep 2; echo MENU $(cat /run/mistral-session/tried) END > /dev/ttyS0\n')
        got = vm.wait("MENU (.*) END", 15)[1]; expect("Address family not supported" in got, f"the menu's session got a socket: {got}")
        vm.type(f"{attempt} 2> /run/tried; echo ROOT $(cat /run/tried) END > /dev/ttyS0\n")
        got = vm.wait("ROOT (.*) END", 15)[1]; expect("refused" in got, f"the check itself does not work: {got}")
        # The page and the compositor are under the filter too.
        vm.type("for p in $(pgrep -u mistral-ui); do grep Seccomp: /proc/$p/status; done | sort | uniq -c > /dev/ttyS0; echo LISTED > /dev/ttyS0\n"); vm.wait("LISTED", 10)
        kinds = set(re.findall(r"\d+ Seccomp:\s+(\d)", vm.text())); expect(kinds == {"2"}, f"some of the menu's processes are not filtered: {kinds}")


def scenario_opengl():
    """With OpenGL: the menu, Ghostty and the browser, in tabs and side by side, and the way back when drawing fails."""
    with VM("opengl", pool="ext4", net=True) as vm:
        vm.wait("drawing with the graphics card"); menu(vm); vm.shot("1-menu")
        vm.press("f9"); vm.key("ret"); terminal(vm); time.sleep(4); vm.shot("2-terminal")
        vm.type("pgrep -l ghostty > /dev/ttyS0\n"); vm.wait(r"(?m)^\d+ \.?ghostty", 20)
        vm.press("f1", "f9"); vm.key("right"); vm.key("right"); vm.key("ret")
        vm.wait("Started mistral-browser", 60); time.sleep(4); vm.type("example.com\n"); time.sleep(8); vm.shot("3-tabs")
        vm.key("meta_l", "s"); time.sleep(3); vm.shot("4-side-by-side")
        vm.key("meta_l", "left"); time.sleep(1); vm.key("meta_l", "s"); time.sleep(2); vm.shot("5-terminal-tab")
        vm.type("pkill -9 -u mistral-ui WebKitWebProces\n")
        vm.wait("drawing with the processor from now on", 30)
        # Only the page started again, not the service.
        vm.wait("the menu can be seen", 30, times=2); time.sleep(DRAWN); vm.shot("6-after")
        expect(vm.text().count("Started mistral-session") == 2, "the menu did not start again")


def scenario_ext4():
    """No ZFS, custom components: find and start a signed NixOS on an ext4 partition."""
    with VM("ext4", pool="ext4") as vm:
        expect('"gb"' in probe(vm)["layout"], "keyboard layout not applied")
        shown(vm); vm.shot("0-lock")
        for key in ("f9", "ret", "f10", "ret"): vm.key(key)
        vm.type("wrong"); vm.shot("0-lock-typing"); vm.key("ret"); vm.wait("refused: Wrong password", 20); time.sleep(0.5); vm.shot("0-lock-wrong")
        expect("Started mistral-terminal" not in vm.text(), "the lock screen let recovery open")
        time.sleep(2)
        menu(vm); vm.shot("1-menu")
        # Its default partition is already open. Nobody touches anything from here.
        time.sleep(10); vm.shot("2-counting-down")
        expect("TARGET" not in vm.text(), "it did not wait")
        vm.wait("starting /dev/vdb1 1 by itself", 30)
        m = vm.wait(r"TARGET-BOOTED root=(\S+)", 90)
        expect(m[1].startswith("/dev/"), m[0])


def scenario_luks():
    """An encrypted partition: a wrong passphrase, then in without a second prompt. On the firmware's picture, as with `gpu = "none"`."""
    with VM("luks", pool="luks", card="VGA") as vm:
        menu(vm); vm.wait("disks: 0 partitions, 1 locked", 10); vm.shot("1-locked")
        unlock(vm, "wrong"); vm.shot("2-wrong")
        vm.type(PASSPHRASE + "\n"); vm.wait(r"unlocked /dev/vdb1", 30); vm.wait(r"opened /dev/mapper/mistral-\w+: 2 entries", 10); time.sleep(DRAWN); vm.shot("3-unlocked")
        vm.key("ret")
        vm.wait(r"(?s)Finished \S*Forget the key from Mistral.*Mounting \S*/sysroot\b", 60)
        m = vm.wait(r"TARGET-BOOTED root=(\S+) .*left=(\S*)", 90)
        expect(m[1] == "/dev/mapper/cryptroot", m[0]); expect(m[2] == "none", f"the passphrase was left behind: {m[2]}")


def scenario_luks_lvm():
    """LVM inside: only the volume with a system is listed, and it starts without a second prompt."""
    with VM("luks_lvm", pool="luks-lvm") as vm:
        menu(vm); vm.wait("disks: 0 partitions, 1 locked", 10)
        unlock(vm); vm.wait("opened /dev/mapper/lab-root: 2 entries", 30); vm.wait("opened /dev/mapper/lab-home: 0 entries", 10); vm.shot("1-unlocked")
        # Recovery lets go of all of it, and it opens again after.
        vm.press("f9", "ret"); terminal(vm, RESCUE)
        vm.type("echo LEFT=$(dmsetup ls | grep -c .) $(dmsetup ls | head -1) > /dev/ttyS0\n"); m = vm.wait("LEFT=(.*)", 10)
        expect("No devices" in m[1], f"still open beside the terminal: {m[1]}")
        close_recovery(vm)
        unlock(vm); vm.wait("opened /dev/mapper/lab-root: 2 entries", 30, times=2); vm.key("ret")
        m = vm.wait(r"TARGET-BOOTED root=(\S+) .*left=(\S*)", 90)
        expect(m[1] == "/dev/mapper/lab-root", m[0]); expect(m[2] == "none", f"the passphrase was left behind: {m[2]}")


def scenario_luks_twin():
    """A copy of the encrypted disk with another key inside: refused by the menu, and by the system it starts."""
    with spare_disk("luks-twin", "luks-twin") as twin:
        with VM("luks_twin", pool="luks-twin") as vm:
            menu(vm); unlock(vm); vm.wait("unlocked /dev/vdb1", 30); vm.key("ret")
            vm.wait("refused: It was signed for another encrypted volume", 20); time.sleep(1); vm.shot("1-menu")
            expect("Stopping mistral-session" not in vm.text(), "it booted")
        with VM("luks_swap", pool="luks", swappable=True) as vm:
            # The genuine disk goes and the other one comes, right after the menu has let go of it.
            vm.qmp("blockdev-add", **{"driver": "qcow2", "node-name": "n9", "file": {"driver": "file", "filename": str(twin)}})
            # On USB, it can be there later than the menu.
            menu(vm); vm.wait("1 locked"); time.sleep(DRAWN); unlock(vm); vm.wait("unlocked /dev/", 30); vm.key("ret"); vm.wait("Stopping mistral-session", 30)
            vm.qmp("device_del", id="genuine"); vm.qmp("device_add", driver="usb-storage", id="twin", drive="n9")
            vm.wait("is not on the encrypted volume this system was signed for", 90); vm.shot("2-system")
            vm.wait("Power down|Power-Off|Powering off", 40)
            expect("TARGET" not in vm.text(), "it booted")


def scenario_switch():
    """Two locked datasets and a partition: move between them, then start the one on the partition."""
    with spare_disk("switch-ext4", "ext4") as disk:
        with VM("switch", "-drive", f"file={disk},if=none,id=d2", "-device", "virtio-blk-pci,drive=d2") as vm:
            menu(vm); vm.shot("1-list")
            expect("opening /dev" not in vm.text(), "a partition was mounted before it was chosen")
            unlock(vm); vm.wait("rejected an entry"); vm.shot("2-first-unlocked")
            vm.press("right", "down"); vm.shot("3-second")
            unlock(vm, "wrong"); vm.shot("4-second-wrong")
            vm.press("esc", "down"); vm.key("ret")
            # Without this in the log, the check above proves nothing.
            vm.wait("(?s)opening /dev/vdc1.*opened /dev/vdc1", 20); time.sleep(DRAWN); vm.shot("5-partition")
            vm.press("right", "up", "up"); vm.shot("6-back-to-first")
            vm.press("down", "down", "ret"); vm.key("ret")
            m = vm.wait(r"TARGET-BOOTED root=(\S+)", 90)
            expect(m[1].startswith("/dev/"), m[0])


def scenario_damaged():
    """Nothing to start: damaged partitions are reported, and a filesystem nobody installs NixOS on still opens."""
    with VM("damaged", pool="damaged") as vm:
        menu(vm); vm.shot("1-list")
        vm.wait("pool lost failed", 5)
        for _ in range(4): vm.key("up")
        for i in range(3):
            vm.key("down"); vm.key("ret"); time.sleep(2.5); vm.shot(f"2-row-{i + 1}")
        vm.wait("damaged: /dev/vdb1", 5)
        vm.wait("opened /dev/vdb2: 0 entries", 5)
        expect("opening /dev/vdb3" not in vm.text(), "tried to open a partition with no filesystem")
        vm.shot("3-nothing")


def scenario_plug():
    """A disk plugged in while the menu is open appears by itself, and leaves again."""
    with spare_disk("plug-ext4", "ext4") as disk:
        with VM("plug") as vm:
            menu(vm); vm.wait("disks: 0 partitions, 2 locked", 10); unlock(vm); vm.shot("0-counting-down"); vm.key("up")
            vm.qmp("blockdev-add", **{"driver": "qcow2", "node-name": "n9", "file": {"driver": "file", "filename": str(disk)}})
            vm.qmp("device_add", driver="usb-storage", id="stick", drive="n9")
            vm.wait("disks: 1 partitions, 1 locked, 2 entries", 20); time.sleep(1); vm.shot("1-plugged")
            vm.qmp("device_del", id="stick")
            vm.wait("(?s)disks: 1 partitions.*disks: 0 partitions, 1 locked, 2 entries", 20); time.sleep(1); vm.shot("2-gone")
            vm.key("ret"); vm.wait(r"TARGET-BOOTED root=rpool/crypt/root", 90)


def scenario_other_system():
    """While the pool is still locked, start another disk's boot loader through the firmware."""
    second = OUT / "other_system-disk"
    OUT.mkdir(parents=True, exist_ok=True)
    def make(vm):
        # A disk whose loader is the control image: its command line shows the SMBIOS marker.
        subprocess.run(["cp", "--sparse=always", BUNDLE / "disk/esp.raw", second], check=True)
        os.chmod(second, 0o644)
        keep, vm.esp = vm.esp, second
        vm.put("EFI/BOOT/BOOTX64.EFI", (BUNDLE / "control").read_bytes())
        vm.esp = keep
    disk = ["-drive", f"file={second},format=raw,if=none,id=d2", "-device", "virtio-blk-pci,drive=d2,bootindex=1"]
    try:
        with VM("other_system", *SMBIOS[:2], *disk, esp=make) as vm:
            menu(vm); vm.shot("1-menu")
            expect("evil.smbios" not in vm.text(), "started the wrong disk")
            vm.press("down", "down", "ret"); vm.shot("2-selected"); vm.key("ret")
            vm.wait(r"PROBE cmdline=.*evil\.smbios=1", 60)
    finally:
        second.unlink(missing_ok=True)


def scenario_open_terminal():
    """Without a recovery password the shell just opens, and nothing can be unlocked until recovery is closed."""
    with VM("open_terminal", pool="ext4") as vm:
        menu(vm); vm.press("f9"); vm.shot("1-recovery")
        vm.key("ret"); terminal(vm)
        vm.type("echo SHELL uid=$(id -u) > /dev/ttyS0\n"); vm.wait("SHELL uid=0", 10)
        # Ask the service directly, as the interface's user, for each thing it must now refuse.
        asks = ['{"op":"look"}', '{"op":"open_partition","device":"a"}', '{"op":"unlock","dataset":"a","passphrase":"b"}', '{"op":"boot","source":"a","id":"b"}']
        for i, ask in enumerate(asks, 1):
            vm.type("setpriv --reuid mistral-ui --clear-groups curl -sm 2 --unix-socket /run/mistral/daemon.sock "
                    f"telnet://a < <(echo '{ask}'; sleep 1)\n", shift={'"': "2"})  # this machine has a British keyboard
            end = time.time() + 10
            while vm.text().count("refused: Close recovery first") < i:
                expect(time.time() < end, f"not refused: {ask}"); time.sleep(0.2)
        vm.press("f1"); vm.shot("2-menu")
        close_recovery(vm); before = len(vm.text()); vm.key("ret"); vm.wait("opened /dev/vdb1", 20, since=before); time.sleep(DRAWN); vm.shot("3-opened")
        # No passphrase and no recovery password on this machine: parameters are free to edit.
        vm.press("e"); vm.type(" mistral.edited"); vm.shot("4-edited"); vm.key("ret")
        m = vm.wait(r"TARGET-BOOTED .*cmdline=(.*)", 90)
        expect("mistral.edited" in m[1], m[0])


def rescue(vm, browser=False):
    menu(vm)
    vm.press("f9"); vm.shot("1-recovery")
    if browser: vm.key("right"); vm.key("right")
    vm.press("ret"); vm.shot("1-prompt")
    vm.type("not the password\n"); vm.wait("refused: Wrong rescue password"); time.sleep(DRAWN)
    vm.type(RESCUE + "\n")


def scenario_terminal():
    """The rescue shell can import the pool for writing and enter the system."""
    with VM("terminal") as vm:
        rescue(vm); terminal(vm)
        vm.type("zpool import -R /mnt rpool\n"); time.sleep(3)
        vm.type(f"echo {PASSPHRASE} | zfs load-key rpool/crypt\n"); time.sleep(3)
        vm.type("mount -t zfs rpool/crypt/root /mnt\n"); time.sleep(1)
        vm.type("mount -t zfs rpool/crypt/nix /mnt/nix\n"); time.sleep(1)
        vm.type("touch /mnt/rescued && echo RESCUE uid=$(id -u) home=$(stat -c %a:%u $HOME) $(ls /mnt/rescued) > /dev/ttyS0\n")
        vm.wait(r"RESCUE uid=0 home=700:0 /mnt/rescued", 15); vm.shot("2-terminal")
        # Everything is still mounted for writing. Close recovery and start the system.
        close_recovery(vm); vm.shot("3-closed"); expect("Stopped mistral-terminal" in vm.text(), "terminal still open")
        unlock(vm); vm.shot("4-unlocked"); vm.key("ret")
        vm.wait(r"TARGET-BOOTED root=rpool/crypt/root key=available", 90)


def scenario_browser():
    """The browser opens empty, loads a page, is isolated, and a system can be started afterwards."""
    with VM("browser", net=True) as vm:
        rescue(vm, browser=True)
        vm.wait("Started mistral-browser", 60); time.sleep(3); vm.shot("2-browser")
        vm.type("example.com\n"); time.sleep(6); vm.shot("3-page")
        vm.press("f1"); vm.shot("4-menu")
        # The recovery password was given once, so this session does not ask again.
        vm.press("f9"); vm.key("ret"); terminal(vm)
        # What the browser's own user can reach, from inside its sandbox.
        inside = "nsenter -t $(pgrep -u mistral-web mistral-view) -m -S 1501 -G 1501 "
        vm.type("sock=/run/mistral-web-socket/wayland\n")
        vm.type("n() { grep -c -e virtual_keyboard -e screencopy -e security_context; }\n")
        vm.type("a=$(WAYLAND_DISPLAY=/run/mistral-session/wayland-1 wayland-info | n)\n")
        vm.type("b=$(WAYLAND_DISPLAY=$sock wayland-info | n)\n")
        vm.type(f"c=$({inside}ls /run/mistral /run/mistral-session /etc/mistral 2>/dev/null | wc -l)\n")
        vm.type(f"d=$({inside}stat -c %u /run/mistral-web)\n")  # its own folder: proves the check runs
        vm.type("echo ISOLATION trusted=$a browser=$b files=$c own=$d > /dev/ttyS0\n")
        time.sleep(1); vm.shot("5-both")
        m = vm.wait(r"ISOLATION trusted=(\d*) browser=(\d*) files=(\d*) own=(\d*)", 15)
        expect(int(m[1]) > 0 and m[4] == "1501" and m[2] == "0" and m[3] == "0", m[0])
        close_recovery(vm); vm.shot("6-closed")
        expect("Stopped mistral-browser" in vm.text(), "browser still open")
        unlock(vm); vm.key("ret"); vm.wait(r"TARGET-BOOTED root=rpool/crypt/root key=available", 90)


def scenario_ssh():
    """Unlocked and started over SSH, by the right key only, and without giving anyone more than that."""
    with tempfile.TemporaryDirectory() as tmp, VM("ssh", *second_disk(tmp), pool="fleet", net={2232: 2222, 2233: 22}, tpm=True) as vm:
        key = fleet_key(tmp)
        base = [*ssh_to(2232), "-o", "BatchMode=yes"]
        to = [*base, "-i", str(key), "unlock@127.0.0.1"]
        def run(command, text=""): return subprocess.run(command, input=text, capture_output=True, text=True, timeout=60)
        def host_key(): return run(["ssh-keyscan", "-p", "2232", "-t", "ed25519", "127.0.0.1"]).stdout.split("ssh-ed25519 ")[-1].strip()
        def starts(n): shown(vm, n, 120)

        starts(1); expect("ordering cycle" not in vm.text(), "units wait for each other"); first = host_key(); expect(len(first) > 40, "no host key"); vm.shot("1-menu")
        r = run([*base, "unlock@127.0.0.1"]); expect("Permission denied" in r.stderr, f"without a key: {r}")
        r = run([*to[:-1], "root@127.0.0.1"]); expect("Permission denied" in r.stderr, f"as root: {r}")
        for command in ([*to, "id; cat /etc/passwd"], to):  # a command is ignored
            r = run(command, "wrong\n"); expect(r.returncode == 1 and r.stdout == "" and "Wrong passphrase" in r.stderr, r)
        r = run([*to[:-1], "-W", "127.0.0.1:2222", to[-1]]); expect("SSH-2.0" not in r.stdout, f"forwarded: {r}")

        # Whoever opens the terminal gets a root shell, but not the host key.
        rescue(vm); terminal(vm)
        vm.type("tail -c +5 /sys/firmware/efi/efivars/MistralSshHostKey-* | tail -n +2 > sealed; systemd-creds decrypt --name=mistral-ssh sealed out\n"); time.sleep(4); vm.shot("2-sealed")
        vm.type("echo SEALED bytes=$(stat -c %s sealed) opened=$(ls out | wc -l) left=$(ls /run/mistral-ssh/key | wc -l) > /dev/ttyS0\n")
        m = vm.wait(r"SEALED bytes=(\d+) opened=(\d) left=(\d)", 10); expect(int(m[1]) > 500 and m[2] == m[3] == "0", m[0])
        expect(run([*to], "correct horse\n").returncode != 0, "SSH still answers beside a root shell")

        vm.qmp("system_reset"); starts(2)
        expect(host_key() == first, "the host key changed")
        # At a terminal: a wrong passphrase, the right one, then a choice of generation.
        p = subprocess.Popen([*to[:-1], "-tt", to[-1]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        seen = b""
        def until(text):
            nonlocal seen
            end = time.time() + 30
            while text not in seen:
                expect(time.time() < end and p.poll() is None, f"no {text}: {seen}")
                if select.select([p.stdout], [], [], 1)[0]: seen += os.read(p.stdout.fileno(), 4096)
            time.sleep(0.5); seen = b""
        def say(text): p.stdin.write(text.encode() + b"\n"); p.stdin.flush()
        until(b"Passphrase for rpool/crypt: "); say("wrong"); until(b"Passphrase for rpool/crypt: "); say(PASSPHRASE)
        until(b"Start [1]: "); time.sleep(4);  # the menu looks for news every three seconds
        vm.shot("3-unlocked-from-afar")
        # The person at the keyboard never typed the passphrase, so they get no root shell out of it.
        vm.press("ret"); vm.key("e"); vm.type(" init=/bin/sh\n")
        vm.wait("refused: It was unlocked over the network", 10); time.sleep(1); vm.shot("4-no-edits")
        say("1"); vm.wait(r"TARGET-BOOTED root=rpool/crypt/root key=available", 90)

        inside = [*ssh_to(2233, key), "-o", "BatchMode=yes", "root@127.0.0.1"]
        for _ in range(30):
            r = run([*inside, "mistral-sign ssh-host-key"])
            if r.returncode == 0: break
            time.sleep(1)
        expect(r.stdout.split()[1] == first, f"another host key: {r}")
        run([*inside, "systemctl reboot"]); starts(3)
        r = run(to, PASSPHRASE + "\n"); expect(r.returncode == 0 and "Starting rpool/crypt/root" in r.stdout, r)
        vm.wait(r"(?s)TARGET-BOOTED.*TARGET-BOOTED root=rpool/crypt/root key=available", 90)
        expect(PASSPHRASE not in vm.text(), "the passphrase was logged")


def scenario_tang():
    """Unlocked and started with nobody there, while the Tang server answers, and never for whoever opens a terminal."""
    tangd = Path(shutil.which("tang-show-keys")).resolve().parent.parent / "libexec/tangd"
    with tempfile.TemporaryDirectory() as tmp, VM("tang", *second_disk(tmp), pool="fleet", net={2252: 22}, tpm=True) as vm:
        key = fleet_key(tmp); keys = Path(tmp) / "keys"; keys.mkdir()
        def server(): return subprocess.Popen([tangd, "-l", "-p", "7500", keys], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        def inside(command, text=""):
            return subprocess.run([*ssh_to(2252, key), "root@127.0.0.1", command], input=text, capture_output=True, text=True, timeout=60)
        def starts(n): shown(vm, n, 120)
        def booted(n, seconds=90): vm.wait(r"(?s)(TARGET-BOOTED root=rpool/crypt/root key=available.*){%d}" % n, seconds)
        def ready():
            for _ in range(30):
                if inside("true").returncode == 0: return
                time.sleep(1)
        tang = server()
        try:
            vm.wait("network unlock is not set up yet", 120); expect("ordering cycle" not in vm.text(), "units wait for each other")
            menu(vm); unlock(vm); vm.key("ret"); booted(1); ready()
            thumbprint = subprocess.run(["tang-show-keys", "7500"], capture_output=True, text=True, check=True).stdout.strip()
            setup = f"mistral-network-unlock -t {thumbprint} http://10.0.2.2:7500"
            r = inside(setup, "wrong passphrase\n"); expect(r.returncode != 0, f"took a wrong passphrase: {r}")
            r = inside(setup, PASSPHRASE + "\n"); expect(r.returncode == 0, r)
            seen = inside("cat /sys/firmware/efi/efivars/MistralNetwork* | tr -d '\\0'").stdout
            expect(len(seen) > 1000 and PASSPHRASE not in seen, "what is stored")

            # Nobody touches anything.
            inside("systemctl reboot"); starts(2); vm.wait("unlocked rpool/crypt over the network", 60); time.sleep(4); vm.shot("1-unlocked"); booted(2)

            # Someone does, and gets no root shell out of it. The menu looks for news every three seconds.
            ready(); inside("systemctl reboot"); starts(3); vm.wait(r"(?s)(unlocked rpool/crypt over the network.*){2}", 60); time.sleep(5)
            vm.press("down"); vm.key("e"); vm.type(" init=/bin/sh\n"); vm.wait("refused: It was unlocked over the network", 10); vm.shot("2-no-edits")
            vm.press("esc"); rescue(vm); terminal(vm)
            vm.type("tail -c +5 /sys/firmware/efi/efivars/MistralNetworkKey-* | tail -n +2 > sealed; systemd-creds decrypt --name=mistral-network sealed out\n"); time.sleep(4); vm.shot("3-sealed")
            vm.type("echo SEALED bytes=$(stat -c %s sealed) opened=$(ls out | wc -l) left=$(ls /run/mistral-network/key | wc -l) service=$(systemctl is-active mistral-network-unlock) key=$(zfs get -H -o value keystatus rpool/crypt) > /dev/ttyS0\n")
            m = vm.wait(r"SEALED bytes=(\d+) opened=(\d) left=(\d) service=(\S+) key=(\S*)", 10)
            expect(int(m[1]) > 300 and m[2] == m[3] == "0" and m[4] != "active" and m[5] != "available", m[0])

            # Away from the server it stays locked, until the server is back.
            tang.kill(); tang.wait(); vm.qmp("system_reset"); starts(4)
            vm.wait("rpool/crypt: no answer from http://10.0.2.2:7500", 60); time.sleep(10); vm.shot("4-locked")
            expect(len(re.findall("unlocked rpool/crypt over the network", vm.text())) == 2, "unlocked without the server")
            tang = server(); vm.wait(r"(?s)(unlocked rpool/crypt over the network.*){3}", 60); booted(3)
            expect(PASSPHRASE not in vm.text(), "the passphrase was logged")
        finally:
            tang.kill()


def scenario_headless():
    """No graphics card at all: the disks are looked at anyway, and SSH works."""
    with tempfile.TemporaryDirectory() as tmp, VM("headless", *second_disk(tmp), pool="fleet", net={2242: 2222}, tpm=True, screen=None) as vm:
        key = fleet_key(tmp)
        vm.wait("disks: 0 partitions, 1 locked", 90); expect("ordering cycle" not in vm.text(), "units wait for each other"); time.sleep(5)
        r = subprocess.run([*ssh_to(2242, key), "unlock@127.0.0.1"], input=PASSPHRASE + "\n", capture_output=True, text=True, timeout=60)
        expect(r.returncode == 0, r)
        vm.wait(r"TARGET-BOOTED root=rpool/crypt/root key=available", 90)


def second_disk(folder):
    """The other half of the fleet's mirror."""
    disk = Path(folder) / "second.qcow2"
    overlay(BUNDLE / "fleet/second.qcow2", disk)
    return "-drive", f"file={disk},if=none,id=d2", "-device", "virtio-blk-pci,drive=d2"


def scenario_lost_disk():
    """The first disk of the mirror is gone. The second has a menu of its own, and the rest of the pool."""
    with VM("lost_disk", pool="fleet", half="second") as vm:
        menu(vm); unlock(vm); vm.shot("1-unlocked"); vm.key("ret")
        m = vm.wait(r"TARGET-BOOTED root=(\S+) key=(\S+)", 90)
        expect(m[1] == "rpool/crypt/root" and m[2] == "available", m[0])


def scenario_fleet():
    """Installed with disko, updated over SSH with Colmena, then started from the update."""
    here = Path(__file__).parent / "fleet"
    with tempfile.TemporaryDirectory() as tmp, VM("fleet", *second_disk(tmp), pool="fleet", net={2222: 22}) as vm:
        key = fleet_key(tmp)
        # Colmena takes its options for ssh only from a file.
        config = Path(tmp) / "config"
        config.write_text(f"Host *\n  IdentityFile {key}\n  StrictHostKeyChecking no\n  UserKnownHostsFile /dev/null\n  LogLevel ERROR\n")
        def ssh(*command, check=True):
            return subprocess.run([*ssh_to(2222, key), "root@127.0.0.1", *command], check=check, capture_output=True, text=True).stdout

        vm.wait("SSH is off: no key")  # this one has no TPM
        menu(vm); vm.shot("1-menu"); unlock(vm); vm.shot("2-unlocked"); vm.key("ret")
        m = vm.wait(r"TARGET-BOOTED root=(\S+) key=(\S+) cmdline=(.*)", 90)
        expect(m[1] == "rpool/crypt/root" and m[2] == "available" and "mistral.test" not in m[3], m[0])
        for _ in range(30):
            if ssh("true; echo up", check=False).strip() == "up": break
            time.sleep(1)
        before = ssh("sha256sum /boot/EFI/BOOT/*")
        # Left by an older version and by an update that was cut off.
        ssh(f"touch /boot/EFI/BOOT/{'0' * 64}.img /boot/EFI/BOOT/{'1' * 64}.img.new")
        out = subprocess.run(["colmena", "--config", f"path:{here.parent.parent}?dir=tests/fleet", "apply", "boot", "--on", "node", "--verbose"],
                             env={**os.environ, "SSH_CONFIG_FILE": str(config)}, capture_output=True, text=True, timeout=300)
        (vm.dir / "colmena.log").write_text(out.stdout + out.stderr)
        expect(out.returncode == 0, "colmena failed, see colmena.log")
        entries = ssh("ls /nix/var/mistral/entries").split()
        expect({"1.json", "1.sig", "2.json", "2.sig"} <= set(entries), f"entries: {entries}")
        expect(before == ssh("sha256sum /boot/EFI/BOOT/*"), "the menu was replaced though nothing in it changed, or old files are left")
        # Each is signed by itself, at its own time, so only the size is the same.
        sizes = ssh("stat -c %s /boot/EFI/BOOT/BOOTX64.EFI /boot2/EFI/BOOT/BOOTX64.EFI").split()
        expect(len(set(sizes)) == 1 and int(sizes[0]) > 10**7, f"the disks have different menus: {sizes}")
        large = ssh("cd /boot/EFI/BOOT && sha256sum *.img; cd /boot2/EFI/BOOT && sha256sum *.img").split()
        expect(len(large) == 4 and len({n.removesuffix(".img") for n in large}) == 1, f"the large files: {large}")
        seen = len(re.findall("the menu can be seen", vm.text()))
        ssh("systemctl reboot", check=False)
        shown(vm, seen + 1)
        unlock(vm); vm.shot("3-updated"); vm.key("ret")
        vm.wait(r"TARGET-BOOTED root=rpool/crypt/root key=available cmdline=.*mistral\.test=update", 90)


def scenario_fallback():
    """An update brings a menu that does not start: the firmware goes on to the one from before, which still starts NixOS."""
    with tempfile.TemporaryDirectory() as tmp, VM("fallback", *second_disk(tmp), pool="fleet", net={2223: 22}) as vm:
        key = fleet_key(tmp)
        def ssh(command, check=True):
            r = subprocess.run([*ssh_to(2223, key), "root@127.0.0.1", command], capture_output=True, text=True)
            expect(not check or r.returncode == 0, f"{command}: {r.stdout} {r.stderr}")
            return r.stdout
        def start(nth):
            shown(vm, nth); unlock(vm); vm.key("ret"); vm.wait("TARGET-BOOTED", 90, times=nth)
            for _ in range(60):
                if ssh("echo up", check=False).strip() == "up": return
                time.sleep(1)
        def menus(disk="/boot"):
            """Hashes by name, with the large files counted."""
            found = {n: h for h, n in (l.split() for l in ssh(f"cd {disk}/EFI/BOOT && sha256sum *").splitlines())}
            return found.get("BOOTX64.EFI"), found.get("mistral-previous.efi"), sum(n.endswith(".img") for n in found)
        def install(which):
            out = ssh(f"nix-env -p /nix/var/nix/profiles/system --set {which} && {which}/bin/switch-to-configuration boot 2>&1")
            with (vm.dir / "install.log").open("a") as log: log.write(f"--- {which}\n{out}")
        installed, other = ((BUNDLE / n).resolve() for n in ("installed", "other"))
        start(1)
        subprocess.run(["nix", "--extra-experimental-features", "nix-command", "copy", "--no-check-sigs", "--to", "ssh://root@127.0.0.1", str(other)],
                       env={**os.environ, "NIX_SSHOPTS": " ".join(ssh_to(2223, key)[1:])}, check=True, capture_output=True)
        good, none, _ = menus()
        expect(none is None, "a previous menu before any update")
        install(other)
        new, previous, large = menus()
        expect(new != good and previous == good and large == 2, f"after the update: {good} {menus()}")
        expect(menus("/boot2")[1] is not None and menus("/boot2")[2] == 2, "the second disk has no previous menu")
        # Neither of these has started, so neither takes the place of the one that has.
        install(installed); expect(menus()[1:] == (good, 1), f"untried, same files: {menus()}")
        install(other); expect(menus()[1:] == (good, 2), f"untried: {menus()}")
        listed = ssh("efibootmgr"); (vm.dir / "entries.txt").write_text(listed)
        expect(listed.count("Mistral (previous)") == 2, f"boot entries: {listed}")
        # Two of four generations, and of those that are running, the newest is one of them.
        entries = ssh("ls /nix/var/mistral/entries").split()
        expect({re.match(r"\d+", n)[0] for n in entries} == {"3", "4"}, f"entries: {entries}")
        # The new menu is damaged on both disks: Secure Boot refuses it.
        ssh("for d in /boot /boot2; do printf X | dd of=$d/EFI/BOOT/BOOTX64.EFI bs=1 seek=9000000 conv=notrunc status=none; done; sync")
        ssh("systemctl reboot", check=False)
        shown(vm, 2, 120); vm.shot("1-previous")
        start(2)
        expect("mistral-previous.efi" in ssh("tr -d '\\0' < /sys/firmware/efi/efivars/LoaderImageIdentifier-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f"), "started from another menu")
        # The next update repairs the new one and keeps this one.
        install(other); expect(menus()[1:] == (good, 2) and menus()[0] != good, f"after the repair: {menus()}")
        # A menu that trusts other keys is not kept.
        ssh("for f in /var/lib/mistral/installed.d/*.previous; do read -r hash keys < $f; echo $hash v2-other > $f; done")
        install(other); expect(menus()[1:] == (None, 1), f"after a change of keys: {menus()}")
        expect("Mistral (previous)" not in ssh("efibootmgr"), "its boot entry is still there")
        # Forbidden by its hash, the other menu does not start any more, though its signature is right.
        ssh("mkdir -p /root/old && cp /boot/EFI/BOOT/* /root/old/")
        install(installed)
        image = lambda which: ssh(f"grep -aohE '/nix/store/[a-z0-9]{{32}}-mistral.efi' $(nix-store -qR {which} | grep install-mistral$)/bin/install-mistral | head -1").strip() + "/mistral.efi"
        revoke = "mistral-revoke /var/lib/mistral/db.key /var/lib/mistral/db.pem"
        said = ssh(f"{revoke} {image(other)} {image(installed)} 2>&1", check=False)
        expect("is installed; nothing was changed" in said, f"forbade the menu in use: {said}")
        (vm.dir / "revoke.txt").write_text(ssh(f"{revoke} {image(other)} 2>&1; {revoke} {image(other)} 2>&1"))
        ssh("cp /root/old/* /boot/EFI/BOOT/; sync")
        ssh("systemctl reboot", check=False); start(3)
        # On from the first disk, where it was put back, to the second.
        origin = ssh("tr -d '\\0' < /sys/firmware/efi/efivars/StubDevicePartUUID-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f").strip()[-36:].lower()
        expect(origin == ssh("blkid -p -s PART_ENTRY_UUID -o value $(findmnt -no SOURCE /boot2)").strip(), f"started from {origin}")


def scenario_faults():
    """A slow search for pools that then fails, a key that does not load, and a disk that is still in use."""
    with tempfile.TemporaryDirectory() as tmp:
        disk = Path(tmp) / "ext4.qcow2"
        overlay(BUNDLE / "ext4/pool.qcow2", disk)
        with VM("faults", "-smbios", "type=1,serial=mistral-fault-search", "-drive", f"file={disk},if=none,id=d2", "-device", "virtio-blk-pci,drive=d2") as vm:
            vm.wait("the menu can be seen"); vm.shot("1-looking")
            expect("disks: " not in vm.text(), "the menu waited for the disks")
            menu(vm); vm.shot("2-search-failed")
            vm.wait("looking for pools: ", 5)
            # The other disk can still be opened.
            vm.key("ret"); vm.wait("opened /dev/vdc1: [1-9]", 20)
    with VM("faults-start", "-smbios", "type=1,serial=mistral-fault-start") as vm:
        menu(vm); vm.press("ret"); vm.type(PASSPHRASE + "\n")
        vm.wait("refused: rpool/crypt could not be unlocked, though not because of the passphrase", 20); time.sleep(DRAWN); vm.shot("1-key")
        vm.type(PASSPHRASE + "\n"); vm.wait("unlocked rpool/crypt", 20); time.sleep(DRAWN)
        vm.key("ret"); vm.wait("refused: rpool/crypt/nix is still in use", 20); time.sleep(DRAWN); vm.shot("2-busy")
        expect("TARGET-BOOTED" not in vm.text(), "it started all the same")
        vm.key("ret"); vm.wait("TARGET-BOOTED root=rpool/crypt/root key=available", 90)


def scenario_wifi():
    """Simulated access points, no cable: drivers wait, a wrong password is reported, WPA2, WPA3 and open networks work."""
    with VM("wifi", "-smbios", "type=1,serial=mistral-wifi-test") as vm:
        p = probe(vm)
        expect(p["wifi_loaded"] == "0", f"Wi-Fi code loaded at start: {p}")
        expect((p["wifi_auto"], p["wifi_unblocked"], p["wifi_asked"]) == ("0", "1", "iwlwifi"), f"driver selection: {p}")
        vm.wait("WIFI-AP ready"); menu(vm); vm.press("f9")
        vm.key("right"); vm.press("ret"); vm.type(RESCUE + "\n")
        scans = 0
        def scanned():
            nonlocal scans
            scans += 1
            vm.wait(r"(?s)(Wi-Fi: 3 networks in range.*){%d}" % scans, 40); time.sleep(1)
        scanned(); vm.shot("1-networks")
        # Rows are sorted by name: open, WPA2, WPA3.
        vm.key("down"); vm.press("ret"); vm.shot("2-password")
        vm.type("not the wifi one\n"); vm.wait("refused: Could not join Lab WPA2", 40); time.sleep(1); vm.shot("3-wrong")
        vm.type("lab password 2\n"); vm.wait(r"DHCPACK\(wlan1_1\)", 40); time.sleep(4); vm.shot("4-joined")
        vm.key("ret"); vm.wait("Started mistral-browser", 40); time.sleep(3)
        vm.type("http://10.9.2.1/\n"); vm.wait(r"url:/", 15); time.sleep(1); vm.shot("5-browser")
        for row, name, reply in ((2, "wpa3", r"DHCPACK\(wlan1_2\)"), (0, "open", r"DHCPACK\(wlan1\)")):
            vm.press("f1", "f9")
            vm.key("right"); vm.key("ret"); scanned()
            for _ in range(2): vm.key("up")
            for _ in range(row): vm.key("down")
            vm.press("ret")
            if name == "wpa3": vm.type("lab password 3\n")
            vm.wait(reply, 40); time.sleep(4); vm.shot(f"6-{name}")
        for secret in ("not the wifi one", "lab password"): expect(secret not in vm.text(), "a Wi-Fi password was logged")


SCENARIOS = {k[9:]: v for k, v in list(globals().items()) if k.startswith("scenario_")}


def main():
    names = sys.argv[3:] or list(SCENARIOS)
    OUT.mkdir(parents=True, exist_ok=True)

    def run(n):
        t = time.time()
        try: SCENARIOS[n](); return n, None, time.time() - t
        except Exception as e: return n, f"{type(e).__name__}: {e}", time.time() - t

    with ThreadPoolExecutor(6) as pool: results = list(pool.map(run, names))
    for n, e, t in results: print(f"{'FAIL' if e else 'ok  '} {n} ({t:.0f}s) {e or ''}")
    sys.exit(any(e for _, e, _ in results))


main()
