// Slave status registers.
// 8 x 32-bit registers, read combinationally (no delay) by busv2 when the master
// reads an address in the status range (addresses 0 .. 7).
//
// To change what the master reads back, edit the hard-coded values below.
// They are plain constants (not an initial block), so synthesis builds them
// as logic rather than trying to infer a RAM.

module status_registers (
    input  logic [2:0]  addr,   // register index 0..7
    output logic [31:0] rdata   // value of that register
);

    logic [31:0] regs [0:7];

    // ----------------------------------------------
    //  Hard-coded register values (edit these)
    // ----------------------------------------------
    assign regs[0] = 32'hB502_0001;   // e.g. device ID / version
    assign regs[1] = 32'h0000_0000;
    assign regs[2] = 32'h0000_0000;
    assign regs[3] = 32'h1234_5678;   // used by global_tb, read_tb and mock_master_tb
    assign regs[4] = 32'h0000_0000;
    assign regs[5] = 32'h0000_0000;
    assign regs[6] = 32'h0000_0000;
    assign regs[7] = 32'hFFFF_FFFF;

    assign rdata = regs[addr];

endmodule
