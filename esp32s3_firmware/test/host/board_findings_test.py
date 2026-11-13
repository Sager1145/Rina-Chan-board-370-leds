#!/usr/bin/env python3
"""Real-board findings (2026-11-12): reject texts and shared wifi_scan delivery."""
from pathlib import Path
import os
import subprocess
import sys

HERE = Path(__file__).resolve().parent
environment = dict(os.environ, RINA_AUDIT_CASE_SOURCE=str(HERE / 'board_findings_cases.cpp'))
subprocess.run([sys.executable, str(HERE / 'audit_repairs_test.py'),
                'findings_error_text', 'findings_scan_shared', 'findings_scan_leave'],
               env=environment, check=True)
