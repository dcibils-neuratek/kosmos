/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Half-precision conversions by the names libgcc gives them, for AArch64.
 *
 * Mesa's lavapipe JIT is told where four of the compiler's support
 * routines are (`runtime/patches/mesa/0009-the-jit-knows-the-compilers-
 * runtime.patch`), because on x86-64 LLVM's code calls them for every
 * conversion between a 16-bit float and a wider one. x86-64's libgcc
 * defines them. AArch64's does not: there the conversion is one FCVT
 * instruction and nothing calls a routine for it, so the archive only ever
 * refers to them. The JIT's table still names all four, and on 2 December
 * 2026 every AArch64 image linking lavapipe stopped at the link -
 * `vulkantest.elf` and `k3dvk.elf` first - the first time they were built
 * for the board since 20 November.
 *
 * So they are defined here for AArch64 alone, as the conversions they
 * name. GCC compiles each to a single FCVT (checked with objdump: no call,
 * so none of them can reach itself). On x86-64 the list does not carry
 * this file, and libgcc's are linked as before.
 */

float __extendhfsf2(_Float16 h);
double __extendhfdf2(_Float16 h);
_Float16 __truncsfhf2(float f);
_Float16 __truncdfhf2(double d);

float __extendhfsf2(_Float16 h)   { return (float)h; }
double __extendhfdf2(_Float16 h)  { return (double)h; }
_Float16 __truncsfhf2(float f)    { return (_Float16)f; }
_Float16 __truncdfhf2(double d)   { return (_Float16)d; }
