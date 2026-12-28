;	DOS64.INC - for 64-bit programs that run under DOS64 (ML64 syntax)
;
;	Start: RCX -> D64INFO. RET, or INT 21h with AH=4Ch, ends the program.
;	DOS64.TXT describes the calls.

D64INFO	struct	8
cbsize	dd	?				; size of this structure
version	dd	?				; DOS64 version, 100h = 1.00
cmdline	dq	?				; parameters, ends in 0
base	dq	?				; where the program is loaded
memory	dq	?				; bytes of extended memory DOS64 can use
	dq	?				; reserved
D64INFO	ends
