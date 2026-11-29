/*
 * Copyright (c) 2024 Your Name
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module tt_um_VRA_CPU (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (active high: 0=input, 1=output)
    input  wire       ena,      // always 1 when the design is powered, so you can ignore it
    input  wire       clk,      // clock
    input  wire       rst_n     // reset_n - low to reset
);

  localparam WORD_WIDTH=5;
  localparam ROM_WORD_WIDTH=8;

  reg started;

  wire [WORD_WIDTH-1:0] y1, y2, y3, addr_PM, addr_DM, addr_int_PM, addr_int_DM, data_int_DM;
  wire dc, dz, qc, qz;
  wire we_ROM = sel_ROM_PROG & ui_in[5]; 
  wire we_RAM = (run & started & ~WR_n & rst_n) | (sel_RAM_PROG & ui_in[5]);

  wire [ROM_WORD_WIDTH-1:0] data_o_PM;
//  wire [ROM_WORD_WIDTH-1:0] data_i_PM;
  wire [WORD_WIDTH-1:0] data_o_DM;
  wire [WORD_WIDTH-1:0] data_i_DM;

  wire [11:0] mc_flags;
  wire [WORD_WIDTH-1:0] qa, y5;
  wire [WORD_WIDTH-1:0] dv;

  wire [WORD_WIDTH-1:0] end5 = data_o_PM[WORD_WIDTH-1:0];
  wire [WORD_WIDTH-1:0] rel5 = data_o_PM[WORD_WIDTH-1:0];
  wire [WORD_WIDTH-1:0] const5 = data_o_PM[WORD_WIDTH-1:0];
  wire sel_alu = data_o_PM[7];

  wire EnA = mc_flags[11] & run;
  wire EnR = mc_flags[10] & run;
  wire EnC = mc_flags[9] & run;
  wire EnZ = mc_flags[8] & run;
  wire EnV = mc_flags[7] & run;
  wire [1:0] A = mc_flags[6:5];
  wire WR_n = mc_flags[4];
//  wire RD_n = mc_flags[3];
  wire JMP = mc_flags[2];
  wire JZ = mc_flags[1];
  wire JC = mc_flags[0];
  wire sjcz = (JZ & qz) | (JC & qc);
  wire run = ~ui_in[7] & ~ui_in[6];          // CPU Run normally
  wire sel_RAM_READ = ~ui_in[7] & ui_in[6];  // Select RAM to be read externally
  wire sel_ROM_PROG = ui_in[7] & ~ui_in[6];  // Select ROM to be written externally
  wire sel_RAM_PROG = ui_in[7] & ui_in[6];   // Select RAM to be written externally

  // All output pins must be assigned. If not used, assign to 0.
//  assign uo_out  = ui_in + uio_in;  // Example: ou_out is the sum of ui_in and uio_in
  assign uio_out = {3'b000, data_o_DM};
  assign uio_oe  = {8{sel_RAM_READ}};

  // List all unused inputs to prevent warnings
  wire _unused = &{ena, mc_flags[3], 1'b0};

  always @(negedge clk or negedge rst_n) begin
    if (!rst_n)
        started <= 1'b0;
    else if (run)
        started <= 1'b1;
  end

  memory RAM(
    .addr(addr_DM),
    .data_in(data_i_DM),
    .data_out(data_o_DM),
    .we(we_RAM),
    .clk(clk)
  );

//  memory #(.WORD_WIDTH(ROM_WORD_WIDTH)) ROM(
//    .addr(addr_PM),
//    .data_in(uio_in),
//    .data_out(data_o_PM),
//    .we(we_ROM),
//    .clk(clk)
//  );

  memory_latch #(.WORD_WIDTH(ROM_WORD_WIDTH)) ROM(
    .addr(addr_PM),
    .data_in(uio_in),
    .data_out(data_o_PM),
    .we(we_ROM),
    .clk(clk)
  );

  mcontrol MC(.opcode(data_o_PM[7:4]), .flags(mc_flags));

  mux4to1 Mux3(.a(y5), .b(data_o_DM), .c(qa), .d(const5), .s(A), .out(dv)); 
  register_nedge R_V(.D(dv), .Q(data_int_DM), .clk(clk), .en(EnV), .rst(rst_n));
  register_nedge R_A(.D(data_int_DM), .Q(qa), .clk(clk), .en(EnA), .rst(rst_n));
  register_nedge R_R(.D(data_int_DM), .Q(addr_int_DM), .clk(clk), .en(EnR), .rst(rst_n));
  register_nedge #(.N(1)) R_Z(.D(dz), .Q(qz), .clk(clk), .en(EnZ), .rst(rst_n));
  register_nedge #(.N(1)) R_C(.D(dc), .Q(qc), .clk(clk), .en(EnC), .rst(rst_n));

  alu Block_ALU (.A(data_int_DM), .B(qa), .S(sel_alu), .Y(y5), .C(dc), .Z(dz));

  // Program Counter Logic
  mux2to1 Mux1(.A(5'd1), .B(rel5), .S(JMP), .Y(y1));
  adder ADD_PC(.A(y1), .B(addr_int_PM), .Y(y2));
  mux2to1 Mux2(.A(y2), .B(end5), .S(sjcz), .Y(y3));
  register R_PC(.D(y3), .Q(addr_int_PM), .clk(clk), .en(run & started), .rst(rst_n));

  mux2to1 Mux_ROM_Addr(.A(addr_int_PM),
                       .B(ui_in[4:0]),
                       .S(sel_ROM_PROG),
                       .Y(addr_PM));
  
  mux2to1 Mux_RAM_Addr(.A(addr_int_DM),
                       .B(ui_in[4:0]),
                       .S(sel_RAM_PROG | sel_RAM_READ),
                       .Y(addr_DM));
  
  mux2to1 Mux_RAM_iData(.A(data_int_DM), 
                        .B(uio_in[4:0]),
                        .S(sel_RAM_PROG),
                        .Y(data_i_DM));

  mux16to1 #(.N(8)) Mux_DEBUG(
                              .a({3'b000, data_int_DM}),
                              .b({3'b000, addr_int_PM}),
                              .c({3'b000, data_i_DM}),
                              .d({3'b000, addr_DM}),
                              .e({3'b000, data_o_DM}),
                              .f({3'b000, qa}),
                              .g({3'b000, dv}),
                              .h({3'b000, y5}),
                              .i({4'b0000, dc, dz, qc, qz}),
                              .j({3'b000, y1}),
                              .k({3'b000, y2}),
                              .l({3'b000, y3}),
                              .m(data_o_PM),
                              .n(mc_flags[7:0]),
                              .o({4'b0000, mc_flags[11:8]}),
                              .p({3'b000, addr_int_DM}),
                              .s(ui_in[3:0]),
                              .out(uo_out)
);
endmodule

module mux16to1 #(parameter N=5)(
    input [N-1:0] a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, 
    input [3:0] s, 
    output reg [N-1:0] out); 
    
    always @ (*) begin
        case (s)
            4'b0000: out = a;
            4'b0001: out = b;
            4'b0010: out = c;
            4'b0011: out = d;
            4'b0100: out = e;
            4'b0101: out = f;
            4'b0110: out = g;
            4'b0111: out = h;
            4'b1000: out = i;
            4'b1001: out = j;
            4'b1010: out = k;
            4'b1011: out = l;
            4'b1100: out = m;
            4'b1101: out = n;
            4'b1110: out = o;
            4'b1111: out = p;
            default: out = 0;
        endcase 
    end
endmodule

module mux4to1 #(parameter N=5)(
    input [N-1:0] a, b, c, d, 
    input [1:0] s, 
    output reg [N-1:0] out); 
    
    always @ (*) begin
        case (s)
            2'b00: out = a; 
            2'b01: out = b;
            2'b10: out = c;
            2'b11: out = d;
            default: out = 0;
        endcase 
    end
endmodule

module mux2to1 #(parameter N=5)(
    input [N-1:0] A, B,
    input S,
    output wire [N-1:0] Y
);

    assign Y = S ? B : A;

endmodule

module register #(parameter N=5)(
    input [N-1:0] D,
    output reg [N-1:0] Q,
    input clk, en, rst);

    always @ (posedge clk or negedge rst)
    begin
        if (!rst) begin
            Q <= 0;
        end else if (en) begin
                Q <= D;
        end
    end
endmodule

module register_nedge #(parameter N=5)(
    input [N-1:0] D,
    output reg [N-1:0] Q,
    input clk, en, rst);

    always @ (negedge clk or negedge rst)
    begin
        if (!rst) begin
            Q <= 0;
        end else if (en) begin
                Q <= D;
        end
    end
endmodule

module adder #(parameter N=5)(
    input [N-1:0] A, B,
    output wire [N-1:0] Y);

    assign Y = A + B;
endmodule

module alu #(parameter N=5)(
    input [N-1:0] A, B,
    input S,
    output reg [N-1:0] Y,
    output reg C, 
    output wire Z);

    always @(*) begin
        if (S == 0) begin
            {C, Y} = {1'b0, A} + {1'b0, B};
        end else begin
            {C, Y} = {1'b0, A} - {1'b0, B};
        end
    end
    assign Z = (Y == 0);
endmodule

module memory #(parameter WORD_WIDTH=5, 
                parameter DEPTH=32)(
    input  [$clog2(DEPTH)-1:0] addr,
    input  [WORD_WIDTH-1:0] data_in,
    output wire [WORD_WIDTH-1:0] data_out,
    input  we,
    input clk
);
    reg [WORD_WIDTH-1:0] mem [0:DEPTH-1];

    assign data_out = mem[addr];

    always @(posedge clk) begin
        if (we)
            mem[addr] <= data_in;
    end

endmodule

module memory_latch #(
    parameter WORD_WIDTH = 5,
    parameter DEPTH = 32
)(
    input wire [$clog2(DEPTH)-1:0] addr,
    input wire [WORD_WIDTH-1:0] data_in,
    output wire [WORD_WIDTH-1:0] data_out,
    input wire we,
    input wire clk
);

    localparam ADDR_WIDTH = $clog2(DEPTH);

    reg [WORD_WIDTH-1:0] mem [0:DEPTH-1];

    wire [DEPTH-1:0] selected;
    wire [DEPTH-1:0] write_gate;

    genvar i;

    generate
        for (i = 0; i < DEPTH; i = i + 1)
        begin : words

            localparam [ADDR_WIDTH-1:0] WORD_ADDR = i;

            assign selected[i] = (addr == WORD_ADDR);

            assign write_gate[i] =
                selected[i] & we & clk;

            // Intentional level-sensitive storage latch
            /* verilator lint_off LATCH */
            always @(*) begin
                if (write_gate[i])
                    mem[i] = data_in;
            end
            /* verilator lint_on LATCH */

        end
    endgenerate

    reg [WORD_WIDTH-1:0] read_data;
    integer j;

    always @(*) begin
        read_data = {WORD_WIDTH{1'b0}};

        for (j = 0; j < DEPTH; j = j + 1) begin
            read_data = read_data |
                (mem[j] & {WORD_WIDTH{selected[j]}});
        end
    end

    assign data_out = read_data;

endmodule

module mcontrol(
    input [3:0] opcode,
    output reg [11:0] flags
);
    always @(*) begin
        casez (opcode)
            4'b000?: flags = 12'h0F8; // MOV V, const5
            4'b0010: flags = 12'h418; // MOV R, V
            4'b0011: flags = 12'h0D8; // MOV V, A
            4'b0100: flags = 12'h818; // MOV A, V
            4'b0101: flags = 12'h0B0; // MOV V, @R
            4'b0110: flags = 12'h008; // MOV @R, V
            4'b0111: flags = 12'h398; // ADD V, A
            4'b1000: flags = 12'h398; // SUB V, A
            4'b1001: flags = 12'h018; // NOP
            4'b101?: flags = 12'h019; // JC end5
            4'b110?: flags = 12'h01A; // JZ end5
            4'b111?: flags = 12'h01C; // JMP rel5
            default: flags = 12'h018; // NOP
        endcase
    end
endmodule
