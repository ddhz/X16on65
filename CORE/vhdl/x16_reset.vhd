----------------------------------------------------------------------------------
-- Commander X16 for MEGA65 -- reset sequence of the X16
--
-- Adapted from x16_mister x16.sv@3a22474, lines 62-122.  What changed:
--   - the sources are M2M's two resets, the SMC, the SDRAM's start and the cartridge loader; no HPS download or CPU-choice holds;
--   - every source is already synchronous to cpu_clk, so the assertion is synchronous too;
--   - the CPU side leaves reset C_CPU_DELAY cycles after the request ends, so always after the
--     pixel side (upstream releases both independently).
--
-- Any source gives the same X16 reset. ROM loading needs no input of its own: M2M's firmware loads
-- the ROM while QNICE holds both reset_hard_i and reset_soft_i.
-- No reset clears the X16's RAM. Of VERA only the address and FX registers are reset (x16_vera_top.v).
----------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library xpm;
use xpm.vcomponents.all;

entity x16_reset is
   port (
      cpu_clk_i           : in  std_logic;   -- 8 MHz
      pix_clk_i           : in  std_logic;   -- 25 MHz

      -- Requests, active high, synchronous to cpu_clk
      reset_hard_i        : in  std_logic;   -- M2M main_reset_m2m_i: long press, QNICE, MMCM not locked
      reset_soft_i        : in  std_logic;   -- M2M main_reset_core_i: short press, QNICE
      smc_reset_req_i     : in  std_logic;   -- SMC command $02, Ctrl+Alt+Del or keyboard.vhd: one cycle
      smc_power_off_req_i : in  std_logic;   -- SMC command $01: there is no power supply to switch off
      ram_wait_i          : in  std_logic := '0';   -- the SDRAM is used and has not finished its start sequence
      cart_hold_i         : in  std_logic := '0';   -- cart_loader.vhd: a cartridge is being loaded or taken out

      -- Resets of the X16, active low as upstream's modules expect
      cpu_reset_n_o       : out std_logic;   -- CPU, VIAs, SMC, RTC, VERA bus pipeline
      pix_reset_n_o       : out std_logic    -- YM2151, VERA's addr_data
   );
end entity x16_reset;

architecture rtl of x16_reset is

   -- The SMC's request lasts one cycle, and the reset clears the SMC that makes it: hold it 32 us
   constant C_SMC_HOLD  : natural := 255;
   -- 2 us, longer than the pixel side needs (4 cycles of pix_clk = 160 ns)
   constant C_CPU_DELAY : natural := 16;

   -- Initial values = in reset: valid from FPGA configuration on, before the first clock edge
   signal smc_hold    : natural range 0 to C_SMC_HOLD  := 0;
   signal cpu_delay   : natural range 0 to C_CPU_DELAY := 0;
   signal pix_request : std_logic := '1';
   signal cpu_reset_n : std_logic := '0';
   signal pix_reset   : std_logic;

begin

   p_sequence : process (cpu_clk_i)
   begin
      if rising_edge(cpu_clk_i) then
         if smc_reset_req_i = '1' or smc_power_off_req_i = '1' then
            smc_hold <= C_SMC_HOLD;
         elsif smc_hold /= 0 then
            smc_hold <= smc_hold - 1;
         end if;

         if reset_hard_i = '1' or reset_soft_i = '1' or ram_wait_i = '1' or cart_hold_i = '1' or smc_hold /= 0 then
            pix_request <= '1';
            cpu_reset_n <= '0';
            cpu_delay   <= 0;
         else
            pix_request <= '0';
            if cpu_delay = C_CPU_DELAY then
               cpu_reset_n <= '1';
            else
               cpu_delay <= cpu_delay + 1;
            end if;
         end if;
      end if;
   end process p_sequence;

   i_rst_pix : xpm_cdc_async_rst
      generic map (RST_ACTIVE_HIGH => 1, DEST_SYNC_FF => 4)
      port map (src_arst => pix_request, dest_clk => pix_clk_i, dest_arst => pix_reset);

   cpu_reset_n_o <= cpu_reset_n;
   pix_reset_n_o <= not pix_reset;

end architecture rtl;
