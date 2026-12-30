// Auto-Generated Ready-to-Apply Scalable Decoder IP Package
// Target Architecture: 2 Clusters x 32 Ways = 64-Way Parallel Array
// Default Format     : FP16_E5M10 (fmt_sel = 9)
`timescale 1ns/1ps

package generated_ip_pkg;
    localparam int NUM_CLUSTERS   = 2;
    localparam int CLUSTER_WAYS   = 32;
    localparam int TOTAL_WAYS     = 64;
    localparam int AXI_DATA_W     = 512;
    localparam int FIFO_DEPTH     = 4;
    localparam int DEFAULT_FMT_ID = 9;
endpackage
