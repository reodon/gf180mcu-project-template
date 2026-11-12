/// Key-equation solver for the QZSS L6 Reed-Solomon decoder.
///
/// With E the set of error positions, X_l = a^(11*i_l) the error locator of the
/// symbol at degree i_l and e_l its value, the syndromes produced by
/// `rs_syndrome` are
///
///     S[k] = sum_l e_l * X_l^(112+k) = sum_l Y_l * X_l^k,  Y_l = e_l * X_l^112
///
/// for k = 0..31. This module runs the inversionless Berlekamp-Massey
/// recursion over those 32 syndromes to obtain the error locator polynomial
///
///     L(x) = prod_l (1 - X_l * x)
///
/// (up to a non-zero scale factor, which cancels in the Forney formula), and
/// then the error evaluator polynomial
///
///     O(x) = S(x) * L(x) mod x^32
///
/// Only the low 16 coefficients of O(x) are kept: deg(O) < deg(L) <= 16 for any
/// correctable error pattern.
///
/// Timing: 32 clocks for the Berlekamp-Massey recursion followed by 16 clocks
/// for O(x), both sharing the same 17-term multiply-accumulate.
module l6_rs_bm (
    input  var logic                 i_clk   ,
    input  var logic                 i_rst   ,
    input  var logic                 i_start ,
    input  var logic [32-1:0][8-1:0] i_synd  ,
    output var logic                 o_busy  ,
    output var logic                 o_done  , // one clock pulse when the result is ready
    output var logic [17-1:0][8-1:0] o_lambda, // L(x), coefficient 0 first
    output var logic [16-1:0][8-1:0] o_omega , // O(x), coefficient 0 first
    output var logic [7-1:0]         o_degree // deg L(x), i.e. the number of errors
);
    localparam int unsigned NSYND = 32;
    localparam int unsigned NCOEF = 17;

    logic [NCOEF-1:0][8-1:0] lambda;
    logic [NCOEF-1:0][8-1:0] bpoly ; // scratch polynomial B(x) of the recursion
    logic [16-1:0][8-1:0]    omega ;
    logic [8-1:0]            gamma ; // previous non-zero discrepancy
    logic [7-1:0]            degree;
    logic [7-1:0]            cnt   ; // 0..31: Berlekamp-Massey, 32..47: O(x)
    logic                    busy  ;
    logic                    done  ;

    // Both phases need the same convolution term. In the Berlekamp-Massey
    // phase it is the discrepancy d_r = sum_j L_j * S[r-j]; in the O(x) phase
    // it is the coefficient O_i = sum_j L_j * S[i-j].
    logic [7-1:0] index;
    logic [8-1:0] conv ;

    always_comb begin
        if (cnt < NSYND) begin
            index = cnt;
        end else begin
            index = cnt - NSYND;
        end
    end

    // The accumulator is local to the block: an always_comb that both reads
    // and writes a module level variable makes the inferred sensitivity list
    // of some simulators retrigger the block forever.
    always_comb begin
        logic [8-1:0] acc;
        acc = 8'h00;
        for (int j = 0; j < NCOEF; j++) begin
            if (j <= index) begin
                acc ^= l6_gf256::mul(lambda[j], i_synd[index - j]);
            end
        end
        conv = acc;
    end

    always_ff @ (posedge i_clk, negedge i_rst) begin
        if (!i_rst) begin
            for (int j = 0; j < NCOEF; j++) begin
                lambda[j] <= 8'h00;
                bpoly[j]  <= 8'h00;
            end
            for (int j = 0; j < 16; j++) begin
                omega[j] <= 8'h00;
            end
            gamma  <= 8'h01;
            degree <= 7'd0;
            cnt    <= 7'd0;
            busy   <= 1'b0;
            done   <= 1'b0;
        end else begin
            done <= 1'b0;
            if (i_start && !busy) begin
                for (int j = 0; j < NCOEF; j++) begin
                    lambda[j] <= 8'h00;
                    bpoly[j]  <= 8'h00;
                end
                for (int j = 0; j < 16; j++) begin
                    omega[j] <= 8'h00;
                end
                lambda[0] <= 8'h01;
                bpoly[0]  <= 8'h01;
                gamma     <= 8'h01;
                degree    <= 7'd0;
                cnt       <= 7'd0;
                busy      <= 1'b1;
            end else if (busy) begin
                if (cnt < NSYND) begin
                    // L(x) <- gamma * L(x) + d * x * B(x)
                    for (int j = 0; j < NCOEF; j++) begin
                        if (j == 0) begin
                            lambda[j] <= l6_gf256::mul(gamma, lambda[j]);
                        end else begin
                            lambda[j] <= l6_gf256::mul(gamma, lambda[j]) ^ l6_gf256::mul(conv, bpoly[j - 1]);
                        end
                    end
                    if (conv != 8'h00 && degree + degree <= cnt) begin
                        // B(x) <- L(x) (the value before this update)
                        for (int j = 0; j < NCOEF; j++) begin
                            bpoly[j] <= lambda[j];
                        end
                        gamma  <= conv;
                        degree <= cnt + 1 - degree;
                    end else begin
                        // B(x) <- x * B(x)
                        for (int j = 0; j < NCOEF; j++) begin
                            if (j == 0) begin
                                bpoly[j] <= 8'h00;
                            end else begin
                                bpoly[j] <= bpoly[j - 1];
                            end
                        end
                    end
                end else begin
                    omega[index[3:0]] <= conv;
                    if (cnt == 7'd47) begin
                        busy <= 1'b0;
                        done <= 1'b1;
                    end
                end
                cnt <= cnt + 1;
            end
        end
    end

    always_comb o_busy   = busy;
    always_comb o_done   = done;
    always_comb o_lambda = lambda;
    always_comb o_omega  = omega;

    always_comb o_degree = degree;
endmodule
//# sourceMappingURL=rs_bm.sv.map
