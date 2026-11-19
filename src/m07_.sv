/// Output Formatter 2.3 (prd-mpe/02/02.07.md, "2.7. Output Formatter 2.3").
///
/// Makes the decoded sub type 1 (mask) messages of the CLAS/CSSR Decoder
/// (m03) readable over SPI as 32-bit memory-mapped registers, for a system
/// without the Correction State Store (m04) and Validation & Aging (2.7).
/// 2.7 gives the address map of ST1 only; those of ST2 .. ST12 are TBD and
/// not implemented: their addresses are not decoded (o_hit 0).
///
/// The last ST1 is kept, expanded into a 2 KiB register bank at ST1_BASE
/// (0xC000, 2.7): a header and per GNSS a fixed 0x80-byte slot, in the
/// order of the GNSS in the message. There is one bank. When the header of
/// an ST1 comes, the bank is cleared and BUSY set; it fills as the records
/// come; at the end VALID is set and GENERATION counted up if the message
/// ended with OK, else ERROR is set with the status of m03. A reader that
/// sees the same GENERATION with VALID 1 and BUSY 0 before and after its
/// reads has read one complete mask.
///
/// Registers (offsets from ST1_BASE, all read only, reserved bits and
/// registers read 0):
///
///   0x000 ST1_STATUS    [0] VALID, [1] BUSY, [2] ERROR, [3] TRUNC (the
///                       mask did not fit: GNSS beyond NGNSS or cells beyond
///                       NCELL are missing), [6:4] m03 status of the ST1 that
///                       failed, [31:16] GENERATION (complete ST1 received)
///   0x004 ST1_MSG_INFO  [11:0] message number (4073), [15:12] sub type (1)
///   0x008 ST1_EPOCH     [19:0] GPS epoch time, s
///   0x00C ST1_SSR_INFO  [3:0] SSR update interval, [4] multiple message
///                       indicator, [11:8] IOD SSR, [15:12] Nsys
///   0x010 ST1_LENGTH    [13:0] bits of the ST1 received
///   0x014 ST1_SOURCE    [7:0] PRN, [9:8] facility / pattern ID, [11:10]
///                       pattern ID of the L6 message the ST1 started in
///                       (an addition to 2.7, in its reserved space)
///   0x018 ST1_RX_CLK    [CNTW-1:0] i_hdr_cnt_clk of that message (addition)
///
///   GNSS slot i (0 .. 14) at 0x080 + 0x80 i:
///   +0x00 GNSS_INFO     [0] VALID, [7:4] GNSS ID, [8] cell-mask availability
///   +0x04 GNSS_COUNT    [7:0] Nsat, [15:8] Nsig, [25:16] Ncell = Nsat * Nsig
///   +0x08 SAT_MASK_LO   bit k: satellite ID k + 1, IDs 1 .. 32
///   +0x0C SAT_MASK_HI   bit k: satellite ID k + 33, IDs 33 .. 40
///   +0x10 SIG_MASK      bit s: signal mask index s
///   +0x20 + 4 w         CELL_MASK_w (w = 0 .. 19), bit b: cell 32 w + b
///
/// The bit order is normalized (2.7): bit 0 is the first satellite ID and
/// the first signal index, not the first bit sent. Cell c is signal c % Nsig
/// (counting the signals of the signal mask in order) of satellite c / Nsig
/// (counting the satellites of the satellite mask in order); its bit is 1 if
/// the cell is available. Without a cell mask in the message all Ncell cells
/// are available.
///
/// SPI: the registers are read with the 64-bit frames of the SPI slave m01
/// (2.8): a 32-bit command {RW = 1, reserved [62:58], word address [57:32]}
/// then 32 bits during which MISO sends the register at the byte address
/// {word address, 2'b00}. Addresses outside the window read 0. Writes are
/// accepted and ignored, all the registers being read only. See m01 for the
/// SPI mode (CPOL, CPHA) and the timing (f_sclk <= f_clk / 8 is advised).
///
/// Size: NGNSS (up to 15) slots of NCELL (up to 640) cells are kept; the
/// defaults are those of 2.7, about 10.7 kbit. CLAS sends 3 GNSS with far
/// fewer cells, so a chip may keep less.
module l6_m07
    import l6_m03_pkg::*;
#(
    /// Width of i_hdr_cnt_clk (see m02, m03).
    parameter int unsigned CNTW = 20,
    /// GNSS slots kept, 1 .. 15.
    parameter int unsigned NGNSS = 15,
    /// Cells kept per GNSS, 32 .. 640, a multiple of 32.
    parameter int unsigned NCELL = 640,
    /// Base address of the ST1 window (byte address, a multiple of 0x800).
    parameter bit [28-1:0] ST1_BASE = 28'h000_C000,
    /// SPI mode, see m01.
    parameter bit CPOL = 1'b0,
    parameter bit CPHA = 1'b0
) (
    input  var logic                           i_clk           ,
    input  var logic                           i_rst           ,
    input  var logic                           i_hdr_valid     , // from m03
    input  var logic                [4-1:0]    i_hdr_subtype   ,
    input  var logic                [20-1:0]   i_hdr_epoch     ,
    input  var logic                [4-1:0]    i_hdr_interval  ,
    input  var logic                           i_hdr_mmi       ,
    input  var logic                [4-1:0]    i_hdr_iod       ,
    input  var logic                [8-1:0]    i_hdr_prn       ,
    input  var logic                [2-1:0]    i_hdr_fpid      , // facility / pattern ID
    input  var logic                [2-1:0]    i_hdr_pattern_id,
    input  var logic                [CNTW-1:0] i_hdr_cnt_clk   ,
    input  var logic                           i_rec_valid     ,
    input  var l6_m03_pkg::kind_t              i_rec_kind      ,
    input  var logic                [4-1:0]    i_rec_gnss      ,
    input  var logic                [6-1:0]    i_rec_sat       ,
    input  var logic                [4-1:0]    i_rec_sig       ,
    input  var logic                [16-1:0]   i_rec_value     ,
    input  var logic                           i_end_valid     ,
    input  var l6_m03_pkg::status_t            i_end_status    ,
    input  var logic                [14-1:0]   i_end_bits      ,
    input  var logic                           i_sclk          , // SPI slave (m01)
    input  var logic                           i_cs_n          ,
    input  var logic                           i_mosi          ,
    output var logic                           o_miso          ,
    output var logic                           o_miso_oe       , // CS_N is asserted
    output var logic                           o_st1_valid     , // = ST1_STATUS
    output var logic                           o_st1_busy      ,
    output var logic                [16-1:0]   o_st1_generation,
    output var logic                           o_st1_update     // one clock, a complete ST1 has been received
);


    localparam int unsigned MSGNO = 4073;
    localparam int unsigned NWORD = NCELL / 32; // cell mask words kept per GNSS
    localparam int unsigned GW    = $clog2(NGNSS + 1);

    /// Number of 1 bits of a 16-bit mask.
    function automatic logic [5-1:0] popcount16(
        input var logic [16-1:0] m
    ) ;
        logic [5-1:0] n;
        n = 5'd0;
        for (int i = 0; i < 16; i++) begin
            n += {4'd0, m[i]};
        end
        return n;
    endfunction

    // ---- the bank ---------------------------------------------------------

    logic            st_valid;
    logic            st_busy ;
    logic            st_error;
    logic            st_trunc;
    logic [3-1:0]    st_estat;
    logic [16-1:0]   st_gen  ;
    logic [20-1:0]   h_epoch ;
    logic [4-1:0]    h_ui    ;
    logic            h_mmi   ;
    logic [4-1:0]    h_iod   ;
    logic [4-1:0]    h_nsys  ; // GNSS received
    logic [14-1:0]   h_bits  ;
    logic [8-1:0]    h_prn   ;
    logic [2-1:0]    h_fpid  ;
    logic [2-1:0]    h_pat   ;
    logic [CNTW-1:0] h_cnt   ;
    logic            update  ;

    logic             g_valid [NGNSS];
    logic [4-1:0]     g_id    [NGNSS];
    logic             g_cma   [NGNSS];
    logic [6-1:0]     g_nsat  [NGNSS];
    logic [16-1:0]    g_sigm  [NGNSS];
    logic [40-1:0]    g_satm  [NGNSS];
    logic [NCELL-1:0] g_cell  [NGNSS];

    logic [GW-1:0] cur   ; // slot of the GNSS being received
    logic          cur_ok; // it has one

    // A MASK_SAT record: its cells, one bit per signal of the signal mask.
    logic [16-1:0] c_sigm; always_comb c_sigm = g_sigm[cur];
    logic [5-1:0]  c_nsig; always_comb c_nsig = popcount16(c_sigm);
    logic [10-1:0] c_off ; always_comb c_off  = {4'd0, g_nsat[cur]} * {5'd0, c_nsig}; // first cell of the satellite

    logic [16-1:0] c_cells; // compacted

    always_comb begin
        logic [5-1:0] n      ;
        n       = 5'd0;
        c_cells = 16'd0;
        for (int s = 0; s < 16; s++) begin
            if (c_sigm[s]) begin
                c_cells[n[3:0]] =  i_rec_value[s];
                n               += 5'd1;
            end
        end
    end

    logic [NCELL-1:0] c_new; always_comb c_new = (NCELL'(c_cells)) << c_off;
    logic             c_fit; always_comb c_fit = {1'b0, c_off} + {6'd0, c_nsig} <= 11'(NCELL);
    logic             st1  ; always_comb st1   = i_hdr_subtype == 4'd1;

    always_ff @ (posedge i_clk, negedge i_rst) begin
        if (!i_rst) begin
            st_valid <= 1'b0;
            st_busy  <= 1'b0;
            st_error <= 1'b0;
            st_trunc <= 1'b0;
            st_estat <= '0;
            st_gen   <= '0;
            h_epoch  <= '0;
            h_ui     <= '0;
            h_mmi    <= 1'b0;
            h_iod    <= '0;
            h_nsys   <= '0;
            h_bits   <= '0;
            h_prn    <= '0;
            h_fpid   <= '0;
            h_pat    <= '0;
            h_cnt    <= '0;
            update   <= 1'b0;
            for (int i = 0; i < NGNSS; i++) begin
                g_valid[i] <= 1'b0;
                g_id[i]    <= '0;
                g_cma[i]   <= 1'b0;
                g_nsat[i]  <= '0;
                g_sigm[i]  <= '0;
                g_satm[i]  <= '0;
                g_cell[i]  <= '0;
            end
            cur    <= '0;
            cur_ok <= 1'b0;
        end else begin
            update <= 1'b0;
            if (i_hdr_valid && st1) begin // a new mask: clear the bank
                st_valid <= 1'b0;
                st_busy  <= 1'b1;
                st_error <= 1'b0;
                st_trunc <= 1'b0;
                st_estat <= '0;
                h_epoch  <= i_hdr_epoch;
                h_ui     <= i_hdr_interval;
                h_mmi    <= i_hdr_mmi;
                h_iod    <= i_hdr_iod;
                h_nsys   <= '0;
                h_bits   <= '0;
                h_prn    <= i_hdr_prn;
                h_fpid   <= i_hdr_fpid;
                h_pat    <= i_hdr_pattern_id;
                h_cnt    <= i_hdr_cnt_clk;
                for (int i = 0; i < NGNSS; i++) begin
                    g_valid[i] <= 1'b0;
                    g_id[i]    <= '0;
                    g_cma[i]   <= 1'b0;
                    g_nsat[i]  <= '0;
                    g_sigm[i]  <= '0;
                    g_satm[i]  <= '0;
                    g_cell[i]  <= '0;
                end
                cur_ok <= 1'b0;
            end
            if (i_rec_valid && st_busy) begin
                if (i_rec_kind == l6_m03_pkg::kind_t_MASK_GNSS) begin
                    h_nsys <= h_nsys + 4'd1;
                    if (h_nsys < 4'(NGNSS)) begin
                        cur             <= GW'(h_nsys);
                        cur_ok          <= 1'b1;
                        g_valid[h_nsys] <= 1'b1;
                        g_id[h_nsys]    <= i_rec_gnss;
                        g_cma[h_nsys]   <= i_rec_sig[0];
                        g_sigm[h_nsys]  <= i_rec_value;
                    end else begin
                        cur_ok   <= 1'b0;
                        st_trunc <= 1'b1;
                    end
                end else if (i_rec_kind == l6_m03_pkg::kind_t_MASK_SAT && cur_ok) begin
                    if (i_rec_sat != '0 && i_rec_sat <= 6'd40) begin
                        g_satm[cur][i_rec_sat - 6'd1] <= 1'b1;
                    end
                    g_nsat[cur] <= g_nsat[cur] + 6'd1;
                    g_cell[cur] <= g_cell[cur] | c_new;
                    if (!c_fit) begin
                        st_trunc <= 1'b1;
                    end
                end
            end
            if (i_end_valid && st_busy) begin
                st_busy <= 1'b0;
                h_bits  <= i_end_bits;
                if (i_end_status == l6_m03_pkg::status_t_OK) begin
                    st_valid <= 1'b1;
                    st_gen   <= st_gen + 16'd1;
                    update   <= 1'b1;
                end else begin
                    st_error <= 1'b1;
                    st_estat <= 3'(i_end_status);
                end
            end
        end
    end

    // ---- SPI ---------------------------------------------------------------

    logic [28-1:0] addr   ;
    logic [32-1:0] rdata_q;

    l6_m01 #(
        .CPOL (CPOL),
        .CPHA (CPHA)
    ) u_spi (
        .i_clk     (i_clk    ),
        .i_rst     (i_rst    ),
        .i_sclk    (i_sclk   ),
        .i_cs_n    (i_cs_n   ),
        .i_mosi    (i_mosi   ),
        .o_miso    (o_miso   ),
        .o_miso_oe (o_miso_oe),
        .o_busy    (         ),
        .o_rd      (         ),
        .i_rdata   (rdata_q  ), // the register at addr, one clock later
        .o_wr      (         ), // all the registers are read only
        .o_addr    (addr     ),
        .o_wdata   (         ),
        .o_valid   (         ),
        .o_data    (         ),
        .o_abort   (         )
    );

    // ---- read port --------------------------------------------------------

    logic [28-1:0] a_off; always_comb a_off = addr - ST1_BASE;
    logic          a_hit; always_comb a_hit = addr >= ST1_BASE && a_off < 28'h800;
    logic [5-1:0]  a_reg; always_comb a_reg = a_off[6:2]; // word in the header or a slot
    logic [4-1:0]  a_sl ; always_comb a_sl  = a_off[10:7]; // 0: header, i + 1: GNSS slot i

    logic [32-1:0] rdata;

    always_comb begin
        logic [4-1:0]     s    ;
        logic [5-1:0]     w    ;
        logic [NCELL-1:0] cw   ;
        rdata = 32'd0;
        s     = a_sl - 4'd1;
        w     = a_reg - 5'd8;
        cw    = '0;
        if (!a_hit) begin
            rdata = 32'd0;
        end else if (a_sl == 4'd0) begin
            case (a_reg)
                5'd0   : rdata = {st_gen, 9'd0, st_estat, st_trunc, st_error, st_busy, st_valid};
                5'd1   : rdata = {16'd0, 4'd1, 12'(MSGNO)};
                5'd2   : rdata = {12'd0, h_epoch};
                5'd3   : rdata = {16'd0, h_nsys, h_iod, 3'd0, h_mmi, h_ui};
                5'd4   : rdata = {18'd0, h_bits};
                5'd5   : rdata = {20'd0, h_pat, h_fpid, h_prn};
                5'd6   : rdata = 32'(h_cnt);
                default: rdata = 32'd0;
            endcase
        end else if (s < 4'(NGNSS)) begin
            cw = g_cell[s] >> {w, 5'd0};
            case (a_reg)
                5'd0   : rdata = {23'd0, g_cma[s], g_id[s], 3'd0, g_valid[s]};
                5'd1   : rdata = {
                    6'd0, {4'd0, g_nsat[s]} * {5'd0, popcount16(g_sigm[s])}, 3'd0, popcount16(g_sigm[s]), 2'd0,
                    g_nsat[s]
                };
                5'd2   : rdata = g_satm[s][31:0];
                5'd3   : rdata = {24'd0, g_satm[s][39:32]};
                5'd4   : rdata = {16'd0, g_sigm[s]};
                default: rdata = ((a_reg >= 5'd8 && w < 5'(NWORD)) ? ( cw[31:0] ) : ( 32'd0 ));
            endcase
        end
    end

    always_ff @ (posedge i_clk, negedge i_rst) begin
        if (!i_rst) begin
            rdata_q <= '0;
        end else begin
            rdata_q <= rdata;
        end
    end

    always_comb o_st1_valid      = st_valid;
    always_comb o_st1_busy       = st_busy;
    always_comb o_st1_generation = st_gen;
    always_comb o_st1_update     = update;
endmodule
//# sourceMappingURL=m07_.sv.map
