# Trying it on other hardware

A USB stick shows whether the menu works on a computer. It installs nothing and opens disks
read-only.

1. **If the computer uses BitLocker, have its recovery key at hand.** Windows asks for it
   after the next step.
2. Turn Secure Boot off, because these images are not signed.
3. Build the image for the graphics that the **screen is connected to**. On a laptop that
   is usually the processor's, not the big card. `usb-none` uses no graphics driver.

   ```sh
   nix build .#usb-intel       # or usb-amd, usb-nvidia, usb-none
   ```

4. Copy `result/EFI` to a USB stick with a FAT32 partition, and pick the stick in the
   firmware's boot menu.

## What to check

| Check | What should happen |
|---|---|
| Start | A logo, then the whole menu at once, with no text in between |
| Size | The display's own resolution, and text of a readable size |
| Keyboard and touchpad | Arrow keys, Enter and F10 work, and the pointer moves |
| Drawing | The background moves smoothly. If not, see `drawing with` in the log |
| Another display | It shows the menu or the background when plugged in |
| F9, Terminal | It opens. `journalctl -b > /tmp/log` saves the log |
| F9, Network | It lists the Wi-Fi networks around |
| F10, Shut down | The computer turns off |

NixOS systems are not listed, because this image trusts no key. So starting NixOS from the
menu can only be tested by installing it. On NVIDIA that is worth testing: the menu has to
let go of the card first.

## Results so far

| Graphics | Tested on |
|---|---|
| AMD | One laptop, with a Ryzen 7940HX |
| Intel | Builds, never run |
| NVIDIA | Builds, never run |
