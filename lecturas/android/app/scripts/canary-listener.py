#!/usr/bin/env python3
"""CA9 canary for the Android run: a TCP listener on the host's loopback (the emulator's 10.0.2.2).

Writes the port it got to <dir>/port and appends one line per connection to <dir>/hits; runs until killed.
`make e2e-android` passes the port to the instrumented tests (`lecturasCanaryPort`) and fails if hits is not empty.
"""
import os
import socket
import sys

out = sys.argv[1]
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", 0))
s.listen(16)
open(os.path.join(out, "hits"), "w").close()
with open(os.path.join(out, "port.tmp"), "w") as f:
    f.write(str(s.getsockname()[1]))
os.replace(os.path.join(out, "port.tmp"), os.path.join(out, "port"))
while True:
    c, addr = s.accept()
    with open(os.path.join(out, "hits"), "a") as f:
        f.write("%s:%d\n" % addr)
    c.close()
