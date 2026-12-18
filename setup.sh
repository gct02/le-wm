#!/usr/bin/env bash
# Builds the LeWorldModel environment in .venv: Python 3.10, PyTorch 2.11.0 for CUDA 12.8,
# then this project in editable mode.
# Usage: ./setup.sh   (or PYTHON=/path/to/python3.10 ./setup.sh)
set -euo pipefail
cd "$(dirname "$0")"

PYTHON="${PYTHON:-python3.10}"
VENV=".venv"
TORCH="torch==2.11.0"
TORCHVISION="torchvision==0.26.0"
INDEX="https://download.pytorch.org/whl/cu128"

info() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

[[ -f pyproject.toml && -d lewm ]] || die "run this from the project folder (pyproject.toml and lewm/)"

# Python 3.10
command -v "$PYTHON" >/dev/null || die "$PYTHON not found (sudo apt install python3.10 python3.10-venv)"
"$PYTHON" -c 'import sys; sys.exit(sys.version_info[:2] != (3, 10))' || die "$PYTHON is not Python 3.10"

# CUDA 12.8 needs driver 570+
if command -v nvidia-smi >/dev/null; then
    driver="$(nvidia-smi --query-gpu=driver_version --format=csv,noheader | head -n1)"
    [[ "${driver%%.*}" -ge 570 ]] 2>/dev/null || warn "driver $driver is older than 570, which CUDA 12.8 needs"
else
    warn "nvidia-smi not found: CUDA will not be available"
fi

info "Creating $VENV"
"$PYTHON" -m venv --clear "$VENV" || die "could not create the venv (sudo apt install python3.10-venv)"
PY="$VENV/bin/python"
"$PY" -m pip install --quiet --upgrade pip

info "Installing $TORCH and $TORCHVISION (CUDA 12.8)"
"$PY" -m pip install "$TORCH" "$TORCHVISION" --index-url "$INDEX"

info "Installing lewm and its dependencies"
"$PY" -m pip install -e . -c <(printf '%s\n' "$TORCH" "$TORCHVISION")
"$PY" -m pip check || warn "pip check reported conflicts"

info "Verifying"
"$PY" - <<'EOF'
import torch, stable_worldmodel, lewm
print(f"torch {torch.__version__} (CUDA {torch.version.cuda}), GPU: "
      f"{torch.cuda.get_device_name(0) if torch.cuda.is_available() else 'not available'}")
assert torch.version.cuda == "12.8", "expected a CUDA 12.8 build of torch"
EOF

info "Done. Activate with: source $VENV/bin/activate"