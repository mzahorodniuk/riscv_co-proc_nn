#!/usr/bin/env python3
"""Manage the Nexys over Ethernet through the management controller (step 16:
hw/xilinx/rtl/mgmt, firmware sw/mgmt), without the USB-JTAG cable.

    netboard.py info
    netboard.py uart [--out LOG] [--until TEXT] [--timeout S]
    netboard.py run ELF [--out LOG] [--until TEXT] [--timeout S]
    netboard.py load ELF                  core held in reset while loading, then released
    netboard.py hold | release            core reset (quiesced first: no bus transaction is cut)
    netboard.py socreset                  reset the whole SoC but the controller (recovers a
                                          stuck bus without the USB cable); core held after
    netboard.py peek ADDR [NWORDS]
    netboard.py poke ADDR WORD...
    netboard.py swap PARTIAL.bit          ICAP load, decoupled around it; prints RM_ID
    netboard.py swap_sequence DWELL_S PARTIAL.bit...   like swap_sequence.tcl
    netboard.py rm                        RM_ID through NNCTL
    netboard.py spi DIV SAMP | spitest DIV SAMP [N]
    netboard.py speed [MB]                TCP into the controller (sink), MB/s

Addresses are MBUS addresses (BRAM_0 at 0, NNMEM 0x50000, NNCTL 0x60000).
UART logs have one "<epoch ms> <line>" per line, as uart_log.py writes them.
`run` loads the ELF with the core held in reset, connects the UART, releases
the core and follows the output until the program writes _exit_code (startup.s)
or a line contains --until. It exits with the program's status.
"""
import argparse
import socket
import struct
import sys
import time

HOST = "192.168.50.10"
PORT_CTL = 5000
PORT_UART = 5001

OP_INFO, OP_MEM_WR, OP_MEM_RD, OP_CTRL, OP_STATUS, OP_ICAP = 1, 2, 3, 4, 5, 6
OP_SPI_CFG, OP_ECHO, OP_SINK, OP_ICAP_REG, OP_SPI_TEST = 7, 8, 9, 10, 11
STATUS_NAMES = {0: "ok", 1: "bad op", 2: "bad length", 3: "MBUS error", 4: "aborted", 5: "rejected"}

CTRL_CORE_HOLD, CTRL_DECOUPLE, CTRL_SOC_RESET = 1, 2, 4
NNCTL = 0x60000
CLK_HZ = 50_000_000


class MgmtError(Exception):
    pass


def connect(host, port, timeout):
    """A TCP connection to the board. Retried for a few seconds: after a
    connection closes, the controller listens on its port again within ~10 ms,
    and connects in that window are refused."""
    t0 = time.time()
    while True:
        try:
            return socket.create_connection((host, port), timeout=timeout)
        except (ConnectionRefusedError, socket.timeout) as e:
            if time.time() - t0 > 5:
                raise MgmtError("%s:%d: %s" % (host, port, e))
            time.sleep(0.05)


class Mgmt:
    """The control connection (TCP 5000)."""

    def __init__(self, host=HOST, timeout=20.0):
        self.s = connect(host, PORT_CTL, timeout)
        self.s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)

    def close(self):
        self.s.close()

    def _recv(self, n):
        b = bytearray()
        while len(b) < n:
            chunk = self.s.recv(n - len(b))
            if not chunk:
                raise MgmtError("connection closed by the board")
            b += chunk
        return bytes(b)

    def request(self, op, arg=0, payload=b"", length=None, check=True):
        length = len(payload) if length is None else length
        self.s.sendall(struct.pack("<III", op, arg & 0xffffffff, length) + payload)
        status, value, n = struct.unpack("<III", self._recv(12))
        data = self._recv(n) if n else b""
        if check and status != 0:
            raise MgmtError("op %d: %s (value %#x)" % (op, STATUS_NAMES.get(status, status), value))
        return status, value, data

    def info(self):
        _, ident, d = self.request(OP_INFO)
        keys = ("fw", "build", "spi", "ctrl", "status", "icap_words", "uart_backlog", "clk_hz")
        return ident, dict(zip(keys, struct.unpack("<8I", d)))

    def ctrl(self, value=None):
        """Set CTRL (or re-write it unchanged); returns the previous value."""
        if value is None:
            value = self.info()[1]["ctrl"]
        return self.request(OP_CTRL, value)[1]

    def set_bits(self, bits, on):
        cur = self.info()[1]["ctrl"]
        self.request(OP_CTRL, (cur | bits) if on else (cur & ~bits))

    def write(self, addr, data):
        if len(data) % 4:
            data += b"\0" * (4 - len(data) % 4)
        for off in range(0, len(data), 1 << 20):
            self.request(OP_MEM_WR, addr + off, data[off:off + (1 << 20)])

    def read(self, addr, n):
        n = (n + 3) & ~3
        return self.request(OP_MEM_RD, addr, length=n)[2]

    def peek(self, addr):
        return struct.unpack("<I", self.read(addr, 4))[0]

    def poke(self, addr, value):
        self.write(addr, struct.pack("<I", value & 0xffffffff))

    def icap(self, bitstream, decouple=True):
        """Stream a configuration bitstream (sync and all) into the ICAP.
        Returns (seconds, words, STAT)."""
        _, cycles, d = self.request(OP_ICAP, 1 if decouple else 0, bitstream)
        words, stat = struct.unpack("<II", d)
        return cycles / CLK_HZ, words, stat

    def rm_id(self):
        """INFO 1 (RM_ID) through NNCTL: ARG_A = 1, then issue op 0."""
        self.poke(NNCTL + 0x000, 1)
        return self.peek(NNCTL + 0x100)


def bit_payload(path):
    """The configuration data of a .bit file: everything after its header
    (the 'e' field), from the dummy words and the sync word on."""
    b = open(path, "rb").read()
    i = 2 + struct.unpack(">H", b[:2])[0]      # field 1
    i += 2                                     # 0x0001
    while True:
        key = b[i:i + 1]
        if key == b"e":
            n = struct.unpack(">I", b[i + 1:i + 5])[0]
            data = b[i + 5:i + 5 + n]
            if len(data) != n or b"\xaa\x99\x55\x66" not in data[:256]:
                raise MgmtError("%s: no configuration data after the header" % path)
            return data
        if key not in (b"a", b"b", b"c", b"d"):
            raise MgmtError("%s: not a .bit file" % path)
        i += 3 + struct.unpack(">H", b[i + 1:i + 3])[0]


def elf_load_segments(path):
    """PT_LOAD segments of a 32-bit little-endian ELF: [(paddr, bytes)], with
    the memsz tail zero-filled; and the symbol table {name: value}."""
    b = open(path, "rb").read()
    if b[:4] != b"\x7fELF" or b[4] != 1 or b[5] != 1:
        raise MgmtError("%s: not a 32-bit little-endian ELF" % path)
    (e_phoff, e_shoff) = struct.unpack_from("<II", b, 0x1c)
    (e_phentsize, e_phnum, e_shentsize, e_shnum) = struct.unpack_from("<HHHH", b, 0x2a)
    segs = []
    for k in range(e_phnum):
        p_type, p_off, _, p_paddr, p_filesz, p_memsz = struct.unpack_from("<IIIIII", b, e_phoff + k * e_phentsize)
        if p_type == 1 and p_memsz:
            segs.append((p_paddr, b[p_off:p_off + p_filesz] + b"\0" * (p_memsz - p_filesz)))
    syms = {}
    sh = [struct.unpack_from("<IIIIIIIIII", b, e_shoff + k * e_shentsize) for k in range(e_shnum)]
    for s in sh:
        if s[1] == 2:                          # SHT_SYMTAB
            strtab = sh[s[6]]
            for off in range(s[4], s[4] + s[5], 16):
                name, value = struct.unpack_from("<II", b, off)
                end = b.index(b"\0", strtab[4] + name)
                syms[b[strtab[4] + name:end].decode()] = value
    return segs, syms


class UartLog:
    """The UART connection (TCP 5001), split into lines, logged with the host time."""

    def __init__(self, host=HOST, out=None):
        self.s = connect(host, PORT_UART, 5.0)
        self.s.settimeout(0.2)
        self.f = open(out, "a") if out else None
        self.partial = b""

    def poll(self):
        """New complete lines (without line endings)."""
        try:
            data = self.s.recv(4096)
        except socket.timeout:
            return []
        if not data:
            raise MgmtError("UART connection closed by the board")
        self.partial += data.replace(b"\r", b"")
        *lines, self.partial = self.partial.split(b"\n")
        out = []
        for raw in lines:
            line = raw.decode("utf-8", "replace")
            stamp = int(time.time() * 1000)
            print(line, flush=True)
            if self.f:
                self.f.write("%d %s\n" % (stamp, line))
                self.f.flush()
            out.append(line)
        return out

    def close(self):
        if self.partial:
            print(self.partial.decode("utf-8", "replace"), flush=True)
        self.s.close()
        if self.f:
            self.f.close()


def load(m, elf):
    segs, syms = elf_load_segments(elf)
    m.set_bits(CTRL_CORE_HOLD, True)
    t0 = time.time()
    total = 0
    for addr, data in segs:
        m.write(addr, data)
        if m.read(addr, len(data))[:len(data)] != data + b"\0" * (-len(data) % 4):
            raise MgmtError("%s: read-back mismatch at %#x" % (elf, addr))
        total += len(data)
    if "_exit_code" in syms:
        m.poke(syms["_exit_code"], 0xffffffff)
    print("[NET] loaded %s: %d bytes in %.0f ms (verified)" % (elf, total, (time.time() - t0) * 1000), file=sys.stderr)
    return syms


def cmd_run(m, a):
    syms = load(m, a.elf)
    u = UartLog(a.host, a.out)
    m.set_bits(CTRL_CORE_HOLD, False)
    t0 = time.time()
    status = None
    try:
        while time.time() - t0 < a.timeout:
            lines = u.poll()
            if a.until and any(a.until in l for l in lines):
                status = 0
            if "_exit_code" in syms:
                code = m.peek(syms["_exit_code"])
                if code != 0xffffffff:
                    for _ in range(5):          # the last lines at 9600 baud
                        u.poll()
                    status = code
                    print("[NET] exit %d after %.1f s" % (code, time.time() - t0), file=sys.stderr)
                    break
            if status is not None and a.until:
                for _ in range(5):
                    u.poll()
                break
        else:
            print("[NET] timeout after %d s" % a.timeout, file=sys.stderr)
    finally:
        u.close()
    return 2 if status is None else (0 if status == 0 else 1)


def cmd_uart(a):
    u = UartLog(a.host, a.out)
    t0 = time.time()
    try:
        while time.time() - t0 < a.timeout:
            if a.until and any(a.until in l for l in u.poll()):
                return 0
            if not a.until:
                u.poll()
    except KeyboardInterrupt:
        pass
    finally:
        u.close()
    return 0 if not a.until else 2


def swap(m, path):
    data = bit_payload(path)
    secs, words, stat = m.icap(data)
    rm = m.rm_id()
    return len(data), secs, words, stat, rm


def cmd_swap_sequence(m, a):
    name = lambda p: p.split("/")[-1]
    print("[SWAP] %d start ICAP over Ethernet, dwell %s s" % (int(time.time() * 1000), a.dwell), flush=True)
    for p in a.partials:
        t1 = int(time.time() * 1000)
        print("[SWAP] %d decouple %s" % (t1, name(p)), flush=True)
        n, secs, words, stat, rm = swap(m, p)
        t3 = int(time.time() * 1000)
        print("[SWAP] %d programmed %s %d bytes icap %.0f ms STAT %08x RM_ID %08x" %
              (t3, name(p), n, secs * 1000, stat, rm), flush=True)
        print("[SWAP] %d recoupled %s decoupled for %d ms" % (t3, name(p), t3 - t1), flush=True)
        time.sleep(float(a.dwell))
    print("[SWAP] %d end" % int(time.time() * 1000), flush=True)
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--host", default=HOST)
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("info")
    for c in ("uart", "run"):
        p = sub.add_parser(c)
        if c == "run":
            p.add_argument("elf")
        p.add_argument("--out")
        p.add_argument("--until", default="" if c == "uart" else "")
        p.add_argument("--timeout", type=float, default=600 if c == "uart" else 300)
    sub.add_parser("load").add_argument("elf")
    sub.add_parser("hold")
    sub.add_parser("socreset")
    sub.add_parser("release")
    p = sub.add_parser("peek"); p.add_argument("addr"); p.add_argument("n", nargs="?", default="1")
    p = sub.add_parser("poke"); p.add_argument("addr"); p.add_argument("words", nargs="+")
    sub.add_parser("swap").add_argument("partial")
    p = sub.add_parser("swap_sequence"); p.add_argument("dwell"); p.add_argument("partials", nargs="+")
    sub.add_parser("rm")
    p = sub.add_parser("spi"); p.add_argument("div", type=int); p.add_argument("samp", type=int)
    p = sub.add_parser("spitest"); p.add_argument("div", type=int); p.add_argument("samp", type=int)
    p.add_argument("n", type=int, nargs="?", default=1000)
    sub.add_parser("speed").add_argument("mb", type=float, nargs="?", default=4)
    a = ap.parse_args()

    if a.cmd == "uart":
        return cmd_uart(a)
    m = Mgmt(a.host)
    try:
        if a.cmd == "info":
            ident, d = m.info()
            print("ID %08x fw %d build %08x SPI div %d samp %d CTRL %#x STATUS %#x ICAP words %d UART backlog %d" %
                  (ident, d["fw"], d["build"], d["spi"] & 0xf, (d["spi"] >> 16) & 0x3f, d["ctrl"],
                   d["status"], d["icap_words"], d["uart_backlog"]))
        elif a.cmd == "run":
            return cmd_run(m, a)
        elif a.cmd == "load":
            load(m, a.elf)
            m.set_bits(CTRL_CORE_HOLD, False)
        elif a.cmd in ("hold", "release"):
            m.set_bits(CTRL_CORE_HOLD, a.cmd == "hold")
        elif a.cmd == "socreset":
            m.request(OP_CTRL, CTRL_SOC_RESET | CTRL_CORE_HOLD)
            print("SoC reset; core held (netboard.py release, or run/load)")
        elif a.cmd == "peek":
            addr = int(a.addr, 0)
            d = m.read(addr, 4 * int(a.n, 0))
            for k in range(0, len(d), 4):
                print("%08x: %08x" % (addr + k, struct.unpack_from("<I", d, k)[0]))
        elif a.cmd == "poke":
            m.write(int(a.addr, 0), b"".join(struct.pack("<I", int(w, 0) & 0xffffffff) for w in a.words))
        elif a.cmd == "swap":
            n, secs, words, stat, rm = swap(m, a.partial)
            print("ICAP %d bytes (%d words) in %.0f ms (%.2f MB/s), STAT %08x, RM_ID %08x" %
                  (n, words, secs * 1000, n / secs / 1e6, stat, rm))
        elif a.cmd == "swap_sequence":
            return cmd_swap_sequence(m, a)
        elif a.cmd == "rm":
            print("RM_ID %08x" % m.rm_id())
        elif a.cmd == "spi":
            st, v, _ = m.request(OP_SPI_CFG, a.div | (a.samp << 16), check=False)
            print("SPI div %d samp %d: %s" % (a.div, a.samp, "set" if st == 0 else "refused, %d test errors" % v))
            return 0 if st == 0 else 1
        elif a.cmd == "spitest":
            print("errors %d" % m.request(OP_SPI_TEST, a.div | (a.samp << 16), length=a.n)[1])
        elif a.cmd == "speed":
            n = int(a.mb * 1e6) & ~3
            t0 = time.time()
            _, cycles, _ = m.request(OP_SINK, 0, bytes(n))
            dt = time.time() - t0
            print("%d bytes: host %.2f MB/s, board %.2f MB/s" % (n, n / dt / 1e6, n / (cycles / CLK_HZ) / 1e6))
    finally:
        m.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
