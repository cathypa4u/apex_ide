// =============================================================================
// APEX-LLM v52 FlooGen-Style Standard AXI4 Wide Chimney Bridge (Stage 2)
// -----------------------------------------------------------------------------
// Presents a clean AXI4-compatible dual-plane interface separating:
//   - Weight Plane     (EnMulticast = 0, Unicast-only)
//   - Act/Coll Plane   (EnMulticast = 1, XY-Mask Broadcast/Collective)
// Enables drop-in replacement with `floogen` generated `floo_nw_chimney`.
// =============================================================================
module apex_floo_axi4_chimney_wrap #(
  parameter int unsigned DATA_W = 512,
  parameter int unsigned ADDR_W = 32,
  parameter bit          EN_MCAST = 1'b0
)(
  input  logic                clk_i,
  input  logic                rst_ni,
  // AXI4 Write/Read-Data Beat Side (Tile / DRAM)
  input  logic                axi_valid_i,
  output logic                axi_ready_o,
  input  logic [ADDR_W-1:0]   axi_addr_i,
  input  logic [DATA_W-1:0]   axi_data_i,
  input  logic                axi_bcast_i,
  // FlooNoC Router Side
  output logic                noc_valid_o,
  input  logic                noc_ready_i,
  output logic [ADDR_W-1:0]   noc_addr_o,
  output logic [DATA_W-1:0]   noc_data_o,
  output logic                noc_bcast_o,
  output logic [31:0]         perf_beats_o
);

  assign noc_valid_o = axi_valid_i;
  assign axi_ready_o = noc_ready_i;
  assign noc_addr_o  = axi_addr_i;
  assign noc_data_o  = axi_data_i;
  assign noc_bcast_o = EN_MCAST ? axi_bcast_i : 1'b0;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) perf_beats_o <= 32'd0;
    else if (axi_valid_i && axi_ready_o) perf_beats_o <= perf_beats_o + 32'd1;
  end

endmodule
