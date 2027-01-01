// =============================================================================
// APEX-LLM v63: Sync-Async (GALS / CDC) Pod Boundary Link
// -----------------------------------------------------------------------------
// Reuses real upstream PULP `common_cells` Gray-code CDC FIFO (`cdc_fifo_gray`)
// to isolate Pod-internal 1 GHz synchronous Group domains from inter-Pod System
// NoC or DRAM memory controller asynchronous clock domains.
//
// Set `BYPASS_SYNC = 1` when both sides share the same synchronous clock domain
// (zero CDC latency, zero FIFO area overhead — inheriting TeraNoC flexibility).
// =============================================================================
`timescale 1ns/1ps

module apex_pod_cdc_link #(
  parameter int unsigned DATA_W      = 512,
  parameter int unsigned LOG_DEPTH   = 3,    // 8-entry Gray-code async FIFO
  parameter bit          BYPASS_SYNC = 1'b0  // 1=sync bypass, 0=real async cdc_fifo_gray
)(
  // Source (e.g., Pod-internal 1 GHz Sync Domain)
  input  logic              src_clk_i,
  input  logic              src_rst_ni,
  input  logic [DATA_W-1:0] src_data_i,
  input  logic              src_valid_i,
  output logic              src_ready_o,

  // Destination (e.g., Inter-Pod NoC / DRAM MC Clock Domain)
  input  logic              dst_clk_i,
  input  logic              dst_rst_ni,
  output logic [DATA_W-1:0] dst_data_o,
  output logic              dst_valid_o,
  input  logic              dst_ready_i
);

  if (BYPASS_SYNC) begin : gen_sync_bypass
    assign dst_data_o  = src_data_i;
    assign dst_valid_o = src_valid_i;
    assign src_ready_o = dst_ready_i;
  end else begin : gen_async_cdc
    // Real upstream pulp-platform/common_cells cdc_fifo_gray
    cdc_fifo_gray #(
      .T          ( logic [DATA_W-1:0] ),
      .LOG_DEPTH  ( LOG_DEPTH          ),
      .SYNC_STAGES( 2                  )
    ) u_cdc_fifo (
      .src_rst_ni ( src_rst_ni  ),
      .src_clk_i  ( src_clk_i   ),
      .src_data_i ( src_data_i  ),
      .src_valid_i( src_valid_i ),
      .src_ready_o( src_ready_o ),
      .dst_rst_ni ( dst_rst_ni  ),
      .dst_clk_i  ( dst_clk_i   ),
      .dst_data_o ( dst_data_o  ),
      .dst_valid_o( dst_valid_o ),
      .dst_ready_i( dst_ready_i )
    );
  end

endmodule
