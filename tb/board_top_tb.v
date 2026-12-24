`timescale 1ns / 1ps

// The board from the outside: 50 MHz oscillator, KEY1, the SPI pins and the two LEDs.
// CNT_W is small here so the LEDs blink in microseconds instead of seconds.
module board_top_tb;

    localparam CNT_W = 10;
    localparam real FAST_HALF  = 640.0;    // 2^6 clocks of 10 ns
    localparam real SLOW_HALF  = 5120.0;   // 2^9 clocks
    localparam real ALIVE_HALF = 2560.0;   // 2^8 clocks

    reg  clk_50 = 0;
    reg  key_n = 1;
    reg  sclk = 0;
    reg  cs_n;
    reg  mosi = 0;
    wire miso;
    wire led_status_n, led_alive_n;

    always #10 clk_50 = ~clk_50;

    board_top #(.CNT_W(CNT_W)) dut (
        .clk_50(clk_50), .key_n(key_n),
        .sclk(sclk), .cs_n(cs_n), .mosi(mosi), .miso(miso),
        .led_status_n(led_status_n), .led_alive_n(led_alive_n)
    );

    integer errors = 0;

    task fail(input [8*48-1:0] what);
        begin
            errors = errors + 1;
            $display("ERROR at %0.1f ns: %0s", $realtime, what);
        end
    endtask

    // ---------------- the Raspberry Pi: SPI mode 0 ----------------
    real half = 50.0;
    reg [7:0] rx, status;

    task cs_low;  begin cs_n = 0; #(half); end endtask
    task cs_high; begin #(half); cs_n = 1; #1000; end endtask

    task xfer(input [7:0] tx);
        integer b;
        begin
            for (b = 7; b >= 0; b = b - 1) begin
                mosi = tx[b];
                #(half);
                sclk = 1;
                rx[b] = miso;
                #(half);
                sclk = 0;
            end
        end
    endtask

    task send_cmd(input [7:0] c);
        begin half = 50.0; cs_low; xfer(c); cs_high; end
    endtask

    task check_status(input [7:0] exp);
        begin
            half = 50.0;
            cs_low; xfer(8'h10); xfer(8'h00); status = rx; cs_high;
            if (status !== exp) begin
                fail("wrong status byte");
                $display("  got %h, expected %h", status, exp);
            end
        end
    endtask

    // MISO must be released whenever chip select is high, and driven when it is low
    integer released = 0;
    always @(negedge clk_50) begin
        if (cs_n && miso !== 1'bz) fail("MISO driven while CS is high");
        if (cs_n && miso === 1'bz) released = released + 1;
        if (!cs_n && miso === 1'bz) fail("MISO released while CS is low");
    end

    // ---------------- LEDs ----------------
    function near(input real a, input real b);
        near = (a - b < 1.0) && (b - a < 1.0);
    endfunction

    real t0, t1, t2;
    task check_blink(input real exp_half, input [8*48-1:0] what);
        begin
            @(led_status_n);
            @(led_status_n) t0 = $realtime;
            @(led_status_n) t1 = $realtime;
            @(led_status_n) t2 = $realtime;
            if (!near(t1 - t0, exp_half) || !near(t2 - t1, exp_half)) fail(what);
            else $display("  %0s: D4 changes every %0.0f ns", what, t1 - t0);
        end
    endtask

    // D4 must hold one level for longer than a slow blink
    task check_steady(input lit, input [8*48-1:0] what);
        integer n, bad;
        begin
            bad = 0;
            for (n = 0; n < 1200; n = n + 1) begin
                @(negedge clk_50);
                if (led_status_n !== ~lit) bad = bad + 1;
            end
            if (bad != 0) fail(what);
            else if (lit) $display("  %0s: D4 on", what);
            else          $display("  %0s: D4 off", what);
        end
    endtask

    // ---------------- test ----------------
    integer n, edges, bad_bytes;

    always @(posedge dut.clk) edges = edges + 1;

    initial begin
        #5000000;
        $display("ERROR: timeout");
        $display("TEST FAILED");
        $finish;
    end

    initial begin
        edges = 0;
        // 1. Reset is held until the MMCM locks
        #1 cs_n = 1;
        wait (dut.locked === 1'b1);
        if (dut.rst_n === 1'b1) fail("reset released before the clock was stable");
        if (led_status_n === 1'b0 || led_alive_n === 1'b0) fail("LEDs not off in reset");
        wait (dut.rst_n === 1'b1);
        $display("Clock locked, reset released at %0.1f ns", $realtime);

        // A simulator can miss a reset edge at time 0 (a real FPGA powers up with every
        // flop at 0), so press KEY1 once to give the whole design a clean reset
        @(negedge clk_50); #2.5;
        key_n = 0;
        #200;
        key_n = 1;
        #200;
        if (dut.rst_n !== 1'b1) fail("reset not released after KEY1");

        // 2. 100 MHz: 2000 core clocks in 1000 oscillator clocks
        @(negedge clk_50);
        #2.5;
        edges = 0;
        #20000;
        $display("Core clocks in 20 us: %0d", edges);
        if (edges < 1999 || edges > 2001) fail("the core clock is not 100 MHz");

        // 3. Idle: D4 off, heartbeat running, status through the pins
        check_steady(0, "Idle");
        @(led_alive_n) t0 = $realtime;
        @(led_alive_n) t1 = $realtime;
        if (!near(t1 - t0, ALIVE_HALF)) fail("wrong heartbeat");
        else $display("  Heartbeat: D5 changes every %0.0f ns", t1 - t0);
        // back onto the oscillator grid, 2.5 ns off the core clock edges
        @(negedge clk_50); #2.5;
        check_status(8'hA1);

        // 4. A bad command: slow blink
        send_cmd(8'h55);
        check_blink(SLOW_HALF, "Error");
        @(negedge clk_50); #2.5;
        check_status(8'hA3);

        // 5. START_SCAN clears the error: fast blink
        send_cmd(8'h03);
        check_blink(FAST_HALF, "Running");
        @(negedge clk_50); #2.5;

        // 6. Wait for the grid wipe, then read the grid. Nothing was carved, so every byte is FF.
        //    The address is moved close to the end to keep the run short (the full read is
        //    checked in scanner_top_tb).
        #400000;
        check_status(8'hA1);
        half = 20.0;
        bad_bytes = 0;
        cs_low;
        xfer(8'h11);
        for (n = 0; n < 100; n = n + 1) begin
            if (n == 50) dut.u_top.u_spi.grid_addr = 15'd32718;
            xfer(8'h00);
            if (rx !== 8'hFF) bad_bytes = bad_bytes + 1;
        end
        cs_high;
        $display("Grid read: %0d wrong bytes of 100", bad_bytes);
        if (bad_bytes != 0) fail("wrong grid data");
        check_steady(1, "Finished");
        @(negedge clk_50); #2.5;

        // 7. An error wins over finished
        send_cmd(8'h55);
        check_blink(SLOW_HALF, "Error after finished");
        @(negedge clk_50); #2.5;

        // 8. KEY1 while running: everything off, then back to idle
        send_cmd(8'h03);
        check_blink(FAST_HALF, "Running again");
        @(negedge clk_50); #2.5;
        $display("KEY1 pressed at %0.1f ns", $realtime);
        key_n = 0;
        #100;
        for (n = 0; n < 1000; n = n + 1) begin
            @(negedge clk_50);
            if (dut.rst_n !== 1'b0 || led_status_n !== 1'b1 || led_alive_n !== 1'b1) begin
                fail("not in reset while KEY1 is pressed");
                n = 1000;
            end
        end
        #2.5;
        key_n = 1;
        $display("KEY1 released at %0.1f ns", $realtime);
        check_steady(0, "Idle after KEY1");
        @(negedge clk_50); #2.5;
        check_status(8'hA1);

        if (released == 0) fail("MISO was never released");
        if (errors == 0) $display("TEST PASSED: 0 errors");
        else             $display("TEST FAILED: %0d errors", errors);
        $finish;
    end

endmodule
