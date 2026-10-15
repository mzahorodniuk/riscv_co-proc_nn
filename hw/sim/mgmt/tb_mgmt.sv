// Description: Testbench of the management controller (step 16): the real
//              firmware (sw/mgmt, SIM build) on mgmt_top against a W5500
//              model, an AXI memory standing in for MBUS and an ICAPE2 model.
//              It plays the host: UART bridge both ways (with the backlog
//              kept while nobody is connected), then every control request,
//              with transfers larger than the socket buffer.

`timescale 1ns/1ps

module tb_mgmt;

    localparam int UART_DIV = 16;     // fast UART for the simulation

    logic clk = 0, rst_n = 0;
    always #10 clk = ~clk;            // 50 MHz

    logic sclk, mosi, cs_n, miso;
    logic soc_tx = 1'b1, soc_rx;
    logic core_hold, decouple;

    // AXI
    logic [4:0]  awid, bid, arid, rid;
    logic [31:0] awaddr, wdata, araddr, rdata;
    logic [7:0]  awlen, arlen;
    logic [2:0]  awsize, arsize, awprot, arprot;
    logic [1:0]  awburst, arburst, bresp, rresp;
    logic        awlock, arlock, awvalid, awready, wlast, wvalid, wready;
    logic        bvalid, bready, arvalid, arready, rlast, rvalid, rready;
    logic [3:0]  awcache, arcache, awqos, arqos, awregion, arregion, wstrb;

    mgmt_top #(
        .FW_HEX   ( `FW_HEX  ),
        .UART_DIV ( UART_DIV ),
        .BUILD_ID ( 32'h5133 )
    ) dut (
        .clk (clk), .rst_n (rst_n),
        .spi_sclk_o (sclk), .spi_mosi_o (mosi), .spi_cs_n_o (cs_n), .spi_miso_i (miso),
        .uart_tap_i (soc_tx), .uart_inj_o (soc_rx),
        .core_hold_o (core_hold), .soc_reset_o (), .decouple_o (decouple), .led_o (), .aux_o (), .status_i (8'h5a),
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
        .m_axi_rvalid (rvalid), .m_axi_rready (rready)
    );

    w5500_model w5500 (.sclk (sclk), .mosi (mosi), .cs_n (cs_n), .miso (miso));

    axi_mem mem (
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

    ///////////
    // UART  //
    ///////////

    // The SoC's TX, as the tap sees it
    task automatic soc_send(input byte unsigned b);
        soc_tx = 0; repeat (UART_DIV) @(posedge clk);
        for (int i = 0; i < 8; i++) begin soc_tx = b[i]; repeat (UART_DIV) @(posedge clk); end
        soc_tx = 1; repeat (UART_DIV) @(posedge clk);
    endtask

    function automatic bit q_is(input byte unsigned q[$], input string s);
        if (q.size() != s.len()) return 0;
        for (int i = 0; i < s.len(); i++) if (q[i] != s[i]) return 0;
        return 1;
    endfunction

    task automatic soc_puts(input string s);
        for (int i = 0; i < s.len(); i++) soc_send(s[i]);
    endtask

    // What the controller sends towards the SoC's RX
    byte unsigned soc_got [$];
    initial forever begin
        byte unsigned b;
        @(negedge soc_rx);
        repeat (UART_DIV / 2) @(posedge clk);
        for (int i = 0; i < 8; i++) begin repeat (UART_DIV) @(posedge clk); b[i] = soc_rx; end
        repeat (UART_DIV) @(posedge clk);
        soc_got.push_back(b);
    end

    /////////////
    // Control //
    /////////////

    function automatic void put32(ref byte unsigned q[$], input logic [31:0] v);
        for (int i = 0; i < 4; i++) q.push_back(v[8*i +: 8]);
    endfunction

    function automatic logic [31:0] get32(ref byte unsigned q[$], input int at);
        return {q[at+3], q[at+2], q[at+1], q[at]};
    endfunction

    // One request; returns status, value and the answer's data
    task automatic request(input logic [31:0] op, input logic [31:0] arg, input logic [31:0] len,
                           input byte unsigned payload[$], input int resp_len,
                           output logic [31:0] status, output logic [31:0] value,
                           output byte unsigned data[$]);
        byte unsigned q[$], h[$];
        put32(q, op); put32(q, arg); put32(q, len);
        w5500.host_send(0, q);
        if (payload.size()) w5500.host_send(0, payload);
        w5500.host_recv(0, 12, h);
        status = get32(h, 0);
        value  = get32(h, 4);
        check(get32(h, 8) == resp_len, $sformatf("op %0d: answer length %0d, expected %0d", op, get32(h, 8), resp_len));
        w5500.host_recv(0, get32(h, 8), data);
    endtask

    initial begin
        byte unsigned none[$], d[$], p[$], got[$];
        logic [31:0] st, val, cfg;
        int n;

        repeat (20) @(posedge clk);
        rst_n = 1;

        // UART output before anyone connects is kept and comes on connect
        soc_puts("early");
        w5500.host_connect(1, 5001);
        w5500.host_recv(1, 5, got);
        check(q_is(got, "early"), "UART backlog");
        soc_puts("live\n");
        w5500.host_recv(1, 5, got);
        check(q_is(got, "live\n"), "UART live output");
        p = {}; p.push_back("r"); p.push_back("u"); p.push_back("n"); p.push_back(8'h0d);
        w5500.host_send(1, p);
        wait (soc_got.size() == 4);
        check(soc_got == p, "UART input to the SoC");
        $display("UART bridge done at %0t", $time);

        w5500.host_connect(0, 5000);

        // INFO
        request(1, 0, 0, none, 32, st, val, d);
        check(st == 0 && val == 32'h4d474d54, $sformatf("INFO: status %0d value %08x", st, val));
        check(get32(d, 4) == 32'h5133, "INFO: build id");

        // +spi=<div | samp << 16>: the rest of the test at that SPI setting
        if ($value$plusargs("spi=%h", cfg)) begin
            request(7, cfg, 0, none, 0, st, val, d);
            check(st == 0, $sformatf("SPI_CFG: status %0d, %0d test errors", st, val));
            $display("SPI div %0d samp %0d", cfg[3:0], cfg[21:16]);
        end

        // MEM_WR larger than the 8 KB socket buffer, odd offsets in the
        // buffer, then read back (MEM_RD larger than the TX buffer)
        p = {};
        for (int i = 0; i < 12000; i++) p.push_back(byte'($urandom));
        request(2, 32'h100, 12000, p, 0, st, val, d);
        check(st == 0, $sformatf("MEM_WR status %0d", st));
        n = 0;
        for (int i = 0; i < 12000; i++) if (mem.mem[32'h100 + i] != p[i]) n++;
        check(n == 0, $sformatf("MEM_WR: %0d bytes differ", n));
        request(3, 32'h100, 12000, none, 12000, st, val, d);
        check(st == 0 && d == p, "MEM_RD read back");

        // MBUS error: beyond the memory
        p = {}; repeat (4) p.push_back(8'h11);
        request(2, 32'h20000, 4, p, 0, st, val, d);
        check(st == 3, $sformatf("MEM_WR beyond memory: status %0d, expected 3", st));

        // CTRL: decouple and core hold
        request(4, 3, 0, none, 0, st, val, d);
        check(decouple && core_hold, "CTRL bits");
        request(4, 0, 0, none, 0, st, val, d);
        check(!decouple && !core_hold && val == 3, "CTRL old value");

        // STATUS
        request(5, 0, 0, none, 0, st, val, d);
        check(val[7:0] == 8'h5a, "STATUS input");

        // ICAP: 10,000 words through the SPI route, with decouple
        icap_u_log_clear();
        p = {};
        for (int i = 0; i < 40000; i++) p.push_back(byte'($urandom));
        fork
            request(6, 1, 40000, p, 8, st, val, d);
            begin
                wait (decouple);
                $display("ICAP load: decoupled at %0t", $time);
            end
        join
        check(st == 0, "ICAP status");
        check(get32(d, 0) == 10000, $sformatf("ICAP words %0d", get32(d, 0)));
        check(get32(d, 4) == 32'h13631093, $sformatf("ICAP STAT readback %08x", get32(d, 4)));
        check(!decouple, "decouple released after the load");
        n = 0;
        for (int i = 0; i < 10000; i++)
            if (dut.icap_u.log[i] != {p[4*i], p[4*i+1], p[4*i+2], p[4*i+3]}) n++;
        check(n == 0, $sformatf("ICAP: %0d words differ", n));
        check(dut.icap_u.log[10001] == 32'haa995566, "ICAP readback sync word");
        $display("ICAP: 40000 B in %0d cycles", val);

        // ECHO, SINK
        p = {};
        for (int i = 0; i < 1000; i++) p.push_back(byte'(i));
        request(8, 0, 1000, p, 1000, st, val, d);
        check(st == 0 && d == p, "ECHO");
        p = {};
        for (int i = 0; i < 20000; i++) p.push_back(byte'(i * 7));
        request(9, 0, 20000, p, 0, st, val, d);
        check(st == 0, "SINK");
        $display("SINK: 20000 B in %0d cycles", val);

        // A setting outside the sample window is refused, and nothing breaks
        request(7, 32'h0006_0002, 0, none, 0, st, val, d);
        check(st == 5 && val != 0, $sformatf("bad SPI_CFG: status %0d, errors %0d", st, val));

        // SPI_TEST at the current setting
        request(11, 32'h0002_0003, 50, none, 0, st, val, d);
        check(st == 0 && val == 0, $sformatf("SPI_TEST errors %0d", val));

        // UART still works after the control traffic
        soc_puts("after");
        w5500.host_recv(1, 5, got);
        check(q_is(got, "after"), "UART after control traffic");

        // Unknown op: error, then the controller drops the connection and
        // listens again
        request(77, 0, 0, none, 0, st, val, d);
        check(st == 1 && val == 77, "unknown op");
        w5500.host_connect(0, 5000);
        request(1, 0, 0, none, 32, st, val, d);
        check(st == 0, "INFO after reconnect");

        $display("W5500 frames: %0d", w5500.frames);
        if (errors == 0) $display("RESULT: PASS");
        else             $display("RESULT: FAIL (%0d)", errors);
        $finish;
    end

    task automatic icap_u_log_clear();
        dut.icap_u.log.delete();
    endtask

    always @(posedge clk) if (dut.mem_valid && dut.sel_sys && dut.we && dut.mem_addr[4:2] == 3'd3 && dut.mem_ready)
        $display("%0t: firmware op %0d", $time, dut.mem_wdata);

    // A firmware trap ends the test with the CPU's last address
    always @(posedge clk) if (dut.cpu_u.trap) begin
        $display("FAIL: firmware trap, mem_addr %08x", dut.mem_addr);
        $display("RESULT: FAIL (trap)");
        $finish;
    end

    initial begin
        #2s;
        $display("RESULT: FAIL (timeout)");
        $finish;
    end

endmodule
