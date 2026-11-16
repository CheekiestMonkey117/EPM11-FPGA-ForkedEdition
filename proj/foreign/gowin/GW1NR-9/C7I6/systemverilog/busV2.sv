`timescale 1ns/1ps

// Alternative as a FSM



module busv2 (
    input m_clk,
    input s_clk,
    input s_valid,

    inout ms_io,
    inout [15:0] data

);

// internal signals
logic  m_request = 1'b0;            // m_clk synchronised into the s_clk domain
wire  ms_io_sync;           // ms_io synchronised into the s_clk domain
logic s_ack       = 1'b0;    // value the slave drives onto ms_io
logic ms_io_wren = 1'b0;    // slave output enable for ms_io (starts released)
logic m_ack = 1'b0; // Assumed from Master
logic handshake_en = 1'b1;
wire m_req_wire;
logic crc_store = 1'b0;
logic data_wr_en = 1'b0; // slave cannot write to data initially.
logic data_en = 1'b0;
logic [15:0] R0, R1, R2, R3, R4, R5;
logic [15:0] s_rdata = 16'h0000; // data the slave drives onto the data bus
logic [3:0] counter = 4'b0000;
logic [2:0] cycle = 3'b000;
wire crc_pf;
logic crc_store_en = 1'b0;
logic [1:0] crc_idx = 2'd0; // which 4-bit slot of R5 the next CRC result goes in
logic rdwr = 1'b1;
logic [2:0] pos_tick = 3'd0; // number of m_clk rising edges seen since data_en went high
logic [2:0] neg_tick = 3'd0; // number of m_clk falling edges seen since data_en went high
logic Global_rst = 1'b0;


// synchronisers
dff_synchroniser M_clk_request(.clk(s_clk), .srst(1'b0), .async(m_clk), .sync(m_req_wire));
dff_synchroniser ms_io_synchroniser(.clk(s_clk), .srst(1'b0), .async(ms_io), .sync(ms_io_sync));



// -------------------
// STAGE 1: Handshake
// -------------------


assign ms_io = ms_io_wren ? s_ack : 1'bz;  

always @(m_req_wire) begin
    if (handshake_en) begin
        m_request <= m_req_wire;
    end
end

// First half of handshake
always_ff @(posedge m_request) begin
    // Detect m_request, send back handshake and allow bus control
    s_ack <= m_request & s_valid;
    ms_io_wren <= 1'b1;
    Global_rst <= 1'b0;

    
end

// second half of handshake
always_ff @(negedge m_request) begin
    //
    ms_io_wren <= 0; // Slave will let go of the ms_io line
    m_ack <= 1'b1; // Control signal to indicate master acknowledges.
    handshake_en <= 1'b0; // Stops m_request from being toggled multiple times.
    data_en <= 1'b1; 

end

// ------------------------
// STAGE 2: Incoming Data
// ------------------------

assign data = data_wr_en ? s_rdata : 16'bz;

// In the background we have the CRC decoder working its magic:
crc_decoder decode(.data(R1), .crc(R0), .correct(crc_pf));

// Posedge of M_clock: data words + CRC results
always_ff @(posedge m_clk) begin
    if (data_en) begin
        pos_tick <= pos_tick + 1;
        cycle    <= cycle + 1;

        casez ({pos_tick, rdwr})
        {3'd0, 1'b?} : begin R1 <= data ; end                                                                                  // tick 1
        {3'd1, 1'b?} : begin R2 <= R1 ; R1 <= data ; R5[3:0] <= crc_pf ? 4'b1010 : 4'b0101; rdwr <= ms_io_sync ; end           // tick 3
        {3'd2, 1'b1} : begin R3 <= R2 ; R2 <= R1 ; R1 <= data ; R5[7:4] <= crc_pf ? 4'b1010 : 4'b0101; end                     // tick 5
        {3'd3, 1'b1} : begin R4 <= R3 ; R3 <= R2 ; R2 <= R1 ; R1 <= data ; R5[11:8] <= crc_pf ? 4'b1010 : 4'b0101; end         // tick 7
        {3'd4, 1'b1} : begin R5[15:12] <= crc_pf ? 4'b1010 : 4'b0101; end                                                      // tick 9
        {3'd5, 1'b1} : begin s_rdata <= R5 ; end                                                               // tick 11
        default      : ; // hold everything
        endcase
    end
end

// Negedge of M_clock: CRCs
always_ff @(negedge m_clk) begin
    if (data_en) begin
        neg_tick <= neg_tick + 1;

        casez ({neg_tick, rdwr})
        {3'd0, 1'b?} : begin R0 <= data ; end   // tick 2
        {3'd1, 1'b?} : begin R0 <= data ; end   // tick 4
        {3'd2, 1'b1} : begin R0 <= data ; end   // tick 6
        {3'd3, 1'b1} : begin R0 <= data ; end   // tick 8
        {3'd4, 1'b1} : begin data_wr_en <= 1 ; ms_io_wren <= 1'b1 ; end   // tick 10, hand over control to slave
        {3'd5, 1'b1} : begin Global_rst <= 1'b1; end   // tick 12, Reset 
        
        default      : ; // hold
        endcase
    end
end


// Reset Block
// Puts every register that changes during a transaction back to its
// declared start value, so the next handshake starts from a clean state.
always_ff @(posedge Global_rst) begin
    // Handshake
    m_request    <= 1'b0;
    handshake_en <= 1'b1;   // must go back to 1 or the next handshake is ignored
    s_ack        <= 1'b0;
    m_ack        <= 1'b0;
    ms_io_wren   <= 1'b0;   // release ms_io

    // Data phase control
    data_en    <= 1'b0;
    data_wr_en <= 1'b0;     // release the data bus
    rdwr       <= 1'b1;     // back to default direction (set from ms_io at tick 3)
    pos_tick   <= 3'd0;
    neg_tick   <= 3'd0;
    cycle      <= 3'd0;

    // Data registers
    R0      <= 16'h0000;
    R1      <= 16'h0000;
    R2      <= 16'h0000;
    R3      <= 16'h0000;
    R4      <= 16'h0000;
    R5      <= 16'h0000;    // clear old CRC pass/fail results
    s_rdata <= 16'h0000;
end





endmodule