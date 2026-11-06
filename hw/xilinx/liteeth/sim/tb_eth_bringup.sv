// Description: Frame-level test of the generated LiteEth core and the
//              bring-up registers (make sim): RMII frames in and out, with the
//              host's side (ARP reply, ping, Etherbone reads and writes, a
//              short sink run) played by this bench. One 50 MHz clock for sys
//              and RMII; the top's MMCM, ODDR and PHY reset are not in it.

`timescale 1ns/1ps

module tb_eth_bringup;

    localparam logic [47:0] FPGA_MAC = 48'h02_00_00_50_00_14;
    localparam logic [47:0] HOST_MAC = 48'h02_00_00_00_00_01;
    localparam logic [31:0] FPGA_IP  = {8'd192, 8'd168, 8'd50, 8'd20};
    localparam logic [31:0] HOST_IP  = {8'd192, 8'd168, 8'd50, 8'd1};
    localparam int          EB_PORT  = 1234;
    localparam int          HOST_PORT = 40000;

    logic clk = 0;
    always #10 clk = ~clk;
    logic rst = 1;

    logic       crs_dv = 0;
    logic [1:0] rxd = 0;
    logic       tx_en;
    logic [1:0] txd;
    wire        mdio;

    logic [31:0] awaddr, wdata, araddr, rdata;
    logic [3:0]  wstrb;
    logic [1:0]  bresp, rresp;
    logic        awvalid, awready, wvalid, wready, bvalid, bready;
    logic        arvalid, arready, rvalid, rready;

    liteeth_core core_u (
        .sys_clock (clk), .sys_reset (rst), .rmii_clocks_ref_clk (clk),
        .rmii_rst_n (), .rmii_mdc (), .rmii_mdio (mdio),
        .rmii_crs_dv (crs_dv), .rmii_rx_data (rxd), .rmii_tx_en (tx_en), .rmii_tx_data (txd),
        .mmap_awaddr (awaddr), .mmap_awprot (), .mmap_awvalid (awvalid), .mmap_awready (awready),
        .mmap_wdata (wdata), .mmap_wstrb (wstrb), .mmap_wvalid (wvalid), .mmap_wready (wready),
        .mmap_bresp (bresp), .mmap_bvalid (bvalid), .mmap_bready (bready),
        .mmap_araddr (araddr), .mmap_arprot (), .mmap_arvalid (arvalid), .mmap_arready (arready),
        .mmap_rdata (rdata), .mmap_rresp (rresp), .mmap_rvalid (rvalid), .mmap_rready (rready)
    );

    eth_bringup_regs regs_u (
        .clk, .rst,
        .awaddr, .awvalid, .awready, .wdata, .wstrb, .wvalid, .wready,
        .bresp, .bvalid, .bready, .araddr, .arvalid, .arready,
        .rdata, .rresp, .rvalid, .rready,
        .led_o (), .access_o ()
    );

    `include "eth_frames.svh"

    int SIZES[] = '{1, 16, 17, 128, 255};


    initial begin
        bytes_t f, p;
        logic [31:0] d[$], words[$];
        logic [31:0] sum = 0;
        int n;

        repeat (20) @(posedge clk);
        rst = 0;
        repeat (1000) @(posedge clk);

        // Ping. The first frame after reset does not reach the core's MAC (in
        // this bench; on the board ARP and ping retry), so it goes twice.
        put(p, 64'h0800_0000_1234_0001, 8);
        for (int i = 0; i < 32; i++) p.push_back(8'(i));
        {p[2], p[3]} = ip_csum(p);
        send(ipv4(8'd1, p));
        send(ipv4(8'd1, p));
        recv(f);
        check(f.size() >= 42 + 32 && be16(f, 12) == 16'h0800 && f[23] == 1 && f[34] == 0 &&
              be16(f, 38) == 16'h1234 && f[42 + 31] == 31, "ping reply");

        eb_read('{32'h0, 32'h8}, d);
        check(d.size() == 2 && d[0] == 32'h4554_4842, $sformatf("ID = %h", d.size() ? d[0] : 0));

        eb_write(32'h4, '{32'hCAFE_F00D});
        eb_read('{32'h4}, d);
        check(d.size() == 1 && d[0] == 32'hCAFE_F00D, "SCRATCH write/read");

        // One write record of each size (records are buffered whole in the
        // core: one longer than etherbone_buffer_depth would hang it)
        foreach (SIZES[k]) begin
            words = {};
            for (int i = 0; i < SIZES[k]; i++) words.push_back(i);
            eb_write(32'h10, '{0});
            eb_write(32'h1000, words);
            eb_read('{32'h10}, d);
            check(d.size() == 1 && d[0] == SIZES[k], $sformatf("record of %0d words", SIZES[k]));
        end

        // Sink: three full records and a short one, back to back and a short one, back to back
        eb_write(32'h10, '{0});
        n = 0;
        for (int k = 0; k < 4; k++) begin
            words = {};
            for (int i = 0; i < (k < 3 ? 255 : 17); i++) begin
                words.push_back(32'h9E37_79B9 * (n + 1));
                sum += 32'h9E37_79B9 * (n + 1);
                n++;
            end
            eb_write(32'h1000, words);
        end
        eb_read('{32'h10, 32'h14, 32'h18, 32'h1C}, d);
        check(d.size() == 4 && d[0] == n && d[1] == sum,
              $sformatf("SINK COUNT %0d/%0d SUM %h/%h, %0d cycles first to last",
                        d.size() ? d[0] : 0, n, d.size() ? d[1] : 0, sum, d.size() ? d[3] - d[2] : 0));

        check(bad_fcs == 0, $sformatf("%0d transmitted frames with a bad FCS", bad_fcs));
        if (errors == 0) $display("PASS"); else $display("FAILED (%0d)", errors);
        $finish;
    end

    initial begin
        #20ms $display("FAILED: timeout"); $finish;
    end

endmodule
