// JirOS UEFI loader (BOOTX64.EFI)
//
// Most PCs sold in the last years boot in UEFI mode and many cannot boot an
// old BIOS boot sector at all. This loader gives the same kernel a UEFI path:
//   1. pick a graphics mode with the Graphics Output Protocol (GOP)
//   2. check that the low memory the kernel uses (0x9000, 0x10000-0x80000) is free
//   3. exit boot services, switch to our own page tables and GDT
//   4. copy the embedded kernel to 0x10000, fill the same boot info the BIOS
//      loader fills (0x9200, 0x9400) and jump to it
// The kernel itself does not know which loader started it.

typedef unsigned long long UINT64;
typedef unsigned int       UINT32;
typedef unsigned short     UINT16;
typedef unsigned char      UINT8;
typedef UINT64             UINTN;
typedef UINTN              EFI_STATUS;
typedef void              *EFI_HANDLE;
typedef UINT16             CHAR16;

#define EFI_SUCCESS        0
#define EFI_LOAD_ERROR     (0x8000000000000000ULL | 1)
#define EFI_ERROR(s)       ((long long)(s) < 0)

typedef struct { UINT32 d1; UINT16 d2, d3; UINT8 d4[8]; } EFI_GUID;
typedef struct { UINT64 Signature; UINT32 Revision, HeaderSize, CRC32, Reserved; } EFI_TABLE_HEADER;

typedef struct { UINT16 ScanCode; CHAR16 UnicodeChar; } EFI_INPUT_KEY;

typedef struct SIMPLE_INPUT {
    void *Reset;
    EFI_STATUS (*ReadKeyStroke)(struct SIMPLE_INPUT *, EFI_INPUT_KEY *);
    void *WaitForKey;
} SIMPLE_INPUT;

typedef struct SIMPLE_TEXT_OUTPUT {
    void *Reset;
    EFI_STATUS (*OutputString)(struct SIMPLE_TEXT_OUTPUT *, CHAR16 *);
} SIMPLE_TEXT_OUTPUT;

typedef struct {
    EFI_TABLE_HEADER Hdr;
    void *RaiseTPL, *RestoreTPL;
    EFI_STATUS (*AllocatePages)(UINT32 Type, UINT32 MemoryType, UINTN Pages, UINT64 *Memory);
    void *FreePages;
    EFI_STATUS (*GetMemoryMap)(UINTN *MapSize, void *Map, UINTN *MapKey, UINTN *DescSize, UINT32 *DescVersion);
    void *AllocatePool, *FreePool;
    void *CreateEvent, *SetTimer;
    EFI_STATUS (*WaitForEvent)(UINTN NumberOfEvents, void **Event, UINTN *Index);
    void *SignalEvent, *CloseEvent, *CheckEvent;
    void *InstallProtocolInterface, *ReinstallProtocolInterface, *UninstallProtocolInterface;
    EFI_STATUS (*HandleProtocol)(EFI_HANDLE, EFI_GUID *, void **);
    void *Reserved, *RegisterProtocolNotify, *LocateHandle, *LocateDevicePath, *InstallConfigurationTable;
    void *LoadImage, *StartImage, *Exit, *UnloadImage;
    EFI_STATUS (*ExitBootServices)(EFI_HANDLE, UINTN MapKey);
    void *GetNextMonotonicCount, *Stall;
    EFI_STATUS (*SetWatchdogTimer)(UINTN Timeout, UINT64 Code, UINTN DataSize, CHAR16 *Data);
    void *ConnectController, *DisconnectController;
    void *OpenProtocol, *CloseProtocol, *OpenProtocolInformation;
    void *ProtocolsPerHandle, *LocateHandleBuffer;
    EFI_STATUS (*LocateProtocol)(EFI_GUID *, void *Registration, void **Interface);
} EFI_BOOT_SERVICES;

typedef struct {
    EFI_TABLE_HEADER Hdr;
    CHAR16 *FirmwareVendor;
    UINT32 FirmwareRevision;
    EFI_HANDLE ConsoleInHandle;
    SIMPLE_INPUT *ConIn;
    EFI_HANDLE ConsoleOutHandle;
    SIMPLE_TEXT_OUTPUT *ConOut;
    EFI_HANDLE StandardErrorHandle;
    SIMPLE_TEXT_OUTPUT *StdErr;
    void *RuntimeServices;
    EFI_BOOT_SERVICES *BootServices;
} EFI_SYSTEM_TABLE;

typedef struct {
    UINT32 Version;
    UINT32 HorizontalResolution;
    UINT32 VerticalResolution;
    UINT32 PixelFormat;               // 0 = RGBX, 1 = BGRX, 2 = bitmask, 3 = no framebuffer
    UINT32 RedMask, GreenMask, BlueMask, ReservedMask;
    UINT32 PixelsPerScanLine;
} GOP_MODE_INFO;

typedef struct {
    UINT32 MaxMode;
    UINT32 Mode;
    GOP_MODE_INFO *Info;
    UINTN SizeOfInfo;
    UINT64 FrameBufferBase;
    UINTN FrameBufferSize;
} GOP_MODE;

typedef struct GOP {
    EFI_STATUS (*QueryMode)(struct GOP *, UINT32 Mode, UINTN *SizeOfInfo, GOP_MODE_INFO **Info);
    EFI_STATUS (*SetMode)(struct GOP *, UINT32 Mode);
    void *Blt;
    GOP_MODE *Mode;
} GOP;

typedef struct {
    UINT32 Revision;
    EFI_HANDLE ParentHandle;
    EFI_SYSTEM_TABLE *SystemTable;
    EFI_HANDLE DeviceHandle;
    void *FilePath;
    void *Reserved;
    UINT32 LoadOptionsSize;
    void *LoadOptions;
    void *ImageBase;
    UINT64 ImageSize;
} LOADED_IMAGE;

typedef struct {
    UINT32 Type;
    UINT64 PhysicalStart;
    UINT64 VirtualStart;
    UINT64 NumberOfPages;
    UINT64 Attribute;
} MEMORY_DESCRIPTOR;

static EFI_GUID gop_guid          = { 0x9042a9de, 0x23dc, 0x4a38, { 0x96, 0xfb, 0x7a, 0xde, 0xd0, 0x80, 0x51, 0x6a } };
static EFI_GUID loaded_image_guid = { 0x5b1b31a1, 0x9562, 0x11d2, { 0x8e, 0x3f, 0x00, 0xa0, 0xc9, 0x69, 0x72, 0x3b } };

// Defined in efi_entry.asm.
extern const UINT8 kernel_blob[];
extern const UINT8 kernel_blob_end[];
void jump_to_kernel(UINT64 page_table_root, const void *kernel, UINT64 kernel_size, const void *boot_info);

// Where the kernel expects things (same as the BIOS loader, see boot.asm).
#define KERNEL_ADDR   0x10000ULL
#define KERNEL_STACK  0x80000ULL
#define BOOTINFO_ADDR 0x9000ULL      // page holding 0x9200 (VBE info) and 0x9400 (sector count)

// Copied to 0x9200 (first 16 bytes) and 0x9400 (sector count) by jump_to_kernel.
// Layout of the first part matches vbe_mode_info_t in kernel.c.
static struct __attribute__((packed)) {
    UINT32 framebuffer;
    UINT16 pitch;
    UINT16 width;
    UINT16 height;
    UINT8  bpp;
    UINT32 framebuffer_high;
    UINT8  pad;
    UINT64 sectors;
} boot_info;

static EFI_SYSTEM_TABLE *ST;
static EFI_BOOT_SERVICES *BS;

// The compiler may emit calls to these.
void *memset(void *d, int c, UINTN n) { UINT8 *p = d; while (n--) *p++ = (UINT8)c; return d; }
void *memcpy(void *d, const void *s, UINTN n) { UINT8 *p = d; const UINT8 *q = s; while (n--) *p++ = *q++; return d; }

static void puts16(const char *s)
{
    CHAR16 buf[160];
    UINTN i = 0;
    while (*s && i < 158) {
        if (*s == '\n')
            buf[i++] = '\r';
        buf[i++] = (CHAR16)*s++;
    }
    buf[i] = 0;
    ST->ConOut->OutputString(ST->ConOut, buf);
}

static void put_hex(UINT64 v)
{
    char buf[19] = "0x";
    for (int i = 0; i < 16; i++)
        buf[2 + i] = "0123456789ABCDEF"[(v >> (60 - 4 * i)) & 0xF];
    buf[18] = 0;
    puts16(buf);
}

static EFI_STATUS fail(const char *msg)
{
    EFI_INPUT_KEY key;
    UINTN index;
    puts16("\nJirOS: ");
    puts16(msg);
    puts16("\nPress any key to return to the firmware.\n");
    BS->WaitForEvent(1, &ST->ConIn->WaitForKey, &index);
    ST->ConIn->ReadKeyStroke(ST->ConIn, &key);
    return EFI_LOAD_ERROR;
}

// --- Graphics -------------------------------------------------------------
// Same choice as the BIOS loader: 1280x1024 if offered, otherwise the
// biggest mode up to 1920x1200. Prefer BGRX, the byte order the kernel writes.
static int setup_graphics(void)
{
    GOP *gop;
    if (EFI_ERROR(BS->LocateProtocol(&gop_guid, 0, (void **)&gop)))
        return 0;

    long long best_score = -1;
    UINT32 best_mode = gop->Mode->Mode;
    for (UINT32 m = 0; m < gop->Mode->MaxMode; m++) {
        GOP_MODE_INFO *info;
        UINTN size;
        if (EFI_ERROR(gop->QueryMode(gop, m, &size, &info)))
            continue;
        if (info->PixelFormat > 1)
            continue;
        UINT32 w = info->HorizontalResolution, h = info->VerticalResolution;
        long long score;
        if (w == 1280 && h == 1024)
            score = 1LL << 40;
        else if (w <= 1920 && h <= 1200)
            score = (long long)w * h * 2;
        else
            continue;
        if (info->PixelFormat == 1)
            score += 1;
        if (score > best_score) {
            best_score = score;
            best_mode = m;
        }
    }
    if (best_mode != gop->Mode->Mode)
        gop->SetMode(gop, best_mode);          // keep the current mode if this fails

    GOP_MODE_INFO *info = gop->Mode->Info;
    if (info->PixelFormat > 1)
        return 0;
    UINT64 fb = gop->Mode->FrameBufferBase;
    boot_info.framebuffer      = (UINT32)fb;
    boot_info.framebuffer_high = (UINT32)(fb >> 32);
    boot_info.pitch            = (UINT16)(info->PixelsPerScanLine * 4);
    boot_info.width            = (UINT16)info->HorizontalResolution;
    boot_info.height           = (UINT16)info->VerticalResolution;
    boot_info.bpp              = 32;
    return 1;
}

// --- Page tables ----------------------------------------------------------
// Our own identity map, so nothing depends on firmware memory we may overwrite.
#define PT_POOL_PAGES 24
static UINT8 *pt_pool;
static int pt_used;
static UINT64 *pml4;

static UINT64 *new_table(void)
{
    if (pt_used >= PT_POOL_PAGES)
        return 0;
    UINT64 *t = (UINT64 *)(pt_pool + 4096 * pt_used++);
    memset(t, 0, 4096);
    return t;
}

// Identity-map the 1 GiB region containing addr with 2 MiB pages.
static int map_gib(UINT64 addr)
{
    UINT64 base = addr & ~((1ULL << 30) - 1);
    UINTN i4 = (base >> 39) & 511, i3 = (base >> 30) & 511;
    if (!(pml4[i4] & 1)) {
        UINT64 *pdpt = new_table();
        if (!pdpt)
            return 0;
        pml4[i4] = (UINT64)pdpt | 3;
    }
    UINT64 *pdpt = (UINT64 *)(pml4[i4] & 0x000FFFFFFFFFF000ULL);
    if (pdpt[i3] & 1)
        return 1;
    UINT64 *pd = new_table();
    if (!pd)
        return 0;
    for (int i = 0; i < 512; i++)
        pd[i] = (base + ((UINT64)i << 21)) | 0x83;    // present | writable | 2 MiB
    pdpt[i3] = (UINT64)pd | 3;
    return 1;
}

static int map_range(UINT64 start, UINT64 size)
{
    for (UINT64 a = start & ~((1ULL << 30) - 1); a < start + size; a += 1ULL << 30)
        if (!map_gib(a))
            return 0;
    return 1;
}

// --- Memory map -----------------------------------------------------------
static UINT8 memory_map[64 * 1024];
static UINTN map_size, map_key, desc_size;

static int get_memory_map(void)
{
    UINT32 version;
    map_size = sizeof(memory_map);
    return !EFI_ERROR(BS->GetMemoryMap(&map_size, memory_map, &map_key, &desc_size, &version));
}

// After ExitBootServices, loader and boot-services memory is free to reuse.
static int page_is_reusable(UINT64 addr)
{
    for (UINTN off = 0; off + desc_size <= map_size; off += desc_size) {
        MEMORY_DESCRIPTOR *d = (MEMORY_DESCRIPTOR *)(memory_map + off);
        UINT64 end = d->PhysicalStart + d->NumberOfPages * 4096;
        if (addr >= d->PhysicalStart && addr < end)
            return d->Type == 1 || d->Type == 2 || d->Type == 3 || d->Type == 4 || d->Type == 7;
    }
    return 0;
}

static int range_is_reusable(UINT64 start, UINT64 end)
{
    for (UINT64 a = start; a < end; a += 4096)
        if (!page_is_reusable(a))
            return 0;
    return 1;
}

static int overlaps(UINT64 a, UINT64 a_end, UINT64 b, UINT64 b_end)
{
    return a < b_end && b < a_end;
}

EFI_STATUS efi_main(EFI_HANDLE image, EFI_SYSTEM_TABLE *system_table)
{
    ST = system_table;
    BS = ST->BootServices;
    BS->SetWatchdogTimer(0, 0, 0, 0);          // firmware would reset us after 5 minutes

    puts16("JirOS UEFI loader\n");

    LOADED_IMAGE *li;
    if (EFI_ERROR(BS->HandleProtocol(image, &loaded_image_guid, (void **)&li)))
        return fail("cannot read the loader's own image information");
    UINT64 image_start = (UINT64)li->ImageBase, image_end = image_start + li->ImageSize;

    UINT64 kernel_size = (UINT64)(kernel_blob_end - kernel_blob);
    if (KERNEL_ADDR + kernel_size > KERNEL_STACK - 0x4000)
        return fail("kernel is too big");
    boot_info.sectors = (kernel_size + 511) / 512;

    if (!setup_graphics())
        return fail("no usable graphics mode (GOP)");

    UINT64 pool;
    if (EFI_ERROR(BS->AllocatePages(0, 2 /* LoaderData */, PT_POOL_PAGES, &pool)))
        return fail("out of memory for page tables");
    pt_pool = (UINT8 *)pool;
    UINT64 cr4;
    __asm__ volatile("mov %%cr4, %0" : "=r"(cr4));
    UINT64 *root = new_table();
    pml4 = root;
    if (cr4 & (1 << 12)) {                     // firmware runs with 5-level paging
        pml4 = new_table();
        root[0] = (UINT64)pml4 | 3;
    }
    UINT64 fb = boot_info.framebuffer | ((UINT64)boot_info.framebuffer_high << 32);
    if (!map_range(0, 4ULL << 30) ||
        !map_range(fb, (UINT64)boot_info.pitch * boot_info.height) ||
        !map_range(image_start, image_end - image_start))
        return fail("could not build page tables");

    if (!get_memory_map())
        return fail("cannot read the memory map");
    if (!range_is_reusable(BOOTINFO_ADDR, BOOTINFO_ADDR + 0x1000) ||
        !range_is_reusable(KERNEL_ADDR, KERNEL_STACK)) {
        puts16("memory at 0x9000 or 0x10000-0x80000 is reserved by this firmware\n");
        return fail("cannot place the kernel");
    }
    if (overlaps(image_start, image_end, BOOTINFO_ADDR, KERNEL_STACK) ||
        overlaps(pool, pool + PT_POOL_PAGES * 4096, BOOTINFO_ADDR, KERNEL_STACK)) {
        puts16("loader image at ");
        put_hex(image_start);
        puts16("\n");
        return fail("the firmware loaded us where the kernel must go");
    }

    // ExitBootServices can fail if the map changed since we read it; retry.
    EFI_STATUS status = 1;
    for (int tries = 0; tries < 4; tries++) {
        if (!get_memory_map())
            break;
        status = BS->ExitBootServices(image, map_key);
        if (!EFI_ERROR(status))
            break;
    }
    if (EFI_ERROR(status))
        return fail("ExitBootServices failed");

    // No firmware services from here on.
    jump_to_kernel((UINT64)root, kernel_blob, kernel_size, &boot_info);
    for (;;)
        __asm__ volatile("hlt");
}
