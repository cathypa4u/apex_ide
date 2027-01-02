import os
import gvsoc.runner as gvsoc
import gvsoc.systree as st
from vp.clock_domain import Clock_domain
import interco.router as router
import memory.memory as memory
from apex_tile import ApexSoc


class ApexPodSoc(st.Component):
    """
    APEX-LLM v69 Full 1-Pod + LPDDR6 4ch Native GVSoC Virtual Platform:
      - 4 x ApexSoc Tiles (RV32IMC + 1MB TCDM + v42 APEX-CMD MMIO Profiler)
      - 1 x Pod Unicast Crossbar Router
      - 4 x LPDDR6 DRAM Channels (38.4 GB/s/ch = 153.6 GB/s Pod peak)
    """
    def __init__(self, parent, name, parser, options):
        super().__init__(parent, name, options=options)

        clock = Clock_domain(self, "clock", frequency=1000000000)  # 1 GHz
        pod_xbar = router.Router(self, "pod_u_xbar")

        # 4 x LPDDR6 24-bit channels (38.4 GB/s/ch, 153.6 GB/s total)
        dram_ch = []
        for ch in range(4):
            mem = memory.Memory(self, f"lp6_ch{ch}", size=0x10000000)  # 256 MB/ch window
            base = 0x80000000 + ch * 0x10000000
            pod_xbar.add_mapping(f"lp6_ch{ch}", base=base, remove_offset=base, size=0x10000000)
            self.bind(pod_xbar, f"lp6_ch{ch}", mem, "input")
            self.bind(clock, "out", mem, "clock")
            dram_ch.append(mem)

        self.bind(clock, "out", pod_xbar, "clock")

        for tid in range(4):
            tile = ApexSoc(self, f"tile{tid}", parser)
            self.bind(clock, "out", tile, "clock")


class Target(gvsoc.Target):
    json_config = True
    gapy_description = "APEX-LLM 1-Pod (4 Tiles) + LPDDR6 4ch Virtual Platform"

    def __init__(self, parser, options=None, name=None):
        super().__init__(parser, options, model=ApexPodSoc)
