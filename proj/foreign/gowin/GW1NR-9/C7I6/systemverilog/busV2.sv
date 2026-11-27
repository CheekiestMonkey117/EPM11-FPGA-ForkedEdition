`timescale 1ns/1ps

// Work in progress.
// My general structure:
// - Inputs/outputs, and Internal signals. (I need to work on naming conventions, and remove redundancies)
// - Synchronisers for the M_request and the ms_io read or write operation.
// - STAGE 1: Handshake
// - STAGE 2 (and 3): Data bus, I made two FSMs, one for the posedge and another for the negedge. This gives us the DDR speed, and also I found
// makes it much easier to read each step of the protocol.
// - STAGE 4: fetch read data. When a read is issued, we need to wait for the slave to fetch the data. I still need to finish this.
// - Reset Block: I have grouped all the control and other registers together so that at the end of the protocol they all get set back 
// to their initial state. Some of these are probably unnecessary, but I'll work on that later.


module busv2 (
    input m_clk,
    input s_clk,
    input s_valid,

    inout ms_io,
    inout [15:0] data,

    output logic fetch_data = 1'b0, // Signal to fetch data (logic so STAGE 4 can set it procedurally)
    output [31:0] fetch_addr, // Address the user's memory fetch system should read (valid while fetch_data is high)
    input [31:0] rdata, // Fetched data
    input data_fetched, // Signal indicating data fetched.

    output write_request,      // s_clk domain: a write has arrived, grab write_addr/write_data (stays high until the next transaction)
    output [31:0] write_addr,  // address of the last write   (valid while write_request is high)
    output [31:0] write_data   // data of the last write      (valid while write_request is high)

);

// internal signals (Apologies for the current mess)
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
logic [15:0] R0 = '0, R1 = '0, R2 = '0, R3 = '0, R4 = '0, R5 = '0;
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

// Status Register Setup: 8 x 32-bit registers, held in status_registers.sv (instantiated below)
// Addresses STATUS_BASE .. STATUS_BASE+7 map to registers 0..7 (one address per register).
localparam logic [31:0] STATUS_BASE  = 32'h0000_0000;
localparam int          STATUS_COUNT = 8;
wire  [31:0] status_value;      // value of the addressed status register


// Read path
// ReReg1/ReReg2 are loaded in the s_clk domain *before* read_ready goes high,
// and the master doesn't clock tick 7 until it sees ready, so they are stable
// by the time the m_clk blocks send them.
logic [15:0] ReReg1 = 16'h0000; // first word the slave sends back (high half of the 32-bit value)
logic [15:0] ReReg2 = 16'h0000; // second word the slave sends back (low half)
wire  [15:0] ReReg0;            // CRC of ReReg1, driven by crc_encoder 'encode'
wire  [15:0] ReReg3;            // CRC of ReReg2, driven by crc_encoder 'encode_lo'
logic read_ready = 1'b0;        // s_clk domain: ReReg1/ReReg2 are loaded and ready to send; driven onto ms_io during a read

logic read_req = 1'b0;          // m_clk domain: master asked for a read, address is in {R2, R1}
wire  read_req_sync;            // read_req synchronised into s_clk

// Write path
// After tick 7 of a write: {R4, R3} = address, {R2, R1} = data. They aren't reset, so they
// hold until the next transaction overwrites them from tick 1.
logic write_req = 1'b0;         // m_clk domain: set at tick 11, cleared at the next handshake
assign write_addr = {R4, R3};
assign write_data = {R2, R1};

// Read fetch FSM state (s_clk domain):
//   2'b00 = idle, waiting for a read request
//   2'b01 = fetch, waiting for the user logic to answer fetch_data
//   2'b10 = ready, data loaded, read_ready is high
logic [1:0] rd_state = 2'b00;

// Address decode: {R2, R1} holds {first address word, second address word} from tick 3 on
wire [31:0] rd_addr   = {R2, R1};
wire [31:0] rd_offset = rd_addr - STATUS_BASE;
wire        is_status = (rd_offset < STATUS_COUNT);

// Status registers: read combinationally, so a status read is ready without delay
status_registers status_regs(.addr(rd_offset[2:0]), .rdata(status_value));

// The user's memory fetch system reads from the requested address
assign fetch_addr = rd_addr;




// synchronisers
dff_synchroniser M_clk_request(.clk(s_clk), .srst(1'b0), .async(m_clk), .sync(m_req_wire));
dff_synchroniser ms_io_synchroniser(.clk(s_clk), .srst(1'b0), .async(ms_io), .sync(ms_io_sync));
dff_synchroniser read_req_synchroniser(.clk(s_clk), .srst(1'b0), .async(read_req), .sync(read_req_sync));
dff_synchroniser write_req_synchroniser(.clk(s_clk), .srst(1'b0), .async(write_req), .sync(write_request));



// ------------------------------------------------------------------------------------------------------------------
// STAGE 1: Handshake
// ------------------------------------------------------------------------------------------------------------------


// During a read's data phase (from tick 6, once the slave takes ms_io) the line carries
// read_ready, so the master knows when it can clock tick 7. Otherwise it carries s_ack.
assign ms_io = ms_io_wren ? ((data_en && !rdwr) ? read_ready : s_ack) : 1'bz;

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
    write_req  <= 1'b0;   // new transaction: the last write's address/data are about to be overwritten


end

// second half of handshake
always_ff @(negedge m_request) begin
    //
    ms_io_wren <= 0; // Slave will let go of the ms_io line
    m_ack <= 1'b1; // Control signal to indicate master acknowledges.
    handshake_en <= 1'b0; // Stops m_request from being toggled multiple times.
    data_en <= 1'b1;

end

// ------------------------------------------------------------------------------------------------------------------
// STAGE 2 (and 3): Data bus
// ------------------------------------------------------------------------------------------------------------------

assign data = data_wr_en ? s_rdata : 16'bz;

// In the background we have the CRC decoder and encoder working their magic:
crc_decoder decode(.data(R1), .crc(R0), .correct(crc_pf));
crc_encoder encode(.data(ReReg1), .crc(ReReg0));
crc_encoder encode_lo(.data(ReReg2), .crc(ReReg3));


// Posedge of M_clock: data words + CRC results
always_ff @(posedge m_clk) begin
    if (data_en) begin
        pos_tick <= pos_tick + 1;
        cycle    <= cycle + 1;

        casez ({pos_tick, rdwr})
        {3'd0, 1'b?} : begin R1 <= data ; end                                                                                  // tick 1
        {3'd1, 1'b?} : begin R2 <= R1 ; R1 <= data ; R5[3:0] <= crc_pf ? 4'b1010 : 4'b0101; rdwr <= ms_io_sync ; end           // tick 3
        // Write Cases
        {3'd2, 1'b1} : begin R3 <= R2 ; R2 <= R1 ; R1 <= data ; R5[7:4] <= crc_pf ? 4'b1010 : 4'b0101; end                     // tick 5
        {3'd3, 1'b1} : begin R4 <= R3 ; R3 <= R2 ; R2 <= R1 ; R1 <= data ; R5[11:8] <= crc_pf ? 4'b1010 : 4'b0101; end         // tick 7
        {3'd4, 1'b1} : begin R5[15:12] <= crc_pf ? 4'b1010 : 4'b0101; end                                                      // tick 9
        {3'd5, 1'b1} : begin s_rdata <= R5 ; write_req <= (R5 == 16'hAAAA) ; end                                              // tick 11, flag the write for the user's code (as write_request on s_clk), only if all 4 CRCs passed
        // Read Cases
        {3'd2, 1'b0} : begin R5[7:4] <= crc_pf ? 4'b1010 : 4'b0101; R5[15:8] <= 8'h00; read_req <= 1'b1; end   // tick 5, master lets go of data and ms_io; address is in {R2, R1}, start the fetch. Clear the unused R5 nibbles (no reset any more).
        {3'd3, 1'b0} : begin s_rdata <= ReReg1 ; end                                         // tick 7, This tick happens after the slave tells the master it is ready to send data (read_ready on ms_io).
        {3'd4, 1'b0} : begin s_rdata <= ReReg2 ; end                                         // tick 9
        {3'd5, 1'b0} : begin s_rdata <= R5 ; end                                             // tick 11, send over crc_pf bits

        default      : ; // hold everything
        endcase
    end
end

// Negedge of M_clock: CRCs
always_ff @(negedge m_clk) begin
    if (data_en) begin
        neg_tick <= neg_tick + 1;

        casez ({neg_tick, rdwr})
        // Address CRCs
        {3'd0, 1'b?} : begin R0 <= data ; end   // tick 2
        {3'd1, 1'b?} : begin R0 <= data ; end   // tick 4
        // Write CRCs and data line handovers
        {3'd2, 1'b1} : begin R0 <= data ; end   // tick 6
        {3'd3, 1'b1} : begin R0 <= data ; end   // tick 8
        {3'd4, 1'b1} : begin data_wr_en <= 1 ; ms_io_wren <= 1'b1 ; end   // tick 10, hand over control to slave
        {3'd5, 1'b1} : begin Global_rst <= 1'b1; end   // tick 12, Reset
        // Read Cases
        {3'd2, 1'b0} : begin data_wr_en <= 1 ; ms_io_wren <= 1'b1 ; end   // tick 6, Take control of data and ms_io lines (ms_io now shows read_ready)
        {3'd3, 1'b0} : begin s_rdata <= ReReg0 ; end   // tick 8, CRC of ReReg1
        {3'd4, 1'b0} : begin s_rdata <= ReReg3 ; end   // tick 10, CRC of ReReg2
        {3'd5, 1'b0} : begin Global_rst <= 1'b1; end   // tick 12, Reset


        default      : ; // hold
        endcase
    end
end

// ------------------------------------------------------------------------------------------------------------------
// STAGE 4: Fetch Read Data
// ------------------------------------------------------------------------------------------------------------------

// If we get a read request, then check if its a status register or external, Then fetch and hold until ready to send.
always_ff @(posedge s_clk) begin
    if (!read_req_sync) begin
        rd_state   <= 2'b00;
        fetch_data <= 1'b0;
        read_ready <= 1'b0;
    end else begin
        case (rd_state)
        2'b00 : begin
            if (is_status) begin
                // Address is a status register: load the value at that address into the ReReg's
                ReReg1     <= status_value[31:16];
                ReReg2     <= status_value[15:0];
                read_ready <= 1'b1;     // then raise ready to send flag
                rd_state   <= 2'b10;
            end else begin
                // Not a status register: raise a fetch data flag.
                // When I bring this over to the actual fpga code, this flag is a trigger for a user's own memory fetch system.
                fetch_data <= 1'b1;
                rd_state   <= 2'b01;
            end
        end
        2'b01 : begin
            // keep waiting... until the fetch data flag gets answered
            if (data_fetched) begin
                ReReg1     <= rdata[31:16];
                ReReg2     <= rdata[15:0];
                fetch_data <= 1'b0;
                read_ready <= 1'b1;     // raise the ready to send flag
                rd_state   <= 2'b10;
            end
        end
        2'b10 : ; // hold until the transaction ends
        default  : rd_state <= 2'b00;
        endcase
    end
end



// ------------------------------------------------------------------------------------------------------------------
// RESET BLOCK
// ------------------------------------------------------------------------------------------------------------------

// Puts the control registers back to their start values, so the next handshake starts
// from a clean state. The data registers (R0-R5, s_rdata) aren't reset: they get
// overwritten by the next transaction.
// Some of these are redundant, But I'll look into that after I have the full bus working.
always_ff @(posedge Global_rst) begin
    // Handshake control
    m_request    <= 1'b0;
    handshake_en <= 1'b1;   // must go back to 1 or the next handshake is ignored
    s_ack        <= 1'b0;
    m_ack        <= 1'b0;
    ms_io_wren   <= 1'b0;   // release ms_io

    // Data control
    data_en    <= 1'b0;
    data_wr_en <= 1'b0;     // release the data bus
    rdwr       <= 1'b1;     // back to default direction (set from ms_io at tick 3)
    pos_tick   <= 3'd0;
    neg_tick   <= 3'd0;
    cycle      <= 3'd0;
    read_req   <= 1'b0;     // sends the STAGE 4 fetch FSM back to idle (it clears read_ready and fetch_data itself)

end





endmodule