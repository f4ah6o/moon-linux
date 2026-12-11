import hashlib, subprocess, sys

def sh(script, stdin=b''):
    p = subprocess.run([*sys.argv[1:], '/bin/sh', '-c', script], input=stdin, capture_output=True, timeout=60)
    return p.returncode, p.stdout, p.stderr

data = bytes([0,1,127,128,255,10,0])
assert sh('cat', data) == (0, data, b'')
assert sh('printf err >&2; exit 23') == (23, b'', b'err')
assert sh('f=$(mktemp) && printf temporary > "$f" && cat "$f" && rm "$f" && test ! -e "$f"') == (0, b'temporary', b'')
rc, elf, err = sh('cat /bin/sh'); assert rc == 0 and err == b'' and elf.startswith(b'\x7fELF')
digest = hashlib.sha256(elf).hexdigest()
print('guest ELF bytes / SHA256:', len(elf), digest)
assert digest == '97d52efa149563c8d886e3670e2496d4140d3c54138017afd3a105e0397fae2e'
rc, version, err = sh('cat /etc/alpine-release'); assert (rc,version.strip(),err) == (0,b'3.24.4',b'')
print('Alpine:', version.decode().strip(), '; binary I/O, stderr / exit 23, temp file passed')
