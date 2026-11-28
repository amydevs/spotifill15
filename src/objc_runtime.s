// libobjc entry points added in iOS 16 that Xcode 14+ emits for apps with
// deployment target >= 16.
//
// objc_retain_xN / objc_release_xN take their object in register xN instead
// of x0 so the caller can skip a register move. libobjc implements them as
// "mov x0, xN; b objc_retain", which is exactly what we do here.
//
// objc_claimAutoreleasedReturnValue is the marker-free successor of
// objc_retainAutoreleasedReturnValue. Without the caller-side marker the
// callee's objc_autoreleaseReturnValue just autoreleases normally, so
// forwarding to objc_retainAutoreleasedReturnValue is correct (only the
// fast-path optimisation is lost).

.text
.p2align 2

.macro REG_STUBS reg
	.globl _objc_retain_x\reg
_objc_retain_x\reg:
	mov	x0, x\reg
	b	_objc_retain

	.globl _objc_release_x\reg
_objc_release_x\reg:
	mov	x0, x\reg
	b	_objc_release
.endm

// x0 has no stub; x16-x18 are reserved (IP0/IP1/platform); x29/x30 are FP/LR.
REG_STUBS 1
REG_STUBS 2
REG_STUBS 3
REG_STUBS 4
REG_STUBS 5
REG_STUBS 6
REG_STUBS 7
REG_STUBS 8
REG_STUBS 9
REG_STUBS 10
REG_STUBS 11
REG_STUBS 12
REG_STUBS 13
REG_STUBS 14
REG_STUBS 15
REG_STUBS 19
REG_STUBS 20
REG_STUBS 21
REG_STUBS 22
REG_STUBS 23
REG_STUBS 24
REG_STUBS 25
REG_STUBS 26
REG_STUBS 27
REG_STUBS 28

	.globl _objc_claimAutoreleasedReturnValue
_objc_claimAutoreleasedReturnValue:
	b	_objc_retainAutoreleasedReturnValue
