/// Types and tables of the CLAS/CSSR Decoder (m03).
package l6_m03_pkg;
    /// What a record is (see m03). The LSB of the value is given for the
    /// scaled fields (IS-QZSS-L6-008 4.1.2.2).
    typedef enum logic [6-1:0] {
        kind_t_NONE,
        kind_t_MASK_GNSS, // signal mask of a GNSS
        kind_t_MASK_SAT, // cells of a satellite
        kind_t_ORBIT_IODE,
        kind_t_ORBIT_RADIAL, // 0.0016 m
        kind_t_ORBIT_ALONG, // 0.0064 m
        kind_t_ORBIT_CROSS, // 0.0064 m
        kind_t_CLOCK_C0, // 0.0016 m
        kind_t_CODE_BIAS, // 0.02 m
        kind_t_PHASE_BIAS, // 0.001 m
        kind_t_PHASE_DISC, // phase discontinuity indicator
        kind_t_URA, // class (5:3) and value (2:0)
        kind_t_NETWORK, // compact network ID
        kind_t_STEC_QI, // class and value
        kind_t_STEC_TYPE,
        kind_t_STEC_C00, // 0.05 TECU
        kind_t_STEC_C01, // 0.02 TECU/deg
        kind_t_STEC_C10, // 0.02 TECU/deg
        kind_t_STEC_C11, // 0.02 TECU/deg^2
        kind_t_STEC_C02, // 0.005 TECU/deg^2
        kind_t_STEC_C20, // 0.005 TECU/deg^2
        kind_t_STEC_RES, // 0.04 TECU
        kind_t_TROP_TYPE,
        kind_t_TROP_QI, // class and value
        kind_t_TROP_HS, // 0.004 m
        kind_t_TROP_WET, // 0.004 m
        kind_t_TROP_T00, // 0.004 m
        kind_t_TROP_T01, // 0.002 m/deg
        kind_t_TROP_T10, // 0.002 m/deg
        kind_t_TROP_T11, // 0.001 m/deg^2
        kind_t_TROP_OFFSET, // 0.02 m
        kind_t_TROP_RES, // 0.004 m
        kind_t_SI_COUNTER, // information message counter
        kind_t_SI_DATA // a byte of auxiliary frame data
    } kind_t;

    /// How a message ended (see m03).
    typedef enum logic [3-1:0] {
        status_t_OK,
        status_t_DISCONT,
        status_t_TRUNCATED,
        status_t_NO_MASK,
        status_t_UNKNOWN,
        status_t_OVERFLOW,
        status_t_RESERVED
    } status_t;

    /// The kinds whose value is a signed integer.
    function automatic logic is_signed(
        input var kind_t k
    ) ;
        return ((k) inside {
            kind_t_ORBIT_RADIAL, kind_t_ORBIT_ALONG, kind_t_ORBIT_CROSS, kind_t_CLOCK_C0, kind_t_CODE_BIAS,
            kind_t_PHASE_BIAS, kind_t_STEC_C00, kind_t_STEC_C01, kind_t_STEC_C10, kind_t_STEC_C11, kind_t_STEC_C02,
            kind_t_STEC_C20, kind_t_STEC_RES, kind_t_TROP_HS, kind_t_TROP_WET, kind_t_TROP_T00, kind_t_TROP_T01,
            kind_t_TROP_T10, kind_t_TROP_T11, kind_t_TROP_RES
        });
    endfunction

    /// Nominal validity period in s (Table 4.1.1-3), 0 where none applies.
    function automatic logic [7-1:0] validity(
        input var kind_t k
    ) ;
        case (k)
            kind_t_NONE, kind_t_MASK_GNSS, kind_t_MASK_SAT, kind_t_NETWORK, kind_t_SI_COUNTER,
            kind_t_SI_DATA: return 7'd0;
            kind_t_CLOCK_C0: return 7'd10;
            default        : return 7'd60;
        endcase
    endfunction

    /// SSR update interval in s (Table 4.1.2-6).
    function automatic logic [14-1:0] interval_s(
        input var logic [4-1:0] ui
    ) ;
        case (ui)
            4'd0   : return 14'd1;
            4'd1   : return 14'd2;
            4'd2   : return 14'd5;
            4'd3   : return 14'd10;
            4'd4   : return 14'd15;
            4'd5   : return 14'd30;
            4'd6   : return 14'd60;
            4'd7   : return 14'd120;
            4'd8   : return 14'd240;
            4'd9   : return 14'd300;
            4'd10  : return 14'd600;
            4'd11  : return 14'd900;
            4'd12  : return 14'd1800;
            4'd13  : return 14'd3600;
            4'd14  : return 14'd7200;
            default: return 14'd10800;
        endcase
    endfunction

    /// ST12 STEC residual size -> LSB in units of 0.04 TECU (Table 4.1.2-40).
    function automatic logic [16-1:0] stec_mult(
        input var logic [2-1:0] size
    ) ;
        case (size)
            2'd1   : return 16'd3;
            2'd2   : return 16'd4;
            2'd3   : return 16'd6;
            default: return 16'd1;
        endcase
    endfunction

    /// A field of w bits (1 .. 16) in the low bits of v, as a 16-bit value,
    /// sign extended if s; bit 16 is 1 for "data not available", the most
    /// negative value of a signed field.
    function automatic logic [17-1:0] fmt(
        input var logic [20-1:0] v,
        input var logic [6-1:0]  w,
        input var logic          s
    ) ;
        logic [16-1:0] hi ;
        logic [16-1:0] x  ;
        logic [6-1:0]  top;
        logic          neg;

        hi  = 16'hffff << w;
        x   = v[15:0] & ~hi;
        top = w - 6'd1;
        neg = s && x[top[3:0]];
        if (neg) begin
            x |= hi;
        end
        return {neg && (v[15:0] & ~hi) == 16'h0001 << (w - 6'd1), x};
    endfunction
endpackage

/// CLAS/CSSR Decoder (prd-mpe/02/02.03.md, "2.3. CLAS/CSSR Decoder").
///
/// Takes the data parts handed over by the L6 Frame Processor (m02), joins
/// them into the Compact SSR bit stream of each subframe (2.3.1) and decodes
/// the messages of message type 4073, sub types 1 to 12, in it (IS-QZSS-L6-008
/// 4.1.2.2). The result is a stream of events, at most one per clock:
///
///   header  o_hdr_valid, when the common header of a message has been read
///           (2.3.4): sub type, epoch, update interval, MMI, IOD SSR, with the
///           epoch made absolute (2.3.5) and the interval looked up (2.3.6),
///           and the PRN / facility / pattern IDs and i_cnt_clk of the data
///           part the message started in
///   record  o_rec_valid, one per field of the message body: what it is
///           (o_rec_kind), which satellite / signal / grid it is for, its
///           value and whether it is "data not available" (2.3.12), with the
///           nominal validity period of the kind (2.3.6)
///   end     o_end_valid, the status of the message and its length in bits
///
/// Every header is followed by its records and by exactly one end. A message
/// is only valid if its end says OK; the records of a message that ends
/// otherwise must be dropped (2.3.2), so a store downstream should update
/// atomically on the end (2.4).
///
/// Stream (2.3.1, 2.3.2): a subframe (5 data parts) starts with a message, the
/// messages follow each other without gaps and may run from one data part
/// into the next, and the rest of the subframe after the last one is padding,
/// which is recognized by a message number other than 4073. The decoder
/// starts at every data part with the subframe indicator set. A data part
/// that is uncorrectable, has an alert, a vendor ID other than CLAS, or (other
/// than at a subframe start) the discontinuity flag, stops the decoding until
/// the next subframe start, and so does any error in a message. A message
/// still open when that happens ends with DISCONT; one still open when the
/// next subframe starts ends with TRUNCATED (DISCONT if that data part has
/// the discontinuity flag). Bits of a message whose header has not been
/// output yet are dropped silently.
///
/// Masks (2.3.8 - 2.3.10): the satellite, signal and cell masks of sub type 1
/// are kept expanded, as an ordered list of satellites with the signals of
/// each one, for NMASK generations told apart by their IOD SSR. A new mask
/// replaces the one with the same IOD, else an empty slot, else the oldest
/// generation; it is only usable once it has been received completely.
/// Sub types 2 to 9, 11 and 12 are decoded with the mask of their IOD; if
/// there is none the message ends with NO_MASK, as its length is unknown.
///
/// Records, in the order of the fields in the message (o_rec_value holds the
/// raw value, sign extended for the signed fields; the LSB is that of the
/// specification, except for STEC_RES):
///
///   ST1   MASK_GNSS per GNSS (value: signal mask, bit s = signal s; sig: 1
///         if a cell mask was sent), then MASK_SAT per satellite of the GNSS
///         (value: its cells, bit s = signal s; all the signals without a
///         cell mask)
///   ST2   per satellite ORBIT_IODE, ORBIT_RADIAL, ORBIT_ALONG, ORBIT_CROSS
///   ST3   per satellite CLOCK_C0
///   ST4   per cell CODE_BIAS
///   ST5   per cell PHASE_BIAS, PHASE_DISC
///   ST6   NETWORK (with network bias correction), per cell of the satellites
///         of the network CODE_BIAS, PHASE_BIAS and PHASE_DISC as flagged
///   ST7   per satellite URA
///   ST8   STEC_TYPE, NETWORK, per satellite of the network STEC_QI and
///         STEC_C00 .. STEC_C20 as the type requires
///   ST9   TROP_TYPE, NETWORK, TROP_QI, per grid TROP_HS, TROP_WET and per
///         satellite of the network STEC_RES
///   ST10  SI_COUNTER, per byte of auxiliary frame data SI_DATA (grid: the
///         index of the byte)
///   ST11  NETWORK (with network correction), per satellite of the network
///         the orbit records and CLOCK_C0 as flagged
///   ST12  NETWORK, then if present TROP_QI, TROP_TYPE, TROP_T00 .. TROP_T11,
///         TROP_OFFSET and per grid TROP_RES, then per satellite of the
///         network STEC_QI, STEC_TYPE, STEC_C00 .. and per grid STEC_RES
///
/// STEC_RES is in units of 0.04 TECU: the residuals of ST12, whose LSB depends
/// on their size (0.04, 0.12, 0.16 or 0.24 TECU), are multiplied by 1, 3, 4
/// or 6. In ST12, bit 0 of the availability fields is taken as the
/// polynomial (functional) part and bit 1 as the residual part (Table
/// 4.1.2-41); the quality indicators come with either. CLAS sends 3 for both.
///
/// Satellites are given by GNSS ID and satellite ID 1 .. 40 of the mask
/// (Table 4.1.2-9; QZSS ID n is PRN 192 + n), signals by their index in the
/// signal mask (Table 4.1.2-10).
///
/// Epoch (2.3.5): o_hdr_tow is the time of week of the message in seconds.
/// Sub type 1 carries it; the hourly epoch of the other sub types is put in
/// the hour nearest to the previous epoch, starting from the last complete
/// sub type 1. o_hdr_tow_valid is 0 before the first one, for a hourly epoch
/// of 3600 or more (data not available) and for sub type 10. The week number
/// is not in the Compact SSR messages.
///
/// End status: OK, DISCONT, TRUNCATED, NO_MASK, UNKNOWN (sub type 0 or 13 ..
/// 15, whose length is unknown), OVERFLOW (a mask with more than MAXSAT
/// satellites), RESERVED (a reserved value that leaves the length unknown:
/// tropospheric correction type 3 in ST12).
///
/// Timing: the decoder reads one bit per clock, plus a clock for each step
/// that reads none (per satellite, per cell, per message ...): a data part
/// takes a little over 1695 clocks (2004 at most in the test). A data part is
/// accepted when o_ready is 1; one that comes while o_ready is 0 is lost, and
/// the open message ends with DISCONT. The data parts come once a second, so
/// at 25 MHz the decoder is idle nearly all the time.
module l6_m03
    import l6_m03_pkg::*;
#(
    /// Width of i_cnt_clk / o_hdr_cnt_clk (see m02).
    parameter int unsigned CNTW = 20,
    /// Satellites a mask can hold, over all GNSS. CLAS augments up to about
    /// 20; the format allows 40 per GNSS.
    parameter int unsigned MAXSAT = 32,
    /// Mask generations kept (2.3.10), at least 2: the active one and the
    /// previous one.
    parameter int unsigned NMASK = 2
) (
    input  var logic                           i_clk                    ,
    input  var logic                           i_rst                    ,
    input  var logic                           i_valid                  , // one clock, a data part from m02
    input  var logic                [8-1:0]    i_prn                    ,
    input  var logic                [3-1:0]    i_vendor_id              ,
    input  var logic                [2-1:0]    i_facility_pattern_id    ,
    input  var logic                [2-1:0]    i_pattern_id             ,
    input  var logic                           i_subframe_indicator     ,
    input  var logic                           i_alert                  ,
    input  var logic                [2-1:0]    i_rs_status              ,
    input  var logic                           i_discontinuity          ,
    input  var logic                [CNTW-1:0] i_cnt_clk                ,
    input  var logic                [1695-1:0] i_payload                , // data part, first bit at the MSB
    output var logic                           o_ready                  , // a data part can be accepted
    output var logic                           o_synced                 , // the message boundaries are known
    output var logic                           o_hdr_valid              , // one clock, a message header
    output var logic                [4-1:0]    o_hdr_subtype            ,
    output var logic                [20-1:0]   o_hdr_epoch              , // as sent: GPS epoch time (ST1) or hourly epoch
    output var logic                [20-1:0]   o_hdr_tow                , // time of week, s
    output var logic                           o_hdr_tow_valid          ,
    output var logic                [4-1:0]    o_hdr_interval           , // SSR update interval as sent
    output var logic                [14-1:0]   o_hdr_interval_s         , // the same in s (0 for ST10)
    output var logic                           o_hdr_mmi                ,
    output var logic                [4-1:0]    o_hdr_iod                ,
    output var logic                [8-1:0]    o_hdr_prn                , // of the data part the message started in
    output var logic                [2-1:0]    o_hdr_facility_pattern_id,
    output var logic                [2-1:0]    o_hdr_pattern_id         ,
    output var logic                [CNTW-1:0] o_hdr_cnt_clk            ,
    output var logic                           o_rec_valid              , // one clock, a record
    output var l6_m03_pkg::kind_t              o_rec_kind               ,
    output var logic                [4-1:0]    o_rec_gnss               ,
    output var logic                [6-1:0]    o_rec_sat                , // satellite ID 1 .. 40, 0 if none
    output var logic                [4-1:0]    o_rec_sig                , // signal, for the cell records (ST1: see below)
    output var logic                [6-1:0]    o_rec_grid               , // grid, or byte for SI_DATA
    output var logic                [16-1:0]   o_rec_value              ,
    output var logic                           o_rec_na                 , // data not available
    output var logic                [7-1:0]    o_rec_validity           , // nominal validity period, s (0: none)
    output var logic                           o_end_valid              , // one clock, the end of a message
    output var l6_m03_pkg::status_t            o_end_status             ,
    output var logic                [14-1:0]   o_end_bits                // bits of the message read
);


    localparam int unsigned PAYLOAD = 1695;
    localparam int unsigned MSGNO   = 4073;
    localparam int unsigned WEEK    = 604800;
    localparam int unsigned GALILEO = 2;
    localparam int unsigned SATW    = $clog2(MAXSAT + 1); // 0 .. MAXSAT
    localparam int unsigned SIXW    = $clog2(MAXSAT); // 0 .. MAXSAT - 1
    localparam int unsigned SLW     = $clog2(NMASK);
    localparam int unsigned IXW     = $clog2(NMASK * MAXSAT);

    typedef enum logic [7-1:0] {
        state_t_WAIT, // for a subframe start
        // common header
        state_t_MT,
        state_t_ST,
        state_t_TOW,
        state_t_EP,
        state_t_UI,
        state_t_MMI,
        state_t_IOD,
        // sub type 1
        state_t_NSYS,
        state_t_C_SYS,
        state_t_GNSS,
        state_t_SATM,
        state_t_SIGM,
        state_t_CMA,
        state_t_C_SAT1,
        state_t_CELL,
        // sub type 10
        state_t_SICNT,
        state_t_SISIZE,
        state_t_SIDATA,
        // body headers
        state_t_C_BODY,
        state_t_FLAG1,
        state_t_FLAG2,
        state_t_FLAG3,
        state_t_NID,
        state_t_C_NETM,
        state_t_NETM,
        state_t_STYP8,
        state_t_TTYP9,
        state_t_SRR9,
        state_t_TQI9,
        state_t_NGRID9,
        state_t_C_GRID9,
        state_t_HS9,
        state_t_WET9,
        state_t_RES9,
        state_t_TAV,
        state_t_SAV,
        state_t_NGRID12,
        state_t_C_TROP12,
        state_t_TQI12,
        state_t_TTYP12,
        state_t_T00,
        state_t_T01,
        state_t_T10,
        state_t_T11,
        state_t_C_WET12,
        state_t_TRS12,
        state_t_TOFF12,
        state_t_C_TRES12,
        state_t_TRES12,
        state_t_C_STEC12,
        // per satellite / cell
        state_t_C_SAT,
        state_t_IODE,
        state_t_RAD,
        state_t_ALG,
        state_t_CRS,
        state_t_C0,
        state_t_C_CELL,
        state_t_CB,
        state_t_PB,
        state_t_PDI,
        state_t_URA,
        state_t_SQI,
        state_t_STYP12,
        state_t_C00,
        state_t_C01,
        state_t_C10,
        state_t_C11,
        state_t_C02,
        state_t_C20,
        state_t_SRS12,
        state_t_C_SRES12,
        state_t_SRES12,
        state_t_END_
    } state_t;

    /// The states that do not read a bit.
    function automatic logic is_ctrl(
        input var state_t s
    ) ;
        return ((s) inside {
            state_t_C_SYS, state_t_C_SAT1, state_t_C_BODY, state_t_C_NETM, state_t_C_GRID9, state_t_C_TROP12,
            state_t_C_WET12, state_t_C_TRES12, state_t_C_STEC12, state_t_C_SAT, state_t_C_CELL, state_t_C_SRES12,
            state_t_END_
        });
    endfunction

    /// The record a field gives, NONE for the fields that only steer the parser.
    function automatic kind_t kind_of(
        input var state_t s
    ) ;
        case (s)
            state_t_SICNT                : return l6_m03_pkg::kind_t_SI_COUNTER;
            state_t_SIDATA               : return l6_m03_pkg::kind_t_SI_DATA;
            state_t_NID                  : return l6_m03_pkg::kind_t_NETWORK;
            state_t_STYP8, state_t_STYP12: return l6_m03_pkg::kind_t_STEC_TYPE;
            state_t_TTYP9, state_t_TTYP12: return l6_m03_pkg::kind_t_TROP_TYPE;
            state_t_TQI9, state_t_TQI12  : return l6_m03_pkg::kind_t_TROP_QI;
            state_t_HS9                  : return l6_m03_pkg::kind_t_TROP_HS;
            state_t_WET9                 : return l6_m03_pkg::kind_t_TROP_WET;
            state_t_RES9, state_t_SRES12 : return l6_m03_pkg::kind_t_STEC_RES;
            state_t_T00                  : return l6_m03_pkg::kind_t_TROP_T00;
            state_t_T01                  : return l6_m03_pkg::kind_t_TROP_T01;
            state_t_T10                  : return l6_m03_pkg::kind_t_TROP_T10;
            state_t_T11                  : return l6_m03_pkg::kind_t_TROP_T11;
            state_t_TOFF12               : return l6_m03_pkg::kind_t_TROP_OFFSET;
            state_t_TRES12               : return l6_m03_pkg::kind_t_TROP_RES;
            state_t_IODE                 : return l6_m03_pkg::kind_t_ORBIT_IODE;
            state_t_RAD                  : return l6_m03_pkg::kind_t_ORBIT_RADIAL;
            state_t_ALG                  : return l6_m03_pkg::kind_t_ORBIT_ALONG;
            state_t_CRS                  : return l6_m03_pkg::kind_t_ORBIT_CROSS;
            state_t_C0                   : return l6_m03_pkg::kind_t_CLOCK_C0;
            state_t_CB                   : return l6_m03_pkg::kind_t_CODE_BIAS;
            state_t_PB                   : return l6_m03_pkg::kind_t_PHASE_BIAS;
            state_t_PDI                  : return l6_m03_pkg::kind_t_PHASE_DISC;
            state_t_URA                  : return l6_m03_pkg::kind_t_URA;
            state_t_SQI                  : return l6_m03_pkg::kind_t_STEC_QI;
            state_t_C00                  : return l6_m03_pkg::kind_t_STEC_C00;
            state_t_C01                  : return l6_m03_pkg::kind_t_STEC_C01;
            state_t_C10                  : return l6_m03_pkg::kind_t_STEC_C10;
            state_t_C11                  : return l6_m03_pkg::kind_t_STEC_C11;
            state_t_C02                  : return l6_m03_pkg::kind_t_STEC_C02;
            state_t_C20                  : return l6_m03_pkg::kind_t_STEC_C20;
            default                      : return l6_m03_pkg::kind_t_NONE;
        endcase
    endfunction

    /// Records of a satellite, of a cell, of a grid point.
    function automatic logic per_sat(
        input var state_t s
    ) ;
        return ((s) inside {
            state_t_RES9, state_t_IODE, state_t_RAD, state_t_ALG, state_t_CRS, state_t_C0, state_t_CB, state_t_PB,
            state_t_PDI, state_t_URA, state_t_SQI, state_t_STYP12, state_t_C00, state_t_C01, state_t_C10, state_t_C11,
            state_t_C02, state_t_C20, state_t_SRES12
        });
    endfunction

    function automatic logic per_sig(
        input var state_t s
    ) ;
        return ((s) inside {state_t_CB, state_t_PB, state_t_PDI});
    endfunction

    function automatic logic per_grid(
        input var state_t s
    ) ;
        return ((s) inside {state_t_SIDATA, state_t_HS9, state_t_WET9, state_t_RES9, state_t_TRES12, state_t_SRES12});
    endfunction

    /// Lowest set bit of a 16-bit mask.
    function automatic logic [4-1:0] ffs16(
        input var logic [16-1:0] m
    ) ;
        logic [4-1:0] r;
        r = 4'd0;
        for (int i = 0; i < 16; i++) begin
            if (m[15 - i]) begin
                r = 4'((15 - i));
            end
        end
        return r;
    endfunction

    // ---- input buffer -----------------------------------------------------

    logic [PAYLOAD-1:0] sbuf  ; // bits not read yet, the next one at the MSB
    logic [11-1:0]      nbuf  ;
    logic               lost  ; // a data part came while busy
    logic [8-1:0]       p_prn ; // header fields of the data part in sbuf
    logic [2-1:0]       p_fpid;
    logic [2-1:0]       p_pat ;
    logic [CNTW-1:0]    p_cnt ;

    // ---- parser state -----------------------------------------------------

    state_t             state ;
    logic    [20-1:0]   acc   ; // bits of the current field so far
    logic    [6-1:0]    cnt   ; // and how many
    logic               open  ; // a header has been output, the end has not
    status_t            est   ; // status for END_
    logic    [14-1:0]   mbits ; // bits of the current message
    logic    [4-1:0]    st    ; // sub type
    logic    [20-1:0]   ep    ; // epoch as sent
    logic    [4-1:0]    ui    ;
    logic               mmi   ;
    logic    [4-1:0]    iod   ;
    logic    [8-1:0]    m_prn ; // header fields of the part the message started in
    logic    [2-1:0]    m_fpid;
    logic    [2-1:0]    m_pat ;
    logic    [CNTW-1:0] m_cnt ;

    logic              f1    ; // ST6 code bias / ST11 orbit existing
    logic              f2    ; // ST6 phase bias / ST11 clock existing
    logic              srange; // ST9 STEC residual correction range
    logic [2-1:0]      tav   ; // ST12 tropospheric correction availability
    logic [2-1:0]      sav   ; // ST12 STEC correction availability
    logic [2-1:0]      ttype ; // ST12 tropospheric correction type
    logic              tsize ; // ST12 troposphere residual size
    logic [2-1:0]      ctype ; // STEC correction type
    logic [2-1:0]      ssize ; // ST12 STEC residual size
    logic [6-1:0]      ngrid ;
    logic [6-1:0]      gi    ; // grid, or byte of ST10
    logic [5-1:0]      nbytes; // ST10 auxiliary frame data bytes
    logic [MAXSAT-1:0] net   ; // satellites of the network, bit i = satellite i of the mask
    logic [SATW-1:0]   si    ; // satellite of the mask
    logic [16-1:0]     rem   ; // cells of the satellite still to go
    logic [4-1:0]      sig   ; // the current cell
    logic [4-1:0]      c_gnss; // the current satellite
    logic [6-1:0]      c_id  ;

    // ---- masks ------------------------------------------------------------

    logic            sl_valid [NMASK]         ;
    logic [4-1:0]    sl_iod   [NMASK]         ;
    logic [SATW-1:0] sl_nsat  [NMASK]         ;
    logic [4-1:0]    sl_gnss  [NMASK * MAXSAT];
    logic [6-1:0]    sl_id    [NMASK * MAXSAT];
    logic [16-1:0]   sl_cells [NMASK * MAXSAT];
    logic [SLW-1:0]  wp                       ; // slot of the oldest generation
    logic [SLW-1:0]  ms                       ; // slot of the message being decoded
    logic [SATW-1:0] nsat                     ; // its satellites
    logic            hit                      ; // ST1: a slot already has this IOD
    logic [SLW-1:0]  ws                       ; // ST1: slot being written
    logic [SATW-1:0] wn                       ; // ST1: satellites written
    logic [SATW-1:0] first                    ; // ST1: first satellite of the GNSS
    logic [4-1:0]    nsys                     ; // ST1: GNSS still to go
    logic [4-1:0]    gnss                     ; // ST1: the current GNSS
    logic [16-1:0]   sigm                     ; // ST1: its signal mask, bit s = signal s
    logic            cma                      ; // ST1: cell-mask availability
    logic            over                     ; // ST1: more satellites than MAXSAT
    logic [16-1:0]   cells                    ; // ST1: cells of the current satellite

    // ---- time -------------------------------------------------------------

    logic          ref_ok ;
    logic [20-1:0] ref_tow; // time of week of the last epoch
    logic [12-1:0] ref_soh; // and its second in the hour
    logic [20-1:0] dv     ; // ST1 time of week, reduced modulo 3600

    // ---- outputs ----------------------------------------------------------

    logic               hdr_valid ;
    logic    [4-1:0]    hdr_st    ;
    logic    [20-1:0]   hdr_epoch ;
    logic    [20-1:0]   hdr_tow   ;
    logic               hdr_tow_ok;
    logic    [4-1:0]    hdr_ui    ;
    logic    [14-1:0]   hdr_ui_s  ;
    logic               hdr_mmi   ;
    logic    [4-1:0]    hdr_iod   ;
    logic    [8-1:0]    hdr_prn   ;
    logic    [2-1:0]    hdr_fpid  ;
    logic    [2-1:0]    hdr_pat   ;
    logic    [CNTW-1:0] hdr_cnt   ;
    logic               rec_valid ;
    kind_t              rec_kind  ;
    logic    [4-1:0]    rec_gnss  ;
    logic    [6-1:0]    rec_sat   ;
    logic    [4-1:0]    rec_sig   ;
    logic    [6-1:0]    rec_grid  ;
    logic    [16-1:0]   rec_value ;
    logic               rec_na    ;
    logic               end_valid ;
    status_t            end_status;
    logic    [14-1:0]   end_bits  ;

    // ---- the next bit -----------------------------------------------------

    logic          nb  ; always_comb nb   = sbuf[PAYLOAD - 1];
    logic [20-1:0] val ; always_comb val  = {acc[18:0], nb};
    logic [4-1:0]  s_lo; always_comb s_lo = ffs16(rem);
    logic [16-1:0] rem1; always_comb rem1 = rem & ~(16'h0001 << s_lo);

    logic [6-1:0] fw; // width of the current field

    always_comb begin
        case (state)
            state_t_MT     : fw = 6'd12;
            state_t_ST     : fw = 6'd4;
            state_t_TOW    : fw = 6'd20;
            state_t_EP     : fw = 6'd12;
            state_t_UI     : fw = 6'd4;
            state_t_MMI    : fw = 6'd1;
            state_t_IOD    : fw = 6'd4;
            state_t_NSYS   : fw = 6'd4;
            state_t_GNSS   : fw = 6'd4;
            state_t_SATM   : fw = 6'd40;
            state_t_SIGM   : fw = 6'd16;
            state_t_CMA    : fw = 6'd1;
            state_t_SICNT  : fw = 6'd3;
            state_t_SISIZE : fw = 6'd2;
            state_t_SIDATA : fw = 6'd8;
            state_t_FLAG1  : fw = 6'd1;
            state_t_FLAG2  : fw = 6'd1;
            state_t_FLAG3  : fw = 6'd1;
            state_t_NID    : fw = 6'd5;
            state_t_NETM   : fw = 6'(nsat);
            state_t_STYP8  : fw = 6'd2;
            state_t_TTYP9  : fw = 6'd2;
            state_t_SRR9   : fw = 6'd1;
            state_t_TQI9   : fw = 6'd6;
            state_t_NGRID9 : fw = 6'd6;
            state_t_HS9    : fw = 6'd9;
            state_t_WET9   : fw = 6'd8;
            state_t_RES9   : fw = ((srange) ? ( 6'd16 ) : ( 6'd7 ));
            state_t_TAV    : fw = 6'd2;
            state_t_SAV    : fw = 6'd2;
            state_t_NGRID12: fw = 6'd6;
            state_t_TQI12  : fw = 6'd6;
            state_t_TTYP12 : fw = 6'd2;
            state_t_T00    : fw = 6'd9;
            state_t_T01    : fw = 6'd7;
            state_t_T10    : fw = 6'd7;
            state_t_T11    : fw = 6'd7;
            state_t_TRS12  : fw = 6'd1;
            state_t_TOFF12 : fw = 6'd4;
            state_t_TRES12 : fw = ((tsize) ? ( 6'd8 ) : ( 6'd6 ));
            state_t_IODE   : fw = ((c_gnss == 4'(GALILEO)) ? ( 6'd10 ) : ( 6'd8 ));
            state_t_RAD    : fw = 6'd15;
            state_t_ALG    : fw = 6'd13;
            state_t_CRS    : fw = 6'd13;
            state_t_C0     : fw = 6'd15;
            state_t_CB     : fw = 6'd11;
            state_t_PB     : fw = 6'd15;
            state_t_PDI    : fw = 6'd2;
            state_t_URA    : fw = 6'd6;
            state_t_SQI    : fw = 6'd6;
            state_t_STYP12 : fw = 6'd2;
            state_t_C00    : fw = 6'd14;
            state_t_C01    : fw = 6'd12;
            state_t_C10    : fw = 6'd12;
            state_t_C11    : fw = 6'd10;
            state_t_C02    : fw = 6'd8;
            state_t_C20    : fw = 6'd8;
            state_t_SRS12  : fw = 6'd2;
            state_t_SRES12 : fw = (((ssize) ==? (2'd2)) ? (
                6'd5
            ) : ((ssize) ==? (2'd3)) ? (
                6'd7
            ) : (
                6'd4
            ));
            default        : fw = 6'd1;
        endcase
    end

    // A cell field ends with the last signal of the mask, the others after fw bits.
    logic last; always_comb last = ((state == state_t_CELL) ? ( rem1 == '0 ) : ( cnt == fw - 6'd1 ));

    // The field just completed, as a record.
    kind_t          kind ; always_comb kind  = kind_of(state);
    logic  [17-1:0] fmtd ; always_comb fmtd  = fmt(val, fw, is_signed(kind));
    logic  [16-1:0] v_rec; always_comb v_rec = ((state == state_t_SRES12) ? (
        fmtd[15:0] * stec_mult(ssize)
    ) : (
        fmtd[15:0]
    ));

    // ---- epoch ------------------------------------------------------------

    // Hourly epoch -> time of week, in the hour nearest to the previous epoch.
    logic [13-1:0] d0; always_comb d0 = {1'b0, ep[11:0]} - {1'b0, ref_soh};
    // d0 is signed: more than 1800 means the previous hour, less than -1800
    // (2^13 - 1800 = 6392) the next one.
    logic          ahead ; always_comb ahead  = !d0[12] && d0 > 13'd1800;
    logic          behind; always_comb behind = d0[12] && d0 < 13'd6392;
    logic [13-1:0] d1    ; always_comb d1     = ((ahead) ? ( d0 - 13'd3600 ) : (behind) ? ( d0 + 13'd3600 ) : ( d0 ));
    logic [21-1:0] t0    ; always_comb t0     = {1'b0, ref_tow} + {{8{d1[12]}}, d1};
    logic [21-1:0] t_up  ; always_comb t_up   = t0 + 21'(WEEK);
    logic [21-1:0] t_dn  ; always_comb t_dn   = t0 - 21'(WEEK);
    logic [20-1:0] t_norm; always_comb t_norm = ((t0[20]) ? (
        t_up[19:0]
    ) : (t0 >= 21'(WEEK)) ? (
        t_dn[19:0]
    ) : (
        t0[19:0]
    ));
    logic          ep_ok ; always_comb ep_ok  = ref_ok && ep[11:0] < 12'd3600;

    // ---- mask lookup ------------------------------------------------------

    logic           lk_hit; // a mask with the IOD in val
    logic [SLW-1:0] lk_idx;
    logic           fr_any; // an empty slot
    logic [SLW-1:0] fr_idx;

    always_comb begin
        lk_hit = 1'b0;
        lk_idx = '0;
        fr_any = 1'b0;
        fr_idx = '0;
        for (int i = 0; i < NMASK; i++) begin
            if (!lk_hit && sl_valid[i] && sl_iod[i] == val[3:0]) begin
                lk_hit = 1'b1;
                lk_idx = SLW'(i);
            end
            if (!fr_any && !sl_valid[i]) begin
                fr_any = 1'b1;
                fr_idx = SLW'(i);
            end
        end
    end

    logic [IXW-1:0] ix_w; always_comb ix_w = IXW'((ws * MAXSAT + wn)); // ST1: entry being written
    logic [IXW-1:0] ix_c; always_comb ix_c = IXW'((ws * MAXSAT + si)); // ST1: entry of the current satellite
    logic [IXW-1:0] ix_r; always_comb ix_r = IXW'((ms * MAXSAT + si)); // entry being read

    // ---- the decoder ------------------------------------------------------

    logic usable; always_comb usable = i_rs_status != 2'b11 && !i_alert && i_vendor_id == 3'b101;
    logic ready ; always_comb ready  = !lost && nbuf == '0 && !is_ctrl(state);

    always_ff @ (posedge i_clk, negedge i_rst) begin
        if (!i_rst) begin
            sbuf   <= '0;
            nbuf   <= '0;
            lost   <= 1'b0;
            p_prn  <= '0;
            p_fpid <= '0;
            p_pat  <= '0;
            p_cnt  <= '0;
            state  <= state_t_WAIT;
            acc    <= '0;
            cnt    <= '0;
            open   <= 1'b0;
            est    <= l6_m03_pkg::status_t_OK;
            mbits  <= '0;
            st     <= '0;
            ep     <= '0;
            ui     <= '0;
            mmi    <= 1'b0;
            iod    <= '0;
            m_prn  <= '0;
            m_fpid <= '0;
            m_pat  <= '0;
            m_cnt  <= '0;
            f1     <= 1'b0;
            f2     <= 1'b0;
            srange <= 1'b0;
            tav    <= '0;
            sav    <= '0;
            ttype  <= '0;
            tsize  <= 1'b0;
            ctype  <= '0;
            ssize  <= '0;
            ngrid  <= '0;
            gi     <= '0;
            nbytes <= '0;
            net    <= '0;
            si     <= '0;
            rem    <= '0;
            sig    <= '0;
            c_gnss <= '0;
            c_id   <= '0;
            for (int i = 0; i < NMASK; i++) begin
                sl_valid[i] <= 1'b0;
                sl_iod[i]   <= '0;
                sl_nsat[i]  <= '0;
            end
            for (int i = 0; i < NMASK * MAXSAT; i++) begin
                sl_gnss[i]  <= '0;
                sl_id[i]    <= '0;
                sl_cells[i] <= '0;
            end
            wp         <= '0;
            ms         <= '0;
            nsat       <= '0;
            hit        <= 1'b0;
            ws         <= '0;
            wn         <= '0;
            first      <= '0;
            nsys       <= '0;
            gnss       <= '0;
            sigm       <= '0;
            cma        <= 1'b0;
            over       <= 1'b0;
            cells      <= '0;
            ref_ok     <= 1'b0;
            ref_tow    <= '0;
            ref_soh    <= '0;
            dv         <= '0;
            hdr_valid  <= 1'b0;
            hdr_st     <= '0;
            hdr_epoch  <= '0;
            hdr_tow    <= '0;
            hdr_tow_ok <= 1'b0;
            hdr_ui     <= '0;
            hdr_ui_s   <= '0;
            hdr_mmi    <= 1'b0;
            hdr_iod    <= '0;
            hdr_prn    <= '0;
            hdr_fpid   <= '0;
            hdr_pat    <= '0;
            hdr_cnt    <= '0;
            rec_valid  <= 1'b0;
            rec_kind   <= l6_m03_pkg::kind_t_NONE;
            rec_gnss   <= '0;
            rec_sat    <= '0;
            rec_sig    <= '0;
            rec_grid   <= '0;
            rec_value  <= '0;
            rec_na     <= 1'b0;
            end_valid  <= 1'b0;
            end_status <= l6_m03_pkg::status_t_OK;
            end_bits   <= '0;
        end else begin
            hdr_valid <= 1'b0;
            rec_valid <= 1'b0;
            end_valid <= 1'b0;
            if (dv >= 20'd3600) begin
                dv <= dv - (20'd3600);
            end

            if (lost) begin
                // A data part was lost: the stream cannot be continued.
                lost <= 1'b0;
                if (open) begin
                    end_valid  <= 1'b1;
                    end_status <= l6_m03_pkg::status_t_DISCONT;
                    end_bits   <= mbits;
                    open       <= 1'b0;
                end
                state <= state_t_WAIT;
                nbuf  <= '0;
            end else if (i_valid && ready) begin
                // ---- a data part ----
                if (!usable || (i_discontinuity && !i_subframe_indicator)) begin
                    if (open) begin
                        end_valid  <= 1'b1;
                        end_status <= l6_m03_pkg::status_t_DISCONT;
                        end_bits   <= mbits;
                        open       <= 1'b0;
                    end
                    state <= state_t_WAIT;
                end else begin
                    if (i_subframe_indicator) begin
                        if (open) begin
                            end_valid  <= 1'b1;
                            end_status <= ((i_discontinuity) ? (
                                l6_m03_pkg::status_t_DISCONT
                            ) : (
                                l6_m03_pkg::status_t_TRUNCATED
                            ));
                            end_bits   <= mbits;
                            open       <= 1'b0;
                        end
                        state <= state_t_MT;
                        acc   <= '0;
                        cnt   <= '0;
                    end
                    if (i_subframe_indicator || state != state_t_WAIT) begin
                        sbuf   <= i_payload;
                        nbuf   <= 11'(PAYLOAD);
                        p_prn  <= i_prn;
                        p_fpid <= i_facility_pattern_id;
                        p_pat  <= i_pattern_id;
                        p_cnt  <= i_cnt_clk;
                    end
                end
            end else if (!is_ctrl(state)) begin
                // ---- a field: one bit ----
                if (state != state_t_WAIT && nbuf != '0) begin
                    sbuf <= sbuf << 1;
                    nbuf <= nbuf - 11'd1;
                    if (state == state_t_MT && cnt == '0) begin
                        mbits  <= 14'd1;
                        m_prn  <= p_prn;
                        m_fpid <= p_fpid;
                        m_pat  <= p_pat;
                        m_cnt  <= p_cnt;
                    end else begin
                        mbits <= mbits + (14'd1);
                    end

                    // Fields taken bit by bit.
                    case (state)
                        state_t_SATM: begin
                            if (nb) begin
                                if (wn == SATW'(MAXSAT)) begin
                                    over <= 1'b1;
                                end else begin
                                    sl_gnss[ix_w] <= gnss;
                                    sl_id[ix_w]   <= cnt + 6'd1;
                                    wn            <= wn + 1;
                                end
                            end
                        end
                        state_t_SIGM: sigm[cnt[3:0]]       <= nb;
                        state_t_NETM: net[cnt[SIXW - 1:0]] <= nb;
                        state_t_CELL: begin
                            cells[s_lo] <= nb;
                            rem         <= rem1;
                        end
                        default: begin
                        end
                    endcase

                    if (!last) begin
                        acc <= val;
                        cnt <= cnt + 6'd1;
                    end else begin
                        acc <= '0;
                        cnt <= '0;
                        if (kind != l6_m03_pkg::kind_t_NONE) begin
                            rec_valid <= 1'b1;
                            rec_kind  <= kind;
                            rec_gnss  <= ((per_sat(state)) ? ( c_gnss ) : ( 4'd0 ));
                            rec_sat   <= ((per_sat(state)) ? ( c_id ) : ( 6'd0 ));
                            rec_sig   <= ((per_sig(state)) ? ( sig ) : ( 4'd0 ));
                            rec_grid  <= ((per_grid(state)) ? ( gi ) : ( 6'd0 ));
                            rec_value <= v_rec;
                            rec_na    <= fmtd[16];
                        end

                        case (state)
                            // ---- common header ----
                            state_t_MT: begin
                                state <= ((val[11:0] == 12'(MSGNO)) ? ( state_t_ST ) : ( state_t_WAIT ));
                                if (val[11:0] != 12'(MSGNO)) begin
                                    nbuf <= '0; // padding
                                end
                            end
                            state_t_ST: begin
                                st <= val[3:0];
                                case (val[3:0]) inside
                                    4'd1                     : state <= state_t_TOW;
                                    4'd10                    : state <= state_t_MMI;
                                    [4'd2:4'd9], 4'd11, 4'd12: state <= state_t_EP;
                                    default                  : begin
                                        hdr_valid  <= 1'b1;
                                        hdr_st     <= val[3:0];
                                        hdr_epoch  <= '0;
                                        hdr_tow    <= '0;
                                        hdr_tow_ok <= 1'b0;
                                        hdr_ui     <= '0;
                                        hdr_ui_s   <= '0;
                                        hdr_mmi    <= 1'b0;
                                        hdr_iod    <= '0;
                                        hdr_prn    <= m_prn;
                                        hdr_fpid   <= m_fpid;
                                        hdr_pat    <= m_pat;
                                        hdr_cnt    <= m_cnt;
                                        open       <= 1'b1;
                                        est        <= l6_m03_pkg::status_t_UNKNOWN;
                                        state      <= state_t_END_;
                                    end
                                endcase
                            end
                            state_t_TOW: begin
                                ep    <= val;
                                dv    <= val;
                                state <= state_t_UI;
                            end
                            state_t_EP: begin
                                ep    <= {8'd0, val[11:0]};
                                state <= state_t_UI;
                            end
                            state_t_UI: begin
                                ui    <= val[3:0];
                                state <= state_t_MMI;
                            end
                            state_t_MMI: begin
                                mmi <= val[0];
                                if (st == 4'd10) begin
                                    hdr_valid  <= 1'b1;
                                    hdr_st     <= st;
                                    hdr_epoch  <= '0;
                                    hdr_tow    <= '0;
                                    hdr_tow_ok <= 1'b0;
                                    hdr_ui     <= '0;
                                    hdr_ui_s   <= '0;
                                    hdr_mmi    <= val[0];
                                    hdr_iod    <= '0;
                                    hdr_prn    <= m_prn;
                                    hdr_fpid   <= m_fpid;
                                    hdr_pat    <= m_pat;
                                    hdr_cnt    <= m_cnt;
                                    open       <= 1'b1;
                                    state      <= state_t_SICNT;
                                end else begin
                                    state <= state_t_IOD;
                                end
                            end
                            state_t_IOD: begin
                                iod <= val[3:0];
                                hit <= lk_hit;
                                ms  <= lk_idx;
                                if (st == 4'd1) begin
                                    state <= state_t_NSYS;
                                end else begin
                                    hdr_valid  <= 1'b1;
                                    hdr_st     <= st;
                                    hdr_epoch  <= ep;
                                    hdr_tow    <= ((ep_ok) ? ( t_norm ) : ( 20'd0 ));
                                    hdr_tow_ok <= ep_ok;
                                    hdr_ui     <= ui;
                                    hdr_ui_s   <= interval_s(ui);
                                    hdr_mmi    <= mmi;
                                    hdr_iod    <= val[3:0];
                                    hdr_prn    <= m_prn;
                                    hdr_fpid   <= m_fpid;
                                    hdr_pat    <= m_pat;
                                    hdr_cnt    <= m_cnt;
                                    open       <= 1'b1;
                                    if (ep_ok) begin
                                        ref_tow <= t_norm;
                                        ref_soh <= ep[11:0];
                                    end
                                    nsat <= sl_nsat[lk_idx];
                                    if (lk_hit) begin
                                        state <= state_t_C_BODY;
                                    end else begin
                                        est   <= l6_m03_pkg::status_t_NO_MASK;
                                        state <= state_t_END_;
                                    end
                                end
                            end

                            // ---- sub type 1 ----
                            state_t_NSYS: begin
                                hdr_valid                                                   <= 1'b1;
                                hdr_st                                                      <= st;
                                hdr_epoch                                                   <= ep;
                                hdr_tow                                                     <= ((ep < 20'(WEEK)) ? (
                                    ep
                                ) : (
                                    20'd0
                                ));
                                hdr_tow_ok                                                  <= ep < 20'(WEEK);
                                hdr_ui                                                      <= ui;
                                hdr_ui_s                                                    <= interval_s(ui);
                                hdr_mmi                                                     <= mmi;
                                hdr_iod                                                     <= iod;
                                hdr_prn                                                     <= m_prn;
                                hdr_fpid                                                    <= m_fpid;
                                hdr_pat                                                     <= m_pat;
                                hdr_cnt                                                     <= m_cnt;
                                open                                                        <= 1'b1;
                                nsys                                                        <= val[3:0];
                                ws                                                          <= ((hit) ? (
                                    ms
                                ) : (fr_any) ? (
                                    fr_idx
                                ) : (
                                    wp
                                ));
                                sl_valid[((hit) ? ( ms ) : (fr_any) ? ( fr_idx ) : ( wp ))] <= 1'b0;
                                wn                                                          <= '0;
                                state                                                       <= state_t_C_SYS;
                            end
                            state_t_GNSS: begin
                                gnss  <= val[3:0];
                                first <= wn;
                                over  <= 1'b0;
                                state <= state_t_SATM;
                            end
                            state_t_SATM: begin
                                if (over || (nb && wn == SATW'(MAXSAT))) begin
                                    est   <= l6_m03_pkg::status_t_OVERFLOW;
                                    state <= state_t_END_;
                                end else begin
                                    state <= state_t_SIGM;
                                end
                            end
                            state_t_SIGM: state <= state_t_CMA;
                            state_t_CMA : begin
                                cma       <= val[0];
                                rec_valid <= 1'b1;
                                rec_kind  <= l6_m03_pkg::kind_t_MASK_GNSS;
                                rec_gnss  <= gnss;
                                rec_sat   <= '0;
                                rec_sig   <= {3'b0, val[0]};
                                rec_grid  <= '0;
                                rec_value <= sigm;
                                rec_na    <= 1'b0;
                                si        <= first;
                                state     <= state_t_C_SAT1;
                            end
                            state_t_CELL: begin
                                sl_cells[ix_c] <= cells | ({15'd0, nb} << s_lo);
                                rec_valid      <= 1'b1;
                                rec_kind       <= l6_m03_pkg::kind_t_MASK_SAT;
                                rec_gnss       <= gnss;
                                rec_sat        <= sl_id[ix_c];
                                rec_sig        <= '0;
                                rec_grid       <= '0;
                                rec_value      <= cells | ({15'd0, nb} << s_lo);
                                rec_na         <= 1'b0;
                                si             <= si + 1;
                                state          <= state_t_C_SAT1;
                            end

                            // ---- sub type 10 ----
                            state_t_SICNT : state <= state_t_SISIZE;
                            state_t_SISIZE: begin
                                nbytes <= 5'd5 * ({3'd0, val[1:0]} + 5'd1);
                                gi     <= '0;
                                state  <= state_t_SIDATA;
                            end
                            state_t_SIDATA: begin
                                gi <= gi + 6'd1;
                                if (gi + 6'd1 == {1'b0, nbytes}) begin
                                    est   <= l6_m03_pkg::status_t_OK;
                                    state <= state_t_END_;
                                end
                            end

                            // ---- body headers ----
                            state_t_FLAG1: begin
                                f1    <= val[0];
                                state <= state_t_FLAG2;
                            end
                            state_t_FLAG2: begin
                                f2    <= val[0];
                                state <= state_t_FLAG3;
                            end
                            state_t_FLAG3: state <= ((val[0]) ? ( state_t_NID ) : ( state_t_C_SAT ));
                            state_t_NID  : state <= ((st == 4'd12) ? ( state_t_NGRID12 ) : ( state_t_C_NETM ));
                            state_t_NETM : begin
                                state <= ((st == 4'd9) ? ( state_t_TQI9 ) : ( state_t_C_SAT ));
                            end
                            state_t_STYP8: begin
                                ctype <= val[1:0];
                                state <= state_t_NID;
                            end
                            state_t_TTYP9: state <= state_t_SRR9;
                            state_t_SRR9 : begin
                                srange <= val[0];
                                state  <= state_t_NID;
                            end
                            state_t_TQI9  : state <= state_t_NGRID9;
                            state_t_NGRID9: begin
                                ngrid <= val[5:0];
                                gi    <= '0;
                                state <= state_t_C_GRID9;
                            end
                            state_t_HS9 : state <= state_t_WET9;
                            state_t_WET9: begin
                                si    <= '0;
                                state <= state_t_C_SAT;
                            end
                            state_t_RES9: begin
                                si    <= si + 1;
                                state <= state_t_C_SAT;
                            end
                            state_t_TAV: begin
                                tav   <= val[1:0];
                                state <= state_t_SAV;
                            end
                            state_t_SAV: begin
                                sav   <= val[1:0];
                                state <= state_t_NID;
                            end
                            state_t_NGRID12: begin
                                ngrid <= val[5:0];
                                state <= state_t_C_TROP12;
                            end
                            state_t_TQI12 : state <= ((tav[0]) ? ( state_t_TTYP12 ) : ( state_t_C_WET12 ));
                            state_t_TTYP12: begin
                                ttype <= val[1:0];
                                if (val[1:0] == 2'd3) begin
                                    est   <= l6_m03_pkg::status_t_RESERVED;
                                    state <= state_t_END_;
                                end else begin
                                    state <= state_t_T00;
                                end
                            end
                            state_t_T00  : state <= ((ttype != 2'd0) ? ( state_t_T01 ) : ( state_t_C_WET12 ));
                            state_t_T01  : state <= state_t_T10;
                            state_t_T10  : state <= ((ttype == 2'd2) ? ( state_t_T11 ) : ( state_t_C_WET12 ));
                            state_t_T11  : state <= state_t_C_WET12;
                            state_t_TRS12: begin
                                tsize <= val[0];
                                state <= state_t_TOFF12;
                            end
                            state_t_TOFF12: begin
                                gi    <= '0;
                                state <= state_t_C_TRES12;
                            end
                            state_t_TRES12: begin
                                gi    <= gi + 6'd1;
                                state <= state_t_C_TRES12;
                            end

                            // ---- per satellite / cell ----
                            state_t_IODE: state <= state_t_RAD;
                            state_t_RAD : state <= state_t_ALG;
                            state_t_ALG : state <= state_t_CRS;
                            state_t_CRS : begin
                                if (st == 4'd11 && f2) begin
                                    state <= state_t_C0;
                                end else begin
                                    si    <= si + 1;
                                    state <= state_t_C_SAT;
                                end
                            end
                            state_t_C0, state_t_URA: begin
                                si    <= si + 1;
                                state <= state_t_C_SAT;
                            end
                            state_t_CB : state <= ((st == 4'd6 && f2) ? ( state_t_PB ) : ( state_t_C_CELL ));
                            state_t_PB : state <= state_t_PDI;
                            state_t_PDI: state <= state_t_C_CELL;
                            state_t_SQI: begin
                                if (st == 4'd8) begin
                                    state <= state_t_C00;
                                end else if (sav[0]) begin
                                    state <= state_t_STYP12;
                                end else if (sav[1]) begin
                                    state <= state_t_SRS12;
                                end else begin
                                    si    <= si + 1;
                                    state <= state_t_C_SAT;
                                end
                            end
                            state_t_STYP12: begin
                                ctype <= val[1:0];
                                state <= state_t_C00;
                            end
                            state_t_C00, state_t_C10, state_t_C11, state_t_C20: begin
                                // The end of the coefficients of each type.
                                if ((state == state_t_C00 && ctype != 2'd0)) begin
                                    state <= state_t_C01;
                                end else if (state == state_t_C10 && ctype >= 2'd2) begin
                                    state <= state_t_C11;
                                end else if (state == state_t_C11 && ctype == 2'd3) begin
                                    state <= state_t_C02;
                                end else if (st == 4'd12 && sav[1]) begin
                                    state <= state_t_SRS12;
                                end else begin
                                    si    <= si + 1;
                                    state <= state_t_C_SAT;
                                end
                            end
                            state_t_C01  : state <= state_t_C10;
                            state_t_C02  : state <= state_t_C20;
                            state_t_SRS12: begin
                                ssize <= val[1:0];
                                gi    <= '0;
                                state <= state_t_C_SRES12;
                            end
                            state_t_SRES12: begin
                                gi    <= gi + 6'd1;
                                state <= state_t_C_SRES12;
                            end
                            default: begin
                            end
                        endcase
                    end
                end
            end else begin
                // ---- a step without a bit ----
                case (state)
                    state_t_C_SYS: begin
                        if (nsys == '0) begin
                            est   <= l6_m03_pkg::status_t_OK;
                            state <= state_t_END_;
                        end else begin
                            nsys  <= nsys - 4'd1;
                            state <= state_t_GNSS;
                        end
                    end
                    state_t_C_SAT1: begin
                        if (si == wn) begin
                            state <= state_t_C_SYS;
                        end else if (cma && sigm != '0) begin
                            rem   <= sigm;
                            cells <= '0;
                            state <= state_t_CELL;
                        end else begin
                            // No cell mask: all the signals. (With a cell mask
                            // this is only reached for an empty signal mask.)
                            sl_cells[ix_c] <= sigm;
                            rec_valid      <= 1'b1;
                            rec_kind       <= l6_m03_pkg::kind_t_MASK_SAT;
                            rec_gnss       <= gnss;
                            rec_sat        <= sl_id[ix_c];
                            rec_sig        <= '0;
                            rec_grid       <= '0;
                            rec_value      <= sigm;
                            rec_na         <= 1'b0;
                            si             <= si + 1;
                        end
                    end
                    state_t_C_BODY: begin
                        si  <= '0;
                        net <= '1;
                        case (st)
                            4'd6, 4'd11: state <= state_t_FLAG1;
                            4'd8       : state <= state_t_STYP8;
                            4'd9       : state <= state_t_TTYP9;
                            4'd12      : state <= state_t_TAV;
                            default    : state <= state_t_C_SAT;
                        endcase
                    end
                    state_t_C_NETM: begin
                        if (nsat != '0) begin
                            state <= state_t_NETM;
                        end else begin
                            state <= ((st == 4'd9) ? ( state_t_TQI9 ) : ( state_t_C_SAT ));
                        end
                    end
                    state_t_C_GRID9: begin
                        if (gi == ngrid) begin
                            est   <= l6_m03_pkg::status_t_OK;
                            state <= state_t_END_;
                        end else begin
                            state <= state_t_HS9;
                        end
                    end
                    state_t_C_TROP12: state <= ((tav != '0) ? ( state_t_TQI12 ) : ( state_t_C_STEC12 ));
                    state_t_C_WET12 : state <= ((tav[1]) ? ( state_t_TRS12 ) : ( state_t_C_STEC12 ));
                    state_t_C_TRES12: state <= ((gi == ngrid) ? ( state_t_C_STEC12 ) : ( state_t_TRES12 ));
                    state_t_C_STEC12: begin
                        si <= '0;
                        if (sav != '0) begin
                            state <= state_t_C_NETM;
                        end else begin
                            est   <= l6_m03_pkg::status_t_OK;
                            state <= state_t_END_;
                        end
                    end
                    state_t_C_SAT: begin
                        if (si == nsat) begin
                            if (st == 4'd9) begin
                                gi    <= gi + 6'd1;
                                state <= state_t_C_GRID9;
                            end else begin
                                est   <= l6_m03_pkg::status_t_OK;
                                state <= state_t_END_;
                            end
                        end else if (!net[si[SIXW - 1:0]]) begin
                            si <= si + 1;
                        end else begin
                            c_gnss <= sl_gnss[ix_r];
                            c_id   <= sl_id[ix_r];
                            rem    <= sl_cells[ix_r];
                            case (st)
                                4'd2            : state <= state_t_IODE;
                                4'd3            : state <= state_t_C0;
                                4'd4, 4'd5, 4'd6: state <= state_t_C_CELL;
                                4'd7            : state <= state_t_URA;
                                4'd8, 4'd12     : state <= state_t_SQI;
                                4'd9            : state <= state_t_RES9;
                                default         : begin
                                    // ST11
                                    if (f1) begin
                                        state <= state_t_IODE;
                                    end else if (f2) begin
                                        state <= state_t_C0;
                                    end else begin
                                        si <= si + 1;
                                    end
                                end
                            endcase
                        end
                    end
                    state_t_C_CELL: begin
                        if (rem == '0) begin
                            si    <= si + 1;
                            state <= state_t_C_SAT;
                        end else begin
                            sig <= s_lo;
                            rem <= rem1;
                            if (st == 4'd5 || (st == 4'd6 && !f1)) begin
                                if (st == 4'd5 || f2) begin
                                    state <= state_t_PB;
                                end
                            end else begin
                                state <= state_t_CB;
                            end
                        end
                    end
                    state_t_C_SRES12: begin
                        if (gi == ngrid) begin
                            si    <= si + 1;
                            state <= state_t_C_SAT;
                        end else begin
                            state <= state_t_SRES12;
                        end
                    end
                    state_t_END_: begin
                        // A complete ST1 is committed once its time of week
                        // has been reduced.
                        if (!(st == 4'd1 && est == l6_m03_pkg::status_t_OK && dv >= 20'd3600)) begin
                            end_valid  <= 1'b1;
                            end_status <= est;
                            end_bits   <= mbits;
                            open       <= 1'b0;
                            if (est == l6_m03_pkg::status_t_OK) begin
                                if (st == 4'd1) begin
                                    sl_valid[ws] <= 1'b1;
                                    sl_iod[ws]   <= iod;
                                    sl_nsat[ws]  <= wn;
                                    if (!hit) begin
                                        wp <= ((ws == SLW'((NMASK - 1))) ? ( '0 ) : ( ws + 1 ));
                                    end
                                    if (ep < 20'(WEEK)) begin
                                        ref_ok  <= 1'b1;
                                        ref_tow <= ep;
                                        ref_soh <= dv[11:0];
                                    end
                                end
                                state <= state_t_MT;
                            end else begin
                                state <= state_t_WAIT;
                                nbuf  <= '0;
                            end
                        end
                    end
                    default: begin
                    end
                endcase
            end

            if (i_valid && !ready) begin
                lost <= 1'b1;
            end
        end
    end

    always_comb o_ready                   = ready;
    always_comb o_synced                  = state != state_t_WAIT;
    always_comb o_hdr_valid               = hdr_valid;
    always_comb o_hdr_subtype             = hdr_st;
    always_comb o_hdr_epoch               = hdr_epoch;
    always_comb o_hdr_tow                 = hdr_tow;
    always_comb o_hdr_tow_valid           = hdr_tow_ok;
    always_comb o_hdr_interval            = hdr_ui;
    always_comb o_hdr_interval_s          = hdr_ui_s;
    always_comb o_hdr_mmi                 = hdr_mmi;
    always_comb o_hdr_iod                 = hdr_iod;
    always_comb o_hdr_prn                 = hdr_prn;
    always_comb o_hdr_facility_pattern_id = hdr_fpid;
    always_comb o_hdr_pattern_id          = hdr_pat;
    always_comb o_hdr_cnt_clk             = hdr_cnt;
    always_comb o_rec_valid               = rec_valid;
    always_comb o_rec_kind                = rec_kind;
    always_comb o_rec_gnss                = rec_gnss;
    always_comb o_rec_sat                 = rec_sat;
    always_comb o_rec_sig                 = rec_sig;
    always_comb o_rec_grid                = rec_grid;
    always_comb o_rec_value               = rec_value;
    always_comb o_rec_na                  = rec_na;
    always_comb o_rec_validity            = validity(rec_kind);
    always_comb o_end_valid               = end_valid;
    always_comb o_end_status              = end_status;
    always_comb o_end_bits                = end_bits;
endmodule
//# sourceMappingURL=m03_.sv.map
