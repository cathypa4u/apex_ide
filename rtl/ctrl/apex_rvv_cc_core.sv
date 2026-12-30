// =============================================================================
// APEX-LLM v39: RVV-CC Core Complex (Dedicated CV32E40X + L0 I-Buf + CV-X-IF)
// -----------------------------------------------------------------------------
// Architecture (Dual-CV32E40X Tile, FU3 = APEX_RVV_CC):
//   - Local L0 Instruction Buffer (`L0_IBUF_BYTES = 1024`, 256 x 32b words):
//     Serves tight RVV 1.0 loops in 1 cycle with ZERO conflict against Main CV32.
//     L0 misses automatically fetch from the Tile's Shared 16 KB I-Cache (Port 1).
//   - Dedicated 2nd `cv32e40x_core` (`ifdef USE_UPSTREAM_CV32E40X`, X_EXT=1)
//     connected via `cv32e40x_if_xif` -> `apex_cvxif_spatz_adapter` (16-entry
//     Decoupled Issue Queue + 1-Cycle `vsetvl` Fast-Path + 1 GHz Reg-Slice).
//   - 4-Deep Hardware Command Queue + Extensible 256-Op Kernel Dispatch Table
//     (MMIO 0x0010_3070..7C) + 1-Cycle `rvv_cc_done_pulse_o` credit.
// =============================================================================
`timescale 1ns/1ps

module apex_rvv_cc_core #(
  parameter int unsigned L0_IBUF_BYTES    = 1024,
  parameter int unsigned ISSUE_Q_DEPTH    = 16,
  parameter bit          FAST_VSETVL_EN   = 1'b1,
  parameter bit          ACC_REG_SLICE_EN = 1'b1,
  parameter int unsigned MAX_UKERNELS     = 32,
  parameter bit          VENTAGLIO_EN     = 1'b0,
  parameter int unsigned VENTAGLIO_STREAMS= 2
)(
  input  logic         clk_i,
  input  logic         rst_ni,
  input  logic [7:0]   tile_id_i,
  input  logic [31:0]  boot_addr_i,

  // Tile Shared I-Cache Port 1 (L0 I-Buffer Miss Refill OBI)
  output logic         icache_req_o,
  output logic [31:0]  icache_addr_o,
  input  logic         icache_gnt_i,
  input  logic         icache_rvalid_i,
  input  logic [31:0]  icache_rdata_i,

  // Preload passthrough to Tile Shared I-Cache (when Main CV32 writes microcode)
  output logic         icache_preload_we_o,
  output logic [31:0]  icache_preload_addr_o,
  output logic [31:0]  icache_preload_wdata_o,

  // Kernel Registration & Control MMIO (0x0010_3070..7C)
  //   0x00: IBUF_WR_ADDR (word index -> writes to L0 & Shared I-Cache preload)
  //   0x04: IBUF_WR_DATA (32b RVV instruction, auto-inc)
  //   0x08: REG_UKERNEL  ({fn_id[7:0], lut_op[1:0], 0, entry_pc_word[11:0]})
  //   0x0C: CTRL/STATUS  (W: bit31=sw_cv32_en; R: {q_cnt, wfe, busy, perf_ops})
  input  logic         cfg_req_i,
  input  logic         cfg_we_i,
  input  logic [3:0]   cfg_addr_i,
  input  logic [31:0]  cfg_wdata_i,
  output logic [31:0]  cfg_rdata_o,

  // 0-Trap APEX-CMD / Doorbell Dispatch Interface (4-Deep Command FIFO)
  input  logic         cmd_valid_i,
  output logic         cmd_ready_o,
  input  logic [15:0]  cmd_base_addr_i,
  input  logic [1:0]   cmd_lut_op_i,
  input  logic [7:0]   cmd_beats_i,
  input  logic [7:0]   cmd_fn_id_i,

  // Mode-A RVV-CC Vector Datapath Interface (1024b TCDM Port 3 + Resident LUT-SFU)
  output logic         rvv_req_o,
  input  logic         rvv_gnt_i,
  output logic [31:0]  rvv_addr_o,
  output logic         rvv_lut_valid_o,
  output logic [1:0]   rvv_lut_op_o,

  // 1-Cycle Completion Credit Pulse -> evt_irq_vec_o[3] & Telemetry
  output logic         rvv_cc_done_pulse_o,
  output logic         rvv_cc_busy_o,
  output logic         rvv_cc_wfe_sleep_o,
  output logic [31:0]  perf_ukernels_run_o,
  output logic [31:0]  perf_l0_hits_o,
  output logic [31:0]  perf_l0_misses_o,
  // Ventaglio Sparse Extension MMIO Port (MBOX+0x90..0x9C)
  input  logic         vent_cfg_req_i,
  input  logic         vent_cfg_we_i,
  input  logic [3:0]   vent_cfg_addr_i,
  input  logic [31:0]  vent_cfg_wdata_i,
  output logic [31:0]  vent_cfg_rdata_o,

  output logic [31:0]  perf_xif_issued_o,
  output logic [31:0]  perf_vent_beats_o
);

  localparam int unsigned L0_WORDS = (L0_IBUF_BYTES >= 64) ? (L0_IBUF_BYTES / 4) : 64; // 256 words = 1 KB
  localparam int unsigned L0_IDX_W = $clog2(L0_WORDS);
  localparam int unsigned L0_TAG_W = 32 - L0_IDX_W - 2;

  // ---------------------------------------------------------------------------
  // 1. Local L0 Instruction Buffer (1 KB default) + Shared I-Cache Miss Refill
  // ---------------------------------------------------------------------------
  logic [31:0]         l0_data_sram [0:L0_WORDS-1];
  logic [L0_TAG_W-1:0] l0_tag_sram  [0:L0_WORDS-1];
  logic [L0_WORDS-1:0] l0_valid_q;
  logic [11:0]         ibuf_wr_ptr_q;

  // Dedicated 2nd CV32E40X OBI Instruction Fetch Signals
  logic        rvv_core_ireq, rvv_core_ignt, rvv_core_irvalid;
  logic [31:0] rvv_core_iaddr, rvv_core_irdata;
  logic        rvv_core_dreq, rvv_core_dwe;
  logic [3:0]  rvv_core_dbe;
  logic [31:0] rvv_core_daddr, rvv_core_dwdata;
  logic        rvv_core_drvalid_q;
  logic [31:0] rvv_core_drdata_q;
  logic        sw_cv32_en_q; // 0: HW microcode fast-path, 1: Full CV32E40X + CV-X-IF SW mode

  // L0 Tag Lookup for RVV-CC CV32E40X Fetch
  wire [L0_IDX_W-1:0] l0_idx = rvv_core_iaddr[L0_IDX_W+1:2];
  wire [L0_TAG_W-1:0] l0_tag = rvv_core_iaddr[31:L0_IDX_W+2];
  wire                l0_hit = l0_valid_q[l0_idx] && (l0_tag_sram[l0_idx] == l0_tag);

  logic                l0_miss_pend_q;
  logic [L0_IDX_W-1:0] l0_miss_idx_q;
  logic [L0_TAG_W-1:0] l0_miss_tag_q;
  logic                l0_hit_rvalid_q;
  logic [31:0]         l0_hit_rdata_q;

  wire l0_grant_hit  = !l0_miss_pend_q && rvv_core_ireq && l0_hit;
  wire l0_grant_miss = !l0_miss_pend_q && rvv_core_ireq && !l0_hit;

  assign icache_req_o     = l0_grant_miss;
  assign icache_addr_o    = rvv_core_iaddr;
  assign rvv_core_ignt    = l0_grant_hit || (l0_grant_miss && icache_gnt_i);
  assign rvv_core_irvalid = l0_hit_rvalid_q || (l0_miss_pend_q && icache_rvalid_i);
  assign rvv_core_irdata  = l0_hit_rvalid_q ? l0_hit_rdata_q : icache_rdata_i;

  // Preload writes go to both L0 I-Buffer and Tile Shared I-Cache
  assign icache_preload_we_o    = cfg_req_i && cfg_we_i && (cfg_addr_i == 4'h4);
  wire [31:0] rvv_boot_addr     = boot_addr_i + 32'h0000_3000;
  assign icache_preload_addr_o  = rvv_boot_addr + {20'd0, ibuf_wr_ptr_q[9:0], 2'b00};
  assign icache_preload_wdata_o = cfg_wdata_i;

  // ---------------------------------------------------------------------------
  // 2. Dedicated 2nd CV32E40X Core + CV-X-IF -> Spatz VPU Adapter
  // ---------------------------------------------------------------------------
  logic        xif_spatz_valid, xif_spatz_is_vlsu, xif_spatz_is_lut, xif_adapter_busy;
  logic [31:0] xif_spatz_insn, xif_spatz_rs1, xif_spatz_rs2;
  logic [15:0] xif_spatz_vl;
  logic [10:0] xif_spatz_vtype;
  logic [1:0]  xif_spatz_lut_op;
  logic [31:0] perf_vsetvl_fast_w;
  logic        sw_done_pulse_w;

`ifdef USE_UPSTREAM_CV32E40X
  cv32e40x_if_xif #(
    .X_NUM_RS    ( 3  ),
    .X_ID_WIDTH  ( 4  ),
    .X_MEM_WIDTH ( 32 ),
    .X_RFR_WIDTH ( 32 ),
    .X_RFW_WIDTH ( 32 )
  ) rvv_xif_if ();

  assign rvv_xif_if.compressed_ready = 1'b0;
  assign rvv_xif_if.compressed_resp  = '0;
  assign rvv_xif_if.mem_valid        = 1'b0;
  assign rvv_xif_if.mem_req          = '0;

  logic xif_acc_w, xif_wb_w, xif_ls_w, xif_res_we_w;
  assign rvv_xif_if.issue_resp = '{
    accept:    xif_acc_w,
    writeback: xif_wb_w,
    dualwrite: 1'b0,
    dualread:  3'b000,
    loadstore: xif_ls_w,
    ecswrite:  1'b0,
    exc:       1'b0
  };

  logic [3:0]  xif_res_id_w;
  logic [31:0] xif_res_data_w;
  logic [4:0]  xif_res_rd_w;
  assign rvv_xif_if.result = '{
    id:      xif_res_id_w,
    data:    xif_res_data_w,
    rd:      xif_res_rd_w,
    we:      xif_res_we_w,
    ecsdata: 6'd0,
    ecswe:   3'd0,
    exc:     1'b0,
    exccode: 6'd0,
    err:     1'b0,
    dbg:     1'b0
  };

  apex_cvxif_spatz_adapter #(
    .ISSUE_Q_DEPTH    ( ISSUE_Q_DEPTH    ),
    .FAST_VSETVL_EN   ( FAST_VSETVL_EN   ),
    .ACC_REG_SLICE_EN ( ACC_REG_SLICE_EN ),
    .VLEN_BITS        ( 1024             ),
    .X_ID_WIDTH       ( 4                )
  ) u_cvxif_spatz_adapter (
    .clk_i                 ( clk_i                         ),
    .rst_ni                ( rst_ni                        ),
    .xif_issue_valid_i     ( rvv_xif_if.issue_valid        ),
    .xif_issue_ready_o     ( rvv_xif_if.issue_ready        ),
    .xif_issue_instr_i     ( rvv_xif_if.issue_req.instr    ),
    .xif_issue_id_i        ( rvv_xif_if.issue_req.id       ),
    .xif_issue_rs1_i       ( rvv_xif_if.issue_req.rs[0]    ),
    .xif_issue_rs2_i       ( rvv_xif_if.issue_req.rs[1]    ),
    .xif_issue_accept_o    ( xif_acc_w                     ),
    .xif_issue_writeback_o ( xif_wb_w                      ),
    .xif_issue_loadstore_o ( xif_ls_w                      ),
    .xif_commit_valid_i    ( rvv_xif_if.commit_valid       ),
    .xif_commit_id_i       ( rvv_xif_if.commit.id          ),
    .xif_commit_kill_i     ( rvv_xif_if.commit.commit_kill ),
    .xif_result_valid_o    ( rvv_xif_if.result_valid       ),
    .xif_result_ready_i    ( rvv_xif_if.result_ready       ),
    .xif_result_id_o       ( xif_res_id_w                  ),
    .xif_result_data_o     ( xif_res_data_w                ),
    .xif_result_rd_o       ( xif_res_rd_w                  ),
    .xif_result_we_o       ( xif_res_we_w                  ),
    .spatz_req_valid_o     ( xif_spatz_valid               ),
    .spatz_req_ready_i     ( xif_spatz_is_vlsu ? rvv_gnt_i : 1'b1 ),
    .spatz_req_insn_o      ( xif_spatz_insn                ),
    .spatz_req_rs1_o       ( xif_spatz_rs1                 ),
    .spatz_req_rs2_o       ( xif_spatz_rs2                 ),
    .spatz_req_vl_o        ( xif_spatz_vl                  ),
    .spatz_req_vtype_o     ( xif_spatz_vtype               ),
    .spatz_req_is_vlsu_o   ( xif_spatz_is_vlsu             ),
    .spatz_req_is_lut_o    ( xif_spatz_is_lut              ),
    .spatz_req_lut_op_o    ( xif_spatz_lut_op              ),
    .adapter_busy_o        ( xif_adapter_busy              ),
    .perf_xif_issued_o     ( perf_xif_issued_o             ),
    .perf_vsetvl_fast_o    ( perf_vsetvl_fast_w            )
  );

  cv32e40x_core #(
    .X_EXT       ( 1'b1 ),
    .X_NUM_RS    ( 3    ),
    .X_ID_WIDTH  ( 4    )
  ) u_rvv_cv32e40x (
    .clk_i                  ( clk_i                        ),
    .rst_ni                 ( rst_ni                       ),
    .scan_cg_en_i           ( 1'b0                         ),
    .boot_addr_i            ( rvv_boot_addr                ),
    .dm_exception_addr_i    ( 32'h0                        ),
    .dm_halt_addr_i         ( 32'h0                        ),
    .mhartid_i              ( {16'd0, 8'h01, tile_id_i}    ),
    .mimpid_patch_i         ( 4'h0                         ),
    .mtvec_addr_i           ( rvv_boot_addr                ),
    .time_i                 ( 64'd0                        ),
    .mcycle_o               ( /* unused */                 ),
    .debug_pc_valid_o       ( /* unused */                 ),
    .debug_pc_o             ( /* unused */                 ),
    .instr_req_o            ( rvv_core_ireq                ),
    .instr_gnt_i            ( rvv_core_ignt                ),
    .instr_rvalid_i         ( rvv_core_irvalid             ),
    .instr_addr_o           ( rvv_core_iaddr               ),
    .instr_memtype_o        ( /* unused */                 ),
    .instr_prot_o           ( /* unused */                 ),
    .instr_dbg_o            ( /* unused */                 ),
    .instr_rdata_i          ( rvv_core_irdata              ),
    .instr_err_i            ( 1'b0                         ),
    .data_req_o             ( rvv_core_dreq                ),
    .data_gnt_i             ( rvv_core_dreq                ),
    .data_rvalid_i          ( rvv_core_drvalid_q           ),
    .data_addr_o            ( rvv_core_daddr               ),
    .data_be_o              ( rvv_core_dbe                 ),
    .data_we_o              ( rvv_core_dwe                 ),
    .data_wdata_o           ( rvv_core_dwdata              ),
    .data_memtype_o         ( /* unused */                 ),
    .data_prot_o            ( /* unused */                 ),
    .data_dbg_o             ( /* unused */                 ),
    .data_atop_o            ( /* unused */                 ),
    .data_rdata_i           ( rvv_core_drdata_q            ),
    .data_err_i             ( 1'b0                         ),
    .data_exokay_i          ( 1'b1                         ),
    .wu_wfe_i               ( cmd_valid_i                  ),
    .clic_irq_i             ( 1'b0                         ),
    .clic_irq_id_i          ( '0                           ),
    .clic_irq_level_i       ( '0                           ),
    .clic_irq_priv_i        ( '0                           ),
    .clic_irq_shv_i         ( 1'b0                         ),
    .irq_i                  ( {15'd0, cmd_valid_i, 16'd0}  ),
    .xif_compressed_if      ( rvv_xif_if                   ),
    .xif_issue_if           ( rvv_xif_if                   ),
    .xif_commit_if          ( rvv_xif_if                   ),
    .xif_mem_if             ( rvv_xif_if                   ),
    .xif_mem_result_if      ( rvv_xif_if                   ),
    .xif_result_if          ( rvv_xif_if                   ),
    .fencei_flush_req_o     ( /* unused */                 ),
    .fencei_flush_ack_i     ( 1'b1                         ),
    .debug_req_i            ( 1'b0                         ),
    .debug_havereset_o      ( /* unused */                 ),
    .debug_running_o        ( /* unused */                 ),
    .debug_halted_o         ( /* unused */                 ),
    .fetch_enable_i         ( sw_cv32_en_q                 ),
    .core_sleep_o           ( /* unused */                 )
  );
`else
  assign rvv_core_ireq     = 1'b0;
  assign rvv_core_iaddr    = boot_addr_i;
  assign rvv_core_dreq     = 1'b0;
  assign rvv_core_dwe      = 1'b0;
  assign rvv_core_dbe      = 4'h0;
  assign rvv_core_daddr    = 32'd0;
  assign rvv_core_dwdata   = 32'd0;
  assign xif_spatz_valid   = 1'b0;
  assign xif_spatz_insn    = 32'd0;
  assign xif_spatz_rs1     = 32'd0;
  assign xif_spatz_rs2     = 32'd0;
  assign xif_spatz_vl      = 16'd0;
  assign xif_spatz_vtype   = 11'd0;
  assign xif_spatz_is_vlsu = 1'b0;
  assign xif_spatz_is_lut  = 1'b0;
  assign xif_spatz_lut_op  = 2'd0;
  assign xif_adapter_busy  = 1'b0;
  assign perf_xif_issued_o = 32'd0;
  assign perf_vsetvl_fast_w = 32'd0;
`endif

  assign sw_done_pulse_w = sw_cv32_en_q && rvv_core_dreq && rvv_core_dwe && (rvv_core_daddr[7:0] == 8'hFC);

  // Optional Ventaglio Sparse Tensor Contraction Unit (0 gates when VENTAGLIO_EN=0)
  logic        vent_req_w, vent_lut_v_w, vent_override_w, vent_busy_w, vent_done_pulse_w;
  logic [31:0] vent_addr_w;
  logic [1:0]  vent_lut_op_w;
  wire         core1_vent_req = sw_cv32_en_q && rvv_core_dreq && (rvv_core_daddr[7:4] == 4'h1);
  generate
    if (VENTAGLIO_EN) begin : gen_ventaglio_sparse
      apex_ventaglio_sparse_unit #(
        .NUM_STREAMS ( VENTAGLIO_STREAMS ),
        .IDX_DEPTH   ( 16                )
      ) u_ventaglio (
        .clk_i              ( clk_i                                        ),
        .rst_ni             ( rst_ni                                       ),
        .cfg_req_i          ( vent_cfg_req_i || core1_vent_req             ),
        .cfg_we_i           ( vent_cfg_req_i ? vent_cfg_we_i : rvv_core_dwe),
        .cfg_addr_i         ( vent_cfg_req_i ? vent_cfg_addr_i : rvv_core_daddr[3:0] ),
        .cfg_wdata_i        ( vent_cfg_req_i ? vent_cfg_wdata_i : rvv_core_dwdata    ),
        .cfg_rdata_o        ( vent_cfg_rdata_o                             ),
        .ext_rvv_fire_i     ( sw_cv32_en_q && xif_spatz_valid && xif_spatz_is_vlsu && rvv_gnt_i ),
        .vent_req_o         ( vent_req_w                                   ),
        .vent_gnt_i         ( rvv_gnt_i                                    ),
        .vent_addr_o        ( vent_addr_w                                  ),
        .vent_lut_valid_o   ( vent_lut_v_w                                 ),
        .vent_lut_op_o      ( vent_lut_op_w                                ),
        .vent_override_en_o ( vent_override_w                              ),
        .vent_busy_o        ( vent_busy_w                                  ),
        .vent_done_pulse_o  ( vent_done_pulse_w                            ),
        .perf_vent_beats_o  ( perf_vent_beats_o                            )
      );
    end else begin : gen_no_ventaglio
      assign vent_cfg_rdata_o  = 32'd0;
      assign vent_req_w        = 1'b0;
      assign vent_addr_w       = 32'd0;
      assign vent_lut_v_w      = 1'b0;
      assign vent_lut_op_w     = 2'd0;
      assign vent_override_w   = 1'b0;
      assign vent_busy_w       = 1'b0;
      assign vent_done_pulse_w = 1'b0;
      assign perf_vent_beats_o = 32'd0;
    end
  endgenerate

  // ---------------------------------------------------------------------------
  // 3. 4-Deep APEX-CMD Command Queue + 32-Slot Kernel Table + HW Fast-Path
  // ---------------------------------------------------------------------------
  logic [11:0] ktbl_pc_q     [0:MAX_UKERNELS-1];
  logic [1:0]  ktbl_lut_op_q [0:MAX_UKERNELS-1];
  logic        ktbl_valid_q  [0:MAX_UKERNELS-1];

  logic [15:0] q_addr_q  [0:3];
  logic [1:0]  q_op_q    [0:3];
  logic [7:0]  q_beats_q [0:3];
  logic [7:0]  q_fn_id_q [0:3];
  logic [1:0]  q_wptr_q, q_rptr_q;
  logic [2:0]  q_cnt_q;

  localparam logic [1:0] RVV_WFE_SLEEP = 2'd0;
  localparam logic [1:0] RVV_DISPATCH  = 2'd1;
  localparam logic [1:0] RVV_EXEC_VEC  = 2'd2;

  logic [1:0]  st_q;
  logic [11:0] rvv_pc_q;
  logic [31:0] act_addr_q, l0_insn_q;
  logic [1:0]  act_op_q;
  logic [7:0]  act_rem_q;
  logic        done_pulse_q;

  wire q_full  = (q_cnt_q == 3'd4);
  wire q_empty = (q_cnt_q == 3'd0);
  wire do_push = cmd_valid_i && !q_full;
  wire do_pop  = !sw_cv32_en_q && (st_q == RVV_WFE_SLEEP) && !q_empty;

  assign cmd_ready_o         = !q_full;
  assign rvv_req_o           = vent_req_w ? 1'b1 :
                               sw_cv32_en_q ? (xif_spatz_valid && xif_spatz_is_vlsu) :
                                              ((st_q == RVV_EXEC_VEC) && (act_rem_q != 8'd0));
  assign rvv_addr_o          = (vent_req_w || vent_override_w) ? vent_addr_w :
                               (sw_cv32_en_q ? xif_spatz_rs1 : act_addr_q);
  assign rvv_lut_valid_o     = vent_lut_v_w ? 1'b1 :
                               sw_cv32_en_q ? (xif_spatz_valid && xif_spatz_is_lut) :
                                              ((st_q == RVV_EXEC_VEC) && (act_rem_q != 8'd0));
  assign rvv_lut_op_o        = vent_lut_v_w ? vent_lut_op_w :
                               (sw_cv32_en_q ? xif_spatz_lut_op : act_op_q);
  assign rvv_cc_done_pulse_o = done_pulse_q || sw_done_pulse_w || vent_done_pulse_w;
  assign rvv_cc_busy_o       = (st_q != RVV_WFE_SLEEP) || !q_empty || vent_busy_w || (sw_cv32_en_q && xif_adapter_busy);
  assign rvv_cc_wfe_sleep_o  = (st_q == RVV_WFE_SLEEP) && !sw_cv32_en_q;
  logic        spatz_issue_valid_o;
  logic [31:0] spatz_issue_insn_o, spatz_issue_rs1_o, spatz_issue_rs2_o;
  assign spatz_issue_valid_o = sw_cv32_en_q && xif_spatz_valid;
  assign spatz_issue_insn_o  = xif_spatz_insn;
  assign spatz_issue_rs1_o   = xif_spatz_rs1;
  assign spatz_issue_rs2_o   = xif_spatz_rs2;

  always_comb begin
    case (cfg_addr_i)
      4'h0: cfg_rdata_o = {20'd0, ibuf_wr_ptr_q};
      4'h4: cfg_rdata_o = l0_insn_q;
      4'h8: cfg_rdata_o = {20'd0, rvv_pc_q};
      4'hC: cfg_rdata_o = {sw_cv32_en_q, 8'd0, q_cnt_q, rvv_cc_wfe_sleep_o, rvv_cc_busy_o, perf_ukernels_run_o[15:0]};
      default: cfg_rdata_o = 32'd0;
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      ibuf_wr_ptr_q       <= 12'd0;
      rvv_pc_q            <= 12'd0;
      l0_insn_q           <= 32'h0000_0013;
      sw_cv32_en_q        <= 1'b0;
      l0_miss_pend_q      <= 1'b0;
      l0_miss_idx_q       <= '0;
      l0_miss_tag_q       <= '0;
      l0_hit_rvalid_q     <= 1'b0;
      l0_hit_rdata_q      <= 32'd0;
      rvv_core_drvalid_q  <= 1'b0;
      rvv_core_drdata_q   <= 32'd0;
      q_wptr_q            <= 2'd0;
      q_rptr_q            <= 2'd0;
      q_cnt_q             <= 3'd0;
      st_q                <= RVV_WFE_SLEEP;
      act_addr_q          <= 32'd0;
      act_op_q            <= 2'd0;
      act_rem_q           <= 8'd0;
      done_pulse_q        <= 1'b0;
      perf_ukernels_run_o <= 32'd0;
      perf_l0_hits_o      <= 32'd0;
      perf_l0_misses_o    <= 32'd0;
      l0_valid_q <= '0;
      for (int k = 0; k < MAX_UKERNELS; k++) begin
        ktbl_pc_q[k]     <= {k[4:0], 7'd0};
        ktbl_lut_op_q[k] <= k[1:0];
        ktbl_valid_q[k]  <= (k < 4);
      end
    end else begin
      done_pulse_q       <= 1'b0;
      l0_hit_rvalid_q    <= 1'b0;
      rvv_core_drvalid_q <= rvv_core_dreq;
      if (rvv_core_dreq && !rvv_core_dwe) begin
        case (rvv_core_daddr[3:0])
          4'h0: rvv_core_drdata_q <= {16'd0, q_addr_q[q_rptr_q]};
          4'h4: rvv_core_drdata_q <= {16'd0, q_fn_id_q[q_rptr_q], q_beats_q[q_rptr_q]};
          default: rvv_core_drdata_q <= {29'd0, q_cnt_q};
        endcase
      end

      // L0 I-Buffer Miss Refill & Hit Handling (for Dedicated 2nd CV32E40X)
      if (l0_miss_pend_q && icache_rvalid_i) begin
        l0_miss_pend_q              <= 1'b0;
        l0_data_sram[l0_miss_idx_q] <= icache_rdata_i;
        l0_tag_sram[l0_miss_idx_q]  <= l0_miss_tag_q;
        l0_valid_q[l0_miss_idx_q]   <= 1'b1;
      end
      if (l0_grant_hit) begin
        l0_hit_rvalid_q <= 1'b1;
        l0_hit_rdata_q  <= l0_data_sram[l0_idx];
        perf_l0_hits_o  <= perf_l0_hits_o + 32'd1;
      end else if (l0_grant_miss && icache_gnt_i) begin
        l0_miss_pend_q   <= 1'b1;
        l0_miss_idx_q    <= l0_idx;
        l0_miss_tag_q    <= l0_tag;
        perf_l0_misses_o <= perf_l0_misses_o + 32'd1;
      end

      // MMIO Kernel Registration & L0 Preload
      if (cfg_req_i && cfg_we_i) begin
        case (cfg_addr_i)
          4'h0: ibuf_wr_ptr_q <= cfg_wdata_i[11:0];
          4'h4: begin
            l0_data_sram[ibuf_wr_ptr_q[L0_IDX_W-1:0]] <= cfg_wdata_i;
            l0_tag_sram[ibuf_wr_ptr_q[L0_IDX_W-1:0]]  <= boot_addr_i[31:L0_IDX_W+2];
            l0_valid_q[ibuf_wr_ptr_q[L0_IDX_W-1:0]]   <= 1'b1;
            ibuf_wr_ptr_q <= ibuf_wr_ptr_q + 12'd1;
          end
          4'h8: begin
            ktbl_pc_q[cfg_wdata_i[28:24]]     <= cfg_wdata_i[11:0];
            ktbl_lut_op_q[cfg_wdata_i[28:24]] <= cfg_wdata_i[23:22];
            ktbl_valid_q[cfg_wdata_i[28:24]]  <= 1'b1;
          end
          4'hC: begin
            if (cfg_wdata_i[31] && !sw_cv32_en_q) l0_valid_q <= '0;
            sw_cv32_en_q <= cfg_wdata_i[31];
          end
          default: ;
        endcase
      end

      // 4-Deep Command Queue Push/Pop
      if (do_push) begin
        q_addr_q[q_wptr_q]  <= cmd_base_addr_i;
        q_op_q[q_wptr_q]    <= cmd_lut_op_i;
        q_beats_q[q_wptr_q] <= (cmd_beats_i == 8'd0) ? 8'd4 : cmd_beats_i;
        q_fn_id_q[q_wptr_q] <= cmd_fn_id_i;
        q_wptr_q            <= q_wptr_q + 2'd1;
      end
      if (do_pop || sw_done_pulse_w) begin
        if (!q_empty) q_rptr_q <= q_rptr_q + 2'd1;
      end
      case ({do_push, (do_pop || (sw_done_pulse_w && !q_empty))})
        2'b10: q_cnt_q <= q_cnt_q + 3'd1;
        2'b01: q_cnt_q <= q_cnt_q - 3'd1;
        default: ;
      endcase

      // HW Microcode Fast-Path FSM (when sw_cv32_en_q == 0)
      case (st_q)
        RVV_WFE_SLEEP: begin
          if (do_pop) begin
            act_addr_q <= {16'd0, q_addr_q[q_rptr_q]};
            act_op_q   <= ktbl_valid_q[q_fn_id_q[q_rptr_q][4:0]]
                          ? ktbl_lut_op_q[q_fn_id_q[q_rptr_q][4:0]]
                          : q_op_q[q_rptr_q];
            act_rem_q  <= q_beats_q[q_rptr_q];
            rvv_pc_q   <= ktbl_pc_q[q_fn_id_q[q_rptr_q][4:0]];
            st_q       <= RVV_DISPATCH;
          end
        end

        RVV_DISPATCH: begin
          l0_insn_q      <= l0_data_sram[rvv_pc_q[L0_IDX_W-1:0]];
          rvv_pc_q       <= rvv_pc_q + 12'd1;
          perf_l0_hits_o <= perf_l0_hits_o + 32'd1;
          st_q           <= RVV_EXEC_VEC;
        end

        RVV_EXEC_VEC: begin
          if ((act_rem_q != 8'd0) && rvv_gnt_i) begin
            act_addr_q     <= act_addr_q + 32'd128;
            act_rem_q      <= act_rem_q - 8'd1;
            l0_insn_q      <= l0_data_sram[rvv_pc_q[L0_IDX_W-1:0]];
            rvv_pc_q       <= rvv_pc_q + 12'd1;
            perf_l0_hits_o <= perf_l0_hits_o + 32'd1;
            if (act_rem_q == 8'd1) begin
              done_pulse_q        <= 1'b1;
              perf_ukernels_run_o <= perf_ukernels_run_o + 32'd1;
              st_q                <= RVV_WFE_SLEEP;
            end
          end
        end

        default: st_q <= RVV_WFE_SLEEP;
      endcase
    end
  end

endmodule
