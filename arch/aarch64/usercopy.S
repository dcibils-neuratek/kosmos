/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * bool user_copy(void *dst, const void *src, size_t n)
 *
 * Copies between the kernel and a process. False if either side faulted,
 * with part of it copied. `trap_handle` sends a kernel data abort between
 * `user_copy` and `user_copy_failed` to `user_copy_failed`, so nothing here
 * may use the stack.
 */
    .section .text
    .globl user_copy
    .globl user_copy_failed
user_copy:
    subs    x2, x2, #16
    b.lo    2f
1:  ldp     x3, x4, [x1], #16
    stp     x3, x4, [x0], #16
    subs    x2, x2, #16
    b.hs    1b
2:  tbz     x2, #3, 3f          /* what is left, by the low bits of n */
    ldr     x3, [x1], #8
    str     x3, [x0], #8
3:  tbz     x2, #2, 4f
    ldr     w3, [x1], #4
    str     w3, [x0], #4
4:  tbz     x2, #1, 5f
    ldrh    w3, [x1], #2
    strh    w3, [x0], #2
5:  tbz     x2, #0, 6f
    ldrb    w3, [x1]
    strb    w3, [x0]
6:  mov     w0, #1
    ret
user_copy_failed:
    mov     w0, #0
    ret
