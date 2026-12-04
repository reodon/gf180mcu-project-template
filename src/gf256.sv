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

    /// Multiplicative inverse, inv(0) is 0.
    ///
    /// A table rather than a^-1 = a^254 = a^2 * a^4 * ... * a^128: that chain
    /// of 13 multiplications was the longest path of the chip and missed the
    /// 40 ns clock (rs_chien, Forney). The entries are a^254 for every a,
    /// produced and checked against the multiplication above by a script.
    function automatic logic [8-1:0] inv(
        input var logic [8-1:0] a
    ) ;
        case (a)
            8'h00  : return 8'h00;
            8'h01  : return 8'h01;
            8'h02  : return 8'hc3;
            8'h03  : return 8'h82;
            8'h04  : return 8'ha2;
            8'h05  : return 8'h7e;
            8'h06  : return 8'h41;
            8'h07  : return 8'h5a;
            8'h08  : return 8'h51;
            8'h09  : return 8'h36;
            8'h0a  : return 8'h3f;
            8'h0b  : return 8'hac;
            8'h0c  : return 8'he3;
            8'h0d  : return 8'h68;
            8'h0e  : return 8'h2d;
            8'h0f  : return 8'h2a;
            8'h10  : return 8'heb;
            8'h11  : return 8'h9b;
            8'h12  : return 8'h1b;
            8'h13  : return 8'h35;
            8'h14  : return 8'hdc;
            8'h15  : return 8'h1e;
            8'h16  : return 8'h56;
            8'h17  : return 8'ha5;
            8'h18  : return 8'hb2;
            8'h19  : return 8'h74;
            8'h1a  : return 8'h34;
            8'h1b  : return 8'h12;
            8'h1c  : return 8'hd5;
            8'h1d  : return 8'h64;
            8'h1e  : return 8'h15;
            8'h1f  : return 8'hdd;
            8'h20  : return 8'hb6;
            8'h21  : return 8'h4b;
            8'h22  : return 8'h8e;
            8'h23  : return 8'hfb;
            8'h24  : return 8'hce;
            8'h25  : return 8'he9;
            8'h26  : return 8'hd9;
            8'h27  : return 8'ha1;
            8'h28  : return 8'h6e;
            8'h29  : return 8'hdb;
            8'h2a  : return 8'h0f;
            8'h2b  : return 8'h2c;
            8'h2c  : return 8'h2b;
            8'h2d  : return 8'h0e;
            8'h2e  : return 8'h91;
            8'h2f  : return 8'hf1;
            8'h30  : return 8'h59;
            8'h31  : return 8'hd7;
            8'h32  : return 8'h3a;
            8'h33  : return 8'hf4;
            8'h34  : return 8'h1a;
            8'h35  : return 8'h13;
            8'h36  : return 8'h09;
            8'h37  : return 8'h50;
            8'h38  : return 8'ha9;
            8'h39  : return 8'h63;
            8'h3a  : return 8'h32;
            8'h3b  : return 8'hf5;
            8'h3c  : return 8'hc9;
            8'h3d  : return 8'hcc;
            8'h3e  : return 8'had;
            8'h3f  : return 8'h0a;
            8'h40  : return 8'h5b;
            8'h41  : return 8'h06;
            8'h42  : return 8'he6;
            8'h43  : return 8'hf7;
            8'h44  : return 8'h47;
            8'h45  : return 8'hbf;
            8'h46  : return 8'hbe;
            8'h47  : return 8'h44;
            8'h48  : return 8'h67;
            8'h49  : return 8'h7b;
            8'h4a  : return 8'hb7;
            8'h4b  : return 8'h21;
            8'h4c  : return 8'haf;
            8'h4d  : return 8'h53;
            8'h4e  : return 8'h93;
            8'h4f  : return 8'hff;
            8'h50  : return 8'h37;
            8'h51  : return 8'h08;
            8'h52  : return 8'hae;
            8'h53  : return 8'h4d;
            8'h54  : return 8'hc4;
            8'h55  : return 8'hd1;
            8'h56  : return 8'h16;
            8'h57  : return 8'ha4;
            8'h58  : return 8'hd6;
            8'h59  : return 8'h30;
            8'h5a  : return 8'h07;
            8'h5b  : return 8'h40;
            8'h5c  : return 8'h8b;
            8'h5d  : return 8'h9d;
            8'h5e  : return 8'hbb;
            8'h5f  : return 8'h8c;
            8'h60  : return 8'hef;
            8'h61  : return 8'h81;
            8'h62  : return 8'ha8;
            8'h63  : return 8'h39;
            8'h64  : return 8'h1d;
            8'h65  : return 8'hd4;
            8'h66  : return 8'h7a;
            8'h67  : return 8'h48;
            8'h68  : return 8'h0d;
            8'h69  : return 8'he2;
            8'h6a  : return 8'hca;
            8'h6b  : return 8'hb0;
            8'h6c  : return 8'hc7;
            8'h6d  : return 8'hde;
            8'h6e  : return 8'h28;
            8'h6f  : return 8'hda;
            8'h70  : return 8'h97;
            8'h71  : return 8'hd2;
            8'h72  : return 8'hf2;
            8'h73  : return 8'h84;
            8'h74  : return 8'h19;
            8'h75  : return 8'hb3;
            8'h76  : return 8'hb9;
            8'h77  : return 8'h87;
            8'h78  : return 8'ha7;
            8'h79  : return 8'he4;
            8'h7a  : return 8'h66;
            8'h7b  : return 8'h49;
            8'h7c  : return 8'h95;
            8'h7d  : return 8'h99;
            8'h7e  : return 8'h05;
            8'h7f  : return 8'ha3;
            8'h80  : return 8'hee;
            8'h81  : return 8'h61;
            8'h82  : return 8'h03;
            8'h83  : return 8'hc2;
            8'h84  : return 8'h73;
            8'h85  : return 8'hf3;
            8'h86  : return 8'hb8;
            8'h87  : return 8'h77;
            8'h88  : return 8'he0;
            8'h89  : return 8'hf8;
            8'h8a  : return 8'h9c;
            8'h8b  : return 8'h5c;
            8'h8c  : return 8'h5f;
            8'h8d  : return 8'hba;
            8'h8e  : return 8'h22;
            8'h8f  : return 8'hfa;
            8'h90  : return 8'hf0;
            8'h91  : return 8'h2e;
            8'h92  : return 8'hfe;
            8'h93  : return 8'h4e;
            8'h94  : return 8'h98;
            8'h95  : return 8'h7c;
            8'h96  : return 8'hd3;
            8'h97  : return 8'h70;
            8'h98  : return 8'h94;
            8'h99  : return 8'h7d;
            8'h9a  : return 8'hea;
            8'h9b  : return 8'h11;
            8'h9c  : return 8'h8a;
            8'h9d  : return 8'h5d;
            8'h9e  : return 8'hbc;
            8'h9f  : return 8'hec;
            8'ha0  : return 8'hd8;
            8'ha1  : return 8'h27;
            8'ha2  : return 8'h04;
            8'ha3  : return 8'h7f;
            8'ha4  : return 8'h57;
            8'ha5  : return 8'h17;
            8'ha6  : return 8'he5;
            8'ha7  : return 8'h78;
            8'ha8  : return 8'h62;
            8'ha9  : return 8'h38;
            8'haa  : return 8'hab;
            8'hab  : return 8'haa;
            8'hac  : return 8'h0b;
            8'had  : return 8'h3e;
            8'hae  : return 8'h52;
            8'haf  : return 8'h4c;
            8'hb0  : return 8'h6b;
            8'hb1  : return 8'hcb;
            8'hb2  : return 8'h18;
            8'hb3  : return 8'h75;
            8'hb4  : return 8'hc0;
            8'hb5  : return 8'hfd;
            8'hb6  : return 8'h20;
            8'hb7  : return 8'h4a;
            8'hb8  : return 8'h86;
            8'hb9  : return 8'h76;
            8'hba  : return 8'h8d;
            8'hbb  : return 8'h5e;
            8'hbc  : return 8'h9e;
            8'hbd  : return 8'hed;
            8'hbe  : return 8'h46;
            8'hbf  : return 8'h45;
            8'hc0  : return 8'hb4;
            8'hc1  : return 8'hfc;
            8'hc2  : return 8'h83;
            8'hc3  : return 8'h02;
            8'hc4  : return 8'h54;
            8'hc5  : return 8'hd0;
            8'hc6  : return 8'hdf;
            8'hc7  : return 8'h6c;
            8'hc8  : return 8'hcd;
            8'hc9  : return 8'h3c;
            8'hca  : return 8'h6a;
            8'hcb  : return 8'hb1;
            8'hcc  : return 8'h3d;
            8'hcd  : return 8'hc8;
            8'hce  : return 8'h24;
            8'hcf  : return 8'he8;
            8'hd0  : return 8'hc5;
            8'hd1  : return 8'h55;
            8'hd2  : return 8'h71;
            8'hd3  : return 8'h96;
            8'hd4  : return 8'h65;
            8'hd5  : return 8'h1c;
            8'hd6  : return 8'h58;
            8'hd7  : return 8'h31;
            8'hd8  : return 8'ha0;
            8'hd9  : return 8'h26;
            8'hda  : return 8'h6f;
            8'hdb  : return 8'h29;
            8'hdc  : return 8'h14;
            8'hdd  : return 8'h1f;
            8'hde  : return 8'h6d;
            8'hdf  : return 8'hc6;
            8'he0  : return 8'h88;
            8'he1  : return 8'hf9;
            8'he2  : return 8'h69;
            8'he3  : return 8'h0c;
            8'he4  : return 8'h79;
            8'he5  : return 8'ha6;
            8'he6  : return 8'h42;
            8'he7  : return 8'hf6;
            8'he8  : return 8'hcf;
            8'he9  : return 8'h25;
            8'hea  : return 8'h9a;
            8'heb  : return 8'h10;
            8'hec  : return 8'h9f;
            8'hed  : return 8'hbd;
            8'hee  : return 8'h80;
            8'hef  : return 8'h60;
            8'hf0  : return 8'h90;
            8'hf1  : return 8'h2f;
            8'hf2  : return 8'h72;
            8'hf3  : return 8'h85;
            8'hf4  : return 8'h33;
            8'hf5  : return 8'h3b;
            8'hf6  : return 8'he7;
            8'hf7  : return 8'h43;
            8'hf8  : return 8'h89;
            8'hf9  : return 8'he1;
            8'hfa  : return 8'h8f;
            8'hfb  : return 8'h23;
            8'hfc  : return 8'hc1;
            8'hfd  : return 8'hb5;
            8'hfe  : return 8'h92;
            8'hff  : return 8'h4f;
            default: return 8'h00;
        endcase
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
