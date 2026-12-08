"""Plays the iPhone app's side of `agtermctl phone pair` for docker-server-phone-pair.

Reads the pairing code `phone pair --show-code` printed into a file, checks the host key it names, turns the code's
invite seed into an OpenSSH key, and sends the phone's key over that login as the app does. The app derives the
invite's public key from the seed; this script has no ed25519 math, so it takes it from the invite's own
authorized_keys line, which the seed must match for sshd to accept it.
Prints the redeem's lines as they arrive, then "done <exit code>".
"""
import base64
import os
import re
import struct
import subprocess
import sys
import tempfile
import time
from urllib.parse import parse_qs, urlparse


def field(data):
    return struct.pack(">I", len(data)) + data


def private_key(seed, public):
    check = struct.pack(">I", 0x2A2A2A2A)
    blob = field(b"ssh-ed25519") + field(public)
    inner = check + check + field(b"ssh-ed25519") + field(public) + field(seed + public) + field(b"ci-phone-invite")
    inner += bytes(range(1, 8 - len(inner) % 8 + 1)) if len(inner) % 8 else b""
    body = b"openssh-key-v1\0" + field(b"none") + field(b"none") + field(b"") + struct.pack(">I", 1)
    body += field(blob) + field(inner)
    text = base64.b64encode(body).decode()
    lines = [text[i:i + 70] for i in range(0, len(text), 70)]
    return "-----BEGIN OPENSSH PRIVATE KEY-----\n" + "\n".join(lines) + "\n-----END OPENSSH PRIVATE KEY-----\n"


def invite_public(keys_file):
    with open(keys_file) as handle:
        for line in handle:
            if "phone redeem" in line:
                found = re.search(r"ssh-ed25519 ([A-Za-z0-9+/=]+)", line)
                if found:
                    blob = base64.b64decode(found.group(1))
                    kind_length = struct.unpack(">I", blob[:4])[0]
                    return blob[8 + kind_length:]
    sys.exit("no invite line in " + keys_file)


def main():
    code_file, phone_key, phone_name = sys.argv[1:4]
    url = None
    for _ in range(60):
        if os.path.exists(code_file):
            found = re.search(r"agterm://host\?\S+", open(code_file).read())
            if found:
                url = found.group(0)
                break
        time.sleep(0.5)
    if not url:
        sys.exit("no pairing code in " + code_file)
    query = {key: values[0] for key, values in parse_qs(urlparse(url).query).items()}
    host, port, user = query["h"], query.get("p", "22"), query["u"]
    print("code", host, port, user, "confirm=" + query.get("c", "0"), flush=True)

    scanned = subprocess.run(["ssh-keyscan", "-p", port, host], capture_output=True, text=True).stdout
    with tempfile.NamedTemporaryFile("w", delete=False) as scan:
        scan.write(scanned)
    prints = subprocess.run(["ssh-keygen", "-lf", scan.name, "-E", "sha256"], capture_output=True, text=True).stdout
    offered = {line.split()[1] for line in prints.splitlines() if line.strip()}
    if not offered & set(query["fp"].split(",")):
        sys.exit("the host presents none of the code's fingerprints")
    print("fingerprint ok", flush=True)

    seed = base64.b64decode(query["k"])
    directory = tempfile.mkdtemp()
    key = os.path.join(directory, "invite")
    with open(os.open(key, os.O_WRONLY | os.O_CREAT, 0o600), "w") as handle:
        handle.write(private_key(seed, invite_public(os.path.expanduser("~/.ssh/authorized_keys"))))
    known = os.path.join(directory, "known_hosts")
    with open(known, "w") as handle:
        handle.write(scanned)

    request = '{"key": "%s", "name": "%s"}' % (phone_key, phone_name)
    redeem = subprocess.Popen(["ssh", "-T", "-i", key, "-p", port, "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes",
                               "-o", "UserKnownHostsFile=" + known, "-o", "StrictHostKeyChecking=yes", user + "@" + host],
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    redeem.stdin.write(request)
    redeem.stdin.close()
    for line in redeem.stdout:
        print(line.rstrip(), flush=True)
    print("done", redeem.wait(), flush=True)


main()
