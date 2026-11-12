/// Chien search and Forney evaluation for the QZSS L6 Reed-Solomon decoder.
///
/// The module walks the 246 coded symbol positions of the message, degree 0
/// first (the last symbol on the air) up to degree 245 (the 5th symbol, i.e.
/// the one right after the preamble). At degree `i` it evaluates L(x) and O(x)
/// at W = X^-1 = a^(-11*i):
///
///   * L(W) = 0 marks an error at that position (Chien search);
///   * the error value follows from Forney's formula. With
///     Y_l = X_l * O(W) / L'(W) and e_l = Y_l * X_l^-112 (see rs_bm for the
///     definition of Y), and using L'(W) = (sum of the odd L(x) terms) / W,
///     the two X factors cancel and the value reduces to
///
///         e = O(W) / (odd terms of L(W)) * a^(-11*112*i)
///
/// Each polynomial term is held in its own register and stepped by a constant
/// multiplication every clock, so one position is tested per clock. The Forney
/// quotient is registered rather than driven combinationally: it is the longest
/// path in the decoder, and keeping the field inversion out of the
/// combinational cone also keeps the design portable across simulators.
/// o_valid / o_index / o_value therefore describe the position tested on the
/// previous clock, and o_done is delayed by the same one clock so that the last
/// correction is always delivered before the search is reported as finished.
module l6_rs_chien (
    input  var logic                 i_clk   ,
    input  var logic                 i_rst   ,
    input  var logic                 i_start ,
    input  var logic [17-1:0][8-1:0] i_lambda,
    input  var logic [16-1:0][8-1:0] i_omega ,
    input  var logic [7-1:0]         i_degree,
    output var logic                 o_busy  ,
    output var logic                 o_done  , // one clock pulse when the search ends
    output var logic                 o_valid , // an error was found at o_index
    output var logic [8-1:0]         o_index , // degree of the erroneous symbol, 0..245
    output var logic [8-1:0]         o_value , // error value, polynomial basis
    output var logic                 o_fail   // the error pattern is not correctable
);
    /// Number of coded symbols, i.e. the message length minus the preamble:
    /// 250 - 4 (4.1.3, figure 4.1.3-1).
    localparam int unsigned NSYM = 246;
    /// Error correcting capability of RS(255,223).
    localparam int unsigned TCORR = 16;

    /// term_step(m) = a^(-11*m): steps L_m * W^m and O_m * W^m from degree i
    /// to degree i+1. A function rather than a constant array, as in rs_syndrome.
    function automatic logic [8-1:0] term_step(
        input var logic [6-1:0] m
    ) ;
        case (m)
            0      : return 8'h01;
            1      : return 8'h3e;
            2      : return 8'h46;
            3      : return 8'h32;
            4      : return 8'hc9;
            5      : return 8'h14;
            6      : return 8'h16;
            7      : return 8'h6a;
            8      : return 8'he6;
            9      : return 8'h82;
            10     : return 8'h97;
            11     : return 8'hbf;
            12     : return 8'h93;
            13     : return 8'h47;
            14     : return 8'h0c;
            15     : return 8'h8f;
            16     : return 8'h26;
            default: return 8'h00;
        endcase
    endfunction
    /// STEP_K = a^(-11*112): stepping the X^-112 factor of Forney's formula.
    localparam logic [8-1:0] STEP_K = 8'h1e;

    logic [17-1:0][8-1:0] lterm; // L_m * W^m
    logic [16-1:0][8-1:0] oterm; // O_m * W^m
    logic [8-1:0]         kpow ; // a^(-11*112*i)
    logic [8-1:0]         pos  ; // current degree i
    logic [7-1:0]         nroot; // number of roots of L(x) seen so far
    logic                 busy ;
    logic                 done ;
    logic                 fail ;
    logic                 bad  ; // a root with a vanishing derivative was seen
    logic                 flush; // last position tested, its correction still due

    logic         err_valid; // registered outputs, one clock behind pos
    logic [8-1:0] err_index;
    logic [8-1:0] err_value;

    logic [8-1:0] sum_lambda;
    logic [8-1:0] sum_odd   ; // W * L'(W)
    logic [8-1:0] sum_omega ;
    logic         is_root   ;
    logic [7-1:0] nroot_next;

    // The accumulator is local to the block: an always_comb that both reads
    // and writes a module level variable makes the inferred sensitivity list
    // of some simulators retrigger the block forever.
    always_comb begin
        logic [8-1:0] acc;
        acc = 8'h00;
        for (int m = 0; m < 17; m++) begin
            acc ^= lterm[m];
        end
        sum_lambda = acc;
    end

    always_comb begin
        logic [8-1:0] acc;
        acc = 8'h00;
        for (int m = 0; m < 8; m++) begin
            acc ^= lterm[2 * m + 1];
        end
        sum_odd = acc;
    end

    always_comb begin
        logic [8-1:0] acc;
        acc = 8'h00;
        for (int m = 0; m < 16; m++) begin
            acc ^= oterm[m];
        end
        sum_omega = acc;
    end

    always_comb is_root    = busy && sum_lambda == 8'h00;
    always_comb nroot_next = ((is_root) ? ( nroot + 1 ) : ( nroot ));

    always_ff @ (posedge i_clk, negedge i_rst) begin
        if (!i_rst) begin
            for (int m = 0; m < 17; m++) begin
                lterm[m] <= 8'h00;
            end
            for (int m = 0; m < 16; m++) begin
                oterm[m] <= 8'h00;
            end
            kpow      <= 8'h01;
            pos       <= 8'd0;
            nroot     <= 7'd0;
            busy      <= 1'b0;
            done      <= 1'b0;
            fail      <= 1'b0;
            bad       <= 1'b0;
            flush     <= 1'b0;
            err_valid <= 1'b0;
            err_index <= 8'd0;
            err_value <= 8'h00;
        end else begin
            done <= 1'b0;
            if (i_start && !busy) begin
                for (int m = 0; m < 17; m++) begin
                    lterm[m] <= i_lambda[m];
                end
                for (int m = 0; m < 16; m++) begin
                    oterm[m] <= i_omega[m];
                end
                kpow      <= 8'h01;
                pos       <= 8'd0;
                nroot     <= 7'd0;
                busy      <= 1'b1;
                fail      <= 1'b0;
                bad       <= 1'b0;
                flush     <= 1'b0;
                err_valid <= 1'b0;
            end else if (busy) begin
                for (int m = 0; m < 17; m++) begin
                    lterm[m] <= l6_gf256::mul(lterm[m], term_step(m));
                end
                for (int m = 0; m < 16; m++) begin
                    oterm[m] <= l6_gf256::mul(oterm[m], term_step(m));
                end
                kpow  <= l6_gf256::mul(kpow, STEP_K);
                nroot <= nroot_next;
                if (is_root && sum_odd == 8'h00) begin
                    bad <= 1'b1;
                end

                // Forney: e = O(W) / (odd terms of L(W)) * a^(-11*112*i)
                err_valid <= is_root && sum_odd != 8'h00;
                err_index <= pos;
                err_value <= l6_gf256::mul(l6_gf256::mul(sum_omega, l6_gf256::inv(sum_odd)), kpow);

                if (pos == NSYM - 1) begin
                    busy  <= 1'b0;
                    flush <= 1'b1;
                    // Every root of L(x) must fall inside the transmitted
                    // symbols, otherwise more than 16 symbols are in error.
                    fail <= nroot_next != i_degree || i_degree > TCORR || bad || is_root && sum_odd == 8'h00;
                end
                pos <= pos + 1;
            end else if (flush) begin
                flush     <= 1'b0;
                err_valid <= 1'b0;
                done      <= 1'b1;
            end
        end
    end

    always_comb o_busy  = busy || flush;
    always_comb o_done  = done;
    always_comb o_fail  = fail;
    always_comb o_valid = err_valid;
    always_comb o_index = err_index;
    always_comb o_value = err_value;
endmodule
//# sourceMappingURL=rs_chien.sv.map
