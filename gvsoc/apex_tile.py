import os
import gvsoc.runner as gvsoc
import gvsoc.systree as st
import cpu.iss.riscv as iss
import memory.memory as memory
import interco.router as router
import utils.loader.loader
from vp.clock_domain import Clock_domain
from interco.bus_watchpoint import Bus_watchpoint


class ApexSoc(st.Component):
    def __init__(self, parent, name, parser):
        super().__init__(parent, name)

        if not any("--isa" in a.option_strings for a in parser._actions):
            parser.add_argument("--isa", dest="isa", type=str, default="rv32imc",
                                help="RISC-V ISA string (default: %(default)s)")
        [args, _] = parser.parse_known_args()
        binary = os.environ.get("APEX_ELF", "build/fw_mh_bench.elf")

        ico = router.Router(self, "ico")

        # Match sw/link.ld + apex_hybrid_tile_upstream_top.sv memory map
        imem = memory.Memory(self, "imem", size=0x10000)   # 64 KiB L2 IMEM @ 0x8000_0000
        dmem = memory.Memory(self, "dmem", size=0x8000)    # 32 KiB Core RAM @ 0x2000_0000
        tcdm = memory.Memory(self, "tcdm", size=0x100000)  # 1 MiB L1 TCDM @ 0x0000_0000
        if os.environ.get("APEX_USE_CPP_MMIO", "0") == "1":
            mmio = st.Component(self, "mmio")
            mmio.add_properties({"vp_component": "apex_mmio_model"})
            apex_root = os.environ.get(
                "APEX_ROOT",
                os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
            )
            mmio_src = os.path.join(apex_root, "gvsoc", "models", "apex_mmio_model.cpp")
            if not os.path.exists(mmio_src):
                mmio_src = os.path.abspath("gvsoc/models/apex_mmio_model.cpp")
            mmio.add_sources([mmio_src])
            self.bind(mmio, "out", ico, "input")
        else:
            mmio = memory.Memory(self, "mmio", size=0x4000)    # 16 KiB MMIO/Mailbox @ 0x0010_0000

        ico.add_mapping("imem", base=0x80000000, remove_offset=0x80000000, size=0x10000)
        ico.add_mapping("dmem", base=0x20000000, remove_offset=0x20000000, size=0x8000)
        ico.add_mapping("tcdm", base=0x00000000, remove_offset=0x00000000, size=0x100000)
        ico.add_mapping("mmio", base=0x00100000, remove_offset=0x00100000, size=0x4000)

        self.bind(ico, "imem", imem, "input")
        self.bind(ico, "dmem", dmem, "input")
        self.bind(ico, "tcdm", tcdm, "input")
        self.bind(ico, "mmio", mmio, "input")

        host = iss.Riscv(self, "host", isa=args.isa, boot_addr=0x80000000, timed=True)
        loader = utils.loader.loader.ElfLoader(self, "loader", binary=binary)

        # Trap crt0.S FW_DONE write @ 0x0010_3004 to terminate GVSoC cleanly
        tohost = Bus_watchpoint(self, "tohost", 0x00103024, 0x00103024, word_size=32)

        self.bind(host, "fetch", ico, "input")
        self.bind(host, "data", tohost, "input")
        self.bind(tohost, "output", ico, "input")
        self.bind(loader, "out", ico, "input")
        self.bind(loader, "start", host, "fetchen")
        self.bind(loader, "entry", host, "bootaddr")


class ApexTile(st.Component):
    def __init__(self, parent, name, parser, options):
        super().__init__(parent, name, options=options)
        clock = Clock_domain(self, "clock", frequency=1000000000)  # 1 GHz
        soc = ApexSoc(self, "soc", parser)
        self.bind(clock, "out", soc, "clock")


class Target(gvsoc.Target):
    json_config = True
    gapy_description = "APEX-MAGIA-SNAX 1-Tile RV32IMC Virtual Platform"

    def __init__(self, parser, options=None, name=None):
        super().__init__(parser, options, model=ApexTile)
