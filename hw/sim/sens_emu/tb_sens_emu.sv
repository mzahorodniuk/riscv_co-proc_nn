// Description: Testbench of the sensor emulator's MBUS slave (step 19,
//              sens_emu_regs.sv), as the core sees it without the sensor DMA.
//              The bench plays the core and the host: AXI register accesses at
//              20 MHz, and an SPI master standing in for the AXI Quad SPI on
//              PBUS (its own 10 MHz clock, SCLK = clk / 8 = 1.25 MHz, mode 0).
//              Checks:
//                - STATUS magic and bits, CTRL read-back, unused offsets read 0;
//                - WHO_AM_I over SPI, and nothing from the emulator while
//                  CTRL.EMU = 0;
//                - pushes (single registers and the push window), EMU_LEVEL,
//                  flush;
//                - latched DRDY: high once a sample is released, still high
//                  later, low once the read of 0x28.. starts; every sample read
//                  back in order on DRDY, SAMPLE_CNT, EMU_OVR = 0;
//                - samples left unread: EMU_OVR counts each one released over
//                  an unread one, and the next read gets the newest;
//                - DRDY low after EN = 0; EN 0 -> 1 clears the counters.

`timescale 1ns/1ps

module tb_sens_emu;

    logic clk = 0, rst_n = 0, spi_clk = 0;
    always #25 clk = ~clk;                  // 20 MHz (MBUS)
    always #50 spi_clk = ~spi_clk;          // 10 MHz (PBUS, the Quad SPI's ext_spi_clk)

    // Register port (bench -> slave)
    logic [4:0]  s_awid = 0, s_arid = 0, s_bid, s_rid;
    logic [11:0] s_awaddr = 0, s_araddr = 0;
    logic [7:0]  s_awlen = 0, s_arlen = 0;
    logic [1:0]  s_awburst = 2'b01, s_arburst = 2'b01, s_bresp, s_rresp;
    logic        s_awvalid = 0, s_awready, s_wvalid = 0, s_wready, s_bvalid, s_bready = 0;
    logic        s_arvalid = 0, s_arready, s_rvalid, s_rready = 0, s_rlast;
    logic [31:0] s_wdata = 0, s_rdata;
    logic [3:0]  s_wstrb = 4'hf;

    logic sclk = 0, mosi = 0, cs_n = 1, miso, drdy, emu_sel;

    sens_emu_regs #(.EMU (1'b1)) dut (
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
        .emu_sel_o (emu_sel), .sclk_i (sclk), .mosi_i (mosi), .cs_n_i (cs_n),
        .miso_o (miso), .drdy_o (drdy)
    );

    int errors = 0;

    task automatic check(input bit ok, input string what);
        if (!ok) begin
            errors++;
            $display("FAIL: %s", what);
        end
    endtask

    localparam logic [11:0] CTRL = 'h00, STATUS = 'h04, SAMPLE_CNT = 'h28, EMU_XY = 'h80,
                            EMU_Z = 'h84, EMU_LEVEL = 'h88, EMU_PERIOD = 'h8C, EMU_OVR = 'h90,
                            PUSH_WIN = 'h800;
    localparam logic [31:0] C_EN = 1, C_EMU = 8;

    ///////////////////
    // Register port //
    ///////////////////

    task automatic wr_burst(input logic [11:0] a, input logic [31:0] d[$]);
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
    endtask

    task automatic wr(input logic [11:0] a, input logic [31:0] v);
        logic [31:0] d[$];
        d.push_back(v);
        wr_burst(a, d);
    endtask

    task automatic rd(input logic [11:0] a, output logic [31:0] v);
        @(negedge clk);
        s_araddr = a; s_arlen = 0; s_arvalid = 1;
        while (!s_arready) @(negedge clk);
        @(negedge clk); s_arvalid = 0; s_rready = 1;
        while (!s_rvalid) @(negedge clk);
        v = s_rdata;
        @(negedge clk); s_rready = 0;
    endtask

    ////////////////
    // SPI master //
    ////////////////

    // Mode 0, MSB first, SCLK = spi_clk / 8; MISO sampled on the rising edge
    task automatic spi_xfer(input logic [7:0] tx[$], output logic [7:0] rx[$]);
        rx = {};
        @(posedge spi_clk);
        cs_n = 0;
        repeat (4) @(posedge spi_clk);
        foreach (tx[k]) begin
            logic [7:0] b;
            for (int i = 7; i >= 0; i--) begin
                mosi = tx[k][i];
                repeat (4) @(posedge spi_clk);
                sclk = 1;
                b[i] = miso;
                repeat (4) @(posedge spi_clk);
                sclk = 0;
            end
            rx.push_back(b);
        end
        repeat (4) @(posedge spi_clk);
        cs_n = 1;
        repeat (4) @(posedge spi_clk);
    endtask

    task automatic read_xyz(output logic [47:0] s);
        logic [7:0] tx[$], rx[$];
        tx = '{8'hA8, 0, 0, 0, 0, 0, 0};
        spi_xfer(tx, rx);
        s = {rx[6], rx[5], rx[4], rx[3], rx[2], rx[1]};
    endtask

    function automatic logic [7:0] who_am_i_rx(input logic [7:0] rx[$]);
        return rx[1];
    endfunction

    ////////////////
    // The test   //
    ////////////////

    localparam int N = 64, PERIOD = 2000;   // 100 us per sample; a read takes 45 us
    logic [47:0] smp[N];

    initial begin
        logic [31:0] v;
        logic [7:0]  tx[$], rx[$];
        logic [47:0] got;
        int unsigned t;

        for (int i = 0; i < N; i++) smp[i] = {$urandom(), $urandom()};
        repeat (5) @(posedge clk);
        rst_n = 1;

        // Identity, unused offsets
        rd(STATUS, v);
        check(v == 32'h5345_0100, $sformatf("STATUS %08x", v));
        rd('h3C, v);
        check(v == 0, "unused offset reads 0");
        wr(CTRL, C_EMU);
        rd(CTRL, v);
        check(v == C_EMU && emu_sel, $sformatf("CTRL %08x, emu_sel %0d", v, emu_sel));

        // WHO_AM_I; nothing while CTRL.EMU = 0
        tx = '{8'h8F, 8'h00};
        spi_xfer(tx, rx);
        check(rx[1] == 8'h6C, $sformatf("WHO_AM_I %02x", rx[1]));
        wr(CTRL, 0);
        spi_xfer(tx, rx);
        check(rx[1] == 8'h00 && !emu_sel, "no answer with CTRL.EMU = 0");
        wr(CTRL, C_EMU);

        // Pushes: one through the registers, the rest through the push window
        wr(EMU_XY, smp[0][31:0]);
        wr(EMU_Z, {16'h0, smp[0][47:32]});
        begin
            logic [31:0] d[$];
            for (int i = 1; i < N; i++) begin
                d.push_back(smp[i][31:0]);
                d.push_back({16'h0, smp[i][47:32]});
            end
            wr_burst(PUSH_WIN, d);
        end
        rd(EMU_LEVEL, v);
        check(v == N, $sformatf("EMU_LEVEL %08x after %0d pushes", v, N));
        check(!drdy, "DRDY low before EN");

        // Stream: read each sample on DRDY, half of them late in the period
        wr(EMU_PERIOD, PERIOD);
        wr(CTRL, C_EMU | C_EN);
        for (int i = 0; i < N / 2; i++) begin
            t = 0;
            while (!drdy && t < 2 * PERIOD) begin @(posedge clk); t++; end
            check(drdy, $sformatf("DRDY for sample %0d", i));
            if (i % 2) begin
                // still latched well after the sample came
                repeat (PERIOD / 3) @(posedge clk);
                check(drdy, $sformatf("DRDY latched for sample %0d", i));
            end
            read_xyz(got);
            check(got == smp[i], $sformatf("sample %0d: %012x, expected %012x", i, got, smp[i]));
            check(!drdy, $sformatf("DRDY low after reading sample %0d", i));
        end
        rd(EMU_OVR, v);
        check(v == 0, $sformatf("EMU_OVR %0d after reading every sample", v));

        // Two samples left unread: each one released over an unread one counts
        t = 0;
        while (!drdy) @(posedge clk);                       // sample N/2 released
        repeat (2 * PERIOD + PERIOD / 2) @(posedge clk);    // N/2+1, N/2+2 released over it
        read_xyz(got);
        check(got == smp[N/2 + 2], $sformatf("after an overrun: %012x, expected sample %0d",
                                             got, N / 2 + 2));
        rd(EMU_OVR, v);
        check(v == 2, $sformatf("EMU_OVR %0d after two overruns", v));
        rd(SAMPLE_CNT, v);
        check(v == N / 2 + 3, $sformatf("SAMPLE_CNT %0d", v));

        // DRDY low while stopped; EN 0 -> 1 clears the counters
        while (!drdy) @(posedge clk);
        wr(CTRL, C_EMU);
        @(posedge clk);
        check(!drdy, "DRDY low after EN = 0");
        wr(CTRL, C_EMU | C_EN);
        rd(EMU_OVR, v);
        check(v == 0, "EMU_OVR cleared by EN");
        rd(SAMPLE_CNT, v);
        check(v == 0, "SAMPLE_CNT cleared by EN");
        wr(CTRL, C_EMU);

        // Flush
        rd(EMU_LEVEL, v);
        check(v != 0, "samples left before the flush");
        wr(EMU_LEVEL, 1);
        rd(EMU_LEVEL, v);
        check(v == 0, $sformatf("EMU_LEVEL %08x after the flush", v));

        if (errors == 0) $display("RESULT: PASS");
        else $display("RESULT: FAIL (%0d)", errors);
        $finish;
    end

    initial begin
        #200ms;
        $display("RESULT: FAIL (timeout)");
        $finish;
    end

endmodule
