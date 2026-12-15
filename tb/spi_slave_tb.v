`timescale 1ns / 1ps

module spi_slave_tb;

    reg         rst_n = 0;
    reg         sclk = 0;
    reg         cs_n = 1;
    reg         mosi = 0;
    wire        miso;
    wire        miso_oe;
    wire        rx_valid;
    wire [7:0]  rx_byte;
    wire [14:0] grid_addr;
    reg  [7:0]  grid_data;
    reg         st_buf_free = 0;
    reg         st_overflow = 0;
    reg         st_busy = 0;
    reg         st_clear_busy = 0;

    spi_slave dut (
        .rst_n(rst_n), .sclk(sclk), .cs_n(cs_n), .mosi(mosi), .miso(miso), .miso_oe(miso_oe),
        .rx_valid(rx_valid), .rx_byte(rx_byte), .grid_addr(grid_addr), .grid_data(grid_data),
        .st_buf_free(st_buf_free), .st_overflow(st_overflow), .st_busy(st_busy), .st_clear_busy(st_clear_busy)
    );

    integer errors = 0;
    real    half = 50.0;   // SCLK half period: 50 ns = 10 MHz

    // Own random generator (32-bit LCG), so every simulator sees the same data
    reg [31:0] lcg = 32'd7;
    task next_rand(output [7:0] r);
        begin
            lcg = lcg * 32'd1103515245 + 32'd12345;
            r   = lcg[23:16];
        end
    endtask

    // ---------------- voxel grid model: read port with 1 clock latency, like voxel_grid ----------------
    reg [7:0] grid_mem [0:32767];
    always @(posedge sclk) grid_data <= grid_mem[grid_addr];

    // ---------------- receive checker: what the FIFO would capture ----------------
    reg [7:0] exp_fwd [0:65535];
    integer   exp_n = 0;
    integer   got_n = 0;

    always @(posedge sclk) begin
        if (rx_valid) begin
            if (got_n >= exp_n) begin
                errors = errors + 1;
                $display("ERROR at %0t: forwarded byte %h that should not be forwarded", $time, rx_byte);
            end else if (rx_byte !== exp_fwd[got_n % 65536]) begin
                errors = errors + 1;
                $display("ERROR at %0t: forwarded %h, expected %h (byte #%0d)", $time, rx_byte, exp_fwd[got_n % 65536], got_n);
            end
            got_n = got_n + 1;
        end
    end

    // ---------------- pin rules ----------------
    // MISO may only change while SCLK is low (it changes on the falling edge), and
    // miso_oe must follow chip select exactly.
    always @(miso) begin
        if (miso_oe && sclk !== 1'b0 && $realtime > 0) begin
            errors = errors + 1;
            $display("ERROR at %0t: MISO changed while SCLK is high", $time);
        end
    end

    always @(cs_n or miso_oe) begin
        #0;
        if (miso_oe !== ~cs_n && $realtime > 0) begin
            errors = errors + 1;
            $display("ERROR at %0t: miso_oe = %b with cs_n = %b", $time, miso_oe, cs_n);
        end
    end

    // ---------------- SPI master (the Raspberry Pi) ----------------
    task cs_low;
        begin
            cs_n = 0;
            #(half);
        end
    endtask

    task cs_high;
        begin
            #(half);
            cs_n = 1;
            #(4 * half);
        end
    endtask

    // One byte, mode 0, MSB first: MOSI set while SCLK is low, MISO read on the rising edge
    task xfer(input [7:0] tx, input forward, output [7:0] rx);
        integer b;
        begin
            if (forward) begin
                exp_fwd[exp_n % 65536] = tx;
                exp_n = exp_n + 1;
            end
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

    // A cut-off byte: only some bits, then chip select goes high
    task partial(input [7:0] tx, input integer bits);
        integer b;
        begin
            for (b = 7; b > 7 - bits; b = b - 1) begin
                mosi = tx[b];
                #(half);
                sclk = 1;
                #(half);
                sclk = 0;
            end
        end
    endtask

    // ---------------- tests ----------------
    reg [7:0] rx;

    task send_command(input [7:0] cmd, input integer n_payload);
        integer i;
        reg [7:0] r;
        begin
            cs_low;
            xfer(cmd, 1'b1, rx);
            for (i = 0; i < n_payload; i = i + 1) begin
                next_rand(r);
                xfer(r, 1'b1, rx);
            end
            cs_high;
        end
    endtask

    task read_status(input integer n_bytes);
        integer i;
        reg [7:0] expect;
        begin
            expect = {4'hA, st_clear_busy, st_busy, st_overflow, st_buf_free};
            cs_low;
            xfer(8'h10, 1'b0, rx);
            for (i = 0; i < n_bytes; i = i + 1) begin
                xfer(8'h00, 1'b0, rx);
                if (rx !== expect) begin
                    errors = errors + 1;
                    $display("ERROR at %0t: status byte %h, expected %h", $time, rx, expect);
                end
            end
            cs_high;
        end
    endtask

    task read_grid(input integer n_bytes);
        integer i;
        begin
            cs_low;
            xfer(8'h11, 1'b0, rx);
            for (i = 0; i < n_bytes; i = i + 1) begin
                xfer(8'h00, 1'b0, rx);
                if (rx !== grid_mem[i % 32768]) begin
                    errors = errors + 1;
                    if (errors < 10)
                        $display("ERROR at %0t: grid byte %0d = %h, expected %h", $time, i, rx, grid_mem[i % 32768]);
                end
            end
            cs_high;
        end
    endtask

    task set_status(input [3:0] s);
        begin
            {st_clear_busy, st_busy, st_overflow, st_buf_free} = s;
            #37;
        end
    endtask

    task run_suite;
        integer i;
        begin
            // Commands and payload that go to the FIFO, including the command byte itself
            send_command(8'h01, 20);
            send_command(8'h02, 12);
            send_command(8'h03, 0);
            $display("  forwarded commands: %0d bytes so far", got_n);

            // Status: every combination, two status bytes per read
            for (i = 0; i < 16; i = i + 1) begin
                set_status(i);
                read_status(2);
            end
            $display("  status read for all 16 combinations");

            // A short grid read, then a new one must start again at byte 0
            read_grid(100);
            read_grid(40);
            $display("  grid reads restart at byte 0");

            // Chip select released in the middle of a byte, then normal traffic
            cs_low;
            xfer(8'h01, 1'b1, rx);
            partial(8'hFF, 5);
            cs_high;
            send_command(8'h04, 6);
            cs_low;
            partial(8'h10, 3);
            cs_high;
            set_status(4'b1010);
            read_status(1);
            $display("  chip select released mid-byte, link stays in step");

            // Back to back transactions with the shortest gap
            for (i = 0; i < 5; i = i + 1) begin
                cs_low;
                xfer(8'h05, 1'b1, rx);
                xfer(i, 1'b1, rx);
                #(half);
                cs_n = 1;
                #(half);
            end
            $display("  back-to-back transactions");
        end
    endtask

    integer k;
    reg [7:0] r0;

    initial begin
        for (k = 0; k < 32768; k = k + 1) begin
            next_rand(r0);
            grid_mem[k] = r0;
        end

        #100;
        rst_n = 1;
        #100;

        $display("SCLK 10 MHz");
        half = 50.0;
        run_suite;
        read_grid(32768);
        $display("  full grid read: 32768 bytes");

        $display("SCLK 25 MHz");
        half = 20.0;
        run_suite;

        // Reset in the middle of a transfer, then normal traffic
        cs_low;
        xfer(8'h01, 1'b1, rx);
        partial(8'h55, 4);
        rst_n = 0;
        #50;
        rst_n = 1;
        cs_n = 1;
        #(4 * half);
        send_command(8'h06, 3);
        read_grid(10);
        $display("  reset in the middle of a transfer");

        if (got_n != exp_n) begin
            errors = errors + 1;
            $display("ERROR: %0d bytes forwarded, expected %0d", got_n, exp_n);
        end
        $display("Forwarded bytes checked: %0d", got_n);

        if (errors == 0)
            $display("TEST PASSED: 0 errors");
        else
            $display("TEST FAILED: %0d errors", errors);
        $finish;
    end

endmodule
