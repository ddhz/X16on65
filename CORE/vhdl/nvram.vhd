----------------------------------------------------------------------------------
-- Commander X16 for MEGA65 -- the X16's settings RAM as a QNICE device
--
-- The X16 keeps the settings of its MENU in the battery-backed RAM of its clock chip: 89 bytes in x16_rtc.sv, registers $07 to $5F.
-- M2M's firmware loads them from /X16/x16nvram before the X16 starts (globals.vhd, C_CRTROMS_AUTO), and our own firmware
-- (X16_NVRAM in m2m-rom.asm) writes them back after a change.
--
-- Addresses (window x 4096 + offset):
--   0 to 88          the bytes, in the file's order. Read and write
--   window $FFFF     read: bit 0 = changed since the last save. Write, any value: clear it
--   anything else    ignored, reads 0: a file that is too long does no harm
--
-- "Changed" is set G_QUIET clocks after the X16's last write (the KERNAL writes the checksum again after each byte). Loading does not
-- set it. The firmware clears it first and reads the bytes then: a write that comes in between sets it again, so nothing is lost.
--
-- Two halves, one mailbox, as in cart_loader.vhd: qnice_clk puts an access into box_* and flips `request`; cpu_clk carries it out,
-- puts the byte read into `result` and copies `request` to `acknowledge`. QNICE waits meanwhile, about 0.6 us.
-- No reset: a reset of one side alone would look like an access, and an X16 reset must not lose the settings.
-- Crossing: constraints in CORE/CORE.xdc.
----------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity nvram is
   generic (
      G_QUIET          : positive := 16_000_000                -- cpu_clk cycles: 2 s
   );
   port (
      -- QNICE device. Signals change after the rising edge; taken at the falling edge, as M2M's own devices do
      qnice_clk_i      : in  std_logic;
      qnice_ce_i       : in  std_logic;                        -- this device is addressed
      qnice_we_i       : in  std_logic;
      qnice_addr_i     : in  std_logic_vector(27 downto 0);
      qnice_data_i     : in  std_logic_vector(15 downto 0);
      qnice_data_o     : out std_logic_vector(15 downto 0);
      qnice_wait_o     : out std_logic;

      -- Second port of the memory in x16_rtc.sv
      cpu_clk_i        : in  std_logic;
      nv_we_o          : out std_logic;
      nv_addr_o        : out std_logic_vector(6 downto 0);
      nv_data_o        : out std_logic_vector(7 downto 0);
      nv_data_i        : in  std_logic_vector(7 downto 0);     -- one clock after the address
      nv_x16_we_i      : in  std_logic                         -- the X16 writes in this cycle, and wins
   );
end entity nvram;

architecture rtl of nvram is

   constant C_BYTES       : natural := 89;

   -- ---------------- qnice_clk, falling edge ----------------
   signal is_control      : std_logic;
   signal is_byte         : std_logic;
   signal selected        : std_logic;
   signal same            : std_logic;                         -- the access on the bus is the one in the mailbox
   signal sent            : std_logic := '0';                  -- the access on the bus was put into the mailbox
   signal request         : std_logic := '0';
   signal box_we          : std_logic := '0';
   signal box_control     : std_logic := '0';
   signal box_addr        : std_logic_vector(6 downto 0) := (others => '0');
   signal box_data        : std_logic_vector(7 downto 0) := (others => '0');
   signal ack_meta        : std_logic := '0';
   signal ack_sync        : std_logic := '0';

   -- ---------------- cpu_clk ----------------
   type t_state is (IDLE_ST, WRITE_ST, ADDR_ST, READ_ST);
   signal state           : t_state := IDLE_ST;
   signal req_meta        : std_logic := '0';
   signal req_sync        : std_logic := '0';
   signal acknowledge     : std_logic := '0';
   signal result          : std_logic_vector(7 downto 0) := (others => '0');
   signal nv_we           : std_logic := '0';
   signal nv_addr         : std_logic_vector(6 downto 0) := (others => '0');
   signal nv_data         : std_logic_vector(7 downto 0) := (others => '0');
   signal quiet           : natural range 0 to G_QUIET := 0;   -- clocks until "changed" is set; 0 = nothing to do
   signal changed         : std_logic := '0';

   attribute async_reg    : string;
   attribute async_reg of ack_meta, ack_sync, req_meta, req_sync : signal is "true";

begin

   -------------------------------------------------------------------------------
   -- qnice_clk
   -------------------------------------------------------------------------------

   is_control   <= '1' when unsigned(qnice_addr_i(27 downto 12)) = x"FFFF" else '0';
   is_byte      <= '1' when unsigned(qnice_addr_i) < C_BYTES else '0';
   selected     <= qnice_ce_i and (is_control or is_byte);

   -- Two reads can follow each other without a gap: the address tells them apart
   same         <= '1' when sent = '1' and box_we = qnice_we_i and box_control = is_control and box_addr = qnice_addr_i(6 downto 0) else '0';
   qnice_wait_o <= selected and not (same and (request xnor ack_sync));
   qnice_data_o <= x"00" & result when selected = '1' else x"0000";   -- stable when wait is '0'

   p_qnice : process (qnice_clk_i)
   begin
      if falling_edge(qnice_clk_i) then
         ack_meta <= acknowledge;
         ack_sync <= ack_meta;

         if selected = '0' then
            sent <= '0';
         elsif same = '0' and request = ack_sync then          -- the mailbox is empty, its last access carried out
            sent        <= '1';
            request     <= not request;
            box_we      <= qnice_we_i;
            box_control <= is_control;
            box_addr    <= qnice_addr_i(6 downto 0);
            box_data    <= qnice_data_i(7 downto 0);
         end if;
      end if;
   end process p_qnice;

   -------------------------------------------------------------------------------
   -- cpu_clk
   -------------------------------------------------------------------------------

   p_cpu : process (cpu_clk_i)
   begin
      if rising_edge(cpu_clk_i) then
         req_meta <= request;
         req_sync <= req_meta;

         case state is

            when IDLE_ST =>
               if req_sync /= acknowledge then
                  nv_addr <= box_addr;
                  nv_data <= box_data;
                  if box_control = '1' then
                     result      <= "0000000" & changed;
                     acknowledge <= req_sync;
                     if box_we = '1' then
                        changed  <= '0';
                     end if;
                  elsif box_we = '1' then
                     nv_we <= '1';
                     state <= WRITE_ST;
                  else
                     state <= ADDR_ST;
                  end if;
               end if;

            when WRITE_ST =>
               if nv_x16_we_i = '0' then
                  nv_we       <= '0';
                  acknowledge <= req_sync;
                  state       <= IDLE_ST;
               end if;

            when ADDR_ST =>
               state <= READ_ST;

            when READ_ST =>
               result      <= nv_data_i;
               acknowledge <= req_sync;
               state       <= IDLE_ST;

         end case;

         -- After the case: a new change wins over the firmware's clear
         if nv_x16_we_i = '1' then
            quiet <= G_QUIET;
         elsif quiet /= 0 then
            quiet <= quiet - 1;
            if quiet = 1 then
               changed <= '1';
            end if;
         end if;
      end if;
   end process p_cpu;

   nv_we_o   <= nv_we;
   nv_addr_o <= nv_addr;
   nv_data_o <= nv_data;

end architecture rtl;
