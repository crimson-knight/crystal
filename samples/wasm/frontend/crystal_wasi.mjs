// A WASI preview 1 host for the Crystal frontend (type checker) compiled to
// wasm32-wasi, written from the WASI preview 1 specification
// (https://github.com/WebAssembly/WASI/blob/main/legacy/preview1/docs.md).
//
// It runs in a browser or in Node. The bundle and compiler cache live under
// one preopened directory, "/". Edit with writeFile, deleteNode or renameNode
// so the compiler can tell which reads and directory lookups remain current.

const ERRNO = { SUCCESS: 0, BADF: 8, EXIST: 20, INVAL: 28, ISDIR: 31, MFILE: 33, NOENT: 44, NOTDIR: 54, NOTEMPTY: 55 };
const FILETYPE = { UNKNOWN: 0, CHARACTER_DEVICE: 2, DIRECTORY: 3, REGULAR_FILE: 4 };
const OFLAGS = { CREAT: 1, DIRECTORY: 2, EXCL: 4, TRUNC: 8 };
const FDFLAGS_APPEND = 1;
const RIGHT_FD_WRITE = 1n << 6n;
const TICK_NS = 1000000n;
const MAX_NS = 0xffffffffffffffffn;
const ALL_RIGHTS = 0x1fffffffn;

// WebAssembly passes i64 as a signed BigInt. A WASI filesize or dircookie
// above the last item means EOF. Only narrow values that fit the collection.
function boundedIndex(value, length) {
  const index = BigInt.asUintN(64, value);
  return index < BigInt(length) ? Number(index) : length;
}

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
    this.nodes = new Map([["/", { type: "dir", ino: 1, path: "/", mtimeNs: this.clockNs }]]);
    this.nextIno = 2;
  }

  // Returns a distinct stamp even when a guest sees millisecond precision.
  nextTickNs() {
    if (this.clockNs > MAX_NS - TICK_NS) throw new RangeError("VFS generation exhausted");
    this.clockNs += TICK_NS;
    return this.clockNs;
  }

  // Issues an inode number and timestamp together, before publication.
  allocateInode() {
    if (!Number.isSafeInteger(this.nextIno)) throw new RangeError("VFS inode exhausted");
    const mtimeNs = this.nextTickNs();
    return { ino: this.nextIno++, mtimeNs };
  }

  // Publishes a namespace change at the immediate parent and the root.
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

  // Ensures the directory exists and refuses a file in its path.
  mkdirs(path) {
    path = MemoryFileSystem.normalize(path);
    const existing = this.nodes.get(path);
    if (existing?.type === "file") throw new TypeError("Cannot use a file as a directory");
    if (existing) return existing;
    this.mkdirs(MemoryFileSystem.parent(path));
    const node = { type: "dir", path, ...this.allocateInode() };
    this.nodes.set(path, node);
    this.touchParent(path, node.mtimeNs);
    return node;
  }

  // Copies a Uint8Array or ArrayBuffer and updates open readers in place.
  writeFile(path, bytes) {
    if (!(bytes instanceof Uint8Array || bytes instanceof ArrayBuffer)) {
      throw new TypeError("File bytes are required");
    }
    // A caller retaining the input buffer cannot mutate a stamped file.
    // Constructing a view of an ArrayBuffer alone would share its storage.
    bytes = bytes instanceof Uint8Array ? new Uint8Array(bytes) : new Uint8Array(bytes).slice();
    path = MemoryFileSystem.normalize(path);
    const existing = this.nodes.get(path);
    if (existing?.type === "dir") throw new TypeError("Cannot write a directory as a file");
    if (existing) {
      existing.mtimeNs = this.nextTickNs();
      existing.data = bytes;
      existing.size = bytes.length;
      return existing;
    }
    this.mkdirs(MemoryFileSystem.parent(path));
    const node = { type: "file", path, ...this.allocateInode(), data: bytes, size: bytes.length };
    this.nodes.set(path, node);
    this.touchParent(path, node.mtimeNs);
    return node;
  }

  // Older bundles infer directories from files. Explicit dirs preserve empty wildcard roots.
  loadBundle(bundle) {
    if (!bundle || typeof bundle.files !== "object" || bundle.files === null || Array.isArray(bundle.files) ||
        ![Object.prototype, null].includes(Object.getPrototypeOf(bundle.files))) {
      throw new TypeError("Bundle files must map paths to text");
    }
    const { dirs = [] } = bundle;
    if (!Array.isArray(dirs)) throw new TypeError("Bundle dirs must be an array");
    const validatePath = path => {
      if (typeof path !== "string" || path.includes("\0") || path !== MemoryFileSystem.normalize(path)) {
        throw new TypeError("Bundle paths must be absolute and normalized");
      }
    };

    // Validate implicit parents as well as declared directories against
    // both the incoming files and the live tree before publishing anything.
    const files = Object.entries(bundle.files);
    const newDirs = new Set();
    const requireDirectory = path => {
      while (path !== "/") {
        if (Object.hasOwn(bundle.files, path) || this.nodes.get(path)?.type === "file") {
          throw new TypeError("Cannot use a file as a directory: " + path);
        }
        if (newDirs.has(path) || this.nodes.has(path)) break;
        newDirs.add(path);
        path = MemoryFileSystem.parent(path);
      }
    };
    for (const dir of dirs) {
      validatePath(dir);
      requireDirectory(dir);
    }
    let newFileCount = 0;
    for (const [path, text] of files) {
      validatePath(path);
      if (typeof text !== "string") throw new TypeError("Bundle file must contain text: " + path);
      if (this.nodes.get(path)?.type === "dir") throw new TypeError("Cannot write a directory as a file: " + path);
      if (!this.nodes.has(path)) newFileCount++;
    }
    // Prefer the existing directory's error even if the bundle lists a
    // child of that directory before the conflicting file.
    for (const [path] of files) requireDirectory(MemoryFileSystem.parent(path));
    const additions = newDirs.size + newFileCount;
    if (additions > 0 && additions - 1 > Number.MAX_SAFE_INTEGER - this.nextIno) {
      throw new RangeError("VFS inode exhausted");
    }
    if (this.clockNs + BigInt(newDirs.size + files.length) * TICK_NS > MAX_NS) {
      throw new RangeError("VFS generation exhausted");
    }

    for (const dir of dirs) this.mkdirs(dir);
    const encoder = new TextEncoder();
    let bytes = 0;
    for (const [path, text] of files) {
      const data = encoder.encode(text);
      bytes += data.length;
      this.writeFile(path, data);
    }
    return { files: files.length, bytes };
  }

  // Removes a file or empty directory, returning false if it cannot be removed.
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

  // Moves a file or directory subtree and returns a WASI errno.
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

    const moved = [srcNode];
    if (srcNode.type === "dir") {
      const prefix = oldPath + "/";
      for (const [path, node] of this.nodes) {
        if (path.startsWith(prefix)) moved.push(node);
      }
    }

    // Open descriptors follow the node, including edits made directly by
    // the editor. A replaced node retains its identity after losing its name.
    const generation = this.nextTickNs();
    for (const node of moved) {
      this.nodes.delete(node.path);
      node.path = newPath + node.path.slice(oldPath.length);
      this.nodes.set(node.path, node);
    }

    srcNode.mtimeNs = generation;
    this.touchParent(oldPath, generation);
    this.touchParent(newPath, generation);
    return ERRNO.SUCCESS;
  }

  // Returns an independent copy of the live bytes or null for a missing file.
  readFileBytes(path) {
    const node = this.nodes.get(MemoryFileSystem.normalize(path));
    if (!node || node.type !== "file") return null;
    return node.data.slice(0, node.size);
  }

  // Reads UTF-8 text or returns null for a missing file.
  readFileText(path) {
    const bytes = this.readFileBytes(path);
    return bytes ? new TextDecoder().decode(bytes) : null;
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
      const ptr = view.getUint32(iovs + index * 8, true);
      const len = view.getUint32(iovs + index * 8 + 4, true);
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
        const target = new Uint8Array(host.memory.buffer, ptr, len);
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
        const entry = host.fds.get(fd);
        if (!entry || entry.kind === "stdin") return ERRNO.BADF;
        if (entry.kind === "dir") return ERRNO.ISDIR;
        // Check the result slot before changing file data or sending output.
        const output = new DataView(host.memory.buffer, writtenPtr >>> 0, 4);
        // Check every vector before writing any prefix. A later short span
        // or missing descriptor must leave the file and its cursor intact.
        if ((count >>> 0) > 1) {
          const capacity = host.memory.buffer.byteLength;
          host.readIovs(iovs, count, (ptr, len) => {
            if (ptr + len > capacity) throw new RangeError("WASI write buffer exceeds guest memory");
            return len;
          });
        }
        const total = host.readIovs(iovs, count, (ptr, len) => {
          const chunk = new Uint8Array(host.memory.buffer, ptr, len).slice();
          if (entry.kind === "stdout") host.stdout(chunk);
          else if (entry.kind === "stderr") host.stderr(chunk);
          else if (entry.kind === "file") {
            if (entry.append) entry.pos = entry.node.size;
            host.fileWrite(entry, chunk);
          }
          return len;
        });
        output.setUint32(0, total, true);
        return ERRNO.SUCCESS;
      },

      fd_read(fd, iovs, count, readPtr) {
        const entry = host.fds.get(fd);
        if (!entry) return ERRNO.BADF;
        const output = new DataView(host.memory.buffer, readPtr >>> 0, 4);
        if (entry.kind === "stdin") { output.setUint32(0, 0, true); return ERRNO.SUCCESS; }
        if (entry.kind !== "file") return ERRNO.ISDIR;
        const total = host.fileRead(entry, iovs, count, entry.pos);
        entry.pos += total;
        output.setUint32(0, total, true);
        return ERRNO.SUCCESS;
      },

      fd_pread(fd, iovs, count, offset, readPtr) {
        const entry = host.fds.get(fd);
        if (!entry) return ERRNO.BADF;
        if (entry.kind !== "file") return ERRNO.ISDIR;
        const output = new DataView(host.memory.buffer, readPtr >>> 0, 4);
        const start = boundedIndex(offset, entry.node.size);
        output.setUint32(0, host.fileRead(entry, iovs, count, start), true);
        return ERRNO.SUCCESS;
      },

      fd_seek(fd, offset, whence, newOffsetPtr) {
        newOffsetPtr >>>= 0;
        const entry = host.fds.get(fd);
        if (!entry || entry.kind !== "file") return ERRNO.BADF;
        const base = whence === 0 ? 0 : whence === 1 ? entry.pos : entry.node.size;
        const target = base + Number(offset);
        if (target < 0) return ERRNO.INVAL;
        host.view().setBigUint64(newOffsetPtr, BigInt(target), true);
        entry.pos = target;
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
        const entry = host.fds.get(fd);
        if (!entry || entry.kind !== "dir") return ERRNO.BADF;
        const output = new DataView(host.memory.buffer, usedPtr >>> 0, 4);
        const attached = host.fs.nodes.get(entry.path) === entry.node;
        const names = attached ? [".", "..", ...host.fs.children(entry.path)] : [".", ".."];
        let used = 0;
        for (let index = boundedIndex(cookie, names.length); index < names.length && used < bufLen; index++) {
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
        output.setUint32(0, used, true);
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
        return host.fs.renameNode(oldPath, newPath);
      },

      path_open(fd, _dirflags, pathPtr, pathLen, oflags, rightsBase, _rightsInheriting, fdflags, fdPtr) {
        const path = host.resolve(fd, pathPtr, pathLen);
        if (path === null) return ERRNO.BADF;
        // wasi-libc represents a live descriptor as a nonnegative int.
        let newFd = host.nextFd;
        while (host.fds.has(newFd)) newFd++;
        if (newFd > 0x7fffffff) return ERRNO.MFILE;
        const output = new DataView(host.memory.buffer, fdPtr >>> 0, 4);
        let node = host.fs.nodes.get(path);
        if (node?.type === "dir" && ((oflags & (OFLAGS.CREAT | OFLAGS.TRUNC)) || (rightsBase & RIGHT_FD_WRITE))) {
          return ERRNO.ISDIR;
        }
        if (node && (oflags & OFLAGS.EXCL) && (oflags & OFLAGS.CREAT)) return ERRNO.EXIST;
        if (!node) {
          if (!(oflags & OFLAGS.CREAT)) return ERRNO.NOENT;
          const parentNode = host.fs.nodes.get(MemoryFileSystem.parent(path));
          if (!parentNode) return ERRNO.NOENT;
          if (parentNode.type !== "dir") return ERRNO.NOTDIR;
          if (oflags & OFLAGS.DIRECTORY) return ERRNO.NOTDIR;
          node = host.fs.writeFile(path, new Uint8Array(0));
        } else if ((oflags & OFLAGS.DIRECTORY) && node.type !== "dir") {
          return ERRNO.NOTDIR;
        } else if (node.type === "file" && (oflags & OFLAGS.TRUNC)) {
          node.mtimeNs = host.fs.nextTickNs();
          node.data = new Uint8Array(0);
          node.size = 0;
        }
        host.nextFd = newFd + 1;
        const entry = { kind: node.type, node, get path() { return this.node.path; } };
        if (node.type === "file") {
          entry.pos = 0;
          entry.append = (fdflags & FDFLAGS_APPEND) !== 0;
        }
        host.fds.set(newFd, entry);
        output.setUint32(0, newFd, true);
        return ERRNO.SUCCESS;
      },
    };
  }

  // Instantiates and runs a WASI command module; returns its exit code.
  async run(module) {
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
}
