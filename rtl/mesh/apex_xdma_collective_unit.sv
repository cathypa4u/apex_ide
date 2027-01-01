// =============================================================================
// APEX-LLM v52 HeMAiA-Style xDMA Inline Multicast & AllReduce Offload Unit
// -----------------------------------------------------------------------------
// Offloads inter-Pod Tensor-Parallel partial-sum reduction (INT32 lanes) and
// wide multicast broadcast directly at the Pod/System boundary without waking
// tile control cores.
// =============================================================================
module apex_xdma_collective_unit #(
  parameter int unsigned N_PODS = 4,
  parameter int unsigned DATA_W = 512,
  parameter int unsigned LANES  = DATA_W / 32
)(
  input  logic                                clk_i,
  input  logic                                rst_ni,
  input  logic                                start_i,
  input  logic                                mode_allreduce_i, // 1=AllReduce, 0=Multicast
  input  logic [N_PODS-1:0][DATA_W-1:0]       pod_in_data_i,
  output logic [N_PODS-1:0][DATA_W-1:0]       pod_out_data_o,
  output logic                                done_o,
  output logic [31:0]                         perf_coll_ops_o
);

  logic [DATA_W-1:0] reduced_word;

  always_comb begin
    reduced_word = '0;
    if (mode_allreduce_i) begin
      for (int l = 0; l < LANES; l++) begin
        logic signed [31:0] acc;
        acc = 32'sd0;
        for (int p = 0; p < N_PODS; p++) begin
          acc += $signed(pod_in_data_i[p][l*32 +: 32]);
        end
        reduced_word[l*32 +: 32] = acc;
      end
    end else begin
      reduced_word = pod_in_data_i[0];
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      done_o          <= 1'b0;
      perf_coll_ops_o <= 32'd0;
      pod_out_data_o  <= '0;
    end else begin
      done_o <= 1'b0;
      if (start_i) begin
        for (int p = 0; p < N_PODS; p++) begin
          pod_out_data_o[p] <= reduced_word;
        end
        done_o          <= 1'b1;
        perf_coll_ops_o <= perf_coll_ops_o + 32'd1;
      end
    end
  end

endmodule
