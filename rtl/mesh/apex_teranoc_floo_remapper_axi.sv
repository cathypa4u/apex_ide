// =============================================================================
// APEX-LLM v65: TeraNoC `floo_remapper` with AXI4 Burst-Boundary Rotation Gate
// -----------------------------------------------------------------------------
// Directly inherits the exact architecture of upstream:
//   `third_party/TeraNoC/hardware/src/floo_remapper.sv`
//   (GroupSize, Interleaved, even/odd reset permutation, rotating sel_q).
//
// Key enhancement for APEX 512b AXI4 multi-beat bursts:
//   - Upstream TeraNoC rotates `sel_q` every cycle (because TCDM reqs set
//     `last = 1'b1` non-burst; see mempool_group_floonoc_wrapper.sv:311).
//   - Here, `sel_q` rotates ONLY when `|(inp_valid_i & inp_ready_o & inp_last_i)`:
//       * When `inp_last_i == '1` (single-beat): 100% identical to TeraNoC.
//       * When multi-beat AXI4 burst (`last=0..1`): keeps all beats of a burst
//         locked to the same external NoC plane, then rotates for next burst!
// =============================================================================
`timescale 1ns/1ps

module apex_teranoc_floo_remapper_axi #(
  parameter int unsigned NUM_PORTS   = 2,    // e.g., U:2 or U:4 (multiple of GROUP_SIZE)
  parameter int unsigned DATA_W      = 512,
  parameter int unsigned GROUP_SIZE  = 2,    // power-of-2 TeraNoC remapping group
  parameter bit          INTERLEAVED = 1'b1
)(
  input  logic                             clk_i,
  input  logic                             rst_ni,

  input  logic [NUM_PORTS-1:0][DATA_W-1:0] inp_data_i,
  input  logic [NUM_PORTS-1:0]             inp_valid_i,
  input  logic [NUM_PORTS-1:0]             inp_last_i,
  output logic [NUM_PORTS-1:0]             inp_ready_o,

  output logic [NUM_PORTS-1:0][DATA_W-1:0] oup_data_o,
  output logic [NUM_PORTS-1:0]             oup_valid_o,
  output logic [NUM_PORTS-1:0]             oup_last_o,
  input  logic [NUM_PORTS-1:0]             oup_ready_i,

  output logic [31:0]                      perf_rot_cnt_o
);

  localparam int unsigned NUM_GROUP = NUM_PORTS / GROUP_SIZE;
  localparam int unsigned SEL_W     = (GROUP_SIZE <= 1) ? 1 : $clog2(GROUP_SIZE);

  logic [NUM_GROUP-1:0] grp_rot_pulse;
  logic [31:0]          rot_cnt_q;
  assign perf_rot_cnt_o = rot_cnt_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) rot_cnt_q <= 32'd0;
    else if (|grp_rot_pulse) rot_cnt_q <= rot_cnt_q + 32'd1;
  end

  for (genvar g = 0; g < NUM_GROUP; g++) begin : gen_remapper
    localparam int unsigned START_IDX = g * GROUP_SIZE;

    // Exact upstream TeraNoC even/odd initial permutation & rotating shift register
    logic [GROUP_SIZE-1:0][SEL_W-1:0] sel_q;
    logic [GROUP_SIZE-1:0]            g_inp_vld, g_inp_rdy, g_inp_last;
    logic [GROUP_SIZE-1:0][DATA_W-1:0] g_inp_data;

    for (genvar i = 0; i < GROUP_SIZE; i++) begin : gen_map_in
      localparam int unsigned IN_IDX = INTERLEAVED ? (g + i * NUM_GROUP) : (START_IDX + i);
      assign g_inp_data[i]        = inp_data_i[IN_IDX];
      assign g_inp_vld[i]         = inp_valid_i[IN_IDX];
      assign g_inp_last[i]        = inp_last_i[IN_IDX];
      assign inp_ready_o[IN_IDX]  = g_inp_rdy[i];
    end

    // Rotate only on transaction completion (AXI4 burst-safe!)
    assign grp_rot_pulse[g] = |(g_inp_vld & g_inp_rdy & g_inp_last);

    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        for (int i = 0; i < (GROUP_SIZE / 2); i++) begin
          sel_q[i] <= SEL_W'(i * 2);
        end
        for (int i = (GROUP_SIZE / 2); i < GROUP_SIZE; i++) begin
          sel_q[i] <= SEL_W'(i * 2 - GROUP_SIZE + 1);
        end
        if (GROUP_SIZE == 1) sel_q[0] <= '0;
      end else if (grp_rot_pulse[g]) begin
        for (int i = 0; i < GROUP_SIZE; i++) begin
          sel_q[i] <= sel_q[(i + 1) % GROUP_SIZE];
        end
      end
    end

    // Permutation steering (bijective per rotation state -> zero collision, 100% BW)
    always_comb begin
      oup_valid_o[START_IDX +: GROUP_SIZE] = '0;
      oup_last_o[START_IDX +: GROUP_SIZE]  = '0;
      oup_data_o[START_IDX +: GROUP_SIZE]  = '0;
      g_inp_rdy                            = '0;
      for (int i = 0; i < GROUP_SIZE; i++) begin
        int unsigned dst = START_IDX + int'(sel_q[i]);
        oup_data_o[dst]  = g_inp_data[i];
        oup_valid_o[dst] = g_inp_vld[i];
        oup_last_o[dst]  = g_inp_last[i];
        g_inp_rdy[i]     = oup_ready_i[dst];
      end
    end
  end

endmodule
