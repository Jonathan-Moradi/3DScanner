module board_top #(
    parameter CNT_W = 27            // LED counter width; the testbench uses a small one
) (
    input  wire clk_50,             // on-board 50 MHz oscillator
    input  wire key_n,              // KEY1, low while pressed: reset
    // SPI from the Raspberry Pi
    input  wire sclk,
    input  wire cs_n,
    input  wire mosi,
    output wire miso,
    // LEDs, lit when low
    output reg  led_status_n,       // D4: off idle, fast blink running, on finished, slow blink error
    output reg  led_alive_n         // D5: heartbeat
);

    // ---------------- 50 MHz in, 100 MHz out ----------------
    wire clk_mmcm, clk, clk_fb, locked;

    MMCME2_BASE #(
        .CLKIN1_PERIOD(20.0),
        .DIVCLK_DIVIDE(1),
        .CLKFBOUT_MULT_F(20.0),     // 50 MHz x 20 = 1000 MHz inside the MMCM
        .CLKOUT0_DIVIDE_F(10.0)     // 1000 MHz / 10 = 100 MHz
    ) u_mmcm (
        .CLKIN1(clk_50), .CLKFBIN(clk_fb), .CLKFBOUT(clk_fb), .CLKFBOUTB(),
        .CLKOUT0(clk_mmcm), .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(),
        .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
        .LOCKED(locked), .PWRDWN(1'b0), .RST(1'b0)
    );

    BUFG u_bufg (.I(clk_mmcm), .O(clk));

    // ---------------- reset ----------------
    // Held until the clock is stable and KEY1 is released, then released on a clock edge
    reg rst_sync1, rst_sync2, rst_n;

    always @(posedge clk or negedge locked) begin
        if (!locked) begin
            rst_sync1 <= 1'b0;
            rst_sync2 <= 1'b0;
            rst_n     <= 1'b0;
        end else begin
            rst_sync1 <= key_n;
            rst_sync2 <= rst_sync1;
            rst_n     <= rst_sync2;
        end
    end

    // ---------------- the design ----------------
    wire miso_out, miso_oe;
    wire ind_running, ind_done, ind_error;

    scanner_top u_top (
        .clk(clk), .rst_n(rst_n),
        .sclk(sclk), .cs_n(cs_n), .mosi(mosi), .miso(miso_out), .miso_oe(miso_oe),
        .ind_running(ind_running), .ind_done(ind_done), .ind_error(ind_error)
    );

    assign miso = miso_oe ? miso_out : 1'bz;

    // ---------------- LEDs ----------------
    reg  [CNT_W-1:0] led_cnt;
    wire blink_slow = led_cnt[CNT_W-1];   // 0.75 Hz
    wire heartbeat  = led_cnt[CNT_W-2];   // 1.5 Hz
    wire blink_fast = led_cnt[CNT_W-4];   // 6 Hz

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            led_cnt      <= {CNT_W{1'b0}};
            led_status_n <= 1'b1;
            led_alive_n  <= 1'b1;
        end else begin
            led_cnt     <= led_cnt + 1'b1;
            led_alive_n <= ~heartbeat;
            if (ind_error)
                led_status_n <= ~blink_slow;
            else if (ind_running)
                led_status_n <= ~blink_fast;
            else
                led_status_n <= ~ind_done;
        end
    end

endmodule
