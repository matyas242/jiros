hi this is my new project custom os so far the name is jiros so far it only has 6 commands help clean tictactoe time and changetimezone and mole the mole game is not ready yet so dont even try that i switched to 64 bit VBE

so far i compile it all in cygwin64 with make all command to run i just use normal cmd from windows and run command: qemu-system-x86_64 -hda ./bin/os.bin

on mac just make and then just the command: qemu-system-x86_64 -hda ./bin/os.bin

new make run to clean build and run with one command

## Building

`make all` builds `bin/os.bin`, one image that boots on both old BIOS PCs and modern UEFI PCs.
It needs nasm, the x86_64-elf cross compiler, and for the UEFI part `brew install mingw-w64 mtools`.
`make bios` builds a BIOS-only image without the extra tools.

- `make run` – build and start in QEMU (BIOS)
- `make run-uefi` – build and start in QEMU with UEFI firmware

## Running on a real PC from a USB stick

1. **Write the image raw to the stick.** Copying `os.bin` onto the stick as a file does not work: the PC then sees an ordinary data stick ("no operating system").
   - Windows: [Rufus](https://rufus.ie) → select `os.bin` → if it asks, choose **DD image mode** → Start.
   - Mac: find the stick with `diskutil list` (e.g. `/dev/disk4`, check the size!), then
     `diskutil unmountDisk /dev/disk4` and `sudo dd if=bin/os.bin of=/dev/rdisk4 bs=1m`.
     A wrong disk number overwrites that disk.
2. **Firmware settings** (F2 / Del / F10 / F12 at power-on):
   - **Disable Secure Boot.** JirOS's UEFI loader is not signed, so Secure Boot refuses it.
   - Pick the USB stick in the boot menu (F12 / F11 / F8 / Esc, depending on the brand). It may be listed twice ("UEFI: …" and plain); either works.
   - On older PCs without UEFI, legacy/CSM boot is used automatically.
3. **Keyboard and mouse** are read through the PS/2 controller. Laptops usually have one. With USB keyboards/mice, enable "USB legacy support" in the firmware if typing does nothing.
