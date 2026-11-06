#!/usr/bin/env python3
"""Board over the on-board Ethernet port: the MGMT_LITEETH build (LiteEth
Etherbone, hw/xilinx/rtl/mgmt/eth_mgmt_top.sv), no USB cable, no firmware.
The same commands as board_net.py (the W5500 build).

    board_eb.py info | rm | speed [MB]
    board_eb.py run ELF [--out LOG] [--until TEXT] [--timeout S]
    board_eb.py load ELF | hold | release | socreset
    board_eb.py uart [--out LOG] [--until TEXT] [--timeout S]
    board_eb.py peek ADDR [NWORDS] | poke ADDR WORD...
    board_eb.py swap PARTIAL.bit | swap_sequence DWELL_S PARTIAL.bit...
    board_eb.py icapreg REG

Addresses of peek/poke are MBUS addresses (BRAM_0 0, NNMEM 0x50000, NNCTL
0x60000). Etherbone gives the host the management block's bus directly
(address map in eth_mgmt_top.sv); what the W5500 firmware did on the board
(core hold handshake, ICAP load and STAT readback, UART buffering) is done here.

Etherbone writes are not acknowledged. MBUS writes go one record (up to 255
words) at a time, each followed by a read in its own packet: the core takes
packets in order, so the read's reply means the writes are done, and the next
record finds the core idle. Never put writes and reads in one record: LiteEth
mishandles such a record and the management port hangs until the FPGA is
reprogrammed (hw/xilinx/liteeth/sim/tb_eth_mgmt.sv).
"""
import argparse
import os
import struct
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from eth_bringup import Etherbone, EbError, MAX_WORDS          # noqa: E402
from board_net import MgmtError, bit_payload, elf_load_segments  # noqa: E402

HOST = "192.168.50.20"
PORT = 1234
CLK_HZ = 50_000_000

SYS, UART, ICAP = 0x1000_0000, 0x1000_0200, 0x1000_0300
ICAPWIN, SINK, MBUS = 0x1000_1000, 0x1000_2000, 0x8000_0000
SYS_ID, SYS_CTRL, SYS_STATUS, SYS_SCRATCH = SYS + 0x00, SYS + 0x04, SYS + 0x08, SYS + 0x0C
SYS_CYCLE, SYS_BUILD, SYS_SINK_N, SYS_SINK_SUM = SYS + 0x10, SYS + 0x14, SYS + 0x18, SYS + 0x1C
UART_RX, UART_STATUS = UART + 0x04, UART + 0x0C
ICAP_CTRL, ICAP_COUNT = ICAP + 0x04, ICAP + 0x0C
ICAP_REC = lambda i: ICAP + 0x20 + 4 * i      # noqa: E731

ID_MGEB = 0x4D474542
CTRL_CORE_HOLD, CTRL_DECOUPLE, CTRL_SOC_RESET = 1, 2, 4
STATUS_CORE_HELD, STATUS_MBUS_ERR = 1 << 3, 1 << 8
ICAP_CTRL_RDWRB, ICAP_CTRL_CSIB = 1, 2
NNCTL = 0x60000


class Board:
    def __init__(self, host, timeout=0.25):
        self.eb = Etherbone(host, PORT, timeout)

    def rd(self, addr):
        return self.eb.read([addr], retries=8)[0]

    def wr(self, addr, *words):
        self.eb.write(addr, list(words))

    def stream(self, window, words, counter, done=0, every=32):
        """Words into a write window (ICAP, SINK): every record starts at the
        window's base (Etherbone.write would move on past the window). Every
        `every` records the window's counter register is read: its reply comes
        after those records, so at most `every` records are in flight, and a
        lost one shows at once (counter != done + words so far)."""
        for i in range(0, len(words), MAX_WORDS):
            self.eb.write(window, words[i:i + MAX_WORDS])
            sent = min(i + MAX_WORDS, len(words))
            if (i // MAX_WORDS) % every == every - 1 or sent == len(words):
                n = self.rd(counter)
                if n != done + sent:
                    raise MgmtError("%d of %d words arrived (packets lost)" % (n - done, sent))

    # MBUS
    def mbus_write(self, addr, data):
        data += b"\0" * (-len(data) % 4)
        words = list(struct.unpack("<%dI" % (len(data) // 4), data))
        for i in range(0, len(words), MAX_WORDS):
            self.eb.write(MBUS + addr + 4 * i, words[i:i + MAX_WORDS])
            status = self.rd(SYS_STATUS)            # done before the next record
            if status & STATUS_MBUS_ERR:
                self.wr(SYS_STATUS, STATUS_MBUS_ERR)
                raise MgmtError("MBUS error writing %#x" % (addr + 4 * i))

    def mbus_read(self, addr, n):
        nw = (n + 3) // 4
        words = self.eb.read([MBUS + addr + 4 * i for i in range(nw)], retries=8)
        if self.rd(SYS_STATUS) & STATUS_MBUS_ERR:
            self.wr(SYS_STATUS, STATUS_MBUS_ERR)
            raise MgmtError("MBUS error reading %#x" % addr)
        return struct.pack("<%dI" % nw, *words)

    def peek(self, addr):
        return struct.unpack("<I", self.mbus_read(addr, 4))[0]

    def poke(self, addr, value):
        self.mbus_write(addr, struct.pack("<I", value & 0xFFFFFFFF))

    # Control
    def ctrl(self, value=None):
        old = self.rd(SYS_CTRL)
        if value is not None:
            self.wr(SYS_CTRL, value)
        return old

    def hold(self, on):
        cur = self.rd(SYS_CTRL)
        self.wr(SYS_CTRL, (cur | CTRL_CORE_HOLD) if on else (cur & ~CTRL_CORE_HOLD))
        if on:                              # the core quiesces, then is held in reset
            t0 = time.time()
            while not self.rd(SYS_STATUS) & STATUS_CORE_HELD:
                if time.time() - t0 > 0.1:
                    raise MgmtError("core did not quiesce (STATUS %#x)" % self.rd(SYS_STATUS))

    def soc_reset(self):
        cur = self.rd(SYS_CTRL) & ~CTRL_SOC_RESET
        self.wr(SYS_CTRL, cur | CTRL_SOC_RESET | CTRL_CORE_HOLD)
        time.sleep(0.001)
        self.wr(SYS_CTRL, cur | CTRL_CORE_HOLD)
        time.sleep(0.001)
        self.rd(SYS_CTRL)

    # ICAP
    def icap_read_reg(self, reg):
        """A configuration register through the ICAP (sw/mgmt/main.c's
        icap_read_reg): sync, type-1 read, NOOPs, switch to read, the word
        from the recorder, switch back, desync."""
        self.wr(ICAP_CTRL, ICAP_CTRL_CSIB)
        self.eb.write(ICAPWIN, [0xFFFFFFFF, 0xAA995566, 0x20000000,
                                0x28000001 | ((reg & 0x1F) << 13), 0x20000000, 0x20000000])
        self.wr(ICAP_CTRL, ICAP_CTRL_CSIB | ICAP_CTRL_RDWRB)
        self.wr(ICAP_CTRL, ICAP_CTRL_RDWRB)
        v = self.rd(ICAP_REC(3))
        self.wr(ICAP_CTRL, ICAP_CTRL_CSIB | ICAP_CTRL_RDWRB)
        self.wr(ICAP_CTRL, ICAP_CTRL_CSIB)
        self.eb.write(ICAPWIN, [0x30008001, 0x0000000D, 0x20000000, 0x20000000])
        self.rd(ICAP_CTRL)
        return v

    def icap(self, bitstream, decouple=True):
        """Stream configuration data (sync and all) into the ICAP, decoupled
        around it. Returns (seconds, words, STAT)."""
        if len(bitstream) % 4:
            raise MgmtError("bitstream length %d is not whole words" % len(bitstream))
        words = list(struct.unpack(">%dI" % (len(bitstream) // 4), bitstream))
        ctrl = self.rd(SYS_CTRL)
        if decouple:
            self.wr(SYS_CTRL, ctrl | CTRL_DECOUPLE)
        self.wr(ICAP_CTRL, ICAP_CTRL_CSIB)
        self.wr(ICAP_COUNT, 0)
        t0 = time.perf_counter()
        err = None
        try:
            self.stream(ICAPWIN, words, ICAP_COUNT)
        except MgmtError as e:
            err = e
        secs = time.perf_counter() - t0
        count = self.rd(ICAP_COUNT)
        stat = self.icap_read_reg(0x07)
        if decouple:
            self.wr(SYS_CTRL, ctrl)
        if err:
            raise MgmtError("ICAP: %s; RP not loaded (still decoupled? CTRL %#x), STAT %08x"
                            % (err, self.rd(SYS_CTRL), stat))
        return secs, count, stat

    def rm_id(self):
        """INFO 1 (RM_ID) through NNCTL: ARG_A = 1, then issue op 0."""
        self.poke(NNCTL + 0x000, 1)
        return self.peek(NNCTL + 0x100)

    # UART
    def uart_read(self):
        n = self.rd(UART_STATUS) & 0x3FF
        out = bytearray()
        while n:
            k = min(n, MAX_WORDS)
            for v in self.eb.read([UART_RX] * k, retries=1):
                if v >> 31:
                    out.append(v & 0xFF)
            n -= k
        return bytes(out)


class UartLog:
    """The UART tap, polled, split into lines, logged with the host time."""

    def __init__(self, board, out=None):
        self.b = board
        self.f = open(out, "a") if out else None
        self.partial = b""

    def poll(self):
        data = self.b.uart_read()
        if not data:
            time.sleep(0.02)
            return []
        self.partial += data.replace(b"\r", b"")
        *lines, self.partial = self.partial.split(b"\n")
        out = []
        for raw in lines:
            line = raw.decode("utf-8", "replace")
            print(line, flush=True)
            if self.f:
                self.f.write("%d %s\n" % (int(time.time() * 1000), line))
                self.f.flush()
            out.append(line)
        return out

    def close(self):
        if self.partial:
            print(self.partial.decode("utf-8", "replace"), flush=True)
        if self.f:
            self.f.close()


def load(b, elf):
    segs, syms = elf_load_segments(elf)
    b.hold(True)
    t0 = time.time()
    total = 0
    for addr, data in segs:
        b.mbus_write(addr, data)
        if b.mbus_read(addr, len(data))[:len(data)] != data:
            raise MgmtError("%s: read-back mismatch at %#x" % (elf, addr))
        total += len(data)
    if "_exit_code" in syms:
        b.poke(syms["_exit_code"], 0xFFFFFFFF)
    dt = time.time() - t0
    print("[EB] loaded %s: %d bytes in %.0f ms, %.2f MB/s (verified)" %
          (elf, total, dt * 1000, 2 * total / dt / 1e6), file=sys.stderr)
    return syms


def cmd_run(b, a):
    syms = load(b, a.elf)
    b.uart_read()                               # what the previous program left
    u = UartLog(b, a.out)
    b.hold(False)
    t0 = time.time()
    status = None
    try:
        while time.time() - t0 < a.timeout:
            lines = u.poll()
            if a.until and any(a.until in l for l in lines):
                status = 0
            if "_exit_code" in syms:
                code = b.peek(syms["_exit_code"])
                if code != 0xFFFFFFFF:
                    for _ in range(10):         # the last lines at 9600 baud
                        u.poll()
                    status = code
                    print("[EB] exit %d after %.1f s" % (code, time.time() - t0), file=sys.stderr)
                    break
            if status is not None and a.until:
                for _ in range(10):
                    u.poll()
                break
        else:
            print("[EB] timeout after %d s" % a.timeout, file=sys.stderr)
    finally:
        u.close()
    return 2 if status is None else (0 if status == 0 else 1)


def cmd_uart(b, a):
    u = UartLog(b, a.out)
    t0 = time.time()
    try:
        while time.time() - t0 < a.timeout:
            if any(a.until in l for l in u.poll()) and a.until:
                return 0
    except KeyboardInterrupt:
        pass
    finally:
        u.close()
    return 0 if not a.until else 2


def swap(b, path):
    data = bit_payload(path)
    secs, words, stat = b.icap(data)
    return len(data), secs, words, stat, b.rm_id()


def cmd_swap_sequence(b, a):
    name = lambda p: p.split("/")[-1]           # noqa: E731
    print("[SWAP] %d start ICAP over Etherbone, dwell %s s" % (int(time.time() * 1000), a.dwell), flush=True)
    for p in a.partials:
        t1 = int(time.time() * 1000)
        print("[SWAP] %d decouple %s" % (t1, name(p)), flush=True)
        n, secs, words, stat, rm = swap(b, p)
        t3 = int(time.time() * 1000)
        print("[SWAP] %d programmed %s %d bytes icap %.0f ms STAT %08x RM_ID %08x" %
              (t3, name(p), n, secs * 1000, stat, rm), flush=True)
        print("[SWAP] %d recoupled %s decoupled for %d ms" % (t3, name(p), t3 - t1), flush=True)
        time.sleep(float(a.dwell))
    print("[SWAP] %d end" % int(time.time() * 1000), flush=True)
    return 0


def cmd_speed(b, a):
    n = int(a.mb * 1e6) // 4
    words = [(0x9E3779B9 * (i + 1)) & 0xFFFFFFFF for i in range(n)]
    b.wr(SYS_SINK_N, 0)
    t0 = time.perf_counter()
    b.stream(SINK, words, SYS_SINK_N)
    dt = time.perf_counter() - t0
    ssum = b.rd(SYS_SINK_SUM)
    ok = ssum == sum(words) & 0xFFFFFFFF
    print("%d bytes into the SINK window: %s, %.2f MB/s" % (4 * n, "sum ok" if ok else "SUM WRONG",
                                                            4 * n / dt / 1e6))
    return 0 if ok else 1


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--host", default=os.environ.get("BOARD_EB_HOST", HOST))
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("info")
    for c in ("uart", "run"):
        p = sub.add_parser(c)
        if c == "run":
            p.add_argument("elf")
        p.add_argument("--out")
        p.add_argument("--until", default="")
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
    sub.add_parser("icapreg").add_argument("reg", type=lambda s: int(s, 0))
    sub.add_parser("speed").add_argument("mb", type=float, nargs="?", default=4)
    a = ap.parse_args()

    b = Board(a.host)
    try:
        if a.cmd == "info":
            ident, build, ctrl, status, cnt, ust = b.eb.read(
                [SYS_ID, SYS_BUILD, SYS_CTRL, SYS_STATUS, ICAP_COUNT, UART_STATUS], retries=8)
            print("ID %08x%s build %08x CTRL %#x STATUS %#x ICAP words %d UART backlog %d%s" %
                  (ident, "" if ident == ID_MGEB else " (not MGEB: not the MGMT_LITEETH build?)",
                   build, ctrl, status, cnt, ust & 0x3FF, " (RX overflow)" if ust >> 31 else ""))
            return 0 if ident == ID_MGEB else 1
        elif a.cmd == "run":
            return cmd_run(b, a)
        elif a.cmd == "uart":
            return cmd_uart(b, a)
        elif a.cmd == "load":
            load(b, a.elf)
            b.hold(False)
        elif a.cmd in ("hold", "release"):
            b.hold(a.cmd == "hold")
        elif a.cmd == "socreset":
            b.soc_reset()
            print("SoC reset; core held (board_eb.py release, or run/load)")
        elif a.cmd == "peek":
            addr = int(a.addr, 0)
            d = b.mbus_read(addr, 4 * int(a.n, 0))
            for k in range(0, len(d), 4):
                print("%08x: %08x" % (addr + k, struct.unpack_from("<I", d, k)[0]))
        elif a.cmd == "poke":
            b.mbus_write(int(a.addr, 0), b"".join(struct.pack("<I", int(w, 0) & 0xFFFFFFFF) for w in a.words))
        elif a.cmd == "swap":
            n, secs, words, stat, rm = swap(b, a.partial)
            print("ICAP %d bytes (%d words) in %.0f ms (%.2f MB/s), STAT %08x, RM_ID %08x" %
                  (n, words, secs * 1000, n / secs / 1e6, stat, rm))
        elif a.cmd == "swap_sequence":
            return cmd_swap_sequence(b, a)
        elif a.cmd == "rm":
            print("RM_ID %08x" % b.rm_id())
        elif a.cmd == "icapreg":
            print("%08x" % b.icap_read_reg(a.reg))
        elif a.cmd == "speed":
            return cmd_speed(b, a)
    except (EbError, MgmtError) as e:
        print("error: %s" % e, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
