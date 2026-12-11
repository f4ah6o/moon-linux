// Run the catalog's fixed pipelines in the guest exec environment, not the
// serial login shell. The command's exit status is authoritative even if the
// moon-sql host handler never ran (e.g. the guest reported ENOENT).
export async function runExplorerPreset(vm, command) {
  const start = performance.now();
  const { stdout, stderr, exitCode, signal } = await vm.exec('/bin/sh', ['-c', command], {
    signal: AbortSignal.timeout(30000), maxBuffer: 1024 * 1024,
  });
  if (exitCode !== 0) throw new Error(`${stderr.trim() || 'Guest command failed'} (${exitCode === null ? `signal ${signal}` : `exit ${exitCode}`})`);
  const result = JSON.parse(stdout);
  if (!result.ok || !Array.isArray(result.rows)) throw new Error(result.error || 'Invalid SQL result');
  return { result, ms: performance.now() - start };
}
