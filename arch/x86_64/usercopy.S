/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * bool user_copy(void *dst, const void *src, size_t n)
 *
 * Copies between the kernel and a process. False if either side faulted,
 * with part of it copied. `trap_handle` sends a kernel page fault between
 * `user_copy` and `user_copy_failed` to `user_copy_failed`, so nothing here
 * may use the stack.
 */
    .section .text
    .globl user_copy
    .globl user_copy_failed
user_copy:
    movq    %rdx, %rcx
    cmpq    $256, %rdx
    jae     3f
1:  cmpq    $8, %rcx
    jb      2f
    movq    (%rsi), %rax
    movq    %rax, (%rdi)
    addq    $8, %rsi
    addq    $8, %rdi
    subq    $8, %rcx
    jmp     1b
2:  testq   %rcx, %rcx
    jz      4f
3:  rep movsb
4:  movl    $1, %eax
    ret
user_copy_failed:
    xorl    %eax, %eax
    ret
