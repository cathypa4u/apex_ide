// =============================================================================
// APEX-LLM v38: Standardized FU Socket Package (Control I/F + Streamer/Bypass)
// =============================================================================
`timescale 1ns/1ps

package apex_fu_socket_pkg;

  typedef struct packed {
    logic        req;
    logic        we;
    logic [7:0]  addr;
    logic [31:0] wdata;
  } apex_fu_ctrl_req_t;

  typedef struct packed {
    logic        gnt;
    logic        rvalid;
    logic [31:0] rdata;
  } apex_fu_ctrl_rsp_t;

  typedef struct packed {
    logic busy;
    logic fifo_space;
    logic done_pulse;
  } apex_fu_status_t;

endpackage
