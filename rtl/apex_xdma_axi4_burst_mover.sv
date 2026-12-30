// =============================================================================
// APEX-xDMA iDMA-Grade AXI4 Burst Mover (v20)
// -----------------------------------------------------------------------------
// Brings PULP iDMA's AXI4 burst capabilities to APEX xDMA without sacrificing
// APEX's 11-Format inline decompressor, 2D transpose reshuffler, or bypasses:
//   - Automatic 4KB AXI4 boundary splitting (IEEE/ARM AXI4 compliant)
//   - Configurable MAX_BURST_LEN (16/64/256 beats)
//   - Bidirectional transfers:
//       * dir_i = 0 (L2 -> L1): AXI4 AR/R Read Burst -> Stream into xDMA Dec/Reshuffle
//       * dir_i = 1 (L1 -> L2): L1 TCDM Read Stream  -> AXI4 AW/W/B Writeback Burst
//   - 2D Strided ND support (num_reps_i, stride_bytes_i)
//   - Hardware PMU telemetry: rd_bursts, wr_bursts, 4kb_splits
// =============================================================================
module apex_xdma_axi4_burst_mover #(
  parameter int unsigned DATA_W        = 512,
  parameter int unsigned ADDR_W        = 32,
  parameter int unsigned AXI_ID_W      = 4,
  parameter int unsigned MAX_BURST_LEN = 16
)(
  input  logic                    clk_i,
  input  logic                    rst_ni,
  input  logic                    flush_i,

  // Command Interface (from apex_xdma_reshuffler_shell active descriptor)
  input  logic                    cmd_valid_i,
  output logic                    cmd_ready_o,
  input  logic                    cmd_dir_i,        // 0: L2->L1 Read, 1: L1->L2 Writeback
  input  logic [ADDR_W-1:0]       cmd_l2_addr_i,
  input  logic [15:0]             cmd_num_beats_i,  // beats per repetition
  input  logic [15:0]             cmd_stride_b_i,   // L2 byte stride between 2D reps
  input  logic [15:0]             cmd_num_reps_i,   // 2D repetition count (>=1)

  output logic                    busy_o,
  output logic                    done_o,

  // Read Data Stream Output (L2 -> xDMA Decompressor / Reshuffler)
  output logic                    rd_stream_valid_o,
  input  logic                    rd_stream_ready_i,
  output logic [DATA_W-1:0]       rd_stream_data_o,

  // Write Data Stream Input (L1 TCDM -> AXI4 Writeback)
  input  logic                    wr_stream_valid_i,
  output logic                    wr_stream_ready_o,
  input  logic [DATA_W-1:0]       wr_stream_data_i,

  // AXI4 Read Address Channel (AR)
  output logic                    m_axi_arvalid_o,
  input  logic                    m_axi_arready_i,
  output logic [AXI_ID_W-1:0]     m_axi_arid_o,
  output logic [ADDR_W-1:0]       m_axi_araddr_o,
  output logic [7:0]              m_axi_arlen_o,
  output logic [2:0]              m_axi_arsize_o,
  output logic [1:0]              m_axi_arburst_o,

  // AXI4 Read Data Channel (R)
  input  logic                    m_axi_rvalid_i,
  output logic                    m_axi_rready_o,
  input  logic [DATA_W-1:0]       m_axi_rdata_i,
  input  logic                    m_axi_rlast_i,

  // AXI4 Write Address Channel (AW)
  output logic                    m_axi_awvalid_o,
  input  logic                    m_axi_awready_i,
  output logic [AXI_ID_W-1:0]     m_axi_awid_o,
  output logic [ADDR_W-1:0]       m_axi_awaddr_o,
  output logic [7:0]              m_axi_awlen_o,
  output logic [2:0]              m_axi_awsize_o,
  output logic [1:0]              m_axi_awburst_o,

  // AXI4 Write Data Channel (W)
  output logic                    m_axi_wvalid_o,
  input  logic                    m_axi_wready_i,
  output logic [DATA_W-1:0]       m_axi_wdata_o,
  output logic [DATA_W/8-1:0]     m_axi_wstrb_o,
  output logic                    m_axi_wlast_o,

  // AXI4 Write Response Channel (B)
  input  logic                    m_axi_bvalid_i,
  output logic                    m_axi_bready_o,

  // Telemetry Counters
  output logic [31:0]             perf_axi_rd_bursts_o,
  output logic [31:0]             perf_axi_wr_bursts_o,
  output logic [31:0]             perf_4kb_splits_o
);

  localparam int unsigned BYTES_PER_BEAT = DATA_W / 8;
  localparam int unsigned BEAT_SHIFT     = $clog2(BYTES_PER_BEAT);
  localparam logic [2:0]  AXI_SIZE_CODE  = BEAT_SHIFT[2:0];
  localparam logic [15:0] MAX_B_16       = MAX_BURST_LEN[15:0];

  typedef enum logic [2:0] {
    ST_IDLE     = 3'd0,
    ST_RD_AR    = 3'd1,
    ST_RD_DATA  = 3'd2,
    ST_WR_AW    = 3'd3,
    ST_WR_DATA  = 3'd4,
    ST_WR_RESP  = 3'd5
  } state_e;

  state_e            st_q;
  logic [ADDR_W-1:0] rep_base_addr_q;
  logic [ADDR_W-1:0] cur_addr_q;
  logic [15:0]       beats_per_rep_q;
  logic [15:0]       rem_rep_beats_q;
  logic [15:0]       rem_reps_q;
  logic [15:0]       stride_b_q;
  logic [15:0]       cur_burst_rem_q;
  logic [7:0]        cur_axlen_q;
  logic              done_q;

  logic [31:0]       rd_bursts_q, wr_bursts_q, splits_4kb_q;

  // 4KB boundary calculation: remaining bytes in current 4KB page -> beats
  logic [12:0] bytes_to_4kb;
  logic [15:0] beats_to_4kb;
  logic [15:0] max_capped_beats;
  logic [15:0] next_burst_beats;
  logic        is_4kb_split;

  always_comb begin
    bytes_to_4kb     = 13'd4096 - {1'b0, cur_addr_q[11:0]};
    beats_to_4kb     = {3'd0, bytes_to_4kb} >> BEAT_SHIFT;
    if (beats_to_4kb == 16'd0) beats_to_4kb = 16'd1;
    max_capped_beats = (rem_rep_beats_q < MAX_B_16) ? rem_rep_beats_q : MAX_B_16;
    is_4kb_split     = (beats_to_4kb < max_capped_beats);
    next_burst_beats = is_4kb_split ? beats_to_4kb : max_capped_beats;
  end

  assign cmd_ready_o          = (st_q == ST_IDLE);
  assign busy_o               = (st_q != ST_IDLE);
  assign done_o               = done_q;
  assign perf_axi_rd_bursts_o = rd_bursts_q;
  assign perf_axi_wr_bursts_o = wr_bursts_q;
  assign perf_4kb_splits_o    = splits_4kb_q;

  // AXI4 AR channel
  assign m_axi_arvalid_o = (st_q == ST_RD_AR);
  assign m_axi_arid_o    = '0;
  assign m_axi_araddr_o  = cur_addr_q;
  assign m_axi_arlen_o   = next_burst_beats[7:0] - 8'd1;
  assign m_axi_arsize_o  = AXI_SIZE_CODE;
  assign m_axi_arburst_o = 2'b01; // INCR

  // AXI4 R channel -> Read Data Stream
  assign rd_stream_valid_o = (st_q == ST_RD_DATA) && m_axi_rvalid_i;
  assign rd_stream_data_o  = m_axi_rdata_i;
  assign m_axi_rready_o    = (st_q == ST_RD_DATA) && rd_stream_ready_i;

  // AXI4 AW channel
  assign m_axi_awvalid_o = (st_q == ST_WR_AW);
  assign m_axi_awid_o    = '0;
  assign m_axi_awaddr_o  = cur_addr_q;
  assign m_axi_awlen_o   = next_burst_beats[7:0] - 8'd1;
  assign m_axi_awsize_o  = AXI_SIZE_CODE;
  assign m_axi_awburst_o = 2'b01; // INCR

  // AXI4 W channel <- Write Data Stream
  assign m_axi_wvalid_o    = (st_q == ST_WR_DATA) && wr_stream_valid_i;
  assign m_axi_wdata_o     = wr_stream_data_i;
  assign m_axi_wstrb_o     = {(DATA_W/8){1'b1}};
  assign m_axi_wlast_o     = (cur_burst_rem_q == 16'd1);
  assign wr_stream_ready_o = (st_q == ST_WR_DATA) && m_axi_wready_i;

  // AXI4 B channel
  assign m_axi_bready_o = (st_q == ST_WR_RESP);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      st_q            <= ST_IDLE;
      rep_base_addr_q <= '0;
      cur_addr_q      <= '0;
      beats_per_rep_q <= 16'd0;
      rem_rep_beats_q <= 16'd0;
      rem_reps_q      <= 16'd0;
      stride_b_q      <= 16'd0;
      cur_burst_rem_q <= 16'd0;
      cur_axlen_q     <= 8'd0;
      done_q          <= 1'b0;
      rd_bursts_q     <= 32'd0;
      wr_bursts_q     <= 32'd0;
      splits_4kb_q    <= 32'd0;
    end else begin
      done_q <= 1'b0;

      if (flush_i) begin
        st_q            <= ST_IDLE;
        rem_rep_beats_q <= 16'd0;
        rem_reps_q      <= 16'd0;
        cur_burst_rem_q <= 16'd0;
      end else begin
        unique case (st_q)
          ST_IDLE: begin
            if (cmd_valid_i && (cmd_num_beats_i != 16'd0)) begin
              rep_base_addr_q <= cmd_l2_addr_i;
              cur_addr_q      <= cmd_l2_addr_i;
              beats_per_rep_q <= cmd_num_beats_i;
              rem_rep_beats_q <= cmd_num_beats_i;
              rem_reps_q      <= (cmd_num_reps_i == 16'd0) ? 16'd1 : cmd_num_reps_i;
              stride_b_q      <= (cmd_stride_b_i == 16'd0) ? (cmd_num_beats_i << BEAT_SHIFT) : cmd_stride_b_i;
              st_q            <= cmd_dir_i ? ST_WR_AW : ST_RD_AR;
            end
          end

          ST_RD_AR: begin
            if (m_axi_arvalid_o && m_axi_arready_i) begin
              cur_burst_rem_q <= next_burst_beats;
              cur_axlen_q     <= next_burst_beats[7:0] - 8'd1;
              rd_bursts_q     <= rd_bursts_q + 32'd1;
              if (is_4kb_split) splits_4kb_q <= splits_4kb_q + 32'd1;
              st_q            <= ST_RD_DATA;
            end
          end

          ST_RD_DATA: begin
            if (m_axi_rvalid_i && m_axi_rready_o) begin
              cur_addr_q <= cur_addr_q + ADDR_W'(BYTES_PER_BEAT);
              if (cur_burst_rem_q == 16'd1 || m_axi_rlast_i) begin
                if (rem_rep_beats_q <= ({8'd0, cur_axlen_q} + 16'd1)) begin
                  if (rem_reps_q <= 16'd1) begin
                    st_q   <= ST_IDLE;
                    done_q <= 1'b1;
                  end else begin
                    rem_reps_q      <= rem_reps_q - 16'd1;
                    rep_base_addr_q <= rep_base_addr_q + {16'd0, stride_b_q};
                    cur_addr_q      <= rep_base_addr_q + {16'd0, stride_b_q};
                    rem_rep_beats_q <= beats_per_rep_q;
                    st_q            <= ST_RD_AR;
                  end
                end else begin
                  rem_rep_beats_q <= rem_rep_beats_q - ({8'd0, cur_axlen_q} + 16'd1);
                  st_q            <= ST_RD_AR;
                end
              end else begin
                cur_burst_rem_q <= cur_burst_rem_q - 16'd1;
              end
            end
          end

          ST_WR_AW: begin
            if (m_axi_awvalid_o && m_axi_awready_i) begin
              cur_burst_rem_q <= next_burst_beats;
              cur_axlen_q     <= next_burst_beats[7:0] - 8'd1;
              wr_bursts_q     <= wr_bursts_q + 32'd1;
              if (is_4kb_split) splits_4kb_q <= splits_4kb_q + 32'd1;
              st_q            <= ST_WR_DATA;
            end
          end

          ST_WR_DATA: begin
            if (m_axi_wvalid_o && m_axi_wready_i) begin
              cur_addr_q <= cur_addr_q + ADDR_W'(BYTES_PER_BEAT);
              if (cur_burst_rem_q == 16'd1) begin
                st_q <= ST_WR_RESP;
              end else begin
                cur_burst_rem_q <= cur_burst_rem_q - 16'd1;
              end
            end
          end

          ST_WR_RESP: begin
            if (m_axi_bvalid_i && m_axi_bready_o) begin
              if (rem_rep_beats_q <= ({8'd0, cur_axlen_q} + 16'd1)) begin
                if (rem_reps_q <= 16'd1) begin
                  st_q   <= ST_IDLE;
                  done_q <= 1'b1;
                end else begin
                  rem_reps_q      <= rem_reps_q - 16'd1;
                  rep_base_addr_q <= rep_base_addr_q + {16'd0, stride_b_q};
                  cur_addr_q      <= rep_base_addr_q + {16'd0, stride_b_q};
                  rem_rep_beats_q <= beats_per_rep_q;
                  st_q            <= ST_WR_AW;
                end
              end else begin
                rem_rep_beats_q <= rem_rep_beats_q - ({8'd0, cur_axlen_q} + 16'd1);
                st_q            <= ST_WR_AW;
              end
            end
          end

          default: st_q <= ST_IDLE;
        endcase
      end
    end
  end

endmodule
