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

  // All output pins must be assigned. If not used, assign to 0.
  assign uo_out  = ui_in + uio_in;  // Example: ou_out is the sum of ui_in and uio_in
  assign uio_out = 0;
  assign uio_oe  = 0;

  // List all unused inputs to prevent warnings
  wire _unused = &{ena, clk, rst_n, 1'b0};

  wire [5:0] y1, y2, y3, addr_PM, addr_DM, addr_int_PM;
  wire dc, dz, qc, qz;
  reg we_ROM;
  wire [8:0] data_o_PM;
  wire [8:0] data_i_PM;
  wire [5:0] data_o_DM;
  wire [5:0] data_i_DM;
  wire [5:0] end6, rel6, const6;

  wire [11:0] mc_flags;
  wire [5:0] qa,qv,y5;
  wire [5:0] dv;

  assign end6 = data_o_PM[5:0];
  assign rel6 = data_o_PM[5:0];
  assign const6 = data_o_PM[5:0];
  assign sel_alu = data_o_PM[8];

  assign EnA = mc_flags[11];
  assign EnR = mc_flags[10];
  assign EnC = mc_flags[9];
  assign EnZ = mc_flags[8];
  assign EnV = mc_flags[7];
//  assign A[1:0] = mc_flags[6:5];
  assign WR_n = mc_flags[4];
  assign RD_n = mc_flags[3];
  assign JMP = mc_flags[2];
  assign JZ = mc_flags[1];
  assign JC = mc_flags[0];
  assign sjcz = (JZ & qz) | (JC & qc);

  memory RAM(.addr(addr_DM), .data_in(data_i_DM), .data_out(data_o_DM), .we(WR_n));
  memory #(.WORD_WIDTH(9)) ROM(.addr(addr_PM), .data_in(data_i_PM), .data_out(data_o_PM), .we(we_ROM));

  mcontrol MC(.opcode(data_o_PM[8:5]), .flags(mc_flags));

  mux4to1 Mux3(.a(y5), .b(data_o_DM), .c(qa), .d(const6), .s(mc_flags[6:5]), .out(dv)); 
  register_nedge R_V(.D(dv), .Q(data_i_DM), .clk(clk), .en(EnV), .rst(reset));
  register_nedge R_A(.D(data_i_DM), .Q(qa), .clk(clk), .en(EnA), .rst(reset));
  register_nedge R_R(.D(data_i_DM), .Q(addr_DM), .clk(clk), .en(EnR), .rst(reset));
  register_nedge #(.N(1)) R_Z(.D(dz), .Q(qz), .clk(clk), .en(EnZ), .rst(reset));
  register_nedge #(.N(1)) R_C(.D(dc), .Q(qc), .clk(clk), .en(EnC), .rst(reset));

  alu Block_ALU (.A(data_i_DM), .B(qa), .S(A), .Y(y5), .C(dc), .Z(dz));

  // Program Counter Logic
  mux2to1 Mux1(.A(6'd1), .B(rel6), .S(jmp), .Y(y1));
  adder ADD_PC(.A(y1), .B(addr_int_PM), .Y(y2));
  mux2to1 Mux2(.A(y2), .B(end6), .S(sjcz), .Y(y3));
  register R_PC(.D(y3), .Q(addr_int_PM), .clk(clk), .en(1'b1), .rst(reset));

  mux2to1 MuxI(.A(addr_int_PM), .B(di[5:0]), .S(di[7:6]), .Y(addr_PM));
    
endmodule


module mux4to1 #(parameter N=6)(
    input [N-1:0] a, b, c, d, 
    input [1:0] s, 
    output reg [N-1:0] out); 
    
    always @ (*) begin
        case (s)
            2'b00: out = a; 
            2'b01: out = b;
            2'b10: out = c;
            2'b11: out = d;
        endcase 
    end
endmodule

module mux2to1 #(parameter N=6)(
    input [N-1:0] A, B, 
    input S, 
    output reg [N-1:0] Y); 
    
    always @ (*) begin
        case (S)
            1'b0: Y = A; 
            1'b1: Y = B;
        endcase 
    end
endmodule

module register #(parameter N=6)(
    input [N-1:0] D,
    output reg [N-1:0] Q,
    input clk, en, rst);

    always @ (posedge clk or posedge rst)
    begin
        if (rst == 1) begin
            Q <= 0;
        end else if (en == 1) begin
                Q <= D;
        end
    end
endmodule

module register_nedge #(parameter N=6)(
    input [N-1:0] D,
    output reg [N-1:0] Q,
    input clk, en, rst);

    always @ (negedge clk or posedge rst)
    begin
        if (rst == 1) begin
            Q <= 0;
        end else if (en == 1) begin
                Q <= D;
        end
    end
endmodule

module adder #(parameter N=6)(
    input [N-1:0] A, B,
    output reg [N-1:0] Y);

    assign Y = A + B;
endmodule

module alu #(parameter N=6)(
    input [N-1:0] A, B,
    input S,
    output reg [N-1:0] Y,
    output reg C, Z);

    always @(*) begin
        if (S == 1) begin
            {C, Y} = A + B;
        end else begin
            {C, Y} = A - B;
        end
    end
    assign Z = (Y == 0);
endmodule

module memory #(parameter WORD_WIDTH=6, 
                parameter DEPTH=64)(
    input  [$clog2(DEPTH)-1:0] addr,
    input  [WORD_WIDTH-1:0] data_in,
    input        we,
    output reg [WORD_WIDTH-1:0] data_out
);
    reg [WORD_WIDTH-1:0] mem [0:DEPTH-1];

    always @(*) begin
        if (!we)
            data_out = mem[addr];
    end

    always @(posedge we) begin
        if (we)
            mem[addr] <= data_in;
    end
endmodule

module mcontrol(
    input [3:0] opcode,
    output reg [11:0] flags
);
    always @(*) begin
        casez (opcode)
            4'b000?: flags = 12'h0F8; // MOV V, const6
            4'b0010: flags = 12'h418; // MOV R, V
            4'b0011: flags = 12'h0D8; // MOV V, A
            4'b0100: flags = 12'h818; // MOV A, V
            4'b0101: flags = 12'h0B0; // MOV V, @R
            4'b0110: flags = 12'h008; // MOV @R, V
            4'b0111: flags = 12'h398; // ADD V, A
            4'b1000: flags = 12'h398; // SUB V, A
            4'b1001: flags = 12'h018; // NOP
            4'b101?: flags = 12'h019; // JC end6
            4'b110?: flags = 12'h01A; // JZ end6
            4'b111?: flags = 12'h01C; // JMP rel6
        endcase
    end
endmodule

