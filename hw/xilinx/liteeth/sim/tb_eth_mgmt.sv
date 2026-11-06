// Description: Frame-level test of eth_mgmt_top (MGMT_LITEETH, make sim_mgmt):
//              Etherbone frames in over RMII against an MBUS memory model, an
//              ICAP model and the UART tap looped back onto itself. One 50 MHz
//              clock for sys and RMII (eth_rmii_clk.sv is not in it).

`timescale 1ns/1ps

module tb_eth_mgmt;

    localparam logic [47:0] FPGA_MAC = 48'h02_00_00_50_00_14;
    localparam logic [47:0] HOST_MAC = 48'h02_00_00_00_00_01;
    localparam logic [31:0] FPGA_IP  = {8'd192, 8'd168, 8'd50, 8'd20};
    localparam logic [31:0] HOST_IP  = {8'd192, 8'd168, 8'd50, 8'd1};
    localparam int          EB_PORT  = 1234;
    localparam int          HOST_PORT = 40000;

    localparam logic [31:0] SYS = 32'h1000_0000, UART = 32'h1000_0200, ICAP = 32'h1000_0300;
    localparam logic [31:0] ICAPWIN = 32'h1000_1000, SINK = 32'h1000_2000, MBUS = 32'h8000_0000;




    logic clk = 0;
    always #10 clk = ~clk;
    logic rst_n = 0;

    logic       crs_dv = 0;
    logic [1:0] rxd = 0;
    logic       tx_en;
    logic [1:0] txd;
    wire        mdio;
    logic       uart;
    logic       core_hold, soc_reset, decouple;

    logic [4:0]  awid, arid;
    logic [31:0] awaddr, wdata, araddr;
    logic [3:0]  wstrb;
    logic        awvalid, wvalid, bready, arvalid, rready;
    logic        awready, wready, bvalid, arready, rvalid;
    logic [31:0] rdata;

    eth_mgmt_top #(
        .ID_WIDTH ( 5            ),
        .BUILD_ID ( 32'h1234_5678 ),
        .UART_DIV ( 16           )
    ) dut (
        .clk ( clk ), .rst_n ( rst_n ),
        .clk_eth ( clk ), .clk_eth_locked ( 1'b1 ),
        .eth_rstn_o (), .eth_mdc_o (), .eth_mdio_io ( mdio ),
        .eth_crsdv_i ( crs_dv ), .eth_rxd_i ( rxd ), .eth_txen_o ( tx_en ), .eth_txd_o ( txd ),
        .uart_tap_i ( uart ), .uart_inj_o ( uart ),
        .core_hold_o ( core_hold ), .soc_reset_o ( soc_reset ), .decouple_o ( decouple ),
        .led_o (), .status_i ( 8'hA5 ),
        .m_axi_awid (awid), .m_axi_awaddr (awaddr), .m_axi_awlen (), .m_axi_awsize (),
        .m_axi_awburst (), .m_axi_awlock (), .m_axi_awcache (), .m_axi_awprot (), .m_axi_awqos (),
        .m_axi_awregion (), .m_axi_awvalid (awvalid), .m_axi_awready (awready),
        .m_axi_wdata (wdata), .m_axi_wstrb (wstrb), .m_axi_wlast (), .m_axi_wvalid (wvalid),
        .m_axi_wready (wready), .m_axi_bid (awid), .m_axi_bresp (2'b00), .m_axi_bvalid (bvalid),
        .m_axi_bready (bready), .m_axi_arid (arid), .m_axi_araddr (araddr), .m_axi_arlen (),
        .m_axi_arsize (), .m_axi_arburst (), .m_axi_arlock (), .m_axi_arcache (), .m_axi_arprot (),
        .m_axi_arqos (), .m_axi_arregion (), .m_axi_arvalid (arvalid), .m_axi_arready (arready),
        .m_axi_rid (arid), .m_axi_rdata (rdata), .m_axi_rresp (2'b00), .m_axi_rlast (1'b1),
        .m_axi_rvalid (rvalid), .m_axi_rready (rready)
    );

    // MBUS: 16 KB of memory, single beats, a few cycles per answer
    logic [31:0] mem [4096];
    logic        aw_q, w_q;
    logic [31:0] awaddr_q, wdata_q;
    assign awready = !aw_q;
    assign wready  = !w_q;
    assign arready = !rvalid;
    initial begin aw_q = 0; w_q = 0; bvalid = 0; rvalid = 0; end
    always @(posedge clk) begin
        if (awvalid && awready) begin aw_q <= 1; awaddr_q <= awaddr; end
        if (wvalid && wready)   begin w_q <= 1; wdata_q <= wdata; end
        if (aw_q && w_q && !bvalid) begin
            mem[awaddr_q[13:2]] <= wdata_q; bvalid <= 1; aw_q <= 0; w_q <= 0;
        end
        if (bvalid && bready) bvalid <= 0;
        if (arvalid && arready) begin rdata <= mem[araddr[13:2]]; rvalid <= 1; end
        if (rvalid && rready) rvalid <= 0;
    end

    `include "eth_frames.svh"

    function automatic logic [31:0] bitswap(logic [31:0] w);
        for (int b = 0; b < 4; b++) for (int i = 0; i < 8; i++) bitswap[8*b + i] = w[8*b + 7 - i];
    endfunction

    task automatic read1(logic [31:0] a, output logic [31:0] v);
        logic [31:0] d[$];
        eb_read('{a}, d);
        v = d.size() ? d[0] : 32'hDEAD_DEAD;
    endtask

    initial begin
        bytes_t f, p;
        logic [31:0] d[$], words[$], addrs[$];
        logic [31:0] v, sum;
        bit ok;

        repeat (20) @(posedge clk);
        rst_n = 1;
        // the PHY reset counter (2^16 cycles) before the core leaves reset
        repeat (70000) @(posedge clk);

        // Ping (the first frame after reset does not reach the MAC: twice)
        put(p, 64'h0800_0000_1234_0001, 8);
        for (int i = 0; i < 32; i++) p.push_back(8'(i));
        {p[2], p[3]} = ip_csum(p);
        send(ipv4(8'd1, p));
        send(ipv4(8'd1, p));
        recv(f);
        check(f.size() >= 42 + 32 && f[23] == 1 && f[34] == 0, "ping reply");

        eb_read('{SYS + 0, SYS + 8, SYS + 20}, d);
        check(d.size() == 3 && d[0] == 32'h4d47_4542 && d[1][7:0] == 8'hA5 && d[2] == 32'h1234_5678,
              $sformatf("ID %h, STATUS %h, BUILD %h", d.size() > 2 ? d[0] : 0, d.size() > 2 ? d[1] : 0,
                        d.size() > 2 ? d[2] : 0));

        eb_write(SYS + 12, '{32'hCAFE_F00D});
        read1(SYS + 12, v);
        check(v == 32'hCAFE_F00D, "SCRATCH write/read");

        eb_write(SYS + 4, '{32'h7});
        read1(SYS + 4, v);
        check(v == 7 && core_hold && decouple && soc_reset, "CTRL: hold, decouple, SoC reset");
        eb_write(SYS + 4, '{32'h0});
        read1(SYS + 4, v);
        check(v == 0 && !core_hold && !decouple && !soc_reset, "CTRL cleared");

        // MBUS: one full record, read back in a record of reads
        words = {};
        for (int i = 0; i < 255; i++) words.push_back(32'hA000_0000 + 32'(i) * 32'h0101_0101);
        eb_write(MBUS + 32'h1000, words);
        addrs = {};
        for (int i = 0; i < 255; i++) addrs.push_back(MBUS + 32'h1000 + 4 * i);
        eb_read(addrs, d);
        check(d.size() == 255 && d == words, "MBUS: 255 words written and read back");
        check(mem[32'h1000 / 4 + 7] == words[7], "MBUS: in the memory model");
        read1(SYS + 8, v);
        check(v[8] == 0, "no MBUS error");

        // Not tested: a record with both writes and reads. LiteEth's record
        // receiver (RECEIVE_BASE_RET_ADDR) never pops the return-address word,
        // and such a record wedges the core until reset (seen here with 8
        // writes + 1 read). board_eb.py sends writes and reads in separate
        // records: the core takes packets in order, so a read after a write
        // record acknowledges it.

        // ICAP window: one full record, the ICAP model sees each word bit-swapped
        icap_seen.delete();
        eb_write(ICAP + 12, '{0});
        words = {};
        for (int i = 0; i < 255; i++) words.push_back(32'hAA99_5566 ^ (32'(i) << 8));
        eb_write(ICAPWIN, words);
        read1(ICAP + 12, v);
        ok = icap_seen.size() == 255;
        for (int i = 0; ok && i < 255; i++) ok = icap_seen[i] == bitswap(words[i]);
        check(v == 255 && ok, $sformatf("ICAP window: COUNT %0d, model saw %0d words in order", v, icap_seen.size()));

        // UART: three bytes out of the TX register come back on the tap
        eb_write(UART + 8, '{"H"});
        eb_write(UART + 8, '{"i"});
        eb_write(UART + 8, '{"!"});
        repeat (3 * 10 * 16 + 200) @(posedge clk);
        eb_read('{UART + 12, UART + 4, UART + 4, UART + 4, UART + 4}, d);
        check(d.size() == 5 && d[0][9:0] == 3 && d[1] == {1'b1, 23'h0, "H"} && d[2] == {1'b1, 23'h0, "i"} &&
              d[3] == {1'b1, 23'h0, "!"} && d[4][31] == 0, "UART: TX looped back to the tap, 3 bytes");

        // SINK window
        eb_write(SYS + 24, '{0});
        sum = 0;
        for (int k = 0; k < 2; k++) begin
            words = {};
            for (int i = 0; i < 255; i++) begin words.push_back(32'h9E37_79B9 * (k * 255 + i + 1)); sum += words[i]; end
            eb_write(SINK, words);
        end
        eb_read('{SYS + 24, SYS + 28}, d);
        check(d.size() == 2 && d[0] == 510 && d[1] == sum, "SINK: 510 words, sum");

        check(bad_fcs == 0, $sformatf("%0d transmitted frames with a bad FCS", bad_fcs));
        if (errors == 0) $display("PASS"); else $display("FAILED (%0d)", errors);
        $finish;
    end

    initial begin
        #40ms $display("FAILED: timeout"); $finish;
    end

    // ICAP model: the words written (CSIB and RDWRB low)
    logic [31:0] icap_seen[$];
    always @(posedge clk)
        if (!dut.icap_u.CSIB && !dut.icap_u.RDWRB) icap_seen.push_back(dut.icap_u.I);

endmodule

module ICAPE2 #(parameter ICAP_WIDTH = "X32") (
    input wire CLK, CSIB, RDWRB, input wire [31:0] I, output wire [31:0] O
);
    assign O = 32'h0;
endmodule
