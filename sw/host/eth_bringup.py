#!/usr/bin/env python3
"""LiteEth Etherbone bring-up (hw/xilinx/liteeth): register access and a
transfer-rate test over UDP, standard library only.

    eth_bringup.py id
    eth_bringup.py peek ADDR [NWORDS] | poke ADDR WORD...
    eth_bringup.py scratch N               N write/read-back pairs on SCRATCH
    eth_bringup.py sink BYTES [--repeat N] [--gap-us US]

`sink` clears the counters, sends BYTES (rounded up to whole words) as write
records into the SINK window, then reads back SINK_COUNT and SINK_SUM and
checks them. The rate is given from the host's wall time and from the FPGA's
cycle stamps. The core buffers each record whole before it reaches the bus,
so the stamps (first word to last) span all records but the first, and the
FPGA rate counts the bytes of those. Etherbone writes are not acknowledged: a
lost packet shows up as a wrong COUNT/SUM. On a mismatch the run is repeated
with a larger gap between packets (--gap-us is the starting gap).

Register map: hw/xilinx/liteeth/eth_bringup_regs.sv.
"""
import argparse
import os
import random
import socket
import struct
import sys
import time

HOST = "192.168.50.20"
PORT = 1234
CLK_HZ = 50_000_000

REG_ID, REG_SCRATCH, REG_CYCLE, REG_LED = 0x0000, 0x0004, 0x0008, 0x000C
REG_COUNT, REG_SUM, REG_FIRST, REG_LAST = 0x0010, 0x0014, 0x0018, 0x001C
SINK = 0x1000
MAX_WORDS = 255         # wcount/rcount are 8 bits; LiteEth takes one record per packet

MAGIC = 0x4E6F
# version 1 in the high nibble of byte 2; addr and port size 4 bytes
FLAG_PF, FLAG_PR, FLAG_NR = 0x01, 0x02, 0x04


class EbError(Exception):
    pass


def packet(record):
    return struct.pack(">HBB4x", MAGIC, 0x10, 0x44) + record


def write_record(addr, words):
    assert 0 < len(words) <= MAX_WORDS
    return struct.pack(">BBBBI", 0, 0x0F, len(words), 0, addr) + \
        struct.pack(">%dI" % len(words), *words)


def read_record(addrs, ret_addr=0):
    assert 0 < len(addrs) <= MAX_WORDS
    return struct.pack(">BBBBI", 0, 0x0F, 0, len(addrs), ret_addr) + \
        struct.pack(">%dI" % len(addrs), *addrs)


class Etherbone:
    def __init__(self, host, port, timeout):
        self.addr = (host, port)
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        # A small send buffer: sendto blocks while the NIC drains it, instead
        # of datagrams being dropped silently further down
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 64 << 10)
        self.sock.settimeout(timeout)

    def write(self, addr, words):
        for i in range(0, len(words), MAX_WORDS):
            self.sock.sendto(packet(write_record(addr + 4 * i, words[i:i + MAX_WORDS])), self.addr)

    def read(self, addrs, retries=3):
        out = []
        for i in range(0, len(addrs), MAX_WORDS):
            chunk = addrs[i:i + MAX_WORDS]
            out += self._read_chunk(chunk, retries)
        return out

    def _read_chunk(self, addrs, retries):
        req = packet(read_record(addrs))
        for _ in range(retries):
            self.sock.sendto(req, self.addr)
            try:
                while True:
                    data, src = self.sock.recvfrom(2048)
                    if src[0] == self.addr[0]:
                        break
            except socket.timeout:
                continue
            return self._decode_reply(data, len(addrs))
        raise EbError("%s:%d: no reply to a read of %d words" % (*self.addr, len(addrs)))

    @staticmethod
    def _decode_reply(data, n):
        if len(data) < 16:
            raise EbError("short reply (%d bytes)" % len(data))
        magic, ver, sizes = struct.unpack(">HBB", data[:4])
        if magic != MAGIC:
            raise EbError("bad magic 0x%04x" % magic)
        _, _, wcount, _ = struct.unpack(">BBBB", data[8:12])
        if wcount != n or len(data) < 16 + 4 * n:
            raise EbError("reply with %d words, expected %d" % (wcount, n))
        return list(struct.unpack(">%dI" % n, data[16:16 + 4 * n]))

    def peek(self, addr):
        return self.read([addr])[0]

    def poke(self, addr, val):
        self.write(addr, [val])


def cmd_id(eb, args):
    v = eb.peek(REG_ID)
    s = struct.pack(">I", v).decode("ascii", "replace")
    c0 = eb.peek(REG_CYCLE)
    t0 = time.time()
    time.sleep(0.2)
    c1 = eb.peek(REG_CYCLE)
    t1 = time.time()
    print("ID 0x%08x \"%s\", CYCLE %.2f MHz" % (v, s, ((c1 - c0) & 0xFFFFFFFF) / (t1 - t0) / 1e6))
    return 0 if s == "ETHB" else 1


def cmd_peek(eb, args):
    addrs = [args.addr + 4 * i for i in range(args.n)]
    for a, v in zip(addrs, eb.read(addrs)):
        print("0x%08x: 0x%08x" % (a, v))
    return 0


def cmd_poke(eb, args):
    eb.write(args.addr, args.words)
    return 0


def cmd_scratch(eb, args):
    errors = 0
    t0 = time.time()
    for i in range(args.n):
        v = random.getrandbits(32)
        eb.poke(REG_SCRATCH, v)
        r = eb.peek(REG_SCRATCH)
        if r != v:
            errors += 1
            if errors <= 10:
                print("  %d: wrote 0x%08x, read 0x%08x" % (i, v, r))
    dt = time.time() - t0
    print("scratch: %d pairs, %d errors, %.0f us per pair" % (args.n, errors, dt / args.n * 1e6))
    return 0 if errors == 0 else 1


def sink_once(eb, words, gap_s):
    expect_sum = sum(words) & 0xFFFFFFFF
    eb.poke(REG_COUNT, 0)
    if eb.peek(REG_COUNT) != 0:
        raise EbError("SINK_COUNT did not clear")
    t0 = time.perf_counter()
    for i in range(0, len(words), MAX_WORDS):
        eb.sock.sendto(packet(write_record(SINK, words[i:i + MAX_WORDS])), eb.addr)
        if gap_s:
            t = time.perf_counter() + gap_s
            while time.perf_counter() < t:
                pass
    t_send = time.perf_counter() - t0
    # The read is queued behind the writes, so its reply means all writes landed
    count, ssum, first, last = eb.read([REG_COUNT, REG_SUM, REG_FIRST, REG_LAST])
    t_all = time.perf_counter() - t0
    fpga_s = ((last - first) & 0xFFFFFFFF) / CLK_HZ
    ok = count == len(words) and ssum == expect_sum
    return ok, count, ssum, expect_sum, t_send, t_all, fpga_s


def cmd_sink(eb, args):
    nwords = (args.bytes + 3) // 4
    nbytes = 4 * nwords
    rng = random.Random(1)
    words = [rng.getrandbits(32) for _ in range(nwords)]
    npkt = (nwords + MAX_WORDS - 1) // MAX_WORDS
    print("sink: %d bytes, %d packets of up to %d words" % (nbytes, npkt, MAX_WORDS))
    gap_s = args.gap_us * 1e-6
    fails = 0
    rates = []
    for run in range(args.repeat):
        ok, count, ssum, esum, t_send, t_all, fpga_s = sink_once(eb, words, gap_s)
        host_mb = nbytes / t_all / 1e6
        fpga_mb = (nbytes - 4 * min(nwords, MAX_WORDS)) / fpga_s / 1e6 if fpga_s else 0.0
        print("  run %d: %s  COUNT %d/%d  SUM 0x%08x/0x%08x  host %.2f MB/s (send %.1f ms, all %.1f ms)"
              "  fpga %.2f MB/s  gap %.0f us"
              % (run, "ok  " if ok else "FAIL", count, nwords, ssum, esum, host_mb,
                 t_send * 1e3, t_all * 1e3, fpga_mb, gap_s * 1e6))
        if ok:
            rates.append((host_mb, fpga_mb))
        else:
            fails += 1
            gap_s = max(2 * gap_s, 5e-6)
    if rates:
        print("sink: %d/%d correct; host %.2f MB/s, fpga %.2f MB/s (mean of the correct runs)"
              % (len(rates), args.repeat, sum(r[0] for r in rates) / len(rates),
                 sum(r[1] for r in rates) / len(rates)))
    else:
        print("sink: 0/%d correct" % args.repeat)
    return 0 if fails == 0 else 1


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--host", default=os.environ.get("ETH_BRINGUP_HOST", HOST))
    ap.add_argument("--port", type=int, default=PORT)
    ap.add_argument("--timeout", type=float, default=1.0)
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("id")
    p = sub.add_parser("peek")
    p.add_argument("addr", type=lambda s: int(s, 0))
    p.add_argument("n", type=int, nargs="?", default=1)
    p = sub.add_parser("poke")
    p.add_argument("addr", type=lambda s: int(s, 0))
    p.add_argument("words", type=lambda s: int(s, 0), nargs="+")
    p = sub.add_parser("scratch")
    p.add_argument("n", type=int)
    p = sub.add_parser("sink")
    p.add_argument("bytes", type=int)
    p.add_argument("--repeat", type=int, default=1)
    p.add_argument("--gap-us", type=float, default=0.0)
    args = ap.parse_args()

    eb = Etherbone(args.host, args.port, args.timeout)
    try:
        return {"id": cmd_id, "peek": cmd_peek, "poke": cmd_poke,
                "scratch": cmd_scratch, "sink": cmd_sink}[args.cmd](eb, args)
    except EbError as e:
        print("error: %s" % e, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
