`timescale 1ns / 1ps

module mask_buffer_tb;

    reg        clk = 0;
    reg        rst_n = 0;
    reg        clear = 0;
    reg        in_valid = 0;
    reg        in_sof = 0;
    reg        in_mask = 0;
    reg  [6:0] rd_u = 0;
    reg  [6:0] rd_v = 0;
    reg        rd_done = 0;
    wire       rd_mask;
    wire       frame_ready;
    wire       rd_bank;
    wire       buf_free;
    wire       overflow;

    mask_buffer dut (
        .clk(clk), .rst_n(rst_n), .clear(clear),
        .in_valid(in_valid), .in_sof(in_sof), .in_mask(in_mask),
        .rd_u(rd_u), .rd_v(rd_v), .rd_mask(rd_mask), .rd_done(rd_done),
        .frame_ready(frame_ready), .rd_bank(rd_bank),
        .buf_free(buf_free), .overflow(overflow)
    );

    always #5 clk = ~clk;

    integer errors = 0;

    // Asymmetric test pattern: different for every frame, and u/v swaps change it
    function pattern(input integer frame, input integer u, input integer v);
        begin
            pattern = ((u * 5 + v * 3 + frame * 7) % 4) < 2;
        end
    endfunction

    task write_frame(input integer frame, input integer count, input with_gaps);
        integer p;
        begin
            for (p = 0; p < count; p = p + 1) begin
                if (with_gaps && ($random % 4 == 0)) begin
                    @(negedge clk);
                    in_valid = 0;
                    in_sof   = 0;
                end
                @(negedge clk);
                in_valid = 1;
                in_sof   = (p == 0);
                in_mask  = pattern(frame, p % 128, p / 128);
            end
            @(negedge clk);
            in_valid = 0;
            in_sof   = 0;
        end
    endtask

    // Reads every pixel. The result for an address is checked one clock later,
    // so a wrong read latency is also an error.
    task read_frame(input integer frame);
        integer p, bad;
        reg exp;
        begin
            bad = 0;
            for (p = 0; p <= 16384; p = p + 1) begin
                @(negedge clk);
                if (p > 0) begin
                    exp = pattern(frame, (p - 1) % 128, (p - 1) / 128);
                    if (rd_mask !== exp) begin
                        bad = bad + 1;
                        if (bad <= 5)
                            $display("ERROR frame %0d: u=%0d v=%0d exp %b got %b",
                                     frame, (p - 1) % 128, (p - 1) / 128, exp, rd_mask);
                    end
                end
                if (p < 16384) begin
                    rd_u = p % 128;
                    rd_v = p / 128;
                end
            end
            errors = errors + bad;
            $display("  read frame %0d: %0d mismatches", frame, bad);
        end
    endtask

    task pulse_done;
        begin
            @(negedge clk);
            rd_done = 1;
            @(negedge clk);
            rd_done = 0;
        end
    endtask

    task pulse_clear;
        begin
            @(negedge clk);
            clear = 1;
            @(negedge clk);
            clear = 0;
        end
    endtask

    task check(input [8*32-1:0] name, input actual, input expected);
        begin
            if (actual !== expected) begin
                errors = errors + 1;
                $display("ERROR: %0s is %b, expected %b", name, actual, expected);
            end
        end
    endtask

    initial begin
        repeat (3) @(negedge clk);
        rst_n = 1;

        $display("Test 1: write one frame, read it back");
        write_frame(1, 16383, 0);
        check("frame_ready before last pixel", frame_ready, 0);
        @(negedge clk); in_valid = 1; in_sof = 0; in_mask = pattern(1, 127, 127);
        @(negedge clk); in_valid = 0;
        check("frame_ready", frame_ready, 1);
        check("rd_bank", rd_bank, 0);
        check("buf_free", buf_free, 1);
        read_frame(1);

        $display("Test 2: write frame 2 while reading frame 1, with gaps");
        fork
            write_frame(2, 16384, 1);
            read_frame(1);
        join
        repeat (2) @(negedge clk);
        check("buf_free with both banks full", buf_free, 0);
        pulse_done;
        check("rd_bank after rd_done", rd_bank, 1);
        check("frame_ready after rd_done", frame_ready, 1);
        check("buf_free after rd_done", buf_free, 1);
        read_frame(2);

        $display("Test 3: both banks full, extra frame is dropped");
        write_frame(3, 16384, 0);
        check("buf_free", buf_free, 0);
        check("overflow before drop", overflow, 0);
        write_frame(4, 16384, 0);
        check("overflow after drop", overflow, 1);
        read_frame(2);
        pulse_done;
        check("overflow stays set", overflow, 1);
        read_frame(3);

        $display("Test 4: clear");
        pulse_clear;
        check("frame_ready after clear", frame_ready, 0);
        check("buf_free after clear", buf_free, 1);
        check("overflow after clear", overflow, 0);
        check("rd_bank after clear", rd_bank, 0);
        pulse_done;
        check("rd_bank after rd_done with no frame", rd_bank, 0);

        $display("Test 5: half a frame, then a new frame start");
        write_frame(6, 5000, 0);
        check("frame_ready after half frame", frame_ready, 0);
        write_frame(5, 16384, 1);
        check("frame_ready", frame_ready, 1);
        read_frame(5);

        if (errors == 0)
            $display("TEST PASSED: 0 errors");
        else
            $display("TEST FAILED: %0d errors", errors);
        $finish;
    end

endmodule
