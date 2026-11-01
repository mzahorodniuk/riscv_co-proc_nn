// Description: Management controller firmware (step 16).
//
//   TCP 5000  control: requests of 12 bytes {op, arg, len} (u32, little
//             endian) plus len bytes; answers {status, value, len} plus len
//             bytes. See OP_* below and sw/host/board_net.py.
//   TCP 5001  the SoC's UART, both ways. Output that arrives while nobody is
//             connected is kept (the last UART_RING bytes) and sent on connect.
//
// With CONSOLE defined (bring-up design) the UART tap is the USB-UART instead
// of the SoC's: the firmware prints its log there, and the SoC bridge is off.

#include <stdint.h>
#include "mgmt.h"
#include "w5500.h"

#ifndef FW_VERSION
#define FW_VERSION 1
#endif

// Network (step 16 plan): point-to-point link to the host's enp2s0
static const uint8_t mac[6]  = { 0x02, 0x00, 0x00, 0x50, 0x00, 0x10 };
static const uint8_t ip[4]   = { 192, 168, 50, 10 };
static const uint8_t mask[4] = { 255, 255, 255, 0 };
static const uint8_t gw[4]   = { 192, 168, 50, 1 };

#define S_CTL       0
#define S_UART      1
#define PORT_CTL    5000
#define PORT_UART   5001

enum {
    OP_INFO     = 1,   // value = ID; data = info block
    OP_MEM_WR   = 2,   // arg = MBUS address, len bytes of words follow
    OP_MEM_RD   = 3,   // arg = MBUS address, len = bytes to read
    OP_CTRL     = 4,   // arg = new CTRL (core hold, decouple, SoC reset: a
                       // 1 ms pulse); value = old. A
                       // hold answers once the core is quiesced and in reset
                       // (STATUS bit 3), ST_ABORT if that takes over 10 ms
    OP_STATUS   = 5,   // value = STATUS
    OP_ICAP     = 6,   // len bytes of the bitstream follow; arg bit 0: decouple
                       // around the load; value = cycles; data = {words, STAT}
    OP_SPI_CFG  = 7,   // arg = div | samp << 16; value = old. Refused (ST_REJECT,
                       // value = errors) if 1000 test patterns do not all pass:
                       // a bad setting would cut the controller off for good
    OP_ECHO     = 8,   // len bytes follow and come back
    OP_SINK     = 9,   // len bytes follow and are dropped; value = cycles
    OP_ICAP_REG = 10,  // arg = configuration register; value = its contents
    OP_SPI_TEST = 11,  // arg = div | samp << 16, len = patterns; value = errors
};

enum { ST_OK = 0, ST_BAD_OP = 1, ST_BAD_LEN = 2, ST_MBUS = 3, ST_ABORT = 4, ST_REJECT = 5 };

#define CHUNK 4096u

// Socket state checks; the simulation (SIM) cannot wait 125 ms each time
#ifdef SIM
#define SERVICE_CYCLES 2000u
#define SWEEP_PATTERNS 20u
#else
#define SERVICE_CYCLES (CLK_HZ / 100)
#define SWEEP_PATTERNS 2000u
#endif

static uint8_t buf[CHUNK] __attribute__((aligned(4)));

//////////////
// Console  //
//////////////

#ifdef CONSOLE
static void putc_(char c) { UART_TX = (uint8_t)c; }
static void puts_(const char *s) { while (*s) { if (*s == '\n') putc_('\r'); putc_(*s++); } }
static void puthex(uint32_t v, int digits)
{
    for (int i = digits - 1; i >= 0; i--) putc_("0123456789abcdef"[(v >> (4 * i)) & 0xf]);
}
static void putdec(uint32_t v)
{
    char t[11];
    int i = 0;
    do { uint32_t q = 0, r = v; while (r >= 10) { r -= 10; q++; } t[i++] = '0' + r; v = q; } while (v);
    while (i) putc_(t[--i]);
}
#else
static void putc_(char c) { (void)c; }
static void puts_(const char *s) { (void)s; }
static void puthex(uint32_t v, int d) { (void)v; (void)d; }
static void putdec(uint32_t v) { (void)v; }
#endif

////////////////
// UART ring  //
////////////////

#define UART_RING 4096u
static uint8_t  ring[UART_RING] __attribute__((unused));
static uint32_t ring_head, ring_tail;   // bytes in ring: head - tail

static void uart_service(void)
{
#ifndef CONSOLE
    // SoC -> ring
    for (;;) {
        uint32_t r = UART_RX;
        if (!(r & 0x80000000u)) break;
        ring[ring_head++ % UART_RING] = (uint8_t)r;
        if (ring_head - ring_tail > UART_RING) ring_tail = ring_head - UART_RING;
    }
    if (s_status(S_UART) != SR_ESTABLISHED) return;
    // ring -> network
    if (ring_head != ring_tail && s_tx_wait(S_UART) == 0) {
        uint32_t n = ring_head - ring_tail, f = s_tx_free(S_UART), i;
        if (n > f) n = f;
        if (n > 512) n = 512;
        for (i = 0; i < n; i++) buf[i] = ring[(ring_tail + i) % UART_RING];
        if (n) {
            s_tx_write(S_UART, buf, n);
            s_tx_send(S_UART);
            ring_tail += n;
        }
    }
    // network -> SoC (the TX FIFO holds 512; UART_TX waits when it is full)
    uint32_t a = s_rx_avail(S_UART);
    if (a) {
        if (a > 256) a = 256;
        s_rx_read(S_UART, buf, a);
        for (uint32_t i = 0; i < a; i++) UART_TX = buf[i];
    }
#endif
}

static void socket_service(int s, uint16_t port)
{
    uint8_t sr = s_status(s);
    if (sr == SR_CLOSED || sr == SR_INIT) s_listen(s, port);
    else if (sr == SR_CLOSE_WAIT && s_rx_avail(s) == 0) s_cmd(s, CR_DISCON);
}

////////////////////
// Control socket //
////////////////////

// Wait until n bytes can be read; keep the UART moving meanwhile.
// 0 when the connection is gone.
static uint32_t rx_wait(uint32_t n)
{
    for (;;) {
        uint32_t a = s_rx_avail(S_CTL);
        if (a >= n) return a;
        uint8_t sr = s_status(S_CTL);
        if (sr != SR_ESTABLISHED && !(sr == SR_CLOSE_WAIT && a)) return 0;
        uart_service();
    }
}

static int tx_wait_free(uint32_t n)
{
    if (s_tx_wait(S_CTL) < 0) return -1;
    while (s_tx_free(S_CTL) < n) {
        if (s_status(S_CTL) != SR_ESTABLISHED) return -1;
        uart_service();
    }
    return 0;
}

static void reply(uint32_t status, uint32_t value, const void *data, uint32_t len)
{
    uint32_t h[3] = { status, value, len };
    if (tx_wait_free(12 + len) < 0) return;
    s_tx_write(S_CTL, (const uint8_t *)h, 12);
    if (len) s_tx_write(S_CTL, (const uint8_t *)data, len);
    s_tx_send(S_CTL);
}

// Consume len payload bytes in chunks of whole words; fn gets each chunk
typedef uint32_t (*chunk_fn)(uint32_t off, uint32_t n);

static int stream_in(uint32_t len, chunk_fn fn, uint32_t *acc)
{
    uint32_t off = 0;
    while (off < len) {
        uint32_t want = len - off < 4 ? len - off : 4;
        uint32_t a = rx_wait(want);
        if (!a) return -1;
        uint32_t n = len - off;
        if (n > a) n = a & ~3u;
        if (n > 16384) n = 16384;
        *acc |= fn(off, n);
        off += n;
    }
    return 0;
}

static uint32_t mem_base;
static uint32_t chunk_mbus(uint32_t off, uint32_t n) { return s_rx_mbus(S_CTL, mem_base + off, n); }
static uint32_t chunk_icap(uint32_t off, uint32_t n) { (void)off; s_rx_icap(S_CTL, n); return 0; }
static uint32_t chunk_sink(uint32_t off, uint32_t n)
{
    (void)off;
    while (n) {
        uint32_t k = n > CHUNK ? CHUNK : n;
        s_rx_read(S_CTL, buf, k);
        n -= k;
    }
    return 0;
}

// Read a configuration register through the ICAP (UG470, readback of one
// register): sync, type-1 read, NOOPs, switch to read, take the word,
// switch back, desync.
static uint32_t icap_read_reg(uint32_t reg)
{
    ICAP_CTRL = ICAP_CTRL_CSIB;
    ICAP_WR = 0xffffffffu;
    ICAP_WR = 0xaa995566u;
    ICAP_WR = 0x20000000u;
    ICAP_WR = 0x28000001u | ((reg & 0x1f) << 13);
    ICAP_WR = 0x20000000u;
    ICAP_WR = 0x20000000u;
    ICAP_CTRL = ICAP_CTRL_CSIB | ICAP_CTRL_RDWRB;
    ICAP_CTRL = ICAP_CTRL_RDWRB;
    // The word is on the ICAP's output for cycles 2-4 after CSIB goes low
    // (measured on the A7-100T; idle 0xffffffdb around it): the hardware
    // records the first 8 cycles, the middle one is taken
    uint32_t v = ICAP_REC(3);
    ICAP_CTRL = ICAP_CTRL_CSIB | ICAP_CTRL_RDWRB;
    ICAP_CTRL = ICAP_CTRL_CSIB;
    ICAP_WR = 0x30008001u;                      // write CMD
    ICAP_WR = 0x0000000du;                      // DESYNC
    ICAP_WR = 0x20000000u;
    ICAP_WR = 0x20000000u;
    return v;
}

// SPI timing test: 16-byte patterns written to and read back from socket 7's
// TX buffer (1 KB, plain RAM; the socket is never opened). Its registers are
// no good for this: the chip drops writes to most of them (DIPR, DHAR,
// DPORT, MSSR) while the socket is closed.
#define TEST_BSB W_STX(7)

static uint32_t spi_test(uint32_t cfg, uint32_t n)
{
    uint32_t old = w_spi_cfg(), err = 0, x = 0x12345678u;
    uint32_t wv[4], rv[4];
    w_set_spi(cfg & 0xf, (cfg >> 16) & 0x3f);
    w_w8(S_TXBUF_SIZE, W_SREG(7), 1);
    for (uint32_t i = 0; i < n; i++) {
        for (int k = 0; k < 4; k++) { x ^= x << 13; x ^= x >> 17; x ^= x << 5; wv[k] = x; }
        uint16_t at = (i * 16) & 0x3f0;
        w_write(at, TEST_BSB, (const uint8_t *)wv, 16);
        w_read(at, TEST_BSB, (uint8_t *)rv, 16);
        if (rv[0] != wv[0] || rv[1] != wv[1] || rv[2] != wv[2] || rv[3] != wv[3]) {
#ifdef CONSOLE
            if (!err) { puts_("[w "); puthex(wv[0], 8); puts_(" r "); puthex(rv[0], 8); puts_("]"); }
#endif
            err++;
        }
    }
    uint8_t ver = w_r8(W_VERSIONR, W_COMMON);
    if (ver != 0x04) {
#ifdef CONSOLE
        puts_("[v "); puthex(ver, 2); puts_("]");
#endif
        err++;
    }
    w_set_spi(old & 0xf, (old >> 16) & 0x3f);
    return err;
}

static void ctl_request(void)
{
    uint32_t h[3];
    if (s_rx_avail(S_CTL) < 12) return;
    s_rx_read(S_CTL, (uint8_t *)h, 12);
    uint32_t op = h[0], arg = h[1], len = h[2];
    SYS_SCRATCH = op;                     // last request, for debugging
    uint32_t t0 = SYS_CYCLE, acc = 0;

    switch (op) {
    case OP_INFO: {
        uint32_t info[8] = { FW_VERSION, SYS_BUILD, w_spi_cfg(), SYS_CTRL, SYS_STATUS,
                             ICAP_COUNT, ring_head - ring_tail, CLK_HZ };
        reply(ST_OK, SYS_ID, info, sizeof info);
        break;
    }
    case OP_MEM_WR:
        if ((len & 3) || (arg & 3)) { reply(ST_BAD_LEN, 0, 0, 0); s_cmd(S_CTL, CR_DISCON); break; }
        mem_base = arg;
        if (stream_in(len, chunk_mbus, &acc) < 0) break;
        reply(acc ? ST_MBUS : ST_OK, SYS_CYCLE - t0, 0, 0);
        break;
    case OP_MEM_RD: {
        if ((len & 3) || (arg & 3)) { reply(ST_BAD_LEN, 0, 0, 0); break; }
        uint32_t hdr[3] = { ST_OK, 0, len }, off = 0;
        if (tx_wait_free(12) < 0) break;
        s_tx_write(S_CTL, (const uint8_t *)hdr, 12);
        s_tx_send(S_CTL);
        while (off < len) {
            uint32_t n = len - off > 2048 ? 2048 : len - off;
            if (tx_wait_free(n) < 0) return;
            acc |= s_tx_mbus(S_CTL, arg + off, n);
            s_tx_send(S_CTL);
            off += n;
        }
        // The status went out first; MBUS errors show in STATUS bit 8
        break;
    }
    case OP_CTRL: {
        uint32_t old = SYS_CTRL, st = ST_OK;
        if (arg & CTRL_SOC_RESET) {
            // A 1 ms pulse: everything but this controller, then out of reset
            // with the other bits of arg
            SYS_CTRL = arg;
            while (SYS_CYCLE - t0 < CLK_HZ / 1000) ;
            arg &= ~CTRL_SOC_RESET;
            SYS_CTRL = arg;
            t0 = SYS_CYCLE;
            while (SYS_CYCLE - t0 < CLK_HZ / 1000) ;
        }
        SYS_CTRL = arg;
        if (arg & CTRL_CORE_HOLD) {
            st = ST_ABORT;
            while (SYS_CYCLE - t0 < CLK_HZ / 100)
                if (SYS_STATUS & STATUS_CORE_HELD) { st = ST_OK; break; }
        }
        reply(st, old, 0, 0);
        break;
    }
    case OP_STATUS:
        reply(ST_OK, SYS_STATUS, 0, 0);
        break;
    case OP_ICAP: {
        if (len & 3) { reply(ST_BAD_LEN, 0, 0, 0); s_cmd(S_CTL, CR_DISCON); break; }
        uint32_t ctrl = SYS_CTRL;
        if (arg & 1) SYS_CTRL = ctrl | CTRL_DECOUPLE;
        ICAP_CTRL = ICAP_CTRL_CSIB;
        ICAP_COUNT = 0;
        int r = stream_in(len, chunk_icap, &acc);
        uint32_t cycles = SYS_CYCLE - t0;
        uint32_t data[2];
        data[0] = ICAP_COUNT;
        data[1] = icap_read_reg(0x07);                             // STAT
        if (arg & 1) SYS_CTRL = ctrl;
        if (r < 0) break;
        reply(ST_OK, cycles, data, sizeof data);
        break;
    }
    case OP_SPI_CFG: {
        uint32_t old = w_spi_cfg(), e = spi_test(arg, 1000);
        if (e) { reply(ST_REJECT, e, 0, 0); break; }
        w_set_spi(arg & 0xf, (arg >> 16) & 0x3f);
        reply(ST_OK, old, 0, 0);
        break;
    }
    case OP_ECHO: {
        uint32_t off = 0;
        if (len > CHUNK) { reply(ST_BAD_LEN, 0, 0, 0); s_cmd(S_CTL, CR_DISCON); break; }
        while (off < len) {
            uint32_t a = rx_wait(1);
            if (!a) return;
            if (a > len - off) a = len - off;
            s_rx_read(S_CTL, buf + off, a);
            off += a;
        }
        reply(ST_OK, 0, buf, len);
        break;
    }
    case OP_SINK:
        if (len & 3) { reply(ST_BAD_LEN, 0, 0, 0); s_cmd(S_CTL, CR_DISCON); break; }
        if (stream_in(len, chunk_sink, &acc) < 0) break;
        reply(ST_OK, SYS_CYCLE - t0, 0, 0);
        break;
    case OP_ICAP_REG:
        reply(ST_OK, icap_read_reg(arg), 0, 0);
        break;
    case OP_SPI_TEST:
        reply(ST_OK, spi_test(arg, len), 0, 0);
        break;
    default:
        reply(ST_BAD_OP, op, 0, 0);
        s_cmd(S_CTL, CR_DISCON);   // the stream is out of step: start over
        break;
    }
}

///////////
// Setup //
///////////

// Every divider and sample point against the patterns, then the fastest
// divider with at least three passing sample points, sampling in the middle
// of them. Run at every start: the link is jumper wires, and its timing is
// whatever the cable makes it. Without a W5500 nothing passes and the
// setting stays at 6.25 MHz.
static void spi_sweep(void)
{
    uint32_t best_div = 3, best_samp = 2, best_w = 0;
    puts_("SPI sweep (div: SCLK = 25 MHz / (div+1); samp 0..2*(div+1), . = pass)\n");
    for (int div = 3; div >= 0; div--) {
        uint32_t first = 99, last = 0;
        puts_("div "); putdec(div); puts_(": ");
        for (uint32_t samp = 0; samp <= 2u * (div + 1); samp++) {
            uint32_t e = spi_test(div | (samp << 16), SWEEP_PATTERNS);
            putc_(e ? 'x' : '.');
            if (!e) { if (first == 99) first = samp; last = samp; }
        }
        puts_("\n");
        if (first != 99) {
            uint32_t w = last - first + 1;
            if (w >= 3) { best_div = div; best_samp = (first + last) / 2; best_w = w; }
        }
    }
    w_set_spi(best_div, best_samp);
    puts_("SPI: div "); putdec(best_div); puts_(" samp "); putdec(best_samp);
    puts_(" (window "); putdec(best_w); puts_(")\n");
}

static void net_init(void)
{
    w_w8(W_MR, W_COMMON, 0x80);                 // soft reset
    for (int i = 0; i < 100000 && (w_r8(W_MR, W_COMMON) & 0x80); i++) ;
    w_write(W_GAR,  W_COMMON, gw, 4);
    w_write(W_SUBR, W_COMMON, mask, 4);
    w_write(W_SHAR, W_COMMON, mac, 6);
    w_write(W_SIPR, W_COMMON, ip, 4);
    w_w16(W_RTR, W_COMMON, 2000);               // retry time 200 ms
    w_w8(W_RCR, W_COMMON, 8);
    // Buffers in KB: control 8/8, UART 2/2, socket 7's 1 KB TX buffer for
    // the SPI test (spi_test), the rest unused
    for (int s = 0; s < 8; s++) {
        uint8_t sz = s == S_CTL ? 8 : s == S_UART ? 2 : 0;
        w_w8(S_RXBUF_SIZE, W_SREG(s), sz);
        w_w8(S_TXBUF_SIZE, W_SREG(s), s == 7 ? 1 : sz);
    }
}

#ifdef CONSOLE
// Bring-up pin probe (hw/xilinx/mgmt/mgmt_bringup_top.sv): with CTRL[29]
// every JA pin is released; with CTRL[28], CTRL[27:16] say which pin is SCLK,
// MOSI, CS and MISO. Every assignment of four of the eight pins is tried with
// a VERSIONR read; the ones that give 0x04 are printed, the first one is kept.
static const char *const ja_name[8] = { "JA1", "JA2", "JA3", "JA4", "JA7", "JA8", "JA9", "JA10" };

static int pin_probe(void)
{
    uint32_t n00 = 0, nff = 0, nother = 0, found = 0, keep = 0;
    SYS_CTRL = 1u << 29;
    for (volatile int d = 0; d < 1000; d++) ;
    puts_("JA pins released, levels JA1..4,7..10: ");
    for (int i = 0; i < 8; i++) putc_((SYS_STATUS >> i) & 1 ? '1' : '0');
    puts_("\nprobing SCLK/MOSI/CS/MISO over JA1-4, JA7-10 (VERSIONR = 0x04)\n");
    for (uint32_t sc = 0; sc < 8; sc++)
    for (uint32_t mo = 0; mo < 8; mo++)
    for (uint32_t cs = 0; cs < 8; cs++)
    for (uint32_t mi = 0; mi < 8; mi++) {
        if (sc == mo || sc == cs || sc == mi || mo == cs || mo == mi || cs == mi) continue;
        uint32_t aux = (1u << 12) | sc | (mo << 3) | (cs << 6) | (mi << 9);
        SYS_CTRL = aux << 16;
        uint8_t v = w_r8(W_VERSIONR, W_COMMON);
        if (v == 0x00) n00++; else if (v == 0xff) nff++; else nother++;
        if (v == 0x04) {
            puts_("  SCLK "); puts_(ja_name[sc]); puts_(" MOSI "); puts_(ja_name[mo]);
            puts_(" CS "); puts_(ja_name[cs]); puts_(" MISO "); puts_(ja_name[mi]); puts_("\n");
            if (!found++) keep = aux;
        }
    }
    puts_("reads: 0x00 "); putdec(n00); puts_(", 0xff "); putdec(nff);
    puts_(", other "); putdec(nother); puts_(", 0x04 "); putdec(found); puts_("\n");
    SYS_CTRL = keep << 16;          // the first match, or the default wiring
    return found ? 0 : -1;
}
#endif



#ifdef CONSOLE
// Bring-up console on the USB-UART, one command per line (hex numbers):
//   r ADDR BSB N     read N bytes, 8-bit SPI transfers
//   R ADDR BSB N     read N bytes (N % 4 == 0), 32-bit transfers
//   w ADDR BSB B..   write bytes, 8-bit transfers
//   W ADDR BSB WORD  write one word (little endian), 32-bit transfer
//   s DIV SAMP       SPI setting (no test)
//   t DIV SAMP       SPI test, 2000 patterns
//   i REG            ICAP configuration register readback
//   c VAL            SYS_CTRL = VAL
static char line[64];
static uint32_t line_n;

static uint32_t hexarg(const char **p)
{
    uint32_t v = 0;
    while (**p == ' ') (*p)++;
    for (;; (*p)++) {
        char c = **p;
        if (c >= '0' && c <= '9') v = (v << 4) | (c - '0');
        else if (c >= 'a' && c <= 'f') v = (v << 4) | (c - 'a' + 10);
        else break;
    }
    return v;
}

static void console_cmd(const char *p)
{
    char op = *p++;
    uint32_t a = hexarg(&p), b = hexarg(&p), n;
    switch (op) {
    case 'r': case 'R':
        n = hexarg(&p);
        if (n > 64) n = 64;
        if (op == 'r') {
            for (uint32_t i = 0; i < n; i++) buf[i] = w_r8(a + i, b);
        } else {
            w_read(a, b, buf, n & ~3u);   // buf is aligned: 32-bit transfers
        }
        for (uint32_t i = 0; i < n; i++) { puthex(buf[i], 2); putc_(' '); }
        break;
    case 'w':
        n = 0;
        while (*p == ' ') { uint32_t v = hexarg(&p); buf[n++] = v; if (n == 16) break; }
        for (uint32_t i = 0; i < n; i++) w_w8(a + i, b, buf[i]);
        puts_("ok");
        break;
    case 'W':
        *(uint32_t *)buf = hexarg(&p);
        w_write(a, b, buf, 4);
        puts_("ok");
        break;
    case 's': w_set_spi(a, b); puts_("ok"); break;
    case 't': putdec(spi_test(a | (b << 16), 2000)); puts_(" errors"); break;
    case 'i':
        puthex(icap_read_reg(a), 8); puts_(" rec");
        for (int i = 0; i < 8; i++) { putc_(' '); puthex(ICAP_REC(i), 8); }
        break;
    case 'c': SYS_CTRL = a; puts_("ok"); break;
    default:  puts_("?"); break;
    }
    puts_("\n");
}

static void console_service(void)
{
    for (;;) {
        uint32_t r = UART_RX;
        if (!(r & 0x80000000u)) return;
        char c = (char)r;
        if (c == '\r' || c == '\n') {
            if (line_n) { line[line_n] = 0; console_cmd(line); line_n = 0; }
        } else if (line_n < sizeof line - 1) {
            line[line_n++] = c;
        }
    }
}
#endif

int main(void)
{
    ring_head = ring_tail = 0;
#ifdef CONSOLE
    UART_DIV = CLK_HZ / 115200;
    puts_("\nmgmt fw "); putdec(FW_VERSION); puts_(" build "); puthex(SYS_BUILD, 8); puts_("\n");
#endif
    w_set_spi(3, 2);

    uint8_t v = w_r8(W_VERSIONR, W_COMMON);
    puts_("W5500 VERSIONR "); puthex(v, 2); puts_(v == 0x04 ? " ok\n" : " BAD\n");
#ifdef CONSOLE
    if (v != 0x04) pin_probe();
#endif
    spi_sweep();
    net_init();
    puts_("IP 192.168.50.10, PHYCFGR "); puthex(w_r8(W_PHYCFGR, W_COMMON), 2); puts_("\n");
    puts_("ICAP IDCODE "); puthex(icap_read_reg(0x0c), 8); puts_("\n");

    uint32_t last_check = SYS_CYCLE;
    for (;;) {
        // Socket states: every 10 ms (a closed socket listens again within that)
        if (SYS_CYCLE - last_check > SERVICE_CYCLES) {
            last_check = SYS_CYCLE;
            socket_service(S_CTL, PORT_CTL);
            socket_service(S_UART, PORT_UART);
            // A W5500 that lost its configuration (power glitch) is set up again
            if (w_r8(W_SIPR + 3, W_COMMON) != ip[3]) {
                puts_("W5500 lost its setup: init\n");
                net_init();
            }
        }
        if (s_status(S_CTL) == SR_ESTABLISHED || s_status(S_CTL) == SR_CLOSE_WAIT) ctl_request();
        uart_service();
#ifdef CONSOLE
        console_service();
#endif
    }
}
