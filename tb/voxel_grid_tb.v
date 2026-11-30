`timescale 1ns / 1ps

module voxel_grid_tb;

    reg         clk = 0;
    reg         rd_clk = 0;
    reg         rst_n = 0;
    reg         clear_start = 0;
    reg         carve_valid = 0;
    reg  [5:0]  carve_i = 0, carve_j = 0, carve_k = 0;
    reg  [14:0] rd_addr = 0;
    wire        clear_busy;
    wire [7:0]  rd_data;

    voxel_grid dut (
        .clk(clk), .rst_n(rst_n),
        .clear_start(clear_start), .clear_busy(clear_busy),
        .carve_valid(carve_valid), .carve_i(carve_i), .carve_j(carve_j), .carve_k(carve_k),
        .rd_clk(rd_clk), .rd_addr(rd_addr), .rd_data(rd_data)
    );

    real rd_half = 5.0;                  // 100 MHz, later 37 MHz
    always #5 clk = ~clk;
    always #(rd_half) rd_clk = ~rd_clk;

    // Testbench copy of the grid: index = k*4096 + j*64 + i
    reg     model [0:262143];
    integer errors = 0;
    integer n;

    task carve(input integer i, input integer j, input integer k);
        begin
            @(negedge clk);
            carve_valid = 1;
            carve_i = i;
            carve_j = j;
            carve_k = k;
            if (!clear_busy)
                model[k * 4096 + j * 64 + i] = 0;
        end
    endtask

    task idle(input integer cycles);
        integer c;
        begin
            for (c = 0; c < cycles; c = c + 1) begin
                @(negedge clk);
                carve_valid = 0;
            end
        end
    endtask

    task do_clear;
        integer busy_cycles;
        begin
            @(negedge clk);
            clear_start = 1;
            @(negedge clk);
            clear_start = 0;
            busy_cycles = 0;
            while (clear_busy) begin
                busy_cycles = busy_cycles + 1;
                @(negedge clk);
            end
            if (busy_cycles != 32768) begin
                errors = errors + 1;
                $display("ERROR: clear_busy lasted %0d clocks, expected 32768", busy_cycles);
            end
            for (n = 0; n < 262144; n = n + 1)
                model[n] = 1;
        end
    endtask

    // Reads all 32,768 bytes; each byte is checked one rd_clk after its address
    task read_all(input [8*24-1:0] name);
        integer a, b, bad, i, j, k;
        reg [7:0] exp;
        begin
            bad = 0;
            for (a = 0; a <= 32768; a = a + 1) begin
                @(negedge rd_clk);
                if (a > 0) begin
                    for (b = 0; b < 8; b = b + 1) begin
                        i = 8 * ((a - 1) % 8) + b;
                        j = ((a - 1) / 8) % 64;
                        k = (a - 1) / 512;
                        exp[b] = model[k * 4096 + j * 64 + i];
                    end
                    if (rd_data !== exp) begin
                        bad = bad + 1;
                        if (bad <= 5)
                            $display("ERROR %0s: byte %0d exp %b got %b", name, a - 1, exp, rd_data);
                    end
                end
                if (a < 32768)
                    rd_addr = a;
            end
            errors = errors + bad;
            $display("  %0s: %0d bad bytes", name, bad);
        end
    endtask

    integer i, j, k;
    real    di, dj, dk;

    initial begin
        idle(3);
        rst_n = 1;

        $display("Test 1: clear, all voxels must be 1");
        do_clear;
        read_all("after clear");

        $display("Test 2: carve one voxel (13, 7, 50)");
        carve(13, 7, 50);
        idle(2);
        read_all("one voxel");

        $display("Test 3: carve a sphere with a notch");
        for (n = 0; n < 262144; n = n + 1) begin
            i = n % 64;
            j = (n / 64) % 64;
            k = n / 4096;
            di = i - 31.5; dj = j - 31.5; dk = k - 31.5;
            if (di * di + dj * dj + dk * dk > 24.0 * 24.0 || (i > 40 && j < 20))
                carve(i, j, k);
            else
                idle(1);
        end
        idle(2);
        read_all("sphere");

        $display("Test 4: carve the same voxels again");
        carve(13, 7, 50);
        carve(13, 7, 50);
        carve(0, 0, 0);
        carve(63, 63, 63);
        idle(2);
        read_all("carve twice");

        $display("Test 5: read back with a 37 MHz read clock");
        rd_half = 13.5;
        read_all("37 MHz read");
        rd_half = 5.0;

        $display("Test 6: clear after carving, carves during clear are ignored");
        @(negedge clk);
        clear_start = 1;
        @(negedge clk);
        clear_start = 0;
        for (n = 0; n < 100; n = n + 1)
            carve(n % 64, 5, 9);
        idle(1);
        while (clear_busy)
            @(negedge clk);
        for (n = 0; n < 262144; n = n + 1)
            model[n] = 1;
        read_all("clear after carve");

        $display("Test 7: reset in the middle of a clear");
        carve(20, 20, 20);
        idle(1);
        @(negedge clk);
        clear_start = 1;
        @(negedge clk);
        clear_start = 0;
        idle(1000);
        rst_n = 0;
        idle(2);
        if (clear_busy !== 0) begin
            errors = errors + 1;
            $display("ERROR: clear_busy not cleared by reset");
        end
        rst_n = 1;
        do_clear;
        read_all("clear after reset");

        if (errors == 0)
            $display("TEST PASSED: 0 errors");
        else
            $display("TEST FAILED: %0d errors", errors);
        $finish;
    end

endmodule
