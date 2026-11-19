/// SPI slave with 64-bit frames, MSB first (prd-mpe/02/02.08.md, "2.8.
/// Output SPI Frame", and mom/2026-09-02.md: one 64-bit frame, no byte
/// enables).
///
/// A frame is 64 bits under one CS_N assertion: a 32-bit command followed by
/// 32 bits of data. Bit 63 is sent first.
///
///   63      RW       1 = read, 0 = write
///   62      INC      reserved (burst transfer, not specified yet), ignored
///   61:58   BE       reserved (byte enables, dropped by mom/2026-09-02.md),
///                    ignored
///   57:32   ADDRESS  word address; the byte address is {ADDRESS, 2'b00}
///   31:0    DATA     write data (write), don't care (read)
///
/// MISO sends 0 during the command. During the data it sends the word read
/// (read) or 0 (write; there is no status word yet).
///
/// Read: once the command has come in, `o_rd` is raised for one clock with
/// `o_addr`; the word at that address has to be on `i_rdata` on the next
/// clock, and is sent on MISO from the first data bit on.
/// Write: once the whole frame has come in, `o_wr` is raised for one clock
/// with `o_addr` and `o_wdata`.
/// Every complete frame, read or write, also appears on `o_data` with a
/// one-clock `o_valid` (at the same clock as o_wr). Several frames may be sent
/// back to back under one CS_N assertion. Raising CS_N in the middle of a
/// frame discards it (a write is not done; a read may have been) and reports
/// it with a one-clock `o_abort`.
///
/// `o_addr` holds until the next command. `o_data` and `o_wdata` are the
/// shift register itself, so they hold the frame only until the next sampling
/// edge of SCLK; latch them at `o_valid` / `o_wr` if they are needed longer.
///
/// SCLK, CS_N and MOSI are asynchronous to `i_clk` and are oversampled through
/// two-stage synchronizers, so each SCLK level has to last at least two
/// system clocks plus margin, i.e. in practice f_sclk <= f_clk / 6.
/// Every input reaches the logic three clocks later than it arrived.
///
/// MISO is changed right after the slave samples MOSI, so the next bit is on
/// MISO a full SCLK period before the master samples it: at most three clocks
/// after the sampling edge, five for the first data bit of a read (o_rd and
/// i_rdata take two clocks). At f_sclk = f_clk / 6 that leaves one clock for
/// the pads and the board at the first data bit; f_sclk <= f_clk / 8 is
/// advised for reads. `o_miso_oe` is high while CS_N is asserted, for a
/// tri-state pad.
///
/// SPI mode (CPOL, CPHA), same convention as spi_master:
///   CPOL: idle level of SCLK.
///   CPHA = 0: MOSI and MISO are sampled on the leading edges.
///   CPHA = 1: MOSI and MISO are sampled on the trailing edges.
/// Hence MOSI is sampled on the rising edge when CPOL == CPHA (modes 0 and 3)
/// and on the falling edge otherwise (modes 1 and 2).
module l6_m01 #(
    parameter bit CPOL = 1'b0,
    parameter bit CPHA = 1'b0
) (
    input  var logic          i_clk    ,
    input  var logic          i_rst    ,
    input  var logic          i_sclk   ,
    input  var logic          i_cs_n   ,
    input  var logic          i_mosi   ,
    output var logic          o_miso   ,
    output var logic          o_miso_oe, // CS_N is asserted (after synchronization)
    output var logic          o_busy   , // CS_N is asserted (after synchronization)
    output var logic          o_rd     , // one clock, a read of o_addr
    input  var logic [32-1:0] i_rdata  , // word read, the clock after o_rd
    output var logic          o_wr     , // one clock, a write of o_wdata to o_addr
    output var logic [28-1:0] o_addr   , // byte address, bits 1:0 are 0
    output var logic [32-1:0] o_wdata  , // write data, valid at o_wr
    output var logic          o_valid  , // one clock, o_data holds a complete frame
    output var logic [64-1:0] o_data   , // frame received, first bit at the MSB
    output var logic          o_abort   // one clock, CS_N rose in the middle of a frame
);
    // [0], [1]: synchronizer, [2]: previous value of [1] for edge detection.
    logic [3-1:0]  sclk_sr;
    logic [3-1:0]  csn_sr ;
    logic [2-1:0]  mosi_sr;
    logic [6-1:0]  cnt    ; // bits of the current frame received so far
    logic [64-1:0] rx     ;
    logic [32-1:0] tx     ; // MISO is tx[31]
    logic [26-1:0] addr   ;
    logic          rd     ;
    logic          rd_d   ; // i_rdata is valid
    logic          wr     ;
    logic          valid  ;
    logic          abort  ;

    logic          selected; always_comb selected = ~csn_sr[1];
    logic          released; always_comb released = csn_sr[2:1] == 2'b01;
    logic          rise    ; always_comb rise     = sclk_sr[2:1] == 2'b01;
    logic          fall    ; always_comb fall     = sclk_sr[2:1] == 2'b10;
    logic          sample  ; always_comb sample   = ((CPOL == CPHA) ? ( rise ) : ( fall ));
    logic [64-1:0] rx_next ; always_comb rx_next  = {rx[62:0], mosi_sr[1]};

    always_ff @ (posedge i_clk, negedge i_rst) begin
        if (!i_rst) begin
            sclk_sr <= {3{CPOL}};
            csn_sr  <= '1;
            mosi_sr <= '0;
            cnt     <= '0;
            rx      <= '0;
            tx      <= '0;
            addr    <= '0;
            rd      <= 1'b0;
            rd_d    <= 1'b0;
            wr      <= 1'b0;
            valid   <= 1'b0;
            abort   <= 1'b0;
        end else begin
            sclk_sr <= {sclk_sr[1:0], i_sclk};
            csn_sr  <= {csn_sr[1:0], i_cs_n};
            mosi_sr <= {mosi_sr[0], i_mosi};
            rd      <= 1'b0;
            rd_d    <= rd;
            wr      <= 1'b0;
            valid   <= 1'b0;
            abort   <= 1'b0;
            if (rd_d) begin
                tx <= i_rdata;
            end
            if (released) begin
                abort <= cnt != '0;
                cnt   <= '0;
                tx    <= '0;
            end else if (selected && sample) begin
                rx  <= rx_next;
                cnt <= cnt + (1); // wraps to 0 after bit 63
                if (cnt == 6'd31) begin // command complete
                    addr <= rx_next[25:0];
                    rd   <= rx_next[31];
                end else if (cnt == 6'd63) begin // frame complete
                    wr    <= ~rx_next[63];
                    valid <= 1'b1;
                    tx    <= '0;
                end else if (cnt >= 6'd32) begin
                    tx <= {tx[30:0], 1'b0};
                end
            end
        end
    end

    always_comb o_miso    = tx[31];
    always_comb o_miso_oe = selected;
    always_comb o_busy    = selected;
    always_comb o_rd      = rd;
    always_comb o_wr      = wr;
    always_comb o_addr    = {addr, 2'b00};
    always_comb o_wdata   = rx[31:0];
    always_comb o_valid   = valid;
    always_comb o_data    = rx;
    always_comb o_abort   = abort;
endmodule
//# sourceMappingURL=m01_.sv.map
