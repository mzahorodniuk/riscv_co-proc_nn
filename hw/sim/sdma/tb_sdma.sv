// Description: Testbench of the sensor DMA (step 17): sdma_top with the
//              sensor emulator, against an AXI memory standing in for NNMEM
//              (random ready and response delays). The bench plays the CPU
//              and the host:
//                - WHO_AM_I through the SPI pass-through, at every MISO sample
//                  point 0..8 (the passing ones are printed);
//                - a stream of +n samples from +samples (sdma_ref.py gen) fed
//                  into the emulator FIFO (single pushes, then bursts into the
//                  push window, keeping the level up), the DMA writing them
//                  into the ring(s) at the configured length, window and hop;
//                - on every interrupt: clear it, read WIN_CNT / WIN_START /
//                  WIN_IDX, read the window back from the ring(s) the way the
//                  CPU will (even ring, or the mirror for an odd start; split
//                  in two at the wrap) and compare it with the samples;
//                  windows MISS_FROM .. MISS_FROM+2 are left pending, so the
//                  next three count as MISSED;
//                - the final NNMEM image goes to +out for sdma_ref.py check;
//                - the PERIOD timer trigger, then an MBUS error (ring outside
//                  the memory), which must stop the DMA.

`timescale 1ns/1ps

module tb_sdma;

    localparam int MEM_SIZE  = 32'h58000;   // NNMEM ends at 0x57FFF
    localparam int NN_BASE   = 32'h50000;
    localparam int NN_SIZE   = 32'h8000;
    localparam int MISS_FROM = 10;
    localparam int MAX_N     = 8192;

    logic clk = 0, rst_n = 0;
    always #25 clk = ~clk;                  // 20 MHz

    // Register port (bench -> sdma_top)
    logic [4:0]  s_awid = 0, s_arid = 0, s_bid, s_rid;
    logic [11:0] s_awaddr = 0, s_araddr = 0;
    logic [7:0]  s_awlen = 0, s_arlen = 0;
    logic [1:0]  s_awburst = 2'b01, s_arburst = 2'b01, s_bresp, s_rresp;
    logic        s_awvalid = 0, s_awready, s_wvalid = 0, s_wready, s_bvalid, s_bready = 0;
    logic        s_arvalid = 0, s_arready, s_rvalid, s_rready = 0, s_rlast;
    logic [31:0] s_wdata = 0, s_rdata;
    logic [3:0]  s_wstrb = 4'hf;

    // Ring writes (sdma_top -> memory)
    logic [4:0]  awid, bid, arid, rid;
    logic [31:0] awaddr, wdata, araddr, rdata;
    logic [7:0]  awlen, arlen;
    logic [2:0]  awsize, arsize, awprot, arprot;
    logic [1:0]  awburst, arburst, bresp, rresp;
    logic        awlock, arlock, awvalid, awready, wlast, wvalid, wready;
    logic        bvalid, bready, arvalid, arready, rlast, rvalid, rready;
    logic [3:0]  awcache, arcache, awqos, arqos, awregion, arregion, wstrb;

    logic cs_n, sclk, mosi, irq;

    sdma_top #(.EMU (1'b1)) dut (
        .clk_i (clk), .rst_ni (rst_n),
        .s_axi_awid (s_awid), .s_axi_awaddr (s_awaddr), .s_axi_awlen (s_awlen),
        .s_axi_awburst (s_awburst), .s_axi_awvalid (s_awvalid), .s_axi_awready (s_awready),
        .s_axi_wdata (s_wdata), .s_axi_wstrb (s_wstrb), .s_axi_wvalid (s_wvalid),
        .s_axi_wready (s_wready), .s_axi_bid (s_bid), .s_axi_bresp (s_bresp),
        .s_axi_bvalid (s_bvalid), .s_axi_bready (s_bready), .s_axi_arid (s_arid),
        .s_axi_araddr (s_araddr), .s_axi_arlen (s_arlen), .s_axi_arburst (s_arburst),
        .s_axi_arvalid (s_arvalid), .s_axi_arready (s_arready), .s_axi_rid (s_rid),
        .s_axi_rdata (s_rdata), .s_axi_rresp (s_rresp), .s_axi_rlast (s_rlast),
        .s_axi_rvalid (s_rvalid), .s_axi_rready (s_rready),
        .m_axi_awid (awid), .m_axi_awaddr (awaddr), .m_axi_awlen (awlen), .m_axi_awsize (awsize),
        .m_axi_awburst (awburst), .m_axi_awlock (awlock), .m_axi_awcache (awcache),
        .m_axi_awprot (awprot), .m_axi_awqos (awqos), .m_axi_awregion (awregion),
        .m_axi_awvalid (awvalid), .m_axi_awready (awready),
        .m_axi_wdata (wdata), .m_axi_wstrb (wstrb), .m_axi_wlast (wlast),
        .m_axi_wvalid (wvalid), .m_axi_wready (wready),
        .m_axi_bid (bid), .m_axi_bresp (bresp), .m_axi_bvalid (bvalid), .m_axi_bready (bready),
        .m_axi_arid (arid), .m_axi_araddr (araddr), .m_axi_arlen (arlen), .m_axi_arsize (arsize),
        .m_axi_arburst (arburst), .m_axi_arlock (arlock), .m_axi_arcache (arcache),
        .m_axi_arprot (arprot), .m_axi_arqos (arqos), .m_axi_arregion (arregion),
        .m_axi_arvalid (arvalid), .m_axi_arready (arready),
        .m_axi_rid (rid), .m_axi_rdata (rdata), .m_axi_rresp (rresp), .m_axi_rlast (rlast),
        .m_axi_rvalid (rvalid), .m_axi_rready (rready),
        .sens_cs_n_o (cs_n), .sens_sclk_o (sclk), .sens_mosi_o (mosi),
        .sens_miso_i (1'b0), .sens_drdy_i (1'b0),
        .irq_o (irq)
    );

    axi_mem #(.SIZE (MEM_SIZE)) mem (
        .clk (clk),
        .awid (awid), .awaddr (awaddr), .awvalid (awvalid), .awready (awready),
        .wdata (wdata), .wstrb (wstrb), .wvalid (wvalid), .wready (wready),
        .bid (bid), .bresp (bresp), .bvalid (bvalid), .bready (bready),
        .arid (arid), .araddr (araddr), .arvalid (arvalid), .arready (arready),
        .rid (rid), .rdata (rdata), .rresp (rresp), .rlast (rlast), .rvalid (rvalid), .rready (rready)
    );

    int errors = 0;

    task automatic check(input bit ok, input string what);
        if (!ok) begin
            errors++;
            $display("FAIL: %s", what);
        end
    endtask

    // Register offsets
    localparam logic [11:0] CTRL = 'h00, STATUS = 'h04, SPI_CFG = 'h08, PERIOD = 'h10,
                            RING_BASE = 'h14, RING_ODD = 'h18, RING_LEN = 'h1C, WIN = 'h20,
                            HOP = 'h24, SAMPLE_CNT = 'h28, WIN_START = 'h2C, WIN_IDX = 'h30,
                            WIN_CNT = 'h34, MISSED = 'h38, IRQ = 'h3C,
                            P_CFG = 'h40, P_TX8 = 'h48, P_TX8C = 'h4C, P_RX = 'h5C,
                            EMU_XY = 'h80, EMU_Z = 'h84, EMU_LEVEL = 'h88, EMU_PERIOD = 'h8C,
                            PUSH_WIN = 'h800;
    localparam logic [31:0] C_EN = 1, C_TIMER = 2, C_MIRROR = 4, C_EMU = 8, C_IRQ = 16;

    ///////////////////////////
    // Register port (CPU)   //
    ///////////////////////////

    // Signals change at the falling edge; a ready seen there completes the
    // handshake at the next rising edge
    semaphore bus = new(1);

    task automatic wr_burst(input logic [11:0] a, input logic [31:0] d[$]);
        bus.get();
        @(negedge clk);
        s_awaddr = a; s_awlen = 8'(d.size() - 1); s_awvalid = 1;
        while (!s_awready) @(negedge clk);
        @(negedge clk); s_awvalid = 0;
        foreach (d[i]) begin
            s_wdata = d[i]; s_wvalid = 1;
            while (!s_wready) @(negedge clk);
            @(negedge clk);
        end
        s_wvalid = 0; s_bready = 1;
        while (!s_bvalid) @(negedge clk);
        @(negedge clk); s_bready = 0;
        bus.put();
    endtask

    task automatic wr(input logic [11:0] a, input logic [31:0] v);
        logic [31:0] d[$];
        d.push_back(v);
        wr_burst(a, d);
    endtask

    task automatic rd(input logic [11:0] a, output logic [31:0] v);
        bus.get();
        @(negedge clk);
        s_araddr = a; s_arlen = 0; s_arvalid = 1;
        while (!s_arready) @(negedge clk);
        @(negedge clk); s_arvalid = 0; s_rready = 1;
        while (!s_rvalid) @(negedge clk);
        v = s_rdata;
        @(negedge clk); s_rready = 0;
        bus.put();
    endtask

    ////////////
    // Memory //
    ////////////

    function automatic logic [15:0] mem16(input int a);
        return {mem.mem[a + 1], mem.mem[a]};
    endfunction

    function automatic logic [47:0] mem_sample(input int a);
        return {mem16(a + 4), mem16(a + 2), mem16(a)};
    endfunction

    ////////////////
    // Parameters //
    ////////////////

    logic [47:0] smp [MAX_N];      // {z, y, x}
    int n, len, win, hop, mirror, emu_period;
    string samples_file, out_file;
    int fd;

    int odd_base = NN_BASE + 32'h3000;

    // Window as the CPU reads it: FWIN pieces from the even ring, or from the
    // mirror for an odd start; true if it equals samples start .. start+win-1
    function automatic bit window_ok(input int start, input int idx, output int pieces);
        int base, p, k1;
        base   = idx[0] ? odd_base : NN_BASE;
        p      = idx[0] ? idx - 1 : idx;
        k1     = (len - p < win) ? len - p : win;
        pieces = (k1 < win) ? 2 : 1;
        if (idx[0] && !mirror) return 0;
        if (k1[0] || base[1:0] != 0) return 0;                  // FWIN pieces start word-aligned
        for (int k = 0; k < win; k++) begin
            int a = (k < k1) ? base + 6 * (p + k) : base + 6 * (k - k1);
            if (mem_sample(a) != smp[start + k]) return 0;
        end
        return 1;
    endfunction

    ////////////////
    // The test   //
    ////////////////

    // DMA busy time per sample (trigger to last write), during the stream
    longint busy_cycles = 0;
    int busy_run = 0, busy_max = 0;
    always @(posedge clk) if (!stream_done) begin
        if (dut.dst_q != dut.D_IDLE) begin busy_cycles++; busy_run++; end
        else if (busy_run != 0) begin
            if (busy_run > busy_max) busy_max = busy_run;
            busy_run = 0;
        end
    end

    int pushed = 0;
    bit stream_done = 0;
    int served = 0, split = 0, odd = 0;

    // Push up to k samples: one at a time (EMU_PUSH_XY / _Z) for the first
    // 64, bursts into the push window after that
    task automatic push(input int k);
        if (pushed < 64) begin
            for (int i = 0; i < k; i++) begin
                wr(EMU_XY, {smp[pushed][31:16], smp[pushed][15:0]});
                wr(EMU_Z,  {16'h0, smp[pushed][47:32]});
                pushed++;
            end
        end else begin
            logic [31:0] d[$];
            for (int i = 0; i < k; i++) begin
                d.push_back(smp[pushed + i][31:0]);
                d.push_back({16'h0, smp[pushed + i][47:32]});
            end
            wr_burst(PUSH_WIN + 12'(8 * (pushed % 16)), d);
            pushed += k;
        end
    endtask

    initial begin
        logic [31:0] v, st, cnt, start, idx, last_cnt;
        int pieces, mask;

        if (!$value$plusargs("samples=%s", samples_file)) samples_file = "build/samples.hex";
        if (!$value$plusargs("out=%s", out_file))         out_file     = "build/out.txt";
        if (!$value$plusargs("n=%d", n))                  n            = 2400;
        if (!$value$plusargs("len=%d", len))              len          = 2048;
        if (!$value$plusargs("win=%d", win))              win          = 208;
        if (!$value$plusargs("hop=%d", hop))              hop          = 104;
        if (!$value$plusargs("mirror=%d", mirror))        mirror       = 0;
        if (!$value$plusargs("period=%d", emu_period))    emu_period   = 1200;
        $readmemh(samples_file, smp);
        $display("n %0d len %0d win %0d hop %0d mirror %0d period %0d", n, len, win, hop, mirror, emu_period);

        for (int a = NN_BASE; a < NN_BASE + NN_SIZE; a++) mem.mem[a] = 8'hEE;

        repeat (10) @(posedge clk);
        rst_n = 1;

        rd(STATUS, st);
        check(st[31:16] == 16'h5344 && st[8], $sformatf("STATUS %08x: magic, emulator", st));

        // WHO_AM_I through the pass-through, every MISO sample point
        wr(CTRL, C_EMU);
        mask = 0;
        for (int s = 0; s <= 8; s++) begin
            wr(P_CFG, (1 << 24) | (s << 16) | 3);
            wr(P_TX8, 8'h8F);
            wr(P_TX8C, 0);
            rd(P_RX, v);
            wr(P_CFG, (s << 16) | 3);
            if (v[7:0] == 8'h6C) mask |= 1 << s;
        end
        $display("WHO_AM_I read at samp: %b (bit = samp)", mask[8:0]);
        check(mask[4] && mask[3] && mask[5], "WHO_AM_I at samp 3..5");

        // A byte left in mgmt_spi's RX FIFO: the DMA drops it first
        wr(P_CFG, (1 << 24) | (4 << 16) | 3);
        wr(P_TX8C, 0);
        wr(P_CFG, (4 << 16) | 3);

        // Stream
        wr(SPI_CFG, (4 << 16) | 3);
        wr(RING_BASE, NN_BASE);
        wr(RING_ODD, odd_base);
        wr(RING_LEN, len);
        wr(WIN, win);
        wr(HOP, hop);
        wr(EMU_PERIOD, emu_period);
        push(n < 512 ? n : 512);
        rd(EMU_LEVEL, v);
        check(v[9:0] == (n < 512 ? n : 512), $sformatf("EMU_LEVEL %0d after the first pushes", v[9:0]));
        wr(CTRL, C_EN | C_EMU | C_IRQ | (mirror ? C_MIRROR : 0));

        fd = $fopen(out_file, "w");
        last_cnt = 0;
        fork
            // Feeder (the host): keep the FIFO between 256 and 512
            while (pushed < n) begin
                rd(EMU_LEVEL, v);
                if (v[9:0] < 256) push((n - pushed < 128) ? n - pushed : 128);
                else repeat (200) @(posedge clk);
            end
            // CPU: serve the interrupt
            while (!stream_done) begin
                @(posedge clk iff (irq || stream_done));
                if (stream_done) break;
                rd(WIN_CNT, cnt);
                if (cnt >= MISS_FROM && cnt < MISS_FROM + 3) begin
                    // Leave it pending until the next window
                    while (1) begin rd(WIN_CNT, v); if (v != cnt) break; end
                    continue;
                end
                wr(IRQ, 1);
                rd(WIN_CNT, cnt);
                rd(WIN_START, start);
                rd(WIN_IDX, idx);
                rd(WIN_CNT, v);
                check(v == cnt, "WIN_CNT changed while reading the window");
                if (cnt == last_cnt) continue;     // the clear raced a new window: seen already
                last_cnt = cnt;
                check(window_ok(start, idx, pieces),
                      $sformatf("window %0d (start %0d, idx %0d) differs from the samples", cnt, start, idx));
                served++;
                if (pieces == 2) split++;
                if (idx[0]) odd++;
                $fdisplay(fd, "WIN %0d %0d %0d", cnt, start, idx);
            end
            // End of the stream
            begin
                do begin repeat (500) @(posedge clk); rd(SAMPLE_CNT, v); end while (v < n);
                repeat (2000) @(posedge clk);
                stream_done = 1;
            end
        join

        rd(STATUS, st);
        rd(SAMPLE_CNT, v);  $fdisplay(fd, "SAMPLE_CNT %0d", v);
        rd(WIN_CNT, v);     $fdisplay(fd, "WIN_CNT %0d", v);
        rd(MISSED, v);      $fdisplay(fd, "MISSED %0d", v);
        $fdisplay(fd, "STATUS %0d", st[3:0]);
        rd(EMU_LEVEL, v);
        check(v == 0, $sformatf("EMU_LEVEL %08x at the end (level 0, nothing dropped)", v));
        for (int a = NN_BASE; a < NN_BASE + NN_SIZE; a += 16) begin
            $fwrite(fd, "MEM %05x", a);
            for (int b = 0; b < 16; b++) $fwrite(fd, " %02x", mem.mem[a + b]);
            $fwrite(fd, "\n");
        end
        $fclose(fd);
        $display("windows served %0d (%0d split at the wrap, %0d from the mirror)", served, split, odd);
        $display("DMA busy %0d cycles per sample (max %0d)", busy_cycles / n, busy_max);

        // PERIOD timer: about one sample per 3,000 cycles
        wr(CTRL, C_EMU);
        wr(PERIOD, 3000);
        wr(CTRL, C_EN | C_TIMER | C_EMU | (mirror ? C_MIRROR : 0));
        repeat (30500) @(posedge clk);
        wr(CTRL, C_EMU);
        repeat (2000) @(posedge clk);
        rd(SAMPLE_CNT, v);
        check(v == 10, $sformatf("timer trigger: %0d samples in 30,500 cycles, expected 10", v));

        // MBUS error: a ring outside the memory stops the DMA
        wr(RING_BASE, 32'h80000);
        wr(PERIOD, 1000);
        wr(CTRL, C_EN | C_TIMER | C_EMU);
        repeat (5000) @(posedge clk);
        rd(STATUS, st);
        rd(SAMPLE_CNT, v);
        check(st[2] && !st[0] && v == 0, $sformatf("MBUS error: STATUS %08x, %0d samples", st, v));
        begin
            int aw = 0;
            fork
                begin repeat (5000) @(posedge clk); end
                forever begin @(posedge clk); if (awvalid && awready) aw++; end
            join_any
            disable fork;
            check(aw == 0, $sformatf("%0d MBUS writes after the error", aw));
        end
        // EN again clears it
        wr(CTRL, C_EMU);
        wr(RING_BASE, NN_BASE);
        wr(CTRL, C_EN | C_TIMER | C_EMU);
        repeat (2500) @(posedge clk);
        rd(STATUS, st);
        rd(SAMPLE_CNT, v);
        check(!st[2] && v >= 1, $sformatf("after the error, EN again: STATUS %08x, %0d samples", st, v));

        if (errors == 0) $display("RESULT: PASS");
        else             $display("RESULT: FAIL (%0d)", errors);
        $finish;
    end

    initial begin
        #2s;
        $display("RESULT: FAIL (timeout)");
        $finish;
    end

endmodule
