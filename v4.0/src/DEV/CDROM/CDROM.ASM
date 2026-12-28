	page	,132
	title	CDROM - CD-ROM driver for ATAPI drives

;	DEVICE=[d:][path]CDROM.SYS [/D:name] [/P:port]
;
;	/D:name		name of the device for MSCDEX /D: (MSCD001)
;	/P:port		first port of the controller, hexadecimal. Without it the
;			driver looks at 1F0, 170, 1E8 and 168.
;
;	Speaks the device driver interface of the MS-DOS CD-ROM extensions, so
;	MSCDEX and programs that use CD drives directly work with it. One
;	driver serves up to 4 drives. On a PC that starts with UEFI, the drives
;	are read through BOOTX64.EFI (see UEFI\UEFI.TXT).
;
;	Needs a 286 or newer.

	.286

MAXCD	equ	4

BIOSDATA segment at 40h
	org	6Ch
ticks	dw	?
BIOSDATA ends

req	struc				; a request from MSCDEX
r_len	db	?
r_unit	db	?
r_cmd	db	?
r_stat	dw	?
	db	8 dup (?)
r_media	db	?			; or: kind of address, 0 = sector number
r_addr	dd	?
r_count	dw	?			; bytes, or sectors
r_start	dd	?
r_mode	db	?			; 0 = 2048 bytes of a sector
req	ends

code	segment
	assume	cs:code,ds:code,es:nothing,ss:nothing
	org	0

header	dd	-1
	dw	0C800h			; character device, IOCTL, open and close
	dw	offset strat
	dw	offset intr
name_	db	'MSCD001 '
	dw	0
letter	db	0			; MSCDEX puts the drive letter here
units	db	0

packet	dd	0
uefi	db	0
drives	dw	MAXCD dup (0)		; port of each unit, or its UEFI number
devs	db	MAXCD dup (0)		; 0A0h or 0B0h
fresh	db	MAXCD dup (1)		; 1: tell MSCDEX that the disc is new
base	dw	0			; of the current unit
dev	db	0
unit	dw	0
sense	db	0
pkt	db	12 dup (0)		; ATAPI command
buf	db	32 dup (0)		; and small answers
playing	db	0
p_from	dd	0			; for "resume": MSF of the part that plays
p_to	dd	0
dap	db	10h,0			; for INT 13h, AH=42h of the UEFI loader
dap_n	dw	0
dap_p	dd	0
dap_s	dd	0,0

;-----------------------------------------------------------------------------

strat	proc	far
	mov	word ptr cs:packet,bx
	mov	word ptr cs:packet+2,es
	ret
strat	endp

intr	proc	far
	pusha
	push	ds
	push	es
	push	cs
	pop	ds
	cld
	sti
	les	bx,packet
	mov	al,es:[bx].r_cmd
	or	al,al
	jnz	it1
	call	init
	jmp	short it9
it1:	call	select
	mov	ax,8101h		; no such unit
	jc	it8
	les	bx,packet
	mov	al,es:[bx].r_cmd
	mov	si,offset cmds
it2:	mov	ah,[si]
	cmp	ah,0FFh
	je	it3
	cmp	al,ah
	je	it4
	add	si,3
	jmp	it2
it3:	mov	ax,8103h		; no such command
	jmp	short it8
it4:	call	word ptr [si+1]		; ax = status
it8:	les	bx,packet
	mov	ah,ah
	cmp	playing,0
	je	it8a
	or	ah,2			; busy: music is playing
it8a:	mov	es:[bx].r_stat,ax
it9:	pop	es
	pop	ds
	popa
	ret
intr	endp

cmds	db	3
	dw	offset ioin
	db	7
	dw	offset good
	db	12
	dw	offset ioout
	db	13
	dw	offset good
	db	14
	dw	offset good
	db	128
	dw	offset read
	db	130
	dw	offset good		; read ahead: nothing to do
	db	131
	dw	offset good		; seek
	db	132
	dw	offset play
	db	133
	dw	offset stop
	db	136
	dw	offset resume
	db	0FFh

good:	mov	ax,0100h
	ret

select	proc	near			; the unit of the request
	mov	al,es:[bx].r_unit
	cmp	al,units
	jae	sl9
	xor	ah,ah
	mov	unit,ax
	mov	si,ax
	mov	al,devs[si]
	mov	dev,al
	shl	si,1
	mov	ax,drives[si]
	mov	base,ax
	clc
	ret
sl9:	stc
	ret
select	endp

;-----------------------------------------------------------------------------
;	The drive: ATAPI commands. An error comes back as CY and the status for
;	the request in ax.

wait_	proc	near			; al = status when not busy; CY: 10 s
	push	es
	push	cx
	push	dx
	mov	cx,40h
	mov	es,cx
	assume	es:BIOSDATA
	mov	cx,ticks
wa1:	mov	dx,base
	add	dx,7
	in	al,dx
	test	al,80h
	jz	wa9
	mov	dx,ticks
	sub	dx,cx
	cmp	dx,182
	jbe	wa1
	stc
wa9:	assume	es:nothing
	pop	dx
	pop	cx
	pop	es
	ret
wait_	endp

pause	proc	near			; the drive needs 400 ns to say it is busy
	push	ax
	push	dx
	mov	dx,base
	add	dx,206h
	in	al,dx
	in	al,dx
	in	al,dx
	in	al,dx
	pop	dx
	pop	ax
	ret
pause	endp

;	command: sends pkt; the answer goes to es:di, at most cx bytes (cx a
;	multiple of 2, may pass a 64 KB segment). CY, ax if it failed

command	proc	near
	push	bx
	push	dx
	push	si
	push	bp
	mov	bp,cx			; bp = room left
	call	wait_
	jnc	cm0
	jmp	cm8
cm0:
	mov	dx,base
	add	dx,206h			; no interrupts, we look ourselves
	mov	al,2
	out	dx,al
	mov	dx,base
	add	dx,6
	mov	al,dev
	out	dx,al
	call	pause
	call	wait_
	jc	cm8
	mov	dx,base
	inc	dx
	xor	al,al			; no DMA
	out	dx,al
	add	dx,3			; at most 2048 bytes at a time
	out	dx,al
	inc	dx
	mov	al,8
	out	dx,al
	add	dx,2
	mov	al,0A0h			; PACKET
	out	dx,al
	call	pause
	call	wait_
	jc	cm8
	test	al,1
	jnz	cm8
	test	al,8
	jz	cm8
	mov	dx,base
	mov	si,offset pkt
	mov	cx,6
	rep	outsw
	call	pause
cm1:	call	wait_
	jc	cm8
	test	al,8			; more data?
	jz	cm5
	mov	dx,base
	add	dx,4
	in	al,dx
	mov	cl,al
	inc	dx
	in	al,dx
	mov	ch,al			; cx = bytes that wait in the drive
	inc	cx
	shr	cx,1
	mov	dx,base
	mov	bx,bp
	shr	bx,1
	cmp	bx,cx
	jbe	cm2
	mov	bx,cx
cm2:	sub	cx,bx			; what there is no room for
	sub	bp,bx
	sub	bp,bx
	xchg	bx,cx
	call	insw_
	mov	cx,bx
	jcxz	cm4
cm3:	in	ax,dx
	loop	cm3
cm4:	call	pause
	jmp	cm1
cm5:	test	al,21h			; error, or drive fault
	jnz	cm8
	clc
	jmp	short cm9
cm8:	mov	ax,810Ch		; general failure
	stc
cm9:	pop	bp
	pop	si
	pop	dx
	pop	bx
	ret
command	endp

insw_	proc	near			; cx words from port dx to es:di
	jcxz	iw9
	cmp	di,8000h
	jb	iw1
	push	ax			; stay away from the end of the segment
	mov	ax,es
	add	ax,800h
	mov	es,ax
	pop	ax
	sub	di,8000h
iw1:	rep	insw
iw9:	ret
insw_	endp

clear	proc	near			; an empty command with code al
	push	cx
	push	di
	push	es
	push	ds
	pop	es
	mov	di,offset pkt
	mov	pkt,al
	inc	di
	xor	al,al
	mov	cx,11
	rep	stosb
	pop	es
	pop	di
	pop	cx
	ret
clear	endp

;	try: command, and if it failed finds out why. A new disc is not an
;	error, just try again. ax = 0100h or the error

try	proc	near			; es:di, cx as for command
	mov	sense,3			; tries
tr1:	push	cx
	push	di
	push	es
	call	command
	pop	es
	pop	di
	pop	cx
	jc	tr2
	mov	ax,0100h
	clc
	ret
tr2:	push	word ptr pkt
	push	word ptr pkt+2
	push	word ptr pkt+4
	push	word ptr pkt+6
	push	word ptr pkt+8
	push	word ptr pkt+10
	push	cx
	push	di
	push	es
	mov	al,3			; REQUEST SENSE
	call	clear
	mov	pkt+4,18
	push	ds
	pop	es
	mov	di,offset buf
	mov	cx,18
	mov	buf+2,0
	call	command
	mov	al,buf+2
	and	al,0Fh
	pop	es
	pop	di
	pop	cx
	pop	word ptr pkt+10
	pop	word ptr pkt+8
	pop	word ptr pkt+6
	pop	word ptr pkt+4
	pop	word ptr pkt+2
	pop	word ptr pkt
	cmp	al,6			; the disc was changed
	jne	tr3
	mov	si,unit
	mov	fresh[si],1
	mov	playing,0
	dec	sense
	jnz	tr1
	mov	ax,810Fh
	stc
	ret
tr3:	cmp	al,2			; not ready: no disc, or still starting
	jne	tr5
	cmp	buf+12,3Ah
	je	tr4
	cmp	buf+12,4
	jne	tr4
	mov	cx,9			; half a second, then again
	call	delay
	inc	sense			; up to 20 of these
	add	sense,0Fh
	jc	tr4
	jmp	tr1
tr4:	mov	si,unit
	mov	fresh[si],1
	mov	ax,8102h
	stc
	ret
tr5:	mov	ax,8108h		; sector not found
	cmp	al,5
	je	tr6
	mov	ax,810Bh		; read error
tr6:	stc
	ret
try	endp

delay	proc	near			; cx ticks
	push	ax
	push	es
	mov	ax,40h
	mov	es,ax
	assume	es:BIOSDATA
de1:	mov	ax,ticks
de2:	cmp	ax,ticks
	je	de2
	loop	de1
	assume	es:nothing
	pop	es
	pop	ax
	ret
delay	endp

;-----------------------------------------------------------------------------
;	Reading sectors

read	proc	near
	mov	playing,0
	cmp	es:[bx].r_mode,0	; only the 2048 bytes of data
	mov	ax,8103h
	jne	rd9
	mov	ax,word ptr es:[bx].r_start
	mov	dx,word ptr es:[bx].r_start+2
	cmp	es:[bx].r_media,0
	je	rd1
	call	frommsf
rd1:	mov	si,es:[bx].r_count
	les	di,es:[bx].r_addr
rd2:	or	si,si
	jz	rd8
	mov	cx,16			; 32 KB at a time
	cmp	si,cx
	jae	rd3
	mov	cx,si
rd3:	push	ax
	push	dx
	push	cx
	push	si
	mov	bx,di			; es:di as low as it can be
	shr	bx,4
	mov	si,es
	add	si,bx
	mov	es,si
	and	di,15
	call	sectors
	pop	si
	pop	cx
	pop	dx
	jc	rd7
	pop	ax
	add	ax,cx
	adc	dx,0
	sub	si,cx
	shl	cx,7			; 2048 bytes are 128 paragraphs
	mov	bx,es
	add	bx,cx
	mov	es,bx
	jmp	rd2
rd7:	pop	cx
	ret
rd8:	mov	ax,0100h
rd9:	ret
read	endp

sectors	proc	near			; cx sectors from dx:ax to es:di
	push	es
	cmp	uefi,0
	jne	se5
	push	ax
	mov	al,28h			; READ (10)
	call	clear
	pop	ax
	mov	pkt+2,dh
	mov	pkt+3,dl
	mov	pkt+4,ah
	mov	pkt+5,al
	mov	pkt+8,cl
	shl	cx,11
	call	try
	pop	es
	ret
se5:	mov	dap_n,cx
	mov	word ptr dap_p,di
	mov	word ptr dap_p+2,es
	mov	word ptr dap_s,ax
	mov	word ptr dap_s+2,dx
	mov	si,offset dap
	mov	dl,byte ptr base
	mov	ah,42h
	int	13h
	pop	es
	jnc	se6
	mov	al,ah
	mov	si,unit
	mov	fresh[si],1
	mov	ah,81h
	cmp	al,31h			; no disc
	mov	al,2
	je	se7
	mov	al,0Bh
se7:	stc
	ret
se6:	mov	ax,0100h
	ret
sectors	endp

frommsf	proc	near			; dx:ax = 0, minute : second, frame
	push	bx
	push	cx
	mov	bx,ax			; bh = second, bl = frame
	mov	al,60
	mul	dl
	mov	cl,bh
	xor	ch,ch
	add	ax,cx
	mov	cx,75
	mul	cx
	xor	bh,bh
	add	ax,bx
	adc	dx,0
	sub	ax,150			; the first two seconds
	sbb	dx,0
	pop	cx
	pop	bx
	ret
frommsf	endp

tomsf	proc	near			; dx:ax = sector -> the same as above
	push	bx
	push	cx
	add	ax,150
	adc	dx,0
	mov	cx,75
	div	cx			; ax = seconds, dl = frame
	mov	bl,dl
	mov	cl,60
	div	cl			; al = minute, ah = second
	mov	bh,ah
	xor	ah,ah
	mov	dx,ax
	mov	ax,bx
	pop	cx
	pop	bx
	ret
tomsf	endp

;-----------------------------------------------------------------------------
;	Questions (IOCTL input): es:di -> code and room for the answer

ioin	proc	near
	les	di,es:[bx].r_addr
	mov	al,es:[di]
	mov	si,offset asks
	cmp	uefi,0
	je	ii1
	cmp	al,1			; no music through the firmware
	je	ii3
	cmp	al,10
	jae	ii3
ii1:	mov	ah,[si]
	cmp	ah,0FFh
	je	ii3
	cmp	al,ah
	je	ii2
	add	si,3
	jmp	ii1
ii2:	jmp	word ptr [si+1]
ii3:	mov	ax,8103h
	ret

asks	db	0
	dw	offset q0
	db	1
	dw	offset q1
	db	4
	dw	offset q4
	db	6
	dw	offset q6
	db	7
	dw	offset q7
	db	8
	dw	offset q8
	db	9
	dw	offset q9
	db	10
	dw	offset qa
	db	11
	dw	offset qb
	db	12
	dw	offset qc
	db	15
	dw	offset qf
	db	0FFh

q0:	mov	word ptr es:[di+1],offset header
	mov	es:[di+3],cs
	jmp	good

q1:	push	di			; where is the head?
	push	es
	call	subch
	pop	es
	pop	di
	jc	q1e
	mov	ax,word ptr buf+10
	xchg	ah,al
	mov	dx,word ptr buf+8
	xchg	dh,dl
	cmp	byte ptr es:[di+1],0
	je	q1a
	call	tomsf
q1a:	mov	es:[di+2],ax
	mov	es:[di+4],dx
	jmp	good
q1e:	ret

q4:	mov	word ptr es:[di+1],0FF00h	; volume: all the way up
	mov	word ptr es:[di+3],0FF01h
	mov	word ptr es:[di+5],0FF02h
	mov	word ptr es:[di+7],0FF03h
	jmp	good

q6:	push	di			; what can it do, is there a disc?
	push	es
	call	ready
	pop	es
	pop	di
	mov	ax,0202h		; not locked, sector numbers and MSF
	cmp	uefi,0
	jne	q6a
	or	al,10h			; plays music
q6a:	jnc	q6b
	or	ah,8			; no disc
q6b:	mov	es:[di+1],ax
	mov	word ptr es:[di+3],0
	jmp	good

q7:	mov	word ptr es:[di+2],2048
	jmp	good

q8:	push	di			; how large is the disc?
	push	es
	call	capacity
	pop	es
	pop	di
	jc	q1e
	mov	es:[di+1],ax
	mov	es:[di+3],dx
	jmp	good

q9:	push	di			; was the disc changed?
	push	es
	call	ready
	pop	es
	pop	di
	mov	si,unit
	mov	al,1			; no
	jc	q9a
	cmp	fresh[si],0
	je	q9b
	mov	fresh[si],0
q9a:	mov	al,0FFh			; yes
q9b:	mov	es:[di+1],al
	jmp	good

qa:	push	di			; music: first and last track, end
	push	es
	mov	al,43h			; READ TOC, MSF
	call	clear
	mov	pkt+1,2
	mov	pkt+6,0AAh
	mov	pkt+8,12
	call	small
	pop	es
	pop	di
	jc	qae
	mov	ax,word ptr buf+2
	mov	es:[di+1],ax
	mov	ah,buf+10
	mov	al,buf+11
	mov	es:[di+3],ax
	mov	al,buf+9
	xor	ah,ah
	mov	es:[di+5],ax
	jmp	good
qae:	ret

qb:	push	di			; where does a track start?
	push	es
	mov	al,43h
	call	clear
	mov	pkt+1,2
	mov	al,es:[di+1]
	mov	pkt+6,al
	mov	pkt+8,12
	call	small
	pop	es
	pop	di
	jc	qae
	mov	ah,buf+10
	mov	al,buf+11
	mov	es:[di+2],ax
	mov	al,buf+9
	xor	ah,ah
	mov	es:[di+4],ax
	mov	al,buf+5		; data, copying allowed ...
	shl	al,4
	mov	es:[di+6],al
	jmp	good

qc:	push	di			; what is playing?
	push	es
	call	subch2
	pop	es
	pop	di
	jc	qae
	mov	al,buf+5
	mov	es:[di+1],al
	mov	al,buf+6
	mov	es:[di+2],al
	mov	al,buf+7
	mov	es:[di+3],al
	mov	al,buf+13
	mov	es:[di+4],al
	mov	al,buf+14
	mov	es:[di+5],al
	mov	al,buf+15
	mov	es:[di+6],al
	mov	byte ptr es:[di+7],0
	mov	al,buf+9
	mov	es:[di+8],al
	mov	al,buf+10
	mov	es:[di+9],al
	mov	al,buf+11
	mov	es:[di+10],al
	jmp	good

qf:	xor	ax,ax			; paused? from where to where?
	mov	es:[di+1],ax
	mov	ax,word ptr p_from
	mov	es:[di+3],ax
	mov	ax,word ptr p_from+2
	mov	es:[di+5],ax
	mov	ax,word ptr p_to
	mov	es:[di+7],ax
	mov	ax,word ptr p_to+2
	mov	es:[di+9],ax
	jmp	good
ioin	endp

small	proc	near			; command with an answer in buf
	push	ds
	pop	es
	mov	di,offset buf
	mov	cx,32
	jmp	try
small	endp

ready	proc	near			; CY if there is no disc
	cmp	uefi,0
	jne	ry5
	mov	al,0			; TEST UNIT READY
	call	clear
	xor	cx,cx
	push	ds
	pop	es
	mov	di,offset buf
	jmp	try
ry5:	call	capacity
	ret
ready	endp

capacity proc	near			; dx:ax = number of sectors
	cmp	uefi,0
	jne	ca5
	mov	al,25h
	call	clear
	call	small
	jc	ca9
	mov	ax,word ptr buf+2
	xchg	ah,al
	mov	dx,word ptr buf
	xchg	dh,dl
	add	ax,1
	adc	dx,0
	clc
ca9:	ret
ca5:	mov	word ptr buf,1Eh
	mov	si,offset buf
	mov	dl,byte ptr base
	mov	ah,48h
	int	13h
	mov	ax,8102h
	jc	ca9
	mov	ax,word ptr buf+16
	mov	dx,word ptr buf+18
	mov	cl,buf+2		; bit 0: other disc than last time
	and	cl,1
	mov	si,unit
	or	fresh[si],cl
	clc
	ret
capacity endp

subch	proc	near			; READ SUB-CHANNEL, sector numbers
	mov	al,42h
	call	clear
	jmp	short sb1
subch2:	mov	al,42h			; or MSF
	call	clear
	mov	pkt+1,2
sb1:	mov	pkt+2,40h
	mov	pkt+3,1
	mov	pkt+8,16
	call	small
	jc	sb9
	cmp	buf+1,11h		; still playing?
	je	sb2
	mov	playing,0
sb2:	clc
sb9:	ret
subch	endp

;-----------------------------------------------------------------------------
;	Orders (IOCTL output)

ioout	proc	near
	les	di,es:[bx].r_addr
	mov	al,es:[di]
	cmp	al,1			; lock the door
	je	oo1
	cmp	al,2			; reset
	je	oo2
	cmp	al,3			; volume
	je	oo2
	cmp	uefi,0
	jne	oo9
	cmp	al,0
	je	oo3
	cmp	al,5
	je	oo5
oo9:	mov	ax,8103h
	ret
oo2:	jmp	good
oo1:	cmp	uefi,0
	jne	oo2
	mov	ah,es:[di+1]
	mov	al,1Eh
	push	ax
	call	clear
	pop	ax
	and	ah,1
	mov	pkt+4,ah
	jmp	short oo6
oo3:	mov	ah,2			; open the door
	jmp	short oo4
oo5:	mov	ah,3			; close it
oo4:	mov	playing,0
	mov	si,unit
	mov	fresh[si],1
	mov	al,1Bh
	push	ax
	call	clear
	pop	ax
	mov	pkt+4,ah
oo6:	xor	cx,cx
	push	ds
	pop	es
	mov	di,offset buf
	jmp	try
ioout	endp

;-----------------------------------------------------------------------------
;	Music

play	proc	near			; start and number of sectors
	cmp	uefi,0
	jne	oo9
	mov	ax,word ptr es:[bx+14]
	mov	dx,word ptr es:[bx+16]
	cmp	es:[bx].r_media,0
	je	py1
	call	frommsf
py1:	push	ax
	push	dx
	call	tomsf
	mov	word ptr p_from,ax
	mov	word ptr p_from+2,dx
	pop	dx
	pop	ax
	add	ax,es:[bx+18]
	adc	dx,es:[bx+20]
	call	tomsf
	mov	word ptr p_to,ax
	mov	word ptr p_to+2,dx
go:	mov	al,47h			; PLAY AUDIO MSF
	call	clear
	mov	al,byte ptr p_from+2
	mov	pkt+3,al
	mov	al,byte ptr p_from+1
	mov	pkt+4,al
	mov	al,byte ptr p_from
	mov	pkt+5,al
	mov	al,byte ptr p_to+2
	mov	pkt+6,al
	mov	al,byte ptr p_to+1
	mov	pkt+7,al
	mov	al,byte ptr p_to
	mov	pkt+8,al
	call	oo6
	jc	py9
	mov	playing,1
py9:	ret
play	endp

stop	proc	near
	cmp	uefi,0
	jne	sp9
	cmp	playing,0
	je	sp1
	call	subch2			; remember the place
	mov	ah,buf+10
	mov	al,buf+11
	mov	word ptr p_from,ax
	mov	al,buf+9
	mov	byte ptr p_from+2,al
	mov	playing,0
	mov	al,4Bh			; pause
	call	clear
	jmp	oo6
sp1:	mov	al,4Eh			; stop
	call	clear
	jmp	oo6
sp9:	jmp	good
stop	endp

resume	proc	near
	cmp	uefi,0
	jne	sp9
	jmp	go
resume	endp

;=============================================================================
;	From here on only for starting

ident	db	512 dup (0)
ports	dw	1F0h,170h,1E8h,168h,0
m_name	db	13,10,'CDROM: MS-DOS 4.0 CD-ROM driver',13,10,'$'
m_cpu	db	'Not loaded: this needs a 286 or newer processor.',13,10,'$'
m_none	db	'Not loaded: no CD-ROM drive found.',13,10,'$'
m_unit	db	'  Drive '
m_unitn	db	'1: $'
m_uefi	db	'CD-ROM drive of the UEFI firmware$'
m_end	db	13,10,'$'

init	proc	near
	mov	dx,offset m_name
	call	say
	xor	ax,ax			; 8086: the top 4 flags are always 1
	push	ax
	popf
	pushf
	pop	ax
	and	ax,0F000h
	cmp	ax,0F000h
	mov	dx,offset m_cpu
	je	inno
	call	options
	mov	ax,0EF01h		; UEFI: how many drives does the loader know?
	xor	bx,bx
	xor	cx,cx
	stc
	int	15h
	jc	in3
	cmp	bx,'UE'
	jne	in3
	mov	uefi,1
	xor	ch,ch			; that was the number of hard disks
	cmp	cl,MAXCD
	jbe	in1
	mov	cl,MAXCD
in1:	jcxz	in5
	mov	ax,0E0h
in2:	mov	bl,units
	xor	bh,bh
	shl	bx,1
	mov	drives[bx],ax
	inc	units
	push	ax
	mov	dx,offset m_unit
	call	say
	mov	dx,offset m_uefi
	call	say
	mov	dx,offset m_end
	call	say
	inc	m_unitn
	pop	ax
	inc	ax
	loop	in2
	jmp	short in5
in3:	mov	si,offset ports
in4:	lodsw
	or	ax,ax
	jz	in5
	mov	base,ax
	push	si
	call	look
	pop	si
	jmp	in4
in5:	cmp	units,0
	jne	in9
	mov	dx,offset m_none
inno:	call	say
	les	bx,packet
	mov	word ptr es:[bx+14],0	; nothing stays
	mov	es:[bx+16],cs
	mov	es:[bx].r_stat,8100h
	ret
in9:	les	bx,packet
	mov	word ptr es:[bx+14],offset ident
	mov	es:[bx+16],cs
	mov	es:[bx].r_stat,0100h
	ret
init	endp

say:	mov	ah,9
	int	21h
	ret

look	proc	near			; both drives at port base
	mov	dx,base
	add	dx,7
	in	al,dx
	cmp	al,0FFh			; nobody there
	je	lk9
	mov	dev,0A0h
lk1:	call	identify
	jc	lk2
	mov	bl,units
	cmp	bl,MAXCD
	jae	lk9
	xor	bh,bh
	mov	al,dev
	mov	devs[bx],al
	shl	bx,1
	mov	ax,base
	mov	drives[bx],ax
	inc	units
	call	tell
	inc	m_unitn
lk2:	add	dev,10h
	cmp	dev,0B0h
	jbe	lk1
	mov	dx,base			; the first drive again
	add	dx,6
	mov	al,0A0h
	out	dx,al
lk9:	ret
look	endp

wait1	proc	near			; like wait_, but only 1 second
	push	es
	push	cx
	push	dx
	mov	cx,40h
	mov	es,cx
	assume	es:BIOSDATA
	mov	cx,ticks
w11:	mov	dx,base
	add	dx,7
	in	al,dx
	test	al,80h
	jz	w19
	mov	dx,ticks
	sub	dx,cx
	cmp	dx,19
	jbe	w11
	stc
w19:	assume	es:nothing
	pop	dx
	pop	cx
	pop	es
	ret
wait1	endp

identify proc	near			; NC if a CD-ROM drive answers
	mov	dx,base
	add	dx,206h
	mov	al,2
	out	dx,al
	mov	dx,base
	add	dx,6
	mov	al,dev
	out	dx,al
	call	pause
	call	wait1
	jc	id9
	mov	dx,base
	add	dx,7
	mov	al,0A1h
	out	dx,al
	call	pause
	call	wait1
	jc	id9
	test	al,8
	jz	id8
	push	ds
	pop	es
	mov	di,offset ident
	mov	dx,base
	mov	cx,256
	rep	insw
	mov	al,ident+1
	and	al,1Fh
	cmp	al,5
	jne	id8
	clc
	ret
id8:	stc
id9:	ret
identify endp

tell	proc	near			; its name, from bytes in odd order
	mov	dx,offset m_unit
	call	say
	mov	si,offset ident+54
	mov	cx,20
te1:	lodsw
	xchg	ah,al
	push	ax
	mov	dl,al
	mov	ah,2
	int	21h
	pop	ax
	mov	dl,ah
	mov	ah,2
	int	21h
	loop	te1
	mov	dx,offset m_end
	jmp	say
tell	endp

options	proc	near
	push	ds
	push	es
	push	cs
	pop	es
	lds	bx,packet
	lds	si,[bx+18]
op1:	call	letter_
	jc	op9
	cmp	al,'/'
	jne	op1
	call	letter_
	jc	op9
	cmp	al,'P'
	je	op5
	cmp	al,'D'
	jne	op1
	call	letter_			; :
	jc	op9
	mov	di,offset name_
	mov	cx,8
op2:	call	letter_
	jc	op3
	cmp	al,' '
	jbe	op3
	stosb
	loop	op2
	jmp	op1
op3:	mov	al,' '
	rep	stosb
	jmp	op1
op5:	call	letter_
	jc	op9
	xor	bx,bx
op6:	call	letter_
	jc	op7
	sub	al,'0'
	cmp	al,9
	jbe	op6a
	sub	al,7
	cmp	al,10
	jb	op7
	cmp	al,15
	ja	op7
op6a:	shl	bx,4
	or	bl,al
	jmp	op6
op7:	mov	cs:ports,bx
	mov	cs:ports+2,0
	dec	si
	jmp	op1
op9:	pop	es
	pop	ds
	ret
options	endp

letter_	proc	near			; al = next, capital; CY at the end
	lodsb
	cmp	al,13
	je	le9
	cmp	al,10
	je	le9
	cmp	al,0
	je	le9
	cmp	al,'a'
	jb	le1
	cmp	al,'z'
	ja	le1
	sub	al,20h
le1:	clc
	ret
le9:	dec	si
	stc
	ret
letter_	endp

code	ends
	end
