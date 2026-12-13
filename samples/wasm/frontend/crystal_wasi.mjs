// A WASI preview 1 host for the Crystal frontend (type checker) compiled to
// wasm32-wasi, written from the WASI preview 1 specification
// (https://github.com/WebAssembly/WASI/blob/main/legacy/preview1/docs.md).
//
// It runs in a browser or in Node. Files live in memory: a bundle (the std
// library, the program's shards and the program) is loaded read-only, and any
// directory the program creates (the compiler's cache dir) is writable. One
// preopened directory, "/", holds everything.
//
// Only the 22 functions the frontend imports are implemented.

export const ERRNO = { SUCCESS: 0, BADF: 8, EXIST: 20, INVAL: 28, ISDIR: 31, MFILE: 33, NOENT: 44, NOSYS: 52, NOTDIR: 54, NOTEMPTY: 55 };
const FILETYPE = { UNKNOWN: 0, CHARACTER_DEVICE: 2, DIRECTORY: 3, REGULAR_FILE: 4 };
const OFLAGS = { CREAT: 1, DIRECTORY: 2, EXCL: 4, TRUNC: 8 };
const FDFLAGS_APPEND = 1;
const ALL_RIGHTS = 0x1fffffffn;

export class ProcessExit extends Error {
  constructor(code) {
    super(`exit ${code}`);
    this.code = code;
  }
}

// The in-memory file system: a map from absolute path to node.
// Every mutation advances a monotonic nanosecond clock (`clockNs`) so guest
// `stat` calls see distinct `st_mtim` values without wall-clock races, and
// creating, deleting, or renaming entries bumps the parent directory's `mtimeNs`.
export class MemoryFileSystem {
  constructor() {
    this.clockNs = 1000000000n;
    this.nodes = new Map([["/", { type: "dir", ino: 1, mtimeNs: this.clockNs }]]);
    this.nextIno = 2;
  }

  nextTickNs() {
    if (this.clockNs > 0xffffffffffffffffn - 1000000n) throw new RangeError("VFS generation exhausted");
    this.clockNs += 1000000n;
    return this.clockNs;
  }

  allocateInode() {
    if (!Number.isSafeInteger(this.nextIno)) throw new RangeError("VFS inode exhausted");
    return this.nextIno++;
  }

  touchParent(path, generation) {
    if (path === "/") return;
    const parentNode = this.nodes.get(MemoryFileSystem.parent(path));
    // The root also stamps the entire namespace. A new file can outrank
    // a resolved require even when it lives outside every search root.
    if (parentNode) parentNode.mtimeNs = generation;
    this.nodes.get("/").mtimeNs = generation;
  }

  static normalize(path) {
    const parts = [];
    for (const part of path.split("/")) {
      if (part === "" || part === ".") continue;
      if (part === "..") parts.pop();
      else parts.push(part);
    }
    return "/" + parts.join("/");
  }

  static parent(path) {
    const index = path.lastIndexOf("/");
    return index <= 0 ? "/" : path.slice(0, index);
  }

  mkdirs(path) {
    path = MemoryFileSystem.normalize(path);
    if (this.nodes.has(path)) return this.nodes.get(path);
    this.mkdirs(MemoryFileSystem.parent(path));
    const node = { type: "dir", ino: this.allocateInode(), mtimeNs: this.nextTickNs() };
    this.nodes.set(path, node);
    this.touchParent(path, node.mtimeNs);
    return node;
  }

  writeFile(path, bytes) {
    // A caller retaining the input buffer cannot mutate a stamped file.
    // Constructing a view of an ArrayBuffer alone would share its storage.
    bytes = bytes instanceof Uint8Array ? new Uint8Array(bytes) : new Uint8Array(bytes).slice();
    path = MemoryFileSystem.normalize(path);
    const existing = this.nodes.get(path);
    if (existing?.type === "dir") throw new TypeError("Cannot write a directory as a file");
    if (existing && existing.type === "file") {
      existing.mtimeNs = this.nextTickNs();
      existing.data = bytes;
      existing.size = bytes.length;
      return existing;
    }
    this.mkdirs(MemoryFileSystem.parent(path));
    const node = { type: "file", ino: this.allocateInode(), data: bytes, size: bytes.length, mtimeNs: this.nextTickNs() };
    this.nodes.set(path, node);
    this.touchParent(path, node.mtimeNs);
    return node;
  }

  deleteNode(path) {
    path = MemoryFileSystem.normalize(path);
    if (path === "/") return false;
    if (this.nodes.get(path)?.type === "dir" && this.children(path).length > 0) return false;
    if (!this.nodes.has(path)) return false;
    const generation = this.nextTickNs();
    this.nodes.delete(path);
    this.touchParent(path, generation);
    return true;
  }

  renameNode(oldPath, newPath) {
    oldPath = MemoryFileSystem.normalize(oldPath);
    newPath = MemoryFileSystem.normalize(newPath);
    const srcNode = this.nodes.get(oldPath);
    if (!srcNode) return ERRNO.NOENT;

    const newParentNode = this.nodes.get(MemoryFileSystem.parent(newPath));
    if (!newParentNode) return ERRNO.NOENT;
    if (newParentNode.type !== "dir") return ERRNO.NOTDIR;

    if (oldPath === "/" || newPath === "/") return ERRNO.INVAL;
    if (srcNode.type === "dir" && newPath.startsWith(oldPath + "/")) {
      return ERRNO.INVAL;
    }
    if (oldPath === newPath) return ERRNO.SUCCESS;

    const dstNode = this.nodes.get(newPath);
    if (dstNode) {
      if (srcNode.type === "dir") {
        if (dstNode.type !== "dir") return ERRNO.NOTDIR;
        if (this.children(newPath).length > 0) return ERRNO.NOTEMPTY;
      } else if (dstNode.type === "dir") {
        return ERRNO.ISDIR;
      }
    }

    const prefix = oldPath + "/";
    const movedEntries = [];
    for (const [key, value] of this.nodes.entries()) {
      if (key === oldPath || key.startsWith(prefix)) {
        movedEntries.push([key, newPath + key.slice(oldPath.length), value]);
      }
    }

    const generation = this.nextTickNs();
    if (dstNode) this.nodes.delete(newPath);
    for (const [oldKey] of movedEntries) this.nodes.delete(oldKey);
    for (const [, targetKey, value] of movedEntries) this.nodes.set(targetKey, value);

    srcNode.mtimeNs = generation;
    this.touchParent(oldPath, generation);
    this.touchParent(newPath, generation);
    return ERRNO.SUCCESS;
  }

  readFileBytes(path) {
    const node = this.nodes.get(MemoryFileSystem.normalize(path));
    if (!node || node.type !== "file") return null;
    return node.data.slice(0, node.size);
  }

  readFileText(path) {
    const bytes = this.readFileBytes(path);
    return bytes ? new TextDecoder().decode(bytes) : null;
  }

  // Loads a bundle: { "dirs": ["/abs/dir", ...], "files": { "/abs/path": "utf-8 text", ... } }.
  loadBundle(bundle) {
    if (Array.isArray(bundle.dirs)) {
      for (const dir of bundle.dirs) this.mkdirs(dir);
    }
    const encoder = new TextEncoder();
    let bytes = 0;
    for (const [path, text] of Object.entries(bundle.files)) {
      const data = encoder.encode(text);
      bytes += data.length;
      this.writeFile(path, data);
    }
    return { files: Object.keys(bundle.files).length, bytes };
  }

  children(path) {
    const prefix = path === "/" ? "/" : path + "/";
    const names = [];
    for (const key of this.nodes.keys()) {
      if (key !== path && key.startsWith(prefix) && !key.slice(prefix.length).includes("/")) {
        names.push(key.slice(prefix.length));
      }
    }
    return names.sort();
  }
}

export class WasiHost {
  constructor({ args, env, fs, stdout, stderr }) {
    this.args = args;
    // The guest can skip rehashing only on this host, which assigns every
    // write a distinct generation in the WASI modification-time field.
    const generations = fs instanceof MemoryFileSystem ? "1" : "0";
    const environment = {
      ...env,
      CRYSTAL_WASI_VFS_GENERATIONS: generations,
      CRYSTAL_WASI_TREE_GENERATIONS: generations,
    };
    this.env = Object.entries(environment).map(([key, value]) => `${key}=${value}`);
    this.fs = fs;
    this.stdout = stdout;
    this.stderr = stderr;
    this.memory = null;
    this.decoder = new TextDecoder();
    this.encoder = new TextEncoder();
    // fd 0..2 are stdio; fd 3 is the preopened root.
    this.fds = new Map([
      [0, { kind: "stdin" }],
      [1, { kind: "stdout" }],
      [2, { kind: "stderr" }],
      [3, { kind: "dir", path: "/", node: fs.nodes.get("/"), preopen: "/" }],
    ]);
    this.nextFd = 4;
    this.imports = { wasi_snapshot_preview1: this.functions() };
  }

  view() { return new DataView(this.memory.buffer); }
  bytes() { return new Uint8Array(this.memory.buffer); }
  string(ptr, len) {
    ptr >>>= 0;
    len >>>= 0;
    return this.decoder.decode(new Uint8Array(this.memory.buffer, ptr, len));
  }

  resolve(dirFd, ptr, len) {
    const dir = this.fds.get(dirFd);
    // An unlinked or replaced directory descriptor still identifies the old
    // directory. Its former name no longer grants access to a subtree.
    if (!dir || dir.kind !== "dir" || this.fs.nodes.get(dir.path) !== dir.node) return null;
    const relative = this.string(ptr, len);
    return MemoryFileSystem.normalize(relative.startsWith("/") ? relative : `${dir.path}/${relative}`);
  }

  writeFilestat(ptr, node) {
    ptr >>>= 0;
    const view = this.view();
    const mtime = BigInt(node.mtimeNs || 0n);
    view.setBigUint64(ptr, 0n, true);
    view.setBigUint64(ptr + 8, BigInt(node.ino), true);
    view.setUint8(ptr + 16, node.type === "dir" ? FILETYPE.DIRECTORY : FILETYPE.REGULAR_FILE);
    view.setBigUint64(ptr + 24, 1n, true);
    view.setBigUint64(ptr + 32, BigInt(node.type === "dir" ? 0 : node.size), true);
    view.setBigUint64(ptr + 40, mtime, true);
    view.setBigUint64(ptr + 48, mtime, true);
    view.setBigUint64(ptr + 56, mtime, true);
  }

  // Copies the string list (args or environ) into guest memory.
  writeStrings(list, pointersPtr, bufferPtr) {
    pointersPtr >>>= 0;
    bufferPtr >>>= 0;
    const view = this.view();
    let offset = bufferPtr;
    list.forEach((item, index) => {
      const data = this.encoder.encode(item + "\0");
      view.setUint32(pointersPtr + index * 4, offset, true);
      this.bytes().set(data, offset);
      offset += data.length;
    });
    return ERRNO.SUCCESS;
  }

  writeSizes(list, countPtr, sizePtr) {
    countPtr >>>= 0;
    sizePtr >>>= 0;
    const view = this.view();
    view.setUint32(countPtr, list.length, true);
    view.setUint32(sizePtr, list.reduce((sum, item) => sum + this.encoder.encode(item).length + 1, 0), true);
    return ERRNO.SUCCESS;
  }

  readIovs(iovs, count, handler) {
    iovs >>>= 0;
    count >>>= 0;
    const view = this.view();
    let total = 0;
    for (let index = 0; index < count; index++) {
      const ptr = view.getUint32(iovs + index * 8, true) >>> 0;
      const len = view.getUint32(iovs + index * 8 + 4, true) >>> 0;
      const done = handler(ptr, len);
      total += done;
      if (done < len) break;
    }
    return total;
  }

  fileRead(entry, iovs, count, position) {
    const data = entry.node.data;
    let pos = position;
    const total = this.readIovs(iovs, count, (ptr, len) => {
      const chunk = data.subarray(pos, Math.min(pos + len, entry.node.size));
      this.bytes().set(chunk, ptr);
      pos += chunk.length;
      return chunk.length;
    });
    return total;
  }

  fileWrite(entry, chunk) {
    const node = entry.node;
    const generation = this.fs.nextTickNs();
    const end = entry.pos + chunk.length;
    if (end > node.data.length) {
      const grown = new Uint8Array(Math.max(end, node.data.length * 2));
      grown.set(node.data.subarray(0, node.size));
      node.data = grown;
    }
    node.data.set(chunk, entry.pos);
    entry.pos = end;
    node.size = Math.max(node.size, end);
    node.mtimeNs = generation;
  }

  functions() {
    const host = this;
    return {
      args_get: (argv, buffer) => host.writeStrings(host.args, argv, buffer),
      args_sizes_get: (count, size) => host.writeSizes(host.args, count, size),
      environ_get: (environ, buffer) => host.writeStrings(host.env, environ, buffer),
      environ_sizes_get: (count, size) => host.writeSizes(host.env, count, size),

      clock_time_get(id, _precision, timePtr) {
        timePtr >>>= 0;
        const nanoseconds = id === 0
          ? BigInt(Date.now()) * 1000000n
          : BigInt(Math.round(performance.now() * 1e6));
        host.view().setBigUint64(timePtr, nanoseconds, true);
        return ERRNO.SUCCESS;
      },

      random_get(ptr, len) {
        ptr >>>= 0;
        len >>>= 0;
        const target = host.bytes().subarray(ptr, ptr + len);
        for (let offset = 0; offset < len; offset += 65536) {
          crypto.getRandomValues(target.subarray(offset, Math.min(offset + 65536, len)));
        }
        return ERRNO.SUCCESS;
      },

      proc_exit(code) { throw new ProcessExit(code); },

      // Every subscription fires at once: the frontend is single threaded and
      // only polls to sleep, which a type check never needs to do.
      poll_oneoff(inPtr, outPtr, count, eventsPtr) {
        inPtr >>>= 0;
        outPtr >>>= 0;
        count >>>= 0;
        eventsPtr >>>= 0;
        const view = host.view();
        for (let index = 0; index < count; index++) {
          const sub = inPtr + index * 48;
          const event = outPtr + index * 32;
          view.setBigUint64(event, view.getBigUint64(sub, true), true);
          view.setUint16(event + 8, ERRNO.SUCCESS, true);
          view.setUint8(event + 10, view.getUint8(sub + 8));
        }
        view.setUint32(eventsPtr, count, true);
        return ERRNO.SUCCESS;
      },

      fd_write(fd, iovs, count, writtenPtr) {
        writtenPtr >>>= 0;
        const entry = host.fds.get(fd);
        if (!entry) return ERRNO.BADF;
        const total = host.readIovs(iovs, count, (ptr, len) => {
          const chunk = host.bytes().slice(ptr, ptr + len);
          if (entry.kind === "stdout") host.stdout(chunk);
          else if (entry.kind === "stderr") host.stderr(chunk);
          else if (entry.kind === "file") {
            if (entry.append) entry.pos = entry.node.size;
            host.fileWrite(entry, chunk);
          } else return 0;
          return len;
        });
        host.view().setUint32(writtenPtr, total, true);
        return ERRNO.SUCCESS;
      },

      fd_read(fd, iovs, count, readPtr) {
        readPtr >>>= 0;
        const entry = host.fds.get(fd);
        if (!entry) return ERRNO.BADF;
        if (entry.kind === "stdin") { host.view().setUint32(readPtr, 0, true); return ERRNO.SUCCESS; }
        if (entry.kind !== "file") return ERRNO.ISDIR;
        const total = host.fileRead(entry, iovs, count, entry.pos);
        entry.pos += total;
        host.view().setUint32(readPtr, total, true);
        return ERRNO.SUCCESS;
      },

      fd_pread(fd, iovs, count, offset, readPtr) {
        readPtr >>>= 0;
        const entry = host.fds.get(fd);
        if (!entry) return ERRNO.BADF;
        if (entry.kind !== "file") return ERRNO.ISDIR;
        host.view().setUint32(readPtr, host.fileRead(entry, iovs, count, Number(offset)), true);
        return ERRNO.SUCCESS;
      },

      fd_seek(fd, offset, whence, newOffsetPtr) {
        newOffsetPtr >>>= 0;
        const entry = host.fds.get(fd);
        if (!entry || entry.kind !== "file") return ERRNO.BADF;
        const base = whence === 0 ? 0 : whence === 1 ? entry.pos : entry.node.size;
        const target = base + Number(offset);
        if (target < 0) return ERRNO.INVAL;
        entry.pos = target;
        host.view().setBigUint64(newOffsetPtr, BigInt(target), true);
        return ERRNO.SUCCESS;
      },

      fd_close(fd) {
        if (!host.fds.has(fd)) return ERRNO.BADF;
        if (fd === 3) return ERRNO.BADF;
        host.fds.delete(fd);
        if (fd >= 4) host.nextFd = Math.min(fd, host.nextFd);
        return ERRNO.SUCCESS;
      },

      fd_fdstat_get(fd, ptr) {
        ptr >>>= 0;
        const entry = host.fds.get(fd);
        if (!entry) return ERRNO.BADF;
        const view = host.view();
        const type = entry.kind === "dir" ? FILETYPE.DIRECTORY
          : entry.kind === "file" ? FILETYPE.REGULAR_FILE : FILETYPE.CHARACTER_DEVICE;
        view.setUint8(ptr, type);
        view.setUint16(ptr + 2, entry.append ? FDFLAGS_APPEND : 0, true);
        view.setBigUint64(ptr + 8, ALL_RIGHTS, true);
        view.setBigUint64(ptr + 16, ALL_RIGHTS, true);
        return ERRNO.SUCCESS;
      },

      fd_fdstat_set_flags: () => ERRNO.SUCCESS,

      fd_filestat_get(fd, ptr) {
        ptr >>>= 0;
        const entry = host.fds.get(fd);
        if (!entry) return ERRNO.BADF;
        if (entry.kind === "file" || entry.kind === "dir") {
          host.writeFilestat(ptr, entry.node);
        } else {
          host.writeFilestat(ptr, { type: "file", ino: 0, size: 0 });
          host.view().setUint8(ptr + 16, FILETYPE.CHARACTER_DEVICE);
        }
        return ERRNO.SUCCESS;
      },

      fd_prestat_get(fd, ptr) {
        ptr >>>= 0;
        const entry = host.fds.get(fd);
        if (!entry || !entry.preopen) return ERRNO.BADF;
        host.view().setUint8(ptr, 0);
        host.view().setUint32(ptr + 4, host.encoder.encode(entry.preopen).length, true);
        return ERRNO.SUCCESS;
      },

      fd_prestat_dir_name(fd, ptr, len) {
        ptr >>>= 0;
        len >>>= 0;
        const entry = host.fds.get(fd);
        if (!entry || !entry.preopen) return ERRNO.BADF;
        host.bytes().set(host.encoder.encode(entry.preopen).subarray(0, len), ptr);
        return ERRNO.SUCCESS;
      },

      fd_readdir(fd, buf, bufLen, cookie, usedPtr) {
        buf >>>= 0;
        bufLen >>>= 0;
        usedPtr >>>= 0;
        const entry = host.fds.get(fd);
        if (!entry || entry.kind !== "dir") return ERRNO.BADF;
        const view = host.view();
        const attached = host.fs.nodes.get(entry.path) === entry.node;
        const names = attached ? [".", "..", ...host.fs.children(entry.path)] : [".", ".."];
        let used = 0;
        for (let index = Number(cookie); index < names.length && used < bufLen; index++) {
          const name = host.encoder.encode(names[index]);
          const childPath = MemoryFileSystem.normalize(`${entry.path}/${names[index]}`);
          const node = index === 0 ? entry.node : host.fs.nodes.get(childPath) || { type: "dir", ino: 0 };
          const header = new Uint8Array(24);
          const headerView = new DataView(header.buffer);
          headerView.setBigUint64(0, BigInt(index + 1), true);
          headerView.setBigUint64(8, BigInt(node.ino), true);
          headerView.setUint32(16, name.length, true);
          headerView.setUint8(20, node.type === "dir" ? FILETYPE.DIRECTORY : FILETYPE.REGULAR_FILE);
          const record = new Uint8Array(24 + name.length);
          record.set(header);
          record.set(name, 24);
          const room = Math.min(record.length, bufLen - used);
          host.bytes().set(record.subarray(0, room), buf + used);
          used += room;
        }
        view.setUint32(usedPtr, used, true);
        return ERRNO.SUCCESS;
      },

      path_filestat_get(fd, _flags, pathPtr, pathLen, ptr) {
        const path = host.resolve(fd, pathPtr, pathLen);
        if (path === null) return ERRNO.BADF;
        const node = host.fs.nodes.get(path);
        if (!node) return ERRNO.NOENT;
        host.writeFilestat(ptr, node);
        return ERRNO.SUCCESS;
      },

      path_create_directory(fd, pathPtr, pathLen) {
        const path = host.resolve(fd, pathPtr, pathLen);
        if (path === null) return ERRNO.BADF;
        if (host.fs.nodes.has(path)) return ERRNO.EXIST;
        const parentNode = host.fs.nodes.get(MemoryFileSystem.parent(path));
        if (!parentNode) return ERRNO.NOENT;
        if (parentNode.type !== "dir") return ERRNO.NOTDIR;
        host.fs.mkdirs(path);
        return ERRNO.SUCCESS;
      },

      path_unlink_file(fd, pathPtr, pathLen) {
        const path = host.resolve(fd, pathPtr, pathLen);
        if (path === null) return ERRNO.BADF;
        const node = host.fs.nodes.get(path);
        if (!node) return ERRNO.NOENT;
        if (node.type === "dir") return ERRNO.ISDIR;
        host.fs.deleteNode(path);
        return ERRNO.SUCCESS;
      },

      path_remove_directory(fd, pathPtr, pathLen) {
        const path = host.resolve(fd, pathPtr, pathLen);
        if (path === null) return ERRNO.BADF;
        if (path === "/") return ERRNO.INVAL;
        const node = host.fs.nodes.get(path);
        if (!node) return ERRNO.NOENT;
        if (node.type !== "dir") return ERRNO.NOTDIR;
        return host.fs.deleteNode(path) ? ERRNO.SUCCESS : ERRNO.NOTEMPTY;
      },

      path_rename(oldFd, oldPathPtr, oldPathLen, newFd, newPathPtr, newPathLen) {
        const oldPath = host.resolve(oldFd, oldPathPtr, oldPathLen);
        const newPath = host.resolve(newFd, newPathPtr, newPathLen);
        if (oldPath === null || newPath === null) return ERRNO.BADF;
        const errno = host.fs.renameNode(oldPath, newPath);
        if (errno !== ERRNO.SUCCESS) return errno;
        if (oldPath !== newPath) {
          const oldPrefix = oldPath + "/";
          for (const entry of host.fds.values()) {
            if ((entry.kind === "dir" || entry.kind === "file") && typeof entry.path === "string") {
              if (entry.path === oldPath || entry.path.startsWith(oldPrefix)) {
                const moved = newPath + entry.path.slice(oldPath.length);
                if (host.fs.nodes.get(moved) === entry.node) entry.path = moved;
              }
            }
          }
        }
        return ERRNO.SUCCESS;
      },

      path_open(fd, _dirflags, pathPtr, pathLen, oflags, _rightsBase, _rightsInheriting, fdflags, fdPtr) {
        const path = host.resolve(fd, pathPtr, pathLen);
        if (path === null) return ERRNO.BADF;
        // wasi-libc represents a live descriptor as a nonnegative int.
        while (host.fds.has(host.nextFd)) host.nextFd++;
        if (host.nextFd > 0x7fffffff) return ERRNO.MFILE;
        let node = host.fs.nodes.get(path);
        if (node && (oflags & OFLAGS.EXCL) && (oflags & OFLAGS.CREAT)) return ERRNO.EXIST;
        if (!node) {
          if (!(oflags & OFLAGS.CREAT)) return ERRNO.NOENT;
          const parentNode = host.fs.nodes.get(MemoryFileSystem.parent(path));
          if (!parentNode) return ERRNO.NOENT;
          if (parentNode.type !== "dir") return ERRNO.NOTDIR;
          node = host.fs.writeFile(path, new Uint8Array(0));
        }
        if ((oflags & OFLAGS.DIRECTORY) && node.type !== "dir") return ERRNO.NOTDIR;
        if (node.type === "file" && (oflags & OFLAGS.TRUNC)) {
          node.mtimeNs = host.fs.nextTickNs();
          node.data = new Uint8Array(0);
          node.size = 0;
        }
        const newFd = host.nextFd++;
        host.fds.set(newFd, node.type === "dir"
          ? { kind: "dir", path, node }
          : { kind: "file", path, node, pos: 0, append: (fdflags & FDFLAGS_APPEND) !== 0 });
        host.view().setUint32(fdPtr >>> 0, newFd, true);
        return ERRNO.SUCCESS;
      },
    };
  }

  fillMissingImports(module) {
    for (const entry of WebAssembly.Module.imports(module)) {
      if (entry.module === "wasi_snapshot_preview1" && !(entry.name in this.imports.wasi_snapshot_preview1)) {
        this.imports.wasi_snapshot_preview1[entry.name] = () => ERRNO.NOSYS;
      }
    }
  }

  // Instantiates and runs a WASI command module; returns its exit code.
  async run(module) {
    this.fillMissingImports(module);
    const instance = await WebAssembly.instantiate(module, this.imports);
    this.memory = instance.exports.memory;
    try {
      instance.exports._start();
      return 0;
    } catch (error) {
      if (error instanceof ProcessExit) return error.code;
      throw error;
    }
  }

  // Instantiates and initializes a WASI reactor module (`-Dwithout_main`),
  // returning helpers to snapshot and restore WebAssembly linear memory across
  // incremental edits.
  async instantiateReactor(module) {
    this.fillMissingImports(module);
    // Compile once. Each full pass owns a new heap, stack and collector.
    // Only the live instance and explicitly held checkpoints can own pages.
    const createInstance = () => {
      const current = new WebAssembly.Instance(module, this.imports);
      this.memory = current.exports.memory;
      current.exports._initialize();
      return current;
    };
    let instance = createInstance();
    const checkpoints = new WeakMap();
    const descriptors = [0, 1, 2, 3].map(fd => this.fds.get(fd));
    const requireQuiescence = () => {
      if (this.memory !== instance.exports.memory || this.fds.size !== 4 ||
          descriptors.some((item, fd) => !item || this.fds.get(fd) !== item) ||
          descriptors[3].node !== this.fs.nodes.get("/") || descriptors[3].path !== "/") {
        throw new Error("checkpoint requires the original reactor descriptors");
      }
    };
    // Copying bytes back cannot shrink memory.size. Leave the old
    // instance behind between calls, before allocating the next graph.
    const check = () => {
      requireQuiescence();
      if (!instance.exports.crystal_frontend_try_warm) return instance.exports.crystal_frontend_check();
      const decision = instance.exports.crystal_frontend_try_warm();
      requireQuiescence();
      if (decision < 0n || decision > 4n + 0xffffffffn) throw new RangeError("invalid frontend decision");
      if (decision === 0n) return 0;
      instance = createInstance();
      if (decision <= 2n) return Number(decision);
      return decision === 3n ? instance.exports.crystal_frontend_check() :
        instance.exports.crystal_frontend_confirm(Number(decision - 4n));
    };
    return {
      get instance() { return instance; },
      check,
      snapshotMemory: () => {
        requireQuiescence();
        const snapshot = new Uint8Array(this.memory.buffer).slice();
        checkpoints.set(snapshot, instance);
        return snapshot;
      },
      restoreMemory: (snapshot) => {
        requireQuiescence();
        const owner = checkpoints.get(snapshot);
        if (!owner) throw new Error("foreign reactor checkpoint");
        instance = owner;
        this.memory = owner.exports.memory;
        restoreLinearMemory(this.memory, snapshot);
      },
    };
  }
}

// Restores `memory` contents to `snapshot`, growing `memory` when needed and
// zeroing any grown tail bytes past `snapshot.byteLength` so rolled-back pages
// never leak dirty bytes into subsequent `sbrk` / Boehm GC allocations.
export function restoreLinearMemory(memory, snapshot) {
  const currentPages = Math.floor(memory.buffer.byteLength / 65536);
  const neededPages = Math.ceil(snapshot.byteLength / 65536);
  if (neededPages > currentPages) {
    memory.grow(neededPages - currentPages);
  }
  const mem = new Uint8Array(memory.buffer);
  mem.set(snapshot, 0);
  if (mem.byteLength > snapshot.byteLength) {
    mem.fill(0, snapshot.byteLength);
  }
}
