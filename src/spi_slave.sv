/// SPI slave, receive only, MSB first.
///
/// While CS_N is low, the bits on MOSI are shifted in at the sampling edges of
/// SCLK. Each time WIDTH bits have been collected, the frame appears on
/// `o_data` together with a one-clock `o_valid`. The first bit received ends up
/// in o_data[WIDTH - 1]. Several frames may be sent back to back under one
/// CS_N assertion. Raising CS_N in the middle of a frame discards the partial
/// frame and reports it with a one-clock `o_abort`.
///
/// `o_data` is the shift register itself, so it holds the frame only until
/// the next sampling edge of SCLK; latch it at `o_valid` if it is needed
/// longer. Between frames (CS_N high) it keeps the last frame.
///
/// SCLK, CS_N and MOSI are asynchronous to `i_clk` and are oversampled through
/// two-stage synchronizers, so each SCLK level has to last at least two
/// system clocks plus margin, i.e. in practice f_sclk <= f_clk / 6.
/// Every input reaches the logic three clocks later than it arrived.
///
/// SPI mode (CPOL, CPHA), same convention as spi_master:
///   CPOL: idle level of SCLK.
///   CPHA = 0: MOSI is sampled on the leading edges.
///   CPHA = 1: MOSI is sampled on the trailing edges.
/// Hence MOSI is sampled on the rising edge when CPOL == CPHA (modes 0 and 3)
/// and on the falling edge otherwise (modes 1 and 2).
module l6_spi_slave #(
    parameter int unsigned WIDTH = 2000, // bits per frame, >= 2
    parameter bit          CPOL  = 1'b0,
    parameter bit          CPHA  = 1'b0
) (
    input  var logic             i_clk  ,
    input  var logic             i_rst  ,
    input  var logic             i_sclk ,
    input  var logic             i_cs_n ,
    input  var logic             i_mosi ,
    output var logic             o_busy , // CS_N is asserted (after synchronization)
    output var logic             o_valid, // one clock, o_data holds a complete frame
    output var logic [WIDTH-1:0] o_data , // frame received, first bit at the MSB
    output var logic             o_abort // one clock, CS_N rose in the middle of a frame
);
    localparam int unsigned CNTW = $clog2(WIDTH);

    // [0], [1]: synchronizer, [2]: previous value of [1] for edge detection.
    logic [3-1:0]     sclk_sr;
    logic [3-1:0]     csn_sr ;
    logic [2-1:0]     mosi_sr;
    logic [CNTW-1:0]  cnt    ; // bits of the current frame received so far
    logic [WIDTH-1:0] rx     ;
    logic             valid  ;
    logic             abort  ;

    logic selected; always_comb selected = ~csn_sr[1];
    logic released; always_comb released = csn_sr[2:1] == 2'b01;
    logic rise    ; always_comb rise     = sclk_sr[2:1] == 2'b01;
    logic fall    ; always_comb fall     = sclk_sr[2:1] == 2'b10;
    logic sample  ; always_comb sample   = ((CPOL == CPHA) ? ( rise ) : ( fall ));

    always_ff @ (posedge i_clk, negedge i_rst) begin
        if (!i_rst) begin
            sclk_sr <= {3{CPOL}};
            csn_sr  <= '1;
            mosi_sr <= '0;
            cnt     <= '0;
            rx      <= '0;
            valid   <= 1'b0;
            abort   <= 1'b0;
        end else begin
            sclk_sr <= {sclk_sr[1:0], i_sclk};
            csn_sr  <= {csn_sr[1:0], i_cs_n};
            mosi_sr <= {mosi_sr[0], i_mosi};
            valid   <= 1'b0;
            abort   <= 1'b0;
            if (released) begin
                abort <= cnt != '0;
                cnt   <= '0;
            end else if (selected && sample) begin
                rx <= {rx[WIDTH - 2:0], mosi_sr[1]};
                if (cnt == CNTW'((WIDTH - 1))) begin
                    cnt   <= '0;
                    valid <= 1'b1;
                end else begin
                    cnt <= cnt + (1);
                end
            end
        end
    end

    always_comb o_busy  = selected;
    always_comb o_valid = valid;
    always_comb o_data  = rx;
    always_comb o_abort = abort;
endmodule
//# sourceMappingURL=spi_slave.sv.map
