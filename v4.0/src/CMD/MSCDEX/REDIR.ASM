	page	,132
	title	REDIR - assembler part of MSCDEX and NTFS

;	INT 2Fh for DOS drives of another file system, see REDIR.H. DOS calls
;	it on its own stack, so C code gets one of its own.

_DATA	segment	word public 'DATA'
_DATA	ends
DGROUP	group	_DATA

_DATA	segment	word public 'DATA'
	assume	ds:DGROUP
	public	_r
_r	label	word			; struct regs in REDIR.H
r_ax	dw	0
r_bx	dw	0
r_cx	dw	0
r_dx	dw	0
r_si	dw	0
r_di	dw	0
r_ds	dw	0
r_es	dw	0
r_flags	dw	0
r_ss	dw	0
r_sp	dw	0
	dw	1200 dup (0)
stack_	label	word
_DATA	ends

_TEXT	segment	byte public 'CODE'
	assume	cs:_TEXT
	extrn	_redirect:near

old2F	dd	0
dgrp	dw	0
t_ds	dw	0
busy	db	0

new2F	proc	far
	cmp	ah,11h			; from the kernel
	je	n1
	cmp	ah,15h			; for the CD-ROM extensions
	je	n1
n0:	jmp	cs:old2F
n1:	cmp	cs:busy,0
	jne	n0
	mov	cs:busy,1
	mov	cs:t_ds,ds
	mov	ds,cs:dgrp
	mov	r_ax,ax
	mov	r_bx,bx
	mov	r_cx,cx
	mov	r_dx,dx
	mov	r_si,si
	mov	r_di,di
	mov	r_es,es
	mov	r_ss,ss
	mov	r_sp,sp
	mov	ax,cs:t_ds
	mov	r_ds,ax
	mov	r_flags,0
	push	bp
	mov	r_sp,sp
	mov	ax,ds
	mov	ss,ax
	mov	sp,offset DGROUP:stack_
	mov	es,ax
	sti
	cld
	call	_redirect		; 0 = not for us
	cli
	mov	ss,r_ss
	mov	sp,r_sp
	or	ax,ax
	jz	n5
	mov	bp,sp			; bp, ip, cs, flags
	mov	al,byte ptr r_flags
	and	al,1
	and	byte ptr [bp+6],0FEh
	or	[bp+6],al
	call	regs
	pop	bp
	mov	ds,cs:t_ds
	mov	cs:busy,0
	iret
n5:	call	regs
	pop	bp
	mov	ds,cs:t_ds
	mov	cs:busy,0
	jmp	cs:old2F
new2F	endp

regs	proc	near
	mov	bx,r_bx
	mov	cx,r_cx
	mov	dx,r_dx
	mov	si,r_si
	mov	di,r_di
	mov	es,r_es
	mov	ax,r_ds
	mov	cs:t_ds,ax
	mov	ax,r_ax
	ret
regs	endp

;	void hook2F(void)

	public	_hook2F
_hook2F	proc	near
	push	es
	mov	cs:dgrp,ds
	mov	ax,352Fh
	int	21h
	mov	word ptr cs:old2F,bx
	mov	word ptr cs:old2F+2,es
	push	ds
	push	cs
	pop	ds
	mov	dx,offset new2F
	mov	ax,252Fh
	int	21h
	pop	ds
	pop	es
	ret
_hook2F	endp

;	void dev_call(char far *header, char far *request)

	public	_dev_call
_dev_call proc	near
	push	bp
	mov	bp,sp
	push	si
	push	di
	push	ds
	les	bx,[bp+4]
	mov	ax,es:[bx+6]		; strategy, interrupt
	mov	cx,es:[bx+8]
	push	es
	push	cx
	push	es
	push	ax
	les	bx,[bp+8]
	mov	si,sp
	call	dword ptr ss:[si]
	mov	si,sp
	call	dword ptr ss:[si+4]
	add	sp,8
	pop	ds
	pop	di
	pop	si
	pop	bp
	ret
_dev_call endp

;	int disk_ext(int fn, int drive, char *packet)

	public	_disk_ext
_disk_ext proc	near
	push	bp
	mov	bp,sp
	push	si
	push	di
	mov	ah,[bp+4]
	xor	al,al
	mov	dl,[bp+6]
	mov	si,[bp+8]
	mov	bx,55AAh		; for function 41h
	int	13h
	mov	al,ah
	mov	ah,0
	jc	de1
	xor	ax,ax
	cmp	byte ptr [bp+4],41h
	jne	de2
	cmp	bx,0AA55h
	jne	de0
	test	cl,1			; reading by sector number
	jnz	de2
de0:	inc	ax
	jmp	short de2
de1:	or	ax,ax
	jz	de0
de2:	pop	di
	pop	si
	pop	bp
	ret
_disk_ext endp

;	void puts_(char *s)

	public	_puts_
_puts_	proc	near
	push	bp
	mov	bp,sp
	push	si
	mov	si,[bp+4]
	cld
pu1:	lodsb
	or	al,al
	jz	pu9
	cmp	al,10
	jne	pu2
	mov	dl,13
	mov	ah,2
	int	21h
	mov	al,10
pu2:	mov	dl,al
	mov	ah,2
	int	21h
	jmp	pu1
pu9:	pop	si
	pop	bp
	ret
_puts_	endp

_TEXT	ends
	end
