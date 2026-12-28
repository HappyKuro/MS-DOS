/*  NTFS.C - reads NTFS disks from MS-DOS 4.0
 *
 *	NTFS [/L:letter] [/Z:hours] [/T]
 *
 *  Gives every NTFS partition of the hard disks the next free drive letter.
 *  Programs can read everything and write nothing: no part of this program
 *  writes to a disk.
 *
 *  Files with long names appear under their 8.3 name, or if they have none,
 *  under a name made from the first letters, ~ and the number of the file.
 *  Encrypted files, and those that Windows stores in a special way (as links,
 *  or packed by the "compact" command), can't be opened.
 *
 *  The part that DOS talks to is ..\MSCDEX\REDIR.C. Numbers of clusters have
 *  32 bits here, sector numbers 64; a file ends at 4 GB for DOS.
 */

#include <dos.h>
#include <string.h>
#include "..\mscdex\redir.h"

#define W(p)	(*(unsigned *)(p))		/* numbers in a buffer */
#define L(p)	(*(ulong *)(p))
#define MAXREC	4096

struct run {					/* clusters that lie one after another */
	ulong	vcn, len;			/* place in the file, number */
	ulong	lcn;				/* place on the disk */
};
#define HOLE	0xFFFFFFFFL			/* not stored, all zeros */

#define MFTRUNS	20

static struct vol {
	uchar	drive;				/* number for INT 13h */
	uchar	ext;				/* it takes sector numbers */
	unsigned heads, spt;
	ulong	start, starthi;			/* first sector */
	int	shift;				/* a cluster has 1 << shift sectors */
	unsigned recsize, idxsize;		/* bytes of a file record, of a directory block */
	ulong	clusters;
	char	label[11];
	int	nrun;				/* where the file records are */
	struct run run[MFTRUNS];
} vol[MAXDRV];

int fs_cdex = 0;
static int zone;				/* hours to add to the times on the disk */

/* --------------------------------------------------------------- the disk */

static struct {					/* for INT 13h, AH=42h */
	uchar	len, zero;
	unsigned n;
	char far *to;
	ulong	lo, hi;
} dap;

/* n sectors (up to 64) from a sector of the volume */
static int rdsec(struct vol *v, ulong lo, ulong hi, char far *to, unsigned n)
{
	union REGS q;
	struct SREGS s;
	unsigned t, c, off;
	int i;

	lo += v->start;
	hi += v->starthi + (lo < v->start);
	off = FP_OFF(to);			/* stay away from the end of the segment */
	FP_SEG(to) = FP_SEG(to) + (off >> 4);
	FP_OFF(to) = off & 15;
	for (i = 0; i < 3; i++) {
		if (v->ext) {
			dap.len = 16;
			dap.zero = 0;
			dap.n = n;
			dap.to = to;
			dap.lo = lo;
			dap.hi = hi;
			if (!disk_ext(0x42, v->drive, (char *)&dap))
				return 0;
		} else {
			if (hi || lo / v->spt / v->heads > 1023)
				return E_READ;
			while (n) {		/* track by track */
				c = (unsigned)(lo / v->spt / v->heads);
				t = v->spt - (unsigned)(lo % v->spt);
				if (t > n)
					t = n;
				q.x.ax = 0x0200 | t;
				q.x.bx = FP_OFF(to);
				q.h.ch = (uchar)c;
				q.h.cl = (uchar)(lo % v->spt + 1 | c >> 2 & 0xC0);
				q.h.dh = (uchar)(lo / v->spt % v->heads);
				q.h.dl = v->drive;
				segread(&s);
				s.es = FP_SEG(to);
				int86x(0x13, &q, &q, &s);
				if (q.x.cflag)
					break;
				lo += t;
				n -= t;
				FP_SEG(to) = FP_SEG(to) + (t << 5);
			}
			if (!n)
				return 0;
		}
		disk_ext(0, v->drive, 0);	/* reset, and again */
	}
	return E_READ;
}

/* n sectors from sector sec of cluster lcn */
static int rdclus(struct vol *v, ulong lcn, unsigned sec, char far *to, unsigned n)
{
	return rdsec(v, (lcn << v->shift) + sec, v->shift ? lcn >> 32 - v->shift : 0, to, n);
}

/* ----------------------------------------------------------- file records */

static uchar	rec[MAXREC];			/* a file record: number recn of recv */
static struct vol *recv;
static ulong	recn;

static uchar	pack[4098];			/* a packed chunk, and what it unpacks to */
static uchar	plain[4096];
static struct vol *near4;			/* or PLAIN has 4 KB of records, from number n4 on */
static ulong	n4;

/* Undoes what protects a block against half writes: the last word of every sector is in a
   list at its beginning. */
static int fixup(uchar *b, char *sig, unsigned size)
{
	unsigned *list = (unsigned *)(b + W(b + 4)), n = W(b + 6), i;

	if (memcmp(b, sig, 4) || W(b + 4) > 510 || n < 2 || n - 1 > size / 512)
		return E_READ;
	for (i = 1; i < n; i++) {
		if (W(b + 512 * i - 2) != list[0])
			return E_READ;
		W(b + 512 * i - 2) = list[i];
	}
	return 0;
}

static uchar *attr(uchar *, unsigned, char *);
static int findrun(uchar *, ulong, struct run *);
static void useplain(void);
static uchar *extent(struct vol *, ulong, unsigned, char *, ulong);

static int loadrec(struct vol *v, ulong n)
{
	unsigned i, k, want = v->recsize / 512, off;
	ulong sec = n * want, vcn, lcn, at[MAXREC / 512];
	static int deep;
	struct run r;
	uchar *a;
	int j, e;

	if (recv == v && recn == n)
		return 0;
	recv = 0;
	k = 4096 / v->recsize;			/* the next ones will be wanted soon */
	if (near4 != v || n4 != n - n % k) {
		vcn = sec - sec % 8;
		for (j = 0; j < v->nrun; j++) {
			lcn = vcn >> v->shift;
			if (lcn >= v->run[j].vcn && v->run[j].lcn != HOLE &&
			    vcn + 7 >> v->shift < v->run[j].vcn + v->run[j].len) {
				useplain();
				if (!rdclus(v, v->run[j].lcn + (lcn - v->run[j].vcn), (unsigned)vcn & (1 << v->shift) - 1,
					    (char far *)plain, 8)) {
					near4 = v;
					n4 = n - n % k;
				}
				break;
			}
		}
	}
	if (near4 == v && n4 == n - n % k) {
		memcpy(rec, plain + (unsigned)(n % k) * v->recsize, v->recsize);
		goto have;
	}
	r.len = 0;
	for (i = 0; i < want; i++) {		/* where is each sector of it? */
		vcn = sec + i >> v->shift;
		for (j = 0; j < v->nrun; j++)
			if (vcn >= v->run[j].vcn && vcn - v->run[j].vcn < v->run[j].len)
				break;
		if (j < v->nrun)
			r = v->run[j];
		else if (vcn - r.vcn >= r.len) {	/* the table was too small: ask record 0 */
			if (!n || deep)
				return E_READ;
			deep = 1;
			a = extent(v, 0L, 0x80, "", vcn);
			deep = 0;
			recv = 0;
			if (!a || !a[8] || findrun(a, vcn, &r))
				return E_READ;
		}
		if (r.lcn == HOLE)
			return E_READ;
		at[i] = r.lcn + (vcn - r.vcn);
	}
	for (i = 0; i < want; i += k) {
		off = (unsigned)(sec + i) & (1 << v->shift) - 1;
		k = (1 << v->shift) - off;
		if (k > want - i)
			k = want - i;
		if ((e = rdclus(v, at[i], off, (char far *)rec + 512 * i, k)) != 0)
			return e;
	}
have:
	if ((e = fixup(rec, "FILE", v->recsize)) != 0)
		return e;
	recv = v;
	recn = n;
	return 0;
}

static int named(uchar *u, unsigned n, char *name)	/* is this Unicode name the same? */
{
	unsigned i;

	if (n != strlen(name))
		return 0;
	for (i = 0; i < n; i++)
		if (W(u + 2 * i) != name[i])
			return 0;
	return 1;
}

/* The attribute after a in the record, or the first, with this type and name; or 0 */
static uchar *attr(uchar *a, unsigned type, char *name)
{
	uchar *end = rec + W(rec + 24);

	if (W(rec + 24) > MAXREC || W(rec + 20) > MAXREC)
		return 0;
	a = a ? a + W(a + 4) : rec + W(rec + 20);
	while (a + 24 <= end && L(a) != 0xFFFFFFFFL && W(a + 4) >= 24 && W(a + 4) <= end - a) {
		if (L(a) == type && named(a + W(a + 10), a[9], name))
			return a;
		a += W(a + 4);
	}
	return 0;
}

static ulong number(uchar *p, int n)		/* of n bytes */
{
	ulong x = 0;
	int i;

	for (i = n > 4 ? 4 : n; i--; )
		x = x << 8 | p[i];
	return x;
}

/* The run of clusters that vcn is in. a -> an attribute that is stored outside the record */
static int findrun(uchar *a, ulong vcn, struct run *r)
{
	uchar *p = a + W(a + 32), *end = rec + MAXREC;
	ulong at = L(a + 16), lcn = 0, len, x;
	int n, m;

	while (p < end && *p) {
		n = *p & 15;
		m = *p++ >> 4;
		len = number(p, n);
		p += n;
		if (m) {
			x = number(p, m);
			if (m < 4 && p[m - 1] & 0x80)
				x |= 0xFFFFFFFFL << 8 * m;
			lcn += x;
			p += m;
		}
		if (vcn - at < len) {
			r->vcn = at;
			r->len = len;
			r->lcn = m ? lcn : HOLE;
			return 0;
		}
		at += len;
	}
	return E_READ;
}

/* ---------------------------------------------------------------- streams */

/* A file with many pieces has its attributes in more than one record, and a list of them.
   This loads the record that holds place vcn of an attribute; result as attr(). */
static uchar *extent(struct vol *v, ulong n, unsigned type, char *name, ulong vcn)
{
	static uchar part[1088];
	uchar *a, *x;
	ulong size, pos = 0, found = HOLE;
	unsigned have = 0, k;
	struct run r;

	if (loadrec(v, n))
		return 0;
	a = attr(0, 0x20, "");
	if (!a)
		return attr(0, type, name);
	r.len = 0;
	size = a[8] ? L(a + 48) : L(a + 16);
	x = part;
	for (;;) {				/* an entry has up to 536 bytes; refill PART in time */
		if (x + 536 > part + have && pos < size) {
			k = have - (x - part);
			memmove(part, x, k);
			have = k;
			x = part;
			while (have <= sizeof part - 512 && pos < size) {
				k = size - pos < 512 ? (unsigned)(size - pos) : 512;
				if (!a[8])
					memcpy(part + have, a + W(a + 20) + (unsigned)pos, k);
				else {
					ulong c = pos >> 9 + v->shift;

					if (c - r.vcn >= r.len && findrun(a, c, &r))
						return 0;
					if (rdclus(v, r.lcn + (c - r.vcn), (unsigned)(pos >> 9) & (1 << v->shift) - 1,
						   (char far *)part + have, 1))
						return 0;
				}
				have += k;
				pos += k;
			}
		}
		if (x + 26 > part + have || W(x + 4) < 26)
			break;
		if (L(x) == type && named(x + x[7], x[6], name) && L(x + 8) <= vcn)
			found = L(x + 16);
		else if (L(x) > type)
			break;
		x += W(x + 4);
	}
	if (found == HOLE || loadrec(v, found))
		return 0;
	for (a = attr(0, type, name); a && a[8]; a = attr(a, type, name))
		if (L(a + 16) <= vcn && vcn <= L(a + 24))
			break;
	return a;
}

struct stream {					/* data of a file, or a part of a directory */
	struct vol *v;
	ulong	n;				/* record */
	unsigned type;
	ulong	size, init;			/* bytes; after init come only zeros */
	uchar	inside;				/* it is in the record */
	uchar	unit;				/* packed: 1 << unit clusters at a time */
	struct run r;				/* the last one used */
	ulong	at, raw;			/* packed: chunk (byte / 4096), where it is stored */
	ulong	cached;				/* packed: the chunk in PLAIN + 1 */
};
static struct stream data, dir, bits;
static struct stream *inplain;			/* PLAIN belongs to this one */

static void useplain(void)			/* PLAIN gets something new */
{
	inplain = 0;
	near4 = 0;
}

static char *nameof(unsigned type)
{
	return type == 0x80 ? "" : "$I30";
}

static ulong limit(uchar *p)			/* a 64-bit size, at most 4 GB - 1 */
{
	return L(p + 4) ? 0xFFFFFFFFL : L(p);
}

static int openst(struct stream *s, struct vol *v, ulong n, unsigned type)
{
	uchar *a;

	if (s->v == v && s->n == n && s->type == type)
		return 0;
	s->v = 0;
	if (inplain == s)
		inplain = 0;
	if ((a = extent(v, n, type, nameof(type), 0L)) == 0)
		return recv == v ? E_FILE : E_READ;
	if (W(a + 12) & 0x4000)			/* encrypted */
		return E_DENIED;
	s->inside = !a[8];
	s->unit = 0;
	s->r.len = 0;
	s->at = s->raw = 0;
	if (a[8]) {
		s->size = limit(a + 48);
		s->init = limit(a + 56);
		if (W(a + 12) & 0xFF) {
			if (W(a + 12) & 0xFE)	/* another method */
				return E_DENIED;
			s->unit = a[34];
		}
	} else
		s->size = s->init = L(a + 16);
	s->v = v;
	s->n = n;
	s->type = type;
	return 0;
}

static int torun(struct stream *s, ulong vcn)
{
	uchar *a;

	if (vcn - s->r.vcn < s->r.len)
		return 0;
	if ((a = extent(s->v, s->n, s->type, nameof(s->type), vcn)) == 0 || !a[8] || findrun(a, vcn, &s->r)) {
		s->r.len = 0;
		return E_READ;
	}
	return 0;
}

static void zero(char far *to, unsigned n)
{
	while (n--)
		*to++ = 0;
}

static uchar	sec[512];			/* one sector */
static struct vol *secv;
static ulong	secc;				/* its cluster, */
static unsigned	secs;				/* and which one it is there */

/* n bytes as they are stored */
static int rawst(struct stream *s, ulong pos, char far *to, unsigned n)
{
	struct vol *v = s->v;
	int cs = 9 + v->shift, e;
	ulong vcn, left, lcn;
	unsigned in, part;

	while (n) {
		vcn = pos >> cs;
		if ((e = torun(s, vcn)) != 0)
			return e;
		left = s->r.vcn + s->r.len - vcn;	/* clusters */
		in = (unsigned)(pos >> 9) & (1 << v->shift) - 1;
		if (left < (0x10000L >> cs) + 1) {
			left = (left << cs) - (pos & (1L << cs) - 1);
			part = left < n ? (unsigned)left : n;
		} else
			part = n;
		lcn = s->r.lcn + (vcn - s->r.vcn);
		if (s->r.lcn == HOLE)
			zero(to, part);
		else if ((unsigned)pos & 511 || part < 512) {
			if (secv != v || secc != lcn || secs != in) {
				secv = 0;
				if ((e = rdclus(v, lcn, in, (char far *)sec, 1)) != 0)
					return e;
				secv = v;
				secc = lcn;
				secs = in;
			}
			if (part > 512 - ((unsigned)pos & 511))
				part = 512 - ((unsigned)pos & 511);
			movefar(to, (char far *)sec + ((unsigned)pos & 511), part);
		} else {
			part = part > 0x8000 ? 0x8000 : part & 0xFE00;
			if ((e = rdclus(v, lcn, in, to, part >> 9)) != 0)
				return e;
		}
		to += part;
		pos += part;
		n -= part;
	}
	return 0;
}

/* LZNT1: PACK, n bytes -> PLAIN */
static void unpack(unsigned n)
{
	uchar *p = pack, *end = pack + n, *q = plain, flags, *from;
	unsigned token, bits, len, i, k;

	while (p < end && q < plain + 4096) {
		flags = *p++;
		for (i = 0; i < 8 && p < end && q < plain + 4096; i++, flags >>= 1) {
			if (!(flags & 1)) {
				*q++ = *p++;
				continue;
			}
			token = W(p);
			p += 2;
			for (bits = 12, k = q - plain - 1; k >= 16; k >>= 1)
				bits--;		/* the further, the more bits for the distance */
			len = (token & (1 << bits) - 1) + 3;
			from = q - (token >> bits) - 1;
			if (from < plain)
				break;
			while (len-- && q < plain + 4096)
				*q++ = *from++;
		}
	}
	memset(q, 0, plain + 4096 - q);
}

/* Packed files: units of 16 clusters. A unit without clusters is all zeros; one with all of
   them is not packed; otherwise it holds packed chunks of 4096 bytes. */
static int packed(struct stream *s, ulong pos, char far *to, unsigned *n)
{
	int cs = 9 + s->v->shift, e;
	ulong unit = 1L << s->unit, first, vcn, chunk = pos >> 12, bytes = unit << cs, left;
	unsigned head, k;

	if (inplain != s || s->cached != chunk + 1) {
		first = (pos >> cs) & ~(unit - 1);
		for (vcn = first; vcn < first + unit; vcn = s->r.vcn + s->r.len)
			if ((e = torun(s, vcn)) != 0) {
				if (vcn == first)
					return e;
				break;		/* the end of the file */
			} else if (s->r.lcn == HOLE)
				break;
		if (vcn == first || vcn >= first + unit) {
			left = bytes - (pos & bytes - 1);
			if (left < *n)
				*n = (unsigned)left;
			if (vcn == first) {
				zero(to, *n);
				return 0;
			}
			return rawst(s, pos, to, *n);
		}
		if (s->at > chunk || s->at < first << cs - 9 >> 3 || !s->raw) {
			s->at = first << cs - 9 >> 3;	/* from the first chunk of the unit */
			s->raw = first << cs;
		}
		for (;;) {
			if ((e = rawst(s, s->raw, (char far *)&head, 2)) != 0)
				return e;
			if (!head || s->at == chunk)
				break;
			s->raw += (head & 0xFFF) + 3;
			s->at++;
		}
		if (!head) {
			useplain();
			memset(plain, 0, 4096);
		} else {
			k = (head & 0xFFF) + 1;
			if ((e = rawst(s, s->raw + 2, (char far *)pack, k)) != 0)
				return e;
			useplain();
			if (head & 0x8000)
				unpack(k);
			else
				memcpy(plain, pack, 4096);
		}
		inplain = s;
		s->cached = chunk + 1;
	}
	k = (unsigned)pos & 4095;
	if (*n > 4096 - k)
		*n = 4096 - k;
	movefar(to, (char far *)plain + k, *n);
	return 0;
}

static int readst(struct stream *s, ulong pos, char far *to, unsigned n)
{
	unsigned part;
	uchar *a;
	int e;

	while (n) {
		part = n;
		if (pos >= s->init)
			zero(to, n);
		else {
			if (s->init - pos < n)
				part = (unsigned)(s->init - pos);
			if (s->inside) {
				if ((a = extent(s->v, s->n, s->type, nameof(s->type), 0L)) == 0 || a[8] ||
				    W(a + 20) + pos + part > W(a + 4))
					return E_READ;
				movefar(to, (char far *)a + W(a + 20) + (unsigned)pos, part);
			} else if (s->unit) {
				if ((e = packed(s, pos, to, &part)) != 0)
					return e;
			} else if ((e = rawst(s, pos, to, part)) != 0)
				return e;
		}
		to += part;
		pos += part;
		n -= part;
	}
	return 0;
}

/* ------------------------------------------------------------------ names */

/* Letters after ASCII in Unicode, and what they are in code page 437, or without accent */
static unsigned uni[] = { 0xC4,0xE4,0xD6,0xF6,0xDC,0xFC,0xDF,0xC9,0xE9,0xC5,0xE5,0xC6,0xE6,0xC7,0xE7,0xD1,0xF1,
	0xE0,0xE1,0xE2,0xE8,0xEA,0xEB,0xEC,0xED,0xEE,0xEF,0xF2,0xF3,0xF4,0xF9,0xFA,0xFB,0xF8,0xD8 };
static uchar oem[] = { 0x8E,0x8E,0x99,0x99,0x9A,0x9A,0xE1,0x90,0x90,0x8F,0x8F,0x92,0x92,0x80,0x80,0xA5,0xA5,
	'A','A','A','E','E','E','I','I','I','I','O','O','O','U','U','U','O','O' };

static int letter(unsigned u)			/* as DOS has it in names; 0 = not allowed */
{
	int i;

	if (u >= 'a' && u <= 'z')
		return u - 32;
	if (u < 0x80)
		return u <= ' ' || strchr("\"*+,./:;<=>?[\\]|", u) ? 0 : u;
	for (i = 0; i < sizeof oem; i++)
		if (uni[i] == u)
			return oem[i];
	return '_';
}

/* Unicode name u of n letters -> name of a directory entry. If it doesn't fit: letters,
   ~ and the number of the file. Returns 1 if it did. */
static int shorten(uchar *u, unsigned n, ulong id, char *name)
{
	char tail[9];
	unsigned dot = n, i, k, c;
	int fits = 1;

	memset(name, ' ', 11);
	for (i = n; i-- > 1; )
		if (W(u + 2 * i) == '.') {
			dot = i;
			break;
		}
	for (i = k = 0; i < dot; i++)
		if ((c = letter(W(u + 2 * i))) == 0 || k == 8)
			fits = 0;
		else
			name[k++] = (char)c;
	if (!k || dot == n - 1)
		fits = 0;
	for (i = dot + 1, c = 8; i < n; i++)
		if ((dot = letter(W(u + 2 * i))) == 0 || c == 11)
			fits = 0;
		else
			name[c++] = (char)dot;
	if (fits)
		return 1;
	i = sizeof tail;
	do {
		c = (unsigned)(id % 36);
		tail[--i] = (char)(c < 10 ? '0' + c : 'A' + c - 10);
		id /= 36;
	} while (id && i > 1);
	tail[--i] = '~';
	c = sizeof tail - i;
	if (k > 8 - c)
		k = 8 - c;
	memset(name + k, ' ', 8 - k);
	memcpy(name + k, tail + i, c);
	return 0;
}

/* Does file id, in directory in, have a second name for DOS? */
static int hasalias(struct vol *v, ulong id, ulong in)
{
	uchar *a, *x;
	ulong next = 0;

	if (loadrec(v, id))
		return 0;
	for (a = attr(0, 0x30, ""); a; a = attr(a, 0x30, "")) {
		x = a + W(a + 20);
		if (x[65] == 2 && L(x) == in)
			return 1;
	}
	a = attr(0, 0x20, "");			/* it may be in another record */
	if (a && !a[8])
		for (x = a + W(a + 20); x < a + W(a + 4) && W(x + 4) >= 26; x += W(x + 4))
			if (L(x) == 0x30 && L(x + 16) != id)
				next = L(x + 16);
	if (next && !loadrec(v, next))
		for (a = attr(0, 0x30, ""); a; a = attr(a, 0x30, "")) {
			x = a + W(a + 20);
			if (x[65] == 2 && L(x) == in)
				return 1;
		}
	return 0;
}

static unsigned divide(uchar *x, unsigned by)	/* a 64-bit number; returns the rest */
{
	ulong t = 0;
	int i;

	for (i = 6; i >= 0; i -= 2) {
		t = t << 16 | W(x + i);
		W(x + i) = (unsigned)(t / by);
		t %= by;
	}
	return (unsigned)t;
}

/* 100 nanoseconds since 1601 -> date and time of DOS */
static void stamp(uchar *from, struct node *n)
{
	static uchar days[] = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
	uchar x[8];
	unsigned s, m, h, y, k;
	ulong d;

	memcpy(x, from, 8);
	divide(x, 10000);
	divide(x, 1000);
	s = divide(x, 60);
	m = divide(x, 60);
	d = L(x) + zone;			/* hours */
	h = (unsigned)(d % 24);
	d /= 24;
	n->time = n->date = 0;
	if (d < 138426L)			/* before 1980 */
		return;
	d -= 138426L;
	for (y = 0; d >= (k = y % 4 || y == 120 ? 365 : 366); y++)
		d -= k;
	for (k = 0; d >= days[k] + (k == 1 && y % 4 == 0 && y != 120); k++)
		d -= days[k] + (k == 1 && y % 4 == 0 && y != 120);
	n->date = y << 9 | k + 1 << 5 | (unsigned)d + 1;
	n->time = h << 11 | m << 5 | s >> 1;
}

/* ------------------------------------------------------------ directories */

static uchar	idx[MAXREC];			/* a block of a directory */
static struct vol *idxv;
static ulong	idxd, idxb;			/* which directory, which block */

static int loadidx(struct vol *v, ulong d, ulong b)
{
	int e;

	if (idxv == v && idxd == d && idxb == b)
		return 0;
	idxv = 0;
	if ((e = openst(&dir, v, d, 0xA0)) != 0 ||
	    (e = readst(&dir, b * v->idxsize, (char far *)idx, v->idxsize)) != 0 ||
	    (e = fixup(idx, "INDX", v->idxsize)) != 0)
		return e;
	idxv = v;
	idxd = d;
	idxb = b;
	return 0;
}

/* Fills in n from an entry of a directory. Returns 0 if DOS should not see it. */
static int show(struct vol *v, uchar *x, ulong in, struct node *n, int quick)
{
	uchar *f = x + 16;			/* parent, times, sizes, flags, name */
	ulong id = L(x);
	int kind = f[65], fits;

	if (W(x + 4) == 0 && id < 24 && (id < 16 || W(f + 66) == '$'))
		return 0;			/* the file system's own files */
	n->id = id;
	n->size = limit(f + 48);
	n->attr = f[56] & 0x27;
	if (f[59] & 0x10) {
		n->attr |= 0x10;
		n->size = 0;
	}
	stamp(f + 8 + 8, n);
	fits = shorten(f + 66, f[64], id, n->name);
	if (kind != 1 || fits || quick)
		return 1;
	return !hasalias(v, id, in);		/* the entry for DOS comes, too */
}

/* p->pos: high word = block of the directory + 1, or 0 for the part in the record; low word =
   entry in it. 0, 1 and 2 are special: . and .., and the first entry. */
static int walk(struct vol *v, struct place *p, struct node *n, int quick)
{
	uchar *a, *node, *x, bit;
	unsigned at, end;
	ulong b;
	int e;

	if (p->pos < 2) {
		if (p->dir == 5)
			p->pos = 2;
		else {
			memset(n, 0, sizeof *n);
			memset(n->name, ' ', 11);
			n->name[0] = '.';
			if (p->pos++)
				n->name[1] = '.';
			n->id = p->dir;
			n->attr = 0x10;
			n->date = 33;		/* 1 January 1980 */
			return 1;
		}
	}
	for (;;) {
		b = p->pos >> 16;
		at = (unsigned)p->pos;
		if (!b) {
			if ((a = extent(v, p->dir, 0x90, "$I30", 0L)) == 0)
				return recv == v ? 0 : -E_READ;
			if (a[8] || W(a + 20) + 48 > W(a + 4))
				return -E_READ;
			node = a + W(a + 20) + 16;
			if (at == 2)
				at = W(node);
		} else {
			if ((e = loadidx(v, p->dir, b - 1)) != 0)
				return -e;
			node = idx + 24;
			if (!at)
				at = W(node);
		}
		end = W(node + 4);
		x = node + at;
		if (at <= MAXREC && at + 16 <= end && end <= MAXREC && W(x + 8) >= 16 && W(x + 8) <= end - at && !(W(x + 12) & 2)) {
			p->pos = b << 16 | at + W(x + 8);
			if (show(v, x, p->dir, n, quick))
				return 1;
			continue;
		}
		for (;; b++) {			/* the next block that is in use */
			if ((e = openst(&dir, v, p->dir, 0xA0)) != 0)
				return e == E_FILE ? 0 : -e;
			if (b >= dir.size / v->idxsize)
				return 0;
			if ((e = openst(&bits, v, p->dir, 0xB0)) != 0 ||
			    (e = readst(&bits, b >> 3, (char far *)&bit, 1)) != 0)
				return -e;
			if (bit >> (b & 7) & 1)
				break;
		}
		p->pos = b + 1 << 16;
	}
}

int fs_next(int d, struct place *p, struct node *n)
{
	return walk(&vol[d], p, n, 0);
}

/* The entries are a sorted tree, so a name is found quickly; not those made by shorten(). */
int fs_find(int d, ulong in, char *name, struct node *n)
{
	struct vol *v = &vol[d];
	struct place p;
	char key[13];
	uchar *a, *node, *x;
	unsigned i, k, c, u;
	ulong b;
	int e, depth, cmp;

	if (name[0] == '.')
		return -1;
	for (i = k = 0; i < 11; i++) {
		if (i == 8 && name[8] != ' ')
			key[k++] = '.';
		if ((uchar)name[i] > 0x7E)
			goto all;
		if (name[i] != ' ')
			key[k++] = name[i];
	}
	key[k] = 0;
	if ((a = extent(v, in, 0x90, "$I30", 0L)) == 0 || a[8] || W(a + 20) + 48 > W(a + 4))
		return -E_READ;
	node = a + W(a + 20) + 16;
	for (depth = 0; depth < 12; depth++) {
		if (W(node) > MAXREC || W(node + 4) > MAXREC)
			goto all;
		for (x = node + W(node); ; x += W(x + 8)) {
			if (x + 16 > node + W(node + 4) || W(x + 8) < 16 || W(x + 8) > MAXREC)
				goto all;
			cmp = -1;
			if (!(W(x + 12) & 2)) {
				for (i = cmp = 0; !cmp && i < k && i < x[80]; i++) {
					c = (uchar)key[i];
					u = W(x + 82 + 2 * i);
					if (u >= 'a' && u <= 'z')
						u -= 32;
					cmp = c < u ? -1 : c > u;
				}
				if (!cmp)
					cmp = k < x[80] ? -1 : k > x[80];
			}
			if (cmp <= 0)
				break;
		}
		if (!cmp && !(W(x + 12) & 2)) {
			show(v, x, in, n, 1);
			return 1;
		}
		if (!(W(x + 12) & 1))		/* no smaller ones below it */
			break;
		b = L(x + W(x + 8) - 8);
		b = v->idxsize >> 9 + v->shift ? b / (v->idxsize >> 9 + v->shift) : b / (v->idxsize >> 9);
		if (loadidx(v, in, b))
			goto all;
		node = idx + 24;
	}
	if (!strchr(key, '~'))
		return 0;
all:
	p.dir = in;
	p.pos = 2;
	while ((e = walk(v, &p, n, 1)) == 1)
		if (!memcmp(n->name, name, 11))
			return 1;
	return e;
}

/* ---------------------------------------------- what REDIR.C asks for */

int fs_ready(int d)
{
	return 0;
}

void fs_root(int d, struct node *n)
{
	memset(n, 0, sizeof *n);
	n->id = 5;
	n->attr = 0x10;
}

int fs_open(int d, struct node *n)
{
	struct vol *v = &vol[d];
	uchar *a;
	int e;

	if ((e = loadrec(v, n->id)) != 0)
		return e;
	a = attr(0, 0x10, "");			/* links, and files that only Windows can unpack */
	if (a && L(a + W(a + 20) + 32) & 0x4400 || attr(0, 0xC0, ""))
		return E_DENIED;
	if ((e = openst(&data, v, n->id, 0x80)) != 0)
		return e;
	n->size = data.size;			/* the directory does not always know */
	return 0;
}

int fs_read(int d, ulong id, ulong pos, char far *to, unsigned n)
{
	int e = openst(&data, &vol[d], id, 0x80);

	return e ? e : readst(&data, pos, to, n);
}

int fs_label(int d, char *name)
{
	memcpy(name, vol[d].label, 11);
	return name[0] != ' ';
}

void fs_space(int d)				/* DOS counts to 2 GB */
{
	ulong n = vol[d].clusters;
	int s = vol[d].shift;

	while (s < 6 && n > 65535) {
		n >>= 1;
		s++;
	}
	while (s > 6) {
		n = n > 0x7FFFFFFFL ? n : n << 1;
		s--;
	}
	r.ax = r.ax & 0xFF00 | 1 << s;
	r.bx = n > 65535 ? 65535 : (unsigned)n;
	r.cx = 512;
	r.dx = 0;
}

int fs_api(void)				/* for the question whether it is installed */
{
	if ((r.ax & 0xFF) != 0xF5 || r.bx != 0x4E54)
		return 0;
	r.bx = 0x4653;
	return 1;
}

/* --------------------------------------------------------------- starting */

static int nletter = -1;			/* /L: the next drive letter */
static int testing, found;			/* /T: only look whether there is something */

static void say(char *s)
{
	puts_(s);
}

static void saynum(ulong n)
{
	char s[11];
	int i = 10;

	s[10] = 0;
	do
		s[--i] = (char)('0' + n % 10);
	while (n /= 10);
	say(s + i);
}

/* Is there an NTFS volume at this sector of t? Then it gets a drive letter. */
static void mount(struct vol *t, ulong lo, ulong hi)
{
	struct vol *v;
	uchar *a, *x;
	unsigned k;
	ulong mft, vcn;
	int i, d;
	static char line[] = "        Drive X: = disk ";

	t->start = t->starthi = 0;
	if (rdsec(t, lo, hi, (char far *)sec, 1))
		return;
	secv = 0;
	if (!memcmp(sec + 3, "-FVE-FS-", 8)) {
		say("        A partition on disk ");
		saynum((ulong)(t->drive - 0x7F));
		say(" is encrypted with BitLocker. It can't be read.\n");
		return;
	}
	if (memcmp(sec + 3, "NTFS    ", 8) || W(sec + 510) != 0xAA55 || ndrv == MAXDRV)
		return;
	if (testing) {
		found = 1;
		return;
	}
	v = &vol[ndrv];
	*v = *t;
	v->start = lo;
	v->starthi = hi;
	k = W(sec + 11) >> 9;			/* sectors of 512 bytes in one, */
	for (v->shift = 0; k > 1; k >>= 1)
		v->shift++;
	if (sec[13] > 0x80)			/* and in a cluster */
		v->shift += 256 - sec[13];
	else
		for (k = sec[13]; k > 1; k >>= 1)
			v->shift++;
	v->recsize = sec[64] & 0x80 ? 1 << 256 - sec[64] : sec[64] << 9 + v->shift;
	v->idxsize = sec[68] & 0x80 ? 1 << 256 - sec[68] : sec[68] << 9 + v->shift;
	mft = L(sec + 48);
	k = W(sec + 11) >> 9;
	v->clusters = (L(sec + 40) >> v->shift | (v->shift ? L(sec + 44) << 32 - v->shift : 0)) * k;
	if (v->shift > 12 || v->recsize > MAXREC || v->recsize < 512 || v->idxsize > MAXREC || v->idxsize < 512 ||
	    L(sec + 52) || v->shift && L(sec + 44) >> v->shift) {
		say("        An NTFS partition has a size or format that is not supported.\n");
		return;
	}
	recv = 0;
	v->nrun = 1;				/* enough to read the first record */
	v->run[0].vcn = 0;
	v->run[0].len = (v->recsize >> 9 >> v->shift) + 1;
	v->run[0].lcn = mft;
	if (loadrec(v, 0L) || (a = attr(0, 0x80, "")) == 0 || !a[8]) {
		say("        An NTFS partition is damaged and can't be read.\n");
		return;
	}
	for (i = 0, vcn = 0; i < MFTRUNS && !findrun(a, vcn, &v->run[i]); i++)
		vcn = v->run[i].vcn + v->run[i].len;
	v->nrun = i;
	recv = 0;
	memset(v->label, ' ', 11);
	if (!loadrec(v, 3L) && (a = attr(0, 0x60, "")) != 0)
		for (x = a + W(a + 20), i = 0; i < 11 && i < W(a + 16) / 2; i++)
			v->label[i] = W(x + 2 * i) < 0x7F ? (char)W(x + 2 * i) : '_';

	if ((d = redir_add(nletter)) < 0) {
		say("NTFS: no free drive letter. Put LASTDRIVE=Z in CONFIG.SYS.\n");
		return;
	}
	if (nletter >= 0)
		nletter++;
	line[14] = (char)('A' + drv[d].letter);
	say(line);
	saynum((ulong)(t->drive - 0x7F));
	say(", ");
	vcn = v->shift < 11 ? v->clusters >> 11 - v->shift : v->clusters << v->shift - 11;
	saynum(vcn < 10000 ? vcn : vcn >> 10);
	say(vcn < 10000 ? " MB" : " GB");
	if (v->label[0] != ' ') {
		static char name[14] = ", ";

		memcpy(name + 2, v->label, 11);
		say(name);
	}
	say("\n");
}

static void disk(int drive, int ext)
{
	static uchar table[512];		/* partitions */
	static struct vol t;
	static uchar basic[16] = { 0xA2,0xA0,0xD0,0xEB,0xE5,0xB9,0x33,0x44,0x87,0xC0,0x68,0xB6,0xB7,0x26,0x99,0xC7 };
	union REGS q;
	uchar *p;
	ulong base = 0, at = 0, lo, hi, n, i;
	unsigned size;
	int k, guard;

	memset(&t, 0, sizeof t);
	t.drive = (uchar)drive;
	t.ext = (uchar)(ext || !disk_ext(0x41, drive, 0));
	if (!t.ext) {
		q.x.ax = 0x0800;
		q.h.dl = (uchar)drive;
		int86(0x13, &q, &q);
		if (q.x.cflag)
			return;
		t.heads = q.h.dh + 1;
		t.spt = q.h.cl & 0x3F;
		if (!t.spt)
			return;
	}
	if (rdsec(&t, 0L, 0L, (char far *)table, 1) || W(table + 510) != 0xAA55)
		return;
	if (!memcmp(table + 3, "NTFS    ", 8)) {	/* a disk without partitions */
		mount(&t, 0L, 0L);
		return;
	}
	for (k = 0; k < 4; k++)
		if (table[446 + 16 * k + 4] == 0xEE) {	/* GPT */
			if (rdsec(&t, 1L, 0L, (char far *)table, 1) || memcmp(table, "EFI PART", 8))
				return;
			lo = L(table + 72);
			hi = L(table + 76);
			n = L(table + 80);
			size = W(table + 84);
			if (size < 128 || size > 512 || n > 256)
				return;
			for (i = 0; i < n; i++) {
				t.start = t.starthi = 0;
				if (rdsec(&t, lo + i * size / 512, hi, (char far *)table, 1))
					return;
				p = table + (unsigned)(i * size % 512);
				if (!memcmp(p, basic, 16))
					mount(&t, L(p + 32), L(p + 36));
			}
			return;
		}
	for (guard = 0; guard < 64; guard++) {		/* a chain of tables, for logical drives */
		ulong more = 0;

		for (k = 0; k < 4; k++) {
			p = table + 446 + 16 * k;
			if (p[4] == 7)
				mount(&t, at + L(p + 8), 0L);
			else if (p[4] == 5 || p[4] == 0x0F || p[4] == 0x85)
				more = base + L(p + 8);
		}
		if (!more)
			return;
		if (!base)
			base = more;
		at = more;
		t.start = t.starthi = 0;
		if (rdsec(&t, at, 0L, (char far *)table, 1) || W(table + 510) != 0xAA55)
			return;
	}
}

int main(int argc, char **argv)
{
	union REGS q;
	char *why, *a;
	int i, n, sign, ext = 0;

	puts_("NTFS: reads NTFS disks from MS-DOS 4.0\n");
	for (i = 1; i < argc; i++) {
		a = argv[i];
		if ((a[0] == '/' || a[0] == '-') && (a[1] & 0x5F) == 'L' && a[2] == ':' && a[3])
			nletter = (a[3] & 0x5F) - 'A';
		else if ((a[0] == '/' || a[0] == '-') && (a[1] & 0x5F) == 'Z' && a[2] == ':') {
			a += 3;
			sign = *a == '-' ? -1 : 1;
			if (*a == '-' || *a == '+')
				a++;
			for (zone = 0; *a >= '0' && *a <= '9'; a++)
				zone = zone * 10 + *a - '0';
			zone *= sign;
		} else if ((a[0] == '/' || a[0] == '-') && (a[1] & 0x5F) == 'T')
			testing = 1;
		else {
			puts_("\nNTFS [/L:letter] [/Z:hours] [/T]\n\n"
			      "  /L:letter  letter of the first drive\n"
			      "  /Z:hours   your time zone: hours to add to the times on the disk,\n"
			      "             for example /Z:1 or /Z:-5\n"
			      "  /T         doesn't stay in memory; exit code 0 if there is an NTFS disk\n");
			return 1;
		}
	}
	q.x.ax = 0x15F5;
	q.x.bx = 0x4E54;
	int86(0x2F, &q, &q);
	if (q.x.bx == 0x4653 && !testing) {
		puts_("NTFS is already installed.\n");
		return 1;
	}
	why = redir_init("NTFS    ");
	if (why) {
		puts_("NTFS: ");
		puts_(why);
		puts_("\n");
		return 1;
	}
	q.x.ax = 0xEF01;			/* UEFI: how many disks has the loader for us? */
	q.x.bx = 0;
	q.x.cx = 0;
	int86(0x15, &q, &q);
	if (!q.x.cflag && q.x.bx == 0x5545) {
		n = q.h.ch;
		ext = 1;
	} else {
		q.x.ax = 0x0800;
		q.h.dl = 0x80;
		int86(0x13, &q, &q);
		n = q.x.cflag ? 0 : q.h.dl;
	}
	for (i = 0; i < n && i < 32; i++)
		disk(0x80 + i, ext);
	if (!ndrv && !found) {
		puts_("        No NTFS partition found.\n");
		return 1;
	}
	if (testing)
		return 0;
	redir_keep();
	return 0;
}
