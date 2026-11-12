/// GF(2^8) arithmetic for the QZSS L6 Reed-Solomon code.
///
/// IS-QZSS-L6-008, 4.1.3.1.1 (1) "Construct Galois Field GF(2^8)":
/// the field is built from the primitive polynomial
///
///     F(x) = x^8 + x^7 + x^2 + x + 1
///
/// so that, with `a` a root of F(x) = 0, a^8 = a^7 + a^2 + a + 1 (eq. 4.1.3-1).
/// A field element is carried as the coefficient vector (u7 .. u0) over the
/// polynomial basis {a^7, a^6, ... , a^1, a^0}; u7 is the MSB of the byte.
///
/// Addition in the field is the bitwise XOR of the coefficient vectors
/// (eq. 4.1.3-6).
package l6_gf256;
    /// F(x) with the x^8 term dropped, i.e. the value folded back in when a
    /// multiplication overflows out of a^7: a^8 = a^7 + a^2 + a + 1 = 8'h87.
    localparam logic [8-1:0] REDUCE = 8'h87;

    /// Multiplication over GF(2^8): shift-and-add with reduction by F(x).
    function automatic logic [8-1:0] mul(
        input var logic [8-1:0] a,
        input var logic [8-1:0] b
    ) ;
        logic [8-1:0] acc;
        logic [8-1:0] tmp;

        acc = 8'h00;
        tmp = a;
        for (int i = 0; i < 8; i++) begin
            if (b[i]) begin
                acc ^= tmp;
            end
            if (tmp[7]) begin
                tmp = tmp << 1 ^ REDUCE;
            end else begin
                tmp = tmp << 1;
            end
        end
        return acc;
    endfunction

    /// Multiplicative inverse. The multiplicative group has order 255, hence
    /// a^-1 = a^254 = a^2 * a^4 * a^8 * ... * a^128. inv(0) is 0.
    function automatic logic [8-1:0] inv(
        input var logic [8-1:0] a
    ) ;
        logic [8-1:0] pow;
        logic [8-1:0] acc;

        pow = mul(a, a); // a^2
        acc = pow;
        for (int i = 0; i < 6; i++) begin
            pow = mul(pow, pow); // a^4, a^8, ... , a^128
            acc = mul(acc, pow);
        end
        return acc;
    endfunction

    /// Dual basis -> polynomial basis.
    ///
    /// IS-QZSS-L6-008, 4.1.3.1.1 (2) "Change of Basis": the symbols carried on
    /// the air are the coefficients (z0 .. z7) over the second basis
    ///
    ///     l0..l7 = a^125, a^88, a^226, a^163, a^46, a^184, a^67, a^242
    ///
    /// z0 is the first bit transmitted, i.e. the MSB of the symbol. The
    /// constants below are l0..l7 expressed over the polynomial basis and are
    /// exactly the rows of matrix 4.1.3-9.
    function automatic logic [8-1:0] dual_to_poly(
        input var logic [8-1:0] z
    ) ;
        logic [8-1:0] acc;

        acc = 8'h00;
        if (z[7]) begin
            acc ^= 8'hc5; // z0 * l0 = a^125
        end
        if (z[6]) begin
            acc ^= 8'h42; // z1 * l1 = a^88
        end
        if (z[5]) begin
            acc ^= 8'h2e; // z2 * l2 = a^226
        end
        if (z[4]) begin
            acc ^= 8'hfd; // z3 * l3 = a^163
        end
        if (z[3]) begin
            acc ^= 8'hf0; // z4 * l4 = a^46
        end
        if (z[2]) begin
            acc ^= 8'h79; // z5 * l5 = a^184
        end
        if (z[1]) begin
            acc ^= 8'hac; // z6 * l6 = a^67
        end
        if (z[0]) begin
            acc ^= 8'hcc; // z7 * l7 = a^242
        end
        return acc;
    endfunction

    /// Polynomial basis -> dual basis, the inverse of `dual_to_poly`.
    /// The constants are the rows of matrix 4.1.3-8, MSB = z0.
    function automatic logic [8-1:0] poly_to_dual(
        input var logic [8-1:0] u
    ) ;
        logic [8-1:0] acc;

        acc = 8'h00;
        if (u[7]) begin
            acc ^= 8'h8d;
        end
        if (u[6]) begin
            acc ^= 8'hef;
        end
        if (u[5]) begin
            acc ^= 8'hec;
        end
        if (u[4]) begin
            acc ^= 8'h86;
        end
        if (u[3]) begin
            acc ^= 8'hfa;
        end
        if (u[2]) begin
            acc ^= 8'h99;
        end
        if (u[1]) begin
            acc ^= 8'haf;
        end
        if (u[0]) begin
            acc ^= 8'h7b;
        end
        return acc;
    endfunction
endpackage
//# sourceMappingURL=gf256.sv.map
