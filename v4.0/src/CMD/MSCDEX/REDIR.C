/*  REDIR.C - gives MS-DOS 4.0 a drive of another file system; see REDIR.H
 *
 *  DOS hands everything over that concerns a drive with the "network" flag
 *  in its entry of the drive table. It calls INT 2Fh with AH=11h and the
 *  function in AL. Names and addresses are in DOS's own variables; where
 *  they are in the data area (INT 21h, AX=5D06h) is fixed for 4.0x:
 */

#include <dos.h>
#include <string.h>
#include "redir.h"

#define V_DTA		0x0C		/* far: where data or search results go */
#define V_PID		0x1C		/* word: the program that runs, */
#define V_UID		0x1E		/* word: and its computer */
#define V_ATTR		0x24D		/* byte: attributes that a search allows */
#define V_PATH		0x292		/* near: name of the file, from D:\ on */
#define V_EXTOPEN	0x2D4		/* word: what to do if the file exists or not */

static char far *dosvars;

#define VAR(type, at)	(*(type far *)(dosvars + (at)))

/* a file that is open */
struct sft {
	unsigned count, mode;
	uchar	attr;
	unsigned flags;
	char far *dev;
	unsigned cluster, time, date;
	ulong	size, pos;
	unsigned relclus;
	ulong	id;			/* DOS: sector of the directory entry */
	uchar	slot;
	char	name[11];
	ulong	chain;
	unsigned uid, pid, mft, last;
	char far *ifs;
};

/* an entry of the drive table */
struct cds {
	char	path[67];
	unsigned flags;
	char far *dev;
	unsigned id[2], user, end;
	uchar	type;
	char far *ifs;
	unsigned fsda;
};

struct drive drv[MAXDRV];
int ndrv;

/* DOS looks at the attribute only: it is a remote file system */
static struct {
	ulong	next;
	char	name[8];
	unsigned attr, more[12];
} ifs = { 0xFFFFFFFFL, "        ", 0x0800 };

static char	cpath[80];		/* the directory that was used last */
static struct node cnode;
static int	cdrv = -1;

void redir_flush(void)
{
	cdrv = -1;
}

void movefar(char far *to, char far *from, unsigned n)
{
	while (n--)
		*to++ = *from++;
}

/* The next part of a path, padded with blanks as in a directory. * becomes ???. */
void split(char far **path, char *name)
{
	char far *p = *path;
	int i = 0, end = 8;

	memset(name, ' ', 11);
	while (*p == '\\')
		p++;
	if (*p == '.') {			/* . and .. */
		while (*p == '.')
			name[i++] = *p++;
	}
	for (; *p && *p != '\\'; p++)
		if (*p == '.') {
			i = 8;
			end = 11;
		} else if (*p == '*')
			while (i < end)
				name[i++] = '?';
		else if (i < end)
			name[i++] = *p >= 'a' && *p <= 'z' ? *p - 32 : *p;
	while (*p == '\\')
		p++;
	*path = p;
}

static int child(int d, ulong dir, char *name, struct node *n)
{
	struct place p;
	int e;

	e = fs_find(d, dir, name, n);
	if (e != -1)
		return e == 1 ? 0 : e ? -e : E_FILE;
	p.dir = dir;
	p.pos = 0;
	while ((e = fs_next(d, &p, n)) == 1)
		if (!memcmp(n->name, name, 11))
			return 0;
	return e ? -e : E_FILE;
}

/* Finds a file or directory. If mask is not 0: finds the directory that the last part of
   the path is in, and leaves that part in mask. */
static int find(int d, char far *path, struct node *n, char *mask)
{
	char name[11], here[80];
	char far *p, far *last = 0;
	int e, i;

	if ((e = fs_ready(d)) != 0)
		return e;
	path += 2;				/* D: */
	for (p = path; *p; p++)
		if (*p == '\\' && p[1])
			last = p;
	fs_root(d, n);
	if (!last)				/* the main directory itself */
		return mask ? E_NOMORE : 0;

	i = (int)(last - path);
	if (i < sizeof here) {
		movefar(here, path, i);
		here[i] = 0;
		if (cdrv == d && !strcmp(here, cpath)) {
			*n = cnode;
			path = last;
		}
	}
	for (;;) {
		if (path >= last) {		/* n is the directory */
			if (i < sizeof here) {
				strcpy(cpath, here);
				cnode = *n;
				cdrv = d;
			}
		}
		split(&path, name);
		if (!*path && mask) {
			memcpy(mask, name, 11);
			return 0;
		}
		if ((e = child(d, n->id, name, n)) != 0)
			return *path && e == E_FILE ? E_PATH : e;
		if (!*path)
			return 0;
		if (!(n->attr & 0x10))
			return E_PATH;
	}
}

static void entry(char far *b, struct node *n)	/* a directory entry of 32 bytes */
{
	int i;

	movefar(b, n->name, 11);
	b[11] = n->attr;
	for (i = 12; i < 22; i++)
		b[i] = 0;
	*(unsigned far *)(b + 22) = n->time;
	*(unsigned far *)(b + 24) = n->date;
	*(unsigned far *)(b + 26) = 0;
	*(ulong far *)(b + 28) = n->size;
}

/* A search keeps its state in the first 21 bytes of its result: drive, name, attributes,
   directory, place in it */
static int next(int d, char far *b)
{
	struct place p;
	struct node n;
	int e, i;
	uchar allowed = b[12];

	p.dir = *(ulong far *)(b + 13);
	p.pos = *(ulong far *)(b + 17);
	if (p.pos == 0xFFFFFFFFL)
		return E_NOMORE;
	while ((e = fs_next(d, &p, &n)) == 1) {
		if (n.attr & 0x16 & ~allowed)
			continue;
		for (i = 0; i < 11 && (b[1 + i] == '?' || b[1 + i] == n.name[i]); i++)
			;
		if (i < 11)
			continue;
		*(ulong far *)(b + 17) = p.pos;
		entry(b + 21, &n);
		return 0;
	}
	return e ? -e : E_NOMORE;
}

static int first(int d, char far *path, char far *b)
{
	struct node n;
	char mask[11];
	int e;
	uchar allowed = VAR(uchar, V_ATTR);

	if ((e = find(d, path, &n, mask)) != 0)
		return e;
	b[0] = 0x80 | drv[d].letter;
	movefar(b + 1, mask, 11);
	b[12] = allowed;
	*(ulong far *)(b + 13) = n.id;
	*(ulong far *)(b + 17) = 0;
	if (allowed == 8) {			/* only the name of the disk */
		*(ulong far *)(b + 17) = 0xFFFFFFFFL;
		memset(&n, 0, sizeof n);
		n.attr = 8;
		if (!fs_label(d, n.name))
			return E_NOMORE;
		entry(b + 21, &n);
		return 0;
	}
	if (!memchr(mask, '?', 11)) {		/* one name: no need to look at the others */
		*(ulong far *)(b + 17) = 0xFFFFFFFFL;
		if ((e = child(d, n.id, mask, &n)) != 0)
			return e == E_FILE ? E_NOMORE : e;
		if (n.attr & 0x16 & ~allowed)
			return E_NOMORE;
		entry(b + 21, &n);
		return 0;
	}
	return next(d, b);
}

static int openfile(int d, char far *path, struct sft far *s)
{
	struct node n;
	int e;

	if ((e = find(d, path, &n, 0)) != 0)
		return e;
	if (n.attr & 0x18)
		return E_DENIED;
	if (s->mode & 0x8000)			/* old FCB calls always want to write, too */
		s->mode &= 0xFFF0;
	else if (s->mode & 3)
		return E_DENIED;
	if ((e = fs_open(d, &n)) != 0)
		return e;
	s->attr = n.attr;
	s->flags = 0x8040 | drv[d].letter;
	s->dev = 0;
	s->cluster = s->relclus = s->last = 0;
	s->time = n.time;
	s->date = n.date;
	s->size = n.size;
	s->pos = 0;
	s->id = n.id;
	s->slot = 0;
	movefar(s->name, n.name, 11);
	s->uid = VAR(unsigned, V_UID);		/* old FCB calls check the owner */
	s->pid = VAR(unsigned, V_PID);
	s->ifs = (char far *)&ifs;
	return 0;
}

static void opened(void)			/* cx = 1 for the program: DOS leaves that to us */
{
	union REGS q;
	struct SREGS s;
	unsigned far *caller;

	segread(&s);
	q.x.ax = 0x1218;			/* where are its registers? ax, bx, cx ... */
	int86x(0x2F, &q, &q, &s);
	FP_SEG(caller) = s.ds;
	FP_OFF(caller) = q.x.si;
	caller[2] = 1;
}

static int done(int e)				/* back to DOS with an error, or without */
{
	r.flags = e != 0;
	if (e)
		r.ax = e;
	return 1;
}

static int byletter(int letter)
{
	int d;

	for (d = 0; d < ndrv; d++)
		if (drv[d].letter == letter)
			return d;
	return -1;
}

/* INT 2Fh; 0 = not for us */
int redirect(void)
{
	char far *p;
	unsigned far *arg;
	struct sft far *s;
	struct node n;
	int d, e;

	if (r.ax >> 8 == 0x15)
		return fs_api();
	FP_SEG(p) = r.es;
	FP_OFF(p) = r.di;
	FP_SEG(arg) = r.ss;			/* a word before the call: bp, ip, cs, flags */
	FP_OFF(arg) = r.sp + 8;
	switch (r.ax & 0xFF) {
	case 0x00:				/* is somebody here? */
		if (fs_cdex && *arg == 0xDADA) {
			*arg = 0xADAD;
			r.ax |= 0xFF;
			return 1;
		}
		return 0;

	case 0x0C:				/* size and free space */
		for (d = 0; d < ndrv; d++)
			if (drv[d].cds == p)
				break;
		if (d == ndrv)
			return 0;
		if ((e = fs_ready(d)) == 0)
			fs_space(d);
		return done(e);

	case 0x06:				/* open files */
	case 0x07:
	case 0x08:
	case 0x09:
	case 0x0A:
	case 0x0B:
	case 0x21:
	case 0x2D:
		s = (struct sft far *)p;
		if (!(s->flags & 0x8000) || (d = byletter(s->flags & 0x3F)) < 0)
			return 0;
		switch (r.ax & 0xFF) {
		case 0x06:			/* close */
			if (s->count)
				s->count--;
			return done(0);
		case 0x08:			/* read */
			if (s->pos >= s->size)
				r.cx = 0;
			else if (s->size - s->pos < r.cx)
				r.cx = (unsigned)(s->size - s->pos);
			if (r.cx) {
				if ((e = fs_ready(d)) == 0)
					e = fs_read(d, s->id, s->pos, VAR(char far *, V_DTA), r.cx);
				if (e) {
					r.cx = 0;
					return done(e);
				}
				s->pos += r.cx;
			}
			return done(0);
		case 0x09:			/* write */
			r.cx = 0;
			return done(E_DENIED);
		case 0x21:			/* seek from the end */
			s->pos = s->size + ((ulong)r.cx << 16 | r.dx);
			r.dx = (unsigned)(s->pos >> 16);
			r.ax = (unsigned)s->pos;
			return done(0);
		case 0x2D:			/* extended attributes: there are none */
			r.cx = 2;
			return done(0);
		}
		return done(0);

	case 0x1C:				/* search: next */
		p = VAR(char far *, V_DTA);
		if (!(*p & 0x80) || (d = byletter(*p & 0x3F)) < 0)
			return 0;
		if ((e = fs_ready(d)) == 0)
			e = next(d, p);
		return done(e);

	case 0x01:				/* functions with a path */
	case 0x03:
	case 0x05:
	case 0x0E:
	case 0x0F:
	case 0x11:
	case 0x13:
	case 0x16:
	case 0x17:
	case 0x18:
	case 0x19:
	case 0x1B:
	case 0x2E:
		p = dosvars;
		FP_OFF(p) = VAR(unsigned, V_PATH);
		if (p[1] != ':' || (d = byletter((*p & 0x5F) - 'A')) < 0)
			return 0;
		FP_SEG(s) = r.es;
		FP_OFF(s) = r.di;
		switch (r.ax & 0xFF) {
		case 0x05:			/* new current directory */
			e = find(d, p, &n, 0);
			return done(e == E_FILE || !e && !(n.attr & 0x10) ? E_PATH : e);
		case 0x0F:			/* attributes, size, time */
			if ((e = find(d, p, &n, 0)) != 0)
				return done(e);
			r.ax = n.attr;
			r.cx = n.time;
			r.dx = n.date;
			r.bx = (unsigned)(n.size >> 16);
			r.di = (unsigned)n.size;
			return done(0);
		case 0x16:			/* open */
			return done(openfile(d, p, s));
		case 0x19:			/* search: first */
		case 0x1B:
			return done(first(d, p, VAR(char far *, V_DTA)));
		case 0x2E:			/* open or create, as in INT 21h, AH=6Ch */
			e = openfile(d, p, s);
			if (!e && !(VAR(unsigned, V_EXTOPEN) & 1))
				e = VAR(unsigned, V_EXTOPEN) & 2 ? E_DENIED : 80;
			if (e == E_FILE && VAR(unsigned, V_EXTOPEN) & 0x10)
				e = E_DENIED;
			if (!e)
				opened();
			return done(e);
		}
		return done(E_DENIED);		/* all others write */
	}
	return 0;
}

/* -------------------------------------------------------------- starting */

static char far *lists;

char *redir_init(char *name)
{
	union REGS q;
	struct SREGS s;

	q.x.ax = 0x3000;
	intdos(&q, &q);
	if (q.h.al != 4)
		return "this needs MS-DOS 4.0";
	q.x.ax = 0x5D06;
	segread(&s);
	intdosx(&q, &q, &s);
	FP_SEG(dosvars) = s.ds;
	FP_OFF(dosvars) = q.x.si;
	q.h.ah = 0x52;
	intdosx(&q, &q, &s);
	FP_SEG(lists) = s.es;
	FP_OFF(lists) = q.x.bx;
	memcpy(ifs.name, name, 8);
	return 0;
}

int redir_add(int letter)
{
	struct cds far *c = *(struct cds far * far *)(lists + 0x16);
	int i, n = (uchar)lists[0x21];

	if (ndrv == MAXDRV)
		return -1;
	for (i = letter < 0 ? (uchar)lists[0x20] : letter; i < n; i++) {
		if (i >= (uchar)lists[0x20] && !c[i].flags) {
			c[i].path[0] = 'A' + i;
			c[i].path[1] = ':';
			c[i].path[2] = '\\';
			c[i].path[3] = 0;
			c[i].end = 2;
			c[i].dev = 0;
			c[i].id[0] = c[i].id[1] = c[i].user = 0xFFFF;
			c[i].type = 4;
			c[i].ifs = (char far *)&ifs;
			c[i].flags = 0xC000;		/* foreign, in use */
			drv[ndrv].letter = i;
			drv[ndrv].cds = (char far *)&c[i];
			return ndrv++;
		}
		if (letter >= 0)
			break;
	}
	return -1;
}

extern char end[];			/* of the data; the linker makes this */

void redir_keep(void)
{
	union REGS q;
	struct SREGS s;
	extern unsigned _psp;
	unsigned far *env;

	FP_SEG(env) = _psp;
	FP_OFF(env) = 0x2C;
	segread(&s);
	s.es = *env;
	q.h.ah = 0x49;				/* the environment is not needed */
	intdosx(&q, &q, &s);
	hook2F();
	_dos_keep(0, s.ds - _psp + ((unsigned)end + 15 >> 4));
}
