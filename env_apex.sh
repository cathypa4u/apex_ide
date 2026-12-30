# Portable APEX-IDE environment setup (auto-detects repository root)
APEX_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export APEX_ROOT
export PATH="${APEX_ROOT}/third_party/tools/bin:${PATH}"
if [ -d "${APEX_ROOT}/third_party/gvsoc/install/bin" ]; then
  export PATH="${APEX_ROOT}/third_party/gvsoc/install/bin:${PATH}"
  export PYTHONPATH="${APEX_ROOT}/third_party/gvsoc/install/python:${PYTHONPATH:-}"
  export LD_LIBRARY_PATH="${APEX_ROOT}/third_party/gvsoc/install/lib:${LD_LIBRARY_PATH:-}"
fi
