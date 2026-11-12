/// QZSS L6 message decoder - IS-QZSS-L6-008, 4.1.3 "FEC Encoded Algorithm".
///
/// An L6 message is 2000 bits = 250 symbols of 8 bits (figure 4.1.3-1):
///
///     | preamble | header | data part |     parity (RSC)      |
///     | 4 sym    |  <---- 214 sym --->|      32 sym           |
///     |          |     (1712 bits)    |     (256 bits)        |
///
/// The transmitter shortens RS(255,223) by prepending 9 zero symbols to the
/// 214 symbols that follow the preamble and appends the resulting 32 parity
/// symbols. This module reverses that: it takes the 250 symbols of a message
/// in transmission order, corrects up to 16 symbol errors within the 246
/// coded symbols, and streams the message back out.
///
/// The preamble is not covered by the code and is passed through untouched.
///
/// Protocol
///   input : assert i_valid while o_ready is high, once per symbol, 250
///           symbols per message, most significant bit of the message first.
///   output: o_valid is held for 250 consecutive clocks, o_sop/o_eop mark the
///           first and last symbol, and o_error_count / o_uncorrectable
///           describe the message being streamed out.
///
/// Latency is 250 (load) + 1 + 48 (key equation) + 247 (search) clocks before
/// the output burst starts; a message with no error skips the correction and
/// starts after 251 clocks.
module l6_rs_decoder (
    input  var logic         i_clk          ,
    input  var logic         i_rst          ,
    output var logic         o_ready        ,
    input  var logic         i_valid        ,
    input  var logic [8-1:0] i_data         ,
    output var logic         o_valid        ,
    output var logic         o_sop          ,
    output var logic         o_eop          ,
    output var logic [8-1:0] o_data         ,
    output var logic [7-1:0] o_error_count  , // corrected symbols, 0..16
    output var logic         o_uncorrectable // more than 16 symbols are in error
);
    /// Message length in symbols (2000 bits).
    localparam int unsigned MSGLEN = 250;
    /// Preamble length in symbols (32 bits), not covered by the code.
    localparam int unsigned PRELEN = 4;

    typedef enum logic [3-1:0] {
        state_t_IDLE,
        state_t_LOAD,
        state_t_CHECK,
        state_t_SOLVE,
        state_t_SEARCH,
        state_t_OUT
    } state_t;

    state_t         state         ;
    logic   [8-1:0] ptr           ;
    logic   [7-1:0] nerr          ;
    logic           fail          ;
    logic   [8-1:0] mem   [MSGLEN];

    logic                 sy_clear;
    logic                 sy_valid;
    logic [32-1:0][8-1:0] synd    ;
    logic                 sy_zero ;

    logic                 bm_start;
    logic                 bm_busy ;
    logic                 bm_done ;
    logic [17-1:0][8-1:0] lambda  ;
    logic [16-1:0][8-1:0] omega   ;
    logic [7-1:0]         degree  ;

    logic         ch_start;
    logic         ch_busy ;
    logic         ch_done ;
    logic         ch_valid;
    logic [8-1:0] ch_index;
    logic [8-1:0] ch_value;
    logic         ch_fail ;

    // The syndromes are taken over the coded symbols only, so the preamble is
    // skipped, and the symbols are converted from the dual basis used on the
    // air to the polynomial basis used by the arithmetic.
    always_comb sy_clear = state == state_t_IDLE;
    always_comb sy_valid = state == state_t_LOAD && i_valid && ptr >= PRELEN;

    l6_rs_syndrome u_syndrome (
        .i_clk   (i_clk                         ),
        .i_rst   (i_rst                         ),
        .i_clear (sy_clear                      ),
        .i_valid (sy_valid                      ),
        .i_data  (l6_gf256::dual_to_poly(i_data)),
        .o_synd  (synd                          ),
        .o_zero  (sy_zero                       )
    );

    always_comb bm_start = state == state_t_CHECK && !sy_zero;

    l6_rs_bm u_bm (
        .i_clk    (i_clk   ),
        .i_rst    (i_rst   ),
        .i_start  (bm_start),
        .i_synd   (synd    ),
        .o_busy   (bm_busy ),
        .o_done   (bm_done ),
        .o_lambda (lambda  ),
        .o_omega  (omega   ),
        .o_degree (degree  )
    );

    always_comb ch_start = state == state_t_SOLVE && bm_done;

    l6_rs_chien u_chien (
        .i_clk    (i_clk   ),
        .i_rst    (i_rst   ),
        .i_start  (ch_start),
        .i_lambda (lambda  ),
        .i_omega  (omega   ),
        .i_degree (degree  ),
        .o_busy   (ch_busy ),
        .o_done   (ch_done ),
        .o_valid  (ch_valid),
        .o_index  (ch_index),
        .o_value  (ch_value),
        .o_fail   (ch_fail )
    );

    always_ff @ (posedge i_clk, negedge i_rst) begin
        if (!i_rst) begin
            state <= state_t_IDLE;
            ptr   <= 8'd0;
            nerr  <= 7'd0;
            fail  <= 1'b0;
        end else begin
            case (state)
                state_t_IDLE: begin
                    ptr  <= 8'd0;
                    nerr <= 7'd0;
                    fail <= 1'b0;
                    if (i_valid) begin
                        mem[8'd0] <= i_data;
                        ptr       <= 8'd1;
                        state     <= state_t_LOAD;
                    end
                end
                state_t_LOAD: begin
                    if (i_valid) begin
                        mem[ptr] <= i_data;
                        if (ptr == MSGLEN - 1) begin
                            ptr   <= 8'd0;
                            state <= state_t_CHECK;
                        end else begin
                            ptr <= ptr + 1;
                        end
                    end
                end
                state_t_CHECK: begin
                    // A message whose syndromes all vanish is error free
                    // (4.1.3 (4)) and needs no further work.
                    if (sy_zero) begin
                        state <= state_t_OUT;
                    end else begin
                        state <= state_t_SOLVE;
                    end
                end
                state_t_SOLVE: begin
                    if (bm_done) begin
                        state <= state_t_SEARCH;
                    end
                end
                state_t_SEARCH: begin
                    if (ch_valid) begin
                        // Degree i sits at symbol 249 - i of the message; the
                        // error value goes back to the dual basis to be
                        // applied to the symbol as received.
                        mem[8'd249 - ch_index] <= mem[8'd249 - ch_index] ^ l6_gf256::poly_to_dual(ch_value);
                        nerr                   <= nerr + 1;
                    end
                    if (ch_done) begin
                        fail  <= ch_fail;
                        state <= state_t_OUT;
                    end
                end
                state_t_OUT: begin
                    if (ptr == MSGLEN - 1) begin
                        ptr   <= 8'd0;
                        state <= state_t_IDLE;
                    end else begin
                        ptr <= ptr + 1;
                    end
                end
                default: begin
                end
            endcase
        end
    end

    always_comb o_ready         = state == state_t_IDLE || state == state_t_LOAD;
    always_comb o_valid         = state == state_t_OUT;
    always_comb o_sop           = state == state_t_OUT && ptr == 8'd0;
    always_comb o_eop           = state == state_t_OUT && ptr == MSGLEN - 1;
    always_comb o_data          = mem[ptr];
    always_comb o_error_count   = nerr;
    always_comb o_uncorrectable = fail;
endmodule
//# sourceMappingURL=rs_decoder.sv.map
