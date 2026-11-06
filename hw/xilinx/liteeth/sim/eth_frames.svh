// Description: Frame-level helpers of the LiteEth benches, included in the
//              bench module: Ethernet/IPv4/UDP/Etherbone frames, the RMII
//              receive and transmit sides, an ARP responder, Etherbone reads
//              and writes, check(). The bench declares clk, crs_dv, rxd,
//              tx_en, txd and FPGA_MAC, HOST_MAC, FPGA_IP, HOST_IP, EB_PORT,
//              HOST_PORT before the `include.
    typedef byte unsigned bytes_t[$];

    // CRC-32 of an Ethernet frame (reflected, as sent LSB first)
    function automatic logic [31:0] crc32(bytes_t d);
        logic [31:0] c = 32'hFFFF_FFFF;
        foreach (d[i]) begin
            c ^= 32'(d[i]);
            for (int b = 0; b < 8; b++) c = c[0] ? (c >> 1) ^ 32'hEDB8_8320 : c >> 1;
        end
        return ~c;
    endfunction

    function automatic logic [15:0] ip_csum(bytes_t h);
        logic [31:0] s = 0;
        for (int i = 0; i < h.size(); i += 2) s += {h[i], h[i+1]};
        while (s[31:16] != 0) s = s[15:0] + s[31:16];
        return ~s[15:0];
    endfunction

    function automatic void put(ref bytes_t q, input logic [63:0] v, input int n);
        for (int i = n - 1; i >= 0; i--) q.push_back(v[8*i +: 8]);
    endfunction

    function automatic bytes_t eth_hdr(logic [15:0] etype);
        bytes_t q;
        put(q, FPGA_MAC, 6); put(q, HOST_MAC, 6); put(q, etype, 2);
        return q;
    endfunction

    function automatic bytes_t ipv4(logic [7:0] proto, bytes_t payload);
        bytes_t q = eth_hdr(16'h0800), h;
        put(h, 16'h4500, 2); put(h, 20 + payload.size(), 2); put(h, 32'h0000_4000, 4);
        put(h, {8'd64, proto}, 2); put(h, 0, 2); put(h, HOST_IP, 4); put(h, FPGA_IP, 4);
        {h[10], h[11]} = ip_csum(h);
        q = {q, h, payload};
        return q;
    endfunction

    function automatic bytes_t udp(bytes_t payload);
        bytes_t u;
        put(u, HOST_PORT, 2); put(u, EB_PORT, 2); put(u, 8 + payload.size(), 2); put(u, 0, 2);
        u = {u, payload};
        return ipv4(8'd17, u);
    endfunction

    // Etherbone packet with one record
    function automatic bytes_t eb(logic [7:0] wcount, logic [7:0] rcount, logic [31:0] base,
                                  logic [31:0] words[$]);
        bytes_t p;
        put(p, 32'h4E6F_1044, 4); put(p, 0, 4);
        put(p, {8'h00, 8'h0F, wcount, rcount}, 4); put(p, base, 4);
        foreach (words[i]) put(p, words[i], 4);
        return udp(p);
    endfunction

    // RMII receive side: preamble, SFD, frame, FCS; two bits per clock, LSB first
    task automatic send(bytes_t f);
        bytes_t w;
        logic [31:0] c = crc32(f);
        repeat (7) w.push_back(8'h55);
        w.push_back(8'hD5);
        w = {w, f};
        for (int i = 0; i < 4; i++) w.push_back(c[8*i +: 8]);
        foreach (w[i])
            for (int b = 0; b < 4; b++) begin
                @(negedge clk); crs_dv <= 1; rxd <= w[i][2*b +: 2];
            end
        @(negedge clk); crs_dv <= 0; rxd <= 0;
        repeat (48) @(negedge clk);    // inter-frame gap (12 bytes)
    endtask

    // RMII transmit side: frames into a queue, FCS checked and removed
    bytes_t txq[$];
    int     bad_fcs = 0;
    initial begin
        bytes_t f;
        logic [7:0] sh;
        int nb;
        bit in_frame;
        forever begin
            @(posedge clk);
            if (tx_en) begin
                if (!in_frame) begin in_frame = 1; f = {}; nb = 0; sh = 0; end
                sh = {txd, sh[7:2]};
                nb++;
                if (nb % 4 == 0) f.push_back(sh);
            end else if (in_frame) begin
                in_frame = 0;
                while (f.size() > 0 && f[0] == 8'h55) void'(f.pop_front());
                if (f.size() > 0 && f[0] == 8'hD5) void'(f.pop_front());
                if (f.size() < 64 ||
                    crc32(f[0:f.size()-5]) != {f[f.size()-1], f[f.size()-2], f[f.size()-3], f[f.size()-4]})
                    bad_fcs++;
                else begin
                    f = f[0:f.size()-5];
                    txq.push_back(f);
                end
            end
        end
    end

    int errors = 0;
    task automatic check(bit ok, string what);
        if (!ok) begin errors++; $display("FAIL: %s", what); end
        else $display("ok:   %s", what);
    endtask

    function automatic logic [15:0] be16(bytes_t f, int o); return {f[o], f[o+1]}; endfunction
    function automatic logic [31:0] be32(bytes_t f, int o); return {f[o], f[o+1], f[o+2], f[o+3]}; endfunction

    // Next transmitted frame; answers the core's ARP requests on the way
    task automatic recv(output bytes_t f, input int timeout_us = 2000);
        int t = 0;
        forever begin
            while (txq.size() == 0) begin
                @(posedge clk);
                if (++t > timeout_us * 50) begin f = {}; return; end
            end
            f = txq.pop_front();
            if (be16(f, 12) == 16'h0806 && be16(f, 20) == 1) begin
                bytes_t a = eth_hdr(16'h0806);
                put(a, 64'h0001_0800_0604_0002, 8);
                put(a, HOST_MAC, 6); put(a, HOST_IP, 4); put(a, FPGA_MAC, 6); put(a, FPGA_IP, 4);
                repeat (18) a.push_back(0);
                $display("      ARP request for %h answered", be32(f, 38));
                send(a);
            end else return;
        end
    endtask

    task automatic eb_read(logic [31:0] addrs[$], output logic [31:0] data[$]);
        bytes_t f;
        send(eb(0, 8'(addrs.size()), 0, addrs));
        recv(f);
        data = {};
        if (f.size() < 42 + 16 || be16(f, 12) != 16'h0800 || f[23] != 17 || be16(f, 34) != EB_PORT ||
            be16(f, 36) != HOST_PORT || be16(f, 42) != 16'h4E6F || f[42 + 10] != addrs.size()) begin
            $display("      bad read reply (%0d bytes)", f.size());
            return;
        end
        for (int i = 0; i < addrs.size(); i++) data.push_back(be32(f, 42 + 16 + 4 * i));
    endtask

    task automatic eb_write(logic [31:0] base, logic [31:0] words[$]);
        send(eb(8'(words.size()), 0, base, words));
    endtask
