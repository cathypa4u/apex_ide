// =============================================================================
// Host Cycle-Accurate Full-Layer Bubble Profiler (v27)
// Directly executes sw/examples/bench_llm_full_layer.c against apex_mmio_model.cpp
// =============================================================================
#include <vp/vp.hpp>
#include <cstdio>
#include <cstdint>

extern "C" vp::Component *gv_new(vp::ComponentConf &config);
extern "C" int apex_full_layer_main(void);

static vp::Component *g_mmio = nullptr;

extern "C" uint32_t host_mmio_read32(uint32_t addr) {
    uint32_t val = 0;
    uint64_t off = addr - 0x00100000U;
    vp::IoReq r{off, false, reinterpret_cast<uint8_t*>(&val)};
    g_mmio->slave->meth(g_mmio, &r);
    g_mmio->clock.cyc += 1; // 1 cycle per MMIO read
    return val;
}

extern "C" void host_mmio_write32(uint32_t addr, uint32_t val) {
    uint64_t off = addr - 0x00100000U;
    vp::IoReq r{off, true, reinterpret_cast<uint8_t*>(&val)};
    g_mmio->slave->meth(g_mmio, &r);
    g_mmio->clock.cyc += 1; // 1 cycle per MMIO write
}

int main() {
    vp::ComponentConf cfg;
    g_mmio = gv_new(cfg);
    int rc = apex_full_layer_main();
    delete g_mmio;
    return (rc > 0) ? 0 : 1;
}
