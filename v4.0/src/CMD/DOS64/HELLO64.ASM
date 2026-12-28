;	HELLO64.ASM - sample 64-bit program for MS-DOS
;
;	Made by MAKE64.PS1. Run it from the DOS prompt: HELLO64 [text]

	option	casemap:none
	include	dos64.inc

	.data
m_hi	db	'Hello from 64-bit code on MS-DOS $'
m_at	db	13,10,'This code runs at address       $'
m_mul	db	13,10,'10,000,000,000 x 1,000,000,000 = $'
m_mem	db	13,10,'Memory for 64-bit programs:     $'
m_mb	db	' MB$'
m_cmd	db	13,10,'You typed: $'
m_end	db	13,10,'$'

	.code
main	proc
	sub	rsp,28h
	mov	r13,rcx				; RCX -> D64INFO

	lea	rdx,m_hi
	call	puts
	mov	ah,30h				; DOS version in AL.AH
	int	21h
	mov	r12d,eax
	movzx	eax,al
	call	putdec
	mov	dl,'.'
	call	putch
	mov	eax,r12d
	movzx	eax,ah
	cmp	eax,10
	jae	@f
	mov	dl,'0'
	call	putch
@@:	call	putdec

	lea	rdx,m_at
	call	puts
	lea	rax,main
	call	putdec

	lea	rdx,m_mul			; too big for 32 bits
	call	puts
	mov	rax,10000000000
	mov	rcx,1000000000
	mul	rcx
	call	putdec

	lea	rdx,m_mem
	call	puts
	mov	rax,[r13].D64INFO.memory
	shr	rax,20
	call	putdec
	lea	rdx,m_mb
	call	puts

	mov	rsi,[r13].D64INFO.cmdline
	cmp	byte ptr [rsi],0
	je	done
	lea	rdx,m_cmd
	call	puts
next:	mov	dl,[rsi]
	test	dl,dl
	jz	done
	call	putch
	inc	rsi
	jmp	next
done:	lea	rdx,m_end
	call	puts
	xor	eax,eax				; exit code
	add	rsp,28h
	ret
main	endp

puts	proc					; RDX -> text that ends in $
	push	rax
	mov	ah,9
	int	21h
	pop	rax
	ret
puts	endp

putch	proc					; DL = character
	push	rax
	mov	ah,2
	int	21h
	pop	rax
	ret
putch	endp

putdec	proc					; RAX = number
	push	rcx
	push	rdx
	xor	edx,edx
	mov	ecx,10
	div	rcx
	test	rax,rax
	jz	@f
	call	putdec
@@:	add	dl,'0'
	call	putch
	pop	rdx
	pop	rcx
	ret
putdec	endp

	end
