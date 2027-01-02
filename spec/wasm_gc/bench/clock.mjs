// A frame is accepted once, after its clock has started and the checksum
// has arrived. Refuse missing, repeated and out-of-order callbacks.
export function recorder(digests, times, now = process.hrtime.bigint) {
  let start, frame = 0;
  return {
    begin() {
      if (start !== undefined || frame >= times.length) throw new Error("unexpected begin");
      start = now();
    },
    finish(value) {
      const end = now();
      if (start === undefined) throw new Error("unexpected finish");
      times[frame] = Number(end - start);
      digests[frame++] = value;
      start = undefined;
    },
    check() {
      if (start !== undefined || frame !== times.length) throw new Error("missing render");
    }
  };
}
