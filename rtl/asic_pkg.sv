package asic_pkg;
    // Profiles use the same offsets as the software CSR image. Keep the
    // current slot stable while either engine owns the serial datapath.
    typedef logic [15:0] profile_t [0:31];

    // Hardwire unused bits to zero in all four banks. The register map
    // stays word-addressable without paying for unimplemented fields.
    function automatic logic [15:0] profile_mask(input logic [4:0] offset);
        case (offset)
            0, 8, 26, 28: profile_mask = 16'h00ff;
            1: profile_mask = 16'h0777;
            2: profile_mask = 16'h0007;
            3, 19, 25: profile_mask = 16'h0001;
            7: profile_mask = 16'h0000;
            11: profile_mask = 16'h01ff;
            12: profile_mask = 16'h007f;
            24: profile_mask = 16'h0003;
            default: profile_mask = 16'hffff;
        endcase
    endfunction

    // One logical bit per call. Right-shift profiles supply a reflected
    // polynomial. Left-shift profiles supply a normal polynomial.
    function automatic logic [31:0] crc_step(
        input logic [31:0] state_in, polynomial,
        input logic [5:0] width,
        input logic right_shift, data_bit
    );
        logic feedback;
        logic [31:0] shifted, width_mask;
        width_mask = (32'hffff_ffff >> (32 - width));
        if (right_shift) begin
            feedback = state_in[0] ^ data_bit;
            shifted = state_in >> 1;
        end else begin
            feedback = state_in[width[4:0]-1'b1] ^ data_bit;
            shifted = state_in << 1;
        end
        crc_step = (shifted ^ (feedback ? polynomial : 0)) & width_mask;
    endfunction
endpackage
