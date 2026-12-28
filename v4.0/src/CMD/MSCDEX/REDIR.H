/*  REDIR.H - drives of another file system in MS-DOS 4.0
 *
 *  REDIR.C and REDIR.ASM give DOS a drive letter for a disk it can't read
 *  itself, and answer DOS's requests for it (INT 2Fh, AH=11h). MSCDEX and
 *  NTFS each supply the functions that begin with fs_.
 */

typedef unsigned char uchar;
typedef unsigned long ulong;

#define MAXDRV	8

struct regs {			/* the caller's registers; see REDIR.ASM */
	unsigned ax, bx, cx, dx, si, di, ds, es, flags, ss, sp;
};
extern struct regs r;

struct node {			/* a file or directory */
	ulong	id;		/* a number that finds it again */
	ulong	size;
	unsigned time, date;	/* as in a DOS directory */
	uchar	attr;
	char	name[11];
};

struct place {			/* where reading a directory goes on */
	ulong	dir, pos;	/* pos 0 = at the start */
};

struct drive {
	int	letter;		/* 0 = A */
	char far *cds;
};
extern struct drive drv[MAXDRV];
extern int ndrv;

/* DOS error numbers */
#define E_FILE		2
#define E_PATH		3
#define E_DENIED	5
#define E_NOMORE	18
#define E_NOTREADY	21
#define E_READ		30

/* The file system. d is an index into drv. Errors are DOS error numbers. */
int fs_ready(int d);					/* 0, or why not */
void fs_root(int d, struct node *n);
int fs_next(int d, struct place *p, struct node *n);	/* 1 = found, 0 = end, -error */
int fs_find(int d, ulong dir, char *name, struct node *n);	/* the same; -1 = use fs_next */
int fs_open(int d, struct node *n);			/* before reading a file: 0, or an error */
int fs_read(int d, ulong id, ulong pos, char far *to, unsigned n);	/* 0 or error */
int fs_label(int d, char *name);			/* 1 = there is one */
void fs_space(int d);					/* sets r.ax, bx, cx, dx */
int fs_api(void);					/* INT 2Fh, AH=15h; 0 = not ours */
extern int fs_cdex;					/* 1 = MSCDEX */

/* REDIR.C */
char *redir_init(char *name);		/* 0, or why it does not work */
int redir_add(int letter);		/* a new drive; letter -1 = first free. -1 = none */
void redir_keep(void);			/* stay in memory */
void redir_flush(void);			/* forget what was read: the disk changed */
void split(char far **path, char *name);	/* next part of a path, as in a directory */
void movefar(char far *to, char far *from, unsigned n);

/* REDIR.ASM */
void hook2F(void);
void dev_call(char far *header, char far *request);
int disk_ext(int fn, int drive, char *packet);	/* INT 13h, AH=fn; 0 or error */
void puts_(char *s);
