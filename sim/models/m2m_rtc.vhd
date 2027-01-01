----------------------------------------------------------------------------------
-- Commander X16 for MEGA65 -- simulation only: M2M's rtc_controller.vhd for tb_rtc.sv
--
-- Gives the generics fixed values, because GHDL converts a top entity without any: R6 board, and a "second" of
-- 100,000 clocks (2 ms at 50 MHz). QNICE's port is idle, as in the real core: M2M's firmware never uses it.
----------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

entity m2m_rtc is
   port (
      clk_i     : in  std_logic;
      rst_i     : in  std_logic;
      rtc_o     : out std_logic_vector(64 downto 0);

      -- to the I2C controller
      ce_o      : out std_logic;
      we_o      : out std_logic;
      addr_o    : out std_logic_vector( 7 downto 0);
      wr_data_o : out std_logic_vector(15 downto 0);
      rd_data_i : in  std_logic_vector(15 downto 0)
   );
end entity m2m_rtc;

architecture sim of m2m_rtc is
begin
   i_rtc_controller : entity work.rtc_controller
      generic map (
         G_CLK_SPEED_HZ => 100_000,
         G_BOARD        => "MEGA65_R6"
      )
      port map (
         clk_i           => clk_i,
         rst_i           => rst_i,
         rtc_o           => rtc_o,
         cpu_s_wait_o    => open,
         cpu_s_ce_i      => '0',
         cpu_s_we_i      => '0',
         cpu_s_addr_i    => (others => '0'),
         cpu_s_wr_data_i => (others => '0'),
         cpu_s_rd_data_o => open,
         cpu_m_wait_i    => '0',
         cpu_m_ce_o      => ce_o,
         cpu_m_we_o      => we_o,
         cpu_m_addr_o    => addr_o,
         cpu_m_wr_data_o => wr_data_o,
         cpu_m_rd_data_i => rd_data_i
      ); -- i_rtc_controller
end architecture sim;
