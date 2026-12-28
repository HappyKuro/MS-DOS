	page	,132
	title	MOUSE - mouse driver (INT 33h)

;	MOUSE		loads the driver
;	MOUSE OFF	takes it out of memory
;
;	Works with a PS/2 mouse through the BIOS (INT 15h, AH=C2h) and with a
;	Microsoft mouse at COM1 or COM2. On a PC that starts with UEFI, the
;	BIOS calls come from BOOTX64.EFI, so any mouse the firmware knows will
;	do; there the pointer is drawn with INT 10h, because there is no screen
;	memory (see UEFI\UEFI.TXT).
;
;	Runs on any PC with MS-DOS 2.0 or later.

VERSION	equ	0800h

BIOSDATA segment at 40h
	org	49h
b_mode	db	?
b_cols	dw	?
b_psize	dw	?			; bytes of a screen page
b_start	dw	?			; where the current one starts
	org	62h
b_page	db	?
	org	6Ch
b_ticks	dw	?
	org	84h
b_rows	db	?			; rows - 1, EGA and later
BIOSDATA ends

code	segment
	assume	cs:code,ds:code,es:nothing,ss:nothing
	org	100h
start:	jmp	init

;	What functions 16h and 17h save and restore

state	label	byte
x	dw	320			; position, in units of the driver
y	dw	100
xrest	dw	0			; movement not yet enough for a unit
yrest	dw	0
xmin	dw	0
xmax	dw	639
ymin	dw	0
ymax	dw	199
buttons	dw	0
count	dw	18 dup (0)		; 3 buttons: presses, x, y; releases, x, y
xmick	dw	0			; for function 0Bh
ymick	dw	0
evmask	dw	0			; events the program wants
handler	dd	0
hidden	dw	-1			; 0: the pointer is visible
t_and	dw	77FFh			; text pointer
t_xor	dw	7700h
t_hard	db	0			; it is the cursor of the screen
scrpage	db	0
xratio	dw	8			; mickeys for 8 units
yratio	dw	16
xsens	dw	50
ysens	dw	50
fast	dw	64			; from here on twice as far
region	db	0			; no pointer in this area
rx1	dw	0
ry1	dw	0
rx2	dw	0
ry2	dw	0
hotx	dw	0
hoty	dw	0
g_and	dw	16 dup (0)
g_xor	dw	16 dup (0)
stateend label	byte

arrow	dw	3FFFh,1FFFh,0FFFh,07FFh,03FFh,01FFh,00FFh,007Fh
	dw	003Fh,001Fh,01FFh,10FFh,30FFh,0F87Fh,0F87Fh,0FC3Fh
	dw	0000h,4000h,6000h,7000h,7800h,7C00h,7E00h,7F00h
	dw	7F80h,7FC0h,7C00h,4600h,0600h,0300h,0300h,0180h

old10	dd	0
old33	dd	0
oldirq	dd	0
on	db	1			; 0 after function 1Fh
uefi	db	0
vga	db	0
port	dw	0			; serial: 3F8h or 2F8h, PS/2: 0
irq	db	0
sercnt	db	0
ser1	db	0
ser2	db	0
inuser	db	0			; the program's event routine is running

kind	db	0			; of screen: 0 no pointer, 1 text,
TEXT	equ	1			; 2 sixteen colors, 3 256 colors,
PLANAR	equ	2			; 4 CGA 2 colors, 5 CGA 4 colors
BYTES	equ	3
CGA2	equ	4
CGA4	equ	5
xshift	db	0			; screen dots are half as many
xsize	dw	640			; size in units
ysize	dw	200
xcell	dw	0FFF8h			; text: a character is 8 units wide
rowlen	dw	80			; bytes
vseg	dw	0B800h

drawn	db	0			; the pointer is on the screen
d_ofs	dw	0			; text: where, and what was there
d_old	dw	0
d_col	dw	0			; graphics: first byte, may be negative
d_row	dw	0
d_rows	dw	0
regs	db	8 dup (0)
amask	db	5 dup (0)
xmask	db	5 dup (0)
under	db	256 dup (0)		; the screen under the pointer

;-----------------------------------------------------------------------------
;	What kind of screen is it?

newmode	proc	near
	push	ax
	push	bx
	push	es
	mov	ax,40h
	mov	es,ax
	assume	es:BIOSDATA
	mov	al,b_page
	mov	scrpage,al
	mov	al,b_mode
	and	al,7Fh
	mov	bx,b_cols
	mov	rowlen,bx
	mov	xshift,0
	mov	xcell,-1
	mov	xsize,640
	mov	ysize,200
	mov	vseg,0B800h
	cmp	al,3
	jbe	nmtext
	cmp	al,7
	jne	nm1
	mov	vseg,0B000h
nmtext:	mov	kind,TEXT
	mov	xcell,0FFF8h
	cmp	bx,40
	ja	nmt1
	mov	xcell,0FFF0h
nmt1:	cmp	vga,0
	jne	nmt2
	jmp	nm9
nmt2:
	mov	al,b_rows		; 25, 43 or 50 rows
	xor	ah,ah
	inc	ax
	cmp	ax,25
	jb	nm9
	shl	ax,1
	shl	ax,1
	shl	ax,1
	mov	ysize,ax
	jmp	short nm9
nm1:	mov	rowlen,80
	cmp	al,6
	ja	nm3
	mov	kind,CGA2
	je	nm9
	mov	kind,CGA4
	inc	xshift
	jmp	short nm9
nm3:	mov	vseg,0A000h
	mov	kind,PLANAR
	cmp	al,0Dh
	jb	nm8
	jne	nm4
	mov	rowlen,40
	inc	xshift
	jmp	short nm9
nm4:	cmp	al,0Eh
	je	nm9
	mov	ysize,350
	cmp	al,10h
	jbe	nm9
	mov	ysize,480
	cmp	al,12h
	jbe	nm9
	mov	ysize,200
	mov	kind,BYTES
	mov	rowlen,320
	inc	xshift
	cmp	al,13h
	je	nm9
	mov	xshift,0
nm8:	mov	kind,0			; unknown: it works, but is invisible
nm9:	pop	es
	assume	es:nothing
	pop	bx
	pop	ax
	ret
newmode	endp

;-----------------------------------------------------------------------------
;	The pointer. Interrupts are off, so that it can't move meanwhile.

show	proc	near
	cmp	drawn,0
	jne	sh9
	cmp	hidden,0
	jne	sh9
	cmp	on,0
	je	sh9
	cmp	region,0
	je	sh1
	push	ax			; in the forbidden area?
	mov	ax,x
	cmp	ax,rx1
	jl	sh0
	cmp	ax,rx2
	jg	sh0
	mov	ax,y
	cmp	ax,ry1
	jl	sh0
	cmp	ax,ry2
	jg	sh0
	pop	ax
	ret
sh0:	pop	ax
sh1:	push	ax
	push	bx
	push	cx
	push	dx
	push	si
	push	di
	push	bp
	push	es
	cld
	cmp	kind,TEXT
	jb	sh8
	je	sh2
	call	gshow
	jmp	short sh8
sh2:	call	tshow
sh8:	pop	es
	pop	bp
	pop	di
	pop	si
	pop	dx
	pop	cx
	pop	bx
	pop	ax
sh9:	ret
show	endp

hide	proc	near
	cmp	drawn,0
	je	sh9
	push	ax
	push	bx
	push	cx
	push	dx
	push	si
	push	di
	push	bp
	push	es
	cld
	mov	drawn,0
	cmp	kind,TEXT
	jb	sh8
	je	hi2
	call	ghide
	jmp	sh8
hi2:	call	thide
	jmp	sh8
hide	endp

;	text

tcell	proc	near			; dh, dl = row, column
	mov	ax,y
	mov	cl,3
	shr	ax,cl
	mov	dh,al
	mov	ax,x
	shr	ax,cl
	cmp	xcell,0FFF0h
	jne	tc1
	shr	ax,1
tc1:	mov	dl,al
	ret
tcell	endp

tshow	proc	near
	call	tcell
	mov	drawn,1
	cmp	t_hard,0
	je	ts1
	mov	bh,scrpage
	mov	ah,2
	call	video
	ret
ts1:	cmp	uefi,0
	jne	ts5
	mov	al,dh			; straight into the screen memory
	mul	byte ptr rowlen
	xor	dh,dh
	add	ax,dx
	shl	ax,1
	mov	di,ax
	call	pageofs
	add	di,ax
	mov	d_ofs,di
	mov	es,vseg
	mov	ax,es:[di]
	mov	d_old,ax
	and	ax,t_and
	xor	ax,t_xor
	mov	es:[di],ax
	ret
ts5:	mov	d_ofs,dx		; with INT 10h; the cursor must not move
	mov	bh,scrpage
	mov	ah,3
	call	video
	push	dx
	mov	dx,d_ofs
	mov	ah,2
	call	video
	mov	ah,8
	call	video
	mov	d_old,ax
	and	ax,t_and
	xor	ax,t_xor
	call	tput
	pop	dx
	mov	ah,2
	jmp	video
tshow	endp

thide	proc	near
	cmp	t_hard,0
	jne	th9
	cmp	uefi,0
	jne	th5
	mov	es,vseg
	mov	di,d_ofs
	mov	ax,es:[di]		; did the program write something here?
	mov	bx,d_old
	and	bx,t_and
	xor	bx,t_xor
	cmp	ax,bx
	jne	th9			; then it stays
	mov	ax,d_old
	mov	es:[di],ax
th9:	ret
th5:	mov	bh,scrpage
	mov	ah,3
	call	video
	push	dx
	mov	dx,d_ofs
	mov	ah,2
	call	video
	mov	ah,8
	call	video
	mov	bx,d_old
	and	bx,t_and
	xor	bx,t_xor
	cmp	ax,bx
	jne	th6
	mov	ax,d_old
	call	tput
th6:	pop	dx
	mov	bh,scrpage
	mov	ah,2
	jmp	video
thide	endp

tput	proc	near			; character al, color ah at the cursor
	mov	bl,ah
	mov	bh,scrpage
	mov	cx,1
	mov	ah,9
	jmp	short video
tput	endp

video	proc	near			; the BIOS, not our own INT 10h
	pushf
	cli
	call	dword ptr old10
	cli
	ret
video	endp

pageofs	proc	near			; ax = start of the page
	push	dx
	push	es
	mov	ax,40h
	mov	es,ax
	assume	es:BIOSDATA
	mov	al,scrpage
	xor	ah,ah
	mul	b_psize
	pop	es
	assume	es:nothing
	pop	dx
	ret
pageofs	endp

;	graphics

gshow	proc	near
	mov	drawn,1
	mov	ax,x
	mov	cl,xshift
	shr	ax,cl
	sub	ax,hotx
	mov	bx,ax			; bx = left dot, may be negative
	mov	ax,y
	sub	ax,hoty
	mov	d_row,ax
	mov	d_rows,16
	mov	di,offset under
	cmp	kind,BYTES
	jne	gs1
	mov	d_col,bx
	jmp	gs20
gs1:	cmp	kind,CGA4
	jne	gs2
	shl	bx,1			; 2 bits a dot
gs2:	mov	ax,bx
	and	ax,7
	mov	bp,ax			; bp = bits to shift
	mov	cl,3
	sar	bx,cl
	mov	d_col,bx
	call	pbegin
	xor	si,si
gs3:	call	masks			; row si of the pointer
	call	gaddr			; es:bx = its first byte
	jc	gs9
	mov	ah,0
gs4:	call	plane
	push	si
	push	bx
	xor	si,si
	mov	dx,d_col
	call	gwidth
gs5:	cmp	dx,0
	jl	gs6
	cmp	dx,rowlen
	jge	gs6
	mov	al,es:[bx]
	mov	[di],al
	and	al,amask[si]
	xor	al,xmask[si]
	mov	es:[bx],al
gs6:	inc	di
	inc	bx
	inc	dx
	inc	si
	loop	gs5
	pop	bx
	pop	si
	inc	ah
	cmp	kind,PLANAR
	jne	gs9
	cmp	ah,4
	jb	gs4
gs9:	inc	si
	cmp	si,16
	jb	gs3
	jmp	pend

gs20:	xor	si,si			; one byte a dot
gs21:	call	gaddr
	jc	gs29
	push	si
	shl	si,1
	mov	ax,g_and[si]
	mov	bp,g_xor[si]
	pop	si
	mov	dx,d_col
	mov	cx,16
gs22:	cmp	dx,0
	jl	gs26
	cmp	dx,320
	jge	gs26
	push	cx
	mov	cl,es:[bx]
	mov	[di],cl
	test	ax,8000h
	jnz	gs23
	xor	cl,cl
gs23:	test	bp,8000h
	jz	gs24
	xor	cl,0Fh
gs24:	mov	es:[bx],cl
	pop	cx
gs26:	shl	ax,1
	shl	bp,1
	inc	di
	inc	bx
	inc	dx
	loop	gs22
gs29:	inc	si
	cmp	si,16
	jb	gs21
	ret
gshow	endp

ghide	proc	near
	mov	di,offset under
	xor	si,si
	cmp	kind,BYTES
	je	gh20
	call	pbegin
gh3:	call	gaddr
	jc	gh9
	mov	ah,0
gh4:	call	plane
	push	bx
	mov	dx,d_col
	call	gwidth
gh5:	cmp	dx,0
	jl	gh6
	cmp	dx,rowlen
	jge	gh6
	mov	al,[di]
	mov	es:[bx],al
gh6:	inc	di
	inc	bx
	inc	dx
	loop	gh5
	pop	bx
	inc	ah
	cmp	kind,PLANAR
	jne	gh9
	cmp	ah,4
	jb	gh4
gh9:	inc	si
	cmp	si,16
	jb	gh3
	jmp	pend
gh20:	call	gaddr
	jc	gh29
	mov	dx,d_col
	mov	cx,16
gh22:	cmp	dx,0
	jl	gh26
	cmp	dx,320
	jge	gh26
	mov	al,[di]
	mov	es:[bx],al
gh26:	inc	di
	inc	bx
	inc	dx
	loop	gh22
gh29:	inc	si
	cmp	si,16
	jb	gh20
	ret
ghide	endp

gwidth	proc	near			; cx = bytes of a pointer row
	mov	cx,3
	cmp	kind,CGA4
	jne	gw1
	mov	cl,5
gw1:	ret
gwidth	endp

;	gaddr: es:bx = byte d_col of screen row d_row+si; CY if there is none

gaddr	proc	near
	push	ax
	push	dx
	mov	es,vseg
	mov	ax,d_row
	add	ax,si
	js	ga9
	cmp	ax,ysize
	jae	ga9
	cmp	kind,CGA2
	jb	ga1
	xor	bx,bx			; CGA: odd rows are 8 KB further
	shr	ax,1
	jnc	ga0
	mov	bx,2000h
ga0:	mul	rowlen
	add	bx,ax
	jmp	short ga2
ga1:	mul	rowlen
	mov	bx,ax
	call	pageofs
	add	bx,ax
ga2:	add	bx,d_col
	clc
	jmp	short ga8
ga9:	stc
ga8:	pop	dx
	pop	ax
	ret
gaddr	endp

;	masks: amask and xmask for row si of the pointer, bp bits to the right

masks	proc	near
	push	bx
	push	si
	shl	si,1
	mov	ax,g_and[si]
	mov	bx,g_xor[si]
	cmp	kind,CGA4
	je	ms4
	mov	word ptr amask+3,0FFFFh
	mov	word ptr xmask+3,0
	mov	amask,ah
	mov	amask+1,al
	mov	amask+2,0FFh
	mov	xmask,bh
	mov	xmask+1,bl
	mov	xmask+2,0
	jmp	short ms5
ms4:	xor	si,si			; every bit twice
	call	twice
	mov	ax,bx
	mov	si,xmask-amask
	call	twice
	mov	amask+4,0FFh
	mov	xmask+4,0
ms5:	mov	cx,bp
	jcxz	ms9
ms6:	stc
	rcr	amask,1
	rcr	amask+1,1
	rcr	amask+2,1
	rcr	amask+3,1
	rcr	amask+4,1
	shr	xmask,1
	rcr	xmask+1,1
	rcr	xmask+2,1
	rcr	xmask+3,1
	rcr	xmask+4,1
	loop	ms6
ms9:	pop	si
	pop	bx
	ret
masks	endp

twice	proc	near			; ax -> 4 bytes at amask[si]
	mov	dx,4
tw1:	mov	cx,4
tw2:	shl	ax,1
	pushf
	rcl	amask[si],1
	popf
	rcl	amask[si],1
	loop	tw2
	inc	si
	dec	dx
	jnz	tw1
	ret
twice	endp

;	The registers of an EGA or VGA. The program may be using them, so they
;	are put back. An EGA can't tell them: it gets what its BIOS sets.

pbegin	proc	near
	cmp	kind,PLANAR
	jne	pb9
	push	bx
	push	di
	mov	di,offset regs
	mov	dx,3CEh
	in	al,dx
	mov	regs+6,al
	mov	dx,3C4h
	in	al,dx
	mov	regs+7,al
	mov	al,2
	out	dx,al
	inc	dx
	in	al,dx
	mov	regs+5,al
	mov	dx,3CEh
	xor	bx,bx
pb1:	mov	al,gclist[bx]
	out	dx,al
	inc	dx
	in	al,dx
	mov	[di+bx],al
	dec	dx
	inc	bx
	cmp	bx,5
	jb	pb1
	cmp	vga,2
	je	pb2
	mov	word ptr regs,0		; EGA
	mov	word ptr regs+2,0
	mov	word ptr regs+4,0FFFh
	mov	word ptr regs+6,0
pb2:	mov	ax,0001h		; no set/reset
	out	dx,ax
	mov	ax,0003h		; no rotation or logic
	out	dx,ax
	mov	al,regs+3
	and	al,0FCh			; write mode 0
	and	al,0F7h			; read mode 0
	mov	ah,al
	mov	al,5
	out	dx,ax
	mov	ax,0FF08h		; all bits
	out	dx,ax
	pop	di
	pop	bx
pb9:	ret
pbegin	endp

gclist	db	1,3,4,5,8

pend	proc	near
	cmp	kind,PLANAR
	jne	pn9
	xor	bx,bx
	mov	dx,3CEh
pn1:	mov	al,gclist[bx]
	mov	ah,regs[bx]
	out	dx,ax
	inc	bx
	cmp	bx,5
	jb	pn1
	mov	al,regs+6
	out	dx,al
	mov	dx,3C4h
	mov	al,2
	mov	ah,regs+5
	out	dx,ax
	mov	al,regs+7
	out	dx,al
pn9:	ret
pend	endp

plane	proc	near			; read and write plane ah
	cmp	kind,PLANAR
	jne	pl9
	push	ax
	push	cx
	push	dx
	mov	al,4
	mov	dx,3CEh
	out	dx,ax
	mov	cl,ah
	mov	ax,0102h
	shl	ah,cl
	mov	dx,3C4h
	out	dx,ax
	pop	dx
	pop	cx
	pop	ax
pl9:	ret
plane	endp

;-----------------------------------------------------------------------------
;	The mouse moved ax to the right and cx down (mickeys), or a button in
;	bx changed: bit 0 left, 1 right, 2 middle

moved	proc	near
	cmp	on,0
	jne	mo0
	ret
mo0:	xor	bp,bp			; bp = events
	mov	dx,ax
	or	dx,cx
	jz	mo5
	inc	bp
	add	xmick,ax
	add	ymick,cx
	push	bx
	push	cx
	mov	bx,xsens
	call	scale
	mov	cx,xratio
	mov	si,offset xrest
	call	units
	add	ax,x
	mov	cx,xmin
	mov	dx,xmax
	call	limit
	mov	di,ax
	pop	ax
	mov	bx,ysens
	call	scale
	mov	cx,yratio
	mov	si,offset yrest
	call	units
	add	ax,y
	mov	cx,ymin
	mov	dx,ymax
	call	limit
	pop	bx
	cmp	ax,y
	jne	mo3
	cmp	di,x
	je	mo5
mo3:	call	place			; to di, ax
mo5:	mov	dx,bx			; buttons
	xor	dx,buttons
	mov	buttons,bx
	mov	si,offset count
	mov	cx,3
	mov	ax,2			; event bit of a press
mo6:	shr	dx,1
	jnc	mo8
	push	si
	push	ax
	shr	bx,1
	jc	mo7
	add	si,6			; released
	shl	ax,1
mo7:	or	bp,ax
	inc	word ptr [si]
	mov	ax,x
	and	ax,xcell
	mov	[si+2],ax
	mov	ax,y
	mov	[si+4],ax
	pop	ax
	pop	si
	jmp	short mo9
mo8:	shr	bx,1
mo9:	add	si,12
	shl	ax,1
	shl	ax,1
	loop	mo6

	mov	ax,bp			; tell the program
	and	ax,evmask
	jz	mo19
	cmp	inuser,0
	jne	mo19
	inc	inuser
	mov	bx,buttons
	call	where
	mov	si,ymick
	mov	di,xmick
	sti
	call	dword ptr handler
	push	cs
	pop	ds
	cli
	mov	inuser,0
mo19:	ret
moved	endp

where	proc	near			; cx, dx = position as programs see it
	mov	cx,x
	and	cx,xcell
	mov	dx,y
	cmp	kind,TEXT
	jne	wh1
	and	dx,0FFF8h
wh1:	cmp	xshift,0
	je	wh2
	and	cx,0FFFEh
wh2:	ret
where	endp

place	proc	near			; pointer to di, ax
	push	bx
	mov	bx,ax
	cmp	kind,TEXT		; the same character: nothing to draw
	jne	pc1
	cmp	drawn,0
	je	pc1
	xor	ax,y
	and	ax,0FFF8h
	jnz	pc1
	mov	ax,di
	xor	ax,x
	and	ax,xcell
	jnz	pc1
	mov	x,di
	mov	y,bx
	jmp	short pc2
pc1:	call	hide
	mov	x,di
	mov	y,bx
	call	show
pc2:	mov	ax,bx
	pop	bx
	ret
place	endp

scale	proc	near			; ax = ax * bx / 50, twice if fast
	push	dx
	push	cx
	mov	dx,ax
	or	dx,dx
	jns	sc1
	neg	dx
sc1:	mov	cl,3
	shl	dx,cl
	cmp	dx,fast
	jbe	sc2
	shl	ax,1
sc2:	cmp	bx,50
	je	sc3
	imul	bx
	mov	cx,50
	idiv	cx
sc3:	pop	cx
	pop	dx
	ret
scale	endp

units	proc	near			; ax mickeys -> units; cx = mickeys for 8
	push	dx
	shl	ax,1
	shl	ax,1
	shl	ax,1
	add	ax,[si]
	cwd
	idiv	cx
	mov	[si],dx			; the rest counts next time
	pop	dx
	ret
units	endp

limit	proc	near			; cx <= ax <= dx
	cmp	ax,cx
	jge	lt1
	mov	ax,cx
lt1:	cmp	ax,dx
	jle	lt2
	mov	ax,dx
lt2:	ret
limit	endp

;-----------------------------------------------------------------------------
;	A PS/2 mouse: the BIOS calls this. Stack: status, x, y, 0

ps2	proc	far
	push	ax
	push	bx
	push	cx
	push	dx
	push	si
	push	di
	push	bp
	push	ds
	push	es
	mov	bp,sp
	push	cs
	pop	ds
	mov	bl,[bp+28]
	xor	bh,bh
	mov	al,[bp+26]
	xor	ah,ah
	test	bl,10h			; bit 8 of the movement
	jz	ps1
	dec	ah
ps1:	mov	cl,[bp+24]
	xor	ch,ch
	test	bl,20h
	jz	ps2a
	dec	ch
ps2a:	neg	cx			; the mouse counts up, the screen down
	test	bl,0C0h			; too fast to count
	jz	ps3
	xor	ax,ax
	xor	cx,cx
ps3:	and	bl,7
	pushf
	cli
	call	moved
	popf
	pop	es
	pop	ds
	pop	bp
	pop	di
	pop	si
	pop	dx
	pop	cx
	pop	bx
	pop	ax
	ret
ps2	endp

;	A serial mouse: 3 bytes, 1LRyyxxx.. only the first has bit 6 set

serial	proc	far
	push	ax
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
	mov	dx,port
	add	dx,5
se0:	in	al,dx
	test	al,1
	jz	se8
	mov	dx,port
	in	al,dx
	add	dx,5
	test	al,40h
	jz	se1
	mov	ser1,al
	mov	sercnt,1
	jmp	se0
se1:	cmp	sercnt,1
	jb	se0
	ja	se2
	mov	ser2,al
	inc	sercnt
	jmp	se0
se2:	mov	sercnt,0
	and	al,3Fh			; y
	mov	ah,ser1
	mov	bl,ah
	mov	cl,4
	shl	ah,cl
	and	ah,0C0h
	or	al,ah
	cbw
	push	ax
	mov	al,ser2			; x
	and	al,3Fh
	mov	ah,bl
	mov	cl,6
	shl	ah,cl
	or	al,ah
	cbw
	pop	cx
	mov	bh,bl			; bit 5 left, bit 4 right
	xor	bl,bl
	test	bh,20h
	jz	se3
	inc	bl
se3:	test	bh,10h
	jz	se4
	or	bl,2
se4:	xor	bh,bh
	push	ax
	mov	al,20h			; the interrupt controller may go on
	out	20h,al
	pop	ax
	call	moved
	jmp	short se9
se8:	mov	al,20h
	out	20h,al
se9:	pop	es
	pop	ds
	pop	bp
	pop	di
	pop	si
	pop	dx
	pop	cx
	pop	bx
	pop	ax
	iret
serial	endp

;-----------------------------------------------------------------------------
;	INT 10h: a new screen mode

new10	proc	far
	or	ah,ah
	je	ne2
	cmp	ax,4F02h
	je	ne2
	cmp	ah,11h
	je	ne2
ne1:	jmp	cs:old10
ne2:	push	ds
	push	cs
	pop	ds
	pushf
	cli
	call	hide
	popf
	pop	ds
	pushf
	call	cs:old10
	push	ds
	push	cs
	pop	ds
	call	newmode
	pushf
	cli
	call	show
	popf
	pop	ds
	iret
new10	endp

;-----------------------------------------------------------------------------
;	INT 33h: the calls for programs

table	dw	f00,f01,f02,f03,f04,f05,f06,f07,f08,f09,f0A,f0B,f0C
	dw	fno,fno,f0F,f10,fno,fno,f13,f14,f15,f16,f17,fno,fno
	dw	f1A,f1B,fno,f1D,f1E,f1F,f20,f21,fno,fno,f24,fno,f26
TABLEN	equ	($-table)/2

new33	proc	far
	jmp	short in1
	ret	8			; some BASIC programs call this
in1:	cmp	cs:uefi,0		; no interrupts from the mouse: look at it
	je	in3
	cmp	al,3			; when a program asks
	je	in2
	cmp	al,0Bh
	je	in2
	cmp	al,5
	jb	in3
	cmp	al,6
	ja	in3
in2:	sti
	push	ax
	mov	ax,0EF02h
	int	15h
	pop	ax
	cli
in3:	cmp	ax,TABLEN
	jae	in9
	push	ds
	push	si
	push	di
	push	bp
	push	cs
	pop	ds
	cld
	mov	si,ax
	shl	si,1
	cli
	call	table[si]
	pop	bp
	pop	di
	pop	si
	pop	ds
in9:	iret
new33	endp

fno	proc	near
	ret
fno	endp

f00:	call	hide			; start over
f21:	call	hide
	call	defaults
	mov	ax,0FFFFh
	mov	bx,2
	ret

defaults proc	near
	push	ax
	push	cx
	push	di
	push	si
	push	es
	push	cs
	pop	es
	call	newmode
	xor	ax,ax
	mov	xmin,ax
	mov	ymin,ax
	mov	xrest,ax
	mov	yrest,ax
	mov	xmick,ax
	mov	ymick,ax
	mov	evmask,ax
	mov	hotx,ax
	mov	hoty,ax
	mov	t_hard,al
	mov	region,al
	mov	di,offset count
	mov	cx,18
	rep	stosw
	mov	hidden,-1
	mov	t_and,77FFh
	mov	t_xor,7700h
	mov	xratio,8
	mov	yratio,16
	mov	fast,64
	mov	ax,xsize
	dec	ax
	mov	xmax,ax
	inc	ax
	shr	ax,1
	mov	x,ax
	mov	ax,ysize
	dec	ax
	mov	ymax,ax
	inc	ax
	shr	ax,1
	mov	y,ax
	mov	si,offset arrow
	mov	di,offset g_and
	mov	cx,32
	rep	movsw
	pop	es
	pop	si
	pop	di
	pop	cx
	pop	ax
	ret
defaults endp

f01:	mov	region,0		; show the pointer
	cmp	hidden,0
	je	f01a
	inc	hidden
f01a:	jmp	show

f02:	call	hide			; hide it
	dec	hidden
	ret

f03:	mov	bx,buttons		; where is it, what is pressed?
	jmp	where

f04:	push	ax			; put it somewhere
	push	cx
	push	dx
	mov	ax,cx
	mov	cx,xmin
	mov	dx,xmax
	call	limit
	mov	di,ax
	pop	ax
	push	ax
	mov	cx,ymin
	mov	dx,ymax
	call	limit
	mov	xrest,0
	mov	yrest,0
	call	place
	pop	dx
	pop	cx
	pop	ax
	ret

f05:	mov	si,offset count		; how often was a button pressed,
	jmp	short f06a
f06:	mov	si,offset count+6	; or released?
f06a:	cmp	bx,2
	jbe	f06b
	xor	bx,bx
f06b:	mov	ax,12
	push	dx
	mul	bl
	pop	dx
	add	si,ax
	mov	ax,buttons
	xor	bx,bx
	xchg	bx,[si]
	mov	cx,[si+2]
	mov	dx,[si+4]
	ret

f07:	push	cx			; left and right border
	push	dx
	cmp	cx,dx
	jle	f07a
	xchg	cx,dx
f07a:	mov	xmin,cx
	mov	xmax,dx
	jmp	short f08b
f08:	push	cx			; upper and lower border
	push	dx
	cmp	cx,dx
	jle	f08a
	xchg	cx,dx
f08a:	mov	ymin,cx
	mov	ymax,dx
f08b:	mov	cx,x
	mov	dx,y
	call	f04
	pop	dx
	pop	cx
	ret

f09:	call	hide			; picture of the pointer
	push	cx
	push	es
	mov	hotx,bx
	mov	hoty,cx
	mov	si,dx
	mov	di,offset g_and
	mov	cx,32
f09a:	mov	bp,es:[si]
	mov	[di],bp
	inc	si
	inc	si
	inc	di
	inc	di
	loop	f09a
	pop	es
	pop	cx
	jmp	show

f0A:	call	hide			; pointer on text screens
	mov	t_hard,bl
	or	bx,bx
	jnz	f0Aa
	mov	t_and,cx
	mov	t_xor,dx
	jmp	show
f0Aa:	push	ax
	push	cx
	mov	ch,cl
	mov	cl,dl
	mov	ah,1
	call	video
	pop	cx
	pop	ax
	jmp	show

f0B:	xor	cx,cx			; movement since the last call
	xchg	cx,xmick
	xor	dx,dx
	xchg	dx,ymick
	ret

f0C:	mov	evmask,cx			; events
	mov	word ptr handler,dx
	mov	word ptr handler+2,es
	ret

f14:	xchg	cx,evmask			; the same, and returns the old one
	xchg	dx,word ptr handler
	mov	si,es
	xchg	si,word ptr handler+2
	mov	es,si
	ret

f0F:	or	cx,cx			; speed
	jz	f0Fa
	mov	xratio,cx
f0Fa:	or	dx,dx
	jz	f0Fb
	mov	yratio,dx
f0Fb:	ret

f10:	call	hide			; no pointer in this area
	mov	rx1,cx
	mov	ry1,dx
	mov	bp,sp
	mov	ax,[bp+6]		; si, di as the program passed them
	mov	rx2,ax
	mov	ax,[bp+4]
	mov	ry2,ax
	mov	region,1
	mov	ax,10h
	jmp	show

f13:	or	dx,dx
	jnz	f13a
	mov	dx,64
f13a:	mov	fast,dx
	ret

f15:	mov	bx,stateend-state	; saving everything
	ret
f16:	push	cx
	mov	si,offset state
	mov	di,dx
	mov	cx,stateend-state
	rep	movsb
	pop	cx
	ret
f17:	call	hide
	push	cx
	mov	si,dx
	mov	di,offset state
	mov	cx,stateend-state
f17a:	mov	al,es:[si]
	mov	[di],al
	inc	si
	inc	di
	loop	f17a
	pop	cx
	call	newmode
	mov	ax,17h
	jmp	show

f1A:	mov	ax,bx			; sensitivity, 1 to 100
	call	sens
	mov	xsens,ax
	mov	ax,cx
	call	sens
	mov	ysens,ax
	mov	ax,1Ah
	jmp	f13
sens:	or	ax,ax
	jnz	sn1
	inc	ax
sn1:	cmp	ax,100
	jbe	sn2
	mov	ax,100
sn2:	ret
f1B:	mov	bx,xsens
	mov	cx,ysens
	mov	dx,fast
	ret

f1D:	call	hide			; screen page
	mov	scrpage,bl
	jmp	show
f1E:	mov	bl,scrpage
	xor	bh,bh
	ret

f1F:	call	hide			; off and on
	mov	on,0
	mov	bx,word ptr old33
	mov	es,word ptr old33+2
	ret
f20:	mov	on,1
	jmp	show

f24:	mov	bx,VERSION		; version, kind of mouse, interrupt
	mov	cx,0400h
	cmp	port,0
	je	f24a
	mov	ch,2
	mov	cl,irq
f24a:	ret

f26:	xor	bx,bx			; size of the screen
	cmp	on,0
	jne	f26a
	dec	bx
f26a:	mov	cx,xsize
	dec	cx
	mov	dx,ysize
	dec	dx
	ret

resident label	byte

;=============================================================================

m_ok	db	'Mouse driver installed: $'
m_ps2	db	'PS/2 mouse.',13,10,'$'
m_uefi	db	'mouse of the UEFI firmware.',13,10,'$'
m_com	db	'serial mouse at COM'
m_comn	db	'1.',13,10,'$'
m_none	db	'MOUSE: no mouse found.',13,10,'$'
m_two	db	'MOUSE: a mouse driver is already installed.',13,10,'$'
m_off	db	'Mouse driver removed.',13,10,'$'
m_not	db	'MOUSE: the driver is not installed.',13,10,'$'
m_late	db	'MOUSE: cannot be removed, because another program was loaded after it.',13,10,'$'
m_use	db	'Installs the mouse driver, or removes it from memory.',13,10,13,10
	db	'MOUSE [OFF]',13,10,'$'

init:	cld
	mov	si,81h
i1:	lodsb
	cmp	al,' '
	je	i1
	cmp	al,9
	je	i1
	cmp	al,13
	je	i4
	cmp	al,'/'
	je	i2
	and	al,5Fh
	cmp	al,'O'
	jne	i2
	jmp	remove
i2:	mov	dx,offset m_use
	jmp	short i3a
i3:	mov	dx,offset m_two
i3a:	mov	ah,9
	int	21h
	mov	ax,4C01h
	int	21h

i4:	mov	ax,3533h		; is there one already?
	int	21h
	mov	word ptr old33,bx
	mov	word ptr old33+2,es
	mov	ax,es
	or	ax,bx
	jz	i5
	cmp	byte ptr es:[bx],0CFh	; IRET
	je	i5
	xor	ax,ax
	int	33h
	or	ax,ax
	jnz	i3

i5:	mov	ax,3510h
	int	21h
	mov	word ptr old10,bx
	mov	word ptr old10+2,es
	mov	ax,1A00h		; VGA?
	int	10h
	cmp	al,1Ah
	jne	i6
	mov	vga,2
	jmp	short i7
i6:	mov	ah,12h			; EGA?
	mov	bl,10h
	int	10h
	cmp	bl,10h
	je	i7
	mov	vga,1
i7:	mov	ax,0EF00h
	xor	bx,bx
	int	15h
	jc	i8
	cmp	bx,'UE'
	jne	i8
	mov	uefi,1
i8:	push	cs
	pop	es
	call	defaults
	call	findps2
	jnc	i10
	call	findser
	jnc	i11
	mov	dx,offset m_none
	jmp	i3a

i10:	mov	dx,offset m_ps2
	cmp	uefi,0
	je	i12
	mov	dx,offset m_uefi
	jmp	short i12
i11:	mov	dx,offset m_com
i12:	push	dx
	mov	dx,offset m_ok
	mov	ah,9
	int	21h
	pop	dx
	mov	ah,9
	int	21h
	mov	dx,offset new10
	mov	ax,2510h
	int	21h
	mov	dx,offset new33
	mov	ax,2533h
	int	21h
	mov	es,ds:[2Ch]		; the environment is not needed
	mov	ah,49h
	int	21h
	mov	dx,offset resident+15
	mov	cl,4
	shr	dx,cl
	mov	ax,3100h
	int	21h

;	findps2: NC if the BIOS has a mouse; it is running then

findps2	proc	near
	mov	ax,0C201h		; reset
	stc
	int	15h
	jc	p9
	or	ah,ah
	jnz	p9
	mov	ax,0C205h		; 3 bytes at a time
	mov	bh,3
	stc
	int	15h
	jc	p9
	or	ah,ah
	jnz	p9
	push	cs
	pop	es
	mov	bx,offset ps2
	mov	ax,0C207h
	stc
	int	15h
	jc	p9
	or	ah,ah
	jnz	p9
	mov	ax,0C203h		; 8 counts per mm
	mov	bh,3
	int	15h
	mov	ax,0C200h		; on
	mov	bh,1
	stc
	int	15h
	jc	p9
	or	ah,ah
	jz	p8
p9:	stc
p8:	ret
findps2	endp

;	findser: NC if there is a Microsoft mouse. It gets its power from the
;	port, and says "M" when that is switched on.

findser	proc	near
	mov	bx,3F8h
	mov	irq,4
	call	sertest
	jnc	fs1
	inc	m_comn
	mov	bx,2F8h
	mov	irq,3
	call	sertest
	jnc	fs1
	ret
fs1:	mov	port,bx
	mov	al,irq
	add	al,8
	mov	ah,35h
	push	bx
	int	21h
	mov	word ptr oldirq,bx
	mov	word ptr oldirq+2,es
	pop	bx
	mov	ah,25h
	mov	dx,offset serial
	int	21h
	cli
	lea	dx,[bx+1]		; interrupt when a byte arrives
	mov	al,1
	out	dx,al
	lea	dx,[bx+4]		; power, and interrupts to the bus
	mov	al,0Bh
	out	dx,al
	mov	cl,irq
	mov	ah,1
	shl	ah,cl
	not	ah
	in	al,21h
	and	al,ah
	out	21h,al
	sti
	clc
	ret
findser	endp

sertest	proc	near			; bx = port; CY if there is no mouse
	lea	dx,[bx+3]
	mov	al,80h			; 1200 bits/s, 7 bits, no parity
	out	dx,al
	in	al,dx
	cmp	al,80h
	jne	st9			; no serial port
	mov	dx,bx
	mov	al,96
	out	dx,al
	inc	dx
	xor	al,al
	out	dx,al
	lea	dx,[bx+3]
	mov	al,2
	out	dx,al
	lea	dx,[bx+1]
	xor	al,al
	out	dx,al
	lea	dx,[bx+4]		; power off
	mov	al,1
	out	dx,al
	mov	cx,3
	call	ticks
	mov	dx,bx
	in	al,dx
	in	al,dx
	lea	dx,[bx+4]		; and on
	mov	al,3
	out	dx,al
	push	es
	mov	ax,40h
	mov	es,ax
	assume	es:BIOSDATA
	mov	cx,b_ticks
st1:	lea	dx,[bx+5]
	in	al,dx
	test	al,1
	jz	st2
	mov	dx,bx
	in	al,dx
	and	al,7Fh
	cmp	al,'M'
	je	st8
st2:	mov	ax,b_ticks
	sub	ax,cx
	cmp	ax,8
	jbe	st1
	lea	dx,[bx+4]
	xor	al,al
	out	dx,al
	pop	es
st9:	stc
	ret
st8:	pop	es
	assume	es:nothing
	clc
	ret
sertest	endp

ticks	proc	near			; waits cx ticks
	push	ax
	push	es
	mov	ax,40h
	mov	es,ax
	assume	es:BIOSDATA
ti1:	mov	ax,b_ticks
ti2:	cmp	ax,b_ticks
	je	ti2
	loop	ti1
	pop	es
	assume	es:nothing
	pop	ax
	ret
ticks	endp

;	MOUSE OFF

remove:	mov	ax,3533h
	int	21h
	cmp	bx,offset new33
	jne	r8a
	mov	si,offset new33		; is it this driver?
	mov	di,si
	mov	cx,40
	repe	cmpsb
	je	r1
r8a:	mov	dx,offset m_not
	jmp	i3a
r7:	mov	dx,offset m_late
	jmp	i3a
r1:	push	es
	mov	ax,3510h
	int	21h
	mov	ax,es
	pop	es
	mov	dx,es
	cmp	ax,dx
	jne	r7
	cmp	bx,offset new10
	jne	r7
	mov	ax,1Fh			; hide the pointer
	push	es
	int	33h
	pop	es
	cmp	es:port,0
	jne	r2
	mov	ax,0C200h		; PS/2 mouse off
	xor	bh,bh
	int	15h
	push	es
	xor	bx,bx
	mov	es,bx
	mov	ax,0C207h
	int	15h
	pop	es
	jmp	short r3
r2:	mov	cl,es:irq
	mov	ah,1
	shl	ah,cl
	cli
	in	al,21h
	or	al,ah
	out	21h,al
	mov	dx,es:port
	inc	dx
	xor	al,al
	out	dx,al
	add	dx,3
	out	dx,al
	sti
	mov	al,es:irq
	add	al,8
	mov	ah,25h
	push	ds
	lds	dx,es:oldirq
	int	21h
	pop	ds
r3:	push	ds
	lds	dx,es:old10
	mov	ax,2510h
	int	21h
	lds	dx,es:old33
	mov	ax,2533h
	int	21h
	pop	ds
	mov	ah,49h
	int	21h
	mov	dx,offset m_off
	mov	ah,9
	int	21h
	mov	ax,4C00h
	int	21h

code	ends
	end	start
