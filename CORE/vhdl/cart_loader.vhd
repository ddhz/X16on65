----------------------------------------------------------------------------------
-- Commander X16 for MEGA65 -- cartridge loader: a file from M2M's firmware into the SDRAM and the bank table
--
-- M2M's firmware sends a file byte by byte to a QNICE device (M2M/rom/shell.asm, LOAD_IMAGE), then its size, then waits for the
-- answer without limit (crts-and-roms.asm, HANDLE_CRTROM_M). The registers it uses are M2M's qnice_csr.vhd.
--
-- Files:
--   .crt  480 bytes of header, then 16 KB for each bank with data. Recognised by its first 16 bytes.
--   raw   anything else that begins with "CX16": ROM from bank 32 on. The rest of the last bank is filled with $FF.
-- Parser rules from x16_mister rtl/cart_backer.sv@3a22474 (typed mode); new: version, sizes and bank types are checked.
-- A cartridge for the Commodore 64, also called .crt, is an error with its own text; any other file too.
--
-- From "loading" to the answer the X16 is in reset (hold_o). Only then are the table and the SDRAM written. After an error the table
-- is empty = no cartridge; the X16 starts in any case. Status 0 (power-on, long reset, "<None>" in the browser) and 2 (file not opened) empty the table too.
-- Nothing erases the SDRAM: what the table does not name cannot be seen.
-- After an error the status register reads 2 instead of the 3 written: the firmware takes 3 for "loaded" and the menu would go on
-- showing the wrong file's name (crts-and-roms.asm, CRTROM_MLST_GET).
-- Order and number of the bytes count, not their addresses, and not the size the firmware sends.
--
-- Two halves, one mailbox. qnice_clk puts a command into it and flips `request`; cpu_clk carries it out and copies `request`
-- to `acknowledge`. `box_*` and `result` are therefore stable when the other side reads them. While the mailbox is full, QNICE waits.
-- No reset on either flag, nor from QNICE: a reset of one side alone would look like a command.
-- Crossing: constraints in CORE/CORE.xdc.
----------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.qnice_csr_pkg.all;

entity cart_loader is
   port (
      -- QNICE device. Signals change after the rising edge; taken at the falling edge, as M2M's own devices do
      qnice_clk_i      : in  std_logic;
      qnice_rst_i      : in  std_logic;
      qnice_ce_i       : in  std_logic;                        -- this device is addressed
      qnice_we_i       : in  std_logic;
      qnice_addr_i     : in  std_logic_vector(27 downto 0);
      qnice_data_i     : in  std_logic_vector(15 downto 0);
      qnice_data_o     : out std_logic_vector(15 downto 0);
      qnice_wait_o     : out std_logic;

      cpu_clk_i        : in  std_logic;
      cpu_reset_n_i    : in  std_logic;                        -- the X16's reset, as the machine sees it
      hold_o           : out std_logic;                        -- keep the X16 in reset

      -- Bank table and loader port of x16_machine.sv
      tab_we_o         : out std_logic;
      tab_bank_o       : out std_logic_vector(7 downto 0);
      tab_data_o       : out std_logic_vector(1 downto 0);     -- writable, present
      ld_req_o         : out std_logic;
      ld_addr_o        : out std_logic_vector(22 downto 0);
      ld_data_o        : out std_logic_vector(7 downto 0);
      ld_ack_i         : in  std_logic
   );
end entity cart_loader;

architecture rtl of cart_loader is

   constant C_OK          : natural := 0;
   constant C_ERR_VERSION : natural := 1;
   constant C_ERR_SHORT   : natural := 2;
   constant C_ERR_LONG    : natural := 3;
   constant C_ERR_TYPE    : natural := 4;
   constant C_ERR_C64     : natural := 5;
   constant C_ERR_NOT_X16 : natural := 6;                      -- 7 at most: qnice_csr.vhd uses three bits for the text

   constant C_ERROR_STRINGS : string_vector(0 to 15) := (
      C_OK          => "OK                   ",
      C_ERR_VERSION => "Wrong .crt version   ",
      C_ERR_SHORT   => "File is too short    ",
      C_ERR_LONG    => "File is too long     ",
      C_ERR_TYPE    => "Unknown bank type    ",
      C_ERR_C64     => "For the C64, not X16 ",
      C_ERR_NOT_X16 => "Not an X16 cartridge ",
      others        => "Unknown error        ");

   -- "CX16 CARTRIDGE", CR, LF, then the version, "01.00" and 11 spaces
   type t_bytes is array (natural range <>) of std_logic_vector(7 downto 0);
   constant C_HEADER : t_bytes(0 to 31) := (
      x"43", x"58", x"31", x"36", x"20", x"43", x"41", x"52", x"54", x"52", x"49", x"44", x"47", x"45", x"0D", x"0A",
      x"30", x"31", x"2E", x"30", x"30", x"20", x"20", x"20", x"20", x"20", x"20", x"20", x"20", x"20", x"20", x"20");

   -- "C64 CARTRIDGE": the first 13 bytes of a Commodore 64 .crt. The rest is not used
   constant C_C64_SIZE    : natural := 13;
   constant C_C64         : t_bytes(0 to 15) := (
      x"43", x"36", x"34", x"20", x"43", x"41", x"52", x"54", x"52", x"49", x"44", x"47", x"45", x"00", x"00", x"00");

   -- "CX16": the KERNAL starts a cartridge only if bank 32 begins so (boot_cartridge in x16.s). A .crt begins so too
   constant C_SIGN_SIZE   : natural := 4;

   constant C_TYPES       : natural := 256;                    -- offset of the bank types in the header
   constant C_HEADER_SIZE : natural := 480;
   constant C_FIRST_BANK  : natural := 32;
   constant C_BANKS       : natural := 224;

   -- Commands in the mailbox
   constant C_CMD_EMPTY   : std_logic_vector(1 downto 0) := "00";   -- no cartridge
   constant C_CMD_START   : std_logic_vector(1 downto 0) := "01";
   constant C_CMD_BYTE    : std_logic_vector(1 downto 0) := "10";
   constant C_CMD_END     : std_logic_vector(1 downto 0) := "11";

   -- ---------------- qnice_clk, falling edge ----------------
   signal csr             : std_logic;
   signal csr_data        : std_logic_vector(15 downto 0);
   signal req_status      : std_logic_vector(3 downto 0);
   signal resp_status     : std_logic_vector(3 downto 0);
   signal resp_error      : std_logic_vector(3 downto 0);
   signal last_status     : std_logic_vector(3 downto 0) := C_CSR_REQ_IDLE;   -- the last one put into the mailbox
   signal answered        : std_logic := '0';                  -- the answer to C_CMD_END is there
   signal byte_write      : std_logic;
   signal byte_taken      : std_logic := '0';                  -- of the write now on the bus
   signal request         : std_logic := '0';
   signal box_cmd         : std_logic_vector(1 downto 0) := C_CMD_EMPTY;
   signal box_data        : std_logic_vector(7 downto 0) := (others => '0');
   signal ack_meta        : std_logic := '0';
   signal ack_sync        : std_logic := '0';

   -- ---------------- cpu_clk ----------------
   type t_state is (IDLE_ST, RESET_ST, CLEAR_ST, WRITE_ST, FILL_ST, TABLE_ST);
   signal state           : t_state := IDLE_ST;
   signal req_meta        : std_logic := '0';
   signal req_sync        : std_logic := '0';
   signal acknowledge     : std_logic := '0';
   signal result          : natural range 0 to 15 := C_OK;     -- first error; read by qnice_clk after C_CMD_END
   signal hold            : std_logic := '0';
   signal let_go          : std_logic := '0';                  -- let the X16 start when the table is cleared
   signal is_crt          : std_logic := '1';                  -- no byte so far differs from a .crt's first 16
   signal is_c64          : std_logic := '1';                  -- the same for a Commodore 64 .crt's first 13
   signal is_x16          : std_logic := '1';                  -- the same for "CX16", with which every cartridge begins
   signal count           : unsigned(22 downto 0) := (others => '0');         -- bytes taken; stops when the file is too long
   signal blocks          : natural range 0 to C_BANKS := 0;   -- .crt: banks with data; raw: banks begun
   signal block_no        : natural range 0 to C_BANKS := 0;   -- .crt: the block being filled
   signal offset          : unsigned(13 downto 0) := (others => '0');         -- in this bank
   signal tab_we          : std_logic := '0';
   signal tab_bank        : unsigned(7 downto 0) := (others => '0');
   signal tab_data        : std_logic_vector(1 downto 0) := "00";
   signal ld_req          : std_logic := '0';
   signal ld_addr         : std_logic_vector(22 downto 0) := (others => '0');
   signal ld_data         : std_logic_vector(7 downto 0) := (others => '0');

   -- .crt: the banks with data, in the file's order
   type t_list is array (0 to 255) of std_logic_vector(7 downto 0);
   signal list            : t_list := (others => (others => '0'));
   signal list_bank       : std_logic_vector(7 downto 0);

   attribute async_reg    : string;
   attribute async_reg of ack_meta, ack_sync, req_meta, req_sync : signal is "true";

begin

   -------------------------------------------------------------------------------
   -- qnice_clk
   -------------------------------------------------------------------------------

   i_csr : entity work.qnice_csr
      generic map (
         G_ERROR_STRINGS      => C_ERROR_STRINGS
      )
      port map (
         qnice_clk_i          => qnice_clk_i,
         qnice_rst_i          => qnice_rst_i,
         qnice_addr_i         => qnice_addr_i,
         qnice_data_i         => qnice_data_i,
         qnice_ce_i           => qnice_ce_i,
         qnice_we_i           => qnice_we_i,
         qnice_data_o         => csr_data,
         qnice_wait_o         => open,                         -- always '0'
         qnice_csr_o          => csr,
         qnice_req_status_o   => req_status,
         qnice_req_length_o   => open,
         qnice_resp_status_i  => resp_status,
         qnice_resp_error_i   => resp_error,
         qnice_resp_address_i => (others => '0')               -- the firmware does not show it
      ); -- i_csr

   -- Address 0 of the control window: the status
   qnice_data_o <= x"000" & C_CSR_REQ_ERR when csr = '1' and unsigned(qnice_addr_i(11 downto 0)) = 0 and resp_status = C_CSR_RESP_ERROR else
                   csr_data;

   byte_write   <= qnice_ce_i and qnice_we_i and not csr;
   qnice_wait_o <= byte_write and not byte_taken;

   resp_error   <= std_logic_vector(to_unsigned(result, 4));   -- stable when `answered` is set
   resp_status  <= C_CSR_RESP_IDLE    when req_status /= C_CSR_REQ_OK else
                   C_CSR_RESP_PARSING when answered = '0' else
                   C_CSR_RESP_READY   when result = C_OK else
                   C_CSR_RESP_ERROR;

   p_qnice : process (qnice_clk_i)
   begin
      if falling_edge(qnice_clk_i) then
         ack_meta <= acknowledge;
         ack_sync <= ack_meta;

         -- QNICE lowers the strobe between two writes, and holds it while it waits
         if byte_write = '0' then
            byte_taken <= '0';
         end if;
         if req_status /= C_CSR_REQ_OK then
            answered <= '0';
         end if;

         if request = ack_sync then                            -- the mailbox is empty, its last command carried out
            if last_status = C_CSR_REQ_OK and req_status = C_CSR_REQ_OK then
               answered <= '1';
            end if;

            -- Before any byte that comes after it. Not in QNICE's reset: qnice_csr.vhd's register has no initial value
            if req_status /= last_status and qnice_rst_i = '0' then
               last_status <= req_status;
               request     <= not request;
               if req_status = C_CSR_REQ_LDNG then
                  box_cmd  <= C_CMD_START;
               elsif req_status = C_CSR_REQ_OK then
                  box_cmd  <= C_CMD_END;
               else
                  box_cmd  <= C_CMD_EMPTY;
               end if;
            elsif byte_write = '1' and byte_taken = '0' then
               byte_taken  <= '1';
               request     <= not request;
               box_cmd     <= C_CMD_BYTE;
               box_data    <= qnice_data_i(7 downto 0);
            end if;
         end if;
      end if;
   end process p_qnice;

   -------------------------------------------------------------------------------
   -- cpu_clk
   -------------------------------------------------------------------------------

   list_bank <= list(block_no);

   p_cpu : process (cpu_clk_i)
      variable pos : natural range 0 to 511;                   -- in the header

      -- First error only. The bytes that follow are dropped
      procedure fail(code : natural) is
      begin
         if result = C_OK then
            result <= code;
         end if;
      end procedure fail;

      -- One byte to the SDRAM: 4 MB + bank x 16 KB + offset
      procedure store(bank : std_logic_vector(7 downto 0); data : std_logic_vector(7 downto 0)) is
      begin
         ld_req  <= '1';
         ld_addr <= '1' & bank & std_logic_vector(offset);
         ld_data <= data;
         offset  <= offset + 1;
      end procedure store;

   begin
      if rising_edge(cpu_clk_i) then
         req_meta <= request;
         req_sync <= req_meta;
         tab_we   <= '0';

         case state is

            when IDLE_ST =>
               if req_sync /= acknowledge then
                  case box_cmd is

                     when C_CMD_BYTE =>
                        acknowledge <= req_sync;               -- unless the byte has to be written, below
                        if hold = '1' and result = C_OK then
                           pos := to_integer(count(8 downto 0));
                           count <= count + 1;

                           if count < 16 and box_data /= C_HEADER(pos mod 32) then
                              is_crt <= '0';
                           end if;
                           if count < C_SIGN_SIZE and box_data /= C_HEADER(pos mod 32) then
                              is_x16 <= '0';
                           end if;
                           if count < C_C64_SIZE and box_data /= C_C64(pos mod 16) then
                              is_c64 <= '0';
                           end if;
                           -- Not before: a C64 cartridge has its own text
                           if count = C_C64_SIZE - 1 then
                              if is_c64 = '1' and box_data = C_C64(pos mod 16) then
                                 fail(C_ERR_C64);
                              elsif is_x16 = '0' then
                                 fail(C_ERR_NOT_X16);
                              end if;
                           end if;

                           if count < 16 or is_crt = '0' then
                              -- Raw, or not known yet: a .crt's first block or nothing at all will replace these 16 bytes
                              if count = C_BANKS * 16384 then
                                 fail(C_ERR_LONG);
                              else
                                 store(std_logic_vector(to_unsigned(C_FIRST_BANK, 8) + count(21 downto 14)), box_data);
                                 blocks      <= to_integer(count(21 downto 14)) + 1;
                                 state       <= WRITE_ST;
                                 acknowledge <= acknowledge;
                              end if;

                           elsif count < C_HEADER_SIZE then
                              if count = 16 then               -- it is a .crt
                                 blocks <= 0;
                                 offset <= (others => '0');
                              end if;
                              if count < 32 and box_data /= C_HEADER(pos mod 32) then
                                 fail(C_ERR_VERSION);
                              end if;
                              if count >= C_TYPES then
                                 if unsigned(box_data) > 5 then
                                    fail(C_ERR_TYPE);
                                 else
                                    tab_we      <= '1';
                                    tab_bank    <= to_unsigned(C_FIRST_BANK + pos mod 256, 8);
                                    tab_data(0) <= box_data(0) or box_data(1) or box_data(2);     -- 1 to 5: there
                                    tab_data(1) <= box_data(1) or box_data(2);                    -- 2 to 5: writable
                                    if box_data(0) = '1' then                                     -- 1, 3, 5: data in the file
                                       list(blocks) <= std_logic_vector(to_unsigned(C_FIRST_BANK + pos mod 256, 8));
                                       blocks       <= blocks + 1;
                                    end if;
                                 end if;
                              end if;

                           elsif block_no = blocks then
                              fail(C_ERR_LONG);

                           else
                              store(list_bank, box_data);
                              if offset = 16383 then
                                 block_no <= block_no + 1;
                              end if;
                              state       <= WRITE_ST;
                              acknowledge <= acknowledge;
                           end if;
                        end if;

                     when C_CMD_END =>
                        if hold = '0' then
                           -- Without a "loading" before: the firmware never does this. Answer, change nothing
                           fail(C_ERR_SHORT);
                           acknowledge <= req_sync;
                        elsif result /= C_OK then
                           let_go  <= '1';
                           tab_bank <= (others => '0');
                           state    <= CLEAR_ST;
                        elsif is_crt = '1' and (count < C_HEADER_SIZE or block_no /= blocks) then
                           -- Also an empty file, and a raw image that ends within a .crt's first 16 bytes
                           fail(C_ERR_SHORT);
                           let_go  <= '1';
                           tab_bank <= (others => '0');
                           state    <= CLEAR_ST;
                        elsif is_x16 = '0' then                -- shorter than C_C64_SIZE, or found above
                           fail(C_ERR_NOT_X16);
                           let_go  <= '1';
                           tab_bank <= (others => '0');
                           state    <= CLEAR_ST;
                        elsif is_crt = '1' then
                           hold        <= '0';
                           acknowledge <= req_sync;
                        else
                           state    <= FILL_ST;
                        end if;

                     when others =>                            -- START, EMPTY
                        hold     <= '1';
                        let_go  <= '1';
                        if box_cmd = C_CMD_START then
                           let_go <= '0';
                        end if;
                        result   <= C_OK;
                        is_crt   <= '1';
                        is_c64   <= '1';
                        is_x16   <= '1';
                        count    <= (others => '0');
                        blocks   <= 0;
                        block_no <= 0;
                        offset   <= (others => '0');
                        tab_bank <= (others => '0');
                        state    <= RESET_ST;
                  end case;
               end if;

            -- The X16 stops one clock after hold
            when RESET_ST =>
               if cpu_reset_n_i = '0' then
                  state <= CLEAR_ST;
               end if;

            -- 256 clocks
            when CLEAR_ST =>
               tab_we   <= '1';
               tab_data <= "00";
               if tab_we = '1' then
                  tab_bank <= tab_bank + 1;
                  if tab_bank = 254 then                       -- 255 is written next
                     acknowledge <= req_sync;
                     state       <= IDLE_ST;
                     if let_go = '1' then
                        hold     <= '0';
                     end if;
                  end if;
               end if;

            when WRITE_ST =>
               if ld_ack_i = '1' then
                  ld_req      <= '0';
                  acknowledge <= req_sync;
                  state       <= IDLE_ST;
               end if;

            -- Raw: the rest of the last bank, or an older cartridge would show there
            when FILL_ST =>
               if ld_req = '1' then
                  if ld_ack_i = '1' then
                     ld_req <= '0';
                  end if;
               elsif offset /= 0 then
                  store(std_logic_vector(to_unsigned(C_FIRST_BANK - 1 + blocks, 8)), x"FF");
               else
                  state <= TABLE_ST;
               end if;

            -- Raw: all banks begun are ROM
            when TABLE_ST =>
               if block_no /= blocks then
                  tab_we   <= '1';
                  tab_bank <= to_unsigned(C_FIRST_BANK + block_no, 8);
                  tab_data <= "01";
                  block_no <= block_no + 1;
               else
                  hold        <= '0';
                  acknowledge <= req_sync;
                  state       <= IDLE_ST;
               end if;

         end case;
      end if;
   end process p_cpu;

   hold_o     <= hold;
   tab_we_o   <= tab_we;
   tab_bank_o <= std_logic_vector(tab_bank);
   tab_data_o <= tab_data;
   ld_req_o   <= ld_req;
   ld_addr_o  <= ld_addr;
   ld_data_o  <= ld_data;

end architecture rtl;
