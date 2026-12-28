;	SWITCH64.ASM - from 64-bit mode to MS-DOS and back (ML64)
;
;	void run_dos(void *gdtr, UINT32 entry);
;
;	Continues DOS in real mode through TO_REAL in UBIOS.ASM. It returns when
;	DOS needs something: SVC in UBIOS.ASM comes back at DOS_BACK. The caller
;	has turned off interrupts and uses page tables that map all memory, below
;	4 GB so real mode can load them.

	option	casemap:none
	public	run_dos, dos_back

	.data
	align	16
fw_fx	db	512 dup (0)			; floating point and SSE registers
dos_fx	db	512 dup (0)
fw_sp	dq	0
fw_fs	dq	0				; FS and GS base addresses
fw_gs	dq	0
fw_cs	dq	0
fw_sels	dw	5 dup (0)
fw_gdt	db	10 dup (0)
fw_idt	db	10 dup (0)
started	db	0

	.code
run_dos	proc					; RCX -> limit and base of the GDT in
	pushfq					; UBIOS, EDX = offset of TO_REAL
	push	rbx
	push	rbp
	push	rsi
	push	rdi
	push	r12
	push	r13
	push	r14
	push	r15
	fxsave	fw_fx
	cmp	started,0
	jne	@f
	fxsave	dos_fx				; DOS starts with the same state
	mov	started,1
@@:	mov	r8,rcx
	mov	r9d,edx
	mov	ecx,0C0000100h
	rdmsr
	mov	dword ptr fw_fs,eax
	mov	dword ptr fw_fs+4,edx
	inc	ecx
	rdmsr
	mov	dword ptr fw_gs,eax
	mov	dword ptr fw_gs+4,edx
	xor	eax,eax
	mov	ax,cs
	mov	fw_cs,rax
	mov	fw_sels,ds
	mov	fw_sels+2,es
	mov	fw_sels+4,ss
	mov	fw_sels+6,fs
	mov	fw_sels+8,gs
	sgdt	fword ptr fw_gdt
	sidt	fword ptr fw_idt
	mov	fw_sp,rsp
	fxrstor	dos_fx
	lgdt	fword ptr [r8]
	push	18h
	push	r9
	retfq

dos_back::
	mov	eax,10h
	mov	ss,eax
	mov	rsp,fw_sp
	lgdt	fword ptr fw_gdt
	lidt	fword ptr fw_idt
	mov	ds,fw_sels
	mov	es,fw_sels+2
	mov	ss,fw_sels+4
	mov	fs,fw_sels+6
	mov	gs,fw_sels+8
	push	fw_cs
	lea	rax,back1
	push	rax
	retfq
back1:	mov	ecx,0C0000100h
	mov	eax,dword ptr fw_fs
	mov	edx,dword ptr fw_fs+4
	wrmsr
	inc	ecx
	mov	eax,dword ptr fw_gs
	mov	edx,dword ptr fw_gs+4
	wrmsr
	fxsave	dos_fx
	fxrstor	fw_fx
	pop	r15
	pop	r14
	pop	r13
	pop	r12
	pop	rdi
	pop	rsi
	pop	rbp
	pop	rbx
	popfq
	ret
run_dos	endp

	end
