// Run a command module synchronously. The Wasm instance owns every GC reference.
export function run(bytes, observeByte) {
  const module = new WebAssembly.Module(bytes);
  const streams = [null, [], []];
  const stopped = {};
  let code = 0;
  const crystal_host = {
    write(fd, source, offset, length) {
      if (fd !== 1 && fd !== 2) throw new Error(`unexpected fd ${fd}`);
      if (offset < 0 || length < 0 || offset + length > 0x80000000)
        throw new RangeError("invalid write range");
      for (let i = 0; i < length; ++i) {
        const byte = instance.exports.bytes_get(source, offset + i);
        if (!Number.isInteger(byte) || byte < 0 || byte > 255)
          throw new RangeError("bytes_get returned a non-byte");
        streams[fd].push(byte);
        if (observeByte) observeByte(fd, byte);
      }
    },
    exit(status) {
      code = status;
      throw stopped;
    }
  };
  const instance = new WebAssembly.Instance(module, { crystal_host });
  const { _start, bytes_get } = instance.exports;
  if (typeof bytes_get !== "function" || bytes_get.length !== 2 ||
      typeof _start !== "function" || _start.length !== 0)
    throw new Error("expected exports bytes_get(ref, index) and _start()");
  try {
    _start();
  } catch (error) {
    if (error !== stopped) throw error;
  }
  return { stdout: Uint8Array.from(streams[1]), stderr: Uint8Array.from(streams[2]), code };
}
