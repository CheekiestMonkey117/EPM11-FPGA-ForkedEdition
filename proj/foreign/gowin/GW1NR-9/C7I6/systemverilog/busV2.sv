
module busv2 (
    input   logic           s_clk,
    input   logic           s_valid,
    input   logic           m_clk,

    inout   wire            ms_io,
    inout   wire    [15:0]  ms_data,

    // CPU bus (to user.sv): cpu_valid stays high until cpu_ready. cpu_wstrb = 0 means a read.
    output  logic   [31:0]  cpu_addr,
    output  logic   [31:0]  cpu_wdata,
    output  logic   [3:0]   cpu_wstrb,
    input   logic   [31:0]  cpu_rdata,
    output  logic           cpu_valid = 1'b0,
    input   logic           cpu_ready

);

// -----------------------------------------------------------------------
// STAGE 0: Signals, State names, general setup and synchronisers
// -----------------------------------------------------------------------

// ----- Internal Signals --------------
logic ack;          // value the slave drives onto ms_io
logic bus_drive;    // slave drives ms_data (cleared at every handshake)
logic [15:0] rx_crc;
logic [3:0][15:0] rx_word = '0;   // newest word in [0]. Keep the init: at power-up rd_addr must decode as a status address
logic [3:0] crc_pass;
wire [15:0] rx_status = {{2{crc_pass[3], ~crc_pass[3]}}, {2{crc_pass[2], ~crc_pass[2]}}, {2{crc_pass[1], ~crc_pass[1]}}, {2{crc_pass[0], ~crc_pass[0]}}};
wire crc_ok;
logic wr_transaction;
logic [2:0] rise_beat; // number of m_clk rising edges seen since data_phase went high
wire m_clk_sync;
logic m_clk_sync_d1, done_d1 = 1'b0, wr_req_d1;
logic [5:0] timeout_cnt;
logic [1:0] bus_state = 2'b00;
wire  ack_drive = bus_state[0], data_phase = bus_state[1];
logic done_async = 1'b0;
wire done;


// -------State/Case Names ------------------
localparam logic [1:0] IDLE_ST = 2'b00, HANDSHAKE_ST = 2'b01, DATA_ST = 2'b10;
localparam logic [4:0] T1_ADDR_HI_ST      = 5'b0001?, T2_ADDR_HI_CRC_ST    = 5'b0010?, T3_ADDR_LO_ST      = 5'b0011?, T4_ADDR_LO_CRC_ST     = 5'b0100?,
                       T5_WR_DATA_HI_ST   = 5'b01011, T6_WR_DATA_HI_CRC_ST = 5'b01101, T7_WR_DATA_LO_ST   = 5'b01111, T8_WR_DATA_LO_CRC_ST  = 5'b10001,
                       T9_WR_CHECK_ST     = 5'b10011, T10_WR_TAKE_BUS_ST   = 5'b10101, T11_WR_STATUS_ST   = 5'b10111,
                       T5_RD_FETCH_ST     = 5'b01010, T6_RD_TAKE_BUS_ST    = 5'b01100, T7_RD_SEND_HI_ST   = 5'b01110, T8_RD_SEND_HI_CRC_ST  = 5'b10000,
                       T9_RD_SEND_LO_ST   = 5'b10010, T10_RD_SEND_LO_CRC_ST = 5'b10100, T11_RD_STATUS_ST  = 5'b10110, T12_END_ST            = 5'b1100?;
localparam logic [1:0] FETCH_IDLE_ST = 2'b00, FETCH_WAIT_ST = 2'b01, FETCH_READY_ST = 2'b10;

// Status Register Setup: 8 x 32-bit registers, addresses 0 .. 7
localparam int          STATUS_COUNT = 8;
wire  [31:0] status_value;      // value of the addressed status register


// ---------------------Handshake Signals----------------------
// One request for both directions: set at tick 5 of a read, or tick 11 of a write (only if all 4 CRCs passed),
// cleared at the next handshake. wr_transaction is fixed from tick 3, before req rises, so it is safe to read on s_clk.
logic req_async = 1'b0;   // m_clk domain
wire  req;                // req_async synchronised into s_clk
wire  rd_req = req && !wr_transaction, wr_req = req && wr_transaction;


// ----------- CPU bus outputs -------------------------
// Write path: after a write, rx_word = {address hi, address lo, data hi, data lo}.
// Read path:  after tick 3 of a read, rx_word[1:0] = {address hi, address lo}.
// rx_word does not change while cpu_valid is high (new handshakes are refused), so these need no registers.
wire  [31:0] rd_addr = {rx_word[1], rx_word[0]};
assign cpu_addr  = wr_transaction ? {rx_word[3], rx_word[2]} : rd_addr;
assign cpu_wdata = {rx_word[1], rx_word[0]};
assign cpu_wstrb = {4{wr_transaction}};


// ---------- Read fetch FSM state ----------------------------
//   FETCH_IDLE_ST  = idle, waiting for a read request
//   FETCH_WAIT_ST  = cpu_valid is high, waiting for cpu_ready
//   FETCH_READY_ST = ready, data available, rd_ready is high
logic [1:0] fetch_state = FETCH_IDLE_ST;
wire  rd_ready = (fetch_state == FETCH_READY_ST);   // driven onto ms_io during a read
logic [31:0] rd_word;                               // cpu_rdata, captured when cpu_ready arrives

wire        is_status = (rd_addr < STATUS_COUNT);
wire [31:0] rd_data   = is_status ? status_value : rd_word;


// ----------- Status registers ----------------------------- 
// read combinationally (rd_addr = {rx_word[1], rx_word[0]} holds the address from tick 3 on)
status_registers status_registers_inst(.addr(rd_addr[2:0]), .rdata(status_value));


// ----------- synchronisers ----------------------------
dff_synchroniser m_clk_sync_inst(.clk(s_clk), .async(m_clk), .sync(m_clk_sync));
dff_synchroniser req_sync_inst(.clk(s_clk), .async(req_async), .sync(req));
dff_synchroniser done_sync_inst(.clk(s_clk), .async(done_async), .sync(done));


// ------------------------------------------------------------------------------------------------------------------
// STAGE 1: Handshake
// ------------------------------------------------------------------------------------------------------------------

// During a read's data phase (from tick 6, once the slave takes ms_io) the line carries
// rd_ready, so the master knows when it can clock tick 7. Otherwise it carries ack.
assign ms_io = ack_drive ? ack : (bus_drive && data_phase && !wr_transaction) ? rd_ready : 1'bz;

always_ff @(posedge s_clk) begin
    m_clk_sync_d1 <= m_clk_sync;
    done_d1       <= done;
    wr_req_d1     <= wr_req;
    timeout_cnt <= ((bus_state == IDLE_ST) || (m_clk_sync != m_clk_sync_d1) || (rd_req && !rd_ready)) ? 6'd0 : timeout_cnt + 1;
    case (bus_state)
    IDLE_ST      : if (m_clk_sync) begin ack <= s_valid && !cpu_valid; bus_state <= HANDSHAKE_ST; end   // refuse while a CPU bus request is open
    HANDSHAKE_ST : if (!m_clk_sync) bus_state <= ack ? DATA_ST : IDLE_ST;
    DATA_ST      : if (done != done_d1) bus_state <= IDLE_ST;
    endcase
    if (&timeout_cnt) bus_state <= IDLE_ST;
end

// ------------------------------------------------------------------------------------------------------------------
// STAGE 2 (and 3): Data bus
// ------------------------------------------------------------------------------------------------------------------

// What the slave drives on ms_data. rise_beat has already counted the rising tick just taken:
//   m_clk high: rise_beat 4 = data hi (T7), 5 = data lo (T9), 6 = status (T11)
//   m_clk low:  the CRC of that same word (T8, T10)
// The high-phase word is picked half a period early (word_beat, falling edge), so a rising edge
// only flips the m_clk select. Picking it from rise_beat on the same edge was too slow (T7, bit 11).
wire [15:0] status_word = wr_transaction ? rx_status : {8'h00, rx_status[7:0]};

logic [2:0] word_beat = 3'd1;           // the beat the next rising edge starts: rise_beat + 1
always_ff @(negedge m_clk) word_beat <= data_phase ? rise_beat + 3'd1 : 3'd1;

wire [15:0] tx_word_out = (word_beat[2] & word_beat[1]) ? status_word : word_beat[0] ? rd_data[15:0] : rd_data[31:16];   // driven while m_clk is high
wire [15:0] tx_word     = (rise_beat[2] & rise_beat[1]) ? status_word : rise_beat[0] ? rd_data[15:0] : rd_data[31:16];   // its CRC is driven while m_clk is low
wire [15:0] tx_crc;

assign ms_data = (bus_drive && data_phase) ? (m_clk ? tx_word_out : tx_crc) : 16'bz;

// In the background we have the CRC decoder and encoder working their magic:
crc_decoder crc_decoder_inst(.data(rx_word[0]), .crc(rx_crc), .correct(crc_ok));
crc_encoder crc_encoder_inst(.data(tx_word), .crc(tx_crc));


logic rx_load, crc_check, dir_sample, req_set;
logic rx_crc_load, bus_drive_on, xfer_end;

always_comb begin
    {rx_load, crc_check, dir_sample, req_set} = '0;
    {rx_crc_load, bus_drive_on, xfer_end} = '0;

    // Rising Edges
    casez ({rise_beat, 1'b1, wr_transaction})
    T1_ADDR_HI_ST         : begin rx_load = 1'b1;                                  end
    T3_ADDR_LO_ST         : begin rx_load = 1'b1; crc_check = 1'b1; dir_sample = 1'b1; end
    // Write Cases
    T5_WR_DATA_HI_ST      : begin rx_load = 1'b1; crc_check = 1'b1;              end
    T7_WR_DATA_LO_ST      : begin rx_load = 1'b1; crc_check = 1'b1;              end
    T9_WR_CHECK_ST        : begin crc_check = 1'b1;                                end
    T11_WR_STATUS_ST      : begin req_set = 1'b1;                                  end    // tick 11, flag the CPU bus write (only if all 4 CRCs passed); status goes out via tx_word
    // Read Cases
    T5_RD_FETCH_ST        : begin crc_check = 1'b1; req_set = 1'b1;              end    // tick 5, master lets go of ms_data and ms_io, start the fetch
    T7_RD_SEND_HI_ST, T9_RD_SEND_LO_ST, T11_RD_STATUS_ST : ;                              // ticks 7, 9, 11: words go out via tx_word
    default               : ;
    endcase

    // Falling Edges
    casez ({rise_beat, 1'b0, wr_transaction})
    T2_ADDR_HI_CRC_ST     : begin rx_crc_load = 1'b1;                              end
    T4_ADDR_LO_CRC_ST     : begin rx_crc_load = 1'b1;                              end
    // Write Cases
    T6_WR_DATA_HI_CRC_ST  : begin rx_crc_load = 1'b1;                              end
    T8_WR_DATA_LO_CRC_ST  : begin rx_crc_load = 1'b1;                              end
    T10_WR_TAKE_BUS_ST    : begin bus_drive_on = 1'b1;                             end    // tick 10, hand over control to slave
    // Read Cases
    T6_RD_TAKE_BUS_ST     : begin bus_drive_on = 1'b1;                             end    // tick 6, take control of ms_data and ms_io (ms_io now shows rd_ready)
    T8_RD_SEND_HI_CRC_ST, T10_RD_SEND_LO_CRC_ST : ;                                         // ticks 8, 10: CRCs go out via tx_crc
    T12_END_ST            : begin xfer_end = 1'b1;                                 end    // tick 12, Reset
    default               : ;
    endcase
end

// Posedge of M_clock: data words + CRC results
always_ff @(posedge m_clk) begin
    if (!data_phase) begin
        rise_beat <= 3'd0;
        req_async <= 1'b0;
    end else begin
        rise_beat <= rise_beat + 1;
        if (rx_load)     rx_word <= {rx_word[2:0], ms_data};
        if (crc_check)   crc_pass[rise_beat[1:0] - 2'd1] <= crc_ok;
        if (dir_sample)  wr_transaction <= ms_io;
        if (req_set)     req_async <= !wr_transaction || &crc_pass;   // reads always, writes only if all 4 CRCs passed
    end
end

// Negedge of M_clock: CRCs
always_ff @(negedge m_clk) begin
    if (!data_phase) begin
        bus_drive <= 1'b0;
    end else begin
        if (rx_crc_load)  rx_crc <= ms_data;
        if (bus_drive_on) bus_drive <= 1'b1;
        if (xfer_end) begin bus_drive <= 1'b0; done_async <= ~done_async; end
    end
end

// ------------------------------------------------------------------------------------------------------------------
// STAGE 3: CPU bus requests (writes, and fetching read data)
// ------------------------------------------------------------------------------------------------------------------

// A write starts as soon as it arrives (wr_req). A read checks if its a status register or external, then fetches and holds until ready to send.
always_ff @(posedge s_clk) begin
    if (cpu_valid && cpu_ready) begin cpu_valid <= 1'b0; rd_word <= cpu_rdata; end
    if (wr_req && !wr_req_d1) cpu_valid <= 1'b1;
    if (!rd_req) begin
        fetch_state <= FETCH_IDLE_ST;
    end else begin
        case (fetch_state)
        FETCH_IDLE_ST : begin
            if (is_status) begin
                fetch_state <= FETCH_READY_ST;       // status registers are read directly, nothing to fetch
            end else begin
                cpu_valid   <= 1'b1;
                fetch_state <= FETCH_WAIT_ST;
            end
        end
        FETCH_WAIT_ST  : if (cpu_ready) fetch_state <= FETCH_READY_ST;
        FETCH_READY_ST : ; // hold until the transaction ends
        default        : fetch_state <= FETCH_IDLE_ST;
        endcase
    end
end

endmodule
