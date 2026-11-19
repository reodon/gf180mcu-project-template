// SPDX-FileCopyrightText: © 2025 XXX Authors
// SPDX-License-Identifier: Apache-2.0

`default_nettype none

// QZSS L6 / CLAS receiver chain:
//
//   SPI (m01, byte frames) -> bit pacer -> L6 Frame Processor (m02)
//     -> CLAS/CSSR Decoder (m03) -> Correction State Store (m04) -> pads
//
//   command SPI (m01, 32-bit frames) -> m04 settings and read address
//
// The L6 messages are sent to the chip over SPI (mode 0, MSB first) as a
// plain bit stream; CS_N may stay low over any number of bytes and messages.
// m01 collects the bits into bytes, and the bit pacer hands them to m02 one
// bit at a time, one bit every PACE clocks at most, as m02 requires. One byte
// is buffered while the previous one is being sent, so the SPI stream must
// not be faster on average than one bit per PACE clocks (1 Mbit/s at 25 MHz
// with PACE = 25); a byte that arrives while the buffer is still full is
// dropped and reported on o_drop. The real L6 rate is 2 kbit/s.
//
// m04 keeps the current state of the corrections. It is read through its
// read port: the address and the settings are written as 32-bit commands
// over a second SPI (mode 0, MSB first, f_sclk <= f_clk / 6), and the result
// shows on bidir_out[39:8] with sel 8 .. 15. The read port follows the
// address with one clock of latency, so the views are valid a few clocks
// after the command. Commands, by cmd[31:28]:
//
//   1  read address  {4'h1, group[3:0], sat_slot[7:0], net_slot[7:0], col[7:0]}
//   2  networks      {4'h2, 12'b0, net_en[15:0]}   networks 0 .. 15 to store
//   3  networks      {4'h3, 12'b0, net_en[31:16]}  networks 16 .. 31
//   4  hold          {4'h4, 27'b0, hold}           1: apply no new message
//   5  slots         {4'h5, 12'b0, sat_slot[7:0], net_slot[7:0]} to list
//   6  lookup        {4'h6, 18'b0, gnss[3:0], sat[5:0]}
//
// After reset all networks are stored (net_en = all ones) and nothing is
// held. For a consistent snapshot, set hold, wait for busy (sel 12) to fall,
// read, clear hold. The revision (sel 12) counts the messages applied, so a
// poller can tell when the state has changed.
//
// Pads:
//
//   input_in[0]     SCLK
//   input_in[1]     in_enable, 1 = enabled (CS_N = ~in_enable)
//   input_in[2]     MOSI
//   input_in[6:3]   sel, what bidir_out[39:8] shows (see below)
//   input_in[7]     command SCLK
//   input_in[8]     command enable, 1 = enabled (CS_N = ~enable)
//   input_in[9]     command MOSI
//
//   bidir_out[0]    m03 o_rec_valid    one clock, a record
//   bidir_out[1]    m03 o_hdr_valid    one clock, a message header
//   bidir_out[2]    m03 o_end_valid    one clock, the end of a message
//   bidir_out[3]    m02 o_valid        one clock, a data part
//   bidir_out[4]    m02 o_locked
//   bidir_out[5]    m03 o_synced
//   bidir_out[6]    SPI busy (CS_N is asserted)
//   bidir_out[7]    drop, one clock: a partial byte was aborted by CS_N, a
//                   byte overran the bit pacer, or a data part came while
//                   m03 was not ready
//   bidir_out[39:8] data, by sel:
//     0  record   {kind[5:0], gnss[3:0], sat[5:0], value[15:0]}
//     1  record   {sig[3:0], grid[5:0], na, validity[6:0], end_bits[13:0]}
//     2  header   {subtype[3:0], iod[3:0], interval[3:0], epoch[19:0]}
//     3  header   {tow_valid, mmi, facility_pattern_id[1:0], pattern_id[1:0],
//                  6'b0, tow[19:0]}
//     4  header   {prn[7:0], 4'b0, cnt_clk[19:0]}
//     5  end      {end_status[2:0], 1'b0, interval_s[13:0], end_bits[13:0]}
//     6  m02      {rs_status[1:0], discontinuity, subframe_index[2:0],
//                  message_index[2:0], alert, subframe_indicator,
//                  vendor_id[2:0], prn[7:0], facility_pattern_id[1:0],
//                  pattern_id[1:0], 6'b0}
//     7  m02      {12'b0, cnt_clk[19:0]}
//     8  m04 read {ok, mvalid, cur, na, flag, 3'b0, st[3:0], iod[3:0],
//                  value[15:0]}
//     9  m04 read {interval[3:0], prn[7:0], tow[19:0]}
//    10  m04 read {facility_pattern_id[1:0], pattern_id[1:0], 8'b0,
//                  cnt_clk[19:0]}
//    11  m04      {seq[15:0] of the row read, cnt_drop[15:0]}
//    12  m04      {revision[15:0], busy, settled, act_ok, act_iod[3:0],
//                  prev_ok, prev_iod[3:0], pending[3:0]}
//    13  m04      {2'b0, sat slot: used, gnss[3:0], sat[5:0], miod[3:0],
//                  net slot: used, id[4:0], lookup: hit, slot[7:0]}
//    14  m04      {cnt_commit[15:0], cnt_discard[15:0]}
//    15  m04      {cnt_skip[15:0], cnt_stale[15:0]}
//
// The value of a read is meaningful when cur is 1, the metadata of the row
// (sel 8 .. 11) when mvalid is 1 (see m04_.veryl for the groups and columns).
//
// The outputs of m02 and m03 hold until their next strobe, so a slow reader
// can watch one strobe and pick the fields with sel; records, however, may
// come one per clock.

module chip_core #(
    parameter NUM_INPUT_PADS,
    parameter NUM_BIDIR_PADS,
    parameter NUM_ANALOG_PADS
    )(
    `ifdef USE_POWER_PINS
    inout  wire VDD,
    inout  wire VSS,
    `endif

    input  wire clk,       // clock
    input  wire rst_n,     // reset (active low)

    input  wire [NUM_INPUT_PADS-1:0] input_in,   // Input value
    output wire [NUM_INPUT_PADS-1:0] input_pu,   // Pull-up
    output wire [NUM_INPUT_PADS-1:0] input_pd,   // Pull-down

    input  wire [NUM_BIDIR_PADS-1:0] bidir_in,   // Input value
    output wire [NUM_BIDIR_PADS-1:0] bidir_out,  // Output value
    output wire [NUM_BIDIR_PADS-1:0] bidir_oe,   // Output enable
    output wire [NUM_BIDIR_PADS-1:0] bidir_cs,   // Input type (0=CMOS Buffer, 1=Schmitt Trigger)
    output wire [NUM_BIDIR_PADS-1:0] bidir_sl,   // Slew rate (0=fast, 1=slow)
    output wire [NUM_BIDIR_PADS-1:0] bidir_ie,   // Input enable
    output wire [NUM_BIDIR_PADS-1:0] bidir_pu,   // Pull-up
    output wire [NUM_BIDIR_PADS-1:0] bidir_pd,   // Pull-down

    inout  wire [NUM_ANALOG_PADS-1:0] analog  // Analog
);

    // See here for usage: https://gf180mcu-pdk.readthedocs.io/en/latest/IPs/IO/gf180mcu_fd_io/digital.html

    localparam NUM_USED_INPUTS = 10;
    localparam PACE            = 25;   // clocks per bit into m02, >= 20
    localparam CNTW            = 20;   // width of the clock counts of m02 / m03 / m04

    // Size of the Correction State Store (m04), see m04_.veryl
    localparam M04_NSAT  = 32;         // satellite slots
    localparam M04_NSIG  = 16;         // signals per satellite
    localparam M04_NNET  = 2;          // network slots
    localparam M04_NGRID = 32;         // grids per network
    localparam M04_NBUF  = 1024;       // records queued
    localparam M04_NMSG  = 4;          // messages queued

    // No pull-up or pull-down on the used inputs, pull-down on the others
    assign input_pu = '0;
    assign input_pd = {{(NUM_INPUT_PADS-NUM_USED_INPUTS){1'b1}}, {NUM_USED_INPUTS{1'b0}}};

    // Set the bidir as output
    assign bidir_oe = '1;
    assign bidir_cs = '0;
    assign bidir_sl = '0;
    assign bidir_ie = ~bidir_oe;
    assign bidir_pu = '0;
    assign bidir_pd = '0;

    // ---- reset: asserted asynchronously, released synchronously -----------

    logic [1:0] rst_sync;
    logic       rst_core_n;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rst_sync <= '0;
        end else begin
            rst_sync <= {rst_sync[0], 1'b1};
        end
    end

    assign rst_core_n = rst_sync[1];

    // ---- SPI slave (m01) ------------------------------------------------------

    logic       spi_busy;
    logic       spi_valid;
    logic [7:0] spi_data;
    logic       spi_abort;

    l6_m01 #(
        .WIDTH (8)
    ) i_m01 (
        .i_clk   (clk),
        .i_rst   (rst_core_n),   // active low

        .i_sclk  (input_in[0]),
        .i_cs_n  (~input_in[1]),
        .i_mosi  (input_in[2]),

        .o_busy  (spi_busy),
        .o_valid (spi_valid),
        .o_data  (spi_data),
        .o_abort (spi_abort)
    );

    // ---- bit pacer: bytes from m01 to bits for m02 ----------------------------

    logic [7:0]              buf_data;    // byte waiting for the shifter
    logic                    buf_full;
    logic [7:0]              sh_data;     // byte being sent, next bit at the MSB
    logic [3:0]              sh_left;     // bits of sh_data still to send
    logic [$clog2(PACE)-1:0] pace;        // clocks until the next bit may go
    logic                    l6_bit;
    logic                    l6_valid;
    logic                    overrun;
    logic                    take;        // the shifter takes buf_data

    assign take = pace == 0 && sh_left == 0 && buf_full;

    always_ff @(posedge clk or negedge rst_core_n) begin
        if (!rst_core_n) begin
            buf_data <= '0;
            buf_full <= 1'b0;
            sh_data  <= '0;
            sh_left  <= '0;
            pace     <= '0;
            l6_bit   <= 1'b0;
            l6_valid <= 1'b0;
            overrun  <= 1'b0;
        end else begin
            l6_valid <= 1'b0;
            overrun  <= 1'b0;

            if (pace != 0) begin
                pace <= pace - 1;
            end else if (sh_left != 0) begin
                l6_bit   <= sh_data[7];
                l6_valid <= 1'b1;
                sh_data  <= sh_data << 1;
                sh_left  <= sh_left - 1;
                pace     <= PACE - 1;
            end else if (buf_full) begin
                sh_data  <= buf_data;
                sh_left  <= 4'd8;
            end

            if (spi_valid) begin
                if (buf_full && !take) begin
                    overrun <= 1'b1;
                end else begin
                    buf_data <= spi_data;
                    buf_full <= 1'b1;
                end
            end else if (take) begin
                buf_full <= 1'b0;
            end
        end
    end

    // ---- L6 Frame Processor (m02) ---------------------------------------------

    logic            fp_locked;
    logic            fp_valid;
    logic [7:0]      fp_prn;
    logic [2:0]      fp_vendor_id;
    logic [1:0]      fp_facility_pattern_id;
    logic [1:0]      fp_pattern_id;
    logic            fp_subframe_indicator;
    logic            fp_alert;
    logic [1:0]      fp_rs_status;
    logic            fp_discontinuity;
    logic [CNTW-1:0] fp_cnt_clk;
    logic [1694:0]   fp_payload;
    logic [2:0]      fp_subframe_index;
    logic [2:0]      fp_message_index;

    l6_m02 #(
        .CNTW (CNTW)
    ) i_m02 (
        .i_clk                 (clk),
        .i_rst                 (rst_core_n),
        .i_l6_bits             (l6_bit),
        .i_l6_valid            (l6_valid),
        .o_locked              (fp_locked),
        .o_valid               (fp_valid),
        .o_prn                 (fp_prn),
        .o_vendor_id           (fp_vendor_id),
        .o_facility_pattern_id (fp_facility_pattern_id),
        .o_pattern_id          (fp_pattern_id),
        .o_subframe_indicator  (fp_subframe_indicator),
        .o_alert               (fp_alert),
        .o_rs_status           (fp_rs_status),
        .o_discontinuity       (fp_discontinuity),
        .o_cnt_clk             (fp_cnt_clk),
        .o_payload             (fp_payload),
        .o_subframe_index      (fp_subframe_index),
        .o_message_index       (fp_message_index)
    );

    // ---- CLAS/CSSR Decoder (m03) ----------------------------------------------

    logic                     dec_ready;
    logic                     dec_synced;
    logic                     hdr_valid;
    logic [3:0]               hdr_subtype;
    logic [19:0]              hdr_epoch;
    logic [19:0]              hdr_tow;
    logic                     hdr_tow_valid;
    logic [3:0]               hdr_interval;
    logic [13:0]              hdr_interval_s;
    logic                     hdr_mmi;
    logic [3:0]               hdr_iod;
    logic [7:0]               hdr_prn;
    logic [1:0]               hdr_facility_pattern_id;
    logic [1:0]               hdr_pattern_id;
    logic [CNTW-1:0]          hdr_cnt_clk;
    logic                     rec_valid;
    l6_m03_pkg::kind_t        rec_kind;
    logic [3:0]               rec_gnss;
    logic [5:0]               rec_sat;
    logic [3:0]               rec_sig;
    logic [5:0]               rec_grid;
    logic [15:0]              rec_value;
    logic                     rec_na;
    logic [6:0]               rec_validity;
    logic                     end_valid;
    l6_m03_pkg::status_t      end_status;
    logic [13:0]              end_bits;

    l6_m03 #(
        .CNTW (CNTW)
    ) i_m03 (
        .i_clk                     (clk),
        .i_rst                     (rst_core_n),
        .i_valid                   (fp_valid),
        .i_prn                     (fp_prn),
        .i_vendor_id               (fp_vendor_id),
        .i_facility_pattern_id     (fp_facility_pattern_id),
        .i_pattern_id              (fp_pattern_id),
        .i_subframe_indicator      (fp_subframe_indicator),
        .i_alert                   (fp_alert),
        .i_rs_status               (fp_rs_status),
        .i_discontinuity           (fp_discontinuity),
        .i_cnt_clk                 (fp_cnt_clk),
        .i_payload                 (fp_payload),
        .o_ready                   (dec_ready),
        .o_synced                  (dec_synced),
        .o_hdr_valid               (hdr_valid),
        .o_hdr_subtype             (hdr_subtype),
        .o_hdr_epoch               (hdr_epoch),
        .o_hdr_tow                 (hdr_tow),
        .o_hdr_tow_valid           (hdr_tow_valid),
        .o_hdr_interval            (hdr_interval),
        .o_hdr_interval_s          (hdr_interval_s),
        .o_hdr_mmi                 (hdr_mmi),
        .o_hdr_iod                 (hdr_iod),
        .o_hdr_prn                 (hdr_prn),
        .o_hdr_facility_pattern_id (hdr_facility_pattern_id),
        .o_hdr_pattern_id          (hdr_pattern_id),
        .o_hdr_cnt_clk             (hdr_cnt_clk),
        .o_rec_valid               (rec_valid),
        .o_rec_kind                (rec_kind),
        .o_rec_gnss                (rec_gnss),
        .o_rec_sat                 (rec_sat),
        .o_rec_sig                 (rec_sig),
        .o_rec_grid                (rec_grid),
        .o_rec_value               (rec_value),
        .o_rec_na                  (rec_na),
        .o_rec_validity            (rec_validity),
        .o_end_valid               (end_valid),
        .o_end_status              (end_status),
        .o_end_bits                (end_bits)
    );

    // ---- command SPI (m01) ------------------------------------------------------

    logic        cmd_valid;
    logic [31:0] cmd_data;

    l6_m01 #(
        .WIDTH (32)
    ) i_m01_cmd (
        .i_clk   (clk),
        .i_rst   (rst_core_n),
        .i_sclk  (input_in[7]),
        .i_cs_n  (~input_in[8]),
        .i_mosi  (input_in[9]),
        .o_busy  (),
        .o_valid (cmd_valid),
        .o_data  (cmd_data),
        .o_abort ()
    );

    l6_m04_pkg::group_t rd_group;
    logic [7:0]         rd_sat;
    logic [7:0]         rd_net;
    logic [7:0]         rd_col;
    logic [31:0]        net_en;
    logic               hold;
    logic [7:0]         sl_idx;
    logic [7:0]         nl_idx;
    logic [3:0]         lk_gnss;
    logic [5:0]         lk_sat;

    always_ff @(posedge clk or negedge rst_core_n) begin
        if (!rst_core_n) begin
            rd_group <= l6_m04_pkg::group_t_MASK;
            rd_sat   <= '0;
            rd_net   <= '0;
            rd_col   <= '0;
            net_en   <= '1;
            hold     <= 1'b0;
            sl_idx   <= '0;
            nl_idx   <= '0;
            lk_gnss  <= '0;
            lk_sat   <= '0;
        end else if (cmd_valid) begin
            case (cmd_data[31:28])
                4'd1: begin
                    rd_group <= l6_m04_pkg::group_t'(cmd_data[27:24]);
                    rd_sat   <= cmd_data[23:16];
                    rd_net   <= cmd_data[15:8];
                    rd_col   <= cmd_data[7:0];
                end
                4'd2:    net_en[15:0]  <= cmd_data[15:0];
                4'd3:    net_en[31:16] <= cmd_data[15:0];
                4'd4:    hold          <= cmd_data[0];
                4'd5: begin
                    sl_idx <= cmd_data[15:8];
                    nl_idx <= cmd_data[7:0];
                end
                4'd6: begin
                    lk_gnss <= cmd_data[9:6];
                    lk_sat  <= cmd_data[5:0];
                end
                default: ;
            endcase
        end
    end

    // ---- Correction State Store (m04) -----------------------------------------

    logic        st_busy;
    logic [7:0]  st_pending;
    logic [15:0] st_revision;
    logic        st_settled;
    logic        st_act_ok;
    logic [3:0]  st_act_iod;
    logic        st_prev_ok;
    logic [3:0]  st_prev_iod;
    logic [15:0] st_cnt_commit;
    logic [15:0] st_cnt_discard;
    logic [15:0] st_cnt_skip;
    logic [15:0] st_cnt_stale;
    logic [15:0] st_cnt_drop;
    logic        rd_ok;
    logic        rd_mvalid;
    logic [3:0]  rd_st;
    logic [3:0]  rd_iod;
    logic [19:0] rd_tow;
    logic [3:0]  rd_interval;
    logic [7:0]  rd_prn;
    logic [1:0]  rd_fpid;
    logic [1:0]  rd_pattern_id;
    logic [CNTW-1:0] rd_cnt_clk;
    logic [15:0] rd_seq;
    logic        rd_cur;
    logic        rd_na;
    logic        rd_flag;
    logic [15:0] rd_value;
    logic        sl_used;
    logic [3:0]  sl_gnss;
    logic [5:0]  sl_sat;
    logic [3:0]  sl_miod;
    logic        nl_used;
    logic [4:0]  nl_id;
    logic        lk_hit;
    logic [7:0]  lk_slot;

    l6_m04 #(
        .CNTW  (CNTW),
        .NSAT  (M04_NSAT),
        .NSIG  (M04_NSIG),
        .NNET  (M04_NNET),
        .NGRID (M04_NGRID),
        .NBUF  (M04_NBUF),
        .NMSG  (M04_NMSG),
        .SEQW  (16)
    ) i_m04 (
        .i_clk            (clk),
        .i_rst            (rst_core_n),
        .i_hdr_valid      (hdr_valid),
        .i_hdr_subtype    (hdr_subtype),
        .i_hdr_tow        (hdr_tow),
        .i_hdr_tow_valid  (hdr_tow_valid),
        .i_hdr_interval   (hdr_interval),
        .i_hdr_mmi        (hdr_mmi),
        .i_hdr_iod        (hdr_iod),
        .i_hdr_prn        (hdr_prn),
        .i_hdr_fpid       (hdr_facility_pattern_id),
        .i_hdr_pattern_id (hdr_pattern_id),
        .i_hdr_cnt_clk    (hdr_cnt_clk),
        .i_rec_valid      (rec_valid),
        .i_rec_kind       (rec_kind),
        .i_rec_gnss       (rec_gnss),
        .i_rec_sat        (rec_sat),
        .i_rec_sig        (rec_sig),
        .i_rec_grid       (rec_grid),
        .i_rec_value      (rec_value),
        .i_rec_na         (rec_na),
        .i_end_valid      (end_valid),
        .i_end_status     (end_status),
        .i_net_en         (net_en),
        .i_hold           (hold),
        .o_busy           (st_busy),
        .o_pending        (st_pending),
        .o_revision       (st_revision),
        .o_settled        (st_settled),
        .o_applied        (),
        .o_applied_st     (),
        .o_act_ok         (st_act_ok),
        .o_act_iod        (st_act_iod),
        .o_prev_ok        (st_prev_ok),
        .o_prev_iod       (st_prev_iod),
        .o_cnt_commit     (st_cnt_commit),
        .o_cnt_discard    (st_cnt_discard),
        .o_cnt_skip       (st_cnt_skip),
        .o_cnt_stale      (st_cnt_stale),
        .o_cnt_drop       (st_cnt_drop),
        .i_rd_group       (rd_group),
        .i_rd_sat         (rd_sat),
        .i_rd_net         (rd_net),
        .i_rd_col         (rd_col),
        .o_rd_ok          (rd_ok),
        .o_rd_mvalid      (rd_mvalid),
        .o_rd_st          (rd_st),
        .o_rd_iod         (rd_iod),
        .o_rd_tow         (rd_tow),
        .o_rd_interval    (rd_interval),
        .o_rd_prn         (rd_prn),
        .o_rd_fpid        (rd_fpid),
        .o_rd_pattern_id  (rd_pattern_id),
        .o_rd_cnt_clk     (rd_cnt_clk),
        .o_rd_seq         (rd_seq),
        .o_rd_cur         (rd_cur),
        .o_rd_na          (rd_na),
        .o_rd_flag        (rd_flag),
        .o_rd_value       (rd_value),
        .i_sl_idx         (sl_idx),
        .o_sl_used        (sl_used),
        .o_sl_gnss        (sl_gnss),
        .o_sl_sat         (sl_sat),
        .o_sl_miod        (sl_miod),
        .i_nl_idx         (nl_idx),
        .o_nl_used        (nl_used),
        .o_nl_id          (nl_id),
        .i_lk_gnss        (lk_gnss),
        .i_lk_sat         (lk_sat),
        .o_lk_hit         (lk_hit),
        .o_lk_slot        (lk_slot)
    );

    // ---- output pads ----------------------------------------------------------

    logic [3:0]  sel;
    logic [31:0] data_out;
    logic        drop;

    assign sel  = input_in[6:3];
    assign drop = spi_abort | overrun | (fp_valid & ~dec_ready);

    always_comb begin
        case (sel)
            4'd0:    data_out = {rec_kind, rec_gnss, rec_sat, rec_value};
            4'd1:    data_out = {rec_sig, rec_grid, rec_na, rec_validity, end_bits};
            4'd2:    data_out = {hdr_subtype, hdr_iod, hdr_interval, hdr_epoch};
            4'd3:    data_out = {hdr_tow_valid, hdr_mmi, hdr_facility_pattern_id, hdr_pattern_id,
                                 6'd0, hdr_tow};
            4'd4:    data_out = {hdr_prn, 4'd0, hdr_cnt_clk};
            4'd5:    data_out = {end_status, 1'b0, hdr_interval_s, end_bits};
            4'd6:    data_out = {fp_rs_status, fp_discontinuity, fp_subframe_index, fp_message_index,
                                 fp_alert, fp_subframe_indicator, fp_vendor_id, fp_prn,
                                 fp_facility_pattern_id, fp_pattern_id, 6'd0};
            4'd7:    data_out = {12'd0, fp_cnt_clk};
            4'd8:    data_out = {rd_ok, rd_mvalid, rd_cur, rd_na, rd_flag, 3'd0, rd_st, rd_iod,
                                 rd_value};
            4'd9:    data_out = {rd_interval, rd_prn, rd_tow};
            4'd10:   data_out = {rd_fpid, rd_pattern_id, 8'd0, rd_cnt_clk};
            4'd11:   data_out = {rd_seq, st_cnt_drop};
            4'd12:   data_out = {st_revision, st_busy, st_settled, st_act_ok, st_act_iod,
                                 st_prev_ok, st_prev_iod, st_pending[3:0]};
            4'd13:   data_out = {2'd0, sl_used, sl_gnss, sl_sat, sl_miod, nl_used, nl_id,
                                 lk_hit, lk_slot};
            4'd14:   data_out = {st_cnt_commit, st_cnt_discard};
            default: data_out = {st_cnt_skip, st_cnt_stale};
        endcase
    end

    logic [NUM_BIDIR_PADS-1:0] core_out;
    assign core_out = {data_out, drop, spi_busy, dec_synced, fp_locked,
                       fp_valid, end_valid, hdr_valid, rec_valid};

    // ---- SRAMs (unused for now, kept for the macro placement in librelane) ----

    logic [7:0] sram_0_out;

    (* keep *)
    `gf180mcu_xxx_ip_sram__sram512x8m8wm1 sram_0 (
        `ifdef USE_POWER_PINS
        .VDD  (VDD),
        .VSS  (VSS),
        `endif

        .CLK  (clk),
        .CEN  (1'b1),
        .GWEN (1'b0),
        .WEN  (8'b0),
        .A    ('0),
        .D    ('0),
        .Q    (sram_0_out)
    );

    logic [7:0] sram_1_out;

    (* keep *)
    `gf180mcu_xxx_ip_sram__sram512x8m8wm1 sram_1 (
        `ifdef USE_POWER_PINS
        .VDD  (VDD),
        .VSS  (VSS),
        `endif

        .CLK  (clk),
        .CEN  (1'b1),
        .GWEN (1'b0),
        .WEN  (8'b0),
        .A    ('0),
        .D    ('0),
        .Q    (sram_1_out)
    );

    assign bidir_out = core_out;

    logic _unused;
    assign _unused = &{bidir_in, input_in[NUM_INPUT_PADS-1:NUM_USED_INPUTS], sram_0_out, sram_1_out,
                       st_pending[7:4]};

endmodule

`default_nettype wire
