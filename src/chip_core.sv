// SPDX-FileCopyrightText: © 2025 XXX Authors
// SPDX-License-Identifier: Apache-2.0

`default_nettype none

// QZSS L6 / CLAS receiver chain:
//
//   input SPI (m01) -> bit pacer -> L6 Frame Processor (m02)
//                   -> CLAS/CSSR Decoder (m03) -> Output Formatter 2.3 (m07)
//                                                 -> output SPI (in m07)
//
// SPI: one bus, two chip selects, mode 0, MSB first, 64-bit frames
// (prd-mpe/02/02.08.md, see m01): a 32-bit command {RW (1 = read),
// reserved [62:58], word address [57:32]} then 32 bits of data, under one
// assertion of the chip select. MISO sends 0 during the command, then the
// word read (read) or 0 (write). SCLK, MOSI and MISO are shared; the two
// slaves must not be selected at the same time. f_sclk <= f_clk / 8
// (3.125 MHz at 25 MHz) for reads, see m01.
//
//   Input SPI, selected by in_enable = 1 (2.1):
//     0x000 L6_DATA    W  32 bits of the L6 bit stream, first bit at [31]
//     0x004 IN_STATUS  R  [0] word buffer full (an L6_DATA write now is
//                         dropped), [1] bit pacer busy, [2] m02 locked,
//                         [3] m03 synced, [31:16] L6_DATA words taken
//     0x008 IN_ERRORS  R  [7:0] L6_DATA words dropped, [15:8] frames cut
//                         by the chip select, [23:16] data parts lost
//                         (m03 not ready); saturating, a write clears them
//     other addresses read 0, writes to them are ignored
//
//   Output SPI, selected by CS_N = 0 (2.8): the ST1 registers of m07 at
//   0xC000 .. 0xC7FF (2 KiB, see m07), read only; other addresses read 0.
//
// The L6 messages are written as a plain bit stream, 32 bits per frame;
// messages need not start on a word. The bit pacer hands the bits to m02 one
// every PACE clocks, as m02 requires, so a word takes 32 * PACE clocks
// (32 us at 25 MHz with PACE = 25, 1 Mbit/s). One word is buffered while the
// previous one is being sent: a master writing faster has to watch
// IN_STATUS[0], else the word is dropped and counted in IN_ERRORS. The real
// L6 rate is 2 kbit/s.
//
// Pads:
//
//   input_in[0]     SCLK
//   input_in[1]     in_enable, 1 = input SPI selected (pull-down)
//   input_in[2]     MOSI
//   input_in[3]     CS_N of the output SPI, 0 = selected (pull-up)
//   sel[2:0]        what bidir_out[39:8] shows (see below):
//                   input_in[6:4] on a slot with 7 input pads or more
//                   (1x1), else bidir_in[42:40] (1x0p5, 0p5x1; pull-down)
//
// Bidir pads above those listed here are driven to 0.
//
//   bidir_out[0]    m03 o_rec_valid    one clock, a record
//   bidir_out[1]    m03 o_hdr_valid    one clock, a message header
//   bidir_out[2]    m03 o_end_valid    one clock, the end of a message
//   bidir_out[3]    m02 o_valid        one clock, a data part
//   bidir_out[4]    m02 o_locked
//   bidir_out[5]    m03 o_synced
//   bidir_out[6]    m07 o_st1_update   one clock, a complete ST1 is readable
//   bidir_out[7]    MISO, driven only while one of the slaves is selected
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

    // sel goes on the input pads when there are enough of them, else on
    // three bidir pads used as inputs.
    localparam SEL_ON_INPUTS   = NUM_INPUT_PADS >= 7;
    localparam NUM_USED_INPUTS = SEL_ON_INPUTS ? 7 : 4;
    localparam NUM_USED_BIDIR  = SEL_ON_INPUTS ? 40 : 43;
    localparam PACE            = 25;   // clocks per bit into m02, >= 20
    localparam CNTW            = 20;   // width of the clock counts of m02 / m03

    // m07 keeps 4 GNSS of 96 cells (3 cell-mask words) each, a shrunk ST1
    // (mom/2026-09-02.md): CLAS sends 3 GNSS, at most 36 cells per GNSS in
    // assets/2026248A.l6. A larger mask is kept in part, with TRUNC set.
    localparam M07_NGNSS = 4;
    localparam M07_NCELL = 96;

    // Input SPI addresses (byte addresses)
    localparam logic [27:0] A_L6_DATA   = 28'h000;
    localparam logic [27:0] A_IN_STATUS = 28'h004;
    localparam logic [27:0] A_IN_ERRORS = 28'h008;

    generate
        if (NUM_INPUT_PADS < 4 || NUM_BIDIR_PADS < NUM_USED_BIDIR) begin : g_check
            $error("chip_core needs 4 input pads and 43 bidir pads, or 7 and 40");
        end
    endgenerate

    localparam logic [NUM_INPUT_PADS-1:0] USED_INPUTS =
        (NUM_INPUT_PADS)'((64'd1 << NUM_USED_INPUTS) - 64'd1);
    // The bidir pads that carry sel, if any.
    localparam logic [NUM_BIDIR_PADS-1:0] SEL_BIDIR =
        SEL_ON_INPUTS ? '0 : (NUM_BIDIR_PADS)'(64'h7 << 40);
    localparam logic [NUM_BIDIR_PADS-1:0] MISO_BIDIR = (NUM_BIDIR_PADS)'(64'h80);

    // Pull-down on in_enable and pull-up on CS_N, so that a pad left open
    // selects nothing; no pull on the other used inputs, pull-down on the
    // unused ones.
    assign input_pu = (NUM_INPUT_PADS)'(4'b1000);
    assign input_pd = ~USED_INPUTS | (NUM_INPUT_PADS)'(4'b0010);

    // All bidir as outputs but sel, MISO (bidir[7]) only while a slave is
    // selected. Slow slew rate everywhere (mom/2026-11-19.md). The input
    // buffers are on only for sel, with a pull-down so that an open pad
    // reads 0.
    logic miso, miso_oe;

    assign bidir_oe = ~SEL_BIDIR & ~MISO_BIDIR | (miso_oe ? MISO_BIDIR : '0);
    assign bidir_cs = '0;
    assign bidir_sl = '1;
    assign bidir_ie = SEL_BIDIR;
    assign bidir_pu = '0;
    assign bidir_pd = SEL_BIDIR;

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

    // ---- input SPI (m01) ------------------------------------------------------

    logic        in_miso, in_miso_oe;
    logic        in_wr;
    logic [27:0] in_addr;
    logic [31:0] in_wdata;
    logic [31:0] in_rdata;
    logic        in_abort;

    l6_m01 #(
        .CPOL (1'b0),
        .CPHA (1'b0)
    ) i_m01 (
        .i_clk     (clk),
        .i_rst     (rst_core_n),   // active low

        .i_sclk    (input_in[0]),
        .i_cs_n    (~input_in[1]),
        .i_mosi    (input_in[2]),
        .o_miso    (in_miso),
        .o_miso_oe (in_miso_oe),

        .o_busy    (),
        .o_rd      (),             // in_rdata follows in_addr on every clock
        .i_rdata   (in_rdata),
        .o_wr      (in_wr),
        .o_addr    (in_addr),
        .o_wdata   (in_wdata),
        .o_valid   (),
        .o_data    (),
        .o_abort   (in_abort)
    );

    // ---- bit pacer: L6_DATA words to bits for m02 -----------------------------

    logic [31:0]             buf_data;    // word waiting for the shifter
    logic                    buf_full;
    logic [31:0]             sh_data;     // word being sent, next bit at the MSB
    logic [5:0]              sh_left;     // bits of sh_data still to send
    logic [$clog2(PACE)-1:0] pace;        // clocks until the next bit may go
    logic                    l6_bit;
    logic                    l6_valid;
    logic                    l6_write;    // an L6_DATA write
    logic                    overrun;     // and it is dropped
    logic                    take;        // the shifter takes buf_data

    assign l6_write = in_wr && in_addr == A_L6_DATA;
    assign take     = pace == 0 && sh_left == 0 && buf_full;
    assign overrun  = l6_write && buf_full && !take;

    always_ff @(posedge clk or negedge rst_core_n) begin
        if (!rst_core_n) begin
            buf_data <= '0;
            buf_full <= 1'b0;
            sh_data  <= '0;
            sh_left  <= '0;
            pace     <= '0;
            l6_bit   <= 1'b0;
            l6_valid <= 1'b0;
        end else begin
            l6_valid <= 1'b0;

            if (pace != 0) begin
                pace <= pace - 1;
            end else if (sh_left != 0) begin
                l6_bit   <= sh_data[31];
                l6_valid <= 1'b1;
                sh_data  <= sh_data << 1;
                sh_left  <= sh_left - 1;
                pace     <= PACE - 1;
            end else if (buf_full) begin
                sh_data  <= buf_data;
                sh_left  <= 6'd32;
            end

            if (l6_write && !overrun) begin
                buf_data <= in_wdata;
                buf_full <= 1'b1;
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

    // ---- Output Formatter 2.3 (m07) and the output SPI ------------------------

    logic        out_miso, out_miso_oe;
    logic        st1_update;

    l6_m07 #(
        .CNTW  (CNTW),
        .NGNSS (M07_NGNSS),
        .NCELL (M07_NCELL),
        .CPOL  (1'b0),
        .CPHA  (1'b0)
    ) i_m07 (
        .i_clk            (clk),
        .i_rst            (rst_core_n),
        .i_hdr_valid      (hdr_valid),
        .i_hdr_subtype    (hdr_subtype),
        .i_hdr_epoch      (hdr_epoch),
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
        .i_rec_value      (rec_value),
        .i_end_valid      (end_valid),
        .i_end_status     (end_status),
        .i_end_bits       (end_bits),
        .i_sclk           (input_in[0]),
        .i_cs_n           (input_in[3]),
        .i_mosi           (input_in[2]),
        .o_miso           (out_miso),
        .o_miso_oe        (out_miso_oe),
        .o_st1_valid      (),         // also in ST1_STATUS
        .o_st1_busy       (),
        .o_st1_generation (),
        .o_st1_update     (st1_update)
    );

    // Shared MISO; the input SPI wins if both are selected.
    assign miso    = in_miso_oe ? in_miso : out_miso;
    assign miso_oe = in_miso_oe | out_miso_oe;

    // ---- input SPI registers --------------------------------------------------

    logic [15:0] words;      // L6_DATA words taken
    logic [7:0]  err_drop;   // L6_DATA words dropped
    logic [7:0]  err_abort;  // frames cut by the chip select
    logic [7:0]  err_lost;   // data parts lost, m03 not ready
    logic        lost;

    assign lost = fp_valid & ~dec_ready;

    always_ff @(posedge clk or negedge rst_core_n) begin
        if (!rst_core_n) begin
            words     <= '0;
            err_drop  <= '0;
            err_abort <= '0;
            err_lost  <= '0;
            in_rdata  <= '0;
        end else begin
            if (l6_write && !overrun) words <= words + 16'd1;
            if (in_wr && in_addr == A_IN_ERRORS) begin
                err_drop  <= '0;
                err_abort <= '0;
                err_lost  <= '0;
            end else begin
                if (overrun  && err_drop  != 8'hff) err_drop  <= err_drop  + 8'd1;
                if (in_abort && err_abort != 8'hff) err_abort <= err_abort + 8'd1;
                if (lost     && err_lost  != 8'hff) err_lost  <= err_lost  + 8'd1;
            end

            // The word at in_addr, one clock later as m01 needs it.
            case (in_addr)
                A_IN_STATUS: in_rdata <= {words, 12'd0, dec_synced, fp_locked,
                                          sh_left != 0, buf_full};
                A_IN_ERRORS: in_rdata <= {8'd0, err_lost, err_abort, err_drop};
                default:     in_rdata <= '0;
            endcase
        end
    end

    // ---- output pads ----------------------------------------------------------

    logic [2:0]  sel;
    logic [31:0] data_out;

    generate
        if (SEL_ON_INPUTS) begin : g_sel_inputs
            assign sel = input_in[6:4];
        end else begin : g_sel_bidir
            assign sel = bidir_in[42:40];
        end
    endgenerate

    always_comb begin
        case (sel)
            3'd0:    data_out = {rec_kind, rec_gnss, rec_sat, rec_value};
            3'd1:    data_out = {rec_sig, rec_grid, rec_na, rec_validity, end_bits};
            3'd2:    data_out = {hdr_subtype, hdr_iod, hdr_interval, hdr_epoch};
            3'd3:    data_out = {hdr_tow_valid, hdr_mmi, hdr_facility_pattern_id, hdr_pattern_id,
                                 6'd0, hdr_tow};
            3'd4:    data_out = {hdr_prn, 4'd0, hdr_cnt_clk};
            3'd5:    data_out = {end_status, 1'b0, hdr_interval_s, end_bits};
            3'd6:    data_out = {fp_rs_status, fp_discontinuity, fp_subframe_index, fp_message_index,
                                 fp_alert, fp_subframe_indicator, fp_vendor_id, fp_prn,
                                 fp_facility_pattern_id, fp_pattern_id, 6'd0};
            default: data_out = {12'd0, fp_cnt_clk};
        endcase
    end

    logic [NUM_BIDIR_PADS-1:0] core_out;
    assign core_out = (NUM_BIDIR_PADS)'({data_out, miso, st1_update, dec_synced, fp_locked,
                                         fp_valid, end_valid, hdr_valid, rec_valid});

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
    assign _unused = &{bidir_in, input_in, sram_0_out, sram_1_out};

endmodule

`default_nettype wire
