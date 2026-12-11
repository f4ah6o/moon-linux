import assert from "node:assert/strict";
import { test } from "node:test";
import { createTerminalLogFilter } from "../../docs/terminal-log.mjs";

test("keeps the BusyBox prompt, ls results and exit status across chunk splits", () => {
  const serial = "\x1b[33mbase\x1b[0m ~ # \x1b[6nls -a /; echo $?\r\n"
    + "\x1b[1;34m.\x1b[m\t\x1b[1;34mbin\x1b[m\r\n0\r\n";
  const expected = "base ~ # ls -a /; echo $?\n.\tbin\n0\n";
  for (let i = 0; i <= serial.length; i++) {
    const log = createTerminalLogFilter();
    assert.equal(log(serial.slice(0, i)) + log(serial.slice(i)), expected);
  }
});

test("keeps Unicode and plain brackets but omits terminal titles and hyperlinks", () => {
  const log = createTerminalLogFilter();
  assert.equal(log("\x1b]0;Title\x07[boot] 日本語\x1b]8;;https://example.com\x1b"), "[boot] 日本語");
  assert.equal(log("\\link\x1b]8;;\x1b\\ 🐧\n"), "link 🐧\n");
});
