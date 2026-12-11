"""Compare three Alpine runners. See README.md for build and CPU pinning."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import statistics
import subprocess
import sys
from tempfile import TemporaryDirectory
import time

HERE = Path(__file__).resolve().parent
BUILD = HERE.parents[1] / '_build/comparison'
CACHE = HERE.parent / 'alpine/.cache'
IMAGE = CACHE / 'v0.3.0-261208-e33fa0c/alpine.erofs'
EXPECTED = ((hashlib.sha256(bytes(2**20)).hexdigest() + '  /tmp/zeros\n') * 32).encode()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('mode', choices=['check', 'startup', 'hash'])
    parser.add_argument('--samples', type=int, default=10)
    args = parser.parse_args()
    if args.samples < 1:
        parser.error('--samples must be positive')
    if hashlib.sha256(IMAGE.read_bytes()).hexdigest() != 'dc82c43f120ba8e0ff9444dc80da489519c8e97fcd9c979b99630e12f297046a':
        sys.exit('Unexpected Alpine image digest')
    mode = args.mode
    go = [BUILD / 'run-go', IMAGE]
    commands = {
        'unkernel': ['node', HERE / 'bench.mjs', mode],
        'moon-linux': ['node', '--import', (HERE / 'bridge.mjs').as_uri(),
                       BUILD / 'js/debug/build/scripts/comparison/portable/portable.js', mode],
        'go-linux': {'startup': go + ['/bin/sh', '-c', 'printf ok'],
                     'hash': go + ['--bench-hash'],
                     'check': [sys.executable, HERE / 'check.py', *go]}[mode],
    }
    results = {name: [] for name in commands}
    with TemporaryDirectory() as directory:
        for i in (range(1) if mode == 'check' else range(-1, args.samples)):
            names = list(commands)
            offset = i % len(names)
            timing = Path(directory) / str(i)
            env = dict(os.environ, COMPARISON_TIME_FILE=str(timing), UNKERNEL_CACHE_DIR=str(CACHE))
            env.pop('PYTHONOPTIMIZE', None)  # the Go check runner uses assert
            for name in names[offset:] + names[:offset]:
                start = time.perf_counter_ns()
                p = subprocess.run(commands[name], capture_output=True, timeout=120, env=env)
                ms = (time.perf_counter_ns() - start) / 1e6
                if p.returncode:
                    sys.exit(f'{name}/{mode} exited {p.returncode}: {p.stderr.decode(errors="replace")}')
                if mode == 'check':
                    print(f'{name}: {p.stdout.decode().strip()}')
                    continue
                if mode == 'startup':
                    if p.stdout != b'ok':
                        sys.exit(f'{name}: unexpected stdout: {p.stdout[:80]!r}')
                elif name == 'moon-linux':
                    if p.stdout != EXPECTED:
                        sys.exit('moon-linux: incorrect hash output')
                    ms = float(timing.read_text())
                elif name == 'unkernel':
                    ms = json.loads(p.stdout)['sec'] * 1000
                else:
                    ms = float(p.stdout)
                if i >= 0:
                    results[name].append(round(ms, 2 if mode == 'startup' else 3))
    if mode != 'check':
        print(json.dumps({k: dict(ms=v, median=statistics.median(v), min=min(v), max=max(v))
                          for k, v in results.items()}, indent=2))


if __name__ == '__main__':
    main()
