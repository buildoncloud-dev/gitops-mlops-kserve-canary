#!/usr/bin/env python3
"""Probe, from inside the cluster, which host address reaches the compose stack.

kind pods egress through the node container, whose default gateway is the Docker
bridge address of the kind network (usually 172.18.0.1). Docker Desktop runs the
engine in its own VM, so 172.17.0.1 is tried as a fallback. Prints one JSON line.
"""
from __future__ import annotations

import json
import socket
import sys

port = int(sys.argv[1])
candidates = sys.argv[2:]

for candidate in candidates:
    try:
        with socket.create_connection((candidate, port), timeout=2.5):
            print(json.dumps({"gateway": candidate, "port": port, "reachable": True}))
            sys.exit(0)
    except OSError as exc:
        print(json.dumps({"gateway": candidate, "port": port, "error": type(exc).__name__}), file=sys.stderr)

print(json.dumps({"gateway": None, "port": port, "reachable": False}))
sys.exit(1)
