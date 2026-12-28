;	CORE64.ASM - the 64-bit half of DOS64
;
;	Assemble with 64-bit MASM (ML64); MASM 5.10 cannot. MAKE64.CMD does that
;	and writes the result to CORE64.INC, which DOS64.ASM includes. So the
;	normal DOS build needs only the tools in SRC\TOOLS.
;
;	DOS64.ASM loads this code below 1 MB and enters it in long mode with all
;	memory below 4 GB mapped one to one. The code finds its own address (it
;	uses only RIP-relative references), so it runs wherever DOS loaded it.
;
;	It does three things:
;	  - loads a 64-bit program (PE32+) into memory above 1 MB and runs it
;	  - passes the program's INT 21h, 10h and 16h calls to real mode
;	  - passes hardware interrupts to the real-mode BIOS and DOS handlers
;
;	Interrupts are off whenever this code changes shared state. CALL_REAL is
;	the only way to real mode and back.

	option	casemap:none

SEL_DATA	equ	10h			; flat data
SEL_CODE16	equ	18h			; DOS64's own segment, 16-bit code

BUFSIZE		equ	8000h			; transfer buffer below 1 MB
DTAOFF		equ	BUFSIZE			; DTA for find first/next, after the buffer
MAXREG		equ	32			; memory regions
MAXUSED		equ	128			; allocated blocks
GB		equ	40000000h

; Shared with DOS64.ASM. The two layouts must match.
SH	struct	1
rm_off	dd	?				; where to enter the 16-bit code
op	dd	?				; 0 = do an interrupt, 1 = exit
intno	dd	?
r_eax	dd	?
r_ebx	dd	?
r_ecx	dd	?
r_edx	dd	?
r_esi	dd	?
r_edi	dd	?
r_ebp	dd	?
r_ds	dw	?
r_es	dw	?
r_flags	dd	?				; in: 200h = run with interrupts on
buf_lin	dd	?				; transfer buffer, linear address
buf_seg	dd	?				;   and segment
tab_lin	dd	?				; page tables, IDT and first stack
e820	dd	?				; BIOS memory map, 20 bytes per entry
e820n	dd	?
ext_kb	dd	?				; INT 15h, AH=88h
name_p	dd	?				; program name, or 0
cmd_p	dd	?				; its command line, ends in 0
exitc	dd	?
SH	ends

; Registers saved on the stack for every interrupt
FR	struct	1
f_r15	dq	?
f_r14	dq	?
f_r13	dq	?
f_r12	dq	?
f_r11	dq	?
f_r10	dq	?
f_r9	dq	?
f_r8	dq	?
f_rbp	dq	?
f_rdi	dq	?
f_rsi	dq	?
f_rbx	dq	?
f_rdx	dq	?
f_rcx	dq	?
f_rax	dq	?
f_vec	dq	?
f_rip	dq	?				; one slot later if there is an error code
f_cs	dq	?
f_flags	dq	?
f_rsp	dq	?
f_ss	dq	?
FR	ends

	.code

;---------------------------------------------------------------------------
; Header. DOS64.ASM jumps to +0 the first time and to +8 after each real-mode
; call, and stores the address of the shared area at +10h.
;---------------------------------------------------------------------------
core:	jmp	first
	align	8
	jmp	resume
	align	8
h_shared dq	0

;---------------------------------------------------------------------------
; First entry
;---------------------------------------------------------------------------
first:	mov	eax,SEL_DATA
	mov	ds,eax
	mov	es,eax
	mov	ss,eax
	mov	fs,eax
	mov	gs,eax
	mov	rbx,h_shared
	mov	eax,[rbx].SH.tab_lin
	lea	rsp,[rax+8000h]
	mov	core_sp,rsp
	fninit
	call	build_idt
	lidt	fword ptr idtr
	call	mem_init
	mov	eax,[rbx].SH.buf_lin
	add	eax,DTAOFF
	mov	dta,rax
	sti
	mov	eax,[rbx].SH.name_p
	test	eax,eax
	jnz	run

	lea	rsi,m_mem			; no program: report and leave
	call	print
	mov	rax,mem_total
	shr	rax,20
	call	print_dec
	lea	rsi,m_mb
	call	print
	xor	eax,eax
	jmp	quit
run:	jmp	load

;---------------------------------------------------------------------------
; CALL_REAL - do what the shared area asks for in real mode, then come back.
; Everything but the flags and RAX is preserved.
;---------------------------------------------------------------------------
call_real proc
	pushfq
	cli
	push	rbx
	push	rcx
	push	rdx
	push	rsi
	push	rdi
	push	rbp
	push	r8
	push	r9
	push	r10
	push	r11
	push	r12
	push	r13
	push	r14
	push	r15
	mov	saved_sp,rsp
	mov	rbx,h_shared
	mov	eax,[rbx].SH.rm_off
	push	SEL_CODE16
	push	rax
	retfq					; to TO_REAL in DOS64.ASM

resume::mov	eax,SEL_DATA
	mov	ds,eax
	mov	es,eax
	mov	ss,eax
	mov	fs,eax
	mov	gs,eax
	mov	rsp,saved_sp
	lidt	fword ptr idtr
	pop	r15
	pop	r14
	pop	r13
	pop	r12
	pop	r11
	pop	r10
	pop	r9
	pop	r8
	pop	rbp
	pop	rdi
	pop	rsi
	pop	rdx
	pop	rcx
	pop	rbx
	popfq
	ret
call_real endp

;---------------------------------------------------------------------------
; Interrupt table
;---------------------------------------------------------------------------
set_gate proc					; ECX = vector, RAX = handler
	mov	rdx,rcx
	shl	rdx,4
	add	rdx,idt_base
	mov	word ptr [rdx],ax
	mov	word ptr [rdx+2],8
	mov	word ptr [rdx+4],8E00h		; interrupt gate: interrupts off
	shr	rax,16
	mov	word ptr [rdx+6],ax
	shr	rax,16
	mov	dword ptr [rdx+8],eax
	mov	dword ptr [rdx+12],0
	ret
set_gate endp

build_idt proc
	mov	eax,[rbx].SH.tab_lin
	add	eax,6000h
	mov	idt_base,rax
	xor	ecx,ecx
bi1:	lea	rax,int_bad
	cmp	ecx,20h
	jae	bi2
	mov	eax,ecx				; 00h-1Fh: 16-byte stubs
	shl	eax,4
	lea	r8,stubs
	add	rax,r8
	jmp	bi4
bi2:	mov	edx,ecx
	sub	edx,70h
	cmp	edx,8
	jae	bi3
	mov	eax,edx				; 70h-77h: IRQ 8-15
	shl	eax,4
	lea	r8,stubs70
	add	rax,r8
bi3:	cmp	ecx,21h
	jne	bi4
	lea	rax,int_dos
bi4:	call	set_gate
	inc	ecx
	cmp	ecx,100h
	jb	bi1
	ret
build_idt endp

	align	16
stubs	label	byte
v	=	0
	repeat	32
	align	16
	push	v
	jmp	common
v	=	v + 1
	endm
	align	16
stubs70	label	byte
v	=	70h
	repeat	8
	align	16
	push	v
	jmp	common
v	=	v + 1
	endm
	align	16
int_dos: push	21h
	jmp	common
int_bad: push	100h

;---------------------------------------------------------------------------
; Every interrupt arrives here
;---------------------------------------------------------------------------
common:	push	rax
	push	rcx
	push	rdx
	push	rbx
	push	rsi
	push	rdi
	push	rbp
	push	r8
	push	r9
	push	r10
	push	r11
	push	r12
	push	r13
	push	r14
	push	r15
	cld
	mov	rbp,rsp
	mov	rbx,h_shared
	mov	r12d,[rbx].SH.buf_lin
	mov	eax,dword ptr [rbp].FR.f_vec
	cmp	eax,21h
	je	dos
	cmp	eax,16h
	je	bios
	cmp	eax,10h
	je	vec10
	cmp	eax,100h
	jae	fault
	cmp	eax,70h
	jae	irq
	cmp	eax,8
	jb	fault
	cmp	eax,0Fh
	je	irq
	ja	fault

; The BIOS leaves IRQ 0-7 on vectors 08h-0Fh, which the CPU also uses for
; exceptions. The interrupt controller knows which one this is.
	mov	ecx,eax
	sub	ecx,8
	mov	al,0Bh				; read the in-service register
	out	20h,al
	in	al,20h
	movzx	edx,al
	mov	al,0Ah				; back to its usual setting
	out	20h,al
	bt	edx,ecx
	jnc	fault

irq:	mov	eax,dword ptr [rbp].FR.f_vec
	mov	[rbx].SH.intno,eax
	mov	[rbx].SH.op,0
	mov	[rbx].SH.r_flags,0
	call	call_real

iret_out:
	pop	r15
	pop	r14
	pop	r13
	pop	r12
	pop	r11
	pop	r10
	pop	r9
	pop	r8
	pop	rbp
	pop	rdi
	pop	rsi
	pop	rbx
	pop	rdx
	pop	rcx
	pop	rax
	add	rsp,8
	iretq

;---------------------------------------------------------------------------
; INT 10h and 16h: registers only
;---------------------------------------------------------------------------
vec10:	mov	rcx,[rbp].FR.f_rip		; INT 10h or a floating-point error?
	cmp	word ptr [rcx-2],10CDh
	jne	fault
	mov	eax,10h
bios:	mov	r13d,eax
	call	put_regs
	mov	[rbx].SH.intno,r13d
	call	call_real
	call	get_regs
	mov	eax,[rbx].SH.r_eax
	mov	[rbp].FR.f_rax,rax
	jmp	iret_out

;---------------------------------------------------------------------------
; INT 21h
;---------------------------------------------------------------------------
dos:	movzx	eax,byte ptr [rbp].FR.f_rax+1	; AH
	cmp	eax,6Ch
	ja	d_bad
	lea	r10,fnclass
	movzx	eax,byte ptr [r10+rax]
	lea	r10,jtab
	movsxd	rax,dword ptr [r10+rax*4]
	add	rax,r10
	jmp	rax

	align	4
jtab	dd	d_bad-jtab, d_regs-jtab, d_name-jtab, d_dollar-jtab
	dd	d_line-jtab, d_read-jtab, d_write-jtab, d_cwd-jtab
	dd	d_first-jtab, d_next-jtab, d_setdta-jtab, d_getdta-jtab
	dd	d_ren-jtab, d_alloc-jtab, d_free-jtab, d_size-jtab
	dd	d_exit-jtab, d_seek-jtab, d_ioctl-jtab, d_ftime-jtab

; What each function needs. 0 = not available to 64-bit programs.
;		 0  1  2  3  4  5  6  7  8  9  A  B  C  D  E  F
fnclass	db	16, 1, 1, 1, 1, 1, 1, 1, 1, 3, 4, 1, 0, 1, 1, 0	; 00
	db	 0, 0, 0, 0, 0, 0, 0, 0, 0, 1,10, 0, 0, 0, 0, 0	; 10
	db	 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1,11	; 20
	db	 1, 0, 0, 1, 0, 0, 1, 0, 0, 2, 2, 2, 2, 2, 1, 5	; 30
	db	 6, 2,17, 2,18, 1, 1, 7,13,14,15, 0,16, 1, 8, 9	; 40
	db	 0, 1, 0, 0, 1, 0,12,19, 0, 1, 0, 2, 1, 0, 0, 0	; 50
	db	 0, 0, 1, 0, 0, 0, 1, 1, 1, 0, 0, 0, 0		; 60

d_bad:	mov	eax,1				; invalid function
d_fail:	mov	[rbp].FR.f_rax,rax
	or	dword ptr [rbp].FR.f_flags,1
	jmp	iret_out
d_ok:	and	dword ptr [rbp].FR.f_flags,not 1
	jmp	iret_out

d_ftime: cmp	byte ptr [rbp].FR.f_rax,1	; AL = 0 or 1 only
	ja	d_bad
	jmp	d_regs
d_ioctl: mov	al,byte ptr [rbp].FR.f_rax	; AL = 0, 1, 6 or 7 only
	cmp	al,1
	jbe	d_regs
	sub	al,6
	cmp	al,1
	ja	d_bad

d_regs:	call	put_regs
	call	dos_call
	call	get_regs
	jmp	iret_out

d_name:	mov	rsi,[rbp].FR.f_rdx		; RDX -> name
	mov	edi,r12d
	call	copyz
	jc	d_path
	call	put_regs
	mov	[rbx].SH.r_edx,0
	call	dos_call
	mov	eax,[rbx].SH.r_ecx
	mov	word ptr [rbp].FR.f_rcx,ax	; AH=43h returns the attributes in CX
	jmp	d_ret
d_path:	mov	eax,3				; path not found
	jmp	d_fail

d_ret:	call	put_result			; RAX and the flags only
	jmp	iret_out

d_dollar:
	mov	rsi,[rbp].FR.f_rdx		; RDX -> text that ends in $
dd1:	mov	edi,r12d
	xor	ecx,ecx
dd2:	mov	al,[rsi]
	cmp	al,'$'
	je	dd3
	mov	[rdi],al
	inc	rsi
	inc	rdi
	inc	ecx
	cmp	ecx,BUFSIZE
	jb	dd2
dd3:	mov	r13,rsi
	call	put_regs
	mov	[rbx].SH.r_eax,4000h
	mov	[rbx].SH.r_ebx,1
	mov	[rbx].SH.r_ecx,ecx
	mov	[rbx].SH.r_edx,0
	test	ecx,ecx
	jz	dd4
	call	dos_call
dd4:	mov	rsi,r13
	cmp	byte ptr [rsi],'$'
	jne	dd1
	jmp	d_ok

d_line:	mov	rsi,[rbp].FR.f_rdx		; RDX -> input buffer
	mov	edi,r12d
	movzx	ecx,byte ptr [rsi]
	add	ecx,2
	mov	r13d,ecx
	rep	movsb
	call	put_regs
	mov	[rbx].SH.r_edx,0
	call	dos_call
	mov	esi,r12d
	mov	rdi,[rbp].FR.f_rdx
	mov	ecx,r13d
	rep	movsb
	jmp	d_ok

; Read and write take a 64-bit count and work through the buffer in pieces.
d_read:	xor	r14d,r14d			; bytes done
	mov	r15,[rbp].FR.f_rcx
	mov	r13,[rbp].FR.f_rdx
d_rd1:	mov	ecx,BUFSIZE
	cmp	r15,rcx
	cmovb	rcx,r15
	call	put_regs
	mov	[rbx].SH.r_ecx,ecx
	mov	[rbx].SH.r_edx,0
	call	dos_call
	test	[rbx].SH.r_flags,1
	jnz	dw_err
	movzx	ecx,word ptr [rbx].SH.r_eax
	mov	edx,ecx
	mov	esi,r12d
	mov	rdi,r13
	rep	movsb
	mov	r13,rdi
	add	r14,rdx
	sub	r15,rdx
	jz	dw_done
	cmp	edx,[rbx].SH.r_ecx		; a short read ends it
	je	d_rd1
dw_done: mov	[rbp].FR.f_rax,r14
	jmp	d_ok
dw_err:	test	r14,r14				; keep what already worked
	jnz	dw_done
	jmp	d_ret

d_write: xor	r14d,r14d
	mov	r15,[rbp].FR.f_rcx
	mov	r13,[rbp].FR.f_rdx
dw1:	mov	ecx,BUFSIZE
	cmp	r15,rcx
	cmovb	rcx,r15
	mov	edx,ecx
	mov	rsi,r13
	mov	edi,r12d
	rep	movsb
	mov	r13,rsi
	call	put_regs
	mov	[rbx].SH.r_ecx,edx		; 0 bytes cuts the file off here
	mov	[rbx].SH.r_edx,0
	call	dos_call
	test	[rbx].SH.r_flags,1
	jnz	dw_err
	movzx	eax,word ptr [rbx].SH.r_eax
	add	r14,rax
	sub	r15,rax
	jz	dw_done
	cmp	eax,edx				; disk full
	je	dw1
	jmp	dw_done

d_cwd:	call	put_regs			; RSI -> 64 bytes
	mov	[rbx].SH.r_esi,0
	call	dos_call
	test	[rbx].SH.r_flags,1
	jnz	d_ret
	mov	esi,r12d
	mov	rdi,[rbp].FR.f_rsi
	mov	ecx,64
	rep	movsb
	jmp	d_ret

d_setdta: mov	rax,[rbp].FR.f_rdx
	mov	dta,rax
	jmp	d_ok
d_getdta: mov	rax,dta
	mov	[rbp].FR.f_rbx,rax
	jmp	d_ok

d_first: mov	rsi,[rbp].FR.f_rdx
	mov	edi,r12d
	call	copyz
	jc	d_path
d_next:	call	put_regs
	mov	[rbx].SH.r_eax,1A00h		; DOS uses a DTA below 1 MB
	mov	[rbx].SH.r_edx,DTAOFF
	call	dos_call
	cmp	byte ptr [rbp].FR.f_rax+1,4Fh
	jne	df1
	mov	rsi,dta				; find next needs the last result
	lea	edi,[r12+DTAOFF]
	mov	ecx,43
	rep	movsb
df1:	call	put_regs
	mov	[rbx].SH.r_edx,0
	call	dos_call
	test	[rbx].SH.r_flags,1
	jnz	d_ret
	lea	esi,[r12+DTAOFF]
	mov	rdi,dta
	mov	ecx,43
	rep	movsb
	jmp	d_ret

d_ren:	mov	rsi,[rbp].FR.f_rdx		; RDX -> old name, RDI -> new
	mov	edi,r12d
	call	copyz
	jc	d_path
	mov	rsi,[rbp].FR.f_rdi
	lea	edi,[r12+400h]
	call	copyz
	jc	d_path
	call	put_regs
	mov	[rbx].SH.r_edx,0
	mov	[rbx].SH.r_edi,400h
	call	dos_call
	jmp	d_ret

d_seek:	call	put_regs			; EDX = 32-bit offset
	mov	eax,dword ptr [rbp].FR.f_rdx
	mov	[rbx].SH.r_edx,eax
	shr	eax,16
	mov	[rbx].SH.r_ecx,eax
	call	dos_call
	test	[rbx].SH.r_flags,1
	jnz	d_ret
	movzx	eax,word ptr [rbx].SH.r_edx	; position in RAX
	shl	eax,16
	mov	ax,word ptr [rbx].SH.r_eax
	mov	[rbp].FR.f_rax,rax
	jmp	d_ok

d_alloc: mov	rcx,[rbp].FR.f_rbx		; RBX = bytes
	call	mem_alloc
	test	rax,rax
	jz	da1
	mov	[rbp].FR.f_rax,rax
	jmp	d_ok
da1:	call	mem_largest
	mov	[rbp].FR.f_rbx,rax
	mov	eax,8				; not enough memory
	jmp	d_fail

d_free:	mov	rdx,[rbp].FR.f_rdx		; RDX = address from AH=48h
	call	find_block
	jc	d_block
	mov	eax,n_used			; the last block takes its place
	dec	eax
	mov	n_used,eax
	shl	rax,4
	lea	r8,used
	add	rax,r8
	mov	rcx,[rax]
	mov	[r10],rcx
	mov	rcx,[rax+8]
	mov	[r10+8],rcx
	jmp	d_ok
d_block: mov	eax,9				; not a memory block
	jmp	d_fail

d_size:	mov	rdx,[rbp].FR.f_rdx		; RDX = address, RBX = new size
	call	find_block
	jc	d_block
	mov	rcx,[rbp].FR.f_rbx
	call	mem_resize
	jnc	d_ok
	mov	[rbp].FR.f_rbx,rax		; most it could be
	mov	eax,8
	jmp	d_fail

d_exit:	movzx	eax,byte ptr [rbp].FR.f_rax	; AH=4Ch: code in AL. AH=00h: 0
	xor	ecx,ecx
	cmp	byte ptr [rbp].FR.f_rax+1,0
	cmove	eax,ecx
quit:	cli
	mov	rbx,h_shared
	mov	[rbx].SH.exitc,eax
	mov	[rbx].SH.op,1
	call	call_real			; does not come back

;---------------------------------------------------------------------------
; Helpers for the calls above. RBX -> shared area, RBP -> saved registers.
;---------------------------------------------------------------------------
put_regs proc
	mov	eax,dword ptr [rbp].FR.f_rax
	mov	[rbx].SH.r_eax,eax
	mov	eax,dword ptr [rbp].FR.f_rbx
	mov	[rbx].SH.r_ebx,eax
	mov	eax,dword ptr [rbp].FR.f_rcx
	mov	[rbx].SH.r_ecx,eax
	mov	eax,dword ptr [rbp].FR.f_rdx
	mov	[rbx].SH.r_edx,eax
	mov	eax,dword ptr [rbp].FR.f_rsi
	mov	[rbx].SH.r_esi,eax
	mov	eax,dword ptr [rbp].FR.f_rdi
	mov	[rbx].SH.r_edi,eax
	mov	eax,dword ptr [rbp].FR.f_rbp
	mov	[rbx].SH.r_ebp,eax
	mov	eax,[rbx].SH.buf_seg
	mov	[rbx].SH.r_ds,ax
	mov	[rbx].SH.r_es,ax
	mov	[rbx].SH.r_flags,200h
	mov	[rbx].SH.op,0
	ret
put_regs endp

dos_call proc
	mov	[rbx].SH.intno,21h
	mov	[rbx].SH.r_flags,200h
	jmp	call_real
dos_call endp

get_regs proc					; upper halves stay as they were
	mov	eax,[rbx].SH.r_ebx
	mov	dword ptr [rbp].FR.f_rbx,eax
	mov	eax,[rbx].SH.r_ecx
	mov	dword ptr [rbp].FR.f_rcx,eax
	mov	eax,[rbx].SH.r_edx
	mov	dword ptr [rbp].FR.f_rdx,eax
	mov	eax,[rbx].SH.r_esi
	mov	dword ptr [rbp].FR.f_rsi,eax
	mov	eax,[rbx].SH.r_edi
	mov	dword ptr [rbp].FR.f_rdi,eax
get_regs endp					; falls through

put_result proc					; RAX = AX, plus carry and zero flags
	movzx	eax,word ptr [rbx].SH.r_eax
	mov	[rbp].FR.f_rax,rax
	mov	eax,[rbx].SH.r_flags
	and	eax,41h
	and	dword ptr [rbp].FR.f_flags,not 41h
	or	dword ptr [rbp].FR.f_flags,eax
	ret
put_result endp

copyz	proc					; RSI -> EDI, carry if over 255 long
	mov	ecx,256
cz1:	lodsb
	stosb
	test	al,al
	jz	cz2
	dec	ecx
	jnz	cz1
	stc
cz2:	ret					; TEST cleared the carry flag
copyz	endp

;---------------------------------------------------------------------------
; Memory
;---------------------------------------------------------------------------
mem_init proc
	cmp	[rbx].SH.ext_kb,-1		; from HIMEM.SYS: all of it is ours
	je	mi0
	mov	rax,100000h			; a RAM disk or cache at 1 MB?
	mov	rcx,'SORCIM'			; "MICROS": RAMDRIVE, SMARTDRV
	mov	rdx,0FFFFFFFFFFFFh
	and	rdx,[rax]
	cmp	rdx,rcx
	je	mi_busy
	mov	rcx,'KSIDV'			; "VDISK" at 1 MB + 3
	mov	rdx,0FFFFFFFFFFh
	and	rdx,[rax+3]
	cmp	rdx,rcx
	je	mi_busy

mi0:	lea	r8,regions
	xor	r9d,r9d				; regions found
	xor	r10d,r10d			; highest address
	mov	esi,[rbx].SH.e820
	mov	ecx,[rbx].SH.e820n
	mov	edi,[rbx].SH.ext_kb
	shl	rdi,10
	add	rdi,100000h			; end of what INT 15h, AH=88h reports
	test	ecx,ecx
	jnz	mi1
	mov	rax,100000h			; no memory map: use that
	mov	rdx,rdi
	call	mi_add
	jmp	mi5
mi1:	cmp	dword ptr [rsi+16],1		; usable RAM only
	jne	mi4
	mov	rax,[rsi]
	mov	rdx,[rsi+8]
	add	rdx,rax
	mov	r11,100000h
	cmp	rax,r11
	cmovb	rax,r11

; AH=88h stops at about 64 MB. If it reports less than 63 MB although there is
; more, a driver has taken the rest, so leave the memory up to 65 MB alone.
	cmp	[rbx].SH.ext_kb,0FC00h
	jae	mi3
	mov	r11d,4100000h
	cmp	rax,r11
	jae	mi3
	push	rax
	push	rdx
	cmp	rdx,rdi
	cmova	rdx,rdi
	call	mi_add
	pop	rdx
	pop	rax
	mov	r11d,4100000h
	mov	rax,r11
mi3:	call	mi_add
mi4:	add	rsi,20
	dec	ecx
	jnz	mi1
mi5:	mov	n_regions,r9d
	mov	r13,r10

; Map memory above 4 GB in 2 MB pages, one table for each GB
	mov	eax,GB-1
	add	r13,rax
	shr	r13,30				; GB to map
	cmp	r13,4
	jbe	mi8
	lea	rcx,[r13-4]
	shl	rcx,12
	call	mem_alloc			; first fit, so below 4 GB
	mov	rcx,rax
	shr	rcx,32
	jnz	mi_none
	test	rax,rax
	jz	mi_none
	mov	rdi,rax
	mov	esi,[rbx].SH.tab_lin
	mov	r11,4
mi6:	lea	rax,[rdi+3]
	mov	[rsi+1000h+r11*8],rax
	mov	rax,r11
	shl	rax,30
	or	rax,83h
	mov	ecx,512
mi7:	mov	[rdi],rax
	add	rdi,8
	add	rax,200000h
	dec	ecx
	jnz	mi7
	inc	r11
	cmp	r11,r13
	jb	mi6
	mov	rax,cr3
	mov	cr3,rax
mi8:	ret

mi_add:	mov	r11,8000000000h			; one 512 GB table is enough
	cmp	rdx,r11
	cmova	rdx,r11
	add	rax,0FFFh			; whole pages
	and	rax,-1000h
	and	rdx,-1000h
	cmp	rax,rdx
	jae	mi_a2
	cmp	r9d,MAXREG
	jae	mi_a2
	mov	[r8],rax
	mov	[r8+8],rdx
	add	r8,16
	inc	r9d
	cmp	rdx,r10
	cmova	r10,rdx
	sub	rdx,rax
	add	mem_total,rdx
mi_a2:	ret

mi_busy: lea	rsi,m_busy
	jmp	die
mi_none: lea	rsi,m_nomem
	jmp	die
mem_init endp

mem_alloc proc					; RCX = bytes. RAX = address or 0
	test	rcx,rcx
	jz	ma_no
	add	rcx,0FFFh
	jc	ma_no
	and	rcx,-1000h
	cmp	n_used,MAXUSED
	jae	ma_no
	lea	r8,regions
	mov	r9d,n_regions
ma1:	test	r9d,r9d
	jz	ma_no
	mov	rax,[r8]
ma2:	mov	rdx,rax
	add	rdx,rcx
	jc	ma5
	cmp	rdx,[r8+8]
	ja	ma5
	lea	r10,used
	mov	r11d,n_used
ma3:	test	r11d,r11d
	jz	ma6
	cmp	rax,[r10+8]
	jae	ma4
	cmp	rdx,[r10]
	jbe	ma4
	mov	rax,[r10+8]			; overlaps: try right after it
	jmp	ma2
ma4:	add	r10,16
	dec	r11d
	jmp	ma3
ma5:	add	r8,16
	dec	r9d
	jmp	ma1
ma6:	mov	[r10],rax
	mov	[r10+8],rdx
	inc	n_used
	ret
ma_no:	xor	eax,eax
	ret
mem_alloc endp

find_block proc					; RDX = address. R10 -> block, or carry
	lea	r10,used
	mov	ecx,n_used
fb1:	test	ecx,ecx
	jz	fb2
	cmp	[r10],rdx
	je	fb3
	add	r10,16
	dec	ecx
	jmp	fb1
fb2:	stc
	ret
fb3:	clc
	ret
find_block endp

gap_end	proc					; RAX = address. RDX = end of the free space
	lea	r8,regions			; there (RAX itself if there is none)
	mov	r9d,n_regions
	mov	rdx,rax
ge1:	test	r9d,r9d
	jz	ge5
	cmp	rax,[r8]
	jb	ge2
	cmp	rax,[r8+8]
	jb	ge3
ge2:	add	r8,16
	dec	r9d
	jmp	ge1
ge3:	mov	rdx,[r8+8]
	lea	r8,used
	mov	r9d,n_used
ge4:	test	r9d,r9d
	jz	ge5
	cmp	[r8],rax
	jb	ge6
	cmp	[r8],rdx
	cmovb	rdx,[r8]
	jmp	ge7
ge6:	cmp	[r8+8],rax			; RAX is inside this block
	ja	ge8
ge7:	add	r8,16
	dec	r9d
	jmp	ge4
ge8:	mov	rdx,rax
ge5:	ret
gap_end	endp

mem_largest proc				; RAX = largest free block
	xor	r11d,r11d
	lea	rsi,regions
	mov	ecx,n_regions
	call	ml_scan
	lea	rsi,used			; free space starts after a block
	add	rsi,8
	mov	ecx,n_used
	call	ml_scan
	mov	rax,r11
	ret
ml_scan: test	ecx,ecx
	jz	ml2
	mov	rax,[rsi]
	call	gap_end
	sub	rdx,rax
	cmp	rdx,r11
	cmova	r11,rdx
	add	rsi,16
	dec	ecx
	jmp	ml_scan
ml2:	ret
mem_largest endp

mem_resize proc					; R10 -> block, RCX = bytes. Carry and RAX =
	mov	rsi,rcx				; most it could be if that is too big
	add	rsi,0FFFh
	jc	mr1
	and	rsi,-1000h
	jz	mr1
	mov	rax,[r10+8]
	call	gap_end
	sub	rdx,[r10]			; size up to the next block
	cmp	rsi,rdx
	ja	mr2
	add	rsi,[r10]
	mov	[r10+8],rsi
	clc
	ret
mr1:	mov	rax,[r10+8]
	call	gap_end
	sub	rdx,[r10]
mr2:	mov	rax,rdx
	stc
	ret
mem_resize endp

;---------------------------------------------------------------------------
; Load and run a PE32+ program. This is an ordinary INT 21h user.
;---------------------------------------------------------------------------
load:	mov	edx,eax
	mov	eax,3D00h
	int	21h
	lea	rsi,m_open
	jc	die
	mov	r12d,eax			; R12 = file
	lea	rdx,hdr
	mov	ecx,40h
	call	read_all
	jc	ld_bad
	lea	r13,hdr
	cmp	word ptr [r13],'ZM'
	jne	ld_bad
	mov	edx,[r13+3Ch]
	call	seek
	lea	rdx,hdr
	mov	ecx,108h			; signature, file header, optional header
	call	read_all
	jc	ld_bad
	cmp	dword ptr [r13],4550h		; "PE"
	jne	ld_bad
	cmp	word ptr [r13+4],8664h		; x64
	jne	ld_bad
	cmp	word ptr [r13+18h],20Bh		; PE32+
	jne	ld_bad
	cmp	word ptr [r13+14h],0F0h		; size of the optional header
	jne	ld_bad
	lea	rsi,m_win			; imports DLLs?
	cmp	dword ptr [r13+18h+112+12],0
	jne	die

	mov	ecx,[r13+18h+56]		; image size
	mov	r14d,ecx
	mov	rbx,rcx
	mov	ah,48h
	int	21h
	lea	rsi,m_nomem
	jc	die
	mov	r15,rax				; R15 = where the program goes
	mov	rdi,rax
	mov	rcx,r14
	xor	eax,eax
	rep	stosb

	xor	edx,edx				; headers
	call	seek
	mov	ecx,[r13+18h+60]
	cmp	rcx,r14
	ja	ld_bad
	mov	rdx,r15
	call	read_all
	jc	ld_bad

	mov	eax,[r15+3Ch]			; sections
	lea	rdi,[r15+rax+108h]
	movzx	esi,word ptr [r13+6]
ld1:	test	esi,esi
	jz	ld3
	mov	ecx,[rdi+16]			; bytes in the file
	test	ecx,ecx
	jz	ld2
	mov	eax,[rdi+12]			; where they go
	lea	rdx,[rax+rcx]
	cmp	rdx,r14
	jbe	ld1a
	mov	rcx,r14				; file padding past the end of the image
	sub	rcx,rax
	jbe	ld_bad
ld1a:	push	rcx
	mov	edx,[rdi+20]
	call	seek
	pop	rcx
	mov	eax,[rdi+12]
	lea	rdx,[r15+rax]
	call	read_all
	jc	ld_bad
ld2:	add	rdi,40
	dec	esi
	jmp	ld1
ld3:	mov	ebx,r12d
	mov	ah,3Eh
	int	21h

	mov	r8,r15				; move it from its preferred address
	sub	r8,[r13+18h+24]
	jz	ld8
	mov	ecx,[r13+18h+112+44]		; size of the relocation table
	test	ecx,ecx
	jnz	ld4
	lea	rsi,m_fixed
	test	byte ptr [r13+16h],1		; no table because it can't move?
	jnz	die
	jmp	ld8
ld4:	mov	esi,[r13+18h+112+40]
	add	rsi,r15
	lea	r9,[rsi+rcx]
ld5:	lea	rax,[rsi+8]
	cmp	rax,r9
	ja	ld8
	mov	edx,[rsi]			; page
	mov	ecx,[rsi+4]			; block size
	cmp	ecx,8
	jbe	ld8
	lea	r10,[rsi+rcx]
	add	rdx,r15
	add	rsi,8
ld6:	cmp	rsi,r10
	jae	ld5
	movzx	eax,word ptr [rsi]
	add	rsi,2
	mov	ecx,eax
	and	eax,0FFFh
	shr	ecx,12
	jz	ld6
	cmp	ecx,10				; 64-bit address
	jne	ld7
	add	[rdx+rax],r8
	jmp	ld6
ld7:	cmp	ecx,3				; 32-bit address
	jne	ld_bad
	add	[rdx+rax],r8d
	jmp	ld6

ld8:	mov	rbx,[r13+18h+72]		; stack: 64 KB to 64 MB
	mov	eax,10000h
	cmp	rbx,rax
	cmovb	rbx,rax
	mov	eax,4000000h
	cmp	rbx,rax
	cmova	rbx,rax
	mov	r14,rbx
	mov	ah,48h
	int	21h
	lea	rsi,m_nomem
	jc	die
	lea	r14,[rax+r14]
	mov	rbx,h_shared
	mov	eax,[rbx].SH.cmd_p
	mov	info_cmd,rax
	mov	info_base,r15
	mov	rax,mem_total
	mov	info_mem,rax
	mov	eax,[r13+18h+16]		; entry point
	add	rax,r15
	lea	rcx,info
	lea	rsp,[r14-20h]			; 16-byte aligned, with home space
	xor	ebx,ebx
	xor	ebp,ebp
	call	rax
	mov	ah,4Ch				; returning means exit with that code
	int	21h

ld_bad:	lea	rsi,m_bad
	jmp	die

seek	proc					; EDX = position in file R12
	mov	ebx,r12d
	mov	eax,4200h
	int	21h
	ret
seek	endp

read_all proc					; RCX bytes to RDX, carry if there are fewer
	mov	ebx,r12d
	mov	ah,3Fh
	int	21h
	jc	ra1
	cmp	rax,rcx
ra1:	ret
read_all endp

;---------------------------------------------------------------------------
; Messages
;---------------------------------------------------------------------------
die:	mov	rsp,core_sp			; RSI -> message
	push	rsi
	lea	rsi,m_dos64
	call	print
	pop	rsi
	call	print
	mov	eax,255
	jmp	quit

print	proc					; RSI -> text that ends in 0
	mov	rdx,rsi
	xor	ecx,ecx
pr1:	cmp	byte ptr [rdx+rcx],1
	inc	rcx
	jnc	pr1
	dec	rcx
	mov	ebx,1
	mov	ah,40h
	int	21h
	mov	rbx,h_shared
	ret
print	endp

print_dec proc					; RAX = number
	lea	rsi,numend
	mov	ecx,10
pd1:	xor	edx,edx
	div	rcx
	add	dl,'0'
	dec	rsi
	mov	[rsi],dl
	test	rax,rax
	jnz	pd1
	jmp	print
print_dec endp

print_hex proc					; RAX = number, 16 digits
	lea	rsi,numend
	mov	ecx,16
ph1:	mov	edx,eax
	and	edx,15
	lea	r8,digits
	mov	dl,[r8+rdx]
	dec	rsi
	mov	[rsi],dl
	shr	rax,4
	dec	ecx
	jnz	ph1
	jmp	print
print_hex endp

; The program did something the CPU does not allow. Say what and where, then
; go back to DOS.
fault:	mov	r14d,dword ptr [rbp].FR.f_vec
	lea	r15,[rbp].FR.f_rip
	xor	r13d,r13d			; error code, for the vectors with one
	mov	eax,60227D00h			; 8, 10-14, 17, 21, 29 and 30
	bt	eax,r14d
	jnc	fa1
	cmp	r14d,20h
	jae	fa1
	mov	r13,[r15]
	add	r15,8
fa1:	mov	r15,[r15]
	mov	r12,cr2
	mov	rsp,core_sp
	lea	rsi,m_dos64
	call	print
	lea	rsi,m_int
	cmp	r14d,100h
	je	fa2
	lea	rsi,m_exc
	call	print
	mov	eax,r14d
	call	print_dec
	lea	rsi,m_code
	call	print
	mov	rax,r13
	call	print_hex
	lea	rsi,m_at
fa2:	call	print
	mov	rax,r15
	call	print_hex
	cmp	r14d,14
	jne	fa3
	lea	rsi,m_addr
	call	print
	mov	rax,r12
	call	print_hex
fa3:	lea	rsi,m_crlf
	call	print
	mov	eax,255
	jmp	quit

m_dos64	db	'DOS64: ',0
m_mem	db	'Memory for 64-bit programs: ',0
m_mb	db	' MB',13,10,0
m_open	db	'cannot open the program file',13,10,0
m_bad	db	'not a 64-bit (x64) program, or the file is damaged',13,10,0
m_win	db	'this program needs Windows',13,10,0
m_fixed	db	'this program cannot be moved; link it without /FIXED',13,10,0
m_nomem	db	'not enough extended memory',13,10,0
m_busy	db	'a RAM disk or disk cache is using extended memory',13,10,0
m_exc	db	'program stopped by CPU exception ',0
m_code	db	', code ',0
m_at	db	13,10,'       at ',0
m_int	db	'program used an interrupt that is not available, before ',0
m_addr	db	', using address ',0
m_crlf	db	13,10,0
digits	db	'0123456789ABCDEF'
numbuf	db	24 dup (0)
numend	db	0

	align	8
core_sp	dq	0
saved_sp dq	0
dta	dq	0
mem_total dq	0
idtr	dw	0FFFh
idt_base dq	0
	align	8
n_regions dd	0
n_used	dd	0

; What a program gets in RCX. Described in DOS64.TXT.
info	dd	40, 100h			; size, DOS64 version 1.00
info_cmd dq	0
info_base dq	0
info_mem dq	0
	dq	0

hdr	db	110h dup (0)
regions	dq	MAXREG*2 dup (0)
used	dq	MAXUSED*2 dup (0)

	end
