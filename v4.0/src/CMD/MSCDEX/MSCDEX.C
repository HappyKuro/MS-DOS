/*  MSCDEX.C - CD-ROM drives for MS-DOS 4.0
 *
 *	MSCDEX /D:name [/D:name ...] [/L:letter]
 *
 *  Gives the drives of a CD-ROM device driver, such as CDROM.SYS, the next
 *  free drive letters, or those from /L on, and reads discs with an ISO 9660
 *  or High Sierra file system. For programs it has the calls of Microsoft's
 *  CD-ROM extensions, INT 2Fh with AH=15h.
 *
 *  The part that DOS talks to is REDIR.C.
 */

#include <dos.h>
#include <fcntl.h>
#include <string.h>
#include "redir.h"

#define SECTOR	2048

static struct disc {
	char far *header;		/* of the device driver */
	uchar	unit;
	uchar	ok;			/* the disc is known */
	uchar	hs;			/* High Sierra, older than ISO 9660 */
	ulong	root;			/* first sector of the main directory */
	ulong	blocks;
	char	label[11];
} cd[MAXDRV];

int fs_cdex = 1;

static uchar	sect[SECTOR];		/* one sector, */
static ulong	sectno;
static int	sectof = -1;		/* and of which drive it is */
static ulong	dirsize, dirof;		/* size of the directory that begins at dirof */

/* -------------------------------------------------- calls to the device driver */

static struct {
	uchar	len, unit, cmd;
	unsigned stat;
	uchar	res[8], media;
	char far *addr;
	unsigned count;
	ulong	start;
	uchar	more[8];
} req;

static unsigned send(int d, int cmd)
{
	req.len = sizeof req;
	req.unit = cd[d].unit;
	req.cmd = (uchar)cmd;
	req.stat = 0;
	dev_call(cd[d].header, (char far *)&req);
	return req.stat & 0x8000;
}

static int ask(int d, uchar *block, int n)	/* IOCTL input */
{
	memset(&req, 0, sizeof req);
	req.addr = (char far *)block;
	req.count = n;
	return !send(d, 3);
}

static int readcd(int d, ulong start, char far *to, unsigned n)
{
	memset(&req, 0, sizeof req);
	req.addr = to;
	req.count = n;
	req.start = start;
	return send(d, 128) ? (req.stat & 0xFF) == 2 ? E_NOTREADY : E_READ : 0;
}

static int load(int d, ulong n)			/* sector n to sect */
{
	int e;

	if (sectof == d && sectno == n)
		return 0;
	sectof = -1;
	if ((e = readcd(d, n, (char far *)sect, 1)) != 0)
		return e;
	sectof = d;
	sectno = n;
	return 0;
}

/* ------------------------------------------------------------ ISO 9660 */

#define LONG(p)		(*(ulong *)(p))

int fs_ready(int d)
{
	struct disc *c = &cd[d];
	uchar b[2];
	uchar *root;
	ulong n;
	int e, i;

	b[0] = 9;				/* is it still the same disc? */
	if (!ask(d, b, 2))
		b[1] = 0xFF;
	if (b[1] == 1 && c->ok)
		return 0;
	c->ok = 0;
	if (sectof == d)
		sectof = -1;
	dirsize = 0;
	redir_flush();
	for (n = 16; n < 32; n++) {
		if ((e = load(d, n)) != 0)
			return e;
		if (!memcmp(sect + 1, "CD001", 5)) {
			c->hs = 0;
			if (sect[0] == 255)
				break;
			if (sect[0] != 1)
				continue;
			root = sect + 156;
		} else if (!memcmp(sect + 9, "CDROM", 5)) {
			c->hs = 1;
			if (sect[8] != 1)
				continue;
			root = sect + 180;
		} else
			break;
		c->root = LONG(root + 2) + root[1];
		c->blocks = LONG(sect + (c->hs ? 88 : 80));
		memset(c->label, ' ', 11);
		for (i = 0; i < 11 && sect[(c->hs ? 48 : 40) + i]; i++)
			c->label[i] = sect[(c->hs ? 48 : 40) + i];
		c->ok = 1;
		return 0;
	}
	return E_NOTREADY;			/* music, or something unknown */
}

void fs_root(int d, struct node *n)
{
	memset(n, 0, sizeof *n);
	n->id = cd[d].root;
	n->attr = 0x10;
}

int fs_find(int d, ulong dir, char *name, struct node *n)
{
	return -1;
}

int fs_next(int d, struct place *p, struct node *n)
{
	struct disc *c = &cd[d];
	uchar *e, *s, *name, flags;
	int i, end, len, err;

	if (!dirsize || dirof != p->dir) {	/* the first entry says how long it is */
		if ((err = load(d, p->dir)) != 0)
			return -err;
		dirsize = LONG(sect + 10);
		dirof = p->dir;
	}
	while (p->pos < dirsize) {
		if ((err = load(d, p->dir + (p->pos >> 11))) != 0)
			return -err;
		e = sect + (unsigned)(p->pos & (SECTOR - 1));
		if (!e[0]) {			/* the rest of this sector is empty */
			p->pos = (p->pos | SECTOR - 1) + 1;
			continue;
		}
		p->pos += e[0];
		flags = e[c->hs ? 24 : 25];
		len = e[32];
		name = e + 33;
		if (flags & 4)			/* belongs to another file */
			continue;
		memset(n->name, ' ', 11);
		if (len == 1 && name[0] < 2) {	/* this directory, and the one above */
			if (p->dir == c->root)
				continue;
			n->name[0] = '.';
			if (name[0])
				n->name[1] = '.';
		} else {
			for (i = 0, end = 8, s = name; s < name + len && *s != ';'; s++)
				if (*s == '.') {
					i = 8;
					end = 11;
				} else if (i < end)
					n->name[i++] = *s >= 'a' && *s <= 'z' ? *s - 32 : *s;
		}
		n->id = LONG(e + 2) + e[1];
		n->attr = flags & 2 ? 0x10 : 1;
		n->size = flags & 2 ? 0 : LONG(e + 10);
		if (flags & 1)
			n->attr |= 2;
		s = e + 18;			/* year, month, day, hour, minute, second */
		n->date = (s[0] > 80 ? s[0] - 80 : 0) << 9 | s[1] << 5 | s[2];
		n->time = s[3] << 11 | s[4] << 5 | s[5] >> 1;
		return 1;
	}
	return 0;
}

int fs_open(int d, struct node *n)
{
	return 0;
}

int fs_read(int d, ulong id, ulong pos, char far *to, unsigned n)
{
	unsigned at, part;
	int e;

	while (n) {
		at = (unsigned)(pos & (SECTOR - 1));
		if (!at && n >= SECTOR) {	/* whole sectors go straight to the program */
			part = n / SECTOR;
			if ((e = readcd(d, id + (pos >> 11), to, part)) != 0)
				return e;
			part *= SECTOR;
		} else {
			if ((e = load(d, id + (pos >> 11))) != 0)
				return e;
			part = SECTOR - at < n ? SECTOR - at : n;
			movefar(to, (char far *)sect + at, part);
		}
		to += part;
		pos += part;
		n -= part;
	}
	return 0;
}

int fs_label(int d, char *name)
{
	memcpy(name, cd[d].label, 11);
	return name[0] != ' ';
}

void fs_space(int d)
{
	ulong n = cd[d].blocks;
	unsigned per = 1;

	while (n > 65535) {
		n >>= 1;
		per <<= 1;
	}
	r.ax = r.ax & 0xFF00 | per;
	r.bx = (unsigned)n;
	r.cx = SECTOR;
	r.dx = 0;
}

/* ------------------------------------------ the calls of the CD-ROM extensions */

int fs_api(void)
{
	char far *p;
	struct node n;
	struct place pl;
	char name[11];
	char far *path, far *to;
	int fn = r.ax & 0xFF, d, e, i;

	FP_SEG(p) = r.es;
	FP_OFF(p) = r.bx;
	r.flags = 0;
	switch (fn) {
	case 0x00:				/* how many drives, and the first one */
		r.bx = ndrv;
		r.cx = drv[0].letter;
		return 1;
	case 0x01:				/* unit and driver of each */
		for (d = 0; d < ndrv; d++, p += 5) {
			*p = cd[d].unit;
			*(char far * far *)(p + 1) = cd[d].header;
		}
		return 1;
	case 0x0C:				/* version */
		r.bx = 0x0217;
		return 1;
	case 0x0D:				/* the letters */
		for (d = 0; d < ndrv; d++)
			p[d] = (char)drv[d].letter;
		return 1;
	}
	for (d = 0; d < ndrv; d++)
		if (drv[d].letter == (r.cx & 0xFF))
			break;
	if (fn == 0x0B) {			/* is it a CD-ROM drive? */
		r.bx = 0xADAD;
		r.ax = d < ndrv;
		return 1;
	}
	if (fn > 0x10)
		return 0;
	e = 15;					/* no such drive */
	if (d < ndrv)
		switch (fn) {
		case 0x02:			/* names of files about the disc */
		case 0x03:
		case 0x04:
			if ((e = fs_ready(d)) != 0 || (e = load(d, 16L)) != 0)
				break;
			for (i = 0; i < 37; i++)
				p[i] = cd[d].hs ? 0 : sect[702 + 37 * (fn - 2) + i];
			for (i = 37; i && (p[i - 1] == ' ' || !p[i - 1]); i--)
				;
			p[i] = 0;
			break;
		case 0x05:			/* volume descriptor dx */
			if ((e = load(d, 16L + r.dx)) != 0)
				break;
			movefar(p, (char far *)sect, SECTOR);
			i = cd[d].hs ? sect[8] : sect[0];
			r.ax = i == 1 || i == 255 ? i : 0;
			return 1;
		case 0x08:			/* dx sectors from si:di */
			e = readcd(d, (ulong)r.si << 16 | r.di, p, r.dx);
			break;
		case 0x0E:			/* kind of volume descriptor */
			if (r.bx == 0)
				r.dx = 0x0100;
			e = r.bx < 2 ? 0 : 1;
			break;
		case 0x0F:			/* directory entry of a file */
			if ((e = fs_ready(d)) != 0)
				break;
			fs_root(d, &n);
			path = p[1] == ':' ? p + 2 : p;
			FP_SEG(to) = r.si;
			FP_OFF(to) = r.di;
			while (*path == '\\')
				path++;
			while (*path && !e) {
				split(&path, name);
				pl.dir = n.id;
				pl.pos = 0;
				while ((e = fs_next(d, &pl, &n)) == 1)
					if (!memcmp(n.name, name, 11))
						break;
				e = e == 1 ? 0 : e ? -e : E_FILE;
			}
			if (!e) {		/* it is still in sect */
				uchar *s;

				for (i = 0, s = sect; s < sect + SECTOR && s[0]; s += s[0])
					if (LONG(s + 2) + s[1] == n.id) {
						movefar(to, (char far *)s, s[0]);
						break;
					}
				r.ax = !cd[d].hs;
				return 1;
			}
			break;
		case 0x10:			/* a request for the device driver */
			p[1] = cd[d].unit;
			dev_call(cd[d].header, p);
			return 1;
		default:
			e = 1;
		}
	if (e) {
		r.ax = e;
		r.flags = 1;
	}
	return 1;
}

/* -------------------------------------------------------------- starting */

static int add(char *name, int *letter)
{
	static uchar q[5];
	static char line[] = "        Drive X: = driver ";
	union REGS g;
	struct SREGS s;
	char far *header;
	int h, i, d;

	if (_dos_open(name, O_RDONLY, &h))
		return 0;
	q[0] = 0;				/* where is its header? */
	segread(&s);
	g.x.ax = 0x4402;
	g.x.bx = h;
	g.x.cx = 5;
	g.x.dx = (unsigned)q;
	intdosx(&g, &g, &s);
	_dos_close(h);
	if (g.x.cflag)
		return 0;
	header = *(char far **)(q + 1);
	for (i = 0; i < (uchar)header[21]; i++) {
		if ((d = redir_add(*letter)) < 0) {
			puts_("MSCDEX: no free drive letter. Put LASTDRIVE=Z in CONFIG.SYS.\n");
			return 1;
		}
		if (*letter >= 0)
			++*letter;
		cd[d].header = header;
		cd[d].unit = (uchar)i;
		if (!i)
			header[20] = (char)(drv[d].letter + 1);
		line[14] = (char)('A' + drv[d].letter);
		puts_(line);
		puts_(name);
		puts_("\n");
	}
	return 1;
}

int main(int argc, char **argv)
{
	union REGS q;
	char *names[4], *why, *a;
	int n = 0, i, letter = -1;

	puts_("MSCDEX: CD-ROM drives for MS-DOS 4.0\n");
	q.x.ax = 0x1500;			/* is it there already? */
	q.x.bx = 0;
	int86(0x2F, &q, &q);
	if (q.x.bx) {
		puts_("MSCDEX is already installed.\n");
		return 1;
	}
	for (i = 1; i < argc; i++) {
		a = argv[i];
		if ((a[0] != '/' && a[0] != '-') || a[1] == '?') {
			puts_("\nMSCDEX /D:name [/D:name ...] [/L:letter]\n\n"
			      "  /D:name    name of the CD-ROM driver, as in DEVICE=CDROM.SYS /D:name\n"
			      "  /L:letter  letter of the first drive\n");
			return 1;
		}
		if ((a[1] & 0x5F) == 'D' && a[2] == ':' && n < 4)
			names[n++] = strupr(a + 3);
		if ((a[1] & 0x5F) == 'L' && a[2] == ':')
			letter = (a[3] & 0x5F) - 'A';
	}
	if (!n)
		names[n++] = "MSCD001";
	why = redir_init("MSCDEX  ");
	if (why) {
		puts_("MSCDEX: ");
		puts_(why);
		puts_("\n");
		return 1;
	}
	for (i = 0; i < n; i++)
		if (!add(names[i], &letter)) {
			puts_("MSCDEX: there is no CD-ROM driver ");
			puts_(names[i]);
			puts_("\n");
		}
	if (!ndrv)
		return 1;
	redir_keep();
	return 0;
}
