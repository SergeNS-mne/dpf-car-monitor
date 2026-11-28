"""Проверка эмулятора ELM327 по сети: отправляет ATI и 0100, печатает ответы. В машину ничего не идёт."""
import socket
import sys

host = sys.argv[1] if len(sys.argv) > 1 else "127.0.0.1"
port = int(sys.argv[2]) if len(sys.argv) > 2 else 35000

with socket.create_connection((host, port), timeout=5) as s:
    s.settimeout(3)
    for cmd in ("ATI", "0100", "010C"):
        s.sendall((cmd + "\r").encode())
        buf = b""
        while not buf.endswith(b">"):
            chunk = s.recv(256)
            if not chunk:
                break
            buf += chunk
        print(f"{cmd:5} -> {buf.decode(errors='replace').replace(chr(13), ' | ').strip()}")
print("эмулятор отвечает")
