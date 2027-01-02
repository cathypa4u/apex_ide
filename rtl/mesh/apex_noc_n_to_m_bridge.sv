// =============================================================================
// APEX-LLM v66: Parameterized N-to-M NoC Plane Bridge (Burst-Safe TeraNoC)
// -----------------------------------------------------------------------------
// Connects N external NoC Unicast planes (e.g., 2, 3, 4, ...) to M internal
// Pod NoC Unicast planes (e.g., 1, 2, 4, ...) with ZERO lost planes and
// AXI4 burst-boundary safety (locks lane ownership until `last=1`).
//
// Supported configurations:
//   * N_EXT == M_INT : 1:1 non-blocking lanes + burst-safe rotating remapper
//   * N_EXT >  M_INT : Burst-locked round-robin concentration (e.g., 4->2, 3->2)
//   * N_EXT <  M_INT : Burst-locked dynamic striping/fan-out (e.g., 1->2, 2->4)
// =============================================================================
`timescale 1ns/1ps

module apex_noc_n_to_m_bridge #(
  parameter int unsigned N_EXT      = 4,    // External System NoC Unicast planes
  parameter int unsigned M_INT      = 2,    // Internal Pod NoC Unicast planes
  parameter int unsigned DATA_W     = 512,
  parameter int unsigned META_W     = 16,   // Optional sideband (slot/chunk/dst/id)
  parameter bit          EN_ROTATE  = 1'b1  // TeraNoC-style burst-safe rotation
)(
  input  logic                                clk_i,
  input  logic                                rst_ni,

  // ---------------------------------------------------------------------------
  // Ingress Direction: External (N_EXT) -> Internal (M_INT)
  // ---------------------------------------------------------------------------
  input  logic [N_EXT-1:0]                    ing_ext_valid_i,
  output logic [N_EXT-1:0]                    ing_ext_ready_o,
  input  logic [N_EXT-1:0][DATA_W-1:0]        ing_ext_data_i,
  input  logic [N_EXT-1:0][META_W-1:0]        ing_ext_meta_i,
  input  logic [N_EXT-1:0]                    ing_ext_last_i,

  output logic [M_INT-1:0]                    ing_int_valid_o,
  input  logic [M_INT-1:0]                    ing_int_ready_i,
  output logic [M_INT-1:0][DATA_W-1:0]        ing_int_data_o,
  output logic [M_INT-1:0][META_W-1:0]        ing_int_meta_o,
  output logic [M_INT-1:0]                    ing_int_last_o,

  // ---------------------------------------------------------------------------
  // Egress Direction: Internal (M_INT) -> External (N_EXT)
  // ---------------------------------------------------------------------------
  input  logic [M_INT-1:0]                    egr_int_valid_i,
  output logic [M_INT-1:0]                    egr_int_ready_o,
  input  logic [M_INT-1:0][DATA_W-1:0]        egr_int_data_i,
  input  logic [M_INT-1:0][META_W-1:0]        egr_int_meta_i,
  input  logic [M_INT-1:0]                    egr_int_last_i,

  output logic [N_EXT-1:0]                    egr_ext_valid_o,
  input  logic [N_EXT-1:0]                    egr_ext_ready_i,
  output logic [N_EXT-1:0][DATA_W-1:0]        egr_ext_data_o,
  output logic [N_EXT-1:0][META_W-1:0]        egr_ext_meta_o,
  output logic [N_EXT-1:0]                    egr_ext_last_o,

  // Hardware Telemetry
  output logic [31:0]                         perf_ing_beats_o,
  output logic [31:0]                         perf_egr_beats_o,
  output logic [31:0]                         perf_rot_cnt_o,
  output logic [31:0]                         perf_conflict_cnt_o
);

  localparam int unsigned EXT_SEL_W = (N_EXT <= 1) ? 1 : $clog2(N_EXT);
  localparam int unsigned INT_SEL_W = (M_INT <= 1) ? 1 : $clog2(M_INT);

  logic [31:0] ing_beats_q, egr_beats_q, rot_cnt_q, conf_cnt_q;
  logic [31:0] ing_inc, egr_inc, conf_inc;
  logic        ing_rot_pulse, egr_rot_pulse;

  assign perf_ing_beats_o    = ing_beats_q;
  assign perf_egr_beats_o    = egr_beats_q;
  assign perf_rot_cnt_o      = rot_cnt_q;
  assign perf_conflict_cnt_o = conf_cnt_q;

  // ===========================================================================
  // Generic Burst-Safe N -> M Switch Helper (Ingress)
  // ===========================================================================
  logic [INT_SEL_W-1:0] ing_rot_q;
  logic [M_INT-1:0]     ing_lock_q;
  logic [EXT_SEL_W-1:0] ing_owner_q [M_INT];
  logic [EXT_SEL_W-1:0] ing_rr_q    [M_INT];

  // Candidate target internal plane for each external plane
  logic [EXT_SEL_W-1:0] ing_sel_e [M_INT];
  logic [M_INT-1:0]     ing_hit_m;

  always_comb begin
    int unsigned req_cnt;
    int unsigned oe;
    int unsigned e_idx;
    int unsigned m_idx;
    logic        found;
    ing_ext_ready_o = '0;
    ing_int_valid_o = '0;
    ing_int_data_o  = '0;
    ing_int_meta_o  = '0;
    ing_int_last_o  = '0;
    ing_inc         = 32'd0;
    conf_inc        = 32'd0;
    ing_rot_pulse   = 1'b0;
    ing_hit_m       = '0;
    req_cnt         = 0;
    oe              = 0;
    e_idx           = 0;
    m_idx           = 0;
    found           = 1'b0;

    for (int m = 0; m < M_INT; m++) begin
      ing_sel_e[m] = '0;
    end

    if (N_EXT == M_INT) begin
      // 1:1 non-blocking lanes with optional burst-safe cyclic plane rotation
      for (int m = 0; m < M_INT; m++) begin
        e_idx = EN_ROTATE ? ((m + int'(ing_rot_q)) % N_EXT) : m;
        ing_sel_e[m]       = EXT_SEL_W'(e_idx);
        ing_hit_m[m]       = ing_ext_valid_i[e_idx];
        ing_int_valid_o[m] = ing_ext_valid_i[e_idx];
        ing_int_data_o[m]  = ing_ext_data_i[e_idx];
        ing_int_meta_o[m]  = ing_ext_meta_i[e_idx];
        ing_int_last_o[m]  = ing_ext_last_i[e_idx];
        ing_ext_ready_o[e_idx] = ing_int_ready_i[m];
        if (ing_ext_valid_i[e_idx] && ing_int_ready_i[m]) begin
          ing_inc = ing_inc + 32'd1;
          if (ing_ext_last_i[e_idx]) ing_rot_pulse = 1'b1;
        end
      end
    end else if (N_EXT > M_INT) begin
      // Concentration (e.g., 4->2, 3->2): partition external planes per internal lane
      // with burst-locked round-robin arbitration (zero mid-burst interleaving).
      for (int m = 0; m < M_INT; m++) begin
        req_cnt = 0;
        found   = 1'b0;

        if (ing_lock_q[m]) begin
          oe = int'(ing_owner_q[m]);
          if (ing_ext_valid_i[oe]) begin
            found              = 1'b1;
            ing_sel_e[m]       = EXT_SEL_W'(oe);
            ing_hit_m[m]       = 1'b1;
            ing_int_valid_o[m] = 1'b1;
            ing_int_data_o[m]  = ing_ext_data_i[oe];
            ing_int_meta_o[m]  = ing_ext_meta_i[oe];
            ing_int_last_o[m]  = ing_ext_last_i[oe];
            ing_ext_ready_o[oe] = ing_int_ready_i[m];
            if (ing_int_ready_i[m]) begin
              ing_inc = ing_inc + 32'd1;
              if (ing_ext_last_i[oe]) ing_rot_pulse = 1'b1;
            end
          end
        end else begin
          for (int off = 0; off < N_EXT; off++) begin
            e_idx = (int'(ing_rr_q[m]) + off) % N_EXT;
            if ((e_idx % M_INT) == m && ing_ext_valid_i[e_idx]) begin
              req_cnt = req_cnt + 1;
              if (!found) begin
                found              = 1'b1;
                ing_sel_e[m]       = EXT_SEL_W'(e_idx);
                ing_hit_m[m]       = 1'b1;
                ing_int_valid_o[m] = 1'b1;
                ing_int_data_o[m]  = ing_ext_data_i[e_idx];
                ing_int_meta_o[m]  = ing_ext_meta_i[e_idx];
                ing_int_last_o[m]  = ing_ext_last_i[e_idx];
                ing_ext_ready_o[e_idx] = ing_int_ready_i[m];
                if (ing_int_ready_i[m]) begin
                  ing_inc = ing_inc + 32'd1;
                  if (ing_ext_last_i[e_idx]) ing_rot_pulse = 1'b1;
                end
              end
            end
          end
          if (req_cnt > 1) conf_inc = conf_inc + 32'(req_cnt - 1);
        end
      end
    end else begin
      // Expansion / Fan-out (e.g., 1->2, 2->4): distribute N_EXT bursts across M_INT
      // internal planes using burst-safe cyclic offset `ing_rot_q`.
      for (int e = 0; e < N_EXT; e++) begin
        m_idx = EN_ROTATE ? ((e + int'(ing_rot_q)) % M_INT) : (e % M_INT);
        ing_sel_e[m_idx]       = EXT_SEL_W'(e);
        ing_hit_m[m_idx]       = ing_ext_valid_i[e];
        ing_int_valid_o[m_idx] = ing_ext_valid_i[e];
        ing_int_data_o[m_idx]  = ing_ext_data_i[e];
        ing_int_meta_o[m_idx]  = ing_ext_meta_i[e];
        ing_int_last_o[m_idx]  = ing_ext_last_i[e];
        ing_ext_ready_o[e]     = ing_int_ready_i[m_idx];
        if (ing_ext_valid_i[e] && ing_int_ready_i[m_idx]) begin
          ing_inc = ing_inc + 32'd1;
          if (ing_ext_last_i[e]) ing_rot_pulse = 1'b1;
        end
      end
    end
  end

  // ===========================================================================
  // Generic Burst-Safe M -> N Switch (Egress: Internal -> External)
  // ===========================================================================
  logic [EXT_SEL_W-1:0] egr_rot_q;
  logic [N_EXT-1:0]     egr_lock_q;
  logic [INT_SEL_W-1:0] egr_owner_q [N_EXT];
  logic [INT_SEL_W-1:0] egr_rr_q    [N_EXT];
  logic [INT_SEL_W-1:0] egr_sel_m   [N_EXT];
  logic [N_EXT-1:0]     egr_hit_e;

  always_comb begin
    int unsigned req_cnt;
    int unsigned om;
    int unsigned e_idx;
    int unsigned m_idx;
    logic        found;
    egr_int_ready_o = '0;
    egr_ext_valid_o = '0;
    egr_ext_data_o  = '0;
    egr_ext_meta_o  = '0;
    egr_ext_last_o  = '0;
    egr_inc         = 32'd0;
    egr_rot_pulse   = 1'b0;
    egr_hit_e       = '0;
    req_cnt         = 0;
    om              = 0;
    e_idx           = 0;
    m_idx           = 0;
    found           = 1'b0;

    for (int e = 0; e < N_EXT; e++) begin
      egr_sel_m[e] = '0;
    end

    if (M_INT == N_EXT) begin
      for (int e = 0; e < N_EXT; e++) begin
        m_idx = EN_ROTATE ? ((e + int'(egr_rot_q)) % M_INT) : e;
        egr_sel_m[e]           = INT_SEL_W'(m_idx);
        egr_hit_e[e]           = egr_int_valid_i[m_idx];
        egr_ext_valid_o[e]     = egr_int_valid_i[m_idx];
        egr_ext_data_o[e]      = egr_int_data_i[m_idx];
        egr_ext_meta_o[e]      = egr_int_meta_i[m_idx];
        egr_ext_last_o[e]      = egr_int_last_i[m_idx];
        egr_int_ready_o[m_idx] = egr_ext_ready_i[e];
        if (egr_int_valid_i[m_idx] && egr_ext_ready_i[e]) begin
          egr_inc = egr_inc + 32'd1;
          if (egr_int_last_i[m_idx]) egr_rot_pulse = 1'b1;
        end
      end
    end else if (M_INT > N_EXT) begin
      for (int e = 0; e < N_EXT; e++) begin
        req_cnt = 0;
        found   = 1'b0;

        if (egr_lock_q[e]) begin
          om = int'(egr_owner_q[e]);
          if (egr_int_valid_i[om]) begin
            found               = 1'b1;
            egr_sel_m[e]        = INT_SEL_W'(om);
            egr_hit_e[e]        = 1'b1;
            egr_ext_valid_o[e]  = 1'b1;
            egr_ext_data_o[e]   = egr_int_data_i[om];
            egr_ext_meta_o[e]   = egr_int_meta_i[om];
            egr_ext_last_o[e]   = egr_int_last_i[om];
            egr_int_ready_o[om] = egr_ext_ready_i[e];
            if (egr_ext_ready_i[e]) begin
              egr_inc = egr_inc + 32'd1;
              if (egr_int_last_i[om]) egr_rot_pulse = 1'b1;
            end
          end
        end else begin
          for (int off = 0; off < M_INT; off++) begin
            m_idx = (int'(egr_rr_q[e]) + off) % M_INT;
            if ((m_idx % N_EXT) == e && egr_int_valid_i[m_idx]) begin
              req_cnt = req_cnt + 1;
              if (!found) begin
                found                  = 1'b1;
                egr_sel_m[e]           = INT_SEL_W'(m_idx);
                egr_hit_e[e]           = 1'b1;
                egr_ext_valid_o[e]     = 1'b1;
                egr_ext_data_o[e]      = egr_int_data_i[m_idx];
                egr_ext_meta_o[e]      = egr_int_meta_i[m_idx];
                egr_ext_last_o[e]      = egr_int_last_i[m_idx];
                egr_int_ready_o[m_idx] = egr_ext_ready_i[e];
                if (egr_ext_ready_i[e]) begin
                  egr_inc = egr_inc + 32'd1;
                  if (egr_int_last_i[m_idx]) egr_rot_pulse = 1'b1;
                end
              end
            end
          end
        end
      end
    end else begin
      // M_INT < N_EXT: stripe egress bursts across N_EXT external planes
      for (int m = 0; m < M_INT; m++) begin
        e_idx = EN_ROTATE ? ((m + int'(egr_rot_q)) % N_EXT) : (m % N_EXT);
        egr_sel_m[e_idx]       = INT_SEL_W'(m);
        egr_hit_e[e_idx]       = egr_int_valid_i[m];
        egr_ext_valid_o[e_idx] = egr_int_valid_i[m];
        egr_ext_data_o[e_idx]  = egr_int_data_i[m];
        egr_ext_meta_o[e_idx]  = egr_int_meta_i[m];
        egr_ext_last_o[e_idx]  = egr_int_last_i[m];
        egr_int_ready_o[m]     = egr_ext_ready_i[e_idx];
        if (egr_int_valid_i[m] && egr_ext_ready_i[e_idx]) begin
          egr_inc = egr_inc + 32'd1;
          if (egr_int_last_i[m]) egr_rot_pulse = 1'b1;
        end
      end
    end
  end

  // ===========================================================================
  // Sequential State: Burst Locks, RR Pointers, TeraNoC Rotation, Telemetry
  // ===========================================================================
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      ing_rot_q   <= '0;
      egr_rot_q   <= '0;
      ing_lock_q  <= '0;
      egr_lock_q  <= '0;
      ing_beats_q <= 32'd0;
      egr_beats_q <= 32'd0;
      rot_cnt_q   <= 32'd0;
      conf_cnt_q  <= 32'd0;
      for (int m = 0; m < M_INT; m++) begin
        ing_owner_q[m] <= '0;
        ing_rr_q[m]    <= '0;
      end
      for (int e = 0; e < N_EXT; e++) begin
        egr_owner_q[e] <= '0;
        egr_rr_q[e]    <= '0;
      end
    end else begin
      ing_beats_q <= ing_beats_q + ing_inc;
      egr_beats_q <= egr_beats_q + egr_inc;
      conf_cnt_q  <= conf_cnt_q + conf_inc;

      if (EN_ROTATE && ing_rot_pulse) begin
        ing_rot_q <= INT_SEL_W'((int'(ing_rot_q) + 1) % M_INT);
        rot_cnt_q <= rot_cnt_q + 32'd1;
      end
      if (EN_ROTATE && egr_rot_pulse) begin
        egr_rot_q <= EXT_SEL_W'((int'(egr_rot_q) + 1) % N_EXT);
      end

      // Ingress burst lock tracking (active when N_EXT > M_INT)
      if (N_EXT > M_INT) begin
        for (int m = 0; m < M_INT; m++) begin
          if (ing_hit_m[m] && ing_int_ready_i[m]) begin
            if (ing_int_last_o[m]) begin
              ing_lock_q[m] <= 1'b0;
              ing_rr_q[m]   <= EXT_SEL_W'((int'(ing_sel_e[m]) + 1) % N_EXT);
            end else begin
              ing_lock_q[m]  <= 1'b1;
              ing_owner_q[m] <= ing_sel_e[m];
            end
          end
        end
      end

      // Egress burst lock tracking (active when M_INT > N_EXT)
      if (M_INT > N_EXT) begin
        for (int e = 0; e < N_EXT; e++) begin
          if (egr_hit_e[e] && egr_ext_ready_i[e]) begin
            if (egr_ext_last_o[e]) begin
              egr_lock_q[e] <= 1'b0;
              egr_rr_q[e]   <= INT_SEL_W'((int'(egr_sel_m[e]) + 1) % M_INT);
            end else begin
              egr_lock_q[e]  <= 1'b1;
              egr_owner_q[e] <= egr_sel_m[e];
            end
          end
        end
      end
    end
  end

endmodule
