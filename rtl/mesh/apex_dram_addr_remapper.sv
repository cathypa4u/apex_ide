// =============================================================================
// APEX-LLM v63: Configurable DRAM Channel Address Remapper
// -----------------------------------------------------------------------------
// Inspired by upstream TeraNoC `axi_L2_interleaver.sv` & `mempool_addr_scrambler.sv`
// (see `third_party/TeraNoC/hardware/src/`).
//
// Translates contiguous software DRAM addresses inside `[DRAM_BASE, DRAM_BASE + TOTAL_SIZE)`
// into channel-interleaved addresses placing channel select bits at `CH_MSB_OFF`
// (default bit 28 -> `addr[29:28]` matching FlooGen `dram_ch[0..3]` 256MB windows
// AND DRAMsim3 `address_mapping = chrorababgco`).
//
// Runtime `cfg_mode_i` (inherits TeraNoC config freedom):
//   3'd0: BYPASS      - pass address unchanged
//   3'd1: STRIPE_64B  - swap `addr[7:6]`   <-> `addr[29:28]` (64B beat interleave)
//   3'd2: STRIPE_256B - swap `addr[9:8]`   <-> `addr[29:28]` (256B interleave)
//   3'd3: STRIPE_1KB  - swap `addr[11:10]` <-> `addr[29:28]` (1KB burst interleave)
//   3'd4: XOR_HASH    - channel = `addr[11:10] ^ addr[15:14]` (reduces stride conflicts)
//
// Pure 1-level combinational mux/XOR -> negligible delay at 1 GHz.
// =============================================================================
`timescale 1ns/1ps

module apex_dram_addr_remapper #(
  parameter int unsigned ADDR_W      = 48,
  parameter int unsigned NUM_CH      = 4,
  parameter int unsigned CH_MSB_OFF  = 28,               // 256 MiB window per channel
  parameter logic [ADDR_W-1:0] DRAM_BASE = 48'h0000_8000_0000
)(
  input  logic [2:0]        cfg_mode_i,
  input  logic [ADDR_W-1:0] addr_i,
  output logic [ADDR_W-1:0] addr_o,
  output logic [$clog2(NUM_CH)-1:0] ch_sel_o
);

  localparam int unsigned CH_BITS = (NUM_CH <= 1) ? 1 : $clog2(NUM_CH);
  localparam int unsigned TOTAL_DRAM_BITS = CH_MSB_OFF + CH_BITS;

  logic in_dram_range;
  assign in_dram_range = (addr_i >= DRAM_BASE) &&
                         (addr_i < (DRAM_BASE + (ADDR_W'(1) << TOTAL_DRAM_BITS)));

  logic [CH_BITS-1:0] ch_raw, ch_swizzled;

  always_comb begin
    addr_o      = addr_i;
    ch_raw      = addr_i[CH_MSB_OFF +: CH_BITS];
    ch_swizzled = ch_raw;

    if (in_dram_range && NUM_CH >= 2) begin
      unique case (cfg_mode_i)
        3'd1: begin // STRIPE_64B: swap addr[6 +: CH_BITS] <-> addr[CH_MSB_OFF +: CH_BITS]
          ch_swizzled = addr_i[6 +: CH_BITS];
          addr_o[CH_MSB_OFF +: CH_BITS] = ch_swizzled;
          addr_o[6 +: CH_BITS]          = ch_raw;
        end
        3'd2: begin // STRIPE_256B: swap addr[8 +: CH_BITS] <-> addr[CH_MSB_OFF +: CH_BITS]
          ch_swizzled = addr_i[8 +: CH_BITS];
          addr_o[CH_MSB_OFF +: CH_BITS] = ch_swizzled;
          addr_o[8 +: CH_BITS]          = ch_raw;
        end
        3'd3: begin // STRIPE_1KB: swap addr[10 +: CH_BITS] <-> addr[CH_MSB_OFF +: CH_BITS]
          ch_swizzled = addr_i[10 +: CH_BITS];
          addr_o[CH_MSB_OFF +: CH_BITS] = ch_swizzled;
          addr_o[10 +: CH_BITS]         = ch_raw;
        end
        3'd4: begin // XOR_HASH: anti-conflict hash across burst & bank bits
          ch_swizzled = addr_i[10 +: CH_BITS] ^ addr_i[14 +: CH_BITS];
          addr_o[CH_MSB_OFF +: CH_BITS] = ch_swizzled;
          addr_o[10 +: CH_BITS]         = ch_raw ^ addr_i[14 +: CH_BITS];
        end
        default: begin // BYPASS
          addr_o      = addr_i;
          ch_swizzled = ch_raw;
        end
      endcase
    end
  end

  assign ch_sel_o = ch_swizzled;

endmodule
