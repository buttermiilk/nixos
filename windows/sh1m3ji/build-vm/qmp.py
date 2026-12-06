#!/usr/bin/env python3
"""Tiny QMP client for build-vm.sh: qmp.py SOCKET screendump FILE | key-spam SECONDS | powerdown | quit"""
import json
import socket
import sys
import time

sock = socket.socket(socket.AF_UNIX)
sock.connect(sys.argv[1])
stream = sock.makefile("rw")
stream.readline()


def command(name, **arguments):
    stream.write(json.dumps({"execute": name, "arguments": arguments}) + "\n")
    stream.flush()
    while True:
        reply = json.loads(stream.readline())
        if "return" in reply or "error" in reply:
            return reply


command("qmp_capabilities")
operation = sys.argv[2]
if operation == "screendump":
    print(command("screendump", filename=sys.argv[3], format="png"))
elif operation == "key-spam":  # answers "Press any key to boot from CD or DVD"
    end = time.time() + float(sys.argv[3])
    while time.time() < end:
        command("send-key", keys=[{"type": "qcode", "data": "spc"}])
        time.sleep(0.5)
elif operation == "powerdown":
    print(command("system_powerdown"))
elif operation == "quit":
    print(command("quit"))
else:
    raise SystemExit(__doc__)
