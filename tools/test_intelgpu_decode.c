/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * `intelgpu_decode.c` held to numbers, on the Mac: QEMU has no Intel GPU, so
 * the M700's display driver reads only there (`docs/m700-2d.md` step 2).
 * Each value is built from the field layout `intelgpu_decode.h` cites from
 * Linux's i915, the way a firmware would have set it - and the controls are
 * the ones a wrong mask or shift would give.
 */

#include <stdio.h>
#include <string.h>

#include "../user/drivers/display/intelgpu_decode.h"

static int checks, failed;

static void check(int ok, const char *what)
{
    checks++;

    if (!ok) {
        failed++;
        printf("FAIL: %s\n", what);
    }
}

int main(void)
{
    struct igpu_plane p;
    struct igpu_plane_regs r;
    unsigned w, h;
    int x, y;
    uint64_t phys;

    /* A firmware's screen: plane 1 on, XRGB8888, X-tiled, 3440x1440 at
     * 0,0, 3456 * 4 bytes a row = 27 tiles of 512, surface at 0x00000000. */
    memset(&r, 0, sizeof r);
    r.ctl = (1u << 31) | (4u << 24) | (1u << 10);
    r.stride = 27;
    r.size = ((1440u - 1) << 16) | (3440u - 1);
    r.surf = 0x00000000u;
    igpu_decode_plane(&r, &p);
    check(p.enabled && p.format && strcmp(p.format, "XRGB8888") == 0,
          "plane on, XRGB8888");
    check(p.tiling && strcmp(p.tiling, "X") == 0, "tiling X");
    check(p.width == 3440 && p.height == 1440, "size 3440x1440 from SIZE's height-1 and width-1");
    check(p.stride_bytes == 27 * 512, "an X-tiled stride counts tiles of 512 bytes");

    /* Linear: units of 64 bytes; a surface with low bits set keeps 31:12. */
    r.ctl = (1u << 31) | (4u << 24);
    r.stride = 7168 / 64;                   /* 1720 wide, rows padded to 7168 */
    r.surf = 0x00ABC123u;
    r.pos = (12u << 16) | 34u;
    igpu_decode_plane(&r, &p);
    check(p.tiling && strcmp(p.tiling, "linear") == 0 && p.stride_bytes == 7168,
          "a linear stride counts 64-byte chunks");
    check(p.surface == 0x00ABC000u, "the surface keeps bits 31:12");
    check(p.x == 34 && p.y == 12, "position: y high, x low");

    /* Y-tiled: 128 bytes a tile's width. */
    r.ctl = (1u << 31) | (4u << 24) | (4u << 10);
    r.stride = 10;
    igpu_decode_plane(&r, &p);
    check(p.tiling && strcmp(p.tiling, "Y") == 0 && p.stride_bytes == 1280, "Y tiles of 128 bytes");

    /* Controls: off is off; a format not named says so. */
    r.ctl = 4u << 24;
    igpu_decode_plane(&r, &p);
    check(!p.enabled, "bit 31 clear is a plane off");
    r.ctl = (1u << 31) | (9u << 24);
    igpu_decode_plane(&r, &p);
    check(p.format == NULL && p.format_code == 9, "an unnamed format is its number");

    igpu_decode_pipesrc(((1720u - 1) << 16) | (1440u - 1), &w, &h);
    check(w == 1720 && h == 1440, "PIPESRC: width-1 high, height-1 low");

    check(igpu_cursor_mode(0) == NULL, "a cursor's mode 0 is off");
    check(igpu_cursor_mode(0x27) && strcmp(igpu_cursor_mode(0x27), "64x64 ARGB") == 0,
          "mode 0x27 is 64x64 ARGB");
    check(igpu_cursor_mode((1u << 26) | 0x27) && strcmp(igpu_cursor_mode((1u << 26) | 0x27), "64x64 ARGB") == 0,
          "the mode ignores the gamma bit beside it");

    igpu_decode_curpos((1u << 31) | (5u << 16) | (1u << 15) | 7u, &x, &y);
    check(x == -7 && y == -5, "CURPOS: each coordinate signed by its own bit");

    check(igpu_decode_gtt(0x0000000123456003ull, &phys) && phys == 0x123456000ull,
          "a GTT entry: present, its page in 45:12");
    check(!igpu_decode_gtt(0x0000000123456000ull, &phys), "bit 0 clear is not present");
    check(igpu_decode_gtt(0xFFFF000000001001ull, &phys) && phys == 0x1000ull,
          "bits above 45 are not the address");

    {
        unsigned start, end, lines, blocks;
        bool on;

        igpu_decode_buf((895u << 16) | 0u, &start, &end);
        check(start == 0 && end == 895, "a share: start 12:0, end 28:16");
        igpu_decode_wm((1u << 31) | (3u << 14) | 47u, &on, &lines, &blocks);
        check(on && lines == 3 && blocks == 47, "a watermark: enable, lines, blocks");
        igpu_decode_wm(47u, &on, &lines, &blocks);
        check(!on && blocks == 47, "a watermark off keeps its blocks");
    }

    /* Step 5's command, as i915 builds it: MI_INSTR(0x20, 2) is the client
     * (0) in 31:29, the opcode in 28:23 and the length in the low bits -
     * four dwords, less two - and MI_USE_GGTT bit 22. A wrong shift sends
     * the engine some other command. */
    check(IGPU_MI_STORE_DWORD == 0x10000002u, "MI_STORE_DWORD_IMM: opcode 0x20 << 23, length 2");
    check((IGPU_MI_STORE_DWORD | IGPU_MI_USE_GGTT) == 0x10400002u, "and the global GTT, bit 22");
    check(IGPU_BLT_BASE + IGPU_RING_CTL == 0x2203cu && IGPU_BLT_BASE + IGPU_RING_TAIL == 0x22030u,
          "the blitter's RING_CTL and RING_TAIL, from BLT_RING_BASE");
    check(((IGPU_FORCEWAKE_KERNEL << 16) | IGPU_FORCEWAKE_KERNEL) == 0x00010001u,
          "forcewake asked: a masked write, bit 16 saying bit 0 is meant");

    /* Step 6's copy and fence, as i915 builds them: XY_SRC_COPY_BLT_CMD |
     * BLT_WRITE_RGBA | (10 - 2) (`intel_migrate.c`), and MI_FLUSH_DW + 1 |
     * MI_FLUSH_DW_OP_STOREDW (`gen8_engine_cs.h`). */
    check(IGPU_XY_SRC_COPY_BLT == 0x54f00008u, "XY_SRC_COPY_BLT: client 2, opcode 0x53, RGBA, ten dwords");
    check((IGPU_BLT_DEPTH_32 | IGPU_BLT_ROP_SRC_COPY | 6912u) == 0x03cc1b00u,
          "32 bits a pixel, the copy ROP, a pitch of 6912 bytes");
    check(IGPU_MI_FLUSH_DW_STORE == 0x13004002u, "MI_FLUSH_DW, a dword longer, storing a dword");
    check(IGPU_MI_FLUSH_DW_GTT == 4u, "its address in the global GTT, bit 2");

    check(IGPU_MI_STORE_REG_MEM == 0x12400002u, "MI_STORE_REGISTER_MEM_GEN8 with the global GTT");
    check(IGPU_MI_FLUSH_DW == 0x13000002u, "MI_FLUSH_DW, a dword longer, storing nothing");

    /* The render engine (7a): its ring at RENDER_RING_BASE, and its fence a
     * PIPE_CONTROL - GFX_OP_PIPE_CONTROL(6) is 0x7a000004 - with the post-
     * sync write's bits as `intel_gpu_commands.h` numbers them. */
    check(IGPU_RENDER_BASE + IGPU_RING_TAIL == 0x2030u && IGPU_RENDER_BASE + IGPU_RING_CTL == 0x203cu,
          "the render engine's ring: RCS_RING_TAIL 0x2030, RING_CTL 0x203c");
    check(IGPU_PIPE_CONTROL == 0x7a000004u, "PIPE_CONTROL, six dwords");
    check(IGPU_PC_QW_WRITE == 0x4000u && IGPU_PC_CS_STALL == 0x100000u && IGPU_PC_GLOBAL_GTT == 0x1000000u,
          "its post-sync write: QW_WRITE 14, CS_STALL 20, GLOBAL_GTT 24");
    check(IGPU_PC_FLUSH_ENABLE == 0x80u && IGPU_PC_TLB_INVALIDATE == 0x40000u && IGPU_PC_DEPTH_FLUSH == 1u,
          "and the fence's flushes, as gen8_emit_fini_breadcrumb_rcs: FLUSH_ENABLE 7, TLB_INVALIDATE 18, depth 0");
    check(IGPU_PC_VF_INVALIDATE == 0x10u, "the vertex fetcher's cache invalidated, bit 4");

    /* The GPGPU pipeline (7b): each command as intel-gpu-tools emits it
     * for Skylake, its words worked out by hand from GFXPIPE. */
    check(IGPU_PIPELINE_SELECT == 0x69040302u, "PIPELINE_SELECT, the mask and GPGPU");
    check(IGPU_STATE_BASE_ADDRESS == 0x61010011u, "STATE_BASE_ADDRESS, nineteen dwords");
    check(IGPU_MEDIA_VFE_STATE == 0x70000007u, "MEDIA_VFE_STATE, nine dwords");
    check(IGPU_MEDIA_CURBE_LOAD == 0x70010002u && IGPU_MEDIA_IDL == 0x70020002u,
          "MEDIA_CURBE_LOAD and MEDIA_INTERFACE_DESCRIPTOR_LOAD, four dwords each");
    check(IGPU_MEDIA_STATE_FLUSH == 0x70040000u, "MEDIA_STATE_FLUSH, two dwords");
    check(IGPU_GPGPU_WALKER == 0x7105000du, "GPGPU_WALKER, fifteen dwords");
    check(IGPU_MI_BB_START == 0x18800001u && IGPU_MI_BB_END == 0x05000000u,
          "MI_BATCH_BUFFER_START from the global GTT, and MI_BATCH_BUFFER_END");
    check(IGPU_MOCS_UNCACHED == 0x09u && IGPU_MOCS_PTE == 0x30u && IGPU_MOCS_CACHED == 0x3bu
          && IGPU_L3_UC == 0x10u && IGPU_L3_WB == 0x30u,
          "Skylake's MOCS entries as i915 programs them: uncached, page table, cached; L3 UC and WB");
    {
        uint32_t i, others = 1;

        for (i = 4; i < IGPU_MOCS_ENTRIES; i++) {
            others = others && igpu_mocs_llc(i) == IGPU_MOCS_PTE && igpu_mocs_l3(i) == IGPU_L3_WB;
        }
        check(igpu_mocs_llc(0) == 0x09u && igpu_mocs_l3(0) == 0x10u, "MOCS 0, Mesa's uncached: in neither cache");
        check(igpu_mocs_llc(1) == 0x30u && igpu_mocs_l3(1) == 0x30u, "MOCS 1, Mesa's external: the page table's, and the L3");
        check(igpu_mocs_llc(2) == 0x3bu && igpu_mocs_l3(2) == 0x30u, "MOCS 2, Mesa's internal: the LLC and the L3");
        check(igpu_mocs_llc(3) == 0x3bu && igpu_mocs_l3(3) == 0x10u, "MOCS 3, the driver's own: the LLC and not the L3");
        check(others, "MOCS 4 to 61: the page table's, as i915 fills them");
    }

    /* The GTT's slots given back and used again (xavier.md X7 G2). */
    {
        static struct igpu_slots s;
        unsigned long a = 0, b = 0, c = 0, d = 0, e = 0, i, firsts[80];
        bool all = true;

        igpu_slots_init(&s, 1000, 1u << 20);
        check(s.next == 1024, "the mark starts at a whole megabyte: 1000 slots -> 1024");
        check(igpu_slots_take(&s, 10, &a) && a == 1024 && s.next == 1280,
              "ten slots take a megabyte's 256, from the mark");
        check(igpu_slots_take(&s, 300, &b) && b == 1280 && igpu_slots_take(&s, 256, &c) && c == 1792
              && igpu_slots_take(&s, 1, &d) && d == 2048, "three more, one after another");

        igpu_slots_give(&s, b, 300);
        check(s.nfree == 1 && igpu_slots_take(&s, 256, &e) && e == b && s.nfree == 1
              && s.free[0].first == b + 256 && s.free[0].count == 256,
              "a run given back is used before the mark rises, its front taken");
        igpu_slots_give(&s, e, 256);
        check(s.nfree == 1 && s.free[0].first == b && s.free[0].count == 512,
              "and given back again, joined to what was left of it");
        igpu_slots_give(&s, c, 256);
        check(s.nfree == 1 && s.free[0].first == b && s.free[0].count == 768,
              "a neighbour given back joins it");
        igpu_slots_give(&s, d, 1);
        check(s.nfree == 0 && s.next == b,
              "the last run given back reaches the mark, and everything past the first is the mark's");
        igpu_slots_give(&s, a, 10);
        check(s.nfree == 0 && s.next == 1024, "and the first too: the table as it began");

        /* A model loaded and let go a hundred times takes the same slots. */
        for (i = 0; i < 100 && all; i++) {
            all = igpu_slots_take(&s, 400000, &a) && a == 1024;
            igpu_slots_give(&s, a, 400000);
        }

        check(all && s.next == 1024, "1.6 GB taken and given back a hundred times, from the same slot");
        check(!igpu_slots_take(&s, (1u << 20), &a), "more than the table holds is refused");
        check(!igpu_slots_take(&s, 0, &a), "and nothing is not a run");

        /* Eighty runs apart: the table keeps 64, losing the smallest. */
        for (i = 0; i < 80; i++) {
            (void)igpu_slots_take(&s, 256, &firsts[i]);
            (void)igpu_slots_take(&s, 256, &a);             /* a neighbour kept, so none join */
        }

        for (i = 0; i < 80; i++) {
            igpu_slots_give(&s, firsts[i], 256);
        }

        check(s.nfree == IGPU_SLOTS_FREE, "runs apart are kept up to the table's 64");
    }

    /* The engines are Gen9's: the M700's HD 530, and never the T14's Xe. */
    check(igpu_engines_known(0x1912u), "Skylake's engines are programmed");
    check(!igpu_engines_known(0x9A49u), "Tiger Lake's engines are left alone");

    printf("%s: %d checks on intelgpu_decode\n", failed ? "FAIL" : "PASS", checks);
    return failed != 0;
}
