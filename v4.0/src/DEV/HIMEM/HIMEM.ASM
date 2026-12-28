	page	,132
	title	HIMEM - the memory above 1 MB for programs (XMS 3.0)

;	DEVICE=[d:][path]HIMEM.SYS [/HMAMIN=n] [/NUMHANDLES=n] [/INT15=n]
;
;	/HMAMIN=n	KB a program must ask for to get the high memory area
;	/NUMHANDLES=n	most blocks at a time, 1 to 128 (32)
;	/INT15=n	KB left for programs that use INT 15h: RAMDRIVE /E,
;			SMARTDRV, EMM386. There is no high memory area then,
;			because such programs use memory from 1 MB up.
;
;	Must come before other lines of CONFIG.SYS that use extended memory.
;	Follows the Extended Memory Specification, version 3.0, without upper
;	memory blocks. Needs a 386 or newer.

	.386p

FREE	equ	1			; kinds of blocks. Some programs read
USED	equ	2			; the table (INT 2Fh AX=4309h), so the
SPARE	equ	4			; numbers and the layout are fixed.

block	struc
kind	db	?
locks	db	?
base	dd	?			; KB
len	dd	?			; KB
block	ends

BLEN	equ	10
MAXBLK	equ	128

code	segment	para public use16 'CODE'
	assume	cs:code,ds:code,es:nothing,ss:nothing
	org	0

header	dd	-1
	dw	8000h
	dw	offset strat
	dw	offset intr
	db	'XMSXXXX0'

packet	dd	0
old15	dd	0
old2F	dd	0
int15kb	dw	0			; left for INT 15h
hmamin	dw	0			; bytes
hma	db	0			; 1: there is one, 2: in use
a20way	db	0			; 0: always on, else see a20put
a20all	db	0			; switched on for the user of the HMA
	even
a20num	dw	0			; switched on by programs, how often

tabinfo	db	1,BLEN			; INT 2Fh AX=4309h
nblk	dw	32
tabptr	dw	offset table,0

gdtr	dw	15			; for copying: one segment of 4 GB
gdtbase	dd	0
gdt	dq	0
	dw	0FFFFh,0
	db	0,93h,0CFh,0

gdt87	dw	8 dup (0)		; for INT 15h AH=87h
g_from	dw	0FFFFh,0
	db	0,93h,0,0
g_to	dw	0FFFFh,0
	db	0,93h,0,0
	dw	8 dup (0)

xtab	dw	f00,f01,f02,f03,f04,f05,f06,f07,f08
	dw	f09,f0A,f0B,f0C,f0D,f0E,f0F,f10,f10,f10

;-----------------------------------------------------------------------------

strat	proc	far
	mov	word ptr cs:packet,bx
	mov	word ptr cs:packet+2,es
	ret
strat	endp

intr	proc	far
	push	bx
	push	ds
	lds	bx,cs:packet
	cmp	byte ptr [bx+2],0
	je	short in1
	mov	word ptr [bx+3],8103h	; it is not a real device
	pop	ds
	pop	bx
	ret
in1:	pop	ds
	pop	bx
	jmp	init
intr	endp

;-----------------------------------------------------------------------------
;	INT 2Fh: is a memory manager here, where is its entry?

new2F	proc	far
	cmp	ah,43h
	je	short m1
m0:	jmp	cs:old2F
m1:	cmp	al,0
	je	short m2
	cmp	al,10h
	je	short m3
	cmp	al,9
	jne	m0
	push	cs
	pop	es
	mov	bx,offset tabinfo
	mov	al,43h
	iret
m2:	mov	al,80h
	iret
m3:	push	cs
	pop	es
	mov	bx,offset xms
	iret
new2F	endp

;	INT 15h: hides the memory, except what /INT15 leaves

new15	proc	far
	cmp	ah,88h
	je	short e88
	cmp	ax,0E801h
	je	short e801
	cmp	ah,87h
	je	short e87
e0:	jmp	cs:old15
e801:	xor	bx,bx
	xor	dx,dx
	mov	cx,cs:int15kb
e88:	mov	ax,cs:int15kb
	push	bp
	mov	bp,sp
	and	byte ptr [bp+6],0FEh
	pop	bp
	iret
e87:	cmp	cs:a20way,0		; the BIOS copies, and turns A20 off
	je	e0
	call	a20get
	jnc	e0
	pushf
	call	cs:old15
	pushf
	push	ax
	mov	al,1
	call	a20put
	pop	ax
	popf
	retf	2
new15	endp

;-----------------------------------------------------------------------------
;	Address line A20

a20get	proc	near			; CY if on
	push	ds
	push	es
	push	eax
	pushf
	cli
	xor	ax,ax
	mov	ds,ax
	dec	ax
	mov	es,ax
	mov	eax,es:[90h]		; 100080h, or 80h if A20 is off
	push	eax
	not	eax
	mov	es:[90h],eax
	cmp	eax,ds:[80h]
	pop	eax
	mov	es:[90h],eax
	je	short g1
	popf
	stc
	jmp	short g2
g1:	popf
	clc
g2:	pop	eax
	pop	es
	pop	ds
	ret
a20get	endp

;	a20put: al = 1 on, 0 off; CY if it did not work. Under EMM386 the line
;	belongs to EMM386, which has its own memory above 1 MB: hands off.

a20put	proc	near
	push	ax
	push	bx
	push	cx
	mov	bl,al
	smsw	ax
	test	al,1
	stc
	jnz	pend
	mov	bh,cs:a20way
	cmp	bh,0
	je	short p8
	cmp	bh,1
	je	short p1
	cmp	bh,2
	je	short p2
	mov	ah,24h			; 3: the BIOS does it
	pushf
	call	cs:old15
	jmp	short p8
p1:	in	al,92h			; 1: port 92h
	and	al,0FCh			; bit 0 would reset the computer
	or	al,bl
	or	al,bl
	shl	bl,1
	or	al,bl
	shr	bl,1
	and	al,0FEh
	jmp	short $+2
	out	92h,al
	jmp	short p8
p2:	pushf				; 2: the keyboard controller
	cli
	call	kbwait
	mov	al,0D1h
	out	64h,al
	call	kbwait
	mov	al,0DDh
	shl	bl,1
	or	al,bl
	shr	bl,1
	out	60h,al
	call	kbwait
	mov	al,0FFh
	out	64h,al
	call	kbwait
	popf
p8:	mov	cx,2000			; it takes a moment
p9:	call	a20get
	sbb	al,al
	neg	al
	cmp	al,bl
	je	short pok
	loop	p9
	stc
	jmp	short pend
pok:	clc
pend:	pop	cx
	pop	bx
	pop	ax
	ret
a20put	endp

kbwait	proc	near
	push	cx
	xor	cx,cx
kb1:	in	al,64h
	test	al,2
	loopnz	kb1
	pop	cx
	ret
kbwait	endp

;-----------------------------------------------------------------------------
;	The entry for programs: ah = function

xms	proc	far
	jmp	short x1		; others may hook these 5 bytes
	nop
	nop
	nop
x1:	pushf
	cld
	push	ds
	push	es
	push	ecx
	push	esi
	push	edi
	push	ebp
	mov	bp,ds
	mov	es,bp			; es = ds of the program
	mov	bp,cs
	mov	ds,bp
	cmp	ah,0Bh
	je	f0B			; may take long: interrupts stay on
	cli
	cmp	ah,12h
	ja	short x2
	movzx	bp,ah
	add	bp,bp
	jmp	cs:xtab[bp]
x2:	cmp	ah,88h
	je	f88
	cmp	ah,89h
	je	f89
	cmp	ah,8Eh
	je	f8E
	cmp	ah,8Fh
	je	f8F
f10:	mov	bl,80h			; there is no such function

bad:	xor	ax,ax
	jmp	short back
ok:	mov	ax,1
ok0:	xor	bl,bl
back:	pop	ebp
	pop	edi
	pop	esi
	pop	ecx
	pop	es
	pop	ds
	popf
	ret
xms	endp

f00:	mov	ax,0300h		; version
	mov	bx,0400h
	xor	dx,dx
	cmp	hma,0
	je	back
	inc	dx
	jmp	back

f01:	mov	bl,90h			; the high memory area
	cmp	hma,0
	je	bad
	mov	bl,91h
	cmp	hma,1
	jne	bad
	mov	bl,92h
	cmp	dx,hmamin
	jb	bad
	mov	hma,2
	jmp	ok

f02:	mov	bl,90h
	cmp	hma,0
	je	bad
	mov	bl,93h
	cmp	hma,2
	jne	bad
	mov	hma,1
	jmp	ok

f03:	mov	a20all,1		; A20 for the user of the HMA
	jmp	short aon
f04:	mov	a20all,0
	jmp	short aoff
f05:	inc	a20num			; A20 for a while
	jnz	short aon
	dec	a20num
aon:	mov	al,1
	call	a20put
	mov	bl,82h
	jc	bad
	jmp	ok
f06:	cmp	a20num,0
	je	short aoff
	dec	a20num
aoff:	cmp	a20all,0
	jne	short a94
	cmp	a20num,0
	jne	short a94
	mov	al,0
	call	a20put
	jnc	ok
a94:	mov	bl,94h			; A20 is still on
	jmp	bad

f07:	call	a20get
	sbb	ax,ax
	neg	ax
	jmp	ok0

f08:	call	total			; free memory, up to 64 MB
	mov	eax,65535
	cmp	ecx,eax
	jbe	short q1
	mov	ecx,eax
q1:	cmp	esi,eax
	jbe	short q2
	mov	esi,eax
q2:	mov	ax,cx
	mov	dx,si
	or	ax,ax
	jnz	ok0
	mov	bl,0A0h
	jmp	bad

f88:	call	total			; free memory
	mov	bp,sp
	mov	[bp+12],edi		; ecx: the last address
	mov	eax,ecx
	mov	edx,esi
	or	eax,eax
	jnz	ok0
	mov	bl,0A0h
	jmp	back

f09:	movzx	ecx,dx
	jmp	short al0
f89:	mov	ecx,edx
al0:	call	alloc
	mov	dx,0
	jc	bad
	mov	dx,si
	jmp	ok

f0A:	call	find
	jc	bad
	mov	bl,0ABh
	cmp	[si].locks,0
	jne	bad
	call	release
	jmp	ok

f0C:	call	find
	jc	bad
	mov	bl,0ACh
	inc	[si].locks
	jnz	short lk1
	dec	[si].locks
	jmp	bad
lk1:	mov	ecx,[si].base
	shl	ecx,10
	mov	bx,cx
	shr	ecx,16
	mov	dx,cx
	mov	ax,1
	jmp	back

f0D:	call	find
	jc	bad
	mov	bl,0AAh
	cmp	[si].locks,0
	je	bad
	dec	[si].locks
	jmp	ok

f0E:	call	find
	jc	bad
	mov	ecx,[si].len
	cmp	ecx,65535
	jbe	short in2
	mov	cx,65535
in2:	mov	dx,cx
	call	spares
	cmp	cx,255
	jbe	short in3
	mov	cx,255
in3:	mov	bl,cl
	mov	bh,[si].locks
	mov	ax,1
	jmp	back

f8E:	call	find
	jc	bad
	mov	edx,[si].len
	mov	bh,[si].locks
	call	spares
	mov	bp,sp
	mov	[bp+12],cx
	jmp	ok

f0F:	movzx	ecx,bx
	jmp	short re0
f8F:	mov	ecx,ebx
re0:	call	find
	jc	bad
	mov	bl,0ABh
	cmp	[si].locks,0
	jne	bad
	call	resize
	jc	bad
	jmp	ok

;-----------------------------------------------------------------------------
;	find: dx = handle -> si; CY, bl = A2h if it is none

find	proc	near
	push	ax
	push	dx
	mov	si,dx
	mov	ax,dx
	sub	ax,offset table
	jb	short fi9
	xor	dx,dx
	push	bx
	mov	bx,BLEN
	div	bx
	pop	bx
	or	dx,dx
	jnz	short fi9
	cmp	ax,nblk
	jae	short fi9
	cmp	[si].kind,USED
	jne	short fi9
	pop	dx
	pop	ax
	clc
	ret
fi9:	pop	dx
	pop	ax
	mov	bl,0A2h
	stc
	ret
find	endp

spares	proc	near			; cx = handles left
	push	si
	push	bp
	mov	si,offset table
	mov	bp,nblk
	xor	cx,cx
sp1:	cmp	[si].kind,SPARE
	jne	short sp2
	inc	cx
sp2:	add	si,BLEN
	dec	bp
	jnz	sp1
	pop	bp
	pop	si
	ret
spares	endp

;	total: ecx = largest free block, esi = all free, KB; edi = last address

total	proc	near
	push	bx
	push	bp
	push	eax
	mov	bx,offset table
	mov	bp,nblk
	xor	ecx,ecx
	xor	esi,esi
	xor	edi,edi
to1:	cmp	[bx].kind,SPARE
	je	short to3
	mov	eax,[bx].base
	add	eax,[bx].len
	cmp	eax,edi
	jbe	short to2
	mov	edi,eax
to2:	cmp	[bx].kind,FREE
	jne	short to3
	mov	eax,[bx].len
	add	esi,eax
	cmp	eax,ecx
	jbe	short to3
	mov	ecx,eax
to3:	add	bx,BLEN
	dec	bp
	jnz	to1
	shl	edi,10
	dec	edi
	pop	eax
	pop	bp
	pop	bx
	ret
total	endp

entry	proc	near			; di = an unused entry, CY if none
	push	cx
	mov	di,offset table
	mov	cx,nblk
sa1:	cmp	[di].kind,SPARE
	je	short sa2
	add	di,BLEN
	loop	sa1
	stc
	pop	cx
	ret
sa2:	clc
	pop	cx
	ret
entry	endp

;	alloc: ecx = KB -> si = handle; CY, bl = error

alloc	proc	near
	push	eax
	push	di
	push	bp
	or	ecx,ecx
	jz	short an			; an empty block needs only an entry
	xor	si,si
	mov	di,offset table			; the lowest one that is large enough
	mov	bp,nblk
ac1:	cmp	[di].kind,FREE
	jne	short ac3
	cmp	[di].len,ecx
	jb	short ac3
	or	si,si
	jz	short ac2
	mov	eax,[di].base
	cmp	eax,[si].base
	jae	short ac3
ac2:	mov	si,di
ac3:	add	di,BLEN
	dec	bp
	jnz	ac1
	mov	bl,0A0h
	or	si,si
	jz	short ac9
	call	cut
	jc	short ac8
	jmp	short ac5
an:	call	entry
	jc	short ac8
	mov	si,di
	mov	[si].base,0
	mov	[si].len,0
ac5:	mov	[si].kind,USED
	mov	[si].locks,0
	pop	bp
	pop	di
	pop	eax
	clc
	ret
ac8:	mov	bl,0A1h
ac9:	pop	bp
	pop	di
	pop	eax
	stc
	ret
alloc	endp

;	cut: block si keeps ecx KB, the rest becomes a free block; CY if no entry

cut	proc	near
	push	eax
	mov	eax,[si].len
	sub	eax,ecx
	jz	short cu9
	push	di
	call	entry
	jc	short cu8
	mov	[di].kind,FREE
	mov	[di].locks,0
	mov	[di].len,eax
	mov	[si].len,ecx
	mov	eax,[si].base
	add	eax,ecx
	mov	[di].base,eax
	clc
cu8:	pop	di
cu9:	pop	eax
	ret
cut	endp

release	proc	near			; block si is free
	mov	[si].kind,FREE
	cmp	[si].len,0
	jne	short join
	mov	[si].kind,SPARE
release	endp

;	join: makes one block of free neighbors

join	proc	near
	push	eax
	push	bx
	push	cx
	push	di
	push	bp
jo0:	mov	bx,offset table
	mov	cx,nblk
jo1:	cmp	[bx].kind,FREE
	jne	short jo4
	mov	eax,[bx].base
	add	eax,[bx].len
	mov	di,offset table
	mov	bp,nblk
jo2:	cmp	[di].kind,FREE
	jne	short jo3
	cmp	eax,[di].base
	jne	short jo3
	mov	eax,[di].len
	add	[bx].len,eax
	mov	[di].kind,SPARE
	jmp	jo0
jo3:	add	di,BLEN
	dec	bp
	jnz	jo2
jo4:	add	bx,BLEN
	loop	jo1
	pop	bp
	pop	di
	pop	cx
	pop	bx
	pop	eax
	ret
join	endp

;	resize: block si gets ecx KB; CY, bl = error

resize	proc	near
	push	eax
	push	edx
	push	edi
	push	bp
	cmp	[si].len,0
	jne	short rz1
	or	ecx,ecx
	jz	rz8
	jmp	short rz5			; it was empty: take a new one
rz1:	cmp	ecx,[si].len
	ja	short rz2
	call	cut				; smaller
	mov	bl,0A1h
	jc	rz9
	call	join
	or	ecx,ecx
	jnz	rz8
	mov	[si].base,0
	jmp	rz8
rz2:	mov	eax,[si].base			; larger: is the memory after it free?
	add	eax,[si].len
	mov	di,offset table
	mov	bp,nblk
rz3:	cmp	[di].kind,FREE
	jne	short rz4
	cmp	eax,[di].base
	jne	short rz4
	mov	edx,[di].len
	add	edx,[si].len
	cmp	edx,ecx
	jb	short rz5
	mov	edx,ecx				; take a part of it
	sub	edx,[si].len
	mov	[si].len,ecx
	add	[di].base,edx
	sub	[di].len,edx
	jnz	short rz8
	mov	[di].kind,SPARE
	jmp	short rz8
rz4:	add	di,BLEN
	dec	bp
	jnz	rz3
rz5:	mov	di,si				; move it to another place
	call	alloc				; si = new block
	jc	short rz9
	mov	eax,[si].base			; both entries trade places,
	xchg	eax,[di].base			; so that the handle stays the same
	mov	[si].base,eax
	mov	edx,[di].len
	mov	[di].len,ecx
	mov	[si].len,edx
	push	si
	push	ecx
	mov	ecx,edx
	shl	ecx,10
	mov	esi,eax
	shl	esi,10
	mov	eax,[di].base
	shl	eax,10
	xchg	eax,edi
	call	copy
	xchg	eax,edi
	pop	ecx
	pop	si
	jnc	short rz7
	mov	eax,[si].base			; it could not be copied: undo
	xchg	eax,[di].base
	mov	[si].base,eax
	mov	eax,[si].len
	xchg	eax,[di].len
	mov	[si].len,eax
	call	release
	mov	bl,8Eh
	stc
	jmp	short rz9
rz7:	call	release
rz8:	clc
rz9:	pop	bp
	pop	edi
	pop	edx
	pop	eax
	ret
resize	endp

;-----------------------------------------------------------------------------
;	Function 0Bh: es:si -> bytes, from handle, from offset, to handle, to offset

f0B:	push	eax
	push	edx
	push	bx
	mov	ecx,es:[si]
	or	ecx,ecx
	jz	short mv8
	mov	bl,0A7h
	test	cl,1
	jnz	short mv9
	mov	bh,0A3h
	mov	dx,es:[si+4]
	mov	eax,es:[si+6]
	call	linear
	jc	short mv9
	push	eax
	mov	bh,0A5h
	mov	dx,es:[si+10]
	mov	eax,es:[si+12]
	call	linear
	mov	edi,eax
	pop	esi
	jc	short mv9
	call	copy
	mov	bl,8Eh
	jc	short mv9
mv8:	pop	bx
	pop	edx
	pop	eax
	jmp	ok
mv9:	mov	al,bl
	pop	bx
	mov	bl,al
	pop	edx
	pop	eax
	jmp	bad

;	linear: dx = handle, eax = offset, ecx = bytes -> eax = address
;	CY, bl = bh (bad handle) or bh+1 (bad offset)

linear	proc	near
	or	dx,dx
	jnz	short li1
	mov	edx,eax				; segment:offset
	shr	edx,16
	shl	edx,4
	movzx	eax,ax
	add	eax,edx
	clc
	ret
li1:	push	si
	call	find
	mov	bl,bh
	jc	short li9
	inc	bl
	mov	edx,eax				; last byte + 1, in KB
	add	edx,ecx
	jc	short li9
	add	edx,1023
	jc	short li9
	shr	edx,10
	cmp	[si].len,edx
	jb	short li9
	mov	edx,[si].base
	shl	edx,10
	add	eax,edx
	clc
li9:	pop	si
	ret
linear	endp

;	copy: ecx bytes from address esi to address edi; CY if it failed

copy	proc	near
	push	eax
	push	edx
	push	ecx
	push	esi
	push	edi
	smsw	ax
	test	al,1
	jnz	short slow
	call	a20get
	pushf
	jc	short co2
	mov	al,1
	call	a20put
co2:	mov	edx,4096			; interrupts come in between
	cmp	edx,ecx
	jbe	short co3
	mov	edx,ecx
co3:	sub	ecx,edx
	push	ecx
	mov	cx,dx
	call	big
	pop	ecx
	or	ecx,ecx
	jnz	co2
	popf					; A20 as it was
	jc	short co8
	mov	al,0
	call	a20put
co8:	clc
	jmp	short co9

slow:	lea	eax,[esi+ecx-1]			; EMM386: only it can do that, by INT 15h,
	lea	edx,[edi+ecx-1]			; and only below 16 MB
	or	eax,edx
	shr	eax,24
	stc
	jnz	short co9
sl0:	mov	edx,8000h
	cmp	edx,ecx
	jbe	short sl1
	mov	edx,ecx
sl1:	sub	ecx,edx
	push	ecx
	push	es
	push	esi
	push	edi
	pushf
	cli
	mov	eax,esi
	mov	si,offset g_from
	call	setbase
	mov	eax,edi
	mov	si,offset g_to
	call	setbase
	push	cs
	pop	es
	mov	si,offset gdt87
	mov	cx,dx
	shr	cx,1
	mov	ah,87h
	int	15h
	mov	ax,0
	adc	al,ah
	popf
	pop	edi
	pop	esi
	pop	es
	pop	ecx
	cmp	al,1
	cmc
	jc	short co9
	add	esi,edx
	add	edi,edx
	or	ecx,ecx
	jnz	sl0
co9:	pop	edi
	pop	esi
	pop	ecx
	pop	edx
	pop	eax
	ret
copy	endp

setbase	proc	near
	mov	[si+2],ax
	shr	eax,16
	mov	[si+4],al
	mov	[si+7],ah
	ret
setbase	endp

;	big: cx bytes from esi to edi, in real mode with segments of 4 GB

big	proc	near
	push	ds
	push	es
	pushf
	cli
	lgdt	fword ptr cs:gdtr
	mov	eax,cr0
	or	al,1
	mov	cr0,eax
	jmp	short $+2
	mov	bx,8
	mov	ds,bx
	mov	es,bx
	and	al,0FEh
	mov	cr0,eax
	jmp	short $+2
	xor	bx,bx
	mov	ds,bx
	mov	es,bx
	movzx	ecx,cx
	mov	ebp,ecx
	shr	ecx,2
	db	67h			; esi, edi and ecx count
	rep	movsd
	mov	ecx,ebp
	and	cx,2
	shr	cx,1
	db	67h
	rep	movsw
	popf
	pop	es
	pop	ds
	ret
big	endp

	even
table	db	MAXBLK*BLEN dup (0)

;=============================================================================
;	From here on only for starting. The first part must run on any PC.

mem	db	20 dup (0)
nfound	dw	0

m_name	db	13,10,'HIMEM: MS-DOS 4.0 extended memory manager (XMS 3.0)',13,10,'$'
m_cpu	db	'Not loaded: this needs a 386 or newer processor.',13,10,'$'
m_two	db	'Not loaded: there is already another memory manager.',13,10,'$'
m_v86	db	'Not loaded: put this line before EMM386.SYS in CONFIG.SYS.',13,10,'$'
m_none	db	'Not loaded: this computer has no extended memory.',13,10,'$'
m_opt	db	'HIMEM does not know this option: $'
m_kb	db	' KB of extended memory$'
m_hma	db	', high memory area$'
m_i15	db	', $'
m_i15b	db	' KB for INT 15h$'
m_end	db	'.',13,10,'$'
o_hma	db	'HMAMIN=',0
o_num	db	'NUMHANDLES=',0
o_i15	db	'INT15=',0

init:	push	ax
	push	bx
	push	cx
	push	dx
	push	si
	push	di
	push	bp
	push	ds
	push	es
	push	cs
	pop	ds
	cld
	mov	dx,offset m_name
	mov	ah,9
	int	21h
	pushf				; 8086: the top 4 flags are always 1
	xor	ax,ax			; 286: always 0
	push	ax
	popf
	pushf
	pop	ax
	and	ax,0F000h
	cmp	ax,0F000h
	je	short i286
	mov	ax,7000h
	push	ax
	popf
	pushf
	pop	ax
	and	ax,7000h
i286:	popf
	mov	dx,offset m_cpu
	cmp	ax,0F000h
	je	short ino
	or	ax,ax
	jz	short ino
	mov	ax,4300h
	int	2Fh
	mov	dx,offset m_two
	cmp	al,80h
	je	short ino
	smsw	ax
	mov	dx,offset m_v86
	test	al,1
	jnz	short ino
	pushad
	call	options
	call	findmem
	popad
	mov	dx,offset m_none
	cmp	nfound,0
	jne	short iyes
ino:	mov	ah,9
	int	21h
	les	bx,packet
	mov	word ptr es:[bx+14],0	; nothing stays
	mov	word ptr es:[bx+16],cs
	mov	word ptr es:[bx+3],8100h
	jmp	iend

iyes:	pushad
	mov	tabptr+2,cs
	xor	eax,eax
	mov	ax,cs
	shl	eax,4
	movzx	edx,word ptr gdtofs
	add	eax,edx
	mov	gdtbase,eax
	mov	ax,3515h
	int	21h
	mov	word ptr old15,bx
	mov	word ptr old15+2,es
	mov	ax,352Fh
	int	21h
	mov	word ptr old2F,bx
	mov	word ptr old2F+2,es
	call	a20find
	mov	dx,offset new15
	mov	ax,2515h
	int	21h
	mov	dx,offset new2F
	mov	ax,252Fh
	int	21h

	call	total
	mov	eax,esi
	cmp	hma,0
	je	short iy1
	add	eax,64
iy1:	call	number
	mov	dx,offset m_kb
	call	say
	cmp	hma,0
	je	short iy2
	mov	dx,offset m_hma
	call	say
iy2:	cmp	int15kb,0
	je	short iy3
	mov	dx,offset m_i15
	call	say
	movzx	eax,int15kb
	call	number
	mov	dx,offset m_i15b
	call	say
iy3:	mov	dx,offset m_end
	call	say

	mov	ax,nblk
	mov	bx,BLEN
	mul	bx
	add	ax,offset table
	les	bx,packet
	mov	es:[bx+14],ax
	mov	word ptr es:[bx+16],cs
	mov	word ptr es:[bx+3],0100h
	popad
iend:	pop	es
	pop	ds
	pop	bp
	pop	di
	pop	si
	pop	dx
	pop	cx
	pop	bx
	pop	ax
	retf

gdtofs	dw	offset gdt

say:	mov	ah,9
	int	21h
	ret

number	proc	near			; eax, decimal
	mov	ebx,10
	xor	cx,cx
nu1:	xor	edx,edx
	div	ebx
	push	dx
	inc	cx
	or	eax,eax
	jnz	nu1
nu2:	pop	dx
	add	dl,'0'
	mov	ah,2
	int	21h
	loop	nu2
	ret
number	endp

;	options: the text after DEVICE=

options	proc	near
	push	ds
	lds	bx,packet
	lds	si,[bx+18]
op1:	call	letter			; past the name of the driver
	jc	op9
	cmp	al,'/'
	jne	op1
op2:	mov	bx,si			; bx -> after the /
	mov	di,offset o_hma
	call	match
	je	short oh
	mov	di,offset o_num
	call	match
	je	short on
	mov	di,offset o_i15
	call	match
	je	short oi
	push	ds			; unknown
	push	cs
	pop	ds
	mov	dx,offset m_opt
	call	say
	pop	ds
	mov	dl,'/'
op3:	mov	ah,2
	int	21h
	call	letter
	jc	short op4
	mov	dl,al
	cmp	al,' '
	jne	op3
op4:	dec	si
	mov	dl,13
	int	21h
	mov	dl,10
	mov	ah,2
	int	21h
	jmp	op1

oh:	call	value			; KB
	cmp	ax,63
	jbe	short oh1
	mov	ax,63
oh1:	shl	ax,10
	mov	cs:hmamin,ax
	jmp	op1
on:	call	value
	cmp	ax,1
	jae	short on1
	mov	ax,1
on1:	cmp	ax,MAXBLK
	jbe	short on2
	mov	ax,MAXBLK
on2:	mov	cs:nblk,ax
	jmp	op1
oi:	call	value
	mov	cs:int15kb,ax
	jmp	op1
op9:	pop	ds
	ret
options	endp

letter	proc	near			; al = next, capital; CY at the end
	lodsb
	cmp	al,13
	je	short le9
	cmp	al,10
	je	short le9
	cmp	al,0
	je	short le9
	cmp	al,'a'
	jb	short le1
	cmp	al,'z'
	ja	short le1
	sub	al,20h
le1:	clc
	ret
le9:	dec	si
	stc
	ret
letter	endp

match	proc	near			; Z: the text at bx is cs:di
	mov	si,bx
ma1:	mov	ah,cs:[di]
	or	ah,ah
	jz	short ma9
	inc	di
	call	letter
	jc	short ma8
	cmp	al,ah
	je	ma1
ma8:	mov	si,bx
	or	sp,sp
ma9:	ret
match	endp

value	proc	near			; ax = number at si
	push	bx
	push	dx
	xor	bx,bx
va1:	call	letter
	jc	short va3
	sub	al,'0'
	cmp	al,9
	ja	short va2
	cbw
	xchg	ax,bx
	mov	dx,10
	mul	dx
	add	bx,ax
	jmp	va1
va2:	dec	si
va3:	mov	ax,bx
	pop	dx
	pop	bx
	ret
value	endp

;	findmem: fills the table with the memory above 1 MB

findmem	proc	near
	mov	si,offset table
	mov	cx,nblk
fm0:	mov	[si].kind,SPARE
	add	si,BLEN
	loop	fm0

	xor	ebx,ebx			; the map of a newer BIOS
fm1:	push	cs
	pop	es
	mov	di,offset mem
	mov	eax,0E820h
	mov	ecx,20
	mov	edx,'SMAP'
	int	15h
	push	cs
	pop	ds
	jc	short fm3
	cmp	eax,'SMAP'
	jne	short fm3
	cmp	dword ptr mem+16,1	; memory
	jne	short fm2
	cmp	dword ptr mem+4,0	; above 4 GB
	jne	short fm2
	mov	esi,dword ptr mem
	mov	edi,esi
	add	edi,dword ptr mem+8
	jc	short fm1a
	cmp	dword ptr mem+12,0
	je	short fm1b
fm1a:	mov	edi,0FFFFFC00h
fm1b:	call	region
fm2:	or	ebx,ebx
	jnz	fm1
	cmp	nfound,0
	jne	short fm9

fm3:	cmp	nfound,0
	jne	short fm9
	xor	cx,cx			; an older one
	xor	dx,dx
	mov	ax,0E801h
	int	15h
	jc	short fm5
	mov	di,cx
	or	di,dx
	jnz	short fm4
	mov	cx,ax
	mov	dx,bx
fm4:	or	cx,cx
	jz	short fm5
	movzx	edi,cx			; KB from 1 MB, 64 KB from 16 MB
	shl	edi,10
	mov	esi,100000h
	add	edi,esi
	push	dx
	call	region
	pop	dx
	movzx	edi,dx
	shl	edi,16
	mov	esi,1000000h
	add	edi,esi
	call	region
	jmp	short fm9

fm5:	mov	ah,88h			; the oldest way
	int	15h
	jc	short fm9
	or	ax,ax
	jz	short fm9
	movzx	edi,ax
	shl	edi,10
	mov	esi,100000h
	add	edi,esi
	call	region
fm9:	jmp	join
findmem	endp

;	region: memory from address esi to edi

region	proc	near
	push	ebx
	mov	eax,100000h
	cmp	esi,eax
	ja	short rg1
	mov	esi,eax
rg1:	add	esi,1023
	jc	short rg9
	shr	esi,10
	shr	edi,10
	sub	edi,esi			; KB
	jbe	short rg9
	cmp	esi,1024
	jne	short rg4
	mov	ax,int15kb		; at 1 MB: for INT 15h, or the HMA
	or	ax,ax
	jz	short rg2
	movzx	eax,ax
	cmp	eax,edi
	jbe	short rg3
	mov	eax,edi
	mov	int15kb,ax
	jmp	short rg3
rg2:	cmp	edi,64
	jb	short rg4
	mov	hma,1
	mov	eax,64
rg3:	add	esi,eax
	sub	edi,eax
	inc	nfound
	or	edi,edi
	jz	short rg9
rg4:	mov	ebx,edi
	call	entry
	jc	short rg9
	mov	[di].kind,FREE
	mov	[di].locks,0
	mov	[di].base,esi
	mov	[di].len,ebx
	inc	nfound
rg9:	pop	ebx
	ret
region	endp

;	a20find: which way switches A20?

a20find	proc	near
	mov	ax,0EF00h		; UEFI (see UEFI\UEFI.TXT): it is always
	xor	bx,bx			; on, and the ports belong to others
	int	15h
	jc	short af0
	cmp	bx,'UE'
	je	short af9
af0:	call	a20get			; how it was
	sbb	al,al
	neg	al
	mov	bh,al
	mov	bl,3			; first ask the BIOS, then port 92h,
af1:	mov	a20way,bl		; then the keyboard controller
	mov	al,1
	call	a20put
	jc	short af2
	mov	al,0
	call	a20put
	jc	short af2
	jmp	short af9		; off, as MS-DOS likes it
af2:	mov	bl,1
	cmp	a20way,3
	je	af1
	inc	bl
	cmp	a20way,1
	je	af1
	mov	a20way,0		; none works
	mov	al,1
	call	a20put
	jnc	short af9
	mov	hma,0			; always off: no HMA. Copying still
af9:	ret				; works in every other megabyte only,
a20find	endp				; so nobody builds such computers.

code	ends
	end
