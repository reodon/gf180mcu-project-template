/// Syndrome computation for the shortened RS(255,223) code of IS-QZSS-L6-008.
///
/// 4.1.3 (4) "Decoding": the received polynomial built from the 5th .. 250th
/// symbol of the message is
///
///     S(x) = A'5 x^245 + A'6 x^244 + ... + A'249 x + A'250      (eq. 4.1.3-13)
///
/// and the 32 syndromes are S(a^(11j)) for j = 112..143, the roots of the code
/// generator polynomial g(x) (eq. 4.1.3-10). All syndromes are zero when the
/// message carries no error.
///
/// The symbols arrive most-significant degree first, so each syndrome is
/// evaluated by Horner's rule, one symbol per clock:
///
///     acc <- acc * a^(11j) + A'i
///
/// Symbols must be presented in the polynomial basis (see gf256::dual_to_poly).
module l6_rs_syndrome (
    input  var logic                 i_clk  ,
    input  var logic                 i_rst  ,
    input  var logic                 i_clear, // restart the evaluation
    input  var logic                 i_valid, // one symbol of S(x), highest degree first
    input  var logic [8-1:0]         i_data ,
    output var logic [32-1:0][8-1:0] o_synd , // S(a^(11*112)) .. S(a^(11*143))
    output var logic                 o_zero  // all syndromes are zero
);
    /// The k-th root of g(x): root(k) = a^(11 * (112 + k))  (eq. 4.1.3-10).
    /// Written as a function rather than a constant array so that the emitted
    /// SystemVerilog stays inside what every simulator accepts.
    function automatic logic [8-1:0] root(
        input var logic [6-1:0] k
    ) ;
        case (k)
            0      : return 8'h15;
            1      : return 8'h64;
            2      : return 8'h8c;
            3      : return 8'h7c;
            4      : return 8'h02;
            5      : return 8'hdd;
            6      : return 8'hfb;
            7      : return 8'h74;
            8      : return 8'h78;
            9      : return 8'h3f;
            10     : return 8'hac;
            11     : return 8'h13;
            12     : return 8'h84;
            13     : return 8'h06;
            14     : return 8'he0;
            15     : return 8'h8a;
            16     : return 8'h9c;
            17     : return 8'h88;
            18     : return 8'h41;
            19     : return 8'h73;
            20     : return 8'h35;
            21     : return 8'h0b;
            22     : return 8'h0a;
            23     : return 8'ha7;
            24     : return 8'h19;
            25     : return 8'h23;
            26     : return 8'h1f;
            27     : return 8'hc3;
            28     : return 8'h95;
            29     : return 8'h5f;
            30     : return 8'h1d;
            31     : return 8'h1e;
            default: return 8'h00;
        endcase
    endfunction

    logic [32-1:0][8-1:0] synd;

    always_ff @ (posedge i_clk, negedge i_rst) begin
        if (!i_rst) begin
            for (int k = 0; k < 32; k++) begin
                synd[k] <= 8'h00;
            end
        end else if (i_clear) begin
            for (int k = 0; k < 32; k++) begin
                synd[k] <= 8'h00;
            end
        end else if (i_valid) begin
            for (int k = 0; k < 32; k++) begin
                synd[k] <= l6_gf256::mul(synd[k], root(k)) ^ i_data;
            end
        end
    end

    // The accumulator is local to the block: an always_comb that both reads
    // and writes a module level variable makes the inferred sensitivity list
    // of some simulators retrigger the block forever.
    always_comb begin
        logic [8-1:0] ored;
        ored = 8'h00;
        for (int k = 0; k < 32; k++) begin
            ored |= synd[k];
        end
        o_zero = ored == 8'h00;
    end

    always_comb o_synd = synd;

endmodule
//# sourceMappingURL=rs_syndrome.sv.map
