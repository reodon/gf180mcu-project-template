/// L6 Frame Processor (prd-mpe/02/02.02.md, "2.2. L6 Frame Processor").
///
/// Takes the L6 bit stream one bit at a time, finds the messages in it, runs
/// the Reed-Solomon check and correction on each one, takes the header apart
/// and tells whether the data part continues the previous one. One result is
/// produced per message, with a one-clock `o_valid`.
///
/// Message layout (IS-QZSS-L6-008 4.1.1, 4.1.2.1), bit 0 sent first:
///
///     bits     0 ..   31  preamble 0x1ACFFC1D
///             32 ..   39  PRN
///             40 ..   42  vendor ID
///             43 ..   44  message generation facility and CLAS transmit pattern ID
///             45 ..   46  CLAS transmit pattern ID
///             47          subframe indicator
///             48          alert flag
///             49 .. 1743  data part (1695 bits)
///           1744 .. 1999  Reed-Solomon parity (256 bits)
///
/// Frame synchronization (2.2.1): while unlocked the last 32 bits are compared
/// with the preamble after every bit. Once found, the stream is cut into
/// 2000-bit messages, and the preamble is expected again right after each
/// one; if it is not there the processor drops back to the search. A message
/// that has been started is always completed, so the decoder never sees a
/// partial message.
///
/// Error correction (2.2.2): rs_decoder. o_rs_status is 00 (CLEAN), 01
/// (CORRECTED) or 11 (UNCORRECTABLE). The header and data part of an
/// uncorrectable message are output as received.
///
/// Continuity (2.2.4): o_discontinuity is 1 when the data part must not be
/// taken as the continuation of the previous message, that is when any of
/// the following holds for this message:
///
///   - it is uncorrectable
///   - its PRN is outside PRN_MIN .. PRN_MAX, or differs from the reference
///   - its vendor ID is not 101 (CLAS), or differs from the reference
///   - its facility / pattern IDs differ from the reference
///   - its alert flag is 1
///   - the subframe indicator does not agree with the message counter: it
///     must be 1 exactly when the message starts a subframe (5 messages).
///     When the counter is not known, only a message that starts a subframe
///     is accepted, and the counter starts from it
///   - messages may have been lost before it: there is no reference yet
///     (after reset), the synchronization was lost and found again, or more
///     than GAP_CYCLES clocks have passed since the previous message
///
/// The reference is the header of the last message that was not
/// uncorrectable.
///
/// Counters (2.2.4, 2.2.6): o_message_index (0..4) is the position of the
/// message in its subframe, o_subframe_index (0..5) the position of the
/// subframe in a 30-message CLAS frame; both wrap after a frame. They count
/// from the first subframe indicator seen since the synchronization, which is
/// not necessarily the first subframe of a frame. These two outputs are not
/// in the I/O table of the specification.
///
/// Outputs: o_rs_status, o_discontinuity, o_cnt_clk and the two indexes are
/// held until the next o_valid. The header fields and o_payload come straight
/// from the output register and hold until the next message is being output
/// by the decoder, i.e. for nearly one message period.
///
/// Timing: i_l6_valid marks a bit on i_l6_bits, at most once every 20 clocks
/// (the decoder needs up to about 550 clocks after the last byte of a
/// message, which has to fit before the preamble of the next one is
/// complete). At 25 MHz and 2000 bit/s there are 12500 clocks per bit.
module l6_m02 #(
    /// Width of o_cnt_clk, a free-running count of i_clk (TBD in the
    /// specification).
    parameter int unsigned CNTW = 20,
    /// A message that comes more than GAP_CYCLES clocks after the previous
    /// one is flagged with o_discontinuity. Messages come once a second, so
    /// one lost message makes the interval 2 s; the default 1.5 s at 25 MHz
    /// catches that and leaves 0.5 s for jitter.
    parameter int unsigned GAP_CYCLES = 37_500_000,
    /// PRNs accepted as QZSS (TBD in the specification).
    parameter int unsigned PRN_MIN = 193,
    parameter int unsigned PRN_MAX = 211
) (
    input  var logic            i_clk                ,
    input  var logic            i_rst                ,
    input  var logic            i_l6_bits            ,
    input  var logic            i_l6_valid           , // one clock per bit on i_l6_bits
    output var logic            o_locked             , // the message boundaries are known
    output var logic            o_valid              , // one clock, a message has been processed
    output var logic [8-1:0]    o_prn                ,
    output var logic [3-1:0]    o_vendor_id          ,
    output var logic [2-1:0]    o_facility_pattern_id,
    output var logic [2-1:0]    o_pattern_id         ,
    output var logic            o_subframe_indicator ,
    output var logic            o_alert              ,
    output var logic [2-1:0]    o_rs_status          ,
    output var logic            o_discontinuity      ,
    output var logic [CNTW-1:0] o_cnt_clk            , // i_clk count when the message was output
    output var logic [1695-1:0] o_payload            , // data part, bit 49 of the message at the MSB
    output var logic [3-1:0]    o_subframe_index     ,
    output var logic [3-1:0]    o_message_index  
);
    localparam logic        [32-1:0] PREAMBLE = 32'h1ACFFC1D;
    localparam int unsigned          MSGBITS  = 2000;
    localparam int unsigned          PREBITS  = 32;
    /// Bytes of the decoder output kept: header after the preamble and data
    /// part, bytes 4 .. 217 = bits 32 .. 1743.
    localparam int unsigned KEEPW = 1712;
    localparam int unsigned TIMW  = $clog2(GAP_CYCLES + 1);

    // ---- frame synchronization ------------------------------------------

    logic          locked ;
    logic [31-1:0] win    ; // last 31 bits received
    logic [11-1:0] pos    ; // bits of the current message received, 1 .. 2000
    logic [32-1:0] pre_sr ; // preamble bytes still to be passed to the decoder
    logic [3-1:0]  pre_cnt;
    logic          push   ;
    logic [8-1:0]  push_d ;
    logic          fresh  ; // the message in the decoder was found by the search

    logic [32-1:0] win_next; always_comb win_next = {win[30:0], i_l6_bits};
    logic [11-1:0] pos_next; always_comb pos_next = ((pos == 11'(MSGBITS)) ? ( 11'd1 ) : ( pos + 11'd1 ));

    always_ff @ (posedge i_clk, negedge i_rst) begin
        if (!i_rst) begin
            locked  <= 1'b0;
            win     <= '0;
            pos     <= '0;
            pre_sr  <= '0;
            pre_cnt <= '0;
            push    <= 1'b0;
            push_d  <= '0;
            fresh   <= 1'b0;
        end else begin
            push <= 1'b0;
            // The preamble is only known once its last bit has arrived, so it
            // is passed on afterwards, one byte per clock.
            if (pre_cnt != '0) begin
                push    <= 1'b1;
                push_d  <= pre_sr[31:24];
                pre_sr  <= {pre_sr[23:0], 8'h00};
                pre_cnt <= pre_cnt - 3'd1;
            end
            if (i_l6_valid) begin
                win <= win_next[30:0];
                if (!locked) begin
                    if (win_next == PREAMBLE) begin
                        locked  <= 1'b1;
                        pos     <= 11'(PREBITS);
                        pre_sr  <= PREAMBLE;
                        pre_cnt <= 3'd4;
                        fresh   <= 1'b1;
                    end
                end else begin
                    pos <= pos_next;
                    if (pos_next == 11'(PREBITS)) begin
                        if (win_next == PREAMBLE) begin
                            pre_sr  <= PREAMBLE;
                            pre_cnt <= 3'd4;
                            fresh   <= 1'b0;
                        end else begin
                            locked <= 1'b0;
                        end
                    end else if (pos_next > 11'(PREBITS) && pos_next[2:0] == 3'd0) begin
                        push   <= 1'b1;
                        push_d <= win_next[7:0];
                    end
                end
            end
        end
    end

    // ---- error correction -----------------------------------------------

    logic         rs_ready;
    logic         rs_valid;
    logic         rs_sop  ;
    logic         rs_eop  ;
    logic [8-1:0] rs_data ;
    logic [7-1:0] rs_nerr ;
    logic         rs_fail ;

    l6_rs_decoder u_rs (
        .i_clk           (i_clk   ),
        .i_rst           (i_rst   ),
        .o_ready         (rs_ready),
        .i_valid         (push    ),
        .i_data          (push_d  ),
        .o_valid         (rs_valid),
        .o_sop           (rs_sop  ),
        .o_eop           (rs_eop  ),
        .o_data          (rs_data ),
        .o_error_count   (rs_nerr ),
        .o_uncorrectable (rs_fail )
    );

    // ---- header and data part -------------------------------------------

    logic [8-1:0]     ocnt; // index of the byte on rs_data
    logic [KEEPW-1:0] keep; // bits 32 .. 1743, bit 32 at the MSB

    always_ff @ (posedge i_clk, negedge i_rst) begin
        if (!i_rst) begin
            ocnt <= '0;
            keep <= '0;
        end else if (rs_valid) begin
            if (ocnt >= 8'd4 && ocnt <= 8'd217) begin
                keep <= {keep[KEEPW - 9:0], rs_data};
            end
            if (rs_eop) begin
                ocnt <= '0;
            end else begin
                ocnt <= ocnt + (8'd1);
            end
        end
    end

    logic [8-1:0] prn   ; always_comb prn    = keep[1711:1704];
    logic [3-1:0] vendor; always_comb vendor = keep[1703:1701];
    logic [2-1:0] fpid  ; always_comb fpid   = keep[1700:1699];
    logic [2-1:0] patid ; always_comb patid  = keep[1698:1697];
    logic         sfi   ; always_comb sfi    = keep[1696];
    logic         alert ; always_comb alert  = keep[1695];

    // ---- continuity -----------------------------------------------------

    logic [CNTW-1:0] cnt_clk ; // free running
    logic [TIMW-1:0] since   ; // clocks since the previous message, saturating
    logic            have_ref;
    logic [8-1:0]    ref_prn ;
    logic [3-1:0]    ref_vid ;
    logic [2-1:0]    ref_fpid;
    logic [2-1:0]    ref_pat ;
    logic            sf_sync ; // msg_idx / sf_idx follow the subframes
    logic [3-1:0]    msg_idx ;
    logic [3-1:0]    sf_idx  ;

    logic            valid  ;
    logic [2-1:0]    status ;
    logic            disc   ;
    logic [CNTW-1:0] cnt_out;

    // Evaluated at rs_eop, when the whole message has gone through keep.
    logic         gap    ; always_comb gap     = !have_ref || fresh || since > TIMW'(GAP_CYCLES);
    logic         synced ; always_comb synced  = sf_sync && !gap;
    logic [3-1:0] exp_idx; always_comb exp_idx = ((msg_idx == 3'd4) ? ( 3'd0 ) : ( msg_idx + 3'd1 ));
    logic [3-1:0] sf_next; always_comb sf_next = ((exp_idx != 3'd0) ? (
        sf_idx
    ) : (sf_idx == 3'd5) ? (
        3'd0
    ) : (
        sf_idx + 3'd1
    ));
    logic         changed; always_comb changed = prn != ref_prn || vendor != ref_vid || fpid != ref_fpid || patid
        != ref_pat;
    logic         bad_prn; always_comb bad_prn = prn < 8'(PRN_MIN) || prn > 8'(PRN_MAX);
    // A subframe start is always acceptable, unless the counter says it
    // comes too early; anything else needs the counter.
    logic bad_sfi; always_comb bad_sfi = ((sfi) ? ( synced && exp_idx != 3'd0 ) : ( !synced || exp_idx == 3'd0 ));
    logic discont; always_comb discont = rs_fail || bad_prn || vendor != 3'b101 || alert || gap || changed || bad_sfi;

    always_ff @ (posedge i_clk, negedge i_rst) begin
        if (!i_rst) begin
            cnt_clk  <= '0;
            since    <= '0;
            have_ref <= 1'b0;
            ref_prn  <= '0;
            ref_vid  <= '0;
            ref_fpid <= '0;
            ref_pat  <= '0;
            sf_sync  <= 1'b0;
            msg_idx  <= '0;
            sf_idx   <= '0;
            valid    <= 1'b0;
            status   <= '0;
            disc     <= 1'b0;
            cnt_out  <= '0;
        end else begin
            cnt_clk <= cnt_clk + (1);
            if (since != '1) begin
                since <= since + (1);
            end
            valid <= 1'b0;
            if (rs_valid && rs_eop) begin
                valid   <= 1'b1;
                status  <= ((rs_fail) ? ( 2'b11 ) : (rs_nerr != '0) ? ( 2'b01 ) : ( 2'b00 ));
                disc    <= discont;
                cnt_out <= cnt_clk;
                since   <= '0;
                if (rs_fail) begin
                    // The header cannot be trusted, only the position of the
                    // message in the stream is known.
                    if (synced) begin
                        msg_idx <= exp_idx;
                        sf_idx  <= sf_next;
                    end else begin
                        sf_sync <= 1'b0;
                    end
                end else begin
                    have_ref <= 1'b1;
                    ref_prn  <= prn;
                    ref_vid  <= vendor;
                    ref_fpid <= fpid;
                    ref_pat  <= patid;
                    if (sfi) begin
                        msg_idx <= 3'd0;
                        sf_idx  <= ((synced && exp_idx == 3'd0) ? ( sf_next ) : ( 3'd0 ));
                        sf_sync <= 1'b1;
                    end else if (synced) begin
                        msg_idx <= exp_idx;
                        sf_idx  <= sf_next;
                    end else begin
                        sf_sync <= 1'b0;
                    end
                end
            end
        end
    end

    always_comb o_locked              = locked;
    always_comb o_valid               = valid;
    always_comb o_prn                 = prn;
    always_comb o_vendor_id           = vendor;
    always_comb o_facility_pattern_id = fpid;
    always_comb o_pattern_id          = patid;
    always_comb o_subframe_indicator  = sfi;
    always_comb o_alert               = alert;
    always_comb o_rs_status           = status;
    always_comb o_discontinuity       = disc;
    always_comb o_cnt_clk             = cnt_out;
    always_comb o_payload             = keep[1694:0];
    always_comb o_subframe_index      = sf_idx;
    always_comb o_message_index       = msg_idx;
endmodule
//# sourceMappingURL=m02_.sv.map
