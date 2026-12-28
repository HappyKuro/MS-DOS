/*
 *	BOOTX64.C - starts MS-DOS on computers that have UEFI and no BIOS
 *
 *	MS-DOS runs in real mode, directly on the CPU, and expects BIOS
 *	interrupts. UBIOS.ASM supplies them. It handles a few itself; for the
 *	others it switches to 64-bit mode, and run_dos() returns here. This file
 *	does the work with the computer's own UEFI firmware, which stays loaded,
 *	so anything the firmware can use (USB keyboards, all kinds of disks) works
 *	in DOS, and then lets DOS continue.
 *
 *	Two worlds share the computer. While DOS runs:
 *	  - the firmware's interrupts wait (task priority 15), and the old 8259
 *	    interrupt controllers and 8254 timer belong to DOS
 *	  - page 0 has the interrupt vectors and BIOS data of DOS; the firmware's
 *	    copy is kept aside
 *	fw_enter() and fw_leave() change all that. Call firmware only between them,
 *	and touch page 0 only outside them.
 *
 *	The boot disk is MSDOS.IMG in the root directory of the disk this program
 *	was loaded from, or else that whole disk, if it has an MS-DOS partition.
 *	No other disk is visible to DOS.
 *
 *	With SETUP.IMG instead, the MS-DOS Setup disk, that is drive A, and one
 *	more disk is visible, the one to install MS-DOS on. It is always a disk
 *	that is empty or already has an MS-DOS partition.
 */

#include "efi.h"

typedef UINT64 size_t;
void __stosb(UINT8 *, UINT8, size_t);
void __movsb(UINT8 *, const UINT8 *, size_t);
void __stosw(UINT16 *, UINT16, size_t);
void __outbyte(unsigned short, unsigned char);
unsigned char __inbyte(unsigned short);
unsigned long __indword(unsigned short);
UINT64 __readcr0(void), __readcr3(void), __readcr4(void), __readmsr(unsigned long), __rdtsc(void);
void __writecr3(UINT64), __writecr4(UINT64), __writecr8(UINT64), __writemsr(unsigned long, UINT64);
void _enable(void), _disable(void);
void _ReadWriteBarrier(void);
#pragma intrinsic(__stosb, __movsb, __stosw, __outbyte, __inbyte, __indword)
#pragma intrinsic(__readcr0, __readcr3, __readcr4)
#pragma intrinsic(__readmsr, __writemsr, __rdtsc, __writecr3, __writecr4, __writecr8)
#pragma intrinsic(_enable, _disable, _ReadWriteBarrier)

/* the compiler may call these for ordinary code */
#pragma function(memset, memcpy)
void *memset(void *d, int c, size_t n) { __stosb(d, (UINT8)c, n); return d; }
void *memcpy(void *d, const void *s, size_t n) { __movsb(d, s, n); return d; }

/* made by MAKEUEFI.PS1 from UBIOS.BIN and EGA.CPI (code page 437, 8 x 16) */
extern const UINT8 ubios_bin[];
extern const UINT32 ubios_len;
extern const UINT8 font[256][16];

/* SWITCH64.ASM */
void run_dos(const void *gdtr, UINT32 entry);
void dos_back(void);

/* Shared with UBIOS.ASM. The two layouts must match. */
#pragma pack(1)
typedef struct {
	char	magic[8];
	UINT16	entry, vectors, target64, sysconf, diskparm, size, gdt, ignore;
	UINT32	svc, eax, ebx, ecx, edx, esi, edi, ebp;
	UINT16	ds, es, fs, gs, ss, sp, flags, owed;
	UINT32	ticks;
	UINT16	deaf, burst;
	UINT32	sent;
	UINT32	fw_cr0, fw_cr4, fw_efer, fw_cr3, dos_cr0, dos_cr4, dos_efer;
	UINT16	gdtr_limit;
	UINT32	gdtr_base, jump64;
	UINT16	jump64_sel, jumprm, jumprm_seg;
	UINT16	mouse, m_stat, m_x, m_y;
	UINT32	m_call;
	UINT16	m_busy;
} UBIOS;
typedef struct { UINT16 limit; UINT64 base; } GDTR;
typedef struct { UINT64 base, size; UINT32 type; } E820;
#pragma pack()

#define AL(r)		((UINT8)(r))
#define AH(r)		((UINT8)((r) >> 8))
#define SET16(r, v)	((r) = ((r) & 0xFFFF0000) | (UINT16)(v))
#define SETHL(r, h, l)	SET16(r, ((h) << 8) | (UINT8)(l))
#define CF		1
#define LINEAR(s, o)	(((UINT32)(s) << 4) + (UINT16)(o))
#define BDA8(o)		(*(volatile UINT8 *)(low + 0x400 + (o)))
#define BDA16(o)	(*(volatile UINT16 *)(low + 0x400 + (o)))
#define BDA32(o)	(*(volatile UINT32 *)(low + 0x400 + (o)))
#define SVC_TICK	0x100
#define SVC_WAIT	0x101
#define SVC_POLL	0x102
#define PAGE		4096ULL
#define MB		0x100000ULL
#define GB		0x40000000ULL
#define COLS		80
#define ROWS		25

static EFI_SYSTEM_TABLE		*ST;
static EFI_BOOT_SERVICES	*BS;
static UBIOS			*ub;
static UINT8 *volatile		low;		/* address 0; volatile so the compiler lets us */

static UINT64	fw_cr3, own_cr3;		/* the firmware's page tables and ours */
static UINT8	page0_fw[4096], page0_dos[4096];
static EFI_TIMER	*timer;
static EFI_LEGACY_8259	*pic;			/* only if the firmware uses the 8259s */
static UINT64	timer_period;
static UINT16	pic_mask;
static int	fw_ticking;

static UINT16	acpi_port;			/* the ACPI timer, */
static UINT32	acpi_last;
static UINT64	acpi_total;
static UINT64	tsc_ms;				/* or CPU clocks in 1 ms */
static UINT64	started;
#define HZ		3579545			/* of the ACPI timer: 3 times the 8254's */
#define MS		(HZ / 1000)
#define TICK		(3 * 65536)		/* one DOS timer tick */
static UINT64	last_poll, last_draw;
static UINT64	last_visit;			/* when the firmware's timer was up to date */
static UINT64	last_rtc;

static E820	e820[64];
static UINT32	n_e820;
static UINT32	ext_kb;				/* memory at 1 MB, for INT 15h AH=88h */

/*---------------------------------------------------------------------------
 * Time, in units of 1/HZ second
 *-------------------------------------------------------------------------*/

static UINT64 now(void)
{
	UINT32 t;

	if (!acpi_port)
		return __rdtsc() * MS / tsc_ms;
	t = __indword(acpi_port);
	acpi_total += (t - acpi_last) & 0xFFFFFF;	/* some say they have 32 bits, but have 24 */
	acpi_last = t;
	return acpi_total;
}

/* The ACPI timer always has the same speed. The CPU's clock has to be measured, and that
   can go wrong in a virtual machine that shares its processor. */
static void time_init(void)			/* in the firmware's world */
{
	static const EFI_GUID gacpi = GUID_ACPI_20;
	const UINT8 *p, *xsdt, *fadt;
	UINT64 a, b;
	UINT32 i, n;

	for (i = 0; i < ST->NumberOfTableEntries; i++) {
		p = (const UINT8 *)&ST->ConfigurationTable[i].VendorGuid;
		if (*(const UINT64 *)p != *(const UINT64 *)&gacpi ||
		    *(const UINT64 *)(p + 8) != *((const UINT64 *)&gacpi + 1))
			continue;
		xsdt = *(const UINT8 **)((UINT8 *)ST->ConfigurationTable[i].VendorTable + 24);
		if (!xsdt)
			break;
		for (n = 36; n + 8 <= *(const UINT32 *)(xsdt + 4); n += 8) {
			fadt = (const UINT8 *)*(const UINT64 *)(xsdt + n);
			if (*(const UINT32 *)fadt != 0x50434146)	/* "FACP" */
				continue;
			if (fadt[91] == 4 && *(const UINT32 *)(fadt + 76) <= 0xFFFF)
				acpi_port = (UINT16)*(const UINT32 *)(fadt + 76);
		}
		break;
	}
	if (acpi_port) {
		n = __indword(acpi_port);
		BS->Stall(1000);
		if (__indword(acpi_port) == n)
			acpi_port = 0;
	}
	for (tsc_ms = 0, i = 0; i < 3; i++) {		/* the best of three */
		a = __rdtsc();
		BS->Stall(20000);
		b = (__rdtsc() - a) / 20;
		if (b > tsc_ms)
			tsc_ms = b;
	}
	if (!tsc_ms)
		tsc_ms = 1000000;
	if (acpi_port)
		acpi_last = __indword(acpi_port);
}

/*---------------------------------------------------------------------------
 * Firmware and back
 *-------------------------------------------------------------------------*/

static void pit_for_dos(void)			/* 18.2 interrupts a second */
{
	__outbyte(0x43, 0x34);			/* mode 2, as newer BIOSes do */
	__outbyte(0x40, 0);
	__outbyte(0x40, 0);
}

/* ticks: the firmware's own timer has to run, to poll the keyboard for example */
static void fw_enter(int ticks)
{
	_disable();
	__movsb(page0_dos, low, PAGE);
	__movsb(low, page0_fw, PAGE);
	pic_mask = __inbyte(0x21) | (__inbyte(0xA1) << 8);
	__outbyte(0x21, 0xFF);
	__outbyte(0xA1, 0xFF);
	__writecr3(fw_cr3);
	__writecr8(0);
	fw_ticking = ticks && pic;
	if (fw_ticking) {
		pic->SetMode(pic, Efi8259ProtectedMode, 0, 0);
		timer->SetTimerPeriod(timer, timer_period);
	}
	_enable();
}

static void fw_leave(void)
{
	_disable();
	if (fw_ticking) {
		timer->SetTimerPeriod(timer, 0);
		pic->SetMode(pic, Efi8259LegacyMode, 0, 0);
		pit_for_dos();
	}
	__writecr8(15);
	__writecr3(own_cr3);
	__outbyte(0x21, (UINT8)pic_mask);
	__outbyte(0xA1, (UINT8)(pic_mask >> 8));
	__movsb(page0_fw, low, PAGE);
	__movsb(low, page0_dos, PAGE);
	_ReadWriteBarrier();
}

/*---------------------------------------------------------------------------
 * Screen: a text buffer, drawn with the firmware's graphics
 *-------------------------------------------------------------------------*/

static EFI_GRAPHICS *gfx;
static UINT32	scale, left, top;		/* size of a dot, corner of the text */
static UINT32	*dots;				/* one line of text */
static UINT16	*vram;				/* 8 pages of characters and attributes */
static UINT16	own_vram[8 * 2048];
static UINT32	shown[ROWS * COLS];		/* what is on the screen; bit 16 = cursor */

static const UINT32 colors[16] = {
	0x000000, 0x0000AA, 0x00AA00, 0x00AAAA, 0xAA0000, 0xAA00AA, 0xAA5500, 0xAAAAAA,
	0x555555, 0x5555FF, 0x55FF55, 0x55FFFF, 0xFF5555, 0xFF55FF, 0xFFFF55, 0xFFFFFF
};

static int screen_init(void)			/* in the firmware's world */
{
	static const EFI_GUID guid = GUID_GRAPHICS;
	EFI_GRAPHICS_INFO *info;
	UINT32 i, w, h, best = 0xFFFFFFFF;
	UINTN size;
	UINT32 black = 0;

	if (EFI_ERROR(BS->LocateProtocol(&guid, 0, (void **)&gfx)))
		return 0;
	w = gfx->Mode->Info->Width;
	h = gfx->Mode->Info->Height;
	if (w < COLS * 8 || h < ROWS * 16) {	/* too small: take the first that fits */
		for (i = 0; i < gfx->Mode->MaxMode && best == 0xFFFFFFFF; i++)
			if (!EFI_ERROR(gfx->QueryMode(gfx, i, &size, &info)) &&
			    info->Width >= COLS * 8 && info->Height >= ROWS * 16)
				best = i;
		if (best == 0xFFFFFFFF || EFI_ERROR(gfx->SetMode(gfx, best)))
			return 0;
		w = gfx->Mode->Info->Width;
		h = gfx->Mode->Info->Height;
	}
	scale = w / (COLS * 8);
	if (h / (ROWS * 16) < scale)
		scale = h / (ROWS * 16);
	left = (w - COLS * 8 * scale) / 2;
	top = (h - ROWS * 16 * scale) / 2;
	if (EFI_ERROR(BS->AllocatePool(EfiLoaderData, COLS * 8 * 16 * 4ULL * scale * scale, (void **)&dots)))
		return 0;
	gfx->Blt(gfx, &black, EfiBltVideoFill, 0, 0, 0, 0, w, h, 0);
	return 1;
}

static void draw_run(UINT32 row, UINT32 col, UINT32 n, UINT32 width)
{
	UINT32 dot = scale * (COLS / width), cw = 8 * dot, line = n * cw;
	UINT32 i, y, x, k, *p, *q, c, bits, fg, bg;

	for (y = 0; y < 16; y++) {
		p = q = dots + y * scale * line;
		for (i = 0; i < n; i++) {
			c = shown[row * COLS + col + i];
			fg = colors[(c >> 8) & 15];
			bg = colors[(c >> 12) & 7];
			bits = (c & 0x10000) && (y == 13 || y == 14) ? 0xFF : font[c & 0xFF][y];
			for (x = 0; x < 8; x++, bits <<= 1)
				for (k = 0; k < dot; k++)
					*p++ = bits & 0x80 ? fg : bg;
		}
		for (k = 1; k < scale; k++)
			memcpy(q + k * line, q, line * 4ULL);
	}
	gfx->Blt(gfx, dots, EfiBltBufferToVideo, 0, 0, left + col * cw, top + row * 16 * scale,
		line, 16 * scale, line * 4ULL);
}

static void draw(void)
{
	UINT32 width = BDA16(0x4A) == 40 ? 40 : 80, page = BDA8(0x62) & 7;
	UINT32 cur = BDA16(0x50 + 2 * page), shape = BDA16(0x60);
	UINT32 row, col, first, last, cell, *s;
	UINT16 *v = vram + page * 2048;
	int inside = 0;

	cur = (shape & 0x2000) ? 0xFFFFFFFF : (cur >> 8) * width + (cur & 0xFF);
	for (row = 0; row < ROWS; row++) {
		s = shown + row * COLS;
		first = COLS;
		last = 0;
		for (col = 0; col < width; col++) {
			cell = v[row * width + col];
			if (row * width + col == cur)
				cell |= 0x10000;
			if (s[col] != cell) {
				s[col] = cell;
				if (first == COLS)
					first = col;
				last = col;
			}
		}
		if (first == COLS)
			continue;
		if (!inside) {
			inside = 1;
			fw_enter(0);
		}
		draw_run(row, first, last - first + 1, width);
	}
	if (inside)
		fw_leave();
	last_draw = now();
}

static void clear_window(UINT16 *v, UINT32 width, UINT32 r1, UINT32 c1, UINT32 r2, UINT32 c2, UINT8 attr)
{
	for (; r1 <= r2; r1++)
		__stosw(v + r1 * width + c1, (UINT16)(attr << 8 | ' '), c2 - c1 + 1);
}

/* lines > 0 moves the text up, lines < 0 down */
static void scroll(UINT16 *v, UINT32 width, UINT32 r1, UINT32 c1, UINT32 r2, UINT32 c2, int lines, UINT8 attr)
{
	int n = (int)(r2 - r1 + 1), up = lines > 0, i;

	if (r2 >= ROWS || c2 >= width || r1 > r2 || c1 > c2)
		return;
	if (!up)
		lines = -lines;
	if (!lines || lines >= n) {
		clear_window(v, width, r1, c1, r2, c2, attr);
		return;
	}
	for (i = 0; i < n - lines; i++) {
		UINT32 to = up ? r1 + i : r2 - i, from = up ? to + lines : to - lines;
		__movsb((UINT8 *)(v + to * width + c1), (UINT8 *)(v + from * width + c1), (c2 - c1 + 1) * 2ULL);
	}
	if (up)
		clear_window(v, width, r2 - lines + 1, c1, r2, c2, attr);
	else
		clear_window(v, width, r1, c1, r1 + lines - 1, c2, attr);
}

/* one character as a terminal shows it; attr < 0 keeps the color that is there */
static void tty(UINT8 c, UINT32 page, int attr)
{
	UINT32 width = BDA16(0x4A), pos = BDA16(0x50 + 2 * page), row = pos >> 8, col = pos & 0xFF;
	UINT16 *v = vram + page * 2048, *cell;

	if (row >= ROWS)
		row = ROWS - 1;
	if (col >= width)
		col = width - 1;
	switch (c) {
	case 7:
		return;
	case 8:
		if (col)
			col--;
		break;
	case 10:
		row++;
		break;
	case 13:
		col = 0;
		break;
	default:
		cell = v + row * width + col;
		*cell = (UINT16)(attr < 0 ? (*cell & 0xFF00) | c : attr << 8 | c);
		if (++col == width) {
			col = 0;
			row++;
		}
	}
	if (row == ROWS) {
		row--;
		scroll(v, width, 0, 0, ROWS - 1, width - 1, 1, (UINT8)(v[row * width + col] >> 8));
	}
	BDA16(0x50 + 2 * page) = (UINT16)(row << 8 | col);
}

static void set_mode(UINT8 mode)
{
	UINT32 m = mode & 0x7F, i;

	if (m > 3 && m != 7)
		return;				/* text only */
	BDA8(0x49) = (UINT8)m;
	BDA16(0x4A) = m < 2 ? 40 : 80;
	BDA16(0x4C) = 4096;
	BDA16(0x4E) = 0;
	BDA16(0x60) = 0x0D0E;
	BDA8(0x62) = 0;
	for (i = 0; i < 8; i++)
		BDA16(0x50 + 2 * i) = 0;
	if (!(mode & 0x80))
		__stosw(vram, 0x0720, 8 * 2048);
	memset(shown, 0xFF, sizeof shown);	/* draw everything again */
}

static void video(void)
{
	UINT32 width = BDA16(0x4A), al = AL(ub->eax), bh = AH(ub->ebx), bl = AL(ub->ebx);
	UINT32 page = bh & 7, pos, n;
	UINT16 *v = vram + page * 2048, *cell;
	const UINT8 *s;

	pos = BDA16(0x50 + 2 * page);
	cell = v + ((pos >> 8) * width + (pos & 0xFF)) % (ROWS * COLS);
	switch (AH(ub->eax)) {
	case 0x00:
		set_mode((UINT8)al);
		break;
	case 0x01:
		BDA16(0x60) = (UINT16)ub->ecx;
		break;
	case 0x02:
		BDA16(0x50 + 2 * page) = (UINT16)ub->edx;
		break;
	case 0x03:
		SET16(ub->ecx, BDA16(0x60));
		SET16(ub->edx, pos);
		break;
	case 0x05:
		BDA8(0x62) = (UINT8)(al & 7);
		BDA16(0x4E) = (UINT16)((al & 7) * 4096);
		break;
	case 0x06:
	case 0x07:
		n = al;
		if (n >= ROWS)
			n = 0;
		scroll(vram + (BDA8(0x62) & 7) * 2048, width, AH(ub->ecx), AL(ub->ecx),
			AH(ub->edx) < ROWS ? AH(ub->edx) : ROWS - 1, AL(ub->edx) < width ? AL(ub->edx) : width - 1,
			AH(ub->eax) == 6 ? (int)n : -(int)n, (UINT8)bh);
		break;
	case 0x08:
		SET16(ub->eax, *cell);
		break;
	case 0x09:
	case 0x0A:
		for (n = (UINT16)ub->ecx; n && cell < v + ROWS * width; n--, cell++)
			*cell = (UINT16)(AH(ub->eax) == 9 ? bl << 8 | al : (*cell & 0xFF00) | al);
		break;
	case 0x0E:
		tty((UINT8)al, BDA8(0x62) & 7, -1);
		break;
	case 0x0F:
		SETHL(ub->eax, width, BDA8(0x49));
		SETHL(ub->ebx, BDA8(0x62), bl);
		break;
	case 0x11:
		if (al == 0x30) {		/* about the font: 16 lines, 25 rows */
			SET16(ub->ecx, 16);
			SETHL(ub->edx, AH(ub->edx), ROWS - 1);
			ub->es = 0;
			SET16(ub->ebp, 0);
		}
		break;
	case 0x12:
		if (bl == 0x10) {		/* a color EGA or better with 256 KB */
			SET16(ub->ebx, 0x0003);
			SET16(ub->ecx, 0);
		}
		break;
	case 0x13:
		s = (UINT8 *)(UINT64)LINEAR(ub->es, ub->ebp);
		BDA16(0x50 + 2 * page) = (UINT16)ub->edx;
		for (n = (UINT16)ub->ecx; n; n--) {
			UINT8 c = *s++;
			tty(c, page, al & 2 ? *s++ : (int)bl);
		}
		if (!(al & 1))
			BDA16(0x50 + 2 * page) = (UINT16)pos;
		break;
	case 0x1A:
		if (!al) {			/* VGA with a color monitor */
			SETHL(ub->eax, AH(ub->eax), 0x1A);
			SET16(ub->ebx, 0x0008);
		}
		break;
	}
}

/*---------------------------------------------------------------------------
 * Keyboard: from firmware keys to the BIOS keyboard buffer
 *-------------------------------------------------------------------------*/

static EFI_TEXT_IN_EX *keys;
static EFI_EVENT wait_event;

/* PC scan codes for ASCII 20h to 7Eh */
static const UINT8 scan[95] = {
	0x39,0x02,0x28,0x04,0x05,0x06,0x08,0x28,0x0A,0x0B,0x09,0x0D,0x33,0x0C,0x34,0x35,
	0x0B,0x02,0x03,0x04,0x05,0x06,0x07,0x08,0x09,0x0A,0x27,0x27,0x33,0x0D,0x34,0x35,
	0x03,0x1E,0x30,0x2E,0x20,0x12,0x21,0x22,0x23,0x17,0x24,0x25,0x26,0x32,0x31,0x18,
	0x19,0x10,0x13,0x1F,0x14,0x16,0x2F,0x11,0x2D,0x15,0x2C,0x1A,0x2B,0x1B,0x07,0x0C,
	0x29,0x1E,0x30,0x2E,0x20,0x12,0x21,0x22,0x23,0x17,0x24,0x25,0x26,0x32,0x31,0x18,
	0x19,0x10,0x13,0x1F,0x14,0x16,0x2F,0x11,0x2D,0x15,0x2C,0x1A,0x2B,0x1B,0x29
};
/* firmware scan codes 1 to 10: up, down, right, left, home, end, insert, delete, page up, page down */
static const UINT8 arrows[10] = { 0x48,0x50,0x4D,0x4B,0x47,0x4F,0x52,0x53,0x49,0x51 };
static const UINT8 ctrl_arrows[10] = { 0x8D,0x91,0x74,0x73,0x77,0x75,0x92,0x93,0x84,0x76 };

static UINT16 pc_key(EFI_INPUT_KEY k, UINT32 shift)	/* AH = scan code, AL = character */
{
	UINT32 c = k.UnicodeChar, s = k.ScanCode, f;
	int ctrl = (shift & (EFI_LEFT_CONTROL | EFI_RIGHT_CONTROL)) != 0;
	int alt = (shift & EFI_LEFT_ALT) != 0;		/* the right one makes characters */
	int shifted = (shift & (EFI_LEFT_SHIFT | EFI_RIGHT_SHIFT)) != 0;

	if (s >= 1 && s <= 10)
		return (UINT16)((ctrl ? ctrl_arrows : arrows)[s - 1] << 8);
	if (s >= 0x0B && s <= 0x14) {			/* F1 to F10 */
		f = s - 0x0B;
		return (UINT16)((f + (alt ? 0x68 : ctrl ? 0x5E : shifted ? 0x54 : 0x3B)) << 8);
	}
	if (s == 0x15 || s == 0x16)			/* F11, F12 */
		return (UINT16)((s - 0x15 + (alt ? 0x8B : ctrl ? 0x89 : shifted ? 0x87 : 0x85)) << 8);
	if (s == 0x17 || c == 27)
		return 0x011B;
	if (c == 8)
		return ctrl ? 0x0E7F : 0x0E08;
	if (c == 9)
		return shifted ? 0x0F00 : 0x0F09;
	if (c == 13 || c == 10)
		return ctrl ? 0x1C0A : 0x1C0D;
	if (c >= 1 && c <= 26)				/* some firmware does Ctrl itself */
		return (UINT16)(scan[c + 'a' - 1 - 0x20] << 8 | c);
	if (c < 0x20 || c > 0x7E)
		return 0;
	s = scan[c - 0x20];
	if (alt)
		return (UINT16)((s >= 0x02 && s <= 0x0D ? s + 0x76 : s) << 8);
	if (ctrl)
		return (c >= '@' && c <= '~') ? (UINT16)(s << 8 | (c & 0x1F)) : 0;
	return (UINT16)(s << 8 | c);
}

/*---------------------------------------------------------------------------
 * Mouse: INT 15h, AH=C2h, as on a PS/2, with any mouse the firmware knows
 *-------------------------------------------------------------------------*/

static EFI_POINTER *mice[4];
static UINT32	n_mice;
static int	mouse_on;
static INT64	mouse_dx, mouse_dy;		/* 1/256 steps that DOS has not had yet */
static UINT8	mouse_now, mouse_sent;		/* buttons */

static void mouse_init(void)			/* in the firmware's world */
{
	static const EFI_GUID gptr = GUID_POINTER, gusb = GUID_USB_IO;
	EFI_HANDLE *h;
	UINTN n, i;

	/* the firmware may not have looked at every USB device so far */
	if (!EFI_ERROR(BS->LocateHandleBuffer(ByProtocol, &gusb, 0, &n, &h)))
		for (i = 0; i < n; i++)
			BS->ConnectController(h[i], 0, 0, 1);
	if (EFI_ERROR(BS->LocateHandleBuffer(ByProtocol, &gptr, 0, &n, &h)))
		return;
	for (i = 0; i < n && n_mice < sizeof mice / sizeof *mice; i++)
		if (h[i] != ST->ConsoleInHandle &&	/* that one only sums up the others */
		    !EFI_ERROR(BS->HandleProtocol(h[i], &gptr, (void **)&mice[n_mice]))) {
			mice[n_mice]->Reset(mice[n_mice], 0);
			n_mice++;
		}
}

static void mouse_read(void)			/* in the firmware's world */
{
	EFI_POINTER_STATE p;
	INT64 rx, ry;
	UINT32 i;

	for (i = 0; mouse_on && i < n_mice; i++) {
		memset(&p, 0, sizeof p);
		if (EFI_ERROR(mice[i]->GetState(mice[i], &p)))
			continue;
		rx = mice[i]->Mode->ResolutionX;	/* steps in 1 mm; a PS/2 mouse has 8 */
		ry = mice[i]->Mode->ResolutionY;
		mouse_dx += p.X * 256LL * 8 / (rx > 8 ? rx : 8);
		mouse_dy += p.Y * 256LL * 8 / (ry > 8 ? ry : 8);
		mouse_now = (p.Left ? 1 : 0) | (p.Right ? 2 : 0);
	}
}

/* Leaves a packet for UBIOS, which calls the mouse driver as soon as it may. */
static void mouse_send(void)
{
	INT64 x = mouse_dx / 256, y = mouse_dy / 256;

	if (!mouse_on || !ub->m_call || ub->mouse || (!x && !y && mouse_now == mouse_sent))
		return;
	x = x > 255 ? 255 : x < -255 ? -255 : x;
	y = y > 255 ? 255 : y < -255 ? -255 : y;
	mouse_dx -= x * 256;
	mouse_dy -= y * 256;
	mouse_sent = mouse_now;
	y = -y;					/* a PS/2 mouse counts up */
	ub->m_stat = (UINT16)(8 | mouse_now | (x < 0 ? 0x10 : 0) | (y < 0 ? 0x20 : 0));
	ub->m_x = (UINT8)x;
	ub->m_y = (UINT8)y;
	ub->mouse = 1;
}

static int mouse_call(UINT32 fn)		/* INT 15h, AH=C2h; 0 = no such thing */
{
	if (!n_mice || fn > 7)
		return 0;
	switch (fn) {
	case 0:					/* on and off */
		mouse_on = AH(ub->ebx) & 1;
		mouse_dx = mouse_dy = 0;
		ub->mouse = 0;
		break;
	case 1:					/* reset */
		mouse_on = 0;
		SET16(ub->ebx, 0x00AA);
		break;
	case 4:					/* what kind is it? */
		SETHL(ub->ebx, 0, AL(ub->ebx));
		break;
	case 6:					/* state: 4 steps in 1 mm, 100 a second */
		if (!AH(ub->ebx)) {
			SETHL(ub->ebx, 0, mouse_on ? 0x20 : 0);
			SET16(ub->ecx, 2);
			SET16(ub->edx, 100);
		}
		break;
	case 7:					/* the driver's routine */
		ub->m_call = (UINT32)ub->es << 16 | (UINT16)ub->ebx;
		break;
	}
	SETHL(ub->eax, 0, fn);
	return 1;
}

/*
 * The firmware reads the keyboard on its own timer, which stands still while DOS runs.
 * This lets it catch up. The pauses give the keyboard time to send what it has saved.
 * In the firmware's world.
 */
static void catch_up(void)
{
	UINT64 t = now(), n = 0, i;

	if (timer && timer_period)
		n = (t - last_visit) * 10000 / (MS * timer_period);
	for (i = 0; i < n && i < 8; i++) {
		if (EFI_ERROR(timer->GenerateSoftInterrupt(timer)))
			break;
		if (i & 1)
			BS->Stall(250);
	}
	if (n)
		last_visit = t;
}

/* wait: up to 10 ms for a key, with the CPU at rest */
static void poll_keys(int wait)
{
	struct { UINT16 key; UINT32 shift, toggle; } got[16];
	EFI_KEY_DATA d;
	EFI_EVENT ev[2];
	UINTN which;
	UINT32 n = 0, i, tail, next, f;

	fw_enter(1);
	catch_up();
	if (wait) {
		ev[0] = keys ? keys->WaitForKeyEx : ST->ConIn->WaitForKey;
		ev[1] = wait_event;
		BS->WaitForEvent(2, ev, &which);
		last_visit = now();
	} else
		BS->Stall(1);
	while (n < 16) {
		memset(&d, 0, sizeof d);
		if (EFI_ERROR(keys ? keys->ReadKeyStrokeEx(keys, &d) : ST->ConIn->ReadKeyStroke(ST->ConIn, &d.Key)))
			break;
		got[n].shift = d.KeyState.KeyShiftState;
		got[n].toggle = d.KeyState.KeyToggleState;
		got[n].key = pc_key(d.Key, d.KeyState.KeyShiftState);
		n++;
	}
	mouse_read();
	fw_leave();
	last_poll = now();

	for (i = 0; i < n; i++) {
		if (got[i].shift & EFI_SHIFT_STATE_VALID) {
			f = BDA8(0x17) & 0xF0;
			f |= (got[i].shift & EFI_RIGHT_SHIFT ? 1 : 0) | (got[i].shift & EFI_LEFT_SHIFT ? 2 : 0);
			f |= got[i].shift & (EFI_LEFT_CONTROL | EFI_RIGHT_CONTROL) ? 4 : 0;
			f |= got[i].shift & (EFI_LEFT_ALT | EFI_RIGHT_ALT) ? 8 : 0;
			if (got[i].toggle & EFI_TOGGLE_STATE_VALID)
				f = (f & 0x8F) | (got[i].toggle & 7) << 4;
			BDA8(0x17) = (UINT8)f;
		}
		if (!got[i].key)
			continue;
		tail = BDA16(0x1C);
		next = tail + 2 < BDA16(0x82) ? tail + 2 : BDA16(0x80);
		if (next == BDA16(0x1A))
			break;				/* buffer full */
		BDA16(tail) = got[i].key;
		BDA16(0x1C) = (UINT16)next;
	}
}

static void say(const CHAR16 *s) { ST->ConOut->OutputString(ST->ConOut, s); }

/*---------------------------------------------------------------------------
 * Disk
 *-------------------------------------------------------------------------*/

#define BUFSECS		128
typedef struct {
	UINT32		drive;			/* number for INT 13h: 0 or 80h */
	UINT32		cyls, heads, spt;
	UINT64		total;			/* sectors */
	EFI_BLOCK_IO	*disk;			/* a whole disk, */
	EFI_FILE	*image;			/* or a disk image */
	int		unsaved, read_only;
} UNIT;
static UNIT	units[2];			/* the boot disk, and the one Setup installs on */
static UINT32	n_units;
static UINT8	*sectors;			/* BUFSECS sectors, aligned to a page */
static UINT64	last_write;

/* in the firmware's world */
static EFI_STATUS disk_io(UNIT *u, int write, UINT64 lba, UINT32 n)
{
	EFI_BLOCK_IO *disk = u->disk;
	EFI_FILE *image = u->image;
	UINTN len = n * 512ULL;
	EFI_STATUS s;

	if (disk)
		return write ? disk->WriteBlocks(disk, disk->Media->MediaId, lba, len, sectors)
			     : disk->ReadBlocks(disk, disk->Media->MediaId, lba, len, sectors);
	s = image->SetPosition(image, lba * 512);
	if (!EFI_ERROR(s))
		s = write ? image->Write(image, &len, sectors) : image->Read(image, &len, sectors);
	return EFI_ERROR(s) ? s : len == n * 512ULL ? EFI_SUCCESS : EFI_ERR(7);
}

static UNIT *hard_disk(void)			/* the one that DOS has, if any */
{
	UINT32 i;

	for (i = 0; i < n_units; i++)
		if (units[i].drive & 0x80)
			return &units[i];
	return 0;
}

/* Makes the firmware write what it still has in memory: when DOS waits for a key or
   restarts, and shortly after the last write. */
static void save(void)
{
	UNIT *u;

	for (u = units; u < units + n_units; u++) {
		if (!u->unsaved)
			continue;
		fw_enter(1);
		if (u->disk)
			u->disk->FlushBlocks(u->disk);
		else
			u->image->Flush(u->image);
		fw_leave();
		u->unsaved = 0;
	}
}

static void disk_done(UINT8 status)		/* also for INT 13h, AH=1 */
{
	SETHL(ub->eax, status, AL(ub->eax));
	BDA8(0x74) = status;
	ub->flags = (UINT16)(status ? ub->flags | CF : ub->flags & ~CF);
}

/*
 * Other drives: CD-ROM drives, E0h and up, and hard disks, 80h and up, the boot disk first.
 * DOS does not see them. Drivers such as CDROM.SYS and NTFS.EXE read them with INT 13h,
 * AH=41h, 42h and 48h. There is no way to write to them.
 */
static EFI_BLOCK_IO	*cds[4], *others[8];
static UINT32		n_cds, n_others;
static UINT32		cd_id[4];		/* the disc that was in it, */
static UINT64		cd_seen[4];		/* and when */
static UINT8		cd_new[4];

static void drives_init(void)			/* in the firmware's world */
{
	static const EFI_GUID gbio = GUID_BLOCK_IO;
	EFI_BLOCK_IO *b;
	EFI_HANDLE *h;
	UINTN n, i;
	UINT32 k;

	if (EFI_ERROR(BS->LocateHandleBuffer(ByProtocol, &gbio, 0, &n, &h)))
		return;
	for (i = 0; i < n; i++) {
		if (EFI_ERROR(BS->HandleProtocol(h[i], &gbio, (void **)&b)) || b->Media->LogicalPartition)
			continue;
		for (k = 0; k < n_units && units[k].disk != b; k++)
			;
		if (k < n_units)
			continue;
		if (b->Media->RemovableMedia && b->Media->BlockSize == 2048) {
			if (n_cds < sizeof cds / sizeof *cds)
				cds[n_cds++] = b;
		} else if (b->Media->MediaPresent && (b->Media->BlockSize == 512 || b->Media->BlockSize == 4096)) {
			if (n_others < sizeof others / sizeof *others)
				others[n_others++] = b;
		}
	}
}

/* Is the disc in drive i still the same? Asks the drive at most once a second. */
static EFI_STATUS cd_look(UINT32 i)
{
	EFI_BLOCK_IO *b = cds[i];
	EFI_STATUS st;
	UINT32 k;

	if (cd_seen[i] && now() - cd_seen[i] < HZ)
		return EFI_SUCCESS;
	fw_enter(1);
	for (k = 0; k < 3; k++) {
		st = b->ReadBlocks(b, b->Media->MediaId, 16, 2048, sectors);
		if (st != EFI_ERR(13))		/* it was changed: try with the new one */
			break;
	}
	fw_leave();
	cd_seen[i] = 0;
	if (EFI_ERROR(st))
		return st;
	if (b->Media->MediaId != cd_id[i])
		cd_new[i] = 1;
	cd_id[i] = b->Media->MediaId;
	cd_seen[i] = now();
	return st;
}

static int is_other(UINT32 d)
{
	return d >= 0xE0 ? d - 0xE0 < n_cds : d >= 0x80 && d - 0x80 < n_others + !!hard_disk();
}

static void read_other(UINT32 fn, UINT32 d)
{
	UINT8 *p = (UINT8 *)(UINT64)LINEAR(ub->ds, ub->esi), *mem;
	UINT32 i = d & 0x1F, n, part, max, per = 1, skip = 0;
	UINT64 lba, size;
	EFI_BLOCK_IO *b = 0;
	EFI_STATUS st;
	int cd = d >= 0xE0;
	UNIT *u = cd || i ? 0 : hard_disk();

	if (cd)
		b = cds[i];
	else if (!u)
		b = others[i - !!hard_disk()];
	if (b)
		per = cd ? 1 : b->Media->BlockSize / 512;	/* drivers always get sectors of 512 bytes */
	if (fn == 0x41) {				/* are these functions there? */
		SET16(ub->ebx, 0xAA55);
		SET16(ub->ecx, 1);
		disk_done(0);
		SETHL(ub->eax, 0x21, 0);
		return;
	}
	if (cd && EFI_ERROR(cd_look(i))) {
		disk_done(0x31);			/* no disc */
		return;
	}
	size = u ? u->total : (b->Media->LastBlock + 1) * per;
	if (fn == 0x48) {				/* size */
		memset(p + 2, 0, 24);
		p[0] = 0x1A;
		p[1] = 0;
		if (cd) {				/* bit 0: another disc than last time */
			p[2] = cd_new[i];
			cd_new[i] = 0;
		}
		*(UINT64 *)(p + 16) = size;
		*(UINT16 *)(p + 24) = cd ? 2048 : 512;
		disk_done(0);
		return;
	}
	n = p[2] | p[3] << 8;				/* AH=42h: read */
	mem = (UINT8 *)(UINT64)LINEAR(p[6] | p[7] << 8, p[4] | p[5] << 8);
	lba = *(UINT64 *)(p + 8);
	if (lba >= size || n > size - lba) {
		disk_done(4);
		return;
	}
	max = BUFSECS * 512 / (cd ? 2048 : 512);
	for (; n; n -= part, lba += part) {
		skip = (UINT32)(lba % per);
		part = n < max - skip ? n : max - skip;
		fw_enter(1);
		if (u)
			st = disk_io(u, 0, lba, part);
		else
			st = b->ReadBlocks(b, b->Media->MediaId, lba / per,
				(skip + part + per - 1) / per * (UINT64)b->Media->BlockSize, sectors);
		fw_leave();
		if (EFI_ERROR(st)) {
			if (cd)
				cd_seen[i] = 0;
			disk_done(st == EFI_ERR(12) || st == EFI_ERR(13) ? 0x31 : 0x10);
			return;
		}
		part *= cd ? 2048 : 512;
		memcpy(mem, sectors + skip * 512, part);
		mem += part;
		part /= cd ? 2048 : 512;
	}
	if (cd)
		cd_seen[i] = now();
	disk_done(0);
}

static void int13(void)
{
	UINT32 fn = AH(ub->eax), n = AL(ub->eax), done, part, c, h, s;
	UINT8 *mem = (UINT8 *)(UINT64)LINEAR(ub->es, ub->ebx);
	UINT64 lba;
	EFI_STATUS st;
	UNIT *u;

	if (fn == 1) {
		SETHL(ub->eax, BDA8(0x74), 0);
		ub->flags = (UINT16)(BDA8(0x74) ? ub->flags | CF : ub->flags & ~CF);
		return;
	}
	if ((fn == 0x41 || fn == 0x42 || fn == 0x48) && is_other(AL(ub->edx))) {
		read_other(fn, AL(ub->edx));
		return;
	}
	for (u = units; u < units + n_units && u->drive != AL(ub->edx); u++)
		;
	if (u == units + n_units) {
		if (fn == 8 || fn == 0x15) {	/* how many drives of this kind are there? */
			for (c = 0, u = units; u < units + n_units; u++)
				c += !((u->drive ^ ub->edx) & 0x80);
			SET16(ub->edx, c);
			SET16(ub->ecx, 0);
		}
		if (fn == 0x15) {
			SETHL(ub->eax, 0, n);
			ub->flags &= ~CF;
			return;
		}
		disk_done(fn ? 1 : 0);
		return;
	}
	switch (fn) {
	case 0x00: case 0x0D:			/* reset */
	case 0x09: case 0x0C: case 0x10: case 0x11: case 0x14:	/* nothing to set up or move */
		disk_done(0);
		return;
	case 0x02: case 0x03: case 0x04:	/* read, write, verify */
		c = AH(ub->ecx) | (ub->ecx & 0xC0) << 2;
		h = AH(ub->edx);
		s = ub->ecx & 0x3F;
		lba = ((UINT64)c * u->heads + h) * u->spt + s - 1;
		if (!n || !s || s > u->spt || h >= u->heads || lba + n > u->total) {
			SETHL(ub->eax, 0, 0);
			disk_done(4);		/* sector not found */
			return;
		}
		if (fn == 3 && u->read_only) {
			disk_done(3);
			return;
		}
		if (fn == 4) {
			disk_done(0);
			return;
		}
		for (done = 0; done < n; done += part) {
			part = n - done < BUFSECS ? n - done : BUFSECS;
			if (fn == 3)
				memcpy(sectors, mem + done * 512, part * 512ULL);
			fw_enter(1);
			st = disk_io(u, fn == 3, lba + done, part);
			fw_leave();
			if (EFI_ERROR(st)) {
				SETHL(ub->eax, 0, done);
				disk_done(fn == 3 ? 0xCC : 0x10);
				return;
			}
			if (fn == 2)
				memcpy(mem + done * 512, sectors, part * 512ULL);
			else
				u->unsaved = 1;
		}
		last_write = now();
		disk_done(0);
		return;
	case 0x05:				/* format a track: fill it */
		c = AH(ub->ecx) | (ub->ecx & 0xC0) << 2;
		lba = ((UINT64)c * u->heads + AH(ub->edx)) * u->spt;
		if (u->read_only || AH(ub->edx) >= u->heads || lba + u->spt > u->total) {
			disk_done(u->read_only ? 3 : 4);
			return;
		}
		memset(sectors, 0xF6, u->spt * 512ULL);
		fw_enter(1);
		st = disk_io(u, 1, lba, u->spt);
		fw_leave();
		u->unsaved = 1;
		last_write = now();
		disk_done(EFI_ERROR(st) ? 0xCC : 0);
		return;
	case 0x08:				/* size: last cylinder, head and sector */
		c = u->cyls - 1;
		SET16(ub->ecx, (c & 0xFF) << 8 | (c >> 2 & 0xC0) | u->spt);
		SETHL(ub->edx, u->heads - 1, 1);
		if (!(u->drive & 0x80)) {
			SETHL(ub->ebx, 0, u->cyls == 40 ? 1 : u->spt == 15 ? 2 : u->spt == 9 ? 3 : u->spt == 36 ? 5 : 4);
			ub->es = (UINT16)((UINT64)ub >> 4);
			SET16(ub->edi, ub->diskparm);
		}
		SETHL(ub->eax, 0, 0);
		disk_done(0);
		return;
	case 0x15:				/* kind of drive */
		if (u->drive & 0x80) {
			SET16(ub->ecx, u->total >> 16);
			SET16(ub->edx, u->total);
		}
		SETHL(ub->eax, u->drive & 0x80 ? 3 : 1, n);
		ub->flags &= ~CF;
		return;
	case 0x17: case 0x18:			/* kind of diskette, before formatting it */
		if (!(u->drive & 0x80)) {
			ub->es = (UINT16)((UINT64)ub >> 4);
			SET16(ub->edi, ub->diskparm);
			disk_done(0);
			return;
		}
	}
	disk_done(1);
}

static UINT32 dp_length(const EFI_DEVICE_PATH *p)	/* without the end node */
{
	const UINT8 *q = (const UINT8 *)p;

	while (q[0] != 0x7F)
		q += q[2] | q[3] << 8;
	return (UINT32)(q - (const UINT8 *)p);
}

static int same(const UINT8 *a, const UINT8 *b, UINT32 n)
{
	while (n--)
		if (*a++ != *b++)
			return 0;
	return 1;
}

/* the disk that this program's partition is on */
static EFI_BLOCK_IO *whole_disk(EFI_HANDLE part)
{
	static const EFI_GUID gbio = GUID_BLOCK_IO, gdp = GUID_DEVICE_PATH;
	EFI_DEVICE_PATH *mine, *p;
	EFI_BLOCK_IO *b;
	EFI_HANDLE *h;
	UINTN n, i;
	UINT32 len;

	if (EFI_ERROR(BS->HandleProtocol(part, &gdp, (void **)&mine)) ||
	    EFI_ERROR(BS->LocateHandleBuffer(ByProtocol, &gbio, 0, &n, &h)))
		return 0;
	for (i = 0; i < n; i++)
		if (!EFI_ERROR(BS->HandleProtocol(h[i], &gbio, (void **)&b)) &&
		    !EFI_ERROR(BS->HandleProtocol(h[i], &gdp, (void **)&p)) &&
		    !b->Media->LogicalPartition && b->Media->MediaPresent &&
		    (len = dp_length(p)) != 0 && len <= dp_length(mine) &&
		    same((UINT8 *)p, (UINT8 *)mine, len))
			return b;
	return 0;
}

static UINT32 get32(const UINT8 *p) { return p[0] | p[1] << 8 | p[2] << 16 | (UINT32)p[3] << 24; }

static UINT32 num_len(CHAR16 *s, UINT64 n)	/* writes n, returns its length */
{
	UINT32 i = 0, k;
	CHAR16 t[20];

	do
		t[i++] = (CHAR16)('0' + n % 10);
	while (n /= 10);
	for (k = 0; k < i; k++)
		s[k] = t[i - 1 - k];
	return i;
}

/* Cylinders, heads and sectors for a disk without an MS-DOS partition: what most BIOSes use
   for a disk of this size, so that the disk works in other computers, too. */
static void geometry(UNIT *u)
{
	u->spt = 63;
	for (u->heads = 16; u->heads < 255 && u->total > 1024ULL * u->heads * 63; )
		u->heads = u->heads < 128 ? u->heads * 2 : 255;
	u->cyls = (UINT32)(u->total / (u->heads * 63) > 1024 ? 1024 : u->total / (u->heads * 63));
}

/* What is on this disk? 0 = something that is not for us, 1 = nothing, 2 = an MS-DOS
   partition. Fills in the geometry. */
static int disk_kind(UNIT *u)
{
	UINT32 i, k, start = 0, spt, heads;
	UINT8 *p, end[2] = { 0, 0 };
	int mine = 0, any = 0;

	geometry(u);
	if (u->total < 2048 || EFI_ERROR(disk_io(u, 0, 0, 2)))
		return 0;
	if (same(sectors + 512, (const UINT8 *)"EFI PART", 8))
		return 0;
	if (sectors[510] != 0x55 || sectors[511] != 0xAA) {
		UINT8 fill = sectors[0];		/* really empty: 256 sectors all the same */

		for (k = 0; k < 256; k += BUFSECS) {
			if (EFI_ERROR(disk_io(u, 0, k, BUFSECS)))
				return 0;
			for (i = 0; i < BUFSECS * 512; i++)
				if (sectors[i] != fill)
					return 0;
		}
		return 1;
	}
	if ((sectors[0] == 0xEB || sectors[0] == 0xE9) && (sectors[11] | sectors[12] << 8) == 512)
		return 0;				/* one volume, without partitions */
	for (i = 0; i < 4; i++) {
		p = sectors + 446 + 16 * i;
		if (p[4] == 0xEE)
			return 0;
		any |= p[4];
		if (!mine && (p[4] == 1 || p[4] == 4 || p[4] == 6)) {
			mine = 1;
			start = get32(p + 8);
			end[0] = p[5];
			end[1] = p[6];
		}
	}
	if (!mine)
		return any ? 0 : 1;
	spt = end[1] & 63;				/* as the partition was made */
	heads = end[0] + 1;
	if (!EFI_ERROR(disk_io(u, 0, start, 1)) && sectors[510] == 0x55 && sectors[511] == 0xAA && sectors[24]) {
		spt = sectors[24] | sectors[25] << 8;	/* and formatted */
		heads = sectors[26] | sectors[27] << 8;
	}
	if (spt && spt <= 63 && heads && heads <= 255) {
		u->spt = spt;
		u->heads = heads;
		u->cyls = (UINT32)(u->total / (heads * spt) > 1024 ? 1024 : u->total / (heads * spt));
	}
	return 2;
}

/* Setup: which disk is MS-DOS to be installed on? */
static void choose_disk(EFI_HANDLE volume)
{
	static const EFI_GUID gbio = GUID_BLOCK_IO;
	static UNIT found[9];
	EFI_BLOCK_IO *b, *mine = whole_disk(volume);
	EFI_HANDLE *h;
	EFI_INPUT_KEY k;
	CHAR16 line[80];
	const CHAR16 *s;
	UINTN n, i, w;
	UINT32 count = 0, other = 0, at, j;
	int kind[9];

	if (EFI_ERROR(BS->LocateHandleBuffer(ByProtocol, &gbio, 0, &n, &h)))
		return;
	for (i = 0; i < n && count < 9; i++) {
		if (EFI_ERROR(BS->HandleProtocol(h[i], &gbio, (void **)&b)) || b == mine || b->Media->LogicalPartition ||
		    !b->Media->MediaPresent || b->Media->BlockSize == 2048)
			continue;
		found[count].drive = 0x80;
		found[count].disk = b;
		found[count].total = b->Media->LastBlock + 1;
		if (b->Media->BlockSize == 512 && !b->Media->ReadOnly && (kind[count] = disk_kind(&found[count])) != 0)
			count++;
		else
			other++;
	}
	j = 0;
	if (count > 1) {
		ST->ConOut->ClearScreen(ST->ConOut);
		say(L"MS-DOS 4.0 Setup\r\n\r\nWhich disk should MS-DOS be installed on?\r\n\r\n");
		for (i = 0; i < count; i++) {
			line[0] = line[1] = ' ';
			line[2] = (CHAR16)('1' + i);
			line[3] = line[4] = ' ';
			at = 5 + num_len(line + 5, found[i].total / 2048);
			for (s = kind[i] == 1 ? L" MB, empty\r\n" : L" MB, with an MS-DOS partition\r\n"; *s; )
				line[at++] = *s++;
			line[at] = 0;
			say(line);
		}
		if (other)
			say(L"\r\nDisks of other systems are not in this list.\r\n");
		say(L"\r\nPress the number of the disk.\r\n");
		do {
			BS->WaitForEvent(1, &ST->ConIn->WaitForKey, &w);
			k.UnicodeChar = 0;
			ST->ConIn->ReadKeyStroke(ST->ConIn, &k);
		} while (k.UnicodeChar < '1' || k.UnicodeChar >= '1' + count);
		j = k.UnicodeChar - '1';
	}
	if (count) {
		units[1] = found[j];
		n_units = 2;
	}
}

/* Finds the boot disk and leaves its first sector in the buffer. */
static const CHAR16 *disk_init(EFI_HANDLE volume)
{
	static const EFI_GUID gfs = GUID_FILE_SYSTEM;
	static const struct { UINT16 kb; UINT8 c, h, s; } floppies[] = {
		{ 160, 40, 1, 8 }, { 180, 40, 1, 9 }, { 320, 40, 2, 8 }, { 360, 40, 2, 9 },
		{ 720, 80, 2, 9 }, { 1200, 80, 2, 15 }, { 1440, 80, 2, 18 }, { 2880, 80, 2, 36 }
	};
	EFI_FILE_SYSTEM *fs;
	EFI_FILE *root;
	UINT64 addr = 0xFFFFFFFF;
	UINT32 i, start;
	UINT8 type;
	UNIT *u = &units[0];
	int setup = 0;

	if (EFI_ERROR(BS->AllocatePages(AllocateMaxAddress, EfiLoaderData, BUFSECS * 512 / PAGE, &addr)))
		return L"not enough memory";
	sectors = (UINT8 *)addr;
	n_units = 1;

	if (!EFI_ERROR(BS->HandleProtocol(volume, &gfs, (void **)&fs)) && !EFI_ERROR(fs->OpenVolume(fs, &root))) {
		if (!EFI_ERROR(root->Open(root, &u->image, L"\\SETUP.IMG", EFI_FILE_READ, 0)))
			setup = u->read_only = 1;
		else if (EFI_ERROR(root->Open(root, &u->image, L"\\MSDOS.IMG", EFI_FILE_READ | EFI_FILE_WRITE, 0))) {
			u->read_only = 1;
			if (EFI_ERROR(root->Open(root, &u->image, L"\\MSDOS.IMG", EFI_FILE_READ, 0))) {
				u->image = 0;
				u->read_only = 0;
			}
		}
		root->Close(root);
	}
	if (u->image) {
		u->image->SetPosition(u->image, 0xFFFFFFFFFFFFFFFFULL);
		u->image->GetPosition(u->image, &u->total);
		u->total /= 512;
		for (i = 0; i < sizeof floppies / sizeof *floppies; i++)
			if (u->total == floppies[i].kb * 2) {
				u->drive = 0;
				u->cyls = floppies[i].c;
				u->heads = floppies[i].h;
				u->spt = floppies[i].s;
				if (setup)
					choose_disk(volume);
				return EFI_ERROR(disk_io(u, 0, 0, 1)) ? L"cannot read the disk image" : 0;
			}
		if (setup)
			return L"SETUP.IMG is not the image of a diskette";
	} else {
		u->disk = whole_disk(volume);
		if (!u->disk)
			return L"cannot find the disk this program is on";
		if (u->disk->Media->BlockSize != 512)
			return L"this disk does not have 512-byte sectors; use MSDOS.IMG instead";
		u->total = u->disk->Media->LastBlock + 1;
		u->read_only = u->disk->Media->ReadOnly;
	}

	u->drive = 0x80;
	if (EFI_ERROR(disk_io(u, 0, 0, 1)))
		return L"cannot read the disk";
	for (i = 0; i < 4; i++) {		/* the active MS-DOS partition */
		UINT8 *p = sectors + 446 + 16 * i;
		type = p[4];
		if (p[0] == 0x80 && (type == 1 || type == 4 || type == 6))
			break;
	}
	if (i == 4 || sectors[510] != 0x55 || sectors[511] != 0xAA)
		return L"found no MSDOS.IMG, and no active MS-DOS partition on this disk";
	start = get32(sectors + 446 + 16 * i + 8);
	if (EFI_ERROR(disk_io(u, 0, start, 1)))
		return L"cannot read the MS-DOS partition";
	u->spt = sectors[24] | sectors[25] << 8;	/* as MS-DOS formatted it */
	u->heads = sectors[26] | sectors[27] << 8;
	if (!u->spt || u->spt > 63 || !u->heads || u->heads > 255)
		return L"the MS-DOS partition is not formatted";
	u->cyls = (UINT32)(u->total / (u->heads * u->spt) > 1024 ? 1024 : u->total / (u->heads * u->spt));
	return EFI_ERROR(disk_io(u, 0, 0, 1)) ? L"cannot read the disk" : 0;
}

/*---------------------------------------------------------------------------
 * Clock, system services
 *-------------------------------------------------------------------------*/

static UINT8 bcd(UINT32 n) { return (UINT8)((n / 10 % 10) << 4 | n % 10); }
static UINT8 unbcd(UINT32 n) { return (UINT8)((n >> 4 & 15) * 10 + (n & 15)); }

static void clock(void)
{
	UINT32 fn = AH(ub->eax);
	EFI_TIME t;
	EFI_STATUS s;

	if (fn < 2 || fn > 5) {
		ub->flags |= CF;
		return;
	}
	fw_enter(0);
	s = ST->RuntimeServices->GetTime(&t, 0);
	if (!EFI_ERROR(s) && fn == 3) {
		t.Hour = unbcd(AH(ub->ecx));
		t.Minute = unbcd(AL(ub->ecx));
		t.Second = unbcd(AH(ub->edx));
		t.Nanosecond = 0;
		s = ST->RuntimeServices->SetTime(&t);
	} else if (!EFI_ERROR(s) && fn == 5) {
		t.Year = (UINT16)(unbcd(AH(ub->ecx)) * 100 + unbcd(AL(ub->ecx)));
		t.Month = unbcd(AH(ub->edx));
		t.Day = unbcd(AL(ub->edx));
		s = ST->RuntimeServices->SetTime(&t);
	}
	fw_leave();
	if (EFI_ERROR(s)) {
		ub->flags |= CF;
		return;
	}
	ub->flags &= ~CF;
	if (fn == 2) {
		SETHL(ub->ecx, bcd(t.Hour), bcd(t.Minute));
		SETHL(ub->edx, bcd(t.Second), 0);
	} else if (fn == 4) {
		SETHL(ub->ecx, bcd(t.Year / 100), bcd(t.Year % 100));
		SETHL(ub->edx, bcd(t.Month), bcd(t.Day));
	}
}

static void int15(void)
{
	UINT32 ax = (UINT16)ub->eax, i;
	UINT8 *g;

	ub->flags &= ~CF;
	switch (ax >> 8) {
	case 0x24:				/* address line A20 is always on */
		SETHL(ub->eax, 0, ax == 0x2402 ? 1 : ax);
		if (ax == 0x2403)
			SET16(ub->ebx, 3);
		return;
	case 0x86:				/* wait CX:DX microseconds */
		i = (ub->ecx & 0xFFFF) << 16 | (ub->edx & 0xFFFF);
		while (i) {			/* the ACPI timer starts over every 4 seconds */
			ax = i < 1000000 ? i : 1000000;
			fw_enter(0);
			BS->Stall(ax);
			fw_leave();
			(void)now();
			i -= ax;
		}
		return;
	case 0x87:				/* copy CX words; ES:SI -> descriptors */
		g = (UINT8 *)(UINT64)LINEAR(ub->es, ub->esi);
		memcpy((void *)(UINT64)(g[0x1A] | g[0x1B] << 8 | g[0x1C] << 16 | (UINT32)g[0x1F] << 24),
			(void *)(UINT64)(g[0x12] | g[0x13] << 8 | g[0x14] << 16 | (UINT32)g[0x17] << 24),
			(ub->ecx & 0xFFFF) * 2ULL);
		SETHL(ub->eax, 0, ax);
		return;
	case 0x88:
		SET16(ub->eax, ext_kb);
		return;
	case 0x90: case 0x91:			/* a device is busy, or ready */
		SETHL(ub->eax, 0, ax);
		return;
	case 0xC0:
		ub->es = (UINT16)((UINT64)ub >> 4);
		SET16(ub->ebx, ub->sysconf);
		SETHL(ub->eax, 0, ax);
		return;
	case 0xC2:
		if (!mouse_call(ax & 0xFF))
			break;
		return;
	case 0xEF:				/* our own calls, for drivers: UEFI.TXT */
		if (ax == 0xEF00) {		/* who are we? */
			SET16(ub->ebx, 0x5545);	/* "UE", "FI" */
			SET16(ub->ecx, 0x4649);
		} else if (ax == 0xEF01) {	/* how many CD-ROM drives and hard disks? */
			SET16(ub->ebx, 0x5545);
			SETHL(ub->ecx, n_others + !!hard_disk(), n_cds);
		} else if (ax == 0xEF02) {	/* look at the mouse */
			if (now() - last_poll > 5 * MS)
				poll_keys(0);
		} else
			break;
		SET16(ub->eax, 0);
		return;
	case 0xE8:
		i = (UINT16)ub->ebx;
		if (ax != 0xE820 || ub->edx != 0x534D4150 || (ub->ecx & 0xFFFF) < 20 || i >= n_e820)
			break;
		memcpy((void *)(UINT64)LINEAR(ub->es, ub->edi), &e820[i], 20);
		ub->eax = 0x534D4150;
		ub->ecx = 20;
		ub->ebx = i + 1 < n_e820 ? i + 1 : 0;
		return;
	}
	ub->flags |= CF;
	SETHL(ub->eax, 0x86, ax);		/* no such function */
}

/*---------------------------------------------------------------------------
 * Getting started
 *-------------------------------------------------------------------------*/

static UINT8	map[65536];
static UINTN	map_size, map_step;

static int get_map(void)
{
	UINTN key;
	UINT32 ver;

	map_size = sizeof map;
	return !EFI_ERROR(BS->GetMemoryMap(&map_size, (void *)map, &key, &map_step, &ver));
}

static int is_free(UINT32 type) { return type == EfiConventionalMemory; }

static void add_e820(UINT64 base, UINT64 size, UINT32 type)	/* sorted by address */
{
	UINT32 i;

	if (!size || n_e820 == sizeof e820 / sizeof *e820)
		return;
	for (i = n_e820++; i && e820[i - 1].base > base; i--)
		e820[i] = e820[i - 1];
	e820[i].base = base;
	e820[i].size = size;
	e820[i].type = type;
}

/* Takes the memory DOS can have. The firmware keeps up to 64 MB to work with. */
static const CHAR16 *memory_init(UINT32 *low_top)
{
	EFI_MEMORY_DESCRIPTOR *m;
	UINT64 end, big = 0, addr, size;
	UINTN i, o;
	int again;

	if (!get_map())
		return L"cannot get the memory map";

	/* below 640 KB: everything up to the first page the firmware uses */
	end = PAGE;
	do {
		again = 0;
		for (o = 0; o < map_size; o += map_step) {
			m = (void *)(map + o);
			if (is_free(m->Type) && m->PhysicalStart <= end &&
			    m->PhysicalStart + m->NumberOfPages * PAGE > end) {
				end = m->PhysicalStart + m->NumberOfPages * PAGE;
				again = 1;
			}
		}
	} while (again);
	if (end > 0xA0000)
		end = 0xA0000;
	if (end < 0x30000)
		return L"the firmware uses too much memory below 640 KB";
	addr = PAGE;
	if (EFI_ERROR(BS->AllocatePages(AllocateAddress, EfiLoaderData, end / PAGE - 1, &addr)))
		return L"cannot get the memory below 640 KB";
	*low_top = (UINT32)end - PAGE;		/* the last page is for UBIOS */
	add_e820(0, *low_top, 1);
	add_e820(*low_top, 0x100000 - *low_top, 2);

	/* above 1 MB; the biggest part below 4 GB is where the firmware keeps some */
	for (o = 0; o < map_size; o += map_step) {
		m = (void *)(map + o);
		size = m->NumberOfPages * PAGE;
		if (is_free(m->Type) && m->PhysicalStart > MB && m->PhysicalStart + size <= 4 * GB && size > big)
			big = size;
	}
	for (i = 0, o = 0; o < map_size; o += map_step) {
		m = (void *)(map + o);
		addr = m->PhysicalStart;
		size = m->NumberOfPages * PAGE;
		if (!is_free(m->Type) || addr < MB || size < MB)
			continue;
		if (size == big && !i && addr != MB) {
			i = 1;
			size -= (size / 2 < 64 * MB ? size / 2 : 64 * MB) & ~(PAGE - 1);
		}
		if (EFI_ERROR(BS->AllocatePages(AllocateAddress, EfiLoaderData, size / PAGE, &addr)))
			continue;
		if (addr == MB)
			ext_kb = (UINT32)(size / 1024 > 0xFC00 ? 0xFC00 : size / 1024);
		add_e820(addr, size, 1);
	}
	return 0;
}

/* Page tables of our own, below 4 GB, that map everything one to one. */
static const CHAR16 *paging_init(void)
{
	EFI_MEMORY_DESCRIPTOR *m;
	UINT64 limit = 4 * GB, addr = 0xFFFFFFFF, *t, gb, i;
	UINTN o;

	for (o = 0; o < map_size; o += map_step) {
		m = (void *)(map + o);
		if (m->Type <= EfiConventionalMemory && m->PhysicalStart + m->NumberOfPages * PAGE > limit)
			limit = m->PhysicalStart + m->NumberOfPages * PAGE;
	}
	gb = (limit + GB - 1) / GB;
	if (gb > 512)
		gb = 512;
	if (EFI_ERROR(BS->AllocatePages(AllocateMaxAddress, EfiLoaderData, 3 + gb, &addr)))
		return L"not enough memory below 4 GB";
	t = (UINT64 *)addr;
	memset(t, 0, 3 * PAGE);
	t[0] = (addr + PAGE) | 3;		/* level 5, used only if the firmware does */
	t[512] = (addr + 2 * PAGE) | 3;
	for (i = 0; i < gb; i++)
		t[1024 + i] = (addr + (3 + i) * PAGE) | 3;
	for (i = 0; i < gb * 512; i++)
		t[1536 + i] = i << 21 | 0x83;
	own_cr3 = __readcr4() & 0x1000 ? addr : addr + PAGE;
	return 0;
}

static void clock_init(void)
{
	EFI_TIME t;

	if (EFI_ERROR(ST->RuntimeServices->GetTime(&t, 0)))
		t.Hour = t.Minute = t.Second = 0;
	*(UINT32 *)(page0_dos + 0x46C) = (UINT32)((t.Hour * 3600ULL + t.Minute * 60 + t.Second) * HZ / TICK);
}

/* Interrupt vectors and BIOS data for DOS, made in PAGE0_DOS */
static void page0_init(UINT16 seg)
{
	UINT16 *v = (UINT16 *)((UINT8 *)ub + ub->vectors);
	UINT8 *b = page0_dos + 0x400;
	UINT32 i;

	for (i = 0; i < 256; i++) {
		*(UINT16 *)(page0_dos + i * 4) = ub->ignore;
		*(UINT16 *)(page0_dos + i * 4 + 2) = seg;
	}
	for (; *v != 0xFFFF; v += 2)
		*(UINT16 *)(page0_dos + v[0] * 4) = v[1];

	b[0x10] = (UINT8)(0x22 | (units[0].drive & 0x80 ? 0 : 1) | (n_mice ? 4 : 0));	/* FPU, 80 x 25 color, diskette? mouse? */
	*(UINT16 *)(b + 0x13) = (UINT16)((UINT64)ub / 1024);	/* KB of memory */
	b[0x1A] = b[0x1C] = b[0x80] = 0x1E;			/* keyboard buffer */
	b[0x82] = 0x3E;
	*(UINT16 *)(b + 0x63) = 0x3D4;				/* video ports, rows, font */
	b[0x84] = ROWS - 1;
	b[0x85] = 16;
	b[0x87] = 0x60;
	b[0x88] = 9;
	b[0x75] = hard_disk() ? 1 : 0;				/* hard disks */
	b[0x96] = 0x10;						/* 101-key keyboard */
}

static UINT8 cmos(UINT8 reg) { __outbyte(0x70, reg); return __inbyte(0x71); }

static UINT32 pit_count(void)
{
	UINT32 n;

	__outbyte(0x43, 0);
	n = __inbyte(0x40);
	return n | __inbyte(0x40) << 8;
}

/*
 * Newer computers may have the 8254 timer switched off when they start with UEFI. Then the
 * real-time clock interrupts DOS 64 times a second, and UBIOS turns that into timer ticks.
 * DOS itself switches this off when it starts, and programs may do so too; so it is checked
 * from time to time.
 */
static void rtc_on(void)
{
	UINT8 a = cmos(0x0A), b = cmos(0x0B);

	last_rtc = now();
	if ((a & 0x0F) == 0x0A && (b & 0x40))
		return;
	__outbyte(0x70, 0x0A);
	__outbyte(0x71, (UINT8)((a & 0x70) | 0x0A));
	__outbyte(0x70, 0x0B);
	__outbyte(0x71, (UINT8)(b | 0x40));
	cmos(0x0C);				/* ready for the first interrupt */
}

/* In the firmware's world. Returns 1 if the 8254 works. */
static int timer_init(void)
{
	UINT64 apic = __readmsr(0x1B);
	UINT32 n;

	/* the 8259s reach the CPU through pin LINT0 of its APIC */
	if (apic & 0x400)
		__writemsr(0x835, 0x700);
	else if (apic & 0x800)
		*(volatile UINT32 *)((apic & 0xFFFFFF000) + 0x350) = 0x700;

	pit_for_dos();
	n = pit_count();
	BS->Stall(2000);
	if (pit_count() != n)
		return 1;
	rtc_on();
	return 0;
}

static void pic_for_dos(int pit)		/* IRQ 0-7 to INT 08h, IRQ 8-15 to INT 70h */
{
	static const UINT8 icw[2][3] = { { 0x08, 4, 1 }, { 0x70, 2, 1 } };
	UINT32 i, j;

	for (i = 0; i < 2; i++) {
		__outbyte((UINT16)(i ? 0xA0 : 0x20), 0x11);
		for (j = 0; j < 3; j++)
			__outbyte((UINT16)(i ? 0xA1 : 0x21), icw[i][j]);
	}
	__outbyte(0x21, 0xFA);			/* the timer, and the way to IRQ 8-15 */
	__outbyte(0xA1, pit ? 0xFF : 0xFE);
}

static EFI_STATUS fail(const CHAR16 *why)
{
	UINTN i;

	say(L"\r\nMS-DOS cannot start: ");
	say(why);
	say(L".\r\nPress a key.\r\n");
	BS->WaitForEvent(1, &ST->ConIn->WaitForKey, &i);
	return EFI_ERR(14);
}

EFI_STATUS efi_main(EFI_HANDLE self, EFI_SYSTEM_TABLE *st)
{
	static const EFI_GUID gli = GUID_LOADED_IMAGE, gkeys = GUID_TEXT_IN_EX;
	static const EFI_GUID gtimer = GUID_TIMER, gpic = GUID_LEGACY_8259;
	EFI_LOADED_IMAGE *li;
	const CHAR16 *err;
	UINT32 low_top, i, black = 0;
	int pit;
	UINT64 addr, due;
	UINT8 boot[512];
	UINT16 seg;
	GDTR gdtr;

	ST = st;
	BS = st->BootServices;
	BS->SetWatchdogTimer(0, 0, 0, 0);
	if (EFI_ERROR(BS->HandleProtocol(self, &gli, (void **)&li)))
		return fail(L"no information about this program");
	if ((err = disk_init(li->DeviceHandle)) != 0)
		return fail(err);
	memcpy(boot, sectors, 512);
	if (boot[510] != 0x55 || boot[511] != 0xAA)
		return fail(L"the disk is not bootable");
	BS->CreateEvent(EVT_TIMER, TPL_APPLICATION, 0, 0, &wait_event);
	BS->SetTimer(wait_event, TimerPeriodic, 100000);	/* 10 ms */
	if (EFI_ERROR(BS->HandleProtocol(ST->ConsoleInHandle, &gkeys, (void **)&keys)))
		keys = 0;
	if (EFI_ERROR(BS->LocateProtocol(&gtimer, 0, (void **)&timer)) ||
	    EFI_ERROR(timer->GetTimerPeriod(timer, &timer_period)))
		timer = 0;
	if (!timer || EFI_ERROR(BS->LocateProtocol(&gpic, 0, (void **)&pic)))
		pic = 0;
	mouse_init();
	drives_init();
	if (!screen_init())
		return fail(L"no graphics mode of 640 x 400 or more");
	time_init();
	clock_init();
	if ((err = memory_init(&low_top)) != 0 || (err = paging_init()) != 0)
		return fail(err);

	/* UBIOS */
	ub = (UBIOS *)(UINT64)low_top;
	seg = (UINT16)(low_top >> 4);
	memset(ub, 0, PAGE);
	memcpy(ub, ubios_bin, ubios_len);
	for (i = 0; i < 2; i++) {		/* base of its 16-bit code and data */
		UINT8 *d = (UINT8 *)ub + ub->gdt + 0x18 + 8 * i;
		d[2] = (UINT8)low_top;
		d[3] = (UINT8)(low_top >> 8);
		d[4] = (UINT8)(low_top >> 16);
	}
	gdtr.limit = ub->gdtr_limit;
	gdtr.base = ub->gdtr_base = low_top + ub->gdt;
	addr = (UINT64)dos_back;
	memcpy((UINT8 *)ub + ub->target64, &addr, 8);
	ub->jump64 = low_top + ub->target64 - 6;
	ub->jumprm_seg = seg;
	fw_cr3 = __readcr3();
	ub->fw_cr0 = (UINT32)__readcr0();
	ub->fw_cr4 = (UINT32)__readcr4() & ~0x820000;	/* not PCID and CET: real mode can't set them */
	ub->fw_efer = (UINT32)__readmsr(0xC0000080) & ~0x400;
	ub->fw_cr3 = (UINT32)own_cr3;
	ub->dos_cr0 = 0x10;

	/* DOS's world, as fw_leave() expects it. From here on it is the normal one. */
	page0_init(seg);
	if (pic) {
		timer->SetTimerPeriod(timer, 0);
		pic->SetMode(pic, Efi8259LegacyMode, 0, 0);
	}
	pit = timer_init();
	_disable();
	fw_ticking = 0;
	pic_for_dos(pit);
	pic_mask = __inbyte(0x21) | (__inbyte(0xA1) << 8);
	fw_leave();
	started = now();

	/* Is there memory at B800 that is not also part of the picture? Then programs
	   can write to the screen directly. */
	vram = (UINT16 *)0xB8000;
	for (i = 0; i < 8 * 2048; i++)
		((volatile UINT16 *)vram)[i] = (UINT16)(i * 0x9E37);
	fw_enter(0);
	gfx->Blt(gfx, &black, EfiBltVideoFill, 0, 0, 0, 0, gfx->Mode->Info->Width, gfx->Mode->Info->Height, 0);
	fw_leave();
	for (i = 0; i < 8 * 2048; i++)
		if (((volatile UINT16 *)vram)[i] != (UINT16)(i * 0x9E37))
			break;
	if (i < 8 * 2048)
		vram = own_vram;
	set_mode(3);

	/* the boot sector, started as a BIOS does */
	memcpy(low + 0x7C00, boot, 512);
	ub->edx = units[0].drive;
	ub->ss = 0;
	ub->sp = 0x7C00 - 6;
	*(volatile UINT16 *)(low + 0x7BFA) = 0x7C00;
	*(volatile UINT16 *)(low + 0x7BFC) = 0;
	ub->flags = 0x0202;

	for (;;) {
		__writecr4(__readcr4() & ~0x80ULL);	/* forget the firmware's global pages */
		run_dos(&gdtr, ub->entry);
		switch (ub->svc) {
		case 0x10:
			video();
			break;
		case 0x13:
			int13();
			break;
		case 0x14:				/* no serial ports: time-out */
			SETHL(ub->eax, 0x80, 0);
			break;
		case 0x15:
			int15();
			break;
		case 0x17:				/* no printers: time-out */
			SETHL(ub->eax, 0x01, AL(ub->eax));
			break;
		case 0x18:
		case 0x19:
			save();
			draw();
			fw_enter(0);
			ST->RuntimeServices->ResetSystem(EfiResetCold, 0, 0, 0);
			fw_leave();
			break;
		case 0x1A:
			clock();
			break;
		case SVC_WAIT:
			save();
			draw();
			poll_keys(1);
			break;
		case SVC_POLL:
			if (now() - last_poll > 5 * MS)
				poll_keys(0);
			break;
		case SVC_TICK:
			poll_keys(0);
			draw();
			if (now() - last_write > 300 * MS)
				save();
			break;
		}
		if (now() - last_draw > 20 * MS)
			draw();
		if (!pit && now() - last_rtc > 500 * MS)
			rtc_on();

		/* Timer ticks that DOS missed. If it is far behind, a little time is lost, so that
		   DOS can never be busy with nothing but catching up. */
		i = pit ? ub->ticks : ub->sent;		/* without the 8254 all of them come from here */
		due = (now() - started) / TICK;
		due = due > i ? due - i : 0;
		if (pit && ub->deaf)			/* a program does its own timekeeping */
			started += due * TICK, due = 0;
		if (due > 36)
			started += (due - 36) * TICK, due = 36;
		ub->owed = (UINT16)due;
		mouse_send();
	}
}
