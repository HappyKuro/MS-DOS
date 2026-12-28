/*  SETUP.C - MS-DOS 4.0 Setup
 *
 *  Installs MS-DOS from the Setup disk on the first hard disk:
 *
 *	1. an empty disk gets an MS-DOS partition (FDISK), then a restart
 *	2. a partition that MS-DOS can't read is formatted (FORMAT)
 *	3. date, time, country, keyboard, drivers and directory are asked for
 *	4. the files are copied; CONFIG.SYS and AUTOEXEC.BAT are written
 *
 *  Setup looks at the disk every time it starts, so it goes on where it
 *  stopped. It never changes a disk that belongs to another system, and it
 *  never formats a drive C that MS-DOS can read.
 *
 *  The screen is written with INT 10h and keys come from INT 16h, because a
 *  PC that starts with UEFI has no screen memory (see UEFI\UEFI.TXT).
 */

#include <bios.h>
#include <direct.h>
#include <dos.h>
#include <fcntl.h>
#include <io.h>
#include <process.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef unsigned char uchar;
typedef unsigned long ulong;

/* SETUPA.ASM */
extern int child_asked;
extern void vcells(int, int, unsigned *, int, uchar *);
extern void vcursor(int, int);
extern void hook(void);
extern void unhook(void);
extern void fail24(void);
extern void restart(void);
extern int on_uefi(void);
extern int has_mouse(void);
extern int has_cdrom(void);
extern unsigned ext_memory(void);

void child_out(char far *, unsigned);

/* ------------------------------------------------------------ the screen */

#define ROWS	25
#define COLS	80

#define TEXT	0		/* numbers of colors */
#define BRIGHT	1
#define BAR	2
#define PICK	3
#define YELLOW	4
#define ALERT	5
#define NOTE	6
#define FIELD	7

static uchar color[] = { 0x17, 0x1F, 0x70, 0x71, 0x1E, 0x4F, 0x70, 0x30 };
static uchar gray[]  = { 0x07, 0x0F, 0x70, 0x70, 0x0F, 0x70, 0x70, 0x70 };
static uchar *colors = color;

static unsigned scr[ROWS][COLS];	/* what should be on the screen */
static unsigned shown[ROWS][COLS];	/* what is on the screen */
static unsigned below[ROWS][COLS];	/* what is under a window */

#define ENTER	13
#define ESC	27
#define BACKSP	8
#define F1	0x13B
#define F3	0x13D
#define F5	0x13F
#define HOME	0x147
#define UP	0x148
#define PGUP	0x149
#define END	0x14F
#define DOWN	0x150
#define PGDN	0x151

static void flush(void)
{
	int r, c, n;

	for (r = 0; r < ROWS; r++)
		for (c = 0; c < COLS; c += n) {
			n = 1;
			if (scr[r][c] == shown[r][c])
				continue;
			while (c + n < COLS && scr[r][c + n] != shown[r][c + n])
				n++;
			vcells(r, c, &scr[r][c], n, colors);
			memcpy(&shown[r][c], &scr[r][c], n * 2);
		}
}

static void fill(int r, int c, int style, int ch, int n)
{
	while (n-- > 0 && c < COLS)
		scr[r][c++] = style << 8 | ch;
}

static void put(int r, int c, int style, char *s)
{
	while (*s && c < COLS)
		scr[r][c++] = style << 8 | (uchar)*s++;
}

/* writes text and breaks the lines; returns the next free row */
static int para(int r, int c, int width, int style, char *s)
{
	int at = 0, n;

	while (*s) {
		if (*s == '\n') {
			r++;
			at = 0;
			s++;
			continue;
		}
		if (*s == ' ') {
			if (at)
				at++;
			s++;
			continue;
		}
		for (n = 0; s[n] && s[n] != ' ' && s[n] != '\n'; n++)
			;
		if (at + n > width) {
			r++;
			at = 0;
		}
		for (; n; n--)
			scr[r][c + at++] = style << 8 | (uchar)*s++;
	}
	return r + 1;
}

static int point(int r, char *s)
{
	put(r, 8, BRIGHT, "\007");
	return para(r, 11, 60, TEXT, s) + 1;
}

static void box(int r, int c, int rows, int width, int style, int twice)
{
	static uchar line[2][6] = {
		{ 0xDA, 0xC4, 0xBF, 0xB3, 0xC0, 0xD9 },
		{ 0xC9, 0xCD, 0xBB, 0xBA, 0xC8, 0xBC }
	};
	uchar *l = line[twice];
	int i;

	for (i = 0; i < rows; i++) {
		fill(r + i, c, style, ' ', width);
		fill(r + i, c, style, l[3], 1);
		fill(r + i, c + width - 1, style, l[3], 1);
	}
	fill(r, c, style, l[1], width);
	fill(r, c, style, l[0], 1);
	fill(r, c + width - 1, style, l[2], 1);
	fill(r + rows - 1, c, style, l[1], width);
	fill(r + rows - 1, c, style, l[4], 1);
	fill(r + rows - 1, c + width - 1, style, l[5], 1);
}

static void bar(char *s)
{
	fill(ROWS - 1, 0, BAR, ' ', COLS);
	put(ROWS - 1, 2, BAR, s);
}

static char continuebar[] = "ENTER=Continue   F1=Help   F3=Exit   F5=Remove Color";
static char choosebar[] = "ENTER=Select   F1=Help   F3=Exit   F5=Remove Color";
static char waitbar[] = "Please wait ...";

static void page(char *keys)
{
	int r;

	vcursor(-1, 0);
	for (r = 0; r < ROWS; r++)
		fill(r, 0, TEXT, ' ', COLS);
	put(1, 1, BRIGHT, "MS-DOS 4.0 Setup");
	fill(2, 0, BRIGHT, 0xCD, 18);
	bar(keys);
}

static unsigned rawkey(void)
{
	unsigned k;

	flush();
	k = _bios_keybrd(_KEYBRD_READ);
	if ((k & 0xFF) == 0 || (k & 0xFF) == 0xE0)
		return 0x100 | k >> 8;
	return k & 0xFF;
}

/* a window in the middle of the screen; returns its first row for text */
static int window(int style, int rows, char *keys)
{
	int top = (ROWS - 1 - rows) / 2;

	memcpy(below, scr, sizeof scr);
	box(top, 7, rows, 66, style, 1);
	bar(keys);
	return top + 2;
}

static void unwindow(void)
{
	memcpy(scr, below, sizeof scr);
}

static void leave(int code)
{
	int r;

	colors = gray;
	memset(shown, 0xFF, sizeof shown);
	for (r = 0; r < ROWS; r++)
		fill(r, 0, TEXT, ' ', COLS);
	if (code)
		put(0, 0, TEXT, "MS-DOS isn't installed. To start Setup again, type SETUP and press ENTER.");
	flush();
	vcursor(code ? 2 : 0, 0);
	exit(code);
}

static void quit(void)
{
	int r = window(ALERT, 9, "ENTER=Go back   F3=Leave Setup"), k;

	r = para(r, 10, 60, ALERT, "Setup isn't finished, and MS-DOS isn't installed yet.");
	r = para(r + 1, 10, 60, ALERT, "To go back to Setup, press ENTER.");
	para(r, 10, 60, ALERT, "To leave Setup, press F3.");
	do {
		k = rawkey();
		if (k == F3)
			leave(1);
	} while (k != ENTER && k != ESC);
	unwindow();
}

/* ---------------------------------------------------------------- help */

#define H_SETUP		0
#define H_PART		1
#define H_FORMAT	2
#define H_KEEP		3
#define H_SETTINGS	4
#define H_DRIVERS	5
#define H_DIR		6

static char *help[] = {
	"ABOUT SETUP\n\n"
	"Setup puts MS-DOS 4.0 on the first hard disk of this computer. It asks a few questions and then copies the files.\n\n"
	"An empty disk is prepared first: Setup makes a partition for MS-DOS, restarts the computer and formats the partition as drive C. "
	"If drive C already holds files, they stay.\n\n"
	"Setup doesn't change disks that belong to another system.\n\n"
	"The arrow keys move the highlight and ENTER selects. You can leave Setup with F3 whenever it waits for a key.",

	"PARTITIONS\n\n"
	"A partition is the part of a hard disk that one system uses. MS-DOS can store files on a disk only after the disk has an MS-DOS partition.\n\n"
	"Setup makes one partition that is as large as possible, up to 2000 MB.\n\n"
	"If you want more than one partition, or a smaller one, leave Setup with F3 and use FDISK. "
	"Then restart the computer from the Setup disk.",

	"FORMATTING\n\n"
	"Formatting writes the tables that MS-DOS needs to find files, and checks the partition for bad spots. On a large disk it takes several minutes.\n\n"
	"Whatever was stored in the partition is gone afterwards. Setup offers to format only when MS-DOS can't read the partition.",

	"KEEPING YOUR FILES\n\n"
	"Setup adds MS-DOS to drive C and leaves your own files alone. Files of an older MS-DOS in the same directory are replaced.\n\n"
	"CONFIG.SYS and AUTOEXEC.BAT are written again. Your old ones get the ending .OLD, so you can copy lines from them later.",

	"SETTINGS\n\n"
	"Date and time: MS-DOS stamps them on every file you save.\n\n"
	"Country: how MS-DOS writes dates, times and numbers.\n\n"
	"Keyboard: the layout of your keys. It works after the computer has restarted.\n\n"
	"Drivers: programs that let MS-DOS use more memory, a mouse and other parts of the computer. Setup has already selected those it found a use for.",

	"DRIVERS\n\n"
	"HIMEM.SYS gives programs the memory above 1 MB.\n\n"
	"MOUSE.COM is for programs that work with a mouse.\n\n"
	"CDROM.SYS and MSCDEX.EXE make a CD-ROM drive drive D.\n\n"
	"NTFS.EXE lets you read disks that Windows formatted with NTFS.\n\n"
	"ANSI.SYS lets programs color the screen and move the cursor.",

	"DIRECTORY\n\n"
	"This is where Setup puts the MS-DOS commands. C:\\DOS is the usual place.\n\n"
	"The directory must be on drive C. Setup makes it if it doesn't exist."
};

static void showhelp(int topic)
{
	int r = window(NOTE, 21, "ENTER=Go back"), k;

	para(r - 1, 10, 60, NOTE, help[topic]);
	do
		k = rawkey();
	while (k != ENTER && k != ESC && k != F1);
	unwindow();
}

/* waits for a key; F1, F3 and F5 work everywhere */
static int key(int topic)
{
	int k;

	for (;;) {
		k = rawkey();
		if (k == F1)
			showhelp(topic);
		else if (k == F3)
			quit();
		else if (k == F5) {
			colors = colors == color ? gray : color;
			memset(shown, 0xFF, sizeof shown);
		} else
			return k;
	}
}

static void enter(int topic)
{
	while (key(topic) != ENTER)
		;
}

/* a list; items that are empty can't be selected; -1 for ESC */
static int choose(int r, int c, int width, char **item, int n, int show, int sel, int topic)
{
	int top = 0, i, k, style, old;

	vcursor(-1, 0);
	box(r, c, show + 2, width, TEXT, 0);
	for (;;) {
		if (sel < top)
			top = sel;
		if (sel >= top + show)
			top = sel - show + 1;
		for (i = 0; i < show; i++) {
			style = i + top == sel ? PICK : BRIGHT;
			fill(r + 1 + i, c + 1, style, ' ', width - 2);
			if (i + top < n)
				put(r + 1 + i, c + 3, style, item[i + top]);
		}
		fill(r + 1, c + width - 1, TEXT, top ? 0x18 : 0xB3, 1);
		fill(r + show, c + width - 1, TEXT, top + show < n ? 0x19 : 0xB3, 1);
		k = key(topic);
		old = sel;
		if (k == ENTER)
			return sel;
		if (k == ESC)
			return -1;
		if (k == UP && sel > 0)
			sel--;
		else if (k == DOWN && sel < n - 1)
			sel++;
		else if (k == PGUP)
			sel = sel > show ? sel - show : 0;
		else if (k == PGDN)
			sel = sel + show < n ? sel + show : n - 1;
		else if (k == HOME)
			sel = 0;
		else if (k == END)
			sel = n - 1;
		else if (k > ' ' && k < 0x100)		/* next one with this letter */
			for (i = 1; i <= n; i++)
				if (((item[(sel + i) % n][0] ^ k) & 0x5F) == 0) {
					sel = (sel + i) % n;
					break;
				}
		while (!*item[sel])
			sel += sel < old ? -1 : 1;
	}
}

/* a field to type in; 0 for ESC */
static int edit(int r, int c, int width, char *s, int topic)
{
	int n = strlen(s), first = 1, k;

	for (;;) {
		fill(r, c, FIELD, ' ', width);
		put(r, c, FIELD, s);
		flush();
		vcursor(r, c + n);
		k = key(topic);
		if (k == ENTER || k == ESC) {
			vcursor(-1, 0);
			return k == ENTER;
		}
		if (k == BACKSP) {
			if (n)
				s[--n] = 0;
		} else if (k >= ' ' && k < 0x100 && n < width - 1) {
			if (first)
				n = 0;
			s[n++] = (char)k;
			s[n] = 0;
		}
		first = 0;
	}
}

static void message(char *s)
{
	int r = window(ALERT, 8, "ENTER=Go back");

	para(r, 10, 60, ALERT, s);
	while (rawkey() != ENTER)
		;
	unwindow();
}

static void fatal(char *s)
{
	int r;

	page("ENTER=Leave Setup");
	r = para(5, 5, 70, BRIGHT, "Setup can't go on.");
	para(r + 1, 5, 70, TEXT, s);
	while (rawkey() != ENTER)
		;
	leave(1);
}

/* ---------------------------------------------------- the progress bar */

static int percent;

static void gauge(int pct)
{
	static char s[] = "100%";
	int i, n = pct * 58 / 100;

	if (pct == percent)
		return;
	percent = pct;
	for (i = 0; i < 58; i++)
		fill(20, 11 + i, YELLOW, i < n ? 0xDB : 0xB0, 1);
	s[0] = pct < 100 ? ' ' : '1';
	s[1] = pct < 10 ? ' ' : pct / 10 % 10 + '0';
	s[2] = pct % 10 + '0';
	put(18, 38, BRIGHT, s);
	flush();
}

static void newgauge(char *title)
{
	box(15, 8, 8, 64, TEXT, 0);
	put(16, 11, BRIGHT, title);
	box(19, 10, 3, 60, TEXT, 0);
	percent = -1;
	gauge(0);
}

/* what a hidden program writes: "nn percent of disk formatted" */
void child_out(char far *s, unsigned n)
{
	static int number, digits, gap;

	for (; n; n--, s++) {
		if (*s >= '0' && *s <= '9') {
			if (gap || digits > 3)
				number = digits = 0;
			number = number * 10 + *s - '0';
			digits++;
			gap = 0;
		} else if (*s == ' ')
			gap = 1;
		else {
			if (*s == 'p' && digits && number <= 100)
				gauge(number);
			number = digits = gap = 0;
		}
	}
}

/* ---------------------------------------------- programs on the Setup disk */

static char src[80];			/* where SETUP.EXE is, with a \ */

static int run(char *name, char *args)
{
	char path[96];
	int code;

	strcat(strcpy(path, src), name);
	hook();
	code = spawnl(P_WAIT, path, path, args, NULL);
	unhook();
	return code;
}

/* --------------------------------------------------------- the hard disk */

#define NONE	0		/* no hard disk */
#define BROKEN	1		/* can't be read */
#define EMPTY	2		/* no partitions */
#define OTHER	3		/* belongs to another system */
#define AGAIN	4		/* MS-DOS sees the partition after a restart */
#define RAW	5		/* not formatted */
#define READY	6

struct part {
	uchar	active, head, sect, cyl, type, ehead, esect, ecyl;
	ulong	start, size;
};

static uchar sec[2 * 8 * 512];		/* room to stay off a 64 KB border */
static uchar *buf;
static unsigned cyls, heads, spt;
static unsigned megs;			/* size of the disk */
static struct part dos;			/* the MS-DOS partition */
static int alone;			/* it is the only one */

static int readsec(unsigned c, unsigned h, unsigned s, int n)
{
	union REGS r;
	struct SREGS sr;
	int i;

	segread(&sr);
	sr.es = sr.ds;
	for (i = 0; i < 3; i++) {
		r.x.ax = 0x0200 | n;
		r.x.bx = (unsigned)buf;
		r.h.ch = (uchar)c;
		r.h.cl = (uchar)(s | c >> 2 & 0xC0);
		r.h.dh = (uchar)h;
		r.h.dl = 0x80;
		int86x(0x13, &r, &r, &sr);
		if (!r.x.cflag)
			return 1;
		r.x.ax = 0;
		r.h.dl = 0x80;
		int86x(0x13, &r, &r, &sr);
	}
	return 0;
}

/* the first 256 sectors hold nothing but one byte repeated */
static int blank(void)
{
	unsigned s, i, h = 0, first = 1;
	uchar b;

	for (s = 0; s < 256; s += 8) {
		if (first > spt) {
			first = 1;
			h++;
		}
		i = spt - first + 1 < 8 ? spt - first + 1 : 8;
		if (!readsec(h / heads, h % heads, first, i))
			return 0;
		if (s == 0)
			b = buf[0];
		first += i;
		for (i *= 512; i; i--)
			if (buf[i - 1] != b)
				return 0;
	}
	return 1;
}

static int look(void)
{
	union REGS r;
	struct part *p;
	static struct {
		uchar	special, kind;
		unsigned attr, cyls;
		uchar	media;
		unsigned bps;
		uchar	spc;
		unsigned res;
		uchar	fats;
		unsigned root, total;
		uchar	desc;
		unsigned spf, spt, heads;
		ulong	hidden, big;
		uchar	more[128];
	} dp;
	int i, used = 0, mine = 0;

	r.x.ax = 0x0800;
	r.h.dl = 0x80;
	int86(0x13, &r, &r);
	if (r.x.cflag || !r.h.dl)
		return NONE;
	cyls = (r.h.cl << 2 & 0x300 | r.h.ch) + 1;
	heads = r.h.dh + 1;
	spt = r.h.cl & 0x3F;
	if (!spt)
		return NONE;
	megs = (unsigned)((ulong)cyls * heads * spt / 2048);

	if (!readsec(0, 0, 2, 1))
		return BROKEN;
	if (!memcmp(buf, "EFI PART", 8))
		return OTHER;
	if (!readsec(0, 0, 1, 1))
		return BROKEN;
	if (*(unsigned *)(buf + 510) != 0xAA55)
		return blank() ? EMPTY : OTHER;
	if ((buf[0] == 0xEB || buf[0] == 0xE9) && *(unsigned *)(buf + 11) == 512)
		return OTHER;			/* a volume without partitions */
	p = (struct part *)(buf + 446);
	for (i = 0; i < 4; i++, p++) {
		if (!p->type)
			continue;
		used++;
		if (!mine && (p->type == 1 || p->type == 4 || p->type == 6)) {
			mine = 1;
			dos = *p;
		}
	}
	if (!used)
		return EMPTY;
	if (!mine)
		return OTHER;
	alone = used == 1;

	memset(&dp, 0, sizeof dp);		/* is it MS-DOS's drive C? */
	r.x.ax = 0x440D;
	r.x.bx = 3;
	r.x.cx = 0x0860;
	r.x.dx = (unsigned)&dp;
	intdos(&r, &r);
	if (r.x.cflag || dp.hidden != dos.start)
		return AGAIN;

	if (!readsec(dos.cyl | (dos.sect & 0xC0) << 2, dos.head, dos.sect & 0x3F, 1))
		return BROKEN;
	if (*(unsigned *)(buf + 510) != 0xAA55 || *(unsigned *)(buf + 11) != 512 ||
	    !buf[13] || buf[13] & buf[13] - 1 || buf[16] < 1 || buf[16] > 2 || !*(unsigned *)(buf + 22))
		return RAW;
	return READY;
}

/* ------------------------------------------------------------- the pages */

static void welcome(void)
{
	int r;

	page(continuebar);
	r = para(4, 5, 70, BRIGHT, "Welcome to Setup.");
	r = para(r + 1, 5, 70, TEXT, "This program puts MS-DOS 4.0 on your hard disk, so that the computer starts with it.");
	r = point(r + 1, "To install MS-DOS now, press ENTER.");
	r = point(r, "To read how Setup works, press F1.");
	r = point(r, "To leave without changing anything, press F3.");
	para(r, 5, 70, TEXT, "Does the hard disk hold files that you can't replace? Then copy them to other disks before you go on.");
	enter(H_SETUP);
}

static void newpart(void)
{
	static char *item[] = { "Prepare the hard disk", "Leave Setup" };
	char s[200];
	int r, n = megs > 2000 ? 2000 : megs;

	page(choosebar);
	r = para(4, 5, 70, BRIGHT, "The hard disk is empty.");
	sprintf(s, "MS-DOS needs a partition on it. Setup can make one of %u MB now. After that, the computer restarts and Setup goes on with formatting.", n);
	r = para(r + 1, 5, 70, TEXT, s);
	while (choose(r + 1, 8, 40, item, 2, 2, 0, H_PART) != 0)
		quit();
	page(waitbar);
	para(4, 5, 70, BRIGHT, "Setup is making a partition for MS-DOS ...");
	flush();
	r = run("FDISK.EXE", "1 /PRI:2000 /Q");	/* or all of a smaller disk */
	if (r || look() < AGAIN)
		fatal("FDISK couldn't make a partition on the hard disk.\n\nLeave Setup, type FDISK and press ENTER to see what is wrong with the disk.");
}

static void again(void)
{
	int r;

	page("ENTER=Restart   F1=Help   F3=Exit   F5=Remove Color");
	r = para(4, 5, 70, BRIGHT, "The hard disk now has a partition for MS-DOS.");
	r = para(r + 1, 5, 70, TEXT, "The computer must restart before MS-DOS can use it. Leave the Setup disk in the drive. Setup starts again by itself and goes on with formatting.");
	r = point(r + 1, "To restart the computer, press ENTER.");
	enter(H_PART);
	restart();
}

static void format(void)
{
	static char *item[] = { "Format drive C", "Leave Setup" };
	char s[200];
	int r;

	page(choosebar);
	r = para(4, 5, 70, BRIGHT, "Drive C isn't formatted yet.");
	sprintf(s, "The hard disk has an MS-DOS partition of %lu MB that MS-DOS can't read. Setup can format it now. Anything that is still stored in this partition will be lost.",
		dos.size / 2048);
	r = para(r + 1, 5, 70, TEXT, s);
	while (choose(r + 1, 8, 40, item, 2, 2, 0, H_FORMAT) != 0)
		quit();

	page(waitbar);
	para(4, 5, 70, BRIGHT, "Setup is formatting drive C.");
	newgauge("Formatting");
	r = run("FORMAT.COM", "C: /S /AUTOTEST");
	if (r || look() != READY)
		fatal("FORMAT couldn't format drive C.\n\nLeave Setup, type FORMAT C: /S and press ENTER to see what is wrong with the disk.");
}

/* 1 if drive C holds files */
static int inuse(void)
{
	struct find_t f;

	return !_dos_findfirst("C:\\*.*", _A_HIDDEN | _A_SYSTEM | _A_SUBDIR, &f);
}

static void sys(void)
{
	page(waitbar);
	para(4, 5, 70, BRIGHT, "Setup is making drive C start with MS-DOS 4.0 ...");
	flush();
	if (run("SYS.COM", "C:") || child_asked)
		fatal("SYS couldn't put the system files on drive C. The drive may be full, or its main directory has no room at the start.\n\n"
		      "Leave Setup, type SYS C: and press ENTER to see the reason.");
}

static void keep(void)
{
	static char *item[] = { "Install MS-DOS and keep the files", "Leave Setup" };
	int r;

	page(choosebar);
	r = para(4, 5, 70, BRIGHT, "Drive C is already in use.");
	r = para(r + 1, 5, 70, TEXT, "Setup keeps the files that are on it, adds MS-DOS 4.0, and makes the drive start with MS-DOS 4.0.");
	r = para(r + 1, 5, 70, TEXT, "CONFIG.SYS and AUTOEXEC.BAT are written again. The old ones stay on the disk under another name.");
	while (choose(r + 1, 8, 46, item, 2, 2, 0, H_KEEP) != 0)
		quit();
}

/* -------------------------------------------------------------- settings */

struct keyboard {
	char	*name, *code;
	int	page;
};

static struct keyboard kb[] = {
	{ "Belgium", "BE", 437 },
	{ "Canada (French)", "CF", 863 },
	{ "Denmark", "DK", 865 },
	{ "Finland", "SU", 437 },
	{ "France", "FR", 437 },
	{ "Germany", "GR", 437 },
	{ "Italy", "IT", 437 },
	{ "Latin America", "LA", 437 },
	{ "Netherlands", "NL", 437 },
	{ "Norway", "NO", 865 },
	{ "Portugal", "PO", 860 },
	{ "Spain", "SP", 437 },
	{ "Sweden", "SV", 437 },
	{ "Switzerland (French)", "SF", 437 },
	{ "Switzerland (German)", "SG", 437 },
	{ "United Kingdom", "UK", 437 },
	{ "United States", "US", 437 }
};

#define NKB	(sizeof kb / sizeof kb[0])
#define KB_US	(NKB - 1)

struct country {
	char	*name;
	int	id, page;
	char	*kb;
};

static struct country ct[] = {
	{ "Arabic countries", 785, 850, "US" },
	{ "Belgium", 32, 437, "BE" },
	{ "Canada (French)", 2, 863, "CF" },
	{ "Denmark", 45, 865, "DK" },
	{ "Finland", 358, 437, "SU" },
	{ "France", 33, 437, "FR" },
	{ "Germany", 49, 437, "GR" },
	{ "International English", 61, 437, "US" },
	{ "Israel", 972, 850, "US" },
	{ "Italy", 39, 437, "IT" },
	{ "Latin America", 3, 437, "LA" },
	{ "Netherlands", 31, 437, "NL" },
	{ "Norway", 47, 865, "NO" },
	{ "Portugal", 351, 860, "PO" },
	{ "Spain", 34, 437, "SP" },
	{ "Sweden", 46, 437, "SV" },
	{ "Switzerland", 41, 437, "SG" },
	{ "United Kingdom", 44, 437, "UK" },
	{ "United States", 1, 437, "US" }
};

#define NCT	(sizeof ct / sizeof ct[0])

static int mykb = KB_US, myct = NCT - 1;

struct driver {
	char	*file, *shortname, *name;
	int	use;
};

#define D_HIMEM	0
#define D_MOUSE	1
#define D_CDROM	2
#define D_NTFS	3
#define D_ANSI	4
#define NDRV	5

static struct driver drv[NDRV] = {
	{ "HIMEM.SYS", "memory", "Memory above 1 MB (HIMEM.SYS)", 0 },
	{ "MOUSE.COM", "mouse", "Mouse (MOUSE.COM)", 0 },
	{ "CDROM.SYS", "CD-ROM", "CD-ROM drive (CDROM.SYS, MSCDEX.EXE)", 0 },
	{ "NTFS.EXE", "NTFS", "Reading NTFS disks (NTFS.EXE)", 0 },
	{ "ANSI.SYS", "ANSI", "Colors and cursor for programs (ANSI.SYS)", 0 }
};

static int onsetup(char *name)
{
	char path[96];

	strcat(strcpy(path, src), name);
	return !access(path, 0);
}

static void finddrivers(void)
{
	drv[D_HIMEM].use = onsetup("HIMEM.SYS") && ext_memory() >= 64;
	drv[D_MOUSE].use = onsetup("MOUSE.COM") && has_mouse();
	drv[D_CDROM].use = onsetup("CDROM.SYS") && has_cdrom();
	drv[D_NTFS].use = onsetup("NTFS.EXE") && !run("NTFS.EXE", "/T");
}

static void pickdrivers(void)
{
	static char line[NDRV + 2][56];
	char *item[NDRV + 2];
	int has[NDRV], n, i, sel = 0;

	for (;;) {
		for (i = n = 0; i < NDRV; i++)
			if (onsetup(drv[i].file)) {
				sprintf(line[n], "[%c]  %s", drv[i].use ? 'x' : ' ', drv[i].name);
				item[n] = line[n];
				has[n++] = i;
			}
		item[n] = "";
		item[n + 1] = "Done";
		page(choosebar);
		put(4, 5, BRIGHT, "Which drivers should MS-DOS load when the computer starts?");
		para(6, 5, 70, TEXT, "ENTER turns the highlighted driver on or off. Select Done to go back.");
		sel = choose(9, 8, 56, item, n + 2, n + 2, sel, H_DRIVERS);
		if (sel < 0 || sel > n)
			return;
		drv[has[sel]].use ^= 1;
	}
}

static int number(char **s)
{
	int n = 0;

	if (**s < '0' || **s > '9')
		return -1;
	while (**s >= '0' && **s <= '9' && n < 3000)
		n = n * 10 + *(*s)++ - '0';
	return n;
}

static void setdate(char *s)
{
	struct dosdate_t d;
	int m, day, y;

	page(continuebar);
	put(4, 5, BRIGHT, "Type today's date: month-day-year");
	for (;;) {
		char *p = s;

		if (!edit(6, 8, 12, s, H_SETTINGS))
			return;
		m = number(&p);
		if (*p)
			p++;
		day = number(&p);
		if (*p)
			p++;
		y = number(&p);
		if (y >= 0 && y < 100)
			y += y < 80 ? 2000 : 1900;
		d.month = (uchar)m;
		d.day = (uchar)day;
		d.year = y;
		if (m > 0 && m < 13 && day > 0 && day < 32 && y > 1979 && y < 2100 && !*p && !_dos_setdate(&d))
			return;
		message("Setup doesn't understand this date. Type it like this: 6-17-1988");
	}
}

static void settime(char *s)
{
	struct dostime_t t;
	int h, m;

	page(continuebar);
	put(4, 5, BRIGHT, "Type the time: hours:minutes, from 0:00 to 23:59");
	for (;;) {
		char *p = s;

		if (!edit(6, 8, 8, s, H_SETTINGS))
			return;
		h = number(&p);
		if (*p)
			p++;
		m = number(&p);
		t.hour = (uchar)h;
		t.minute = (uchar)m;
		t.second = t.hsecond = 0;
		if (h >= 0 && h < 24 && m >= 0 && m < 60 && !*p && !_dos_settime(&t))
			return;
		message("Setup doesn't understand this time. Type it like this: 16:05");
	}
}

static void settings(void)
{
	static char line[5][64], date[12], time[8];
	static char *item[] = { line[0], line[1], line[2], line[3], line[4], "", "Everything is right" };
	char *names[NCT];
	struct dosdate_t d;
	struct dostime_t t;
	int sel = 6, i, k;

	for (;;) {
		_dos_getdate(&d);
		_dos_gettime(&t);
		sprintf(date, "%d-%d-%d", d.month, d.day, d.year);
		sprintf(time, "%d:%02d", t.hour, t.minute);
		sprintf(line[0], "Date        %s", date);
		sprintf(line[1], "Time        %s", time);
		sprintf(line[2], "Country     %s", ct[myct].name);
		sprintf(line[3], "Keyboard    %s", kb[mykb].name);
		strcpy(line[4], "Drivers     ");
		for (i = k = 0; i < NDRV; i++)
			if (drv[i].use) {
				if (k++)
					strcat(line[4], ", ");
				strcat(line[4], drv[i].shortname);
			}
		if (!k)
			strcat(line[4], "none");

		page(choosebar);
		put(4, 5, BRIGHT, "Setup will use these settings:");
		para(16, 5, 70, TEXT, "To change one, move the highlight to it with the UP and DOWN ARROW keys and press ENTER. When everything is right, press ENTER on the last line.");
		sel = choose(6, 8, 60, item, 7, 7, sel, H_SETTINGS);
		switch (sel) {
		case 0:
			setdate(date);
			break;
		case 1:
			settime(time);
			break;
		case 2:
			for (i = 0; i < NCT; i++)
				names[i] = ct[i].name;
			page(choosebar);
			put(4, 5, BRIGHT, "Select your country:");
			i = choose(6, 8, 40, names, NCT, 14, myct, H_SETTINGS);
			if (i >= 0 && i != myct) {
				myct = i;
				for (i = 0; i < NKB; i++)
					if (!strcmp(kb[i].code, ct[myct].kb))
						mykb = i;
			}
			break;
		case 3:
			for (i = 0; i < NKB; i++)
				names[i] = kb[i].name;
			page(choosebar);
			put(4, 5, BRIGHT, "Select the layout of your keyboard:");
			i = choose(6, 8, 40, names, NKB, 14, mykb, H_SETTINGS);
			if (i >= 0)
				mykb = i;
			break;
		case 4:
			pickdrivers();
			break;
		case 6:
			return;
		default:
			sel = 6;
		}
	}
}

/* -------------------------------------------------------------- the files */

static char dir[42] = "C:\\DOS";

static int gooddir(void)
{
	char *p;
	int n = 0;

	strupr(dir);
	n = strlen(dir);
	while (n > 3 && dir[n - 1] == '\\')
		dir[--n] = 0;
	if (strncmp(dir, "C:\\", 3) || n < 4)
		return 0;
	for (n = 0, p = dir + 3; *p; p++) {
		if (*p == '\\') {
			if (!n)
				return 0;
			n = 0;
		} else if (*p <= ' ' || strchr("\"/[]:|<>+=;,*?.", *p) || ++n > 8)
			return 0;
	}
	return n > 0;
}

/* makes a directory and the ones above it; 1 if it is there */
static int makedir(char *path)
{
	struct find_t f;
	char s[96], *p;

	strcpy(s, path);
	for (p = s + 3; ; p++)
		if (*p == '\\' || !*p) {
			char c = *p;

			*p = 0;
			if (_dos_findfirst(s, _A_SUBDIR | _A_HIDDEN | _A_SYSTEM, &f)) {
				if (mkdir(s))
					return 0;
			} else if (!(f.attrib & _A_SUBDIR))
				return 0;
			*p = c;
			if (!c)
				return 1;
		}
}

static void where(void)
{
	int r;

	page(continuebar);
	r = para(4, 5, 70, BRIGHT, "Setup puts the MS-DOS files in this directory:");
	para(r + 4, 5, 70, TEXT, "To use it, press ENTER. For another one, type its name first. It must be on drive C, for example C:\\DOS4.");
	while (!edit(r + 1, 8, 41, dir, H_DIR) || !gooddir() || !makedir(dir))
		message("Setup can't use this directory. Type the letter of the drive, C:\\, and a name of up to 8 letters and digits.");
}

/* where a file of the Setup disk goes; 0 if it stays there */
static int goal(char *name, char *to)
{
	static char *stay[] = { "IO.SYS", "MSDOS.SYS", "CONFIG.SYS", "AUTOEXEC.BAT", "SETUP.EXE", "BOOTX64.EFI" };
	int i;

	for (i = 0; i < sizeof stay / sizeof stay[0]; i++)
		if (!strcmp(name, stay[i]))
			return 0;
	strcat(strcat(strcpy(to, dir), "\\"), name);
	return 1;
}

static ulong total, done;		/* bytes */
static unsigned copyseg;		/* a buffer of 32 KB */

static int copyfile(char *from, char *to)
{
	int in, out, ok = 0;
	unsigned got, put, date, time;
	char far *mem;

	FP_SEG(mem) = copyseg;
	FP_OFF(mem) = 0;
	if (_dos_open(from, O_RDONLY, &in))
		return 0;
	_dos_setfileattr(to, _A_NORMAL);	/* the old one may be read-only */
	if (!_dos_creat(to, _A_NORMAL, &out)) {
		for (;;) {
			if (_dos_read(in, mem, 0x8000, &got))
				break;
			if (!got) {
				ok = !_dos_getftime(in, &date, &time) && !_dos_setftime(out, date, time);
				break;
			}
			if (_dos_write(out, mem, got, &put) || put != got)
				break;
			done += got;
			if (total)
				gauge((int)(done * 100 / total));
		}
		if (_dos_close(out))
			ok = 0;
		if (!ok)
			unlink(to);
	}
	_dos_close(in);
	return ok;
}

static void copy(char *name, char *to)
{
	char from[96], s[120];
	ulong before = done;
	int r, k;

	strcat(strcpy(from, src), name);
	fill(ROWS - 1, 56, BAR, ' ', 22);
	put(ROWS - 1, 56, BAR, "Copying:");
	put(ROWS - 1, 65, BAR, name);
	flush();
	while (!copyfile(from, to)) {
		done = before;
		r = window(ALERT, 9, "ENTER=Try again   ESC=Leave this file out   F3=Leave Setup");
		sprintf(s, "Setup couldn't copy %s.", name);
		r = para(r, 10, 60, ALERT, s);
		para(r + 1, 10, 60, ALERT, "Check that the Setup disk is in the drive. Press ENTER to try again, or ESC to go on without this file.");
		do
			k = rawkey();
		while (k != ENTER && k != ESC && k != F3);
		unwindow();
		if (k == F3)
			quit();
		if (k == ESC)
			break;
	}
}

static void copyall(void)
{
	struct find_t f, old;
	struct diskfree_t df;
	char from[96], to[96];
	ulong room, unit, need = 0;
	int r;

	page(waitbar);
	flush();
	if (_dos_getdiskfree(3, &df))
		fatal("Setup can't read drive C.");
	unit = (ulong)df.sectors_per_cluster * df.bytes_per_sector;
	room = unit * df.avail_clusters;
	strcat(strcpy(from, src), "*.*");
	total = done = 0;
	r = _dos_findfirst(from, _A_NORMAL, &f);
	while (!r) {
		if (goal(f.name, to)) {
			total += f.size;
			need += (f.size + unit - 1) / unit * unit;
			if (!_dos_findfirst(to, _A_NORMAL | _A_RDONLY, &old))
				room += (old.size + unit - 1) / unit * unit;
		}
		r = _dos_findnext(&f);
	}
	if (need + 8 * unit + 0x10000L > room)
		fatal("Drive C doesn't have enough free space for MS-DOS.\n\nDelete files that you don't need, or move them to other disks. Then start Setup again.");

	page(waitbar);
	put(4, 5, BRIGHT, "Setup is copying the MS-DOS files.");
	r = point(6, "MEM shows how much memory your programs can use.");
	r = point(r, "DOS64 runs 64-bit programs. Type DOS64 and the name of the program.");
	r = point(r, "CHKDSK checks a disk and shows how much of it is free.");
	newgauge("Copying files");
	r = _dos_findfirst(from, _A_NORMAL, &f);
	while (!r) {
		if (goal(f.name, to))
			copy(f.name, to);
		r = _dos_findnext(&f);
	}
	total = 0;				/* the bar stays at 100% */
	copy("COMMAND.COM", "C:\\COMMAND.COM");
	gauge(100);
}

/* moves C:\name.ext out of the way */
static void backup(char *name, char *path)
{
	char to[20];
	int i;

	if (access(path, 0))
		return;
	sprintf(to, "C:\\%s.OLD", name);
	for (i = 1; !access(to, 0) && i < 1000; i++)
		sprintf(to, "C:\\%s.%03d", name, i);
	rename(path, to);
}

static char out[1200];

static void line(char *s, ...)
{
	va_list a;

	va_start(a, s);
	vsprintf(out + strlen(out), s, a);
	va_end(a);
	strcat(out, "\r\n");
}

static void writeout(char *path)
{
	unsigned n;
	int h, bad = 1;

	if (!_dos_creat(path, _A_NORMAL, &h)) {
		bad = _dos_write(h, (char far *)out, strlen(out), &n) || n != strlen(out);
		_dos_close(h);
	}
	if (bad)
		message("Setup couldn't write CONFIG.SYS or AUTOEXEC.BAT. MS-DOS starts without them, but with the usual settings.");
	out[0] = 0;
}

static void configure(void)
{
	backup("CONFIG", "C:\\CONFIG.SYS");
	backup("AUTOEXEC", "C:\\AUTOEXEC.BAT");

	if (drv[D_HIMEM].use)
		line("DEVICE=%s\\HIMEM.SYS", dir);
	line("FILES=30");
	line("BUFFERS=20");
	if (drv[D_CDROM].use || drv[D_NTFS].use)
		line("LASTDRIVE=K");
	if (ct[myct].id != 1)
		line("COUNTRY=%03d,%d,%s\\COUNTRY.SYS", ct[myct].id, ct[myct].page, dir);
	if (drv[D_ANSI].use)
		line("DEVICE=%s\\ANSI.SYS", dir);
	if (drv[D_CDROM].use)
		line("DEVICE=%s\\CDROM.SYS /D:MSCD001", dir);
	if (dos.size > 0xFFFFL)			/* larger than 32 MB */
		line("INSTALL=%s\\SHARE.EXE", dir);
	line("SHELL=%s\\COMMAND.COM %s /P /E:512", dir, dir);
	writeout("C:\\CONFIG.SYS");

	line("@ECHO OFF");
	line("PROMPT $P$G");
	line("PATH %s", dir);
	line("SET TEMP=%s", dir);
	if (mykb != KB_US)
		line("KEYB %s,%d,%s\\KEYBOARD.SYS", kb[mykb].code, kb[mykb].page, dir);
	if (drv[D_CDROM].use)
		line("MSCDEX /D:MSCD001");
	if (drv[D_NTFS].use)
		line("NTFS");
	if (drv[D_MOUSE].use)
		line("MOUSE");
	line("VER");
	writeout("C:\\AUTOEXEC.BAT");

	/* Last of all the loader: from now on a computer with UEFI starts from drive C, too. If it
	   were there earlier, that computer could not go back to an unfinished Setup. */
	if (onsetup("BOOTX64.EFI") && makedir("C:\\EFI\\BOOT"))
		copy("BOOTX64.EFI", "C:\\EFI\\BOOT\\BOOTX64.EFI");
}

static void finish(void)
{
	int r;

	page("ENTER=Restart   F1=Help   F3=Exit   F5=Remove Color");
	r = para(4, 5, 70, BRIGHT, "MS-DOS 4.0 is installed.");
	if (!alone && dos.active != 0x80)
		r = para(r + 1, 5, 70, TEXT, "The computer still starts with the other system on the hard disk. To start MS-DOS, make its partition the active one with FDISK.");
	r = para(r + 1, 5, 70, TEXT, on_uefi() ? "Take the Setup disk out of the computer. Then press ENTER to restart it with MS-DOS." :
		"Take the Setup disk out of drive A. Then press ENTER to restart the computer with MS-DOS.");
	do {
		r = rawkey();
		if (r == F1)
			showhelp(H_SETUP);
		else if (r == F5) {
			colors = colors == color ? gray : color;
			memset(shown, 0xFF, sizeof shown);
		} else if (r == F3)
			leave(0);
	} while (r != ENTER);
	page(waitbar);
	flush();
	restart();
}

int main(int argc, char **argv)
{
	union REGS r;
	struct SREGS sr;
	char *p;
	int state;
	unsigned i;

	r.x.ax = 0x3000;
	intdos(&r, &r);
	if (r.h.al != 4) {
		bdos(9, (unsigned)"Start the computer from the Setup disk to install MS-DOS 4.0.\r\n$", 0);
		return 1;
	}
	if (argc > 1 && (!stricmp(argv[1], "/B") || !stricmp(argv[1], "-B")))
		colors = gray;
	strcpy(src, argv[0]);
	strupr(src);
	for (p = src; *p; p++)
		;
	while (p > src && p[-1] != '\\' && p[-1] != ':')
		p--;
	*p = 0;
	if (src[1] == ':')
		bdos(14, src[0] - 'A', 0);	/* FORMAT and SYS look on this drive */
	segread(&sr);				/* old disk controllers need this */
	i = (sr.ds << 4) + (unsigned)sec;
	buf = i > (unsigned)-8 * 512 ? sec - i : sec;

	signal(SIGINT, SIG_IGN);
	fail24();
	r.x.ax = 0x0F00;
	int86(0x10, &r, &r);
	if (r.h.al != 7) {
		if (r.h.al == 2)
			colors = gray;
		r.x.ax = r.h.al == 2 ? 2 : 3;
		int86(0x10, &r, &r);
	} else
		colors = gray;
	memset(shown, 0xFF, sizeof shown);

	page(waitbar);
	put(4, 5, BRIGHT, "Setup is looking at your computer ...");
	flush();
	state = look();
	if (state == RAW)			/* back after the restart */
		format();
	else {
		welcome();
		switch (state) {
		case NONE:
			fatal(on_uefi() ? "There is no hard disk in this computer that Setup can use. It must be empty, or already have an MS-DOS partition.\n\n"
			      "Setup doesn't show disks that belong to other systems." :
			      "There is no hard disk in this computer that Setup can use.");
		case BROKEN:
			fatal("The hard disk can't be read. It may be damaged, or not connected correctly.");
		case OTHER:
			fatal("The first hard disk belongs to another system, so Setup doesn't change it.\n\n"
			      "If you want MS-DOS on this disk anyway, delete its partitions first, with FDISK or with a program of that system. "
			      "Everything on the disk is lost then.");
		case EMPTY:
			newpart();
			/* no break */
		case AGAIN:
			again();
		case READY:
			if (inuse())
				keep();
			sys();
		}
	}
	finddrivers();
	settings();
	where();
	if (_dos_allocmem(0x800, &copyseg))
		fatal("There isn't enough memory to copy files.");
	copyall();
	configure();
	finish();
	return 0;
}
