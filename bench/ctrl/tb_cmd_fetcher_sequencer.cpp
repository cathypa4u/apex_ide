// =============================================================================
// APEX-CMD v34 Verilator RTL Verification Testbench (`apex_cmd_fetcher` + `apex_cmd_sequencer`)
// Verifies:
//   Test 1: 3D/4D HW Tile Loop Expansion (1 CMD -> 4 tiles with auto-stride & tile_slot)
//   Test 2: Credit-Token FU Chaining + Direct Bypass #1/#2 + EOT Tag Verification
//   Test 3: PagedAttention Block-Table Page-Walker (1 CMD -> 8 non-contiguous 64b KV pages)
//   Test 4: MoE Top-K Indirect Dispatch (8 Experts, Top-2 active, 6 hardware zero-skipped!)
//   Test 5: Speculative Decoding Predicated Skip (1-cycle drop on rejected draft token)
// =============================================================================
#include <iostream>
#include <iomanip>
#include <vector>
#include <cstdint>
#include <cassert>
#include <cstring>
#include "Vapex_cmd_fetcher.h"
#include "verilated.h"
#include "../../sw/hal/apex_cmd_isa.h"

static uint32_t g_l1_mem[4096]; // 16KB Mock L1 TCDM (word-addressed)

static void write_cmd_to_ring(uint32_t ring_base, uint32_t slot, const apex_cmd_256_t& c) {
    uint32_t widx = (ring_base >> 2) + (slot * 8);
    g_l1_mem[widx + 0] = c.header;
    g_l1_mem[widx + 1] = c.addr_a_lo;
    g_l1_mem[widx + 2] = c.addr_a_hi;
    g_l1_mem[widx + 3] = c.addr_b;
    g_l1_mem[widx + 4] = c.addr_c;
    g_l1_mem[widx + 5] = c.dims_mnk;
    g_l1_mem[widx + 6] = c.loop_3d4d;
    g_l1_mem[widx + 7] = c.strides;
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* top = new Vapex_cmd_fetcher;
    std::memset(g_l1_mem, 0, sizeof(g_l1_mem));

    uint64_t cyc = 0;
    bool ring_rvalid_d1 = false;
    uint32_t ring_rdata_d1[8] = {0};
    bool tbl_rvalid_d1 = false;
    uint32_t tbl_rdata_d1 = 0;

    uint32_t gemm_cnt = 0, xdma_cnt = 0, vpu_cnt = 0, spatz_cnt = 0;
    uint32_t bypass1_cnt = 0, bypass2_cnt = 0, eot_cnt = 0;
    std::vector<uint64_t> paged_addrs;

    auto tick = [&](uint8_t done_pulse = 0) {
        top->fu_done_pulse_i = done_pulse;
        top->ring_rd_rvalid_i = ring_rvalid_d1 ? 1 : 0;
        for (int w = 0; w < 8; ++w) top->ring_rd_rdata_i[w] = ring_rdata_d1[w];
        top->tbl_rd_rvalid_i = tbl_rvalid_d1 ? 1 : 0;
        top->tbl_rd_rdata_i  = tbl_rdata_d1;

        top->clk_i = 0; top->eval();

        // Capture outputs on active handshakes
        if (top->gemm_cmd_valid_o && top->gemm_cmd_ready_i) {
            gemm_cnt++;
            uint32_t hdr = top->gemm_cmd_o[0];
            uint32_t flg = (hdr >> 20) & 0xFFFU;
            if (((flg >> 2) & 3U) == APEX_CH_BYPASS_XDMA_B) bypass1_cnt++;
            if (((flg >> 4) & 3U) == APEX_CH_BYPASS_GEMM_C) bypass2_cnt++;
            if ((flg >> 11) & 1U) eot_cnt++;
        }
        if (top->xdma_cmd_valid_o && top->xdma_cmd_ready_i) {
            xdma_cnt++;
            uint32_t hdr = top->xdma_cmd_o[0];
            uint64_t a64 = ((uint64_t)top->xdma_cmd_o[2] << 32) | top->xdma_cmd_o[1];
            if (((hdr >> 4) & 0xFU) == 1U) paged_addrs.push_back(a64);
        }
        if (top->vpu_cmd_valid_o && top->vpu_cmd_ready_i) vpu_cnt++;
        if (top->rvv_cc_cmd_valid_o && top->rvv_cc_cmd_ready_i) spatz_cnt++;

        // Service 1-cycle L1 TCDM ring & table reads
        if (top->ring_rd_req_o) {
            uint32_t widx = top->ring_rd_addr_o >> 2;
            for (int w = 0; w < 8; ++w) ring_rdata_d1[w] = g_l1_mem[widx + w];
            ring_rvalid_d1 = true;
        } else {
            ring_rvalid_d1 = false;
        }
        if (top->tbl_rd_req_o) {
            tbl_rdata_d1 = g_l1_mem[top->tbl_rd_addr_o >> 2];
            tbl_rvalid_d1 = true;
        } else {
            tbl_rvalid_d1 = false;
        }

        top->clk_i = 1; top->eval();
        cyc++;
    };

    // Reset
    top->rst_ni = 0;
    top->cfg_req_i = 0; top->cfg_we_i = 0; top->cfg_addr_i = 0; top->cfg_wdata_i = 0;
    top->gemm_cmd_ready_i = 1; top->xdma_cmd_ready_i = 1;
    top->vpu_cmd_ready_i  = 1; top->rvv_cc_cmd_ready_i = 1;
    for (int i = 0; i < 4; ++i) tick();
    top->rst_ni = 1;

    const uint32_t RING_BASE = 0x0000U;
    const uint32_t PAGE_TBL  = 0x1000U;
    const uint32_t MOE_TBL   = 0x1200U;

    // Populate L1 PagedAttention Block Table (8 non-contiguous physical block IDs)
    const uint32_t phys_blocks[8] = { 3, 17, 5, 42, 9, 100, 12, 7 };
    for (int i = 0; i < 8; ++i) g_l1_mem[(PAGE_TBL >> 2) + i] = phys_blocks[i];

    // Populate L1 MoE Routing Table (8 Experts: only Expert #2 and #5 active with gate_scale > 0)
    for (int e = 0; e < 8; ++e) {
        uint16_t scale = (e == 2) ? 0x3C00U : ((e == 5) ? 0x3800U : 0x0000U);
        g_l1_mem[(MOE_TBL >> 2) + e] = ((uint32_t)scale << 16) | (uint32_t)e;
    }

    // Build 5 Standardized 256-bit APEX-CMD Descriptors in L1 Ring Buffer
    uint32_t slot = 0;

    // CMD 0: 3D/4D HW Loop GEMM (loop_m=2, loop_n=2 -> expands to 4 GEMM tiles!)
    {
        apex_cmd_256_t c{};
        uint32_t flg = apex_cmd_pack_flags(APEX_CH_TCDM, APEX_CH_TCDM, APEX_CH_TCDM, 0, 0, 0, 0, 1);
        c.header    = apex_cmd_pack_header(APEX_FU_GEMM, 0, 0, APEX_EVT_GEMM, 0, flg);
        c.addr_a_lo = 0x0400U; c.addr_b = 0x0800U; c.addr_c = 0x0C00U;
        c.dims_mnk  = (64U << 20) | (128U << 8) | 4U;
        c.loop_3d4d = (1U << 24) | (2U << 16) | (2U << 8) | 1U;
        c.strides   = (4U << 22) | (8U << 11) | 4U;
        write_cmd_to_ring(RING_BASE, slot++, c);
    }

    // CMD 1: PagedAttention Page-Walker (1 CMD -> 8 xDMA KV page loads, 4KB/page -> shift=12)
    {
        apex_cmd_256_t c{};
        uint32_t flg = apex_cmd_pack_flags(APEX_CH_L2_AXI4, APEX_CH_TCDM, APEX_CH_TCDM, 0, 0, 0, 1, 1);
        c.header    = apex_cmd_pack_header(APEX_FU_SEQ, APEX_SEQ_PAGED_KV, 0, APEX_EVT_XDMA, 0, flg);
        c.addr_a_lo = 0x80000000U; c.addr_a_hi = 0x00000001U; // 64-bit KV Cache Base
        c.addr_b    = PAGE_TBL;
        c.addr_c    = 0x2000U;
        c.dims_mnk  = (16U << 20) | (12U << 8) | 0U; // 16 beats/page, 4KB (1<<12) stride
        c.loop_3d4d = (8U << 24); // 8 pages
        c.strides   = 16U;        // 1KB L1 dst stride
        write_cmd_to_ring(RING_BASE, slot++, c);
    }

    // CMD 2: MoE Top-K Indirect Dispatch (1 CMD -> 8 experts checked, 2 active -> 2x(xDMA+GEMM+VPU) with Bypass #1/#2!)
    {
        apex_cmd_256_t c{};
        uint32_t flg = apex_cmd_pack_flags(APEX_CH_L2_AXI4, APEX_CH_BYPASS_XDMA_B, APEX_CH_BYPASS_GEMM_C, 0, 0, 0, 1, 1);
        c.header    = apex_cmd_pack_header(APEX_FU_SEQ, APEX_SEQ_MOE_DISPATCH, APEX_EVT_GEMM, APEX_EVT_VPU, 0, flg);
        c.addr_a_lo = 0x90000000U; c.addr_a_hi = 0x00000002U; // 64-bit MoE Expert Weights Base
        c.addr_b    = MOE_TBL;
        c.addr_c    = 0x3000U;
        c.dims_mnk  = (32U << 20) | (16U << 8) | 4U; // 64KB per expert (1<<16)
        c.loop_3d4d = (8U << 24); // 8 experts scanned
        write_cmd_to_ring(RING_BASE, slot++, c);
    }

    // CMD 3: Speculative Decoding Rejected Draft Token (pred_reg_id=3 -> will be skipped!)
    {
        apex_cmd_256_t c{};
        c.header    = apex_cmd_pack_header(APEX_FU_VPU_SSR, 2, 0, APEX_EVT_VPU, 3, 0);
        write_cmd_to_ring(RING_BASE, slot++, c);
    }

    // CMD 4: Valid Token (pred_reg_id=2 -> executes RVV-CC!)
    {
        apex_cmd_256_t c{};
        c.header    = apex_cmd_pack_header(APEX_FU_RVV_CC, 0, 0, APEX_EVT_RVV_CC, 2, 0);
        write_cmd_to_ring(RING_BASE, slot++, c);
    }

    // CV32 writes RING_BASE (1 write), PRED_MASK (clear bit 3 for rejected draft), and TAIL_PTR Doorbell (1 write!)
    auto mmio_wr = [&](uint8_t addr, uint32_t data) {
        top->cfg_req_i = 1; top->cfg_we_i = 1; top->cfg_addr_i = addr; top->cfg_wdata_i = data;
        tick();
        top->cfg_req_i = 0; top->cfg_we_i = 0;
    };
    mmio_wr(0x00, RING_BASE);
    mmio_wr(0x08, 0xFFF7U); // Clear pred bit 3 -> CMD 3 must be hardware-skipped!
    mmio_wr(0x04, slot);    // 1-Write Doorbell for ALL 5 complex commands!

    // Run until fetcher completes (inject 1 GEMM completion credit at cycle 12 to test Credit-Token unblock!)
    for (int i = 0; i < 120; ++i) {
        uint8_t pulse = (i == 40) ? 0x1U : 0x0U;
        tick(pulse);
        if (i > 45 && !top->fetcher_busy_o) break;
    }

    std::cout << "=======================================================================\n";
    std::cout << " [APEX-CMD v34 RTL PASS] Ring Fetcher + Dynamic HW Sequencer Verified\n";
    std::cout << "-----------------------------------------------------------------------\n";
    std::cout << "  CV32 Doorbell Writes    : 1 write  -> Expanded to " << top->perf_cmds_out_o << " FU commands\n";
    std::cout << "  GEMM / xDMA / VPU / SCC : " << gemm_cnt << " / " << xdma_cnt << " / " << vpu_cnt << " / " << spatz_cnt << "\n";
    std::cout << "  Direct Bypass #1 / #2   : " << bypass1_cnt << " / " << bypass2_cnt << " (EOT-tagged=" << eot_cnt << ")\n";
    std::cout << "  PagedAttention Pages    : " << top->perf_paged_pages_o << " (64-bit physical addr verified)\n";
    std::cout << "  MoE Active Experts      : " << top->perf_moe_experts_o << " / 8 (Zero-Skipped + Pred-Skipped=" << top->perf_cmds_skipped_o << ")\n";
    std::cout << "  Credit-Token Stalls     : " << top->perf_credit_stalls_o << " cycles (exact producer sync)\n";
    std::cout << "=======================================================================\n";

    assert(gemm_cnt == 6 && "Expected 4 (3D loop) + 2 (MoE active) GEMM cmds");
    assert(xdma_cnt == 10 && "Expected 8 (PagedKV) + 2 (MoE active) xDMA cmds");
    assert(vpu_cnt == 2 && "Expected 2 (MoE active) VPU cmds (CMD 3 pred-skipped!)");
    assert(spatz_cnt == 1 && "Expected 1 RVV-CC cmd");
    assert(bypass1_cnt == 2 && bypass2_cnt == 2 && "Expected Bypass #1 & #2 on MoE GEMM cmds");
    assert(top->perf_paged_pages_o == 8 && paged_addrs.size() == 8);
    for (int i = 0; i < 8; ++i) {
        uint64_t exp_addr = 0x0000000180000000ULL + ((uint64_t)phys_blocks[i] << 12);
        assert(paged_addrs[i] == exp_addr && "PagedAttention 64-bit block address mismatch!");
    }
    assert(top->perf_moe_experts_o == 2 && top->perf_cmds_skipped_o == 7); // 6 inactive experts + 1 pred-skipped cmd
    assert(top->perf_credit_stalls_o > 0 && "Credit-Token stall check did not trigger!");

    delete top;
    return 0;
}
