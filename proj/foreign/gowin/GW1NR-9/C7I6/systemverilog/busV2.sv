`timescale 1ns/1ps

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
wire m_req_wire;



// synchronisers
dff_synchroniser M_clk_request(.clk(s_clk), .srst(1'b0), .async(m_clk), .sync(m_req_wire));
dff_synchroniser ms_io_synchroniser(.clk(s_clk), .srst(1'b0), .async(ms_io), .sync(ms_io_sync));

// -------------------
// STAGE 1: Handshake
// -------------------


assign ms_io = ms_io_wren ? s_ack : 1'bz;  

always @(m_req_wire) begin
    m_request <= m_req_wire;
end

always_ff @(posedge m_request) begin
    // Our first state, we receive the master request for transmission.
    // If the slave is valid, then we can send over the handshake validation and raise M_clk_en and ms_io_wren high.

    s_ack <= m_request & s_valid;
    ms_io_wren <= 1'b1;

    
end

always_ff @(negedge m_request) begin
    // when m_request goes low thats either due to acknowledgement of handshake or
    // a timeout. For now I will assume timeout doesn't occur.

    ms_io_wren <= 0; // Slave will let go of the ms_io line
    m_ack <= 1'b1; // Control signal to indicate master acknowledges.

end



/*


always_ff @(M_clk & M_clk_en) begin 
    // FSM, goes through the clocks of the Master
    // The enable only goes high after the handshake

    case (counter) 
        0 : 


    endcase







    // Finally increment the counter:
    counter = counter + 1;
    

end
*/


endmodule