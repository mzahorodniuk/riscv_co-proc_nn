// Description: Behavioural W5500 for the management controller's testbench.
//              SPI mode 0 frames in variable-length data mode; common and
//              socket registers; per-socket TX/RX buffers with the chip's
//              offset masking (so pointers wrap as on the chip); TCP reduced
//              to what the firmware sees: LISTEN -> ESTABLISHED when the
//              testbench "connects", RX data the testbench pushes, TX data
//              that SEND hands to the testbench.

module w5500_model (
    input  logic sclk,
    input  logic mosi,
    input  logic cs_n,
    output logic miso
);

    byte unsigned common [64];
    byte unsigned sreg   [8][64];
    byte unsigned txbuf  [8][16384];
    byte unsigned rxbuf  [8][16384];

    // Bytes SEND delivered, per socket, for the testbench
    byte unsigned host_rx [8][$];

    // As on the chip, Sn_TX_WR and Sn_RX_RD read back as they were at the
    // last SEND / RECV (or OPEN), not as last written
    logic [15:0] tx_wr_seen [8];
    logic [15:0] rx_rd_seen [8];

    int frames;

    function automatic int unsigned bufsize(input int s, input bit tx);
        return 1024 * (tx ? sreg[s][8'h1f] : sreg[s][8'h1e]);
    endfunction

    function automatic logic [15:0] r16(input int s, input int a);
        return {sreg[s][a], sreg[s][a+1]};
    endfunction

    function automatic void w16(input int s, input int a, input logic [15:0] v);
        sreg[s][a]   = v[15:8];
        sreg[s][a+1] = v[7:0];
    endfunction

    task automatic chip_reset();
        foreach (common[i]) common[i] = 0;
        foreach (sreg[s, i]) sreg[s][i] = 0;
        foreach (tx_wr_seen[s]) begin tx_wr_seen[s] = 0; rx_rd_seen[s] = 0; end
        common[8'h39] = 8'h04;
        for (int s = 0; s < 8; s++) begin
            sreg[s][8'h1e] = 2;
            sreg[s][8'h1f] = 2;
        end
    endtask

    initial begin
        chip_reset();
        miso   = 1'b0;
        frames = 0;
    end

    function automatic byte unsigned rd(input logic [4:0] bsb, input logic [15:0] a);
        int s = bsb >> 2;
        unique case (bsb[1:0])
            2'd0: begin
                if (bsb != 0) return 8'h00;
                return a < 64 ? common[a] : 8'h00;
            end
            2'd1: begin
                logic [15:0] v;
                if (a == 16'h01) return 8'h00;                         // CR reads 0
                if (a == 16'h24) return tx_wr_seen[s][15:8];
                if (a == 16'h25) return tx_wr_seen[s][7:0];
                if (a == 16'h28) return rx_rd_seen[s][15:8];
                if (a == 16'h29) return rx_rd_seen[s][7:0];
                if (a == 16'h20 || a == 16'h21) begin                  // TX_FSR
                    v = 16'(bufsize(s, 1)) - (r16(s, 8'h24) - r16(s, 8'h22));
                    return a == 16'h20 ? v[15:8] : v[7:0];
                end
                if (a == 16'h26 || a == 16'h27) begin                  // RX_RSR
                    v = r16(s, 8'h2a) - r16(s, 8'h28);
                    return a == 16'h26 ? v[15:8] : v[7:0];
                end
                return a < 64 ? sreg[s][a] : 8'h00;
            end
            2'd2: return txbuf[s][a & 16'(bufsize(s, 1) - 1)];
            2'd3: return rxbuf[s][a & 16'(bufsize(s, 0) - 1)];
        endcase
    endfunction

    task automatic command(input int s, input byte unsigned cmd);
        unique case (cmd)
            8'h01: begin                                                // OPEN -> INIT
                sreg[s][8'h03] = 8'h13;
                tx_wr_seen[s]  = r16(s, 8'h24);
                rx_rd_seen[s]  = r16(s, 8'h28);
            end
            8'h02: if (sreg[s][8'h03] == 8'h13) sreg[s][8'h03] = 8'h14; // LISTEN
            8'h08, 8'h10: sreg[s][8'h03] = 8'h00;                       // DISCON, CLOSE
            8'h20: begin                                                // SEND
                logic [15:0] p = r16(s, 8'h22);
                logic [15:0] e = r16(s, 8'h24);
                while (p != e) begin
                    host_rx[s].push_back(txbuf[s][p & 16'(bufsize(s, 1) - 1)]);
                    p++;
                end
                w16(s, 8'h22, e);
                tx_wr_seen[s] = e;
                sreg[s][8'h02] |= 8'h10;                                // SEND_OK
            end
            8'h40: rx_rd_seen[s] = r16(s, 8'h28);                       // RECV
            default: $error("w5500_model: unknown command %02x on socket %0d", cmd, s);
        endcase
    endtask

    task automatic wr(input logic [4:0] bsb, input logic [15:0] a, input byte unsigned v);
        int s = bsb >> 2;
        unique case (bsb[1:0])
            2'd0: if (bsb == 0 && a < 64) begin
                if (a == 0 && v[7]) chip_reset();
                else if (a != 16'h39) common[a] = v;
            end
            2'd1: begin
                if (a == 16'h01) command(s, v);
                else if (a == 16'h02) sreg[s][2] &= ~v;                 // IR: write 1 to clear
                else if (a >= 16'h06 && a <= 16'h13 && sreg[s][8'h03] != 8'h17) ;  // DHAR..MSSR: dropped unless connected (chip)
                else if (a == 16'h03 || a == 16'h20 || a == 16'h21 ||
                         a == 16'h22 || a == 16'h23 || a == 16'h26 ||
                         a == 16'h27 || a == 16'h2a || a == 16'h2b) ;    // read-only
                else if (a < 64) sreg[s][a] = v;
            end
            2'd2: txbuf[s][a & 16'(bufsize(s, 1) - 1)] = v;
            2'd3: ;
        endcase
    endtask

    // Frame decoder
    int          bitcnt;
    logic [7:0]  in_sh, out_sh;
    logic [15:0] addr;
    logic [7:0]  ctrl;

    always @(negedge cs_n) begin
        bitcnt = 0;
        frames++;
    end

    always @(posedge sclk) if (!cs_n) begin
        in_sh = {in_sh[6:0], mosi};
        bitcnt++;
        if (bitcnt % 8 == 0) begin
            unique case (bitcnt)
                8:  addr[15:8] = in_sh;
                16: addr[7:0]  = in_sh;
                24: begin
                    ctrl = in_sh;
                    if (ctrl[1:0] != 2'b00) $error("w5500_model: only VDM frames are modelled");
                end
                default: if (ctrl[2]) begin
                    wr(ctrl[7:3], addr, in_sh);
                    addr++;
                end
            endcase
        end
    end

    always @(negedge sclk) if (!cs_n && bitcnt >= 24 && !ctrl[2]) begin
        if (bitcnt % 8 == 0) begin
            out_sh = rd(ctrl[7:3], addr);
            addr++;
        end
        miso = out_sh[7 - bitcnt % 8];
    end

    ////////////////////////
    // Testbench's peer   //
    ////////////////////////

    task automatic host_connect(input int s, input int port);
        while (!(sreg[s][8'h03] == 8'h14 && r16(s, 8'h04) == 16'(port))) #1us;
        sreg[s][8'h03] = 8'h17;
    endtask

    task automatic host_close(input int s);
        sreg[s][8'h03] = 8'h1c;                                         // CLOSE_WAIT
    endtask

    function automatic bit established(input int s);
        return sreg[s][8'h03] == 8'h17;
    endfunction

    // Push bytes into the socket's RX buffer as space allows
    task automatic host_send(input int s, input byte unsigned data[$]);
        int i = 0;
        while (i < data.size()) begin
            logic [15:0] used = r16(s, 8'h2a) - r16(s, 8'h28);
            if (used < 16'(bufsize(s, 0))) begin
                logic [15:0] p = r16(s, 8'h2a);
                rxbuf[s][p & 16'(bufsize(s, 0) - 1)] = data[i++];
                w16(s, 8'h2a, p + 16'd1);
            end else begin
                #1us;
            end
        end
    endtask

    task automatic host_recv(input int s, input int n, output byte unsigned data[$], input int timeout_us = 200000);
        int t = 0;
        while (host_rx[s].size() < n) begin
            #1us;
            if (++t > timeout_us) begin
                $error("w5500_model: socket %0d: %0d of %0d bytes after %0d us", s, host_rx[s].size(), n, timeout_us);
                $finish;
            end
        end
        data = {};
        repeat (n) data.push_back(host_rx[s].pop_front());
    endtask

endmodule
