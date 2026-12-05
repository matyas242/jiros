FILES = ./build/kernel.asm.o ./build/kernel.c.o
FLAGS =  -g -ffreestanding -nostdlib -nostartfiles -Wall -O0 -Iinc -mno-red-zone

# bin/os.bin layout (512-byte sectors):
#   0 .. 2047        BIOS boot: MBR, stage 2, kernel (padded to 1 MiB)
#   2048 .. +32767   UEFI system partition (FAT, 16 MiB) with EFI/BOOT/BOOTX64.EFI
# The same file boots on old BIOS PCs and on UEFI PCs.
IMAGE_SECTORS = 2048
ESP_SECTORS = 32768

EFI_CC = x86_64-w64-mingw32-gcc
EFI_FLAGS = -ffreestanding -fshort-wchar -mno-red-zone -fno-stack-protector -fno-stack-check -mno-stack-arg-probe -O2 -Wall

KERNEL_SECTORS = $$(( ($$(wc -c < ./bin/kernel.bin) + 511) / 512 ))

run:
	make clean
	make all
	qemu-system-x86_64 -drive format=raw,file=./bin/os.bin

# Same image, started with UEFI firmware (OVMF) instead of a BIOS.
run-uefi:
	make clean
	make all
	cp $$(dirname $$(which qemu-system-x86_64))/../share/qemu/edk2-i386-vars.fd ./build/ovmf-vars.fd
	qemu-system-x86_64 -drive if=pflash,format=raw,readonly=on,file=$$(dirname $$(which qemu-system-x86_64))/../share/qemu/edk2-x86_64-code.fd -drive if=pflash,format=raw,file=./build/ovmf-vars.fd -drive format=raw,file=./bin/os.bin

kernel:
	mkdir -p ./bin ./build
	nasm -f elf64 ./src/kernel.asm -o ./build/kernel.asm.o
	x86_64-elf-gcc -I./src $(FLAGS) -std=gnu99 -c ./src/kernel.c -o ./build/kernel.c.o
	x86_64-elf-ld -relocatable $(FILES) -o ./build/complete_kernel.o
	x86_64-elf-gcc $(FLAGS) -fno-use-linker-plugin -T ./src/linkerScript.ld -o ./bin/kernel.bin -ffreestanding -O0 -nostdlib ./build/complete_kernel.o

# BIOS + UEFI image (needs: brew install mingw-w64 mtools)
all: kernel
	nasm -f win64 -DKERNEL_BIN='"./bin/kernel.bin"' ./src/efi/efi_entry.asm -o ./build/efi_entry.o
	$(EFI_CC) $(EFI_FLAGS) -nostdlib -Wl,--subsystem,10 -e efi_main -o ./bin/BOOTX64.EFI ./src/efi/efi.c ./build/efi_entry.o

	dd if=/dev/zero of=./build/esp.img bs=512 count=$(ESP_SECTORS) 2>/dev/null
	mformat -i ./build/esp.img -T $(ESP_SECTORS) -h 255 -s 63 -H $(IMAGE_SECTORS) -v JIROS ::
	mmd -i ./build/esp.img ::/EFI ::/EFI/BOOT
	mcopy -i ./build/esp.img ./bin/BOOTX64.EFI ::/EFI/BOOT/BOOTX64.EFI

	nasm -f bin -DKERNEL_SECTORS=$(KERNEL_SECTORS) -DIMAGE_SECTORS=$(IMAGE_SECTORS) -DPART_TYPE=0xEF -DPART_LBA=$(IMAGE_SECTORS) -DPART_SECTORS=$(ESP_SECTORS) ./src/boot.asm -o ./bin/boot.bin
	cat ./bin/boot.bin ./bin/kernel.bin > ./bin/os.bin
	dd if=/dev/zero of=./bin/os.bin bs=512 count=0 seek=$(IMAGE_SECTORS) 2>/dev/null
	cat ./build/esp.img >> ./bin/os.bin

# BIOS-only image, no extra tools needed
bios: kernel
	nasm -f bin -DKERNEL_SECTORS=$(KERNEL_SECTORS) -DIMAGE_SECTORS=$(IMAGE_SECTORS) ./src/boot.asm -o ./bin/boot.bin
	cat ./bin/boot.bin ./bin/kernel.bin > ./bin/os.bin
	dd if=/dev/zero of=./bin/os.bin bs=512 count=0 seek=$(IMAGE_SECTORS) 2>/dev/null

clean:
	rm -f ./bin/boot.bin ./bin/kernel.bin ./bin/os.bin ./bin/BOOTX64.EFI
	rm -f ./build/kernel.asm.o ./build/kernel.c.o ./build/complete_kernel.o
	rm -f ./build/efi_entry.o ./build/esp.img ./build/ovmf-vars.fd
