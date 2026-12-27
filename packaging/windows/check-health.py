"""Probe one homehub by IP using its local identity, without changing OS trust."""
import argparse
import hashlib
import http.client
import ipaddress
import json
from pathlib import Path
import socket
import ssl


def check_health(data, host, port):
    # The certificate precedes the private key. Only load the public PEM block.
    lines = []
    with (data / "identity.pem").open(encoding="ascii") as identity:
        for line in identity:
            lines.append(line)
            if line.strip() == "-----END CERTIFICATE-----":
                break
        else:
            raise ValueError("No host certificate in identity.pem")
    pem = "".join(lines)
    pin = hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem)).digest()
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.load_verify_locations(cadata=pem)
    # The generated certificate names homehub.local. Dial the selected IP
    # directly while retaining TLS hostname verification against that name.
    with socket.create_connection((str(host), port), timeout=5) as raw:
        with context.wrap_socket(raw, server_hostname="homehub.local") as tls:
            if hashlib.sha256(tls.getpeercert(binary_form=True)).digest() != pin:
                raise ValueError("Host certificate does not match the local identity")
            tls.sendall(b"GET /v1/health HTTP/1.1\r\nHost: homehub.local\r\nConnection: close\r\n\r\n")
            with http.client.HTTPResponse(tls) as response:
                response.begin()
                if response.status != 200:
                    raise ValueError(f"Unexpected HTTP {response.status}")
                body = response.read(4097)
                if len(body) > 4096:
                    raise ValueError("Oversized health response")
                result = json.loads(body)
                if not isinstance(result, dict) or result.get("ok") is not True:
                    raise ValueError("Hub did not report healthy")
            return tls.version()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data", type=Path, required=True)
    parser.add_argument("--host", type=ipaddress.ip_address, default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8443)
    args = parser.parse_args()
    if not 1 <= args.port <= 65535:
        parser.error("Port must be between 1 and 65535")
    try:
        version = check_health(args.data, args.host, args.port)
    except (OSError, ValueError, http.client.HTTPException) as exc:
        parser.exit(1, f"Health check failed: {exc}\n")
    print(f"OK host={args.host} port={args.port} tls={version} pin=verified health=ok")
