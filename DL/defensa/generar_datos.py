#!/usr/bin/env python3
"""Actualiza la presentación a partir de los CSV del framework DLP."""
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from experimentos import report

if __name__ == "__main__":
    report()
