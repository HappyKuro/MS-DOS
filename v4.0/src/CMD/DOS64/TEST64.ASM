;	TEST64.ASM - checks DOS64 from inside a 64-bit program
;
;	Made by MAKE64.PS1. The exit code is the number of checks that failed.
;	    TEST64		all checks; needs a disk it can write to
;	    TEST64 /G /P /U /I	stop with a CPU exception or an unknown interrupt,
;				to see that DOS64 reports it and DOS goes on
;	    TEST64 /C		read keys until Ctrl-C

	option	casemap:none
	include	dos64.inc

FSIZE	equ	200000				; needs several trips through the buffer
MB	equ	100000h

check	macro	name				;; zero flag set = passed
	local	txt
	.data
txt	db	name,'$'
	.code
	lea	rdx,txt
	call	report
	endm

	.data
	align	8
reloc	dq	main				; the loader has to correct this address
info	dq	0
passed	dd	0
failed	dd	0
buf1	dq	0
buf2	dq	0
f_tmp	db	'TEST64.TMP',0
f_new	db	'TEST64.NEW',0
f_none	db	'NOFILE.XYZ',0
dta	db	128 dup (0)
curdir	db	64 dup (0)
xmmpat	dq	1111222233334444h, 5555666677778888h
m_ok	db	'  ok    $'
m_bad	db	'  FAIL  $'
m_nl	db	13,10,'$'
m_skip	db	'  --    memory above 4 GB: this computer has none',13,10,'$'
m_pass	db	' passed, $'
m_fail	db	' failed',13,10,'$'

	.code
main	proc
	sub	rsp,28h
	mov	info,rcx
	mov	rsi,[rcx].D64INFO.cmdline
	cmp	byte ptr [rsi],'/'
	je	crash

	mov	rax,-1				; 64-bit arithmetic
	mul	rax
	inc	rdx
	inc	rdx
	jnz	@f
	cmp	rax,1
@@:	check	'64-bit multiply'

	lea	rax,main
	cmp	rax,reloc
	check	'program relocated'
	cmp	rax,MB
	setb	al
	test	al,al
	check	'program is above 1 MB'

	mov	ah,30h
	int	21h
	cmp	eax,0004h			; AL = 4, AH = 00
	check	'DOS version is 4.00'

; INT 21h must keep every register it does not return something in
	movdqu	xmm7,xmmword ptr xmmpat
	mov	rbx,0B0B1B2B3B4B5B6B7h
	mov	rcx,0C0C1C2C3C4C5C6C7h
	mov	rdx,0D0D1D2D3D4D5D6D7h
	mov	rsi,0E0E1E2E3E4E5E6E7h
	mov	rdi,0F0F1F2F3F4F5F6F7h
	mov	rbp,1011121314151617h
	mov	r8,rbx
	mov	r9,rcx
	mov	r10,rdx
	mov	r11,rsi
	mov	r12,rdi
	mov	r13,rbp
	mov	r14,0A0A1A2A3A4A5A6A7h
	mov	r15,rsp
	mov	ah,0Bh				; is a key waiting?
	int	21h
	xor	r8,rbx
	xor	r9,rcx
	xor	r10,rdx
	xor	r11,rsi
	xor	r12,rdi
	xor	r13,rbp
	xor	r15,rsp
	or	r8,r9
	or	r8,r10
	or	r8,r11
	or	r8,r12
	or	r8,r13
	or	r8,r15
	mov	rax,0A0A1A2A3A4A5A6A7h
	xor	r14,rax
	or	r8,r14
	mov	rax,0B0B1B2B3B4B5B6B7h
	xor	rax,rbx
	or	r8,rax
	check	'INT 21h keeps the 64-bit registers'
	movdqu	xmm6,xmmword ptr xmmpat
	pcmpeqb	xmm6,xmm7
	pmovmskb eax,xmm6
	cmp	eax,0FFFFh
	check	'INT 21h keeps the SSE registers'

; Timer interrupts must reach the BIOS while 64-bit code runs
	mov	esi,46Ch
	mov	r12d,[rsi]
	mov	r14,0A0A1A2A3A4A5A6A7h
	rdtsc
	mov	r13d,eax
tick1:	mov	ebx,[rsi]
	sub	ebx,r12d
	cmp	ebx,3
	jae	tick2
	rdtsc
	sub	eax,r13d
	cmp	eax,0E0000000h
	jb	tick1
tick2:	cmp	ebx,3
	setb	al
	mov	rcx,0A0A1A2A3A4A5A6A7h
	cmp	r14,rcx
	setne	cl
	or	al,cl
	check	'timer runs during 64-bit code'

	mov	ah,2Ah				; date
	int	21h
	cmp	cx,1988
	setb	al
	test	al,al
	check	'date'

	mov	ah,0Fh				; video mode 3, 80 columns
	int	10h
	cmp	ax,5003h
	check	'INT 10h'
	mov	ah,1				; zero flag: no key waiting
	int	16h
	check	'INT 16h'

	mov	ah,25h				; not for 64-bit programs
	int	21h
	setnc	cl
	dec	eax
	or	al,cl
	check	'unavailable function is refused'
	lea	rdx,f_none
	mov	eax,3D00h
	int	21h
	setnc	cl
	sub	eax,2				; file not found
	or	al,cl
	check	'missing file gives error 2'

	call	files
	call	memory

	lea	rdx,m_nl
	call	puts
	mov	eax,passed
	call	putdec
	lea	rdx,m_pass
	call	puts
	mov	eax,failed
	call	putdec
	lea	rdx,m_fail
	call	puts
	mov	eax,failed
	add	rsp,28h
	ret
main	endp

;---------------------------------------------------------------------------
files	proc
	mov	ebx,FSIZE
	mov	ah,48h
	int	21h
	mov	buf1,rax
	mov	ebx,FSIZE
	mov	ah,48h
	int	21h
	mov	buf2,rax

	mov	rdi,buf1			; something that does not repeat
	xor	ecx,ecx
fi1:	mov	eax,9E3779B1h
	imul	eax,ecx
	mov	[rdi+rcx*4],eax
	inc	ecx
	cmp	ecx,FSIZE/4
	jb	fi1

	lea	rdx,f_tmp
	xor	ecx,ecx
	mov	ah,3Ch
	int	21h
	mov	r12d,eax
	setc	al
	test	al,al
	check	'create a file'
	mov	ebx,r12d
	mov	rdx,buf1
	mov	ecx,FSIZE
	mov	ah,40h
	int	21h
	cmp	rax,FSIZE
	check	'write 200,000 bytes in one call'
	xor	edx,edx
	mov	eax,4202h			; to the end
	int	21h
	cmp	rax,FSIZE
	check	'seek gives a 32-bit position'
	mov	edx,-100
	mov	eax,4201h			; back from here
	int	21h
	cmp	rax,FSIZE-100
	check	'seek backwards'
	xor	edx,edx
	mov	eax,4200h
	int	21h
	mov	rdx,buf2
	mov	ecx,FSIZE+5000			; more than there is
	mov	ah,3Fh
	int	21h
	cmp	rax,FSIZE
	check	'read to the end of the file'
	mov	rsi,buf1
	mov	rdi,buf2
	mov	ecx,FSIZE
	repe	cmpsb
	check	'the data is the same'
	mov	ah,3Eh
	int	21h
	setc	al
	test	al,al
	check	'close'

	lea	rdx,dta
	mov	ah,1Ah
	int	21h
	lea	rdx,f_tmp
	xor	ecx,ecx
	mov	ah,4Eh
	int	21h
	setc	al
	test	al,al
	jnz	@f
	cmp	dword ptr dta+26,FSIZE
@@:	check	'find the file, with its size'
	mov	ah,4Fh
	int	21h
	setnc	cl
	sub	eax,18				; no more files
	or	al,cl
	check	'find next ends'

	lea	rdx,f_tmp
	lea	rdi,f_new
	mov	ah,56h
	int	21h
	setc	al
	test	al,al
	check	'rename'
	lea	rdx,f_new
	mov	eax,4300h
	int	21h
	setc	al
	xor	cl,20h				; archive bit only
	or	al,cl
	check	'file attributes'
	lea	rdx,f_new
	mov	ah,41h
	int	21h
	setc	al
	test	al,al
	check	'delete'
	lea	rdx,f_new
	mov	eax,3D00h
	int	21h
	setnc	al
	test	al,al
	check	'and it is gone'

	lea	rsi,curdir
	mov	curdir,0FFh
	xor	edx,edx
	mov	ah,47h
	int	21h
	setc	al
	cmp	curdir,0FFh
	sete	cl
	or	al,cl
	check	'current directory'
	ret
files	endp

;---------------------------------------------------------------------------
memory	proc
	mov	rdx,buf1
	mov	ah,49h
	int	21h
	setc	r8b
	mov	rdx,buf2
	mov	ah,49h
	int	21h
	setc	al
	or	al,r8b
	check	'free memory'
	mov	rdx,buf2
	mov	ah,49h
	int	21h
	setnc	cl
	sub	eax,9				; no such block
	or	al,cl
	check	'freeing it twice is refused'

	mov	ebx,10*MB			; two blocks next to each other
	mov	ah,48h
	int	21h
	mov	r12,rax
	mov	ebx,10*MB
	mov	ah,48h
	int	21h
	mov	r13,rax
	sub	rax,r12
	cmp	rax,10*MB
	setb	al
	test	al,al
	check	'allocate 2 x 10 MB'
	mov	rdx,r12
	mov	ebx,5*MB
	mov	ah,4Ah
	int	21h
	setc	al
	test	al,al
	check	'shrink a block'
	mov	rdx,r12
	mov	ebx,10*MB
	mov	ah,4Ah
	int	21h
	setc	al
	test	al,al
	check	'grow it back'
	mov	rdx,r12
	mov	ebx,10*MB+1
	mov	ah,4Ah
	int	21h
	setnc	cl
	sub	eax,8
	or	al,cl
	cmp	rbx,10*MB
	setne	cl
	or	al,cl
	check	'growing into the next block is refused'
	mov	rdx,r12
	mov	ah,49h
	int	21h
	setc	r8b
	mov	rdx,r13
	mov	ah,49h
	int	21h
	setc	al
	or	al,r8b
	check	'free both'

	mov	rbx,400000000000h		; 64 TB
	mov	ah,48h
	int	21h
	setnc	cl
	sub	eax,8
	or	al,cl
	check	'64 TB is refused'
	mov	r14,rbx				; the most there is
	mov	ah,48h
	int	21h
	mov	r12,rax
	setc	al
	test	al,al
	check	'but the largest free block is not'
	mov	rcx,4D5F534D5F343644h		; use its first and last bytes
	mov	[r12],rcx
	mov	[r12+r14-8],rcx
	cmp	[r12],rcx
	jne	@f
	cmp	[r12+r14-8],rcx
@@:	check	'and all of it works'
	mov	rdx,r12
	mov	ah,49h
	int	21h

	mov	rax,info
	mov	rbx,100000000h			; 4 GB
	mov	rcx,[rax].D64INFO.memory
	lea	rdx,m_skip
	mov	rax,140000000h
	cmp	rcx,rax
	jb	me8
	mov	ah,48h
	int	21h
	jnc	me0				; it may be in pieces: take the largest
	mov	ah,48h
	int	21h
me0:	mov	r12,rax
	mov	r13,rbx
	setc	al
	test	al,al
	check	'allocate 4 GB, or the largest block'
	mov	rax,r12
	shr	rax,32
	setz	al
	test	al,al
	check	'at an address above 4 GB'
	xor	ecx,ecx				; every 256 MB, its own address
	mov	rdi,r12
me1:	mov	[rdi],rdi
	add	rdi,10000000h
	inc	ecx
	sub	r13,10000000h
	ja	me1
	mov	rdi,r12
	xor	eax,eax
me2:	mov	rdx,[rdi]
	xor	rdx,rdi
	or	rax,rdx
	add	rdi,10000000h
	dec	ecx
	jnz	me2
	test	rax,rax
	check	'and every part of it is separate'
	mov	rdx,r12
	mov	ah,49h
	int	21h
	ret
me8:	call	puts
	ret
memory	endp

;---------------------------------------------------------------------------
crash:	mov	al,[rsi+1]
	and	al,0DFh
	cmp	al,'P'
	je	cr_p
	cmp	al,'U'
	je	cr_u
	cmp	al,'I'
	je	cr_i
	cmp	al,'C'
	je	cr_c
	mov	rax,1234567890ABCDEFh		; not a possible address: exception 13
	mov	rax,[rax]
cr_p:	mov	rax,400000001000h		; nothing there: exception 14
	mov	rax,[rax]
cr_u:	ud2					; exception 6
cr_i:	int	80h

cr_c:	mov	ah,8				; DOS ends the program at Ctrl-C
	int	21h
	mov	dl,al
	mov	ah,2
	int	21h
	jmp	cr_c

report	proc					; zero flag = passed, RDX -> name
	push	rax
	push	rbx
	push	rcx
	push	rdx
	lea	rax,m_ok
	jz	rp1
	inc	failed
	lea	rax,m_bad
	jmp	rp2
rp1:	inc	passed
rp2:	mov	rdx,rax
	call	puts
	mov	rdx,[rsp]
	call	puts
	lea	rdx,m_nl
	call	puts
	pop	rdx
	pop	rcx
	pop	rbx
	pop	rax
	ret
report	endp

puts	proc
	push	rax
	mov	ah,9
	int	21h
	pop	rax
	ret
puts	endp

putdec	proc					; EAX = number
	push	rdx
	push	rcx
	xor	edx,edx
	mov	ecx,10
	div	ecx
	test	eax,eax
	jz	@f
	call	putdec
@@:	add	dl,'0'
	mov	ah,2
	int	21h
	pop	rcx
	pop	rdx
	ret
putdec	endp

	end
