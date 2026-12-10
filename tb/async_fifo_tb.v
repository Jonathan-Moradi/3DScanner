`timescale 1ns / 1ps

module async_fifo_tb;

    reg        wr_clk = 0;
    reg        rd_clk = 0;
    reg        wr_rst_n = 0;
    reg        rd_rst_n = 0;
    reg        wr_en = 0;
    reg  [7:0] wr_data = 0;
    reg        rd_en = 0;
    wire       wr_full;
    wire [7:0] rd_data;
    wire       rd_empty;

    async_fifo dut (
        .wr_clk(wr_clk), .wr_rst_n(wr_rst_n), .wr_en(wr_en), .wr_data(wr_data), .wr_full(wr_full),
        .rd_clk(rd_clk), .rd_rst_n(rd_rst_n), .rd_en(rd_en), .rd_data(rd_data), .rd_empty(rd_empty)
    );

    real wr_half = 46.7;
    real rd_half = 5.0;
    always #(wr_half) wr_clk = ~wr_clk;
    always #(rd_half) rd_clk = ~rd_clk;

    integer errors = 0;

    // ---------------- write side and read side ----------------
    // Each side has one clocked block that, in this order:
    //   1. checks and counts what the FIFO did on this edge,
    //   2. drives the next inputs (nonblocking, so the FIFO sees them on the next edge),
    //   3. fires an event.
    // The test tasks only wait on these events and only change their own side's
    // probability, so nothing depends on which block a simulator runs first.
    reg [7:0]  sb [0:65535];
    integer    wp = 0;
    integer    rp = 0;
    integer    wr_prob = 0;
    integer    rd_prob = 0;
    reg [31:0] wr_rand = 32'd1;
    reg [31:0] rd_rand = 32'd2;
    event      wr_tick;
    event      rd_tick;

    always @(posedge wr_clk) begin
        if (wr_rst_n && wr_en && !wr_full) begin
            if (wp - rp >= 16) begin
                errors = errors + 1;
                $display("ERROR at %0t: write accepted while the FIFO already holds 16 bytes", $time);
            end
            sb[wp % 65536] = wr_data;
            wp = wp + 1;
        end
        wr_rand = wr_rand * 32'd1103515245 + 32'd12345;
        wr_en   <= (wr_rand[30:16] % 100) < wr_prob;
        wr_rand = wr_rand * 32'd1103515245 + 32'd12345;
        wr_data <= wr_rand[23:16];
        -> wr_tick;
    end

    always @(posedge rd_clk) begin
        if (rd_rst_n && !rd_empty) begin
            if (rp >= wp) begin
                errors = errors + 1;
                $display("ERROR at %0t: rd_empty = 0 but nothing was written", $time);
            end else if (rd_data !== sb[rp % 65536]) begin
                errors = errors + 1;
                if (errors < 10)
                    $display("ERROR at %0t: rd_data = %0d, expected byte #%0d = %0d", $time, rd_data, rp, sb[rp % 65536]);
            end
            if (rd_en)
                rp = rp + 1;
        end
        rd_rand = rd_rand * 32'd1103515245 + 32'd12345;
        rd_en   <= (rd_rand[30:16] % 100) < rd_prob;
        -> rd_tick;
    end

    // ---------------- helpers ----------------
    // set_wr / set_rd change one side's write or read probability. The second wait
    // lets the last input driven with the old probability be used and counted.
    task set_wr(input integer p);
        begin
            @(wr_tick);
            wr_prob = p;
            @(wr_tick);
        end
    endtask

    task set_rd(input integer p);
        begin
            @(rd_tick);
            rd_prob = p;
            @(rd_tick);
        end
    endtask

    task check_idle;
        begin
            repeat (4) @(rd_tick);
            repeat (4) @(wr_tick);
            if (rd_empty !== 1'b1 || wr_full !== 1'b0) begin
                errors = errors + 1;
                $display("ERROR at %0t: after draining rd_empty = %b, wr_full = %b", $time, rd_empty, wr_full);
            end
        end
    endtask

    task reset_both;
        begin
            set_wr(0);
            set_rd(0);
            wr_rst_n = 0;
            rd_rst_n = 0;
            #200;
            wp = 0;
            rp = 0;
            if (rd_empty !== 1'b1 || wr_full !== 1'b0) begin
                errors = errors + 1;
                $display("ERROR at %0t: after reset rd_empty = %b, wr_full = %b", $time, rd_empty, wr_full);
            end
            @(negedge wr_clk) wr_rst_n = 1;
            @(negedge rd_clk) rd_rst_n = 1;
            repeat (3) @(rd_tick);
            repeat (3) @(wr_tick);
        end
    endtask

    task traffic(input integer bytes, input integer pw, input integer pr);
        integer target;
        begin
            target = wp + bytes;
            set_rd(pr);
            set_wr(pw);
            while (wp < target) @(wr_tick);
            set_wr(0);
            set_rd(100);
            while (rp < wp) @(rd_tick);
            set_rd(0);
            check_idle;
        end
    endtask

    task fill_and_drain;
        integer start, accepted;
        begin
            start = wp;
            set_wr(100);
            repeat (24) @(wr_tick);
            set_wr(0);
            accepted = wp - start;
            if (accepted != 16) begin
                errors = errors + 1;
                $display("ERROR: fill accepted %0d bytes, expected exactly 16", accepted);
            end
            if (wr_full !== 1'b1) begin
                errors = errors + 1;
                $display("ERROR: wr_full is not set with 16 bytes inside");
            end
            repeat (4) @(rd_tick);
            if (rd_empty !== 1'b0) begin
                errors = errors + 1;
                $display("ERROR: rd_empty is set while the FIFO is full");
            end
            set_rd(100);
            while (rp < wp) @(rd_tick);
            set_rd(0);
            check_idle;
            $display("  fill: %0d bytes accepted while writing nonstop with the reader stopped, all read back in order", accepted);
        end
    endtask

    task reset_mid_traffic;
        begin
            set_rd(40);
            set_wr(70);
            repeat (37) @(wr_tick);
            repeat (5) @(rd_tick);
            reset_both;
            traffic(300, 60, 60);
            $display("  reset in the middle of traffic, then 300 more bytes");
        end
    endtask

    task run_config(input real wh, input real rh);
        begin
            wr_half = wh;
            rd_half = rh;
            $display("Write clock %0.1f MHz, read clock %0.1f MHz", 500.0 / wh, 500.0 / rh);
            reset_both;
            traffic(2000, 50, 50);
            $display("  random traffic, 50%% / 50%%: 2000 bytes");
            traffic(2000, 90, 20);
            $display("  random traffic, writer fast, reader slow: 2000 bytes");
            traffic(2000, 20, 90);
            $display("  random traffic, writer slow, reader fast: 2000 bytes");
            fill_and_drain;
            reset_mid_traffic;
        end
    endtask

    initial begin
        #20000000;
        $display("ERROR: timeout, the FIFO stopped moving");
        $display("TEST FAILED");
        $finish;
    end

    initial begin
        run_config(46.7, 5.0);
        run_config(5.0, 46.7);
        run_config(5.0, 6.3);
        if (errors == 0)
            $display("TEST PASSED: 0 errors");
        else
            $display("TEST FAILED: %0d errors", errors);
        $finish;
    end

endmodule
