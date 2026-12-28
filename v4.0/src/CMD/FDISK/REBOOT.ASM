
	title	Reboot Support for FDISK

IF1
	%OUT ASSEMBLING: Reboot
	%OUT
ENDIF

ROMDATA segment at 040h
	org	072h
BootType	dw	?
ROMDATA ends

ROMBIOS segment at 0ffffh
	org	0
POR	label	far
ROMBIOS ends

_text	segment byte public 'code'
	assume	cs:_TEXT
	assume	ds:nothing
	assume	es:nothing
	assume	ss:nothing

	public	_reboot
_reboot proc	near

; BOOTX64.EFI is the BIOS (see UEFI\UEFI.TXT): INT 19h restarts the computer

	mov	ax,0EF00h
	xor	bx,bx
	stc
	int	15h
	jc	rb1
	cmp	bx,'UE'
	jne	rb1
	int	19h

rb1:	mov	ax,ROMDATA
	mov	ds,ax
	assume	ds:ROMDATA

	mov	BootType,1234h

; a computer with a PCI BIOS: reset all of it

	mov	ax,0B101h
	xor	dx,dx
	int	1Ah
	cmp	dx,'CP'
	cli
	cld
	jne	rb2
	mov	dx,0CF9h
	mov	al,2
	out	dx,al
	jmp	short $+2
	mov	al,6
	out	dx,al
	call	rbwait

; an AT: its keyboard controller resets the processor. The CMOS byte 0Fh
; tells the BIOS that this is a plain restart.

rb2:	mov	al,8Fh
	out	70h,al
	jmp	short $+2
	xor	al,al
	out	71h,al
	xor	cx,cx
rb3:	in	al,64h
	test	al,2
	loopnz	rb3
	mov	al,0FEh
	out	64h,al
	call	rbwait

; a PC or XT

	jmp	POR

rbwait: xor	cx,cx
rb4:	in	al,61h
	loop	rb4
	ret

_reboot endp

_text	ends

	end
