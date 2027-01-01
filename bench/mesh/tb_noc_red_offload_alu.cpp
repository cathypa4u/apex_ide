#include <cassert>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include "Vapex_noc_red_offload_alu.h"
#include "verilated.h"

static uint16_t f32_to_bf16(float f) {
    uint32_t u;
    std::memcpy(&u, &f, 4);
    return static_cast<uint16_t>(u >> 16);
}
static float bf16_to_f32(uint16_t b) {
    uint32_t u = static_cast<uint32_t>(b) << 16;
    float f;
    std::memcpy(&f, &u, 4);
    return f;
}
static uint32_t f32_bits(float f) {
    uint32_t u;
    std::memcpy(&u, &f, 4);
    return u;
}
static float bits_f32(uint32_t u) {
    float f;
    std::memcpy(&f, &u, 4);
    return f;
}
static void tick(Vapex_noc_red_offload_alu* top) {
    top->clk_i = 0; top->eval();
    top->clk_i = 1; top->eval();
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* top = new Vapex_noc_red_offload_alu;
    top->rst_ni = 0; top->req_valid_i = 0; top->rsp_ready_i = 1;
    tick(top); tick(top);
    top->rst_ni = 1; tick(top);

    // 1) INT32_ADD (16 lanes, 3-cycle latency)
    top->req_valid_i = 1; top->req_op_i = 0; top->req_id_i = 5;
    for (int i = 0; i < 16; i++) {
        top->req_op_a_i[i] = 100 + i;
        top->req_op_b_i[i] = 200 + 2 * i;
    }
    tick(top);
    top->req_valid_i = 0;
    tick(top);
    assert(top->rsp_valid_o == 0);
    tick(top);
    assert(top->rsp_valid_o == 1 && top->rsp_id_o == 5);
    for (int i = 0; i < 16; i++) {
        assert(top->rsp_data_o[i] == static_cast<uint32_t>(300 + 3 * i));
    }

    // 2) BF16_ADD (32 lanes)
    top->req_valid_i = 1; top->req_op_i = 1; top->req_id_i = 9;
    for (int i = 0; i < 16; i++) {
        uint16_t a0 = f32_to_bf16(1.5f + i * 0.25f);
        uint16_t b0 = f32_to_bf16(2.25f - i * 0.125f);
        uint16_t a1 = f32_to_bf16(-0.5f + i * 0.5f);
        uint16_t b1 = f32_to_bf16(3.0f);
        top->req_op_a_i[i] = (static_cast<uint32_t>(a1) << 16) | a0;
        top->req_op_b_i[i] = (static_cast<uint32_t>(b1) << 16) | b0;
    }
    tick(top);
    top->req_valid_i = 0;
    tick(top);
    tick(top);
    assert(top->rsp_valid_o == 1 && top->rsp_id_o == 9);
    for (int i = 0; i < 16; i++) {
        float got0 = bf16_to_f32(static_cast<uint16_t>(top->rsp_data_o[i] & 0xFFFF));
        float exp0 = (1.5f + i * 0.25f) + (2.25f - i * 0.125f);
        assert(std::fabs(got0 - exp0) < 0.05f);
        float got1 = bf16_to_f32(static_cast<uint16_t>(top->rsp_data_o[i] >> 16));
        float exp1 = (-0.5f + i * 0.5f) + 3.0f;
        assert(std::fabs(got1 - exp1) < 0.05f);
    }

    // 3) FP32_ADD via shared BF16 lanes 0..15
    top->req_valid_i = 1; top->req_op_i = 2; top->req_id_i = 11;
    for (int i = 0; i < 16; i++) {
        top->req_op_a_i[i] = f32_bits(1.0f + i * 0.5f);
        top->req_op_b_i[i] = f32_bits(4.0f - i * 0.25f);
    }
    tick(top);
    top->req_valid_i = 0;
    tick(top);
    tick(top);
    assert(top->rsp_valid_o == 1 && top->rsp_id_o == 11);
    for (int i = 0; i < 16; i++) {
        float got = bits_f32(top->rsp_data_o[i]);
        float exp = (1.0f + i * 0.5f) + (4.0f - i * 0.25f);
        assert(std::fabs(got - exp) < 0.05f);
    }

    // 4) Backpressure hold check (drain test #3 first)
    tick(top);
    top->rsp_ready_i = 0;
    top->req_valid_i = 1; top->req_op_i = 0; top->req_id_i = 12;
    for (int i = 0; i < 16; i++) { top->req_op_a_i[i] = 7; top->req_op_b_i[i] = 11; }
    tick(top);
    top->req_valid_i = 0;
    tick(top);
    tick(top);
    assert(top->rsp_valid_o == 1 && top->rsp_id_o == 12 && top->rsp_data_o[0] == 18);
    tick(top);
    assert(top->rsp_valid_o == 1 && top->rsp_id_o == 12 && top->rsp_data_o[0] == 18);
    top->rsp_ready_i = 1;
    tick(top);
    assert(top->rsp_valid_o == 0);

    std::printf("[NOC-RED-ALU v54 PASS] INT32(16L) + BF16(32L) + FP32-shared(16L) + 3-cyc pipe + backpressure OK!\n");
    delete top;
    return 0;
}
