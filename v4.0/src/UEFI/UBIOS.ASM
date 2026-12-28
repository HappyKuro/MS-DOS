	page	,132
	title	UBIOS - real-mode side of the UEFI loader

;	UBIOS.ASM - the BIOS that MS-DOS finds on a UEFI computer
;
;	UEFI computers have no BIOS interrupts. BOOTX64.EFI copies this code to
;	the end of conventional memory and points the interrupt vectors at it.
;	The timer, the clock count and the keyboard buffer are handled here. For
;	everything else SVC switches the CPU to 64-bit mode, where BOOTX64.C does
;	the work with the computer's own UEFI firmware, and then returns.
;
;	DOS itself always runs in real mode, directly on the CPU.
;
;	Assembled by MASM 5.10 into UBIOS.BIN. MAKEUEFI.PS1 puts that file into
;	BOOTX64.EFI. The data comes first because MASM 5.10 needs to know the
;	size of a variable before the code that uses it.

	.386P

SVC_TICK	equ	100h			; not interrupts, but requests to
SVC_WAIT	equ	101h			; BOOTX64.C in the same way
SVC_POLL	equ	102h

BDA	equ	40h				; BIOS data area, and offsets in it
KB_HEAD	equ	1Ah
KB_TAIL	equ	1Ch
KB_FLAG	equ	17h
TICKS	equ	6Ch
MIDNITE	equ	70h
KB_FIRST equ	80h
KB_END	equ	82h
DAYTICKS equ	1800B0h				; timer ticks in a day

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

;---------------------------------------------------------------------------
; Shared with BOOTX64.C (structure UBIOS there). The two layouts must match.
;---------------------------------------------------------------------------
magic	db	'UBIOS 1',0
	dw	offset to_real			; entry from 64-bit mode
	dw	offset vectors
	dw	offset target64
	dw	offset sysconf
	dw	offset diskparm
	dw	offset ub_end
	dw	offset gdt
	dw	offset ignore

f_svc	dd	0				; interrupt number or SVC_ request
f_eax	dd	0				; the caller's registers
f_ebx	dd	0
f_ecx	dd	0
f_edx	dd	0
f_esi	dd	0
f_edi	dd	0
f_ebp	dd	0
f_ds	dw	0
f_es	dw	0
f_fs	dw	0
f_gs	dw	0
f_ss	dw	0				; the stack has IP, CS and the flags
f_sp	dw	0
f_flags	dw	0
f_owed	dw	0				; timer ticks DOS has not had yet
f_ticks	dd	0				; timer ticks DOS has had
f_deaf	dw	0				; 1 = a program keeps INT 8 to itself
burst	dw	0				; ticks left in this round
f_sent	dd	0				; ticks sent from here

fw_cr0	dd	0				; the firmware's CPU settings
fw_cr4	dd	0
fw_efer	dd	0
fw_cr3	dd	0
dos_cr0	dd	0				; and those of DOS
dos_cr4	dd	0
dos_efer dd	0
gdtr	dw	27h
	dd	0
jump64	dd	0				; address of STUB64 below, selector
	dw	08h
jumprm	dw	offset tr1			; back to real mode
	dw	0
f_mouse	dw	0				; 1 = the mouse moved, or a button changed
m_stat	dw	0				; what a PS/2 mouse would send
m_x	dw	0
m_y	dw	0
m_call	dd	0				; the mouse driver's routine
m_busy	dw	0

	align	4
gdt	dw	0,0,0,0
	dw	0FFFFh,0,9A00h,00AFh		; 08h 64-bit code
	dw	0FFFFh,0,9200h,00CFh		; 10h all memory, data
	dw	0FFFFh,0,9A00h,0		; 18h this segment, 16-bit code
	dw	0FFFFh,0,9200h,0		; 20h this segment, data

rm_idt	dw	3FFh,0,0

; Interrupt vectors. All others get IGNORE.
vectors	dw	08h,offset int08
	dw	09h,offset irq_lo
	dw	0Ah,offset irq_lo
	dw	0Bh,offset irq_lo
	dw	0Ch,offset irq_lo
	dw	0Dh,offset irq_lo
	dw	0Eh,offset irq_lo
	dw	0Fh,offset irq_lo
	dw	10h,offset int10
	dw	11h,offset int11
	dw	12h,offset int12
	dw	13h,offset int13
	dw	14h,offset int14
	dw	15h,offset int15
	dw	16h,offset int16
	dw	17h,offset int17
	dw	18h,offset int18
	dw	19h,offset int19
	dw	1Ah,offset int1A
	dw	1Eh,offset diskparm
	dw	70h,offset irq_rtc
	dw	71h,offset irq_hi
	dw	72h,offset irq_hi
	dw	73h,offset irq_hi
	dw	74h,offset irq_hi
	dw	75h,offset irq_hi
	dw	76h,offset irq_hi
	dw	77h,offset irq_hi
	dw	0FFFFh

; INT 15h, AH=C0h: an AT, second interrupt controller, real-time clock
sysconf	dw	8
	db	0FCh,1,0,60h,0,0,0,0

; Diskette parameters for INT 1Eh, 1.44 MB
diskparm db	0AFh,2,25h,2,18,1Bh,0FFh,6Ch,0F6h,0Fh,8

;---------------------------------------------------------------------------
; SVC - let the 64-bit side do an interrupt
;	Stack: request number, then IP, CS and flags of the caller
;---------------------------------------------------------------------------
svc:	cli
	push	ds
	push	cs
	pop	ds
	mov	f_eax,eax
	mov	f_ebx,ebx
	mov	f_ecx,ecx
	mov	f_edx,edx
	mov	f_esi,esi
	mov	f_edi,edi
	mov	f_ebp,ebp
	pop	f_ds
	pop	word ptr f_svc
	mov	f_es,es
	mov	f_fs,fs
	mov	f_gs,gs
	mov	f_ss,ss
	mov	f_sp,sp
	mov	bp,sp
	mov	ax,[bp+4]
	mov	f_flags,ax
	cld

	mov	eax,cr0
	mov	dos_cr0,eax
	GETCR4
	mov	dos_cr4,eax
	mov	ecx,0C0000080h			; EFER
	RDMSR
	mov	dos_efer,eax
	lgdt	fword ptr gdtr
	mov	eax,fw_cr4
	SETCR4
	mov	eax,fw_cr3
	mov	cr3,eax
	mov	eax,fw_efer
	xor	edx,edx
	WRMSR
	mov	eax,fw_cr0
	mov	cr0,eax				; 64-bit mode starts here
	db	66h				; far jump with a 32-bit offset
	jmp	dword ptr jump64
stub64	db	0FFh,25h,0,0,0,0		; 64-bit code: JMP [TARGET64]
target64 dd	0,0

;---------------------------------------------------------------------------
; TO_REAL - back from 64-bit mode, in a 16-bit segment that is this one
;---------------------------------------------------------------------------
to_real:
	mov	ax,20h
	mov	ds,ax
	mov	es,ax
	mov	fs,ax
	mov	gs,ax
	mov	ss,ax
	mov	eax,cr0
	and	eax,7FFFFFFFh			; paging off: 64-bit mode ends here
	mov	cr0,eax
	mov	ecx,0C0000080h
	mov	eax,dos_efer
	xor	edx,edx
	WRMSR
	mov	eax,dos_cr4
	SETCR4
	mov	eax,dos_cr0
	mov	cr0,eax				; real mode
	jmp	dword ptr jumprm
tr1:	mov	ax,cs
	mov	ds,ax
	lidt	fword ptr rm_idt
	mov	ss,f_ss
	mov	sp,f_sp
	mov	bp,sp
	mov	ax,f_flags
	mov	[bp+4],ax
	mov	ebx,f_ebx
	mov	ecx,f_ecx
	mov	edx,f_edx
	mov	esi,f_esi
	mov	edi,f_edi
	mov	ebp,f_ebp
	mov	es,f_es
	mov	fs,f_fs
	mov	gs,f_gs
	mov	eax,f_eax
	mov	ds,f_ds

; Timer interrupts can't get through while the firmware works. The 64-bit side
; knows from the CPU's clock how many DOS has missed.
	cmp	cs:f_owed,0
	jne	short tr2
tr1a:	cmp	cs:f_mouse,0
	jne	short trm
	iret
tr2:	cmp	cs:burst,0			; already doing it?
	jne	short tr5
	push	bp				; not if the caller has interrupts off
	mov	bp,sp
	test	byte ptr [bp+7],2
	pop	bp
	jz	short tr5
	mov	cs:burst,4			; 4 at a time, so the caller always gets
tr3:	mov	cs:f_deaf,1			; to run in between
	inc	cs:f_sent
	int	8				; INT08 clears F_DEAF and sets F_OWED
	cli
	cmp	cs:f_deaf,0
	jne	short tr4
	dec	cs:burst
	jz	short tr5
	cmp	cs:f_owed,0
	jne	short tr3
tr4:	mov	cs:burst,0
tr5:	jmp	short tr1a

; A mouse that is moved causes no interrupt either, so call the mouse driver as
; the BIOS does after IRQ 12: the caller must have interrupts on.
trm:	push	bp
	mov	bp,sp
	test	byte ptr [bp+7],2
	pop	bp
	jz	short trn
	cmp	cs:m_busy,0
	jne	short trn
	mov	cs:m_busy,1
	mov	cs:f_mouse,0
	pushad
	push	ds
	push	es
	push	cs:m_stat
	push	cs:m_x
	push	cs:m_y
	push	0
	call	dword ptr cs:m_call
	add	sp,8
	cli
	pop	es
	pop	ds
	popad
	mov	cs:m_busy,0
trn:	iret

;---------------------------------------------------------------------------
; Interrupts for the 64-bit side
;---------------------------------------------------------------------------
int10:	push	10h
	jmp	svc
int13:	push	13h
	jmp	svc
int14:	push	14h
	jmp	svc
int15:	push	15h
	jmp	svc
int17:	push	17h
	jmp	svc
int18:	push	18h
	jmp	svc
int19:	push	19h
	jmp	svc
do_tick: push	SVC_TICK
	jmp	svc
do_wait: push	SVC_WAIT
	jmp	svc
do_poll: push	SVC_POLL
	jmp	svc

;---------------------------------------------------------------------------
; Hardware interrupts
;---------------------------------------------------------------------------
int08:	push	ds
	push	eax
	mov	ax,BDA
	mov	ds,ax
	mov	eax,ds:[TICKS]
	inc	eax
	cmp	eax,DAYTICKS
	jb	short i08a
	xor	eax,eax
	mov	byte ptr ds:[MIDNITE],1
i08a:	mov	ds:[TICKS],eax
	inc	cs:f_ticks
	mov	cs:f_deaf,0
	pushf					; keyboard and screen
	push	cs
	call	do_tick
	int	1Ch				; for programs that want the timer
	cli
	mov	al,20h
	out	20h,al
	pop	eax
	pop	ds
	iret

; The real-time clock, on computers without a working 8254 timer. SVC sends DOS
; the timer ticks that are due.
irq_rtc: push	ax
	mov	al,0Ch				; it wants to know that we noticed
	out	70h,al
	in	al,71h
	mov	al,20h
	out	0A0h,al
	out	20h,al
	pop	ax
	sti
	pushf
	push	cs
	call	do_poll
	iret

irq_hi:	push	ax
	mov	al,20h
	out	0A0h,al
	out	20h,al
	pop	ax
	iret
irq_lo:	push	ax
	mov	al,20h
	out	20h,al
	pop	ax
ignore:	iret

;---------------------------------------------------------------------------
; Equipment, memory size
;---------------------------------------------------------------------------
int11:	push	ds
	mov	ax,BDA
	mov	ds,ax
	mov	ax,ds:[10h]
	pop	ds
	iret
int12:	push	ds
	mov	ax,BDA
	mov	ds,ax
	mov	ax,ds:[13h]
	pop	ds
	iret

;---------------------------------------------------------------------------
; INT 16h, keyboard. The 64-bit side puts keys in the BIOS buffer.
;---------------------------------------------------------------------------
int16:	push	ds
	push	bx
	mov	bx,BDA
	mov	ds,bx
	and	ah,0EFh				; 10h-12h are the same as 00h-02h
	jz	short k_read
	dec	ah
	jz	short k_test
	dec	ah
	jz	short k_flags
	cmp	ah,3				; 05h
	je	short k_store
k_done:	pop	bx
	pop	ds
	iret

k_flags: mov	al,ds:[KB_FLAG]
	jmp	k_done

k_read:	cli					; wait for a key and take it
	mov	bx,ds:[KB_HEAD]
	cmp	bx,ds:[KB_TAIL]
	jne	short k_take
	sti
	pushf
	push	cs
	call	do_wait
	jmp	k_read
k_take:	mov	ax,[bx]
	call	k_next
	mov	ds:[KB_HEAD],bx
	jmp	k_done

k_test:	cli					; is there one? Zero flag: no
	mov	bx,ds:[KB_HEAD]
	cmp	bx,ds:[KB_TAIL]
	jne	short k_have
	pushf
	push	cs
	call	do_poll
	mov	bx,ds:[KB_HEAD]
	cmp	bx,ds:[KB_TAIL]
	jne	short k_have
	pop	bx
	pop	ds
	push	bp
	mov	bp,sp
	or	byte ptr [bp+6],40h
	pop	bp
	iret
k_have:	mov	ax,[bx]
	pop	bx
	pop	ds
	push	bp
	mov	bp,sp
	and	byte ptr [bp+6],0BFh
	pop	bp
	iret

k_store: push	dx				; put CX in the buffer
	cli
	mov	bx,ds:[KB_TAIL]
	mov	dx,bx
	call	k_next
	mov	al,1
	cmp	bx,ds:[KB_HEAD]
	je	short k_full
	xchg	bx,dx
	mov	[bx],cx
	mov	ds:[KB_TAIL],dx
	mov	al,0
k_full:	pop	dx
	jmp	k_done

k_next:	add	bx,2				; BX -> next place in the buffer
	cmp	bx,ds:[KB_END]
	jb	short k_n1
	mov	bx,ds:[KB_FIRST]
k_n1:	ret

;---------------------------------------------------------------------------
; INT 1Ah, clock. The tick count is here; date and time are not.
;---------------------------------------------------------------------------
int1A:	cmp	ah,1
	ja	short t_rtc
	push	ds
	push	ax
	mov	ax,BDA
	mov	ds,ax
	pop	ax
	je	short t_set
	cli
	mov	cx,ds:[TICKS+2]
	mov	dx,ds:[TICKS]
	mov	al,ds:[MIDNITE]
	jmp	short t_done
t_set:	cli
	mov	ds:[TICKS+2],cx
	mov	ds:[TICKS],dx
t_done:	mov	byte ptr ds:[MIDNITE],0
	pop	ds
	iret
t_rtc:	push	1Ah
	jmp	svc

ub_end	label	byte
CODE	ends
	end
