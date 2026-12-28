	page	,132
	title	SETUPA - assembler part of MS-DOS Setup

;	What SETUP.C cannot do well itself:
;
;	  vcells	write characters with INT 10h
;	  vcursor	place or hide the cursor
;	  hook21	run FORMAT, FDISK and SYS without their messages,
;			and pass the messages to child_out in SETUP.C
;	  fail24	no "Abort, Retry, Fail?" on Setup's screens
;	  on_uefi, ext_memory, has_mouse, has_cdrom
;	  restart

BIOSDATA segment at 40h
	org	6Ch
ticks	dw	?
BIOSDATA ends

;	The group comes before the data, or C gets wrong addresses.

_DATA	segment	word public 'DATA'
_DATA	ends

DGROUP	group	_DATA

_DATA	segment	word public 'DATA'
	assume	ds:DGROUP
	public	_child_asked
_child_asked	dw	0		; a hidden program wanted a key
	dw	512 dup (?)
hookstk	label	word
_DATA	ends

_TEXT	segment	byte public 'CODE'
	assume	cs:_TEXT,ds:DGROUP,es:nothing

	extrn	_child_out:near,_reboot:near

old21	dd	?
hss	dw	?
hsp	dw	?
dgrp	dw	?

;-----------------------------------------------------------------------------
; void vcells(int row, int col, unsigned *cell, int n, unsigned char *colors)
;	low byte of a cell: character, high byte: number of its color

	public	_vcells
_vcells	proc	near
	push	bp
	mov	bp,sp
	push	si
	push	di
	mov	dh,[bp+4]
	mov	dl,[bp+6]
	mov	si,[bp+8]
	mov	di,[bp+10]
	cld
vc1:	or	di,di
	jle	vc9
	lodsw
	mov	cx,1
vc2:	cmp	cx,di			; how often does this cell repeat?
	jae	vc3
	cmp	ax,[si]
	jne	vc3
	inc	si
	inc	si
	inc	cx
	jmp	vc2
vc3:	mov	bx,[bp+12]
	xchg	al,ah
	xlat				; color number to color
	xchg	al,ah
	push	bp			; some BIOSes destroy these
	push	si
	push	di
	push	dx
	push	cx
	push	ax
	mov	ah,2
	xor	bh,bh
	int	10h
	pop	bx			; bh = color, bl = character
	pop	cx
	push	cx
	mov	al,bl
	mov	bl,bh
	xor	bh,bh
	mov	ah,9
	int	10h
	pop	cx
	pop	dx
	pop	di
	pop	si
	pop	bp
	add	dl,cl
	sub	di,cx
	jmp	vc1
vc9:	pop	di
	pop	si
	pop	bp
	ret
_vcells	endp

;-----------------------------------------------------------------------------
; void vcursor(int row, int col)	row < 0: no cursor

	public	_vcursor
_vcursor proc	near
	push	bp
	mov	bp,sp
	push	si
	push	di
	mov	dh,[bp+4]
	mov	dl,[bp+6]
	mov	cx,2000h
	or	dh,dh
	js	cu1
	push	bp
	xor	bh,bh
	mov	ah,2
	int	10h
	mov	ah,0Fh			; 7 = monochrome: 14 lines a character
	int	10h
	mov	cx,0607h
	cmp	al,7
	jne	cu0
	mov	cx,0B0Ch
cu0:	pop	bp
cu1:	push	bp
	mov	ah,1
	int	10h
	pop	bp
	pop	di
	pop	si
	pop	bp
	ret
_vcursor endp

;-----------------------------------------------------------------------------
; void hook(void), void unhook(void)

	public	_hook
_hook	proc	near
	push	es
	mov	cs:dgrp,ds
	mov	_child_asked,0
	mov	ax,3521h
	int	21h
	mov	word ptr cs:old21,bx
	mov	word ptr cs:old21+2,es
	push	ds
	push	cs
	pop	ds
	mov	dx,offset hook21
	mov	ax,2521h
	int	21h
	pop	ds
	pop	es
	ret
_hook	endp

	public	_unhook
_unhook	proc	near
	push	ds
	lds	dx,cs:old21
	mov	ax,2521h
	int	21h
	pop	ds
	ret
_unhook	endp

;	INT 21h while a hidden program runs. Whatever it writes on the screen
;	goes to child_out. If it waits for a key, nobody can see the question:
;	the program is ended with code 255.

hook21	proc	far
	cmp	ah,40h
	je	hwrite
	cmp	ah,3Fh
	je	hread
	cmp	ah,0Ch			; empty the buffer, then call AL
	je	hflush
	cmp	ah,0Ah
	ja	hpass
	je	hkey
	cmp	ah,9
	je	hstring
	cmp	ah,7
	jae	hkey			; 07h, 08h
	cmp	ah,6
	je	hdirect
	cmp	ah,2
	je	hchar
	cmp	ah,1
	je	hkey
hpass:	jmp	cs:old21

hread:	call	console
	jne	hpass
	jmp	short hkey
hflush:	cmp	al,1
	je	hkey
	cmp	al,7
	je	hkey
	cmp	al,8
	je	hkey
	cmp	al,0Ah
	je	hkey
	jmp	hpass
hdirect:
	cmp	dl,0FFh
	je	hpass
hchar:	iret				; single characters say nothing

hkey:	call	asked
	mov	ax,4CFFh
	jmp	hpass

hstring:
	push	cx
	push	di
	push	es
	push	ds
	pop	es
	mov	di,dx
	mov	al,'$'
	mov	cx,1024
	cld
	repne	scasb
	lea	cx,[di-1]
	sub	cx,dx
	call	tell
	pop	es
	pop	di
	pop	cx
	mov	ax,0924h
	iret

hwrite:	call	console
	jne	hpass
	call	tell
	mov	ax,cx
	push	bp
	mov	bp,sp
	and	byte ptr [bp+6],0FEh	; no error
	pop	bp
	iret
hook21	endp

;	console: Z if handle BX is the console. The number says nothing: SYS
;	closes the standard handles, and its files get their numbers.

console proc	near
	push	ax
	push	dx
	mov	ax,4400h
	pushf
	call	cs:old21
	jc	co1
	and	dl,83h			; device, input, output
	cmp	dl,83h
	je	co2
co1:	or	sp,sp			; NZ
co2:	pop	dx
	pop	ax
	ret
console endp

asked	proc	near
	push	ds
	mov	ds,cs:dgrp
	inc	_child_asked
	pop	ds
	ret
asked	endp

;	tell: child_out(ds:dx, cx) on a stack of our own

tell	proc	near
	push	ax
	push	bx
	push	cx
	push	dx
	push	si
	push	di
	push	bp
	push	ds
	push	es
	mov	bx,ds
	mov	ax,cs:dgrp
	mov	cs:hss,ss
	mov	cs:hsp,sp
	mov	ss,ax
	mov	sp,offset DGROUP:hookstk
	mov	ds,ax
	mov	es,ax
	sti
	cld
	push	cx
	push	bx
	push	dx
	call	_child_out
	add	sp,6
	mov	ss,cs:hss
	mov	sp,cs:hsp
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
tell	endp

;-----------------------------------------------------------------------------
; void fail24(void)	disk errors go back to the program as error codes

	public	_fail24
_fail24	proc	near
	push	ds
	push	cs
	pop	ds
	mov	dx,offset int24
	mov	ax,2524h
	int	21h
	pop	ds
	ret
_fail24	endp

int24:	mov	al,3
	iret

;-----------------------------------------------------------------------------
; int on_uefi(void)	1 if BOOTX64.EFI is the BIOS (see UEFI\UEFI.TXT)

	public	_on_uefi
_on_uefi proc	near
	mov	ax,0EF00h
	xor	bx,bx
	xor	cx,cx
	stc
	int	15h
	jc	ou0
	cmp	bx,'UE'
	jne	ou0
	cmp	cx,'FI'
	jne	ou0
	mov	ax,1
	ret
ou0:	xor	ax,ax
	ret
_on_uefi endp

;-----------------------------------------------------------------------------
; unsigned ext_memory(void)	KB above 1 MB that nobody uses yet

	public	_ext_memory
_ext_memory proc near
	mov	ax,4300h		; HIMEM.SYS is already loaded
	int	2Fh
	cmp	al,80h
	mov	ax,0FFFFh
	je	em9
	pushf				; an 8088 has no extended memory
	xor	ax,ax
	push	ax
	popf
	pushf
	pop	ax
	popf
	and	ax,0F000h
	cmp	ax,0F000h
	mov	ax,0
	je	em9
	mov	ah,88h
	int	15h
	jnc	em9
	xor	ax,ax
em9:	ret
_ext_memory endp

;-----------------------------------------------------------------------------
; int has_mouse(void)	1 if the BIOS knows a PS/2 mouse

	public	_has_mouse
_has_mouse proc	near
	int	11h
	and	ax,4
	jz	hm9
	mov	ax,1
hm9:	ret
_has_mouse endp

;-----------------------------------------------------------------------------
; int has_cdrom(void)	1 if there is an ATAPI CD-ROM drive

	public	_has_cdrom
_has_cdrom proc	near
	call	_on_uefi
	or	ax,ax
	jz	hc1
	mov	ax,0EF01h		; ask the loader, the ports are not ours
	xor	cx,cx
	int	15h
	mov	al,cl
	mov	ah,0
	jnc	hc0
	xor	ax,ax
hc0:	or	ax,ax
	jz	hc9
	mov	ax,1
hc9:	ret
hc1:	push	si
	push	es
	mov	si,1F0h
	call	atapi
	jnz	hc2
	mov	si,170h
	call	atapi
hc2:	pop	es
	pop	si
	mov	ax,0
	jz	hc9
	inc	ax
	ret
_has_cdrom endp

;	atapi: NZ if one of the two drives at port SI is a CD-ROM drive

atapi	proc	near
	assume	es:BIOSDATA
	mov	ax,40h
	mov	es,ax
	lea	dx,[si+7]
	in	al,dx
	cmp	al,0FFh			; no controller here
	je	at0
	lea	dx,[si+206h]
	mov	al,2			; no interrupts for now
	out	dx,al
	mov	bl,0A0h
at1:	lea	dx,[si+6]
	mov	al,bl
	out	dx,al
	lea	dx,[si+206h]		; give the drive time to answer
	in	al,dx
	in	al,dx
	in	al,dx
	in	al,dx
	call	ready
	jc	at3
	lea	dx,[si+7]
	mov	al,0A1h			; IDENTIFY PACKET DEVICE
	out	dx,al
	lea	dx,[si+206h]
	in	al,dx
	in	al,dx
	in	al,dx
	in	al,dx
	call	ready
	jc	at3
	test	al,8			; data?
	jz	at3
	mov	dx,si
	in	ax,dx
	mov	bh,ah
	mov	cx,255
at2:	in	ax,dx
	loop	at2
	and	bh,1Fh
	cmp	bh,5			; CD-ROM
	je	at8
at3:	add	bl,10h
	cmp	bl,0B0h
	jbe	at1
	call	at9
at0:	xor	ax,ax			; Z: none
	ret
at8:	call	at9
	or	al,1			; NZ: found
	ret
at9:	lea	dx,[si+6]		; first drive and interrupts again
	mov	al,0A0h
	out	dx,al
	lea	dx,[si+206h]
	xor	al,al
	out	dx,al
	ret
atapi	endp

;	ready: waits until the drive is not busy; al = status, CY after 1 s

ready	proc	near
	mov	cx,es:ticks
rd1:	lea	dx,[si+7]
	in	al,dx
	test	al,80h
	jz	rd9
	mov	dx,es:ticks
	sub	dx,cx
	cmp	dx,19
	jbe	rd1
	stc
	ret
rd9:	clc
	ret
ready	endp
	assume	es:nothing

;-----------------------------------------------------------------------------
; void restart(void)

	public	_restart
_restart proc	near
	mov	ah,0Dh			; write everything to disk
	int	21h
	call	_reboot			; in FDISK\REBOOT.ASM
_restart endp

_TEXT	ends
	end
