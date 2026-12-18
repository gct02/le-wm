#!/usr/bin/env bash
# Builds the LeWorldModel environment in .venv with pip and Python 3.10: installs
# PyTorch built for the CUDA version you choose, then this project (the "lewm"
# package and its dependencies from pyproject.toml) in editable mode.
#
# Usage:
#   ./setup.sh                              # CUDA 11.8 (default)
#   ./setup.sh --cuda 12.4                  # any CUDA version PyTorch publishes wheels for
#   ./setup.sh --cuda cpu                   # CPU-only PyTorch
#   ./setup.sh --cuda 12.4 --torch 2.5.1    # pin a torch version instead of the newest one
#
# Point to a specific interpreter with:  PYTHON=/path/to/python3.10 ./setup.sh
set -euo pipefail
 
cd "$(dirname "$0")"
 
PYTHON="${PYTHON:-python3.10}"
VENV=".venv"
CUDA="${CUDA_VERSION:-11.8}"
TORCH_VERSION=""
 
info() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }
usage() { sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
 
# --- Arguments -----------------------------------------------------------------
while [[ $# -gt 0 ]]; do
    case "$1" in
        --cuda)    [[ $# -ge 2 ]] || die "--cuda needs a value (e.g. 12.4 or cpu)"; CUDA="$2"; shift 2 ;;
        --cuda=*)  CUDA="${1#*=}"; shift ;;
        --torch)   [[ $# -ge 2 ]] || die "--torch needs a value (e.g. 2.5.1)"; TORCH_VERSION="$2"; shift 2 ;;
        --torch=*) TORCH_VERSION="${1#*=}"; shift ;;
        -h|--help) usage 0 ;;
        *) warn "unknown option: $1"; usage 1 ;;
    esac
done
 
# "12.4", "cu124" or "cpu"  ->  PyTorch index tag
CUDA="${CUDA#cu}"
if [[ "$CUDA" == "cpu" ]]; then
    TAG="cpu"
elif [[ "$CUDA" =~ ^([0-9]+)\.([0-9])$ ]]; then
    TAG="cu${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
elif [[ "$CUDA" =~ ^([0-9]{2})([0-9])$ ]]; then
    TAG="cu$CUDA"; CUDA="${BASH_REMATCH[1]}.${BASH_REMATCH[2]}"
else
    die "invalid CUDA version '$CUDA' (use e.g. 11.8, 12.4, 12.6 or cpu)"
fi
TORCH_INDEX="https://download.pytorch.org/whl/$TAG"
 
[[ "$(uname -s)" == "Linux" && "$(uname -m)" == "x86_64" ]] \
    || die "this setup targets Linux x86_64"
[[ -f pyproject.toml && -d lewm ]] || die "run this from the project folder (pyproject.toml and lewm/ next to setup.sh)"
info "Target: PyTorch for ${TAG} (index $TORCH_INDEX)"
 
# --- 1. Python 3.10 ---------------------------------------------------------------
command -v "$PYTHON" >/dev/null 2>&1 || die "$PYTHON not found. Install Python 3.10 \
(e.g. 'sudo apt install python3.10 python3.10-venv', 'pyenv install 3.10', or conda) \
or set PYTHON=/path/to/python3.10"
"$PYTHON" -c 'import sys; sys.exit(sys.version_info[:2] != (3, 10))' \
    || die "$PYTHON is not Python 3.10 ($("$PYTHON" --version 2>&1))"
info "Using $("$PYTHON" --version 2>&1) at $(command -v "$PYTHON")"
 
# --- 2. NVIDIA driver check -------------------------------------------------------
min_driver_for() {   # minimum Linux driver (major) for each CUDA toolkit
    case "$1" in
        11.8) echo 520 ;;  12.1) echo 530 ;;  12.4) echo 550 ;;  12.6) echo 560 ;;
        12.8) echo 570 ;;  12.9) echo 575 ;;  13.*) echo 580 ;;  12.*) echo 525 ;;
        11.*) echo 450 ;;  *)    echo 0 ;;
    esac
}
if [[ "$TAG" != "cpu" ]]; then
    if command -v nvidia-smi >/dev/null 2>&1; then
        driver="$(nvidia-smi --query-gpu=driver_version --format=csv,noheader | head -n1 | tr -d ' ')"
        need="$(min_driver_for "$CUDA")"
        if [[ -n "$driver" && "${driver%%.*}" -lt "$need" ]]; then
            warn "NVIDIA driver $driver is older than $need, which CUDA $CUDA expects; CUDA may not work."
        else
            info "NVIDIA driver $driver"
        fi
    else
        warn "nvidia-smi not found: PyTorch will install but CUDA will not be available."
    fi
fi
 
# --- 3. Virtual environment -------------------------------------------------------
MARKER="$VENV/.torch-backend"
if [[ -f "$MARKER" && "$(cat "$MARKER")" != "$TAG" ]]; then
    info "$VENV was built for $(cat "$MARKER"); recreating it for $TAG"
    rm -rf "$VENV"
fi
if [[ ! -x "$VENV/bin/python" ]]; then
    info "Creating $VENV"
    "$PYTHON" -m venv "$VENV" \
        || die "could not create the venv (on Debian/Ubuntu: sudo apt install python3.10-venv)"
fi
PY="$VENV/bin/python"
echo "$TAG" > "$MARKER"
 
info "Upgrading pip"
"$PY" -m pip install --quiet --upgrade pip
 
# --- 4. Dependencies --------------------------------------------------------------
torch_spec="torch${TORCH_VERSION:+==$TORCH_VERSION}"
info "Installing $torch_spec + torchvision for $TAG"
if ! "$PY" -m pip install "$torch_spec" torchvision --index-url "$TORCH_INDEX"; then
    die "no PyTorch build found for '$TAG'${TORCH_VERSION:+ with torch $TORCH_VERSION} and Python 3.10.
       Check which CUDA versions exist at https://download.pytorch.org/whl/
       (for example cu118, cu121, cu124, cu126, cu128, cu130) and which torch versions each one has."
fi
 
CONSTRAINTS="$(mktemp)"
trap 'rm -f "$CONSTRAINTS"' EXIT
"$PY" -m pip freeze | grep -iE '^(torch|torchvision)==' > "$CONSTRAINTS"
info "Pinned: $(tr '\n' ' ' < "$CONSTRAINTS")"
 
# 4c. The lewm package (editable) and its dependencies from pyproject.toml, from PyPI.
info "Installing lewm and its dependencies (this downloads several GB)"
"$PY" -m pip install -e . -c "$CONSTRAINTS" --extra-index-url "$TORCH_INDEX"
 
info "Checking for dependency conflicts"
"$PY" -m pip check || warn "pip check reported conflicts (see above)"
 
# --- 5. Verify --------------------------------------------------------------------
info "Verifying the installation"
EXPECTED_CUDA="$CUDA" "$PY" - <<'PY'
import os, sys
import torch, torchvision, jax, stable_worldmodel, lewm
 
expected = os.environ["EXPECTED_CUDA"]
print(f"python            {sys.version.split()[0]}")
print(f"torch             {torch.__version__} (CUDA {torch.version.cuda})")
print(f"torchvision       {torchvision.__version__}")
print(f"jax               {jax.__version__} (devices: {[d.platform for d in jax.devices()]})")
print(f"stable_worldmodel imported OK")
 
if expected == "cpu":
    if torch.version.cuda is not None:
        sys.exit(f"expected a CPU build of torch, got CUDA {torch.version.cuda}")
else:
    if torch.version.cuda != expected:
        sys.exit(f"expected a CUDA {expected} build of torch, got {torch.version.cuda}")
    if torch.cuda.is_available():
        print(f"GPU               {torch.cuda.get_device_name(0)}")
    else:
        print("warning: torch.cuda.is_available() is False (no GPU or driver too old)", file=sys.stderr)
PY
 
info "Done. Activate with:  source $VENV/bin/activate"