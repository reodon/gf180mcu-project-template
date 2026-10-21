// SPDX-FileCopyrightText: © 2025 XXX Authors
// SPDX-License-Identifier: Apache-2.0

`default_nettype none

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
    
    // Disable pull-up and pull-down for input
    assign input_pu = '0;
    assign input_pd = '0;

    // Set the bidir as output
    assign bidir_oe = '1;
    assign bidir_cs = '0;
    assign bidir_sl = '0;
    assign bidir_ie = ~bidir_oe;
    assign bidir_pu = '0;
    assign bidir_pd = '0;
    
    // SPI slave receiving the L6 message (prd-mpe/prd.pdf, table 1-1):
    //   input_PAD[0]  in_clk     SCLK
    //   input_PAD[1]  in_enable  1 = enabled, so CS_N = ~in_enable
    //   input_PAD[2]  in_data    MOSI
    // and its outputs on the bidir pads:
    //   bidir_PAD[0]  o_busy
    //   bidir_PAD[1]  o_valid
    //   bidir_PAD[2]  o_abort
    //   bidir_PAD[NUM_BIDIR_PADS-1:3]  the upper bits of o_data, i.e. the
    //                 first bits of the frame (o_data is a shift register
    //                 towards the MSB, so all of it is kept)
    localparam SPI_WIDTH = 2000;
    localparam NUM_DATA  = NUM_BIDIR_PADS - 3;

    logic                 spi_busy;
    logic                 spi_valid;
    logic [SPI_WIDTH-1:0] spi_data;
    logic                 spi_abort;

    logic _unused;
    assign _unused = &{bidir_in, input_in[NUM_INPUT_PADS-1:3], spi_data[SPI_WIDTH-NUM_DATA-1:0]};

    l6_spi_slave #(
        .WIDTH (SPI_WIDTH)
    ) i_spi_slave (
        .i_clk   (clk),
        .i_rst   (rst_n),     // active low

        .i_sclk  (input_in[0]),
        .i_cs_n  (~input_in[1]),
        .i_mosi  (input_in[2]),

        .o_busy  (spi_busy),
        .o_valid (spi_valid),
        .o_data  (spi_data),
        .o_abort (spi_abort)
    );

    logic [NUM_BIDIR_PADS-1:0] spi_out;
    assign spi_out = {spi_data[SPI_WIDTH-1 -: NUM_DATA], spi_abort, spi_valid, spi_busy};

    logic [7:0] sram_0_out;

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

    assign bidir_out = spi_out ^ {24'd0, sram_0_out, sram_1_out};

endmodule

`default_nettype wire
