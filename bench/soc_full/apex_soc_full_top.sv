// =============================================================================
// APEX-LLM v62: Unified Full-SoC Verilator Integration Wrapper
// -----------------------------------------------------------------------------
// Connects:
//   1) CVA6 AXI4-Lite Host MMIO Bridge (`apex_cva6_axi_lite_bridge`)
//   2) System Top Hardware Pod Sequencer (`apex_system_pod_sequencer`)
//   3) Real 3-stage NoC Reduction Offload ALU (`apex_noc_red_offload_alu`, LTP=32)
//   4) Real Upstream FlooGen 0.9.0 2x2 Pod NoC (`floo_apex_u_noc`:
//      4 apex_tile + 4 dram_ch = 8 floo_nw_chimney + 4 floo_nw_router)
//   5) All 4 DRAM channels [3:0] exposed directly to `libdramsim3.so` in C++
// =============================================================================
`timescale 1ns/1ps

module apex_soc_full_top
  import floo_pkg::*;
  import floo_apex_u_noc_pkg::*;
(
  input  logic                clk_i,
  input  logic                rst_ni,

  // CVA6 Host AXI4-Lite MMIO Port
  input  logic                s_axil_awvalid_i,
  output logic                s_axil_awready_o,
  input  logic [31:0]         s_axil_awaddr_i,
  input  logic                s_axil_wvalid_i,
  output logic                s_axil_wready_o,
  input  logic [31:0]         s_axil_wdata_i,
  input  logic [3:0]          s_axil_wstrb_i,
  output logic                s_axil_bvalid_o,
  input  logic                s_axil_bready_i,
  output logic [1:0]          s_axil_bresp_o,

  input  logic                s_axil_arvalid_i,
  output logic                s_axil_arready_o,
  input  logic [31:0]         s_axil_araddr_i,
  output logic                s_axil_rvalid_o,
  input  logic                s_axil_rready_i,
  output logic [31:0]         s_axil_rdata_o,
  output logic [1:0]          s_axil_rresp_o,

  // Exposed 4-Channel DRAM AXI4 Wide Read Ports (connected to libdramsim3.so)
  output logic [3:0]          dram_ar_valid_o,
  input  logic [3:0]          dram_ar_ready_i,
  output logic [3:0][47:0]    dram_ar_addr_o,
  output logic [3:0][3:0]     dram_ar_id_o,
  output logic [3:0][7:0]     dram_ar_len_o,

  input  logic [3:0]          dram_r_valid_i,
  output logic [3:0]          dram_r_ready_o,
  input  logic [3:0][511:0]   dram_r_data_i,
  input  logic [3:0]          dram_r_last_i,
  input  logic [3:0][3:0]     dram_r_id_i,

  // Telemetry & IRQ
  output logic                host_irq_done_o,
  output logic [31:0]         noc_rx_beats_o,
  output logic [31:0]         coll_verified_sum0_o,
  output logic [3:0]          tile_active_o
);

  // ---------------------------------------------------------------------------
  // 1) CVA6 AXI4-Lite Bridge <-> HW Pod Sequencer
  // ---------------------------------------------------------------------------
  logic        cmd_valid, cmd_ready, cmd_coll_en, seq_busy, seq_irq_done;
  logic [0:0]  cmd_pod_mask, pod_start, pod_done;
  logic [15:0] cmd_layer_cnt, cfg_tx_beats, perf_layers_done, perf_coll_cnt;
  logic [31:0] perf_total_cyc;
  logic        coll_start, coll_done;
  logic [31:0] noc_rx_beats_q;

  apex_cva6_axi_lite_bridge #(
    .N_PODS ( 1 )
  ) u_cva6_bridge (
    .clk_i             ( clk_i            ),
    .rst_ni            ( rst_ni           ),
    .s_axil_awvalid_i  ( s_axil_awvalid_i ),
    .s_axil_awready_o  ( s_axil_awready_o ),
    .s_axil_awaddr_i   ( s_axil_awaddr_i  ),
    .s_axil_wvalid_i   ( s_axil_wvalid_i  ),
    .s_axil_wready_o   ( s_axil_wready_o  ),
    .s_axil_wdata_i    ( s_axil_wdata_i   ),
    .s_axil_wstrb_i    ( s_axil_wstrb_i   ),
    .s_axil_bvalid_o   ( s_axil_bvalid_o  ),
    .s_axil_bready_i   ( s_axil_bready_i  ),
    .s_axil_bresp_o    ( s_axil_bresp_o   ),
    .s_axil_arvalid_i  ( s_axil_arvalid_i ),
    .s_axil_arready_o  ( s_axil_arready_o ),
    .s_axil_araddr_i   ( s_axil_araddr_i  ),
    .s_axil_rvalid_o   ( s_axil_rvalid_o  ),
    .s_axil_rready_i   ( s_axil_rready_i  ),
    .s_axil_rdata_o    ( s_axil_rdata_o   ),
    .s_axil_rresp_o    ( s_axil_rresp_o   ),
    .cmd_valid_o       ( cmd_valid        ),
    .cmd_ready_i       ( cmd_ready        ),
    .cmd_pod_mask_o    ( cmd_pod_mask     ),
    .cmd_layer_cnt_o   ( cmd_layer_cnt    ),
    .cmd_coll_en_o     ( cmd_coll_en      ),
    .cfg_tx_beats_o    ( cfg_tx_beats     ),
    .seq_busy_i        ( seq_busy         ),
    .seq_irq_done_i    ( seq_irq_done     ),
    .perf_layers_done_i( perf_layers_done ),
    .perf_total_cyc_i  ( perf_total_cyc   ),
    .perf_coll_cnt_i   ( perf_coll_cnt    ),
    .noc_rx_beats_i    ( noc_rx_beats_q   )
  );

  apex_system_pod_sequencer #(
    .N_PODS      ( 1 ),
    .D2D_UCIE_EN ( 0 ),
    .D2D_LAT_CYC ( 2 )
  ) u_pod_seq (
    .clk_i                ( clk_i            ),
    .rst_ni               ( rst_ni           ),
    .cmd_valid_i          ( cmd_valid        ),
    .cmd_ready_o          ( cmd_ready        ),
    .cmd_pod_mask_i       ( cmd_pod_mask     ),
    .cmd_layer_cnt_i      ( cmd_layer_cnt    ),
    .cmd_coll_en_i        ( cmd_coll_en      ),
    .pod_start_o          ( pod_start        ),
    .pod_done_i           ( pod_done         ),
    .coll_start_o         ( coll_start       ),
    .coll_done_i          ( coll_done        ),
    .irq_done_o           ( seq_irq_done     ),
    .busy_o               ( seq_busy         ),
    .perf_layers_done_o   ( perf_layers_done ),
    .perf_total_cyc_o     ( perf_total_cyc   ),
    .perf_coll_sync_cnt_o ( perf_coll_cnt    ),
    .dbg_state_o          (                  )
  );

  assign host_irq_done_o = seq_irq_done;
  assign noc_rx_beats_o  = noc_rx_beats_q;

  // ---------------------------------------------------------------------------
  // 2) Real 4-Tile Wide AXI4 Traffic Generators Driven by `pod_start`
  //    Each tile stripes requests across all 4 DRAM channels (0x80000000 base)
  // ---------------------------------------------------------------------------
  axi_narrow_in_req_t  [1:0][1:0] n_in_req;
  axi_narrow_in_rsp_t  [1:0][1:0] n_in_rsp;
  axi_wide_in_req_t    [1:0][1:0] w_in_req;
  axi_wide_in_rsp_t    [1:0][1:0] w_in_rsp;
  axi_narrow_out_req_t [1:0][1:0] n_out_req;
  axi_narrow_out_rsp_t [1:0][1:0] n_out_rsp;
  axi_wide_out_req_t   [1:0][1:0] w_out_req;
  axi_wide_out_rsp_t   [1:0][1:0] w_out_rsp;
  axi_wide_out_req_t   [3:0]      dram_req;
  axi_wide_out_rsp_t   [3:0]      dram_rsp;

  logic [3:0][15:0] tile_sent_q, tile_recv_q;
  logic [3:0]       tile_busy_q, tile_done_pulse_q;
  logic [3:0][31:0] tile_accum_q;

  // DRAM channel address aperture split inside FlooGen addr map (256MB/ch)
  // Tile t sends beat b to channel (t ^ b) % 4 so all 4 LP6 channels saturate!
  logic [3:0][47:0] tile_sw_addr, tile_remapped_addr;
  logic [3:0][1:0]  tile_remapped_ch;
  logic [2:0]       remap_mode;
  assign remap_mode = (cfg_tx_beats >= 16'd16) ? 3'd3 : 3'd1; // STRIPE_1KB for 1KB bursts, STRIPE_64B otherwise

  for (genvar gy = 0; gy < 2; gy++) begin : gen_tile_remap_y
    for (genvar gx = 0; gx < 2; gx++) begin : gen_tile_remap_x
      localparam int IDX = gy * 2 + gx;
      // Pure contiguous SW address (no manual channel-bit placement in tile!)
      assign tile_sw_addr[IDX] = 48'h0000_8000_0000 + (48'(IDX) << 18) + (48'(tile_sent_q[IDX]) << 6);

      apex_dram_addr_remapper #(
        .ADDR_W     ( 48               ),
        .NUM_CH     ( 4                ),
        .CH_MSB_OFF ( 28               ),
        .DRAM_BASE  ( 48'h0000_8000_0000 )
      ) u_tile_dram_remap (
        .cfg_mode_i ( remap_mode              ),
        .addr_i     ( tile_sw_addr[IDX]       ),
        .addr_o     ( tile_remapped_addr[IDX] ),
        .ch_sel_o   ( tile_remapped_ch[IDX]   )
      );
    end
  end

  always_comb begin
    n_in_req  = '0;
    w_in_req  = '0;
    n_out_rsp = '0;
    w_out_rsp = '0;
    dram_rsp  = '0;

    for (int y = 0; y < 2; y++) begin
      for (int x = 0; x < 2; x++) begin
        int idx = y * 2 + x;
        w_in_req[y][x].ar_valid = tile_busy_q[idx] && (tile_sent_q[idx] < cfg_tx_beats);
        w_in_req[y][x].ar.addr  = tile_remapped_addr[idx];
        w_in_req[y][x].ar.id    = tile_sent_q[idx][8:4];
        w_in_req[y][x].ar.len   = (cfg_tx_beats >= 16'd16) ? 8'd15 : 8'd0;
        w_in_req[y][x].ar.size  = 3'd6;   // 64B (512b)
        w_in_req[y][x].ar.burst = 2'b01;  // INCR
        w_in_req[y][x].r_ready  = 1'b1;

        w_out_rsp[y][x].ar_ready = 1'b1;
        w_out_rsp[y][x].aw_ready = 1'b1;
        w_out_rsp[y][x].w_ready  = 1'b1;
      end
    end

    for (int c = 0; c < 4; c++) begin
      dram_rsp[c].ar_ready = dram_ar_ready_i[c];
      dram_rsp[c].r_valid  = dram_r_valid_i[c];
      dram_rsp[c].r.data   = dram_r_data_i[c];
      dram_rsp[c].r.last   = dram_r_last_i[c];
      dram_rsp[c].r.id     = dram_r_id_i[c];
      dram_rsp[c].r.resp   = 2'b00;
    end
  end

  for (genvar c = 0; c < 4; c++) begin : gen_dram_ports
    assign dram_ar_valid_o[c] = dram_req[c].ar_valid;
    assign dram_ar_addr_o[c]  = dram_req[c].ar.addr;
    assign dram_ar_id_o[c]    = dram_req[c].ar.id;
    assign dram_ar_len_o[c]   = dram_req[c].ar.len;
    assign dram_r_ready_o[c]  = dram_req[c].r_ready;
  end

  assign tile_active_o = tile_busy_q;

  logic [31:0] rx_inc;
  always_comb begin
    rx_inc = 32'd0;
    for (int y = 0; y < 2; y++) begin
      for (int x = 0; x < 2; x++) begin
        if (tile_busy_q[y*2+x] && w_in_rsp[y][x].r_valid && w_in_req[y][x].r_ready) begin
          rx_inc = rx_inc + 32'd1;
        end
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      tile_sent_q       <= '0;
      tile_recv_q       <= '0;
      tile_busy_q       <= '0;
      tile_done_pulse_q <= '0;
      tile_accum_q      <= '0;
      noc_rx_beats_q    <= '0;
    end else begin
      tile_done_pulse_q <= '0;
      noc_rx_beats_q    <= noc_rx_beats_q + rx_inc;
      for (int y = 0; y < 2; y++) begin
        for (int x = 0; x < 2; x++) begin
          int idx = y * 2 + x;
          if (pod_start[0]) begin
            tile_busy_q[idx]  <= 1'b1;
            tile_sent_q[idx]  <= 16'd0;
            tile_recv_q[idx]  <= 16'd0;
            tile_accum_q[idx] <= 32'd0;
          end else if (tile_busy_q[idx]) begin
            if (w_in_req[y][x].ar_valid && w_in_rsp[y][x].ar_ready) begin
              tile_sent_q[idx] <= tile_sent_q[idx] + ((cfg_tx_beats >= 16'd16) ? 16'd16 : 16'd1);
            end
            if (w_in_rsp[y][x].r_valid && w_in_req[y][x].r_ready) begin
              tile_recv_q[idx]  <= tile_recv_q[idx] + 16'd1;
              tile_accum_q[idx] <= tile_accum_q[idx] + w_in_rsp[y][x].r.data[31:0];
              if (tile_recv_q[idx] + 16'd1 >= cfg_tx_beats) begin
                tile_busy_q[idx]       <= 1'b0;
                tile_done_pulse_q[idx] <= 1'b1;
              end
            end
          end
        end
      end
    end
  end

  logic [3:0] pod_tile_done_lat_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      pod_tile_done_lat_q <= '0;
    end else if (pod_start[0]) begin
      pod_tile_done_lat_q <= '0;
    end else begin
      pod_tile_done_lat_q <= pod_tile_done_lat_q | tile_done_pulse_q;
      if (&(pod_tile_done_lat_q | tile_done_pulse_q)) begin
        pod_tile_done_lat_q <= '0;
      end
    end
  end
  assign pod_done[0] = &(pod_tile_done_lat_q | tile_done_pulse_q) && (|tile_done_pulse_q);

  // ---------------------------------------------------------------------------
  // 3) Real 3-Stage NoC Reduction Offload ALU (`INT32` partial-sum verify)
  // ---------------------------------------------------------------------------
  logic         alu_req_valid, alu_req_ready, alu_rsp_valid;
  logic [511:0] alu_rsp_data;
  logic         coll_start_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      alu_req_valid        <= 1'b0;
      coll_done            <= 1'b0;
      coll_start_q         <= 1'b0;
      coll_verified_sum0_o <= 32'd0;
    end else begin
      coll_start_q  <= coll_start;
      coll_done     <= 1'b0;
      alu_req_valid <= 1'b0;
      if (coll_start && !coll_start_q) begin
        alu_req_valid <= 1'b1;
      end
      if (alu_rsp_valid) begin
        coll_verified_sum0_o <= alu_rsp_data[31:0];
        coll_done            <= 1'b1;
      end
    end
  end

  apex_noc_red_offload_alu u_red_alu (
    .clk_i          ( clk_i                                  ),
    .rst_ni         ( rst_ni                                 ),
    .req_valid_i    ( alu_req_valid                          ),
    .req_ready_o    ( alu_req_ready                          ),
    .req_op_i       ( 4'd0                                   ), // INT32_SUM
    .req_op_a_i     ( {480'd0, tile_accum_q[0] + tile_accum_q[1]} ),
    .req_op_b_i     ( {480'd0, tile_accum_q[2] + tile_accum_q[3]} ),
    .rsp_valid_o    ( alu_rsp_valid                          ),
    .rsp_ready_i    ( 1'b1                                   ),
    .rsp_data_o     ( alu_rsp_data                           )
  );

  // ---------------------------------------------------------------------------
  // 4) REAL Upstream FlooGen 0.9.0 2x2 Pod NoC (`floo_apex_u_noc`)
  // ---------------------------------------------------------------------------
  floo_apex_u_noc u_floo_u_noc (
    .clk_i                     ( clk_i     ),
    .rst_ni                    ( rst_ni    ),
    .test_enable_i             ( 1'b0      ),
    .apex_tile_narrow_in_req_i ( n_in_req  ),
    .apex_tile_narrow_in_rsp_o ( n_in_rsp  ),
    .apex_tile_wide_in_req_i   ( w_in_req  ),
    .apex_tile_wide_in_rsp_o   ( w_in_rsp  ),
    .apex_tile_narrow_out_req_o( n_out_req ),
    .apex_tile_narrow_out_rsp_i( n_out_rsp ),
    .apex_tile_wide_out_req_o  ( w_out_req ),
    .apex_tile_wide_out_rsp_i  ( w_out_rsp ),
    .dram_ch_wide_out_req_o    ( dram_req  ),
    .dram_ch_wide_out_rsp_i    ( dram_rsp  )
  );

endmodule
