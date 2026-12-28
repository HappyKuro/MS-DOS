	page	,132
	title	DOS64 - run 64-bit programs under MS-DOS

;	DOS64.ASM - the 16-bit half of DOS64
;
;	Checks the computer, finds the program, and switches the CPU to 64-bit
;	(long) mode, where CORE64.ASM loads and runs it. When the 64-bit side
;	needs DOS, the BIOS or an interrupt handler, it comes back here
;	(TO_REAL), and this code calls the real-mode handler and returns.
;
;	DOS64.EXE is also the DOS stub of 64-bit programs (LINK /STUB). Then the
;	program is in the same file, after this code.
;
;	Everything is in one segment, so the file has no relocations. LINK /STUB
;	needs that, because it writes over the place where they would be.
;	The data comes first because MASM 5.10 needs to know the size of a
;	variable before the code that uses it.

	.386P

SEL_CODE64	equ	08h
SEL_DATA16	equ	20h

LOWPARA	equ	800h+100h+800h+10h		; tables, alignment, buffer, DTA
TABPARA	equ	800h				; size of the tables
STKSIZE	equ	400h
RMSTACK	equ	800h
MAXMAP	equ	32				; entries in the memory map
MAXXMS	equ	16				; most blocks from HIMEM.SYS

; Newer instructions than MASM 5.10 knows
CPUID	macro
	db	0Fh,0A2h
	endm
RDMSR	macro
	db	0Fh,32h
	endm
WRMSR	macro
	db	0Fh,30h
	endm
GETCR4	macro					;; MOV EAX,CR4
	db	0Fh,20h,0E0h
	endm
SETCR4	macro					;; MOV CR4,EAX
	db	0Fh,22h,0E0h
	endm

CODE	segment	para public use16 'CODE'
	assume	cs:CODE,ds:CODE,es:nothing,ss:nothing

start:	jmp	begin

;---------------------------------------------------------------------------
; Data
;---------------------------------------------------------------------------
m_use	db	'Runs a 64-bit program under MS-DOS.',13,10,13,10
	db	'DOS64 [drive:][path]filename [parameters]',13,10,13,10,'$'
m_cpu	db	'DOS64: this computer does not have a 64-bit processor',13,10,'$'
m_v86	db	'DOS64: cannot run while EMM386 or a similar program is active',13,10,'$'
m_mem	db	'DOS64: not enough memory',13,10,'$'
m_ext	db	'DOS64: no extended memory',13,10,'$'
m_a20	db	'DOS64: cannot switch on address line A20',13,10,'$'

	align	4
cs_lin	dd	0
core_lin dd	0
old_cr0	dd	0
old_cr4	dd	0
int_vec	dd	0
psp	dw	0
tab_seg	dw	0
a20_off	db	0
a20_xms	db	0				; HIMEM.SYS switched it on
	align	2
xms	dd	0				; entry of HIMEM.SYS, 0 = not loaded
xms_n	dw	0				; blocks we took
xms_h	dw	MAXXMS dup (0)
rm_idt	dw	3FFh,0,0
jump64	dd	0				; 64-bit side: offset, selector
	dw	SEL_CODE64
jumprm	dw	offset tr1			; this side: offset, segment
rm_cs	dw	0

gdt_ptr	dw	27h
gdt_lin	dd	0
	align	4
gdt	dw	0,0,0,0
	dw	0FFFFh,0,9A00h,00AFh		; 08h 64-bit code
	dw	0FFFFh,0,9200h,00CFh		; 10h all memory, data
gdt_c16	dw	0FFFFh,0,9A00h,0		; 18h this segment, 16-bit code
gdt_d16	dw	0FFFFh,0,9200h,0		; 20h this segment, data

; Shared with CORE64.ASM (structure SH there). The two layouts must match.
	align	4
shared	label	dword
sh_rm	dd	0
sh_op	dd	0
sh_int	dd	0
sh_eax	dd	0
sh_ebx	dd	0
sh_ecx	dd	0
sh_edx	dd	0
sh_esi	dd	0
sh_edi	dd	0
sh_ebp	dd	0
sh_ds	dw	0
sh_es	dw	0
sh_flags dd	0
sh_buf	dd	0
sh_bufseg dd	0
sh_tab	dd	0
sh_map	dd	0
sh_mapn	dd	0
sh_ext	dd	0
sh_name	dd	0
sh_cmd	dd	0
sh_exit	dd	0

own_name db	128 dup (0)
prog_name db	136 dup (0)
cmd_line db	130 dup (0)
hdr	db	40h dup (0)
map	db	MAXMAP*20 dup (0)
	align	2
rm_stack db	RMSTACK dup (0)

	align	16
core64	label	byte
	include	core64.inc

;---------------------------------------------------------------------------
; Checks. Up to ST1 this must run on an 8088.
;---------------------------------------------------------------------------
begin:	cld
	push	cs
	pop	ds
	mov	psp,es
	xor	ax,ax				; bits 12-15 of the flags: always 1 on
	push	ax				; an 8088, always 0 on a 286. As in
	popf					; CPUTYPE.INC, but in a .386 file that
	pushf					; macro gets jumps an 8088 can't run
	pop	ax
	and	ax,0F000h
	cmp	ax,0F000h
	je	short st0
	mov	ax,0F000h
	push	ax
	popf
	pushf
	pop	ax
	and	ax,0F000h
	jnz	short st1
st0:	mov	dx,offset m_cpu
	jmp	fail

st1:	pushfd					; can bit 21 of the flags change?
	pop	eax
	mov	ecx,eax
	xor	eax,200000h
	push	eax
	popfd
	pushfd
	pop	eax
	push	ecx
	popfd
	xor	eax,ecx
	test	eax,200000h
	jz	short st0			; no: no CPUID, so no 64-bit mode
	mov	eax,80000000h
	CPUID
	cmp	eax,80000001h
	jb	short st0
	mov	eax,80000001h
	CPUID
	test	edx,20000000h			; long mode
	jz	short st0

	smsw	ax				; EMM386 runs DOS in virtual 8086
	test	al,1				; mode, where we can't switch
	jz	short st2
	mov	dx,offset m_v86
	jmp	fail
st2:	mov	ax,4300h			; HIMEM.SYS or another XMS driver
	int	2Fh
	cmp	al,80h
	jne	short st3
	mov	ax,4310h
	int	2Fh
	mov	word ptr xms,bx
	mov	word ptr xms+2,es

st3:	mov	ax,psp				; keep only what we use; the stack
	mov	es,ax				; is the last segment
	mov	bx,ss
	sub	bx,ax
	add	bx,STKSIZE/16
	mov	ah,4Ah
	int	21h
	jc	short st4
	mov	bx,LOWPARA
	mov	ah,48h
	int	21h
	jnc	short st5
st4:	mov	dx,offset m_mem
	jmp	fail

;---------------------------------------------------------------------------
; Addresses for the 64-bit side
;---------------------------------------------------------------------------
st5:	movzx	eax,ax
	shl	eax,4
	add	eax,0FFFh			; page tables start on a page
	and	eax,0FFFFF000h
	mov	sh_tab,eax
	shr	eax,4
	mov	tab_seg,ax
	add	eax,TABPARA
	mov	sh_bufseg,eax
	shl	eax,4
	mov	sh_buf,eax

	xor	eax,eax
	mov	ax,cs
	mov	rm_cs,ax
	shl	eax,4
	mov	cs_lin,eax
	mov	gdt_c16+2,ax
	mov	gdt_d16+2,ax
	mov	ecx,eax
	shr	ecx,16
	mov	byte ptr gdt_c16+4,cl
	mov	byte ptr gdt_d16+4,cl
	mov	cx,offset gdt			; ECX was below 10h, so its upper
	add	ecx,eax				; half is 0
	mov	gdt_lin,ecx
	xor	ecx,ecx
	mov	cx,offset core64
	add	ecx,eax
	mov	core_lin,ecx
	xor	ecx,ecx
	mov	cx,offset shared
	add	ecx,eax
	mov	dword ptr core64+10h,ecx
	xor	ecx,ecx
	mov	cx,offset map
	add	ecx,eax
	mov	sh_map,ecx
	mov	word ptr sh_rm,offset to_real

	call	find_prog

;---------------------------------------------------------------------------
; Extended memory: the BIOS memory map, and what INT 15h, AH=88h reports
; (drivers that use extended memory lower that number). HIMEM.SYS owns all of
; it, so ask for its memory instead.
;---------------------------------------------------------------------------
	cmp	xms,0
	je	short mm0
	call	xms_take
	jmp	short mm3
mm0:	mov	ah,88h
	int	15h
	jnc	short mm1
	xor	ax,ax
mm1:	movzx	eax,ax
	mov	sh_ext,eax
	push	cs
	pop	es
	mov	di,offset map
	xor	ebx,ebx
mm2:	mov	eax,0E820h
	mov	edx,534D4150h			; "SMAP"
	mov	ecx,20
	int	15h
	jc	short mm3
	cmp	eax,534D4150h
	jne	short mm3
	add	di,20
	inc	sh_mapn
	cmp	sh_mapn,MAXMAP
	jae	short mm3
	or	ebx,ebx
	jnz	short mm2
mm3:	mov	eax,sh_mapn
	or	eax,sh_ext
	jnz	short mm4
	mov	dx,offset m_ext
	jmp	fail

;---------------------------------------------------------------------------
; Page tables: 4 GB one to one, in 2 MB pages
;	+0000 level 4, +1000 level 3, +2000 four level 2 tables, +6000 IDT,
;	+7000 first 64-bit stack
;---------------------------------------------------------------------------
mm4:	mov	es,tab_seg
	xor	di,di
	xor	eax,eax
	mov	cx,2000h
	rep	stosd
	mov	eax,sh_tab
	add	eax,1003h			; present, writable
	mov	es:[di-8000h],eax		; DI is 8000h now, so this is 0000
	mov	di,1000h
	mov	cx,4
pt1:	add	eax,1000h
	mov	es:[di],eax
	add	di,8
	loop	pt1
	mov	di,2000h
	mov	eax,83h				; present, writable, 2 MB page
	mov	cx,2048
pt2:	mov	es:[di],eax
	add	eax,200000h
	add	di,8
	loop	pt2

;---------------------------------------------------------------------------
; Ctrl-C ends the program; disk errors come back to it as DOS errors
;---------------------------------------------------------------------------
	mov	dx,offset int23
	mov	ax,2523h
	int	21h
	mov	dx,offset int24
	mov	ax,2524h
	int	21h

	cli
	call	a20_test
	adc	a20_off,0			; carry: it was off
	mov	eax,cr0
	mov	old_cr0,eax
	GETCR4
	mov	old_cr4,eax
	mov	eax,core_lin			; first entry
	jmp	short enter_long

m_a20x:	sti
	mov	dx,offset m_a20
	jmp	fail

;---------------------------------------------------------------------------
; ENTER_LONG - real mode to 64-bit mode, at EAX. Interrupts are off.
;---------------------------------------------------------------------------
enter_long:
	mov	jump64,eax
	call	a20_enable
	jc	short m_a20x
	lgdt	fword ptr gdt_ptr
	mov	eax,old_cr4
	or	eax,620h			; PAE, and SSE for the program
	SETCR4
	mov	eax,sh_tab
	mov	cr3,eax
	mov	ecx,0C0000080h			; EFER: long mode enable
	RDMSR
	or	eax,100h
	WRMSR
	mov	eax,old_cr0
	and	eax,9FFFFFF3h			; caches on, no FPU emulation
	or	eax,80000023h			; paging, protection, FPU
	mov	cr0,eax				; long mode starts here
	db	66h				; far jump with a 32-bit offset
	jmp	dword ptr jump64

;---------------------------------------------------------------------------
; TO_REAL - from 64-bit mode, in a 16-bit segment that is this one
;---------------------------------------------------------------------------
to_real:
	mov	ax,SEL_DATA16
	mov	ds,ax
	mov	es,ax
	mov	fs,ax
	mov	gs,ax
	mov	ss,ax
	mov	sp,offset rm_stack+RMSTACK
	mov	eax,cr0
	and	eax,7FFFFFFFh			; paging off: long mode ends here
	mov	cr0,eax
	mov	ecx,0C0000080h
	RDMSR
	and	eax,0FFFFFEFFh
	WRMSR
	mov	eax,old_cr4
	SETCR4
	mov	eax,old_cr0
	mov	cr0,eax				; real mode
	jmp	dword ptr jumprm
tr1:	mov	ax,cs
	mov	ds,ax
	mov	es,ax
	mov	gs,ax
	mov	ss,ax
	lidt	fword ptr rm_idt
	cmp	sh_op,0
	je	short tr2

	call	a20_restore			; the program has ended
	sti
	call	xms_free
	mov	al,byte ptr sh_exit
	mov	ah,4Ch
	int	21h

tr2:	mov	bx,word ptr sh_int		; same as an INT instruction
	shl	bx,2
	xor	ax,ax
	mov	fs,ax
	mov	eax,fs:[bx]
	mov	int_vec,eax
	push	word ptr sh_flags
	mov	eax,sh_eax
	mov	ebx,sh_ebx
	mov	ecx,sh_ecx
	mov	edx,sh_edx
	mov	esi,sh_esi
	mov	edi,sh_edi
	mov	ebp,sh_ebp
	mov	es,sh_es
	mov	ds,sh_ds
	call	dword ptr cs:int_vec
	cli
	pushf
	push	ds
	push	cs
	pop	ds
	mov	sh_eax,eax
	mov	sh_ebx,ebx
	mov	sh_ecx,ecx
	mov	sh_edx,edx
	mov	sh_esi,esi
	mov	sh_edi,edi
	mov	sh_ebp,ebp
	mov	sh_es,es
	pop	sh_ds
	pop	word ptr sh_flags
	cld
	mov	eax,core_lin
	add	eax,8				; second entry
	jmp	enter_long

fail:	call	xms_free
	mov	ah,9				; DX -> message
	int	21h
	mov	ax,4CFFh
	int	21h

;---------------------------------------------------------------------------
; Ctrl-C and disk errors
;---------------------------------------------------------------------------
int23	proc	far
	push	ax
	push	ds
	push	cs
	pop	ds
	call	a20_restore
	call	xms_free
	pop	ds
	pop	ax
	stc					; carry and RETF: DOS ends the program
	ret
int23	endp

int24:	mov	al,3				; fail the call
	iret

;---------------------------------------------------------------------------
; Address line 20. When it is off, memory at 1 MB is the same as at 0.
;---------------------------------------------------------------------------
a20_test proc	near				; carry if it is off
	push	ax
	push	ds
	push	es
	xor	ax,ax
	mov	ds,ax
	dec	ax
	mov	es,ax
	mov	al,ds:[4F0h]			; free for any program to use
	mov	ah,es:[500h]			; the byte 1 MB above it
	mov	byte ptr ds:[4F0h],0
	mov	byte ptr es:[500h],0FFh
	cmp	byte ptr ds:[4F0h],1
	cmc					; carry if it is now 0FFh
	mov	es:[500h],ah
	mov	ds:[4F0h],al
	pop	es
	pop	ds
	pop	ax
	ret
a20_test endp

a20_enable proc	near				; carry if that is impossible
	call	a20_test
	jnc	short ae2
	cmp	xms,0				; HIMEM.SYS counts: once on, once off
	je	short ae0
	cmp	a20_xms,0
	jne	short ae0
	inc	a20_xms
	mov	ah,5
	push	bx
	call	dword ptr xms
	pop	bx
	cli
	call	a20_test
	jnc	short ae2
ae0:
	mov	ax,2401h			; the BIOS way
	int	15h
	cli
	call	a20_test
	jnc	short ae2
	in	al,92h				; the PS/2 way
	or	al,2
	and	al,0FEh
	out	92h,al
	call	a20_test
	jnc	short ae2
	call	kb_wait				; the AT way
	mov	al,0D1h
	out	64h,al
	call	kb_wait
	mov	al,0DFh
	out	60h,al
	call	kb_wait
	mov	cx,0FFFFh
ae1:	call	a20_test
	jnc	short ae2
	loop	ae1
	stc
ae2:	ret
a20_enable endp

kb_wait	proc	near
	xor	cx,cx
kw1:	in	al,64h
	test	al,2
	loopnz	kw1
	ret
kb_wait	endp

a20_restore proc near
	cmp	a20_xms,0
	je	short ar0
	dec	a20_xms
	push	bx
	mov	ah,6
	call	dword ptr xms
	pop	bx
	ret
ar0:	cmp	a20_off,0
	je	short ar1
	mov	ax,2400h
	int	15h
	call	a20_test
	jc	short ar1
	in	al,92h
	and	al,0FCh
	out	92h,al
ar1:	ret
a20_restore endp

;---------------------------------------------------------------------------
; Memory from HIMEM.SYS: every free block of 64 KB or more. It can't describe
; memory above 4 GB, so nobody else uses that; it comes from the BIOS map.
;---------------------------------------------------------------------------
xms_take proc	near
	mov	di,offset map
xt3:	mov	ah,88h				; how large is the largest block?
	call	dword ptr xms
	or	eax,eax
	jnz	short xt4
	cmp	bl,80h				; an older driver
	jne	short xt0
	mov	ah,8
	call	dword ptr xms
	movzx	eax,ax
xt4:	cmp	eax,64
	jb	short xt0
	mov	esi,eax
	mov	edx,eax
	mov	ah,89h				; take it
	cmp	eax,65535
	ja	short xt5
	mov	ah,9
xt5:	call	dword ptr xms
	cmp	ax,1
	jne	short xt0
	mov	bx,xms_n
	inc	xms_n
	add	bx,bx
	mov	xms_h[bx],dx
	mov	ah,0Ch				; and where is it?
	call	dword ptr xms
	cmp	ax,1
	jne	short xt0
	mov	[di],bx
	mov	[di+2],dx
	mov	dword ptr [di+4],0
	shl	esi,10
	mov	[di+8],esi
	mov	dword ptr [di+12],0
	mov	dword ptr [di+16],1
	add	di,20
	inc	sh_mapn
	cmp	xms_n,MAXXMS
	jb	xt3

xt0:	cmp	sh_mapn,0			; nothing below 4 GB is not enough
	je	short xt10
	dec	sh_ext				; -1: all of the map is ours
	push	cs
	pop	es
	xor	ebx,ebx
xt1:	mov	eax,0E820h
	mov	edx,534D4150h			; "SMAP"
	mov	ecx,20
	int	15h
	jc	short xt10
	cmp	eax,534D4150h
	jne	short xt10
	cmp	dword ptr [di+4],0		; below 4 GB
	je	short xt2
	cmp	dword ptr [di+16],1		; not usable
	jne	short xt2
	add	di,20
	inc	sh_mapn
	cmp	sh_mapn,MAXMAP-1
	jae	short xt10
xt2:	or	ebx,ebx
	jnz	short xt1
xt10:	ret
xms_take endp

xms_free proc	near
	push	bx
	push	dx
xf1:	cmp	xms_n,0
	je	short xf2
	dec	xms_n
	mov	bx,xms_n
	add	bx,bx
	mov	dx,xms_h[bx]
	push	dx
	mov	ah,0Dh				; unlock, release
	call	dword ptr xms
	pop	dx
	mov	ah,0Ah
	call	dword ptr xms
	jmp	short xf1
xf2:	pop	dx
	pop	bx
	ret
xms_free endp

;---------------------------------------------------------------------------
; Find the program: in our own file, or named on the command line
;---------------------------------------------------------------------------
find_prog proc	near
	mov	es,psp				; our own name is after the environment
	mov	ax,es:[2Ch]
	or	ax,ax
	jz	short fp3
	mov	es,ax
	xor	di,di
	xor	al,al
	mov	cx,7FFFh
fp1:	repne	scasb
	jne	short fp3
	cmp	es:[di],al
	jne	short fp1
	add	di,3				; second 0 and a word
	mov	si,offset own_name
	mov	cx,127
fp2:	mov	al,es:[di]
	mov	[si],al
	inc	di
	inc	si
	or	al,al
	jz	short fp4
	loop	fp2
fp3:	jmp	fp7

fp4:	mov	dx,offset own_name
	mov	ax,3D00h
	int	21h
	jc	short fp3
	mov	bx,ax
	mov	dx,offset hdr
	mov	cx,40h
	mov	ah,3Fh
	int	21h
	mov	dx,word ptr hdr+3Ch
	mov	cx,word ptr hdr+3Eh
	mov	ax,4200h
	int	21h
	mov	word ptr hdr,0
	mov	dx,offset hdr
	mov	cx,6
	mov	ah,3Fh
	int	21h
	mov	ah,3Eh
	int	21h
	cmp	word ptr hdr,4550h		; "PE", and x64
	jne	short fp7
	cmp	word ptr hdr+4,8664h
	jne	short fp7
	mov	di,offset own_name		; it's us: everything typed is for it
	mov	es,psp
	mov	si,81h
	jmp	fp13

fp7:	mov	es,psp
	mov	si,81h
	call	skip
	cmp	al,'/'
	jne	short fp8
	mov	dx,offset m_use
	mov	ah,9
	int	21h
	mov	ax,4C00h
	int	21h
fp8:	cmp	al,0Dh
	jne	short fp9
	mov	dx,offset m_use			; no program: help, and the 64-bit
	mov	ah,9				; side says how much memory there is
	int	21h
	ret

fp9:	mov	di,offset prog_name
	xor	bx,bx				; BX -> last dot in the name
fp10:	mov	al,es:[si]
	cmp	al,' '
	jbe	short fp12
	mov	[di],al
	cmp	al,'.'
	jne	short fp10a
	mov	bx,di
fp10a:	cmp	al,'\'
	jne	short fp11
	xor	bx,bx
fp11:	inc	si
	inc	di
	jmp	fp10
fp12:	mov	byte ptr [di],0
	or	bx,bx
	jnz	short fp12a
	mov	word ptr [di],452Eh		; ".E"
	mov	word ptr [di+2],4558h		; "XE"
	mov	byte ptr [di+4],0
fp12a:	mov	di,offset prog_name

fp13:	xor	eax,eax				; DI -> name, ES:SI -> the rest
	mov	ax,di
	add	eax,cs_lin
	mov	sh_name,eax
	xor	eax,eax
	mov	ax,offset cmd_line
	add	eax,cs_lin
	mov	sh_cmd,eax
	call	skip
	mov	di,offset cmd_line
fp14:	mov	al,es:[si]
	cmp	al,0Dh
	je	short fp15
	mov	[di],al
	inc	si
	inc	di
	cmp	si,100h
	jb	fp14
fp15:	mov	byte ptr [di],0
	ret

skip:	mov	al,es:[si]			; skip blanks at ES:SI
	cmp	al,' '
	je	short sk1
	cmp	al,9
	jne	short sk2
sk1:	inc	si
	jmp	skip
sk2:	ret
find_prog endp

CODE	ends

STACK	segment	para stack 'STACK'
	db	STKSIZE dup (?)
STACK	ends

	end	start
