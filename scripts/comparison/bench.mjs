import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { createKernel } from '../alpine/node_modules/unkernel/dist/node.mjs';
import { verifiedAlpineImage } from '../alpine/image.mjs';

const vm = await createKernel({ distro: await verifiedAlpineImage() });
const sh = (cmd, input) => vm.exec('/bin/sh', ['-c', cmd], { input, encoding: 'buffer' });
const digest = data => createHash('sha256').update(data).digest('hex');
function check(result, stdout, stderr = '', code = 0) {
  assert.equal(result.exitCode, code);
  assert.deepEqual(Buffer.from(result.stdout), Buffer.from(stdout));
  assert.deepEqual(Buffer.from(result.stderr), Buffer.from(stderr));
}

try {
  switch (process.argv[2]) {
    case 'startup': {
      const r = await sh('printf ok');
      check(r, 'ok');
      process.stdout.write(r.stdout);
      break;
    }
    case 'check': {
      const shell = await vm.exec('/bin/cat', ['/bin/sh'], { encoding: 'buffer' });
      assert.equal(shell.exitCode, 0);
      assert.equal(digest(shell.stdout), '97d52efa149563c8d886e3670e2496d4140d3c54138017afd3a105e0397fae2e');
      const input = Buffer.from([0, 1, 127, 128, 255, 10, 0]);
      check(await sh('cat', input), input);
      check(await sh('printf err >&2; exit 23'), '', 'err', 23);
      check(await sh('f=$(mktemp) && printf temporary > "$f" && cat "$f" && rm "$f" && test ! -e "$f"'), 'temporary');
      console.log('PASS');
      break;
    }
    case 'hash': {
      const prep = await sh('dd if=/dev/zero of=/tmp/zeros bs=1048576 count=1');
      assert.equal(prep.exitCode, 0);
      const start = process.hrtime.bigint();
      const r = await sh('i=0; while [ "$i" -lt 32 ]; do sha256sum /tmp/zeros || exit; i=$((i+1)); done');
      const sec = Number(process.hrtime.bigint() - start) / 1e9;
      check(r, `${digest(Buffer.alloc(1048576))}  /tmp/zeros\n`.repeat(32));
      console.log(JSON.stringify({ sec }));
      break;
    }
    default: throw new Error('use startup, check or hash');
  }
} finally {
  vm.stop();
}
