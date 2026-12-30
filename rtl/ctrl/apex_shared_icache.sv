// =============================================================================
// APEX-LLM v39: Tile-Level Shared I-Cache (Owned by Tile Main CV32, Shared w/ RVV-CC)
// -----------------------------------------------------------------------------
// Serves two instruction fetch masters with 1-cycle zero-stall hits and
// OBI-compliant miss refill from external L2 IMEM/FlooNoC:
//   - Port 0: Tile Main CV32E40X (priority 0)
//   - Port 1: RVV-CC Dedicated CV32E40X L0 I-Buffer Miss Refill (priority 1)
//   - Preload Port: Optional Main CV32 MMIO write for resident RVV microcode
// Parameterized via SSOT `arch_spec.yaml`: `ICACHE_KB` (16), `NUM_BANKS` (2).
// =============================================================================
`timescale 1ns/1ps

module apex_shared_icache
  import apex_hybrid_cfg_pkg::*;
#(
  parameter int unsigned ICACHE_KB = APEX_SHARED_ICACHE_KB,
  parameter int unsigned NUM_BANKS = APEX_SHARED_ICACHE_BANKS,
  parameter bit          ENABLE    = APEX_SHARED_ICACHE_EN
)(
  input  logic        clk_i,
  input  logic        rst_ni,

  // Port 0: Tile Main CV32E40X Instruction OBI
  input  logic        m_instr_req_i,
  input  logic [31:0] m_instr_addr_i,
  output logic        m_instr_gnt_o,
  output logic        m_instr_rvalid_o,
  output logic [31:0] m_instr_rdata_o,

  // Port 1: RVV-CC Dedicated CV32E40X (L0 I-Buffer Miss Refill) OBI
  input  logic        r_instr_req_i,
  input  logic [31:0] r_instr_addr_i,
  output logic        r_instr_gnt_o,
  output logic        r_instr_rvalid_o,
  output logic [31:0] r_instr_rdata_o,

  // Optional Resident Microcode Preload Port (from Tile Main CV32 MMIO)
  input  logic        preload_we_i,
  input  logic [31:0] preload_addr_i,
  input  logic [31:0] preload_wdata_i,

  // Upstream L2 IMEM / FlooNoC Narrow OBI Refill Port
  output logic        l2_instr_req_o,
  input  logic        l2_instr_gnt_i,
  input  logic        l2_instr_rvalid_i,
  output logic [31:0] l2_instr_addr_o,
  input  logic [31:0] l2_instr_rdata_i,

  // Telemetry Counters
  output logic [31:0] perf_icache_hits_o,
  output logic [31:0] perf_icache_misses_o
);

  localparam int unsigned WORDS = (ICACHE_KB > 0) ? (ICACHE_KB * 256) : 256; // 4096 words = 16 KB
  localparam int unsigned IDX_W = $clog2(WORDS);
  localparam int unsigned TAG_W = 32 - IDX_W - 2;

  // Direct-mapped Shared I-Cache Tag + Data SRAM (models 2-Bank interleaved SRAM macro)
  logic [31:0]      data_sram [0:WORDS-1];
  logic [TAG_W-1:0] tag_sram  [0:WORDS-1];
  logic [WORDS-1:0] valid_q;

  // Miss tracking (1 outstanding L2 refill -> strict OBI compliance, zero spurious rvalid)
  logic             miss_pending_q;
  logic             miss_owner_q;   // 0: Main CV32, 1: RVV-CC CV32
  logic [IDX_W-1:0] miss_idx_q;
  logic [TAG_W-1:0] miss_tag_q;

  // 1-cycle hit response registers
  logic             m_hit_rvalid_q, r_hit_rvalid_q;
  logic [31:0]      m_hit_rdata_q,  r_hit_rdata_q;

  // Port 0 / Port 1 tag lookup
  wire [IDX_W-1:0] m_idx = m_instr_addr_i[IDX_W+1:2];
  wire [TAG_W-1:0] m_tag = m_instr_addr_i[31:IDX_W+2];
  wire             m_hit = ENABLE && valid_q[m_idx] && (tag_sram[m_idx] == m_tag);

  wire [IDX_W-1:0] r_idx = r_instr_addr_i[IDX_W+1:2];
  wire [TAG_W-1:0] r_tag = r_instr_addr_i[31:IDX_W+2];
  wire             r_hit = ENABLE && valid_q[r_idx] && (tag_sram[r_idx] == r_tag);

  // 2:1 Arbiter: Main CV32 (Port 0) > RVV-CC L0 Miss (Port 1)
  wire can_accept   = !miss_pending_q && !preload_we_i;
  wire grant_m_hit  = can_accept && m_instr_req_i && m_hit;
  wire grant_m_miss = can_accept && m_instr_req_i && !m_hit;
  wire grant_r_hit  = can_accept && !m_instr_req_i && r_instr_req_i && r_hit;
  wire grant_r_miss = can_accept && !m_instr_req_i && r_instr_req_i && !r_hit;

  // L2 refill request on cache miss
  assign l2_instr_req_o  = grant_m_miss || grant_r_miss;
  assign l2_instr_addr_o = grant_m_miss ? m_instr_addr_i : r_instr_addr_i;

  // OBI Grant outputs
  assign m_instr_gnt_o = grant_m_hit || (grant_m_miss && l2_instr_gnt_i);
  assign r_instr_gnt_o = grant_r_hit || (grant_r_miss && l2_instr_gnt_i);

  // OBI Rvalid / Rdata outputs (hit 1-cycle registered OR miss pass-through on L2 rvalid)
  wire m_miss_rsp = miss_pending_q && !miss_owner_q && l2_instr_rvalid_i;
  wire r_miss_rsp = miss_pending_q &&  miss_owner_q && l2_instr_rvalid_i;

  assign m_instr_rvalid_o = m_hit_rvalid_q || m_miss_rsp;
  assign m_instr_rdata_o  = m_hit_rvalid_q ? m_hit_rdata_q : l2_instr_rdata_i;

  assign r_instr_rvalid_o = r_hit_rvalid_q || r_miss_rsp;
  assign r_instr_rdata_o  = r_hit_rvalid_q ? r_hit_rdata_q : l2_instr_rdata_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      miss_pending_q       <= 1'b0;
      miss_owner_q         <= 1'b0;
      miss_idx_q           <= '0;
      miss_tag_q           <= '0;
      m_hit_rvalid_q       <= 1'b0;
      m_hit_rdata_q        <= 32'd0;
      r_hit_rvalid_q       <= 1'b0;
      r_hit_rdata_q        <= 32'd0;
      perf_icache_hits_o   <= 32'd0;
      perf_icache_misses_o <= 32'd0;
      valid_q <= '0;
    end else begin
      m_hit_rvalid_q <= 1'b0;
      r_hit_rvalid_q <= 1'b0;

      // Resident microcode preload write (from Tile Main CV32)
      if (preload_we_i) begin
        data_sram[preload_addr_i[IDX_W+1:2]] <= preload_wdata_i;
        tag_sram[preload_addr_i[IDX_W+1:2]]  <= preload_addr_i[31:IDX_W+2];
        valid_q[preload_addr_i[IDX_W+1:2]]   <= 1'b1;
      end

      // Complete pending L2 refill
      if (miss_pending_q && l2_instr_rvalid_i) begin
        miss_pending_q <= 1'b0;
        if (ENABLE) begin
          data_sram[miss_idx_q] <= l2_instr_rdata_i;
          tag_sram[miss_idx_q]  <= miss_tag_q;
          valid_q[miss_idx_q]   <= 1'b1;
        end
      end

      // Serve Hit or Launch Miss
      if (grant_m_hit) begin
        m_hit_rvalid_q     <= 1'b1;
        m_hit_rdata_q      <= data_sram[m_idx];
        perf_icache_hits_o <= perf_icache_hits_o + 32'd1;
      end else if (grant_m_miss && l2_instr_gnt_i) begin
        miss_pending_q       <= 1'b1;
        miss_owner_q         <= 1'b0;
        miss_idx_q           <= m_idx;
        miss_tag_q           <= m_tag;
        perf_icache_misses_o <= perf_icache_misses_o + 32'd1;
      end else if (grant_r_hit) begin
        r_hit_rvalid_q     <= 1'b1;
        r_hit_rdata_q      <= data_sram[r_idx];
        perf_icache_hits_o <= perf_icache_hits_o + 32'd1;
      end else if (grant_r_miss && l2_instr_gnt_i) begin
        miss_pending_q       <= 1'b1;
        miss_owner_q         <= 1'b1;
        miss_idx_q           <= r_idx;
        miss_tag_q           <= r_tag;
        perf_icache_misses_o <= perf_icache_misses_o + 32'd1;
      end
    end
  end

endmodule
