#!/usr/bin/env bash
# =============================================================================
# APEX-MAGIA-SNAX v11 Unified Dev Environment Setup (WSL2 Ubuntu)
#   - EDA Tools : Verilator, Yosys, Icarus Verilog, GTKWave, Bender
#   - Simulator : GVSoC (Virtual Platform + Perfetto Trace)
#   - Python    : numpy, pyyaml, pyelftools, prettytable, safetensors
# Usage:
#   bash scripts/setup_dev_env.sh                 # 기본 EDA + Python + Bender
#   bash scripts/setup_dev_env.sh --with-gvsoc    # GVSoC 소스 빌드 포함
#   bash scripts/setup_dev_env.sh --with-riscv    # RV32 GCC 툴체인 포함
#   bash scripts/setup_dev_env.sh --all           # 전체 설치
#   bash scripts/setup_dev_env.sh --check         # 현재 설치 상태만 점검
# =============================================================================
set -euo pipefail

INSTALL_GVSOC=0
INSTALL_RISCV=0
CHECK_ONLY=0

for arg in "$@"; do
  case "$arg" in
    --with-gvsoc) INSTALL_GVSOC=1 ;;
    --with-riscv) INSTALL_RISCV=1 ;;
    --all)        INSTALL_GVSOC=1; INSTALL_RISCV=1 ;;
    --check)      CHECK_ONLY=1 ;;
    *) echo "[ERROR] Unknown option: $arg"; exit 1 ;;
  esac
done

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLS_DIR="${ROOT_DIR}/third_party/tools"
GVSOC_DIR="${ROOT_DIR}/third_party/gvsoc"
ENV_FILE="${ROOT_DIR}/env_apex.sh"

check_tool() {
  local name="$1"
  if command -v "$name" >/dev/null 2>&1; then
    printf "  [OK]   %-18s -> %s\n" "$name" "$(command -v "$name")"
  else
    printf "  [MISS] %-18s\n" "$name"
  fi
}

print_status() {
  echo "============================================================================="
  echo " APEX-MAGIA-SNAX v11 Environment Status"
  echo "============================================================================="
  check_tool verilator
  check_tool yosys
  check_tool iverilog
  check_tool vvp
  check_tool bender
  check_tool gvsoc
  check_tool riscv32-unknown-elf-gcc
  check_tool python3
  python3 -c "import numpy, yaml; print('  [OK]   python deps        -> numpy, pyyaml')" 2>/dev/null \
    || echo "  [MISS] python deps        -> numpy / pyyaml"
  echo "============================================================================="
}

if [ "$CHECK_ONLY" -eq 1 ]; then
  [ -f "$ENV_FILE" ] && source "$ENV_FILE"
  print_status
  exit 0
fi

mkdir -p "${TOOLS_DIR}/bin"

# 1. System EDA & Build Dependencies (APT)
echo "[1/5] Installing APT EDA & build packages..."
sudo apt-get update -y
sudo apt-get install -y \
  build-essential git curl wget pkg-config cmake ninja-build \
  autoconf automake libtool flex bison \
  verilator yosys iverilog gtkwave \
  python3 python3-pip python3-venv python3-dev \
  libsdl2-dev libboost-all-dev libjson-c-dev doxygen

if [ "$INSTALL_RISCV" -eq 1 ]; then
  echo "[1b/5] Installing RISC-V bare-metal GCC toolchain..."
  sudo apt-get install -y gcc-riscv64-unknown-elf || true
fi

# 2. Python Dependencies (uses active venv if present, else --user)
echo "[2/5] Installing Python packages..."
PIP_FLAGS=""
if [ -z "${VIRTUAL_ENV:-}" ]; then
  PIP_FLAGS="--user --break-system-packages"
fi
python3 -m pip install -q ${PIP_FLAGS} \
  numpy pyyaml pytest prettytable pyelftools rich safetensors

# 3. Bender (PULP Dependency Manager)
echo "[3/5] Checking/Installing Bender..."
if ! command -v bender >/dev/null 2>&1 && [ ! -x "${TOOLS_DIR}/bin/bender" ]; then
  curl --proto '=https' --tlsv1.2 https://pulp-platform.github.io/bender/init -sSf \
    | sh -s -- 0.28.1
  mv -f ./bender "${TOOLS_DIR}/bin/bender"
  chmod +x "${TOOLS_DIR}/bin/bender"
fi

# 4. FlooGen (Python) + DRAMsim3 + Bender Checkout (FlooNoC / CVA6)
echo "[4/6] Installing FlooGen Python deps, building DRAMsim3 & running Bender checkout..."
python3 -m pip install -q ${PIP_FLAGS} networkx mako ruamel.yaml pydantic
if [ -d "${ROOT_DIR}/third_party/FlooNoC" ] && ! python3 -c "import floogen.cli" 2>/dev/null; then
  python3 -m pip install -q ${PIP_FLAGS} --no-deps -e "${ROOT_DIR}/third_party/FlooNoC"
fi

if [ -d "${ROOT_DIR}/third_party/DRAMsim3" ] && [ ! -f "${ROOT_DIR}/third_party/DRAMsim3/libdramsim3.so" ]; then
  cmake -S "${ROOT_DIR}/third_party/DRAMsim3" -B "${ROOT_DIR}/third_party/DRAMsim3/build"
  cmake --build "${ROOT_DIR}/third_party/DRAMsim3/build" -j"$(nproc)"
  cp "${ROOT_DIR}/third_party/DRAMsim3/build/libdramsim3.so" "${ROOT_DIR}/third_party/DRAMsim3/"
fi

export PATH="${TOOLS_DIR}/bin:${HOME}/.local/bin:${PATH}"
if command -v bender >/dev/null 2>&1; then
  mkdir -p "${ROOT_DIR}/build"
  if [ -d "${ROOT_DIR}/third_party/FlooNoC" ]; then
    (
      cd "${ROOT_DIR}/third_party/FlooNoC"
      if ! bender checkout; then
        for pair in "axi-*:0ccc838fe06aeeb857eb83c6be9a915c4bf99566" "idma-*:78ab25f13a88658be3f7b4d1d7b1074effaf42eb"; do
          pat="${pair%%:*}"; sha="${pair##*:}"
          for d in .bender/git/db/$pat; do [ -d "$d" ] && git -C "$d" fetch origin "$sha" || true; done
        done
        bender checkout
      fi
      bender script verilator -t rtl > ../../build/floonoc_verilator.f
    )
  fi
  if [ -d "${ROOT_DIR}/third_party/cva6" ]; then
    (
      cd "${ROOT_DIR}/third_party/cva6"
      bender checkout || true
      bender script verilator -t rtl > ../../build/cva6_verilator.f || true
    )
  fi
fi

# 5. GVSoC Build (Optional via --with-gvsoc or --all)
if [ "$INSTALL_GVSOC" -eq 1 ]; then
  echo "[5/6] Cloning & building GVSoC into ${GVSOC_DIR}..."
  if [ ! -d "${GVSOC_DIR}/.git" ]; then
    git clone --recursive https://github.com/gvsoc/gvsoc.git "${GVSOC_DIR}"
  else
    git -C "${GVSOC_DIR}" submodule update --init --recursive
  fi
  pushd "${GVSOC_DIR}" >/dev/null
  make checkout || true
  [ -f core/requirements.txt ]  && python3 -m pip install -q ${PIP_FLAGS} -r core/requirements.txt
  [ -f gvrun/requirements.txt ] && python3 -m pip install -q ${PIP_FLAGS} -r gvrun/requirements.txt
  if [ -f gvrun/pyproject.toml ] || [ -f gvrun/setup.py ]; then
    python3 -m pip install -q ${PIP_FLAGS} -e ./gvrun
  fi
  if [ -f config_tree/pyproject.toml ] || [ -f config_tree/setup.py ]; then
    python3 -m pip install -q ${PIP_FLAGS} -e ./config_tree
  fi
  export PATH="${HOME}/.local/bin:${GVSOC_DIR}/gvrun/bin:${PATH}"
  export PYTHONPATH="${GVSOC_DIR}/gvrun/python:${GVSOC_DIR}/config_tree:${PYTHONPATH:-}"
  make all TARGETS=pulp-open -j"$(nproc)"
  popd >/dev/null
else
  echo "[5/6] Skipping GVSoC build (pass --with-gvsoc or --all to install)."
fi

# 6. Generate Sourceable Environment File (env_apex.sh)
echo "[6/6] Generating ${ENV_FILE}..."
cat > "${ENV_FILE}" <<'EOF'
# Auto-generated by scripts/setup_dev_env.sh
APEX_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export APEX_ROOT
export PATH="${APEX_ROOT}/third_party/tools/bin:${HOME}/.local/bin:${PATH}"
if [ -d "${APEX_ROOT}/third_party/DRAMsim3" ]; then
  export LD_LIBRARY_PATH="${APEX_ROOT}/third_party/DRAMsim3:${LD_LIBRARY_PATH:-}"
fi
if [ -d "${APEX_ROOT}/third_party/gvsoc/install/bin" ]; then
  export PATH="${APEX_ROOT}/third_party/gvsoc/install/bin:${PATH}"
  export PYTHONPATH="${APEX_ROOT}/third_party/gvsoc/install/python:${PYTHONPATH:-}"
  export LD_LIBRARY_PATH="${APEX_ROOT}/third_party/gvsoc/install/lib:${LD_LIBRARY_PATH:-}"
fi
EOF

source "${ENV_FILE}"
print_status
echo "[DONE] Run 'source env_apex.sh' before executing make targets."
