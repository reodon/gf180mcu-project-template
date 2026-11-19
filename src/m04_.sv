/// Types of the Correction State Store (m04).
package l6_m04_pkg;
    /// The tables of the store (see m04). A row holds the metadata of one
    /// update, its columns the values that came with it.
    typedef enum logic [4-1:0] {
        group_t_MASK, // per satellite: cells of the mask (ST1)
        group_t_ORBIT, // per satellite: IODE, radial, along, cross (ST2, ST11)
        group_t_CLOCK, // per satellite: C0 (ST3, ST11)
        group_t_URA, // per satellite: URA (ST7)
        group_t_CBIAS, // per satellite: code bias per signal (ST4)
        group_t_PBIAS, // per satellite: phase bias per signal, then the discontinuity indicators (ST5)
        group_t_STEC, // per network and satellite: QI, type, C00 .. C20 (ST8, ST12)
        group_t_SRES, // per network and satellite: STEC residual per grid (ST9, ST12)
        group_t_NCBIAS, // per network and satellite: code bias per signal (ST6)
        group_t_NPBIAS, // per network and satellite: phase bias, discontinuity indicators as PBIAS (ST6)
        group_t_TROP9, // per network: type, QI, then hydrostatic and wet delay per grid (ST9)
        group_t_TROP12 // per network: QI, type, T00 .. T11, offset, then residual per grid (ST12)
    } group_t;

    // Columns.
    localparam int unsigned C_IODE   = 0;
    localparam int unsigned C_RAD    = 1;
    localparam int unsigned C_ALG    = 2;
    localparam int unsigned C_CRS    = 3;
    localparam int unsigned C_SQI    = 0; // STEC
    localparam int unsigned C_STYPE  = 1;
    localparam int unsigned C_C00    = 2; // .. C20 = 7
    localparam int unsigned C_T9TYPE = 0; // TROP9
    localparam int unsigned C_T9QI   = 1;
    localparam int unsigned C_T9HS   = 2; // + grid, then WET at 2 + NGRID + grid
    localparam int unsigned C_T12QI  = 0; // TROP12
    localparam int unsigned C_T12TYP = 1;
    localparam int unsigned C_T00    = 2; // T01 3, T10 4, T11 5
    localparam int unsigned C_TOFF   = 6;
    localparam int unsigned C_TRES   = 7; // + grid
endpackage

/// Correction State Store (prd-mpe/02/02.04.md, "2.4. Correction State Store").
///
/// Turns the message stream of the CLAS/CSSR Decoder (m03) into the current
/// state of the corrections (2.4.3, 2.4.43): per satellite the latest orbit,
/// clock, URA, code and phase biases and mask cells, per network the latest
/// STEC model and residuals of each satellite and the tropospheric
/// corrections. Whether a stored value may be used now is left to
/// Validation & Aging (2.4.27): the store keeps what it was told, with the
/// metadata that is needed to judge it.
///
/// Atomic update (2.4.24): the records of a message are queued as they come
/// (NBUF records of NMSG messages) and applied only once the message has
/// ended with OK; those of a message that ends otherwise, or does not fit in
/// the queue, are dropped. The queued messages are applied one at a time, in
/// order, while i_hold is 0. o_revision counts the applied messages; o_busy
/// is 1 while one is being applied. A reader that sets i_hold and waits for
/// o_busy to fall sees a consistent snapshot (2.4.25) until it clears i_hold;
/// meanwhile the messages keep coming into the queue. o_settled says that
/// the last message applied had MMI 0, so the logical sequence it belongs to
/// is complete.
///
/// Not stored: sub type 10 (service information) and messages whose time of
/// week is not known (o_hdr_tow_valid 0 from m03). They are counted in
/// o_cnt_skip.
///
/// Layout (2.4.4, 2.4.6, 2.4.20 - 2.4.22, structure of arrays): every group
/// of m04_pkg::group_t is a table of rows, one per satellite slot, per
/// network slot, or per network and satellite slot. A row holds the
/// metadata of the update that last wrote it (2.4.7, 2.4.36): sub type,
/// epoch as time of week, IOD SSR, update interval, the source (PRN,
/// facility / pattern IDs) and the time of reception (i_hdr_cnt_clk, the
/// counter value m03 passed on, 2.4.8), and the revision of the message
/// (seq). Its columns hold the values, each with the seq of the message that
/// wrote it and "data not available" (2.4.29). A column is current when its
/// seq equals that of the row: columns a newer message did not send (a STEC
/// type with fewer coefficients) are thus no longer current, while values
/// missing from a message leave the row alone (2.4.30). The rows of a
/// satellite are written together by one message, as the cells of a
/// satellite always come together.
///
/// Satellite slots (NSAT) are given out by sub type 1: a satellite of a
/// mask that has none takes a free slot, else one whose satellite is in
/// neither the active nor the previous mask; if there is none, it is not
/// stored. Records for a satellite without a slot are dropped (o_cnt_drop).
/// Network slots (NNET) are given out to the networks of sub types 6, 8, 9
/// and 12 whose bit in i_net_en is 1, the oldest one being replaced when all
/// are taken; the records of other networks are ignored. A slot that is
/// given to another satellite or network loses all its rows.
///
/// The biases of sub type 6 are kept per network (NCBIAS, NPBIAS), apart
/// from those of sub types 4 and 5: unlike 2.4.17 says, CLAS sends other
/// values and discontinuity indicators for the same satellite, signal and
/// epoch in each network (2026248A.l6). The orbit and clock of sub type 11
/// go to ORBIT and CLOCK as 2.4.5 says; there a satellite is in one network
/// only.
///
/// Generations (2.4.12 - 2.4.14, 2.4.31): a sub type 1 with a new IOD makes
/// it the active IOD and the one before the previous IOD (o_act_iod,
/// o_prev_iod). The rows of the previous generation stay until they are
/// overwritten. The MASK row of a satellite has the IOD of the last mask it
/// was in: a satellite whose MASK row has an IOD other than the active one
/// is not in the active mask (orphaned).
///
/// Update rule (2.4.10, 2.4.11, 2.4.41), per row: a new value replaces the
/// row if the row is empty; if the IODs differ, unless the row has the
/// active IOD and the new value has not; if the IODs are equal, if its epoch
/// is not older, comparing the time of week modulo a week (newer by less
/// than half a week). A value with the same epoch replaces the old one: the
/// latest message wins, as IS-QZSS-L6-008 asks within a subframe. A value
/// that is not taken counts in o_cnt_stale.
///
/// Phase bias (2.4.18): the flag of a discontinuity indicator column is set
/// when it replaces the available indicator of the previous update of the
/// row with another value (continuity lost).
///
/// Messages of sub type 8 and 9 send the STEC / tropospheric correction type
/// before the network ID: it is written to the STEC rows of the satellites
/// (ST8) or the TROP9 row (ST9) once these are known.
///
/// Read port: the row and column given on i_rd_* are read at the next clock
/// edge onto o_rd_*. o_rd_ok says the address is in the table. The metadata
/// is meaningful when o_rd_mvalid is 1, the value when o_rd_cur is 1. The
/// satellite and network slots can be listed with i_sl_idx / i_nl_idx and a
/// satellite looked up by GNSS and satellite ID with i_lk_*.
///
/// Timing: a record takes 3 clocks to apply (5 for a STEC QI of ST8, 1 for
/// one that is not stored), a message 2 more. m03 sends a record every 4
/// clocks or more.
///
/// The tables are flip-flops here (all of them reset). In an ASIC they are
/// RAMs: the record queue a 1W1R one, the rows and values 1W2R ones (the
/// store and the read port), cleared after reset. Seq is SEQW bits wide and
/// skips 0: a column that has not been written for 2^SEQW - 1 messages
/// while its row was, could be taken for current again.
module l6_m04
    import l6_m03_pkg::*;
    import l6_m04_pkg::*;
#(
    /// Width of i_hdr_cnt_clk (see m02, m03).
    parameter int unsigned CNTW = 20,
    /// Satellite slots, at least 2. CLAS augments up to about 20 at a time.
    parameter int unsigned NSAT = 32,
    /// Signals per satellite kept, 1 .. 16 (signal index of the mask).
    parameter int unsigned NSIG = 16,
    /// Network slots, at least 2.
    parameter int unsigned NNET = 2,
    /// Grids per network kept, 1 .. 64.
    parameter int unsigned NGRID = 32,
    /// Records the queue holds, a power of 2. A sub type 12 message of CLAS
    /// gives up to about 650.
    parameter int unsigned NBUF = 1024,
    /// Messages the queue holds, a power of 2.
    parameter int unsigned NMSG = 4,
    /// Width of the revision.
    parameter int unsigned SEQW = 16
) (
    input  var logic                           i_clk           ,
    input  var logic                           i_rst           ,
    input  var logic                           i_hdr_valid     , // from m03
    input  var logic                [4-1:0]    i_hdr_subtype   ,
    input  var logic                [20-1:0]   i_hdr_tow       ,
    input  var logic                           i_hdr_tow_valid ,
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
    input  var logic                [6-1:0]    i_rec_grid      ,
    input  var logic                [16-1:0]   i_rec_value     ,
    input  var logic                           i_rec_na        ,
    input  var logic                           i_end_valid     ,
    input  var l6_m03_pkg::status_t            i_end_status    ,
    input  var logic                [32-1:0]   i_net_en        , // bit n: store network ID n
    input  var logic                           i_hold          , // do not start applying a message
    output var logic                           o_busy          , // a message is being applied
    output var logic                [8-1:0]    o_pending       , // messages queued
    output var logic                [SEQW-1:0] o_revision      , // seq of the last message applied, 0 before
    output var logic                           o_settled       , // and it had MMI 0
    output var logic                           o_applied       , // one clock, a message has been applied
    output var logic                [4-1:0]    o_applied_st    , // its sub type
    output var logic                           o_act_ok        ,
    output var logic                [4-1:0]    o_act_iod       , // IOD of the latest sub type 1
    output var logic                           o_prev_ok       ,
    output var logic                [4-1:0]    o_prev_iod      , // the one before
    output var logic                [16-1:0]   o_cnt_commit    , // messages applied
    output var logic                [16-1:0]   o_cnt_discard   , // messages dropped: not OK, or no room
    output var logic                [16-1:0]   o_cnt_skip      , // messages not stored (ST10, no time)
    output var logic                [16-1:0]   o_cnt_stale     , // values older than the stored ones
    output var logic                [16-1:0]   o_cnt_drop      , // records with no slot or column
    input  var l6_m04_pkg::group_t             i_rd_group      , // read port
    input  var logic                [8-1:0]    i_rd_sat        , // satellite slot
    input  var logic                [8-1:0]    i_rd_net        , // network slot
    input  var logic                [8-1:0]    i_rd_col        ,
    output var logic                           o_rd_ok         ,
    output var logic                           o_rd_mvalid     , // the row holds an update
    output var logic                [4-1:0]    o_rd_st         ,
    output var logic                [4-1:0]    o_rd_iod        ,
    output var logic                [20-1:0]   o_rd_tow        ,
    output var logic                [4-1:0]    o_rd_interval   ,
    output var logic                [8-1:0]    o_rd_prn        ,
    output var logic                [2-1:0]    o_rd_fpid       ,
    output var logic                [2-1:0]    o_rd_pattern_id ,
    output var logic                [CNTW-1:0] o_rd_cnt_clk    ,
    output var logic                [SEQW-1:0] o_rd_seq        ,
    output var logic                           o_rd_cur        , // the column belongs to that update
    output var logic                           o_rd_na         ,
    output var logic                           o_rd_flag       , // phase discontinuity changed
    output var logic                [16-1:0]   o_rd_value      ,
    input  var logic                [8-1:0]    i_sl_idx        , // satellite slot to list
    output var logic                           o_sl_used       ,
    output var logic                [4-1:0]    o_sl_gnss       ,
    output var logic                [6-1:0]    o_sl_sat        ,
    output var logic                [4-1:0]    o_sl_miod       , // IOD of the last mask it was in
    input  var logic                [8-1:0]    i_nl_idx        , // network slot to list
    output var logic                           o_nl_used       ,
    output var logic                [5-1:0]    o_nl_id         ,
    input  var logic                [4-1:0]    i_lk_gnss       , // satellite to look up
    input  var logic                [6-1:0]    i_lk_sat        ,
    output var logic                           o_lk_hit        ,
    output var logic                [8-1:0]    o_lk_slot   
);



    localparam int unsigned WEEK = 604800;
    localparam int unsigned SW   = $clog2(NSAT);
    localparam int unsigned NW   = $clog2(NNET);
    localparam int unsigned BW   = $clog2(NBUF);
    localparam int unsigned QW   = $clog2(NMSG);

    // Columns per row.
    localparam int unsigned W_CB  = NSIG;
    localparam int unsigned W_PB  = 2 * NSIG;
    localparam int unsigned W_ST  = 8;
    localparam int unsigned W_SR  = NGRID;
    localparam int unsigned W_T9  = 2 + 2 * NGRID;
    localparam int unsigned W_T12 = 7 + NGRID;

    // First row of each group.
    localparam int unsigned R_MASK   = 0;
    localparam int unsigned R_ORBIT  = NSAT;
    localparam int unsigned R_CLOCK  = 2 * NSAT;
    localparam int unsigned R_URA    = 3 * NSAT;
    localparam int unsigned R_CBIAS  = 4 * NSAT;
    localparam int unsigned R_PBIAS  = 5 * NSAT;
    localparam int unsigned R_STEC   = 6 * NSAT;
    localparam int unsigned R_SRES   = R_STEC + NNET * NSAT;
    localparam int unsigned R_NCB    = R_SRES + NNET * NSAT;
    localparam int unsigned R_NPB    = R_NCB + NNET * NSAT;
    localparam int unsigned R_TROP9  = R_NPB + NNET * NSAT;
    localparam int unsigned R_TROP12 = R_TROP9 + NNET;
    localparam int unsigned NROW     = R_TROP12 + NNET;
    localparam int unsigned RW       = $clog2(NROW);

    // First value of each group.
    localparam int unsigned V_MASK   = 0;
    localparam int unsigned V_ORBIT  = NSAT;
    localparam int unsigned V_CLOCK  = V_ORBIT + 4 * NSAT;
    localparam int unsigned V_URA    = V_CLOCK + NSAT;
    localparam int unsigned V_CBIAS  = V_URA + NSAT;
    localparam int unsigned V_PBIAS  = V_CBIAS + W_CB * NSAT;
    localparam int unsigned V_STEC   = V_PBIAS + W_PB * NSAT;
    localparam int unsigned V_SRES   = V_STEC + W_ST * NNET * NSAT;
    localparam int unsigned V_NCB    = V_SRES + W_SR * NNET * NSAT;
    localparam int unsigned V_NPB    = V_NCB + W_CB * NNET * NSAT;
    localparam int unsigned V_TROP9  = V_NPB + W_PB * NNET * NSAT;
    localparam int unsigned V_TROP12 = V_TROP9 + W_T9 * NNET;
    localparam int unsigned NVAL     = V_TROP12 + W_T12 * NNET;
    localparam int unsigned VW       = $clog2(NVAL);

    /// Columns of a row of group g.
    function automatic logic [8-1:0] colw(
        input var group_t g
    ) ;
        case (g)
            l6_m04_pkg::group_t_MASK, l6_m04_pkg::group_t_CLOCK, l6_m04_pkg::group_t_URA: return 8'd1;
            l6_m04_pkg::group_t_ORBIT                                                   : return 8'd4;
            l6_m04_pkg::group_t_CBIAS, l6_m04_pkg::group_t_NCBIAS                       : return 8'(W_CB);
            l6_m04_pkg::group_t_PBIAS, l6_m04_pkg::group_t_NPBIAS                       : return 8'(W_PB);
            l6_m04_pkg::group_t_STEC                                                    : return 8'(W_ST);
            l6_m04_pkg::group_t_SRES                                                    : return 8'(W_SR);
            l6_m04_pkg::group_t_TROP9                                                   : return 8'(W_T9);
            l6_m04_pkg::group_t_TROP12                                                  : return 8'(W_T12);
            default                                                                     : return 8'd0;
        endcase
    endfunction

    /// Row of group g for satellite slot s and network slot n.
    function automatic logic [RW-1:0] row_of(
        input var group_t          g,
        input var logic   [SW-1:0] s,
        input var logic   [NW-1:0] n
    ) ;
        logic [RW-1:0] ns;
        ns = (RW'(n)) * (RW'(NSAT)) + (RW'(s));
        case (g)
            l6_m04_pkg::group_t_MASK  : return (RW'(R_MASK)) + (RW'(s));
            l6_m04_pkg::group_t_ORBIT : return (RW'(R_ORBIT)) + (RW'(s));
            l6_m04_pkg::group_t_CLOCK : return (RW'(R_CLOCK)) + (RW'(s));
            l6_m04_pkg::group_t_URA   : return (RW'(R_URA)) + (RW'(s));
            l6_m04_pkg::group_t_CBIAS : return (RW'(R_CBIAS)) + (RW'(s));
            l6_m04_pkg::group_t_PBIAS : return (RW'(R_PBIAS)) + (RW'(s));
            l6_m04_pkg::group_t_STEC  : return (RW'(R_STEC)) + ns;
            l6_m04_pkg::group_t_SRES  : return (RW'(R_SRES)) + ns;
            l6_m04_pkg::group_t_NCBIAS: return (RW'(R_NCB)) + ns;
            l6_m04_pkg::group_t_NPBIAS: return (RW'(R_NPB)) + ns;
            l6_m04_pkg::group_t_TROP9 : return (RW'(R_TROP9)) + (RW'(n));
            default                   : return (RW'(R_TROP12)) + (RW'(n));
        endcase
    endfunction

    /// Address of column c of that row.
    function automatic logic [VW-1:0] addr_of(
        input var group_t          g,
        input var logic   [SW-1:0] s,
        input var logic   [NW-1:0] n,
        input var logic   [8-1:0]  c
    ) ;
        logic [VW-1:0] sv;
        logic [VW-1:0] nv;
        logic [VW-1:0] ns;
        sv = VW'(s);
        nv = VW'(n);
        ns = nv * (VW'(NSAT)) + sv;
        case (g)
            l6_m04_pkg::group_t_MASK  : return (VW'(V_MASK)) + sv + (VW'(c));
            l6_m04_pkg::group_t_ORBIT : return (VW'(V_ORBIT)) + sv * 4 + (VW'(c));
            l6_m04_pkg::group_t_CLOCK : return (VW'(V_CLOCK)) + sv + (VW'(c));
            l6_m04_pkg::group_t_URA   : return (VW'(V_URA)) + sv + (VW'(c));
            l6_m04_pkg::group_t_CBIAS : return (VW'(V_CBIAS)) + sv * (VW'(W_CB)) + (VW'(c));
            l6_m04_pkg::group_t_PBIAS : return (VW'(V_PBIAS)) + sv * (VW'(W_PB)) + (VW'(c));
            l6_m04_pkg::group_t_STEC  : return (VW'(V_STEC)) + ns * (VW'(W_ST)) + (VW'(c));
            l6_m04_pkg::group_t_SRES  : return (VW'(V_SRES)) + ns * (VW'(W_SR)) + (VW'(c));
            l6_m04_pkg::group_t_NCBIAS: return (VW'(V_NCB)) + ns * (VW'(W_CB)) + (VW'(c));
            l6_m04_pkg::group_t_NPBIAS: return (VW'(V_NPB)) + ns * (VW'(W_PB)) + (VW'(c));
            l6_m04_pkg::group_t_TROP9 : return (VW'(V_TROP9)) + nv * (VW'(W_T9)) + (VW'(c));
            default                   : return (VW'(V_TROP12)) + nv * (VW'(W_T12)) + (VW'(c));
        endcase
    endfunction

    /// Whether a value of IOD niod and time of week ntow replaces a row
    /// (valid mv) of IOD oiod and time of week otow.
    function automatic logic newer(
        input var logic          mv    ,
        input var logic [4-1:0]  oiod  ,
        input var logic [20-1:0] otow  ,
        input var logic [4-1:0]  niod  ,
        input var logic [20-1:0] ntow  ,
        input var logic          act_ok,
        input var logic [4-1:0]  act   
    ) ;
        logic [21-1:0] d;
        if (!mv) begin
            return 1'b1;
        end
        if (oiod != niod) begin
            return !(act_ok && oiod == act && niod != act);
        end
        d = ((ntow >= otow) ? ( {1'b0, ntow} - {1'b0, otow} ) : ( {1'b0, ntow} + 21'(WEEK) - {1'b0, otow} ));
        return d < 21'((WEEK / 2));
    endfunction

    /// The kinds a message is queued with.
    function automatic logic kept(
        input var kind_t k
    ) ;
        return !(((k) inside {
            l6_m03_pkg::kind_t_NONE, l6_m03_pkg::kind_t_MASK_GNSS, l6_m03_pkg::kind_t_SI_COUNTER,
            l6_m03_pkg::kind_t_SI_DATA
        }));
    endfunction

    // ---- record queue -------------------------------------------------------

    kind_t          b_kind [NBUF];
    logic  [4-1:0]  b_gnss [NBUF];
    logic  [6-1:0]  b_sat  [NBUF];
    logic  [4-1:0]  b_sig  [NBUF];
    logic  [6-1:0]  b_grid [NBUF];
    logic  [16-1:0] b_val  [NBUF];
    logic           b_na   [NBUF];

    logic [4-1:0]        q_st   [NMSG];
    logic [20-1:0]       q_tow  [NMSG];
    logic [4-1:0]        q_ui   [NMSG];
    logic                q_mmi  [NMSG];
    logic [4-1:0]        q_iod  [NMSG];
    logic [8-1:0]        q_prn  [NMSG];
    logic [2-1:0]        q_fpid [NMSG];
    logic [2-1:0]        q_pat  [NMSG];
    logic [CNTW-1:0]     q_cnt  [NMSG];
    logic [(BW + 1)-1:0] q_n    [NMSG]; // records

    logic [(BW + 1)-1:0] wptr; // records
    logic [(BW + 1)-1:0] rptr;
    logic [(QW + 1)-1:0] qw  ; // messages
    logic [(QW + 1)-1:0] qr  ;

    // the message coming in
    logic                in_open ;
    logic                in_skip ; // not stored
    logic                in_ovf  ; // records lost
    logic [(BW + 1)-1:0] in_start; // its first record
    logic [4-1:0]        ih_st   ;
    logic [20-1:0]       ih_tow  ;
    logic [4-1:0]        ih_ui   ;
    logic                ih_mmi  ;
    logic [4-1:0]        ih_iod  ;
    logic [8-1:0]        ih_prn  ;
    logic [2-1:0]        ih_fpid ;
    logic [2-1:0]        ih_pat  ;
    logic [CNTW-1:0]     ih_cnt  ;

    logic [(BW + 1)-1:0] b_used; always_comb b_used = wptr - rptr;
    logic [(QW + 1)-1:0] q_used; always_comb q_used = qw - qr;
    logic                b_full; always_comb b_full = b_used == (BW + 1)'(NBUF);
    logic                q_full; always_comb q_full = q_used == (QW + 1)'(NMSG);
    logic                q_any ; always_comb q_any  = qw != qr;
    logic                push  ; always_comb push   = i_rec_valid && in_open && !in_skip && !in_ovf && !b_full
        && kept(i_rec_kind);
    logic                commit; always_comb commit = i_end_valid && in_open && !in_skip && !in_ovf && i_end_status
        == l6_m03_pkg::status_t_OK && !q_full;

    // ---- tables -------------------------------------------------------------

    logic          s_used [NSAT]; // satellite slots
    logic [4-1:0]  s_gnss [NSAT];
    logic [6-1:0]  s_sat  [NSAT];
    logic [4-1:0]  s_miod [NSAT];
    logic          n_used [NNET]; // network slots
    logic [5-1:0]  n_id   [NNET];
    logic [NW-1:0] n_rr         ; // the next one to be replaced

    logic            m_valid [NROW]; // rows
    logic [4-1:0]    m_st    [NROW];
    logic [4-1:0]    m_iod   [NROW];
    logic [20-1:0]   m_tow   [NROW];
    logic [4-1:0]    m_ui    [NROW];
    logic [8-1:0]    m_prn   [NROW];
    logic [2-1:0]    m_fpid  [NROW];
    logic [2-1:0]    m_pat   [NROW];
    logic [CNTW-1:0] m_cnt   [NROW];
    logic [SEQW-1:0] m_seq   [NROW];

    logic [SEQW-1:0] v_seq  [NVAL]; // values
    logic            v_na   [NVAL];
    logic            v_flag [NVAL];
    logic [16-1:0]   v_val  [NVAL];

    // ---- applying a message -----------------------------------------------

    typedef enum logic [3-1:0] {
        state_t_IDLE,
        state_t_REC, // decode the next record
        state_t_RD, // address of its row and column
        state_t_WR, // compare with the row and write
        state_t_FIN
    } state_t;

    state_t                state   ;
    logic   [4-1:0]        a_st    ; // header of the message
    logic   [20-1:0]       a_tow   ;
    logic   [4-1:0]        a_ui    ;
    logic                  a_mmi   ;
    logic   [4-1:0]        a_iod   ;
    logic   [8-1:0]        a_prn   ;
    logic   [2-1:0]        a_fpid  ;
    logic   [2-1:0]        a_pat   ;
    logic   [CNTW-1:0]     a_cnt   ;
    logic   [SEQW-1:0]     a_seq   ;
    logic   [(BW + 1)-1:0] a_left  ; // records still to go
    logic   [NW-1:0]       a_net   ; // network slot of the message
    logic                  a_net_ok;
    logic                  a_net_fl; // its network is not stored
    logic   [16-1:0]       a_pend  ; // ST8 / ST9 type sent before the network
    logic                  a_pend_v;

    group_t            op_g   ; // the value to write
    logic   [SW-1:0]   op_s   ;
    logic   [NW-1:0]   op_n   ;
    logic   [8-1:0]    op_c   ;
    logic   [16-1:0]   op_val ;
    logic              op_na  ;
    logic              op_disc; // a phase discontinuity indicator
    logic              op_two ; // then the type of ST8
    logic   [RW-1:0]   op_row ;
    logic   [VW-1:0]   op_adr ;
    logic   [RW-1:0]   pr_row ; // row first written by the message last
    logic   [SEQW-1:0] pr_seq ; // and its seq before
    logic              pr_mv  ;

    logic         act_ok ;
    logic [4-1:0] act    ;
    logic         prev_ok;
    logic [4-1:0] prev   ;

    logic [SEQW-1:0] revision;
    logic            settled ;
    logic            applied ;
    logic [16-1:0]   cnt_com ;
    logic [16-1:0]   cnt_dis ;
    logic [16-1:0]   cnt_skp ;
    logic [16-1:0]   cnt_stl ;
    logic [16-1:0]   cnt_drp ;

    // The message at the head of the queue.
    logic [QW-1:0]       qh   ; always_comb qh    = qr[QW - 1:0];
    logic [4-1:0]        h_st ; always_comb h_st  = q_st[qh];
    logic [4-1:0]        h_iod; always_comb h_iod = q_iod[qh];
    logic [(BW + 1)-1:0] h_n  ; always_comb h_n   = q_n[qh];

    // The record at the head of the queue.
    logic  [BW-1:0] rp    ; always_comb rp     = rptr[BW - 1:0];
    kind_t          r_kind; always_comb r_kind = b_kind[rp];
    logic  [4-1:0]  r_gnss; always_comb r_gnss = b_gnss[rp];
    logic  [6-1:0]  r_sat ; always_comb r_sat  = b_sat[rp];
    logic  [4-1:0]  r_sig ; always_comb r_sig  = b_sig[rp];
    logic  [6-1:0]  r_grid; always_comb r_grid = b_grid[rp];
    logic  [16-1:0] r_val ; always_comb r_val  = b_val[rp];
    logic           r_na  ; always_comb r_na   = b_na[rp];

    // What it does.
    logic           x_op  ; // writes a value
    group_t         x_g   ;
    logic   [8-1:0] x_c   ;
    logic           x_rng ; // the column is kept
    logic           x_sat ; // needs the satellite
    logic           x_net ; // needs the network
    logic           x_disc;
    logic           x_two ;
    logic           x_pend; // a type for later
    logic           x_nrec; // the network ID of ST6, ST8, ST9, ST12

    always_comb begin
        logic         st6;
        logic         st8;
        logic         st9;
        logic [8-1:0] gr ;
        logic [8-1:0] sg ;

        st6    = a_st == 4'd6;
        st8    = a_st == 4'd8;
        st9    = a_st == 4'd9;
        gr     = {2'b0, r_grid};
        sg     = {4'b0, r_sig};
        x_op   = 1'b1;
        x_g    = l6_m04_pkg::group_t_MASK;
        x_c    = 8'd0;
        x_rng  = 1'b1;
        x_sat  = 1'b1;
        x_net  = 1'b0;
        x_disc = 1'b0;
        x_two  = 1'b0;
        x_pend = 1'b0;
        x_nrec = 1'b0;
        case (r_kind)
            l6_m03_pkg::kind_t_MASK_SAT  : x_g = l6_m04_pkg::group_t_MASK;
            l6_m03_pkg::kind_t_ORBIT_IODE: begin
                x_g = l6_m04_pkg::group_t_ORBIT;
                x_c = 8'(C_IODE);
            end
            l6_m03_pkg::kind_t_ORBIT_RADIAL: begin
                x_g = l6_m04_pkg::group_t_ORBIT;
                x_c = 8'(C_RAD);
            end
            l6_m03_pkg::kind_t_ORBIT_ALONG: begin
                x_g = l6_m04_pkg::group_t_ORBIT;
                x_c = 8'(C_ALG);
            end
            l6_m03_pkg::kind_t_ORBIT_CROSS: begin
                x_g = l6_m04_pkg::group_t_ORBIT;
                x_c = 8'(C_CRS);
            end
            l6_m03_pkg::kind_t_CLOCK_C0 : x_g = l6_m04_pkg::group_t_CLOCK;
            l6_m03_pkg::kind_t_URA      : x_g = l6_m04_pkg::group_t_URA;
            l6_m03_pkg::kind_t_CODE_BIAS: begin
                x_g   = ((st6) ? ( l6_m04_pkg::group_t_NCBIAS ) : ( l6_m04_pkg::group_t_CBIAS ));
                x_c   = sg;
                x_rng = sg < 8'(NSIG);
                x_net = st6;
            end
            l6_m03_pkg::kind_t_PHASE_BIAS: begin
                x_g   = ((st6) ? ( l6_m04_pkg::group_t_NPBIAS ) : ( l6_m04_pkg::group_t_PBIAS ));
                x_c   = sg;
                x_rng = sg < 8'(NSIG);
                x_net = st6;
            end
            l6_m03_pkg::kind_t_PHASE_DISC: begin
                x_g    = ((st6) ? ( l6_m04_pkg::group_t_NPBIAS ) : ( l6_m04_pkg::group_t_PBIAS ));
                x_c    = sg + 8'(NSIG);
                x_rng  = sg < 8'(NSIG);
                x_net  = st6;
                x_disc = 1'b1;
            end
            l6_m03_pkg::kind_t_NETWORK: begin
                // The type of ST9 goes to the TROP9 row of the network.
                x_nrec = ((a_st) inside {4'd6, 4'd8, 4'd9, 4'd12});
                x_op   = st9 && a_pend_v;
                x_g    = l6_m04_pkg::group_t_TROP9;
                x_c    = 8'(C_T9TYPE);
                x_sat  = 1'b0;
                x_net  = 1'b1;
            end
            l6_m03_pkg::kind_t_STEC_TYPE: begin
                x_pend = st8;
                x_op   = !st8;
                x_g    = l6_m04_pkg::group_t_STEC;
                x_c    = 8'(C_STYPE);
                x_net  = 1'b1;
            end
            l6_m03_pkg::kind_t_STEC_QI: begin
                x_g   = l6_m04_pkg::group_t_STEC;
                x_c   = 8'(C_SQI);
                x_net = 1'b1;
                x_two = st8 && a_pend_v;
            end
            l6_m03_pkg::kind_t_STEC_C00, l6_m03_pkg::kind_t_STEC_C01, l6_m03_pkg::kind_t_STEC_C10,
            l6_m03_pkg::kind_t_STEC_C11, l6_m03_pkg::kind_t_STEC_C02, l6_m03_pkg::kind_t_STEC_C20: begin
                x_g   = l6_m04_pkg::group_t_STEC;
                x_c   = (8'(r_kind)) - (8'(l6_m03_pkg::kind_t_STEC_C00)) + 8'(C_C00);
                x_net = 1'b1;
            end
            l6_m03_pkg::kind_t_STEC_RES: begin
                x_g   = l6_m04_pkg::group_t_SRES;
                x_c   = gr;
                x_rng = gr < 8'(NGRID);
                x_net = 1'b1;
            end
            l6_m03_pkg::kind_t_TROP_TYPE: begin
                x_pend = st9;
                x_op   = !st9;
                x_g    = l6_m04_pkg::group_t_TROP12;
                x_c    = 8'(C_T12TYP);
                x_sat  = 1'b0;
                x_net  = 1'b1;
            end
            l6_m03_pkg::kind_t_TROP_QI: begin
                x_g   = ((st9) ? ( l6_m04_pkg::group_t_TROP9 ) : ( l6_m04_pkg::group_t_TROP12 ));
                x_c   = ((st9) ? ( 8'(C_T9QI) ) : ( 8'(C_T12QI) ));
                x_sat = 1'b0;
                x_net = 1'b1;
            end
            l6_m03_pkg::kind_t_TROP_HS, l6_m03_pkg::kind_t_TROP_WET: begin
                x_g   = l6_m04_pkg::group_t_TROP9;
                x_c   = gr + 8'(C_T9HS) + (((r_kind == l6_m03_pkg::kind_t_TROP_WET) ? ( 8'(NGRID) ) : ( 8'd0 )));
                x_rng = gr < 8'(NGRID);
                x_sat = 1'b0;
                x_net = 1'b1;
            end
            l6_m03_pkg::kind_t_TROP_T00, l6_m03_pkg::kind_t_TROP_T01, l6_m03_pkg::kind_t_TROP_T10,
            l6_m03_pkg::kind_t_TROP_T11, l6_m03_pkg::kind_t_TROP_OFFSET: begin
                x_g   = l6_m04_pkg::group_t_TROP12;
                x_c   = (8'(r_kind)) - (8'(l6_m03_pkg::kind_t_TROP_T00)) + 8'(C_T00);
                x_sat = 1'b0;
                x_net = 1'b1;
            end
            l6_m03_pkg::kind_t_TROP_RES: begin
                x_g   = l6_m04_pkg::group_t_TROP12;
                x_c   = gr + 8'(C_TRES);
                x_rng = gr < 8'(NGRID);
                x_sat = 1'b0;
                x_net = 1'b1;
            end
            default: begin
                x_op  = 1'b0;
                x_sat = 1'b0;
            end
        endcase
    end

    // ---- slot lookup ------------------------------------------------------

    logic          sk_hit; // satellite of the record
    logic [SW-1:0] sk_idx;
    logic          sf_any; // a slot it may take
    logic [SW-1:0] sf_idx;

    always_comb begin
        logic          fr_any;
        logic [SW-1:0] fr_idx;
        logic          ev_any;
        logic [SW-1:0] ev_idx;
        sk_hit = 1'b0;
        sk_idx = '0;
        fr_any = 1'b0;
        fr_idx = '0;
        ev_any = 1'b0;
        ev_idx = '0;
        for (int i = 0; i < NSAT; i++) begin
            if (!sk_hit && s_used[i] && s_gnss[i] == r_gnss && s_sat[i] == r_sat) begin
                sk_hit = 1'b1;
                sk_idx = SW'(i);
            end
            if (!fr_any && !s_used[i]) begin
                fr_any = 1'b1;
                fr_idx = SW'(i);
            end
            if (!ev_any && s_used[i] && !(act_ok && s_miod[i] == act) && !(prev_ok && s_miod[i] == prev)) begin
                ev_any = 1'b1;
                ev_idx = SW'(i);
            end
        end
        sf_any = fr_any || ev_any;
        sf_idx = ((fr_any) ? ( fr_idx ) : ( ev_idx ));
    end

    logic          nk_hit; // network of the record
    logic [NW-1:0] nk_idx;
    logic          nf_any; // a free slot
    logic [NW-1:0] nf_idx;

    always_comb begin
        nk_hit = 1'b0;
        nk_idx = '0;
        nf_any = 1'b0;
        nf_idx = '0;
        for (int i = 0; i < NNET; i++) begin
            if (!nk_hit && n_used[i] && n_id[i] == r_val[4:0]) begin
                nk_hit = 1'b1;
                nk_idx = NW'(i);
            end
            if (!nf_any && !n_used[i]) begin
                nf_any = 1'b1;
                nf_idx = NW'(i);
            end
        end
    end

    // A MASK_SAT record takes a slot, a network ID of ST8 / ST9 / ST12 too.
    logic          s_take ; always_comb s_take  = r_kind == l6_m03_pkg::kind_t_MASK_SAT && !sk_hit && sf_any;
    logic          s_ok   ; always_comb s_ok    = sk_hit || s_take;
    logic [SW-1:0] s_slot ; always_comb s_slot  = ((sk_hit) ? ( sk_idx ) : ( sf_idx ));
    logic          n_en   ; always_comb n_en    = i_net_en[r_val[4:0]];
    logic          n_take ; always_comb n_take  = x_nrec && n_en && !nk_hit;
    logic [NW-1:0] n_slot ; always_comb n_slot  = ((x_nrec) ? (
        (((nk_hit) ? ( nk_idx ) : (nf_any) ? ( nf_idx ) : ( n_rr )))
    ) : (
        a_net
    ));
    logic          n_ok   ; always_comb n_ok    = ((x_nrec) ? ( n_en ) : ( a_net_ok ));
    logic          n_fl   ; always_comb n_fl    = ((x_nrec) ? ( !n_en ) : ( a_net_fl ));
    logic          r_store; always_comb r_store = x_op && x_rng && (!x_sat || s_ok) && (!x_net || n_ok);
    logic          r_drop ; always_comb r_drop  = x_op && !(x_net && n_fl) && !r_store;

    // The row and value being written.
    logic            o_mv  ; always_comb o_mv   = m_valid[op_row];
    logic [SEQW-1:0] o_vseq; always_comb o_vseq = v_seq[op_adr];
    logic            take  ; always_comb take   = newer(o_mv, m_iod[op_row], m_tow[op_row], a_iod, a_tow, act_ok, act);
    // The previous update of the row: as it is when the message writes it
    // first, as it was before that otherwise (the cells of a satellite come
    // one after another).
    logic            first ; always_comb first  = !(o_mv && m_seq[op_row] == a_seq);
    logic            ref_mv; always_comb ref_mv = ((first) ? ( o_mv ) : ( pr_row == op_row && pr_mv ));
    logic [SEQW-1:0] ref_sq; always_comb ref_sq = ((first) ? ( m_seq[op_row] ) : ( pr_seq ));
    logic            lost  ; always_comb lost   = op_disc && ref_mv && o_vseq == ref_sq && !v_na[op_adr] && !op_na
        && v_val[op_adr] != op_val;
    logic [SEQW-1:0] seq1; always_comb seq1 = revision + 1;

    always_ff @ (posedge i_clk, negedge i_rst) begin
        if (!i_rst) begin
            wptr     <= '0;
            rptr     <= '0;
            qw       <= '0;
            qr       <= '0;
            in_open  <= 1'b0;
            in_skip  <= 1'b0;
            in_ovf   <= 1'b0;
            in_start <= '0;
            ih_st    <= '0;
            ih_tow   <= '0;
            ih_ui    <= '0;
            ih_mmi   <= 1'b0;
            ih_iod   <= '0;
            ih_prn   <= '0;
            ih_fpid  <= '0;
            ih_pat   <= '0;
            ih_cnt   <= '0;
            for (int i = 0; i < NSAT; i++) begin
                s_used[i] <= 1'b0;
                s_gnss[i] <= '0;
                s_sat[i]  <= '0;
                s_miod[i] <= '0;
            end
            for (int i = 0; i < NNET; i++) begin
                n_used[i] <= 1'b0;
                n_id[i]   <= '0;
            end
            n_rr <= '0;
            for (int i = 0; i < NROW; i++) begin
                m_valid[i] <= 1'b0;
                m_st[i]    <= '0;
                m_iod[i]   <= '0;
                m_tow[i]   <= '0;
                m_ui[i]    <= '0;
                m_prn[i]   <= '0;
                m_fpid[i]  <= '0;
                m_pat[i]   <= '0;
                m_cnt[i]   <= '0;
                m_seq[i]   <= '0;
            end
            for (int i = 0; i < NVAL; i++) begin
                v_seq[i]  <= '0;
                v_na[i]   <= 1'b0;
                v_flag[i] <= 1'b0;
                v_val[i]  <= '0;
            end
            state    <= state_t_IDLE;
            a_st     <= '0;
            a_tow    <= '0;
            a_ui     <= '0;
            a_mmi    <= 1'b0;
            a_iod    <= '0;
            a_prn    <= '0;
            a_fpid   <= '0;
            a_pat    <= '0;
            a_cnt    <= '0;
            a_seq    <= '0;
            a_left   <= '0;
            a_net    <= '0;
            a_net_ok <= 1'b0;
            a_net_fl <= 1'b0;
            a_pend   <= '0;
            a_pend_v <= 1'b0;
            op_g     <= l6_m04_pkg::group_t_MASK;
            op_s     <= '0;
            op_n     <= '0;
            op_c     <= '0;
            op_val   <= '0;
            op_na    <= 1'b0;
            op_disc  <= 1'b0;
            op_two   <= 1'b0;
            op_row   <= '0;
            op_adr   <= '0;
            pr_row   <= '0;
            pr_seq   <= '0;
            pr_mv    <= 1'b0;
            act_ok   <= 1'b0;
            act      <= '0;
            prev_ok  <= 1'b0;
            prev     <= '0;
            revision <= '0;
            settled  <= 1'b0;
            applied  <= 1'b0;
            cnt_com  <= '0;
            cnt_dis  <= '0;
            cnt_skp  <= '0;
            cnt_stl  <= '0;
            cnt_drp  <= '0;
        end else begin
            applied <= 1'b0;

            // ---- intake: the message coming in ----

            if (i_hdr_valid) begin
                if (in_open && !in_skip) begin // no end: drop it
                    cnt_dis <= cnt_dis + (1);
                end
                in_open <= 1'b1;
                in_skip <= !i_hdr_tow_valid || i_hdr_subtype == 4'd0 || i_hdr_subtype == 4'd10 || i_hdr_subtype > 4'd12;
                in_ovf  <= 1'b0;
                wptr    <= in_start; // drops the records of an open one
                ih_st   <= i_hdr_subtype;
                ih_tow  <= i_hdr_tow;
                ih_ui   <= i_hdr_interval;
                ih_mmi  <= i_hdr_mmi;
                ih_iod  <= i_hdr_iod;
                ih_prn  <= i_hdr_prn;
                ih_fpid <= i_hdr_fpid;
                ih_pat  <= i_hdr_pattern_id;
                ih_cnt  <= i_hdr_cnt_clk;
            end
            if (i_rec_valid && in_open && !in_skip && !in_ovf && kept(i_rec_kind)) begin
                if (b_full) begin
                    in_ovf <= 1'b1;
                end else begin
                    wptr <= wptr + (1);
                end
            end
            if (i_end_valid && in_open) begin
                in_open <= 1'b0;
                if (in_skip) begin
                    cnt_skp <= cnt_skp + (1);
                end else if (commit) begin
                    qw       <= qw       + (1);
                    in_start <= wptr;
                end else begin
                    cnt_dis <= cnt_dis + (1);
                    wptr    <= in_start;
                end
            end

            // ---- applying the queued messages ----

            case (state)
                state_t_IDLE: begin
                    if (q_any && !i_hold) begin
                        a_st     <= h_st;
                        a_tow    <= q_tow[qh];
                        a_ui     <= q_ui[qh];
                        a_mmi    <= q_mmi[qh];
                        a_iod    <= h_iod;
                        a_prn    <= q_prn[qh];
                        a_fpid   <= q_fpid[qh];
                        a_pat    <= q_pat[qh];
                        a_cnt    <= q_cnt[qh];
                        a_left   <= h_n;
                        a_seq    <= ((seq1 == '0) ? ( 1 ) : ( seq1 ));
                        a_net_ok <= 1'b0;
                        a_net_fl <= 1'b0;
                        a_pend_v <= 1'b0;
                        qr       <= qr       + (1);
                        // a mask with a new IOD starts a generation
                        if (h_st == 4'd1 && !(act_ok && act == h_iod)) begin
                            prev_ok <= act_ok;
                            prev    <= act;
                            act_ok  <= 1'b1;
                            act     <= h_iod;
                        end
                        state <= ((h_n == '0) ? ( state_t_FIN ) : ( state_t_REC ));
                    end
                end
                state_t_REC: begin
                    if (s_take) begin
                        s_used[s_slot] <= 1'b1;
                        s_gnss[s_slot] <= r_gnss;
                        s_sat[s_slot]  <= r_sat;
                        s_miod[s_slot] <= a_iod;
                        for (int g = 0; g < 6; g++) begin
                            m_valid[g * NSAT + s_slot] <= 1'b0;
                        end
                        for (int n = 0; n < 4 * NNET; n++) begin // STEC, SRES, NCBIAS, NPBIAS
                            m_valid[R_STEC + n * NSAT + s_slot] <= 1'b0;
                        end
                    end
                    if (x_nrec) begin
                        a_net    <= n_slot;
                        a_net_ok <= n_en;
                        a_net_fl <= !n_en;
                    end
                    if (n_take) begin
                        if (!nf_any) begin
                            n_rr <= ((n_rr == NW'((NNET - 1))) ? ( '0 ) : ( n_rr + 1 ));
                        end
                        n_used[n_slot] <= 1'b1;
                        n_id[n_slot]   <= r_val[4:0];
                        for (int g = 0; g < 4; g++) begin // STEC, SRES, NCBIAS, NPBIAS
                            for (int s = 0; s < NSAT; s++) begin
                                m_valid[R_STEC + (g * NNET + n_slot) * NSAT + s] <= 1'b0;
                            end
                        end
                        m_valid[R_TROP9 + n_slot]  <= 1'b0;
                        m_valid[R_TROP12 + n_slot] <= 1'b0;
                    end
                    if (x_pend) begin
                        a_pend   <= r_val;
                        a_pend_v <= 1'b1;
                    end
                    if (r_drop) begin
                        cnt_drp <= cnt_drp + (1);
                    end
                    op_g    <= x_g;
                    op_s    <= s_slot;
                    op_n    <= n_slot;
                    op_c    <= x_c;
                    op_val  <= ((r_kind == l6_m03_pkg::kind_t_NETWORK) ? ( a_pend ) : ( r_val ));
                    op_na   <= r_na && r_kind != l6_m03_pkg::kind_t_NETWORK;
                    op_disc <= x_disc;
                    op_two  <= x_two;
                    rptr    <= rptr    + (1);
                    a_left  <= a_left  - (1);
                    state   <= ((r_store) ? ( state_t_RD ) : (a_left == 1) ? ( state_t_FIN ) : ( state_t_REC ));
                end
                state_t_RD: begin
                    op_row <= row_of(op_g, op_s, op_n);
                    op_adr <= addr_of(op_g, op_s, op_n, op_c);
                    state  <= state_t_WR;
                end
                state_t_WR: begin
                    if (take) begin
                        m_valid[op_row] <= 1'b1;
                        m_st[op_row]    <= a_st;
                        m_iod[op_row]   <= a_iod;
                        m_tow[op_row]   <= a_tow;
                        m_ui[op_row]    <= a_ui;
                        m_prn[op_row]   <= a_prn;
                        m_fpid[op_row]  <= a_fpid;
                        m_pat[op_row]   <= a_pat;
                        m_cnt[op_row]   <= a_cnt;
                        m_seq[op_row]   <= a_seq;
                        v_seq[op_adr]   <= a_seq;
                        v_na[op_adr]    <= op_na;
                        v_flag[op_adr]  <= lost;
                        v_val[op_adr]   <= op_val;
                        if (op_g == l6_m04_pkg::group_t_MASK) begin
                            s_miod[op_s] <= a_iod;
                        end
                        if (first) begin
                            pr_row <= op_row;
                            pr_seq <= m_seq[op_row];
                            pr_mv  <= o_mv;
                        end
                    end else begin
                        cnt_stl <= cnt_stl + (1);
                    end
                    if (op_two) begin // ST8: the type of the message, for this satellite
                        op_two <= 1'b0;
                        op_c   <= 8'(C_STYPE);
                        op_val <= a_pend;
                        op_na  <= 1'b0;
                        state  <= state_t_RD;
                    end else begin
                        state <= ((a_left == '0) ? ( state_t_FIN ) : ( state_t_REC ));
                    end
                end
                state_t_FIN: begin
                    revision <= a_seq;
                    settled  <= !a_mmi;
                    applied  <= 1'b1;
                    cnt_com  <= cnt_com  + (1);
                    state    <= state_t_IDLE;
                end
                default: begin
                end
            endcase
        end
    end

    // The queues themselves, not reset.
    always_ff @ (posedge i_clk) begin
        if (push) begin
            b_kind[wptr[BW - 1:0]] <= i_rec_kind;
            b_gnss[wptr[BW - 1:0]] <= i_rec_gnss;
            b_sat[wptr[BW - 1:0]]  <= i_rec_sat;
            b_sig[wptr[BW - 1:0]]  <= i_rec_sig;
            b_grid[wptr[BW - 1:0]] <= i_rec_grid;
            b_val[wptr[BW - 1:0]]  <= i_rec_value;
            b_na[wptr[BW - 1:0]]   <= i_rec_na;
        end
        if (commit) begin
            q_st[qw[QW - 1:0]]   <= ih_st;
            q_tow[qw[QW - 1:0]]  <= ih_tow;
            q_ui[qw[QW - 1:0]]   <= ih_ui;
            q_mmi[qw[QW - 1:0]]  <= ih_mmi;
            q_iod[qw[QW - 1:0]]  <= ih_iod;
            q_prn[qw[QW - 1:0]]  <= ih_prn;
            q_fpid[qw[QW - 1:0]] <= ih_fpid;
            q_pat[qw[QW - 1:0]]  <= ih_pat;
            q_cnt[qw[QW - 1:0]]  <= ih_cnt;
            q_n[qw[QW - 1:0]]    <= wptr - in_start;
        end
    end

    // ---- read port --------------------------------------------------------

    logic          rd_ok ; always_comb rd_ok  = i_rd_sat < 8'(NSAT) && i_rd_net < 8'(NNET) && i_rd_col
        < colw(i_rd_group);
    logic [RW-1:0] rd_row; always_comb rd_row = row_of(i_rd_group, i_rd_sat[SW - 1:0], i_rd_net[NW - 1:0]);
    logic [VW-1:0] rd_adr; always_comb rd_adr = addr_of(i_rd_group, i_rd_sat[SW - 1:0], i_rd_net[NW - 1:0], i_rd_col);

    logic          rd_ok_q ;
    logic [RW-1:0] rd_row_q;
    logic [VW-1:0] rd_adr_q;

    always_ff @ (posedge i_clk, negedge i_rst) begin
        if (!i_rst) begin
            rd_ok_q  <= 1'b0;
            rd_row_q <= '0;
            rd_adr_q <= '0;
        end else begin
            rd_ok_q  <= rd_ok;
            rd_row_q <= ((rd_ok) ? ( rd_row ) : ( '0 ));
            rd_adr_q <= ((rd_ok) ? ( rd_adr ) : ( '0 ));
        end
    end

    logic [SW-1:0] sl; always_comb sl = i_sl_idx[SW - 1:0];
    logic [NW-1:0] nl; always_comb nl = i_nl_idx[NW - 1:0];

    logic         lk_hit ;
    logic [8-1:0] lk_slot;

    always_comb begin
        lk_hit  = 1'b0;
        lk_slot = '0;
        for (int i = 0; i < NSAT; i++) begin
            if (!lk_hit && s_used[i] && s_gnss[i] == i_lk_gnss && s_sat[i] == i_lk_sat) begin
                lk_hit  = 1'b1;
                lk_slot = 8'(i);
            end
        end
    end

    always_comb o_busy          = state != state_t_IDLE;
    always_comb o_pending       = 8'(q_used);
    always_comb o_revision      = revision;
    always_comb o_settled       = settled;
    always_comb o_applied       = applied;
    always_comb o_applied_st    = a_st;
    always_comb o_act_ok        = act_ok;
    always_comb o_act_iod       = act;
    always_comb o_prev_ok       = prev_ok;
    always_comb o_prev_iod      = prev;
    always_comb o_cnt_commit    = cnt_com;
    always_comb o_cnt_discard   = cnt_dis;
    always_comb o_cnt_skip      = cnt_skp;
    always_comb o_cnt_stale     = cnt_stl;
    always_comb o_cnt_drop      = cnt_drp;
    always_comb o_rd_ok         = rd_ok_q;
    always_comb o_rd_mvalid     = rd_ok_q && m_valid[rd_row_q];
    always_comb o_rd_st         = m_st[rd_row_q];
    always_comb o_rd_iod        = m_iod[rd_row_q];
    always_comb o_rd_tow        = m_tow[rd_row_q];
    always_comb o_rd_interval   = m_ui[rd_row_q];
    always_comb o_rd_prn        = m_prn[rd_row_q];
    always_comb o_rd_fpid       = m_fpid[rd_row_q];
    always_comb o_rd_pattern_id = m_pat[rd_row_q];
    always_comb o_rd_cnt_clk    = m_cnt[rd_row_q];
    always_comb o_rd_seq        = m_seq[rd_row_q];
    always_comb o_rd_cur        = rd_ok_q && m_valid[rd_row_q] && v_seq[rd_adr_q] == m_seq[rd_row_q];
    always_comb o_rd_na         = v_na[rd_adr_q];
    always_comb o_rd_flag       = v_flag[rd_adr_q];
    always_comb o_rd_value      = v_val[rd_adr_q];
    always_comb o_sl_used       = i_sl_idx < 8'(NSAT) && s_used[sl];
    always_comb o_sl_gnss       = s_gnss[sl];
    always_comb o_sl_sat        = s_sat[sl];
    always_comb o_sl_miod       = s_miod[sl];
    always_comb o_nl_used       = i_nl_idx < 8'(NNET) && n_used[nl];
    always_comb o_nl_id         = n_id[nl];
    always_comb o_lk_hit        = lk_hit;
    always_comb o_lk_slot       = lk_slot;
endmodule
//# sourceMappingURL=m04_.sv.map
